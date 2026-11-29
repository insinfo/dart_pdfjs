// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `web/comment_manager.js`: the comment dialog, the comment popup
/// and the comments sidebar used by the annotation editors and by the
/// popups of the existing annotations.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;

import 'package:dart_pdfjs/pdfjs_web.dart'
    show
        AnnotationCommentManager,
        AnnotationEditor,
        AnnotationEditorType,
        AnnotationEditorUIManager,
        CSSConstants,
        CommentDialogOptions,
        EditorCommentData,
        EditorCommentManager,
        PDFDateString,
        PopupElement,
        Util,
        applyOpacity,
        findContrastColor,
        mathClamp,
        noContextMenu,
        renderRichText,
        stopEvent;
import 'package:web/web.dart' as web;

import 'event_utils.dart';
import 'overlay_manager.dart';
import 'pdf_link_service.dart';
import 'sidebar.dart';
import 'ui_utils.dart' show binarySearchFirstItem;
import 'package:dart_pdfjs/src/display/mouse_event_coordinates.dart';

/// The elements of the `#commentManagerDialog` dialog
/// (`appConfig.editCommentDialog`).
class CommentDialogElements {
  const CommentDialogElements({
    required this.dialog,
    required this.toolbar,
    required this.title,
    required this.textInput,
    required this.cancelButton,
    required this.saveButton,
  });

  /// Builds the elements from a configuration group (see
  /// `getViewerConfiguration`: keys `dialog`, `toolbar`, `title`,
  /// `textInput`, `cancelButton` and `saveButton`), or returns `null` when
  /// one of them is missing.
  static CommentDialogElements? fromMap(Map<String, web.Element?> map) {
    final dialog = map['dialog'];
    final toolbar = map['toolbar'];
    final title = map['title'];
    final textInput = map['textInput'];
    final cancelButton = map['cancelButton'];
    final saveButton = map['saveButton'];
    if (dialog == null ||
        toolbar == null ||
        title == null ||
        textInput == null ||
        cancelButton == null ||
        saveButton == null) {
      return null;
    }
    return CommentDialogElements(
      dialog: dialog as web.HTMLDialogElement,
      toolbar: toolbar as web.HTMLElement,
      title: title as web.HTMLElement,
      textInput: textInput as web.HTMLTextAreaElement,
      cancelButton: cancelButton as web.HTMLButtonElement,
      saveButton: saveButton as web.HTMLButtonElement,
    );
  }

  final web.HTMLDialogElement dialog;
  final web.HTMLElement toolbar;
  final web.HTMLElement title;
  final web.HTMLTextAreaElement textInput;
  final web.HTMLButtonElement cancelButton;
  final web.HTMLButtonElement saveButton;
}

/// The elements of the comments sidebar (the `editorCommentsSidebar*`
/// elements of `appConfig.annotationEditorParams`, the toolbar
/// `#editorCommentButton` and the `commentLearnMoreUrl` option).
class CommentSidebarElements {
  const CommentSidebarElements({
    required this.sidebar,
    required this.sidebarResizer,
    required this.commentsList,
    required this.commentCount,
    required this.sidebarTitle,
    required this.closeButton,
    required this.commentToolbarButton,
    this.learnMoreUrl,
  });

  /// Builds the elements from a configuration group (see
  /// `getViewerConfiguration`: keys `editorCommentsSidebar`,
  /// `editorCommentsSidebarCount`, `editorCommentsSidebarTitle`,
  /// `editorCommentsSidebarCloseButton`, `editorCommentsSidebarList` and
  /// `editorCommentsSidebarResizer`) and the toolbar comment button
  /// (`#editorCommentButton`), or returns `null` when one of them is
  /// missing.
  static CommentSidebarElements? fromMap(
    Map<String, web.Element?> map, {
    required web.Element? commentToolbarButton,
    String? learnMoreUrl,
  }) {
    final sidebar = map['editorCommentsSidebar'];
    final commentCount = map['editorCommentsSidebarCount'];
    final sidebarTitle = map['editorCommentsSidebarTitle'];
    final closeButton = map['editorCommentsSidebarCloseButton'];
    final commentsList = map['editorCommentsSidebarList'];
    final sidebarResizer = map['editorCommentsSidebarResizer'];
    if (sidebar == null ||
        commentCount == null ||
        sidebarTitle == null ||
        closeButton == null ||
        commentsList == null ||
        sidebarResizer == null ||
        commentToolbarButton == null) {
      return null;
    }
    return CommentSidebarElements(
      sidebar: sidebar as web.HTMLElement,
      sidebarResizer: sidebarResizer as web.HTMLElement,
      commentsList: commentsList as web.HTMLElement,
      commentCount: commentCount as web.HTMLElement,
      sidebarTitle: sidebarTitle as web.HTMLElement,
      closeButton: closeButton as web.HTMLElement,
      commentToolbarButton: commentToolbarButton as web.HTMLElement,
      learnMoreUrl: learnMoreUrl,
    );
  }

  final web.HTMLElement sidebar;
  final web.HTMLElement sidebarResizer;
  final web.HTMLElement commentsList;
  final web.HTMLElement commentCount;
  final web.HTMLElement sidebarTitle;
  final web.HTMLElement closeButton;
  final web.HTMLElement commentToolbarButton;

  /// The link shown when there are no comments (`commentLearnMoreUrl`).
  final String? learnMoreUrl;
}

/// The comment manager of the viewer.
///
/// Upstream uses one object both for the annotation editors and for the
/// popups of the existing annotations (an "editor" being either an
/// `AnnotationEditor` or a `PopupElement`). In Dart this class implements
/// [EditorCommentManager] (for the [AnnotationEditorUIManager]) and
/// [annotationCommentManager] is the [AnnotationCommentManager] to give to
/// the annotation layers; both share the same dialog, popup and sidebar.
class CommentManager implements EditorCommentManager {
  CommentManager({
    required CommentDialogElements dialogElements,
    CommentSidebarElements? sidebarElements,
    required EventBus eventBus,
    PDFLinkService? linkService,
    required OverlayManager overlayManager,
    required bool ltr,
    required bool hasForcedColors,
    web.AbortSignal? globalAbortSignal,
  }) : dialogElement = dialogElements.dialog {
    final dateFormat = _CommentDateFormat();
    _dialog = _CommentDialog(dialogElements, overlayManager, eventBus, ltr);
    _popup = _CommentPopup(eventBus, dateFormat, ltr, dialogElement);
    final sidebar = _sidebar = sidebarElements == null
        ? null
        : _CommentSidebar(
            sidebarElements,
            eventBus,
            linkService,
            _popup,
            dateFormat,
            ltr,
            globalAbortSignal,
          );
    _popup.sidebar = sidebar;
    _hasForcedColors = hasForcedColors;
  }

