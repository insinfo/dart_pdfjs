// qcms
// Copyright (C) 2009-2024 Mozilla Corporation
// Copyright (C) 1998-2007 Marti Maria
// MIT License, see the LICENSE_QCMS file in this directory.
//
// Ported to Dart, 2026 (qcms `transform.rs` and the `pdf.js.qcms` bindings):
// transforms from an ICC profile to the qcms built-in sRGB profile.

import 'dart:typed_data';

import 'chain.dart';
import 'iccread.dart';
import 'matrix.dart';
import 'transform_util.dart';

/// Input pixel formats (the subset of qcms `DataType` used by pdf.js).
enum QcmsDataType {
  /// One 8-bit gray component per pixel.
  gray8(1),

  /// Three 8-bit RGB components per pixel.
  rgb8(3),

  /// Four 8-bit CMYK components per pixel (255 is full ink).
  cmyk(4);

  const QcmsDataType(this.channels);

  final int channels;
}

/// Rendering intents (qcms `Intent`).
enum QcmsIntent {
  perceptual,
  relativeColorimetric,
  saturation,
  absoluteColorimetric,
}

/// A transform from the color space of an ICC profile to 8-bit sRGB.
///
/// Like qcms, everything is precomputed when the transform is created:
/// - gray: the 256 possible results;
/// - RGB matrix/TRC profiles: 256 entries linearization tables, the combined
///   colorant matrix and a 8192 entries output table;
/// - LUT based (`mft1`, `mft2`, `mAB `) RGB and CMYK profiles: a 33x33x33
///   (RGB) or 17x17x17x17 (CMYK) CLUT sampling the whole chain, converted
///   with tetrahedral interpolation (and linear interpolation between the two
///   nearest K planes for CMYK).
abstract class QcmsTransform {
  QcmsTransform._(this.inputType);

  /// Creates the transform from the profile in [mem], returning `null` when
  /// the profile is invalid or unsupported (qcms
  /// `qcms_transformer_from_memory` returning 0).
  static QcmsTransform? fromMemory(
    Uint8List mem,
    QcmsDataType inType,
    QcmsIntent intent,
  ) {
    try {
      return create(IccProfile.fromBytes(mem), inType, intent);
    } on IccProfileException {
      return null;
    }
  }

  /// Creates the transform for [profile]; throws an [IccProfileException]
  /// when it cannot be used with [inType].
  static QcmsTransform create(
    IccProfile profile,
    QcmsDataType inType,
    QcmsIntent intent,
  ) {
    final expectedColorSpace = switch (inType) {
      QcmsDataType.gray8 => graySignature,
      QcmsDataType.rgb8 => rgbSignature,
      QcmsDataType.cmyk => cmykSignature,
    };
    if (profile.colorSpace != expectedColorSpace) {
      throw IccProfileException('Input type does not match the profile');
    }

    // qcms only reads the perceptual tag (A2B0); the other intents use their
    // own tag when the profile has it, falling back to A2B0 like the ICC
    // specification requires.
    final aToB = switch (intent) {
          QcmsIntent.perceptual => null,
          QcmsIntent.relativeColorimetric ||
          QcmsIntent.absoluteColorimetric =>
            profile.aToB[intentRelativeColorimetric],
          QcmsIntent.saturation => profile.aToB[intentSaturation],
        } ??
        profile.aToB[intentPerceptual];
    final absoluteScale = intent == QcmsIntent.absoluteColorimetric
        ? _absoluteScale(profile)
        : null;

    if (inType == QcmsDataType.gray8) {
      final grayTrc = profile.grayTrc;
      if (grayTrc == null) {
        throw IccProfileException('missing curvetag');
      }
      return _GrayTransform(grayTrc);
    }

    if (aToB != null && aToB.inputChannels == inType.channels) {
      final chain = QcmsChain.create(
        profile,
        aToB,
        absoluteScale: absoluteScale,
      );
      if (chain != null) {
        return inType == QcmsDataType.cmyk
            ? _ClutCmykTransform(chain, 17)
            // Precache the transformation to a CLUT 33x33x33 in size.
            // 33 is used by many profiles and works well in practice.
            // This evenly divides 256 into blocks of 8x8x8.
            : _ClutRgbTransform(chain, 33);
      }
    }
    if (inType == QcmsDataType.rgb8 && profile.hasMatrixShaper) {
      return _MatrixTransform(profile, absoluteScale);
    }
    throw IccProfileException('Unsupported ICC profile');
  }

