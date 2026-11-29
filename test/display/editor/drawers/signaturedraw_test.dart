// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_pdfjs/src/display/editor/drawers/contour.dart';
import 'package:dart_pdfjs/src/display/editor/drawers/inkdraw.dart';
import 'package:dart_pdfjs/src/display/editor/drawers/signaturedraw.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

void _expectSameSignature(
  SignatureCompressionData? actual,
  SignatureCompressionData expected,
) {
  expect(actual, isNotNull);
  expect(actual!.areContours, expected.areContours);
  expect(actual.thickness, expected.thickness);
  expect(actual.width, expected.width);
  expect(actual.height, expected.height);
  expect(actual.outlines, hasLength(expected.outlines.length));
  for (var i = 0; i < expected.outlines.length; i++) {
    expect(actual.outlines[i], orderedEquals(expected.outlines[i]));
  }
}

SignatureCompressionData _with(
  SignatureCompressionData data, {
  List<List<double>>? outlines,
  bool? areContours,
  double? thickness,
}) =>
    SignatureCompressionData(
      outlines: outlines ?? data.outlines,
      areContours: areContours ?? data.areContours,
      thickness: thickness ?? data.thickness,
      width: data.width,
      height: data.height,
    );

void main() {
  group('SignatureExtractor', () {
    final random = math.Random(42);
    List<double> gen(int n, int max) => Float32List.fromList([
          for (var i = 0; i < n; i++) random.nextInt(max)
        ].map((v) => v.toDouble()).toList());

    test('should check signature compression/decompression', () async {
      var outlines = [
        for (final n in [102, 28, 254, 4536, 10, 14532, 512]) gen(n, 1 << 16),
      ];
      var signature = SignatureCompressionData(
        outlines: outlines,
        areContours: false,
        thickness: 1,
        width: 123,
        height: 456,
      );
      var compressed = await SignatureExtractor.compressSignature(signature);
      var decompressed =
          await SignatureExtractor.decompressSignature(compressed);
      _expectSameSignature(decompressed, signature);

      signature = _with(signature, thickness: 2);
      compressed = await SignatureExtractor.compressSignature(signature);
      decompressed = await SignatureExtractor.decompressSignature(compressed);
      _expectSameSignature(decompressed, signature);

      signature = _with(signature, areContours: true);
      compressed = await SignatureExtractor.compressSignature(signature);
      decompressed = await SignatureExtractor.decompressSignature(compressed);
      _expectSameSignature(decompressed, signature);

      // Numbers are small enough to be compressed with Uint8Array.
      // (Upstream divides random bytes by 10 in an Uint8Array, hence the
      // values are integers in [0, 25].)
      outlines = [
        for (final n in [100, 200, 300, 10, 80]) gen(n, 26),
      ];
      signature = _with(signature, outlines: outlines);
      compressed = await SignatureExtractor.compressSignature(signature);
      decompressed = await SignatureExtractor.decompressSignature(compressed);
      _expectSameSignature(decompressed, signature);

      // Numbers are large enough to be compressed with Uint16Array.
      outlines = [
        for (final n in [100, 200, 300, 10, 80]) gen(n, 6554),
      ];
      signature = _with(signature, outlines: outlines);
      compressed = await SignatureExtractor.compressSignature(signature);
      decompressed = await SignatureExtractor.decompressSignature(compressed);
      _expectSameSignature(decompressed, signature);
    });

    test('returns null for invalid compressed data', () async {
      expect(
          await SignatureExtractor.decompressSignature('not base64!'), isNull);
      expect(await SignatureExtractor.decompressSignature('AAAA'), isNull);
    });

    test('simplifies the polylines (Douglas-Peucker)', () {
      // Points on a straight line: only the ends are kept, hence null.
      expect(
        SignatureExtractor.douglasPeucker([0, 0, 1, 1, 2, 2, 3, 3, 4, 4]),
        isNull,
      );
      // A corner is kept.
      final reduced = SignatureExtractor.douglasPeucker(
        [0, 0, 5, 0, 10, 0, 10, 5, 10, 10],
      );
      expect(reduced, isNotNull);
      expect(reduced, containsAllInOrder([0, 0, 10, 0, 10, 10]));
    });

    test('finds the contour of a square', () {
      const size = 7;
      final buf = Uint8List(size * size)..fillRange(0, size * size, 255);
      for (var i = 2; i <= 4; i++) {
        for (var j = 2; j <= 4; j++) {
          buf[i * size + j] = 0;
        }
      }
      final histogram = SignatureExtractor.getHistogram(buf);
      expect(histogram[0], 9);
      expect(histogram[255], 40);

      final contours = SignatureExtractor.findContours(buf, size, size, 128);
      expect(contours, hasLength(1));
      final points = contours[0].points;
      expect(points.sublist(0, 2), [2, 2]);
      expect(points.sublist(points.length - 2), [2, 2]);
      final xs = [for (var i = 0; i < points.length; i += 2) points[i]];
      final ys = [for (var i = 1; i < points.length; i += 2) points[i]];
      expect(xs.reduce(math.min), 2);
      expect(xs.reduce(math.max), 4);
      expect(ys.reduce(math.min), 2);
      expect(ys.reduce(math.max), 4);
    });

    test('normalizes a gray RGBA buffer', () {
      final rgba = Uint8List.fromList([
        50, 50, 50, 255, //
        100, 100, 100, 255, //
        150, 150, 150, 255, //
      ]);
      // 50 * (255 / 100) = 127.49999999999999 (as in JavaScript).
      expect(SignatureExtractor.toUint8(rgba), [0, 127, 255]);
    });

    test('processes drawn lines', () {
      final data = SignatureExtractor.processDrawnLines(
        lines: const SignatureLines(
          curves: [
            SignatureCurve([0, 0, 50, 50, 100, 0]),
            SignatureCurve([10, 90]),
          ],
          thickness: 2,
          width: 100,
          height: 100,
        ),
        pageWidth: 200,
        pageHeight: 400,
        rotation: 0,
        innerMargin: 0,
        mustSmooth: false,
        areContours: false,
      );
      expect(data, isNotNull);
      expect(data!.outline, isA<InkDrawOutline>());
      expect(data.outline, isNot(isA<ContourDrawOutline>()));
      expect(data.areContours, isFalse);
      expect(data.thickness, 2);
      expect(data.newCurves, hasLength(2));
      expect(data.width, 100);
      expect(data.height, 100);
      final box = data.outline.box;
      expect(box[0], greaterThanOrEqualTo(0));
      expect(box[0] + box[2], lessThanOrEqualTo(1 + 1e-6));

      final contours = SignatureExtractor.processDrawnLines(
        lines: const SignatureLines(
          curves: [
            SignatureCurve([0, 0, 50, 50, 100, 0]),
          ],
          width: 100,
          height: 100,
        ),
        pageWidth: 200,
        pageHeight: 400,
        rotation: 90,
        innerMargin: 3,
        mustSmooth: false,
        areContours: true,
      );
      expect(contours!.outline, isA<ContourDrawOutline>());
      expect(contours.thickness, 0);
      expect(contours.outline.toSVGPath(), endsWith('Z'));

      expect(
        SignatureExtractor.processDrawnLines(
          lines: const SignatureLines(curves: [], width: 1, height: 1),
          pageWidth: 200,
          pageHeight: 400,
          rotation: 0,
          innerMargin: 0,
          mustSmooth: false,
          areContours: false,
        ),
        isNull,
      );
    });

    test('extracts the contours of an image', () {
      final canvas = web.OffscreenCanvas(200, 100);
      final ctx =
          canvas.getContext('2d') as web.OffscreenCanvasRenderingContext2D;
      ctx.fillStyle = 'white'.toJS;
      ctx.fillRect(0, 0, 200, 100);
      ctx.fillStyle = 'black'.toJS;
      ctx.fillRect(40, 30, 120, 40);
      final bitmap = canvas.transferToImageBitmap();
      final data = SignatureExtractor.process(bitmap, 612, 792, 0, 3);
      expect(data, isNotNull);
      expect(data!.areContours, isTrue);
      expect(data.outline, isA<ContourDrawOutline>());
      expect(data.newCurves, isNotEmpty);
    });

    test('extracts the contours of a text', () {
      final data = SignatureExtractor.extractContoursFromText(
        'Hello',
        const SignatureFontInfo(fontFamily: 'sans-serif'),
        612,
        792,
        0,
        3,
      );
      expect(data, isNotNull);
      expect(data!.areContours, isTrue);
      expect(data.newCurves, isNotEmpty);
    });
  });
}
