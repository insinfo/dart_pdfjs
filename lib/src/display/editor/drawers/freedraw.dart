// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/drawers/freedraw.js`.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../../../shared/util.dart';
import 'outline.dart';

/// The members shared by the outlines used by the highlight editor
/// ([FreeDrawOutline] and `HighlightOutline`); upstream relies on duck typing.
abstract class BoxOutline extends Outline {
  /// The first point of the outline (used to position the toolbar, ...).
  List<double> firstPoint = [double.nan, double.nan];

  /// The last point of the outline.
  List<double> lastPoint = [double.nan, double.nan];

  /// The bounding box `[x, y, width, height]` of the outline.
  @override
  Float32List get box;

  /// Serialize the outline into the PDF page coordinate system, [rect] being
  /// the `[blX, blY, trX, trY]` rectangle of the annotation.
  ///
  /// The concrete outlines narrow the result type.
  Object serialize(List<double> rect, int rotation);
}

/// The serialized form of a [FreeDrawOutline] (upstream
/// `{ outline, points }`).
class FreeDrawSerialized {
  /// The outline (bezier curves and lines) in page coordinates.
  final List<double> outline;

  /// The points drawn by the user, in page coordinates (a single list).
  final List<List<double>> points;

  const FreeDrawSerialized({required this.outline, required this.points});
}

/// Build the outline of a free drawing (a thick line).
class FreeDrawOutliner {
  final List<double> _box;

  final List<double> _bottom = [];

  final double _innerMargin;

  final bool _isLTR;

  final List<double> _top = [];

  // The first 6 elements are the last 3 points of the top part of the outline.
  // The next 6 elements are the last 3 points of the line.
  // The next 6 elements are the last 3 points of the bottom part of the
  // outline.
  // We track the last 3 points in order to be able to:
  //  - compute the normal of the line,
  //  - compute the control points of the quadratic Bézier curve.
  final Float32List _last = Float32List(18);

  double _lastX = double.nan;

  double _lastY = double.nan;

  final double _min;

  final double _minDist;

  final double _scaleFactor;

  final double _thickness;

  final List<double> _points = [];

  static const double _minDistConst = 8;

  static const double _minDiff = 2;

  static const double _minConst = _minDistConst + _minDiff;

  /// [x] and [y] are the coordinates of the first point, [box] is
  /// `[layerX, layerY, layerWidth, layerHeight]`.
  FreeDrawOutliner(
    double x,
    double y,
    List<double> box,
    double scaleFactor,
    double thickness,
    bool isLTR, [
    double innerMargin = 0,
  ])  : _box = box,
        _thickness = thickness * scaleFactor,
        _isLTR = isLTR,
        _innerMargin = innerMargin,
        _minDist = _minDistConst * scaleFactor,
        _min = _minConst * scaleFactor,
        _scaleFactor = scaleFactor {
    _last.setAll(6, [double.nan, double.nan, double.nan, double.nan, x, y]);
    _points.addAll([x, y]);
  }

  bool isEmpty() {
    // When we add a second point then this.#last.slice(6) will be something
    // like [NaN, NaN, firstX, firstY, secondX, secondY,...] so having a NaN
    // at index 8 means that we've only one point.
    return _last[8].isNaN;
  }

  List<double> _getLastCoords() {
    final lastTop0 = _last[4], lastTop1 = _last[5];
    final lastBottom0 = _last[16], lastBottom1 = _last[17];
    final x = _box[0], y = _box[1], width = _box[2], height = _box[3];

    return [
      (_lastX + (lastTop0 - lastBottom0) / 2 - x) / width,
      (_lastY + (lastTop1 - lastBottom1) / 2 - y) / height,
      (_lastX + (lastBottom0 - lastTop0) / 2 - x) / width,
      (_lastY + (lastBottom1 - lastTop1) / 2 - y) / height,
    ];
  }

