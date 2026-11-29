// qcms
// Copyright (C) 2009-2024 Mozilla Corporation
// Copyright (C) 1998-2007 Marti Maria
// MIT License, see the LICENSE_QCMS file in this directory.
//
// Ported to Dart, 2026. Pure Dart re-implementation of the parts of the qcms
// crate (https://github.com/FirefoxGraphics/qcms, `iccread.rs`) used by
// pdf.js; it replaces the `qcms_bg.wasm` module of upstream pdf.js.

import 'dart:math' as math;
import 'dart:typed_data';

/// Error raised while reading an invalid or unsupported ICC profile (the
/// equivalent of qcms' `invalid_source`, which makes the profile unusable).
class IccProfileException implements Exception {
  IccProfileException(this.message);

  final String message;

  @override
  String toString() => 'IccProfileException: $message';
}

// Profile/device class signatures.
const int displayDeviceProfile = 0x6d6e7472; // 'mntr'
const int inputDeviceProfile = 0x73636e72; // 'scnr'
const int outputDeviceProfile = 0x70727472; // 'prtr'
const int colorSpaceProfile = 0x73706163; // 'spac'
const int abstractProfile = 0x61627374; // 'abst'
const int deviceLinkProfile = 0x6c696e6b; // 'link'
const int namedColorProfile = 0x6e6d636c; // 'nmcl'

// Color space signatures.
const int rgbSignature = 0x52474220; // 'RGB '
const int graySignature = 0x47524159; // 'GRAY'
const int cmykSignature = 0x434d594b; // 'CMYK'
const int xyzSignature = 0x58595a20; // 'XYZ '
const int labSignature = 0x4c616220; // 'Lab '

// Tag signatures.
const int tagA2B0 = 0x41324230; // 'A2B0'
const int tagA2B1 = 0x41324231; // 'A2B1'
const int tagA2B2 = 0x41324232; // 'A2B2'
const int tagB2A0 = 0x42324130; // 'B2A0'
const int tagRXYZ = 0x7258595a; // 'rXYZ'
const int tagGXYZ = 0x6758595a; // 'gXYZ'
const int tagBXYZ = 0x6258595a; // 'bXYZ'
const int tagRTRC = 0x72545243; // 'rTRC'
const int tagGTRC = 0x67545243; // 'gTRC'
const int tagBTRC = 0x62545243; // 'bTRC'
const int tagKTRC = 0x6b545243; // 'kTRC'
const int tagWtpt = 0x77747074; // 'wtpt'
const int tagChad = 0x63686164; // 'chad'

// Tag type signatures.
const int xyzType = 0x58595a20; // 'XYZ '
const int curveType = 0x63757276; // 'curv'
const int parametricCurveType = 0x70617261; // 'para'
const int lut16Type = 0x6d667432; // 'mft2'
const int lut8Type = 0x6d667431; // 'mft1'
const int lutMabType = 0x6d414220; // 'mAB '
const int lutMbaType = 0x6d424120; // 'mBA '
const int s15Fixed16ArrayType = 0x73663332; // 'sf32'

/// ICC rendering intents (header field and qcms `Intent`).
const int intentPerceptual = 0;
const int intentRelativeColorimetric = 1;
const int intentSaturation = 2;
const int intentAbsoluteColorimetric = 3;

// Limits used by qcms to reject insane profiles.
const int maxProfileSize = 1024 * 1024 * 4;
const int maxTagCount = 1024;
const int maxCurveEntries = 40000;
const int maxLutSize = 500000; // arbitrary
const int maxChannels = 10;

/// A CIE XYZ value.
class IccXyz {
  const IccXyz(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;

  @override
  String toString() => 'IccXyz($x, $y, $z)';
}

/// The D50 illuminant of the profile connection space, as used by qcms and
/// lcms.
const IccXyz d50Xyz = IccXyz(0.9642, 1.0, 0.8249);

/// A tone reproduction curve: either a `curv` (identity, gamma or sampled
/// table) or a `para` (parametric function, types 0-4) element.
sealed class IccCurve {
  const IccCurve();

