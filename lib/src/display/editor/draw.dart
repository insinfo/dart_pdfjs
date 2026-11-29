// Copyright 2024 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/draw.js`.
///
/// Upstream's static members of `DrawingEditor` (and of its subclasses, which
/// shadow `_currentParent`, `_currentDrawId`, `_defaultDrawingOptions`, ...)
/// live in [DrawingEditorClass], the class-level singleton of each drawing
/// editor (see the plug-in contract in `editor.dart`).
library;

import 'package:web/web.dart' as web;

import '../../shared/util.dart';
import 'annotation_editor_layer.dart';
import 'color_picker.dart';
import 'drawers/inkdraw.dart';
import 'drawers/outline.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'tools.dart';

/// The drawing options of a drawing editor: a set of named properties
/// (upstream sets them as properties of the object itself, e.g.
/// `options["stroke-width"]`) and the SVG attributes to update.
abstract class DrawingOptions {
  final Map<String, Object?> _values = {};

  Map<String, String?> _svgProperties = {};

  /// The value of the property [name] (upstream `this[name]`).
  Object? operator [](String name) => _values[name];

  /// The names and values of all the properties.
  Map<String, Object?> get values => Map.unmodifiable(_values);

  void updateProperty(String name, Object? value) {
    _values[name] = value;
    updateSVGProperty(name, value);
  }

  void updateProperties(Map<String, Object?>? properties) {
    if (properties == null) {
      return;
    }
    for (final MapEntry(key: name, :value) in properties.entries) {
      if (!name.startsWith('_')) {
        updateProperty(name, value);
      }
    }
  }

  void updateSVGProperty(String name, [Object? value]) {
    _svgProperties[name] = switch (value) {
      null => null,
      final num n => jsNum(n),
      _ => '$value',
    };
  }

  DrawProperties toSVGProperties() {
    final root = _svgProperties;
    _svgProperties = {};
    return DrawProperties(root: root);
  }

  void reset() {
    _svgProperties = {};
  }

  void updateAll([DrawingOptions? options]) {
    updateProperties(Map.of((options ?? this)._values));
  }

  DrawingOptions clone();
}

/// Basic draw editor.
abstract class DrawingEditor extends AnnotationEditor {
  InkDrawOutline? _drawOutlines;

  bool _mustBeCommitted;

  /// Upstream `_colorPicker`.
  BasicColorPicker? colorPicker;

  /// Upstream `_drawId`.
  int? drawId;

  /// Upstream `_drawingOptions`.
  DrawingOptions? _drawingOptionsValue;

  DrawingEditor(AnnotationEditorParameters params)
      : _mustBeCommitted = params.extra['mustBeCommitted'] == true,
        super(params) {
    addOutlines(params.extra);
  }

  /// The class-level behaviour of this editor.
  DrawingEditorClass get drawingClass;

  /// Upstream `_drawingOptions`.
  DrawingOptions get drawingOptions => _drawingOptionsValue!;

  /// The drawing options, or `null` when they aren't set yet.
  DrawingOptions? get maybeDrawingOptions => _drawingOptionsValue;

  set drawingOptions(DrawingOptions options) {
    _drawingOptionsValue = options;
  }

  /// The outlines of the drawing (if any).
  InkDrawOutline? get drawOutlines => _drawOutlines;

  @override
  void onUpdatedColor() {
    final color = this.color;
    if (color != null) {
      colorPicker?.update(color);
    }
    super.onUpdatedColor();
  }

  /// Upstream `_addOutlines(params)`: [params] may contain the
  /// `drawOutlines` (an [InkDrawOutline]), the `drawId` (an `int`) and the
  /// `drawingOptions` (a [DrawingOptions]).
  void addOutlines(Map<String, Object?> params) {
    final drawOutlines = params['drawOutlines'];
    if (drawOutlines is InkDrawOutline) {
      _createDrawOutlines(
        drawOutlines,
        drawId: params['drawId'] as int?,
        drawingOptions: params['drawingOptions'] as DrawingOptions?,
      );
      _addToDrawLayer();
    }
  }