  /// The media white point adaptation of the absolute colorimetric intent:
  /// `XYZabs = XYZrel * wtpt / D50`.
  static IccXyz? _absoluteScale(IccProfile profile) {
    final wtpt = profile.whitePoint;
    if (wtpt == null || wtpt.x <= 0 || wtpt.y <= 0 || wtpt.z <= 0) {
      return null;
    }
    return IccXyz(wtpt.x / d50Xyz.x, wtpt.y / d50Xyz.y, wtpt.z / d50Xyz.z);
  }

  final QcmsDataType inputType;

  int get inputChannels => inputType.channels;

  /// Converts the pixel at [srcOffset] of [src] (u8 values) into the RGB
  /// values at [destOffset] of [dest].
  void convertPixel(
      Uint8List src, int srcOffset, Uint8List dest, int destOffset);

  /// qcms `qcms_convert_one`.
  void convertOne(int v, Uint8List dest, int destOffset) {
    convertPixel(Uint8List.fromList([v]), 0, dest, destOffset);
  }

  /// qcms `qcms_convert_three`.
  void convertThree(int v1, int v2, int v3, Uint8List dest, int destOffset) {
    convertPixel(Uint8List.fromList([v1, v2, v3]), 0, dest, destOffset);
  }

  /// qcms `qcms_convert_four`.
  void convertFour(
    int v1,
    int v2,
    int v3,
    int v4,
    Uint8List dest,
    int destOffset,
  ) {
    convertPixel(Uint8List.fromList([v1, v2, v3, v4]), 0, dest, destOffset);
  }

  /// Converts [count] pixels of [src] starting at [srcOffset] (qcms
  /// `qcms_convert_array`). Each output pixel is `3 + alpha01` bytes; when
  /// [addAlpha] is `true` the alpha byte is set to 255, otherwise it is left
  /// untouched.
  void convertArray(
    List<int> src,
    int srcOffset,
    int count,
    Uint8List dest,
    int destOffset, {
    int alpha01 = 0,
    bool addAlpha = false,
  }) {
    final n = inputChannels;
    final stride = 3 + alpha01;
    // u8 values: a typed source keeps the per-pixel accesses monomorphic.
    final bytes = src is Uint8List ? src : Uint8List.fromList(src);
    for (var i = 0; i < count; i++) {
      convertPixel(bytes, srcOffset, dest, destOffset);
      if (alpha01 != 0 && addAlpha) {
        dest[destOffset + 3] = 255;
      }
      srcOffset += n;
      destOffset += stride;
    }
  }
}

/// Gray profiles: the gray TRC followed by the sRGB output curve (qcms
/// `qcms_transform_data_gray_out_precache`).
class _GrayTransform extends QcmsTransform {
  _GrayTransform(IccCurve grayTrc) : super._(QcmsDataType.gray8) {
    final input = buildInputGammaTable(grayTrc);
    final output = srgbPrecache;
    for (var i = 0; i < 256; i++) {
      // We could round here...
      _table[i] = output[(input[i] * precacheOutputMax).truncate()];
    }
  }

  final Uint8List _table = Uint8List(256);

  @override
  void convertPixel(
    Uint8List src,
    int srcOffset,
    Uint8List dest,
    int destOffset,
  ) {
    final v = _table[src[srcOffset] & 0xff];
    dest[destOffset] = v;
    dest[destOffset + 1] = v;
    dest[destOffset + 2] = v;
  }
}

/// RGB matrix/TRC profiles (qcms `qcms_transform_data_rgb_out_lut_precache`).
class _MatrixTransform extends QcmsTransform {
  _MatrixTransform(IccProfile profile, IccXyz? absoluteScale)
      : super._(QcmsDataType.rgb8) {
    // Build the combined colorant matrix.
    var inMatrix = buildColorantMatrix(
      profile.redColorant!,
      profile.greenColorant!,
      profile.blueColorant!,
    );
    if (absoluteScale != null) {
      inMatrix = QcmsMatrix.multiply(
        QcmsMatrix.diagonal(absoluteScale.x, absoluteScale.y, absoluteScale.z),
        inMatrix,
      );
    }
    final result = QcmsMatrix.multiply(srgbInverseColorantMatrix, inMatrix);
    // Check for NaN values in the matrix and bail if we find any.
    if (result.hasNaN) {
      throw IccProfileException('Invalid colorant matrix');
    }
    // Precompute the (single precision) products of the matrix with the
    // linearized input values: `_products[(row * 3 + column) * 256 + v]`.
    final m = result.m;
    final linear = [
      buildInputGammaTable(profile.redTrc!),
      buildInputGammaTable(profile.greenTrc!),
      buildInputGammaTable(profile.blueTrc!),
    ];
    for (var row = 0; row < 3; row++) {
      for (var column = 0; column < 3; column++) {
        final coef = m[row * 3 + column];
        final table = linear[column];
        final base = (row * 3 + column) * 256;
        for (var v = 0; v < 256; v++) {
          _products[base + v] = coef * table[v];
        }
      }
    }
  }

