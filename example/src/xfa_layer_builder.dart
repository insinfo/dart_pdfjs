// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
// Ported from pdf.js/web/xfa_layer_builder.js.

import 'dart:js_interop';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:dart_pdfjs/src/display/xfa_layer.dart';
import 'package:web/web.dart' as web;

import 'layer_page_adapter.dart';
import 'pdf_link_service.dart';

/// The result of [XfaLayerBuilder.render]: the first rendering returns the
/// text nodes that can be used with the `TextHighlighter`.
final class XfaRenderResult {
  const XfaRenderResult(this.textNodes);
  final List<web.Text> textNodes;
}

/// Exposes the viewer [PDFLinkService] through the XFA layer contract.
final class _XfaLinkService implements XfaLayerLinkService {
  const _XfaLinkService(this.service);
  final PDFLinkService service;

  @override
  void addLinkAttributes(
    web.HTMLAnchorElement link,
    String url, {
    bool newWindow = false,
  }) =>
      service.addLinkAttributes(
        HtmlAnchorElementAdapter(link),
        url,
        newWindow: newWindow,
      );
}

/// Owns one XFA overlay and preserves PDF.js display/print semantics.
final class XfaLayerBuilder {
  XfaLayerBuilder({
    required this.pdfPage,
    required this.linkService,
    this.annotationStorage,
    this.xfaHtml,
  });

  final LayerPage pdfPage;
  final AnnotationStorage? annotationStorage;
  final PDFLinkService linkService;
  final Map<String, Object?>? xfaHtml;
  web.HTMLDivElement? div;
  bool _cancelled = false;

  bool get cancelled => _cancelled;

  /// Resolved when rendering of the XFA layer is complete.
  Future<XfaRenderResult> render({
    required PageViewport viewport,
    String intent = 'display',
  }) async {
    if (intent == 'print') {
      // Create an xfa layer div and render the form
      final container =
          div = web.document.createElement('div') as web.HTMLDivElement;
      final source = xfaHtml;
      if (source == null) return const XfaRenderResult(<web.Text>[]);
      return _render(container, source, viewport, intent);
    }

    // intent === "display"
    final source = await pdfPage.getXfa();
    if (_cancelled || source == null) {
      return const XfaRenderResult(<web.Text>[]);
    }

    final current = div;
    if (current != null) {
      XfaLayer.update(_parameters(current, source, viewport, intent));
      return const XfaRenderResult(<web.Text>[]);
    }
    // Create an xfa layer div and render the form
    final container =
        div = web.document.createElement('div') as web.HTMLDivElement;
    return _render(container, source, viewport, intent);
  }

  XfaLayerParameters _parameters(
    web.HTMLDivElement container,
    Map<String, Object?> source,
    PageViewport viewport,
    String intent,
  ) =>
      XfaLayerParameters(
        viewport: viewport.clone(dontFlip: true),
        div: container,
        xfaHtml: source,
        annotationStorage: annotationStorage,
        linkService: _XfaLinkService(linkService),
        intent: intent,
      );

  XfaRenderResult _render(
    web.HTMLDivElement container,
    Map<String, Object?> source,
    PageViewport viewport,
    String intent,
  ) =>
      XfaRenderResult(
        XfaLayer.render(_parameters(container, source, viewport, intent))
            .textDivs,
      );

  void cancel() => _cancelled = true;

  void hide() => div?.hidden = true.toJS;
}