  void _createDrawOutlines(
    InkDrawOutline drawOutlines, {
    int? drawId,
    DrawingOptions? drawingOptions,
  }) {
    _drawOutlines = drawOutlines;
    _drawingOptionsValue ??= drawingOptions;
    if (annotationElementId == null) {
      uiManager.a11yAlert('pdfjs-editor-$editorType-added-alert');
    }

    if (drawId != null && drawId >= 0) {
      this.drawId = drawId;
      // We need to redraw the drawing because we changed the coordinates to be
      // in the box coordinate system.
      parent!.drawLayer?.finalizeDraw(
        drawId,
        drawOutlines.defaultProperties.toMap(),
      );
    } else {
      // We create a new drawing.
      this.drawId = _createDrawing(drawOutlines, parent!);
    }

    _updateBbox(drawOutlines.box);
  }

  int? _createDrawing(
    InkDrawOutline drawOutlines,
    AnnotationEditorLayer parent,
  ) {
    final drawLayer = parent.drawLayer;
    if (drawLayer == null) {
      return null;
    }
    final result = drawLayer.draw(
      drawingOptions
          .toSVGProperties()
          .merge(drawOutlines.defaultSVGProperties)
          .toMap(),
      isPathUpdatable: false,
      hasClip: false,
    );
    return result['id'] as int;
  }

  void _updateDrawLayer(DrawProperties properties) {
    final id = drawId;
    if (id == null) {
      return;
    }
    parent?.drawLayer?.updateProperties(id, properties.toMap());
  }

  @override
  void updateParams(int type, Object? value) {
    final propertyName = drawingClass.typesMap[type];
    if (propertyName != null) {
      updateProperty(type, propertyName, value);
    }
  }

  @override
  List<MapEntry<int, Object?>> get propertiesToUpdate {
    final options = maybeDrawingOptions;
    return [
      for (final MapEntry(key: type, value: name)
          in drawingClass.typesMap.entries)
        MapEntry(type, options?[name]),
    ];
  }

  /// Update a property and make this action undoable (upstream
  /// `_updateProperty`).
  void updateProperty(int type, String name, Object? value) {
    final options = drawingOptions;
    final savedValue = options[name];
    void setter(Object? val) {
      options.updateProperty(name, val);
      final bbox = _drawOutlines?.updateProperty(name, val);
      if (bbox != null) {
        _updateBbox(bbox);
      }
      _updateDrawLayer(options.toSVGProperties());
      if (type == colorType) {
        onUpdatedColor();
      }
    }

    addCommands(
      cmd: () => setter(value),
      undo: () => setter(savedValue),
      post: () => uiManager.updateUI(this),
      mustExec: true,
      type: type,
      overwriteIfSameType: true,
      keepUndo: true,
    );
  }

  @override
  void onResizing() {
    final drawOutlines = _drawOutlines;
    if (drawOutlines == null) {
      return;
    }
    _updateDrawLayer(
      drawOutlines
          .getPathResizingSVGProperties(_convertToDrawSpace())
          .merge(DrawProperties(bbox: _rotateBox())),
    );
  }

  @override
  void onResized() {
    final drawOutlines = _drawOutlines;
    if (drawOutlines == null) {
      return;
    }
    _updateDrawLayer(
      drawOutlines
          .getPathResizedSVGProperties(_convertToDrawSpace())
          .merge(DrawProperties(bbox: _rotateBox())),
    );
  }

  @override
  void onTranslating(double x, double y) {
    _updateDrawLayer(DrawProperties(bbox: _rotateBox()));
  }

  @override
  void onTranslated(double x, double y) {
    final drawOutlines = _drawOutlines;
    if (drawOutlines == null) {
      return;
    }
    _updateDrawLayer(
      drawOutlines
          .getPathTranslatedSVGProperties(
            _convertToDrawSpace(),
            parentDimensions,
          )
          .merge(DrawProperties(bbox: _rotateBox())),
    );
  }

  @override
  void onStartDragging() {
    _updateDrawLayer(DrawProperties(rootClass: {'moving': true}));
  }

  @override
  void onStopDragging() {
    _updateDrawLayer(DrawProperties(rootClass: {'moving': false}));
  }

  @override
  void commit() {
    super.commit();

    disableEditMode();
    disableEditing();
  }

