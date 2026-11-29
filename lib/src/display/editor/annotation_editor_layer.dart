// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/annotation_editor_layer.js`.
///
/// Upstream hard-codes the concrete editors
/// (`FreeTextEditor, InkEditor, StampEditor, HighlightEditor,
/// SignatureEditor`). Here they are plugged in through
/// [AnnotationEditorLayer.registerEditorType]; see `editor.dart` for the
/// contract.
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../../shared/util.dart';
import '../display_utils.dart' show PageViewport;
import '../draw_layer.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'tools.dart';
import '../mouse_event_coordinates.dart';

/// Manage all the different editors on a page.
class AnnotationEditorLayer {
  final EditorAccessibilityManager? _accessibilityManager;

  bool _allowClick = false;

  final EditorAnnotationLayer? _annotationLayer;

  web.AbortController? _clickAC;

  Timer? _editorFocusTimeoutId;

  final Map<String, AnnotationEditor> _editors = {};

  bool _hadPointerDown = false;

  bool _isDisabling = false;

  bool _isEnabling = false;

  web.AbortController? _drawingAC;

  web.HTMLElement? _focusedElement;

  /// The text layer div (upstream `#textLayer.div`).
  final web.HTMLElement? _textLayer;

  web.AbortController? _textSelectionAC;

  web.AbortController? _textLayerDblClickAC;

  double _lastPointerDownTimestamp = -1;

  final AnnotationEditorUIManager _uiManager;

  static bool initialized = false;

  // Keep the registration order (upstream: FreeText, Ink, Stamp, Highlight,
  // Signature).
  static final Map<int, AnnotationEditorClass> _editorTypes = {};

  /// Register a concrete editor type.
  ///
  /// It must be done before the first layer is built: the types are passed
  /// once to `AnnotationEditorUIManager.registerEditorTypes` and initialized
  /// once.
  static void registerEditorType(AnnotationEditorClass editorClass) {
    _editorTypes[editorClass.editorType] = editorClass;
  }

  /// Unregister every editor type and reset the initialization (tests only).
  static void resetEditorTypes() {
    _editorTypes.clear();
    initialized = false;
  }

  /// The registered editor types.
  static Iterable<AnnotationEditorClass> get editorTypes => _editorTypes.values;

  int pageIndex;

  web.HTMLDivElement? div;

  PageViewport viewport;

  final DrawLayer? drawLayer;

  /// Upstream `_structTree`.
  final EditorStructTreeLayer? structTree;

  AnnotationEditorLayer({
    required AnnotationEditorUIManager uiManager,
    required this.pageIndex,
    required web.HTMLDivElement this.div,
    EditorStructTreeLayer? structTreeLayer,
    EditorAccessibilityManager? accessibilityManager,
    EditorAnnotationLayer? annotationLayer,
    this.drawLayer,
    web.HTMLElement? textLayer,
    required this.viewport,
    EditorL10n? l10n,
  })  : _uiManager = uiManager,
        _accessibilityManager = accessibilityManager,
        _annotationLayer = annotationLayer,
        _textLayer = textLayer,
        structTree = structTreeLayer {
    final editorTypes = _editorTypes.values.toList();
    if (!AnnotationEditorLayer.initialized) {
      AnnotationEditorLayer.initialized = true;
      for (final editorType in editorTypes) {
        editorType.initialize(l10n, uiManager);
      }
    }
    uiManager.registerEditorTypes(editorTypes);

    _uiManager.addLayer(this);
  }

  bool get isEmpty => _editors.isEmpty;

  bool get isInvisible =>
      isEmpty && _uiManager.getMode() == AnnotationEditorType.none;

  /// Update the toolbar if it's required to reflect the tool currently used.
  void updateToolbar({required int mode, String? editId}) {
    _uiManager.updateToolbar(mode: mode, editId: editId);
  }

