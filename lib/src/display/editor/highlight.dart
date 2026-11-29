// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/highlight.js`.
library;

import 'dart:typed_data';

import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../../shared/util.dart';
import 'annotation_editor_layer.dart';
import 'color_picker.dart';
import 'drawers/freedraw.dart';
import 'drawers/highlight.dart';
import 'drawers/outline.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'toolbar.dart';
import 'tools.dart';

List<double> _toDoubles(Object? value) => value is List
    ? [for (final v in value) v is num ? v.toDouble() : double.nan]
    : const [];

/// Convert the `boxes` creation parameter (the [SelectionBox]es of the text
/// selection, or [HighlightBox] records) into [HighlightBox] records.
List<HighlightBox>? _toHighlightBoxes(Object? boxes) {
  if (boxes is! List) {
    return null;
  }
  return [
    for (final box in boxes)
      if (box is SelectionBox)
        (x: box.x, y: box.y, width: box.width, height: box.height)
      else if (box is HighlightBox)
        box,
  ];
}

/// Basic draw editor in order to generate an Highlight annotation.
class HighlightEditor extends AnnotationEditor {
  web.Node? _anchorNode;

  int _anchorOffset = 0;

  List<HighlightBox>? _boxes;

  String? _clipPathId;

  ColorPicker? _colorPicker;

  BoxOutline? _focusOutlines;

  web.Node? _focusNode;

  int _focusOffset = 0;

  web.HTMLDivElement? _highlightDiv;

  BoxOutline? _highlightOutlines;

  int? _id;

  bool _isFreeHighlight = false;

  List<double>? _firstPoint;

  List<double>? _lastPoint;

  int? _outlineId;

  String _text = '';

  double _thickness;

  String _methodOfCreation = '';

  /// Upstream `static _defaultColor`.
  static String? defaultColor;

  /// Upstream `static _defaultOpacity`.
  static double defaultOpacity = 1;

  /// Upstream `static _defaultThickness`.
  static double defaultThickness = 12;

  static KeyboardManager<HighlightEditor>? _keyboardManagerInstance;

  /// Upstream `static get _keyboardManager`.
  static KeyboardManager<HighlightEditor> get keyboardManager =>
      _keyboardManagerInstance ??= KeyboardManager<HighlightEditor>([
        KeyboardShortcut(
          ['ArrowLeft', 'mac+ArrowLeft'],
          (self, _) => self.moveCaret(0),
        ),
        KeyboardShortcut(
          ['ArrowRight', 'mac+ArrowRight'],
          (self, _) => self.moveCaret(1),
        ),
        KeyboardShortcut(
          ['ArrowUp', 'mac+ArrowUp'],
          (self, _) => self.moveCaret(2),
        ),
        KeyboardShortcut(
          ['ArrowDown', 'mac+ArrowDown'],
          (self, _) => self.moveCaret(3),
        ),
      ]);

  /// Drop the cached keyboard manager (tests only).
  static void resetKeyboardManager() => _keyboardManagerInstance = null;

  /// Creation parameters ([AnnotationEditorParameters.extra]): `color`,
  /// `thickness`, `opacity`, `boxes` (the [SelectionBox]es of the text
  /// selection), `methodOfCreation`, `text`, `anchorNode`, `anchorOffset`,
  /// `focusNode`, `focusOffset` and, for a free highlight, `highlightId`,
  /// `highlightOutlines` and `clipPathId`.
  HighlightEditor(AnnotationEditorParameters params)
      : _thickness = _positiveOr(params.extra['thickness'], defaultThickness),
        super(params.copyWith(name: 'highlightEditor')) {
    final extra = params.extra;
    final extraColor = extra['color'];
    color = extraColor is String && extraColor.isNotEmpty
        ? extraColor
        : defaultColor;
    opacity = _positiveOr(extra['opacity'], defaultOpacity);
    _boxes = _toHighlightBoxes(extra['boxes']);
    _methodOfCreation = extra['methodOfCreation'] as String? ?? '';
    _text = extra['text'] as String? ?? '';
    isDraggable = false;

    final highlightId = extra['highlightId'];
    if (highlightId is int && highlightId > -1) {
      _isFreeHighlight = true;
      _createFreeOutlines(
        extra['highlightOutlines']! as FreeDrawOutline,
        highlightId: highlightId,
        clipPathId: extra['clipPathId'] as String?,
      );
      _addToDrawLayer();
    } else if (_boxes != null) {
      _anchorNode = extra['anchorNode'] as web.Node?;
      _anchorOffset = (extra['anchorOffset'] as num?)?.toInt() ?? 0;
      _focusNode = extra['focusNode'] as web.Node?;
      _focusOffset = (extra['focusOffset'] as num?)?.toInt() ?? 0;
      _createOutlines();
      _addToDrawLayer();
      rotate(rotation);
    }

    if (annotationElementId == null) {
      uiManager.a11yAlert('pdfjs-editor-highlight-added-alert');
    }
  }

