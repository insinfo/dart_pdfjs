// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `web/annotation_editor_layer_builder.js`.
library;

import 'dart:js_interop';

import 'package:dart_pdfjs/pdfjs_web.dart'
    show
        AnnotationEditorLayer,
        AnnotationEditorUIManager,
        DrawLayer,
        EditorAccessibilityManager,
        EditorAnnotationLayer,
        EditorL10n,
        EditorStructTreeLayer,
        PageViewport;
import 'package:web/web.dart' as web;

typedef AnnotationEditorLayerAppended = void Function(
  web.HTMLDivElement element,
);

/// Creates, updates, pauses and destroys the editor layer for one PDF page.
class AnnotationEditorLayerBuilder {
  final EditorAnnotationLayer? _annotationLayer;

  final DrawLayer? _drawLayer;

  final AnnotationEditorLayerAppended? _onAppend;

  final EditorStructTreeLayer? _structTreeLayer;

  /// The text layer div.
  final web.HTMLElement? _textLayer;

  final AnnotationEditorUIManager _uiManager;

  int pageIndex;

  final EditorAccessibilityManager? accessibilityManager;

  // NOTE: upstream falls back to a `GenericL10n` instance in the GENERIC
  // build; the viewer always provides one here.
  final EditorL10n? l10n;

  AnnotationEditorLayer? annotationEditorLayer;

  web.HTMLDivElement? div;

  bool _cancelled = false;

  AnnotationEditorLayerBuilder({
    required AnnotationEditorUIManager uiManager,
    required this.pageIndex,
    this.accessibilityManager,
    this.l10n,
    EditorAnnotationLayer? annotationLayer,
    web.HTMLElement? textLayer,
    DrawLayer? drawLayer,
    AnnotationEditorLayerAppended? onAppend,
    EditorStructTreeLayer? structTreeLayer,
  })  : _uiManager = uiManager,
        _annotationLayer = annotationLayer,
        _textLayer = textLayer,
        _drawLayer = drawLayer,
        _onAppend = onAppend,
        _structTreeLayer = structTreeLayer;

  bool get cancelled => _cancelled;

  void updatePageIndex(int newPageIndex) {
    pageIndex = newPageIndex;
    // NOTE: upstream also calls `annotationEditorLayer?.updatePageIndex()`,
    // which `AnnotationEditorLayer` doesn't define: the layer page index is
    // updated by `AnnotationEditorUIManager.updatePageIndex()`.
  }

  Future<void> render({
    required PageViewport viewport,
    String intent = 'display',
  }) async {
    if (intent != 'display') {
      return;
    }

    if (_cancelled) {
      return;
    }

    final clonedViewport = viewport.clone(dontFlip: true);
    if (this.div != null) {
      annotationEditorLayer!.update(viewport: clonedViewport);
      show();
      return;
    }

    // Create an AnnotationEditor layer div
    final div =
        this.div = web.document.createElement('div') as web.HTMLDivElement;
    div
      ..className = 'annotationEditorLayer'
      ..hidden = true.toJS
      ..dir = _uiManager.direction;
    _onAppend?.call(div);

    final layer = annotationEditorLayer = AnnotationEditorLayer(
      uiManager: _uiManager,
      div: div,
      structTreeLayer: _structTreeLayer,
      accessibilityManager: accessibilityManager,
      pageIndex: pageIndex,
      l10n: l10n,
      viewport: clonedViewport,
      annotationLayer: _annotationLayer,
      textLayer: _textLayer,
      drawLayer: _drawLayer,
    );

    await layer.render(viewport: clonedViewport);
    show();
  }

  void cancel() {
    _cancelled = true;

    if (div == null) {
      return;
    }
    annotationEditorLayer!.destroy();
  }

  void hide() {
    final div = this.div;
    if (div == null) {
      return;
    }
    annotationEditorLayer!.pause(true);
    div.hidden = true.toJS;
  }

  void show() {
    final div = this.div;
    if (div == null || annotationEditorLayer!.isInvisible) {
      return;
    }
    div.hidden = false.toJS;
    annotationEditorLayer!.pause(false);
  }
}