  /// Add a point; returns `true` if the outline changed.
  bool add(double x, double y) {
    _lastX = x;
    _lastY = y;
    final layerX = _box[0],
        layerY = _box[1],
        layerWidth = _box[2],
        layerHeight = _box[3];
    var x1 = _last[8], y1 = _last[9], x2 = _last[10], y2 = _last[11];
    final diffX = x - x2;
    final diffY = y - y2;
    final d = math.sqrt(diffX * diffX + diffY * diffY);
    if (d < _min) {
      // The idea is to avoid garbage points around the last point.
      // When the points are too close, it just leads to bad normal vectors and
      // control points.
      return false;
    }
    final diffD = d - _minDist;
    final k = diffD / d;
    final shiftX = k * diffX;
    final shiftY = k * diffY;

    // We update the last 3 points of the line.
    var x0 = x1;
    var y0 = y1;
    x1 = x2;
    y1 = y2;
    x2 += shiftX;
    y2 += shiftY;

    // We keep track of the points in order to be able to compute the focus
    // outline.
    _points.addAll([x, y]);

    // Create the normal unit vector.
    // |(shiftX, shiftY)| = |K| * |(diffX, diffY)| = |K| * d = diffD.
    final nX = -shiftY / diffD;
    final nY = shiftX / diffD;
    final thX = nX * _thickness;
    final thY = nY * _thickness;
    _last.setRange(0, 6, _last, 2);
    _last.setAll(4, [x2 + thX, y2 + thY]);
    _last.setRange(12, 16, _last, 14);
    _last.setAll(16, [x2 - thX, y2 - thY]);

    if (_last[6].isNaN) {
      if (_top.isEmpty) {
        _last.setAll(2, [x1 + thX, y1 + thY]);
        _top.addAll([
          double.nan,
          double.nan,
          double.nan,
          double.nan,
          (x1 + thX - layerX) / layerWidth,
          (y1 + thY - layerY) / layerHeight,
        ]);
        _last.setAll(14, [x1 - thX, y1 - thY]);
        _bottom.addAll([
          double.nan,
          double.nan,
          double.nan,
          double.nan,
          (x1 - thX - layerX) / layerWidth,
          (y1 - thY - layerY) / layerHeight,
        ]);
      }
      _last.setAll(6, [x0, y0, x1, y1, x2, y2]);
      return !isEmpty();
    }

    _last.setAll(6, [x0, y0, x1, y1, x2, y2]);

    final angle =
        (math.atan2(y0 - y1, x0 - x1) - math.atan2(shiftY, shiftX)).abs();
    if (angle < math.pi / 2) {
      // In order to avoid some possible artifacts, we're going to use the a
      // straight line instead of a quadratic Bézier curve.
      x1 = _last[2];
      y1 = _last[3];
      x2 = _last[4];
      y2 = _last[5];
      _top.addAll([
        double.nan,
        double.nan,
        double.nan,
        double.nan,
        ((x1 + x2) / 2 - layerX) / layerWidth,
        ((y1 + y2) / 2 - layerY) / layerHeight,
      ]);
      x1 = _last[14];
      y1 = _last[15];
      x0 = _last[16];
      y0 = _last[17];
      _bottom.addAll([
        double.nan,
        double.nan,
        double.nan,
        double.nan,
        ((x0 + x1) / 2 - layerX) / layerWidth,
        ((y0 + y1) / 2 - layerY) / layerHeight,
      ]);
      return true;
    }

    // Control points and the final point for the quadratic Bézier curve.
    x0 = _last[0];
    y0 = _last[1];
    x1 = _last[2];
    y1 = _last[3];
    x2 = _last[4];
    y2 = _last[5];
    _top.addAll([
      ((x0 + 5 * x1) / 6 - layerX) / layerWidth,
      ((y0 + 5 * y1) / 6 - layerY) / layerHeight,
      ((5 * x1 + x2) / 6 - layerX) / layerWidth,
      ((5 * y1 + y2) / 6 - layerY) / layerHeight,
      ((x1 + x2) / 2 - layerX) / layerWidth,
      ((y1 + y2) / 2 - layerY) / layerHeight,
    ]);
    x2 = _last[12];
    y2 = _last[13];
    x1 = _last[14];
    y1 = _last[15];
    x0 = _last[16];
    y0 = _last[17];
    _bottom.addAll([
      ((x0 + 5 * x1) / 6 - layerX) / layerWidth,
      ((y0 + 5 * y1) / 6 - layerY) / layerHeight,
      ((5 * x1 + x2) / 6 - layerX) / layerWidth,
      ((5 * y1 + y2) / 6 - layerY) / layerHeight,
      ((x1 + x2) / 2 - layerX) / layerWidth,
      ((y1 + y2) / 2 - layerY) / layerHeight,
    ]);
    return true;
  }