  /// `value || defaultValue` for a number.
  static double _positiveOr(Object? value, double defaultValue) =>
      value is num && value != 0 && !value.isNaN
          ? value.toDouble()
          : defaultValue;

  @override
  String get editorType => HighlightEditorClass.instance.type;

  @override
  int get mode => HighlightEditorClass.instance.editorType;

  @override
  String? get defaultL10nId => 'pdfjs-editor-highlight-editor';

  /// The thickness (free highlights).
  double get thickness => _thickness;

  /// True for a free highlight (drawn with the pointer).
  bool get isFreeHighlight => _isFreeHighlight;

  /// The boxes of the highlighted text (not for a free highlight).
  List<HighlightBox>? get boxes => _boxes;

  /// The outlines of the highlight.
  BoxOutline? get highlightOutlines => _highlightOutlines;

  /// The id of the highlight in the draw layer.
  int? get highlightId => _id;

  /// The id of the focus outline in the draw layer.
  int? get outlineId => _outlineId;

  @override
  Map<String, Object?> get telemetryInitialData => {
        'action': 'added',
        'type': _isFreeHighlight ? 'free_highlight' : 'highlight',
        'color': uiManager.getNonHCMColorName(color ?? ''),
        'thickness': _thickness,
        'methodOfCreation': _methodOfCreation,
      };

  @override
  Map<String, Object?>? get telemetryFinalData => {
        'type': 'highlight',
        'color': uiManager.getNonHCMColorName(color ?? ''),
      };

  void _createOutlines() {
    final boxes = _boxes!;
    final outliner = HighlightOutliner(boxes, /* borderWidth = */ 0.001);
    final highlightOutlines = _highlightOutlines = outliner.getOutlines();
    final box = highlightOutlines.box;
    x = box[0];
    y = box[1];
    width = box[2];
    height = box[3];

    final outlinerForOutline = HighlightOutliner(
      boxes,
      /* borderWidth = */ 0.0025,
      /* innerMargin = */ 0.001,
      uiManager.direction == 'ltr',
    );
    final focusOutlines = _focusOutlines = outlinerForOutline.getOutlines();

    final firstPoint = highlightOutlines.firstPoint;
    _firstPoint = [
      (firstPoint[0] - x) / width,
      (firstPoint[1] - y) / height,
    ];
    // The last point is in the pages coordinate system.
    final lastPoint = focusOutlines.lastPoint;
    _lastPoint = [
      (lastPoint[0] - x) / width,
      (lastPoint[1] - y) / height,
    ];
  }

  void _createFreeOutlines(
    FreeDrawOutline highlightOutlines, {
    int? highlightId,
    String? clipPathId,
  }) {
    _highlightOutlines = highlightOutlines;
    const extraThickness = 1.5;
    final focusOutlines = _focusOutlines = highlightOutlines.getNewOutline(
      /* Slightly bigger than the highlight in order to have a little
         space between the highlight and the outline. */
      _thickness / 2 + extraThickness,
      /* innerMargin = */ 0.0025,
    );

    final drawLayer = parent?.drawLayer;
    if (highlightId != null && highlightId >= 0) {
      _id = highlightId;
      _clipPathId = clipPathId;
      // We need to redraw the highlight because we change the coordinates to be
      // in the box coordinate system.
      drawLayer?.finalizeDraw(
        highlightId,
        DrawProperties(
          bbox: highlightOutlines.box,
          path: {'d': highlightOutlines.toSVGPath()},
        ).toMap(),
      );
      _outlineId = drawLayer?.drawOutline(
        DrawProperties(
          rootClass: {'highlightOutline': true, 'free': true},
          bbox: focusOutlines.box,
          path: {'d': focusOutlines.toSVGPath()},
        ).toMap(),
        /* mustRemoveSelfIntersections = */ true,
      );
    } else if (parent != null) {
      final angle = parent!.viewport.rotation;
      _updateDrawLayer(
        _id,
        DrawProperties(
          bbox: _rotateBbox(
            highlightOutlines.box,
            (angle - rotation + 360) % 360,
          ),
          path: {'d': highlightOutlines.toSVGPath()},
        ),
      );
      _updateDrawLayer(
        _outlineId,
        DrawProperties(
          bbox: _rotateBbox(focusOutlines.box, angle),
          path: {'d': focusOutlines.toSVGPath()},
        ),
      );
    }
    final box = highlightOutlines.box;
    final bx = box[0], by = box[1], bw = box[2], bh = box[3];
    switch (rotation) {
      case 0:
        x = bx;
        y = by;
        width = bw;
        height = bh;
      case 90:
        {
          final [pageWidth, pageHeight] = parentDimensions;
          x = by;
          y = 1 - bx;
          width = (bw * pageHeight) / pageWidth;
          height = (bh * pageWidth) / pageHeight;
        }
      case 180:
        x = 1 - bx;
        y = 1 - by;
        width = bw;
        height = bh;
      case 270:
        {
          final [pageWidth, pageHeight] = parentDimensions;
          x = 1 - by;
          y = bx;
          width = (bw * pageHeight) / pageWidth;
          height = (bh * pageWidth) / pageHeight;
        }
    }

    final firstPoint = highlightOutlines.firstPoint;
    _firstPoint = [(firstPoint[0] - bx) / bw, (firstPoint[1] - by) / bh];
    final lastPoint = focusOutlines.lastPoint;
    _lastPoint = [(lastPoint[0] - bx) / bw, (lastPoint[1] - by) / bh];
  }