  /// Evaluates the curve for [x] in `[0, 1]`.
  double eval(double x);
}

/// `curv` element: `table.length == 0` is the identity, `1` is a pure gamma
/// (u8Fixed8 encoded) and anything else a sampled curve (u16 values).
final class IccSampledCurve extends IccCurve {
  IccSampledCurve(this.table);

  final Uint16List table;

  bool get isIdentity => table.isEmpty;

  bool get isGamma => table.length == 1;

  /// The gamma of a one-entry curve (u8Fixed8Number).
  double get gamma => table[0] / 256.0;

  @override
  double eval(double x) {
    if (table.isEmpty) {
      return x;
    }
    if (table.length == 1) {
      return _pow(x, gamma);
    }
    return lutInterpLinear(x, table);
  }
}

/// `para` element, with its parameters (`g, a, b, c, d, e, f` depending on the
/// function type).
final class IccParametricCurve extends IccCurve {
  IccParametricCurve(this.functionType, List<double> params)
      : params = Float32List.fromList(params) {
    final g = this.params[0];
    // Convert from the variable number of parameters contained in profiles
    // to a unified representation (qcms `Param::new`).
    switch (this.params.length) {
      case 1:
        _p = <double>[g, 1, 0, 1, 0, 0, 0];
      case 3:
        final a = this.params[1], b = this.params[2];
        _p = <double>[g, a, b, 0, f32(-b / a), 0, 0];
      case 4:
        final a = this.params[1], b = this.params[2], c = this.params[3];
        _p = <double>[g, a, b, 0, f32(-b / a), c, c];
      case 5:
        _p = <double>[
          g,
          this.params[1],
          this.params[2],
          this.params[3],
          this.params[4],
          0,
          0,
        ];
      default:
        _p = <double>[
          g,
          this.params[1],
          this.params[2],
          this.params[3],
          this.params[4],
          this.params[5],
          this.params[6],
        ];
    }
  }

  final int functionType;
  final Float32List params;
  late final List<double> _p;

  @override
  double eval(double x) {
    final p = _p;
    // Y = c * X + f            | X < d
    // Y = (a * X + b) ^ g + e  | X >= d
    // Evaluated in single precision, like qcms.
    x = f32(x);
    if (x < p[4]) {
      return f32(f32(p[3] * x) + p[6]);
    }
    return f32(f32(_pow(f32(f32(p[1] * x) + p[2]), p[0])) + p[5]);
  }
}

final Float32List _f32Buf = Float32List(1);

/// Rounds [v] to single precision (qcms computes with `f32` values).
double f32(double v) {
  _f32Buf[0] = v;
  return _f32Buf[0];
}

// powf() of a negative base yields NaN, which qcms' clamp turns into 0.
double _pow(double base, double exponent) =>
    math.pow(base, exponent).toDouble();

/// Linear interpolation of a u16 table at [value] in `[0, 1]`, scaled to
/// `[0, 1]` (qcms `lut_interp_linear`).
double lutInterpLinear(double value, Uint16List table) {
  var inputValue = value * (table.length - 1);
  if (inputValue < 0) {
    inputValue = 0;
  } else if (inputValue > table.length - 1) {
    inputValue = (table.length - 1).toDouble();
  }
  final upper = inputValue.ceil();
  final lower = inputValue.floor();
  final v = table[upper] * (1.0 - (upper - inputValue)) +
      table[lower] * (upper - inputValue);
  return v * (1.0 / 65535.0);
}

/// Linear interpolation of a normalized float table at [value] in `[0, 1]`
/// (qcms `lut_interp_linear_float`).
double lutInterpLinearFloat(double value, Float32List table) {
  if (!(value > 0)) {
    value = 0;
  } else if (value > 1) {
    value = 1;
  }
  value = value * (table.length - 1);
  final upper = value.ceil();
  final lower = value.floor();
  return table[upper] * (1.0 - (upper - value)) +
      table[lower] * (upper - value);
}

/// A `lut8Type` (`mft1`) or `lut16Type` (`mft2`) tag.
class IccLut {
  IccLut({
    required this.type,
    required this.inputChannels,
    required this.outputChannels,
    required this.gridPoints,
    required this.matrix,
    required this.inputTableEntries,
    required this.outputTableEntries,
    required this.inputTables,
    required this.clutTable,
    required this.outputTables,
  });