  String toSVGPath() {
    if (isEmpty()) {
      // We've only one point.
      return '';
    }
    final top = _top;
    final bottom = _bottom;

    if (_last[6].isNaN && !isEmpty()) {
      // We've only two points.
      return _toSVGPathTwoPoints();
    }

    final buffer = <String>[];
    buffer.add('M${jsNum(top[4])} ${jsNum(top[5])}');
    for (var i = 6; i < top.length; i += 6) {
      if (top[i].isNaN) {
        buffer.add('L${jsNum(top[i + 4])} ${jsNum(top[i + 5])}');
      } else {
        buffer.add(
          'C${jsNum(top[i])} ${jsNum(top[i + 1])} ${jsNum(top[i + 2])} '
          '${jsNum(top[i + 3])} ${jsNum(top[i + 4])} ${jsNum(top[i + 5])}',
        );
      }
    }

    _toSVGPathEnd(buffer);

    for (var i = bottom.length - 6; i >= 6; i -= 6) {
      if (bottom[i].isNaN) {
        buffer.add('L${jsNum(bottom[i + 4])} ${jsNum(bottom[i + 5])}');
      } else {
        buffer.add(
          'C${jsNum(bottom[i])} ${jsNum(bottom[i + 1])} '
          '${jsNum(bottom[i + 2])} ${jsNum(bottom[i + 3])} '
          '${jsNum(bottom[i + 4])} ${jsNum(bottom[i + 5])}',
        );
      }
    }

    _toSVGPathStart(buffer);

    return buffer.join(' ');
  }

  String _toSVGPathTwoPoints() {
    final x = _box[0], y = _box[1], width = _box[2], height = _box[3];
    final [lastTopX, lastTopY, lastBottomX, lastBottomY] = _getLastCoords();
    final last = _last;

    return 'M${jsNum((last[2] - x) / width)} ${jsNum((last[3] - y) / height)} '
        'L${jsNum((last[4] - x) / width)} ${jsNum((last[5] - y) / height)} '
        'L${jsNum(lastTopX)} ${jsNum(lastTopY)} '
        'L${jsNum(lastBottomX)} ${jsNum(lastBottomY)} '
        'L${jsNum((last[16] - x) / width)} ${jsNum((last[17] - y) / height)} '
        'L${jsNum((last[14] - x) / width)} ${jsNum((last[15] - y) / height)} Z';
  }

  void _toSVGPathStart(List<String> buffer) {
    final bottom = _bottom;
    buffer.add('L${jsNum(bottom[4])} ${jsNum(bottom[5])} Z');
  }

  void _toSVGPathEnd(List<String> buffer) {
    final x = _box[0], y = _box[1], width = _box[2], height = _box[3];
    final lastTop0 = _last[4], lastTop1 = _last[5];
    final lastBottom0 = _last[16], lastBottom1 = _last[17];
    final [lastTopX, lastTopY, lastBottomX, lastBottomY] = _getLastCoords();

    buffer.add(
      'L${jsNum((lastTop0 - x) / width)} ${jsNum((lastTop1 - y) / height)} '
      'L${jsNum(lastTopX)} ${jsNum(lastTopY)} '
      'L${jsNum(lastBottomX)} ${jsNum(lastBottomY)} '
      'L${jsNum((lastBottom0 - x) / width)} '
      '${jsNum((lastBottom1 - y) / height)}',
    );
  }