  /// The mode has changed: it must be updated.
  void updateMode([int? mode]) {
    final currentMode = mode ?? _uiManager.getMode();
    _cleanup();
    final div = this.div!;
    switch (currentMode) {
      case AnnotationEditorType.none:
        div.classList.toggle('nonEditing', true);
        disableTextSelection();
        togglePointerEvents(false);
        toggleAnnotationLayerPointerEvents(true);
        disableClick();
        return;
      case AnnotationEditorType.ink:
        disableTextSelection();
        togglePointerEvents(true);
        enableClick();
      case AnnotationEditorType.highlight:
        enableTextSelection();
        togglePointerEvents(false);
        disableClick();
      default:
        disableTextSelection();
        togglePointerEvents(true);
        enableClick();
    }

    toggleAnnotationLayerPointerEvents(false);
    final classList = div.classList;
    classList.toggle('nonEditing', false);
    if (currentMode == AnnotationEditorType.popup) {
      classList.toggle('commentEditing', true);
    } else {
      classList.toggle('commentEditing', false);
      for (final editorType in _editorTypes.values) {
        classList.toggle(
          '${editorType.type}Editing',
          currentMode == editorType.editorType,
        );
      }
    }
    div.hidden = false.toJS;
  }

  bool hasTextLayer(web.Element? textLayer) =>
      textLayer != null && textLayer == _textLayer;

  /// Set the editing state.
  void setEditingState(bool isEditing) {
    _uiManager.setEditingState(isEditing);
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
    _uiManager.addCommands(
      cmd: cmd,
      undo: undo,
      post: post,
      mustExec: mustExec,
      type: type,
      overwriteIfSameType: overwriteIfSameType,
      keepUndo: keepUndo,
    );
  }

  void cleanUndoStack(Object? type) {
    _uiManager.cleanUndoStack(type);
  }

  void toggleDrawing([bool enabled = false]) {
    div!.classList.toggle('drawing', !enabled);
  }

  void togglePointerEvents([bool enabled = false]) {
    div!.classList.toggle('disabled', !enabled);
  }

  void toggleAnnotationLayerPointerEvents([bool enabled = false]) {
    _annotationLayer?.togglePointerEvents(enabled);
  }

  // A snapshot: the loops using it can remove editors.
  List<AnnotationEditor> get _allEditorsIterator => _editors.isNotEmpty
      ? _editors.values.toList()
      : _uiManager.getEditors(pageIndex).toList();

  /// Enable pointer events on the main div in order to enable
  /// editor creation.
  Future<void> enable() async {
    _isEnabling = true;
    final div = this.div!;
    div.tabIndex = 0;
    togglePointerEvents(true);
    div.classList.toggle('nonEditing', false);
    _textLayerDblClickAC?.abort();
    _textLayerDblClickAC = null;
    final annotationElementIds = <String>{};
    for (final editor in _allEditorsIterator) {
      editor.enableEditing();
      editor.show(true);
      final annotationElementId = editor.annotationElementId;
      if (annotationElementId != null) {
        _uiManager.removeChangedExistingAnnotation(editor);
        annotationElementIds.add(annotationElementId);
      }
    }

    final annotationLayer = _annotationLayer;
    if (annotationLayer != null) {
      for (final editable
          in annotationLayer.getEditableAnnotations().toList()) {
        // The element must be hidden whatever its state is.
        editable.hide();
        final id = editable.data['id'] as String?;
        if (_uiManager.isDeletedAnnotationElement(id)) {
          continue;
        }
        if (annotationElementIds.contains(id)) {
          continue;
        }
        final editor = await deserializeAnnotationElement(editable);
        if (editor == null) {
          continue;
        }
        addOrRebuild(editor);
        editor.enableEditing();
      }
    }
    _isEnabling = false;
    _uiManager.eventBus.dispatch('editorsrendered', {
      'source': this,
      'pageNumber': pageIndex + 1,
    });
  }

