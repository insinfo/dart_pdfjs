// Ported to Dart, 2026. Apache License 2.0.

// Brotli decoder (`brotliDecode`, pdf.js `external/brotli/decode.js`) on
// embedded fixtures. No file access: runs on the VM and in Chrome (see the
// CI workflow), where dart2js integer semantics apply.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/brotli_decode.dart';
import 'package:dart_pdfjs/src/core/brotli_stream.dart';
import 'package:dart_pdfjs/src/core/decode_stream.dart';
import 'package:dart_pdfjs/src/core/stream.dart' as pdf_stream;
import 'package:test/test.dart';

import 'brotli_fixtures.dart';

void main() {
  group('brotliDecode', () {
    test('decodes the empty stream', () {
      // RFC 7932: a single last, empty meta-block.
      expect(brotliDecode(Uint8List.fromList([0x06])), isEmpty);
      // The output of `brotli -q 11` for an empty input.
      expect(brotliDecode(Uint8List.fromList([0xa1, 0x01])), isEmpty);
    });

    test('decodes an uncompressed meta-block', () {
      // WBITS 16, last = 0, MNIBBLES 4, MLEN - 1 = 2, ISUNCOMPRESSED, then
      // the last empty meta-block.
      final data = Uint8List.fromList(
        [0x20, 0x00, 0x10, 0x61, 0x62, 0x63, 0x03],
      );
      expect(brotliDecode(data), [0x61, 0x62, 0x63]);
    });

    for (final fixture in embeddedFixtures) {
      test('decodes ${fixture.name}', () {
        final expected = fixture.original();
        final decoded = brotliDecode(fixture.compressed);
        expect(decoded.length, expected.length);
        expect(_firstDifference(decoded, expected), -1);
      });
    }

    test('decodes a view of a larger buffer', () {
      final fixture = embeddedFixtures.firstWhere((f) => f.name == 'hello');
      final compressed = fixture.compressed;
      final buffer = Uint8List(compressed.length + 10)
        ..setRange(5, 5 + compressed.length, compressed);
      final view = Uint8List.sublistView(buffer, 5, 5 + compressed.length);
      expect(brotliDecode(view), fixture.original());
    });

    test('decodes with a custom dictionary', () {
      final expected = wordsText(10000, 0x5eed1234);
      final dictionary = Uint8List.sublistView(expected, 0, 4096);
      final compressed = base64.decode(customDictionaryFixture);
      final decoded = brotliDecode(compressed, customDictionary: dictionary);
      expect(decoded.length, expected.length);
      expect(_firstDifference(decoded, expected), -1);
      // The references to the dictionary are invalid without it.
      expect(
        () => brotliDecode(compressed),
        throwsA(isA<BrotliException>()),
      );
    });

    test('BrotliStream.asyncGetBytes (DecompressionStream in browsers)',
        () async {
      final fixture =
          embeddedFixtures.firstWhere((f) => f.name == 'low_entropy_64k');
      final expected = fixture.original();
      final stream = BrotliStream(pdf_stream.Stream(fixture.compressed));
      expect(stream.isAsync, DecodeStream.isDecompressionStreamSupported);
      final bytes = await stream.asyncGetBytes();
      expect(_firstDifference(bytes, expected), -1);
      // The decoded data stays available to the synchronous readers.
      stream.reset();
      expect(_firstDifference(stream.getBytes(), expected), -1);
    });

    test('throws on invalid data', () {
      // A reserved window size (WBITS 9, large window disabled).
      expect(
        () => brotliDecode(Uint8List.fromList([0x11, 0x00])),
        throwsA(isA<BrotliException>()),
      );
      // Truncated data.
      final compressed = embeddedFixtures
          .firstWhere((f) => f.name == 'words_32k')
          .compressed;
      expect(
        () => brotliDecode(Uint8List.sublistView(compressed, 0, 100)),
        throwsA(isA<BrotliException>()),
      );
    });
  });
}

int _firstDifference(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length && i < b.length; i++) {
    if (a[i] != b[i]) return i;
  }
  return a.length == b.length ? -1 : a.length < b.length ? a.length : b.length;
}
