// qcms
// Copyright (C) 2009-2024 Mozilla Corporation
// Copyright (C) 1998-2007 Marti Maria
// MIT License, see the LICENSE_QCMS file in this directory.
//
// Ported to Dart, 2026 (qcms `transform_util.rs`).

import 'dart:math' as math;
import 'dart:typed_data';

import 'iccread.dart';

const int precacheOutputSize = 8192;
const int precacheOutputMax = precacheOutputSize - 1;

/// Clamps to `[0, 1]`, mapping NaN to 0 (qcms `clamp_float`).
double clampFloat(double a) {
  if (a > 1) {
    return 1;
  }
  if (a >= 0) {
    return a;
  }
  // a < 0 or a is NaN.
  return 0;
}

/// Rounds to the nearest u8 value (qcms `clamp_u8`).
int clampU8(double v) {
  if (v > 255) {
    return 255;
  }
  if (v < 0 || v.isNaN) {
    return 0;
  }
  return (v + 0.5).floor();
}

/// qcms `lut_interp_linear16`.
int lutInterpLinear16(int inputValue, Uint16List table) {
  // Start scaling input_value to the length of the array: 65535*(length-1).
  // We'll divide out the 65535 next.
  var value = inputValue * (table.length - 1);
  final upper = (value + 65534) ~/ 65535; // equivalent to ceil(value/65535)
  final lower = value ~/ 65535; // equivalent to floor(value/65535)
  // interp is the distance from upper to value scaled to 0..65535.
  final interp = value % 65535;
  value = (table[upper] * interp + table[lower] * (65535 - interp)) ~/ 65535;
  return value;
}

/// qcms `lut_inverse_interp16` (taken from lcms).
int lutInverseInterp16(int value, Uint16List lutTable) {
  var l = 1; // 'int' Give spacing for negative values
  var r = 0x10000;
  var x = 0;
  final length = lutTable.length;

  var numZeroes = 0;
  while (lutTable[numZeroes] == 0 && numZeroes < length - 1) {
    numZeroes++;
  }
  // There are no zeros at the beginning and we are trying to find a zero, so
  // return anything. It seems zero would be the less destructive choice.
  if (numZeroes == 0 && value == 0) {
    return 0;
  }
  var numPoles = 0;
  while (lutTable[length - 1 - numPoles] == 0xffff && numPoles < length - 1) {
    numPoles++;
  }
  // Does the curve belong to this case?
  if (numZeroes > 1 || numPoles > 1) {
    // Identify if value fall downto 0 or FFFF zone.
    if (value == 0) {
      return 0;
    }
    // else restrict to valid zone
    if (numZeroes > 1) {
      final a = (numZeroes - 1) * 0xffff ~/ (length - 1);
      l = a - 1;
    }
    if (numPoles > 1) {
      final b = (length - 1 - numPoles) * 0xffff ~/ (length - 1);
      r = b + 1;
    }
  }
  if (r <= l) {
    // If this happens LutTable is not invertible.
    return 0;
  }
  // Seems not a degenerated case... apply binary search.
  while (r > l) {
    x = (l + r) ~/ 2;
    final res = lutInterpLinear16(x - 1, lutTable);
    if (res == value) {
      // Found exact match.
      return x - 1;
    }
    if (res > value) {
      r = x - 1;
    } else {
      l = x + 1;
    }
  }

  // Not found, should we interpolate?
  // Get surrounding nodes.
  final val2 = (length - 1) * ((x - 1) / 65535.0);
  final cell0 = val2.floor();
  final cell1 = val2.ceil();
  if (cell0 == cell1) {
    return x;
  }

  final y0 = lutTable[cell0].toDouble();
  final x0 = 65535.0 * cell0 / (length - 1);
  final y1 = lutTable[cell1].toDouble();
  final x1 = 65535.0 * cell1 / (length - 1);
  final a = (y1 - y0) / (x1 - x0);
  final b = y0 - a * x0;
  if (a.abs() < 0.01) {
    return x;
  }
  final f = (value - b) / a;
  if (f < 0) {
    return 0;
  }
  if (f >= 65535.0) {
    return 0xffff;
  }
  return (f + 0.5).floor();
}

/// Inverts [table] by creating a lut of [outLength] entries and looking up a
/// value for each entry with [lutInverseInterp16] (qcms `invert_lut`).
Uint16List invertLut(Uint16List table, int outLength) {
  final output = Uint16List(outLength);
  for (var i = 0; i < outLength; i++) {
    final x = i * 65535.0 / (outLength - 1);
    final input = (x + 0.5).floor();
    output[i] = lutInverseInterp16(input, table);
  }
  return output;
}

/// qcms `build_trc_table`.
Uint16List _buildTrcTable(int numEntries, double Function(double) eval) {
  final table = Uint16List(numEntries);
  for (var i = 0; i < numEntries; i++) {
    final x = i / (numEntries - 1);
    final y = eval(x);
    // Saturate -- this could likely move to a separate function.
    var output = y * 65535.0 + 0.5;
    if (output > 65535.0) {
      output = 65535.0;
    }
    if (output < 0.0) {
      output = 0.0;
    }
    table[i] = output.floor();
  }
  return table;
}