  /// Create the outline built by this outliner (overridden by the free
  /// highlight outliner).
  FreeDrawOutline newFreeDrawOutline(
    Float32List outline,
    Float32List points,
    List<double> box,
    double scaleFactor,
    double innerMargin,
    bool isLTR,
  ) =>
      FreeDrawOutline(outline, points, box, scaleFactor, innerMargin, isLTR);

  FreeDrawOutline getOutlines() {
    final top = _top;
    final bottom = _bottom;
    final last = _last;
    final layerX = _box[0],
        layerY = _box[1],
        layerWidth = _box[2],
        layerHeight = _box[3];

    final points = Float32List(_points.length + 2);
    for (var i = 0, ii = points.length - 2; i < ii; i += 2) {
      points[i] = (_points[i] - layerX) / layerWidth;
      points[i + 1] = (_points[i + 1] - layerY) / layerHeight;
    }
    points[points.length - 2] = (_lastX - layerX) / layerWidth;
    points[points.length - 1] = (_lastY - layerY) / layerHeight;

    if (last[6].isNaN && !isEmpty()) {
      // We've only two points.
      return _getOutlineTwoPoints(points);
    }

    final outline = Float32List(_top.length + 24 + _bottom.length);
    var n = top.length;
    for (var i = 0; i < n; i += 2) {
      if (top[i].isNaN) {
        outline[i] = outline[i + 1] = double.nan;
        continue;
      }
      outline[i] = top[i];
      outline[i + 1] = top[i + 1];
    }

    n = _getOutlineEnd(outline, n);

    for (var i = bottom.length - 6; i >= 6; i -= 6) {
      for (var j = 0; j < 6; j += 2) {
        if (bottom[i + j].isNaN) {
          outline[n] = outline[n + 1] = double.nan;
          n += 2;
          continue;
        }
        outline[n] = bottom[i + j];
        outline[n + 1] = bottom[i + j + 1];
        n += 2;
      }
    }

    _getOutlineStart(outline, n);

    return newFreeDrawOutline(
      outline,
      points,
      _box,
      _scaleFactor,
      _innerMargin,
      _isLTR,
    );
  }

  FreeDrawOutline _getOutlineTwoPoints(Float32List points) {
    final last = _last;
    final layerX = _box[0],
        layerY = _box[1],
        layerWidth = _box[2],
        layerHeight = _box[3];
    final [lastTopX, lastTopY, lastBottomX, lastBottomY] = _getLastCoords();
    const nan = double.nan;
    final outline = Float32List(36);
    outline.setAll(0, [
      nan,
      nan,
      nan,
      nan,
      (last[2] - layerX) / layerWidth,
      (last[3] - layerY) / layerHeight,
      nan,
      nan,
      nan,
      nan,
      (last[4] - layerX) / layerWidth,
      (last[5] - layerY) / layerHeight,
      nan,
      nan,
      nan,
      nan,
      lastTopX,
      lastTopY,
      nan,
      nan,
      nan,
      nan,
      lastBottomX,
      lastBottomY,
      nan,
      nan,
      nan,
      nan,
      (last[16] - layerX) / layerWidth,
      (last[17] - layerY) / layerHeight,
      nan,
      nan,
      nan,
      nan,
      (last[14] - layerX) / layerWidth,
      (last[15] - layerY) / layerHeight,
    ]);
    return newFreeDrawOutline(
      outline,
      points,
      _box,
      _scaleFactor,
      _innerMargin,
      _isLTR,
    );
  }

  int _getOutlineStart(Float32List outline, int pos) {
    final bottom = _bottom;
    const nan = double.nan;
    outline.setAll(pos, [nan, nan, nan, nan, bottom[4], bottom[5]]);
    return pos + 6;
  }