  @override
  void disableEditing() {
    super.disableEditing();
    div?.classList.toggle('disabled', true);
  }

  @override
  void enableEditing() {
    super.enableEditing();
    div?.classList.toggle('disabled', false);
  }

  @override
  List<double> getBaseTranslation() {
    // The editor itself doesn't have any CSS border (we're drawing one
    // ourselves in using SVG).
    return [0, 0];
  }

  @override
  bool get isResizable => true;

  @override
  void onceAdded(bool focus) {
    if (annotationElementId == null) {
      parent!.addUndoableEditor(this);
    }
    isDraggable = true;
    if (_mustBeCommitted) {
      _mustBeCommitted = false;
      commit();
      parent!.setSelected(this);
      if (focus && isOnScreen) {
        div!.focus();
      }
    }
  }

  @override
  void remove() {
    _cleanDrawLayer();
    super.remove();
  }

  @override
  void rebuild() {
    final parent = this.parent;
    if (parent == null) {
      return;
    }
    super.rebuild();
    if (div == null) {
      return;
    }

    _addToDrawLayer();
    final drawOutlines = _drawOutlines;
    if (drawOutlines != null) {
      _updateBbox(drawOutlines.box);
    }

    if (!isAttachedToDOM) {
      // At some point this editor was removed and we're rebuilding it,
      // hence we must add it to its parent.
      parent.add(this);
    }
  }

  @override
  void setParent(AnnotationEditorLayer? parent) {
    var mustBeSelected = false;
    if (this.parent != null && parent == null) {
      uiManager.removeShouldRescale(this);
      _cleanDrawLayer();
    } else if (parent != null) {
      uiManager.addShouldRescale(this);
      _addToDrawLayer(parent);
      // If mustBeSelected is true it means that this editor was selected
      // when its parent has been destroyed, hence we must select it again.
      mustBeSelected = this.parent == null &&
          (div?.classList.contains('selectedEditor') ?? false);
    }
    super.setParent(parent);
    if (mustBeSelected) {
      // We select it after the parent has been set.
      select();
    }
  }

  void _cleanDrawLayer() {
    final id = drawId;
    final parent = this.parent;
    if (id == null || parent == null) {
      return;
    }
    parent.drawLayer?.remove(id);
    drawId = null;

    // All the SVG properties must be reset in order to make it possible to
    // undo.
    _drawingOptionsValue?.reset();
  }

  void _addToDrawLayer([AnnotationEditorLayer? newParent]) {
    final parent = newParent ?? this.parent;
    final id = drawId;
    if (id != null && this.parent == parent) {
      return;
    }
    if (id != null) {
      // The parent has changed, we need to move the drawing to the new parent.
      final newDrawLayer = parent?.drawLayer;
      if (newDrawLayer != null) {
        this.parent?.drawLayer?.updateParent(id, newDrawLayer);
      }
      return;
    }
    final drawOutlines = _drawOutlines;
    if (drawOutlines == null || parent == null) {
      // Nothing to draw yet (e.g. a signature waiting for its data).
      return;
    }
    drawingOptions.updateAll();
    drawId = _createDrawing(drawOutlines, parent);
  }

  List<double> _convertToParentSpace(List<double> box) {
    final x = box[0], y = box[1], width = box[2], height = box[3];
    final [pW, pH] = parentDimensions;
    switch (rotation) {
      case 90:
        return [y, 1 - x, width * (pH / pW), height * (pW / pH)];
      case 180:
        return [1 - x, 1 - y, width, height];
      case 270:
        return [1 - y, x, width * (pH / pW), height * (pW / pH)];
      default:
        return [x, y, width, height];
    }
  }

  List<double> _convertToDrawSpace() {
    final [pW, pH] = parentDimensions;
    switch (rotation) {
      case 90:
        return [1 - y, x, width * (pW / pH), height * (pH / pW)];
      case 180:
        return [1 - x, 1 - y, width, height];
      case 270:
        return [y, 1 - x, width * (pW / pH), height * (pH / pW)];
      default:
        return [x, y, width, height];
    }
  }