  late final _CommentDialog _dialog;

  late final _CommentPopup _popup;

  late final _CommentSidebar? _sidebar;

  static bool _hasForcedColors = false;

  @override
  final web.HTMLDialogElement dialogElement;

  /// The [AnnotationCommentManager] given to the annotation layers: it
  /// forwards to this manager, with a `PopupElement` as the commented
  /// object.
  late final AnnotationCommentManager annotationCommentManager =
      _AnnotationCommentManager(this);

  @override
  void setSidebarUiManager(AnnotationEditorUIManager uiManager) {
    _sidebar?.setUIManager(uiManager);
  }

  @override
  void showSidebar(List<Map<String, Object?>> allComments) {
    _sidebar?.show(allComments);
  }

  @override
  void hideSidebar() {
    _sidebar?.hide();
  }

  @override
  void removeComments(List<String> uids) {
    _sidebar?.removeComments(uids);
  }

  void selectComment(String? id) {
    _sidebar?.selectComment(null, id);
  }

  void addComment(Map<String, Object?> annotation) {
    _sidebar?.addComment(annotation);
  }

  @override
  void updateComment(Map<String, Object?> data) {
    _sidebar?.updateComment(data);
  }

  @override
  void toggleCommentPopup(
    AnnotationEditor? editor,
    bool? isSelected,
    bool? visibility,
  ) {
    _toggleCommentPopup(
      editor == null ? null : _EditorTarget(editor),
      isSelected ?? false,
      visibility,
      true,
    );
  }

  void _toggleCommentPopup(
    _CommentTarget? editor,
    bool isSelected,
    bool? visibility,
    bool isEditable,
  ) {
    if (isSelected) {
      selectComment(editor?.uid);
    }
    _popup.toggle(editor, isSelected, visibility, isEditable);
  }

  @override
  void destroyPopup() {
    _popup.destroy();
  }

  @override
  void updatePopupColor(AnnotationEditor editor) {
    _popup.updateColor(_EditorTarget(editor));
  }

  @override
  Future<void> showDialog(
    AnnotationEditorUIManager uiManager,
    AnnotationEditor editor,
    double posX,
    double posY,
    CommentDialogOptions options,
  ) =>
      _dialog.open(uiManager, _EditorTarget(editor), posX, posY, options);

  @override
  String? makeCommentColor(List<int> color, double? opacity) =>
      _makeCommentColor(color, opacity);

  static String? _makeCommentColor(List<num> color, num? opacity) =>
      _hasForcedColors
          ? null
          : findContrastColor(
              applyOpacity(color, opacity ?? 1),
              CSSConstants.commentForegroundColor,
            );

  @override
  void destroy() {
    _dialog.destroy();
    _sidebar?.hide();
    _popup.destroy();
  }
}

/// [AnnotationCommentManager] view of a [CommentManager].
class _AnnotationCommentManager implements AnnotationCommentManager {
  _AnnotationCommentManager(this._manager);

  final CommentManager _manager;

  @override
  void toggleCommentPopup(
    PopupElement popup,
    bool isSelected, [
    bool? visibility,
    bool? isEditable,
  ]) {
    _manager._toggleCommentPopup(
      _PopupTarget(popup),
      isSelected,
      visibility,
      isEditable ?? true,
    );
  }

  @override
  String? makeCommentColor(List<int> color, double? opacity) =>
      _manager.makeCommentColor(color, opacity);

  @override
  Future<void> showDialog(
    PopupElement popup,
    double posX,
    double posY,
    CommentDialogOptions options,
  ) =>
      _manager._dialog.open(null, _PopupTarget(popup), posX, posY, options);
}

// ---------------------------------------------------------------------------
// The commented object: an annotation editor or the popup of an existing
// annotation (upstream relies on duck typing).
// ---------------------------------------------------------------------------

sealed class _CommentTarget {
  const _CommentTarget();

  Object get _target;

  /// The id used by the sidebar (`editor.uid`; `undefined` for a popup).
  String? get uid;

  Map<String, Object?> getData();

  /// Upstream `editor.comment = text`.
  void setComment(String? text);

  /// The saved comment data, used for the undo of a deletion (upstream
  /// `editor.comment`, whose `text` is `undefined` for a popup).
  EditorCommentData? get savedComment;

  /// Upstream `editor._uiManager.deleteComment(editor, savedData)`.
  void deleteComment(EditorCommentData savedData);

  List<double>? get commentPopupPosition;

  set commentPopupPosition(List<double>? pos);

  void editComment(Map<String, Object?> options);

  web.HTMLElement? get elementBeforePopup;

  void focus();

  bool hasDefaultPopupPosition();

  void setCommentButtonStates({required bool selected, required bool hasPopup});

  double get commentButtonWidth;

  web.DOMRect get parentBoundingClientRect;

  void focusCommentButton();

  @override
  bool operator ==(Object other) =>
      other is _CommentTarget && identical(other._target, _target);

  @override
  int get hashCode => identityHashCode(_target);
}

final class _EditorTarget extends _CommentTarget {
  const _EditorTarget(this.editor);

  final AnnotationEditor editor;

  @override
  Object get _target => editor;

  @override
  String get uid => editor.uid;

  @override
  Map<String, Object?> getData() => editor.getData();

  @override
  void setComment(String? text) => editor.setComment(text);

  @override
  EditorCommentData? get savedComment => editor.comment;

  @override
  void deleteComment(EditorCommentData savedData) =>
      editor.uiManager.deleteComment(editor, savedData);

  @override
  List<double>? get commentPopupPosition => editor.commentPopupPosition;

  @override
  set commentPopupPosition(List<double>? pos) =>
      editor.commentPopupPosition = pos;

  @override
  void editComment(Map<String, Object?> options) {
    unawaited(editor.editComment(options));
  }

  @override
  web.HTMLElement? get elementBeforePopup => editor.elementBeforePopup;

  @override
  void focus() => editor.focus();

  @override
  bool hasDefaultPopupPosition() => editor.hasDefaultPopupPosition();

  @override
  void setCommentButtonStates({
    required bool selected,
    required bool hasPopup,
  }) =>
      editor.setCommentButtonStates(selected: selected, hasPopup: hasPopup);

  @override
  double get commentButtonWidth => editor.commentButtonWidth;

  @override
  web.DOMRect get parentBoundingClientRect => editor.parentBoundingClientRect;

  @override
  void focusCommentButton() => editor.focusCommentButton();
}

