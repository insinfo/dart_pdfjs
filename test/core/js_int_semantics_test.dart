// Ported to Dart, 2026. Apache License 2.0.

// Integer semantics that differ between the Dart VM (64-bit integers) and
// dart2js (JavaScript numbers): in JavaScript `~x` of dart2js is an unsigned
// 32-bit value, while pdf.js relies on the signed result of JavaScript `~`.
// Runs on the VM and in Chrome (see the CI workflow).

import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/binary_cmap.dart';
import 'package:dart_pdfjs/src/core/postscript/evaluator.dart';
import 'package:test/test.dart';

void main() {
  group('BinaryCMapStream.readSigned', () {
    int readSigned(List<int> bytes) =>
        BinaryCMapStream(Uint8List.fromList(bytes)).readSigned();

    test('decodes positive values', () {
      expect(readSigned([0x00]), 0);
      expect(readSigned([0x0a]), 5);
    });

    test('decodes negative values as in pdf.js', () {
      // `n & 1 ? ~(n >>> 1) : n >>> 1` with a signed `~`.
      expect(readSigned([0x01]), -1);
      expect(readSigned([0x0b]), -6);
      // A multi-byte number: n = (0x81 & 0x7f) << 7 | 0x03 = 131.
      expect(readSigned([0x81, 0x03]), -66);
    });
  });

  group('PostScript not', () {
    test('returns the signed 32-bit complement', () {
      final fn = buildPostScriptFunction(
        source: '{ cvi not }',
        domain: [-100, 100],
        range: [-100, 100],
      );
      expect(fn([5]), [-6]);
      expect(fn([-6]), [5]);
      expect(fn([0]), [-1]);
    });
  });
}
