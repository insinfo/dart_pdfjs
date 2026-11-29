// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:convert';

import 'package:dart_pdfjs/src/display/editor/annotation_editor_layer.dart';
import 'package:dart_pdfjs/src/display/editor/comment.dart';
import 'package:dart_pdfjs/src/display/editor/editor.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/display/editor/ink.dart';
import 'package:dart_pdfjs/src/shared/js_compat.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'editor_test_utils.dart';

Matcher _closeToList(List<double> expected, [double delta = 1e-2]) =>
    pairwiseCompare<double, num>(
      expected,
      (e, a) => (e - a).abs() <= delta,
      'close to',
    );

List<double> _doubles(Object? list) =>
    [for (final v in list! as List) v == null ? double.nan : (v as num) * 1.0];

/// Serialized ink data (page coordinates) used by the round-trip tests.
Map<String, Object?> _inkData({int rotation = 0}) => {
      'annotationType': AnnotationEditorType.ink,
      'color': [255, 0, 0],
      'thickness': 3,
      'opacity': 0.5,
      'paths': {
        'points': [
          [100.0, 500.0, 200.0, 520.0, 300.0, 480.0, 320.0, 400.0],
          [400.0, 300.0, 420.0, 320.0],
        ],
      },
      'pageIndex': 0,
      'rect': [97.0, 297.0, 423.0, 523.0],
      'rotation': rotation,
    };

