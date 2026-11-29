// Copyright 2014 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/annotation_layer.js`: renders the annotations of a
/// page (links, form fields, popups, markup, ...) as an HTML overlay.
///
/// The annotation data comes from `PDFPageProxy.getAnnotations()`: every item
/// is a `Map<String, dynamic>` where a missing key is upstream's `undefined`
/// and a present `null` is `null`.
///
/// The viewer collaborators that PDF.js passes as duck-typed objects (link
/// service, download manager, accessibility manager, comment manager, ...)
/// are described by the interfaces declared below.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../shared/js_compat.dart';
import '../shared/scripting_utils.dart';
import '../shared/util.dart';
import 'annotation_storage.dart';
import 'api.dart' show PDFPageProxy;
import 'display_utils.dart' show PDFDateString, PageViewport;
import 'editor/comment.dart' show EditorCommentData;
import 'editor/editor.dart' show AnnotationEditor;
import 'editor/editor_delegates.dart';
import 'editor/editor_utils.dart' show EditorFeatureTest, setLayerDimensions;
import 'editor/tools.dart' show AnnotationEditorUIManager;
import 'svg_factory.dart';
import 'xfa_layer.dart';

part 'annotation_layer_popup.dart';
part 'annotation_layer_widgets.dart';

const int _defaultFontSize = 9;

/// Upstream `GetElementsByNameSet`: the form elements created by the
/// annotation layer, the only ones `_getElementsByName` may return.
final _JSWeakSet _getElementsByNameSet = _JSWeakSet();

/// `new Date().getTimezoneOffset() * 60 * 1000`.
final int _timezoneOffset = -DateTime.now().timeZoneOffset.inMilliseconds;

@JS('WeakSet')
extension type _JSWeakSet._(JSObject _) implements JSObject {
  external _JSWeakSet();
  external void add(JSObject value);
  external bool has(JSObject value);
}

// ---------------------------------------------------------------------------
// Viewer collaborators.
// ---------------------------------------------------------------------------

/// The part of the viewer's `PDFLinkService` used by the annotation layer.
abstract interface class AnnotationLinkService implements XfaLayerLinkService {
  /// The viewer event bus (`dispatcheventinsandbox`,
  /// `switchannotationeditormode`, `fileattachmentannotation`, ...).
  EditorEventBus? get eventBus;

  /// The `href` of a link pointing to [destination] (a named destination
  /// string or an explicit destination array).
  String getDestinationHash(Object? destination);

  /// Prefix [anchor] with the document base URL (if any).
  String getAnchorUrl(String anchor);

  void goToDestination(Object destination);

  void executeNamedAction(String action);

  /// [action] is `{state: List, preserveRB: bool}`.
  void executeSetOCGState(Map<String, dynamic> action);
}

/// A minimal [AnnotationLinkService] (upstream `SimpleLinkService`), used
/// when the layer is created without a link service.
class SimpleAnnotationLinkService implements AnnotationLinkService {
  SimpleAnnotationLinkService({this.eventBus});

  @override
  final EditorEventBus? eventBus;

  @override
  void addLinkAttributes(
    web.HTMLAnchorElement link,
    String url, {
    bool newWindow = false,
  }) {
    if (url.isEmpty) {
      throw ArgumentError.value(url, 'url', 'A valid "url" must be provided.');
    }
    link
      ..href = url
      ..title = url
      ..target = newWindow ? '_blank' : ''
      ..rel = 'noopener noreferrer nofollow';
  }

  @override
  String getDestinationHash(Object? destination) {
    if (destination is String && destination.isNotEmpty) {
      return getAnchorUrl('#${Uri.encodeComponent(destination)}');
    }
    return getAnchorUrl('');
  }

  @override
  String getAnchorUrl(String anchor) => anchor;

  @override
  void goToDestination(Object destination) {}

  @override
  void executeNamedAction(String action) {}

  @override
  void executeSetOCGState(Map<String, dynamic> action) {}
}

/// `web/base_download_manager.js` subset.
abstract interface class AnnotationDownloadManager {
  void openOrDownloadData(Uint8List data, String filename, [String? dest]);
}

/// `web/text_accessibility.js` subset.
abstract interface class AnnotationAccessibilityManager {
  void addPointerInTextLayer(
    web.HTMLElement element, {
    required bool isRemovable,
  });

  void removePointerInTextLayer(web.HTMLElement element);
}

/// `web/comment_manager.js` subset used by the popups of existing
/// annotations (upstream passes the [PopupElement] where the editors pass
/// an `AnnotationEditor`).
abstract interface class AnnotationCommentManager {
  void toggleCommentPopup(
    PopupElement popup,
    bool isSelected, [
    bool? visibility,
    bool? isEditable,
  ]);

  /// Returns a CSS color for the comment button (or `null`).
  String? makeCommentColor(List<int> color, double? opacity);

  void showDialog(
    PopupElement popup,
    double posX,
    double posY,
    CommentDialogOptions options,
  );
}

/// The event received from the scripting sandbox (`updatefromsandbox`
/// `CustomEvent`) or built from the stored data
/// (`_setDefaultPropertiesFromJS`).
class AnnotationSandboxEvent {
  const AnnotationSandboxEvent(this.detail, this.target);

  /// Builds the event from a DOM `CustomEvent`.
  factory AnnotationSandboxEvent.fromEvent(web.Event event) {
    final detail = (event as web.CustomEvent).detail.dartify();
    return AnnotationSandboxEvent(
      detail is Map
          ? {for (final entry in detail.entries) '${entry.key}': entry.value}
          : const <String, Object?>{},
      event.target! as web.HTMLElement,
    );
  }

  final Map<String, Object?> detail;
  final web.HTMLElement target;
}

typedef AnnotationSandboxAction = void Function(AnnotationSandboxEvent event);

// ---------------------------------------------------------------------------
// Helpers.
// ---------------------------------------------------------------------------

String _n(num value) => jsNumberToString(value);

List<double>? _doubles(Object? value) {
  if (value is! List) {
    return null;
  }
  return [for (final item in value) item is num ? item.toDouble() : 0.0];
}

double _number(Object? value, [double fallback = 0]) =>
    value is num ? value.toDouble() : fallback;

String? _hexColor(Object? color) {
  if (color is! List || color.length < 3) {
    return null;
  }
  int c(int i) => (color[i] as num).toInt();
  return Util.makeHexColor(c(0), c(1), c(2));
}

String? _str(Object? map) => map is Map ? map['str'] as String? : null;

double _fround(num value) => (Float32List(1)..[0] = value.toDouble())[0];

Object? _getProperty(web.EventTarget target, String name) =>
    (target as JSObject).getProperty<JSAny?>(name.toJS).dartify();

void _setProperty(web.EventTarget target, String name, Object? value) =>
    (target as JSObject).setProperty(name.toJS, value.jsify());

/// The `value` of an `<input>`, `<textarea>` or `<select>`.
String _valueOf(web.EventTarget target) =>
    (target as JSObject).getProperty<JSString?>('value'.toJS)?.toDart ?? '';

void _setValueOf(web.EventTarget target, Object? value) =>
    (target as JSObject).setProperty('value'.toJS, jsToString(value).toJS);

int? _selectionStart(web.EventTarget target) => (target as JSObject)
    .getProperty<JSNumber?>('selectionStart'.toJS)
    ?.toDartInt;

int? _selectionEnd(web.EventTarget target) =>
    (target as JSObject).getProperty<JSNumber?>('selectionEnd'.toJS)?.toDartInt;

void _addListener(
  web.EventTarget target,
  String type,
  void Function(web.Event event) listener, {
  web.AbortSignal? signal,
}) {
  if (signal == null) {
    target.addEventListener(type, listener.toJS);
    return;
  }
  target.addEventListener(
    type,
    listener.toJS,
    web.AddEventListenerOptions(signal: signal),
  );
}

/// A stable sort (JavaScript's `Array.prototype.sort` is stable, Dart's
/// `List.sort` isn't).
void _stableSort<T>(List<T> list, int Function(T a, T b) compare) {
  if (list.length < 2) {
    return;
  }
  final sorted = _mergeSort(list, compare);
  list.setAll(0, sorted);
}

List<T> _mergeSort<T>(List<T> list, int Function(T a, T b) compare) {
  if (list.length < 2) {
    return list;
  }
  final middle = list.length ~/ 2;
  final left = _mergeSort(list.sublist(0, middle), compare);
  final right = _mergeSort(list.sublist(middle), compare);
  final result = <T>[];
  var i = 0, j = 0;
  while (i < left.length && j < right.length) {
    if (compare(right[j], left[i]) < 0) {
      result.add(right[j++]);
    } else {
      result.add(left[i++]);
    }
  }
  result
    ..addAll(left.skip(i))
    ..addAll(right.skip(j));
  return result;
}

/// `display_utils.js` `renderRichText`: [html] is either a string or the
/// XFA-like tree (`{name, attributes, children, value}`) of a rich text.
void renderRichText({
  required Object? html,
  String? dir,
  required String className,
  required web.Node container,
}) {
  final fragment = web.document.createDocumentFragment();
  if (html is Map) {
    // `XfaLayer.render` needs a div: render into a temporary one and move
    // its content into the fragment.
    final div = web.document.createElement('div') as web.HTMLDivElement;
    XfaLayer.render(
      XfaLayerParameters(
        div: div,
        xfaHtml: {
          for (final entry in html.entries) '${entry.key}': entry.value,
        },
        intent: 'richText',
      ),
    );
    while (div.firstChild != null) {
      fragment.append(div.firstChild!);
    }
  } else {
    final p = web.document.createElement('p') as web.HTMLParagraphElement;
    p.dir = (dir == null || dir.isEmpty) ? 'auto' : dir;
    final lines = (html as String? ?? '').split(RegExp(r'(?:\r\n?|\n)'));
    for (var i = 0, ii = lines.length; i < ii; ++i) {
      final line = lines[i];
      p.append(web.document.createTextNode(line));
      if (i < ii - 1) {
        p.append(web.document.createElement('br'));
      }
    }
    fragment.append(p);
  }
  fragment.firstElementChild?.classList
    ?..add('richText')
    ..add(className);
  container.appendChild(fragment);
}

