// qcms
// Copyright (C) 2009-2024 Mozilla Corporation
// Copyright (C) 1998-2007 Marti Maria
// MIT License, see the LICENSE_QCMS file in this directory.
//
// Ported to Dart, 2026 (qcms `matrix.rs` and the colorant helpers of
// `iccread.rs`).

import 'dart:typed_data';

import 'iccread.dart';

/// A 3x3 matrix, stored row major (`m[row * 3 + column]`) in single
/// precision like qcms.
class QcmsMatrix {
  QcmsMatrix([Float32List? m]) : m = m ?? Float32List(9);

  QcmsMatrix.diagonal(double x, double y, double z) : m = Float32List(9) {
    m[0] = x;
    m[4] = y;
    m[8] = z;
  }

  QcmsMatrix.fromRows(List<double> values) : m = Float32List.fromList(values);

  final Float32List m;

  double at(int row, int column) => m[row * 3 + column];

  /// `this * v`.
  Float64List eval(List<double> v) {
    return Float64List.fromList([
      m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
      m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
      m[6] * v[0] + m[7] * v[1] + m[8] * v[2],
    ]);
  }

  /// `a * b` (products in single precision, accumulated in double
  /// precision like qcms).
  static QcmsMatrix multiply(QcmsMatrix a, QcmsMatrix b) {
    final r = QcmsMatrix();
    for (var i = 0; i < 3; i++) {
      for (var j = 0; j < 3; j++) {
        var v = 0.0;
        for (var k = 0; k < 3; k++) {
          v += f32(a.m[i * 3 + k] * b.m[k * 3 + j]);
        }
        r.m[i * 3 + j] = v;
      }
    }
    return r;
  }

  /// The single precision determinant (qcms `matrix_det`).
  double _det() {
    final a = m;
    double p3(double x, double y, double z) => f32(f32(x * y) * z);
    var det = p3(a[0], a[4], a[8]);
    det = f32(det + p3(a[1], a[5], a[6]));
    det = f32(det + p3(a[2], a[3], a[7]));
    det = f32(det - p3(a[0], a[5], a[7]));
    det = f32(det - p3(a[1], a[3], a[8]));
    det = f32(det - p3(a[2], a[4], a[6]));
    return det;
  }

  /// The inverse matrix (`1 / det(A) * adj(A)`), or `null` when it is
  /// singular (qcms `matrix_invert`).
  QcmsMatrix? invert() {
    const ia = [2, 2, 1];
    const ib = [1, 0, 0];
    var det = _det();
    if (det == 0 || det.isNaN) {
      return null;
    }
    det = f32(1 / det);
    final dest = QcmsMatrix();
    for (var j = 0; j < 3; j++) {
      for (var i = 0; i < 3; i++) {
        final ai = ia[i], aj = ia[j], bi = ib[i], bj = ib[j];
        var p =
            f32(f32(at(ai, aj) * at(bi, bj)) - f32(at(ai, bj) * at(bi, aj)));
        if ((i + j) & 1 != 0) {
          p = -p;
        }
        dest.m[j * 3 + i] = det * p;
      }
    }
    return dest;
  }

  bool get hasNaN => m.any((v) => v.isNaN);
}

/// A CIE xyY chromaticity.
class CieXyY {
  const CieXyY(this.x, this.y, this.yy);

  final double x;
  final double y;
  final double yy;

  IccXyz toXyz() => IccXyz(x * yy / y, yy, (1 - x - y) * yy / y);
}

/// The white point of a CIE daylight illuminant of the given correlated
/// color temperature (qcms `white_point_from_temp`).
CieXyY whitePointFromTemp(int tempK) {
  // Obtain x(T) by a polynomial approximation of the daylight locus.
  final t = tempK.toDouble();
  final t2 = t * t; // Square
  final t3 = t2 * t; // Cube
  final double x;
  if (t >= 4000.0 && t <= 7000.0) {
    // For correlated color temperature (T) between 4000K and 7000K:
    x = -4.6070 * (1e9 / t3) +
        2.9678 * (1e6 / t2) +
        0.09911 * (1e3 / t) +
        0.244063;
  } else if (t > 7000.0 && t <= 25000.0) {
    // or for correlated color temperature (T) between 7000K and 25000K:
    x = -2.0064 * (1e9 / t3) +
        1.9018 * (1e6 / t2) +
        0.24748 * (1e3 / t) +
        0.237040;
  } else {
    throw ArgumentError.value(tempK, 'tempK', 'invalid temp');
  }
  // Obtain y(x).
  final y = -3.000 * (x * x) + 2.870 * x - 0.275;
  return CieXyY(x, y, 1.0);
}

