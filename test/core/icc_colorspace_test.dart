// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
//
// Tests of `IccColorSpace`/`CmykICCBasedCS` and of the `/ICCBased` parsing of
// `ColorSpaceUtils`. The expected values marked "qcms" were computed with the
// upstream qcms wasm module (`external/qcms/qcms_bg.wasm`) from the profiles
// embedded in the same PDF files.

import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/colorspace.dart';
import 'package:dart_pdfjs/src/core/colorspace_utils.dart';
import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/icc_colorspace.dart';
import 'package:dart_pdfjs/src/core/pdf_manager.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/stream.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

import 'qcms_profile_builder.dart';

const _pdfsPath = 'test/assets/pdfs/';

class _XRef {
  final Map<Ref, dynamic> objects = <Ref, dynamic>{};

  dynamic fetchIfRef(dynamic obj) => obj is Ref ? objects[obj] : obj;

  dynamic fetch(Ref ref) => objects[ref];
}

class _CoreManager extends LocalPdfManager {
  _CoreManager(Uint8List data) : super(source: data, docId: 'icc_test');
}

Future<PDFDocument> _coreDocument(String name) async {
  final manager = _CoreManager(File('$_pdfsPath$name').readAsBytesSync());
  final document = PDFDocument(manager, manager.stream);
  manager.pdfDocument = document;
  document.checkHeader();
  document.parseStartXRef();
  document.parse();
  await document.checkFirstPage();
  return document;
}

Stream _iccStream(Uint8List profile, int n, {Object? alternate}) {
  final dict = Dict()..set('N', n);
  if (alternate != null) {
    dict.set('Alternate', alternate);
  }
  return Stream(profile, 0, profile.length, dict);
}

/// Converts 8-bit [components] with `getRgbBuffer`.
List<List<int>> _convert(ColorSpace cs, List<List<int>> components) {
  final n = cs.numComps!;
  final src = Uint8List.fromList(components.expand((e) => e).toList());
  final dest = Uint8List(components.length * 3);
  cs.getRgbBuffer(src, 0, components.length, dest, 0, 8, 0);
  return [
    for (var i = 0; i < components.length; i++) dest.sublist(i * 3, i * 3 + 3),
  ]..forEach((rgb) => expect(rgb, hasLength(3), reason: 'n=$n'));
}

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

const _cgatsExpected = <List<int>>[
  [253, 254, 255],
  [0, 173, 239],
  [234, 2, 140],
  [255, 241, 0],
  [34, 31, 33],
  [0, 0, 1],
  [189, 147, 108],
  [81, 74, 71],
  [229, 94, 147],
];