/// A field found by `_getElementsByName`.
class _NamedField {
  const _NamedField(this.id, this.exportValue, this.domElement);

  final String? id;
  final String? exportValue;
  final web.HTMLElement? domElement;
}

// ---------------------------------------------------------------------------
// Annotation elements.
// ---------------------------------------------------------------------------

/// Parameters of the annotation elements (upstream
/// `AnnotationElementParameters`).
class AnnotationElementParameters {
  AnnotationElementParameters({
    required this.data,
    required this.parent,
    this.layer,
    this.linkService,
    this.downloadManager,
    this.annotationStorage,
    this.imageResourcesPath = '',
    this.renderForms = true,
    BaseSVGFactory? svgFactory,
    this.enableComment = false,
    this.enableScripting = false,
    this.hasJSActions = false,
    this.fieldObjects,
    this.elements,
    this.editor,
  }) : svgFactory = svgFactory ?? DOMSVGFactory();

  Map<String, dynamic> data;
  final AnnotationLayer parent;
  final web.HTMLDivElement? layer;
  final AnnotationLinkService? linkService;
  final AnnotationDownloadManager? downloadManager;
  final AnnotationStorage? annotationStorage;

  /// Path for image resources, mainly for annotation icons. Include trailing
  /// slash.
  final String imageResourcesPath;
  final bool renderForms;
  final BaseSVGFactory svgFactory;
  final bool enableComment;
  final bool enableScripting;
  final bool hasJSActions;

  /// `PDFDocumentProxy.getFieldObjects()`: field name -> field objects
  /// (`{id, page, type, exportValues, defaultValue, ...}`).
  final Map<String, List<Map<String, dynamic>>>? fieldObjects;

  /// The annotations a popup is attached to.
  List<AnnotationElement>? elements;

  /// The editor of a fake annotation ([EditorAnnotationElement]).
  final AnnotationEditor? editor;
}

class AnnotationElementFactory {
  static AnnotationElement create(AnnotationElementParameters parameters) {
    final subtype = parameters.data['annotationType'];

    switch (subtype) {
      case AnnotationType.link:
        return LinkAnnotationElement(parameters);

      case AnnotationType.text:
        return TextAnnotationElement(parameters);

      case AnnotationType.widget:
        final fieldType = parameters.data['fieldType'];

        switch (fieldType) {
          case 'Tx':
            return TextWidgetAnnotationElement(parameters);
          case 'Btn':
            if (parameters.data['radioButton'] == true) {
              return RadioButtonWidgetAnnotationElement(parameters);
            } else if (parameters.data['checkBox'] == true) {
              return CheckboxWidgetAnnotationElement(parameters);
            }
            return PushButtonWidgetAnnotationElement(parameters);
          case 'Ch':
            return ChoiceWidgetAnnotationElement(parameters);
          case 'Sig':
            return SignatureWidgetAnnotationElement(parameters);
        }
        return WidgetAnnotationElement(parameters);

      case AnnotationType.popup:
        return PopupAnnotationElement(parameters);

      case AnnotationType.freetext:
        return FreeTextAnnotationElement(parameters);

      case AnnotationType.line:
        return LineAnnotationElement(parameters);

      case AnnotationType.square:
        return SquareAnnotationElement(parameters);

      case AnnotationType.circle:
        return CircleAnnotationElement(parameters);

      case AnnotationType.polyline:
        return PolylineAnnotationElement(parameters);

      case AnnotationType.caret:
        return CaretAnnotationElement(parameters);

      case AnnotationType.ink:
        return InkAnnotationElement(parameters);

      case AnnotationType.polygon:
        return PolygonAnnotationElement(parameters);

      case AnnotationType.highlight:
        return HighlightAnnotationElement(parameters);

      case AnnotationType.underline:
        return UnderlineAnnotationElement(parameters);

      case AnnotationType.squiggly:
        return SquigglyAnnotationElement(parameters);

      case AnnotationType.strikeout:
        return StrikeOutAnnotationElement(parameters);

      case AnnotationType.stamp:
        return StampAnnotationElement(parameters);

      case AnnotationType.fileattachment:
        return FileAttachmentAnnotationElement(parameters);

      default:
        return AnnotationElement(parameters);
    }
  }
}

class AnnotationElement implements ResettableEditableAnnotation {
  List<double>? _updatesRect;

  bool _updated = false;

  bool _hasBorder = false;

  PopupAnnotationElement? _popupElement;

  AnnotationElement(
    AnnotationElementParameters parameters, {
    bool isRenderable = false,
    bool ignoreBorder = false,
    bool createQuadrilaterals = false,
  })  : isRenderable = isRenderable,
        data = parameters.data,
        layer = parameters.layer,
        linkService = parameters.linkService ?? parameters.parent.linkService,
        downloadManager = parameters.downloadManager,
        imageResourcesPath = parameters.imageResourcesPath,
        renderForms = parameters.renderForms,
        svgFactory = parameters.svgFactory,
        annotationStorage =
            parameters.annotationStorage ?? parameters.parent.annotationStorage,
        enableComment = parameters.enableComment,
        enableScripting = parameters.enableScripting,
        hasJSActions = parameters.hasJSActions,
        _fieldObjects = parameters.fieldObjects,
        parent = parameters.parent {
    if (isRenderable) {
      contentElement = _container = _createContainer(ignoreBorder);
    }
    if (createQuadrilaterals) {
      _createQuadrilaterals();
    }
  }

  final bool isRenderable;

  @override
  final Map<String, dynamic> data;

  final web.HTMLDivElement? layer;
  final AnnotationLinkService linkService;
  final AnnotationDownloadManager? downloadManager;
  final String imageResourcesPath;
  final bool renderForms;
  final BaseSVGFactory svgFactory;
  final AnnotationStorage annotationStorage;
  final bool enableComment;
  final bool enableScripting;
  final bool hasJSActions;
  final Map<String, List<Map<String, dynamic>>>? _fieldObjects;
  final AnnotationLayer parent;
  bool hasOwnCommentButton = false;

  web.HTMLElement? _container;

  /// The element which gets the `pdfjs_internal_id_` id (used by the
  /// accessibility code and the structure tree).
  web.HTMLElement? contentElement;

  /// The popup attached to this annotation (if any).
  PopupElement? popup;

  /// The editor type able to edit this annotation (if any).
  @override
  int? annotationEditorType;

  /// The rendered canvas of the annotation (see `_setAnnotationCanvasMap`).
  web.HTMLCanvasElement? canvas;

  /// Upstream `_hasNoCanvas`.
  bool hasNoCanvas = false;

  /// The container of the annotation; only available for renderable
  /// annotations (see [containerOrNull]).
  @override
  web.HTMLElement get container => _container!;

  web.HTMLElement? get containerOrNull => _container;

  static bool _hasPopupData(Map<String, dynamic> data) {
    final contents = _str(data['contentsObj']);
    final richText = _str(data['richText']);
    return (contents != null && contents.isNotEmpty) ||
        (richText != null && richText.isNotEmpty);
  }

  bool get _isEditable => data['isEditable'] == true;

  bool get hasPopupData =>
      AnnotationElement._hasPopupData(data) ||
      (enableComment && commentText.isNotEmpty);

  Map<String, Object?> get commentData {
    final editor = _getEditor(data['id'] as String?);
    if (editor != null) {
      return editor.getData();
    }
    return data;
  }

  bool get hasCommentButton => enableComment && hasPopupElement;

  List<double>? get commentButtonPosition {
    final editor = _getEditor(data['id'] as String?);
    if (editor != null) {
      return editor.commentButtonPositionInPage;
    }
    final quadPoints = _doubles(data['quadPoints']);
    final inkLists = data['inkLists'];
    final rect = _doubles(data['rect']);
    var maxX = double.negativeInfinity;
    var maxY = double.negativeInfinity;
    if (quadPoints != null && quadPoints.length >= 8) {
      for (var i = 0; i < quadPoints.length; i += 8) {
        if (quadPoints[i + 1] > maxY) {
          maxY = quadPoints[i + 1];
          maxX = quadPoints[i + 2];
        } else if (quadPoints[i + 1] == maxY) {
          maxX = math.max(maxX, quadPoints[i + 2]);
        }
      }
      return [maxX, maxY];
    }
    if (inkLists is List && inkLists.isNotEmpty) {
      for (final rawInkList in inkLists) {
        final inkList = _doubles(rawInkList) ?? const <double>[];
        for (var i = 0, ii = inkList.length; i + 1 < ii; i += 2) {
          if (inkList[i + 1] > maxY) {
            maxY = inkList[i + 1];
            maxX = inkList[i];
          } else if (inkList[i + 1] == maxY) {
            maxX = math.max(maxX, inkList[i]);
          }
        }
      }
      if (maxX != double.infinity) {
        return [maxX, maxY];
      }
    }
    if (rect != null) {
      return [rect[2], rect[3]];
    }
    return null;
  }

  List<double> _normalizePoint(List<double> point) {
    final view = parent.pageView;
    final dims = parent.viewport.rawDims;
    point[1] = view[3] - point[1] + view[1];
    point[0] = (100 * (point[0] - dims.pageX)) / dims.pageWidth;
    point[1] = (100 * (point[1] - dims.pageY)) / dims.pageHeight;
    return point;
  }

  /// The editor bound to the annotation [id] (upstream
  /// `AnnotationStorage.getEditor`).
  AnnotationEditor? _getEditor(String? id) {
    if (id == null) {
      return null;
    }
    final editor = annotationStorage.getEditor(id);
    return editor is AnnotationEditor ? editor : null;
  }

  String get commentText {
    final stored =
        annotationStorage.getRawValue('$annotationEditorPrefix${data['id']}');
    final popup = stored is Map ? stored['popup'] : null;
    final contents = popup is Map ? popup['contents'] as String? : null;
    if (contents != null && contents.isNotEmpty) {
      return contents;
    }
    return _str(data['contentsObj']) ?? '';
  }

