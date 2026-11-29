// Copyright 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/operator_list.dart';
import 'package:dart_pdfjs/src/display/api.dart';
import 'package:dart_pdfjs/src/display/display_utils.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

Uint8List _paintedPdf() {
  const content = '1 0 0 rg 10 10 30 30 re f';
  final output = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[0];
  var length = latin1.encode(output.toString()).length;

  void object(int number, String body) {
    offsets.add(length);
    final value = '$number 0 obj\n$body\nendobj\n';
    output.write(value);
    length += latin1.encode(value).length;
  }

  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  object(
    3,
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] '
    '/Resources << >> /Contents 4 0 R >>',
  );
  object(
    4,
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
  );
  final xrefOffset = length;
  output
    ..write('xref\n0 5\n')
    ..write('0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    output.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  output.write(
    'trailer\n<< /Size 5 /Root 1 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );
  return Uint8List.fromList(latin1.encode(output.toString()));
}

Uint8List _imagePdf() {
  const content = 'q 20 0 0 20 10 10 cm /Im0 Do Q';
  final output = BytesBuilder();
  final offsets = <int>[0];

  void writeText(String value) => output.add(latin1.encode(value));
  void object(int number, String body, [List<int>? streamBytes]) {
    offsets.add(output.length);
    writeText('$number 0 obj\n$body');
    if (streamBytes != null) {
      writeText('\nstream\n');
      output.add(streamBytes);
      writeText('\nendstream');
    }
    writeText('\nendobj\n');
  }

  writeText('%PDF-1.7\n');
  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  object(
    3,
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] '
    '/Resources << /XObject << /Im0 5 0 R >> >> /Contents 4 0 R >>',
  );
  object(4, '<< /Length ${content.length} >>', latin1.encode(content));
  object(
    5,
    '<< /Type /XObject /Subtype /Image /Width 2 /Height 2 '
    '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 12 >>',
    const [
      255,
      0,
      0,
      0,
      255,
      0,
      0,
      0,
      255,
      255,
      255,
      255,
    ],
  );
  final xrefOffset = output.length;
  writeText('xref\n0 6\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    writeText('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  writeText(
    'trailer\n<< /Size 6 /Root 1 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );
  return output.takeBytes();
}

void main() {
  test('CanvasPageRenderer paints with the viewport transformation', () {
    final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
      ..width = 20
      ..height = 20;
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    final viewport = PageViewport(
      viewBox: [0, 0, 10, 10],
      scale: 2,
      rotation: 0,
    );
    final renderer = CanvasPageRenderer(context);
    final operatorList = OperatorList()
      ..addOp(OPS.setFillRGBColor, ['#ff0000'])
      ..addOp(OPS.constructPath, [
        OPS.fill,
        [
          Float32List.fromList(<num>[
            DrawOPS.moveTo, 1, 1, //
            DrawOPS.lineTo, 5, 1, //
            DrawOPS.lineTo, 5, 5, //
            DrawOPS.lineTo, 1, 5, //
            DrawOPS.closePath,
          ].map((v) => v.toDouble()).toList()),
        ],
        Float32List.fromList([1, 1, 5, 5]),
      ]);

    renderer.render(
      operatorList,
      RenderParameters(
        canvasContext: context,
        viewport: viewport,
        background: '#ffffff',
      ),
    );

    final pixel = context.getImageData(4, 14, 1, 1).data.toDart;
    expect(pixel[0], 255);
    expect(pixel[1], 0);
    expect(pixel[2], 0);
    expect(pixel[3], 255);
  });

  test('pauses rendering until onContinue resumes it', () async {
    final document = await getDocument(_paintedPdf()).promise;
    final page = await document.getPage(1);
    final viewport = page.getViewport(scale: 2);
    final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
      ..width = viewport.width.ceil()
      ..height = viewport.height.ceil();
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;

    final task = page.render(RenderParameters(
      canvasContext: context,
      viewport: viewport,
    ));
    void Function()? pending;
    var calls = 0;
    task.onContinue = (cont) {
      calls++;
      pending = cont;
    };
    var finished = false;
    unawaited(task.promise.then((_) => finished = true));

    // The rendering waits for the viewer to call `cont`.
    for (var i = 0; i < 20 && pending == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(calls, greaterThan(0));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(finished, isFalse);
    // Only the white background is drawn so far (the square is red).
    expect(context.getImageData(40, 40, 1, 1).data.toDart[1], 255);

    // Resume every pause until the page is done.
    while (!finished) {
      final cont = pending;
      pending = null;
      cont?.call();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final painted = context.getImageData(40, 40, 1, 1).data.toDart;
    expect(painted.take(4).toList(), [255, 0, 0, 255]);
    await document.destroy();
  });

  test('loads and renders a real one-page PDF end to end', () async {
    final document = await getDocument(_paintedPdf()).promise;
    final page = await document.getPage(1);
    final viewport = page.getViewport(scale: 2);
    final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
      ..width = viewport.width.ceil()
      ..height = viewport.height.ceil();
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;

    final operatorList = await page.getOperatorList();
    expect(
        operatorList.fnArray,
        containsAllInOrder([
          OPS.setFillRGBColor,
          OPS.constructPath,
        ]));
    final pathIndex = operatorList.fnArray.indexOf(OPS.constructPath);
    expect(operatorList.argsArray[pathIndex][0], OPS.fill);

    final task = page.render(RenderParameters(
      canvasContext: context,
      viewport: viewport,
      background: '#ffffff',
    ));
    await task.promise;

    final painted = context.getImageData(40, 40, 1, 1).data.toDart;
    expect(painted[0], 255);
    expect(painted[1], 0);
    expect(painted[2], 0);
    expect(painted[3], 255);

    final outside = context.getImageData(5, 5, 1, 1).data.toDart;
    expect(outside[0], 255);
    expect(outside[1], 255);
    expect(outside[2], 255);
    expect(outside[3], 255);
    await document.destroy();
  });

  test('decodes and renders an Image XObject from a real PDF', () async {
    final document = await getDocument(_imagePdf()).promise;
    final page = await document.getPage(1);
    final viewport = page.getViewport(scale: 2);
    final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
      ..width = viewport.width.ceil()
      ..height = viewport.height.ceil();
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;

    final operatorList = await page.getOperatorList();
    expect(operatorList.fnArray, contains(OPS.paintImageXObject));
    final imageIndex = operatorList.fnArray.indexOf(OPS.paintImageXObject);
    // The image data is sent separately; the operator references it by id.
    final objId = operatorList.argsArray[imageIndex][0] as String;
    final payload = await page.objs.getAsync(objId) as Map;
    expect(payload['width'], 2);
    expect(payload['height'], 2);
    // With an OffscreenCanvas the worker sends an ImageBitmap (pdf.js
    // `PDFImage.createBitmap`), otherwise the RGB pixels.
    if (FeatureTest.isOffscreenCanvasSupported) {
      expect(payload['bitmap'], isNotNull);
      expect(payload['data'], isNull);
    } else {
      expect(payload['kind'], ImageKind.rgb24bpp);
    }

    await page
        .render(RenderParameters(
          canvasContext: context,
          viewport: viewport,
        ))
        .promise;
    final colored = context.getImageData(30, 30, 1, 1).data.toDart;
    expect(colored[3], 255);
    expect(
      colored[0] == 255 || colored[1] == 255 || colored[2] == 255,
      isTrue,
    );
    await document.destroy();
  });
}