  final Float32List _products = Float32List(9 * 256);
  // Single precision accumulator, so that the sums are rounded like in qcms.
  final Float32List _acc = Float32List(1);
  final Uint8List _output = srgbPrecache;

  @override
  void convertPixel(
    Uint8List src,
    int srcOffset,
    Uint8List dest,
    int destOffset,
  ) {
    final p = _products;
    final acc = _acc;
    final r = src[srcOffset] & 0xff;
    final g = src[srcOffset + 1] & 0xff;
    final b = src[srcOffset + 2] & 0xff;
    for (var row = 0, base = 0; row < 3; row++, base += 768) {
      acc[0] = p[base + r] + p[base + 256 + g];
      acc[0] += p[base + 512 + b];
      acc[0] = clampFloat(acc[0]) * precacheOutputMax;
      // We could round here...
      dest[destOffset + row] = _output[acc[0].truncate()];
    }
  }
}

/// Grid coordinates of the 256 u8 input values for a CLUT of `gridSize`
/// points per dimension.
class _GridAxis {
  _GridAxis(int gridSize)
      : lower = Int32List(256),
        upper = Int32List(256),
        frac = Float32List(256) {
    final max = gridSize - 1;
    for (var v = 0; v < 256; v++) {
      final x = v * max ~/ 255;
      lower[v] = x;
      upper[v] = (v * max + 254) ~/ 255; // int_div_ceil
      frac[v] = (v / 255.0) * max - x;
    }
  }

  final Int32List lower;
  final Int32List upper;
  final Float32List frac;
}

/// Samples [chain] on a regular grid of [gridSize] points per input
/// dimension (the first input varying slowest, except for CMYK where K is
/// the outermost dimension like in qcms).
Float32List _sampleChain(QcmsChain chain, int gridSize) {
  final n = chain.inputChannels;
  var samples = 1;
  for (var i = 0; i < n; i++) {
    samples *= gridSize;
  }
  final clut = Float32List(samples * 3);
  final v = Float32List(4);
  final coords = Float32List(gridSize);
  for (var i = 0; i < gridSize; i++) {
    coords[i] = i / (gridSize - 1);
  }
  final index = List<int>.filled(n, 0);
  for (var s = 0; s < samples; s++) {
    var rest = s;
    for (var i = n - 1; i >= 0; i--) {
      index[i] = rest % gridSize;
      rest ~/= gridSize;
    }
    if (n == 4) {
      // Sample order: k, c, m, y.
      v[0] = coords[index[1]];
      v[1] = coords[index[2]];
      v[2] = coords[index[3]];
      v[3] = coords[index[0]];
    } else {
      for (var i = 0; i < n; i++) {
        v[i] = coords[index[i]];
      }
    }
    chain.apply(v);
    clut[s * 3] = v[0];
    clut[s * 3 + 1] = v[1];
    clut[s * 3 + 2] = v[2];
  }
  return clut;
}

