// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/drawers/highlight.js`.
library;

import 'dart:typed_data';

import '../../../shared/util.dart';
import 'freedraw.dart';
import 'outline.dart';

/// An axis-aligned rectangle given to [HighlightOutliner] (upstream
/// `{ x, y, width, height }`), in page coordinates.
typedef HighlightBox = ({double x, double y, double width, double height});

/// A vertical edge used by the sweep line algorithm (upstream uses arrays
/// `[x, y1, y2, left]`, to which the connected edges are pushed).
class _Edge {
  double x;
  double y1;
  double y2;
  final bool left;

  /// The (at most two) edges connected to this one through a horizontal
  /// edge.
  final List<_Edge> links = [];

  _Edge(this.x, this.y1, this.y2, [this.left = false]);
}

/// Stable sort (JavaScript's `Array.prototype.sort` is stable, Dart's
/// `List.sort` isn't guaranteed to be).
void _stableSort<T>(List<T> list, int Function(T a, T b) compare) {
  final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
  indexed.sort((a, b) {
    final c = compare(a.$2, b.$2);
    return c != 0 ? c : a.$1 - b.$1;
  });
  for (var i = 0; i < list.length; i++) {
    list[i] = indexed[i].$2;
  }
}

int _sign(double v) => v < 0 ? -1 : (v > 0 ? 1 : 0);

/// Build the outlines of a union of rectangles (the text selection boxes).
class HighlightOutliner {
  late final Float32List _box;

  late final List<double> _firstPoint;

  late final List<double> _lastPoint;

  final List<_Edge> _verticalEdges = [];

  final List<(double, double)> _intervals = [];

  /// Construct an outliner.
  ///
  /// - [boxes]: an array of axis-aligned rectangles.
  /// - [borderWidth]: the width of the border of the boxes, it allows to make
  ///   the boxes bigger (or smaller).
  /// - [innerMargin]: the margin between the boxes and the outlines. It's
  ///   important to not have a null innerMargin when we want to draw the
  ///   outline else the stroked outline could be clipped because of its width.
  /// - [isLTR]: true if we're in LTR mode. It's used to determine the last
  ///   point of the boxes.
  HighlightOutliner(
    Iterable<HighlightBox> boxes, [
    double borderWidth = 0,
    double innerMargin = 0,
    bool isLTR = true,
  ]) {
    final minMax = List<double>.of(bboxInit);

    // We round the coordinates to slightly reduce the number of edges in the
    // final outlines.
    const epsilon = 1e-4;

    // The coordinates of the boxes are in the page coordinate system.
    for (final (:x, :y, :width, :height) in boxes) {
      final x1 = ((x - borderWidth) / epsilon).floorToDouble() * epsilon;
      final x2 = ((x + width + borderWidth) / epsilon).ceilToDouble() * epsilon;
      final y1 = ((y - borderWidth) / epsilon).floorToDouble() * epsilon;
      final y2 =
          ((y + height + borderWidth) / epsilon).ceilToDouble() * epsilon;
      final left = _Edge(x1, y1, y2, true);
      final right = _Edge(x2, y1, y2);
      _verticalEdges.addAll([left, right]);

      Util.rectBoundingBox(x1, y1, x2, y2, minMax);
    }

    final bboxWidth = minMax[2] - minMax[0] + 2 * innerMargin;
    final bboxHeight = minMax[3] - minMax[1] + 2 * innerMargin;
    final shiftedMinX = minMax[0] - innerMargin;
    final shiftedMinY = minMax[1] - innerMargin;
    var firstPointX = isLTR ? double.negativeInfinity : double.infinity;
    var firstPointY = double.infinity;
    final lastEdge = _verticalEdges[_verticalEdges.length - (isLTR ? 1 : 2)];
    final lastPoint = [lastEdge.x, lastEdge.y2];

    // Convert the coordinates of the edges into box coordinates.
    for (final edge in _verticalEdges) {
      final x = edge.x, y1 = edge.y1, y2 = edge.y2, left = edge.left;
      if (!left && isLTR) {
        if (y1 < firstPointY) {
          firstPointY = y1;
          firstPointX = x;
        } else if (y1 == firstPointY) {
          firstPointX = firstPointX > x ? firstPointX : x;
        }
      } else if (left && !isLTR) {
        if (y1 < firstPointY) {
          firstPointY = y1;
          firstPointX = x;
        } else if (y1 == firstPointY) {
          firstPointX = firstPointX < x ? firstPointX : x;
        }
      }

      edge.x = (x - shiftedMinX) / bboxWidth;
      edge.y1 = (y1 - shiftedMinY) / bboxHeight;
      edge.y2 = (y2 - shiftedMinY) / bboxHeight;
    }

    _box = Float32List.fromList([
      shiftedMinX,
      shiftedMinY,
      bboxWidth,
      bboxHeight,
    ]);
    _firstPoint = [firstPointX, firstPointY];
    _lastPoint = lastPoint;
  }

