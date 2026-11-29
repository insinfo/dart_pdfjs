// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
// Ported from pdf.js/web/pdf_page_view.js.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_pdfjs/pdfjs.dart' as pdfjs;
import 'package:dart_pdfjs/pdfjs_web.dart'
    show AnnotationCommentManager, AnnotationEditorUIManager, TextLayerImages;
import 'package:dart_pdfjs/src/display/display_utils.dart' show PixelsPerInch;
import 'package:dart_pdfjs/src/display/optional_content_config.dart';
import 'package:dart_pdfjs/src/shared/util.dart' show AnnotationMode;
import 'package:web/web.dart' as web;

import 'annotation_editor_layer_builder.dart';
import 'annotation_layer_builder.dart';
import 'app_options.dart';
import 'autolinker.dart';
import 'base_download_manager.dart';
import 'base_pdf_page_view.dart';
import 'draw_layer_builder.dart';
import 'event_utils.dart';
import 'l10n.dart';
import 'layer_page_adapter.dart';
import 'pdf_link_service.dart';
import 'pdf_page_detail_view.dart';
import 'pdf_rendering_queue.dart';
import 'pdf_scripting_manager.dart' show ScriptingPageView;
import 'pdf_viewer_navigation.dart' show BufferedPageView;
import 'renderable_view.dart';
import 'struct_tree_layer_builder.dart';
import 'text_accessibility.dart';
import 'text_highlighter.dart';
import 'text_layer_builder.dart';
import 'ui_utils.dart';
import 'xfa_layer_builder.dart';

/// The object that is used to lookup the necessary layer-properties.
///
/// Mirrors the getter-based `_layerProperties` object that `PDFViewer`
/// shares with all of its page views: values are read lazily, at the time a
/// layer is created.
abstract interface class PDFPageViewLayerProperties {
  AnnotationEditorUIManager? get annotationEditorUIManager;
  pdfjs.AnnotationStorage? get annotationStorage;
  Object? get downloadManager;
  bool get enableComment;
  bool get enableScripting;
  Future<Map<String, List<Map<String, dynamic>>>?>? get fieldObjectsPromise;
  TextHighlighterFindController? get findController;
  Future<bool>? get hasJSActionsPromise;
  PDFLinkService get linkService;
}

/// Default layer properties, used when a page view isn't owned by a viewer
/// (upstream's `DEFAULT_LAYER_PROPERTIES` of the COMPONENTS build).
final class DefaultPDFPageViewLayerProperties
    implements PDFPageViewLayerProperties {
  DefaultPDFPageViewLayerProperties({PDFLinkService? linkService})
      : linkService = linkService ?? PDFLinkService();

  @override
  AnnotationEditorUIManager? get annotationEditorUIManager => null;
  @override
  pdfjs.AnnotationStorage? get annotationStorage => null;
  @override
  Object? get downloadManager => null;
  @override
  bool get enableComment => false;
  @override
  bool get enableScripting => false;
  @override
  Future<Map<String, List<Map<String, dynamic>>>?>? get fieldObjectsPromise =>
      null;
  @override
  TextHighlighterFindController? get findController => null;
  @override
  Future<bool>? get hasJSActionsPromise => null;
  @override
  final PDFLinkService linkService;
}

/// Creates the typed layer contract for a page, see [LayerPage].
typedef LayerPageFactory = LayerPage Function(pdfjs.PDFPageProxy page);

LayerPage _defaultLayerPage(pdfjs.PDFPageProxy page) => PDFPageLayerAdapter(
      page: page,
      annotations: (intent) => page.getAnnotations(intent: intent),
      structTree: page.getStructTree,
      xfa: page.getXfa,
    );

/// Options accepted by [PDFPageView], see `PDFPageViewOptions` upstream.
final class PDFPageViewOptions {
  const PDFPageViewOptions({
    required this.eventBus,
    required this.id,
    required this.defaultViewport,
    this.container,
    this.scale = 0,
    this.optionalContentConfigPromise,
    this.renderingQueue,
    this.textLayerMode = TextLayerMode.enable,
    this.annotationMode = AnnotationMode.enableForms,
    this.imageResourcesPath = '',
    this.maxCanvasPixels,
    this.maxCanvasDim,
    this.capCanvasAreaFactor,
    this.enableDetailCanvas = true,
    this.imagesRightClickMinSize = -1,
    this.enableOptimizedPartialRendering = false,
    this.pageColors,
    this.l10n,
    this.layerProperties,
    this.commentManager,
    this.layerPageFactory,
    this.enableAutoLinking = true,
    this.isPureXfa = false,
    this.minDurationToUpdateCanvas = const Duration(milliseconds: 500),
    this.abortSignal,
  });

  /// The viewer element.
  final web.HTMLDivElement? container;

  /// The application event bus.
  final EventBus eventBus;

  /// The page unique ID (normally its number).
  final int id;

  /// The page scale display; `0` selects the default scale.
  final double scale;

  /// The page viewport.
  final pdfjs.PageViewport defaultViewport;

  /// A promise that is resolved with an [OptionalContentConfig] instance.
  final Future<OptionalContentConfig>? optionalContentConfigPromise;

  /// The rendering queue object.
  final PDFRenderingQueue? renderingQueue;

  /// Controls if the text layer used for selection and searching is created.
  /// The constants from [TextLayerMode] should be used.
  final int textLayerMode;

  /// Controls if the annotation layer is created, and if interactive form
  /// elements or `AnnotationStorage`-data are being rendered. The constants
  /// from [AnnotationMode] should be used.
  final int annotationMode;

  /// Path for image resources, mainly for annotation icons. Include trailing
  /// slash.
  final String imageResourcesPath;

  /// The maximum supported canvas size in total pixels, i.e. width * height.
  /// Use `-1` for no limit, or `0` for CSS-only zooming. Defaults to the
  /// `maxCanvasPixels` app option.
  final num? maxCanvasPixels;

  /// The maximum supported canvas dimension, in either width or height. Use
  /// `-1` for no limit. Defaults to the `maxCanvasDim` app option.
  final num? maxCanvasDim;

  /// Cap the canvas area to the viewport increased by the value in percent.
  /// Use `-1` for no limit. Defaults to the `capCanvasAreaFactor` app option.
  final num? capCanvasAreaFactor;