  set commentText(String? text) {
    final popup = <String, Object?>{
      'deleted': text == null || text.isEmpty,
      'contents': text ?? '',
    };
    // Upstream `AnnotationStorage.updateEditor`.
    final editor = _getEditor(data['id'] as String?);
    if (editor != null) {
      editor.updateFromAnnotationLayer({'popup': popup});
    } else {
      annotationStorage.setValue('$annotationEditorPrefix${data['id']}', {
        'id': data['id'],
        'annotationType': data['annotationType'],
        // Upstream stores the page proxy itself.
        'pageIndex': parent.page?.pageIndex,
        'popup': popup,
        'popupRef': data['popupRef'],
        'modificationDate': DateTime.now(),
      });
    }
    if (text == null || text.isEmpty) {
      removePopup();
    }
  }

  void removePopup() {
    (_popupElement?.popup ?? popup)?.remove();
    _popupElement = null;
    popup = null;
  }

  @override
  void updateEdited({
    List<double>? rect,
    EditorCommentData? popup,
    bool deleted = false,
  }) {
    if (_container == null) {
      return;
    }

    if (rect != null && !_updated) {
      _updated = true;
      _updatesRect = _doubles(data['rect']);
    }

    if (rect != null) {
      _setRectEdited(rect);
    }

    var popupElement = _popupElement?.popup ?? this.popup;
    if (popupElement == null && (popup?.text?.isNotEmpty ?? false)) {
      _createPopup(popup);
      popupElement = _popupElement!.popup;
    }
    if (popupElement == null) {
      return;
    }
    popupElement.updateEdited(rect: rect, popup: popup, deleted: deleted);
    if (popup?.deleted ?? false) {
      popupElement.remove();
      _popupElement = null;
      this.popup = null;
    }
  }

  @override
  void resetEdited() {
    if (!_updated) {
      return;
    }
    final rect = _updatesRect;
    if (rect != null) {
      _setRectEdited(rect);
    }
    _popupElement?.popup?.resetEdited();
    _updated = false;
    _updatesRect = null;
  }

