// Copyright 2016 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Entry point of the example viewer: the Dart port of `web/viewer.html` +
/// `web/viewer.js`.
library;

import 'package:dart_pdfjs/pdfjs_web.dart';

import 'src/app_options.dart';
import 'src/viewer.dart';

void main() {
  // Parse PDFs in a dedicated worker (compiled from example/pdf.worker.dart).
  // pdf.js falls back to the main thread when the script can't be loaded.
  GlobalWorkerOptions.workerSrc = 'pdf.worker.js';

  // The example is served from the repository root (see README.md), hence
  // the resources of the reference checkout are used.
  const reference = '../referencia/pdf.js-master';
  AppOptions.setAll(<String, Object?>{
    // `PDFViewerApplication.open` copies the worker options to
    // `GlobalWorkerOptions`.
    'workerSrc': 'pdf.worker.js',
    'defaultUrl': '$reference/web/compressed.tracemonkey-pldi-09.pdf',
    'cMapUrl': '$reference/external/bcmaps/',
    'standardFontDataUrl': '$reference/external/standard_fonts/',
    'iccUrl': '$reference/external/iccs/',
  });

  bootstrapViewer();
}
