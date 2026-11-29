// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/editor.js`.
///
/// ## Plugging concrete editors in
///
/// JavaScript uses the editor *classes* themselves (static members such as
/// `_type`, `_editorType`, `initialize`, `deserialize`, `updateDefaultParams`,
/// `isHandlingMimeForPasting`, `paste`, `startDrawing`, ...). Dart has no
/// class objects with polymorphic statics, so each concrete editor provides:
///
/// 1. a subclass of [AnnotationEditor] overriding [AnnotationEditor.editorType]
///    (upstream `_type`, e.g. `"freetext"`) and [AnnotationEditor.mode]
///    (upstream `_editorType`, e.g. `AnnotationEditorType.freetext`), plus the
///    instance hooks it needs (`render`, `serialize`, `isEmpty`, `rebuild`,
///    `updateParams`, `propertiesToUpdate`, `toolbarButtons`, ...);
/// 2. a singleton subclass of [AnnotationEditorClass] holding the
///    "static" behaviour, whose [AnnotationEditorClass.create] builds the
///    editor and whose [AnnotationEditorClass.deserialize] /
///    [AnnotationEditorClass.deserializeAnnotationElement] rebuild it.
///
/// The singleton is registered with
/// `AnnotationEditorLayer.registerEditorType(...)` (see
/// `annotation_editor_layer.dart`) before the first layer is created; the
/// upstream order is FreeText, Ink, Stamp, Highlight, Signature.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:web/web.dart' as web;

import '../../shared/math_clamp.dart';
import '../../shared/util.dart';
import '../annotation_storage.dart';
import '../touch_manager.dart';
import 'alt_text.dart';
import 'annotation_editor_layer.dart';
import 'comment.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'toolbar.dart';
import 'tools.dart';

/// Parameters used to build an editor (`AnnotationEditorParameters`).
///
/// Upstream spreads arbitrary extra properties into the parameters object
/// (e.g. `boxes`, `methodOfCreation`, `bitmapUrl`, ...); they're available in
/// [extra] for the concrete editors.
class AnnotationEditorParameters {
  /// The global manager.
  final AnnotationEditorUIManager uiManager;

  /// The layer containing this editor.
  final AnnotationEditorLayer parent;

  /// Editor id.
  final String id;

  /// x-coordinate (in the parent, screen units).
  final double x;

  /// y-coordinate (in the parent, screen units).
  final double y;

  /// The CSS class name of the editor div (set by the concrete editors).
  final String? name;

  final bool? isCentered;

  final String? annotationElementId;

  final DateTime? creationDate;

  final DateTime? modificationDate;

  final Map<String, Object?> extra;

  const AnnotationEditorParameters({
    required this.uiManager,
    required this.parent,
    required this.id,
    this.x = 0,
    this.y = 0,
    this.name,
    this.isCentered,
    this.annotationElementId,
    this.creationDate,
    this.modificationDate,
    this.extra = const {},
  });

  AnnotationEditorParameters copyWith({String? name}) =>
      AnnotationEditorParameters(
        uiManager: uiManager,
        parent: parent,
        id: id,
        x: x,
        y: y,
        name: name ?? this.name,
        isCentered: isCentered,
        annotationElementId: annotationElementId,
        creationDate: creationDate,
        modificationDate: modificationDate,
        extra: extra,
      );
}

/// The class-level ("static") behaviour of a concrete editor type.
///
/// See the library documentation for the plug-in contract.
abstract class AnnotationEditorClass {
  const AnnotationEditorClass();

  /// Upstream `static _type` (e.g. `"freetext"`, `"ink"`, `"highlight"`).
  String get type;

  /// Upstream `static _editorType` (an `AnnotationEditorType` value).
  int get editorType;

  /// Build a new editor of this type (upstream
  /// `new editorType.prototype.constructor(params)`).
  AnnotationEditor create(AnnotationEditorParameters params);

  /// Initialize the l10n stuff for this type of editor.
  ///
  /// Overrides must call `super.initialize`.
  void initialize(EditorL10n? l10n, AnnotationEditorUIManager uiManager) {
    AnnotationEditor.initialize(l10n, uiManager);
  }

  /// Update the default parameters for this type of editor.
  void updateDefaultParams(int type, Object? value) {}

  /// Get the default properties to set in the UI for this type of editor.
  List<MapEntry<int, Object?>> get defaultPropertiesToUpdate => const [];

  /// Check if this kind of editor is able to handle the given mime type for
  /// pasting.
  bool isHandlingMimeForPasting(String mime) => false;

  /// Extract the data from the clipboard item and delegate the creation of the
  /// editor to the parent.
  void paste(web.DataTransferItem item, AnnotationEditorLayer parent) {
    unreachable('Not implemented');
  }

  bool canCreateNewEmptyEditor() => true;

  /// Upstream `static computeTelemetryFinalData(data)`: [data] maps each
  /// telemetry key (of [AnnotationEditor.telemetryFinalData]) to the number of
  /// occurrences of each value.
  Map<String, Object?>? computeTelemetryFinalData(
    Map<String, Map<Object?, int>> data,
  ) =>
      null;

  /// Upstream `static get isDrawer` (the `DrawingEditor` subclasses).
  bool get isDrawer => false;

  /// Upstream `static get supportMultipleDrawings`.
  bool get supportMultipleDrawings => false;

  /// Drawing editors: start a drawing session on [parent].
  void startDrawing(
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
    bool isLongPress,
    web.PointerEvent event,
  ) {}

  /// Drawing editors: end the current drawing session.
  AnnotationEditor? endDrawing(bool isAborted) => null;

  /// Drawing editors: the scale changed while drawing.
  void onScaleChangingWhenDrawing(AnnotationEditorLayer parent) {}

  /// Highlight editor only (`HighlightEditor.startHighlighting`).
  void startHighlighting(
    AnnotationEditorLayer parent,
    bool isLTR, {
    required web.Element target,
    required double x,
    required double y,
  }) {}

  /// Deserialize the editor.
  /// The result of the deserialization is a new editor.
  ///
  /// The default implementation mirrors upstream's
  /// `AnnotationEditor.deserialize`; overrides typically call
  /// `super.deserialize` and then read their own properties.
  Future<AnnotationEditor?> deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) async {
    final editor = create(
      AnnotationEditorParameters(
        parent: parent,
        id: uiManager.getId(),
        uiManager: uiManager,
        annotationElementId: data['annotationElementId'] as String?,
        creationDate: _toDate(data['creationDate']),
        modificationDate: _toDate(data['modificationDate']),
      ),
    );
    editor.applySerializedData(data);
    return editor;
  }

  /// Build an editor from an existing annotation of the annotation layer.
  ///
  /// Upstream's `deserialize` receives the `AnnotationElement` itself and
  /// each concrete editor converts it (`data instanceof
  /// FreeTextAnnotationElement`, ...). Returns `null` when not supported.
  Future<AnnotationEditor?> deserializeAnnotationElement(
    EditableAnnotation annotation,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) async =>
      null;

  static DateTime? _toDate(Object? value) {
    if (value is DateTime) {
      return value;
    }
    if (value is String) {
      return DateTime.tryParse(value);
    }
    return null;
  }
}

class _SavedDimensions {
  final double savedX;
  final double savedY;
  final double savedWidth;
  final double savedHeight;

  const _SavedDimensions(
    this.savedX,
    this.savedY,
    this.savedWidth,
    this.savedHeight,
  );
}

/// Base class for editors.
///
/// Naming: upstream's "protected" `_`-prefixed members are public here
/// without the underscore (`_uiManager` → [uiManager], `_isDraggable` →
/// [isDraggable], `_onResized` → [onResized], ...).
abstract class AnnotationEditor implements AnnotationStorageEditor {
  AltTextData? _accessibilityData;

  List<web.HTMLElement>? _allResizerDivs;

  AltText? _altText;

  Comment? _comment;

  web.HTMLElement? _commentStandaloneButton;

  bool _disabled = false;

  int? _dragPointerId;

  String _dragPointerType = '';

  web.HTMLDivElement? _resizersDiv;

  List<double>? _lastPointerCoords;

  _SavedDimensions? _savedDimensions;

  FakeAnnotationElement? _fakeAnnotation;

  web.AbortController? _focusAC;

  String _focusedResizerName = '';

  bool _hasBeenClicked = false;

  List<double>? _initialRect;

  bool _isEditing = false;

  bool _isInEditMode = false;

  bool _isResizerEnabledForKeyboard = false;

  Timer? _moveInDOMTimeout;

  double _prevDragX = 0;

  double _prevDragY = 0;

  Map<String, Timer>? _telemetryTimeouts;

  TouchManager? _touchManager;

  bool isSelected = false;

  /// Upstream `_isCopy`.
  bool isCopy = false;

  /// Upstream `_editToolbar`.
  EditorToolbar? editToolbar;

  /// Upstream `_initialOptions`.
  final Map<String, Object?> initialOptions = {};

  /// Upstream `_initialData`.
  Map<String, Object?>? initialData;

  /// Upstream `_isVisible`.
  bool isVisible = true;

  /// Upstream `_uiManager`.
  final AnnotationEditorUIManager uiManager;

  /// Upstream `_focusEventsAllowed`.
  bool focusEventsAllowed = true;

  /// Upstream `static _l10n`.
  static EditorL10n? l10n;