/// Tetrahedral interpolation in a 3D CLUT (qcms
/// `qcms_transform_data_tetra_clut`).
void _tetra(
  Float32List table,
  int tableOffset,
  _GridAxis axis,
  int gridSize,
  int inR,
  int inG,
  int inB,
  Float64List out,
) {
  // Strides of the x (slowest), y and z dimensions.
  final zs = 3;
  final ys = gridSize * 3;
  final xs = gridSize * ys;
  final x = axis.lower[inR] * xs, xn = axis.upper[inR] * xs;
  final y = axis.lower[inG] * ys, yn = axis.upper[inG] * ys;
  final z = axis.lower[inB] * zs, zn = axis.upper[inB] * zs;
  final rx = axis.frac[inR], ry = axis.frac[inG], rz = axis.frac[inB];

  int clu(int x, int y, int z) => tableOffset + x + y + z;

  final c0 = clu(x, y, z);
  final int a1, b1, a2, b2, a3, b3;
  if (rx >= ry) {
    if (ry >= rz) {
      // rx >= ry && ry >= rz
      a1 = clu(xn, y, z);
      b1 = c0;
      a2 = clu(xn, yn, z);
      b2 = clu(xn, y, z);
      a3 = clu(xn, yn, zn);
      b3 = clu(xn, yn, z);
    } else if (rx >= rz) {
      // rx >= rz && rz >= ry
      a1 = clu(xn, y, z);
      b1 = c0;
      a2 = clu(xn, yn, zn);
      b2 = clu(xn, y, zn);
      a3 = clu(xn, y, zn);
      b3 = clu(xn, y, z);
    } else {
      // rz > rx && rx >= ry
      a1 = clu(xn, y, zn);
      b1 = clu(x, y, zn);
      a2 = clu(xn, yn, zn);
      b2 = clu(xn, y, zn);
      a3 = clu(x, y, zn);
      b3 = c0;
    }
  } else if (rx >= rz) {
    // ry > rx && rx >= rz
    a1 = clu(xn, yn, z);
    b1 = clu(x, yn, z);
    a2 = clu(x, yn, z);
    b2 = c0;
    a3 = clu(xn, yn, zn);
    b3 = clu(xn, yn, z);
  } else if (ry >= rz) {
    // ry >= rz && rz > rx
    a1 = clu(xn, yn, zn);
    b1 = clu(x, yn, zn);
    a2 = clu(x, yn, z);
    b2 = c0;
    a3 = clu(x, yn, zn);
    b3 = clu(x, yn, z);
  } else {
    // rz > ry && ry > rx
    a1 = clu(xn, yn, zn);
    b1 = clu(x, yn, zn);
    a2 = clu(x, yn, zn);
    b2 = clu(x, y, zn);
    a3 = clu(x, y, zn);
    b3 = c0;
  }
  for (var c = 0; c < 3; c++) {
    out[c] = table[c0 + c] +
        (table[a1 + c] - table[b1 + c]) * rx +
        (table[a2 + c] - table[b2 + c]) * ry +
        (table[a3 + c] - table[b3 + c]) * rz;
  }
}

/// LUT based RGB profiles (qcms `qcms_transform_data_tetra_clut_rgb`).
class _ClutRgbTransform extends QcmsTransform {
  _ClutRgbTransform(QcmsChain chain, this._gridSize)
      : _clut = _sampleChain(chain, _gridSize),
        _axis = _GridAxis(_gridSize),
        super._(QcmsDataType.rgb8);

  final int _gridSize;
  final Float32List _clut;
  final _GridAxis _axis;
  final Float64List _out = Float64List(3);

  @override
  void convertPixel(
    Uint8List src,
    int srcOffset,
    Uint8List dest,
    int destOffset,
  ) {
    _tetra(
      _clut,
      0,
      _axis,
      _gridSize,
      src[srcOffset] & 0xff,
      src[srcOffset + 1] & 0xff,
      src[srcOffset + 2] & 0xff,
      _out,
    );
    dest[destOffset] = clampU8(_out[0] * 255);
    dest[destOffset + 1] = clampU8(_out[1] * 255);
    dest[destOffset + 2] = clampU8(_out[2] * 255);
  }
}

/// LUT based CMYK profiles (qcms `qcms_transform_data_tetra_clut_cmyk`):
/// tetrahedral interpolation in the two nearest K planes and linear
/// interpolation between them.
class _ClutCmykTransform extends QcmsTransform {
  _ClutCmykTransform(QcmsChain chain, this._gridSize)
      : _clut = _sampleChain(chain, _gridSize),
        _axis = _GridAxis(_gridSize),
        super._(QcmsDataType.cmyk);

  final int _gridSize;
  final Float32List _clut;
  final _GridAxis _axis;
  final Float64List _out1 = Float64List(3);
  final Float64List _out2 = Float64List(3);

  @override
  void convertPixel(
    Uint8List src,
    int srcOffset,
    Uint8List dest,
    int destOffset,
  ) {
    final c = src[srcOffset] & 0xff;
    final m = src[srcOffset + 1] & 0xff;
    final y = src[srcOffset + 2] & 0xff;
    final k = src[srcOffset + 3] & 0xff;
    final g = _gridSize;
    final w = _axis.lower[k];
    final wn = _axis.upper[k];
    final t = _axis.frac[k];
    _tetra(_clut, w * g * g * g * 3, _axis, g, c, m, y, _out1);
    _tetra(_clut, wn * g * g * g * 3, _axis, g, c, m, y, _out2);
    for (var i = 0; i < 3; i++) {
      final r1 = _out1[i];
      dest[destOffset + i] = clampU8((r1 + (_out2[i] - r1) * t) * 255);
    }
  }
}