  /// When enabled, if the rendered pages would need a canvas that is larger
  /// than `maxCanvasPixels` or `maxCanvasDim`, it will draw a second canvas on
  /// top of the CSS-zoomed one, that only renders the part of the page that is
  /// close to the viewport.
  final bool enableDetailCanvas;

  /// All images whose width and height are at least this value (in pixels)
  /// will be lazily inserted in the dom to allow right-clicking and saving
  /// them. Use `-1` to disable this.
  final int imagesRightClickMinSize;

  /// When enabled, PDF rendering will keep track of which areas of the page
  /// each PDF operation affects.
  final bool enableOptimizedPartialRendering;

  /// Overwrites background and foreground colors with user defined ones in
  /// order to improve readability in high contrast mode.
  final PageColors? pageColors;

  /// Localization service.
  final L10n? l10n;

  /// The object that is used to lookup the necessary layer-properties.
  final PDFPageViewLayerProperties? layerProperties;

  /// The comment manager instance (its annotation-layer side).
  final AnnotationCommentManager? commentManager;

  /// Builds the [LayerPage] used by the text/annotation/XFA/structure layers.
  final LayerPageFactory? layerPageFactory;

  /// Enable creation of hyperlinks from text that look like URLs.
  final bool enableAutoLinking;

  /// Forces the XFA rendering (otherwise `PDFPageProxy.isPureXfa` is used).
  final bool isPureXfa;

  final Duration minDurationToUpdateCanvas;
  final web.AbortSignal? abortSignal;
}

/// Browser container adapter for the base page view's class list.
final class _DivPageContainer implements PageViewContainer, PageClassList {
  _DivPageContainer(this.div);

  final web.HTMLDivElement div;

  @override
  PageClassList get classes => this;

  @override
  void add(String token) => div.classList.add(token);

  @override
  void remove(Iterable<String> tokens) {
    for (final token in tokens) {
      div.classList.remove(token);
    }
  }

  @override
  bool contains(String token) => div.classList.contains(token);
}

/// Render source that follows the page view's (lazily set) `pdfPage`.
final class _PageViewRenderSource implements PageRenderSource {
  pdfjs.PDFPageProxy? page;

  @override
  Object? get imageCoordinates => page?.imageCoordinates;

  @override
  ViewerRenderTask render(pdfjs.RenderParameters options) {
    final current = page;
    if (current == null) throw StateError('pdfPage is not loaded');
    return PdfJsViewerRenderTask(current.render(options));
  }
}

/// Find controller used when the viewer has none: never highlights.
final class _NoFindController implements TextHighlighterFindController {
  const _NoFindController();
  @override
  bool get highlightMatches => false;
  @override
  bool get highlightAll => false;
  @override
  int get selectedPageIndex => -1;
  @override
  int get selectedMatchIndex => -1;
  @override
  List<int>? matchesForPage(int pageIndex) => null;
  @override
  List<int>? matchLengthsForPage(int pageIndex) => null;
  @override
  void scrollMatchIntoView({
    required web.HTMLElement element,
    required int pageIndex,
    required int matchIndex,
  }) {}
}

final class _UseThumbnailCanvas {
  bool directDrawing = true;
  bool initialOptionalContent = true;
  bool regularAnnotations = true;
}

const Map<String, int> _layersOrder = <String, int>{
  'canvasWrapper': 0,
  'textLayer': 1,
  'annotationLayer': 2,
  'annotationEditorLayer': 3,
  'xfaLayer': 3,
};