  int _getOutlineEnd(Float32List outline, int pos) {
    final lastTop0 = _last[4], lastTop1 = _last[5];
    final lastBottom0 = _last[16], lastBottom1 = _last[17];
    final layerX = _box[0],
        layerY = _box[1],
        layerWidth = _box[2],
        layerHeight = _box[3];
    final [lastTopX, lastTopY, lastBottomX, lastBottomY] = _getLastCoords();
    const nan = double.nan;
    outline.setAll(pos, [
      nan,
      nan,
      nan,
      nan,
      (lastTop0 - layerX) / layerWidth,
      (lastTop1 - layerY) / layerHeight,
      nan,
      nan,
      nan,
      nan,
      lastTopX,
      lastTopY,
      nan,
      nan,
      nan,
      nan,
      lastBottomX,
      lastBottomY,
      nan,
      nan,
      nan,
      nan,
      (lastBottom0 - layerX) / layerWidth,
      (lastBottom1 - layerY) / layerHeight,
    ]);
    return pos + 24;
  }
}

/// The outline of a free drawing, in box coordinates.
class FreeDrawOutline extends BoxOutline {
  final List<double> _box;

  final Float32List _bbox = Float32List(4);

  final double _innerMargin;

  final bool _isLTR;

  final Float32List _points;

  final double _scaleFactor;

  final Float32List _outline;

  FreeDrawOutline(
    Float32List outline,
    Float32List points,
    List<double> box,
    double scaleFactor,
    double innerMargin,
    bool isLTR,
  )   : _outline = outline,
        _points = points,
        _box = box,
        _scaleFactor = scaleFactor,
        _innerMargin = innerMargin,
        _isLTR = isLTR {
    _computeMinMax(isLTR);

    final x = _bbox[0], y = _bbox[1], width = _bbox[2], height = _bbox[3];
    for (var i = 0, ii = outline.length; i < ii; i += 2) {
      outline[i] = (outline[i] - x) / width;
      outline[i + 1] = (outline[i + 1] - y) / height;
    }
    for (var i = 0, ii = points.length; i < ii; i += 2) {
      points[i] = (points[i] - x) / width;
      points[i + 1] = (points[i + 1] - y) / height;
    }
  }

  @override
  String toSVGPath() {
    final outline = _outline;
    final buffer = ['M${jsNum(outline[4])} ${jsNum(outline[5])}'];
    for (var i = 6, ii = outline.length; i < ii; i += 6) {
      if (outline[i].isNaN) {
        buffer.add('L${jsNum(outline[i + 4])} ${jsNum(outline[i + 5])}');
        continue;
      }
      buffer.add(
        'C${jsNum(outline[i])} ${jsNum(outline[i + 1])} '
        '${jsNum(outline[i + 2])} ${jsNum(outline[i + 3])} '
        '${jsNum(outline[i + 4])} ${jsNum(outline[i + 5])}',
      );
    }
    buffer.add('Z');
    return buffer.join(' ');
  }

  @override
  FreeDrawSerialized serialize(List<double> rect, int rotation) {
    final blX = rect[0], blY = rect[1], trX = rect[2], trY = rect[3];
    final width = trX - blX;
    final height = trY - blY;
    List<double> outline;
    List<double> points;
    switch (rotation) {
      case 0:
        outline = Outline.rescale(_outline, blX, trY, width, -height);
        points = Outline.rescale(_points, blX, trY, width, -height);
      case 90:
        outline = Outline.rescaleAndSwap(_outline, blX, blY, width, height);
        points = Outline.rescaleAndSwap(_points, blX, blY, width, height);
      case 180:
        outline = Outline.rescale(_outline, trX, blY, -width, height);
        points = Outline.rescale(_points, trX, blY, -width, height);
      case 270:
        outline = Outline.rescaleAndSwap(_outline, trX, trY, -width, -height);
        points = Outline.rescaleAndSwap(_points, trX, trY, -width, -height);
      default:
        throw ArgumentError.value(rotation, 'rotation', 'Invalid rotation');
    }
    return FreeDrawSerialized(
      outline: List<double>.of(outline),
      points: [List<double>.of(points)],
    );
  }

