// qcms
// Copyright (C) 2009-2024 Mozilla Corporation
// Copyright (C) 1998-2007 Marti Maria
// MIT License, see the LICENSE_QCMS file in this directory.
//
// Ported to Dart, 2026 (qcms `chain.rs`): the "modular transforms" chain used
// to sample LUT based profiles into a precomputed CLUT.

import 'dart:typed_data';

import 'iccread.dart';
import 'matrix.dart';
import 'transform_util.dart';

/// `1 + 32767 / 32768`: the PCS XYZ values flowing through the chain are
/// encoded as u1Fixed15 numbers normalized to `[0, 1]`.
const double xyzEncodingScale = 1.999969482421875;

/// One step of the chain, transforming [v] in place. The first
/// `inputChannels` values are read and `outputChannels` values are written.
abstract class _Module {
  void apply(Float32List v);
}

/// Per channel curves, as normalized float tables.
class _CurvesModule implements _Module {
  _CurvesModule(this.tables);

  final List<Float32List> tables;

  @override
  void apply(Float32List v) {
    for (var i = 0; i < tables.length; i++) {
      v[i] = clampFloat(lutInterpLinearFloat(v[i], tables[i]));
    }
  }
}

/// A multilinear interpolated CLUT with any number of inputs and grid sizes.
class _ClutModule implements _Module {
  _ClutModule(this.gridPoints, this.outputChannels, this.table)
      : _strides = Int32List(gridPoints.length),
        _index = Int32List(gridPoints.length),
        _frac = Float64List(gridPoints.length),
        _acc = Float64List(outputChannels) {
    var stride = outputChannels;
    for (var i = gridPoints.length - 1; i >= 0; i--) {
      _strides[i] = stride;
      stride *= gridPoints[i];
    }
  }

  final List<int> gridPoints;
  final int outputChannels;
  final Float32List table;
  final Int32List _strides;
  final Int32List _index;
  final Float64List _frac;
  final Float64List _acc;

  @override
  void apply(Float32List v) {
    final n = gridPoints.length;
    var base = 0;
    for (var i = 0; i < n; i++) {
      final max = gridPoints[i] - 1;
      final x = clampFloat(v[i]) * max;
      var lower = x.floor();
      if (lower >= max) {
        lower = max > 0 ? max - 1 : 0;
      }
      _index[i] = lower;
      _frac[i] = max > 0 ? x - lower : 0;
      base += lower * _strides[i];
    }
    _acc.fillRange(0, outputChannels, 0);
    // Sum the contributions of the 2^n corners of the cell.
    for (var corner = 0, ii = 1 << n; corner < ii; corner++) {
      var weight = 1.0;
      var offset = base;
      for (var i = 0; i < n; i++) {
        if ((corner >> i) & 1 == 1) {
          if (gridPoints[i] == 1) {
            weight = 0;
            break;
          }
          weight *= _frac[i];
          offset += _strides[i];
        } else {
          weight *= 1 - _frac[i];
        }
      }
      if (weight == 0) {
        continue;
      }
      for (var o = 0; o < outputChannels; o++) {
        _acc[o] += weight * table[offset + o];
      }
    }
    for (var o = 0; o < outputChannels; o++) {
      v[o] = _acc[o];
    }
  }
}

/// A 3x3 matrix with an optional translation, clamping its results.
class _MatrixModule implements _Module {
  _MatrixModule(this.matrix, [this.tx = 0, this.ty = 0, this.tz = 0]);

  final QcmsMatrix matrix;
  final double tx;
  final double ty;
  final double tz;

  @override
  void apply(Float32List v) {
    final m = matrix.m;
    final r = v[0], g = v[1], b = v[2];
    v[0] = clampFloat(m[0] * r + m[1] * g + m[2] * b + tx);
    v[1] = clampFloat(m[3] * r + m[4] * g + m[5] * b + ty);
    v[2] = clampFloat(m[6] * r + m[7] * g + m[8] * b + tz);
  }
}

/// CIE Lab (D50) to encoded XYZ (qcms `qcms_transform_module_LAB_to_XYZ`).
class _LabToXyzModule implements _Module {
  static double _f1(double t) {
    if (t <= 24.0 / 116.0) {
      return 108.0 / 841.0 * (t - 16.0 / 116.0);
    }
    return t * t * t;
  }

  @override
  void apply(Float32List v) {
    final deviceL = v[0] * 100.0;
    final deviceA = v[1] * 255.0 - 128.0;
    final deviceB = v[2] * 255.0 - 128.0;
    final y = (deviceL + 16.0) / 116.0;
    final x = _f1(y + 0.002 * deviceA) * d50Xyz.x;
    final yy = _f1(y) * d50Xyz.y;
    final z = _f1(y - 0.005 * deviceB) * d50Xyz.z;
    v[0] = x / xyzEncodingScale;
    v[1] = yy / xyzEncodingScale;
    v[2] = z / xyzEncodingScale;
  }
}