void main() {
  group('IccColorSpace', () {
    test('is usable without any wasm module', () {
      IccColorSpace.setOptions(useWasm: false, useWorkerFetch: false);
      expect(IccColorSpace.isUsable, isTrue);
    });

    test('converts single colors', () {
      final cs = IccColorSpace(
        srgbLikeProfile(trc: curvGamma(2.2)),
        'ICCBased',
        3,
      );
      expect(cs.name, 'ICCBased');
      expect(cs.numComps, 3);
      final rgb = Uint8List(4);
      cs.getRgbItem(const [1.0, 0.0, 0.0], 0, rgb, 1);
      expect(rgb, [0, 255, 0, 0]);
      cs.getRgbItem(const [9, 1.0, 1.0, 1.0], 1, rgb, 0);
      expect(rgb.sublist(0, 3), [255, 255, 255]);
      // Components are truncated to u8 values, like the wasm bindings do:
      // 0.5 * 255 = 127.5 -> 127, and out of range values are clamped.
      cs.getRgbItem(const [0.5, -1, 2], 0, rgb, 0);
      final expected = Uint8List(3);
      cs.getRgbBuffer(
          Uint8List.fromList([127, 0, 255]), 0, 1, expected, 0, 8, 0);
      expect(rgb.sublist(0, 3), expected);
      expect(cs.getRgbHex(const [1.0, 1.0, 1.0], 0), '#ffffff');
    });

    test('converts buffers (bits per component, alpha, in place)', () {
      final cs = IccColorSpace(srgbLikeProfile(), 'ICCBased', 3);
      expect(cs.getOutputLength(6, 0), 6);
      expect(cs.getOutputLength(6, 1), 8);

      // 4 bits per component: 15 -> 255, 8 -> 136.
      final dest = Uint8List(6);
      cs.getRgbBuffer(const [15, 0, 8, 0, 15, 15], 0, 2, dest, 0, 4, 0);
      expect(dest, [255, 0, 136, 0, 255, 255]);

      // 16 bits per component.
      cs.getRgbBuffer(Uint16List.fromList([65535, 0, 0]), 0, 1, dest, 0, 16, 0);
      expect(dest.sublist(0, 3), [255, 0, 0]);

      // With an alpha channel the alpha bytes are left untouched...
      final rgba = Uint8List.fromList([9, 9, 9, 7, 9, 9, 9, 7]);
      cs.getRgbBuffer(
          Uint8List.fromList([10, 20, 30, 40, 50, 60]), 0, 2, rgba, 0, 8, 1);
      expect(rgba, [10, 20, 30, 7, 40, 50, 60, 7]);

      // ... except when converting in place.
      final buffer = Uint8List(8)..setAll(0, [10, 20, 30, 40, 50, 60]);
      cs.getRgbBuffer(buffer, 0, 2, buffer, 0, 8, 1);
      expect(buffer, [10, 20, 30, 255, 40, 50, 60, 255]);
    });

    test('fills images through ColorSpace.fillRgb', () {
      final cs = IccColorSpace(grayProfile(curvGamma(1.8)), 'ICCBased', 1);
      final comps = Uint8List.fromList([0, 64, 128, 255]);
      final dest = Uint8List(4 * 4);
      cs.fillRgb(dest, 2, 2, 2, 2, 2, 8, comps, 1);
      // qcms ('Generic Gray Profile.icc' is a gamma 1.8 profile).
      expect(dest,
          [0, 0, 0, 0, 81, 81, 81, 0, 146, 146, 146, 0, 255, 255, 255, 0]);
    });

    test('throws on unusable profiles', () {
      expect(
        () => IccColorSpace(Uint8List(200), 'ICCBased', 3),
        throwsA(isA<StateError>()),
      );
      expect(
        () => IccColorSpace(srgbLikeProfile(), 'ICCBased', 2),
        throwsA(isA<ArgumentError>()),
      );
      // The profile is a RGB one.
      expect(
        () => IccColorSpace(srgbLikeProfile(), 'ICCBased', 4),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('CmykICCBasedCS', () {
    tearDown(() => CmykICCBasedCS.setOptions());

    test('requires the iccUrl option, like upstream', () {
      final verbosity = getVerbosityLevel();
      setVerbosityLevel(VerbosityLevel.errors);
      addTearDown(() => setVerbosityLevel(verbosity));
      CmykICCBasedCS.setOptions();
      expect(CmykICCBasedCS.isUsable, isFalse);
      CmykICCBasedCS.setOptions(iccUrl: 'iccs/');
      expect(CmykICCBasedCS.isUsable, isTrue);
    });

    test('converts DeviceCMYK with the bundled profile', () {
      final cs = CmykICCBasedCS();
      expect(cs.name, 'DeviceCMYK');
      expect(cs.numComps, 4);
      // qcms
      expect(_convert(cs, _cmykInputs), _cgatsExpected);
      final rgb = Uint8List(3);
      cs.getRgbItem(const [1.0, 0.0, 0.0, 0.0], 0, rgb, 0);
      expect(rgb, [0, 173, 239]);
    });
  });

  group('ColorSpaceUtils ICCBased', () {
    late _XRef xref;
    late GlobalColorSpaceCache globalCache;
    late LocalColorSpaceCache localCache;

    setUp(() {
      xref = _XRef();
      globalCache = GlobalColorSpaceCache();
      localCache = LocalColorSpaceCache();
    });

    ColorSpace parse(dynamic cs, {dynamic xrefOverride}) {
      return ColorSpaceUtils.parse(
        cs: cs,
        xref: xrefOverride ?? xref,
        globalColorSpaceCache: globalCache,
        localColorSpaceCache: localCache,
      );
    }

    test('uses the ICC profile and caches the color space', () {
      final ref = Ref(10, 0);
      xref.objects[ref] = _iccStream(
        srgbLikeProfile(trc: curvGamma(2.2)),
        3,
        alternate: Name.get('DeviceRGB'),
      );
      final cs = parse([Name.get('ICCBased'), ref]);
      expect(cs, isA<IccColorSpace>());
      expect(cs.numComps, 3);
      expect(globalCache.getByRef(ref), same(cs));
      expect(parse([Name.get('ICCBased'), ref]), same(cs));
      // qcms
      expect(
          _convert(cs, const [
            [128, 128, 128],
            [10, 20, 30],
          ]),
          const [
            [129, 129, 129],
            [2, 12, 24],
          ]);
    });

    test('falls back to the alternate color space', () {
      final verbosity = getVerbosityLevel();
      setVerbosityLevel(VerbosityLevel.errors);
      addTearDown(() => setVerbosityLevel(verbosity));

      // Invalid profile: /Alternate.
      xref.objects[Ref(11, 0)] =
          _iccStream(Uint8List(300), 3, alternate: Name.get('DeviceRGB'));
      expect(
          parse([Name.get('ICCBased'), Ref(11, 0)]), same(ColorSpaceUtils.rgb));

      // Invalid profile, no /Alternate: the device color space of /N.
      xref.objects[Ref(12, 0)] = _iccStream(Uint8List(300), 1);
      expect(parse([Name.get('ICCBased'), Ref(12, 0)]),
          same(ColorSpaceUtils.gray));

      // /N doesn't match the profile.
      xref.objects[Ref(13, 0)] = _iccStream(srgbLikeProfile(), 4);
      expect(parse([Name.get('ICCBased'), Ref(13, 0)]),
          same(ColorSpaceUtils.cmyk));

      // ICC support disabled.
      IccColorSpace.enabled = false;
      addTearDown(() => IccColorSpace.enabled = true);
      xref.objects[Ref(14, 0)] =
          _iccStream(srgbLikeProfile(), 3, alternate: Name.get('DeviceRGB'));
      expect(
          parse([Name.get('ICCBased'), Ref(14, 0)]), same(ColorSpaceUtils.rgb));
    });

    final skip = File('${_pdfsPath}bug886717.pdf').existsSync()
        ? null
        : 'The pdf.js test corpus is not available.';

    // (file, color space, expected values (qcms) for [_rgbInputs] or
    // [_cmykInputs] or the gray values).
    final documents = <(String, dynamic, List<List<int>>)>[
      // HP sRGB IEC61966-2.1 (v2, curv tables): the identity.
      ('issue6113.pdf', Ref(5, 0), _rgbInputs),
      // Scanner RGB profile (v2, curv).
      ('bug1001080.pdf', Ref(9, 0), _rgbInputs),
      // v4 profile with para curves, in an image dictionary.
      ('pdfjs_wikipedia.pdf', [Name.get('ICCBased'), Ref(7, 0)], _rgbInputs),
      // Gray (gamma 1.8 curv).
      (
        'pdfjsbad1586.pdf',
        Ref(7, 0),
        const [
          [0, 0, 0],
          [2, 2, 2],
          [81, 81, 81],
          [146, 146, 146],
          [255, 255, 255],
        ],
      ),
      // CMYK, mft1 with a Lab PCS.
      (
        'bug886717.pdf',
        Ref(98, 0),
        const [
          [255, 255, 255],
          [0, 160, 227],
          [230, 16, 129],
          [255, 237, 0],
          [43, 42, 41],
          [28, 27, 23],
          [200, 156, 112],
          [97, 86, 82],
          [229, 90, 144],
        ],
      ),
    ];

    for (final (file, csObj, expected) in documents) {
      test('converts the ICCBased color space of $file', skip: skip, () async {
        final document = await _coreDocument(file);
        final cs = parse(csObj, xrefOverride: document.xref);
        expect(cs, isA<IccColorSpace>());
        final inputs = switch (cs.numComps) {
          1 => const [
              [0],
              [5],
              [64],
              [128],
              [255],
            ],
          4 => _cmykInputs,
          _ => _rgbInputs,
        };
        expect(_convert(cs, inputs), expected);
      });
    }
  });
}
