// Copyright 2024 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/drawers/inkdraw.js`.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../../../shared/math_clamp.dart';
import '../../../shared/util.dart';
import 'outline.dart';

/// A line drawn by the user (upstream `{ line, points }`).
///
/// [line] contains the bezier curves (6 numbers per curve, the first "curve"
/// being `[NaN, NaN, NaN, NaN, x, y]`) and [points] the points drawn by the
/// user. While drawing, they're growable lists; once the line is finished
/// they're `Float32List`s.
class InkDrawLine {
  List<double> line;

  List<double> points;

  InkDrawLine(this.line, this.points);
}

/// The serialized form of an [InkDrawOutline] (upstream
/// `{ lines, points, rect }`), in the PDF page coordinate system.
class InkDrawSerialized {
  /// The bezier curves (`NaN` for the missing control points).
  final List<List<double>> lines;

  /// The points of each line.
  final List<List<double>> points;

  /// The `[x1, y1, x2, y2]` rectangle without the margins.
  final List<double> rect;

  const InkDrawSerialized({
    required this.lines,
    required this.points,
    required this.rect,
  });
}

/// JavaScript's `String.prototype.slice(0, end)` (a negative [end] counts
/// from the end of the string).
String _sliceTo(String s, int end) {
  if (end < 0) {
    end = math.max(0, s.length + end);
  }
  return s.substring(0, math.min(end, s.length));
}

/// Build the outlines while the user is drawing with the ink tool.
class InkDrawOutliner {
  // The last 3 points of the line.
  Float64List? _last = Float64List(6);

  List<double>? _line;

  List<InkDrawLine>? _lines;

  int _rotation;

  double _thickness;

  late List<double> _points;

  String? _lastSVGPath = '';

  int _lastIndex = 0;

  final InkDrawOutline _outlines = InkDrawOutline();

  double _parentWidth;

  double _parentHeight;

  InkDrawOutliner(
    double x,
    double y,
    double parentWidth,
    double parentHeight,
    int rotation,
    double thickness,
  )   : _parentWidth = parentWidth,
        _parentHeight = parentHeight,
        _rotation = rotation,
        _thickness = thickness {
    final [nx, ny] = _normalizePoint(x, y);

    final line = _line = <double>[
      double.nan,
      double.nan,
      double.nan,
      double.nan,
      nx,
      ny,
    ];
    _points = <double>[nx, ny];
    _lines = [InkDrawLine(line, _points)];
    _last!.setAll(0, line);
  }

  void updateProperty(String name, Object? value) {
    if (name == 'stroke-width' && value is num) {
      _thickness = value.toDouble();
    }
  }

  List<double> _normalizePoint(double x, double y) => Outline.normalizePoint(
        x,
        y,
        _parentWidth,
        _parentHeight,
        _rotation,
      );

  bool isEmpty() {
    final lines = _lines;
    return lines == null || lines.isEmpty;
  }

  bool isCancellable() {
    // The user a second finger after drawing 5 points: it's small enough
    // to not be a real drawing.
    return _points.length <= 10;
  }

  DrawProperties? add(double x, double y) {
    // The point is in canvas coordinates which means that there is no rotation.
    // It's the same as parent coordinates.
    final [nx, ny] = _normalizePoint(x, y);
    final last = _last!;
    final x1 = last[2], y1 = last[3], x2 = last[4], y2 = last[5];
    final diffX = nx - x2;
    final diffY = ny - y2;
    final dx = _parentWidth * diffX, dy = _parentHeight * diffY;
    final d = math.sqrt(dx * dx + dy * dy);
    if (d <= 2) {
      // The idea is to avoid garbage points around the last point.
      // When the points are too close, it just leads to bad normal vectors and
      // control points.
      return null;
    }

    _points.addAll([nx, ny]);
    final line = _line!;

    if (x1.isNaN) {
      // We've only one point.
      last.setAll(2, [x2, y2, nx, ny]);
      line.addAll([double.nan, double.nan, double.nan, double.nan, nx, ny]);
      return DrawProperties(path: {'d': toSVGPath()});
    }

    if (last[0].isNaN) {
      // We've only two points.
      line.removeRange(6, math.min(12, line.length));
    }

    last.setAll(0, [x1, y1, x2, y2, nx, ny]);
    line.addAll(Outline.createBezierPoints(x1, y1, x2, y2, nx, ny));

    return DrawProperties(path: {'d': toSVGPath()});
  }