/// Output gamma, through the u16 inverted tables (qcms
/// `qcms_transform_module_gamma_lut`).
class _GammaLutModule implements _Module {
  _GammaLutModule(this.r, this.g, this.b);

  final Uint16List r;
  final Uint16List g;
  final Uint16List b;

  @override
  void apply(Float32List v) {
    v[0] = lutInterpLinear(v[0], r);
    v[1] = lutInterpLinear(v[1], g);
    v[2] = lutInterpLinear(v[2], b);
  }
}

/// Converts device values of an input profile to (encoded) PCS values and
/// then to sRGB device values, in `[0, 1]`.
class QcmsChain {
  QcmsChain._(this.inputChannels, this._modules);

  final int inputChannels;
  final List<_Module> _modules;

  /// Transforms [v] in place: the first [inputChannels] values are the input
  /// and the first three values the sRGB output.
  void apply(Float32List v) {
    for (final module in _modules) {
      module.apply(v);
    }
  }

  /// Builds the chain from the [aToB] transform of [input] to sRGB, or
  /// returns `null` when it is not supported.
  ///
  /// [absoluteScale], when not `null`, is applied to the PCS XYZ values (the
  /// media white point adaptation of the absolute colorimetric intent).
  static QcmsChain? create(
    IccProfile input,
    IccAToB aToB, {
    IccXyz? absoluteScale,
  }) {
    final modules = <_Module>[];
    final lut = aToB.lut;
    final mab = aToB.mab;
    if (lut != null) {
      // The matrix of lutType is only used when the input color space is
      // XYZ, which is never the case here.
      modules
        ..add(_CurvesModule(lut.inputTables))
        ..add(_ClutModule(
          List<int>.filled(lut.inputChannels, lut.gridPoints),
          lut.outputChannels,
          lut.clutTable,
        ))
        ..add(_CurvesModule(lut.outputTables));
    } else if (mab != null && !mab.reversed && mab.outputChannels == 3) {
      final aCurves = mab.aCurves;
      final clut = mab.clutTable;
      if (aCurves != null && clut != null) {
        // If the A curve is present this also implies the presence of a CLUT.
        modules
          ..add(
              _CurvesModule([for (final c in aCurves) buildInputGammaTable(c)]))
          ..add(_ClutModule(mab.gridPoints, mab.outputChannels, clut));
      } else if (mab.inputChannels != 3) {
        return null;
      }
      final mCurves = mab.mCurves;
      final matrix = mab.matrix;
      if (mCurves != null && matrix != null) {
        // M curve implies the presence of a Matrix.
        modules
          ..add(
              _CurvesModule([for (final c in mCurves) buildInputGammaTable(c)]))
          ..add(_MatrixModule(
            QcmsMatrix.fromRows(matrix.sublist(0, 9)),
            matrix[9],
            matrix[10],
            matrix[11],
          ));
      }
      // B curve is required.
      modules.add(
        _CurvesModule([for (final c in mab.bCurves) buildInputGammaTable(c)]),
      );
    } else {
      return null;
    }

    if (input.pcs == labSignature) {
      modules.add(_LabToXyzModule());
    }
    if (absoluteScale != null) {
      modules.add(_MatrixModule(QcmsMatrix.diagonal(
        absoluteScale.x,
        absoluteScale.y,
        absoluteScale.z,
      )));
    }

    // Output: the qcms built-in sRGB profile.
    // The XYZ decoding and the inverse colorant matrix are applied at once,
    // so the (possibly negative) XYZ values are only clamped as linear RGB.
    modules.add(_MatrixModule(QcmsMatrix.multiply(
      srgbInverseColorantMatrix,
      QcmsMatrix.diagonal(xyzEncodingScale, xyzEncodingScale, xyzEncodingScale),
    )));
    final outputLut = srgbOutputLut;
    modules.add(_GammaLutModule(outputLut, outputLut, outputLut));
    return QcmsChain._(aToB.inputChannels, modules);
  }
}

/// The TRC of the qcms built-in sRGB profile (a 1024 entries table).
final Uint16List srgbGammaTable = buildSrgbGammaTable(1024);

/// The inverse of [srgbGammaTable].
final Uint16List srgbOutputLut =
    buildOutputLut(IccSampledCurve(srgbGammaTable));

/// The u8 output table indexed by `linear * PRECACHE_OUTPUT_MAX`.
final Uint8List srgbPrecache = computePrecache(IccSampledCurve(srgbGammaTable));

/// The colorant matrix of the qcms built-in sRGB profile.
final QcmsMatrix srgbColorantMatrix =
    buildColorantMatrix(srgbColorants[0], srgbColorants[1], srgbColorants[2]);

/// The inverse of [srgbColorantMatrix] (PCS XYZ to linear sRGB).
final QcmsMatrix srgbInverseColorantMatrix = srgbColorantMatrix.invert()!;