  void _updateDrawLayer(int? id, DrawProperties properties) {
    if (id == null) {
      return;
    }
    parent?.drawLayer?.updateProperties(id, properties.toMap());
  }

  @override
  void translateInPage(double x, double y) {}

  @override
  List<double>? get toolbarPosition => _lastPoint;

  @override
  List<double>? get commentButtonPosition => _firstPoint;

  @override
  void updateParams(int type, Object? value) {
    switch (type) {
      case AnnotationEditorParamsType.highlightColor:
        _updateColor(value as String);
      case AnnotationEditorParamsType.highlightThickness:
        _updateThickness((value as num).toDouble());
    }
  }

  @override
  List<MapEntry<int, Object?>> get propertiesToUpdate {
    final color = this.color;
    return [
      MapEntry(
        AnnotationEditorParamsType.highlightColor,
        color == null || color.isEmpty ? defaultColor : color,
      ),
      MapEntry(
        AnnotationEditorParamsType.highlightThickness,
        _thickness == 0 ? defaultThickness : _thickness,
      ),
      MapEntry(AnnotationEditorParamsType.highlightFree, _isFreeHighlight),
    ];
  }

  @override
  void onUpdatedColor() {
    _updateDrawLayer(
      _id,
      DrawProperties(
        root: {
          'fill': color,
          'fill-opacity': opacity == null ? null : jsNum(opacity!),
        },
      ),
    );
    final newColor = color;
    if (newColor != null) {
      _colorPicker?.updateColor(newColor);
    }
    super.onUpdatedColor();
  }

  /// Update the color and make this action undoable.
  void _updateColor(String color) {
    void setColorAndOpacity(String? col, double? opa) {
      this.color = col;
      opacity = opa;
      onUpdatedColor();
    }

    final savedColor = this.color;
    final savedOpacity = opacity;
    addCommands(
      cmd: () => setColorAndOpacity(color, defaultOpacity),
      undo: () => setColorAndOpacity(savedColor, savedOpacity),
      post: () => uiManager.updateUI(this),
      mustExec: true,
      type: AnnotationEditorParamsType.highlightColor,
      overwriteIfSameType: true,
      keepUndo: true,
    );

    reportTelemetry(
      {
        'action': 'color_changed',
        'color': uiManager.getNonHCMColorName(color),
      },
      /* mustWait = */ true,
    );
  }

  /// Update the thickness and make this action undoable.
  void _updateThickness(double thickness) {
    final savedThickness = _thickness;
    void setThickness(double th) {
      _thickness = th;
      _changeThickness(th);
    }

    addCommands(
      cmd: () => setThickness(thickness),
      undo: () => setThickness(savedThickness),
      post: () => uiManager.updateUI(this),
      mustExec: true,
      type: AnnotationEditorParamsType.inkThickness,
      overwriteIfSameType: true,
      keepUndo: true,
    );
    reportTelemetry(
      {'action': 'thickness_changed', 'thickness': thickness},
      /* mustWait = */ true,
    );
  }