  DrawProperties? end(double x, double y) {
    final change = add(x, y);
    if (change != null) {
      return change;
    }
    if (_points.length == 2) {
      // We've only one point.
      return DrawProperties(path: {'d': toSVGPath()});
    }
    return null;
  }

  DrawProperties? startNew(
    double x,
    double y,
    double parentWidth,
    double parentHeight,
    int rotation,
  ) {
    _parentWidth = parentWidth;
    _parentHeight = parentHeight;
    _rotation = rotation;

    final [nx, ny] = _normalizePoint(x, y);

    final line = _line = <double>[
      double.nan,
      double.nan,
      double.nan,
      double.nan,
      nx,
      ny,
    ];
    _points = <double>[nx, ny];
    final lines = _lines!;
    if (lines.isNotEmpty) {
      final last = lines.last;
      last.line = Float32List.fromList(last.line);
      last.points = Float32List.fromList(last.points);
    }
    lines.add(InkDrawLine(line, _points));
    _last!.setAll(0, line);
    _lastIndex = 0;
    toSVGPath();

    return null;
  }

  InkDrawLine? getLastElement() {
    final lines = _lines;
    return lines == null || lines.isEmpty ? null : lines.last;
  }

  DrawProperties setLastElement(InkDrawLine element) {
    final lines = _lines;
    if (lines == null) {
      return _outlines.setLastElement(element);
    }
    lines.add(element);
    _line = element.line;
    _points = element.points;
    _lastIndex = 0;
    return DrawProperties(path: {'d': toSVGPath()});
  }

  DrawProperties removeLastElement() {
    final lines = _lines;
    if (lines == null) {
      return _outlines.removeLastElement();
    }
    if (lines.isNotEmpty) {
      lines.removeLast();
    }
    _lastSVGPath = '';
    for (var i = 0, ii = lines.length; i < ii; i++) {
      final InkDrawLine(:line, :points) = lines[i];
      _line = line;
      _points = points;
      _lastIndex = 0;
      toSVGPath();
    }

    return DrawProperties(path: {'d': _lastSVGPath});
  }

  String toSVGPath() {
    final line = _line!;
    final firstX = Outline.svgRound(line[4]);
    final firstY = Outline.svgRound(line[5]);
    var lastSVGPath = _lastSVGPath ?? '';
    if (_points.length == 2) {
      return _lastSVGPath = '$lastSVGPath M $firstX $firstY Z';
    }

    if (_points.length <= 6) {
      // We've 2 or 3 points.
      final i = lastSVGPath.lastIndexOf('M');
      lastSVGPath =
          _lastSVGPath = '${_sliceTo(lastSVGPath, i)} M $firstX $firstY';
      _lastIndex = 6;
    }

    if (_points.length == 4) {
      final secondX = Outline.svgRound(line[10]);
      final secondY = Outline.svgRound(line[11]);
      _lastIndex = 12;
      return _lastSVGPath = '$lastSVGPath L $secondX $secondY';
    }

    final buffer = <String>[];
    if (_lastIndex == 0) {
      buffer.add('M $firstX $firstY');
      _lastIndex = 6;
    }

    for (var i = _lastIndex, ii = line.length; i < ii; i += 6) {
      final c1x = Outline.svgRound(line[i]),
          c1y = Outline.svgRound(line[i + 1]),
          c2x = Outline.svgRound(line[i + 2]),
          c2y = Outline.svgRound(line[i + 3]),
          x = Outline.svgRound(line[i + 4]),
          y = Outline.svgRound(line[i + 5]);
      buffer.add('C$c1x $c1y $c2x $c2y $x $y');
    }
    lastSVGPath += buffer.join(' ');
    _lastIndex = line.length;

    return _lastSVGPath = lastSVGPath;
  }

  InkDrawOutline getOutlines(
    double parentWidth,
    double parentHeight,
    double scale,
    double innerMargin,
  ) {
    final lines = _lines!;
    final last = lines.last;
    last.line = Float32List.fromList(last.line);
    last.points = Float32List.fromList(last.points);

    _outlines.build(
      lines,
      parentWidth,
      parentHeight,
      scale,
      _rotation,
      _thickness,
      innerMargin,
    );

    // We reset everything: the drawing is done.
    _last = null;
    _line = null;
    _lines = null;
    _lastSVGPath = null;

    return _outlines;
  }

