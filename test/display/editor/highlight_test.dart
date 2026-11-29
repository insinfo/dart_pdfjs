// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'package:dart_pdfjs/src/display/editor/annotation_editor_layer.dart';
import 'package:dart_pdfjs/src/display/editor/comment.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/display/editor/highlight.dart';
import 'package:dart_pdfjs/src/display/editor/tools.dart';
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
    [for (final v in list! as List) (v as num).toDouble()];

const _boxes = [
  SelectionBox(x: 0.1, y: 0.1, width: 0.3, height: 0.02),
  SelectionBox(x: 0.1, y: 0.12, width: 0.2, height: 0.02),
];

/// The quadPoints of [_boxes] on a 612x792 page.
final _quadPoints = <double>[
  61.2, 712.8, 244.8, 712.8, 61.2, 696.96, 244.8, 696.96, //
  61.2, 696.96, 183.6, 696.96, 61.2, 681.12, 183.6, 681.12,
];

void main() {
  late EditorFixture fixture;

  setUpAll(() {
    AnnotationEditorLayer.resetEditorTypes();
    AnnotationEditorLayer.registerEditorType(HighlightEditorClass.instance);
  });

  setUp(() {
    AnnotationEditorLayer.initialized = false;
    HighlightEditor.defaultColor = null;
    HighlightEditor.defaultThickness = 12;
    fixture = EditorFixture(
      highlightColors: 'yellow=#FFFF98,green=#53FFBC,blue=#80EBFF',
    );
    fixture.uiManager.viewParameters.realScale = 1;
  });

  tearDown(() {
    fixture.dispose();
  });

  Future<AnnotationEditorLayer> highlightLayer({int rotation = 0}) async {
    final layer = fixture.addLayer(rotation: rotation, withDrawLayer: true);
    await fixture.uiManager.updateMode(AnnotationEditorType.highlight);
    return layer;
  }

  web.Element highlightSvg() =>
      fixture.viewer.querySelector('.canvasWrapper svg.highlight')!;

  web.Element outlineSvg() =>
      fixture.viewer.querySelector('.canvasWrapper svg.highlightOutline')!;

  Future<HighlightEditor> deserialize(
    AnnotationEditorLayer layer,
    Map<String, Object?> data,
  ) async {
    final editor = (await layer.deserialize(data))! as HighlightEditor;
    layer.add(editor);
    return editor;
  }

  Map<String, Object?> freeData({int rotation = 0}) => {
        'annotationType': AnnotationEditorType.highlight,
        'color': [83, 255, 188],
        'opacity': 1,
        'thickness': 20,
        'outlines': {
          'points': [
            [100.0, 600.0, 150.0, 610.0, 200.0, 600.0, 250.0, 590.0],
          ],
        },
        'rect': [90.0, 580.0, 260.0, 620.0],
        'rotation': rotation,
        'pageIndex': 0,
      };

  group('text highlight', () {
    test('is created from the selection boxes', () async {
      final layer = await highlightLayer();
      final editor = layer.createAndAddNewEditor(
        offsetX: 0,
        offsetY: 0,
        isCentered: false,
        data: {
          'boxes': _boxes,
          'text': 'Hello',
          'methodOfCreation': 'context_menu',
        },
      )! as HighlightEditor;

      expect(editor.editorType, 'highlight');
      expect(editor.div!.className, contains('highlightEditor'));
      expect(editor.div!.getAttribute('aria-label'), 'Hello');
      expect(editor.div!.getAttribute('role'), 'mark');
      expect(editor.isFreeHighlight, isFalse);
      // The default color is the first highlight color.
      expect(editor.color, '#FFFF98');
      // The outline has a 0.001 border.
      expect(editor.x, closeTo(0.099, 1e-4));
      expect(editor.y, closeTo(0.099, 1e-4));
      expect(editor.width, closeTo(0.302, 1e-4));
      expect(editor.height, closeTo(0.042, 1e-4));

      final svg = highlightSvg();
      expect(svg.getAttribute('fill'), '#FFFF98');
      expect(svg.getAttribute('fill-opacity'), '1');
      expect(svg.querySelector('path')!.getAttribute('d'), startsWith('M'));
      expect(outlineSvg().classList.contains('free'), isFalse);
      expect(
        editor.div!.querySelector('.internal')!.getAttribute('style'),
        contains('clip-path'),
      );

      final serialized = editor.serialize()!;
      expect(serialized['annotationType'], AnnotationEditorType.highlight);
      expect(serialized['color'], [255, 255, 152]);
      expect(serialized['opacity'], 1);
      expect(serialized['thickness'], 12);
      expect(_doubles(serialized['quadPoints']), _closeToList(_quadPoints));
      final outlines = serialized['outlines']! as List;
      expect(outlines, hasLength(1));
      // It doesn't make sense to copy/paste a highlight annotation.
      expect(editor.serialize(isForCopying: true), isNull);
    });

    for (final rotation in [0, 90, 180, 270]) {
      test('round-trips in rotation $rotation', () async {
        final layer = await highlightLayer(rotation: rotation);
        final editor = await deserialize(layer, {
          'annotationType': AnnotationEditorType.highlight,
          'color': [255, 0, 0],
          'opacity': 0.5,
          'quadPoints': _quadPoints,
          'rect': [61.2, 681.12, 244.8, 712.8],
          'rotation': rotation,
          'pageIndex': 0,
        });
        expect(editor.color, '#ff0000');
        expect(editor.opacity, 0.5);
        final svg = highlightSvg();
        expect(svg.getAttribute('data-main-rotation'), '$rotation');
        final serialized = editor.serialize()!;
        expect(serialized['rotation'], rotation);
        expect(serialized['color'], [255, 0, 0]);
        expect(serialized['opacity'], 0.5);
        expect(_doubles(serialized['quadPoints']), _closeToList(_quadPoints));
        // A text highlight is always horizontal: the rect is the same (with
        // the 0.001 border of the outline).
        expect(
          _doubles(serialized['rect']),
          _closeToList([60.588, 680.328, 245.412, 713.592], 0.1),
        );
      });
    }

    test('the color change is undoable', () async {
      final layer = await highlightLayer();
      final editor = await deserialize(layer, {
        'annotationType': AnnotationEditorType.highlight,
        'color': [255, 255, 152],
        'opacity': 1,
        'quadPoints': _quadPoints,
        'rect': [61.2, 681.12, 244.8, 712.8],
        'rotation': 0,
      });
      editor.updateParams(AnnotationEditorParamsType.highlightColor, '#53FFBC');
      expect(editor.color, '#53FFBC');
      expect(highlightSvg().getAttribute('fill'), '#53FFBC');
      expect(editor.serialize()!['color'], [83, 255, 188]);
      expect(
        [for (final e in editor.propertiesToUpdate) e.value],
        ['#53FFBC', 12, false],
      );
      fixture.uiManager.undo();
      expect(editor.color, '#ffff98');
      expect(highlightSvg().getAttribute('fill'), '#ffff98');
      fixture.uiManager.redo();
      expect(editor.color, '#53FFBC');
    });

    test('selection and hovering toggle the outline classes', () async {
      final layer = await highlightLayer();
      final editor = await deserialize(layer, {
        'annotationType': AnnotationEditorType.highlight,
        'color': [255, 255, 152],
        'quadPoints': _quadPoints,
        'rect': [61.2, 681.12, 244.8, 712.8],
        'rotation': 0,
      });
      fixture.uiManager.unselectAll();
      editor.pointerover();
      expect(outlineSvg().classList.contains('hovered'), isTrue);
      editor.pointerleave();
      expect(outlineSvg().classList.contains('hovered'), isFalse);
      fixture.uiManager.setSelected(editor);
      expect(outlineSvg().classList.contains('selected'), isTrue);
      fixture.uiManager.unselectAll();
      expect(outlineSvg().classList.contains('selected'), isFalse);
      editor.show(false);
      expect(highlightSvg().classList.contains('hidden'), isTrue);
      editor.show(true);
      expect(highlightSvg().classList.contains('hidden'), isFalse);
    });

    test('deleting and undoing restores the highlight', () async {
      final layer = await highlightLayer();
      final editor = await deserialize(layer, {
        'annotationType': AnnotationEditorType.highlight,
        'color': [255, 255, 152],
        'quadPoints': _quadPoints,
        'rect': [61.2, 681.12, 244.8, 712.8],
        'rotation': 0,
      });
      fixture.uiManager.setSelected(editor);
      fixture.uiManager.delete();
      expect(layer.editors, isEmpty);
      expect(fixture.viewer.querySelector('svg.highlight'), isNull);
      fixture.uiManager.undo();
      expect(layer.editors, contains(editor));
      expect(highlightSvg(), isNotNull);
      expect(editor.serialize(), isNotNull);
    });
  });

  group('free highlight', () {
    for (final rotation in [0, 90, 180, 270]) {
      test('round-trips in rotation $rotation', () async {
        final layer = await highlightLayer(rotation: rotation);
        final editor = await deserialize(layer, freeData(rotation: rotation));
        expect(editor.isFreeHighlight, isTrue);
        // As upstream, the thickness is only read from an ink annotation
        // (`inkLists`): the default one is used.
        expect(editor.thickness, 12);
        expect(editor.div!.classList.contains('free'), isTrue);
        expect(highlightSvg().classList.contains('free'), isTrue);

        final serialized = editor.serialize()!;
        expect(serialized['quadPoints'], isNull);
        expect(serialized['thickness'], 12);
        expect(serialized['rotation'], rotation);
        final outlines = serialized['outlines']! as Map;
        // The outliner adds the last point once more.
        final points = _doubles((outlines['points'] as List).single);
        expect(points, hasLength(10));
        expect(outlines['outline'], isNotEmpty);
        if (rotation != 0) {
          // As upstream, the points of a serialized free highlight are read
          // in the page coordinates but serialized in the rotated ones: only
          // a non-rotated free highlight round-trips exactly.
          final rect = _doubles(serialized['rect']);
          for (var i = 0; i < points.length; i += 2) {
            expect(points[i], inInclusiveRange(rect[0] - 1, rect[2] + 1));
            expect(points[i + 1], inInclusiveRange(rect[1] - 1, rect[3] + 1));
          }
          return;
        }
        expect(
          points.sublist(0, 8),
          _closeToList([100, 600, 150, 610, 200, 600, 250, 590], 1),
        );

        // And again.
        final again = await deserialize(layer, {
          ...freeData(rotation: rotation),
          'outlines': outlines,
        });
        final pointsAgain = _doubles(
          ((again.serialize()!['outlines']! as Map)['points'] as List).single,
        );
        expect(
          pointsAgain.sublist(0, 8),
          _closeToList(points.sublist(0, 8), 1),
        );
      });
    }

    test('the thickness change is undoable', () async {
      final layer = await highlightLayer();
      final editor = await deserialize(layer, freeData());
      final height = editor.height;
      editor.updateParams(AnnotationEditorParamsType.highlightThickness, 40);
      expect(editor.thickness, 40);
      expect(editor.height, greaterThan(height));
      expect(editor.serialize()!['thickness'], 40);
      fixture.uiManager.undo();
      expect(editor.thickness, 12);
      expect(editor.height, closeTo(height, 1e-3));
    });

    test('is drawn on the text layer', () async {
      final layer = await highlightLayer();
      final textLayer = web.document.createElement('div') as web.HTMLDivElement;
      textLayer.style
        ..position = 'absolute'
        ..left = '0'
        ..top = '0'
        ..width = '816px'
        ..height = '1056px';
      layer.div!.append(textLayer);

      web.PointerEvent pointer(String type, int x, int y) => web.PointerEvent(
            type,
            web.PointerEventInit(
              bubbles: true,
              cancelable: true,
              clientX: x,
              clientY: y,
              pointerId: 1,
              pointerType: 'mouse',
            ),
          );

      final rect = textLayer.getBoundingClientRect();
      final x0 = rect.left.round(), y0 = rect.top.round();
      HighlightEditorClass.instance.startHighlighting(
        layer,
        true,
        target: textLayer,
        x: x0 + 100.0,
        y: y0 + 100.0,
      );
      expect(HighlightEditorClass.instance.freeHighlightId, isNot(-1));
      for (var i = 1; i <= 10; i++) {
        textLayer.dispatchEvent(
          pointer('pointermove', x0 + 100 + 20 * i, y0 + 100 + 3 * i),
        );
      }
      web.window.dispatchEvent(pointer('pointerup', x0 + 300, y0 + 130));
      expect(HighlightEditorClass.instance.freeHighlightId, -1);
      final editor = layer.editors.single as HighlightEditor;
      expect(editor.isFreeHighlight, isTrue);
      expect(editor.thickness, 12);
      final serialized = editor.serialize()!;
      final points = _doubles(
        ((serialized['outlines']! as Map)['points'] as List).single,
      );
      expect(points.length, greaterThan(4));
      // The page is 612pt wide in a 816px layer.
      expect(points[0], closeTo(75, 1));
    });
  });

  group('existing annotations', () {
    test('a highlight annotation is converted into an editor', () async {
      final layer = await highlightLayer();
      final annotation = _FakeAnnotation({
        'id': '25R',
        'quadPoints': _quadPoints,
        'rect': [61.2, 681.12, 244.8, 712.8],
        'rotation': 0,
        'color': [255, 255, 152],
        'opacity': 1,
      });
      final editor = (await layer.deserializeAnnotationElement(annotation))!
          as HighlightEditor;
      layer.add(editor);
      expect(editor.annotationElementId, '25R');
      // Nothing changed.
      expect(editor.serialize(), isNull);
      editor.updateParams(AnnotationEditorParamsType.highlightColor, '#53FFBC');
      final serialized = editor.serialize()!;
      expect(serialized['id'], '25R');
      expect(serialized['color'], [83, 255, 188]);

      editor.renderAnnotationElement(annotation);
      expect(annotation.rect, isNotNull);
    });
  });

  group('telemetry and storage', () {
    test('the editor stats count the colors', () async {
      final layer = await highlightLayer();
      for (final color in [
        [255, 255, 152],
        [83, 255, 188],
        [83, 255, 188],
      ]) {
        await deserialize(layer, {
          'annotationType': AnnotationEditorType.highlight,
          'color': color,
          'quadPoints': _quadPoints,
          'rect': [61.2, 681.12, 244.8, 712.8],
          'rotation': 0,
        });
      }
      final storage = fixture.pdfDocument.annotationStorage;
      expect(storage.size, 3);
      final stats = storage.editorStats!;
      expect(stats['highlight'], {'numberOfColors': 2});
      final serializable = storage.serializable;
      expect((serializable['map'] as Map).length, 3);
    });

    test('the default parameters', () async {
      await highlightLayer();
      final highlight = HighlightEditorClass.instance;
      highlight
        ..updateDefaultParams(AnnotationEditorParamsType.highlightColor, '#000')
        ..updateDefaultParams(
          AnnotationEditorParamsType.highlightThickness,
          30,
        );
      expect(
        [for (final e in highlight.defaultPropertiesToUpdate) e.value],
        ['#000', 30],
      );
      expect(highlight.canCreateNewEmptyEditor(), isFalse);
    });
  });
}

class _FakeAnnotation implements EditableAnnotation {
  _FakeAnnotation(this.data);

  @override
  final Map<String, Object?> data;

  @override
  final web.HTMLElement container =
      web.document.createElement('div') as web.HTMLElement;

  List<double>? rect;

  @override
  int? get annotationEditorType => AnnotationEditorType.highlight;

  @override
  void hide() {}

  @override
  void show() {}

  @override
  void updateEdited({
    List<double>? rect,
    EditorCommentData? popup,
    bool deleted = false,
  }) {
    this.rect = rect;
  }
}