  void _setRectEdited(List<double> rect) {
    final style = container.style;
    final rotation = data['rotation'];
    final dims = parent.viewport.rawDims;
    final currentRect = data['rect'];
    if (currentRect is List) {
      try {
        currentRect.setAll(0, rect.take(4));
      } on UnsupportedError {
        data['rect'] = List<double>.of(rect);
      }
    }
    style.left = '${_n((100 * (rect[0] - dims.pageX)) / dims.pageWidth)}%';
    style.top = '${_n((100 * (dims.pageHeight - rect[3] + dims.pageY)) / //
        dims.pageHeight)}%';
    if (rotation == 0) {
      style.width = '${_n((100 * /* width = */ (rect[2] - rect[0])) / //
          dims.pageWidth)}%';
      style.height = '${_n((100 * /* height = */ (rect[3] - rect[1])) / //
          dims.pageHeight)}%';
    } else {
      setRotation((rotation as num? ?? 0).toInt());
    }
  }

  /// Create an empty container for the annotation's HTML element.
  web.HTMLElement _createContainer(bool ignoreBorder) {
    final view = parent.pageView;
    final viewport = parent.viewport;

    final container = web.document.createElement('section') as web.HTMLElement;
    container.setAttribute('data-annotation-id', '${data['id']}');
    if (this is! WidgetAnnotationElement && this is! LinkAnnotationElement) {
      container.tabIndex = 0;
    }
    final style = container.style;

    // The accessibility manager will move the annotation in the DOM in
    // order to match the visual ordering.
    // But if an annotation is above an other one, then we must draw it
    // after the other one whatever the order is in the DOM, hence the
    // use of the z-index.
    style.zIndex = '${parent.zIndex}';
    // Keep zIndex + 1 for stuff we want to add on top of this annotation.
    parent.zIndex += 2;

    final alternativeText = data['alternativeText'];
    if (alternativeText is String && alternativeText.isNotEmpty) {
      container.title = alternativeText;
    }

    if (data['noRotate'] == true) {
      container.classList.add('norotate');
    }

    final dataRect = _doubles(data['rect']);
    if (dataRect == null || this is PopupAnnotationElement) {
      final rotation = data['rotation'];
      if (data['hasOwnCanvas'] != true && rotation is num && rotation != 0) {
        setRotation(rotation.toInt(), container);
      }
      return container;
    }
    final width = this.width, height = this.height;

    final borderStyle = data['borderStyle'];
    final borderWidth =
        borderStyle is Map ? _number(borderStyle['width']) : 0.0;
    if (!ignoreBorder && borderStyle is Map && borderWidth > 0) {
      style.borderWidth = '${_n(borderWidth)}px';

      final horizontalRadius = _number(borderStyle['horizontalCornerRadius']);
      final verticalRadius = _number(borderStyle['verticalCornerRadius']);
      if (horizontalRadius > 0 || verticalRadius > 0) {
        final radius =
            'calc(${_n(horizontalRadius)}px * var(--total-scale-factor)) / '
            'calc(${_n(verticalRadius)}px * var(--total-scale-factor))';
        style.borderRadius = radius;
      } else if (this is RadioButtonWidgetAnnotationElement) {
        final radius = 'calc(${_n(width)}px * var(--total-scale-factor)) / '
            'calc(${_n(height)}px * var(--total-scale-factor))';
        style.borderRadius = radius;
      }

      switch (borderStyle['style']) {
        case AnnotationBorderStyleType.solid:
          style.borderStyle = 'solid';

        case AnnotationBorderStyleType.dashed:
          style.borderStyle = 'dashed';

        case AnnotationBorderStyleType.beveled:
          warn('Unimplemented border style: beveled');

        case AnnotationBorderStyleType.inset:
          warn('Unimplemented border style: inset');

        case AnnotationBorderStyleType.underline:
          style.borderBottomStyle = 'solid';

        default:
          break;
      }

      final borderColor = _hexColor(data['borderColor']);
      if (borderColor != null) {
        _hasBorder = true;
        style.borderColor = borderColor;
      } else {
        // Transparent (invisible) border, so do not draw it at all.
        style.borderWidth = '0';
      }
    }

    // Do *not* modify `data.rect`, since that will corrupt the annotation
    // position on subsequent calls to `_createContainer` (see issue 6804).
    final rect = Util.normalizeRect([
      dataRect[0],
      view[3] - dataRect[1] + view[1],
      dataRect[2],
      view[3] - dataRect[3] + view[1],
    ]);
    final dims = viewport.rawDims;

    style.left = '${_n((100 * (rect[0] - dims.pageX)) / dims.pageWidth)}%';
    style.top = '${_n((100 * (rect[1] - dims.pageY)) / dims.pageHeight)}%';

    final rotation = data['rotation'];
    if (data['hasOwnCanvas'] == true || rotation == 0 || rotation == null) {
      style.width = '${_n((100 * width) / dims.pageWidth)}%';
      style.height = '${_n((100 * height) / dims.pageHeight)}%';
    } else {
      setRotation((rotation as num).toInt(), container);
    }

    return container;
  }

  void setRotation(int angle, [web.HTMLElement? container]) {
    container ??= this.container;
    if (data['rect'] == null) {
      return;
    }
    final dims = parent.viewport.rawDims;
    var width = this.width, height = this.height;

    if (angle % 180 != 0) {
      (width, height) = (height, width);
    }
    container.style.width = '${_n((100 * width) / dims.pageWidth)}%';
    container.style.height = '${_n((100 * height) / dims.pageHeight)}%';

    container.setAttribute('data-main-rotation', '${(360 - angle) % 360}');
  }

  late final Map<String, AnnotationSandboxAction> _commonActions = () {
    void setColor(
      String jsName,
      String styleName,
      AnnotationSandboxEvent event,
    ) {
      final color = event.detail[jsName];
      if (color is! List || color.isEmpty) {
        return;
      }
      final colorType = color[0];
      final colorArray = [
        for (final c in color.skip(1)) c is num ? c : 0,
      ];
      final (String html, List<Object?> rgb) = switch (colorType) {
        'G' => (
            ColorConverters.gToHtml(colorArray),
            ColorConverters.gToRgb255(colorArray),
          ),
        'RGB' => (
            ColorConverters.rgbToHtml(colorArray),
            ColorConverters.rgbToRgb255(colorArray),
          ),
        'CMYK' => (
            ColorConverters.cmykToHtml(colorArray),
            ColorConverters.cmykToRgb255(colorArray),
          ),
        _ => (ColorConverters.tToHtml(), ColorConverters.tToRgb()),
      };
      event.target.style.setProperty(_cssPropertyName(styleName), html);
      annotationStorage.setValue(data['id'] as String, {styleName: rgb});
    }

    return <String, AnnotationSandboxAction>{
      'display': (event) {
        final display = (event.detail['display'] as num? ?? 0).toInt();
        // See scripting/constants.js for the values of `Display`.
        // 0 = visible, 1 = hidden, 2 = noPrint and 3 = noView.
        final hidden = display % 2 == 1;
        container.style.visibility = hidden ? 'hidden' : 'visible';
        annotationStorage.setValue(data['id'] as String, {
          'noView': hidden,
          'noPrint': display == 1 || display == 2,
        });
      },
      'print': (event) {
        annotationStorage.setValue(data['id'] as String, {
          'noPrint': !jsTruthy(event.detail['print']),
        });
      },
      'hidden': (event) {
        final hidden = jsTruthy(event.detail['hidden']);
        container.style.visibility = hidden ? 'hidden' : 'visible';
        annotationStorage.setValue(data['id'] as String, {
          'noPrint': hidden,
          'noView': hidden,
        });
      },
      'focus': (event) {
        Timer.run(
          () => event.target.focus(web.FocusOptions(preventScroll: false)),
        );
      },
      'userName': (event) {
        // tooltip
        event.target.title = jsToString(event.detail['userName']);
      },
      'readonly': (event) {
        _setProperty(
          event.target,
          'disabled',
          jsTruthy(event.detail['readonly']),
        );
      },
      'required': (event) {
        _setRequired(event.target, jsTruthy(event.detail['required']));
      },
      'bgColor': (event) {
        setColor('bgColor', 'backgroundColor', event);
      },
      'fillColor': (event) {
        setColor('fillColor', 'backgroundColor', event);
      },
      'fgColor': (event) {
        setColor('fgColor', 'color', event);
      },
      'textColor': (event) {
        setColor('textColor', 'color', event);
      },
      'borderColor': (event) {
        setColor('borderColor', 'borderColor', event);
      },
      'strokeColor': (event) {
        setColor('strokeColor', 'borderColor', event);
      },
      'rotation': (event) {
        final angle = (event.detail['rotation'] as num? ?? 0).toInt();
        setRotation(angle);
        annotationStorage.setValue(data['id'] as String, {
          'rotation': angle,
        });
      },
    };
  }();

  static String _cssPropertyName(String name) => name.replaceAllMapped(
        RegExp('[A-Z]'),
        (match) => '-${match[0]!.toLowerCase()}',
      );

  void _dispatchEventFromSandbox(
    Map<String, AnnotationSandboxAction> actions,
    AnnotationSandboxEvent jsEvent,
  ) {
    final commonActions = _commonActions;
    for (final name in jsEvent.detail.keys) {
      final action = actions[name] ?? commonActions[name];
      action?.call(jsEvent);
    }
  }

  void _setDefaultPropertiesFromJS(web.HTMLElement element) {
    if (!enableScripting) {
      return;
    }

    // Some properties may have been updated thanks to JS.
    final storedData = annotationStorage.getRawValue(data['id'] as String);
    if (storedData is! Map) {
      return;
    }

    final commonActions = _commonActions;
    for (final entry in storedData.entries.toList()) {
      final actionName = entry.key;
      final action = commonActions[actionName];
      if (action != null) {
        final eventProxy = AnnotationSandboxEvent(
          {actionName as String: entry.value},
          element,
        );
        action(eventProxy);
        // The action has been consumed: no need to keep it.
        storedData.remove(actionName);
      }
    }
  }

  /// Create quadrilaterals from the annotation's quadpoints.
  void _createQuadrilaterals() {
    final container = _container;
    if (container == null) {
      return;
    }
    final quadPoints = _doubles(data['quadPoints']);
    if (quadPoints == null) {
      return;
    }

    final dataRect = _doubles(data['rect'])!.map(_fround).toList();
    final rectBlX = dataRect[0],
        rectBlY = dataRect[1],
        rectTrX = dataRect[2],
        rectTrY = dataRect[3];

    if (quadPoints.length == 8) {
      final trX = quadPoints[2],
          trY = quadPoints[3],
          blX = quadPoints[4],
          blY = quadPoints[5];
      if (rectTrX == trX &&
          rectTrY == trY &&
          rectBlX == blX &&
          rectBlY == blY) {
        // The quadpoints cover the whole annotation rectangle, so no need to
        // create a quadrilateral.
        return;
      }
    }

    final style = container.style;
    List<String>? svgBuffer;
    if (_hasBorder) {
      final borderColor = style.borderColor, borderWidth = style.borderWidth;
      style.borderWidth = '0';
      svgBuffer = [
        "url('data:image/svg+xml;utf8,",
        '<svg xmlns="http://www.w3.org/2000/svg"',
        ' preserveAspectRatio="none" viewBox="0 0 1 1">',
        '<g fill="transparent" stroke="$borderColor" '
            'stroke-width="$borderWidth">',
      ];
      container.classList.add('hasBorder');
    }

    final width = rectTrX - rectBlX;
    final height = rectTrY - rectBlY;

    final svg = svgFactory.createElement('svg');
    svg.classList.add('quadrilateralsContainer');
    svg.setAttribute('width', '0');
    svg.setAttribute('height', '0');
    svg.setAttribute('role', 'none');
    final defs = svgFactory.createElement('defs');
    svg.append(defs);
    final clipPath = svgFactory.createElement('clipPath');
    final id = 'clippath_${data['id']}';
    clipPath.setAttribute('id', id);
    clipPath.setAttribute('clipPathUnits', 'objectBoundingBox');
    defs.append(clipPath);

    for (var i = 2, ii = quadPoints.length; i + 3 < ii; i += 8) {
      final trX = quadPoints[i];
      final trY = quadPoints[i + 1];
      final blX = quadPoints[i + 2];
      final blY = quadPoints[i + 3];
      final rect = svgFactory.createElement('rect');
      final x = (blX - rectBlX) / width;
      final y = (rectTrY - trY) / height;
      final rectWidth = (trX - blX) / width;
      final rectHeight = (trY - blY) / height;
      rect.setAttribute('x', _n(x));
      rect.setAttribute('y', _n(y));
      rect.setAttribute('width', _n(rectWidth));
      rect.setAttribute('height', _n(rectHeight));
      clipPath.append(rect);
      svgBuffer?.add(
        '<rect vector-effect="non-scaling-stroke" x="${_n(x)}" y="${_n(y)}" '
        'width="${_n(rectWidth)}" height="${_n(rectHeight)}"/>',
      );
    }

    if (_hasBorder) {
      svgBuffer!.add("</g></svg>')");
      style.backgroundImage = svgBuffer.join();
    }

    container.append(svg);
    container.style.setProperty('clip-path', 'url(#$id)');
  }

  /// Create a popup for the annotation's HTML element. This is used for
  /// annotations that do not have a Popup entry in the dictionary, but
  /// are of a type that works with popups (such as Highlight annotations).
  ///
  /// [popupData] is the data for the popup, if any.
  void _createPopup([EditorCommentData? popupData]) {
    final Object? contentsObj, modificationDate;
    if (popupData != null) {
      contentsObj = <String, Object?>{'str': popupData.text};
      modificationDate = popupData.date;
    } else {
      contentsObj = data['contentsObj'];
      modificationDate = data['modificationDate'];
    }
    _popupElement = PopupAnnotationElement(
      AnnotationElementParameters(
        data: <String, dynamic>{
          'color': data['color'],
          'titleObj': data['titleObj'],
          'modificationDate': modificationDate,
          'contentsObj': contentsObj,
          'richText': data['richText'],
          'parentRect': data['rect'],
          'borderStyle': 0,
          'id': 'popup_${data['id']}',
          'rotation': data['rotation'],
          'noRotate': true,
        },
        linkService: linkService,
        parent: parent,
        elements: [this],
      ),
    );
  }

  bool get hasPopupElement =>
      _popupElement != null || popup != null || data['popupRef'] != null;

  PopupAnnotationElement? get extraPopupElement => _popupElement;

  /// Render the annotation's HTML element(s).
  web.HTMLElement render() {
    unreachable('Abstract method `AnnotationElement.render` called');
  }

  List<_NamedField> _getElementsByName(String? name, [String? skipId]) {
    final fields = <_NamedField>[];

    final fieldObjects = _fieldObjects;
    if (fieldObjects != null) {
      final fieldObj = fieldObjects[name];
      if (fieldObj != null) {
        for (final field in fieldObj) {
          final page = field['page'];
          final id = field['id'] as String?;
          final exportValues = field['exportValues'];
          if (page == -1) {
            continue;
          }
          if (id == skipId) {
            continue;
          }
          final exportValue = exportValues is String ? exportValues : null;

          final domElement = web.document
              .querySelector('[data-element-id="$id"]') as web.HTMLElement?;
          if (domElement != null && !_getElementsByNameSet.has(domElement)) {
            warn('_getElementsByName - element not allowed: $id');
            continue;
          }
          fields.add(_NamedField(id, exportValue, domElement));
        }
      }
      return fields;
    }
    // Fallback to a regular DOM lookup, to ensure that the standalone
    // viewer components won't break.
    if (name == null) {
      return fields;
    }
    final nodes = web.document.getElementsByName(name);
    for (var i = 0; i < nodes.length; i++) {
      final domElement = nodes.item(i)! as web.HTMLElement;
      // Upstream reads the (usually undefined) `exportValue` DOM property.
      final exportValue = _getProperty(domElement, 'exportValue') as String?;
      final id = domElement.getAttribute('data-element-id');
      if (id == skipId) {
        continue;
      }
      if (!_getElementsByNameSet.has(domElement)) {
        continue;
      }
      fields.add(_NamedField(id, exportValue, domElement));
    }
    return fields;
  }

  @override
  void show() {
    _container?.hidden = false.toJS;
    popup?.maybeShow();
  }

  @override
  void hide() {
    _container?.hidden = true.toJS;
    popup?.forceHide();
  }

  /// Get the HTML element(s) which can trigger a popup when clicked or
  /// hovered.
  List<web.Element> getElementsToTriggerPopup() => [container];

  void addHighlightArea() {
    for (final element in getElementsToTriggerPopup()) {
      element.classList.add('highlightArea');
    }
  }

  void _editOnDoubleClick() {
    if (!_isEditable) {
      return;
    }
    final mode = annotationEditorType;
    final editId = data['id'];
    _addListener(container, 'dblclick', (_) {
      linkService.eventBus?.dispatch('switchannotationeditormode', {
        'source': this,
        'mode': mode,
        'editId': editId,
        'mustEnterInEditMode': true,
      });
    });
  }

  double get width {
    final rect = _doubles(data['rect'])!;
    return rect[2] - rect[0];
  }

  double get height {
    final rect = _doubles(data['rect'])!;
    return rect[3] - rect[1];
  }

  void _setRequired(web.Element element, bool isRequired) {
    if (isRequired) {
      element.setAttribute('required', 'true');
    } else {
      element.removeAttribute('required');
    }
    element.setAttribute('aria-required', '$isRequired');
  }
}

/// The annotation element of a newly created editor (upstream
/// `EditorAnnotationElement`), see [AnnotationLayer.addFakeAnnotation].
class EditorAnnotationElement extends AnnotationElement
    implements FakeAnnotationElement {
  EditorAnnotationElement(super.parameters)
      : editor = parameters.editor!,
        super(isRenderable: true, ignoreBorder: true);

  final AnnotationEditor editor;

  @override
  web.HTMLElement render() {
    container.className = 'editorAnnotation';
    return container;
  }

  void createOrUpdatePopup() {
    if (!editor.hasComment) {
      return;
    }
    _createPopup(editor.comment);
  }

  @override
  bool get hasCommentButton => enableComment && editor.hasComment;

  @override
  List<double>? get commentButtonPosition => editor.commentButtonPositionInPage;

  @override
  String get commentText => editor.comment?.text ?? '';

  @override
  set commentText(String? text) {
    editor.setComment(text);
    if (text == null || text.isEmpty) {
      removePopup();
    }
  }

  @override
  Map<String, Object?> get commentData => editor.getData();

  @override
  void remove() {
    parent.removeAnnotation(data['id'] as String);
    _container?.remove();
    _container = null;
    removePopup();
  }
}