  @override
  List<EditorToolbarButton>? get toolbarButtons {
    if (uiManager.highlightColors != null) {
      final colorPicker = _colorPicker = ColorPicker(editor: this);
      return [('colorPicker', colorPicker)];
    }
    return super.toolbarButtons;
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
  void fixAndSetPosition([int? rotation]) {
    super.fixAndSetPosition(_getRotation());
  }

  @override
  List<double> getBaseTranslation() {
    // The editor itself doesn't have any CSS border (we're drawing one
    // ourselves in using SVG).
    return [0, 0];
  }

  @override
  List<double> getRect(double tx, double ty, [int? rotation]) =>
      super.getRect(tx, ty, _getRotation());

  @override
  void onceAdded(bool focus) {
    if (annotationElementId == null) {
      parent!.addUndoableEditor(this);
    }
    if (focus) {
      div!.focus();
    }
  }

  @override
  void remove() {
    _cleanDrawLayer();
    reportTelemetry({'action': 'deleted'});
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
      _cleanDrawLayer();
    } else if (parent != null) {
      _addToDrawLayer(parent);
      // If mustBeSelected is true it means that this editor was selected
      // when its parent has been destroyed, hence we must select it again.
      mustBeSelected = this.parent == null &&
          (div?.classList.contains('selectedEditor') ?? false);
    }
    super.setParent(parent);
    show(isVisible);
    if (mustBeSelected) {
      // We select it after the parent has been set.
      select();
    }
  }

  void _changeThickness(double thickness) {
    if (!_isFreeHighlight) {
      return;
    }
    _createFreeOutlines(
      (_highlightOutlines! as FreeDrawOutline).getNewOutline(thickness / 2),
    );
    fixAndSetPosition();
    setDims();
  }

  void _cleanDrawLayer() {
    final id = _id;
    final parent = this.parent;
    if (id == null || parent == null) {
      return;
    }
    parent.drawLayer?.remove(id);
    _id = null;
    final outlineId = _outlineId;
    if (outlineId != null) {
      parent.drawLayer?.remove(outlineId);
    }
    _outlineId = null;
  }

  void _addToDrawLayer([AnnotationEditorLayer? newParent]) {
    final parent = newParent ?? this.parent;
    final highlightOutlines = _highlightOutlines;
    final focusOutlines = _focusOutlines;
    if (_id != null ||
        parent == null ||
        highlightOutlines == null ||
        focusOutlines == null) {
      return;
    }
    final drawLayer = parent.drawLayer;
    if (drawLayer == null) {
      return;
    }
    final result = drawLayer.draw(
      DrawProperties(
        bbox: highlightOutlines.box,
        root: {
          'viewBox': '0 0 1 1',
          'fill': color,
          'fill-opacity': opacity == null ? null : jsNum(opacity!),
        },
        rootClass: {'highlight': true, 'free': _isFreeHighlight},
        path: {'d': highlightOutlines.toSVGPath()},
      ).toMap(),
      isPathUpdatable: false,
      hasClip: true,
    );
    _id = result['id'] as int;
    _clipPathId = result['clipPathId'] as String?;
    _outlineId = drawLayer.drawOutline(
      DrawProperties(
        rootClass: {'highlightOutline': true, 'free': _isFreeHighlight},
        bbox: focusOutlines.box,
        path: {'d': focusOutlines.toSVGPath()},
      ).toMap(),
      /* mustRemoveSelfIntersections = */ _isFreeHighlight,
    );

    final highlightDiv = _highlightDiv;
    if (highlightDiv != null) {
      highlightDiv.style.clipPath = _clipPathId ?? '';
    }
  }

  static List<double> _rotateBbox(List<double> box, int angle) {
    final x = box[0], y = box[1], width = box[2], height = box[3];
    switch (angle) {
      case 90:
        return [1 - y - height, x, height, width];
      case 180:
        return [1 - x - width, 1 - y - height, width, height];
      case 270:
        return [y, 1 - x - width, height, width];
    }
    return [x, y, width, height];
  }

  @override
  void rotate(int angle) {
    // We need to rotate the svgs because of the coordinates system.
    final highlightOutlines = _highlightOutlines;
    final focusOutlines = _focusOutlines;
    if (highlightOutlines == null || focusOutlines == null) {
      return;
    }
    List<double> box;
    if (_isFreeHighlight) {
      angle = (angle - rotation + 360) % 360;
      box = _rotateBbox(highlightOutlines.box, angle);
    } else {
      // An highlight annotation is always drawn horizontally.
      box = _rotateBbox([x, y, width, height], angle);
    }
    _updateDrawLayer(
      _id,
      DrawProperties(bbox: box, root: {'data-main-rotation': '$angle'}),
    );
    _updateDrawLayer(
      _outlineId,
      DrawProperties(
        bbox: _rotateBbox(focusOutlines.box, angle),
        root: {'data-main-rotation': '$angle'},
      ),
    );
  }