final class _PopupTarget extends _CommentTarget {
  const _PopupTarget(this.popup);

  final PopupElement popup;

  @override
  Object get _target => popup;

  @override
  String? get uid => null;

  @override
  Map<String, Object?> getData() => popup.getData();

  @override
  void setComment(String? text) => popup.comment = text;

  @override
  EditorCommentData? get savedComment => null;

  @override
  void deleteComment(EditorCommentData savedData) => popup.comment = null;

  @override
  List<double> get commentPopupPosition => popup.commentPopupPosition;

  @override
  set commentPopupPosition(List<double>? pos) =>
      popup.commentPopupPosition = pos;

  @override
  void editComment(Map<String, Object?> options) => popup.editComment(options);

  @override
  web.HTMLElement? get elementBeforePopup => popup.elementBeforePopup;

  @override
  void focus() => popup.focus();

  @override
  bool hasDefaultPopupPosition() => popup.hasDefaultPopupPosition();

  @override
  void setCommentButtonStates({
    required bool selected,
    required bool hasPopup,
  }) =>
      popup.setCommentButtonStates(selected: selected, hasPopup: hasPopup);

  @override
  double get commentButtonWidth => popup.commentButtonWidth;

  @override
  web.DOMRect get parentBoundingClientRect => popup.parentBoundingClientRect;

  @override
  void focusCommentButton() => popup.focusCommentButton();
}

// ---------------------------------------------------------------------------
// Helpers.
// ---------------------------------------------------------------------------

@JS('Intl.DateTimeFormat')
extension type _JSDateTimeFormat._(JSObject _) implements JSObject {
  external factory _JSDateTimeFormat(
    JSArray<JSString> locales,
    JSAny? options,
  );

  external String format(JSNumber date);
}

@JS('Date')
extension type _JSDate._(JSObject _) implements JSObject {
  external factory _JSDate(JSNumber time);

  external String toISOString();
}

/// `new Intl.DateTimeFormat(undefined, { dateStyle: "long" })`.
class _CommentDateFormat {
  final _JSDateTimeFormat _format = _JSDateTimeFormat(
    <JSString>[].toJS,
    <String, Object?>{'dateStyle': 'long'}.jsify(),
  );

  String format(DateTime date) =>
      _format.format(date.millisecondsSinceEpoch.toJS);
}

/// JavaScript truthiness of an annotation data value.
bool _truthy(Object? value) => switch (value) {
      null => false,
      final bool b => b,
      final String s => s.isNotEmpty,
      final num n => n != 0 && !n.isNaN,
      _ => true,
    };

/// `contentsObj?.str` / `richText?.str`.
Object? _str(Object? obj) => obj is Map ? obj['str'] : null;

List<num>? _color(Object? color) =>
    color is List ? [for (final c in color) c as num] : null;

num? _opacity(Object? opacity) => opacity is num ? opacity : null;

List<num> _rect(Map<String, Object?> annotation) =>
    [for (final v in annotation['rect']! as List) v as num];

int _pageIndex(Map<String, Object?> annotation) =>
    (annotation['pageIndex']! as num).toInt();

/// `richText?.str && (!contentsObj?.str || richText.str === contentsObj.str)
/// ? richText.html : contentsObj?.str`.
Object? _commentHtml(Object? richText, Object? contentsObj) {
  final richStr = _str(richText);
  final contentsStr = _str(contentsObj);
  return _truthy(richStr) && (!_truthy(contentsStr) || richStr == contentsStr)
      ? (richText! as Map)['html']
      : contentsStr;
}

String _commentDir(Object? contentsObj) {
  final dir = contentsObj is Map ? contentsObj['dir'] : null;
  return dir is String && dir.isNotEmpty ? dir : 'auto';
}

/// `parseFloat` of a CSS length.
double _parseFloat(String value) =>
    double.tryParse(
      RegExp(r'^\s*[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?')
              .firstMatch(value)
              ?.group(0) ??
          '',
    ) ??
    double.nan;

void _focus(web.Element? element) {
  (element as web.HTMLElement?)?.focus();
}

/// `{ signal }` options of `addEventListener`.
web.AddEventListenerOptions _signalOptions(web.AbortSignal signal) =>
    web.AddEventListenerOptions(signal: signal);

// ---------------------------------------------------------------------------
// CommentSidebar.
// ---------------------------------------------------------------------------

class _CommentSidebar extends Sidebar {
  _CommentSidebar(
    CommentSidebarElements elements,
    EventBus eventBus,
    PDFLinkService? linkService,
    _CommentPopup popup,
    _CommentDateFormat dateFormat,
    bool ltr,
    web.AbortSignal? globalAbortSignal,
  )   : _sidebarTitle = elements.sidebarTitle,
        _commentsList = elements.commentsList,
        _commentCount = elements.commentCount,
        _learnMoreUrl = elements.learnMoreUrl,
        _linkService = linkService,
        _closeButton = elements.closeButton,
        _popup = popup,
        _dateFormat = dateFormat,
        _eventBus = eventBus,
        super(
          SidebarElements(
            sidebar: elements.sidebar,
            resizer: elements.sidebarResizer,
            toggleButton: elements.commentToolbarButton,
          ),
          ltr: ltr,
          isResizerOnTheLeft: true,
          globalAbortSignal: globalAbortSignal,
        ) {
    elements.closeButton.addEventListener(
      'click',
      ((web.Event _) {
        eventBus.dispatch('switchannotationeditormode', <String, Object?>{
          'source': this,
          'mode': AnnotationEditorType.none,
        });
      }).toJS,
    );
    final keyDownCallback = ((web.KeyboardEvent e) {
      if (e.key == 'ArrowDown' || e.key == 'Home' || e.key == 'F6') {
        _focus(_commentsList.firstElementChild);
        stopEvent(e);
      } else if (e.key == 'ArrowUp' || e.key == 'End') {
        _focus(_commentsList.lastElementChild);
        stopEvent(e);
      }
    }).toJS;
    elements.commentToolbarButton.addEventListener('keydown', keyDownCallback);
    elements.sidebar.addEventListener('keydown', keyDownCallback);
  }

  List<Map<String, Object?>>? _annotations;

  final EventBus _eventBus;

  final web.HTMLElement _closeButton;

  final web.HTMLElement _commentsList;

  final web.HTMLElement _commentCount;

  final _CommentDateFormat _dateFormat;

  final web.HTMLElement _sidebarTitle;

  final String? _learnMoreUrl;

  final PDFLinkService? _linkService;

  final _CommentPopup _popup;

  Map<web.Element, Map<String, Object?>>? _elementsToAnnotations;

