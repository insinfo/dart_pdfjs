@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/fonts.dart' show Glyph;
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/display/api.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:dart_pdfjs/src/shared/worker_codec.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// Compiled by CI (and locally) with:
///   dart compile js test/fixtures/pdf_worker.dart -o build/test_worker/pdf.worker.js
const _workerSrc = '../../build/test_worker/pdf.worker.js';

Uint8List _redSquarePdf() {
  const content = '1 0 0 rg 10 10 30 30 re f';
  final output = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  var length = output.length;

  void object(int number, String body) {
    offsets.add(length);
    final value = '$number 0 obj\n$body\nendobj\n';
    output.write(value);
    length += value.length;
  }

  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  object(
    3,
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] '
    '/Resources << >> /Contents 4 0 R >>',
  );
  object(4, '<< /Length ${content.length} >>\nstream\n$content\nendstream');
  final xrefOffset = length;
  output.write('xref\n0 5\n0000000000 65535 f \n');
  for (final offset in offsets) {
    output.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  output.write('trailer\n<< /Size 5 /Root 1 0 R >>\n'
      'startxref\n$xrefOffset\n%%EOF\n');
  return Uint8List.fromList(latin1.encode(output.toString()));
}

Future<bool> _workerScriptAvailable() async {
  final response = await web.window.fetch(_workerSrc.toJS).toDart;
  return response.ok;
}

Future<List<int>> _renderCenterPixel(PDFPageProxy page) async {
  final viewport = page.getViewport(scale: 2);
  final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
    ..width = viewport.width.ceil()
    ..height = viewport.height.ceil();
  final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
  await page
      .render(RenderParameters(canvasContext: context, viewport: viewport))
      .promise;
  return context.getImageData(40, 40, 1, 1).data.toDart.toList();
}

void main() {
  group('worker codec', () {
    test('round-trips message values', () {
      final value = <String, dynamic>{
        'int': 3,
        'double': 1.5,
        'nan': double.nan,
        'string': 'text',
        'bool': true,
        'null': null,
        'list': [
          1,
          'two',
          [3]
        ],
        'bytes': Uint8List.fromList([1, 2, 3]),
        'floats': Float32List.fromList([0.5]),
        'buffer': Uint8List.fromList([9]).buffer,
        'intKeys': {1: 'one', 2: 'two'},
        'date': DateTime.utc(2020, 1, 2),
        'set': {4, 5},
      };
      final decoded = decodeWorkerMessage(encodeWorkerMessage(value))!
          as Map<String, dynamic>;
      expect(decoded['int'], 3);
      expect(decoded['int'], isA<int>());
      expect(decoded['double'], 1.5);
      expect((decoded['nan'] as num).isNaN, isTrue);
      expect(decoded['string'], 'text');
      expect(decoded['bool'], isTrue);
      expect(decoded.containsKey('null'), isTrue);
      expect(decoded['list'], [
        1,
        'two',
        [3]
      ]);
      expect(decoded['bytes'], isA<Uint8List>());
      expect(decoded['bytes'], [1, 2, 3]);
      expect(decoded['floats'], isA<Float32List>());
      expect((decoded['buffer'] as ByteBuffer).asUint8List(), [9]);
      expect(decoded['intKeys'], {1: 'one', 2: 'two'});
      expect(decoded['date'], DateTime.utc(2020, 1, 2));
      expect(decoded['set'], [4, 5]);
    });

    test('rebuilds the core classes found in messages', () {
      final glyph = Glyph(65, 'A', 'A', null, 500, null, null, false, true);
      final decoded = decodeWorkerMessage(encodeWorkerMessage([
        Ref.get(12, 0),
        Name.get('Font'),
        glyph,
      ]))! as List<dynamic>;
      expect(identical(decoded[0], Ref.get(12, 0)), isTrue);
      expect(identical(decoded[1], Name.get('Font')), isTrue);
      final copy = decoded[2] as Glyph;
      expect(copy.originalCharCode, 65);
      expect(copy.fontChar, 'A');
      expect(copy.width, 500);
      expect(copy.isInFont, isTrue);
      expect(copy.isSpace, isFalse);
    });

    test('rejects values that cannot be cloned', () {
      expect(() => encodeWorkerMessage(Object()), throwsArgumentError);
    });

    test('survives a real postMessage structured clone', () async {
      final channel = web.MessageChannel();
      final completer = <Object?>[];
      channel.port2.onmessage = ((web.MessageEvent event) {
        completer.add(decodeWorkerMessage(event.data));
      }).toJS;
      channel.port1.postMessage(encodeWorkerMessage({
        'fnArray': [OPS.save, OPS.restore],
        'argsArray': [null, null],
        'image': {'data': Uint8List(4), 'width': 1}
      }));
      while (completer.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final message = completer.single! as Map<String, dynamic>;
      expect(message['fnArray'], [OPS.save, OPS.restore]);
      expect((message['image'] as Map)['data'], isA<Uint8List>());
      channel.port1.close();
      channel.port2.close();
    });
  });

  group('PDFWorker in the browser', () {
    tearDown(() => GlobalWorkerOptions.workerSrc = '');

    test('parses and renders a document in a dedicated worker', () async {
      if (!await _workerScriptAvailable()) {
        markTestSkipped('Compile test/fixtures/pdf_worker.dart to '
            'build/test_worker/pdf.worker.js to run this test.');
        return;
      }
      GlobalWorkerOptions.workerSrc = _workerSrc;
      final document = await getDocument(_redSquarePdf()).promise;
      expect(document.usesFakeWorker, isFalse);
      expect(document.numPages, 1);
      expect(document.fingerprint, hasLength(32));
      final page = await document.getPage(1);
      expect(page.view, [0, 0, 50, 50]);
      final operatorList = await page.getOperatorList();
      expect(
        operatorList.fnArray,
        containsAllInOrder([OPS.setFillRGBColor, OPS.constructPath]),
      );
      expect(await _renderCenterPixel(page), [255, 0, 0, 255]);
      final text = await page.getTextContent();
      expect(text['items'], isEmpty);
      await document.destroy();
    });

    test('reports worker-side errors with their type', () async {
      if (!await _workerScriptAvailable()) {
        markTestSkipped('Compiled worker script not available.');
        return;
      }
      GlobalWorkerOptions.workerSrc = _workerSrc;
      final task = getDocument(Uint8List.fromList(latin1.encode('not a pdf')));
      await expectLater(task.promise, throwsA(isA<Exception>()));
    });

    test('falls back to a fake worker when the script is missing', () async {
      GlobalWorkerOptions.workerSrc = 'missing-pdf-worker.js';
      final document = await getDocument(_redSquarePdf()).promise;
      expect(document.usesFakeWorker, isTrue);
      final page = await document.getPage(1);
      expect(await _renderCenterPixel(page), [255, 0, 0, 255]);
      await document.destroy();
    });
  });
}
