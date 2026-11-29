// Copyright 2024 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:typed_data';

import 'package:dart_pdfjs/src/display/editor/drawers/contour.dart';
import 'package:dart_pdfjs/src/display/editor/drawers/inkdraw.dart';
import 'package:test/test.dart';

Matcher _closeToList(List<double> expected, [double delta = 1e-4]) =>
    pairwiseCompare<double, double>(
      expected,
      (e, a) => (e - a).abs() <= delta,
      'close to',
    );

/// Draws (10, 20) -> (50, 20) -> (50, 60) in a 100x200 parent.
InkDrawOutliner _draw() {
  final outliner = InkDrawOutliner(10, 20, 100, 200, 0, 1);
  outliner.add(50, 20);
  outliner.add(50, 60);
  return outliner;
}

void main() {
  group('InkDrawOutliner', () {
    test('builds the SVG path while drawing', () {
      final outliner = InkDrawOutliner(10, 20, 100, 200, 0, 1);
      expect(outliner.isEmpty(), isFalse);
      expect(outliner.isCancellable(), isTrue);
      // Too close to the last point.
      expect(outliner.add(10.5, 20), isNull);

      var change = outliner.add(50, 20);
      expect(change?.path?['d'], ' M 1000 1000 L 5000 1000');

      change = outliner.add(50, 60);
      expect(change?.path?['d'], '  M 1000 1000C4333 1000 5000 1333 5000 2000');

      final props = outliner.defaultSVGProperties;
      expect(props.root, {'viewBox': '0 0 10000 10000'});
      expect(props.rootClass, {'draw': true});
      expect(props.bbox, [0, 0, 1, 1]);
    });

    test('supports several lines and undo/redo of the last one', () {
      final outliner = _draw();
      expect(outliner.startNew(80, 100, 100, 200, 0), isNull);
      outliner.add(90, 150);
      final last = outliner.getLastElement();
      expect(last, isNotNull);
      final removed = outliner.removeLastElement().path!['d']!;
      expect(removed, isNot(contains('9000')));
      final restored = outliner.setLastElement(last!).path!['d']!;
      expect(restored, contains('M 8000 5000'));
    });
  });

  group('InkDrawOutline', () {
    test('computes the bounding box with the thickness margin', () {
      final outline = _draw().getOutlines(100, 200, 1, 0);
      // The margin is thickness / 2 in the parent coordinates.
      expect(outline.box, _closeToList([0.095, 0.0975, 0.41, 0.105]));
      expect(outline.thickness, 1);
      expect(outline.toSVGPath(), 'M1000 1000C4333 1000 5000 1333 5000 2000');
    });

    test('serializes in the page coordinates', () {
      final outline = _draw().getOutlines(100, 200, 1, 0);
      final serialized = outline.serialize([0, 0, 100, 200], false);
      // Only the inner margin is removed: the rect includes half of the
      // thickness around the points.
      expect(serialized.rect, _closeToList([9.5, 159.5, 50.5, 180.5], 1e-3));
      expect(serialized.lines, hasLength(1));
      expect(serialized.lines[0], isA<Float32List>());
      expect(
        serialized.points[0],
        _closeToList([10, 180, 50, 180, 50, 140], 1e-3),
      );
      final copy = outline.serialize([0, 0, 100, 200], true);
      expect(copy.lines[0], isNot(isA<Float32List>()));
      expect(copy.lines[0][0].isNaN, isTrue);
    });

    test('updates the bbox when the thickness changes', () {
      final outline = _draw().getOutlines(100, 200, 1, 0);
      final bbox = outline.updateProperty('stroke-width', 3)!;
      // The margins grow by 1 (in the parent coordinates).
      expect(bbox, _closeToList([0.085, 0.0925, 0.43, 0.115]));
      expect(outline.thickness, 3);
      expect(outline.updateProperty('stroke', '#ff0000'), isNull);
    });

    test('updates the rotation transform', () {
      final outline = _draw().getOutlines(100, 200, 1, 0);
      expect(outline.updateRotation(0).path!['transform'], '');
      final transform = outline.updateRotation(90).path!['transform']!;
      expect(transform, startsWith('matrix(0 '));
      expect(outline.updateRotation(180).path!['transform'],
          startsWith('matrix(-1 0 0 -1 '));
    });

    for (final rotation in [0, 90, 180, 270]) {
      test('deserializes and serializes back (rotation $rotation)', () {
        final data = <String, Object?>{
          'paths': {
            'points': [
              [100.0, 500.0, 200.0, 520.0, 300.0, 480.0, 320.0, 400.0],
              [400.0, 300.0],
            ],
          },
          'rotation': rotation,
          'thickness': 2,
        };
        final outline = InkDrawOutline.deserialize(0, 0, 612, 792, 3, data);
        expect(outline.thickness, 2);
        final serialized = outline.serialize([0, 0, 612, 792], false);
        expect(serialized.points, hasLength(2));
        expect(
          serialized.points[0],
          _closeToList([100, 500, 200, 520, 300, 480, 320, 400], 1e-2),
        );
        expect(serialized.points[1], _closeToList([400, 300], 1e-2));
        // The lines contain the bezier curves (NaN for the first point).
        expect(serialized.lines[0], hasLength(18));
        expect(serialized.lines[1], hasLength(6));

        // The copy (with NaN) can be deserialized again.
        final copy = outline.serialize([0, 0, 612, 792], true);
        final again = InkDrawOutline.deserialize(0, 0, 612, 792, 3, {
          'paths': {
            'lines': [
              for (final l in copy.lines)
                [for (final v in l) v.isNaN ? null : v],
            ],
            'points': copy.points,
          },
          'rotation': rotation,
          'thickness': 2,
        });
        expect(again.box, _closeToList(outline.box));
      });
    }
  });

  group('ContourDrawOutline', () {
    test('closes the path', () {
      final outline = ContourDrawOutline.deserialize(0, 0, 612, 792, 0, {
        'paths': {
          'points': [
            [100.0, 500.0, 200.0, 520.0, 300.0, 480.0],
          ],
        },
        'rotation': 0,
        'thickness': 0,
      });
      expect(outline, isA<ContourDrawOutline>());
      expect(outline.toSVGPath(), endsWith('Z'));
    });
  });
}