/// The rendered view of a single PDF page, with all of its layers.
class PDFPageView extends BasePDFPageView
    implements
        BufferedPageView,
        DetailPageHost,
        DetailRenderableView,
        AutolinkPageView,
        ScriptingPageView,
        TextLayerOwner {
  factory PDFPageView(PDFPageViewOptions options) {
    final div = web.document.createElement('div') as web.HTMLDivElement;
    return PDFPageView._(options, div, _PageViewRenderSource());
  }

  PDFPageView._(
    this._options,
    this.div,
    this._renderSource,
  )   : _layerProperties =
            _options.layerProperties ?? DefaultPDFPageViewLayerProperties(),
        _abortSignal = _options.abortSignal,
        _layerPageFactory = _options.layerPageFactory ?? _defaultLayerPage,
        scale = _options.scale > 0 ? _options.scale : defaultScale,
        viewport = _options.defaultViewport,
        pdfPageRotate = _options.defaultViewport.rotation,
        _optionalContentConfigPromise = _options.optionalContentConfigPromise,
        _textLayerMode = _options.textLayerMode,
        _annotationMode = _options.annotationMode,
        imageResourcesPath = _options.imageResourcesPath,
        enableDetailCanvas = _options.enableDetailCanvas,
        maxCanvasPixels = (_options.maxCanvasPixels ??
                _appOptionNum('maxCanvasPixels', 33554432))
            .toDouble(),
        maxCanvasDim =
            (_options.maxCanvasDim ?? _appOptionNum('maxCanvasDim', 32767))
                .toDouble(),
        capCanvasAreaFactor = (_options.capCanvasAreaFactor ??
                _appOptionNum('capCanvasAreaFactor', 200))
            .toDouble(),
        _enableAutoLinking = _options.enableAutoLinking,
        _isPureXfa = _options.isPureXfa,
        l10n = _options.l10n,
        _container = _options.container,
        super(
          BasePDFPageViewOptions(
            eventBus: _EventBusAdapter(_options.eventBus),
            id: _options.id,
            renderSource: _renderSource,
            container: _DivPageContainer(div),
            canvasFactory: const BrowserDetailCanvasFactory(),
            pageColors: _options.pageColors,
            renderingQueue: _options.renderingQueue,
            enableOptimizedPartialRendering:
                _options.enableOptimizedPartialRendering,
            imagesRightClickMinSize: _options.imagesRightClickMinSize,
            minDurationToUpdateCanvas: _options.minDurationToUpdateCanvas,
          ),
        ) {
    _isStandalone = !(renderingQueue?.hasViewer ?? false);

    div
      ..className = 'page'
      ..setAttribute('data-page-number', '$id')
      ..setAttribute('role', 'region')
      ..setAttribute('data-l10n-id', 'pdfjs-page-landmark')
      ..setAttribute('data-l10n-args', jsonEncode({'page': id}));
    _setDimensions();
    _container?.append(div);

    if (_isStandalone) {
      // Ensure that the various layers always get the correct initial size,
      // see issue 15795.
      _container?.style.setProperty(
        '--scale-factor',
        cssNumber(scale * PixelsPerInch.PDF_TO_CSS_UNITS),
      );

      final background = pageColors?.background;
      if (background != null) {
        _container?.style.setProperty('--page-bg-color', background);
      }

      final optionalContentConfigPromise = _optionalContentConfigPromise;
      if (optionalContentConfigPromise != null) {
        // Ensure that the thumbnails always display the *initial* document
        // state, for documents with optional content.
        _trackInitialOptionalContent(optionalContentConfigPromise);
      }

      // Ensure that Fluent is connected in e.g. the COMPONENTS build.
      // NOTE: upstream creates a `GenericL10n` when none is given; the Dart
      // port keeps localization optional for standalone page views.
      final localization = l10n;
      if (localization != null && _options.l10n == null) {
        unawaited(localization.translate(div));
      }
    }
  }

  final PDFPageViewOptions _options;
  final _PageViewRenderSource _renderSource;
  final PDFPageViewLayerProperties _layerProperties;
  final web.AbortSignal? _abortSignal;
  final LayerPageFactory _layerPageFactory;
  final web.HTMLDivElement? _container;
  late final bool _isStandalone;

  final int _annotationMode;
  final int _textLayerMode;
  final bool _enableAutoLinking;
  final bool _isPureXfa;

  web.HTMLDivElement? _canvasWrapper;
  bool _hasRestrictedScaling = false;
  bool _isEditing = false;
  bool _needsRestrictedScaling = false;
  pdfjs.PageViewport? _originalViewport;
  int? _previousRotation;
  int _scaleRoundX = 1;
  int _scaleRoundY = 1;
  double _userUnit = 1;
  final _UseThumbnailCanvas _useThumbnailCanvas = _UseThumbnailCanvas();
  final List<web.HTMLElement?> _layers = List<web.HTMLElement?>.filled(4, null);

  /// The page element.
  final web.HTMLDivElement div;

  pdfjs.PDFPageProxy? pdfPage;
  LayerPage? _layerPage;
  String? pageLabel;
  int rotation = 0;
  double scale;
  pdfjs.PageViewport viewport;
  int pdfPageRotate;
  Future<OptionalContentConfig>? _optionalContentConfigPromise;
  OptionalContentConfig? _optionalContentConfig;
  final String imageResourcesPath;
  final bool enableDetailCanvas;
  @override
  final double maxCanvasPixels;
  final double maxCanvasDim;
  @override
  final double capCanvasAreaFactor;
  final L10n? l10n;
  pdfjs.OutputScale? outputScale;

  AnnotationLayerBuilder? annotationLayer;
  AnnotationEditorLayerBuilder? annotationEditorLayer;
  TextLayerBuilder? textLayer;
  XfaLayerBuilder? xfaLayer;
  StructTreeLayerBuilder? structTreeLayer;
  DrawLayerBuilder? drawLayer;
  TextAccessibilityManager? _accessibilityManager;
  TextHighlighter? _textHighlighterInstance;
  Map<String, web.HTMLCanvasElement>? _annotationCanvasMap;

  @override
  PDFPageDetailView? detailView;

  static num _appOptionNum(String name, num fallback) {
    final value = AppOptions.get(name);
    return value is num ? value : fallback;
  }

  EventBus get _eventBus => _options.eventBus;

  @override
  String get renderingId => 'page$id';

  /// The options used to create the detail view, sharing this page's div.
  @override
  BasePDFPageViewOptions get baseViewOptions => BasePDFPageViewOptions(
        eventBus: eventBus,
        id: id,
        renderSource: _renderSource,
        container: pageContainer,
        canvasFactory: const BrowserDetailCanvasFactory(),
        pageColors: pageColors,
        renderingQueue: renderingQueue,
        enableOptimizedPartialRendering: enableOptimizedPartialRendering,
        imagesRightClickMinSize: -1,
        minDurationToUpdateCanvas: minDurationToUpdateCanvas,
      );

  @override
  bool get pdfPageLoaded => pdfPage != null;

  @override
  Object? get pageRecordedBBoxes => pdfPage?.recordedBBoxes;

  /// The optional content configuration used when rendering.
  Future<OptionalContentConfig>? get optionalContentConfigPromise =>
      _optionalContentConfigPromise;

  /// `true` when the page is pure XFA.
  bool get isPureXfa => _isPureXfa || (pdfPage?.isPureXfa ?? false);

  void _trackInitialOptionalContent(Future<OptionalContentConfig> promise) {
    unawaited(promise.then<void>((optionalContentConfig) {
      if (!identical(promise, _optionalContentConfigPromise)) return;
      _useThumbnailCanvas.initialOptionalContent =
          optionalContentConfig.hasInitialVisibility;
    }, onError: (Object _) {}));
  }

  /// Creates a copy of this page view with a new [id] (used when pages are
  /// copied in the page organizer).
  ///
  /// GAP: `PDFPageProxy.clone(pageIndex)` isn't exposed by the Dart display
  /// API, hence the clone renders through the same page proxy.
  PDFPageView clone(int id) {
    final clone = PDFPageView(PDFPageViewOptions(
      eventBus: _eventBus,
      pageColors: pageColors,
      renderingQueue: renderingQueue,
      enableOptimizedPartialRendering: enableOptimizedPartialRendering,
      minDurationToUpdateCanvas: minDurationToUpdateCanvas,
      defaultViewport: viewport,
      id: id,
      layerProperties: _layerProperties,
      layerPageFactory: _layerPageFactory,
      abortSignal: _abortSignal,
      scale: scale,
      optionalContentConfigPromise: _optionalContentConfigPromise,
      textLayerMode: _textLayerMode,
      annotationMode: _annotationMode,
      imageResourcesPath: imageResourcesPath,
      enableDetailCanvas: enableDetailCanvas,
      maxCanvasPixels: maxCanvasPixels,
      maxCanvasDim: maxCanvasDim,
      capCanvasAreaFactor: capCanvasAreaFactor,
      enableAutoLinking: _enableAutoLinking,
      isPureXfa: _isPureXfa,
      l10n: l10n,
    ));
    final page = pdfPage;
    if (page != null) clone.setPdfPage(page);
    return clone;
  }

  void _addLayer(web.HTMLElement layerDiv, String name) {
    final pos = _layersOrder[name]!;
    final oldDiv = _layers[pos];
    _layers[pos] = layerDiv;
    if (oldDiv != null) {
      oldDiv.replaceWith(layerDiv);
      return;
    }
    for (var i = pos - 1; i >= 0; i--) {
      final layer = _layers[i];
      if (layer != null) {
        layer.after(layerDiv);
        return;
      }
    }
    div.prepend(layerDiv);
  }

  void _setDimensions() {
    final userUnit = viewport.userUnit;
    if (userUnit != _userUnit) {
      if (userUnit != 1) {
        div.style.setProperty('--user-unit', cssNumber(userUnit));
      } else {
        div.style.removeProperty('--user-unit');
      }
      _userUnit = userUnit;
    }
    if (pdfPage != null) {
      if (_previousRotation == viewport.rotation) return;
      _previousRotation = viewport.rotation;
    }

    pdfjs.setLayerDimensions(div, viewport, mustFlip: true, mustRotate: false);
  }

  /// Updates the page number, e.g. after the pages have been reordered.
  void updatePageNumber(int newPageNumber) {
    if (id == newPageNumber) return;
    final oldPageNumber = id;
    id = newPageNumber;
    // TODO: do we set the page label ?
    setPageLabel(pageLabel);
    div
      ..setAttribute('data-page-number', '$newPageNumber')
      ..setAttribute('data-l10n-args', jsonEncode({'page': newPageNumber}));
    // The Dart `TextHighlighter` has an immutable page index, hence a new one
    // is created lazily for the new page number.
    _textHighlighterInstance?.disable();
    _textHighlighterInstance = null;
    // Don't update the page index for the draw layer, since it's just used as
    // an identifier.

    _layerProperties.annotationEditorUIManager?.updatePageIndex(
      oldPageNumber - 1,
      newPageNumber - 1,
    );
  }

  void setPdfPage(Object page) {
    final pdfPage = page as pdfjs.PDFPageProxy;
    // NOTE: upstream registers high-contrast highlight SVG filters through
    // `pdfPage.filterFactory`; the Dart display API has no filter factory yet.
    this.pdfPage = pdfPage;
    _renderSource.page = pdfPage;
    _layerPage = null;
    pdfPageRotate = pdfPage.rotate;

    final totalRotation = (rotation + pdfPageRotate) % 360;
    viewport = pdfPage.getViewport(
      scale: scale * PixelsPerInch.PDF_TO_CSS_UNITS,
      rotation: totalRotation,
    );
    _setDimensions();
    reset();
  }

  LayerPage get _pageLayer => _layerPage ??= _layerPageFactory(pdfPage!);

  @override
  void destroy() {
    reset();
    final page = pdfPage;
    if (page != null && !page.destroyed) page.cleanup();
  }

  /// Removes the page, e.g. after it has been deleted in the page organizer.
  void deleteMe([bool isCut = false]) {
    if (isCut) {
      div.remove();
      return;
    }
    destroy();
    _layerProperties.annotationEditorUIManager?.deletePage(id);
  }

  bool hasEditableAnnotations() =>
      annotationLayer?.hasEditableAnnotations() ?? false;

  /// The page's text highlighter (lazily created, as upstream's `shadow`).
  @override
  TextHighlighter get textHighlighter =>
      _textHighlighterInstance ??= TextHighlighter(
        pageIndex: id - 1,
        eventBus: _eventBus,
        findController:
            _layerProperties.findController ?? const _NoFindController(),
      );

  @override
  web.HTMLDivElement get textLayerDiv => textLayer!.div;

  @override
  void focusTextLayer() => textLayer?.div.focus();

  void _dispatchLayerRendered(String name, Object? error) {
    _eventBus.dispatch(name, <String, Object?>{
      'source': this,
      'pageNumber': id,
      'error': error,
    });
  }

  Future<void> _renderAnnotationLayer() async {
    Object? error;
    try {
      await annotationLayer!.render(
        viewport: viewport,
        intent: 'display',
        structTreeLayer: structTreeLayer,
      );
    } catch (ex) {
      web.console.error('#renderAnnotationLayer: $ex'.toJS);
      error = ex;
    } finally {
      _dispatchLayerRendered('annotationlayerrendered', error);
    }
  }

  Future<void> _renderAnnotationEditorLayer() async {
    Object? error;
    try {
      await annotationEditorLayer!
          .render(viewport: viewport, intent: 'display');
    } catch (ex) {
      web.console.error('#renderAnnotationEditorLayer: $ex'.toJS);
      error = ex;
    } finally {
      _dispatchLayerRendered('annotationeditorlayerrendered', error);
    }
  }

  Future<void> _renderDrawLayer() async {
    try {
      await drawLayer!.render(intent: 'display');
    } catch (ex) {
      web.console.error('#renderDrawLayer: $ex'.toJS);
    }
  }

  Future<void> _renderXfaLayer() async {
    Object? error;
    try {
      final result = await xfaLayer!.render(
        viewport: viewport,
        intent: 'display',
      );
      if (result.textNodes.isNotEmpty) {
        // Given that the following method fetches the text asynchronously we
        // can invoke it *before* appending the xfaLayer to the DOM (below),
        // since a pending search-highlight/scroll operation thus won't run
        // until after the xfaLayer is available in the viewer.
        unawaited(_buildXfaTextContentItems(result.textNodes));
      }
    } catch (ex) {
      web.console.error('#renderXfaLayer: $ex'.toJS);
      error = ex;
    } finally {
      final xfaDiv = xfaLayer?.div;
      if (xfaDiv != null) {
        // Pause translation when inserting the xfaLayer in the DOM.
        l10n?.pause();
        _addLayer(xfaDiv, 'xfaLayer');
        l10n?.resume();
      }
      _dispatchLayerRendered('xfalayerrendered', error);
    }
  }

  Future<void> _renderTextLayer() async {
    final layer = textLayer;
    if (layer == null) return;
    Object? error;
    try {
      final imageCoordinates = this.imageCoordinates;
      await layer.render(
        viewport: viewport,
        images: imageCoordinates is List<double>
            ? TextLayerImages(
                minSize: imagesRightClickMinSize.toDouble(),
                coordinates: imageCoordinates,
                viewport: <String, dynamic>{
                  'rawDims': <String, dynamic>{
                    'pageWidth': viewport.rawDims.pageWidth,
                    'pageHeight': viewport.rawDims.pageHeight,
                  },
                },
                getPageCanvas: () =>
                    (canvas as BrowserDetailPageCanvas?)?.element ??
                    web.HTMLCanvasElement(),
              )
            : null,
      );
    } catch (ex) {
      if (_abortSignal?.aborted ?? false) return;
      web.console.error('#renderTextLayer: $ex'.toJS);
      error = ex;
    }
    _dispatchLayerRendered('textlayerrendered', error);

    unawaited(_renderStructTreeLayer());
  }

  /// The structure tree is currently only supported when the text layer is
  /// enabled and a canvas is used for rendering.
  ///
  /// The structure tree must be generated after the text layer for the
  /// aria-owns to work.
  Future<void> _renderStructTreeLayer() async {
    if (textLayer == null) return;

    final treeDom = await structTreeLayer?.render();
    if (treeDom != null) {
      l10n?.pause();
      structTreeLayer?.updateTextLayer();
      final canvasElement = (canvas as BrowserDetailPageCanvas?)?.element;
      if (canvasElement != null &&
          !identical(treeDom.parentNode, canvasElement)) {
        // Pause translation when inserting the structTree in the DOM.
        canvasElement.append(treeDom);
      }
      l10n?.resume();
    }
    structTreeLayer?.show();
  }

  Future<void> _buildXfaTextContentItems(List<web.Node> textDivs) async {
    final text = await pdfPage!.getTextContent();
    final items = <String>[];
    final rawItems = text['items'];
    if (rawItems is List) {
      for (final item in rawItems) {
        if (item is Map) items.add(item['str']?.toString() ?? '');
      }
    }
    textHighlighter
      ..setTextMapping(textDivs, items)
      ..enable();
  }

  Future<void> _injectLinkAnnotations(Future<void> textLayerPromise) async {
    Object? error;
    try {
      await textLayerPromise;

      final layer = annotationLayer;
      if (layer == null || textLayer == null) {
        return; // Rendering was cancelled while the textLayerPromise resolved.
      }
      await layer.injectLinkAnnotations(Autolinker.processLinks(this));
    } catch (ex) {
      web.console.error('#injectLinkAnnotations: $ex'.toJS);
      error = ex;
    }
    _dispatchLayerRendered('linkannotationsadded', error);
  }

  @override
  void resetCanvas() {
    super.resetCanvas();
    _originalViewport = null;
  }

  /// Resets the page, optionally keeping some of its layers.
  void reset({
    bool keepAnnotationLayer = false,
    bool keepAnnotationEditorLayer = false,
    bool keepXfaLayer = false,
    bool keepTextLayer = false,
    bool keepCanvasWrapper = false,
    bool preserveDetailViewState = false,
  }) {
    final keepPdfBugGroups = pdfPage?.pdfBug ?? false;

    cancelRendering(
      keepAnnotationLayer: keepAnnotationLayer,
      keepAnnotationEditorLayer: keepAnnotationEditorLayer,
      keepXfaLayer: keepXfaLayer,
      keepTextLayer: keepTextLayer,
    );
    renderingState = RenderingState.initial;

    final childNodes = div.childNodes;
    final annotationLayerNode =
        keepAnnotationLayer ? annotationLayer?.div : null;
    final annotationEditorLayerNode =
        keepAnnotationEditorLayer ? annotationEditorLayer?.div : null;
    final xfaLayerNode = keepXfaLayer ? xfaLayer?.div : null;
    final textLayerNode = keepTextLayer ? textLayer?.div : null;
    final canvasWrapperNode = keepCanvasWrapper ? _canvasWrapper : null;
    for (var i = childNodes.length - 1; i >= 0; i--) {
      final node = childNodes.item(i)!;
      if (_isSameNode(node, annotationLayerNode) ||
          _isSameNode(node, annotationEditorLayerNode) ||
          _isSameNode(node, xfaLayerNode) ||
          _isSameNode(node, textLayerNode) ||
          _isSameNode(node, canvasWrapperNode)) {
        continue;
      }
      if (keepPdfBugGroups &&
          node is web.Element &&
          node.classList.contains('pdfBugGroupsLayer')) {
        continue;
      }
      div.removeChild(node);
      for (var index = 0; index < _layers.length; index++) {
        if (_isSameNode(node, _layers[index])) _layers[index] = null;
      }
    }
    div.removeAttribute('data-loaded');

    if (annotationLayerNode != null) {
      // Hide the annotation layer until all elements are resized
      // so they are not displayed on the already resized page.
      annotationLayer!.hide();
    }
    if (annotationEditorLayerNode != null) {
      annotationEditorLayer!.hide();
    }
    if (xfaLayerNode != null) {
      // Hide the XFA layer until all elements are resized
      // so they are not displayed on the already resized page.
      xfaLayer!.hide();
    }
    if (textLayerNode != null) {
      textLayer!.hide();
    }
    structTreeLayer?.hide();

    if (!keepCanvasWrapper && _canvasWrapper != null) {
      _canvasWrapper = null;
      resetCanvas();
    }

    if (!preserveDetailViewState) {
      detailView?.reset(keepCanvas: keepCanvasWrapper);

      // If we are keeping the canvas around we must also keep the `detailView`
      // object, so that next time we need a detail view we'll update the
      // existing canvas rather than creating a new one.
      if (!keepCanvasWrapper) detailView = null;
    }
  }

  static bool _isSameNode(web.Node node, web.Node? other) =>
      other != null && node == other;

  void toggleEditingMode(bool isEditing) {
    // The page can be invisible, consequently there's no annotation layer and
    // we can't know if there are editable annotations.
    // So to avoid any issue when the page is rendered the #isEditing flag must
    // be set.
    _isEditing = isEditing;
    if (!hasEditableAnnotations()) return;
    reset(
      keepAnnotationLayer: true,
      keepAnnotationEditorLayer: true,
      keepXfaLayer: true,
      keepTextLayer: true,
      keepCanvasWrapper: true,
    );
  }

  /// Whether the page is in editing mode (forwarded to rendering upstream).
  bool get isEditing => _isEditing;

  void updateVisibleArea(VisibleArea? visibleArea) {
    if (!enableDetailCanvas) return;
    if (_needsRestrictedScaling && maxCanvasPixels > 0 && visibleArea != null) {
      final detail = detailView ??= PDFPageDetailView(pageView: this);
      detail.update(
        visibleArea: VisibleDetailArea(
          minX: visibleArea.minX.toDouble(),
          minY: visibleArea.minY.toDouble(),
          maxX: visibleArea.maxX.toDouble(),
          maxY: visibleArea.maxY.toDouble(),
        ),
      );
    } else if (detailView != null) {
      detailView!.reset();
      detailView = null;
    }
  }

  /// Update e.g. the scale and/or rotation of the page.
  ///
  /// [scale] `0` keeps the current scale; [drawingDelay] `-1` draws
  /// immediately.
  void update({
    double scale = 0,
    int? rotation,
    Future<OptionalContentConfig>? optionalContentConfigPromise,
    int drawingDelay = -1,
  }) {
    this.scale = scale > 0 ? scale : this.scale;
    if (rotation != null) {
      this.rotation = rotation; // The rotation may be zero.
    }
    if (optionalContentConfigPromise != null) {
      _optionalContentConfigPromise = optionalContentConfigPromise;

      // Ensure that the thumbnails always display the *initial* document
      // state, for documents with optional content.
      _trackInitialOptionalContent(optionalContentConfigPromise);
    }
    _useThumbnailCanvas.directDrawing = true;

    final totalRotation = (this.rotation + pdfPageRotate) % 360;
    viewport = viewport.clone(
      scale: this.scale * PixelsPerInch.PDF_TO_CSS_UNITS,
      rotation: totalRotation,
    );
    _setDimensions();

    if (_isStandalone) {
      _container?.style
          .setProperty('--scale-factor', cssNumber(viewport.scale));
    }

    _computeScale();

    if (canvas != null) {
      final onlyCssZoom = _hasRestrictedScaling && _needsRestrictedScaling;
      final postponeDrawing = drawingDelay >= 0 && drawingDelay < 1000;

      if (postponeDrawing || onlyCssZoom) {
        if (postponeDrawing &&
            !onlyCssZoom &&
            renderingState != RenderingState.finished) {
          cancelRendering(
            keepAnnotationLayer: true,
            keepAnnotationEditorLayer: true,
            keepXfaLayer: true,
            keepTextLayer: true,
            cancelExtraDelay: drawingDelay,
          );
          // It isn't really finished, but once we have finished
          // to postpone, we'll call this.reset(...) which will set
          // the rendering state to INITIAL, hence the next call to
          // PDFViewer.update() will trigger a redraw (if it's mandatory).
          renderingState = RenderingState.finished;
          // Ensure that the thumbnails won't become partially (or fully) blank,
          // if the sidebar is opened before the actual rendering is done.
          _useThumbnailCanvas.directDrawing = false;
        }

        cssTransform(
          redrawAnnotationLayer: true,
          redrawAnnotationEditorLayer: true,
          redrawXfaLayer: true,
          redrawTextLayer: !postponeDrawing,
          hideTextLayer: postponeDrawing,
        );

        // The "pagerendered"-event will be dispatched once the actual
        // rendering is done, hence don't dispatch it here as well.
        if (!postponeDrawing) {
          detailView?.update(underlyingViewUpdated: true);

          dispatchPageRendered(cssTransform: true, isDetailView: false);
        }
        return;
      }
    }
    cssTransform();
    reset(
      keepAnnotationLayer: true,
      keepAnnotationEditorLayer: true,
      keepXfaLayer: true,
      keepTextLayer: true,
      keepCanvasWrapper: true,
      // It will be reset by the .update call below
      preserveDetailViewState: true,
    );

    detailView?.update(underlyingViewUpdated: true);
  }

  void _computeScale() {
    final width = viewport.width, height = viewport.height;
    final outputScale = this.outputScale = pdfjs.OutputScale();

    if (maxCanvasPixels == 0) {
      final invScale = 1 / scale;
      // Use a scale that makes the canvas have the originally intended size
      // of the page.
      outputScale
        ..sx *= invScale
        ..sy *= invScale;
      _needsRestrictedScaling = true;
    } else {
      _needsRestrictedScaling = outputScale.limitCanvas(
        width,
        height,
        maxCanvasPixels,
        maxCanvasDim,
        capCanvasAreaFactor,
      );
      if (_needsRestrictedScaling && enableDetailCanvas) {
        // If we are going to have a high-res detail view, further reduce
        // the canvas resolution to improve rendering performance.
        // When enableOptimizedPartialRendering is enabled the factor can be
        // higher since less data will be rendered and it's more acceptable to
        // have a lower quality (the canvas is exposed less time to the user).
        final factor = enableOptimizedPartialRendering ? 4 : 2;
        outputScale
          ..sx /= factor
          ..sy /= factor;
      }
    }
  }

  /// PLEASE NOTE: Most likely you want to use the [reset] method, rather
  /// than calling this one directly.
  @override
  void cancelRendering({
    bool keepAnnotationLayer = false,
    bool keepAnnotationEditorLayer = false,
    bool keepXfaLayer = false,
    bool keepTextLayer = false,
    int cancelExtraDelay = 0,
  }) {
    super.cancelRendering(cancelExtraDelay: cancelExtraDelay);

    if (textLayer != null && !keepTextLayer) {
      textLayer!.cancel();
      textLayer = null;
    }
    if (annotationLayer != null &&
        (!keepAnnotationLayer || annotationLayer!.div == null)) {
      annotationLayer!.cancel();
      annotationLayer = null;
      _annotationCanvasMap = null;
    }
    if (structTreeLayer != null && textLayer == null) {
      structTreeLayer = null;
    }
    if (annotationEditorLayer != null &&
        (!keepAnnotationEditorLayer || annotationEditorLayer!.div == null)) {
      if (drawLayer != null) {
        drawLayer!.cancel();
        drawLayer = null;
      }
      annotationEditorLayer!.cancel();
      annotationEditorLayer = null;
    }
    if (xfaLayer != null && (!keepXfaLayer || xfaLayer!.div == null)) {
      xfaLayer!.cancel();
      xfaLayer = null;
      _textHighlighterInstance?.disable();
    }
  }

  void cssTransform({
    bool redrawAnnotationLayer = false,
    bool redrawAnnotationEditorLayer = false,
    bool redrawXfaLayer = false,
    bool redrawTextLayer = false,
    bool hideTextLayer = false,
  }) {
    final canvasElement = (canvas as BrowserDetailPageCanvas?)?.element;
    if (canvasElement == null) return;

    final originalViewport = _originalViewport;
    if (originalViewport != null && !identical(viewport, originalViewport)) {
      // The canvas may have been originally rotated; rotate relative to that.
      final relativeRotation =
          (360 + viewport.rotation - originalViewport.rotation) % 360;
      if (relativeRotation == 90 || relativeRotation == 270) {
        final width = viewport.width, height = viewport.height;
        // Scale x and y because of the rotation.
        final scaleX = height / width;
        final scaleY = width / height;
        canvasElement.style.transform = 'rotate(${relativeRotation}deg) '
            'scale(${cssNumber(scaleX)},${cssNumber(scaleY)})';
      } else {
        canvasElement.style.transform =
            relativeRotation == 0 ? '' : 'rotate(${relativeRotation}deg)';
      }
    }

    if (redrawAnnotationLayer && annotationLayer != null) {
      unawaited(_renderAnnotationLayer());
    }
    if (redrawAnnotationEditorLayer && annotationEditorLayer != null) {
      if (drawLayer != null) unawaited(_renderDrawLayer());
      unawaited(_renderAnnotationEditorLayer());
    }
    if (redrawXfaLayer && xfaLayer != null) {
      unawaited(_renderXfaLayer());
    }

    if (textLayer != null) {
      if (hideTextLayer) {
        textLayer!.hide();
        structTreeLayer?.hide();
      } else if (redrawTextLayer) {
        unawaited(_renderTextLayer());
      }
    }
  }

  double get width => viewport.width;

  double get height => viewport.height;

  @override
  List<double> getPagePoint(double x, double y) =>
      viewport.convertToPdfPoint(x, y);

  /// Wrap the canvas so that if it has a CSS transform for high DPI the
  /// overflow will be hidden in Firefox.
  web.HTMLDivElement ensureCanvasWrapper() {
    var canvasWrapper = _canvasWrapper;
    if (canvasWrapper == null) {
      canvasWrapper = _canvasWrapper =
          web.document.createElement('div') as web.HTMLDivElement;
      canvasWrapper.classList.add('canvasWrapper');
      _addLayer(canvasWrapper, 'canvasWrapper');
    }
    return canvasWrapper;
  }

  @override
  void insertDetailCanvas(DetailPageCanvas newCanvas) {
    // If there is already the background canvas, inject this new canvas
    // after it. We cannot simply use .append, as the page might have
    // annotationLayer/annotationEditorLayer/textLayer that need to be on top.
    final canvasWrapper = ensureCanvasWrapper();
    final detailElement = (newCanvas as BrowserDetailPageCanvas).element;
    final pageCanvas = (canvas as BrowserDetailPageCanvas?)?.element;
    if (pageCanvas?.parentNode != null) {
      pageCanvas!.after(detailElement);
    } else {
      canvasWrapper.prepend(detailElement);
    }
  }

  @override
  pdfjs.RenderParameters createDetailRenderParameters({
    required DetailPageCanvas canvas,
    required List<num> transform,
    required bool Function(int index)? operationsFilter,
  }) =>
      _getRenderingContext(
        canvas,
        transform,
        false,
        false,
        operationsFilter,
      );

  /// NOTE: the Dart `RenderParameters` take a resolved optional content
  /// configuration, rather than upstream's promise.
  /// [pageColors] in the `RenderParameters` format.
  late final Map<String, String>? _renderPageColors = () {
    final colors = pageColors;
    if (colors == null) return null;
    return <String, String>{
      if (colors.background != null) 'background': colors.background!,
      if (colors.foreground != null) 'foreground': colors.foreground!,
    };
  }();

  pdfjs.RenderParameters _getRenderingContext(
    DetailPageCanvas canvas,
    List<num>? transform,
    bool recordOperations,
    bool recordImages, [
    bool Function(int index)? operationsFilter,
  ]) {
    final background = pageColors?.background;
    return pdfjs.RenderParameters(
      canvasContext: canvas.renderingContext,
      viewport: viewport,
      transform: transform,
      background:
          background == null || background == 'Canvas' ? '#ffffff' : background,
      annotationMode: _annotationMode,
      optionalContentConfig: _optionalContentConfig,
      annotationStorage: _layerProperties.annotationStorage,
      operationsFilter: operationsFilter,
      annotationCanvasMap: _annotationCanvasMap,
      pageColors: _renderPageColors,
      isEditing: _isEditing,
      recordOperations: recordOperations,
      recordImages: recordImages,
    );
  }

  @override
  Future<void> draw() async {
    if (renderingState != RenderingState.initial) {
      web.console.error('Must be in new state before drawing'.toJS);
      reset(); // Ensure that we reset all state to prevent issues.
    }
    final page = pdfPage;
    final viewport = this.viewport;

    if (page == null) {
      renderingState = RenderingState.finished;
      throw StateError('pdfPage is not loaded');
    }

    renderingState = RenderingState.running;

    // The Dart `RenderParameters` take a resolved optional content
    // configuration, rather than upstream's promise.
    final optionalContentConfigPromise = _optionalContentConfigPromise;
    if (optionalContentConfigPromise != null) {
      try {
        _optionalContentConfig = await optionalContentConfigPromise;
      } catch (_) {
        _optionalContentConfig = null;
      }
      if (renderingState != RenderingState.running ||
          !identical(pdfPage, page)) {
        return; // The rendering was cancelled meanwhile.
      }
    }

    final canvasWrapper = ensureCanvasWrapper();

    if (textLayer == null &&
        _textLayerMode != TextLayerMode.disable &&
        !isPureXfa) {
      _accessibilityManager ??= TextAccessibilityManager();

      textLayer = TextLayerBuilder(
        pdfPage: _pageLayer,
        highlighter: textHighlighter,
        accessibilityManager: _accessibilityManager,
        enablePermissions: _textLayerMode == TextLayerMode.enablePermissions,
        onAppend: (textLayerDiv) {
          // Pause translation when inserting the textLayer in the DOM.
          l10n?.pause();
          _addLayer(textLayerDiv, 'textLayer');
          l10n?.resume();
        },
        abortSignal: _abortSignal,
      );
    }

    if (annotationLayer == null && _annotationMode != AnnotationMode.disable) {
      final properties = _layerProperties;
      final downloadManager = properties.downloadManager;
      annotationLayer = AnnotationLayerBuilder(
        pdfPage: _pageLayer,
        annotationStorage: properties.annotationStorage,
        imageResourcesPath: imageResourcesPath,
        renderForms: _annotationMode == AnnotationMode.enableForms,
        linkService: properties.linkService,
        enableComment: properties.enableComment,
        enableScripting: properties.enableScripting,
        hasJSActions: properties.hasJSActionsPromise,
        fieldObjects: properties.fieldObjectsPromise,
        downloadManager:
            downloadManager is BaseDownloadManager ? downloadManager : null,
        annotationCanvasMap:
            _annotationCanvasMap ??= <String, web.HTMLCanvasElement>{},
        accessibilityManager: _accessibilityManager,
        annotationEditorUIManager: properties.annotationEditorUIManager,
        commentManager: _options.commentManager,
        onAppend: (annotationLayerDiv) {
          _addLayer(annotationLayerDiv, 'annotationLayer');
        },
      );
    }

    final width = viewport.width, height = viewport.height;
    _originalViewport = viewport;

    final created = createCanvas((newCanvas) {
      // Always inject the canvas as the first element in the wrapper.
      canvasWrapper.prepend((newCanvas as BrowserDetailPageCanvas).element);
    });
    final newCanvas = created.canvas as BrowserDetailPageCanvas;
    final prevCanvas = created.previousCanvas;
    newCanvas.element.setAttribute('role', 'presentation');

    if (this.outputScale == null) _computeScale();
    final outputScale = this.outputScale!;
    _hasRestrictedScaling = _needsRestrictedScaling;

    final sfx = approximateFraction(outputScale.sx);
    final sfy = approximateFraction(outputScale.sy);

    final canvasWidth = newCanvas.width =
        floorToDivide(calcRound(width * outputScale.sx), sfx[0]).toInt();
    final canvasHeight = newCanvas.height =
        floorToDivide(calcRound(height * outputScale.sy), sfy[0]).toInt();
    final pageWidth = floorToDivide(calcRound(width), sfx[1]);
    final pageHeight = floorToDivide(calcRound(height), sfy[1]);
    outputScale
      ..sx = canvasWidth / pageWidth
      ..sy = canvasHeight / pageHeight;

    if (_scaleRoundX != sfx[1]) {
      div.style.setProperty('--scale-round-x', '${sfx[1]}px');
      _scaleRoundX = sfx[1];
    }
    if (_scaleRoundY != sfy[1]) {
      div.style.setProperty('--scale-round-y', '${sfy[1]}px');
      _scaleRoundY = sfy[1];
    }

    final recordBBoxes = enableOptimizedPartialRendering &&
        _hasRestrictedScaling &&
        recordedBBoxes == null;

    final recordImages =
        imagesRightClickMinSize != -1 && imageCoordinates == null;

    // Rendering area
    final transform = outputScale.scaled
        ? <num>[outputScale.sx, 0, 0, outputScale.sy, 0, 0]
        : null;
    final resultPromise = drawCanvas(
      _getRenderingContext(newCanvas, transform, recordBBoxes, recordImages),
      onCancel: () {
        prevCanvas?.remove();
        resetCanvas();
      },
      onFinish: (renderTask) {
        // Ensure that the thumbnails won't become partially (or fully) blank,
        // for documents that contain interactive form elements.
        // NOTE: the Dart render task never separates annotations.
        _useThumbnailCanvas.regularAnnotations = true;

        dispatchPageRendered(cssTransform: false, isDetailView: false);
      },
    ).then((_) async {
      if (renderingState != RenderingState.finished) {
        // The rendering has been cancelled.
        return;
      }
      structTreeLayer ??= StructTreeLayerBuilder(_pageLayer, viewport.rawDims);

      final textLayerPromise = _renderTextLayer();

      if (annotationLayer != null) {
        await _renderAnnotationLayer();

        if (_enableAutoLinking &&
            annotationLayer != null &&
            textLayer != null) {
          await _injectLinkAnnotations(textLayerPromise);
        }
      }

      final annotationEditorUIManager =
          _layerProperties.annotationEditorUIManager;
      if (annotationEditorUIManager == null) return;
      final drawBuilder = drawLayer ??= DrawLayerBuilder();
      await _renderDrawLayer();
      drawBuilder.setParent(canvasWrapper);

      if (annotationLayer != null ||
          _annotationMode == AnnotationMode.disable) {
        annotationEditorLayer ??= AnnotationEditorLayerBuilder(
          uiManager: annotationEditorUIManager,
          pageIndex: id - 1,
          l10n: l10n,
          structTreeLayer: structTreeLayer,
          accessibilityManager: _accessibilityManager,
          annotationLayer: annotationLayer?.annotationLayer,
          textLayer: textLayer?.div,
          drawLayer: drawBuilder.getDrawLayer(),
          onAppend: (annotationEditorLayerDiv) {
            _addLayer(annotationEditorLayerDiv, 'annotationEditorLayer');
          },
        );
        unawaited(_renderAnnotationEditorLayer());
      }
    });

    if (isPureXfa) {
      xfaLayer ??= XfaLayerBuilder(
        pdfPage: _pageLayer,
        annotationStorage: _layerProperties.annotationStorage,
        linkService: _layerProperties.linkService,
      );
      unawaited(_renderXfaLayer());
    }

    div.setAttribute('data-loaded', 'true');

    dispatchPageRender();

    return resultPromise;
  }

  void setPageLabel(String? label) {
    pageLabel = label;

    div.setAttribute('data-l10n-args', jsonEncode({'page': pageLabel ?? id}));

    if (pageLabel != null) {
      div.setAttribute('data-page-label', pageLabel!);
    } else {
      div.removeAttribute('data-page-label');
    }
  }

  /// For use by the `PDFThumbnailView.setImage`-method.
  web.HTMLCanvasElement? get thumbnailCanvas {
    final use = _useThumbnailCanvas;
    return use.directDrawing &&
            use.initialOptionalContent &&
            use.regularAnnotations
        ? (canvas as BrowserDetailPageCanvas?)?.element
        : null;
  }

  /// The canvas element of the page, if it has been rendered.
  web.HTMLCanvasElement? get canvasElement =>
      (canvas as BrowserDetailPageCanvas?)?.element;
}

/// Adapts the application [EventBus] to the base page view's contract.
final class _EventBusAdapter implements ViewerEventBus {
  const _EventBusAdapter(this.eventBus);
  final EventBus eventBus;
  @override
  void dispatch(String name, Map<String, Object?> detail) =>
      eventBus.dispatch(name, detail);
}
