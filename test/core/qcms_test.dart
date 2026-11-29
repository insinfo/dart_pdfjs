// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
//
// Tests of the pure Dart qcms port (`lib/src/core/qcms/`). The expected
// values marked "qcms" were computed with the upstream qcms wasm module
// (`external/qcms/qcms_bg.wasm`) from the same profiles.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/qcms/cgats001_compat_profile.dart';
import 'package:dart_pdfjs/src/core/qcms/iccread.dart';
import 'package:dart_pdfjs/src/core/qcms/qcms.dart';
import 'package:test/test.dart';

import 'qcms_profile_builder.dart';

const _rgbInputs = <List<int>>[
  [0, 0, 0],
  [255, 255, 255],
  [255, 0, 0],
  [0, 255, 0],
  [0, 0, 255],
  [128, 128, 128],
  [200, 100, 50],
  [10, 20, 30],
  [64, 192, 128],
];

const _grayInputs = <int>[0, 1, 5, 64, 128, 200, 255];

const _cmykInputs = <List<int>>[
  [0, 0, 0, 0],
  [255, 0, 0, 0],
  [0, 255, 0, 0],
  [0, 0, 255, 0],
  [0, 0, 0, 255],
  [255, 255, 255, 255],
  [50, 100, 150, 20],
  [128, 128, 128, 128],
  [10, 200, 30, 0],
];

QcmsTransform _transform(
  Uint8List profile,
  QcmsDataType type, [
  QcmsIntent intent = QcmsIntent.perceptual,
]) {
  final transform = QcmsTransform.fromMemory(profile, type, intent);
  expect(transform, isNotNull, reason: 'the profile must be usable');
  return transform!;
}

List<List<int>> _convertAll(QcmsTransform t, List<List<int>> inputs) {
  final src = Uint8List.fromList(inputs.expand((e) => e).toList());
  final dest = Uint8List(inputs.length * 3);
  t.convertArray(src, 0, inputs.length, dest, 0);
  return [
    for (var i = 0; i < inputs.length; i++) dest.sublist(i * 3, i * 3 + 3),
  ];
}

/// Checks that [actual] matches [expected] within [tolerance].
void _expectColors(
  List<List<int>> actual,
  List<List<int>> expected, {
  int tolerance = 1,
}) {
  expect(actual, hasLength(expected.length));
  final mismatches = <String>[];
  for (var i = 0; i < expected.length; i++) {
    for (var c = 0; c < 3; c++) {
      if ((actual[i][c] - expected[i][c]).abs() > tolerance) {
        mismatches.add('#$i: ${actual[i]} != ${expected[i]}');
        break;
      }
    }
  }
  expect(mismatches, isEmpty);
}

List<List<int>> _gray(List<int> values) => [
      for (final v in values) [v, v, v],
    ];

/// Builds a CLUT by evaluating [f] on a regular grid (first input varying
/// slowest), with u16 (or u8) values.
List<int> _clut(
  List<int> grid,
  List<double> Function(List<double>) f, {
  int precision = 2,
}) {
  final out = <int>[];
  final n = grid.length;
  final index = List<int>.filled(n, 0);
  final total = grid.fold<int>(1, (a, b) => a * b);
  for (var s = 0; s < total; s++) {
    var rest = s;
    for (var i = n - 1; i >= 0; i--) {
      index[i] = rest % grid[i];
      rest ~/= grid[i];
    }
    final v = [for (var i = 0; i < n; i++) index[i] / (grid[i] - 1)];
    for (final o in f(v)) {
      final clamped = o.clamp(0.0, 1.0);
      out.add(
          precision == 2 ? (clamped * 65535).round() : (clamped * 255).round());
    }
  }
  return out;
}

List<double> _rgbLab(List<double> v) {
  final r = v[0], g = v[1], b = v[2];
  return [
    0.2 * r + 0.7 * g + 0.1 * b,
    (128 + (r - g) * 70) / 255,
    (128 + (g - b) * 70) / 255,
  ];
}