/// The sRGB (D65) white point, as computed by qcms
/// (`qcms_white_point_sRGB`).
final CieXyY whitePointSrgb = whitePointFromTemp(6504);

/// The Rec. 709 primaries used by sRGB.
const List<CieXyY> rec709Primaries = [
  CieXyY(0.6400, 0.3300, 1.0),
  CieXyY(0.3000, 0.6000, 1.0),
  CieXyY(0.1500, 0.0600, 1.0),
];

/// Builds the (column = colorant) matrix of an RGB profile from its
/// colorant tags.
QcmsMatrix buildColorantMatrix(IccXyz r, IccXyz g, IccXyz b) {
  return QcmsMatrix.fromRows([r.x, g.x, b.x, r.y, g.y, b.y, r.z, g.z, b.z]);
}

/// Linearized Bradford chromatic adaptation from [source] to [illuminant]
/// (qcms `compute_chromatic_adaption`).
QcmsMatrix? adaptionMatrix(IccXyz source, IccXyz illuminant) {
  final lamRigg = QcmsMatrix.fromRows(const [
    0.8951, 0.2664, -0.1614, //
    -0.7502, 1.7135, 0.0367, //
    0.0389, -0.0685, 1.0296,
  ]);
  final coneSource = lamRigg.eval([source.x, source.y, source.z]);
  final coneDest = lamRigg.eval([illuminant.x, illuminant.y, illuminant.z]);
  final cone = QcmsMatrix.diagonal(
    coneDest[0] / coneSource[0],
    coneDest[1] / coneSource[1],
    coneDest[2] / coneSource[2],
  );
  final inverse = lamRigg.invert();
  if (inverse == null) {
    return null;
  }
  // Normalize.
  return QcmsMatrix.multiply(inverse, QcmsMatrix.multiply(cone, lamRigg));
}

/// qcms `build_RGB_to_XYZ_transfer_matrix`.
QcmsMatrix? buildRgbToXyzTransferMatrix(CieXyY white, List<CieXyY> primaries) {
  final xn = white.x, yn = white.y;
  if (yn == 0) {
    return null;
  }
  final xr = primaries[0].x, yr = primaries[0].y;
  final xg = primaries[1].x, yg = primaries[1].y;
  final xb = primaries[2].x, yb = primaries[2].y;
  final p = QcmsMatrix.fromRows([
    xr, xg, xb, //
    yr, yg, yb, //
    1 - xr - yr, 1 - xg - yg, 1 - xb - yb,
  ]);
  final inverse = p.invert();
  if (inverse == null) {
    return null;
  }
  final coefs = inverse.eval([xn / yn, 1, (1 - xn - yn) / yn]);
  return QcmsMatrix.fromRows([
    coefs[0] * xr, coefs[1] * xg, coefs[2] * xb, //
    coefs[0] * yr, coefs[1] * yg, coefs[2] * yb, //
    coefs[0] * (1 - xr - yr),
    coefs[1] * (1 - xg - yg),
    coefs[2] * (1 - xb - yb),
  ]);
}

/// Truncating conversion to a s15Fixed16Number, back to a float (qcms stores
/// colorants as fixed point numbers).
double quantizeS15Fixed16(double v) => (v * 65536.0).truncate() / 65536.0;

/// The colorants (D50 adapted) of the qcms built-in sRGB profile:
/// `[red, green, blue]`.
final List<IccXyz> srgbColorants = () {
  final colorants =
      buildRgbToXyzTransferMatrix(whitePointSrgb, rec709Primaries)!;
  final bradford = adaptionMatrix(whitePointSrgb.toXyz(), d50Xyz)!;
  final adapted = QcmsMatrix.multiply(bradford, colorants);
  // Note: there's a transpose type of operation going on here.
  return <IccXyz>[
    for (var c = 0; c < 3; c++)
      IccXyz(
        quantizeS15Fixed16(adapted.at(0, c)),
        quantizeS15Fixed16(adapted.at(1, c)),
        quantizeS15Fixed16(adapted.at(2, c)),
      ),
  ];
}();