  @override
  web.HTMLDivElement render() {
    final existingDiv = this.div;
    if (existingDiv != null) {
      return existingDiv;
    }

    final div = super.render();
    if (_text.isNotEmpty) {
      div.setAttribute('aria-label', _text);
      div.setAttribute('role', 'mark');
    }
    if (_isFreeHighlight) {
      div.classList.add('free');
    } else {
      addDomListener(
        div,
        'keydown',
        (e) => _keydown(e as web.KeyboardEvent),
        signal: uiManager.signal,
      );
    }
    final highlightDiv =
        _highlightDiv = web.document.createElement('div') as web.HTMLDivElement;
    div.append(highlightDiv);
    highlightDiv.setAttribute('aria-hidden', 'true');
    highlightDiv.className = 'internal';
    highlightDiv.style.clipPath = _clipPathId ?? '';
    setDims();

    bindEvents(
      highlightDiv,
      {
        'pointerover': (_) => pointerover(),
        'pointerleave': (_) => pointerleave(),
      },
      signal: uiManager.signal,
    );
    enableEditing();

    return div;
  }

  void pointerover() {
    if (!isSelected) {
      _updateDrawLayer(
        _outlineId,
        DrawProperties(rootClass: {'hovered': true}),
      );
    }
  }

  void pointerleave() {
    if (!isSelected) {
      _updateDrawLayer(
        _outlineId,
        DrawProperties(rootClass: {'hovered': false}),
      );
    }
  }

  void _keydown(web.KeyboardEvent event) {
    keyboardManager.exec(this, event);
  }

  /// Upstream `_moveCaret(direction)`.
  void moveCaret(int direction) {
    parent?.unselect(this);
    switch (direction) {
      case 0 /* left */ :
      case 2 /* up */ :
        _setCaret(/* start = */ true);
      case 1 /* right */ :
      case 3 /* down */ :
        _setCaret(/* start = */ false);
    }
  }

  void _setCaret(bool start) {
    final anchorNode = _anchorNode;
    if (anchorNode == null) {
      return;
    }
    final selection = web.window.getSelection();
    if (selection == null) {
      return;
    }
    if (start) {
      selection.setPosition(anchorNode, _anchorOffset);
    } else {
      selection.setPosition(_focusNode, _focusOffset);
    }
  }

  @override
  void select() {
    super.select();
    if (_outlineId == null) {
      return;
    }
    _updateDrawLayer(
      _outlineId,
      DrawProperties(rootClass: {'hovered': false, 'selected': true}),
    );
  }

  @override
  void unselect() {
    super.unselect();
    if (_outlineId == null) {
      return;
    }
    _updateDrawLayer(
      _outlineId,
      DrawProperties(rootClass: {'selected': false}),
    );
    if (!_isFreeHighlight) {
      _setCaret(/* start = */ false);
    }
  }

  @override
  bool get mustFixPosition => !_isFreeHighlight;

  @override
  void show([bool? visible]) {
    final value = visible ?? isVisible;
    super.show(value);
    if (parent != null) {
      _updateDrawLayer(_id, DrawProperties(rootClass: {'hidden': !value}));
      _updateDrawLayer(
        _outlineId,
        DrawProperties(rootClass: {'hidden': !value}),
      );
    }
  }

  int _getRotation() {
    // Highlight annotations are always drawn horizontally but if
    // a free highlight annotation can be rotated.
    return _isFreeHighlight ? rotation : 0;
  }

  List<double>? _serializeBoxes() {
    if (_isFreeHighlight) {
      return null;
    }
    final [pageWidth, pageHeight] = pageDimensions;
    final [pageX, pageY] = pageTranslation;
    final boxes = _boxes!;
    final quadPoints = List<double>.filled(boxes.length * 8, 0);
    var i = 0;
    for (final (:x, :y, :width, :height) in boxes) {
      final sx = x * pageWidth + pageX;
      final sy = (1 - y) * pageHeight + pageY;
      // Serializes the rectangle in the Adobe Acrobat format.
      // The rectangle's coordinates (b = bottom, t = top, L = left, R = right)
      // are ordered as follows: tL, tR, bL, bR (bL origin).
      quadPoints[i] = quadPoints[i + 4] = sx;
      quadPoints[i + 1] = quadPoints[i + 3] = sy;
      quadPoints[i + 2] = quadPoints[i + 6] = sx + width * pageWidth;
      quadPoints[i + 5] = quadPoints[i + 7] = sy - height * pageHeight;
      i += 8;
    }
    return Float32List.fromList(quadPoints);
  }

