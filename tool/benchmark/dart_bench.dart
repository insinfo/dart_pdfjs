// Copyright 2026. Apache License 2.0.

// dart_pdfjs side of the benchmark run by tool/benchmark/run.dart: the same
// protocol as upstream.html (load, render and extract the text of the first
// pages of every PDF, a few times, in a shared worker).

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:web/web.dart' as web;

double _now() => web.window.performance.now();

Future<void> main() async {
  final bench = (globalContext['BENCH']! as JSObject).dartify()! as Map;
  GlobalWorkerOptions.workerSrc = '/build/benchmark/dart_worker.js';
  final t0 = _now();
  final worker = PDFWorker();
  await worker.promise;
  final workerStartup = _now() - t0;
  final canvas = web.document.getElementById('c')! as web.HTMLCanvasElement;
  final ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
  final maxPages = (bench['maxPages'] as num).toInt();
  final scale = (bench['scale'] as num).toDouble();
  final results = <Object?>[];
  for (final url in (bench['pdfs'] as List).cast<String>()) {
    final runs = <Object?>[];
    for (var r = 0; r < (bench['runs'] as num); r++) {
      try {
        var t = _now();
        final doc = await getDocument(<String, dynamic>{
          'url': Uri.base.resolve(url).toString(),
          'worker': worker,
          'useWasm': false,
          'cMapUrl': bench['cMapUrl'],
          'standardFontDataUrl': bench['standardFontDataUrl'],
        }).promise;
        final load = _now() - t;
        final n = doc.numPages < maxPages ? doc.numPages : maxPages;
        t = _now();
        for (var i = 1; i <= n; i++) {
          final page = await doc.getPage(i);
          final viewport = page.getViewport(scale: scale);
          canvas
            ..width = viewport.width.ceil()
            ..height = viewport.height.ceil();
          await page
              .render(RenderParameters(canvasContext: ctx, viewport: viewport))
              .promise;
        }
        final render = _now() - t;
        t = _now();
        var chars = 0;
        for (var i = 1; i <= n; i++) {
          final page = await doc.getPage(i);
          final textContent = await page.getTextContent();
          for (final item in textContent['items'] as List) {
            chars += ((item as Map)['str'] as String? ?? '').length;
          }
        }
        final text = _now() - t;
        runs.add({
          'load': load,
          'render': render,
          'text': text,
          'pages': n,
          'chars': chars,
        });
        await doc.destroy();
      } catch (error) {
        runs.add({'error': '$error'});
      }
    }
    results.add({'url': url, 'runs': runs});
  }
  globalContext['__benchResult'] = jsonEncode({
    'lib': 'dart',
    'workerStartup': workerStartup,
    'results': results,
  }).toJS;
  web.document.title = 'done';
}