  /// Disable editor creation.
  void disable() {
    _isDisabling = true;
    final div = this.div!;
    div.tabIndex = -1;
    togglePointerEvents(false);
    div.classList.toggle('nonEditing', true);
    final textLayer = _textLayer;
    if (textLayer != null && _textLayerDblClickAC == null) {
      final ac = _textLayerDblClickAC = web.AbortController();
      final signal = _uiManager.combinedSignal(ac);
      addDomListener(
        textLayer,
        'pointerdown',
        (e) {
          // It's the default value in Fenix:
          // https://searchfox.org/mozilla-central/rev/beba5cde846f944c4d709e75cbe499d17af880a4/modules/libpref/init/StaticPrefList.yaml#19064
          // and in Chrome and Windows:
          // https://source.chromium.org/chromium/chromium/src/+/main:ui/events/event_constants.h;drc=f0f5f3ceebb00da9363ccc7a1e2c0f17b6b383ba;l=115
          const dblClickThreshold = 500;
          final event = e as web.PointerEvent;
          final clientX = event.exactClientX, clientY = event.exactClientY;
          final timeStamp = event.timeStamp.toDouble();
          final lastPointerDownTimestamp = _lastPointerDownTimestamp;
          if (timeStamp - lastPointerDownTimestamp > dblClickThreshold) {
            _lastPointerDownTimestamp = timeStamp;
            return;
          }
          _lastPointerDownTimestamp = -1;
          final currentDiv = this.div;
          if (currentDiv == null) {
            return;
          }
          final classList = currentDiv.classList;
          classList.toggle('getElements', true);
          final elements =
              web.document.elementsFromPoint(clientX, clientY).toDart;
          classList.toggle('getElements', false);
          if (elements.isEmpty || !currentDiv.contains(elements[0])) {
            return;
          }
          String? id;
          final regex = RegExp('^$annotationEditorPrefix[0-9]+\$');
          for (final element in elements) {
            if (regex.hasMatch(element.id)) {
              id = element.id;
              break;
            }
          }
          if (id == null) {
            return;
          }
          final editor = _editors[id];
          if (editor != null && editor.annotationElementId == null) {
            stopEvent(e);
            editor.dblclick(event);
          }
        },
        signal: signal,
        capture: true,
      );
    }

    final annotationLayer = _annotationLayer;
    final needFakeAnnotation = <AnnotationEditor>[];
    if (annotationLayer != null) {
      final changedAnnotations = <String, AnnotationEditor>{};
      final resetAnnotations = <String, AnnotationEditor>{};
      for (final editor in _allEditorsIterator) {
        editor.disableEditing();
        final annotationElementId = editor.annotationElementId;
        if (annotationElementId == null) {
          needFakeAnnotation.add(editor);
          continue;
        }
        if (editor.serialize() != null) {
          changedAnnotations[annotationElementId] = editor;
          continue;
        } else {
          resetAnnotations[annotationElementId] = editor;
        }
        getEditableAnnotation(annotationElementId)?.show();
        editor.remove();
      }

      // Show the annotations that were hidden in enable().
      for (final editable
          in annotationLayer.getEditableAnnotations().toList()) {
        final id = editable.data['id'] as String?;
        if (_uiManager.isDeletedAnnotationElement(id)) {
          editable.updateEdited(deleted: true);
          continue;
        }
        var editor = resetAnnotations[id];
        if (editor != null) {
          editor.resetAnnotationElement(editable);
          editor.show(false);
          editable.show();
          continue;
        }

        editor = changedAnnotations[id];
        if (editor != null) {
          _uiManager.addChangedExistingAnnotation(editor);
          if (editor.renderAnnotationElement(editable) != null) {
            // Content has changed, so we need to hide the editor.
            editor.show(false);
          }
        }
        editable.show();
      }
    }

    _cleanup();
    if (isEmpty) {
      div.hidden = true.toJS;
    }
    final classList = div.classList;
    for (final editorType in _editorTypes.values) {
      classList.remove('${editorType.type}Editing');
    }
    disableTextSelection();
    toggleAnnotationLayerPointerEvents(true);
    annotationLayer?.updateFakeAnnotations(needFakeAnnotation);

    _isDisabling = false;
  }

  EditableAnnotation? getEditableAnnotation(String id) =>
      _annotationLayer?.getEditableAnnotation(id);

  /// Set the current editor.
  void setActiveEditor(AnnotationEditor? editor) {
    final currentActive = _uiManager.getActive();
    if (currentActive == editor) {
      return;
    }

    _uiManager.setActiveEditor(editor);
  }

  void enableTextSelection() {
    div!.tabIndex = -1;
    final textLayer = _textLayer;
    if (textLayer != null && _textSelectionAC == null) {
      final ac = _textSelectionAC = web.AbortController();
      final signal = _uiManager.combinedSignal(ac);

      addDomListener(
        textLayer,
        'pointerdown',
        (e) => _textLayerPointerDown(e as web.PointerEvent),
        signal: signal,
      );
      textLayer.classList.add('highlighting');
    }
  }

  void disableTextSelection() {
    div!.tabIndex = 0;
    final textLayer = _textLayer;
    if (textLayer != null && _textSelectionAC != null) {
      _textSelectionAC!.abort();
      _textSelectionAC = null;

      textLayer.classList.remove('highlighting');
    }
  }