  /// [lut8Type] or [lut16Type].
  final int type;
  final int inputChannels;
  final int outputChannels;
  final int gridPoints;

  /// The 3x3 matrix `e00..e22` (only used when the input space is XYZ).
  final Float32List matrix;
  final int inputTableEntries;
  final int outputTableEntries;

  /// Normalized input curves, `inputTableEntries` values per channel.
  final List<Float32List> inputTables;

  /// Normalized CLUT, `gridPoints ^ inputChannels * outputChannels` values,
  /// first input channel varying slowest.
  final Float32List clutTable;

  /// Normalized output curves, `outputTableEntries` values per channel.
  final List<Float32List> outputTables;
}

/// A `lutAtoBType` (`mAB `) or `lutBtoAType` (`mBA `) tag.
class IccLutMab {
  IccLutMab({
    required this.reversed,
    required this.inputChannels,
    required this.outputChannels,
    required this.aCurves,
    required this.bCurves,
    required this.mCurves,
    required this.matrix,
    required this.gridPoints,
    required this.clutTable,
  });

  /// `true` for a `mBA ` tag (elements are applied in reverse order:
  /// B curves, matrix, M curves, CLUT, A curves).
  final bool reversed;
  final int inputChannels;
  final int outputChannels;

  /// The "A" curves (one per CLUT input channel), or `null`.
  final List<IccCurve>? aCurves;

  /// The "B" curves (required).
  final List<IccCurve> bCurves;

  /// The "M" curves, or `null`.
  final List<IccCurve>? mCurves;

  /// The 3x4 matrix `e00 e01 e02 e10 e11 e12 e20 e21 e22 e03 e13 e23`, or
  /// `null`.
  final Float32List? matrix;

  /// The number of grid points for each CLUT input dimension (empty when
  /// there is no CLUT).
  final List<int> gridPoints;

  /// Normalized CLUT values (first input channel varying slowest), or `null`.
  final Float32List? clutTable;
}

/// An "AToB" transform: either a [IccLut] or a [IccLutMab].
class IccAToB {
  IccAToB.lut(IccLut this.lut) : mab = null;

  IccAToB.mab(IccLutMab this.mab) : lut = null;

  final IccLut? lut;
  final IccLutMab? mab;

  int get inputChannels => lut?.inputChannels ?? mab!.inputChannels;

  int get outputChannels => lut?.outputChannels ?? mab!.outputChannels;
}

class _TagEntry {
  const _TagEntry(this.signature, this.offset, this.size);

  final int signature;
  final int offset;
  final int size;
}

class _MemSource {
  _MemSource(this.buf);

  final Uint8List buf;

  void _check(int offset, int length) {
    if (offset < 0 || offset + length > buf.length) {
      throw IccProfileException('Invalid offset');
    }
  }

  int u8(int offset) {
    _check(offset, 1);
    return buf[offset];
  }

  int u16(int offset) {
    _check(offset, 2);
    return (buf[offset] << 8) | buf[offset + 1];
  }

  int u32(int offset) {
    _check(offset, 4);
    // No `<< 24`, which would give a negative number when compiled to
    // JavaScript.
    return buf[offset] * 0x1000000 +
        ((buf[offset + 1] << 16) | (buf[offset + 2] << 8) | buf[offset + 3]);
  }

  int s32(int offset) => u32(offset).toSigned(32);

  /// Reads a s15Fixed16Number as a float.
  double s15Fixed16(int offset) => s32(offset) / 65536.0;
}

/// An ICC profile (v2 or v4), as read by qcms.
class IccProfile {
  IccProfile._(this.data);