void main() {
  late EditorFixture fixture;

  setUpAll(() {
    AnnotationEditorLayer.resetEditorTypes();
    AnnotationEditorLayer.registerEditorType(InkEditorClass.instance);
  });

  setUp(() {
    // The layer initializes the editor classes only once.
    AnnotationEditorLayer.initialized = false;
    fixture = EditorFixture();
    fixture.uiManager.viewParameters.realScale = 1;
  });

  tearDown(() {
    fixture.dispose();
  });

  web.PointerEvent pointer(String type, double x, double y, {int id = 1}) {
    return web.PointerEvent(
      type,
      web.PointerEventInit(
        bubbles: true,
        cancelable: true,
        clientX: x.round(),
        clientY: y.round(),
        button: 0,
        pointerId: id,
        pointerType: 'mouse',
        isPrimary: true,
      ),
    );
  }

  /// Draw a line through [points] (layer coordinates) with the mouse.
  void drawLine(AnnotationEditorLayer layer, List<(double, double)> points) {
    final div = layer.div!;
    // The rect is computed for each event: the page can scroll.
    void send(String type, double x, double y) {
      final rect = div.getBoundingClientRect();
      div.dispatchEvent(pointer(type, rect.left + x, rect.top + y));
    }

    final (x0, y0) = points.first;
    send('pointerdown', x0, y0);
    for (final (x, y) in points.skip(1)) {
      send('pointermove', x, y);
    }
    final (xn, yn) = points.last;
    send('pointerup', xn, yn);
  }

  Future<AnnotationEditorLayer> inkLayer({int rotation = 0}) async {
    final layer = fixture.addLayer(rotation: rotation, withDrawLayer: true);
    await fixture.uiManager.updateMode(AnnotationEditorType.ink);
    return layer;
  }

  Future<InkEditor> deserialize(
    AnnotationEditorLayer layer,
    Map<String, Object?> data,
  ) async {
    final editor = (await layer.deserialize(data))! as InkEditor;
    layer.add(editor);
    return editor;
  }

  web.Element? drawing(InkEditor editor) =>
      fixture.viewer.querySelector('.canvasWrapper svg.draw');

  group('drawing', () {
    test('creates an editor at the end of the drawing session', () async {
      final layer = await inkLayer();
      drawLine(layer, [(100, 100), (150, 120), (200, 180), (250, 200)]);

      // While drawing, the path is updatable in the draw layer.
      final svg = fixture.viewer.querySelector('.canvasWrapper svg.draw')!;
      final path = svg.querySelector('path')!;
      expect(path.getAttribute('d'), contains('M 1225 947C1736 1105'));
      expect(svg.getAttribute('stroke-linecap'), 'round');

      final editor = layer.endDrawingSession()! as InkEditor;
      expect(editor.editorType, 'ink');
      expect(editor.mode, AnnotationEditorType.ink);
      expect(editor.div!.className, contains('inkEditor'));
      expect(editor.div!.classList.contains('draw'), isTrue);
      expect(editor.div!.classList.contains('disabled'), isTrue);
      expect(editor.isDraggable, isTrue);
      expect(editor.isResizable, isTrue);
      expect(editor.willKeepAspectRatio, isTrue);
      expect(editor.color, AnnotationEditor.defaultLineColor);
      expect(editor.opacity, 1);
      expect(editor.drawOutlines!.lines, hasLength(1));
      expect(editor.isSelected, isTrue);

      // The viewBox of the drawing is now its bounding box.
      final viewBox = svg.getAttribute('viewBox')!.split(' ');
      expect(viewBox, hasLength(4));
      expect(viewBox, isNot(['0', '0', '10000', '10000']));
      expect(path.getAttribute('d'), startsWith('M'));

      final serialized = editor.serialize()!;
      expect(serialized['annotationType'], AnnotationEditorType.ink);
      expect(serialized['thickness'], 1);
      expect(serialized['opacity'], 1);
      final paths = serialized['paths']! as Map;
      final points = _doubles((paths['points'] as List).single);
      // The layer is 816px wide for a 612pt page (hence the 0.75 factor).
      expect(
        points,
        _closeToList([75, 717, 112.5, 702, 150, 657, 187.5, 642], 0.1),
      );
      // The rect contains the inner margin (3) and half of the thickness.
      final rect = (serialized['rect']! as List).cast<num>();
      expect(rect[0], closeTo(71.5, 0.1));
      // The last curve ends between the last two points.
      expect(rect[2], closeTo(172.25, 0.1));
    });

    test('several lines can be drawn and undone one by one', () async {
      final layer = await inkLayer();
      drawLine(layer, [(100, 100), (150, 120), (200, 180), (250, 200)]);
      drawLine(layer, [(300, 300), (350, 320), (400, 380), (450, 400)]);
      final path = fixture.viewer.querySelector('.canvasWrapper svg path')!;
      final twoLines = path.getAttribute('d')!;
      expect('M'.allMatches(twoLines), hasLength(2));

      // Undo the second line (a draw step).
      fixture.uiManager.undo();
      expect('M'.allMatches(path.getAttribute('d')!), hasLength(1));
      fixture.uiManager.redo();
      // The path is rebuilt (only the spacing differs).
      expect(
        path.getAttribute('d')!.replaceAll(' ', ''),
        twoLines.replaceAll(' ', ''),
      );

      final editor = layer.endDrawingSession()! as InkEditor;
      expect(editor.drawOutlines!.lines, hasLength(2));
      final serialized = editor.serialize()!;
      expect((serialized['paths']! as Map)['lines'], hasLength(2));
    });

    test('an aborted session without points creates nothing', () async {
      final layer = await inkLayer();
      final div = layer.div!;
      final rect = div.getBoundingClientRect();
      div.dispatchEvent(
        pointer('pointerdown', rect.left + 10, rect.top + 10),
      );
      final editor = layer.endDrawingSession(true);
      // A single point is still a drawing.
      expect(editor, isA<InkEditor>());
      expect(editor!.isSelected, isFalse);
    });

    test('the default parameters apply to new drawings', () async {
      final layer = await inkLayer();
      final ink = InkEditorClass.instance;
      ink.updateDefaultParams(AnnotationEditorParamsType.inkThickness, 7);
      ink.updateDefaultParams(AnnotationEditorParamsType.inkColor, '#00ff00');
      ink.updateDefaultParams(AnnotationEditorParamsType.inkOpacity, 0.25);
      expect(
        [
          for (final e in ink.defaultPropertiesToUpdate) [e.key, e.value],
        ],
        [
          [AnnotationEditorParamsType.inkThickness, 7],
          [AnnotationEditorParamsType.inkColor, '#00ff00'],
          [AnnotationEditorParamsType.inkOpacity, 0.25],
        ],
      );
      drawLine(layer, [(100, 100), (150, 120), (200, 180)]);
      final svg = fixture.viewer.querySelector('.canvasWrapper svg')!;
      expect(svg.getAttribute('stroke-width'), '7');
      expect(svg.getAttribute('stroke'), '#00ff00');
      final editor = layer.endDrawingSession()! as InkEditor;
      final serialized = editor.serialize()!;
      expect(serialized['color'], [0, 255, 0]);
      expect(serialized['thickness'], 7);
      expect(serialized['opacity'], 0.25);
    });
  });

  group('serialization', () {
    for (final rotation in [0, 90, 180, 270]) {
      test('round-trips in rotation $rotation', () async {
        final layer = await inkLayer(rotation: rotation);
        final editor = await deserialize(layer, _inkData(rotation: rotation));
        expect(editor.rotation, rotation);
        expect(editor.color, '#ff0000');
        expect(editor.opacity, 0.5);

        final serialized = editor.serialize()!;
        expect(serialized['rotation'], rotation);
        expect(serialized['color'], [255, 0, 0]);
        expect(serialized['thickness'], 3);
        final paths = serialized['paths']! as Map;
        final points = paths['points']! as List;
        expect(
          _doubles(points[0]),
          _closeToList([100, 500, 200, 520, 300, 480, 320, 400]),
        );
        expect(_doubles(points[1]), _closeToList([400, 300, 420, 320]));
        expect(paths['lines'], hasLength(2));
        // The rect of the editor contains the inner margin (3) and half of
        // the thickness.
        final rect = (serialized['rect']! as List).cast<num>();
        expect(
          [for (final v in rect) v.toDouble()],
          _closeToList([95.5, 295.5, 424.5, 515.78], 0.1),
        );

        // Deserialize again (from the copy) and compare.
        final copy = editor.serialize(isForCopying: true)!;
        expect(copy['isCopy'], isTrue);
        // A copy is moved when pasted: deserialize it as a regular editor.
        final again = await deserialize(
          layer,
          _jsonSafe(copy)..['isCopy'] = false,
        );
        final serializedAgain = again.serialize()!;
        final pointsAgain = (serializedAgain['paths']! as Map)['points'];
        expect(
          _doubles((pointsAgain as List)[0]),
          _closeToList([100, 500, 200, 520, 300, 480, 320, 400]),
        );
      });
    }

    test('the copy is JSON friendly and can be pasted', () async {
      final layer = await inkLayer();
      final editor = await deserialize(layer, _inkData());
      fixture.uiManager.setSelected(editor);
      final data = fixture.uiManager.serializeSelectedEditorsForCopy()!;
      // NaN (the missing control points) is serialized as null.
      expect(data, contains('null'));
      final decoded = jsonDecode(data) as List;
      expect((decoded.single as Map)['isCopy'], isTrue);

      final before = layer.editors.length;
      await fixture.uiManager.pasteSerializedEditors(data);
      expect(layer.editors.length, before + 1);
      final pasted = layer.editors.last as InkEditor;
      expect(pasted, isNot(same(editor)));
      final serialized = pasted.serialize()!;
      expect(serialized['color'], [255, 0, 0]);
      expect(serialized['thickness'], 3);
      // The pasted editor is moved, but the drawing is the same.
      final points =
          _doubles(((serialized['paths']! as Map)['points'] as List)[1]);
      expect(points, hasLength(4));
      expect(points[2] - points[0], closeTo(20, 0.1));
      expect(points[3] - points[1], closeTo(20, 0.1));
    });

    test('is put in the annotation storage', () async {
      final layer = await inkLayer();
      final editor = await deserialize(layer, _inkData());
      final storage = fixture.pdfDocument.annotationStorage;
      expect(storage.getRawValue(editor.id), same(editor));
      final serializable = storage.serializable;
      final map = serializable['map'] as Map;
      final serialized = map[editor.id] as Map;
      expect(serialized['annotationType'], AnnotationEditorType.ink);
      expect(serializable['hash'], isNotEmpty);
      // The hash is stable.
      expect(storage.serializable['hash'], serializable['hash']);
    });
  });

  group('parameters', () {
    test('thickness, color and opacity are undoable', () async {
      final layer = await inkLayer();
      final editor = await deserialize(layer, _inkData());
      final svg = fixture.viewer.querySelector('.canvasWrapper svg.draw')!;
      final widthBefore = editor.width;

      editor.updateParams(AnnotationEditorParamsType.inkThickness, 10);
      expect(editor.serialize()!['thickness'], 10);
      expect(svg.getAttribute('stroke-width'), '10');
      // The bounding box takes the new thickness into account.
      expect(editor.width, greaterThan(widthBefore));

      editor.updateParams(AnnotationEditorParamsType.inkColor, '#0000ff');
      expect(editor.color, '#0000ff');
      expect(svg.getAttribute('stroke'), '#0000ff');
      editor.updateParams(AnnotationEditorParamsType.inkOpacity, 0.75);
      expect(editor.opacity, 0.75);
      expect(svg.getAttribute('stroke-opacity'), '0.75');
      expect(
        [for (final e in editor.propertiesToUpdate) e.value],
        [10, '#0000ff', 0.75],
      );

      fixture.uiManager.undo();
      expect(editor.opacity, 0.5);
      fixture.uiManager.undo();
      expect(editor.color, '#ff0000');
      fixture.uiManager.undo();
      expect(editor.serialize()!['thickness'], 3);
      expect(editor.width, closeTo(widthBefore, 1e-6));

      fixture.uiManager.redo();
      expect(editor.serialize()!['thickness'], 10);
    });

    test('scale changes update the stroke width', () async {
      final layer = await inkLayer();
      final editor = await deserialize(layer, _inkData());
      final svg = fixture.viewer.querySelector('.canvasWrapper svg.draw')!;
      expect(svg.getAttribute('stroke-width'), '3');
      fixture.uiManager.viewParameters.realScale = 2;
      editor.onScaleChanging();
      expect(svg.getAttribute('stroke-width'), '6');
    });
  });

  group('undo/redo of the editor', () {
    test('deleting and undoing restores the drawing', () async {
      final layer = await inkLayer();
      final editor = await deserialize(layer, _inkData());
      fixture.uiManager.setSelected(editor);
      fixture.uiManager.delete();
      expect(layer.editors, isEmpty);
      expect(fixture.viewer.querySelector('.canvasWrapper svg.draw'), isNull);
      expect(editor.drawId, isNull);

      fixture.uiManager.undo();
      expect(layer.editors, contains(editor));
      expect(editor.isAttachedToDOM, isTrue);
      expect(drawing(editor), isNotNull);
      expect(editor.serialize()!['thickness'], 3);
    });

    test('moving the editor translates the path', () async {
      final layer = await inkLayer();
      final editor = await deserialize(layer, _inkData());
      final before = editor.serialize()!;
      editor.translateInPage(10, 0);
      editor.translationDone();
      final after = editor.serialize()!;
      final p0 = _doubles(((before['paths']! as Map)['points'] as List)[0]);
      final p1 = _doubles(((after['paths']! as Map)['points'] as List)[0]);
      expect(p1[0] - p0[0], closeTo(10, 0.1));
      expect(p1[1], closeTo(p0[1], 0.1));
    });
  });

  group('existing annotations', () {
    test('are converted into editors', () async {
      final layer = await inkLayer();
      final annotation = _FakeInkAnnotation({
        'id': '12R',
        'inkLists': [
          [100.0, 500.0, 200.0, 520.0, 300.0, 480.0],
        ],
        'rect': [98.0, 478.0, 302.0, 522.0],
        'rotation': 0,
        'color': [0, 0, 255],
        'opacity': 1,
        'borderStyle': {'rawWidth': 2},
        'contentsObj': {'str': 'A comment'},
        'popupRef': '13R',
      });
      final editor =
          (await layer.deserializeAnnotationElement(annotation))! as InkEditor;
      layer.add(editor);
      expect(editor.annotationElementId, '12R');
      expect(editor.color, '#0000ff');
      expect(editor.hasComment, isTrue);
      // Nothing changed.
      expect(editor.serialize(), isNull);

      editor.updateParams(AnnotationEditorParamsType.inkThickness, 4);
      final serialized = editor.serialize()!;
      expect(serialized['id'], '12R');
      expect(serialized['thickness'], 4);

      editor.renderAnnotationElement(annotation);
      expect(annotation.thickness, 4);
      expect(annotation.points, hasLength(1));
    });
  });
}

/// The JSON round trip of the clipboard (NaN becomes null).
Map<String, Object?> _jsonSafe(Map<String, Object?> data) =>
    Map.from(jsonDecode(jsJsonStringify(data)) as Map);

class _FakeInkAnnotation implements EditableInkAnnotation {
  _FakeInkAnnotation(this.data);

  @override
  final Map<String, Object?> data;

  @override
  final web.HTMLElement container =
      web.document.createElement('div') as web.HTMLElement;

  double? thickness;

  List<List<double>>? points;

  @override
  int? get annotationEditorType => AnnotationEditorType.ink;

  @override
  void hide() {}

  @override
  void show() {}

  @override
  void updateEdited({
    List<double>? rect,
    EditorCommentData? popup,
    bool deleted = false,
  }) {}

  @override
  void updateEditedInk({
    List<double>? rect,
    double? thickness,
    List<List<double>>? points,
    EditorCommentData? popup,
  }) {
    this.thickness = thickness;
    this.points = points;
  }
}