  /// Upstream `static _l10nResizer`.
  static const Map<String, String> l10nResizer = {
    'topLeft': 'pdfjs-editor-resizer-top-left',
    'topMiddle': 'pdfjs-editor-resizer-top-middle',
    'topRight': 'pdfjs-editor-resizer-top-right',
    'middleRight': 'pdfjs-editor-resizer-middle-right',
    'bottomRight': 'pdfjs-editor-resizer-bottom-right',
    'bottomMiddle': 'pdfjs-editor-resizer-bottom-middle',
    'bottomLeft': 'pdfjs-editor-resizer-bottom-left',
    'middleLeft': 'pdfjs-editor-resizer-middle-left',
  };

  bool _isDraggable = false;

  final int _zIndex = AnnotationEditor.zIndexCounter++;

  /// Upstream `static _borderLineWidth`.
  static double borderLineWidth = -1;

  /// Upstream `static _colorManager`.
  static final ColorManager colorManager = ColorManager();

  /// Upstream `static _zIndex`.
  static int zIndexCounter = 1;

  /// Time to wait before sending the telemetry data.
  /// We wait a bit to avoid sending too many requests when changing something
  /// like the thickness of a line.
  static Duration telemetryTimeout = const Duration(milliseconds: 1000);

  static KeyboardManager<AnnotationEditor>? _resizerKeyboardManagerInstance;

  static KeyboardManager<AnnotationEditor> get resizerKeyboardManager =>
      _resizerKeyboardManagerInstance ??= _createResizerKeyboardManager();

  static KeyboardManager<AnnotationEditor> _createResizerKeyboardManager() {
    KeyboardCallback<AnnotationEditor> resize(double x, double y) =>
        (self, _) => self.resizeWithKeyboard(x, y);
    const small = AnnotationEditorUIManager.translateSmall;
    const big = AnnotationEditorUIManager.translateBig;

    return KeyboardManager<AnnotationEditor>([
      KeyboardShortcut(['ArrowLeft', 'mac+ArrowLeft'], resize(-small, 0)),
      KeyboardShortcut(
        ['ctrl+ArrowLeft', 'mac+shift+ArrowLeft'],
        resize(-big, 0),
      ),
      KeyboardShortcut(['ArrowRight', 'mac+ArrowRight'], resize(small, 0)),
      KeyboardShortcut(
        ['ctrl+ArrowRight', 'mac+shift+ArrowRight'],
        resize(big, 0),
      ),
      KeyboardShortcut(['ArrowUp', 'mac+ArrowUp'], resize(0, -small)),
      KeyboardShortcut(['ctrl+ArrowUp', 'mac+shift+ArrowUp'], resize(0, -big)),
      KeyboardShortcut(['ArrowDown', 'mac+ArrowDown'], resize(0, small)),
      KeyboardShortcut(
        ['ctrl+ArrowDown', 'mac+shift+ArrowDown'],
        resize(0, big),
      ),
      KeyboardShortcut(
        ['Escape', 'mac+Escape'],
        (self, _) => self.stopResizingWithKeyboard(),
      ),
    ]);
  }

  AnnotationEditorLayer? parent;

  final String id;

  double width = 0;

  double height = 0;

  int pageIndex;

  final String? name;

  web.HTMLDivElement? div;

  @override
  String? annotationElementId;

  /// Upstream `_willKeepAspectRatio`.
  bool willKeepAspectRatio = false;

  /// Upstream `_structTreeParentId`.
  String? structTreeParentId;

  DateTime creationDate;

  DateTime? modificationDate;

  bool canAddComment = true;

  int rotation;

  int pageRotation;

  List<double> pageDimensions;

  List<double> pageTranslation;

  double x = 0;

  double y = 0;

  bool isAttachedToDOM = false;

  bool deleted = false;

  /// Set on editors created from a cloned page (upstream `isClone` expando).
  bool isClone = false;

  /// The editor color (hex string), when the editor has one.
  String? color;

  /// The editor opacity, when the editor has one.
  double? opacity;

  AnnotationEditor(AnnotationEditorParameters parameters)
      : parent = parameters.parent,
        id = parameters.id,
        pageIndex = parameters.parent.pageIndex,
        name = parameters.name,
        uiManager = parameters.uiManager,
        annotationElementId = parameters.annotationElementId,
        creationDate = parameters.creationDate ?? DateTime.now(),
        modificationDate = parameters.modificationDate,
        rotation = parameters.parent.viewport.rotation,
        pageRotation = 0,
        pageDimensions = const [0, 0],
        pageTranslation = const [0, 0] {
    initialOptions['isCentered'] = parameters.isCentered;

    final viewport = parameters.parent.viewport;
    final rawDims = viewport.rawDims;

    rotation = viewport.rotation;
    pageRotation = (360 + rotation - uiManager.viewParameters.rotation) % 360;
    pageDimensions = [rawDims.pageWidth, rawDims.pageHeight];
    pageTranslation = [rawDims.pageX, rawDims.pageY];

    final [width, height] = parentDimensions;
    x = parameters.x / width;
    y = parameters.y / height;

    isAttachedToDOM = false;
    deleted = false;
  }

  void updatePageIndex(int newPageIndex) {
    pageIndex = newPageIndex;
  }

  /// Upstream `static _type` (e.g. `"freetext"`).
  @override
  String get editorType;

  /// Upstream `static _editorType` (an `AnnotationEditorType` value).
  int get mode;

  /// The color parameter type used by [BasicColorPicker]
  /// (e.g. `AnnotationEditorParamsType.inkColor`).
  int? get colorType => null;

  /// The l10n id set on the editor div.
  String? get defaultL10nId => null;

  /// Upstream `static get _defaultLineColor`.
  static String get defaultLineColor =>
      _defaultLineColor ??= colorManager.getHexCode('CanvasText');

  static String? _defaultLineColor;

  static void deleteAnnotationElement(AnnotationEditor editor) {
    final fakeEditor = FakeEditor(
      AnnotationEditorParameters(
        id: editor.uiManager.getId(),
        parent: editor.parent!,
        uiManager: editor.uiManager,
      ),
    );
    fakeEditor.annotationElementId = editor.annotationElementId;
    fakeEditor.deleted = true;
    fakeEditor.uiManager.addToAnnotationStorage(fakeEditor);
  }

  /// Initialize the l10n stuff for this type of editor.
  static void initialize(
    EditorL10n? l10n,
    AnnotationEditorUIManager uiManager,
  ) {
    AnnotationEditor.l10n ??= l10n;

    if (AnnotationEditor.borderLineWidth != -1) {
      return;
    }
    final style = web.window.getComputedStyle(web.document.documentElement!);
    AnnotationEditor.borderLineWidth = double.tryParse(style
            .getPropertyValue('--outline-width')
            .trim()
            .replaceAll(RegExp(r'[a-z%]+$'), '')) ??
        0;
  }

  /// Get the properties to update in the UI for this editor.
  List<MapEntry<int, Object?>> get propertiesToUpdate => const [];

  /// Upstream `_isDraggable`.
  bool get isDraggable => _isDraggable;

  set isDraggable(bool value) {
    _isDraggable = value;
    div?.classList.toggle('draggable', value);
  }

  String get uid => annotationElementId ?? id;

  /// Returns true if the editor handles the Enter key itself.
  bool get isEnterHandled => true;

  void center() {
    final [pageWidth, pageHeight] = pageDimensions;
    switch (parentRotation) {
      case 90:
        x -= (height * pageHeight) / (pageWidth * 2);
        y += (width * pageWidth) / (pageHeight * 2);
      case 180:
        x += width / 2;
        y += height / 2;
      case 270:
        x += (height * pageHeight) / (pageWidth * 2);
        y -= (width * pageWidth) / (pageHeight * 2);
      default:
        x -= width / 2;
        y -= height / 2;
    }
    fixAndSetPosition();
  }

  /// Add some commands into the CommandManager (undo/redo stuff).
  void addCommands({
    required void Function() cmd,
    required void Function() undo,
    void Function()? post,
    bool mustExec = false,
    Object? type,
    bool overwriteIfSameType = false,
    bool keepUndo = false,
  }) {
    uiManager.addCommands(
      cmd: cmd,
      undo: undo,
      post: post,
      mustExec: mustExec,
      type: type,
      overwriteIfSameType: overwriteIfSameType,
      keepUndo: keepUndo,
    );
  }

  AnnotationEditorLayer? get currentLayer => uiManager.currentLayer;

  /// This editor will be behind the others.
  void setInBackground() {
    div!.style.zIndex = '0';
  }

  /// This editor will be in the foreground.
  void setInForeground() {
    div!.style.zIndex = '$_zIndex';
  }

  void setParent(AnnotationEditorLayer? parent) {
    if (parent != null) {
      pageIndex = parent.pageIndex;
      pageDimensions = parent.pageDimensions;
    } else {
      // The editor is being removed from the DOM, so we need to stop resizing.
      _stopResizing();

      // Remove the fake annotation in the annotation layer.
      _fakeAnnotation?.remove();
      _fakeAnnotation = null;
    }
    this.parent = parent;
  }

  /// onfocus callback.
  void focusin(web.FocusEvent event) {
    if (!focusEventsAllowed) {
      return;
    }
    if (!_hasBeenClicked) {
      parent?.setSelected(this);
    } else {
      _hasBeenClicked = false;
    }
  }