class LinkAnnotationElement extends AnnotationElement {
  LinkAnnotationElement(super.parameters, {bool ignoreBorder = false})
      : isTooltipOnly = parameters.data['isTooltipOnly'] == true,
        super(
          isRenderable: true,
          ignoreBorder: ignoreBorder,
          createQuadrilaterals: true,
        );

  final bool isTooltipOnly;

  @override
  web.HTMLElement render() {
    final link = web.document.createElement('a') as web.HTMLAnchorElement;
    link.setAttribute('data-element-id', '${data['id']}');
    var isBound = false;

    final url = data['url'];
    final overlaidText = data['overlaidText'] as String? ?? '';
    if (url is String && url.isNotEmpty) {
      linkService.addLinkAttributes(
        link,
        url,
        newWindow: data['newWindow'] == true,
      );
      isBound = true;
    } else if (jsTruthy(data['action'])) {
      _bindNamedAction(link, data['action'] as String, overlaidText);
      isBound = true;
    } else if (data['attachment'] is Map) {
      _bindAttachment(
        link,
        data['attachment'] as Map,
        overlaidText,
        data['attachmentDest'] as String?,
      );
      isBound = true;
    } else if (data['setOCGState'] is Map) {
      _bindSetOCGState(
        link,
        Map<String, dynamic>.from(data['setOCGState'] as Map),
        overlaidText,
      );
      isBound = true;
    } else if (jsTruthy(data['dest'])) {
      _bindLink(link, data['dest'] as Object, overlaidText);
      isBound = true;
    } else {
      final actions = data['actions'];
      if (actions is Map &&
          (actions['Action'] != null ||
              actions['Mouse Up'] != null ||
              actions['Mouse Down'] != null) &&
          enableScripting &&
          hasJSActions) {
        _bindJSAction(link, data);
        isBound = true;
      }

      if (data['resetForm'] is Map) {
        _bindResetFormAction(link, data['resetForm'] as Map);
        isBound = true;
      } else if (isTooltipOnly && !isBound) {
        _bindLink(link, '');
        isBound = true;
      }
    }

    container.classList.add('linkAnnotation');
    if (isBound) {
      contentElement = link;
      container.append(link);
    }

    return container;
  }

  void _setInternalLink() {
    container.setAttribute('data-internal-link', '');
  }

  /// Bind internal links to the link element.
  void _bindLink(
    web.HTMLAnchorElement link,
    Object destination, [
    String overlaidText = '',
  ]) {
    link.href = linkService.getDestinationHash(destination);
    link.onclick = ((web.Event _) {
      if (jsTruthy(destination)) {
        linkService.goToDestination(destination);
      }
      return false.toJS;
    }).toJS;
    if (jsTruthy(destination) || destination == /* isTooltipOnly = */ '') {
      _setInternalLink();
    }
    if (overlaidText.isNotEmpty) {
      link.title = overlaidText;
    }
  }

  /// Bind named actions to the link element.
  void _bindNamedAction(
    web.HTMLAnchorElement link,
    String action, [
    String overlaidText = '',
  ]) {
    link.href = linkService.getAnchorUrl('');
    link.onclick = ((web.Event _) {
      linkService.executeNamedAction(action);
      return false.toJS;
    }).toJS;
    if (overlaidText.isNotEmpty) {
      link.title = overlaidText;
    }
    _setInternalLink();
  }

  /// Bind attachments to the link element.
  void _bindAttachment(
    web.HTMLAnchorElement link,
    Map<Object?, Object?> attachment, [
    String overlaidText = '',
    String? dest,
  ]) {
    link.href = linkService.getAnchorUrl('');
    final description = attachment['description'];
    if (description is String && description.isNotEmpty) {
      link.title = description;
    } else if (overlaidText.isNotEmpty) {
      link.title = overlaidText;
    }
    link.onclick = ((web.Event _) {
      final content = attachment['content'];
      if (content is Uint8List) {
        downloadManager?.openOrDownloadData(
          content,
          attachment['filename'] as String? ?? '',
          dest,
        );
      }
      return false.toJS;
    }).toJS;
    _setInternalLink();
  }

  /// Bind SetOCGState actions to the link element.
  void _bindSetOCGState(
    web.HTMLAnchorElement link,
    Map<String, dynamic> action, [
    String overlaidText = '',
  ]) {
    link.href = linkService.getAnchorUrl('');
    link.onclick = ((web.Event _) {
      linkService.executeSetOCGState(action);
      return false.toJS;
    }).toJS;
    if (overlaidText.isNotEmpty) {
      link.title = overlaidText;
    }
    _setInternalLink();
  }

  /// Bind JS actions to the link element.
  void _bindJSAction(web.HTMLAnchorElement link, Map<String, dynamic> data) {
    link.href = linkService.getAnchorUrl('');
    const map = {
      'Action': 'onclick',
      'Mouse Up': 'onmouseup',
      'Mouse Down': 'onmousedown',
    };
    for (final name in (data['actions'] as Map).keys) {
      final jsName = map[name];
      if (jsName == null) {
        continue;
      }
      (link as JSObject).setProperty(
        jsName.toJS,
        ((web.Event _) {
          linkService.eventBus?.dispatch('dispatcheventinsandbox', {
            'source': this,
            'detail': {
              'id': data['id'],
              'name': name,
            },
          });
          return false.toJS;
        }).toJS,
      );
    }
    final overlaidText = data['overlaidText'];
    if (overlaidText is String && overlaidText.isNotEmpty) {
      link.title = overlaidText;
    }

    link.onclick ??= ((web.Event _) => false.toJS).toJS;
    _setInternalLink();
  }

  void _bindResetFormAction(
    web.HTMLAnchorElement link,
    Map<Object?, Object?> resetForm,
  ) {
    final otherClickAction = link.onclick;
    if (otherClickAction == null) {
      link.href = linkService.getAnchorUrl('');
    }
    _setInternalLink();

    final fieldObjects = _fieldObjects;
    if (fieldObjects == null) {
      warn(
        '_bindResetFormAction - "resetForm" action not supported, '
        'ensure that the `fieldObjects` parameter is provided.',
      );
      if (otherClickAction == null) {
        link.onclick = ((web.Event _) => false.toJS).toJS;
      }
      return;
    }

    link.onclick = ((web.Event event) {
      otherClickAction?.callAsFunction(link, event);

      final resetFormFields = [
        for (final field in resetForm['fields'] as List? ?? const []) '$field',
      ];
      final resetFormRefs = [
        for (final ref in resetForm['refs'] as List? ?? const []) '$ref',
      ];
      final include = resetForm['include'] == true;

      final allFields = <Map<String, dynamic>>[];
      if (resetFormFields.isNotEmpty || resetFormRefs.isNotEmpty) {
        final fieldIds = Set<Object?>.of(resetFormRefs);
        for (final fieldName in resetFormFields) {
          final fields = fieldObjects[fieldName] ?? const [];
          for (final field in fields) {
            fieldIds.add(field['id']);
          }
        }
        for (final fields in fieldObjects.values) {
          for (final field in fields) {
            if (fieldIds.contains(field['id']) == include) {
              allFields.add(field);
            }
          }
        }
      } else {
        for (final fields in fieldObjects.values) {
          allFields.addAll(fields);
        }
      }

      final storage = annotationStorage;
      final allIds = <String>[];
      for (final field in allFields) {
        final id = field['id'] as String;
        allIds.add(id);
        switch (field['type']) {
          case 'text':
            final defaultValue = field['defaultValue'];
            final value = jsTruthy(defaultValue) ? defaultValue : '';
            storage.setValue(id, {'value': value});
          case 'checkbox':
          case 'radiobutton':
            final value = field['defaultValue'] == field['exportValues'];
            storage.setValue(id, {'value': value});
          case 'combobox':
          case 'listbox':
            final defaultValue = field['defaultValue'];
            final value = jsTruthy(defaultValue) ? defaultValue : '';
            storage.setValue(id, {'value': value});
          default:
            continue;
        }

        final domElement =
            web.document.querySelector('[data-element-id="$id"]');
        if (domElement == null) {
          continue;
        } else if (!_getElementsByNameSet.has(domElement)) {
          warn('_bindResetFormAction - element not allowed: $id');
          continue;
        }
        domElement.dispatchEvent(web.Event('resetform'));
      }

      if (enableScripting) {
        // Update the values in the sandbox.
        linkService.eventBus?.dispatch('dispatcheventinsandbox', {
          'source': this,
          'detail': {
            'id': 'app',
            'ids': allIds,
            'name': 'ResetForm',
          },
        });
      }

      return false.toJS;
    }).toJS;
  }
}

class TextAnnotationElement extends AnnotationElement {
  TextAnnotationElement(super.parameters) : super(isRenderable: true);

  @override
  web.HTMLElement render() {
    container.classList.add('textAnnotation');

    final name = data['name'] as String? ?? '';
    final image = web.document.createElement('img') as web.HTMLImageElement;
    image.src = '${imageResourcesPath}annotation-${name.toLowerCase()}.svg';
    image.setAttribute('data-l10n-id', 'pdfjs-text-annotation-type');
    image.setAttribute('data-l10n-args', jsonEncode({'type': name}));

    if (data['popupRef'] == null && hasPopupData) {
      hasOwnCommentButton = true;
      _createPopup();
    }

    container.append(image);
    return container;
  }
}

class FreeTextAnnotationElement extends AnnotationElement {
  FreeTextAnnotationElement(super.parameters)
      : textContent = (parameters.data['textContent'] as List?)?.cast<String>(),
        textPosition = _doubles(parameters.data['textPosition']),
        super(isRenderable: true, ignoreBorder: true) {
    annotationEditorType = AnnotationEditorType.freetext;
  }

  final List<String>? textContent;
  final List<double>? textPosition;