  DrawProperties get defaultSVGProperties => DrawProperties(
        root: {'viewBox': '0 0 10000 10000'},
        rootClass: {'draw': true},
        bbox: [0, 0, 1, 1],
      );
}

/// The outlines of an ink drawing (several lines made of bezier curves).
class InkDrawOutline extends Outline {
  Float32List _bbox = Float32List(4);

  int _currentRotation = 0;

  double _innerMargin = 0;

  List<InkDrawLine> _lines = [];

  double _parentWidth = 0;

  double _parentHeight = 0;

  double _parentScale = 1;

  int _rotation = 0;

  double _thickness = 1;

  void build(
    List<InkDrawLine> lines,
    double parentWidth,
    double parentHeight,
    double parentScale,
    int rotation,
    double thickness, [
    double? innerMargin,
  ]) {
    _parentWidth = parentWidth;
    _parentHeight = parentHeight;
    _parentScale = parentScale;
    _rotation = rotation;
    _thickness = thickness;
    _innerMargin = innerMargin ?? 0;
    _lines = lines;

    _computeBbox();
  }

  double get thickness => _thickness;

  /// The lines of this outline.
  List<InkDrawLine> get lines => _lines;

  DrawProperties setLastElement(InkDrawLine element) {
    _lines.add(element);
    return DrawProperties(path: {'d': toSVGPath()});
  }

  DrawProperties removeLastElement() {
    if (_lines.isNotEmpty) {
      _lines.removeLast();
    }
    return DrawProperties(path: {'d': toSVGPath()});
  }

  @override
  String toSVGPath() {
    final buffer = StringBuffer();
    for (final InkDrawLine(:line) in _lines) {
      buffer.write(
        'M${Outline.svgRound(line[4])} ${Outline.svgRound(line[5])}',
      );
      if (line.length == 6) {
        buffer.write('Z');
        continue;
      }
      if (line.length == 12 && line[6].isNaN) {
        buffer.write(
          'L${Outline.svgRound(line[10])} ${Outline.svgRound(line[11])}',
        );
        continue;
      }
      for (var i = 6, ii = line.length; i < ii; i += 6) {
        final c1x = Outline.svgRound(line[i]),
            c1y = Outline.svgRound(line[i + 1]),
            c2x = Outline.svgRound(line[i + 2]),
            c2y = Outline.svgRound(line[i + 3]),
            x = Outline.svgRound(line[i + 4]),
            y = Outline.svgRound(line[i + 5]);
        buffer.write('C$c1x $c1y $c2x $c2y $x $y');
      }
    }
    return buffer.toString();
  }

  /// Serialize the outline in the page coordinate system; [pageBox] is
  /// `[pageX, pageY, pageWidth, pageHeight]`.
  ///
  /// When [isForCopying] is true, the lines are plain (JSON friendly) lists.
  InkDrawSerialized serialize(List<double> pageBox, bool isForCopying) {
    final [pageX, pageY, pageWidth, pageHeight] = pageBox;
    final serializedLines = <List<double>>[];
    final serializedPoints = <List<double>>[];
    final [x, y, width, height] = _getBBoxWithNoMargin();
    double tx, ty, sx, sy, x1, y1, x2, y2;
    List<double> Function(
      List<double> src,
      double tx,
      double ty,
      double sx,
      double sy, [
      List<double>? dest,
    ]) rescaleFn;

    switch (_rotation) {
      case 0:
        rescaleFn = Outline.rescale;
        tx = pageX;
        ty = pageY + pageHeight;
        sx = pageWidth;
        sy = -pageHeight;
        x1 = pageX + x * pageWidth;
        y1 = pageY + (1 - y - height) * pageHeight;
        x2 = pageX + (x + width) * pageWidth;
        y2 = pageY + (1 - y) * pageHeight;
      case 90:
        rescaleFn = Outline.rescaleAndSwap;
        tx = pageX;
        ty = pageY;
        sx = pageWidth;
        sy = pageHeight;
        x1 = pageX + y * pageWidth;
        y1 = pageY + x * pageHeight;
        x2 = pageX + (y + height) * pageWidth;
        y2 = pageY + (x + width) * pageHeight;
      case 180:
        rescaleFn = Outline.rescale;
        tx = pageX + pageWidth;
        ty = pageY;
        sx = -pageWidth;
        sy = pageHeight;
        x1 = pageX + (1 - x - width) * pageWidth;
        y1 = pageY + y * pageHeight;
        x2 = pageX + (1 - x) * pageWidth;
        y2 = pageY + (y + height) * pageHeight;
      case 270:
        rescaleFn = Outline.rescaleAndSwap;
        tx = pageX + pageWidth;
        ty = pageY + pageHeight;
        sx = -pageWidth;
        sy = -pageHeight;
        x1 = pageX + (1 - y - height) * pageWidth;
        y1 = pageY + (1 - x - width) * pageHeight;
        x2 = pageX + (1 - y) * pageWidth;
        y2 = pageY + (1 - x) * pageHeight;
      default:
        throw StateError('Invalid rotation: $_rotation');
    }

    for (final InkDrawLine(:line, :points) in _lines) {
      serializedLines.add(
        rescaleFn(
          line,
          tx,
          ty,
          sx,
          sy,
          isForCopying ? List<double>.filled(line.length, 0) : null,
        ),
      );
      serializedPoints.add(
        rescaleFn(
          points,
          tx,
          ty,
          sx,
          sy,
          isForCopying ? List<double>.filled(points.length, 0) : null,
        ),
      );
    }

    return InkDrawSerialized(
      lines: serializedLines,
      points: serializedPoints,
      rect: [x1, y1, x2, y2],
    );
  }

