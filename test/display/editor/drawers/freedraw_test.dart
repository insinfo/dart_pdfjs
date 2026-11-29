// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'package:dart_pdfjs/src/display/editor/drawers/freedraw.dart';
import 'package:test/test.dart';

/// Parses the numbers of an SVG path (commands are dropped).
List<double> _numbers(String path) => RegExp(r'-?[0-9.]+(e-?\d+)?')
    .allMatches(path)
    .map((m) => double.parse(m.group(0)!))
    .toList();

String _commands(String path) => path.replaceAll(RegExp(r'[^A-Z]'), '');

Matcher _closeToList(List<double> expected, [double delta = 1e-6]) =>
    pairwiseCompare<double, double>(
      expected,
      (e, a) => (e - a).abs() <= delta,
      'close to',
    );

void main() {
  group('FreeDrawOutliner', () {
    test('ignores the points too close to the last one', () {
      final outliner = FreeDrawOutliner(0, 0, [0, 0, 100, 100], 1, 5, true);
      expect(outliner.isEmpty(), isTrue);
      expect(outliner.add(1, 0), isFalse);
      expect(outliner.add(9.9, 0), isFalse);
      expect(outliner.isEmpty(), isTrue);
      expect(outliner.toSVGPath(), '');
    });

    test('builds the outline of two points', () {
      final outliner = FreeDrawOutliner(0, 0, [0, 0, 100, 100], 1, 5, true);
      expect(outliner.add(20, 0), isTrue);
      expect(outliner.isEmpty(), isFalse);
      expect(
        outliner.toSVGPath(),
        'M0 0.05 L0.12 0.05 L0.2 0.05 L0.2 -0.05 L0.12 -0.05 L0 -0.05 Z',
      );

      final outline = outliner.getOutlines();
      expect(outline.box, _closeToList([0, -0.05, 0.2, 0.1]));
      // The first point is the top-most one (LTR: the right-most one).
      expect(outline.firstPoint, _closeToList([0.2, -0.05]));
      expect(outline.lastPoint, _closeToList([0.2, 0.05]));

      final path = outline.toSVGPath();
      expect(_commands(path), 'MLLLLLZ');
      expect(
        _numbers(path),
        _closeToList([0, 1, 0.6, 1, 1, 1, 1, 0, 0.6, 0, 0, 0]),
      );
    });

    test('builds bezier curves for a smooth line', () {
      final outliner = FreeDrawOutliner(10, 10, [0, 0, 200, 100], 1, 4, true);
      for (var i = 1; i <= 10; i++) {
        outliner.add(10 + i * 15.0, 10 + i * i * 0.5);
      }
      final svg = outliner.toSVGPath();
      expect(svg, startsWith('M'));
      expect(svg, contains('C'));
      expect(svg, endsWith('Z'));

      final outline = outliner.getOutlines();
      final [x, y, w, h] = outline.box;
      // All the drawn points are in the box (in layer coordinates).
      expect(x, lessThanOrEqualTo(10 / 200));
      expect(x + w, greaterThanOrEqualTo(150 / 200 - 1e-6));
      expect(y, lessThanOrEqualTo(10 / 100));
      expect(y + h, greaterThanOrEqualTo(55 / 100 - 1e-6));

      final path = outline.toSVGPath();
      expect(path, startsWith('M'));
      expect(path, contains('C'));
      expect(path, endsWith('Z'));
      // The outline is normalized in its box.
      for (final v in _numbers(path)) {
        expect(v, inInclusiveRange(-1e-4, 1 + 1e-4));
      }
    });

    test('uses straight lines for sharp turns', () {
      final outliner = FreeDrawOutliner(0, 0, [0, 0, 100, 100], 1, 2, true);
      outliner.add(20, 0);
      outliner.add(40, 0);
      // Go back.
      outliner.add(10, 1);
      final svg = outliner.toSVGPath();
      expect(_commands(svg), contains('L'));
    });
  });

  group('FreeDrawOutline', () {
    FreeDrawOutline twoPoints() {
      final outliner = FreeDrawOutliner(0, 0, [0, 0, 100, 100], 1, 5, true);
      outliner.add(20, 0);
      return outliner.getOutlines();
    }

    test('serializes in all the rotations', () {
      final rect = [10.0, 20.0, 110.0, 70.0];
      // Rotation 0: (blX + x * w, trY - y * h).
      var serialized = twoPoints().serialize(rect, 0);
      expect(serialized.outline.length, 36);
      expect(serialized.points, hasLength(1));
      expect(serialized.outline.sublist(4, 6), _closeToList([10, 20]));
      expect(serialized.outline.sublist(10, 12), _closeToList([70, 20]));
      expect(serialized.outline[0].isNaN, isTrue);
      // The points: (0, 0.5), (1, 0.5) in the box.
      expect(serialized.points[0].sublist(0, 2), _closeToList([10, 45]));
      expect(serialized.points[0].sublist(2, 4), _closeToList([110, 45]));

      // Rotation 90: swapped, (blX + y * w, blY + x * h).
      serialized = twoPoints().serialize(rect, 90);
      expect(serialized.outline.sublist(4, 6), _closeToList([110, 20]));
      expect(serialized.points[0].sublist(2, 4), _closeToList([60, 70]));

      // Rotation 180: (trX - x * w, blY + y * h).
      serialized = twoPoints().serialize(rect, 180);
      expect(serialized.outline.sublist(4, 6), _closeToList([110, 70]));
      expect(serialized.points[0].sublist(2, 4), _closeToList([10, 45]));

      // Rotation 270: swapped, (trX - y * w, trY - x * h).
      serialized = twoPoints().serialize(rect, 270);
      expect(serialized.outline.sublist(4, 6), _closeToList([10, 70]));
      expect(serialized.points[0].sublist(2, 4), _closeToList([60, 20]));
    });

    test('builds a new outline with another thickness', () {
      final outliner = FreeDrawOutliner(10, 10, [0, 0, 100, 100], 1, 2, true);
      outliner.add(30, 10);
      outliner.add(50, 12);
      outliner.add(70, 16);
      final outline = outliner.getOutlines();
      final thicker = outline.getNewOutline(6);
      expect(thicker, isA<FreeDrawOutline>());
      expect(thicker.box[3], greaterThan(outline.box[3]));
      expect(thicker.box[2], greaterThanOrEqualTo(outline.box[2] - 1e-6));
      final thickerPath = thicker.toSVGPath();
      expect(thickerPath, startsWith('M'));
      expect(thickerPath, endsWith('Z'));
    });
  });
}
