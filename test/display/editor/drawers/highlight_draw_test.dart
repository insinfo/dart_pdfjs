// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'package:dart_pdfjs/src/display/editor/drawers/highlight.dart';
import 'package:test/test.dart';

String _commands(String path) => path.replaceAll(RegExp(r'[^A-Z]'), '');

Matcher _closeToList(List<double> expected, [double delta = 1e-3]) =>
    pairwiseCompare<double, double>(
      expected,
      (e, a) => (e - a).abs() <= delta,
      'close to',
    );

void main() {
  group('HighlightOutliner', () {
    test('outlines a single box', () {
      final outliner = HighlightOutliner([
        (x: 0.1, y: 0.2, width: 0.3, height: 0.1),
      ]);
      final outline = outliner.getOutlines();
      expect(outline.box, _closeToList([0.1, 0.2, 0.3, 0.1]));
      expect(outline.outlines, hasLength(1));
      expect(
        outline.outlines[0],
        _closeToList([0, 1, 0, 0, 1, 0, 1, 1], 1e-9),
      );
      expect(outline.toSVGPath(), 'M0 1 V0 H1 V1 Z');
      // LTR: the first point is the top right corner, the last point the
      // bottom right one (page coordinates).
      expect(outline.firstPoint, _closeToList([0.4, 0.2]));
      expect(outline.lastPoint, _closeToList([0.4, 0.3]));
      expect(outline.classNamesForOutlining, ['highlightOutline']);
    });

    test('uses the left side in RTL mode', () {
      final outline = HighlightOutliner(
        [(x: 0.1, y: 0.2, width: 0.3, height: 0.1)],
        0,
        0,
        false,
      ).getOutlines();
      expect(outline.firstPoint, _closeToList([0.1, 0.2]));
      expect(outline.lastPoint, _closeToList([0.1, 0.3]));
    });

    test('takes the border and the margin into account', () {
      final outline = HighlightOutliner(
        [(x: 0.1, y: 0.2, width: 0.3, height: 0.1)],
        0.01,
        0.02,
      ).getOutlines();
      expect(outline.box, _closeToList([0.07, 0.17, 0.36, 0.16]));
      final [polygon] = outline.outlines;
      // The margin is around the outline.
      expect(polygon[0], closeTo(0.02 / 0.36, 1e-3));
      expect(polygon[1], closeTo(1 - 0.02 / 0.16, 1e-3));
    });

    test('merges overlapping boxes into one polygon', () {
      // An L shape: [0, 2]x[0, 1] U [1, 2]x[1, 2].
      final outline = HighlightOutliner([
        (x: 0, y: 0, width: 2, height: 1),
        (x: 1, y: 1, width: 1, height: 1),
      ]).getOutlines();
      expect(outline.outlines, hasLength(1));
      expect(
        outline.outlines[0],
        _closeToList([0, 0.5, 0, 0, 1, 0, 1, 1, 0.5, 1, 0.5, 0.5]),
      );
      expect(_commands(outline.toSVGPath()), 'MVHVHVZ');
    });

    test('keeps disjoint boxes as separate polygons', () {
      final outline = HighlightOutliner([
        (x: 0, y: 0, width: 1, height: 1),
        (x: 3, y: 0, width: 1, height: 1),
      ]).getOutlines();
      expect(outline.outlines, hasLength(2));
      expect(_commands(outline.toSVGPath()), 'MVHVZMVHVZ');
    });

    test('a box inside another one is ignored', () {
      final outline = HighlightOutliner([
        (x: 0, y: 0, width: 4, height: 4),
        (x: 1, y: 1, width: 1, height: 1),
      ]).getOutlines();
      expect(outline.outlines, hasLength(1));
      expect(outline.outlines[0], hasLength(8));
    });

    test('serializes into the page coordinates', () {
      final outline = HighlightOutliner([
        (x: 0, y: 0, width: 2, height: 1),
        (x: 1, y: 1, width: 1, height: 1),
      ]).getOutlines();
      // Rotation is unused for this outline.
      for (final rotation in [0, 90, 180, 270]) {
        final [points] = outline.serialize([10, 20, 30, 60], rotation);
        expect(
          points,
          _closeToList([10, 40, 10, 60, 30, 60, 30, 20, 20, 20, 20, 40]),
        );
      }
    });
  });

  group('FreeHighlightOutliner', () {
    test('builds free highlight outlines', () {
      final outliner = FreeHighlightOutliner(
        0,
        0,
        [0, 0, 100, 100],
        1,
        5,
        true,
        0.001,
      );
      outliner.add(20, 0);
      outliner.add(40, 2);
      final outline = outliner.getOutlines();
      expect(outline, isA<FreeHighlightOutline>());
      final focus = outline.getNewOutline(6.5, 0.0025);
      expect(focus, isA<FreeHighlightOutline>());
      expect(focus.box[3], greaterThan(outline.box[3]));
      final serialized = outline.serialize([0, 0, 100, 100], 0);
      expect(serialized.points[0], hasLength(8));
    });
  });
}