  /// Convert a serialized list (a `Float32List` or a JSON list where `null`
  /// stands for `NaN`) into a list of doubles.
  static List<double> _toDoubles(Object? value) {
    if (value is List<double>) {
      return value;
    }
    if (value is List) {
      return [
        for (final v in value) v is num ? v.toDouble() : double.nan,
      ];
    }
    return const [];
  }

  static List<List<double>>? _toListOfDoubles(Object? value) {
    if (value is! List) {
      return null;
    }
    return [for (final v in value) _toDoubles(v)];
  }

  /// Build an outline from its serialized [data]
  /// (`{ paths: { lines, points }, rotation, thickness }`).
  static InkDrawOutline deserialize(
    double pageX,
    double pageY,
    double pageWidth,
    double pageHeight,
    double innerMargin,
    Map<String, Object?> data,
  ) =>
      deserializeInto(
        InkDrawOutline(),
        pageX,
        pageY,
        pageWidth,
        pageHeight,
        innerMargin,
        data,
      );

  /// The implementation of [deserialize]: upstream instantiates
  /// `new this.prototype.constructor()`, here the subclasses pass the
  /// [outlines] to build.
  static T deserializeInto<T extends InkDrawOutline>(
    T outlines,
    double pageX,
    double pageY,
    double pageWidth,
    double pageHeight,
    double innerMargin,
    Map<String, Object?> data,
  ) {
    final paths = data['paths'];
    final pathsMap = paths is Map ? paths : const {};
    var lines = _toListOfDoubles(pathsMap['lines']);
    final points = _toListOfDoubles(pathsMap['points']) ?? const [];
    final rotation = (data['rotation'] as num?)?.toInt() ?? 0;
    final thickness = (data['thickness'] as num?)?.toDouble() ?? 1;

    final newLines = <InkDrawLine>[];
    double tx, ty, sx, sy;
    List<double> Function(
      List<double> src,
      double tx,
      double ty,
      double sx,
      double sy, [
      List<double>? dest,
    ]) rescaleFn;
    switch (rotation) {
      case 0:
        rescaleFn = Outline.rescale;
        tx = -pageX / pageWidth;
        ty = pageY / pageHeight + 1;
        sx = 1 / pageWidth;
        sy = -1 / pageHeight;
      case 90:
        rescaleFn = Outline.rescaleAndSwap;
        tx = -pageY / pageHeight;
        ty = -pageX / pageWidth;
        sx = 1 / pageHeight;
        sy = 1 / pageWidth;
      case 180:
        rescaleFn = Outline.rescale;
        tx = pageX / pageWidth + 1;
        ty = -pageY / pageHeight;
        sx = -1 / pageWidth;
        sy = 1 / pageHeight;
      case 270:
        rescaleFn = Outline.rescaleAndSwap;
        tx = pageY / pageHeight + 1;
        ty = pageX / pageWidth + 1;
        sx = -1 / pageHeight;
        sy = -1 / pageWidth;
      default:
        throw StateError('Invalid rotation: $rotation');
    }

    if (lines == null) {
      lines = [];
      for (final point in points) {
        final len = point.length;
        if (len == 2) {
          lines.add(
            Float32List.fromList([
              double.nan,
              double.nan,
              double.nan,
              double.nan,
              point[0],
              point[1],
            ]),
          );
          continue;
        }
        if (len == 4) {
          lines.add(
            Float32List.fromList([
              double.nan,
              double.nan,
              double.nan,
              double.nan,
              point[0],
              point[1],
              double.nan,
              double.nan,
              double.nan,
              double.nan,
              point[2],
              point[3],
            ]),
          );
          continue;
        }
        final line = Float32List(3 * (len - 2));
        lines.add(line);
        var x1 = point[0], y1 = point[1], x2 = point[2], y2 = point[3];
        line.setAll(
            0, [double.nan, double.nan, double.nan, double.nan, x1, y1]);
        for (var i = 4; i < len; i += 2) {
          final x = point[i];
          final y = point[i + 1];
          line.setAll(
            (i - 2) * 3,
            Outline.createBezierPoints(x1, y1, x2, y2, x, y),
          );
          (x1, y1, x2, y2) = (x2, y2, x, y);
        }
      }
    }

    for (var i = 0, ii = lines.length; i < ii; i++) {
      newLines.add(
        InkDrawLine(
          rescaleFn(lines[i], tx, ty, sx, sy),
          rescaleFn(i < points.length ? points[i] : const [], tx, ty, sx, sy),
        ),
      );
    }

    outlines.build(
      newLines,
      pageWidth,
      pageHeight,
      1,
      rotation,
      thickness,
      innerMargin,
    );

    return outlines;
  }