  @override
  web.HTMLElement render() {
    container.classList.add('freeTextAnnotation');

    final textContent = this.textContent;
    if (textContent != null) {
      final content = web.document.createElement('div') as web.HTMLDivElement;
      contentElement = content;
      content.classList.add('annotationTextContent');
      content.setAttribute('role', 'comment');
      for (final line in textContent) {
        final lineSpan =
            web.document.createElement('span') as web.HTMLSpanElement;
        lineSpan.textContent = line;
        content.append(lineSpan);
      }
      container.append(content);
    }

    if (data['popupRef'] == null && hasPopupData) {
      hasOwnCommentButton = true;
      _createPopup();
    }

    _editOnDoubleClick();

    return container;
  }
}

/// Base class of the annotations drawing an invisible SVG shape acting as
/// the popup trigger (upstream duplicates this logic in every class).
abstract class _ShapeAnnotationElement extends AnnotationElement {
  _ShapeAnnotationElement(super.parameters)
      : super(isRenderable: true, ignoreBorder: true);

  web.SVGElement? _shape;

  double get _borderWidth {
    final borderStyle = data['borderStyle'];
    return borderStyle is Map ? _number(borderStyle['width']) : 0;
  }

  void _setInvisibleStroke(web.SVGElement element, num strokeWidth) {
    // Ensure that the 'stroke-width' is always non-zero, since otherwise it
    // won't be possible to open/close the popup (note e.g. issue 11122).
    element.setAttribute(
        'stroke-width', _n(strokeWidth == 0 ? 1 : strokeWidth));
    element.setAttribute('stroke', 'transparent');
    element.setAttribute('fill', 'transparent');
  }

  void _maybeCreatePopup() {
    if (data['popupRef'] == null && hasPopupData) {
      hasOwnCommentButton = true;
      _createPopup();
    }
  }

  @override
  List<web.Element> getElementsToTriggerPopup() =>
      [if (_shape != null) _shape!];

  @override
  void addHighlightArea() {
    container.classList.add('highlightArea');
  }
}

class LineAnnotationElement extends _ShapeAnnotationElement {
  LineAnnotationElement(super.parameters);

  @override
  web.HTMLElement render() {
    container.classList.add('lineAnnotation');

    // Create an invisible line with the same starting and ending coordinates
    // that acts as the trigger for the popup. Only the line itself should
    // trigger the popup, not the entire container.
    final svg = svgFactory.create(width, height, skipDimensions: true);

    // PDF coordinates are calculated from a bottom left origin, so transform
    // the line coordinates to a top left origin for the SVG element.
    final rect = _doubles(data['rect'])!;
    final lineCoordinates = _doubles(data['lineCoordinates'])!;
    final line = _shape = svgFactory.createElement('svg:line');
    line.setAttribute('x1', _n(rect[2] - lineCoordinates[0]));
    line.setAttribute('y1', _n(rect[3] - lineCoordinates[1]));
    line.setAttribute('x2', _n(rect[2] - lineCoordinates[2]));
    line.setAttribute('y2', _n(rect[3] - lineCoordinates[3]));
    _setInvisibleStroke(line, _borderWidth);

    svg.append(line);
    container.append(svg);

    // Create the popup ourselves so that we can bind it to the line instead
    // of to the entire container (which is the default).
    _maybeCreatePopup();

    return container;
  }
}

class SquareAnnotationElement extends _ShapeAnnotationElement {
  SquareAnnotationElement(super.parameters);

  @override
  web.HTMLElement render() {
    container.classList.add('squareAnnotation');

    // Create an invisible square with the same rectangle that acts as the
    // trigger for the popup. Only the square itself should trigger the
    // popup, not the entire container.
    final width = this.width, height = this.height;
    final svg = svgFactory.create(width, height, skipDimensions: true);

    // The browser draws half of the borders inside the square and half of
    // the borders outside the square by default. This behavior cannot be
    // changed programmatically, so correct for that here.
    final borderWidth = _borderWidth;
    final square = _shape = svgFactory.createElement('svg:rect');
    square.setAttribute('x', _n(borderWidth / 2));
    square.setAttribute('y', _n(borderWidth / 2));
    square.setAttribute('width', _n(width - borderWidth));
    square.setAttribute('height', _n(height - borderWidth));
    _setInvisibleStroke(square, borderWidth);

    svg.append(square);
    container.append(svg);

    // Create the popup ourselves so that we can bind it to the square instead
    // of to the entire container (which is the default).
    _maybeCreatePopup();

    return container;
  }
}

class CircleAnnotationElement extends _ShapeAnnotationElement {
  CircleAnnotationElement(super.parameters);

  @override
  web.HTMLElement render() {
    container.classList.add('circleAnnotation');

    // Create an invisible circle with the same ellipse that acts as the
    // trigger for the popup. Only the circle itself should trigger the
    // popup, not the entire container.
    final width = this.width, height = this.height;
    final svg = svgFactory.create(width, height, skipDimensions: true);

    // The browser draws half of the borders inside the circle and half of
    // the borders outside the circle by default. This behavior cannot be
    // changed programmatically, so correct for that here.
    final borderWidth = _borderWidth;
    final circle = _shape = svgFactory.createElement('svg:ellipse');
    circle.setAttribute('cx', _n(width / 2));
    circle.setAttribute('cy', _n(height / 2));
    circle.setAttribute('rx', _n(width / 2 - borderWidth / 2));
    circle.setAttribute('ry', _n(height / 2 - borderWidth / 2));
    _setInvisibleStroke(circle, borderWidth);

    svg.append(circle);
    container.append(svg);

    // Create the popup ourselves so that we can bind it to the circle instead
    // of to the entire container (which is the default).
    _maybeCreatePopup();

    return container;
  }
}

class PolylineAnnotationElement extends _ShapeAnnotationElement {
  PolylineAnnotationElement(super.parameters);

  String get containerClassName => 'polylineAnnotation';

  String get svgElementName => 'svg:polyline';

  @override
  web.HTMLElement render() {
    container.classList.add(containerClassName);

    // Create an invisible polyline with the same points that acts as the
    // trigger for the popup. Only the polyline itself should trigger the
    // popup, not the entire container.
    final rect = _doubles(data['rect'])!;
    final vertices = _doubles(data['vertices']);
    if (vertices == null) {
      return container;
    }
    final svg = svgFactory.create(width, height, skipDimensions: true);

    // Convert the vertices array to a single points string that the SVG
    // polyline element expects ("x1,y1 x2,y2 ..."). PDF coordinates are
    // calculated from a bottom left origin, so transform the polyline
    // coordinates to a top left origin for the SVG element.
    final points = <String>[];
    for (var i = 0, ii = vertices.length; i + 1 < ii; i += 2) {
      final x = vertices[i] - rect[0];
      final y = rect[3] - vertices[i + 1];
      points.add('${_n(x)},${_n(y)}');
    }

    final polyline = _shape = svgFactory.createElement(svgElementName);
    polyline.setAttribute('points', points.join(' '));
    _setInvisibleStroke(polyline, _borderWidth);

    svg.append(polyline);
    container.append(svg);

    // Create the popup ourselves so that we can bind it to the polyline
    // instead of to the entire container (which is the default).
    _maybeCreatePopup();

    return container;
  }
}

class PolygonAnnotationElement extends PolylineAnnotationElement {
  // Polygons are specific forms of polylines, so reuse their logic.
  PolygonAnnotationElement(super.parameters);

  @override
  String get containerClassName => 'polygonAnnotation';

  @override
  String get svgElementName => 'svg:polygon';
}

class CaretAnnotationElement extends AnnotationElement {
  CaretAnnotationElement(super.parameters)
      : super(isRenderable: true, ignoreBorder: true);

  @override
  web.HTMLElement render() {
    container.classList.add('caretAnnotation');

    if (data['popupRef'] == null && hasPopupData) {
      hasOwnCommentButton = true;
      _createPopup();
    }
    return container;
  }
}

class InkAnnotationElement extends AnnotationElement
    implements EditableInkAnnotation {
  InkAnnotationElement(super.parameters)
      : super(isRenderable: true, ignoreBorder: true) {
    annotationEditorType = data['it'] == 'InkHighlight'
        ? AnnotationEditorType.highlight
        : AnnotationEditorType.ink;
  }

  web.SVGElement? _polylinesGroupElement;

  final List<web.SVGElement> _polylines = [];

  final String containerClassName = 'inkAnnotation';

  // Use the polyline SVG element since it allows us to use coordinates
  // directly and to draw both straight lines and curves.
  final String svgElementName = 'svg:polyline';

  ({String transform, double width, double height}) _getTransform(
    int rotation,
    List<double> rect,
  ) {
    // PDF coordinates are calculated from a bottom left origin, so
    // transform the polyline coordinates to a top left origin for the
    // SVG element.
    switch (rotation) {
      case 90:
        return (
          transform: 'rotate(90) translate(${_n(-rect[0])},${_n(rect[1])}) '
              'scale(1,-1)',
          width: rect[3] - rect[1],
          height: rect[2] - rect[0],
        );
      case 180:
        return (
          transform: 'rotate(180) translate(${_n(-rect[2])},${_n(rect[1])}) '
              'scale(1,-1)',
          width: rect[2] - rect[0],
          height: rect[3] - rect[1],
        );
      case 270:
        return (
          transform: 'rotate(270) translate(${_n(-rect[2])},${_n(rect[3])}) '
              'scale(1,-1)',
          width: rect[3] - rect[1],
          height: rect[2] - rect[0],
        );
      default:
        return (
          transform: 'translate(${_n(-rect[0])},${_n(rect[3])}) scale(1,-1)',
          width: rect[2] - rect[0],
          height: rect[3] - rect[1],
        );
    }
  }

  int get _rotation => (data['rotation'] as num? ?? 0).toInt();

  @override
  web.HTMLElement render() {
    container.classList.add(containerClassName);

    // Create an invisible polyline with the same points that acts as the
    // trigger for the popup.
    final rect = _doubles(data['rect'])!;
    final inkLists = data['inkLists'] as List? ?? const [];
    final borderStyle = data['borderStyle'];
    final borderWidth =
        borderStyle is Map ? _number(borderStyle['width']) : 0.0;
    final (:transform, :width, :height) = _getTransform(_rotation, rect);

    final svg = svgFactory.create(width, height, skipDimensions: true);
    final g = _polylinesGroupElement = svgFactory.createElement('svg:g');
    svg.append(g);
    // Ensure that the 'stroke-width' is always non-zero, since otherwise it
    // won't be possible to open/close the popup (note e.g. issue 11122).
    g.setAttribute('stroke-width', _n(borderWidth == 0 ? 1 : borderWidth));
    g.setAttribute('stroke-linecap', 'round');
    g.setAttribute('stroke-linejoin', 'round');
    g.setAttribute('stroke-miterlimit', '10');
    g.setAttribute('stroke', 'transparent');
    g.setAttribute('fill', 'transparent');
    g.setAttribute('transform', transform);

    for (var i = 0, ii = inkLists.length; i < ii; i++) {
      final polyline = svgFactory.createElement(svgElementName);
      _polylines.add(polyline);
      polyline.setAttribute(
        'points',
        (_doubles(inkLists[i]) ?? const <double>[]).map(_n).join(','),
      );
      g.append(polyline);
    }

    if (data['popupRef'] == null && hasPopupData) {
      hasOwnCommentButton = true;
      _createPopup();
    }

    container.append(svg);
    _editOnDoubleClick();

    return container;
  }

  /// [thickness] and [points] (one list of coordinates per ink list) are the
  /// edited values of the ink editor.
  @override
  void updateEditedInk({
    List<double>? rect,
    double? thickness,
    List<List<double>>? points,
    EditorCommentData? popup,
  }) =>
      updateEdited(
        rect: rect,
        thickness: thickness,
        points: points,
        popup: popup,
      );

  @override
  void updateEdited({
    List<double>? rect,
    EditorCommentData? popup,
    bool deleted = false,
    double? thickness,
    List<List<num>>? points,
  }) {
    super.updateEdited(rect: rect, popup: popup, deleted: deleted);
    final g = _polylinesGroupElement;
    if (g == null) {
      return;
    }
    if (thickness != null && thickness >= 0) {
      g.setAttribute('stroke-width', _n(thickness == 0 ? 1 : thickness));
    }
    if (points != null) {
      for (var i = 0, ii = _polylines.length;
          i < ii && i < points.length;
          i++) {
        _polylines[i].setAttribute('points', points[i].map(_n).join(','));
      }
    }
    if (rect != null) {
      final (:transform, :width, :height) = _getTransform(_rotation, rect);
      final root = g.parentElement;
      root?.setAttribute('viewBox', '0 0 ${_n(width)} ${_n(height)}');
      g.setAttribute('transform', transform);
    }
  }

  @override
  List<web.Element> getElementsToTriggerPopup() => _polylines;

  @override
  void addHighlightArea() {
    container.classList.add('highlightArea');
  }
}