  void _updateBbox(List<double> bbox) {
    final [x, y, width, height] = _convertToParentSpace(bbox);
    this.x = x;
    this.y = y;
    this.width = width;
    this.height = height;
    if (div != null) {
      fixAndSetPosition();
      setDims();
    }
    onResized();
  }

  List<double> _rotateBox() {
    // We've to deal with two rotations: the rotation of the annotation and the
    // rotation of the parent page.
    // When the page is rotated, all the layers are just rotated thanks to CSS
    // but there is a notable exception: the canvas wrapper.
    // The canvas wrapper is not rotated but the dimensions are (or not) swapped
    // and the page is redrawn with the rotation applied to the canvas.
    // The drawn layer is under the canvas wrapper and is not rotated so we have
    // to "manually" rotate the coordinates.
    //
    // The coordinates (this.x, this.y) correspond to the top-left corner of
    // the editor after it has been rotated in the page coordinate system.

    final [pW, pH] = parentDimensions;
    switch ((rotation * 4 + parentRotation) ~/ 90) {
      case 1:
        // 0 -> 90
        return [1 - y - height, x, height, width];
      case 2:
        // 0 -> 180
        return [1 - x - width, 1 - y - height, width, height];
      case 3:
        // 0 -> 270
        return [y, 1 - x - width, height, width];
      case 4:
        // 90 -> 0
        return [
          x,
          y - width * (pW / pH),
          height * (pH / pW),
          width * (pW / pH),
        ];
      case 5:
        // 90 -> 90
        return [1 - y, x, width * (pW / pH), height * (pH / pW)];
      case 6:
        // 90 -> 180
        return [
          1 - x - height * (pH / pW),
          1 - y,
          height * (pH / pW),
          width * (pW / pH),
        ];
      case 7:
        // 90 -> 270
        return [
          y - width * (pW / pH),
          1 - x - height * (pH / pW),
          width * (pW / pH),
          height * (pH / pW),
        ];
      case 8:
        // 180 -> 0
        return [x - width, y - height, width, height];
      case 9:
        // 180 -> 90
        return [1 - y, x - width, height, width];
      case 10:
        // 180 -> 180
        return [1 - x, 1 - y, width, height];
      case 11:
        // 180 -> 270
        return [y - height, 1 - x, height, width];
      case 12:
        // 270 -> 0
        return [
          x - height * (pH / pW),
          y,
          height * (pH / pW),
          width * (pW / pH),
        ];
      case 13:
        // 270 -> 90
        return [
          1 - y - width * (pW / pH),
          x - height * (pH / pW),
          width * (pW / pH),
          height * (pH / pW),
        ];
      case 14:
        // 270 -> 180
        return [
          1 - x,
          1 - y - width * (pW / pH),
          height * (pH / pW),
          width * (pW / pH),
        ];
      case 15:
        // 270 -> 270
        return [y, 1 - x, width * (pW / pH), height * (pH / pW)];
      default:
        // 0 -> 0
        return [x, y, width, height];
    }
  }

  @override
  void rotate([int angle = 0]) {
    final drawOutlines = _drawOutlines;
    if (parent == null || drawOutlines == null) {
      return;
    }
    _updateDrawLayer(
      DrawProperties(bbox: _rotateBox()).merge(
        drawOutlines.updateRotation(
          (parentRotation - rotation + 360) % 360,
        ),
      ),
    );
  }

  @override
  void onScaleChanging() {
    final parent = this.parent;
    final drawOutlines = _drawOutlines;
    if (parent == null || drawOutlines == null) {
      return;
    }
    _updateBbox(
      drawOutlines.updateParentDimensions(parentDimensions, parent.scale),
    );
  }

  @override
  web.HTMLDivElement render() {
    final existingDiv = this.div;
    if (existingDiv != null) {
      return existingDiv;
    }

    double? baseX, baseY;
    if (isCopy) {
      baseX = x;
      baseY = y;
    }

    final div = super.render();
    div.classList.add('draw');

    final drawDiv = web.document.createElement('div') as web.HTMLDivElement;
    div.append(drawDiv);
    drawDiv.setAttribute('aria-hidden', 'true');
    drawDiv.className = 'internal';
    setDims();
    uiManager.addShouldRescale(this);
    disableEditing();

    if (isCopy) {
      moveAfterPaste(baseX!, baseY!);
    }

    return div;
  }