  void _textLayerPointerDown(web.PointerEvent event) {
    // Unselect all the editors in order to let the user select some text
    // without being annoyed by an editor toolbar.
    _uiManager.unselectAll();
    final textLayer = _textLayer!;
    final target = event.target as web.Element?;
    if (target == null) {
      return;
    }
    if (target == textLayer ||
        ((target.getAttribute('role') == 'img' ||
                target.classList.contains('endOfContent')) &&
            textLayer.contains(target))) {
      if (event.button != 0 || (event.ctrlKey && EditorFeatureTest.isMac)) {
        // Do nothing on right click.
        return;
      }
      _uiManager.showAllEditors('highlight', true, /* updateButton = */ true);
      textLayer.classList.add('free');
      toggleDrawing();
      _editorTypes[AnnotationEditorType.highlight]?.startHighlighting(
        this,
        _uiManager.direction == 'ltr',
        target: textLayer,
        x: event.x.toDouble(),
        y: event.y.toDouble(),
      );
      addDomListener(
        textLayer,
        'pointerup',
        (_) {
          textLayer.classList.remove('free');
          toggleDrawing(true);
        },
        once: true,
        signal: _uiManager.signal,
      );
      event.preventDefault();
    }
  }

  void enableClick() {
    if (_clickAC != null) {
      return;
    }
    final ac = _clickAC = web.AbortController();
    final signal = _uiManager.combinedSignal(ac);

    final div = this.div!;
    addDomListener(
      div,
      'pointerdown',
      (e) => pointerdown(e as web.PointerEvent),
      signal: signal,
    );
    void pointerup(web.Event e) => this.pointerup(e as web.PointerEvent);
    addDomListener(div, 'pointerup', pointerup, signal: signal);
    addDomListener(div, 'pointercancel', pointerup, signal: signal);
  }

  void disableClick() {
    _clickAC?.abort();
    _clickAC = null;
  }

  void attach(AnnotationEditor editor) {
    _editors[editor.id] = editor;
    final annotationElementId = editor.annotationElementId;
    if (annotationElementId != null &&
        _uiManager.isDeletedAnnotationElement(annotationElementId)) {
      _uiManager.removeDeletedAnnotationElement(editor);
    }
  }

  void detach(AnnotationEditor editor) {
    _editors.remove(editor.id);
    final contentDiv = editor.contentDiv;
    if (contentDiv != null) {
      _accessibilityManager?.removePointerInTextLayer(contentDiv);
    }

    if (!_isDisabling && editor.annotationElementId != null) {
      _uiManager.addDeletedAnnotationElement(editor);
    }
  }

  /// Remove an editor.
  void remove(AnnotationEditor editor) {
    detach(editor);
    _uiManager.removeEditor(editor);
    editor.div?.remove();
    editor.isAttachedToDOM = false;
  }

  /// An editor can have a different parent, for example after having
  /// being dragged and dropped from a page to another.
  void changeParent(AnnotationEditor editor) {
    if (editor.parent == this) {
      return;
    }

    if (editor.parent != null && editor.annotationElementId != null) {
      _uiManager.addDeletedAnnotationElement(editor);
      AnnotationEditor.deleteAnnotationElement(editor);
      editor.annotationElementId = null;
    }

    attach(editor);
    editor.parent?.detach(editor);
    editor.setParent(this);
    final editorDiv = editor.div;
    if (editorDiv != null && editor.isAttachedToDOM) {
      editorDiv.remove();
      div!.append(editorDiv);
    }
  }

  /// Add a new editor in the current view.
  void add(AnnotationEditor editor) {
    if (editor.parent == this && editor.isAttachedToDOM) {
      return;
    }
    changeParent(editor);
    _uiManager.addEditor(editor);
    attach(editor);

    if (!editor.isAttachedToDOM) {
      final editorDiv = editor.render();
      div!.append(editorDiv);
      editor.isAttachedToDOM = true;
    }

    // The editor will be correctly moved into the DOM (see fixAndSetPosition).
    editor.fixAndSetPosition();
    editor.onceAdded(/* focus = */ !_isEnabling);
    _uiManager.addToAnnotationStorage(editor);
    editor.reportTelemetry(editor.telemetryInitialData);
  }