/// Base class of the text markup annotations (upstream duplicates this
/// logic in every class).
abstract class _TextMarkupAnnotationElement extends AnnotationElement {
  _TextMarkupAnnotationElement(super.parameters)
      : super(
          isRenderable: true,
          ignoreBorder: true,
          createQuadrilaterals: true,
        );

  void _renderMarkup(String className, String? overlaidTag) {
    if (data['popupRef'] == null && hasPopupData) {
      hasOwnCommentButton = true;
      _createPopup();
    }

    container.classList.add(className);
    if (overlaidTag == 'mark') {
      _editOnDoubleClick();
    }

    final overlaidText = data['overlaidText'];
    if (overlaidTag != null && overlaidText is String && overlaidText != '') {
      final element = web.document.createElement(overlaidTag);
      element.classList.add('overlaidText');
      element.textContent = overlaidText;
      container.append(element);
    }
  }
}

class HighlightAnnotationElement extends _TextMarkupAnnotationElement {
  HighlightAnnotationElement(super.parameters) {
    annotationEditorType = AnnotationEditorType.highlight;
  }

  @override
  web.HTMLElement render() {
    _renderMarkup('highlightAnnotation', 'mark');
    return container;
  }
}

class UnderlineAnnotationElement extends _TextMarkupAnnotationElement {
  UnderlineAnnotationElement(super.parameters);

  @override
  web.HTMLElement render() {
    _renderMarkup('underlineAnnotation', 'u');
    return container;
  }
}

class SquigglyAnnotationElement extends _TextMarkupAnnotationElement {
  SquigglyAnnotationElement(super.parameters);

  @override
  web.HTMLElement render() {
    _renderMarkup('squigglyAnnotation', 'u');
    return container;
  }
}

class StrikeOutAnnotationElement extends _TextMarkupAnnotationElement {
  StrikeOutAnnotationElement(super.parameters);

  @override
  web.HTMLElement render() {
    _renderMarkup('strikeoutAnnotation', 's');
    return container;
  }
}

class StampAnnotationElement extends AnnotationElement
    implements EditableCanvasAnnotation {
  StampAnnotationElement(super.parameters)
      : super(isRenderable: true, ignoreBorder: true) {
    annotationEditorType = AnnotationEditorType.stamp;
  }

  @override
  web.HTMLElement render() {
    container.classList.add('stampAnnotation');
    container.setAttribute('role', 'img');

    if (data['popupRef'] == null && hasPopupData) {
      hasOwnCommentButton = true;
      _createPopup();
    }
    _editOnDoubleClick();

    return container;
  }
}

class FileAttachmentAnnotationElement extends AnnotationElement {
  FileAttachmentAnnotationElement(super.parameters)
      : super(isRenderable: true) {
    final file = data['file'] is Map
        ? Map<String, dynamic>.from(data['file'] as Map)
        : <String, dynamic>{};
    filename = file['filename'] as String? ?? '';
    content = file['content'] as Uint8List?;

    linkService.eventBus?.dispatch('fileattachmentannotation', {
      'source': this,
      ...file,
    });
  }

  web.HTMLElement? _trigger;

  late final String filename;

  late final Uint8List? content;

  @override
  web.HTMLElement render() {
    container.classList.add('fileAttachmentAnnotation');

    final container_ = container;
    final web.HTMLElement trigger;
    final fillAlpha = data['fillAlpha'];
    if (data['hasAppearance'] == true || fillAlpha == 0) {
      trigger = web.document.createElement('div') as web.HTMLDivElement;
    } else {
      // Unfortunately it seems that it's not clearly specified exactly what
      // names are actually valid, since Table 184 contains:
      //   Conforming readers shall provide predefined icon appearances for at
      //   least the following standard names: GraphPushPin, PaperclipTag.
      //   Additional names may be supported as well. Default value: PushPin.
      final name = data['name'] as String? ?? '';
      final image = web.document.createElement('img') as web.HTMLImageElement;
      image.src = '${imageResourcesPath}annotation-'
          '${RegExp('paperclip', caseSensitive: false).hasMatch(name) ? //
              'paperclip' : 'pushpin'}.svg';
      trigger = image;

      if (fillAlpha is num && fillAlpha != 0 && fillAlpha < 1) {
        trigger.setAttribute(
          'style',
          'filter: opacity(${(fillAlpha * 100).round()}%);',
        );
      }
    }
    _addListener(trigger, 'dblclick', (_) => _download());
    _trigger = trigger;

    final isMac = EditorFeatureTest.isMac;
    _addListener(container_, 'keydown', (event) {
      final evt = event as web.KeyboardEvent;
      if (evt.key == 'Enter' && (isMac ? evt.metaKey : evt.ctrlKey)) {
        _download();
      }
    });

    if (data['popupRef'] == null && hasPopupData) {
      hasOwnCommentButton = true;
      _createPopup();
    } else {
      trigger.classList.add('popupTriggerArea');
    }

    container_.append(trigger);
    return container_;
  }

  @override
  List<web.Element> getElementsToTriggerPopup() =>
      [if (_trigger != null) _trigger!];

  @override
  void addHighlightArea() {
    container.classList.add('highlightArea');
  }

  /// Download the file attachment associated with this annotation.
  void _download() {
    final content = this.content;
    if (content != null) {
      downloadManager?.openOrDownloadData(content, filename);
    }
  }
}

// ---------------------------------------------------------------------------
// Annotation layer.
// ---------------------------------------------------------------------------

/// Parameters of [AnnotationLayer.render].
class AnnotationLayerParameters {
  const AnnotationLayerParameters({
    required this.annotations,
    this.downloadManager,
    this.imageResourcesPath = '',
    this.renderForms = true,
    this.enableComment = false,
    this.enableScripting = false,
    this.hasJSActions = false,
    this.fieldObjects,
  });

  /// The data from `PDFPageProxy.getAnnotations()`.
  final List<Map<String, dynamic>> annotations;
  final AnnotationDownloadManager? downloadManager;

  /// Path for image resources, mainly for annotation icons. Include trailing
  /// slash.
  final String imageResourcesPath;
  final bool renderForms;
  final bool enableComment;

  /// Enable embedded script execution.
  final bool enableScripting;

  /// Some fields have JS actions.
  final bool hasJSActions;

  /// `PDFDocumentProxy.getFieldObjects()`.
  final Map<String, List<Map<String, dynamic>>>? fieldObjects;
}

/// Manage the layer containing all the annotations.
class AnnotationLayer implements EditorAnnotationLayer {
  AnnotationLayer({
    required this.div,
    required this.viewport,
    this.page,
    AnnotationAccessibilityManager? accessibilityManager,
    Map<String, web.HTMLCanvasElement>? annotationCanvasMap,
    AnnotationEditorUIManager? annotationEditorUIManager,
    EditorStructTreeLayer? structTreeLayer,
    AnnotationCommentManager? commentManager,
    AnnotationLinkService? linkService,
    AnnotationStorage? annotationStorage,
  })  : _accessibilityManager = accessibilityManager,
        _annotationCanvasMap = annotationCanvasMap,
        _annotationEditorUIManager = annotationEditorUIManager,
        _structTreeLayer = structTreeLayer,
        commentManager = commentManager,
        linkService = linkService ?? SimpleAnnotationLinkService(),
        annotationStorage = annotationStorage ?? AnnotationStorage();

  final AnnotationAccessibilityManager? _accessibilityManager;

  final Map<String, web.HTMLCanvasElement>? _annotationCanvasMap;

  final Map<String, AnnotationElement> _editableAnnotations = {};

  final EditorStructTreeLayer? _structTreeLayer;

  final List<AnnotationElement> _elements = [];

  bool _hasAriaAttributesFromStructTree = false;

