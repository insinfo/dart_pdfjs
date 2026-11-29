# dart_pdfjs

[![CI](https://github.com/insinfo/dart_pdfjs/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/insinfo/dart_pdfjs/actions/workflows/ci.yml)

A pure Dart port of [Mozilla PDF.js](https://github.com/mozilla/pdf.js): the
PDF parser and renderer, its Web Worker, the DOM layers and annotation editor,
and the complete viewer application. It targets web applications and uses
`package:web` with `dart:js_interop`; deprecated `dart:html` APIs are not used.
The core (parsing, text extraction, saving) also runs on the Dart VM.

Features ported from PDF.js:

- **Parsing:** every PDF filter (Flate, LZW, ASCII85/Hex, RunLength, CCITT,
  JBIG2, JPEG, JPEG 2000), object streams, broken-xref recovery, encrypted
  documents (RC4, AES-128, AES-256; user/owner passwords).
- **Rendering:** a Canvas 2D renderer with embedded Type1/CFF/TrueType/Type3
  fonts, CID CMaps, vertical text, shadings and patterns, transparency groups,
  soft masks, blend modes, optional content (layers) and high-contrast colors.
- **Layers:** text selection layer, annotation layer (links, popups, AcroForm
  widgets bound to an `AnnotationStorage`), XFA forms, structure tree.
- **Editing:** the annotation editor (free text, ink, highlight, stamp,
  signature), saving forms and new annotations with incremental updates, and
  page extraction/reordering/merging.
- **Workers:** parsing in a dedicated Web Worker, with an automatic in-thread
  fallback.
- **Viewer:** `example/` contains the PDF.js viewer ported to Dart (toolbar,
  sidebar with thumbnails/outline/attachments/layers, find bar, presentation
  mode, printing, editing tools).

Not ported, by design: Node.js-specific code and the Firefox / Chrome-extension
/ GeckoView integrations. WebAssembly (PostScript functions, the PDFium JBIG2
decoders) and WebGPU are used in browsers when enabled, with pure Dart
fallbacks everywhere; ICC color management is a pure Dart port of qcms. PDF
JavaScript (form scripts) has no JavaScript engine in Dart; the scripting object
model is ported and script evaluation is pluggable.

## Installation

```shell
dart pub add dart_pdfjs
```

```dart
import 'package:dart_pdfjs/pdfjs.dart';
```

This package is unrelated to [`pdfjs`](https://pub.dev/packages/pdfjs), which
provides JavaScript bindings for the original pdf.js library. `dart_pdfjs`
reimplements the parser and renderer in Dart and needs no pdf.js script.

## Render a PDF in the browser

```dart
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:web/web.dart' as web;

Future<void> renderFirstPage(Uint8List pdfBytes) async {
  final document = await getDocument(pdfBytes).promise;
  final page = await document.getPage(1);
  final viewport = page.getViewport(scale: 1.5);

  final canvas = web.document.querySelector('#pdf') as web.HTMLCanvasElement
    ..width = viewport.width.ceil()
    ..height = viewport.height.ceil();
  final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;

  await page
      .render(RenderParameters(
        canvasContext: context,
        viewport: viewport,
      ))
      .promise;
}
```

URLs can also be loaded directly in browser builds with
`getDocument('https://example.com/document.pdf')`, subject to normal CORS
rules.

Applications with their own networking layer can subclass
`PDFDataRangeTransport`, feed progressive/range bytes through its `onData*`
methods, and consume them with `PDFDataTransportStream`.

## Parse PDFs in a Web Worker

As in pdf.js, parsing, font translation and operator-list generation can run
in a dedicated Web Worker so that the page stays responsive. Compile a worker
entry point once:

```dart
// web/pdf.worker.dart
import 'package:dart_pdfjs/pdf_worker.dart';

void main() => runPdfWorker();
```

```shell
dart compile js -O2 web/pdf.worker.dart -o web/pdf.worker.js
```

and point the API to it before loading documents:

```dart
GlobalWorkerOptions.workerSrc = 'pdf.worker.js';
final document = await getDocument(bytes).promise;
```

Without a worker script (or when it can't be loaded) the same worker protocol
runs on the main thread ("fake worker"), so the API behaves identically. A
`PDFWorker` can also be created explicitly and shared between documents with
`getDocument({'data': bytes, 'worker': worker})`.

## Requirements

- Dart SDK 3.6 or newer
- Chrome for DOM-specific tests
- PowerShell 7 (`pwsh`) for the safe test runner

## Development

Install dependencies and analyze the project:

```powershell
dart pub get
dart analyze
```

Always use the project test runner instead of invoking `dart test` directly.
It removes the large `dart_test.kernel.*` directories left in the system temp
folder after every run, clears `.dart_tool/test` before the next run, and on
Windows terminates browser/compiler descendants left by that invocation. Runs
time out after 15 minutes by default; set `PDFJS_TEST_TIMEOUT_MINUTES` to a
smaller positive value on resource-constrained machines.

```powershell
# VM suite
./tool/run_tests.ps1

# DOM/Chrome suites (same list as CI); the worker tests need the compiled
# test worker, otherwise they are skipped.
dart compile js test/fixtures/pdf_worker.dart -o build/test_worker/pdf.worker.js
./tool/run_tests.ps1 `
  test/display/canvas_factory_test.dart `
  test/display/svg_factory_test.dart `
  test/display/binary_data_factory_test.dart `
  test/display/text_layer_images_test.dart `
  test/display/fetch_stream_test.dart `
  test/display/network_test.dart `
  test/display/text_layer_test.dart `
  test/display/touch_manager_test.dart `
  test/display/canvas_test.dart `
  test/display/canvas_advanced_test.dart `
  test/display/canvas_patterns_test.dart `
  test/display/canvas_render_test.dart `
  test/display/canvas_dependency_tracker_test.dart `
  test/display/annotation_layer_test.dart `
  test/display/api_browser_test.dart `
  test/display/pdf_worker_browser_test.dart `
  test/display/xfa_layer_test.dart `
  test/display/webgpu_test.dart `
  test/display/mouse_event_coordinates_test.dart `
  test/display/editor `
  test/core/postscript_wasm_compiler_browser_test.dart `
  test/core/jbig2_ccittfax_wasm_browser_test.dart `
  test/viewer -p chrome
```

The detailed porting status and conversion rules are tracked in
[doc/ROTEIRO_PORTE.md](doc/ROTEIRO_PORTE.md) (Portuguese).

## Source and attribution

The reference implementation is Mozilla PDF.js. Ported files retain their
original Mozilla copyright notices where applicable. This project is licensed
under the Apache License 2.0; see [LICENSE](LICENSE).
