// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/drawers/outline.js`.
library;

import 'dart:typed_data';

import '../../../shared/js_compat.dart';

/// Base class of the outlines drawn by the drawing editors.
abstract class Outline {
  static const double precision = 1e-4;

  /// The SVG path of the outline.
  String toSVGPath();

  /// The bounding box of the outline.
  ///
  /// Upstream also declares an abstract `serialize(bbox, rotation)`; its
  /// arguments and result depend on the concrete outline (highlight outlines
  /// take a rotation, ink outlines an `isForCopying` flag), so each subclass
  /// declares its own strongly typed `serialize`.
  Object? get box;

  /// Upstream `_rescale`. [dest] defaults to a new `Float32Array`; when
  /// copying, upstream passes a plain array (JSON friendly).
  static List<double> rescale(
    List<double> src,
    double tx,
    double ty,
    double sx,
    double sy, [
    List<double>? dest,
  ]) {
    final out = dest ?? Float32List(src.length);
    for (var i = 0, ii = src.length; i < ii; i += 2) {
      out[i] = tx + src[i] * sx;
      out[i + 1] = ty + src[i + 1] * sy;
    }
    return out;
  }

  /// Upstream `_rescaleAndSwap`.
  static List<double> rescaleAndSwap(
    List<double> src,
    double tx,
    double ty,
    double sx,
    double sy, [
    List<double>? dest,
  ]) {
    final out = dest ?? Float32List(src.length);
    for (var i = 0, ii = src.length; i < ii; i += 2) {
      out[i] = tx + src[i + 1] * sx;
      out[i + 1] = ty + src[i] * sy;
    }
    return out;
  }

  /// Upstream `_translate`.
  static List<double> translate(
    List<double> src,
    double tx,
    double ty, [
    List<double>? dest,
  ]) {
    final out = dest ?? Float32List(src.length);
    for (var i = 0, ii = src.length; i < ii; i += 2) {
      out[i] = tx + src[i];
      out[i + 1] = ty + src[i + 1];
    }
    return out;
  }

  static int svgRound(double x) {
    // 0.1234 will be 1234 and this way we economize 2 bytes per number.
    // Of course, it makes sense only when the viewBox is [0 0 10000 10000].
    // And it helps to avoid bugs like:
    //  https://bugzilla.mozilla.org/show_bug.cgi?id=1929340
    return _jsRound(x * 10000);
  }

  // `Math.round` rounds half-way cases towards +∞.
  static int _jsRound(double x) => (x + 0.5).floor();

  /// Upstream `_normalizePoint`.
  static List<double> normalizePoint(
    double x,
    double y,
    double parentWidth,
    double parentHeight,
    int rotation,
  ) {
    switch (rotation) {
      case 90:
        return [1 - y / parentWidth, x / parentHeight];
      case 180:
        return [1 - x / parentWidth, 1 - y / parentHeight];
      case 270:
        return [y / parentWidth, 1 - x / parentHeight];
      default:
        return [x / parentWidth, y / parentHeight];
    }
  }

  /// Upstream `_normalizePagePoint`.
  static List<double> normalizePagePoint(double x, double y, int rotation) {
    switch (rotation) {
      case 90:
        return [1 - y, x];
      case 180:
        return [1 - x, 1 - y];
      case 270:
        return [y, 1 - x];
      default:
        return [x, y];
    }
  }

  static List<double> createBezierPoints(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    return [
      (x1 + 5 * x2) / 6,
      (y1 + 5 * y2) / 6,
      (5 * x2 + x3) / 6,
      (5 * y2 + y3) / 6,
      (x2 + x3) / 2,
      (y2 + y3) / 2,
    ];
  }
}

/// The SVG properties exchanged between the drawers, the drawing editors and
/// the `DrawLayer` (upstream uses plain objects such as
/// `{ root: {...}, rootClass: {...}, bbox: [...], path: {...} }`).
///
/// A `null` attribute value removes the attribute.
class DrawProperties {
  /// Attributes of the root SVG element.
  Map<String, String?>? root;

  /// Classes to toggle on the root SVG element.
  Map<String, bool>? rootClass;

  /// The box (`[x, y, width, height]`, relative to the parent) of the root.
  List<double>? bbox;

  /// Attributes of the path element.
  Map<String, String?>? path;

  DrawProperties({this.root, this.rootClass, this.bbox, this.path});

  /// Upstream `DrawingEditor._mergeSVGProperties(this, other)`: the entries
  /// of [other] are merged into this object, which is returned.
  DrawProperties merge(DrawProperties? other) {
    if (other == null) {
      return this;
    }
    final otherRoot = other.root;
    if (otherRoot != null) {
      (root ??= {}).addAll(otherRoot);
    }
    final otherRootClass = other.rootClass;
    if (otherRootClass != null) {
      (rootClass ??= {}).addAll(otherRootClass);
    }
    final otherBbox = other.bbox;
    if (otherBbox != null) {
      // Upstream `Object.assign` on arrays overwrites the indices.
      final bbox = this.bbox;
      if (bbox == null) {
        this.bbox = otherBbox;
      } else {
        final merged = List<double>.of(bbox);
        for (var i = 0; i < otherBbox.length; i++) {
          if (i < merged.length) {
            merged[i] = otherBbox[i];
          } else {
            merged.add(otherBbox[i]);
          }
        }
        this.bbox = merged;
      }
    }
    final otherPath = other.path;
    if (otherPath != null) {
      (path ??= {}).addAll(otherPath);
    }
    return this;
  }

  bool get isEmpty =>
      root == null && rootClass == null && bbox == null && path == null;

  /// The map expected by `DrawLayer.draw`/`updateProperties`.
  Map<String, dynamic> toMap() => {
        if (root != null) 'root': root,
        if (rootClass != null) 'rootClass': rootClass,
        if (bbox != null) 'bbox': List<num>.of(bbox!),
        if (path != null) 'path': path,
      };

  @override
  String toString() =>
      'DrawProperties(root: $root, rootClass: $rootClass, bbox: $bbox, '
      'path: $path)';
}

/// Formats [value] like JavaScript's `String(number)` (integral values have
/// no fractional part, e.g. `1` and not `1.0`).
String jsNum(num value) => jsNumberToString(value);