  /// Parses [mem]; throws an [IccProfileException] when the profile is
  /// invalid or unsupported (qcms `Profile::new_from_slice` returning
  /// `None`).
  factory IccProfile.fromBytes(Uint8List mem) {
    if (mem.length < 4) {
      throw IccProfileException('Invalid ICC profile size');
    }
    final length = _MemSource(mem).u32(0);
    if (length > mem.length) {
      throw IccProfileException('Invalid ICC profile size');
    }
    // Shrink the area that we can read if appropriate.
    final buf = Uint8List.sublistView(mem, 0, length);
    // Ensure that the profile size is sane so it's easier to reason about.
    if (buf.length <= 64 || buf.length >= maxProfileSize) {
      throw IccProfileException('Invalid ICC profile size');
    }
    final profile = IccProfile._(buf);
    profile._read(_MemSource(buf));
    return profile;
  }

  /// The profile bytes (limited to the size declared in the header).
  final Uint8List data;

  late final int majorVersion;
  late final int minorVersion;
  late final int classType;
  late final int renderingIntent;
  late final int colorSpace;
  late final int pcs;

  final Map<int, _TagEntry> _tags = <int, _TagEntry>{};

  IccXyz? redColorant;
  IccXyz? greenColorant;
  IccXyz? blueColorant;
  IccCurve? redTrc;
  IccCurve? greenTrc;
  IccCurve? blueTrc;
  IccCurve? grayTrc;

  /// Media white point (`wtpt`), if present.
  IccXyz? whitePoint;

  /// Chromatic adaptation matrix (`chad`, row major), if present.
  Float32List? chromaticAdaptation;

  /// AToB transforms indexed by rendering intent (`A2B0`, `A2B1`, `A2B2`).
  final Map<int, IccAToB> aToB = <int, IccAToB>{};

  /// The perceptual `B2A0` tag when it is a `lutBtoAType` (`mBA `). It is
  /// only informative: the destination of the transforms is always the
  /// built-in sRGB profile, so no BToA transform is ever evaluated.
  IccLutMab? bToA0;

  /// Number of device channels of the profile color space.
  int get channels => switch (colorSpace) {
        graySignature => 1,
        cmykSignature => 4,
        _ => 3,
      };

  /// Whether the profile has the tags of a three-component matrix/TRC
  /// profile.
  bool get hasMatrixShaper =>
      redColorant != null &&
      greenColorant != null &&
      blueColorant != null &&
      redTrc != null &&
      greenTrc != null &&
      blueTrc != null;

  bool hasTag(int signature) => _tags.containsKey(signature);

  void _read(_MemSource src) {
    majorVersion = src.u8(8);
    minorVersion = src.u8(9) >> 4;

    classType = src.u32(12);
    switch (classType) {
      case displayDeviceProfile:
      case inputDeviceProfile:
      case outputDeviceProfile:
      case colorSpaceProfile:
        break;
      default:
        throw IccProfileException('Invalid Profile/Device Class signature');
    }

    renderingIntent = src.u32(64);
    if (renderingIntent > intentAbsoluteColorimetric) {
      throw IccProfileException('unknown rendering intent');
    }

    colorSpace = src.u32(16);
    switch (colorSpace) {
      case rgbSignature:
      case graySignature:
      case cmykSignature:
        break;
      default:
        throw IccProfileException('Unsupported colorspace');
    }

    pcs = src.u32(20);
    if (pcs != xyzSignature && pcs != labSignature) {
      throw IccProfileException('Unsupported pcs');
    }

    _readTagTable(src);
    if (_tags.isEmpty) {
      throw IccProfileException('Empty tag table');
    }

    final chad = _tags[tagChad];
    if (chad != null) {
      chromaticAdaptation = _readS15Fixed16Array(src, chad);
    }
    final wtpt = _tags[tagWtpt];
    if (wtpt != null) {
      try {
        whitePoint = _readXyz(src, wtpt);
      } on IccProfileException {
        // The white point is only needed by the absolute colorimetric intent.
        whitePoint = null;
      }
    }

    switch (colorSpace) {
      case rgbSignature:
        _readAToB(src);
        if (hasTag(tagRXYZ) || aToB.isEmpty) {
          redColorant = _readTagXyz(src, tagRXYZ);
          greenColorant = _readTagXyz(src, tagGXYZ);
          blueColorant = _readTagXyz(src, tagBXYZ);
        }
        if (hasTag(tagRTRC) || aToB.isEmpty) {
          redTrc = _readTagCurve(src, tagRTRC);
          greenTrc = _readTagCurve(src, tagGTRC);
          blueTrc = _readTagCurve(src, tagBTRC);
        }
      case graySignature:
        grayTrc = _readTagCurve(src, tagKTRC);
      case cmykSignature:
        _readAToB(src);
    }
    final b2a0 = _tags[tagB2A0];
    if (b2a0 != null && colorSpace != graySignature) {
      try {
        if (src.u32(b2a0.offset) == lutMbaType) {
          bToA0 = _readLutMab(src, b2a0);
        }
      } on IccProfileException {
        // Not needed by the transforms.
      }
    }
  }