  /// The serialized outlines: a list of polygons for a highlight, the
  /// `{ outline, points }` of a free highlight.
  Object _serializeOutlines(List<double> rect) {
    final serialized = _highlightOutlines!.serialize(rect, _getRotation());
    if (serialized is FreeDrawSerialized) {
      return <String, Object?>{
        'outline': serialized.outline,
        'points': serialized.points,
      };
    }
    return serialized;
  }

  @override
  Map<String, Object?>? serialize({
    bool isForCopying = false,
    Object? context,
  }) {
    // It doesn't make sense to copy/paste a highlight annotation.
    if (isEmpty() || isForCopying) {
      return null;
    }

    if (deleted) {
      return serializeDeleted();
    }

    final color = AnnotationEditor.colorManager.convert(
      uiManager.getNonHCMColor(this.color ?? ''),
    );
    final serialized = super.serialize(
      isForCopying: isForCopying,
      context: context,
    )!;
    serialized.addAll({
      'color': color,
      'opacity': opacity,
      'thickness': _thickness,
      'quadPoints': _serializeBoxes(),
      'outlines': _serializeOutlines(
        (serialized['rect']! as List<double>),
      ),
    });
    addComment(serialized);

    if (annotationElementId != null && !_hasElementChanged(serialized)) {
      return null;
    }

    serialized['id'] = annotationElementId;
    return serialized;
  }

  bool _hasElementChanged(Map<String, Object?> serialized) {
    final color = _toDoubles(initialData?['color']);
    final serializedColor = serialized['color']! as List<int>;
    var colorChanged = false;
    for (var i = 0; i < serializedColor.length; i++) {
      if (i >= color.length || serializedColor[i] != color[i]) {
        colorChanged = true;
        break;
      }
    }
    return hasEditedComment || colorChanged;
  }

  @override
  web.HTMLElement? renderAnnotationElement(EditableAnnotation annotation) {
    if (deleted) {
      annotation.hide();
      return null;
    }
    annotation.updateEdited(rect: getPDFRect(), popup: comment);

    return null;
  }
}

/// The class-level behaviour of [HighlightEditor].
class HighlightEditorClass extends AnnotationEditorClass {
  HighlightEditorClass._();

  static final HighlightEditorClass instance = HighlightEditorClass._();

  /// Upstream `static _freeHighlightId`.
  int freeHighlightId = -1;

  /// Upstream `static _freeHighlight`.
  FreeHighlightOutliner? freeHighlight;

  /// Upstream `static _freeHighlightClipId`.
  String freeHighlightClipId = '';

  @override
  String get type => 'highlight';

  @override
  int get editorType => AnnotationEditorType.highlight;

  @override
  AnnotationEditor create(AnnotationEditorParameters params) =>
      HighlightEditor(params);

  @override
  void initialize(EditorL10n? l10n, AnnotationEditorUIManager uiManager) {
    super.initialize(l10n, uiManager);
    final colors = uiManager.highlightColors;
    final defaultColor = HighlightEditor.defaultColor;
    if (defaultColor == null || defaultColor.isEmpty) {
      HighlightEditor.defaultColor =
          colors != null && colors.isNotEmpty ? colors.values.first : '#fff066';
    }
  }

  @override
  void updateDefaultParams(int type, Object? value) {
    switch (type) {
      case AnnotationEditorParamsType.highlightColor:
        HighlightEditor.defaultColor = value as String?;
      case AnnotationEditorParamsType.highlightThickness:
        HighlightEditor.defaultThickness = (value as num).toDouble();
    }
  }

  @override
  List<MapEntry<int, Object?>> get defaultPropertiesToUpdate => [
        MapEntry(
          AnnotationEditorParamsType.highlightColor,
          HighlightEditor.defaultColor,
        ),
        MapEntry(
          AnnotationEditorParamsType.highlightThickness,
          HighlightEditor.defaultThickness,
        ),
      ];

  @override
  Map<String, Object?>? computeTelemetryFinalData(
    Map<String, Map<Object?, int>> data,
  ) {
    // We want to know how many colors have been used.
    return {'numberOfColors': data['color']?.length ?? 0};
  }