  HighlightOutline getOutlines() {
    // We begin to sort lexicographically the vertical edges by their abscissa,
    // and then by their ordinate.
    _stableSort<_Edge>(_verticalEdges, (a, b) {
      var c = _sign(a.x - b.x);
      if (c != 0) return c;
      c = _sign(a.y1 - b.y1);
      if (c != 0) return c;
      return _sign(a.y2 - b.y2);
    });

    // We're now using a sweep line algorithm to find the outlines.
    // We start with the leftmost vertical edge, and we're going to iterate
    // over all the vertical edges from left to right.
    // Each time we encounter a left edge, we're going to insert the interval
    // [y1, y2] in the set of intervals.
    // This set of intervals is used to break the vertical edges into chunks:
    // we only take the part of the vertical edge that isn't in the union of
    // the intervals.
    final outlineVerticalEdges = <_Edge>[];
    for (final edge in _verticalEdges) {
      if (edge.left) {
        // Left edge.
        outlineVerticalEdges.addAll(_breakEdge(edge));
        _insert(edge);
      } else {
        // Right edge.
        _remove(edge);
        outlineVerticalEdges.addAll(_breakEdge(edge));
      }
    }
    return _getOutlines(outlineVerticalEdges);
  }

  HighlightOutline _getOutlines(List<_Edge> outlineVerticalEdges) {
    final edges = <(double, double, _Edge)>[];
    // Insertion ordered, as a JavaScript `Set`.
    final allEdges = <_Edge>{};

    for (final edge in outlineVerticalEdges) {
      edges.addAll([(edge.x, edge.y1, edge), (edge.x, edge.y2, edge)]);
    }

    // We sort lexicographically the vertices of each edge by their ordinate and
    // by their abscissa.
    // Every pair (v_2i, v_{2i + 1}) of vertices defines a horizontal edge.
    // So for every vertical edge, we're going to add the two vertical edges
    // which are connected to it through a horizontal edge.
    _stableSort<(double, double, _Edge)>(edges, (a, b) {
      final c = _sign(a.$2 - b.$2);
      return c != 0 ? c : _sign(a.$1 - b.$1);
    });
    for (var i = 0, ii = edges.length; i < ii; i += 2) {
      final edge1 = edges[i].$3;
      final edge2 = edges[i + 1].$3;
      edge1.links.add(edge2);
      edge2.links.add(edge1);
      allEdges.add(edge1);
      allEdges.add(edge2);
    }
    final outlines = <List<double>>[];
    List<double> outline;

    while (allEdges.isNotEmpty) {
      final edge = allEdges.first;
      var x = edge.x, y1 = edge.y1, y2 = edge.y2;
      var edge1 = edge.links.isNotEmpty ? edge.links[0] : null;
      var edge2 = edge.links.length > 1 ? edge.links[1] : null;
      allEdges.remove(edge);
      var lastPointX = x;
      var lastPointY = y1;

      outline = [x, y2];
      outlines.add(outline);

      while (true) {
        _Edge e;
        if (edge1 != null && allEdges.contains(edge1)) {
          e = edge1;
        } else if (edge2 != null && allEdges.contains(edge2)) {
          e = edge2;
        } else {
          break;
        }

        allEdges.remove(e);
        x = e.x;
        y1 = e.y1;
        y2 = e.y2;
        edge1 = e.links.isNotEmpty ? e.links[0] : null;
        edge2 = e.links.length > 1 ? e.links[1] : null;

        if (lastPointX != x) {
          outline.addAll([
            lastPointX,
            lastPointY,
            x,
            lastPointY == y1 ? y1 : y2,
          ]);
          lastPointX = x;
        }
        lastPointY = lastPointY == y1 ? y2 : y1;
      }
      outline.addAll([lastPointX, lastPointY]);
    }
    return HighlightOutline(outlines, _box, _firstPoint, _lastPoint);
  }

  int _binarySearch(double y) {
    final array = _intervals;
    var start = 0;
    var end = array.length - 1;

    while (start <= end) {
      final middle = (start + end) >> 1;
      final y1 = array[middle].$1;
      if (y1 == y) {
        return middle;
      }
      if (y1 < y) {
        start = middle + 1;
      } else {
        end = middle - 1;
      }
    }
    return end + 1;
  }

  void _insert(_Edge edge) {
    final index = _binarySearch(edge.y1);
    _intervals.insert(index, (edge.y1, edge.y2));
  }

  void _remove(_Edge edge) {
    final y1 = edge.y1, y2 = edge.y2;
    final index = _binarySearch(y1);
    for (var i = index; i < _intervals.length; i++) {
      final (start, end) = _intervals[i];
      if (start != y1) {
        break;
      }
      if (start == y1 && end == y2) {
        _intervals.removeAt(i);
        return;
      }
    }
    for (var i = index - 1; i >= 0; i--) {
      final (start, end) = _intervals[i];
      if (start != y1) {
        break;
      }
      if (start == y1 && end == y2) {
        _intervals.removeAt(i);
        return;
      }
    }
  }

