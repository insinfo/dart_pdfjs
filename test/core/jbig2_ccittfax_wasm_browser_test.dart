// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Decodes the JBIG2 and CCITTFax images of the test PDFs with `jbig2.wasm`
// (PDFium's decoders, run by the Dart Emscripten runtime of
// `jbig2_ccittfax_wasm_web.dart`) and with the pure Dart decoders, and
// compares the bitmaps.

@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/base_stream.dart';
import 'package:dart_pdfjs/src/core/ccitt_stream.dart';
import 'package:dart_pdfjs/src/core/decode_stream.dart';
import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/evaluator.dart';
import 'package:dart_pdfjs/src/core/jbig2.dart';
import 'package:dart_pdfjs/src/core/jbig2_ccittfax_wasm.dart';
import 'package:dart_pdfjs/src/core/jbig2_stream.dart';
import 'package:dart_pdfjs/src/core/pdf_manager.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/display/api.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

const _pdfsUrl = '../assets/pdfs/';
const _wasmUrl = '../assets/wasm/';

const _jbig2Pdfs = [
  'bitmap-template1.pdf',
  'bitmap-template2.pdf',
  'bitmap-template3.pdf',
  'bitmap-template1-tpgdon.pdf',
  'bitmap-customat.pdf',
  'bitmap-mmr.pdf',
  'bitmap-p32-eof.pdf', // JBIG2Globals
  'bitmap-refine.pdf',
  'bitmap-halftone.pdf',
  'bitmap-halftone-10bpp-mmr.pdf',
  'bitmap-symbol.pdf',
  'bitmap-symbol-symhuff-texthuff.pdf',
  'bitmap-symbol-textcomposite.pdf',
  'bitmap-randomaccess.pdf',
];

const _ccittPdfs = [
  'ccitt_EndOfBlock_false.pdf',
  'images_1bit_grayscale.pdf',
  'issue4379.pdf',
  'issue1985.pdf',
];

Future<Uint8List> _fetch(String url) async {
  final response = await web.window.fetch(url.toJS).toDart;
  if (!response.ok) {
    throw StateError('Unable to fetch $url: ${response.status}');
  }
  final buffer = await response.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}

final List<String> _fetchedUrls = <String>[];

Future<Uint8List> _workerFetch(String url) {
  _fetchedUrls.add(url);
  return _fetch(url);
}

Future<PDFDocument> _document(Uint8List data) async {
  final manager = LocalPdfManager(
    source: data,
    docId: 'jbig2_wasm_test',
    evaluatorOptions: const {
      'useWasm': true,
      'useWorkerFetch': true,
      'wasmUrl': _wasmUrl,
    },
  );
  final document = PDFDocument(manager, manager.stream);
  manager.pdfDocument = document;
  document.checkHeader();
  document.parseStartXRef();
  document.parse();
  return document;
}

/// The object numbers of the indirect objects of [data].
List<int> _objectNumbers(Uint8List data) => [
      for (final match
          in RegExp(r'(\d+)\s+0\s+obj').allMatches(latin1.decode(data)))
        int.parse(match.group(1)!),
    ];

/// Fetches a new instance of the image stream [num] (`xref.fetch` doesn't
/// cache the streams).
T _stream<T extends DecodeStream>(PDFDocument document, int num) {
  final stream = document.xref.fetch(Ref.get(num, 0));
  return stream as T;
}

/// The image streams of type [T] of [data].
Future<(PDFDocument, List<int>)> _imageStreams<T extends DecodeStream>(
  String name,
) async {
  final data = await _fetch('$_pdfsUrl$name');
  final document = await _document(data);
  final numbers = <int>[];
  for (final num in _objectNumbers(data)) {
    Object? obj;
    try {
      obj = document.xref.fetch(Ref.get(num, 0));
    } catch (_) {
      continue;
    }
    if (obj is T) {
      numbers.add(num);
    }
  }
  return (document, numbers);
}

int _intOf(Object? value) => value is num ? value.toInt() : 0;