  List<double> _getMarginComponents([double? thickness]) {
    final margin =
        _innerMargin + ((thickness ?? _thickness) / 2) * _parentScale;
    return _rotation % 180 == 0
        ? [margin / _parentWidth, margin / _parentHeight]
        : [margin / _parentHeight, margin / _parentWidth];
  }

  List<double> _getBBoxWithNoMargin() {
    final bbox = _bbox;
    final x = bbox[0], y = bbox[1], width = bbox[2], height = bbox[3];
    final [marginX, marginY] = _getMarginComponents(0);

    return [
      x + marginX,
      y + marginY,
      width - 2 * marginX,
      height - 2 * marginY,
    ];
  }

  void _computeBbox() {
    final bbox = _bbox = Float32List.fromList(f32BboxInit);

    for (final InkDrawLine(:line) in _lines) {
      if (line.length <= 12) {
        // We've only one or two points => no bezier curve.
        for (var i = 4, ii = line.length; i < ii; i += 6) {
          Util.pointBoundingBox(line[i], line[i + 1], bbox);
        }
        continue;
      }
      var lastX = line[4], lastY = line[5];
      for (var i = 6, ii = line.length; i < ii; i += 6) {
        final c1x = line[i],
            c1y = line[i + 1],
            c2x = line[i + 2],
            c2y = line[i + 3],
            x = line[i + 4],
            y = line[i + 5];
        Util.bezierBoundingBox(lastX, lastY, c1x, c1y, c2x, c2y, x, y, bbox);
        lastX = x;
        lastY = y;
      }
    }

    final [marginX, marginY] = _getMarginComponents();
    bbox[0] = mathClamp(bbox[0] - marginX, 0, 1).toDouble();
    bbox[1] = mathClamp(bbox[1] - marginY, 0, 1).toDouble();
    bbox[2] = mathClamp(bbox[2] + marginX, 0, 1).toDouble();
    bbox[3] = mathClamp(bbox[3] + marginY, 0, 1).toDouble();

    bbox[2] -= bbox[0];
    bbox[3] -= bbox[1];
  }

  /// The bounding box `[x, y, width, height]` (live, a `Float32List`).
  @override
  Float32List get box => _bbox;

  /// Returns the new bounding box when the property changes it.
  List<double>? updateProperty(String name, Object? value) {
    if (name == 'stroke-width' && value is num) {
      return _updateThickness(value.toDouble());
    }
    return null;
  }

  List<double> _updateThickness(double thickness) {
    final [oldMarginX, oldMarginY] = _getMarginComponents();
    _thickness = thickness;
    final [newMarginX, newMarginY] = _getMarginComponents();
    final diffMarginX = newMarginX - oldMarginX;
    final diffMarginY = newMarginY - oldMarginY;
    final bbox = _bbox;
    bbox[0] -= diffMarginX;
    bbox[1] -= diffMarginY;
    bbox[2] += 2 * diffMarginX;
    bbox[3] += 2 * diffMarginY;

    return bbox;
  }