  List<_Edge> _breakEdge(_Edge edge) {
    final x = edge.x, y1 = edge.y1, y2 = edge.y2;
    final results = [_Edge(x, y1, y2)];
    final index = _binarySearch(y2);
    for (var i = 0; i < index; i++) {
      final (start, end) = _intervals[i];
      for (var j = 0, jj = results.length; j < jj; j++) {
        final y3 = results[j].y1, y4 = results[j].y2;
        if (end <= y3 || y4 <= start) {
          // There is no intersection between the interval and the edge, hence
          // we keep it as is.
          continue;
        }
        if (y3 >= start) {
          if (y4 > end) {
            results[j].y1 = end;
          } else {
            if (jj == 1) {
              return [];
            }
            // The edge is included in the interval, hence we remove it.
            results.removeAt(j);
            j--;
            jj--;
          }
          continue;
        }
        results[j].y2 = start;
        if (y4 > end) {
          results.add(_Edge(x, end, y4));
        }
      }
    }
    return results;
  }
}

/// The outlines of a union of rectangles, in box coordinates.
class HighlightOutline extends BoxOutline {
  final Float32List _box;

  final List<List<double>> _outlines;

  HighlightOutline(
    List<List<double>> outlines,
    Float32List box,
    List<double> firstPoint,
    List<double> lastPoint,
  )   : _outlines = outlines,
        _box = box {
    this.firstPoint = firstPoint;
    this.lastPoint = lastPoint;
  }

  /// The polygons of the outline (`[x0, y0, x1, y1, ...]`, box coordinates).
  List<List<double>> get outlines => _outlines;

  @override
  String toSVGPath() {
    final buffer = <String>[];
    for (final polygon in _outlines) {
      var prevX = polygon[0], prevY = polygon[1];
      buffer.add('M${jsNum(prevX)} ${jsNum(prevY)}');
      for (var i = 2; i < polygon.length; i += 2) {
        final x = polygon[i];
        final y = polygon[i + 1];
        if (x == prevX) {
          buffer.add('V${jsNum(y)}');
          prevY = y;
        } else if (y == prevY) {
          buffer.add('H${jsNum(x)}');
          prevX = x;
        }
      }
      buffer.add('Z');
    }
    return buffer.join(' ');
  }

  /// Serialize the outlines into the PDF page coordinate system.
  /// [rect] is the bounding box of the annotation and [rotation] its rotation
  /// (unused).
  @override
  List<List<double>> serialize(List<double> rect, int rotation) {
    final blX = rect[0], blY = rect[1], trX = rect[2], trY = rect[3];
    final outlines = <List<double>>[];
    final width = trX - blX;
    final height = trY - blY;
    for (final outline in _outlines) {
      final points = List<double>.filled(outline.length, 0);
      for (var i = 0; i < outline.length; i += 2) {
        points[i] = blX + outline[i] * width;
        points[i + 1] = trY - outline[i + 1] * height;
      }
      outlines.add(points);
    }
    return outlines;
  }

  @override
  Float32List get box => _box;

  List<String> get classNamesForOutlining => const ['highlightOutline'];
}

/// The outliner used for free highlights.
class FreeHighlightOutliner extends FreeDrawOutliner {
  FreeHighlightOutliner(
    super.x,
    super.y,
    super.box,
    super.scaleFactor,
    super.thickness,
    super.isLTR, [
    super.innerMargin,
  ]);

  @override
  FreeHighlightOutline newFreeDrawOutline(
    Float32List outline,
    Float32List points,
    List<double> box,
    double scaleFactor,
    double innerMargin,
    bool isLTR,
  ) =>
      FreeHighlightOutline(
        outline,
        points,
        box,
        scaleFactor,
        innerMargin,
        isLTR,
      );

  @override
  FreeHighlightOutline getOutlines() =>
      super.getOutlines() as FreeHighlightOutline;
}

/// The outline of a free highlight.
class FreeHighlightOutline extends FreeDrawOutline {
  FreeHighlightOutline(
    super.outline,
    super.points,
    super.box,
    super.scaleFactor,
    super.innerMargin,
    super.isLTR,
  );

  @override
  FreeHighlightOutliner newOutliner(
    double x,
    double y,
    List<double> box,
    double scaleFactor,
    double thickness,
    bool isLTR, [
    double innerMargin = 0,
  ]) =>
      FreeHighlightOutliner(
        x,
        y,
        box,
        scaleFactor,
        thickness,
        isLTR,
        innerMargin,
      );

  @override
  FreeHighlightOutline getNewOutline(
    double thickness, [
    double? innerMargin,
  ]) =>
      super.getNewOutline(thickness, innerMargin) as FreeHighlightOutline;
}