  /// onblur callback.
  void focusout(web.FocusEvent event) {
    if (!focusEventsAllowed) {
      return;
    }

    if (!isAttachedToDOM) {
      return;
    }

    // In case of focusout, the relatedTarget is the element which
    // is grabbing the focus.
    // So if the related target is an element under the div for this
    // editor, then the editor isn't unactive.
    final target = event.relatedTarget;
    if (target != null &&
        target.isA<web.Element>() &&
        (target as web.Element).closest('#$id') != null) {
      return;
    }

    event.preventDefault();

    // Upstream checks `this.parent?.isMultipleSelection`, which the layer
    // never defines (always falsy).
    commitOrRemove();
  }

  void commitOrRemove() {
    if (isEmpty()) {
      remove();
    } else {
      commit();
    }
  }

  /// Commit the data contained in this editor.
  void commit() {
    if (!isInEditMode()) {
      return;
    }
    addToAnnotationStorage();
  }

  void addToAnnotationStorage() {
    uiManager.addToAnnotationStorage(this);
  }

  /// Set the editor position within its parent.
  /// [tx] and [ty] are the translation in screen coordinates.
  void setAt(double x, double y, double tx, double ty) {
    final [width, height] = parentDimensions;
    final [ptx, pty] = screenToPageTranslation(tx, ty);

    this.x = (x + ptx) / width;
    this.y = (y + pty) / height;

    fixAndSetPosition();
  }

  /// Upstream `_moveAfterPaste`.
  void moveAfterPaste(double baseX, double baseY) {
    if (isClone) {
      isClone = false;
      return;
    }
    final [parentWidth, parentHeight] = parentDimensions;
    setAt(
      baseX * parentWidth,
      baseY * parentHeight,
      width * parentWidth,
      height * parentHeight,
    );
    onTranslated(x, y);
  }

  void _translate(List<double> dimensions, double x, double y) {
    final [width, height] = dimensions;
    final [px, py] = screenToPageTranslation(x, y);

    this.x += px / width;
    this.y += py / height;

    onTranslating(this.x, this.y);

    fixAndSetPosition();
  }

  /// Translate the editor position within its parent.
  /// [x] and [y] are the translation in screen coordinates.
  void translate(double x, double y) {
    // We don't change the initial position because the move here hasn't been
    // done by the user.
    _translate(parentDimensions, x, y);
  }

  /// Translate the editor position within its page and adjust the scroll
  /// in order to have the editor in the view.
  /// [x] and [y] are the translation in page coordinates.
  void translateInPage(double x, double y) {
    _initialRect ??= [this.x, this.y, width, height];
    _translate(pageDimensions, x, y);
    div?.scrollIntoView(web.ScrollIntoViewOptions(block: 'nearest'));
  }

  void translationDone() {
    onTranslated(x, y);
  }

  void drag(double tx, double ty) {
    _initialRect ??= [x, y, width, height];
    final [parentWidth, parentHeight] = parentDimensions;
    x += tx / parentWidth;
    y += ty / parentHeight;
    final parent = this.parent;
    if (parent != null && (x < 0 || x > 1 || y < 0 || y > 1)) {
      // It's possible to not have a parent: for example, when the user is
      // dragging all the selected editors but this one on a page which has been
      // destroyed.
      // It's why we need to check for it. In such a situation, it isn't really
      // a problem to not find a new parent: it's something which is related to
      // what the user is seeing, hence it depends on how pages are layed out.

      // The element will be outside of its parent so change the parent.
      final rect = div!.getBoundingClientRect();
      if (parent.findNewParent(this, rect.x, rect.y)) {
        x -= x.floorToDouble();
        y -= y.floorToDouble();
      }
    }

    // The editor can be moved wherever the user wants, so we don't need to fix
    // the position: it'll be done when the user will release the mouse button.

    var px = x, py = y;
    final [bx, by] = getBaseTranslation();
    px += bx;
    py += by;

    final style = div!.style;
    style.left = '${toFixed2(100 * px)}%';
    style.top = '${toFixed2(100 * py)}%';

    onTranslating(px, py);

    div!.scrollIntoView(web.ScrollIntoViewOptions(block: 'nearest'));
  }

  /// Called when the editor is being translated (page coordinates).
  void onTranslating(double x, double y) {}

  /// Called when the editor has been translated (page coordinates).
  void onTranslated(double x, double y) {}

  /// Upstream `_hasBeenMoved`.
  bool get hasBeenMoved {
    final rect = _initialRect;
    return rect != null && (rect[0] != x || rect[1] != y);
  }

  /// Upstream `_hasBeenResized`.
  bool get hasBeenResized {
    final rect = _initialRect;
    return rect != null && (rect[2] != width || rect[3] != height);
  }

  /// Get the translation to take into account the editor border.
  /// The CSS engine positions the element by taking the border into account so
  /// we must apply the opposite translation to have the editor in the right
  /// position.
  List<double> getBaseTranslation() {
    final [parentWidth, parentHeight] = parentDimensions;
    final lineWidth = AnnotationEditor.borderLineWidth;
    final x = lineWidth / parentWidth;
    final y = lineWidth / parentHeight;
    switch (rotation) {
      case 90:
        return [-x, y];
      case 180:
        return [x, y];
      case 270:
        return [x, -y];
      default:
        return [-x, -y];
    }
  }

  /// Returns true if position must be fixed (i.e. make the x and y
  /// living in the page). Upstream `_mustFixPosition`.
  bool get mustFixPosition => true;

  /// Fix the position of the editor in order to keep it inside its parent page.
  void fixAndSetPosition([int? rotation]) {
    final effectiveRotation = rotation ?? this.rotation;
    final style = div!.style;
    final [pageWidth, pageHeight] = pageDimensions;
    var x = this.x, y = this.y;
    final width = this.width * pageWidth;
    final height = this.height * pageHeight;
    x *= pageWidth;
    y *= pageHeight;

    if (mustFixPosition) {
      switch (effectiveRotation) {
        case 0:
          x = mathClamp(x, 0, pageWidth - width).toDouble();
          y = mathClamp(y, 0, pageHeight - height).toDouble();
        case 90:
          x = mathClamp(x, 0, pageWidth - height).toDouble();
          y = mathClamp(y, width, pageHeight).toDouble();
        case 180:
          x = mathClamp(x, width, pageWidth).toDouble();
          y = mathClamp(y, height, pageHeight).toDouble();
        case 270:
          x = mathClamp(x, height, pageWidth).toDouble();
          y = mathClamp(y, 0, pageHeight - width).toDouble();
      }
    }

    this.x = x /= pageWidth;
    this.y = y /= pageHeight;

    final [bx, by] = getBaseTranslation();
    x += bx;
    y += by;

    style.left = '${toFixed2(100 * x)}%';
    style.top = '${toFixed2(100 * y)}%';

    moveInDOM();
  }

  static List<double> _rotatePoint(double x, double y, int angle) {
    switch (angle) {
      case 90:
        return [y, -x];
      case 180:
        return [-x, -y];
      case 270:
        return [-y, x];
      default:
        return [x, y];
    }
  }

  /// Convert a screen translation into a page one.
  List<double> screenToPageTranslation(double x, double y) =>
      _rotatePoint(x, y, parentRotation);

  /// Convert a page translation into a screen one.
  List<double> pageTranslationToScreen(double x, double y) =>
      _rotatePoint(x, y, 360 - parentRotation);

  List<double> _getRotationMatrix(int rotation) {
    switch (rotation) {
      case 90:
        {
          final [pageWidth, pageHeight] = pageDimensions;
          return [0, -pageWidth / pageHeight, pageHeight / pageWidth, 0];
        }
      case 180:
        return [-1, 0, 0, -1];
      case 270:
        {
          final [pageWidth, pageHeight] = pageDimensions;
          return [0, pageWidth / pageHeight, -pageHeight / pageWidth, 0];
        }
      default:
        return [1, 0, 0, 1];
    }
  }

  double get parentScale => uiManager.viewParameters.realScale;

  int get parentRotation =>
      (uiManager.viewParameters.rotation + pageRotation) % 360;

  List<double> get parentDimensions {
    final scale = parentScale;
    final [pageWidth, pageHeight] = pageDimensions;
    return [pageWidth * scale, pageHeight * scale];
  }

  /// Set the dimensions of this editor.
  void setDims() {
    final style = div!.style;
    style.width = '${toFixed2(100 * width)}%';
    style.height = '${toFixed2(100 * height)}%';
  }

  /// Get the translation used to position this editor when it's created.
  List<double> getInitialTranslation() => [0, 0];

  void _createResizers() {
    if (_resizersDiv != null) {
      return;
    }
    final resizersDiv =
        _resizersDiv = web.document.createElement('div') as web.HTMLDivElement;
    resizersDiv.classList.add('resizers');
    // When the resizers are used with the keyboard, they're focusable, hence
    // we want to have them in this order (top left, top middle, top right, ...)
    // in the DOM to have the focus order correct.
    final classes = willKeepAspectRatio
        ? ['topLeft', 'topRight', 'bottomRight', 'bottomLeft']
        : [
            'topLeft',
            'topMiddle',
            'topRight',
            'middleRight',
            'bottomRight',
            'bottomMiddle',
            'bottomLeft',
            'middleLeft',
          ];
    final signal = uiManager.signal;
    for (final name in classes) {
      final div = web.document.createElement('div') as web.HTMLDivElement;
      resizersDiv.append(div);
      div.classList
        ..add('resizer')
        ..add(name);
      div.setAttribute('data-resizer-name', name);
      addDomListener(
        div,
        'pointerdown',
        (event) => _resizerPointerdown(name, event as web.PointerEvent),
        signal: signal,
      );
      addDomListener(div, 'contextmenu', noContextMenu, signal: signal);
      div.tabIndex = -1;
    }
    this.div!.prepend(resizersDiv);
  }