  /// Create the drawing options from the serialized [data].
  void createDrawingOptions(Map<String, Object?> data) {}

  /// Upstream `#createDrawOutlines({ drawOutlines })` + `#addToDrawLayer()`
  /// used by [DrawingEditorClass.deserialize].
  void setDeserializedOutlines(InkDrawOutline drawOutlines) {
    _createDrawOutlines(drawOutlines);
    _addToDrawLayer();
  }

  /// Serialize the outlines in the page coordinate system.
  InkDrawSerialized serializeDraw(bool isForCopying) {
    final [pageX, pageY] = pageTranslation;
    final [pageWidth, pageHeight] = pageDimensions;
    return _drawOutlines!.serialize(
      [pageX, pageY, pageWidth, pageHeight],
      isForCopying,
    );
  }

  @override
  web.HTMLElement? renderAnnotationElement(EditableAnnotation annotation) {
    annotation.updateEdited(rect: getPDFRect());

    return null;
  }
}

/// The class-level ("static") behaviour of the drawing editors.
abstract class DrawingEditorClass extends AnnotationEditorClass {
  DrawingEditorClass();

  /// Upstream `static _currentDrawId`.
  int currentDrawId = -1;

  /// Upstream `static _currentParent`.
  AnnotationEditorLayer? currentParent;

  static InkDrawOutliner? _currentDraw;

  static web.AbortController? _currentDrawingAC;

  static DrawingOptions? _currentDrawingOptions;

  /// Upstream `static _INNER_MARGIN`.
  static const double innerMargin = 3;

  /// Upstream `static _defaultDrawingOptions` (set in [initialize]).
  DrawingOptions? defaultDrawingOptions;

  /// The default options to use for a new editor.
  DrawingOptions getDefaultDrawingOptions([Map<String, Object?>? options]);

  /// A map between the parameter types and the name of the options.
  Map<int, String> get typesMap;

  @override
  bool get isDrawer => true;

  @override
  bool get supportMultipleDrawings => false;

  @override
  void updateDefaultParams(int type, Object? value) {
    final propertyName = typesMap[type];
    if (propertyName != null) {
      defaultDrawingOptions?.updateProperty(propertyName, value);
    }
    final currentParent = this.currentParent;
    if (currentParent != null && propertyName != null) {
      _currentDraw?.updateProperty(propertyName, value);
      final options = defaultDrawingOptions;
      if (options != null) {
        currentParent.drawLayer?.updateProperties(
          currentDrawId,
          options.toSVGProperties().toMap(),
        );
      }
    }
  }

  @override
  List<MapEntry<int, Object?>> get defaultPropertiesToUpdate {
    final options = defaultDrawingOptions;
    return [
      for (final MapEntry(key: type, value: name) in typesMap.entries)
        MapEntry(type, options?[name]),
    ];
  }

  @override
  void onScaleChangingWhenDrawing(AnnotationEditorLayer parent) {}

  /// Create a new drawer instance.
  /// [x] and [y] are the coordinates of the event, [parentWidth] and
  /// [parentHeight] the parent dimensions and [rotation] its rotation.
  InkDrawOutliner createDrawerInstance(
    double x,
    double y,
    double parentWidth,
    double parentHeight,
    int rotation,
  ) {
    unreachable('Not implemented');
  }

  /// The drawer of the current drawing session (if any).
  InkDrawOutliner? get currentDraw => _currentDraw;