  void _readTagTable(_MemSource src) {
    final count = src.u32(128);
    if (count > maxTagCount) {
      throw IccProfileException('max number of tags exceeded');
    }
    for (var i = 0; i < count; i++) {
      final pos = 128 + 4 + 12 * i;
      final signature = src.u32(pos);
      final offset = src.u32(pos + 4);
      final size = src.u32(pos + 8);
      // The first tag with a given signature wins.
      _tags.putIfAbsent(signature, () => _TagEntry(signature, offset, size));
    }
  }

  void _readAToB(_MemSource src) {
    // qcms only reads A2B0; the other intents are an extension used when a
    // non-perceptual intent is requested.
    for (final (intent, signature) in const [
      (intentPerceptual, tagA2B0),
      (intentRelativeColorimetric, tagA2B1),
      (intentSaturation, tagA2B2),
    ]) {
      final tag = _tags[signature];
      if (tag == null) {
        continue;
      }
      final IccAToB lut;
      try {
        final type = src.u32(tag.offset);
        if (type == lut8Type || type == lut16Type) {
          lut = IccAToB.lut(_readLut(src, tag));
        } else if (type == lutMabType) {
          lut = IccAToB.mab(_readLutMab(src, tag));
        } else {
          continue;
        }
      } on IccProfileException {
        if (intent == intentPerceptual) {
          rethrow;
        }
        continue;
      }
      aToB[intent] = lut;
    }
  }

  IccXyz _readTagXyz(_MemSource src, int signature) {
    final tag = _tags[signature];
    if (tag == null) {
      throw IccProfileException('missing xyztag');
    }
    return _readXyz(src, tag);
  }

  IccXyz _readXyz(_MemSource src, _TagEntry tag) {
    final offset = tag.offset;
    if (src.u32(offset) != xyzType) {
      throw IccProfileException('unexpected type, expected XYZ');
    }
    return IccXyz(
      src.s15Fixed16(offset + 8),
      src.s15Fixed16(offset + 12),
      src.s15Fixed16(offset + 16),
    );
  }

  Float32List? _readS15Fixed16Array(_MemSource src, _TagEntry tag) {
    try {
      if (src.u32(tag.offset) != s15Fixed16ArrayType || tag.size < 8 + 36) {
        return null;
      }
      return Float32List.fromList([
        for (var i = 0; i < 9; i++) src.s15Fixed16(tag.offset + 8 + i * 4),
      ]);
    } on IccProfileException {
      return null;
    }
  }

  IccCurve _readTagCurve(_MemSource src, int signature) {
    final tag = _tags[signature];
    if (tag == null) {
      throw IccProfileException('missing curvetag');
    }
    return _readCurve(src, tag.offset).$1;
  }

  /// Reads a `curv`/`para` element at [offset]; returns it with its length.
  static (IccCurve, int) _readCurve(_MemSource src, int offset) {
    const parametricParamCount = [1, 3, 4, 5, 7];
    final type = src.u32(offset);
    if (type == curveType) {
      final count = src.u32(offset + 8);
      // XXX: this should probably be bigger.
      if (count > maxCurveEntries) {
        throw IccProfileException('curve size too large');
      }
      final table = Uint16List(count);
      for (var i = 0; i < count; i++) {
        table[i] = src.u16(offset + 12 + i * 2);
      }
      return (IccSampledCurve(table), 12 + count * 2);
    }
    if (type == parametricCurveType) {
      final functionType = src.u16(offset + 8);
      if (functionType > 4) {
        throw IccProfileException('parametric function type not supported.');
      }
      final n = parametricParamCount[functionType];
      final params = <double>[
        for (var i = 0; i < n; i++) src.s15Fixed16(offset + 12 + i * 4),
      ];
      if (n > 1 && params[1] == 0) {
        // `d = -b / a` would be infinite.
        throw IccProfileException('invalid parametric curve');
      }
      return (IccParametricCurve(functionType, params), 12 + n * 4);
    }
    throw IccProfileException('unexpected type, expected CURV or PARA');
  }