  void _resizerPointerdown(String name, web.PointerEvent event) {
    event.preventDefault();
    if (event.button != 0 || (event.ctrlKey && EditorFeatureTest.isMac)) {
      return;
    }

    _altText?.toggle(false);

    final savedDraggable = isDraggable;
    isDraggable = false;
    _lastPointerCoords = [event.screenX.toDouble(), event.screenY.toDouble()];

    final ac = web.AbortController();
    final signal = uiManager.combinedSignal(ac);

    parent!.togglePointerEvents(false);
    addDomListener(
      web.window,
      'pointermove',
      (e) {
        final pointerEvent = e as web.PointerEvent;
        _resizerPointermove(
          name,
          screenX: pointerEvent.screenX.toDouble(),
          screenY: pointerEvent.screenY.toDouble(),
        );
      },
      passive: true,
      capture: true,
      signal: signal,
    );
    addDomListener(
      web.window,
      'touchmove',
      stopEvent /* Prevent the page from scrolling */,
      passive: false,
      signal: signal,
    );
    addDomListener(web.window, 'contextmenu', noContextMenu, signal: signal);
    _savedDimensions = _SavedDimensions(x, y, width, height);
    final savedParentCursor = parent!.div!.style.cursor;
    final savedCursor = div!.style.cursor;
    final target = event.target as web.Element;
    div!.style.cursor =
        parent!.div!.style.cursor = web.window.getComputedStyle(target).cursor;

    void pointerUpCallback(web.Event _) {
      ac.abort();
      parent?.togglePointerEvents(true);
      _altText?.toggle(true);
      isDraggable = savedDraggable;
      parent?.div?.style.cursor = savedParentCursor;
      div?.style.cursor = savedCursor;

      _addResizeToUndoStack();
    }

    addDomListener(web.window, 'pointerup', pointerUpCallback, signal: signal);
    // If the user switches to another window (with alt+tab), then we end the
    // resize session.
    addDomListener(web.window, 'blur', pointerUpCallback, signal: signal);
  }

  void _resize(double x, double y, double width, double height) {
    this.width = width;
    this.height = height;
    this.x = x;
    this.y = y;
    setDims();
    fixAndSetPosition();
    onResized();
  }

  /// Called when the editor has been resized.
  void onResized() {}

  void _addResizeToUndoStack() {
    final saved = _savedDimensions;
    if (saved == null) {
      return;
    }
    _savedDimensions = null;

    final newX = x;
    final newY = y;
    final newWidth = width;
    final newHeight = height;
    if (newX == saved.savedX &&
        newY == saved.savedY &&
        newWidth == saved.savedWidth &&
        newHeight == saved.savedHeight) {
      return;
    }

    addCommands(
      cmd: () => _resize(newX, newY, newWidth, newHeight),
      undo: () => _resize(
        saved.savedX,
        saved.savedY,
        saved.savedWidth,
        saved.savedHeight,
      ),
      mustExec: true,
    );
  }

  /// Upstream `static _round`.
  static double round(double x) {
    // 10000 because we multiply by 100 and use toFixed(2) in fixAndSetPosition.
    // Without rounding, the positions of the corners other than the top left
    // one can be slightly wrong.
    // `Math.round` rounds half-way cases towards +∞.
    return (x * 10000 + 0.5).floorToDouble() / 10000;
  }

  /// Resize the editor from the resizer [name].
  ///
  /// With [deltaX]/[deltaY] (keyboard), the deltas are given in screen units;
  /// otherwise the pointer [screenX]/[screenY] are used.
  void _resizerPointermove(
    String name, {
    double? screenX,
    double? screenY,
    double? deltaX,
    double? deltaY,
  }) {
    final [parentWidth, parentHeight] = parentDimensions;
    final savedX = x;
    final savedY = y;
    final savedWidth = width;
    final savedHeight = height;
    final minWidth = AnnotationEditor.minSize / parentWidth;
    final minHeight = AnnotationEditor.minSize / parentHeight;

    final rotationMatrix = _getRotationMatrix(rotation);
    List<double> transf(double x, double y) => [
          rotationMatrix[0] * x + rotationMatrix[2] * y,
          rotationMatrix[1] * x + rotationMatrix[3] * y,
        ];
    final invRotationMatrix = _getRotationMatrix(360 - rotation);
    List<double> invTransf(double x, double y) => [
          invRotationMatrix[0] * x + invRotationMatrix[2] * y,
          invRotationMatrix[1] * x + invRotationMatrix[3] * y,
        ];
    List<double> Function(double w, double h) getPoint;
    List<double> Function(double w, double h) getOpposite;
    var isDiagonal = false;
    var isHorizontal = false;

    switch (name) {
      case 'topLeft':
        isDiagonal = true;
        getPoint = (w, h) => [0, 0];
        getOpposite = (w, h) => [w, h];
      case 'topMiddle':
        getPoint = (w, h) => [w / 2, 0];
        getOpposite = (w, h) => [w / 2, h];
      case 'topRight':
        isDiagonal = true;
        getPoint = (w, h) => [w, 0];
        getOpposite = (w, h) => [0, h];
      case 'middleRight':
        isHorizontal = true;
        getPoint = (w, h) => [w, h / 2];
        getOpposite = (w, h) => [0, h / 2];
      case 'bottomRight':
        isDiagonal = true;
        getPoint = (w, h) => [w, h];
        getOpposite = (w, h) => [0, 0];
      case 'bottomMiddle':
        getPoint = (w, h) => [w / 2, h];
        getOpposite = (w, h) => [w / 2, 0];
      case 'bottomLeft':
        isDiagonal = true;
        getPoint = (w, h) => [0, h];
        getOpposite = (w, h) => [w, 0];
      case 'middleLeft':
        isHorizontal = true;
        getPoint = (w, h) => [0, h / 2];
        getOpposite = (w, h) => [w, h / 2];
      default:
        // Upstream would throw on the undefined `getPoint`.
        return;
    }

    final point = getPoint(savedWidth, savedHeight);
    final oppositePoint = getOpposite(savedWidth, savedHeight);
    var transfOppositePoint = transf(oppositePoint[0], oppositePoint[1]);
    final oppositeX = AnnotationEditor.round(savedX + transfOppositePoint[0]);
    final oppositeY = AnnotationEditor.round(savedY + transfOppositePoint[1]);
    var ratioX = 1.0;
    var ratioY = 1.0;

    double dX, dY;

    if (deltaX == null || deltaY == null) {
      // We can't use event.movementX/Y because they're not reliable:
      //  https://developer.mozilla.org/en-US/docs/Web/API/MouseEvent/movementX
      // (it was buggy on a laptop with a touch screen).
      final lastCoords = _lastPointerCoords!;
      final [tx, ty] = screenToPageTranslation(
        screenX! - lastCoords[0],
        screenY! - lastCoords[1],
      );
      dX = tx;
      dY = ty;
      lastCoords[0] = screenX;
      lastCoords[1] = screenY;
    } else {
      dX = deltaX;
      dY = deltaY;
    }
    final [ndX, ndY] = invTransf(dX / parentWidth, dY / parentHeight);
    dX = ndX;
    dY = ndY;

    if (isDiagonal) {
      final oldDiag = _hypot(savedWidth, savedHeight);
      ratioX = ratioY = math.max(
        math.max(
          math.min(
            math.min(
              _hypot(
                    oppositePoint[0] - point[0] - dX,
                    oppositePoint[1] - point[1] - dY,
                  ) /
                  oldDiag,
              // Avoid the editor to be larger than the page.
              1 / savedWidth,
            ),
            1 / savedHeight,
          ),
          // Avoid the editor to be smaller than the minimum size.
          minWidth / savedWidth,
        ),
        minHeight / savedHeight,
      );
    } else if (isHorizontal) {
      ratioX = mathClamp(
            (oppositePoint[0] - point[0] - dX).abs(),
            minWidth,
            1,
          ) /
          savedWidth;
    } else {
      ratioY = mathClamp(
            (oppositePoint[1] - point[1] - dY).abs(),
            minHeight,
            1,
          ) /
          savedHeight;
    }

    final newWidth = AnnotationEditor.round(savedWidth * ratioX);
    final newHeight = AnnotationEditor.round(savedHeight * ratioY);
    final newOpposite = getOpposite(newWidth, newHeight);
    transfOppositePoint = transf(newOpposite[0], newOpposite[1]);
    final newX = oppositeX - transfOppositePoint[0];
    final newY = oppositeY - transfOppositePoint[1];

    _initialRect ??= [x, y, width, height];
    width = newWidth;
    height = newHeight;
    x = newX;
    y = newY;

    setDims();
    fixAndSetPosition();

    onResizing();
  }

  static double _hypot(double a, double b) => math.sqrt(a * a + b * b);