  List<double> updateParentDimensions(List<double> dimensions, double scale) {
    final [width, height] = dimensions;
    final [oldMarginX, oldMarginY] = _getMarginComponents();
    _parentWidth = width;
    _parentHeight = height;
    _parentScale = scale;
    final [newMarginX, newMarginY] = _getMarginComponents();
    final diffMarginX = newMarginX - oldMarginX;
    final diffMarginY = newMarginY - oldMarginY;

    final bbox = _bbox;
    bbox[0] -= diffMarginX;
    bbox[1] -= diffMarginY;
    bbox[2] += 2 * diffMarginX;
    bbox[3] += 2 * diffMarginY;

    return bbox;
  }

  DrawProperties updateRotation(int rotation) {
    _currentRotation = rotation;
    return DrawProperties(path: {'transform': rotationTransform});
  }

  String get viewBox => _bbox.map(Outline.svgRound).join(' ');

  DrawProperties get defaultProperties {
    final x = _bbox[0], y = _bbox[1];
    return DrawProperties(
      root: {'viewBox': viewBox},
      path: {
        'transform-origin': '${Outline.svgRound(x)} ${Outline.svgRound(y)}',
      },
    );
  }

  String get rotationTransform {
    final width = _bbox[2], height = _bbox[3];
    double a = 0, b = 0, c = 0, d = 0, e = 0, f = 0;
    switch (_currentRotation) {
      case 90:
        b = height / width;
        c = -width / height;
        e = width;
      case 180:
        a = -1;
        d = -1;
        e = width;
        f = height;
      case 270:
        b = -height / width;
        c = width / height;
        f = height;
      default:
        return '';
    }
    return 'matrix(${jsNum(a)} ${jsNum(b)} ${jsNum(c)} ${jsNum(d)} '
        '${Outline.svgRound(e)} ${Outline.svgRound(f)})';
  }

  String? get _rotationTransformOrNull {
    final transform = rotationTransform;
    return transform.isEmpty ? null : transform;
  }

  DrawProperties getPathResizingSVGProperties(List<double> newBox) {
    final [newX, newY, newWidth, newHeight] = newBox;
    final [marginX, marginY] = _getMarginComponents();
    final x = _bbox[0], y = _bbox[1], width = _bbox[2], height = _bbox[3];

    if ((width - marginX).abs() <= Outline.precision ||
        (height - marginY).abs() <= Outline.precision) {
      // Center the path in the new bounding box.
      final tx = newX + newWidth / 2 - (x + width / 2);
      final ty = newY + newHeight / 2 - (y + height / 2);
      return DrawProperties(
        path: {
          'transform-origin':
              '${Outline.svgRound(newX)} ${Outline.svgRound(newY)}',
          'transform': '$rotationTransform translate(${jsNum(tx)} '
              '${jsNum(ty)})',
        },
      );
    }

    // We compute the following transform:
    //  1. Translate the path to the origin (-marginX, -marginY).
    //  2. Scale the path to the new size:
    //   ((newWidth - 2*marginX) / (bbox.width - 2*marginX),
    //   (newHeight - 2*marginY) / (bbox.height - 2*marginY)).
    //  3. Translate the path back to its original position
    //   (marginX, marginY).
    //  4. Scale the inverse of bbox scaling:
    //   (bbox.width / newWidth, bbox.height / newHeight).

    final s1x = (newWidth - 2 * marginX) / (width - 2 * marginX);
    final s1y = (newHeight - 2 * marginY) / (height - 2 * marginY);
    final s2x = width / newWidth;
    final s2y = height / newHeight;

    return DrawProperties(
      path: {
        'transform-origin': '${Outline.svgRound(x)} ${Outline.svgRound(y)}',
        'transform': '$rotationTransform scale(${jsNum(s2x)} ${jsNum(s2y)}) '
            'translate(${Outline.svgRound(marginX)} '
            '${Outline.svgRound(marginY)}) scale(${jsNum(s1x)} ${jsNum(s1y)}) '
            'translate(${Outline.svgRound(-marginX)} '
            '${Outline.svgRound(-marginY)})',
      },
    );
  }