  static IccLut _readLut(_MemSource src, _TagEntry tag) {
    final offset = tag.offset;
    final type = src.u32(offset);
    final inChan = src.u8(offset + 8);
    final outChan = src.u8(offset + 9);
    if (!(inChan == 3 || inChan == 4) || outChan != 3) {
      throw IccProfileException('CLUT only supports RGB and CMYK');
    }
    final gridPoints = src.u8(offset + 10);
    var clutSize = 1;
    for (var i = 0; i < inChan; i++) {
      clutSize *= gridPoints;
    }
    if (clutSize > maxLutSize) {
      throw IccProfileException('CLUT too large');
    }
    if (clutSize <= 0 || gridPoints < 2) {
      throw IccProfileException('CLUT must not be empty.');
    }

    final int numInputTableEntries, numOutputTableEntries, entrySize;
    final int inputOffset;
    if (type == lut8Type) {
      numInputTableEntries = 256;
      numOutputTableEntries = 256;
      entrySize = 1;
      inputOffset = 48;
    } else {
      numInputTableEntries = src.u16(offset + 48);
      numOutputTableEntries = src.u16(offset + 50);
      if (numInputTableEntries < 2 ||
          numInputTableEntries > 4096 ||
          numOutputTableEntries < 2 ||
          numOutputTableEntries > 4096) {
        throw IccProfileException('Bad table entries');
      }
      entrySize = 2;
      inputOffset = 52;
    }

    final matrix = Float32List(9);
    for (var i = 0; i < 9; i++) {
      matrix[i] = src.s15Fixed16(offset + 12 + i * 4);
    }

    final clutOffset =
        offset + inputOffset + numInputTableEntries * inChan * entrySize;
    final outputOffset = clutOffset + clutSize * outChan * entrySize;
    final end = outputOffset + numOutputTableEntries * outChan * entrySize;
    if (end > src.buf.length) {
      throw IccProfileException('Lut tag too small');
    }

    double read(int pos) =>
        entrySize == 1 ? src.buf[pos] / 255.0 : src.u16(pos) / 65535.0;

    final inputTables = <Float32List>[
      for (var c = 0; c < inChan; c++)
        Float32List.fromList([
          for (var i = 0; i < numInputTableEntries; i++)
            read(offset +
                inputOffset +
                (c * numInputTableEntries + i) * entrySize),
        ]),
    ];
    final clutTable = Float32List(clutSize * outChan);
    for (var i = 0; i < clutTable.length; i++) {
      clutTable[i] = read(clutOffset + i * entrySize);
    }
    final outputTables = <Float32List>[
      for (var c = 0; c < outChan; c++)
        Float32List.fromList([
          for (var i = 0; i < numOutputTableEntries; i++)
            read(outputOffset + (c * numOutputTableEntries + i) * entrySize),
        ]),
    ];
    return IccLut(
      type: type,
      inputChannels: inChan,
      outputChannels: outChan,
      gridPoints: gridPoints,
      matrix: matrix,
      inputTableEntries: numInputTableEntries,
      outputTableEntries: numOutputTableEntries,
      inputTables: inputTables,
      clutTable: clutTable,
      outputTables: outputTables,
    );
  }

  static List<IccCurve> _readNestedCurves(
    _MemSource src,
    int offset,
    int count,
  ) {
    final curves = <IccCurve>[];
    for (var i = 0; i < count; i++) {
      final (curve, length) = _readCurve(src, offset);
      curves.add(curve);
      offset += (length + 3) & ~3;
    }
    return curves;
  }