  /// Resize the editor with the resizer [name] by a screen delta (testing
  /// and keyboard entry point for the upstream `#resizerPointermove`).
  void resizeFromResizer(String name, double deltaX, double deltaY) {
    _resizerPointermove(name, deltaX: deltaX, deltaY: deltaY);
  }

  /// Called when the editor is being resized.
  void onResizing() {}

  /// Called when the alt text dialog is closed.
  void altTextFinish() {
    _altText?.finish();
  }

  /// Get the toolbar buttons for this editor.
  List<EditorToolbarButton>? get toolbarButtons => null;

  /// Add a toolbar for this editor.
  Future<EditorToolbar?> addEditToolbar() async {
    if (editToolbar != null || _isInEditMode) {
      return editToolbar;
    }
    final toolbar = editToolbar = EditorToolbar(this);
    div!.append(toolbar.render());
    final buttons = toolbarButtons;
    if (buttons != null) {
      for (final (name, tool) in buttons) {
        await toolbar.addButton(name, tool);
      }
    }
    if (!hasComment) {
      await toolbar.addButton('comment', addCommentButton());
    }
    await toolbar.addButton('delete');

    return toolbar;
  }

  void addCommentButtonInToolbar() {
    editToolbar?.addButtonBefore(
      'comment',
      addCommentButton(),
      '.deleteButton',
    );
  }

  void removeCommentButtonFromToolbar() {
    editToolbar?.removeButton('comment');
  }

  void removeEditToolbar() {
    editToolbar?.remove();
    editToolbar = null;

    // We destroy the alt text but we don't null it because we want to be able
    // to restore it in case the user undoes the deletion.
    _altText?.destroy();
  }

  void addContainer(web.HTMLElement container) {
    final editToolbarDiv = editToolbar?.div;
    if (editToolbarDiv != null) {
      editToolbarDiv.before(container);
    } else {
      div!.append(container);
    }
  }

  web.DOMRect getClientDimensions() => div!.getBoundingClientRect();

  /// Create the alt text for this editor.
  AltText createAltText() {
    var altText = _altText;
    if (altText == null) {
      AltText.initialize(AnnotationEditor.l10n);
      altText = _altText = AltText(this);
      final accessibilityData = _accessibilityData;
      if (accessibilityData != null) {
        altText.data = accessibilityData;
        _accessibilityData = null;
      }
    }
    return altText;
  }

  AltTextData? get altTextData => _altText?.data;

  /// Set the alt text data.
  set altTextData(AltTextData? data) {
    final altText = _altText;
    if (altText == null || data == null) {
      return;
    }
    altText.data = data;
  }

  String? get guessedAltText => _altText?.guessedText;

  Future<void> setGuessedAltText(String text) async {
    await _altText?.setGuessedText(text);
  }

  AltTextData? serializeAltText(bool isForCopying) =>
      _altText?.serialize(isForCopying);

  bool hasAltText() => _altText != null && !_altText!.isEmpty();

  bool hasAltTextData() => _altText?.hasData() ?? false;

  void focusCommentButton() {
    _comment?.focusButton();
  }

  Comment? addCommentButton() =>
      canAddComment ? (_comment ??= Comment(this)) : null;

  void addStandaloneCommentButton() {
    if (!uiManager.hasCommentManager()) {
      return;
    }
    final existing = _commentStandaloneButton;
    if (existing != null) {
      if (uiManager.isEditingMode()) {
        existing.classList.remove('hidden');
      }
      return;
    }
    if (!hasComment) {
      return;
    }
    final button = _commentStandaloneButton = _comment!.renderForStandalone();
    if (button != null) {
      div?.append(button);
    }
  }

  void removeStandaloneCommentButton() {
    _comment?.removeStandaloneCommentButton();
    _commentStandaloneButton = null;
  }

  void hideStandaloneCommentButton() {
    _commentStandaloneButton?.classList.add('hidden');
  }

  EditorCommentData? get comment {
    final comment = _comment;
    if (comment == null) {
      return null;
    }
    final data = comment.data;
    return EditorCommentData(
      text: data.text,
      richText: data.richText,
      date: data.date,
      deleted: data.deleted,
      color: getNonHCMColor(),
      opacity: opacity ?? 1,
    );
  }

  /// Set the comment text (`null` deletes the comment); upstream
  /// `set comment(value)` with a string/null value.
  void setComment(String? value) {
    (_comment ??= Comment(this)).setData(value);
    _onCommentChanged();
  }

  /// Restore full comment data (used for undo); upstream assigns an object to
  /// the `comment` setter.
  void restoreComment(EditorCommentData value) {
    (_comment ??= Comment(this)).restoreData(value);
    _onCommentChanged();
  }

  void _onCommentChanged() {
    if (hasComment) {
      removeCommentButtonFromToolbar();
      addStandaloneCommentButton();
      uiManager.updateComment(this);
    } else {
      addCommentButtonInToolbar();
      removeStandaloneCommentButton();
      uiManager.removeComment(this);
    }
  }

  void setCommentData({
    String? comment,
    Object? popupRef,
    Object? richText,
  }) {
    if (popupRef == null || popupRef == '') {
      return;
    }
    (_comment ??= Comment(this)).setInitialText(comment, richText);

    final annotationElementId = this.annotationElementId;
    if (annotationElementId == null) {
      return;
    }
    final storedData =
        uiManager.getAndRemoveDataFromAnnotationStorage(annotationElementId);
    if (storedData is Map) {
      updateFromAnnotationLayer(Map<String, Object?>.from(storedData));
    }
  }

  @override
  bool get hasEditedComment => _comment?.hasBeenEdited() ?? false;

  @override
  bool get hasDeletedComment => _comment?.isDeleted() ?? false;

  bool get hasComment {
    final comment = _comment;
    return comment != null && !comment.isEmpty() && !comment.isDeleted();
  }

  Future<void> editComment([Map<String, Object?> options = const {}]) async {
    (_comment ??= Comment(this)).edit(options);
  }

  void toggleComment(bool isSelected, [bool? visibility]) {
    if (hasComment) {
      uiManager.toggleComment(this, isSelected, visibility);
    }
  }

  void setSelectedCommentButton(bool selected) {
    _comment?.setCommentButtonStates(selected: selected, hasPopup: false);
  }

  void addComment(Map<String, Object?> serialized) {
    if (hasEditedComment) {
      const defaultPopupWidth = 180;
      const defaultPopupHeight = 100;
      final rect = (serialized['rect'] as List).cast<num>();
      final trY = rect[3].toDouble();
      final [pageWidth, _] = pageDimensions;
      final [pageX, _] = pageTranslation;
      final blX = pageX + pageWidth + 1;
      final blY = trY - defaultPopupHeight;
      final trX = blX + defaultPopupWidth;
      final currentComment = comment!;
      serialized['popup'] = <String, Object?>{
        'contents': currentComment.text,
        'deleted': currentComment.deleted,
        'rect': [blX, blY, trX, trY],
      };
    }
  }

  @override
  void updateFromAnnotationLayer(Map<String, Object?> data) {
    final popup = data['popup'];
    if (popup is! Map) {
      return;
    }
    _comment?.setData(
      popup['deleted'] == true ? null : popup['contents'] as String?,
    );
  }

  web.DOMRect get parentBoundingClientRect => parent!.boundingClientRect;

  /// Render this editor in a div.
  web.HTMLDivElement render() {
    final div =
        this.div = web.document.createElement('div') as web.HTMLDivElement;
    div.setAttribute('data-editor-rotation', '${(360 - rotation) % 360}');
    div.className = name ?? '';
    div.setAttribute('id', id);
    div.tabIndex = _disabled ? -1 : 0;
    div.setAttribute('role', 'application');
    final l10nId = defaultL10nId;
    if (l10nId != null) {
      div.setAttribute('data-l10n-id', l10nId);
    }
    if (!isVisible) {
      div.classList.add('hidden');
    }

    setInForeground();
    _addFocusListeners();

    final [parentWidth, parentHeight] = parentDimensions;
    if (parentRotation % 180 != 0) {
      div.style.maxWidth = '${toFixed2((100 * parentHeight) / parentWidth)}%';
      div.style.maxHeight = '${toFixed2((100 * parentWidth) / parentHeight)}%';
    }

    final [tx, ty] = getInitialTranslation();
    translate(tx, ty);

    bindEvents(
      div,
      {
        'keydown': (e) => keydown(e as web.KeyboardEvent),
        'pointerdown': (e) => pointerdown(e as web.PointerEvent),
        'dblclick': (e) => dblclick(e as web.MouseEvent),
      },
    );

    if (isResizable && uiManager.supportsPinchToZoom) {
      _touchManager ??= TouchManager(
        container: div,
        isPinchingDisabled: () => !isSelected,
        onPinchStart: _touchPinchStartCallback,
        onPinching: _touchPinchCallback,
        onPinchEnd: _touchPinchEndCallback,
      );
    }

    addStandaloneCommentButton();
    uiManager.editorUndoBar?.hide();

    return div;
  }

  void _touchPinchStartCallback() {
    _savedDimensions = _SavedDimensions(x, y, width, height);
    _altText?.toggle(false);
    parent?.togglePointerEvents(false);
  }