  Map<String, web.HTMLElement>? _idsToElements;

  AnnotationEditorUIManager? _uiManager;

  void setUIManager(AnnotationEditorUIManager uiManager) {
    _uiManager = uiManager;
  }

  void show(List<Map<String, Object?>> annotations) {
    _elementsToAnnotations = Map.identity();
    _idsToElements = {};
    // Upstream sorts the given array in place; a copy is sorted here so that
    // an unmodifiable list can be passed.
    final sorted = _annotations = List.of(annotations)..sort(_sortComments);
    if (sorted.isNotEmpty) {
      final fragment = web.document.createDocumentFragment();
      for (final annotation in sorted) {
        fragment.append(_createCommentElement(annotation));
      }

      _setCommentsCount(fragment);
      _commentsList.append(fragment);
    } else {
      _setCommentsCount();
    }
    sidebar.hidden = false.toJS;
    _eventBus.dispatch('reporttelemetry', <String, Object?>{
      'source': this,
      'details': <String, Object?>{
        'type': 'commentSidebar',
        'data': <String, Object?>{'numberOfAnnotations': sorted.length},
      },
    });
  }

  void hide() {
    sidebar.hidden = true.toJS;
    _commentsList.textContent = '';
    _elementsToAnnotations = null;
    _idsToElements = null;
    _annotations = null;
  }

  void removeComments(List<String> ids) {
    final idsToElements = _idsToElements;
    if (ids.isEmpty || idsToElements == null) {
      return;
    }
    if (idsToElements.keys.toSet().difference(ids.toSet()).isEmpty) {
      _removeAll();
      return;
    }
    for (final id in ids) {
      _removeComment(id);
    }
  }

  void focusComment(String id) {
    final element = _idsToElements?[id];
    if (element == null) {
      return;
    }
    sidebar.scrollTop = (element.offsetTop - sidebar.offsetTop).toDouble();
    _toggleSelected(element);
  }

  void updateComment(Map<String, Object?> annotation) {
    final idsToElements = _idsToElements;
    if (idsToElements == null) {
      return;
    }
    final id = annotation['id']! as String;
    final creationDate = annotation['creationDate'];
    final modificationDate = annotation['modificationDate'];
    final richText = annotation['richText'];
    final contentsObj = annotation['contentsObj'];
    final popupRef = annotation['popupRef'];

    if (!_truthy(popupRef) ||
        (!_truthy(richText) && !_truthy(_str(contentsObj)))) {
      _removeComment(id);
    }

    final element = idsToElements[id];
    if (element == null) {
      return;
    }
    final annotations = _annotations!;
    final prevAnnotation = _elementsToAnnotations![element]!;
    var index = binarySearchFirstItem(
      annotations,
      (a) => _sortComments(a, prevAnnotation) >= 0,
    );
    if (index >= annotations.length) {
      return;
    }

    _setDate(
      element.firstElementChild! as web.HTMLTimeElement,
      _truthy(modificationDate) ? modificationDate : creationDate,
    );
    _setText(element.lastElementChild!, richText, contentsObj);

    annotations.removeAt(index);
    index = binarySearchFirstItem(
      annotations,
      (a) => _sortComments(a, annotation) >= 0,
    );
    annotations.insert(index, annotation);
    // Dart: keep the element → annotation map in sync (upstream keeps the
    // previous annotation, so a second update of the same comment would look
    // for a stale entry).
    _elementsToAnnotations![element] = annotation;
    // Dart: detach the element first, so that [index] (computed without the
    // annotation) matches the remaining children (upstream misplaces a
    // comment moving down the list).
    element.remove();
    final children = _commentsList.children;
    if (index >= children.length) {
      _commentsList.append(element);
    } else {
      _commentsList.insertBefore(element, children.item(index));
    }
  }

  void _removeComment(String id) {
    final element = _idsToElements?[id];
    if (element == null) {
      return;
    }
    final annotations = _annotations!;
    final annotation = _elementsToAnnotations![element]!;
    final index = binarySearchFirstItem(
      annotations,
      (a) => _sortComments(a, annotation) >= 0,
    );
    if (index >= annotations.length) {
      return;
    }
    annotations.removeAt(index);
    element.remove();
    _idsToElements!.remove(id);
    _setCommentsCount();
  }

  void _removeAll() {
    _commentsList.textContent = '';
    _elementsToAnnotations = Map.identity();
    _idsToElements!.clear();
    _annotations!.clear();
    _setCommentsCount();
  }

  void _toggleSelected(web.Element? element) {
    final children = _commentsList.children;
    for (var i = 0, ii = children.length; i < ii; i++) {
      final el = children.item(i)!;
      el.classList.toggle('selected', element != null && el == element);
    }
  }

  void selectComment(web.HTMLElement? element, [String? id]) {
    final idsToElements = _idsToElements;
    if (idsToElements == null) {
      return;
    }
    final hasNoElement = element == null;
    element ??= idsToElements[id];
    _toggleSelected(element);
    if (hasNoElement) {
      element?.scrollIntoView(
        web.ScrollIntoViewOptions(behavior: 'instant', block: 'center'),
      );
    }
  }

  void addComment(Map<String, Object?> annotation) {
    final idsToElements = _idsToElements;
    // Dart: upstream throws when the sidebar isn't shown.
    if (idsToElements == null || idsToElements.containsKey(annotation['id'])) {
      return;
    }
    final popupRef = annotation['popupRef'];
    final contentsObj = annotation['contentsObj'];
    if (!_truthy(popupRef) || !_truthy(_str(contentsObj))) {
      return;
    }
    final annotations = _annotations!;
    final commentItem = _createCommentElement(annotation);
    if (annotations.isEmpty) {
      _commentsList.replaceChildren(commentItem);
      annotations.add(annotation);
      _setCommentsCount();
      return;
    }
    final index = binarySearchFirstItem(
      annotations,
      (a) => _sortComments(a, annotation) >= 0,
    );
    annotations.insert(index, annotation);
    final children = _commentsList.children;
    if (index >= children.length) {
      _commentsList.append(commentItem);
    } else {
      _commentsList.insertBefore(commentItem, children.item(index));
    }
    _setCommentsCount();
  }

  void _setCommentsCount([web.Node? container]) {
    container ??= _commentsList;
    final count = _idsToElements!.length;
    _sidebarTitle.setAttribute(
      'data-l10n-args',
      jsonEncode(<String, Object?>{'count': count}),
    );
    _commentCount.textContent = '$count';
    if (count == 0) {
      container.appendChild(_createZeroCommentElement());
    }
  }

