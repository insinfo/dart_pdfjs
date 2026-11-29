// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
// Ported from pdf.js/web/pdf_single_page_viewer.js.

import 'pdf_viewer.dart';
import 'ui_utils.dart';

/// A [PDFViewer] that always displays a single page, i.e. that is locked to
/// `ScrollMode.page` and `SpreadMode.none`.
class PDFSinglePageViewer extends PDFViewer {
  PDFSinglePageViewer(super.options);

  @override
  int get defaultScrollMode => ScrollMode.page;

  @override
  int get defaultSpreadMode => SpreadMode.none;

  @override
  set scrollMode(int mode) {}

  @override
  void updateScrollModeLayout([int? pageNumber]) {}

  @override
  set spreadMode(int mode) {}

  @override
  void updateSpreadModeLayout([int? pageNumber]) {}
}