List<double> _cmykLab(List<double> v) {
  final c = v[0], m = v[1], y = v[2], k = v[3];
  return [
    (1 - 0.45 * c - 0.35 * m - 0.1 * y) * (1 - 0.9 * k),
    (128 + (m - c) * 60 * (1 - k)) / 255,
    (128 + (y - c * 0.3 - m * 0.2) * 70 * (1 - k)) / 255,
  ];
}

List<int> _identityTable(int n) => [
      for (var i = 0; i < n; i++) (i * 65535 / (n - 1)).round(),
    ];

List<int> _gammaTable(int n, double gamma) => [
      for (var i = 0; i < n; i++)
        (math.pow(i / (n - 1), gamma) * 65535).round(),
    ];

const double _xyzScale = 1 / 1.999969482421875;

Uint8List _cmykLut16Profile() => buildIccProfile(
      colorSpace: 'CMYK',
      pcs: 'Lab ',
      deviceClass: 'prtr',
      tags: {
        'A2B0': lut16Tag(
          inputChannels: 4,
          outputChannels: 3,
          gridPoints: 3,
          inputTables: [
            _identityTable(16),
            _identityTable(16),
            _gammaTable(16, 1.2),
            _identityTable(16),
          ],
          clut: _clut([3, 3, 3, 3], _cmykLab),
          outputTables: List.generate(3, (_) => _identityTable(2)),
        ),
      },
    );