  web.HTMLLIElement _createZeroCommentElement() {
    final commentItem = web.document.createElement('li') as web.HTMLLIElement;
    commentItem.classList
      ..add('sidebarComment')
      ..add('noComments');
    final textDiv = web.document.createElement('div') as web.HTMLDivElement;
    textDiv.className = 'sidebarCommentText';
    textDiv.setAttribute(
      'data-l10n-id',
      'pdfjs-editor-comments-sidebar-no-comments1',
    );
    commentItem.append(textDiv);
    final learnMoreUrl = _learnMoreUrl;
    if (learnMoreUrl != null && learnMoreUrl.isNotEmpty) {
      final a = web.document.createElement('a') as web.HTMLAnchorElement;
      a.setAttribute(
        'data-l10n-id',
        'pdfjs-editor-comments-sidebar-no-comments-link',
      );
      a.href = learnMoreUrl;
      a.target = '_blank';
      a.rel = 'noopener noreferrer';
      commentItem.append(a);
    }
    return commentItem;
  }

  void _setDate(web.HTMLTimeElement element, Object? date) {
    final dateObj = PDFDateString.toDateObject(date);
    // Dart: upstream throws on a missing date.
    if (dateObj == null) {
      element.dateTime = '';
      element.textContent = '';
      return;
    }
    element.dateTime =
        _JSDate(dateObj.millisecondsSinceEpoch.toJS).toISOString();
    element.textContent = _dateFormat.format(dateObj);
  }

  void _setText(web.Element element, Object? richText, Object? contentsObj) {
    element.textContent = '';
    renderRichText(
      html: _commentHtml(richText, contentsObj),
      dir: _commentDir(contentsObj),
      className: 'richText',
      container: element,
    );
  }

  web.HTMLLIElement _createCommentElement(Map<String, Object?> annotation) {
    final id = annotation['id']! as String;
    final creationDate = annotation['creationDate'];
    final modificationDate = annotation['modificationDate'];
    final richText = annotation['richText'];
    final contentsObj = annotation['contentsObj'];
    final color = _color(annotation['color']);
    final opacity = _opacity(annotation['opacity']);
    final commentItem = web.document.createElement('li') as web.HTMLLIElement;
    commentItem.role = 'button';
    commentItem.className = 'sidebarComment';
    commentItem.tabIndex = -1;
    commentItem.style.backgroundColor = (color != null
            ? CommentManager._makeCommentColor(color, opacity)
            : null) ??
        '';
    final dateDiv = web.document.createElement('time') as web.HTMLTimeElement;
    _setDate(
      dateDiv,
      _truthy(modificationDate) ? modificationDate : creationDate,
    );

    final textDiv = web.document.createElement('div') as web.HTMLDivElement;
    textDiv.className = 'sidebarCommentText';
    _setText(textDiv, richText, contentsObj);

    commentItem.append(dateDiv);
    commentItem.append(textDiv);
    commentItem.addEventListener(
      'click',
      ((web.Event _) {
        unawaited(_commentClick(commentItem));
      }).toJS,
    );
    commentItem.addEventListener(
      'keydown',
      ((web.KeyboardEvent e) => _commentKeydown(e, commentItem)).toJS,
    );

    _elementsToAnnotations![commentItem] = annotation;
    _idsToElements![id] = commentItem;
    return commentItem;
  }

  Future<void> _commentClick(web.HTMLElement currentTarget) async {
    if (currentTarget.classList.contains('selected')) {
      currentTarget.classList.remove('selected');
      _popup.hide();
      return;
    }
    final annotation = _elementsToAnnotations?[currentTarget];
    if (annotation == null) {
      return;
    }
    _popup.hide();
    final id = annotation['id']! as String;
    final pageIndex = _pageIndex(annotation);
    final rect = _rect(annotation);
    final pageNumber = pageIndex + 1;
    final pageVisiblePromise = _uiManager?.waitForEditorsRendered(pageNumber);
    // TODO: upstream passes `{ center: "both" }`, which isn't supported by
    // `PDFLinkService.goToXY` in Dart yet.
    _linkService?.goToXY(pageNumber, rect[0], rect[3]);
    selectComment(currentTarget);
    await pageVisiblePromise;
    _uiManager?.selectComment(pageIndex, id);
  }

  void _commentKeydown(web.KeyboardEvent e, web.HTMLElement currentTarget) {
    switch (e.key) {
      case 'ArrowDown':
        _focus(
          currentTarget.nextElementSibling ?? _commentsList.firstElementChild,
        );
        stopEvent(e);
      case 'ArrowUp':
        _focus(
          currentTarget.previousElementSibling ??
              _commentsList.lastElementChild,
        );
        stopEvent(e);
      case 'Home':
        _focus(_commentsList.firstElementChild);
        stopEvent(e);
      case 'End':
        _focus(_commentsList.lastElementChild);
        stopEvent(e);
      case 'Enter':
      case ' ':
        unawaited(_commentClick(currentTarget));
        stopEvent(e);
      case 'ShiftTab':
        _closeButton.focus();
        stopEvent(e);
    }
  }

  int _sortComments(Map<String, Object?> a, Map<String, Object?> b) {
    final dateA = PDFDateString.toDateObject(
      _truthy(a['modificationDate'])
          ? a['modificationDate']
          : a['creationDate'],
    );
    final dateB = PDFDateString.toDateObject(
      _truthy(b['modificationDate'])
          ? b['modificationDate']
          : b['creationDate'],
    );
    // As upstream, the dates are compared by identity: two dates parsed from
    // strings are never identical, hence equal dates aren't tie-broken.
    if (!identical(dateA, dateB)) {
      if (dateA != null && dateB != null) {
        return dateB.millisecondsSinceEpoch - dateA.millisecondsSinceEpoch;
      }
      return dateA != null ? -1 : 1;
    }
    final pageIndexA = _pageIndex(a), pageIndexB = _pageIndex(b);
    if (pageIndexA != pageIndexB) {
      return pageIndexA - pageIndexB;
    }
    final rectA = _rect(a), rectB = _rect(b);
    if (rectA[3] != rectB[3]) {
      return (rectB[3] - rectA[3]).sign.toInt();
    }
    if (rectA[0] != rectB[0]) {
      return (rectA[0] - rectB[0]).sign.toInt();
    }
    if (rectA[1] != rectB[1]) {
      return (rectB[1] - rectA[1]).sign.toInt();
    }
    if (rectA[2] != rectB[2]) {
      return (rectA[2] - rectB[2]).sign.toInt();
    }
    return (a['id']! as String).compareTo(b['id']! as String);
  }
}