  @override
  void startHighlighting(
    AnnotationEditorLayer parent,
    bool isLTR, {
    required web.Element target,
    required double x,
    required double y,
  }) {
    final textLayer = target;
    final rect = textLayer.getBoundingClientRect();
    final layerX = rect.x, layerY = rect.y;
    final parentWidth = rect.width, parentHeight = rect.height;

    final ac = web.AbortController();
    final signal = parent.combinedSignal(ac);

    void pointerUpCallback(web.Event e) {
      ac.abort();
      _endHighlight(parent, e);
    }

    addDomListener(web.window, 'blur', pointerUpCallback, signal: signal);
    addDomListener(web.window, 'pointerup', pointerUpCallback, signal: signal);
    addDomListener(
      web.window,
      'pointerdown',
      stopEvent /* Avoid to have undesired clicks during the drawing. */,
      capture: true,
      passive: false,
      signal: signal,
    );
    addDomListener(web.window, 'contextmenu', noContextMenu, signal: signal);

    addDomListener(
      textLayer,
      'pointermove',
      (e) => _highlightMove(parent, e as web.PointerEvent),
      signal: signal,
    );
    final freeHighlight = this.freeHighlight = FreeHighlightOutliner(
      x,
      y,
      [layerX, layerY, parentWidth, parentHeight],
      parent.scale,
      HighlightEditor.defaultThickness / 2,
      isLTR,
      /* innerMargin = */ 0.001,
    );
    final drawLayer = parent.drawLayer;
    if (drawLayer == null) {
      return;
    }
    final result = drawLayer.draw(
      DrawProperties(
        bbox: [0, 0, 1, 1],
        root: {
          'viewBox': '0 0 1 1',
          'fill': HighlightEditor.defaultColor,
          'fill-opacity': jsNum(HighlightEditor.defaultOpacity),
        },
        rootClass: {'highlight': true, 'free': true},
        path: {'d': freeHighlight.toSVGPath()},
      ).toMap(),
      isPathUpdatable: true,
      hasClip: true,
    );
    freeHighlightId = result['id'] as int;
    freeHighlightClipId = result['clipPathId'] as String? ?? '';
  }

  void _highlightMove(AnnotationEditorLayer parent, web.PointerEvent event) {
    final freeHighlight = this.freeHighlight;
    if (freeHighlight == null) {
      return;
    }
    if (freeHighlight.add(event.x.toDouble(), event.y.toDouble())) {
      // Redraw only if the point has been added.
      parent.drawLayer?.updateProperties(
        freeHighlightId,
        DrawProperties(path: {'d': freeHighlight.toSVGPath()}).toMap(),
      );
    }
  }

  void _endHighlight(AnnotationEditorLayer parent, web.Event event) {
    final freeHighlight = this.freeHighlight;
    if (freeHighlight != null && !freeHighlight.isEmpty()) {
      final mouseEvent =
          event.isA<web.MouseEvent>() ? event as web.MouseEvent : null;
      parent.createAndAddNewEditor(
        offsetX: mouseEvent?.offsetX.toDouble() ?? 0,
        offsetY: mouseEvent?.offsetY.toDouble() ?? 0,
        isCentered: false,
        data: {
          'highlightId': freeHighlightId,
          'highlightOutlines': freeHighlight.getOutlines(),
          'clipPathId': freeHighlightClipId,
          'methodOfCreation': 'main_toolbar',
        },
      );
    } else {
      parent.drawLayer?.remove(freeHighlightId);
    }
    freeHighlightId = -1;
    this.freeHighlight = null;
    freeHighlightClipId = '';
  }