  @override
  void startDrawing(
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
    bool isLongPress,
    web.PointerEvent event,
  ) {
    // The pointerType of CurrentPointer is set when the user starts an empty
    // drawing session. If, in the same drawing session, the user starts using a
    // different type of pointer (e.g. a pen and then a finger), we just return.
    //
    // If the user starts to draw with a finger and then uses a second finger,
    // we just stop the current drawing and let the user zoom the document.

    final target = event.target as web.Element;
    final x = event.offsetX.toDouble(), y = event.offsetY.toDouble();
    final pointerId = event.pointerId, pointerType = event.pointerType;
    if (CurrentPointers.isInitializedAndDifferentPointerType(pointerType)) {
      return;
    }

    final rotation = parent.viewport.rotation;
    final rect = target.getBoundingClientRect();
    final parentWidth = rect.width, parentHeight = rect.height;

    final ac = DrawingEditorClass._currentDrawingAC = web.AbortController();
    final signal = parent.combinedSignal(ac);

    CurrentPointers.setPointer(pointerType, pointerId);

    addDomListener(
      web.window,
      'pointerup',
      (e) {
        if (CurrentPointers.isSamePointerIdOrRemove(
          (e as web.PointerEvent).pointerId,
        )) {
          endDraw(e);
        }
      },
      signal: signal,
    );
    addDomListener(
      web.window,
      'pointercancel',
      (e) {
        if (CurrentPointers.isSamePointerIdOrRemove(
          (e as web.PointerEvent).pointerId,
        )) {
          currentParent?.endDrawingSession();
        }
      },
      signal: signal,
    );
    addDomListener(
      web.window,
      'pointerdown',
      (e) {
        final pointerEvent = e as web.PointerEvent;
        if (!CurrentPointers.isSamePointerType(pointerEvent.pointerType)) {
          // For example, we started with a pen and the user
          // is now using a finger.
          return;
        }

        // For example, the user is using a second finger.
        CurrentPointers.initializeAndAddPointerId(pointerEvent.pointerId);

        // The first finger created a first point and a second finger just
        // started, so we stop the drawing and remove this only point.
        final currentDraw = DrawingEditorClass._currentDraw;
        if (currentDraw != null && currentDraw.isCancellable()) {
          currentDraw.removeLastElement();
          if (currentDraw.isEmpty()) {
            currentParent?.endDrawingSession(true);
          } else {
            endDraw(null);
          }
        }
      },
      capture: true,
      passive: false,
      signal: signal,
    );
    addDomListener(web.window, 'contextmenu', noContextMenu, signal: signal);
    addDomListener(
      target,
      'pointermove',
      (e) => drawMove(e as web.PointerEvent),
      signal: signal,
    );
    addDomListener(
      target,
      'touchmove',
      (e) {
        if (CurrentPointers.isSameTimeStamp(e.timeStamp.toDouble())) {
          // This move event is used to draw so we don't want to scroll.
          stopEvent(e);
        }
      },
      signal: signal,
    );
    parent.toggleDrawing();
    uiManager.editorUndoBar?.hide();

    final currentDraw = DrawingEditorClass._currentDraw;
    if (currentDraw != null) {
      final change = currentDraw.startNew(
        x,
        y,
        parentWidth,
        parentHeight,
        rotation,
      );
      if (change != null) {
        parent.drawLayer?.updateProperties(currentDrawId, change.toMap());
      }
      return;
    }

    uiManager.updateUIForDefaultProperties(this);

    final draw = DrawingEditorClass._currentDraw = createDrawerInstance(
      x,
      y,
      parentWidth,
      parentHeight,
      rotation,
    );
    final options =
        DrawingEditorClass._currentDrawingOptions = getDefaultDrawingOptions();
    currentParent = parent;

    final drawLayer = parent.drawLayer;
    if (drawLayer != null) {
      currentDrawId = drawLayer.draw(
        options.toSVGProperties().merge(draw.defaultSVGProperties).toMap(),
        isPathUpdatable: true,
        hasClip: false,
      )['id'] as int;
    }
  }

  /// Upstream `static _drawMove(event)`.
  void drawMove(web.PointerEvent event) {
    CurrentPointers.isSameTimeStamp(event.timeStamp.toDouble());
    final currentDraw = DrawingEditorClass._currentDraw;
    if (currentDraw == null) {
      return;
    }

    if (!CurrentPointers.isSamePointerId(event.pointerId)) {
      return;
    }
    if (CurrentPointers.isUsingMultiplePointers()) {
      // The user is using multiple fingers and the first one is moving.
      endDraw(event);
      return;
    }
    final change = currentDraw.add(
      event.offsetX.toDouble(),
      event.offsetY.toDouble(),
    );
    if (change != null) {
      currentParent?.drawLayer?.updateProperties(currentDrawId, change.toMap());
    }
    // We track the timestamp to know if the touchmove event is used to draw.
    CurrentPointers.setTimeStamp(event.timeStamp.toDouble());
    stopEvent(event);
  }