// ---------------------------------------------------------------------------
// CommentDialog.
// ---------------------------------------------------------------------------

class _CommentDialog {
  _CommentDialog(
    CommentDialogElements elements,
    OverlayManager overlayManager,
    EventBus eventBus,
    bool ltr,
  )   : _dialog = elements.dialog,
        _textInput = elements.textInput,
        _overlayManager = overlayManager,
        _eventBus = eventBus,
        _saveButton = elements.saveButton,
        _title = elements.title,
        _isLTR = ltr {
    final dialog = elements.dialog;
    final textInput = elements.textInput;
    final saveButton = elements.saveButton;
    final toolbar = elements.toolbar;

    final finishBound = ((web.Event _) => _finish()).toJS;
    dialog.addEventListener('close', finishBound);
    dialog.addEventListener(
      'contextmenu',
      ((web.Event e) {
        if (!identical(e.target, _textInput)) {
          e.preventDefault();
        }
      }).toJS,
    );
    elements.cancelButton.addEventListener('click', finishBound);
    saveButton.addEventListener(
      'click',
      ((web.Event _) {
        unawaited(_save());
      }).toJS,
    );

    textInput.addEventListener(
      'input',
      ((web.Event _) {
        saveButton.disabled = textInput.value == _previousText;
      }).toJS,
    );
    textInput.addEventListener(
      'keydown',
      ((web.KeyboardEvent e) {
        if ((e.ctrlKey || e.metaKey) &&
            e.key == 'Enter' &&
            !saveButton.disabled) {
          unawaited(_save());
        }
      }).toJS,
    );

    // Make the dialog draggable.
    web.AbortController? pointerMoveAC;
    void cancelDrag() {
      dialog.classList.remove('dragging');
      pointerMoveAC?.abort();
      pointerMoveAC = null;
    }

    toolbar.addEventListener(
      'pointerdown',
      ((web.PointerEvent e) {
        if (pointerMoveAC != null) {
          cancelDrag();
          return;
        }
        final clientX = e.exactClientX, clientY = e.exactClientY;
        stopEvent(e);
        _prevDragX = clientX;
        _prevDragY = clientY;
        final controller = pointerMoveAC = web.AbortController();
        final signal = controller.signal;
        final innerHeight = web.window.innerHeight;
        final innerWidth = web.window.innerWidth;
        dialog.classList.add('dragging');
        web.window.addEventListener(
          'pointermove',
          ((web.PointerEvent ev) {
            if (pointerMoveAC == null) {
              return;
            }
            final x = ev.exactClientX, y = ev.exactClientY;
            _setPosition(
              _dialogX + (x - _prevDragX) / innerWidth,
              _dialogY + (y - _prevDragY) / innerHeight,
            );
            _prevDragX = x;
            _prevDragY = y;
            stopEvent(ev);
          }).toJS,
          _signalOptions(signal),
        );
        web.window.addEventListener(
          'blur',
          ((web.Event _) => cancelDrag()).toJS,
          _signalOptions(signal),
        );
        web.window.addEventListener(
          'pointerup',
          ((web.Event ev) {
            if (pointerMoveAC != null) {
              cancelDrag();
              stopEvent(ev);
            }
          }).toJS,
          _signalOptions(signal),
        );
      }).toJS,
    );

    unawaited(overlayManager.register(dialog));
  }

  final web.HTMLDialogElement _dialog;

  _CommentTarget? _editor;

  final OverlayManager _overlayManager;

  String _previousText = '';

  String _commentText = '';

  final web.HTMLTextAreaElement _textInput;

  final web.HTMLElement _title;

  final web.HTMLButtonElement _saveButton;

  AnnotationEditorUIManager? _uiManager;

  double _prevDragX = 0;

  double _prevDragY = 0;

  double _dialogX = 0;

  double _dialogY = 0;

  final bool _isLTR;

  final EventBus _eventBus;

  Future<void> open(
    AnnotationEditorUIManager? uiManager,
    _CommentTarget editor,
    double posX,
    double posY,
    CommentDialogOptions? options,
  ) async {
    _uiManager = uiManager;
    _editor = editor;
    final data = editor.getData();
    final str = _str(data['contentsObj']) as String?;
    final color = _color(data['color']);
    final opacity = _opacity(data['opacity']);
    final dialogStyle = _dialog.style;
    if (color != null) {
      dialogStyle.backgroundColor =
          CommentManager._makeCommentColor(color, opacity) ?? '';
      dialogStyle.borderColor = Util.makeHexColor(
        color[0].toInt(),
        color[1].toInt(),
        color[2].toInt(),
      );
    } else {
      dialogStyle.backgroundColor = dialogStyle.borderColor = '';
    }
    _commentText = str ?? '';
    final textInput = _textInput;
    textInput.value = _previousText = _commentText;
    if (str != null && str.isNotEmpty) {
      _title.setAttribute(
        'data-l10n-id',
        'pdfjs-editor-edit-comment-dialog-title-when-editing',
      );
      _saveButton.setAttribute(
        'data-l10n-id',
        'pdfjs-editor-edit-comment-dialog-save-button-when-editing',
      );
    } else {
      _title.setAttribute(
        'data-l10n-id',
        'pdfjs-editor-edit-comment-dialog-title-when-adding',
      );
      _saveButton.setAttribute(
        'data-l10n-id',
        'pdfjs-editor-edit-comment-dialog-save-button-when-adding',
      );
    }
    final height = options?.extra['height'];
    final optionsHeight = height is num && height != 0 && !height.isNaN
        ? height.toDouble()
        : null;
    if (optionsHeight != null) {
      textInput.style.height = '${optionsHeight}px';
    }
    _uiManager?.removeEditListeners();
    _saveButton.disabled = true;
    final parentDimensions = options?.parentDimensions;
    final innerHeight = web.window.innerHeight;
    final innerWidth = web.window.innerWidth;
    if (editor.hasDefaultPopupPosition()) {
      final (:dialogWidth, :dialogHeight) = _dialogDimensions;
      if (parentDimensions != null) {
        if (_isLTR &&
            posX + dialogWidth >
                math.min(
                  parentDimensions.x + parentDimensions.width,
                  innerWidth,
                )) {
          final buttonWidth = editor.commentButtonWidth;
          posX -= dialogWidth - buttonWidth * parentDimensions.width;
        } else if (!_isLTR) {
          final buttonWidth =
              editor.commentButtonWidth * parentDimensions.width;
          if (posX - dialogWidth < math.max(0, parentDimensions.x)) {
            posX = math.max(0, posX);
          } else {
            posX -= dialogWidth - buttonWidth;
          }
        }
      }
      final height = math.max(dialogHeight, optionsHeight ?? 0);
      if (posY + height > innerHeight) {
        posY = innerHeight - height;
      }
      if (posY < 0) {
        posY = 0;
      }
    }

    posX = mathClamp(posX / innerWidth, 0, 1).toDouble();
    posY = mathClamp(posY / innerHeight, 0, 1).toDouble();
    _setPosition(posX, posY);

    await _overlayManager.open(_dialog);
    textInput.focus();
  }