  void _computeMinMax(bool isLTR) {
    final outline = _outline;
    double lastX = outline[4];
    double lastY = outline[5];
    final minMax = <double>[lastX, lastY, lastX, lastY];
    var firstPointX = lastX;
    var firstPointY = lastY;
    var lastPointX = lastX;
    var lastPointY = lastY;
    final double Function(double, double) ltrCallback =
        isLTR ? math.max<double> : math.min<double>;
    final bezierBbox = Float32List(4);

    for (var i = 6, ii = outline.length; i < ii; i += 6) {
      final x = outline[i + 4], y = outline[i + 5];

      if (outline[i].isNaN) {
        Util.pointBoundingBox(x, y, minMax);

        if (firstPointY > y) {
          firstPointX = x;
          firstPointY = y;
        } else if (firstPointY == y) {
          firstPointX = ltrCallback(firstPointX, x);
        }
        if (lastPointY < y) {
          lastPointX = x;
          lastPointY = y;
        } else if (lastPointY == y) {
          lastPointX = ltrCallback(lastPointX, x);
        }
      } else {
        bezierBbox.setAll(0, bboxInit);
        Util.bezierBoundingBox(
          lastX,
          lastY,
          outline[i],
          outline[i + 1],
          outline[i + 2],
          outline[i + 3],
          outline[i + 4],
          outline[i + 5],
          bezierBbox,
        );
        Util.rectBoundingBox(
          bezierBbox[0],
          bezierBbox[1],
          bezierBbox[2],
          bezierBbox[3],
          minMax,
        );

        if (firstPointY > bezierBbox[1]) {
          firstPointX = bezierBbox[0];
          firstPointY = bezierBbox[1];
        } else if (firstPointY == bezierBbox[1]) {
          firstPointX = ltrCallback(firstPointX, bezierBbox[0]);
        }
        if (lastPointY < bezierBbox[3]) {
          lastPointX = bezierBbox[2];
          lastPointY = bezierBbox[3];
        } else if (lastPointY == bezierBbox[3]) {
          lastPointX = ltrCallback(lastPointX, bezierBbox[2]);
        }
      }
      lastX = x;
      lastY = y;
    }

    final bbox = _bbox;
    bbox[0] = minMax[0] - _innerMargin;
    bbox[1] = minMax[1] - _innerMargin;
    bbox[2] = minMax[2] - minMax[0] + 2 * _innerMargin;
    bbox[3] = minMax[3] - minMax[1] + 2 * _innerMargin;
    firstPoint = [firstPointX, firstPointY];
    lastPoint = [lastPointX, lastPointY];
  }

  @override
  Float32List get box => _bbox;

  /// Create a new outliner (overridden by the free highlight outline).
  FreeDrawOutliner newOutliner(
    double x,
    double y,
    List<double> box,
    double scaleFactor,
    double thickness,
    bool isLTR, [
    double innerMargin = 0,
  ]) =>
      FreeDrawOutliner(x, y, box, scaleFactor, thickness, isLTR, innerMargin);

  /// Build a new outline with the given [thickness] from the points of this
  /// one.
  FreeDrawOutline getNewOutline(double thickness, [double? innerMargin]) {
    // Build the outline of the highlight to use as the focus outline.
    final x = _bbox[0], y = _bbox[1], width = _bbox[2], height = _bbox[3];
    final layerX = _box[0],
        layerY = _box[1],
        layerWidth = _box[2],
        layerHeight = _box[3];
    final sx = width * layerWidth;
    final sy = height * layerHeight;
    final tx = x * layerWidth + layerX;
    final ty = y * layerHeight + layerY;
    final outliner = newOutliner(
      _points[0] * sx + tx,
      _points[1] * sy + ty,
      _box,
      _scaleFactor,
      thickness,
      _isLTR,
      innerMargin ?? _innerMargin,
    );
    for (var i = 2; i < _points.length; i += 2) {
      outliner.add(_points[i] * sx + tx, _points[i + 1] * sy + ty);
    }
    return outliner.getOutlines();
  }
}