  void _touchPinchCallback(
    List<double> origin,
    double prevDistance,
    double distance,
  ) {
    // Slightly slow down the zooming because the editor could be small and the
    // user could have difficulties to rescale it as they want.
    const slowDownFactor = 0.7;
    var factor =
        slowDownFactor * (distance / prevDistance) + 1 - slowDownFactor;
    if (factor == 1) {
      return;
    }

    final rotationMatrix = _getRotationMatrix(rotation);
    List<double> transf(double x, double y) => [
          rotationMatrix[0] * x + rotationMatrix[2] * y,
          rotationMatrix[1] * x + rotationMatrix[3] * y,
        ];

    // The center of the editor is the fixed point.
    final [parentWidth, parentHeight] = parentDimensions;
    final savedX = x;
    final savedY = y;
    final savedWidth = width;
    final savedHeight = height;

    final minWidth = AnnotationEditor.minSize / parentWidth;
    final minHeight = AnnotationEditor.minSize / parentHeight;
    factor = math.max(
      math.max(
        math.min(math.min(factor, 1 / savedWidth), 1 / savedHeight),
        minWidth / savedWidth,
      ),
      minHeight / savedHeight,
    );
    final newWidth = AnnotationEditor.round(savedWidth * factor);
    final newHeight = AnnotationEditor.round(savedHeight * factor);
    if (newWidth == savedWidth && newHeight == savedHeight) {
      return;
    }

    _initialRect ??= [savedX, savedY, savedWidth, savedHeight];
    final transfCenterPoint = transf(savedWidth / 2, savedHeight / 2);
    final centerX = AnnotationEditor.round(savedX + transfCenterPoint[0]);
    final centerY = AnnotationEditor.round(savedY + transfCenterPoint[1]);
    final newTransfCenterPoint = transf(newWidth / 2, newHeight / 2);

    x = centerX - newTransfCenterPoint[0];
    y = centerY - newTransfCenterPoint[1];
    width = newWidth;
    height = newHeight;

    setDims();
    fixAndSetPosition();

    onResizing();
  }

  void _touchPinchEndCallback() {
    _altText?.toggle(true);
    parent?.togglePointerEvents(true);
    _addResizeToUndoStack();
  }

  /// Onpointerdown callback.
  void pointerdown(web.PointerEvent event) {
    if (event.button != 0 || (event.ctrlKey && EditorFeatureTest.isMac)) {
      // Avoid to focus this editor because of a non-left click.
      event.preventDefault();
      return;
    }
    _hasBeenClicked = true;

    if (isDraggable) {
      _setUpDragSession(event);
      return;
    }

    _selectOnPointerEvent(event);
  }

  void _selectOnPointerEvent(web.MouseEvent event) {
    final isMac = EditorFeatureTest.isMac;
    if ((event.ctrlKey && !isMac) ||
        event.shiftKey ||
        (event.metaKey && isMac)) {
      parent?.toggleSelected(this);
    } else {
      parent?.setSelected(this);
    }
  }

  void _setUpDragSession(web.PointerEvent event) {
    final wasSelected = isSelected;
    uiManager.setUpDragSession();
    var hasDraggingStarted = false;

    final ac = web.AbortController();
    final signal = uiManager.combinedSignal(ac);
    void cancelDrag(web.Event e) {
      ac.abort();

      _dragPointerId = null;
      _hasBeenClicked = false;
      if (!uiManager.endDragSession() && e.isA<web.MouseEvent>()) {
        _selectOnPointerEvent(e as web.MouseEvent);
      }
      if (hasDraggingStarted) {
        onStopDragging();
      }
    }

    if (wasSelected) {
      _prevDragX = event.clientX.toDouble();
      _prevDragY = event.clientY.toDouble();
      _dragPointerId = event.pointerId;
      _dragPointerType = event.pointerType;
      addDomListener(
        web.window,
        'pointermove',
        (e) {
          if (!hasDraggingStarted) {
            hasDraggingStarted = true;
            uiManager.toggleComment(
              this,
              /* isSelected = */ true,
              /* visibility = */ false,
            );
            onStartDragging();
          }
          final pointerEvent = e as web.PointerEvent;
          final x = pointerEvent.clientX.toDouble();
          final y = pointerEvent.clientY.toDouble();
          if (pointerEvent.pointerId != _dragPointerId) {
            stopEvent(e);
            return;
          }
          final [tx, ty] = screenToPageTranslation(
            x - _prevDragX,
            y - _prevDragY,
          );
          _prevDragX = x;
          _prevDragY = y;
          uiManager.dragSelectedEditors(tx, ty);
        },
        capture: true,
        passive: false,
        signal: signal,
      );
      addDomListener(
        web.window,
        'touchmove',
        stopEvent /* Prevent the page from scrolling */,
        capture: true,
        passive: false,
        signal: signal,
      );
      addDomListener(
        web.window,
        'pointerdown',
        // If the user drags with one finger and then clicks with another.
        (e) {
          final pointerEvent = e as web.PointerEvent;
          if (pointerEvent.pointerType == _dragPointerType) {
            // We've a pinch to zoom session.
            // We cannot have two primaries at the same time.
            // It's possible to be in this state with Firefox and Gnome when
            // trying to drag with three fingers (see bug 1933716).
            if (_touchManager != null || pointerEvent.isPrimary) {
              cancelDrag(e);
            }
          }
          stopEvent(e);
        },
        capture: true,
        passive: false,
        signal: signal,
      );
    }

    void pointerUpCallback(web.Event e) {
      final pointerId =
          e.isA<web.PointerEvent>() ? (e as web.PointerEvent).pointerId : null;
      if (_dragPointerId == null || _dragPointerId == pointerId) {
        cancelDrag(e);
        return;
      }
      stopEvent(e);
    }

    addDomListener(web.window, 'pointerup', pointerUpCallback, signal: signal);
    // If the user is using alt+tab during the dragging session, the pointerup
    // event could be not fired, but a blur event is fired so we can use it in
    // order to interrupt the dragging session.
    addDomListener(web.window, 'blur', pointerUpCallback, signal: signal);
  }

  /// Upstream `_onStartDragging`.
  void onStartDragging() {}

  /// Upstream `_onStopDragging`.
  void onStopDragging() {}

  void moveInDOM() {
    // Moving the editor in the DOM can be expensive, so we wait a bit before.
    // It's important to not block the UI (for example when changing the font
    // size in a FreeText).
    _moveInDOMTimeout?.cancel();
    _moveInDOMTimeout = Timer(Duration.zero, () {
      _moveInDOMTimeout = null;
      parent?.moveEditorInDOM(this);
      uiManager.eventBus.dispatch('editormovedindom', {'source': this});
    });
  }

  /// Upstream `_setParentAndPosition`.
  void setParentAndPosition(
    AnnotationEditorLayer parent,
    double x,
    double y,
  ) {
    parent.changeParent(this);
    this.x = x;
    this.y = y;
    fixAndSetPosition();
    onTranslated(x, y);
  }

  /// Convert the current rect into a page one.
  /// [tx] and [ty] are the translation in screen coordinates.
  List<double> getRect(double tx, double ty, [int? rotation]) {
    final effectiveRotation = rotation ?? this.rotation;
    final scale = parentScale;
    final [pageWidth, pageHeight] = pageDimensions;
    final [pageX, pageY] = pageTranslation;
    final shiftX = tx / scale;
    final shiftY = ty / scale;
    final x = this.x * pageWidth;
    final y = this.y * pageHeight;
    final width = this.width * pageWidth;
    final height = this.height * pageHeight;

    switch (effectiveRotation) {
      case 0:
        return [
          x + shiftX + pageX,
          pageHeight - y - shiftY - height + pageY,
          x + shiftX + width + pageX,
          pageHeight - y - shiftY + pageY,
        ];
      case 90:
        return [
          x + shiftY + pageX,
          pageHeight - y + shiftX + pageY,
          x + shiftY + height + pageX,
          pageHeight - y + shiftX + width + pageY,
        ];
      case 180:
        return [
          x - shiftX - width + pageX,
          pageHeight - y + shiftY + pageY,
          x - shiftX + pageX,
          pageHeight - y + shiftY + height + pageY,
        ];
      case 270:
        return [
          x - shiftY - height + pageX,
          pageHeight - y - shiftX - width + pageY,
          x - shiftY + pageX,
          pageHeight - y - shiftX + pageY,
        ];
      default:
        throw StateError('Invalid rotation');
    }
  }

  List<double> getRectInCurrentCoords(List<double> rect, double pageHeight) {
    final [x1, y1, x2, y2] = rect;

    final width = x2 - x1;
    final height = y2 - y1;

    switch (rotation) {
      case 0:
        return [x1, pageHeight - y2, width, height];
      case 90:
        return [x1, pageHeight - y1, height, width];
      case 180:
        return [x2, pageHeight - y1, width, height];
      case 270:
        return [x2, pageHeight - y2, height, width];
      default:
        throw StateError('Invalid rotation');
    }
  }

  /// Get the rect in page coordinates without any translation.
  /// It's used when serializing the editor.
  List<double> getPDFRect() => getRect(0, 0);

  List<int>? getNonHCMColor() {
    final color = this.color;
    if (color == null || color.isEmpty) {
      return null;
    }
    return AnnotationEditor.colorManager.convert(
      uiManager.getNonHCMColor(color),
    );
  }

  /// The color has been changed.
  void onUpdatedColor() {
    _comment?.onUpdatedColor();
  }