  void moveEditorInDOM(AnnotationEditor editor) {
    if (!editor.isAttachedToDOM) {
      return;
    }

    final editorDiv = editor.div!;
    final activeElement = web.document.activeElement;
    if (activeElement != null &&
        editorDiv.contains(activeElement) &&
        _editorFocusTimeoutId == null) {
      // When the div is moved in the DOM the focus can move somewhere else,
      // so we want to be sure that the focus will stay on the editor but we
      // don't want to call any focus callbacks, hence we disable them and only
      // re-enable them when the editor has the focus.
      editor.focusEventsAllowed = false;
      _editorFocusTimeoutId = Timer(Duration.zero, () {
        _editorFocusTimeoutId = null;
        if (!editorDiv.contains(web.document.activeElement)) {
          addDomListener(
            editorDiv,
            'focusin',
            (_) {
              editor.focusEventsAllowed = true;
            },
            once: true,
            signal: _uiManager.signal,
          );
          (activeElement as web.HTMLElement).focus();
        } else {
          editor.focusEventsAllowed = true;
        }
      });
    }

    final accessibilityManager = _accessibilityManager;
    final contentDiv = editor.contentDiv;
    editor.structTreeParentId =
        accessibilityManager == null || contentDiv == null
            ? null
            : accessibilityManager.moveElementInDOM(
                div!,
                editorDiv,
                contentDiv,
                isRemovable: true,
              );
  }

  /// Add or rebuild depending if it has been removed or not.
  void addOrRebuild(AnnotationEditor editor) {
    if (editor.needsToBeRebuilt()) {
      editor.parent ??= this;
      editor.rebuild();
      editor.show();
    } else {
      add(editor);
    }
  }

  /// Add a new editor and make this addition undoable.
  void addUndoableEditor(AnnotationEditor editor) {
    void cmd() => editor.uiManager.rebuild(editor);
    void undo() {
      editor.remove();
    }

    addCommands(cmd: cmd, undo: undo, mustExec: false);
  }

  AnnotationEditor? getEditorByUID(String uid) {
    for (final editor in _editors.values) {
      if (editor.uid == uid) {
        return editor;
      }
    }
    return null;
  }

  AnnotationEditorClass? get _currentEditorType =>
      _editorTypes[_uiManager.getMode()];

  web.AbortSignal combinedSignal(web.AbortController ac) =>
      _uiManager.combinedSignal(ac);

  /// Create a new editor.
  AnnotationEditor? _createNewEditor(AnnotationEditorParameters params) =>
      _currentEditorType?.create(params);

  bool canCreateNewEmptyEditor() =>
      _currentEditorType?.canCreateNewEmptyEditor() ?? false;

  /// Paste some content into a new editor.
  Future<void> pasteEditor(
    int mode, [
    Map<String, Object?> params = const {},
  ]) async {
    updateToolbar(mode: mode);
    await _uiManager.updateMode(mode);

    final (offsetX, offsetY) = _getCenterPoint();
    final id = _uiManager.getId();
    final editor = _createNewEditor(
      AnnotationEditorParameters(
        parent: this,
        id: id,
        x: offsetX,
        y: offsetY,
        uiManager: _uiManager,
        isCentered: true,
        extra: params,
      ),
    );
    if (editor != null) {
      add(editor);
    }
  }

  /// Create a new editor from some serialized data.
  Future<AnnotationEditor?> deserialize(Map<String, Object?> data) async {
    final type = (data['annotationType'] ?? data['annotationEditorType']);
    final editorType = type is num ? _editorTypes[type.toInt()] : null;
    return await editorType?.deserialize(data, this, _uiManager);
  }

  /// Create a new editor for an existing annotation (upstream passes the
  /// annotation element to `deserialize`).
  Future<AnnotationEditor?> deserializeAnnotationElement(
    EditableAnnotation editable,
  ) async {
    final type = editable.annotationEditorType;
    final editorType = type == null ? null : _editorTypes[type];
    return await editorType?.deserializeAnnotationElement(
      editable,
      this,
      _uiManager,
    );
  }

  /// Create and add a new editor.
  ///
  /// [offsetX]/[offsetY] are the coordinates of the creation point in the
  /// layer (upstream reads them from the pointer event); [data] holds the
  /// extra creation parameters.
  AnnotationEditor? createAndAddNewEditor({
    required double offsetX,
    required double offsetY,
    required bool isCentered,
    Map<String, Object?> data = const {},
  }) {
    final id = _uiManager.getId();
    final editor = _createNewEditor(
      AnnotationEditorParameters(
        parent: this,
        id: id,
        x: offsetX,
        y: offsetY,
        uiManager: _uiManager,
        isCentered: isCentered,
        extra: data,
      ),
    );
    if (editor != null) {
      add(editor);
    }

    return editor;
  }