Uint8List? _jbig2Globals(Jbig2Stream stream) {
  final params = stream.params;
  if (params is Dict) {
    final globals = params.get('JBIG2Globals');
    if (globals is BaseStream) {
      return globals.getBytes();
    }
  }
  return null;
}

/// Compares two 1-bit bitmaps of [width]x[height] pixels, rows padded to
/// whole bytes; the padding bits are ignored (PDFium sets them, the Dart
/// decoders don't).
void _expectSameBitmap(
  Uint8List actual,
  Uint8List expected,
  int width,
  int height,
  String reason,
) {
  final rowBytes = (width + 7) >> 3;
  final size = rowBytes * height;
  expect(actual.length, greaterThanOrEqualTo(size), reason: reason);
  expect(expected.length, greaterThanOrEqualTo(size), reason: reason);
  final lastByteMask =
      width & 7 == 0 ? 0xff : (0xff << (8 - (width & 7))) & 0xff;
  var differences = 0;
  for (var i = 0; i < size; i++) {
    final mask = i % rowBytes == rowBytes - 1 ? lastByteMask : 0xff;
    if ((actual[i] ^ expected[i]) & mask != 0) {
      differences++;
    }
  }
  expect(differences, 0, reason: '$reason: $differences different bytes');
}

void main() {
  setUp(() {
    JBig2CCITTFaxWasmImage.resetForTesting();
    _fetchedUrls.clear();
    PartialEvaluator.binaryDataFetcher = _workerFetch;
    JBig2CCITTFaxWasmImage.setOptions(
      useWasm: true,
      useWorkerFetch: true,
      wasmUrl: _wasmUrl,
    );
  });

  tearDown(() {
    PartialEvaluator.binaryDataFetcher = null;
    JBig2CCITTFaxWasmImage.resetForTesting();
  });

  test('WebAssembly is available', () {
    expect(JBig2CCITTFaxWasmImage.isSupported, isTrue);
  });

  group('JBIG2', () {
    var decoded = 0;
    for (final name in _jbig2Pdfs) {
      test('$name: jbig2.wasm and the Dart decoder agree', () async {
        final (document, numbers) = await _imageStreams<Jbig2Stream>(name);
        expect(numbers, isNotEmpty);
        for (final num in numbers) {
          final reference = _stream<Jbig2Stream>(document, num);
          final dict = reference.dict as Dict;
          final width = _intOf(dict.get('Width'));
          final height = _intOf(dict.get('Height'));
          final expected = reference.decodeImageFallback(null, null);

          // The Wasm decoder itself.
          final wasmStream = _stream<Jbig2Stream>(document, num);
          final wasm = await JBig2CCITTFaxWasmImage.decode(
            wasmStream.bytes,
            width,
            height,
            _jbig2Globals(wasmStream),
          );
          final length = ((width + 7) >> 3) * height;
          expect(wasm.length, length);
          _expectSameBitmap(wasm, expected, width, height, '$name $num R');

          // The stream, as used by the image decoding.
          final stream = _stream<Jbig2Stream>(document, num);
          final data = await stream.getImageData(length);
          _expectSameBitmap(data, wasm, width, height, '$name $num R');
          decoded++;
        }
        // The module was fetched once from `wasmUrl`.
        expect(_fetchedUrls, ['${_wasmUrl}jbig2.wasm']);
      });
    }

    test('decoded images', () => expect(decoded, _jbig2Pdfs.length));
  });

  group('CCITTFax', () {
    var decoded = 0;
    for (final name in _ccittPdfs) {
      test('$name: jbig2.wasm and the Dart decoder agree', () async {
        final (document, numbers) = await _imageStreams<CCITTFaxStream>(name);
        expect(numbers, isNotEmpty);
        for (final num in numbers) {
          final reference = _stream<CCITTFaxStream>(document, num);
          final dict = reference.dict as Dict;
          final width = _intOf(dict.get('W', 'Width'));
          final height = _intOf(dict.get('H', 'Height'));
          final expected = reference.decodeImageFallback(null, null);

          final wasmStream = _stream<CCITTFaxStream>(document, num);
          final wasm = await JBig2CCITTFaxWasmImage.decode(
            wasmStream.bytes,
            width,
            height,
            null,
            wasmStream.params,
          );
          _expectSameBitmap(wasm, expected, width, height, '$name $num R');

          final stream = _stream<CCITTFaxStream>(document, num);
          final length = ((width + 7) >> 3) * height;
          final data = await stream.getImageData(length);
          _expectSameBitmap(data, expected, width, height, '$name $num R');
          decoded++;
        }
      });
    }

    test('decoded images', () {
      expect(decoded, greaterThanOrEqualTo(_ccittPdfs.length));
    });
  });

  group('fallbacks', () {
    Future<(Jbig2Stream, Uint8List, int, int)> jbig2Image() async {
      final (document, numbers) =
          await _imageStreams<Jbig2Stream>('bitmap-template1.pdf');
      final reference = _stream<Jbig2Stream>(document, numbers.first);
      final dict = reference.dict as Dict;
      return (
        _stream<Jbig2Stream>(document, numbers.first),
        reference.decodeImageFallback(null, null),
        _intOf(dict.get('Width')),
        _intOf(dict.get('Height')),
      );
    }

    // (Opening the document sets the options: change them afterwards.)
    test('without useWasm the Dart decoder is used', () async {
      final (stream, expected, width, height) = await jbig2Image();
      JBig2CCITTFaxWasmImage.setOptions(
        useWasm: false,
        useWorkerFetch: true,
        wasmUrl: _wasmUrl,
      );
      await expectLater(
        JBig2CCITTFaxWasmImage.decode(Uint8List(0), width, height, null),
        throwsA(isA<Jbig2Error>()),
      );
      final data = await stream.getImageData(((width + 7) >> 3) * height);
      _expectSameBitmap(data, expected, width, height, 'useWasm: false');
      expect(_fetchedUrls, isEmpty);
    });

    test('a missing module falls back to the Dart decoder', () async {
      final (stream, expected, width, height) = await jbig2Image();
      JBig2CCITTFaxWasmImage.setOptions(
        useWasm: true,
        useWorkerFetch: true,
        wasmUrl: '../assets/missing/',
      );
      final verbosity = getVerbosityLevel();
      setVerbosityLevel(VerbosityLevel.errors);
      addTearDown(() => setVerbosityLevel(verbosity));
      final data = await stream.getImageData(((width + 7) >> 3) * height);
      _expectSameBitmap(data, expected, width, height, 'missing wasm');
      expect(_fetchedUrls, ['../assets/missing/jbig2.wasm']);
    });

    test('an invalid module falls back to the Dart decoder', () async {
      final (stream, expected, width, height) = await jbig2Image();
      // Any file that isn't jbig2.wasm, e.g. a PDF.
      JBig2CCITTFaxWasmImage.setOptions(
        useWasm: true,
        useWorkerFetch: true,
        wasmUrl: '${_pdfsUrl}bitmap-template1.pdf?',
      );
      final verbosity = getVerbosityLevel();
      setVerbosityLevel(VerbosityLevel.errors);
      addTearDown(() => setVerbosityLevel(verbosity));
      final data = await stream.getImageData(((width + 7) >> 3) * height);
      _expectSameBitmap(data, expected, width, height, 'invalid wasm');
    });

    test('the main thread fetches the module without useWorkerFetch', () async {
      final requests = <String>[];
      final data = await _fetch('${_pdfsUrl}bitmap-p32-eof.pdf');
      final task = getDocument(DocumentInitParameters(
        data: data,
        wasmUrl: _wasmUrl,
        fetchBinaryData: (kind, filename) {
          requests.add('$kind:$filename');
          if (kind != 'wasmUrl') {
            throw StateError('Unexpected binary data: $kind');
          }
          return _fetch('$_wasmUrl$filename');
        },
      ));
      final document = await task.promise;
      addTearDown(document.destroy);
      final page = await document.getPage(1);
      final operatorList = await page.getOperatorList();
      expect(operatorList.fnArray, isNotEmpty);
      expect(requests, ['wasmUrl:jbig2.wasm']);
    });
  });
}
