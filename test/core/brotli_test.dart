// Ported to Dart, 2026. Apache License 2.0.

// `/BrotliDecode` filter: the Brotli decoder (pdf.js
// `external/brotli/decode.js`) on fixtures made with the reference `brotli`
// tool, `BrotliStream` and a document whose streams are Brotli compressed
// (pdf.js `test/pdfs/Brotli-Prototype-FileA.pdf`). The decoder is also
// tested in Chrome by `brotli_decode_test.dart`.

import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/brotli_decode.dart';
import 'package:dart_pdfjs/src/core/brotli_stream.dart';
import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/parser.dart';
import 'package:dart_pdfjs/src/core/pdf_manager.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/stream.dart' as pdf_stream;
import 'package:dart_pdfjs/src/core/worker.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

import 'brotli_fixtures.dart';

const _brotliPath = 'test/assets/brotli/';

Uint8List _fixture(String name) =>
    File('$_brotliPath$name.br').readAsBytesSync();

class _CoreManager extends LocalPdfManager {
  _CoreManager(Uint8List data) : super(source: data, docId: 'brotli_test');
}

Future<PDFDocument> _coreDocument(String name) async {
  final manager = _CoreManager(
    File('test/assets/pdfs/$name').readAsBytesSync(),
  );
  final document = PDFDocument(manager, manager.stream);
  manager.pdfDocument = document;
  document.checkHeader();
  document.parseStartXRef();
  document.parse();
  await document.checkFirstPage();
  await document.checkLastPage();
  return document;
}

void main() {
  group('brotliDecode', () {
    final license = File('LICENSE').readAsBytesSync();
    final cases = <String, Uint8List Function()>{
      'empty': () => Uint8List(0),
      'hello': () => Uint8List.fromList('Hello, world!'.codeUnits),
      'license_q11': () => license,
      'license_q4': () => license,
      'repetitive_3m_q11': () => repetitive(3 * 1024 * 1024),
      'repetitive_3m_q5_w16': () => repetitive(3 * 1024 * 1024),
      'random_64k_q11': () => randomBytes(64 * 1024, 0x12345678),
      'random_64k_q1': () => randomBytes(64 * 1024, 0x9abcdef1),
      'low_entropy_200k_q9': () => lowEntropy(200 * 1024, 0x2468ace1),
      'words_200k_q11': () => wordsText(200 * 1024, 0x13579bdf),
    };
    cases.forEach((name, original) {
      test('decodes $name', () {
        final expected = original();
        final decoded = brotliDecode(_fixture(name));
        expect(decoded.length, expected.length);
        expect(decoded, orderedEquals(expected));
      });
    });

    test('decodes the embedded fixtures', () {
      for (final fixture in embeddedFixtures) {
        expect(
          brotliDecode(fixture.compressed),
          orderedEquals(fixture.original()),
          reason: fixture.name,
        );
      }
    });
  });

  group('BrotliStream', () {
    test('decodes the underlying stream', () {
      final expected = wordsText(200 * 1024, 0x13579bdf);
      final stream = BrotliStream(
        pdf_stream.Stream(_fixture('words_200k_q11')),
        expected.length,
      );
      expect(stream.isAsync, isFalse);
      expect(stream.getBytes(10), orderedEquals(expected.sublist(0, 10)));
      expect(stream.getBytes(), orderedEquals(expected.sublist(10)));
      expect(stream.getByte(), -1);
    });

    test('asyncGetBytes and getImageData fall back to the Dart decoder',
        () async {
      final expected = repetitive(3 * 1024 * 1024);
      var stream = BrotliStream(
        pdf_stream.Stream(_fixture('repetitive_3m_q11')),
      );
      expect(await stream.asyncGetBytes(), orderedEquals(expected));
      expect(stream.isAsync, isFalse);

      stream = BrotliStream(pdf_stream.Stream(_fixture('repetitive_3m_q11')));
      final data = await stream.getImageData(100);
      expect(data, orderedEquals(expected.sublist(0, 100)));
    });

    test('is created by the parser for /BrotliDecode', () {
      final dict = Dict(null)..set('Filter', Name.get('BrotliDecode'));
      final source = pdf_stream.Stream(
        _fixture('hello'),
        0,
        null,
        dict,
      );
      final parser = Parser(
        lexer: Lexer(pdf_stream.Stream(Uint8List(0))),
        xref: null,
      );
      final filtered = parser.makeFilter(source, 'BrotliDecode', 18, null);
      expect(filtered, isA<BrotliStream>());
      expect(String.fromCharCodes(filtered.getBytes()), 'Hello, world!');
    });
  });

  group('Brotli-Prototype-FileA.pdf', () {
    test('decodes the page content and fonts', () async {
      final document = await _coreDocument('Brotli-Prototype-FileA.pdf');
      expect(await document.numPages, greaterThan(0));
      final page = await document.getPage(0);
      final opList = await page.getOperatorList(
        task: WorkerTask('GetOperatorList'),
        intent: RenderingIntentFlag.display,
      );
      expect(opList.fnArray, contains(OPS.showText));
      expect(opList.fnArray.length, greaterThan(10));

      final textContent = await page.extractTextContent(
        task: WorkerTask('GetTextContent'),
      );
      final text = (textContent['items'] as List)
          .map((item) => (item as Map)['str'] ?? '')
          .join();
      expect(text.trim(), isNotEmpty);
    });
  });
}