  web.DOMRect get boundingClientRect => div!.getBoundingClientRect();

  (double, double) _getCenterPoint() {
    final rect = boundingClientRect;
    final x = rect.x, y = rect.y, width = rect.width, height = rect.height;
    final tlX = x < 0 ? 0.0 : x;
    final tlY = y < 0 ? 0.0 : y;
    final innerWidth = web.window.innerWidth.toDouble();
    final innerHeight = web.window.innerHeight.toDouble();
    final brX = innerWidth < x + width ? innerWidth : x + width;
    final brY = innerHeight < y + height ? innerHeight : y + height;
    final centerX = (tlX + brX) / 2 - x;
    final centerY = (tlY + brY) / 2 - y;
    return viewport.rotation % 180 == 0
        ? (centerX, centerY)
        : (centerY, centerX);
  }

  /// Create and add a new editor.
  void addNewEditor([Map<String, Object?> data = const {}]) {
    final (offsetX, offsetY) = _getCenterPoint();
    createAndAddNewEditor(
      offsetX: offsetX,
      offsetY: offsetY,
      isCentered: true,
      data: data,
    );
  }

  /// Set the last selected editor.
  void setSelected(AnnotationEditor editor) {
    _uiManager.setSelected(editor);
  }

  /// Add or remove an editor the current selection.
  void toggleSelected(AnnotationEditor editor) {
    _uiManager.toggleSelected(editor);
  }

  /// Unselect an editor.
  void unselect(AnnotationEditor editor) {
    _uiManager.unselect(editor);
  }

  /// Pointerup callback.
  void pointerup(web.PointerEvent event) {
    if (event.button != 0 || (event.ctrlKey && EditorFeatureTest.isMac)) {
      // Don't create an editor on right click.
      return;
    }

    if (event.target != div) {
      return;
    }

    if (!_hadPointerDown) {
      // It can happen when the user starts a drag inside a text editor
      // and then releases the mouse button outside of it. In such a case
      // we don't want to create a new editor, hence we check that a pointerdown
      // occurred on this div previously.
      return;
    }
    _hadPointerDown = false;

    final currentEditorType = _currentEditorType;
    if (currentEditorType != null &&
        currentEditorType.isDrawer &&
        currentEditorType.supportMultipleDrawings) {
      return;
    }

    if (!_allowClick) {
      _allowClick = true;
      return;
    }

    final currentMode = _uiManager.getMode();
    if (currentMode == AnnotationEditorType.stamp ||
        currentMode == AnnotationEditorType.popup ||
        currentMode == AnnotationEditorType.signature) {
      _uiManager.unselectAll();
      return;
    }

    createAndAddNewEditor(
      offsetX: event.offsetX.toDouble(),
      offsetY: event.offsetY.toDouble(),
      isCentered: false,
    );
  }

  /// Pointerdown callback.
  void pointerdown(web.PointerEvent event) {
    if (_uiManager.getMode() == AnnotationEditorType.highlight) {
      enableTextSelection();
    }
    if (_hadPointerDown) {
      // It's possible to have a second pointerdown event before a pointerup one
      // when the user puts a finger on a touchscreen and then add a second one
      // to start a pinch-to-zoom gesture.
      // That said, in case it's possible to have two pointerdown events with
      // a mouse, we don't want to create a new editor in such a case either.
      _hadPointerDown = false;
      return;
    }
    if (event.button != 0 || (event.ctrlKey && EditorFeatureTest.isMac)) {
      // Do nothing on right click.
      return;
    }

    if (event.target != div) {
      return;
    }

    _hadPointerDown = true;

    if (_currentEditorType?.isDrawer ?? false) {
      startDrawingSession(event);
      return;
    }

    final editor = _uiManager.getActive();
    _allowClick = editor == null || editor.isEmpty();
  }