  Map<String, Object?> getData() {
    final comment = this.comment;
    return {
      'id': uid,
      'pageIndex': pageIndex,
      'rect': getPDFRect(),
      'richText': comment?.richText,
      'contentsObj': {'str': comment?.text},
      'creationDate': creationDate,
      'modificationDate': comment?.date ?? modificationDate,
      'popupRef': !(comment?.deleted ?? false),
      'color': comment?.color,
      'opacity': comment?.opacity,
    };
  }

  /// Executed once this editor has been rendered.
  /// [focus] is true if the editor should be focused.
  void onceAdded(bool focus) {}

  /// Check if the editor contains something.
  bool isEmpty() => false;

  /// Enable edit mode.
  /// Returns true if the edit mode has been enabled.
  bool enableEditMode() {
    if (isInEditMode()) {
      return false;
    }
    parent?.setEditingState(false);
    _isInEditMode = true;

    return true;
  }

  /// Disable edit mode.
  /// Returns true if the edit mode has been disabled.
  bool disableEditMode() {
    if (!isInEditMode()) {
      return false;
    }
    parent?.setEditingState(true);
    _isInEditMode = false;

    return true;
  }

  /// Check if the editor is edited.
  bool isInEditMode() => _isInEditMode;

  /// If it returns true, then this editor handles the keyboard
  /// events itself.
  bool shouldGetKeyboardEvents() => _isResizerEnabledForKeyboard;

  /// Check if this editor needs to be rebuilt or not.
  bool needsToBeRebuilt() => div != null && !isAttachedToDOM;

  bool get isOnScreen {
    final rect = getClientDimensions();
    final innerHeight = web.window.innerHeight,
        innerWidth = web.window.innerWidth;
    return rect.left < innerWidth &&
        rect.right > 0 &&
        rect.top < innerHeight &&
        rect.bottom > 0;
  }

  void _addFocusListeners() {
    final div = this.div;
    if (_focusAC != null || div == null) {
      return;
    }
    final ac = _focusAC = web.AbortController();
    final signal = uiManager.combinedSignal(ac);

    addDomListener(
      div,
      'focusin',
      (e) => focusin(e as web.FocusEvent),
      signal: signal,
    );
    addDomListener(
      div,
      'focusout',
      (e) => focusout(e as web.FocusEvent),
      signal: signal,
    );
  }

  /// Rebuild the editor in case it has been removed on undo.
  ///
  /// To implement in subclasses.
  void rebuild() {
    _addFocusListeners();
  }

  /// Rotate the editor when the page is rotated.
  void rotate(int angle) {}

  /// Resize the editor when the page is resized.
  void resize() {}

  /// The scale changed (editors registered with
  /// `AnnotationEditorUIManager.addShouldRescale`).
  void onScaleChanging() {}

  /// A canvas for an existing annotation is available (stamp editor).
  void setCanvas(String annotationElementId, web.HTMLCanvasElement canvas) {}

  /// Serialize the editor when it has been deleted.
  Map<String, Object?> serializeDeleted() => {
        'id': annotationElementId,
        'deleted': true,
        'pageIndex': pageIndex,
        'popupRef': initialData?['popupRef'] ?? '',
      };

  /// Serialize the editor.
  /// The result of the serialization will be used to construct a
  /// new annotation to add to the pdf document.
  ///
  /// To implement in subclasses.
  @override
  Map<String, Object?>? serialize({
    bool isForCopying = false,
    Object? context,
  }) =>
      {
        'annotationType': mode,
        'pageIndex': pageIndex,
        'rect': getPDFRect(),
        'rotation': rotation,
        'structTreeParentId': structTreeParentId,
        'popupRef': initialData?['popupRef'] ?? '',
      };

  /// Apply the common serialized properties (second half of upstream's static
  /// `deserialize`).
  void applySerializedData(Map<String, Object?> data) {
    rotation = (data['rotation'] as num?)?.toInt() ?? 0;
    final accessibilityData = data['accessibilityData'];
    _accessibilityData = accessibilityData is AltTextData
        ? accessibilityData
        : accessibilityData is Map
            ? AltTextData.fromMap(accessibilityData)
            : null;
    isCopy = data['isCopy'] == true;

    final [pageWidth, pageHeight] = pageDimensions;
    final rect = [
      for (final v in (data['rect'] as List? ?? const [0, 0, 0, 0]))
        (v as num).toDouble(),
    ];
    final [x, y, width, height] = getRectInCurrentCoords(rect, pageHeight);

    this.x = x / pageWidth;
    this.y = y / pageHeight;
    this.width = width / pageWidth;
    this.height = height / pageHeight;
  }

  /// Check if an existing annotation associated with this editor has been
  /// modified.
  bool get hasBeenModified =>
      annotationElementId != null && (deleted || serialize() != null);

  /// Remove this editor.
  /// It's used on ctrl+backspace action.
  void remove() {
    _focusAC?.abort();
    _focusAC = null;

    if (!isEmpty()) {
      // The editor is removed but it can be back at some point thanks to
      // undo/redo so we must commit it before.
      commit();
    }
    final parent = this.parent;
    if (parent != null) {
      parent.remove(this);
    } else {
      uiManager.removeEditor(this);
    }
    hideCommentPopup();

    _moveInDOMTimeout?.cancel();
    _moveInDOMTimeout = null;
    _stopResizing();
    removeEditToolbar();
    final telemetryTimeouts = _telemetryTimeouts;
    if (telemetryTimeouts != null) {
      for (final timeout in telemetryTimeouts.values) {
        timeout.cancel();
      }
      _telemetryTimeouts = null;
    }
    this.parent = null;
    _touchManager?.destroy();
    _touchManager = null;
    _fakeAnnotation?.remove();
    _fakeAnnotation = null;
  }

  /// Returns true if this editor can be resized.
  bool get isResizable => false;

  /// Add the resizers to this editor.
  void makeResizable() {
    if (isResizable) {
      _createResizers();
      _resizersDiv!.classList.remove('hidden');
    }
  }

  List<double>? get toolbarPosition => null;

  /// Get the position of the comment button.
  List<double>? get commentButtonPosition =>
      uiManager.direction == 'ltr' ? [1, 0] : [0, 0];

  List<double> get commentButtonPositionInPage {
    final position = commentButtonPosition ?? const [0.0, 0.0];
    final posX = position[0], posY = position[1];
    final [blX, blY, trX, trY] = getPDFRect();
    return [
      AnnotationEditor.round(blX + (trX - blX) * posX),
      AnnotationEditor.round(blY + (trY - blY) * (1 - posY)),
    ];
  }

  String? get commentButtonColor =>
      uiManager.makeCommentColor(getNonHCMColor(), opacity);

  List<double>? get commentPopupPosition =>
      _comment?.commentPopupPositionInLayer;

  set commentPopupPosition(List<double>? pos) {
    _comment?.commentPopupPositionInLayer = pos;
  }

  bool hasDefaultPopupPosition() => _comment?.hasDefaultPopupPosition() ?? true;

  double get commentButtonWidth => _comment?.commentButtonWidth ?? 0;

  web.HTMLElement? get elementBeforePopup => div;

  void setCommentButtonStates(
      {required bool selected, required bool hasPopup}) {
    _comment?.setCommentButtonStates(selected: selected, hasPopup: hasPopup);
  }

  /// onkeydown callback.
  void keydown(web.KeyboardEvent event) {
    if (!isResizable || event.target != div || event.key != 'Enter') {
      return;
    }
    uiManager.setSelected(this);
    _savedDimensions = _SavedDimensions(x, y, width, height);
    final resizersDiv = _resizersDiv!;
    final children = resizersDiv.children;
    var allResizerDivs = _allResizerDivs;
    if (allResizerDivs == null) {
      allResizerDivs = _allResizerDivs = [
        for (var i = 0; i < children.length; i++)
          children.item(i)! as web.HTMLElement,
      ];
      final signal = uiManager.signal;
      for (final div in allResizerDivs) {
        final name = div.getAttribute('data-resizer-name')!;
        div.setAttribute('role', 'spinbutton');
        addDomListener(
          div,
          'keydown',
          (e) => _resizerKeydown(e as web.KeyboardEvent),
          signal: signal,
        );
        addDomListener(
          div,
          'blur',
          (e) => _resizerBlur(e as web.FocusEvent),
          signal: signal,
        );
        addDomListener(div, 'focus', (_) => _resizerFocus(name),
            signal: signal);
        div.setAttribute('data-l10n-id', AnnotationEditor.l10nResizer[name]!);
      }
    }

    // We want to have the resizers in the visual order, so we move the first
    // (top-left) to the right place.
    final first = allResizerDivs[0];
    var firstPosition = 0;
    for (var i = 0; i < children.length; i++) {
      if (children.item(i) == first) {
        break;
      }
      firstPosition++;
    }
    final nextFirstPosition =
        (((360 - rotation + parentRotation) % 360) ~/ 90) *
            (allResizerDivs.length ~/ 4);

    if (nextFirstPosition != firstPosition) {
      // We need to reorder the resizers in the DOM in order to have the focus
      // on the top-left one.
      if (nextFirstPosition < firstPosition) {
        for (var i = 0; i < firstPosition - nextFirstPosition; i++) {
          resizersDiv.append(resizersDiv.firstElementChild!);
        }
      } else if (nextFirstPosition > firstPosition) {
        for (var i = 0; i < nextFirstPosition - firstPosition; i++) {
          resizersDiv.firstElementChild!.before(resizersDiv.lastElementChild!);
        }
      }

      var i = 0;
      for (var j = 0; j < children.length; j++) {
        final child = children.item(j)!;
        final div = allResizerDivs[i++];
        final name = div.getAttribute('data-resizer-name')!;
        child.setAttribute(
          'data-l10n-id',
          AnnotationEditor.l10nResizer[name]!,
        );
      }
    }

    _setResizerTabIndex(0);
    _isResizerEnabledForKeyboard = true;
    (resizersDiv.firstElementChild as web.HTMLElement?)
        ?.focus(web.FocusOptions(focusVisible: true));
    event.preventDefault();
    event.stopImmediatePropagation();
  }