  DrawProperties getPathResizedSVGProperties(List<double> newBox) {
    final [newX, newY, newWidth, newHeight] = newBox;
    final [marginX, marginY] = _getMarginComponents();
    final bbox = _bbox;
    final x = bbox[0], y = bbox[1], width = bbox[2], height = bbox[3];

    bbox[0] = newX;
    bbox[1] = newY;
    bbox[2] = newWidth;
    bbox[3] = newHeight;

    if ((width - marginX).abs() <= Outline.precision ||
        (height - marginY).abs() <= Outline.precision) {
      // Center the path in the new bounding box.
      final tx = newX + newWidth / 2 - (x + width / 2);
      final ty = newY + newHeight / 2 - (y + height / 2);
      for (final InkDrawLine(:line, :points) in _lines) {
        Outline.translate(line, tx, ty, line);
        Outline.translate(points, tx, ty, points);
      }
      return DrawProperties(
        root: {'viewBox': viewBox},
        path: {
          'transform-origin':
              '${Outline.svgRound(newX)} ${Outline.svgRound(newY)}',
          'transform': _rotationTransformOrNull,
          'd': toSVGPath(),
        },
      );
    }

    // We compute the following transform:
    //  1. Translate the path to the origin (-(x + marginX), -(y + marginY)).
    //  2. Scale the path to the new size:
    //   ((newWidth - 2*marginX) / (bbox.width - 2*marginX),
    //   (newHeight - 2*marginY) / (bbox.height - 2*marginY)).
    //  3. Translate the path back to its new position
    //     (newX + marginX,y newY + marginY).

    final s1x = (newWidth - 2 * marginX) / (width - 2 * marginX);
    final s1y = (newHeight - 2 * marginY) / (height - 2 * marginY);
    final tx = -s1x * (x + marginX) + newX + marginX;
    final ty = -s1y * (y + marginY) + newY + marginY;

    if (s1x != 1 || s1y != 1 || tx != 0 || ty != 0) {
      for (final InkDrawLine(:line, :points) in _lines) {
        Outline.rescale(line, tx, ty, s1x, s1y, line);
        Outline.rescale(points, tx, ty, s1x, s1y, points);
      }
    }

    return DrawProperties(
      root: {'viewBox': viewBox},
      path: {
        'transform-origin':
            '${Outline.svgRound(newX)} ${Outline.svgRound(newY)}',
        'transform': _rotationTransformOrNull,
        'd': toSVGPath(),
      },
    );
  }

  DrawProperties getPathTranslatedSVGProperties(
    List<double> newPosition,
    List<double> parentDimensions,
  ) {
    final newX = newPosition[0], newY = newPosition[1];
    final [newParentWidth, newParentHeight] = parentDimensions;
    final bbox = _bbox;
    final tx = newX - bbox[0];
    final ty = newY - bbox[1];

    if (_parentWidth == newParentWidth && _parentHeight == newParentHeight) {
      // We don't change the parent dimensions so it's a simple translation.
      for (final InkDrawLine(:line, :points) in _lines) {
        Outline.translate(line, tx, ty, line);
        Outline.translate(points, tx, ty, points);
      }
    } else {
      final sx = _parentWidth / newParentWidth;
      final sy = _parentHeight / newParentHeight;
      _parentWidth = newParentWidth;
      _parentHeight = newParentHeight;

      for (final InkDrawLine(:line, :points) in _lines) {
        Outline.rescale(line, tx, ty, sx, sy, line);
        Outline.rescale(points, tx, ty, sx, sy, points);
      }
      bbox[2] *= sx;
      bbox[3] *= sy;
    }
    bbox[0] = newX;
    bbox[1] = newY;

    return DrawProperties(
      root: {'viewBox': viewBox},
      path: {
        'd': toSVGPath(),
        'transform-origin':
            '${Outline.svgRound(newX)} ${Outline.svgRound(newY)}',
      },
    );
  }

  DrawProperties get defaultSVGProperties {
    final bbox = _bbox;
    return DrawProperties(
      root: {'viewBox': viewBox},
      rootClass: {'draw': true},
      path: {
        'd': toSVGPath(),
        'transform-origin':
            '${Outline.svgRound(bbox[0])} ${Outline.svgRound(bbox[1])}',
        'transform': _rotationTransformOrNull,
      },
      bbox: bbox,
    );
  }
}