  final AnnotationEditorUIManager? _annotationEditorUIManager;

  final web.HTMLDivElement div;

  /// The page; when `null`, the page view is taken from [viewport].
  final PDFPageProxy? page;

  PageViewport viewport;

  int zIndex = 0;

  final AnnotationCommentManager? commentManager;

  final AnnotationLinkService linkService;

  final AnnotationStorage annotationStorage;

  /// The page view (`page.view`).
  List<num> get pageView => page?.view ?? viewport.viewBox;

  /// The rendered annotation elements (popups excluded).
  List<AnnotationElement> get elements => List.unmodifiable(_elements);

  bool hasEditableAnnotations() => _editableAnnotations.isNotEmpty;

  /// Render a new annotation layer with all annotation elements.
  Future<void> render(AnnotationLayerParameters params) async {
    final annotations = params.annotations;
    final layer = div;
    setLayerDimensions(layer, viewport: viewport);

    final popupToElements = <String, List<AnnotationElement>>{};
    final popupAnnotations = <Map<String, dynamic>>[];
    AnnotationElementParameters elementParams(
      Map<String, dynamic> data, [
      List<AnnotationElement>? elements,
    ]) =>
        AnnotationElementParameters(
          data: data,
          layer: layer,
          linkService: linkService,
          downloadManager: params.downloadManager,
          imageResourcesPath: params.imageResourcesPath,
          renderForms: params.renderForms,
          annotationStorage: annotationStorage,
          enableComment: params.enableComment,
          enableScripting: params.enableScripting,
          hasJSActions: params.hasJSActions,
          fieldObjects: params.fieldObjects,
          parent: this,
          elements: elements,
        );

    for (final data in annotations) {
      if (data['noHTML'] == true) {
        continue;
      }
      final isPopupAnnotation = data['annotationType'] == AnnotationType.popup;
      List<AnnotationElement>? elements;
      if (!isPopupAnnotation) {
        final rect = _doubles(data['rect']);
        if (rect == null || rect[2] == rect[0] || rect[3] == rect[1]) {
          continue; // Ignore empty annotations.
        }
      } else {
        elements = popupToElements[data['id']];
        if (elements == null) {
          // Ignore popup annotations without a corresponding annotation.
          continue;
        }
        if (commentManager == null) {
          popupAnnotations.add(data);
          continue;
        }
      }
      final element =
          AnnotationElementFactory.create(elementParams(data, elements));

      if (!element.isRenderable) {
        continue;
      }

      if (!isPopupAnnotation) {
        _elements.add(element);

        final popupRef = data['popupRef'];
        if (popupRef is String) {
          (popupToElements[popupRef] ??= []).add(element);
        }
      }

      final rendered = element.render();
      if (data['hidden'] == true) {
        rendered.style.visibility = 'hidden';
      }

      if (element._isEditable) {
        _editableAnnotations[element.data['id'] as String] = element;
        _annotationEditorUIManager?.renderAnnotationElement(element);
      }
    }

    await _addElementsToDOM();

    for (final data in popupAnnotations) {
      final elements = popupToElements[data['id']]!;
      final element =
          AnnotationElementFactory.create(elementParams(data, elements));
      if (!element.isRenderable) {
        continue;
      }
      final rendered = element.render();
      element.contentElement!.id = '$annotationPrefix${data['id']}';
      if (data['hidden'] == true) {
        rendered.style.visibility = 'hidden';
      }
      elements.last.container.after(rendered);
    }

    _setAnnotationCanvasMap();
  }

  Future<void> _addElementsToDOM() async {
    if (_elements.isEmpty) {
      return;
    }
    // Clear the existing annotations in order to make sure comment buttons
    // don't have a parent any longer.
    div.textContent = '';

    final promises = <Future<void>>[];
    if (!_hasAriaAttributesFromStructTree) {
      _hasAriaAttributesFromStructTree = true;
      for (final element in _elements) {
        final contentElement = element.contentElement!;
        final annotationId =
            contentElement.id = '$annotationPrefix${element.data['id']}';
        final structTreeLayer = _structTreeLayer;
        if (structTreeLayer != null) {
          promises.add(
            structTreeLayer
                .getAriaAttributes(annotationId)
                .then((ariaAttributes) {
              if (ariaAttributes != null) {
                for (final MapEntry(:key, :value) in ariaAttributes.entries) {
                  contentElement.setAttribute(key, value);
                }
              }
            }),
          );
        }
      }
    }
    _stableSort<AnnotationElement>(_elements, (first, second) {
      final [a0, a1, a2, a3] = _doubles(first.data['rect'])!;
      final [b0, b1, b2, b3] = _doubles(second.data['rect'])!;
      // We are in page coordinates, which has the origin at the
      // bottom left.
      if (a0 == a2 && a1 == a3) {
        return 1;
      }

      if (b0 == b2 && b1 == b3) {
        return -1;
      }

      final top1 = a3;
      final bot1 = a1;
      final mid1 = (a1 + a3) / 2;

      final top2 = b3;
      final bot2 = b1;
      final mid2 = (b1 + b3) / 2;

      if (mid1 >= top2 && mid2 <= bot1) {
        return -1;
      }

      if (mid2 >= top1 && mid1 <= bot2) {
        return 1;
      }

      final centerX1 = (a0 + a2) / 2;
      final centerX2 = (b0 + b2) / 2;

      return (centerX1 - centerX2).sign.toInt();
    });

    final fragment = web.document.createDocumentFragment();
    for (final element in _elements) {
      final container = element.containerOrNull;
      if (container == null) {
        continue;
      }
      fragment.append(container);
      if (commentManager != null) {
        (element.extraPopupElement?.popup ?? element.popup)
            ?.renderCommentButton();
      } else if (element.extraPopupElement != null) {
        fragment.append(element.extraPopupElement!.render());
      }
    }
    div.append(fragment);
    await Future.wait(promises);
    final accessibilityManager = _accessibilityManager;
    if (accessibilityManager != null) {
      for (final element in _elements) {
        final contentElement = element.contentElement;
        if (contentElement != null) {
          accessibilityManager.addPointerInTextLayer(
            contentElement,
            isRemovable: false,
          );
        }
      }
    }
  }

  /// Add link annotations to the annotation layer.
  Future<void> addLinkAnnotations(
    List<Map<String, dynamic>> annotations,
  ) async {
    for (final data in annotations) {
      data['borderStyle'] ??= _defaultBorderStyle;

      final element = AnnotationElementFactory.create(
        AnnotationElementParameters(
          data: data,
          layer: div,
          linkService: linkService,
          parent: this,
        ),
      );

      if (!element.isRenderable) {
        continue;
      }
      element.render();
      element.contentElement!.id = '$annotationPrefix${data['id']}';
      _elements.add(element);
    }
    await _addElementsToDOM();
  }

  /// Update the annotation elements on existing annotation layer.
  void update({required PageViewport viewport}) {
    final layer = div;
    this.viewport = viewport;
    setLayerDimensions(layer, rotation: viewport.rotation);

    _setAnnotationCanvasMap();
    layer.hidden = false.toJS;
  }

  void _setAnnotationCanvasMap() {
    final annotationCanvasMap = _annotationCanvasMap;
    if (annotationCanvasMap == null) {
      return;
    }
    final layer = div;
    for (final MapEntry(key: id, value: canvas)
        in annotationCanvasMap.entries) {
      final element = layer.querySelector('[data-annotation-id="$id"]');
      if (element == null) {
        continue;
      }

      canvas.className = 'annotationContent';
      final firstChild = element.firstChild;
      if (firstChild == null) {
        element.append(canvas);
      } else if (firstChild.nodeName == 'CANVAS') {
        (firstChild as web.Element).replaceWith(canvas);
      } else if (!(firstChild as web.Element)
          .classList
          .contains('annotationContent')) {
        firstChild.before(canvas);
      } else {
        firstChild.after(canvas);
      }

      final editableAnnotation = _editableAnnotations[id];
      if (editableAnnotation == null) {
        continue;
      }
      if (editableAnnotation.hasNoCanvas) {
        // The canvas wasn't available when the annotation was created.
        _annotationEditorUIManager?.setMissingCanvas(id, element.id, canvas);
        editableAnnotation.hasNoCanvas = false;
      } else {
        editableAnnotation.canvas = canvas;
      }
    }
    annotationCanvasMap.clear();
  }

  @override
  Iterable<AnnotationElement> getEditableAnnotations() =>
      _editableAnnotations.values;

  @override
  AnnotationElement? getEditableAnnotation(String id) =>
      _editableAnnotations[id];

  @override
  EditorAnnotationElement addFakeAnnotation(AnnotationEditor editor) {
    final element = EditorAnnotationElement(
      AnnotationElementParameters(
        data: <String, dynamic>{
          'id': editor.id,
          'rect': editor.getPDFRect(),
          'rotation': editor.rotation,
        },
        editor: editor,
        layer: div,
        parent: this,
        enableComment: commentManager != null,
        linkService: linkService,
        annotationStorage: annotationStorage,
      ),
    );
    element.render();
    element.contentElement!.id = '$annotationPrefix${editor.id}';
    element.createOrUpdatePopup();
    _elements.add(element);
    return element;
  }

  void removeAnnotation(String id) {
    final index = _elements.indexWhere((el) => el.data['id'] == id);
    if (index < 0) {
      return;
    }
    final element = _elements.removeAt(index);
    final contentElement = element.contentElement;
    if (contentElement != null) {
      _accessibilityManager?.removePointerInTextLayer(contentElement);
    }
  }

  @override
  void updateFakeAnnotations(List<AnnotationEditor> editors) {
    if (editors.isEmpty) {
      return;
    }
    for (final editor in editors) {
      editor.updateFakeAnnotationElement(this);
    }
    unawaited(_addElementsToDOM());
  }

  @override
  void togglePointerEvents([bool enabled = false]) {
    div.classList.toggle('disabled', !enabled);
  }

  static Map<String, dynamic> get _defaultBorderStyle => <String, dynamic>{
        'width': 1,
        'rawWidth': 1,
        'style': AnnotationBorderStyleType.solid,
        'dashArray': const [3],
        'horizontalCornerRadius': 0,
        'verticalCornerRadius': 0,
      };
}