/// qcms `build_sRGB_gamma_table` (taken from lcms: Build_sRGBGamma()).
Uint16List buildSrgbGammaTable(int numEntries) {
  const gamma = 2.4;
  const a = 1.0 / 1.055;
  const b = 0.055 / 1.055;
  const c = 1.0 / 12.92;
  const d = 0.04045;
  return _buildTrcTable(numEntries, (x) {
    // IEC 61966-2.1 (sRGB)
    // Y = (aX + b)^Gamma | X >= d
    // Y = cX             | X < d
    if (x >= d) {
      final e = a * x + b;
      return e > 0 ? math.pow(e, gamma).toDouble() : 0.0;
    }
    return c * x;
  });
}

/// Builds the 256 entries input table of a curve, mapping a u8 device value
/// to a linear `[0, 1]` value (qcms `build_input_gamma_table`).
Float32List buildInputGammaTable(IccCurve curve) {
  final out = Float32List(256);
  switch (curve) {
    case IccParametricCurve():
      for (var i = 0; i < 256; i++) {
        out[i] = clampFloat(curve.eval(i / 255.0));
      }
    case IccSampledCurve(table: final data) when data.isEmpty:
      for (var i = 0; i < 256; i++) {
        out[i] = i / 255.0;
      }
    case IccSampledCurve(table: final data) when data.length == 1:
      final gamma = curve.gamma;
      for (var i = 0; i < 256; i++) {
        out[i] = math.pow(i / 255.0, gamma).toDouble();
      }
    case IccSampledCurve(table: final data):
      for (var i = 0; i < 256; i++) {
        out[i] = lutInterpLinear(i / 255.0, data);
      }
  }
  return out;
}

/// Builds the inverse (linear to device) table of a curve, used for the
/// output side of a transform (qcms `build_output_lut`).
Uint16List buildOutputLut(IccCurve curve) {
  switch (curve) {
    case IccParametricCurve():
      final gammaTable = Uint16List(256);
      for (var i = 0; i < 256; i++) {
        gammaTable[i] = (clampFloat(curve.eval(i / 255.0)) * 65535).truncate();
      }
      return invertLut(gammaTable, 256);
    case IccSampledCurve(:final table) when table.isEmpty:
      return _buildTrcTable(4096, (x) => x);
    case IccSampledCurve(:final table) when table.length == 1:
      final gamma = 1 / curve.gamma;
      return _buildTrcTable(4096, (x) => math.pow(x, gamma).toDouble());
    case IccSampledCurve(:final table):
      // XXX: the choice of a minimum of 256 here is not backed by any theory,
      // measurement or data, however it is what lcms uses.
      return invertLut(table, math.max(table.length, 256));
  }
}

/// qcms `lut_interp_linear_precache_output`.
int _lutInterpLinearPrecacheOutput(int inputValue, Uint16List table) {
  // Start scaling input_value to the length of the array:
  // PRECACHE_OUTPUT_MAX*(length-1).
  // We'll divide out the PRECACHE_OUTPUT_MAX next.
  var value = inputValue * (table.length - 1);
  // equivalent to (value + PRECACHE_OUTPUT_MAX) / PRECACHE_OUTPUT_MAX
  final upper = (value + precacheOutputMax - 1) ~/ precacheOutputMax;
  // equivalent to floor(value / PRECACHE_OUTPUT_MAX)
  final lower = value ~/ precacheOutputMax;
  // interp is the distance from upper to value scaled to
  // 0..PRECACHE_OUTPUT_MAX
  final interp = value % precacheOutputMax;
  // the table values range from 0 to 65535
  value = table[upper] * interp + table[lower] * (precacheOutputMax - interp);
  // round and scale
  value += precacheOutputMax * 65535 ~/ 255 ~/ 2;
  value ~/= precacheOutputMax * 65535 ~/ 255; // scale to 0..255
  return value;
}

/// Precomputes the output table mapping `linear * PRECACHE_OUTPUT_MAX` to a
/// u8 device value (qcms `compute_precache`).
Uint8List computePrecache(IccCurve curve) {
  final output = Uint8List(precacheOutputSize);
  final Uint16List inverted;
  switch (curve) {
    case IccSampledCurve(:final table) when table.isEmpty:
      for (var v = 0; v < precacheOutputSize; v++) {
        output[v] = (v * 255 / precacheOutputMax).round();
      }
      return output;
    case IccSampledCurve(:final table) when table.length == 1:
      final gamma = 1 / curve.gamma;
      for (var v = 0; v < precacheOutputSize; v++) {
        output[v] = clampU8(
          math.pow(v / precacheOutputMax, gamma).toDouble() * 255,
        );
      }
      return output;
    case IccSampledCurve(:final table):
      inverted = invertLut(table, math.max(table.length, 256));
    case IccParametricCurve():
      inverted = buildOutputLut(curve);
  }
  for (var v = 0; v < precacheOutputSize; v++) {
    output[v] = _lutInterpLinearPrecacheOutput(v, inverted);
  }
  return output;
}
