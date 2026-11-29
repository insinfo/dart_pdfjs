// Copyright 2026. Apache License 2.0.

/// Entry point of the dart_pdfjs Web Worker (port of pdf.js `pdf.worker.js`).
///
/// Compile a Dart program that calls [runPdfWorker] to JavaScript and point
/// [GlobalWorkerOptions.workerSrc] to the result:
///
/// ```dart
/// // web/pdf.worker.dart
/// import 'package:dart_pdfjs/pdf_worker.dart';
///
/// void main() => runPdfWorker();
/// ```
///
/// ```shell
/// dart compile js -O2 web/pdf.worker.dart -o web/pdf.worker.js
/// ```
///
/// PDF parsing, font translation and operator-list generation then run off
/// the main thread. Without a worker script the documents are parsed on the
/// main thread ("fake worker").
library;

import 'src/core/worker.dart';
import 'src/display/pdf_worker_port_stub.dart'
    if (dart.library.js_interop) 'src/display/pdf_worker_port_web.dart'
    as platform;

export 'src/display/worker_options.dart' show GlobalWorkerOptions;

/// Starts serving the PDF worker protocol from the current dedicated worker.
void runPdfWorker() {
  if (!platform.isWorkerGlobalScope) {
    throw StateError(
      'runPdfWorker() must be called from a dedicated Web Worker.',
    );
  }
  WorkerMessageHandler.initializeFromPort(platform.workerGlobalScopePort());
}