  Future<void> _save() async {
    _editor!.setComment(_textInput.value);
    _finish();
  }

  late final ({double dialogWidth, double dialogHeight}) _dialogDimensions =
      _computeDialogDimensions();

  ({double dialogWidth, double dialogHeight}) _computeDialogDimensions() {
    final dialog = _dialog;
    final style = dialog.style;
    style.opacity = '0';
    style.display = 'block';
    final rect = dialog.getBoundingClientRect();
    style.opacity = style.display = '';
    return (dialogWidth: rect.width, dialogHeight: rect.height);
  }

  void _setPosition(double x, double y) {
    _dialogX = x;
    _dialogY = y;
    final style = _dialog.style;
    style.left = '${100 * x}%';
    style.top = '${100 * y}%';
  }

  void _finish() {
    final editor = _editor;
    if (editor == null) {
      return;
    }
    final edited = _textInput.value != _commentText;
    _eventBus.dispatch('reporttelemetry', <String, Object?>{
      'source': this,
      'details': <String, Object?>{
        'type': 'comment',
        'data': <String, Object?>{'edited': edited},
      },
    });

    editor.focusCommentButton();
    _editor = null;
    _textInput.value = _previousText = _commentText = '';
    unawaited(_overlayManager.closeIfActive(_dialog));
    _textInput.style.height = '';
    _uiManager?.addEditListeners();
    _uiManager = null;
  }

  void destroy() {
    _uiManager = null;
    _editor = null;
    _finish();
  }
}

// ---------------------------------------------------------------------------
// CommentPopup.
// ---------------------------------------------------------------------------

class _CommentPopup {
  _CommentPopup(
    this._eventBus,
    this._dateFormat,
    this._isLTR,
    this._commentDialog,
  );

  web.HTMLDivElement? _buttonsContainer;

  final EventBus _eventBus;

  final web.HTMLElement _commentDialog;

  final _CommentDateFormat _dateFormat;

  _CommentTarget? _editor;

  final bool _isLTR;

  web.HTMLDivElement? _container;

  web.HTMLDivElement? _text;

  web.HTMLTimeElement? _time;

  double _prevDragX = 0;

  double _prevDragY = 0;

  double _posX = 0;

  double _posY = 0;

  web.HTMLElement? _previousFocusedElement;

  bool _selected = false;

  bool _visible = false;

  _CommentSidebar? sidebar;

  late final double _popupWidth = _computePopupWidth();

  double _computePopupWidth() {
    final container = _createPopup();
    final style = container.style;
    style.opacity = '0';
    style.display = 'block';
    web.document.body!.append(container);
    final width = container.getBoundingClientRect().width;
    container.remove();
    style.opacity = style.display = '';
    return width;
  }

  web.HTMLDivElement _createPopup() {
    final existing = _container;
    if (existing != null) {
      return existing;
    }
    final container =
        _container = web.document.createElement('div') as web.HTMLDivElement;
    container.className = 'commentPopup';
    container.id = 'commentPopup';
    container.tabIndex = -1;
    container.role = 'dialog';
    container.ariaModal = 'false';
    container.addEventListener('contextmenu', noContextMenu.toJS);
    container.addEventListener(
      'keydown',
      ((web.KeyboardEvent e) {
        if (e.key == 'Escape') {
          toggle(_editor, true, false);
          _previousFocusedElement?.focus();
          stopEvent(e);
        }
      }).toJS,
    );
    container.addEventListener(
      'click',
      ((web.Event _) {
        container.focus();
      }).toJS,
    );

    final top = web.document.createElement('div') as web.HTMLDivElement;
    top.className = 'commentPopupTop';
    final time =
        _time = web.document.createElement('time') as web.HTMLTimeElement;
    time.className = 'commentPopupTime';

    final buttons = _buttonsContainer =
        web.document.createElement('div') as web.HTMLDivElement;
    buttons.className = 'commentPopupButtons';
    final edit = web.document.createElement('button') as web.HTMLButtonElement;
    edit.classList
      ..add('commentPopupEdit')
      ..add('toolbarButton');
    edit.tabIndex = 0;
    edit.setAttribute('data-l10n-id', 'pdfjs-editor-edit-comment-popup-button');
    edit.ariaHasPopup = 'dialog';
    edit.setProperty(
      'ariaControlsElements'.toJS,
      <web.HTMLElement>[_commentDialog].toJS,
    );
    final editLabel = web.document.createElement('span') as web.HTMLSpanElement;
    editLabel.setAttribute(
      'data-l10n-id',
      'pdfjs-editor-edit-comment-popup-button-label',
    );
    edit.append(editLabel);
    edit.addEventListener(
      'click',
      ((web.Event _) {
        final editor = _editor;
        final height = _parseFloat(web.window.getComputedStyle(_text!).height);
        toggle(editor, /* isSelected */ true, /* visibility */ false);
        editor?.editComment(<String, Object?>{'height': height});
      }).toJS,
    );
    edit.addEventListener('contextmenu', noContextMenu.toJS);

    final del = web.document.createElement('button') as web.HTMLButtonElement;
    del.classList
      ..add('commentPopupDelete')
      ..add('toolbarButton');
    del.tabIndex = 0;
    del.setAttribute(
      'data-l10n-id',
      'pdfjs-editor-delete-comment-popup-button',
    );
    final delLabel = web.document.createElement('span') as web.HTMLSpanElement;
    delLabel.setAttribute(
      'data-l10n-id',
      'pdfjs-editor-delete-comment-popup-button-label',
    );
    del.append(delLabel);
    del.addEventListener(
      'click',
      ((web.Event _) {
        _eventBus.dispatch('reporttelemetry', <String, Object?>{
          'source': this,
          'details': <String, Object?>{
            'type': 'comment',
            'data': <String, Object?>{'deleted': true},
          },
        });
        final editor = _editor;
        if (editor == null) {
          return;
        }
        final savedData = editor.savedComment;
        destroy();
        final text = savedData?.text;
        if (savedData != null && text != null && text.isNotEmpty) {
          editor.deleteComment(savedData);
        } else {
          editor.setComment(null);
        }
        editor.focus();
      }).toJS,
    );
    del.addEventListener('contextmenu', noContextMenu.toJS);
    buttons
      ..append(edit)
      ..append(del);

    top
      ..append(time)
      ..append(buttons);

    final separator = web.document.createElement('hr');

    final text =
        _text = web.document.createElement('div') as web.HTMLDivElement;
    text.className = 'commentPopupText';
    container
      ..append(top)
      ..append(separator)
      ..append(text);

    // Make the dialog draggable.
    web.AbortController? pointerMoveAC;
    void cancelDrag() {
      container.classList.remove('dragging');
      pointerMoveAC?.abort();
      pointerMoveAC = null;
    }

    top.addEventListener(
      'pointerdown',
      ((web.PointerEvent e) {
        if (pointerMoveAC != null) {
          cancelDrag();
          return;
        }
        final target = e.target;
        if (target != null && buttons.contains(target as web.Node)) {
          return;
        }
        stopEvent(e);
        final parentRect = _editor!.parentBoundingClientRect;
        final parentWidth = parentRect.width;
        final parentHeight = parentRect.height;
        _prevDragX = e.exactClientX;
        _prevDragY = e.exactClientY;
        final controller = pointerMoveAC = web.AbortController();
        final signal = controller.signal;
        container.classList.add('dragging');
        web.window.addEventListener(
          'pointermove',
          ((web.PointerEvent ev) {
            if (pointerMoveAC == null) {
              return; // Not dragging.
            }
            final x = ev.exactClientX, y = ev.exactClientY;
            _setPosition(
              _posX + (x - _prevDragX) / parentWidth,
              _posY + (y - _prevDragY) / parentHeight,
              /* correctPosition = */ false,
            );
            _prevDragX = x;
            _prevDragY = y;
            stopEvent(ev);
          }).toJS,
          _signalOptions(signal),
        );
        web.window.addEventListener(
          'blur',
          ((web.Event _) => cancelDrag()).toJS,
          _signalOptions(signal),
        );
        web.window.addEventListener(
          'pointerup',
          ((web.Event ev) {
            if (pointerMoveAC != null) {
              cancelDrag();
              stopEvent(ev);
            }
          }).toJS,
          _signalOptions(signal),
        );
      }).toJS,
    );

    return container;
  }