  void _resizerKeydown(web.KeyboardEvent event) {
    AnnotationEditor.resizerKeyboardManager.exec(this, event);
  }

  void _resizerBlur(web.FocusEvent event) {
    final related = event.relatedTarget;
    final relatedParent = related != null && related.isA<web.Node>()
        ? (related as web.Node).parentNode
        : null;
    if (_isResizerEnabledForKeyboard && relatedParent != _resizersDiv) {
      _stopResizing();
    }
  }

  void _resizerFocus(String name) {
    _focusedResizerName = _isResizerEnabledForKeyboard ? name : '';
  }

  void _setResizerTabIndex(int value) {
    final allResizerDivs = _allResizerDivs;
    if (allResizerDivs == null) {
      return;
    }
    for (final div in allResizerDivs) {
      div.tabIndex = value;
    }
  }

  /// Upstream `_resizeWithKeyboard`.
  void resizeWithKeyboard(double x, double y) {
    if (!_isResizerEnabledForKeyboard) {
      return;
    }
    _resizerPointermove(_focusedResizerName, deltaX: x, deltaY: y);
  }

  void _stopResizing() {
    _isResizerEnabledForKeyboard = false;
    _setResizerTabIndex(-1);
    _addResizeToUndoStack();
  }

  /// Upstream `_stopResizingWithKeyboard`.
  void stopResizingWithKeyboard() {
    _stopResizing();
    div?.focus();
  }

  /// Select this editor.
  void select() {
    if (isSelected && editToolbar != null) {
      editToolbar!.show();
      return;
    }
    isSelected = true;
    makeResizable();
    div?.classList.add('selectedEditor');
    if (editToolbar == null) {
      unawaited(
        addEditToolbar().then((_) {
          if (div?.classList.contains('selectedEditor') ?? false) {
            // The editor can have been unselected while we were waiting for the
            // edit toolbar to be created, hence we want to be sure that this
            // editor is still selected.
            editToolbar?.show();
          }
        }),
      );
      return;
    }
    editToolbar?.show();
    _altText?.toggleAltTextBadge(false);
  }

  void focus() {
    final div = this.div;
    if (div != null && !div.contains(web.document.activeElement)) {
      Timer(Duration.zero, () {
        this.div?.focus(web.FocusOptions(preventScroll: true));
      });
    }
  }

  /// Unselect this editor.
  void unselect() {
    if (!isSelected) {
      return;
    }
    isSelected = false;
    _resizersDiv?.classList.add('hidden');
    div?.classList.remove('selectedEditor');
    if (div?.contains(web.document.activeElement) ?? false) {
      // Don't use this.div.blur() because we don't know where the focus will
      // go.
      uiManager.currentLayer?.div?.focus(
        web.FocusOptions(preventScroll: true),
      );
    }
    editToolbar?.hide();
    _altText?.toggleAltTextBadge(true);
    hideCommentPopup();
  }

  void hideCommentPopup() {
    if (hasComment) {
      uiManager.toggleComment(null);
    }
  }

  /// Update some parameters which have been changed through the UI.
  void updateParams(int type, Object? value) {}

  /// When the user disables the editing mode some editors can change some of
  /// their properties.
  void disableEditing() {}

  /// When the user enables the editing mode some editors can change some of
  /// their properties.
  void enableEditing() {}

  /// Check if the content of this editor can be changed.
  /// For example, a FreeText editor can be changed (the user can change the
  /// text), but a Stamp editor cannot.
  bool get canChangeContent => false;

  /// The editor is about to be edited.
  void enterInEditMode() {
    if (!canChangeContent) {
      return;
    }
    enableEditMode();
    div?.focus();
  }

  /// ondblclick callback.
  void dblclick(web.MouseEvent event) {
    final target = event.target;
    if (target != null &&
        target.isA<web.Element>() &&
        (target as web.Element).nodeName == 'BUTTON') {
      // Avoid entering in edit mode when clicking on the comment button.
      return;
    }
    enterInEditMode();
    parent?.updateToolbar(mode: mode, editId: uid);
  }

  /// Returns the element requiring an alt text.
  web.HTMLElement? getElementForAltText() => div;

  /// Get the div which really contains the displayed content.
  web.HTMLElement? get contentDiv => div;

  /// If true then the editor is currently edited.
  bool get isEditing => _isEditing;

  /// When set to true, it means that this editor is currently edited.
  set isEditing(bool value) {
    _isEditing = value;
    final parent = this.parent;
    if (parent == null) {
      return;
    }
    if (value) {
      parent.setSelected(this);
      parent.setActiveEditor(this);
    } else {
      parent.setActiveEditor(null);
    }
  }

  /// Upstream `static get MIN_SIZE`.
  static const double minSize = 16;

  /// Get the data to report to the telemetry when the editor is added.
  Map<String, Object?> get telemetryInitialData => {'action': 'added'};

  /// The telemetry data to use when saving/printing.
  @override
  Map<String, Object?>? get telemetryFinalData => null;

  /// Delegates to the registered [AnnotationEditorClass] of this editor.
  @override
  Map<String, Object?>? computeTelemetryFinalData(
    Map<String, Map<Object?, int>> data,
  ) {
    for (final editorClass in AnnotationEditorLayer.editorTypes) {
      if (editorClass.editorType == mode) {
        return editorClass.computeTelemetryFinalData(data);
      }
    }
    return null;
  }

  /// Upstream `_reportTelemetry`.
  void reportTelemetry(Map<String, Object?> data, [bool mustWait = false]) {
    if (mustWait) {
      final timeouts = _telemetryTimeouts ??= {};
      final action = '${data['action']}';
      timeouts[action]?.cancel();
      timeouts[action] = Timer(AnnotationEditor.telemetryTimeout, () {
        reportTelemetry(data);
        final current = _telemetryTimeouts;
        current?.remove(action);
        if (current != null && current.isEmpty) {
          _telemetryTimeouts = null;
        }
      });
      return;
    }
    final type = data['type'];
    if (type == null || type == '') {
      data['type'] = editorType;
    }
    uiManager.eventBus.dispatch('reporttelemetry', {
      'source': this,
      'details': {
        'type': 'editing',
        'data': data,
      },
    });
  }

  /// Show or hide this editor.
  void show([bool? visible]) {
    final value = visible ?? isVisible;
    div?.classList.toggle('hidden', !value);
    isVisible = value;
  }

  void enable() {
    div?.tabIndex = 0;
    _disabled = false;
  }

  void disable() {
    div?.tabIndex = -1;
    _disabled = true;
  }

  void updateFakeAnnotationElement(EditorAnnotationLayer annotationLayer) {
    if (_fakeAnnotation == null && !deleted) {
      _fakeAnnotation = annotationLayer.addFakeAnnotation(this);
      return;
    }
    if (deleted) {
      _fakeAnnotation?.remove();
      _fakeAnnotation = null;
      return;
    }
    if (hasEditedComment || hasBeenMoved || hasBeenResized) {
      _fakeAnnotation?.updateEdited(rect: getPDFRect(), popup: comment);
    }
  }

  /// Render an annotation in the annotation layer.
  web.HTMLElement? renderAnnotationElement(EditableAnnotation annotation) {
    if (deleted) {
      annotation.hide();
      return null;
    }
    final container = annotation.container;
    var content =
        container.querySelector('.annotationContent') as web.HTMLElement?;
    if (content == null) {
      content = web.document.createElement('div') as web.HTMLDivElement;
      content.classList
        ..add('annotationContent')
        ..add(editorType);
      container.prepend(content);
    } else if (content.nodeName == 'CANVAS') {
      final canvas = content;
      content = web.document.createElement('div') as web.HTMLDivElement;
      content.classList
        ..add('annotationContent')
        ..add(editorType);
      canvas.before(content);
    }

    return content;
  }

  void resetAnnotationElement(EditableAnnotation annotation) {
    final firstElementChild = annotation.container.firstElementChild;
    if (firstElementChild?.nodeName == 'DIV' &&
        firstElementChild!.classList.contains('annotationContent')) {
      firstElementChild.remove();
    }
  }
}

/// This class is used to fake an editor which has been deleted.
class FakeEditor extends AnnotationEditor {
  FakeEditor(super.params) {
    deleted = true;
  }

  @override
  String get editorType => '';

  @override
  int get mode => AnnotationEditorType.none;

  @override
  Map<String, Object?>? serialize({
    bool isForCopying = false,
    Object? context,
  }) =>
      serializeDeleted();
}