void main() {
  group('ICC profile parsing', () {
    test('reads the header and the matrix/TRC tags (v4, para)', () {
      final profile = IccProfile.fromBytes(srgbLikeProfile());
      expect(profile.majorVersion, 4);
      expect(profile.minorVersion, 3);
      expect(profile.classType, displayDeviceProfile);
      expect(profile.colorSpace, rgbSignature);
      expect(profile.pcs, xyzSignature);
      expect(profile.channels, 3);
      expect(profile.hasMatrixShaper, isTrue);
      expect(profile.aToB, isEmpty);
      expect(profile.redColorant!.x, closeTo(0.4358, 1e-4));
      expect(profile.whitePoint!.z, closeTo(0.8249, 1e-4));
      final trc = profile.redTrc!;
      expect(trc, isA<IccParametricCurve>());
      expect((trc as IccParametricCurve).functionType, 3);
      // sRGB transfer function.
      expect(trc.eval(0), 0);
      expect(trc.eval(0.02), closeTo(0.02 / 12.92, 1e-6));
      expect(trc.eval(0.5), closeTo(0.214, 1e-3));
      expect(trc.eval(1), closeTo(1, 1e-4));
    });

    test('evaluates curv elements (identity, gamma, table)', () {
      IccCurve read(Uint8List trc) =>
          IccProfile.fromBytes(grayProfile(trc)).grayTrc!;

      final identity = read(curvTable([]));
      expect(identity.eval(0.3), 0.3);
      final gamma = read(curvGamma(2.2)) as IccSampledCurve;
      expect(gamma.isGamma, isTrue);
      expect(gamma.gamma, closeTo(2.2, 1 / 256));
      expect(gamma.eval(0.5), closeTo(math.pow(0.5, 2.2), 1e-3));
      final table = read(curvTable([0, 16384, 65535]));
      expect(table.eval(0.25), closeTo(0.125, 1e-4));
      expect(table.eval(0.75), closeTo(0.625, 1e-4));
    });

    test('evaluates the parametric curve types 0-4', () {
      double eval(int type, List<double> params, double x) =>
          IccProfile.fromBytes(grayProfile(paraCurve(type, params)))
              .grayTrc!
              .eval(x);

      expect(eval(0, [2.0], 0.5), closeTo(0.25, 1e-5));
      // Y = (aX + b)^g for X >= -b/a, 0 otherwise.
      expect(eval(1, [1.0, 2.0, -0.5], 0.1), 0);
      expect(eval(1, [1.0, 2.0, -0.5], 0.5), closeTo(0.5, 1e-5));
      // Y = (aX + b)^g + c for X >= -b/a, c otherwise.
      expect(eval(2, [1.0, 2.0, -0.5, 0.25], 0.1), closeTo(0.25, 1e-5));
      expect(eval(2, [1.0, 2.0, -0.5, 0.25], 0.5), closeTo(0.75, 1e-5));
      // Y = (aX + b)^g for X >= d, cX otherwise.
      expect(eval(3, [2.0, 1.0, 0.0, 0.5, 0.25], 0.2), closeTo(0.1, 1e-5));
      expect(eval(3, [2.0, 1.0, 0.0, 0.5, 0.25], 0.5), closeTo(0.25, 1e-5));
      // Y = (aX + b)^g + e for X >= d, cX + f otherwise.
      final p4 = [2.0, 1.0, 0.0, 0.5, 0.25, 0.1, 0.05];
      expect(eval(4, p4, 0.2), closeTo(0.15, 1e-5));
      expect(eval(4, p4, 0.5), closeTo(0.35, 1e-5));
    });

    test('reads lut16, lut8 and lutAtoB tags', () {
      final lut16 = IccProfile.fromBytes(_cmykLut16Profile());
      final a2b0 = lut16.aToB[intentPerceptual]!.lut!;
      expect(a2b0.type, lut16Type);
      expect(a2b0.inputChannels, 4);
      expect(a2b0.outputChannels, 3);
      expect(a2b0.gridPoints, 3);
      expect(a2b0.inputTableEntries, 16);
      expect(a2b0.outputTableEntries, 2);
      expect(a2b0.clutTable, hasLength(81 * 3));
      expect(a2b0.clutTable[0], closeTo(1, 1e-6)); // L* of the paper.

      final lut8 = IccProfile.fromBytes(buildIccProfile(
        colorSpace: 'CMYK',
        pcs: 'Lab ',
        deviceClass: 'prtr',
        tags: {
          'A2B0': lut8Tag(
            inputChannels: 4,
            outputChannels: 3,
            gridPoints: 2,
            inputTables: List.generate(4, (_) => List.generate(256, (i) => i)),
            clut: _clut([2, 2, 2, 2], _cmykLab, precision: 1),
            outputTables: List.generate(3, (_) => List.generate(256, (i) => i)),
          ),
        },
      ));
      expect(lut8.aToB[intentPerceptual]!.lut!.type, lut8Type);
      expect(lut8.aToB[intentPerceptual]!.lut!.inputTableEntries, 256);

      final mab = IccProfile.fromBytes(buildIccProfile(
        colorSpace: 'RGB ',
        pcs: 'Lab ',
        version: 0x04300000,
        tags: {
          'A2B0': lutMabTag(
            inputChannels: 3,
            outputChannels: 3,
            aCurves: [
              curvGamma(1.2),
              curvTable([]),
              paraCurve(0, [0.8])
            ],
            gridPoints: [2, 3, 4],
            clut: _clut([2, 3, 4], _rgbLab),
            mCurves: [curvTable([]), curvTable([]), curvTable([])],
            matrix: [1, 0, 0, 0, 1, 0, 0, 0, 1, 0.1, 0.2, 0.3],
            bCurves: [curvTable([]), curvGamma(1.0), curvTable([])],
          ),
        },
      ));
      final lutAToB = mab.aToB[intentPerceptual]!.mab!;
      expect(lutAToB.reversed, isFalse);
      expect(lutAToB.gridPoints, [2, 3, 4]);
      expect(lutAToB.clutTable, hasLength(24 * 3));
      expect(lutAToB.aCurves, hasLength(3));
      expect(lutAToB.mCurves, hasLength(3));
      expect(lutAToB.bCurves, hasLength(3));
      expect(lutAToB.matrix![9], closeTo(0.1, 1e-4));
      expect(lutAToB.matrix![11], closeTo(0.3, 1e-4));
      // No rXYZ: the matrix/TRC tags are not required with an A2B0 tag.
      expect(mab.hasMatrixShaper, isFalse);
    });

    test('reads lutBtoA tags (mBA)', () {
      final id = curvTable([]);
      final profile = IccProfile.fromBytes(buildIccProfile(
        colorSpace: 'CMYK',
        pcs: 'Lab ',
        deviceClass: 'prtr',
        version: 0x04300000,
        tags: {
          'A2B0': lut16Tag(
            inputChannels: 4,
            outputChannels: 3,
            gridPoints: 2,
            inputTables: List.generate(4, (_) => _identityTable(2)),
            clut: _clut([2, 2, 2, 2], _cmykLab),
            outputTables: List.generate(3, (_) => _identityTable(2)),
          ),
          'B2A0': lutMabTag(
            reversed: true,
            inputChannels: 3,
            outputChannels: 4,
            bCurves: [id, id, id],
            matrix: [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0],
            mCurves: [id, id, id],
            gridPoints: [3, 3, 3],
            clut: _clut([3, 3, 3], (v) => [v[0], v[1], v[2], 0]),
            aCurves: [id, id, id, curvGamma(2)],
          ),
        },
      ));
      final bToA = profile.bToA0!;
      expect(bToA.reversed, isTrue);
      expect(bToA.inputChannels, 3);
      expect(bToA.outputChannels, 4);
      // The CLUT goes from the PCS (3 channels) to the device (4 channels).
      expect(bToA.gridPoints, [3, 3, 3]);
      expect(bToA.clutTable, hasLength(27 * 4));
      expect(bToA.aCurves, hasLength(4));
      expect(bToA.bCurves, hasLength(3));
    });

    test('rejects invalid or unsupported profiles', () {
      final c = qcmsSrgbColorants;
      Map<String, Uint8List> rgbTags({bool withBlueTrc = true}) => {
            'rXYZ': xyzTag(c[0][0], c[0][1], c[0][2]),
            'gXYZ': xyzTag(c[1][0], c[1][1], c[1][2]),
            'bXYZ': xyzTag(c[2][0], c[2][1], c[2][2]),
            'rTRC': curvGamma(2.2),
            'gTRC': curvGamma(2.2),
            if (withBlueTrc) 'bTRC': curvGamma(2.2),
          };
      final invalid = <String, Uint8List>{
        'unknown rendering intent': buildIccProfile(
            colorSpace: 'RGB ', renderingIntent: 7, tags: rgbTags()),
        'missing tag': buildIccProfile(
            colorSpace: 'RGB ', tags: rgbTags(withBlueTrc: false)),
        'device link': buildIccProfile(
            colorSpace: 'RGB ', deviceClass: 'link', tags: rgbTags()),
        'Lab data': buildIccProfile(colorSpace: 'Lab ', tags: rgbTags()),
        'bad pcs':
            buildIccProfile(colorSpace: 'RGB ', pcs: 'RGB ', tags: rgbTags()),
        'bad para type': grayProfile(paraCurve(5, [1, 1, 1, 1, 1, 1, 1])),
        'wrong curve type': grayProfile(xyzTag(1, 1, 1)),
        'truncated': Uint8List.sublistView(srgbLikeProfile(), 0, 100),
        'too short': Uint8List(3),
      };
      for (final MapEntry(:key, :value) in invalid.entries) {
        expect(
          () => IccProfile.fromBytes(value),
          throwsA(isA<IccProfileException>()),
          reason: key,
        );
        expect(
          QcmsTransform.fromMemory(
              value, QcmsDataType.rgb8, QcmsIntent.perceptual),
          isNull,
          reason: key,
        );
      }

      // A declared size larger than the data.
      final profile = srgbLikeProfile();
      final bigger = Uint8List.fromList(profile);
      bigger.buffer.asByteData().setUint32(0, profile.length + 4);
      expect(
        QcmsTransform.fromMemory(
            bigger, QcmsDataType.rgb8, QcmsIntent.perceptual),
        isNull,
      );
    });

    test('rejects a data type not matching the profile color space', () {
      final rgb = srgbLikeProfile();
      final gray = grayProfile(curvGamma(2.2));
      const intent = QcmsIntent.perceptual;
      expect(QcmsTransform.fromMemory(rgb, QcmsDataType.gray8, intent), isNull);
      expect(QcmsTransform.fromMemory(rgb, QcmsDataType.cmyk, intent), isNull);
      expect(QcmsTransform.fromMemory(gray, QcmsDataType.rgb8, intent), isNull);
      // A CMYK profile without AToB transform.
      final cmyk = buildIccProfile(
        colorSpace: 'CMYK',
        deviceClass: 'prtr',
        tags: {'wtpt': xyzTag(0.9642, 1.0, 0.8249)},
      );
      expect(QcmsTransform.fromMemory(cmyk, QcmsDataType.cmyk, intent), isNull);
    });
  });

  group('Matrix/TRC transforms', () {
    test('an sRGB equivalent profile maps RGB to itself', () {
      for (final profile in [
        srgbLikeProfile(),
        srgbLikeProfile(version: 0x02100000, trc: curvTable(_srgbTable())),
      ]) {
        final t = _transform(profile, QcmsDataType.rgb8);
        final inputs = <List<int>>[
          for (var r = 0; r < 256; r += 15)
            for (var g = 0; g < 256; g += 15)
              for (var b = 0; b < 256; b += 15) [r, g, b],
        ];
        _expectColors(_convertAll(t, inputs), inputs);
      }
    });

    test('maps the D50 white to the sRGB white', () {
      final t = _transform(
        srgbLikeProfile(trc: curvGamma(2.2)),
        QcmsDataType.rgb8,
      );
      _expectColors(
        _convertAll(t, const [
          [255, 255, 255],
          [0, 0, 0],
        ]),
        const [
          [255, 255, 255],
          [0, 0, 0],
        ],
        tolerance: 0,
      );
    });

    test('converts gamma 2.2 and parametric curves like qcms', () {
      final gamma22 = _transform(
        srgbLikeProfile(version: 0x02100000, trc: curvGamma(2.2)),
        QcmsDataType.rgb8,
      );
      // qcms
      _expectColors(
        _convertAll(gamma22, _rgbInputs),
        const [
          [0, 0, 0],
          [255, 255, 255],
          [255, 0, 0],
          [0, 255, 0],
          [0, 0, 255],
          [129, 129, 129],
          [201, 100, 46],
          [2, 12, 24],
          [62, 193, 129],
        ],
        tolerance: 0,
      );

      final para4 = _transform(
        srgbLikeProfile(
          trc: paraCurve(4,
              [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045, 0.01, 0.02]),
        ),
        QcmsDataType.rgb8,
      );
      // qcms
      _expectColors(
        _convertAll(para4, _rgbInputs),
        const [
          [39, 39, 39],
          [255, 255, 255],
          [255, 39, 39],
          [39, 255, 39],
          [39, 39, 255],
          [131, 131, 131],
          [202, 104, 58],
          [42, 35, 42],
          [70, 194, 131],
        ],
        tolerance: 0,
      );
    });

    test('converts gray curves', () {
      List<List<int>> convert(Uint8List trc) {
        final t = _transform(grayProfile(trc), QcmsDataType.gray8);
        return [
          for (final v in _grayInputs)
            Uint8List(3)..let((d) => t.convertOne(v, d, 0)),
        ];
      }

      // An sRGB curve is the identity.
      final srgb = convert(srgbParaCurve());
      _expectColors(srgb, _gray(_grayInputs));
      // qcms
      _expectColors(
        convert(curvGamma(2.2)),
        _gray(const [0, 0, 0, 62, 129, 201, 255]),
        tolerance: 0,
      );
      _expectColors(
        convert(curvTable([])),
        _gray(const [0, 13, 38, 137, 188, 229, 255]),
        tolerance: 0,
      );
      _expectColors(
        convert(paraCurve(2, [2.0, 0.9, 0.1, 0.05])),
        _gray(const [69, 70, 71, 110, 161, 218, 255]),
        tolerance: 0,
      );
    });

    test('supports the absolute colorimetric intent', () {
      // A profile whose media white point is D65: absolute colorimetric
      // keeps the bluish white, the other intents map it to white.
      final c = qcmsSrgbColorants;
      final profile = buildIccProfile(
        colorSpace: 'RGB ',
        tags: {
          'rXYZ': xyzTag(c[0][0], c[0][1], c[0][2]),
          'gXYZ': xyzTag(c[1][0], c[1][1], c[1][2]),
          'bXYZ': xyzTag(c[2][0], c[2][1], c[2][2]),
          'wtpt': xyzTag(0.9505, 1.0, 1.089),
          'rTRC': srgbParaCurve(),
          'gTRC': srgbParaCurve(),
          'bTRC': srgbParaCurve(),
        },
      );
      const white = [
        [255, 255, 255],
      ];
      for (final intent in [
        QcmsIntent.perceptual,
        QcmsIntent.relativeColorimetric,
        QcmsIntent.saturation,
      ]) {
        final t = _transform(profile, QcmsDataType.rgb8, intent);
        _expectColors(_convertAll(t, white), white, tolerance: 0);
      }
      final absolute = _transform(
          profile, QcmsDataType.rgb8, QcmsIntent.absoluteColorimetric);
      final rgb = _convertAll(absolute, white)[0];
      expect(rgb[0], lessThan(250));
      expect(rgb[2], 255);
    });
  });

  group('LUT transforms', () {
    test('mAB with M curves, matrix and B curves (sRGB equivalent)', () {
      final c = qcmsSrgbColorants;
      const s = _xyzScale;
      final id = curvTable([]);
      final profile = buildIccProfile(
        colorSpace: 'RGB ',
        version: 0x04300000,
        tags: {
          'A2B0': lutMabTag(
            inputChannels: 3,
            outputChannels: 3,
            mCurves: [srgbParaCurve(), srgbParaCurve(), srgbParaCurve()],
            matrix: [
              c[0][0] * s, c[1][0] * s, c[2][0] * s, //
              c[0][1] * s, c[1][1] * s, c[2][1] * s, //
              c[0][2] * s, c[1][2] * s, c[2][2] * s, //
              0, 0, 0,
            ],
            bCurves: [id, id, id],
          ),
        },
      );
      final t = _transform(profile, QcmsDataType.rgb8);
      final inputs = <List<int>>[
        for (var r = 0; r < 256; r += 51)
          for (var g = 0; g < 256; g += 17)
            for (var b = 0; b < 256; b += 15) [r, g, b],
      ];
      _expectColors(_convertAll(t, inputs), inputs, tolerance: 2);
    });

    test('mAB with A curves, CLUT and B curves (Lab PCS)', () {
      final id = curvTable([]);
      final profile = buildIccProfile(
        colorSpace: 'RGB ',
        pcs: 'Lab ',
        version: 0x04300000,
        tags: {
          'A2B0': lutMabTag(
            inputChannels: 3,
            outputChannels: 3,
            aCurves: [
              curvGamma(1.2),
              id,
              paraCurve(0, [0.8])
            ],
            gridPoints: [5, 5, 5],
            clut: _clut([5, 5, 5], _rgbLab),
            bCurves: [id, id, id],
          ),
        },
      );
      // qcms
      _expectColors(
        _convertAll(_transform(profile, QcmsDataType.rgb8), _rgbInputs),
        const [
          [0, 0, 0],
          [255, 255, 255],
          [128, 0, 52],
          [0, 200, 0],
          [0, 34, 129],
          [106, 121, 127],
          [148, 90, 94],
          [10, 25, 32],
          [63, 169, 127],
        ],
        tolerance: 0,
      );
    });

    test('lut16 RGB with XYZ PCS', () {
      final c = qcmsSrgbColorants;
      const s = _xyzScale;
      final profile = buildIccProfile(
        colorSpace: 'RGB ',
        deviceClass: 'scnr',
        tags: {
          'A2B0': lut16Tag(
            inputChannels: 3,
            outputChannels: 3,
            gridPoints: 2,
            inputTables: List.generate(3, (_) => _gammaTable(256, 2.2)),
            clut: _clut(
                [2, 2, 2],
                (v) => [
                      for (var i = 0; i < 3; i++)
                        (c[0][i] * v[0] + c[1][i] * v[1] + c[2][i] * v[2]) * s,
                    ]),
            outputTables: List.generate(3, (_) => _identityTable(2)),
          ),
        },
      );
      // qcms
      _expectColors(
        _convertAll(_transform(profile, QcmsDataType.rgb8), _rgbInputs),
        const [
          [0, 0, 0],
          [255, 255, 255],
          [255, 0, 0],
          [0, 255, 0],
          [0, 0, 255],
          [129, 129, 129],
          [201, 100, 46],
          [3, 12, 24],
          [62, 193, 129],
        ],
        tolerance: 0,
      );
    });

    test('lut16 CMYK (Lab PCS)', () {
      // qcms
      _expectColors(
        _convertAll(
          _transform(_cmykLut16Profile(), QcmsDataType.cmyk),
          _cmykInputs,
        ),
        const [
          [255, 255, 255],
          [0, 157, 166],
          [246, 107, 185],
          [255, 224, 83],
          [27, 27, 27],
          [4, 4, 4],
          [194, 156, 118],
          [75, 71, 61],
          [242, 138, 185],
        ],
        tolerance: 0,
      );
    });

    test('mAB CMYK and non-square CLUTs (not supported by qcms)', () {
      final id = curvTable([]);
      final cmyk = buildIccProfile(
        colorSpace: 'CMYK',
        pcs: 'Lab ',
        deviceClass: 'prtr',
        version: 0x04300000,
        tags: {
          'A2B0': lutMabTag(
            inputChannels: 4,
            outputChannels: 3,
            aCurves: [id, id, id, id],
            gridPoints: [5, 5, 5, 5],
            clut: _clut([5, 5, 5, 5], _cmykLab),
            bCurves: [id, id, id],
          ),
        },
      );
      // The same data as a lut16 tag.
      final lut16 = buildIccProfile(
        colorSpace: 'CMYK',
        pcs: 'Lab ',
        deviceClass: 'prtr',
        tags: {
          'A2B0': lut16Tag(
            inputChannels: 4,
            outputChannels: 3,
            gridPoints: 5,
            inputTables: List.generate(4, (_) => _identityTable(2)),
            clut: _clut([5, 5, 5, 5], _cmykLab),
            outputTables: List.generate(3, (_) => _identityTable(2)),
          ),
        },
      );
      _expectColors(
        _convertAll(_transform(cmyk, QcmsDataType.cmyk), _cmykInputs),
        _convertAll(_transform(lut16, QcmsDataType.cmyk), _cmykInputs),
      );

      final nonSquare = buildIccProfile(
        colorSpace: 'RGB ',
        pcs: 'Lab ',
        version: 0x04300000,
        tags: {
          'A2B0': lutMabTag(
            inputChannels: 3,
            outputChannels: 3,
            aCurves: [id, id, id],
            gridPoints: [2, 3, 4],
            clut: _clut([2, 3, 4], _rgbLab),
            bCurves: [id, id, id],
          ),
        },
      );
      final white = _convertAll(
        _transform(nonSquare, QcmsDataType.rgb8),
        const [
          [255, 255, 255],
          [0, 0, 0],
        ],
      );
      _expectColors(white, const [
        [255, 255, 255],
        [0, 0, 0],
      ]);
    });

    test('selects the AToB tag of the rendering intent', () {
      Uint8List lut(double lightness) => lut16Tag(
            inputChannels: 3,
            outputChannels: 3,
            gridPoints: 2,
            inputTables: List.generate(3, (_) => _identityTable(2)),
            clut: _clut([2, 2, 2], (_) => [lightness, 0.5, 0.5]),
            outputTables: List.generate(3, (_) => _identityTable(2)),
          );
      final profile = buildIccProfile(
        colorSpace: 'RGB ',
        pcs: 'Lab ',
        deviceClass: 'scnr',
        tags: {'A2B0': lut(1.0), 'A2B1': lut(0.5), 'A2B2': lut(0.0)},
      );
      int gray(QcmsIntent intent) =>
          _convertAll(_transform(profile, QcmsDataType.rgb8, intent), const [
            [100, 100, 100],
          ])[0][1];

      expect(gray(QcmsIntent.perceptual), 255);
      expect(gray(QcmsIntent.relativeColorimetric), closeTo(119, 1));
      expect(gray(QcmsIntent.saturation), 0);
    });

    test('the bundled CGATS001Compat profile matches qcms', () {
      final file = File('test/assets/iccs/CGATS001Compat-v2-micro.icc');
      if (file.existsSync()) {
        expect(cgats001CompatProfile, file.readAsBytesSync());
      }
      // qcms
      _expectColors(
        _convertAll(
          _transform(cgats001CompatProfile, QcmsDataType.cmyk),
          _cmykInputs,
        ),
        const [
          [253, 254, 255],
          [0, 173, 239],
          [234, 2, 140],
          [255, 241, 0],
          [34, 31, 33],
          [0, 0, 1],
          [189, 147, 108],
          [81, 74, 71],
          [229, 94, 147],
        ],
        tolerance: 0,
      );
    });

    test('convertArray adds the alpha channel', () {
      final t = _transform(srgbLikeProfile(), QcmsDataType.rgb8);
      final src = Uint8List.fromList([10, 20, 30, 40, 50, 60]);
      final dest = Uint8List(8)..fillRange(0, 8, 7);
      t.convertArray(src, 0, 2, dest, 0, alpha01: 1);
      expect(dest[3], 7);
      expect(dest[7], 7);
      t.convertArray(src, 0, 2, dest, 0, alpha01: 1, addAlpha: true);
      expect(dest[3], 255);
      expect(dest[7], 255);
      _expectColors(
        [dest.sublist(0, 3), dest.sublist(4, 7)],
        const [
          [10, 20, 30],
          [40, 50, 60],
        ],
      );
    });
  });

  group('System ICC profiles', () {
    const dir = '/System/Library/ColorSync/Profiles';
    Uint8List? read(String name) {
      final file = File('$dir/$name');
      return file.existsSync() ? file.readAsBytesSync() : null;
    }

    final skip = Directory(dir).existsSync()
        ? null
        : 'No system ICC profiles (macOS only).';

    test('sRGB Profile.icc maps RGB to itself', skip: skip, () {
      final profile = read('sRGB Profile.icc');
      if (profile == null) {
        markTestSkipped('sRGB Profile.icc not found');
        return;
      }
      final t = _transform(profile, QcmsDataType.rgb8);
      final inputs = <List<int>>[
        for (var r = 0; r < 256; r += 17)
          for (var g = 0; g < 256; g += 17)
            for (var b = 0; b < 256; b += 17) [r, g, b],
      ];
      _expectColors(_convertAll(t, inputs), inputs);
    });

    test('Display P3, Generic Gray and Generic CMYK match qcms', skip: skip,
        () {
      final p3 = read('Display P3.icc');
      if (p3 != null) {
        // qcms
        _expectColors(
          _convertAll(_transform(p3, QcmsDataType.rgb8), _rgbInputs),
          const [
            [0, 0, 0],
            [255, 255, 255],
            [255, 0, 0],
            [0, 255, 0],
            [0, 0, 255],
            [128, 128, 128],
            [215, 93, 31],
            [7, 20, 31],
            [0, 195, 122],
          ],
          tolerance: 0,
        );
      }
      final gray = read('Generic Gray Profile.icc');
      if (gray != null) {
        final t = _transform(gray, QcmsDataType.gray8);
        final dest = Uint8List(_grayInputs.length * 3);
        t.convertArray(_grayInputs, 0, _grayInputs.length, dest, 0);
        // qcms
        expect(
            dest, _gray(const [0, 0, 2, 81, 146, 210, 255]).expand((e) => e));
      }
      final cmyk = read('Generic CMYK Profile.icc');
      if (cmyk != null) {
        // qcms
        _expectColors(
          _convertAll(_transform(cmyk, QcmsDataType.cmyk), _cmykInputs),
          const [
            [255, 255, 255],
            [0, 164, 219],
            [215, 21, 126],
            [255, 241, 7],
            [26, 26, 26],
            [0, 1, 0],
            [180, 142, 104],
            [73, 69, 65],
            [216, 88, 134],
          ],
          tolerance: 0,
        );
      }
    });
  });
}

/// The sRGB transfer function as a 1024 entries `curv` table.
List<int> _srgbTable() => [
      for (var i = 0; i < 1024; i++)
        (() {
          final x = i / 1023;
          final y = x >= 0.04045
              ? math.pow((x + 0.055) / 1.055, 2.4).toDouble()
              : x / 12.92;
          return (y * 65535).round();
        })(),
    ];

extension<T> on T {
  T let(void Function(T) f) {
    f(this);
    return this;
  }
}