  static IccLutMab _readLutMab(_MemSource src, _TagEntry tag) {
    final offset = tag.offset;
    final type = src.u32(offset);
    final reversed = type == lutMbaType;
    final inChan = src.u8(offset + 8);
    final outChan = src.u8(offset + 9);
    // We only allow 10 channels so this check is enough.
    if (inChan == 0 ||
        outChan == 0 ||
        inChan > maxChannels ||
        outChan > maxChannels) {
      throw IccProfileException('too many channels');
    }

    var bCurveOffset = src.u32(offset + 12);
    var matrixOffset = src.u32(offset + 16);
    var mCurveOffset = src.u32(offset + 20);
    var clutOffset = src.u32(offset + 24);
    var aCurveOffset = src.u32(offset + 28);

    // Convert offsets relative to the tag to relative to the profile,
    // preserving zero for optional fields.
    if (bCurveOffset != 0) bCurveOffset += offset;
    if (matrixOffset != 0) matrixOffset += offset;
    if (mCurveOffset != 0) mCurveOffset += offset;
    if (clutOffset != 0) clutOffset += offset;
    if (aCurveOffset != 0) aCurveOffset += offset;

    // The CLUT always goes from the input to the output channels: in a
    // lutAtoB the A curves are on the input side and the M and B curves on
    // the output side, a lutBtoA is the other way around.
    final clutIn = inChan;
    final clutOut = outChan;
    final aChannels = reversed ? outChan : inChan;
    final bmChannels = reversed ? inChan : outChan;

    final gridPoints = <int>[];
    Float32List? clutTable;
    if (clutOffset != 0) {
      var clutSize = 1;
      for (var i = 0; i < clutIn; i++) {
        final points = src.u8(clutOffset + i);
        gridPoints.add(points);
        clutSize *= points;
        if (clutSize == 0) {
          throw IccProfileException('bad clut_size');
        }
      }
      if (clutSize > maxLutSize) {
        throw IccProfileException('CLUT too large');
      }
      final precision = src.u8(clutOffset + 16);
      final values = clutSize * clutOut;
      clutTable = Float32List(values);
      if (precision == 1) {
        src._check(clutOffset + 20, values);
        for (var i = 0; i < values; i++) {
          clutTable[i] = src.buf[clutOffset + 20 + i] / 255.0;
        }
      } else if (precision == 2) {
        src._check(clutOffset + 20, values * 2);
        for (var i = 0; i < values; i++) {
          clutTable[i] = src.u16(clutOffset + 20 + i * 2) / 65535.0;
        }
      } else {
        throw IccProfileException('Invalid clut precision');
      }
    }

    Float32List? matrix;
    if (matrixOffset != 0) {
      if (bmChannels != 3) {
        throw IccProfileException('matrix requires three channels');
      }
      matrix = Float32List(12);
      for (var i = 0; i < 12; i++) {
        matrix[i] = src.s15Fixed16(matrixOffset + i * 4);
      }
    }

    final aCurves = aCurveOffset != 0
        ? _readNestedCurves(src, aCurveOffset, aChannels)
        : null;
    if (bCurveOffset == 0) {
      throw IccProfileException('B curves required');
    }
    final bCurves = _readNestedCurves(src, bCurveOffset, bmChannels);
    final mCurves = mCurveOffset != 0
        ? _readNestedCurves(src, mCurveOffset, bmChannels)
        : null;

    if (clutTable == null && clutIn != clutOut) {
      throw IccProfileException('channel count mismatch without CLUT');
    }
    if ((aCurves == null) != (clutTable == null)) {
      throw IccProfileException('A curves and CLUT must be used together');
    }
    if ((mCurves == null) != (matrix == null)) {
      throw IccProfileException('M curves and matrix must be used together');
    }

    return IccLutMab(
      reversed: reversed,
      inputChannels: inChan,
      outputChannels: outChan,
      aCurves: aCurves,
      bCurves: bCurves,
      mCurves: mCurves,
      matrix: matrix,
      gridPoints: gridPoints,
      clutTable: clutTable,
    );
  }
}
