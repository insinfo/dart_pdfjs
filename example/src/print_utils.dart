// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

/// Port of `web/print_utils.js`, plus the data contracts shared by the print
/// services ([PageOverview], [PrintDocument], [PrintService]).
library;

import 'dart:async';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:web/web.dart' as web;

import 'layer_page_adapter.dart';
import 'l10n.dart';
import 'overlay_manager.dart';
import 'pdf_link_service.dart';
import 'xfa_layer_builder.dart';

/// The size of one page, as produced by `PDFViewer.getPagesOverview()`.
///
/// [width] and [height] are in PDF points (1/72 inch) and already account for
/// the page rotation; [rotation] is the rotation (in degrees) used to render
/// the page for printing.
final class PageOverview {
  const PageOverview({
    required this.width,
    required this.height,
    required this.rotation,
  });

  final double width;
  final double height;
  final int rotation;

  @override
  String toString() =>
      'PageOverview(width: $width, height: $height, rotation: $rotation)';
}

/// The document, as far as XFA printing is concerned.
abstract interface class XfaPrintDocument {
  /// The XFA HTML tree of all the pages (`{children: [page, ...]}`), or
  /// `null` for a non-XFA document.
  Map<String, dynamic>? get allXfaHtml;

  AnnotationStorage get annotationStorage;
}

/// The document, as far as printing is concerned.
abstract interface class PrintDocument implements XfaPrintDocument {
  int get numPages;

  bool get isPureXfa;

  Future<PDFPageProxy> getPage(int pageNumber);

  /// The optional content configuration used when rendering for [intent];
  /// `null` when everything is visible.
  Future<OptionalContentConfig?> getOptionalContentConfig({
    String intent = 'display',
  });
}

/// Adapts a [PDFDocumentProxy] to [PrintDocument].
///
/// [isPureXfa] and [allXfaHtml] default to the document's values.
final class PDFDocumentPrintAdapter implements PrintDocument {
  PDFDocumentPrintAdapter(
    this.document, {
    bool? isPureXfa,
    Map<String, dynamic>? allXfaHtml,
  })  : isPureXfa = isPureXfa ?? document.isPureXfa,
        allXfaHtml = allXfaHtml ?? document.allXfaHtml;

  final PDFDocumentProxy document;

  @override
  final bool isPureXfa;

  @override
  final Map<String, dynamic>? allXfaHtml;

  @override
  int get numPages => document.numPages;

  @override
  AnnotationStorage get annotationStorage => document.annotationStorage;

  @override
  Future<PDFPageProxy> getPage(int pageNumber) => document.getPage(pageNumber);

  @override
  Future<OptionalContentConfig?> getOptionalContentConfig({
    String intent = 'display',
  }) =>
      document.getOptionalContentConfig(intent: intent);
}

/// A print job created by a [BasePrintServiceFactory].
abstract interface class PrintService {
  /// Prepares the document for printing (e.g. the `@page` size rule).
  void layout();

  /// Renders all the pages into the print container.
  Future<void> renderPages();

  /// Opens the browser print dialog.
  Future<void> performPrint();

  /// Releases the resources of this print job.
  void destroy();
}

/// Creates print services.
///
/// In PDF.js the factory only has static members; Dart has no abstract static
/// members, hence an interface implemented by a (const) instance.
abstract interface class BasePrintServiceFactory {
  /// Initializes the global state of the print service, given the viewer
  /// application parts it needs.
  void initGlobals({
    required OverlayManager overlayManager,
    L10n? l10n,
    web.HTMLDialogElement? dialog,
    web.HTMLElement? cancelButton,
  });

  bool get supportsPrinting;

  PrintService createPrintService({
    required PrintDocument pdfDocument,
    required List<PageOverview> pagesOverview,
    required web.HTMLElement printContainer,
    int? printResolution,
    Future<AnnotationStorage?>? printAnnotationStoragePromise,
  });
}

/// Renders the XFA pages of [pdfDocument] into [printContainer].
void getXfaHtmlForPrinting(
  web.HTMLElement printContainer,
  XfaPrintDocument pdfDocument,
) {
  final xfaHtml = pdfDocument.allXfaHtml;
  final children = xfaHtml?['children'];
  if (children is! List) {
    return;
  }
  final linkService = SimpleLinkService();
  final scale = (PixelsPerInch.PDF_TO_CSS_UNITS * 100).round() / 100;

  for (final rawPage in children) {
    if (rawPage is! Map) continue;
    final xfaPage = Map<String, dynamic>.from(rawPage);
    final page = web.document.createElement('div') as web.HTMLDivElement;
    page.className = 'xfaPrintedPage';
    printContainer.append(page);

    final builder = XfaLayerBuilder(
      pdfPage: const _NoXfaPage(),
      annotationStorage: pdfDocument.annotationStorage,
      linkService: linkService,
      xfaHtml: xfaPage,
    );
    final viewport = getXfaPageViewport(xfaPage, scale: scale);

    // With the "print" intent the layer is built synchronously.
    unawaited(builder.render(viewport: viewport, intent: 'print'));
    final div = builder.div;
    if (div != null) page.append(div);
  }
}

/// The `pdfPage: null` of the JavaScript code: when printing, the XFA tree is
/// provided directly to the layer builder, so the page is never queried.
final class _NoXfaPage implements LayerPage {
  const _NoXfaPage();

  @override
  Future<List<Map<String, dynamic>>> getAnnotations({
    String intent = 'display',
  }) async =>
      const <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>?> getStructTree() async => null;

  @override
  Future<Map<String, dynamic>> getTextContent({
    bool includeMarkedContent = true,
    bool disableNormalization = true,
  }) async =>
      <String, dynamic>{'items': const <Object?>[], 'styles': const {}};

  @override
  Future<Map<String, dynamic>?> getXfa() async => null;
}
