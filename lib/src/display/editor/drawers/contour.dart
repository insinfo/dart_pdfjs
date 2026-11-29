// Copyright 2024 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/drawers/contour.js`.
library;

import 'inkdraw.dart';

/// An [InkDrawOutline] made of closed contours (extracted signatures).
class ContourDrawOutline extends InkDrawOutline {
  @override
  String toSVGPath() {
    var path = super.toSVGPath();
    if (!path.endsWith('Z')) {
      path += 'Z';
    }
    return path;
  }

  /// Build a contour outline from its serialized data (see
  /// [InkDrawOutline.deserialize]).
  static ContourDrawOutline deserialize(
    double pageX,
    double pageY,
    double pageWidth,
    double pageHeight,
    double innerMargin,
    Map<String, Object?> data,
  ) =>
      InkDrawOutline.deserializeInto(
        ContourDrawOutline(),
        pageX,
        pageY,
        pageWidth,
        pageHeight,
        innerMargin,
        data,
      );
}