  void startDrawingSession(web.PointerEvent event) {
    final div = this.div!;
    div.focus(web.FocusOptions(preventScroll: true));
    final currentEditorType = _currentEditorType!;
    if (_drawingAC != null) {
      currentEditorType.startDrawing(this, _uiManager, false, event);
      return;
    }

    _uiManager.setCurrentDrawingSession(this);
    final ac = _drawingAC = web.AbortController();
    final signal = _uiManager.combinedSignal(ac);
    addDomListener(
      div,
      'blur',
      (e) {
        final relatedTarget = (e as web.FocusEvent).relatedTarget;
        if (relatedTarget != null && !div.contains(relatedTarget as web.Node)) {
          _focusedElement = null;
          commitOrRemove();
        }
      },
      signal: signal,
    );
    currentEditorType.startDrawing(this, _uiManager, false, event);
  }

  void pause(bool on) {
    if (on) {
      final activeElement = web.document.activeElement;
      if (activeElement != null && div!.contains(activeElement)) {
        _focusedElement = activeElement as web.HTMLElement;
      }
      return;
    }
    if (_focusedElement != null) {
      Timer(Duration.zero, () {
        _focusedElement?.focus();
        _focusedElement = null;
      });
    }
  }

  AnnotationEditor? endDrawingSession([bool isAborted = false]) {
    final ac = _drawingAC;
    if (ac == null) {
      return null;
    }
    _uiManager.setCurrentDrawingSession(null);
    ac.abort();
    _drawingAC = null;
    _focusedElement = null;
    return _currentEditorType?.endDrawing(isAborted);
  }

  bool findNewParent(AnnotationEditor editor, double x, double y) {
    final layer = _uiManager.findParent(x, y);
    if (layer == null || layer == this) {
      return false;
    }
    layer.changeParent(editor);
    return true;
  }

  bool commitOrRemove() {
    if (_drawingAC != null) {
      endDrawingSession();
      return true;
    }
    return false;
  }

  void onScaleChanging() {
    if (_drawingAC == null) {
      return;
    }
    _currentEditorType?.onScaleChangingWhenDrawing(this);
  }

  /// Destroy the main editor.
  void destroy() {
    commitOrRemove();
    if (_uiManager.getActive()?.parent == this) {
      // We need to commit the current editor before destroying the layer.
      _uiManager.commitOrRemove();
      _uiManager.setActiveEditor(null);
    }

    _editorFocusTimeoutId?.cancel();
    _editorFocusTimeoutId = null;

    for (final editor in _editors.values.toList()) {
      final contentDiv = editor.contentDiv;
      if (contentDiv != null) {
        _accessibilityManager?.removePointerInTextLayer(contentDiv);
      }
      editor.setParent(null);
      editor.isAttachedToDOM = false;
      editor.div?.remove();
    }
    div = null;
    _editors.clear();
    _uiManager.removeLayer(this);
  }

  void _cleanup() {
    // When we're cleaning up, some editors are removed but we don't want
    // to add a new one which will induce an addition in this.#editors, hence
    // an infinite loop.
    for (final editor in _editors.values.toList()) {
      if (editor.isEmpty()) {
        editor.remove();
      }
    }
  }

  /// Render the main editor.
  Future<void> render({required PageViewport viewport}) async {
    this.viewport = viewport;
    setLayerDimensions(div!, viewport: viewport);
    for (final editor in _uiManager.getEditors(pageIndex).toList()) {
      add(editor);
      editor.rebuild();
    }

    await _uiManager.findClonesForPage(this);
    div!.hidden = isEmpty.toJS;

    // We're maybe rendering a layer which was invisible when we started to edit
    // so we must set the different callbacks for it.
    updateMode();
  }

  /// Update the main editor.
  void update({required PageViewport viewport}) {
    // Editors have their dimensions/positions in percent so to avoid any
    // issues (see #15582), we must commit the current one before changing
    // the viewport.
    _uiManager.commitOrRemove();
    _cleanup();

    final oldRotation = this.viewport.rotation;
    final rotation = viewport.rotation;

    this.viewport = viewport;
    setLayerDimensions(div!, rotation: rotation);
    if (oldRotation != rotation) {
      for (final editor in _editors.values.toList()) {
        editor.rotate(rotation);
      }
    }
  }

  /// Get page dimensions.
  List<double> get pageDimensions {
    final rawDims = viewport.rawDims;
    return [rawDims.pageWidth, rawDims.pageHeight];
  }

  double get scale => _uiManager.viewParameters.realScale;

  /// The editors attached to this layer.
  Iterable<AnnotationEditor> get editors => _editors.values;
}