  void updateColor(_CommentTarget editor) {
    if (_editor != editor || !_visible) {
      return;
    }
    final data = editor.getData();
    final color = _color(data['color']);
    final opacity = _opacity(data['opacity']);
    _container!.style.backgroundColor = (color != null
            ? CommentManager._makeCommentColor(color, opacity)
            : null) ??
        '';
  }

  /// Upstream `_hide(editor)`.
  void hide([_CommentTarget? editor]) {
    final container = _createPopup();

    container.classList.toggle('hidden', true);
    container.classList.toggle('selected', false);
    (editor ?? _editor)?.setCommentButtonStates(
      selected: false,
      hasPopup: false,
    );
    _editor = null;
    _selected = false;
    _visible = false;
    _text!.textContent = '';
    sidebar?.selectComment(null);
  }

  void toggle(
    _CommentTarget? editor,
    bool isSelected, [
    bool? visibility,
    bool isEditable = true,
  ]) {
    if (editor == null) {
      destroy();
      return;
    }

    if (isSelected) {
      visibility ??= _editor == editor ? !_selected || !_visible : true;
    } else {
      if (_selected) {
        return;
      }
      visibility ??= !_visible;
    }

    if (!visibility) {
      hide(editor);
      return;
    }

    _visible = true;
    if (_editor != editor) {
      _editor?.setCommentButtonStates(selected: false, hasPopup: false);
    }

    final container = _createPopup();
    _buttonsContainer!.classList.toggle('hidden', !isEditable);
    container.classList.toggle('hidden', false);
    container.classList.toggle('selected', isSelected);
    _selected = isSelected;
    _editor = editor;
    editor.setCommentButtonStates(selected: isSelected, hasPopup: true);

    final data = editor.getData();
    final contentsObj = data['contentsObj'];
    final richText = data['richText'];
    final creationDate = data['creationDate'];
    final modificationDate = data['modificationDate'];
    final color = _color(data['color']);
    final opacity = _opacity(data['opacity']);
    container.style.backgroundColor = (color != null
            ? CommentManager._makeCommentColor(color, opacity)
            : null) ??
        '';
    final text = _text!;
    text.textContent = '';
    final html = _commentHtml(richText, contentsObj);
    if (_truthy(html)) {
      renderRichText(
        html: html,
        dir: _commentDir(contentsObj),
        className: 'richText',
        container: text,
      );
    }
    final date = PDFDateString.toDateObject(
      _truthy(modificationDate) ? modificationDate : creationDate,
    );
    _time!.textContent = date == null ? '' : _dateFormat.format(date);
    // Dart: upstream throws when the editor has no comment button.
    final [x, y] = editor.commentPopupPosition ?? const [0.0, 0.0];
    _setPosition(
      x,
      y,
      /* correctPosition = */ editor.hasDefaultPopupPosition(),
    );
    editor.elementBeforePopup?.after(container);
    container.addEventListener(
      'focus',
      ((web.FocusEvent event) {
        _previousFocusedElement = event.relatedTarget as web.HTMLElement?;
      }).toJS,
      web.AddEventListenerOptions(once: true),
    );
    if (isSelected) {
      Timer.run(() => container.focus());
    }
  }

  void _setPosition(double x, double y, bool correctPosition) {
    final editor = _editor!;
    if (!correctPosition) {
      editor.commentPopupPosition = [x, y];
    } else {
      final parentRect = editor.parentBoundingClientRect;
      final widthRatio = _popupWidth / parentRect.width;
      if ((_isLTR && x + widthRatio > 1) || (!_isLTR && x - widthRatio >= 0)) {
        final buttonWidth = editor.commentButtonWidth;
        x -= widthRatio - buttonWidth;
      }
      const margin = 0.01;
      if (_isLTR) {
        x = math.max(x, -parentRect.x / parentRect.width + margin);
      } else {
        x = math.min(
          x,
          (web.window.innerWidth - parentRect.x) / parentRect.width -
              widthRatio -
              margin,
        );
      }
    }
    _posX = x;
    _posY = y;
    final style = _container!.style;
    style.left = '${100 * x}%';
    style.top = '${100 * y}%';
  }

  void destroy() {
    hide();
    _container?.remove();
    _container = _text = null;
    _time = null;
    _prevDragX = _prevDragY = double.infinity;
    _posX = _posY = 0;
    _previousFocusedElement = null;
  }
}