  /// Upstream `static _cleanup(all)`.
  void cleanup(bool all) {
    if (all) {
      currentDrawId = -1;
      currentParent = null;
      DrawingEditorClass._currentDraw = null;
      DrawingEditorClass._currentDrawingOptions = null;
      CurrentPointers.clearTimeStamp();
    }

    final ac = DrawingEditorClass._currentDrawingAC;
    if (ac != null) {
      ac.abort();
      DrawingEditorClass._currentDrawingAC = null;
      CurrentPointers.clearPointerIds();
    }
  }

  /// Upstream `static _endDraw(event)`.
  void endDraw(web.PointerEvent? event) {
    final parent = currentParent;
    if (parent == null) {
      return;
    }

    parent.toggleDrawing(true);
    cleanup(false);

    final currentDraw = DrawingEditorClass._currentDraw!;
    if (event != null && event.target == parent.div) {
      final change = currentDraw.end(
        event.offsetX.toDouble(),
        event.offsetY.toDouble(),
      );
      if (change != null) {
        parent.drawLayer?.updateProperties(currentDrawId, change.toMap());
      }
    }
    if (supportMultipleDrawings) {
      final draw = currentDraw;
      final drawId = currentDrawId;
      final lastElement = draw.getLastElement();
      parent.addCommands(
        cmd: () {
          if (lastElement != null) {
            parent.drawLayer?.updateProperties(
              drawId,
              draw.setLastElement(lastElement).toMap(),
            );
          }
        },
        undo: () {
          parent.drawLayer?.updateProperties(
            drawId,
            draw.removeLastElement().toMap(),
          );
        },
        mustExec: false,
        type: AnnotationEditorParamsType.drawStep,
      );

      return;
    }

    endDrawing(false);
  }

  @override
  AnnotationEditor? endDrawing(bool isAborted) {
    final parent = currentParent;
    if (parent == null) {
      return null;
    }
    parent.toggleDrawing(true);
    parent.cleanUndoStack(AnnotationEditorParamsType.drawStep);

    final currentDraw = DrawingEditorClass._currentDraw!;
    if (!currentDraw.isEmpty()) {
      final [pageWidth, pageHeight] = parent.pageDimensions;
      final scale = parent.scale;

      final editor = parent.createAndAddNewEditor(
        offsetX: 0,
        offsetY: 0,
        isCentered: false,
        data: {
          'drawId': currentDrawId,
          'drawOutlines': currentDraw.getOutlines(
            pageWidth * scale,
            pageHeight * scale,
            scale,
            innerMargin,
          ),
          'drawingOptions': DrawingEditorClass._currentDrawingOptions,
          'mustBeCommitted': !isAborted,
        },
      );
      cleanup(true);
      return editor;
    }

    parent.drawLayer?.remove(currentDrawId);
    cleanup(true);
    return null;
  }

  /// Deserialize the drawing outlines.
  /// [pageX], [pageY], [pageWidth] and [pageHeight] describe the page,
  /// [innerMargin] is the inner margin and [data] the serialized data.
  InkDrawOutline deserializeDraw(
    double pageX,
    double pageY,
    double pageWidth,
    double pageHeight,
    double innerMargin,
    Map<String, Object?> data,
  ) {
    unreachable('Not implemented');
  }

  @override
  Future<AnnotationEditor?> deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) async {
    final rawDims = parent.viewport.rawDims;
    final drawOutlines = deserializeDraw(
      rawDims.pageX,
      rawDims.pageY,
      rawDims.pageWidth,
      rawDims.pageHeight,
      innerMargin,
      data,
    );
    final editor = await super.deserialize(data, parent, uiManager);
    if (editor is! DrawingEditor) {
      return editor;
    }
    editor.createDrawingOptions(data);
    editor.setDeserializedOutlines(drawOutlines);
    editor.onScaleChanging();
    editor.rotate();

    return editor;
  }

  @override
  bool canCreateNewEmptyEditor() => false;
}