  @override
  Future<AnnotationEditor?> deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) =>
      _deserialize(data, parent, uiManager, null);

  Future<AnnotationEditor?> _deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
    Map<String, Object?>? initialData,
  ) async {
    final color = [for (final c in _toDoubles(data['color'])) c.toInt()];
    final quadPoints = data['quadPoints'];
    final inkLists = data['inkLists'];
    final outlines = data['outlines'];
    final opacity = data['opacity'];
    final editor = await super.deserialize(data, parent, uiManager);
    if (editor is! HighlightEditor) {
      return editor;
    }

    editor.color = Util.makeHexColor(color[0], color[1], color[2]);
    editor.opacity = opacity is num && opacity != 0 ? opacity.toDouble() : 1;
    if (inkLists != null) {
      editor._thickness = (data['thickness'] as num).toDouble();
    }
    editor.initialData = initialData;
    final comment = data['comment'];
    if (comment is String && comment.isNotEmpty) {
      editor.setCommentData(
        comment: comment,
        popupRef: data['popupRef'],
        richText: data['richText'],
      );
    }

    final [pageWidth, pageHeight] = editor.pageDimensions;
    final [pageX, pageY] = editor.pageTranslation;

    if (quadPoints is List && quadPoints.isNotEmpty) {
      final qp = _toDoubles(quadPoints);
      final boxes = editor._boxes = [];
      for (var i = 0; i < qp.length; i += 8) {
        boxes.add((
          x: (qp[i] - pageX) / pageWidth,
          y: 1 - (qp[i + 1] - pageY) / pageHeight,
          width: (qp[i + 2] - qp[i]) / pageWidth,
          height: (qp[i + 1] - qp[i + 5]) / pageHeight,
        ));
      }
      editor._createOutlines();
      editor._addToDrawLayer();
      editor.rotate(editor.rotation);
    } else if (inkLists != null || outlines != null) {
      editor._isFreeHighlight = true;
      final allPoints = inkLists is List
          ? inkLists
          : (outlines is Map ? outlines['points'] as List? : null) ?? const [];
      final points = _toDoubles(allPoints.isEmpty ? null : allPoints.first);
      var px = points[0] - pageX;
      var py = pageHeight - (points[1] - pageY);
      final outliner = FreeHighlightOutliner(
        px,
        py,
        [0, 0, pageWidth, pageHeight],
        1,
        editor._thickness / 2,
        true,
        0.001,
      );
      for (var i = 0, ii = points.length; i < ii; i += 2) {
        px = points[i] - pageX;
        py = pageHeight - (points[i + 1] - pageY);
        outliner.add(px, py);
      }
      final drawLayer = parent.drawLayer;
      int? id;
      String? clipPathId;
      if (drawLayer != null) {
        final result = drawLayer.draw(
          DrawProperties(
            bbox: [0, 0, 1, 1],
            root: {
              'viewBox': '0 0 1 1',
              'fill': editor.color,
              // Upstream reads `editor._defaultOpacity` (undefined).
              'fill-opacity': jsNum(HighlightEditor.defaultOpacity),
            },
            rootClass: {'highlight': true, 'free': true},
            path: {'d': outliner.toSVGPath()},
          ).toMap(),
          isPathUpdatable: true,
          hasClip: true,
        );
        id = result['id'] as int;
        clipPathId = result['clipPathId'] as String?;
      }
      editor._createFreeOutlines(
        outliner.getOutlines(),
        highlightId: id ?? -1,
        clipPathId: clipPathId,
      );
      editor._addToDrawLayer();
      editor.rotate(editor.parentRotation);
    }

    return editor;
  }

  /// Build an editor from an existing highlight annotation (or from an ink
  /// annotation drawn as a free highlight).
  @override
  Future<AnnotationEditor?> deserializeAnnotationElement(
    EditableAnnotation annotation,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) async {
    final annotationData = annotation.data;
    final contentsObj = annotationData['contentsObj'];
    final contents = contentsObj is Map ? contentsObj['str'] as String? : null;
    final id = annotationData['id'] as String?;
    final common = <String, Object?>{
      'annotationType': AnnotationEditorType.highlight,
      'color': [for (final c in _toDoubles(annotationData['color'])) c.toInt()],
      'boxes': null,
      'pageIndex': parent.pageIndex,
      'rect': _toDoubles(annotationData['rect']),
      'rotation': annotationData['rotation'],
      'annotationElementId': id,
      'id': id,
      'deleted': false,
      'popupRef': annotationData['popupRef'],
      'richText': annotationData['richText'],
      'comment': (contents == null || contents.isEmpty) ? null : contents,
      'creationDate': annotationData['creationDate'],
      'modificationDate': annotationData['modificationDate'],
    };
    final Map<String, Object?> data;
    if (annotationData['inkLists'] is List) {
      // An ink annotation (a free highlight).
      final borderStyle = annotationData['borderStyle'];
      data = {
        ...common,
        'thickness': borderStyle is Map ? borderStyle['rawWidth'] : null,
        'inkLists': annotationData['inkLists'],
      };
    } else {
      data = {
        ...common,
        'opacity': annotationData['opacity'],
        'quadPoints': annotationData['quadPoints'],
      };
    }
    return _deserialize(data, parent, uiManager, data);
  }

  @override
  bool canCreateNewEmptyEditor() => false;
}
