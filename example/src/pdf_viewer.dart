// Copyright 2014 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
// Ported from pdf.js/web/pdf_viewer.js.

import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:dart_pdfjs/pdfjs.dart' as pdfjs;
import 'package:dart_pdfjs/pdfjs_web.dart'
    show
        AnnotationEditorUIManager,
        EditorAltTextManager,
        EditorPageColors,
        EditorSignatureManager,
        EditorUndoBarDelegate,
        registerDefaultEditorTypes;
import 'package:dart_pdfjs/src/display/display_utils.dart' show PixelsPerInch;
import 'package:dart_pdfjs/src/display/optional_content_config.dart';
import 'package:dart_pdfjs/src/shared/util.dart'
    show AnnotationEditorType, AnnotationMode, PermissionFlag;
import 'package:web/web.dart' as web;

import 'base_pdf_page_view.dart' show PageColors;
import 'comment_manager.dart';
import 'event_utils.dart';
import 'l10n.dart';
import 'ml_manager.dart';
import 'pdf_find_controller.dart';
import 'pdf_link_service.dart';
import 'pdf_page_detail_view.dart';
import 'pdf_page_view.dart';
import 'pdf_presentation_mode.dart';
import 'pdf_rendering_queue.dart';
import 'pdf_scripting_manager.dart';
import 'pdf_text_extractor.dart';
import 'pdf_viewer_navigation.dart';
import 'print_utils.dart';
import 'renderable_view.dart';
import 'text_highlighter.dart';
import 'ui_utils.dart';
import 'viewer_document.dart';

export 'pdf_viewer_navigation.dart' show PDFPageViewBuffer;

const int _defaultCacheSize = 10;

abstract final class PagesCountLimit {
  static const int forceScrollModePage = 10000;
  static const int forceLazyPageInit = 5000;
  static const int pauseEagerPageInit = 250;
}

const List<int> _annotationEditorTypes = <int>[
  AnnotationEditorType.disable,
  AnnotationEditorType.none,
  AnnotationEditorType.freetext,
  AnnotationEditorType.highlight,
  AnnotationEditorType.stamp,
  AnnotationEditorType.ink,
  AnnotationEditorType.popup,
  AnnotationEditorType.signature,
  AnnotationEditorType.comment,
];

bool isValidAnnotationEditorMode(int mode) =>
    _annotationEditorTypes.contains(mode) &&
    mode != AnnotationEditorType.disable;

/// The scripting manager, as far as the viewer is concerned.
///
/// The application adapts `PDFScriptingManager` (which consumes a
/// `ScriptingDocument`) to this contract.
abstract interface class PDFViewerScripting {
  Future<void> setDocument(PDFViewerDocument? pdfDocument);
}

/// Mapping between the current and the previous page numbers, used when
/// pages have been edited (reordered, copied, deleted...).
abstract interface class ViewerPagesMapper {
  int get pagesNumber;

  /// The previous page number of the current page [pageNumber]; a negative
  /// value `-n` means that the page is a copy of the previous page `n`.
  int getPrevPageNumber(int pageNumber);
}

/// Payload of the `pagesedited` event.
final class PagesEditedEvent {
  const PagesEditedEvent({
    required this.type,
    this.pagesMapper,
    this.hasBeenCut = false,
    this.pageNumbers = const <int>[],
  });

  final String type;
  final ViewerPagesMapper? pagesMapper;
  final bool hasBeenCut;
  final List<int> pageNumbers;
}

/// The current location in the document, see `updateviewarea`.
final class PDFViewerLocation {
  const PDFViewerLocation({
    required this.pageNumber,
    required this.scale,
    required this.top,
    required this.left,
    required this.rotation,
    required this.pdfOpenParams,
  });

  final int pageNumber;

  /// Either a percentage (num) or a preset scale value (String).
  final Object scale;
  final int top;
  final int left;
  final int rotation;
  final String pdfOpenParams;

  Map<String, Object?> toMap() => <String, Object?>{
        'pageNumber': pageNumber,
        'scale': scale,
        'top': top,
        'left': left,
        'rotation': rotation,
        'pdfOpenParams': pdfOpenParams,
      };
}

/// Options accepted by [PDFViewer], see `PDFViewerOptions` upstream.
final class PDFViewerOptions {
  const PDFViewerOptions({
    required this.container,
    required this.eventBus,
    this.viewer,
    this.viewerAlert,
    this.linkService,
    this.downloadManager,
    this.findController,
    this.altTextManager,
    this.commentManager,
    this.signatureManager,
    this.editorUndoBar,
    this.scriptingManager,
    this.renderingQueue,
    this.textLayerMode = TextLayerMode.enable,
    this.annotationMode = AnnotationMode.enableForms,
    this.annotationEditorMode = AnnotationEditorType.none,
    this.annotationEditorHighlightColors,
    this.enableHighlightFloatingButton = false,
    this.enableUpdatedAddImage = false,
    this.enableNewAltTextWhenAddingImage = false,
    this.imageResourcesPath = '',
    this.enablePrintAutoRotate = false,
    this.removePageBorders = false,
    this.maxCanvasPixels,
    this.maxCanvasDim,
    this.capCanvasAreaFactor,
    this.enableDetailCanvas = true,
    this.enableOptimizedPartialRendering = false,
    this.imagesRightClickMinSize = -1,
    this.l10n,
    this.enablePermissions = false,
    this.pageColors,
    this.mlManager,
    this.supportsPinchToZoom = true,
    this.enableAutoLinking = true,
    this.minDurationToUpdateCanvas = 500,
    this.abortSignal,
  });

  /// The container for the viewer element.
  final web.HTMLDivElement container;

  /// The viewer element; defaults to the first child of [container].
  final web.HTMLDivElement? viewer;
  final web.HTMLElement? viewerAlert;

  /// The application event bus.
  final EventBus eventBus;

  /// The navigation/linking service.
  final PDFLinkService? linkService;

  /// The download manager component.
  final Object? downloadManager;

  /// The find controller component.
  final PDFFindController? findController;

  /// The `AltTextManager` (or `NewAltTextManager`) instance.
  final EditorAltTextManager? altTextManager;

  /// The comment manager instance.
  final CommentManager? commentManager;

  /// The signature manager instance.
  final EditorSignatureManager? signatureManager;

  /// The editor undo bar instance.
  final EditorUndoBarDelegate? editorUndoBar;

  /// The scripting manager component.
  final PDFViewerScripting? scriptingManager;

  /// The rendering queue object.
  final PDFRenderingQueue? renderingQueue;

  /// Controls if the text layer used for selection and searching is created.
  final int textLayerMode;

  /// Controls if the annotation layer is created, and if interactive form
  /// elements or `AnnotationStorage`-data are being rendered.
  final int annotationMode;

  /// Enables the creation and editing of new Annotations.
  final int annotationEditorMode;

  /// A comma separated list of colors to propose to highlight some text.
  final String? annotationEditorHighlightColors;

  final bool enableHighlightFloatingButton;
  final bool enableUpdatedAddImage;
  final bool enableNewAltTextWhenAddingImage;

  /// Path for image resources, mainly for annotation icons. Include trailing
  /// slash.
  final String imageResourcesPath;

  /// Enables automatic rotation of landscape pages upon printing.
  final bool enablePrintAutoRotate;

  /// Removes the border shadow around the pages.
  final bool removePageBorders;
  final num? maxCanvasPixels;
  final num? maxCanvasDim;
  final num? capCanvasAreaFactor;
  final bool enableDetailCanvas;
  final bool enableOptimizedPartialRendering;
  final int imagesRightClickMinSize;

  /// Localization service.
  final L10n? l10n;

  /// Enables PDF document permissions, when they exist.
  final bool enablePermissions;

  /// Overwrites background and foreground colors with user defined ones in
  /// order to improve readability in high contrast mode.
  final PageColors? pageColors;

  /// The ML manager instance (alt-text guessing).
  final ViewerMLManager? mlManager;

  /// Enable zooming on pinch gesture.
  final bool supportsPinchToZoom;

  /// Enable creation of hyperlinks from text that look like URLs.
  final bool enableAutoLinking;

  /// Minimum duration (in milliseconds) to wait before updating the canvas.
  final int minDurationToUpdateCanvas;
  final web.AbortSignal? abortSignal;
}

final class _ScrollModePageState {
  int previousPageNumber = 1;
  bool scrollDown = true;
  final List<PDFPageView> pages = <PDFPageView>[];
}

final class _LayerProperties implements PDFPageViewLayerProperties {
  _LayerProperties(this._viewer);

  final PDFViewer _viewer;

  @override
  AnnotationEditorUIManager? get annotationEditorUIManager =>
      _viewer._annotationEditorUIManager;

  @override
  pdfjs.AnnotationStorage? get annotationStorage =>
      _viewer.pdfDocument?.annotationStorage;

  @override
  Object? get downloadManager => _viewer.downloadManager;

  @override
  bool get enableComment => _viewer._commentManager != null;

  @override
  bool get enableScripting => _viewer._scriptingManager != null;

  @override
  Future<FieldObjects?>? get fieldObjectsPromise =>
      _viewer.pdfDocument?.getFieldObjects();

  @override
  TextHighlighterFindController? get findController {
    final controller = _viewer.findController;
    return controller == null ? null : PDFFindHighlighterAdapter(controller);
  }

  @override
  Future<bool>? get hasJSActionsPromise => _viewer.pdfDocument?.hasJSActions();

  @override
  PDFLinkService get linkService => _viewer.linkService;
}

final RegExp _parseFloatRegExp =
    RegExp(r'^\s*[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?');

/// JavaScript's `parseFloat`, for numbers and strings.
double _parseFloat(Object? value) {
  if (value is num) return value.toDouble();
  if (value is! String) return double.nan;
  final match = _parseFloatRegExp.firstMatch(value);
  return match == null ? double.nan : double.parse(match.group(0)!.trim());
}

/// JavaScript's `isNaN` applied to a scale value string.
bool _isNaNValue(String value) => double.tryParse(value.trim()) == null;

/// JavaScript's `String(value)` for scale values.
String _scaleValueToString(Object value) =>
    value is num ? cssNumber(value) : value.toString();

/// Simple viewer control to display PDF content/pages.
class PDFViewer
    implements
        PDFViewerRenderingTarget,
        PDFLinkViewer,
        PDFPresentationViewer,
        ScriptingPDFViewer,
        TextProvidingViewer {
  PDFViewer(PDFViewerOptions options)
      : container = options.container,
        viewer = options.viewer ??
            options.container.firstElementChild! as web.HTMLDivElement,
        _viewerAlert = options.viewerAlert,
        eventBus = options.eventBus,
        linkService =
            options.linkService ?? PDFLinkService(eventBus: options.eventBus),
        downloadManager = options.downloadManager,
        findController = options.findController,
        _altTextManager = options.altTextManager,
        _commentManager = options.commentManager,
        _signatureManager = options.signatureManager,
        _editorUndoBar = options.editorUndoBar,
        _scriptingManager = options.scriptingManager,
        _textLayerMode = options.textLayerMode,
        _annotationMode = options.annotationMode,
        _annotationEditorMode = options.annotationEditorMode,
        _annotationEditorHighlightColors =
            options.annotationEditorHighlightColors,
        _enableHighlightFloatingButton = options.enableHighlightFloatingButton,
        _enableUpdatedAddImage = options.enableUpdatedAddImage,
        _enableNewAltTextWhenAddingImage =
            options.enableNewAltTextWhenAddingImage,
        imageResourcesPath = options.imageResourcesPath,
        enablePrintAutoRotate = options.enablePrintAutoRotate,
        removePageBorders = options.removePageBorders,
        maxCanvasPixels = options.maxCanvasPixels,
        maxCanvasDim = options.maxCanvasDim,
        capCanvasAreaFactor = options.capCanvasAreaFactor,
        enableDetailCanvas = options.enableDetailCanvas,
        enableOptimizedPartialRendering =
            options.enableOptimizedPartialRendering,
        imagesRightClickMinSize = options.imagesRightClickMinSize,
        l10n = options.l10n,
        _enablePermissions = options.enablePermissions,
        pageColors = options.pageColors,
        _mlManager = options.mlManager,
        _supportsPinchToZoom = options.supportsPinchToZoom,
        _enableAutoLinking = options.enableAutoLinking,
        _minDurationToUpdateCanvas = options.minDurationToUpdateCanvas,
        defaultRenderingQueue = options.renderingQueue == null,
        _abortSignal = options.abortSignal {
    if (container.tagName != 'DIV' || viewer.tagName != 'DIV') {
      throw ArgumentError('Invalid `container` and/or `viewer` option.');
    }
    if (container.offsetParent != null &&
        web.window.getComputedStyle(container).position != 'absolute') {
      throw ArgumentError('The `container` must be absolutely positioned.');
    }
    final resizeObserver = _resizeObserver = web.ResizeObserver(
      ((JSArray<web.ResizeObserverEntry> entries, web.ResizeObserver _) {
        _resizeObserverCallback(entries.toDart);
      }).toJS,
    );
    resizeObserver.observe(container);

    final controller = findController;
    if (controller != null) {
      controller.onIsPageVisible =
          (pageNumber) => _getVisiblePages().ids.contains(pageNumber);
    }

    if (defaultRenderingQueue) {
      // Custom rendering queue is not specified, using default one
      renderingQueue = PDFRenderingQueue()..setViewer(this);
    } else {
      renderingQueue = options.renderingQueue!;
    }

    final abortSignal = _abortSignal;
    abortSignal?.addEventListener(
      'abort',
      ((web.Event _) {
        _resizeObserver?.disconnect();
        _resizeObserver = null;
      }).toJS,
      web.AddEventListenerOptions(once: true),
    );

    scroll = watchScroll(
      container,
      (_) => _scrollUpdate(),
      abortSignal: abortSignal,
    );
    presentationModeState = PresentationModeState.unknown;
    _resetView();

    if (removePageBorders) viewer.classList.add('removePageBorders');

    _updateContainerHeightCss();

    // Trigger API-cleanup, once thumbnail rendering has finished,
    // if the relevant pageView is *not* cached in the buffer.
    eventBus.internalOn('thumbnailrendered', (Object? event) {
      if (event is! Map) return;
      final pageNumber = event['pageNumber'];
      if (pageNumber is! int || pageNumber < 1 || pageNumber > _pages.length) {
        return;
      }
      final pageView = _pages[pageNumber - 1];
      if (!_buffer.has(pageView)) {
        final pdfPage = event['pdfPage'];
        if (pdfPage is pdfjs.PDFPageProxy && !pdfPage.destroyed) {
          pdfPage.cleanup();
        }
      }
    });

    // NOTE: upstream connects a default `GenericL10n` to the container when
    // no `l10n` option is given; the Dart port keeps localization optional.
  }

  final web.HTMLDivElement container;
  final web.HTMLDivElement viewer;
  final web.HTMLElement? _viewerAlert;
  final EventBus eventBus;
  final PDFLinkService linkService;
  final Object? downloadManager;
  final PDFFindController? findController;
  final EditorAltTextManager? _altTextManager;
  final CommentManager? _commentManager;
  final EditorSignatureManager? _signatureManager;
  final EditorUndoBarDelegate? _editorUndoBar;
  final PDFViewerScripting? _scriptingManager;
  final int _textLayerMode;
  final int _annotationMode;
  int _annotationEditorMode;
  final String? _annotationEditorHighlightColors;
  final bool _enableHighlightFloatingButton;
  final bool _enableUpdatedAddImage;
  final bool _enableNewAltTextWhenAddingImage;
  final String imageResourcesPath;
  final bool enablePrintAutoRotate;
  final bool removePageBorders;
  final num? maxCanvasPixels;
  final num? maxCanvasDim;
  final num? capCanvasAreaFactor;
  final bool enableDetailCanvas;
  final bool enableOptimizedPartialRendering;
  final int imagesRightClickMinSize;
  final L10n? l10n;
  final bool _enablePermissions;
  final PageColors? pageColors;
  final ViewerMLManager? _mlManager;
  final bool _supportsPinchToZoom;
  final bool _enableAutoLinking;
  final int _minDurationToUpdateCanvas;
  final bool defaultRenderingQueue;
  final web.AbortSignal? _abortSignal;

  late final PDFRenderingQueue renderingQueue;
  late final ScrollState scroll;
  web.ResizeObserver? _resizeObserver;

  PDFViewerDocument? pdfDocument;
  int presentationModeState = PresentationModeState.unknown;

  late PDFPageViewBuffer<PDFPageView> _buffer;
  AnnotationEditorUIManager? _annotationEditorUIManager;
  List<int>? _containerTopLeft;
  web.AbortController? _eventAbortController;
  bool _printingAllowed = true;
  Timer? _scrollTimeout;
  web.AbortController? _switchAnnotationEditorModeAC;
  Timer? _switchAnnotationEditorModeTimeout;
  bool _copyAllInProgress = false;
  web.HTMLDivElement? _hiddenCopyElement;
  int _previousContainerHeight = 0;
  late _ScrollModePageState _scrollModePageState;
  Timer? _scaleTimeout;
  Map<int, PDFPageView>? _copiedPageViews;
  List<PDFPageView>? _savedPageViews;
  List<int>? _deletedPageNumbers;

  List<PDFPageView> _pages = <PDFPageView>[];
  int _currentPageNumber = 1;
  double _currentScale = unknownScale;
  String _currentScaleValue = '';
  List<String>? _pageLabels;
  PDFViewerLocation? _location;
  int _pagesRotation = 0;
  Future<OptionalContentConfig>? _optionalContentConfigPromise;
  late Completer<pdfjs.PDFPageProxy> _firstPageCapability;
  late Completer<double> _onePageRenderedCapability;
  late Completer<void> _pagesCapability;
  int _scrollMode = ScrollMode.vertical;
  int _previousScrollMode = ScrollMode.unknown;
  int _spreadMode = SpreadMode.none;

  late final _LayerProperties _layerProperties = _LayerProperties(this);

  final Expando<ViewerElement<PDFPageView>> _viewerElements =
      Expando<ViewerElement<PDFPageView>>('viewerElement');

  bool get printingAllowed => _printingAllowed;

  @override
  int get pagesCount => _pages.length;

  @override
  PDFPageView? getPageView(int index) =>
      index >= 0 && index < _pages.length ? _pages[index] : null;

  Set<PDFPageView> getCachedPageViews() => Set<PDFPageView>.of(_buffer);

  /// True if all [PDFPageView] objects are initialized.
  @override
  bool get pageViewsReady {
    // Prevent printing errors when 'disableAutoFetch' is set, by ensuring
    // that *all* pages have in fact been completely loaded.
    return _pages.every((pageView) => pageView.pdfPage != null);
  }

  bool get renderForms => _annotationMode == AnnotationMode.enableForms;

  bool get enableScripting => _scriptingManager != null;

  /// The location of the first visible page, see `updateviewarea`.
  PDFViewerLocation? get location => _location;

  @override
  int get currentPageNumber => _currentPageNumber;

  @override
  set currentPageNumber(int value) {
    if (pdfDocument == null) return;
    // The intent can be to just reset a scroll position and/or scale.
    if (!_setCurrentPageNumber(value, resetCurrentPageView: true)) {
      _consoleError('currentPageNumber: "$value" is not a valid page.');
    }
  }

  /// Whether the pageNumber is valid (within bounds).
  bool _setCurrentPageNumber(int value, {bool resetCurrentPageView = false}) {
    if (_currentPageNumber == value) {
      if (resetCurrentPageView) _resetCurrentPageView();
      return true;
    }

    if (!(0 < value && value <= pagesCount)) return false;
    final previous = _currentPageNumber;
    _currentPageNumber = value;

    eventBus.dispatch('pagechanging', <String, Object?>{
      'source': this,
      'pageNumber': value,
      'pageLabel': _pageLabels?[value - 1],
      'previous': previous,
    });

    if (resetCurrentPageView) _resetCurrentPageView();
    return true;
  }

  /// Returns the current page label, or `null` if no page labels exist.
  String? get currentPageLabel => _pageLabels?[_currentPageNumber - 1];

  set currentPageLabel(String? value) {
    if (pdfDocument == null || value == null) return;
    var page = _toInt32(value); // Fallback page number.
    final labels = _pageLabels;
    if (labels != null) {
      final i = labels.indexOf(value);
      if (i >= 0) page = i + 1;
    }
    // The intent can be to just reset a scroll position and/or scale.
    if (!_setCurrentPageNumber(page, resetCurrentPageView: true)) {
      _consoleError('currentPageLabel: "$value" is not a valid page.');
    }
  }

  double get currentScale =>
      _currentScale != unknownScale ? _currentScale : defaultScale;

  set currentScale(double value) {
    if (value.isNaN) throw ArgumentError('Invalid numeric scale.');
    if (pdfDocument == null) return;
    _setScale(value, noScroll: false);
  }

  /// The scale of the pages (in percent or predefined value); empty before a
  /// scale has been set (`null` upstream).
  @override
  String get currentScaleValue => _currentScaleValue;

  @override
  set currentScaleValue(String value) {
    if (pdfDocument == null) return;
    _setScale(value, noScroll: false);
  }

  @override
  int get pagesRotation => _pagesRotation;

  @override
  set pagesRotation(int rotation) {
    if (!isValidRotation(rotation)) {
      throw ArgumentError('Invalid pages rotation angle.');
    }
    if (pdfDocument == null) return;
    // Normalize the rotation, by clamping it to the [0, 360) range.
    rotation %= 360;
    if (_pagesRotation == rotation) return; // The rotation didn't change.
    _pagesRotation = rotation;

    final pageNumber = _currentPageNumber;

    refresh(noUpdate: true, rotation: rotation);

    // Prevent errors in case the rotation changes *before* the scale has been
    // set to a non-default value.
    if (_currentScaleValue.isNotEmpty) {
      _setScale(_currentScaleValue, noScroll: true);
    }

    eventBus.dispatch('rotationchanging', <String, Object?>{
      'source': this,
      'pagesRotation': rotation,
      'pageNumber': pageNumber,
    });

    if (defaultRenderingQueue) update();
  }

  Future<pdfjs.PDFPageProxy>? get firstPagePromise =>
      pdfDocument != null ? _firstPageCapability.future : null;

  /// Resolved with the timestamp of the first rendered page.
  Future<double>? get onePageRendered =>
      pdfDocument != null ? _onePageRenderedCapability.future : null;

  @override
  Future<void>? get pagesPromise =>
      pdfDocument != null ? _pagesCapability.future : null;

  /// The layer properties shared by all page views.
  PDFPageViewLayerProperties get layerProperties => _layerProperties;

  /// Currently only *some* permissions are supported.
  ({int annotationEditorMode, int annotationMode, int textLayerMode})
      _initializePermissions(List<int>? permissions) {
    var annotationEditorMode = _annotationEditorMode,
        annotationMode = _annotationMode,
        textLayerMode = _textLayerMode;
    if (permissions == null) {
      _printingAllowed = true;
      eventBus.dispatch('printingallowed', <String, Object?>{
        'source': this,
        'isAllowed': _printingAllowed,
      });
      return (
        annotationEditorMode: annotationEditorMode,
        annotationMode: annotationMode,
        textLayerMode: textLayerMode,
      );
    }

    _printingAllowed = permissions.contains(PermissionFlag.printHighQuality) ||
        permissions.contains(PermissionFlag.print);
    eventBus.dispatch('printingallowed', <String, Object?>{
      'source': this,
      'isAllowed': _printingAllowed,
    });

    if (!permissions.contains(PermissionFlag.copy) &&
        _textLayerMode == TextLayerMode.enable) {
      textLayerMode = TextLayerMode.enablePermissions;
    }

    if (!permissions.contains(PermissionFlag.modifyContents)) {
      annotationEditorMode = AnnotationEditorType.disable;
    }

    if (!permissions.contains(PermissionFlag.modifyAnnotations) &&
        !permissions.contains(PermissionFlag.fillInteractiveForms) &&
        _annotationMode == AnnotationMode.enableForms) {
      annotationMode = AnnotationMode.enable;
    }

    return (
      annotationEditorMode: annotationEditorMode,
      annotationMode: annotationMode,
      textLayerMode: textLayerMode,
    );
  }

  Future<void> _onePageRenderedOrForceFetch(web.AbortSignal signal) async {
    // Unless the viewer *and* its pages are visible, rendering won't start and
    // `this._onePageRenderedCapability` thus won't be resolved.
    // To ensure that automatic printing, on document load, still works even in
    // those cases we force-allow fetching of all pages when:
    //  - The current window/tab is inactive, which will prevent rendering since
    //    `requestAnimationFrame` is being used; fixes bug 1746213.
    //  - The viewer is hidden in the DOM, e.g. in a `display: none` <iframe>
    //    element; fixes bug 1618621.
    //  - The viewer is visible, but none of the pages are (e.g. if the
    //    viewer is very small); fixes bug 1618955.
    if (web.document.visibilityState == 'hidden' ||
        container.offsetParent == null ||
        _getVisiblePages().views.isEmpty) {
      return;
    }

    // Handle the window/tab becoming inactive *after* rendering has started;
    // fixes (another part of) bug 1746213.
    final hiddenCapability = Completer<void>();
    final ac = web.AbortController();
    final listener = ((web.Event _) {
      if (web.document.visibilityState == 'hidden' &&
          !hiddenCapability.isCompleted) {
        hiddenCapability.complete();
      }
    }).toJS;
    web.document.addEventListener(
      'visibilitychange',
      listener,
      web.AddEventListenerOptions(
        signal: web.AbortSignal.any(<web.AbortSignal>[signal, ac.signal].toJS),
      ),
    );

    await Future.any<void>(<Future<void>>[
      _onePageRenderedCapability.future,
      hiddenCapability.future,
    ]);
    ac.abort(); // Remove the "visibilitychange" listener immediately.
  }

  /// All the text of the document, with one line per page.
  @override
  Future<String> getAllText() async => await getAllTextOrNull() ?? '';

  /// As [getAllText], returning `null` when [interruptSignal] is aborted.
  Future<String?> getAllTextOrNull([web.AbortSignal? interruptSignal]) async {
    final document = pdfDocument;
    if (document == null) return '';
    final texts = <String>[];
    final buffer = StringBuffer();
    for (var pageNum = 1, pagesCount = document.numPages;
        pageNum <= pagesCount;
        ++pageNum) {
      if (interruptSignal?.aborted ?? false) return null;
      buffer.clear();
      final page = await document.getPage(pageNum);
      // By default getTextContent pass disableNormalization equals to false
      // which is fine because we want a normalized string.
      final textContent = await page.getTextContent();
      final items = textContent['items'];
      if (items is List) {
        for (final item in items) {
          if (item is! Map) continue;
          final str = item['str'];
          if (str is String && str.isNotEmpty) buffer.write(str);
          if (item['hasEOL'] == true) buffer.write('\n');
        }
      }
      texts.add(removeNullCharacters(buffer.toString()));
    }

    return texts.join('\n');
  }

  void _copyCallback(int textLayerMode, web.ClipboardEvent event) {
    final selection = web.document.getSelection();
    final hiddenCopyElement = _hiddenCopyElement;
    if (selection == null || hiddenCopyElement == null) return;
    if (selection.anchorNode != null &&
        selection.focusNode != null &&
        selection.containsNode(hiddenCopyElement)) {
      // About the condition above:
      //  - having non-null anchorNode and focusNode are here to guaranty that
      //    we have at least a kind of selection.
      //  - this.#hiddenCopyElement is an invisible element which is impossible
      //    to select manually (its display is none) but ctrl+A will select all
      //    including this element so having it in the selection means that all
      //    has been selected.

      if (_copyAllInProgress ||
          textLayerMode == TextLayerMode.enablePermissions) {
        pdfjs.stopEvent(event);
        return;
      }
      _copyAllInProgress = true;

      // TODO: if all the pages are rendered we don't need to wait for
      // getAllText and we could just get text from the Selection object.

      // Select all the document.
      final classList = viewer.classList..add('copyAll');

      final keydownAC = web.AbortController(),
          interruptAC = web.AbortController();
      web.window.addEventListener(
        'keydown',
        ((web.KeyboardEvent ev) {
          if (ev.key == 'Escape') interruptAC.abort();
        }).toJS,
        web.AddEventListenerOptions(signal: keydownAC.signal),
      );

      unawaited(() async {
        try {
          final text = await getAllTextOrNull(interruptAC.signal);
          if (text != null) {
            await web.window.navigator.clipboard.writeText(text).toDart;
          }
        } catch (reason) {
          web.console.warn(
            'Something goes wrong when extracting the text: $reason'.toJS,
          );
        } finally {
          _copyAllInProgress = false;
          keydownAC.abort();
          classList.remove('copyAll');
        }
      }());

      pdfjs.stopEvent(event);
    }
  }

  void setDocument(PDFViewerDocument? pdfDocument) {
    if (this.pdfDocument != null) {
      eventBus.dispatch('pagesdestroy', <String, Object?>{'source': this});

      _cancelRendering();
      _resetView();

      findController?.setDocument(null);
      unawaited(_scriptingManager?.setDocument(null));

      _annotationEditorUIManager?.destroy();
      _annotationEditorUIManager = null;

      _annotationEditorMode = AnnotationEditorType.none;

      _printingAllowed = true;
    }

    this.pdfDocument = pdfDocument;
    if (pdfDocument == null) return;
    final pagesCount = pdfDocument.numPages;
    final firstPagePromise = pdfDocument.getPage(1);
    // Rendering (potentially) depends on this, hence fetching it immediately.
    final optionalContentConfigPromise =
        pdfDocument.getOptionalContentConfig(intent: 'display');
    final permissionsPromise = _enablePermissions
        ? pdfDocument.getPermissions()
        : Future<List<int>?>.value();

    final eventAbortController = _eventAbortController = web.AbortController();
    final signal = eventAbortController.signal;

    // Given that browsers don't handle huge amounts of DOM-elements very well,
    // enforce usage of PAGE-scrolling when loading *very* long/large documents.
    if (pagesCount > PagesCountLimit.forceScrollModePage) {
      web.console.warn(
        'Forcing PAGE-scrolling for performance reasons, given the length of '
                'the document.'
            .toJS,
      );
      final mode = _scrollMode = ScrollMode.page;
      eventBus.dispatch('scrollmodechanged', <String, Object?>{
        'source': this,
        'mode': mode,
      });
    }

    unawaited(_pagesCapability.future.then<void>(
      (_) {
        eventBus.dispatch('pagesloaded', <String, Object?>{
          'source': this,
          'pagesCount': pagesCount,
        });
      },
      onError: (Object _) {
        /* Prevent "Uncaught (in promise)"-messages in the console. */
      },
    ));

    void onBeforeDraw(Object? event) {
      final pageNumber = event is Map ? event['pageNumber'] : null;
      if (pageNumber is! int || pageNumber < 1 || pageNumber > _pages.length) {
        return;
      }
      // Add the page to the buffer at the start of drawing. That way it can be
      // evicted from the buffer and destroyed even if we pause its rendering.
      _buffer.push(_pages[pageNumber - 1]);
    }

    eventBus.internalOn('pagerender', onBeforeDraw, signal: signal);

    late final EventBusListener onAfterDraw;
    onAfterDraw = (Object? event) {
      if (event is! Map ||
          event['cssTransform'] == true ||
          event['isDetailView'] == true) {
        return;
      }
      if (!_onePageRenderedCapability.isCompleted) {
        final timestamp = event['timestamp'];
        _onePageRenderedCapability
            .complete(timestamp is num ? timestamp.toDouble() : 0);
      }

      eventBus.internalOff('pagerendered', onAfterDraw); // Remove immediately.
    };
    eventBus.internalOn('pagerendered', onAfterDraw, signal: signal);

    // Fetch a single page so we can get a viewport that will be the default
    // viewport for all pages
    unawaited(() async {
      try {
        final firstPdfPage = await firstPagePromise;
        final permissions = await permissionsPromise;
        if (!identical(pdfDocument, this.pdfDocument)) {
          return; // The document was closed while the first page resolved.
        }
        _firstPageCapability.complete(firstPdfPage);
        _optionalContentConfigPromise = optionalContentConfigPromise;

        final modes = _initializePermissions(permissions);
        final annotationEditorMode = modes.annotationEditorMode,
            annotationMode = modes.annotationMode,
            textLayerMode = modes.textLayerMode;

        if (textLayerMode != TextLayerMode.disable) {
          final element = _hiddenCopyElement =
              web.document.createElement('div') as web.HTMLDivElement;
          element.id = 'hiddenCopyElement';
          viewer.before(element);
        }

        if (annotationEditorMode != AnnotationEditorType.disable) {
          final mode = annotationEditorMode;

          if (pdfDocument.isPureXfa) {
            web.console.warn('Warning: XFA-editing is not implemented.'.toJS);
          } else if (isValidAnnotationEditorMode(mode)) {
            // The editor types are registered once, before the first
            // `AnnotationEditorLayer` is created (upstream imports them in
            // `annotation_editor_layer.js`).
            registerDefaultEditorTypes();
            final uiManager =
                _annotationEditorUIManager = AnnotationEditorUIManager(
              container: container,
              viewer: viewer,
              viewerAlert: _viewerAlert,
              altTextManager: _altTextManager,
              commentManager: _commentManager,
              signatureManager: _signatureManager,
              eventBus: eventBus,
              pdfDocument: pdfDocument,
              pageColors: pageColors == null
                  ? null
                  : EditorPageColors(
                      foreground: pageColors!.foreground,
                      background: pageColors!.background,
                    ),
              highlightColors: _annotationEditorHighlightColors,
              enableHighlightFloatingButton: _enableHighlightFloatingButton,
              enableUpdatedAddImage: _enableUpdatedAddImage,
              enableNewAltTextWhenAddingImage: _enableNewAltTextWhenAddingImage,
              mlManager: _mlManager,
              editorUndoBar: _editorUndoBar,
              supportsPinchToZoom: _supportsPinchToZoom,
            );
            eventBus.dispatch('annotationeditoruimanager', <String, Object?>{
              'source': this,
              'uiManager': uiManager,
            });
            if (mode != AnnotationEditorType.none) {
              _preloadEditingData(mode);
              unawaited(uiManager.updateMode(mode));
            }
          } else {
            _consoleError('Invalid AnnotationEditor mode: $mode');
          }
        }

        final viewerElement = _scrollMode == ScrollMode.page ? null : viewer;
        final scale = currentScale;
        final viewport = firstPdfPage.getViewport(
          scale: scale * PixelsPerInch.PDF_TO_CSS_UNITS,
        );
        // Ensure that the various layers always get the correct initial size,
        // see issue 15795.
        viewer.style.setProperty('--scale-factor', cssNumber(viewport.scale));

        final background = pageColors?.background;
        if (background != null) {
          viewer.style.setProperty('--page-bg-color', background);
        }
        if (pageColors?.foreground == 'CanvasText' ||
            pageColors?.background == 'Canvas') {
          final filterFactory = pdfDocument.filterFactory;
          if (filterFactory != null) {
            viewer.style
              ..setProperty(
                '--hcm-highlight-filter',
                filterFactory.addHighlightHCMFilter(
                  'highlight',
                  'CanvasText',
                  'Canvas',
                  'HighlightText',
                  'Highlight',
                ),
              )
              ..setProperty(
                '--hcm-highlight-selected-filter',
                filterFactory.addHighlightHCMFilter(
                  'highlight_selected',
                  'CanvasText',
                  'Canvas',
                  'HighlightText',
                  'ButtonText',
                ),
              );
          }
        }

        for (var pageNum = 1; pageNum <= pagesCount; ++pageNum) {
          final pageView = PDFPageView(PDFPageViewOptions(
            container: viewerElement,
            eventBus: eventBus,
            id: pageNum,
            scale: scale,
            defaultViewport: viewport.clone(),
            optionalContentConfigPromise: optionalContentConfigPromise,
            renderingQueue: renderingQueue,
            textLayerMode: textLayerMode,
            annotationMode: annotationMode,
            imageResourcesPath: imageResourcesPath,
            maxCanvasPixels: maxCanvasPixels,
            maxCanvasDim: maxCanvasDim,
            capCanvasAreaFactor: capCanvasAreaFactor,
            enableDetailCanvas: enableDetailCanvas,
            enableOptimizedPartialRendering: enableOptimizedPartialRendering,
            imagesRightClickMinSize: imagesRightClickMinSize,
            pageColors: pageColors,
            l10n: l10n,
            layerProperties: _layerProperties,
            layerPageFactory: pdfDocument.layerPageFor,
            enableAutoLinking: _enableAutoLinking,
            isPureXfa: pdfDocument.isPureXfa,
            minDurationToUpdateCanvas:
                Duration(milliseconds: _minDurationToUpdateCanvas),
            commentManager: _commentManager?.annotationCommentManager,
            abortSignal: _abortSignal,
          ));
          _pages.add(pageView);
        }
        // Set the first `pdfPage` immediately, since it's already loaded,
        // rather than having to repeat the `PDFDocumentProxy.getPage` call in
        // the `this.#ensurePdfPageLoaded` method before rendering can start.
        if (_pages.isNotEmpty) _pages[0].setPdfPage(firstPdfPage);

        if (_scrollMode == ScrollMode.page) {
          // Ensure that the current page becomes visible on document load.
          _ensurePageViewVisible();
        } else if (_spreadMode != SpreadMode.none) {
          updateSpreadModeLayout();
        }

        eventBus.internalOn(
          'annotationeditorlayerrendered',
          (Object? _) {
            if (_annotationEditorUIManager != null) {
              // Ensure that the Editor buttons, in the toolbar, are updated.
              eventBus
                  .dispatch('annotationeditormodechanged', <String, Object?>{
                'source': this,
                'mode': _annotationEditorMode,
              });
            }
          },
          once: true,
          signal: signal,
        );

        // Fetch all the pages since the viewport is needed before printing
        // starts to create the correct size canvas. Wait until one page is
        // rendered so we don't tie up too many resources early on.
        unawaited(_onePageRenderedOrForceFetch(signal).then((_) async {
          if (!identical(pdfDocument, this.pdfDocument)) {
            return; // The document was closed while the first page rendered.
          }
          findController?.setDocument(pdfDocument); // Enable searching.
          unawaited(
            _scriptingManager?.setDocument(pdfDocument), // Enable scripting.
          );

          if (_hiddenCopyElement != null) {
            web.document.addEventListener(
              'copy',
              ((web.ClipboardEvent event) =>
                  _copyCallback(textLayerMode, event)).toJS,
              web.AddEventListenerOptions(signal: signal),
            );
          }

          // In addition to 'disableAutoFetch' being set, also attempt to reduce
          // resource usage when loading *very* long/large documents.
          if (pdfDocument.disableAutoFetch ||
              pagesCount > PagesCountLimit.forceLazyPageInit) {
            // XXX: Printing is semi-broken with auto fetch disabled.
            _resolvePages();
            return;
          }
          var getPagesLeft =
              pagesCount - 1; // The first page was already loaded.

          if (getPagesLeft <= 0) {
            _resolvePages();
            return;
          }
          for (var pageNum = 2; pageNum <= pagesCount; ++pageNum) {
            final promise = pdfDocument.getPage(pageNum).then<void>(
              (pdfPage) {
                if (!identical(pdfDocument, this.pdfDocument)) return;
                final pageView = _pages[pageNum - 1];
                if (pageView.pdfPage == null) pageView.setPdfPage(pdfPage);
                if (--getPagesLeft == 0) _resolvePages();
              },
              onError: (Object reason) {
                _consoleError(
                  'Unable to get page $pageNum to initialize viewer: $reason',
                );
                if (--getPagesLeft == 0) _resolvePages();
              },
            );

            if (pageNum % PagesCountLimit.pauseEagerPageInit == 0) {
              await promise;
            }
          }
        }));

        eventBus.dispatch('pagesinit', <String, Object?>{'source': this});

        unawaited(pdfDocument.getMetadataInfo().then<void>((info) {
          if (!identical(pdfDocument, this.pdfDocument)) {
            return; // The document was closed while the metadata resolved.
          }
          final language = info['Language'];
          if (language is String && language.isNotEmpty) {
            viewer.lang = language;
          }
        }, onError: (Object _) {}));

        if (defaultRenderingQueue) update();
      } catch (reason, stack) {
        _consoleError('Unable to initialize viewer: $reason');
        if (!_pagesCapability.isCompleted) {
          _pagesCapability.completeError(reason, stack);
        }
      }
    }());
  }

  void _resolvePages() {
    if (!_pagesCapability.isCompleted) _pagesCapability.complete();
  }

  /// Handles the `pagesedited` event (page organizer).
  void onPagesEdited(PagesEditedEvent event) {
    final type = event.type;
    if (type == 'copy') {
      final copied = _copiedPageViews = <int, PDFPageView>{};
      for (final pageNum in event.pageNumbers) {
        copied[pageNum] = _pages[pageNum - 1];
      }
      return;
    }

    if (type == 'cancelCopy') {
      _copiedPageViews = null;
      return;
    }

    final isCut = type == 'cut';
    if (isCut || type == 'delete') {
      _savedPageViews = _pages;
      _deletedPageNumbers = event.pageNumbers;
    }

    if (type == 'cancelDelete') {
      _deletedPageNumbers = null;
      final savedPageViews = _savedPageViews;
      if (savedPageViews == null) return;
      final viewerElement = _scrollMode == ScrollMode.page ? null : viewer;
      if (viewerElement != null) {
        _annotationEditorUIManager?.startUpdatePages();
        final fragment = web.document.createDocumentFragment();
        for (var i = 0, ii = savedPageViews.length; i < ii; i++) {
          final page = savedPageViews[i]..updatePageNumber(i + 1);
          fragment.append(page.div);
        }
        viewerElement.replaceChildren(fragment);
        _annotationEditorUIManager?.endUpdatePages();
      }
      _pages = savedPageViews;
      _savedPageViews = null;
      return;
    }

    if (type == 'cleanSavedData') {
      final deleted = _deletedPageNumbers;
      if (deleted != null) {
        final saved = _savedPageViews;
        if (saved != null) {
          for (final pageNum in deleted) {
            saved[pageNum - 1].deleteMe();
          }
          _savedPageViews = null;
        }
        _deletedPageNumbers = null;
      }
      return;
    }

    final pagesMapper = event.pagesMapper;
    if (pagesMapper == null) return;
    _currentPageNumber = 0;
    final prevPages = _pages;
    final newPages = _pages = <PDFPageView>[];

    _annotationEditorUIManager?.startUpdatePages();

    for (var i = 1, ii = pagesMapper.pagesNumber; i <= ii; i++) {
      final prevPageNumber = pagesMapper.getPrevPageNumber(i);
      if (prevPageNumber < 0) {
        var page = _copiedPageViews![-prevPageNumber]!;
        if (event.hasBeenCut) {
          page.updatePageNumber(i);
        } else {
          _annotationEditorUIManager?.clonePage(-prevPageNumber - 1, i - 1);
          page = page.clone(i);
        }
        newPages.add(page);
        continue;
      }
      final page = prevPages[prevPageNumber - 1];
      newPages.add(page);
      page.updatePageNumber(i);
    }

    _annotationEditorUIManager?.endUpdatePages();

    if (type == 'paste') _copiedPageViews = null;

    final viewerElement = _scrollMode == ScrollMode.page ? null : viewer;
    if (viewerElement != null) {
      final fragment = web.document.createDocumentFragment();
      for (final page in newPages) {
        fragment.append(page.div);
      }
      viewerElement.replaceChildren(fragment);
    }

    Timer.run(() => forceRendering());
  }

  void setPageLabels(List<String>? labels) {
    final document = pdfDocument;
    if (document == null) return;
    if (labels == null) {
      _pageLabels = null;
    } else if (document.numPages != labels.length) {
      _pageLabels = null;
      _consoleError('setPageLabels: Invalid page labels.');
    } else {
      _pageLabels = labels;
    }
    // Update all the `PDFPageView` instances.
    for (var i = 0, ii = _pages.length; i < ii; i++) {
      _pages[i].setPageLabel(_pageLabels?[i]);
    }
  }

  /// The Scroll mode set when the view is reset.
  int get defaultScrollMode => ScrollMode.vertical;

  /// The Spread mode set when the view is reset.
  int get defaultSpreadMode => SpreadMode.none;

  void _resetView() {
    _pages = <PDFPageView>[];
    _currentPageNumber = 1;
    _currentScale = unknownScale;
    _currentScaleValue = '';
    _pageLabels = null;
    _buffer = PDFPageViewBuffer<PDFPageView>(_defaultCacheSize);
    _location = null;
    _pagesRotation = 0;
    _optionalContentConfigPromise = null;
    _firstPageCapability = Completer<pdfjs.PDFPageProxy>();
    _onePageRenderedCapability = Completer<double>();
    _pagesCapability = Completer<void>();
    // Prevent unhandled errors for capabilities nobody listens to.
    _pagesCapability.future.ignore();
    _scrollMode = defaultScrollMode;
    _previousScrollMode = ScrollMode.unknown;
    _spreadMode = defaultSpreadMode;

    _scrollModePageState = _ScrollModePageState();

    _eventAbortController?.abort();
    _eventAbortController = null;

    // Remove the pages from the DOM...
    viewer.textContent = '';
    // ... and reset the Scroll mode CSS class(es) afterwards.
    updateScrollModeLayout();

    viewer.removeAttribute('lang');

    _hiddenCopyElement?.remove();
    _hiddenCopyElement = null;

    _cleanupTimeouts();
    _cleanupSwitchAnnotationEditorMode();
  }

  void _ensurePageViewVisible() {
    if (_scrollMode != ScrollMode.page) {
      throw StateError('#ensurePageViewVisible: Invalid scrollMode value.');
    }
    final pageNumber = _currentPageNumber, state = _scrollModePageState;

    // Temporarily remove all the pages from the DOM...
    viewer.textContent = '';
    // ... and clear out the active ones.
    state.pages.clear();

    if (_spreadMode == SpreadMode.none && !isInPresentationMode) {
      // Finally, append the new page to the viewer.
      final pageView = _pages[pageNumber - 1];
      viewer.append(pageView.div);

      state.pages.add(pageView);
    } else {
      final pageIndexSet = <int>{};
      final parity = _spreadMode - 1;

      // Determine the pageIndices in the new spread.
      if (parity == -1) {
        // PresentationMode is active, with `SpreadMode.NONE` set.
        pageIndexSet.add(pageNumber - 1);
      } else if (pageNumber % 2 != parity) {
        // Left-hand side page.
        pageIndexSet
          ..add(pageNumber - 1)
          ..add(pageNumber);
      } else {
        // Right-hand side page.
        pageIndexSet
          ..add(pageNumber - 2)
          ..add(pageNumber - 1);
      }

      // Finally, append the new pages to the viewer and apply the spreadMode.
      final spread = web.document.createElement('div') as web.HTMLDivElement
        ..className = 'spread';

      if (isInPresentationMode) {
        final dummyPage = web.document.createElement('div')
            as web.HTMLDivElement
          ..className = 'dummyPage';
        spread.append(dummyPage);
      }

      for (final i in pageIndexSet) {
        if (i < 0 || i >= _pages.length) continue;
        final pageView = _pages[i];
        spread.append(pageView.div);

        state.pages.add(pageView);
      }
      viewer.append(spread);
    }

    state
      ..scrollDown = pageNumber >= state.previousPageNumber
      ..previousPageNumber = pageNumber;
  }

  void _scrollUpdate() {
    if (pagesCount == 0) return;

    _scrollTimeout?.cancel();
    _scrollTimeout = Timer(const Duration(milliseconds: 100), () {
      _scrollTimeout = null;
      update();
    });

    update();
  }

  void _scrollIntoView(PDFPageView pageView, [_PageSpot? pageSpot]) {
    final div = pageView.div, id = pageView.id;

    // Ensure that `this._currentPageNumber` is correct, when `#scrollIntoView`
    // is called directly (and not from `#resetCurrentPageView`).
    if (_currentPageNumber != id) _setCurrentPageNumber(id);
    if (_scrollMode == ScrollMode.page) {
      _ensurePageViewVisible();
      // Ensure that rendering always occurs, to avoid showing a blank page,
      // even if the current position doesn't change when the page is scrolled.
      update();
    }

    var spot = pageSpot;
    if (spot == null && !isInPresentationMode) {
      final left = div.offsetLeft + div.clientLeft,
          right = left + div.clientWidth;
      final scrollLeft = container.scrollLeft,
          clientWidth = container.clientWidth;
      if (_scrollMode == ScrollMode.horizontal ||
          left < scrollLeft ||
          right > scrollLeft + clientWidth) {
        spot = const _PageSpot(left: 0, top: 0);
      }
    }
    scrollIntoView(div, left: spot?.left, top: spot?.top);

    // Ensure that the correct *initial* document position is set, when any
    // OpenParameters are used, for documents with non-default Scroll/Spread
    // modes (fixes issue 15695). This is necessary since the scroll-handler
    // invokes the `update`-method asynchronously, and `this._location` could
    // thus be wrong when the initial zooming occurs in the default viewer.
    if (_currentScaleValue.isEmpty && _location != null) _location = null;
  }

  /// Prevent unnecessary re-rendering of all pages when the scale changes
  /// only because of limited numerical precision.
  bool _isSameScale(double newScale) =>
      newScale == _currentScale || (newScale - _currentScale).abs() < 1e-15;

  void _setScaleUpdatePages(
    double newScale,
    Object newValue, {
    bool noScroll = false,
    bool preset = false,
    int drawingDelay = -1,
    List<num>? origin,
  }) {
    _currentScaleValue = _scaleValueToString(newValue);

    if (_isSameScale(newScale)) {
      if (preset) {
        eventBus.dispatch('scalechanging', <String, Object?>{
          'source': this,
          'scale': newScale,
          'presetValue': newValue,
        });
      }
      return;
    }

    viewer.style.setProperty(
      '--scale-factor',
      cssNumber(newScale * PixelsPerInch.PDF_TO_CSS_UNITS),
    );

    final postponeDrawing = drawingDelay >= 0 && drawingDelay < 1000;
    refresh(
      noUpdate: true,
      scale: newScale,
      drawingDelay: postponeDrawing ? drawingDelay : -1,
    );

    if (postponeDrawing) {
      _scaleTimeout = Timer(Duration(milliseconds: drawingDelay), () {
        _scaleTimeout = null;
        refresh();
      });
    }

    final previousScale = _currentScale;
    _currentScale = newScale;

    if (!noScroll) {
      var page = _currentPageNumber;
      List<Object?>? dest;
      final location = _location;
      if (location != null &&
          !(isInPresentationMode || isChangingPresentationMode)) {
        page = location.pageNumber;
        dest = <Object?>[
          null,
          <String, Object?>{'name': 'XYZ'},
          location.left,
          location.top,
          null,
        ];
      }
      scrollPageIntoView(PDFViewerScrollRequest(
        pageNumber: page,
        destination: dest,
        allowNegativeOffset: true,
      ));
      if (origin != null && origin.length >= 2) {
        // If the origin of the scaling transform is specified, preserve its
        // location on screen. If not specified, scaling will fix the top-left
        // corner of the visible PDF area.
        final scaleDiff = newScale / previousScale - 1;
        final topLeft = containerTopLeft;
        container.scrollLeft += (origin[0] - topLeft[1]) * scaleDiff;
        container.scrollTop += (origin[1] - topLeft[0]) * scaleDiff;
      }
    }

    eventBus.dispatch('scalechanging', <String, Object?>{
      'source': this,
      'scale': newScale,
      'presetValue': preset ? newValue : null,
    });

    if (defaultRenderingQueue) update();
  }

  int get _pageWidthScaleFactor {
    if (_spreadMode != SpreadMode.none &&
        _scrollMode != ScrollMode.horizontal) {
      return 2;
    }
    return 1;
  }

  void _setScale(
    Object value, {
    bool noScroll = false,
    int drawingDelay = -1,
    List<num>? origin,
  }) {
    var scale = _parseFloat(value);

    if (scale > 0) {
      _setScaleUpdatePages(
        scale,
        value,
        noScroll: noScroll,
        drawingDelay: drawingDelay,
        origin: origin,
      );
    } else {
      if (_currentPageNumber < 1 || _currentPageNumber > _pages.length) return;
      final currentPage = _pages[_currentPageNumber - 1];
      var hPadding = scrollbarPadding, vPadding = verticalPadding;

      if (isInPresentationMode) {
        // Pages have a 2px (transparent) border in PresentationMode, see
        // the `web/pdf_viewer.css` file.
        hPadding = vPadding = 4; // 2 * 2px
        if (_spreadMode != SpreadMode.none) {
          // Account for two pages being visible in PresentationMode, thus
          // "doubling" the total border width.
          hPadding *= 2;
        }
      } else if (removePageBorders) {
        hPadding = vPadding = 0;
      } else if (_scrollMode == ScrollMode.horizontal) {
        // Swap the padding values.
        (hPadding, vPadding) = (vPadding, hPadding);
      }
      final pageWidthScale =
          (((container.clientWidth - hPadding) / currentPage.width) *
                  currentPage.scale) /
              _pageWidthScaleFactor;
      final pageHeightScale =
          ((container.clientHeight - vPadding) / currentPage.height) *
              currentPage.scale;
      switch (value) {
        case 'page-actual':
          scale = 1;
        case 'page-width':
          scale = pageWidthScale;
        case 'page-height':
          scale = pageHeightScale;
        case 'page-fit':
          scale = math.min(pageWidthScale, pageHeightScale);
        case 'auto':
          // For pages in landscape mode, fit the page height to the viewer
          // *unless* the page would thus become too wide to fit horizontally.
          final horizontalScale = isPortraitOrientation(
            PageSize(width: currentPage.width, height: currentPage.height),
          )
              ? pageWidthScale
              : math.min(pageHeightScale, pageWidthScale);
          scale = math.min(maxAutoScale, horizontalScale);
        default:
          _consoleError('#setScale: "$value" is an unknown zoom value.');
          return;
      }
      _setScaleUpdatePages(
        scale,
        value,
        noScroll: noScroll,
        preset: true,
        drawingDelay: drawingDelay,
        origin: origin,
      );
    }
  }

  /// Refreshes page view: scrolls to the current page and updates the scale.
  void _resetCurrentPageView() {
    if (_currentPageNumber < 1 || _currentPageNumber > _pages.length) return;
    final pageView = _pages[_currentPageNumber - 1];

    if (isInPresentationMode) {
      // Fixes the case when PDF has different page sizes.
      _setScale(_currentScaleValue, noScroll: true);
    }
    _scrollIntoView(pageView);
  }

  /// The page number corresponding to the page [label], or `null` when no
  /// page labels exist and/or the input is invalid.
  @override
  int? pageLabelToPageNumber(String label) {
    final labels = _pageLabels;
    if (labels == null) return null;
    final i = labels.indexOf(label);
    if (i < 0) return null;
    return i + 1;
  }

  /// Scrolls page into view.
  ///
  /// [center] centers the view on the specified coordinates; possible values
  /// are `null` (don't center), `horizontal`, `vertical` and `both`.
  @override
  void scrollPageIntoView(PDFViewerScrollRequest request, {String? center}) {
    if (pdfDocument == null) return;
    final pageNumber = request.pageNumber;
    final pageView = getPageView(pageNumber - 1);
    if (pageView == null) {
      _consoleError(
        'scrollPageIntoView: "$pageNumber" is not a valid pageNumber '
        'parameter.',
      );
      return;
    }

    final destArray = request.destination;
    if (isInPresentationMode || destArray == null) {
      _setCurrentPageNumber(pageNumber, resetCurrentPageView: true);
      return;
    }
    num x = 0, y = 0;
    num width = 0, height = 0;
    final changeOrientation = pageView.rotation % 180 != 0;
    final pageWidth = (changeOrientation ? pageView.height : pageView.width) /
        pageView.scale /
        PixelsPerInch.PDF_TO_CSS_UNITS;
    final pageHeight = (changeOrientation ? pageView.width : pageView.height) /
        pageView.scale /
        PixelsPerInch.PDF_TO_CSS_UNITS;
    Object scale = 0;
    final destName = _destinationName(destArray);
    switch (destName) {
      case 'XYZ':
        final destX = _destNum(destArray, 2), destY = _destNum(destArray, 3);
        scale = _destNum(destArray, 4) ?? 0;
        // If x and/or y coordinates are not supplied, default to
        // _top_ left of the page (not the obvious bottom left,
        // since aligning the bottom of the intended page with the
        // top of the window is rarely helpful).
        x = destX ?? 0;
        y = destY ?? pageHeight;
      case 'Fit':
      case 'FitB':
        scale = 'page-fit';
      case 'FitH':
      case 'FitBH':
        final destY = destArray.length > 2 ? destArray[2] : null;
        scale = 'page-width';
        // According to the PDF spec, section 12.3.2.2, a `null` value in the
        // parameter should maintain the position relative to the new page.
        final location = _location;
        if (destY == null && location != null) {
          x = location.left;
          y = location.top;
        } else if (destY is! num || destY < 0) {
          // The "top" value isn't optional, according to the spec, however some
          // bad PDF generators will pretend that it is (fixes bug 1663390).
          y = pageHeight;
        } else {
          y = destY;
        }
      case 'FitV':
      case 'FitBV':
        x = _destNum(destArray, 2) ?? double.nan;
        width = pageWidth;
        height = pageHeight;
        scale = 'page-height';
      case 'FitR':
        x = _destNum(destArray, 2) ?? double.nan;
        y = _destNum(destArray, 3) ?? double.nan;
        width = (_destNum(destArray, 4) ?? double.nan) - x;
        height = (_destNum(destArray, 5) ?? double.nan) - y;
        var hPadding = scrollbarPadding, vPadding = verticalPadding;

        if (removePageBorders) hPadding = vPadding = 0;
        final widthScale = (container.clientWidth - hPadding) /
            width /
            PixelsPerInch.PDF_TO_CSS_UNITS;
        final heightScale = (container.clientHeight - vPadding) /
            height /
            PixelsPerInch.PDF_TO_CSS_UNITS;
        scale = math.min(widthScale.abs(), heightScale.abs());
      default:
        _consoleError(
          'scrollPageIntoView: "$destName" is not a valid destination type.',
        );
        return;
    }

    if (!request.ignoreDestinationZoom) {
      final hasScale = scale is String ? scale.isNotEmpty : scale != 0;
      if (hasScale && scale != _currentScale) {
        _setScale(scale, noScroll: false);
      } else if (_currentScale == unknownScale) {
        _setScale(defaultScaleValue, noScroll: false);
      }
    }

    if (scale == 'page-fit' && _destNum(destArray, 4) == null) {
      _scrollIntoView(pageView);
      return;
    }

    final boundingRect = <List<double>>[
      pageView.viewport.convertToViewportPoint(x, y),
      pageView.viewport.convertToViewportPoint(x + width, y + height),
    ];
    var left = math.min(boundingRect[0][0], boundingRect[1][0]);
    var top = math.min(boundingRect[0][1], boundingRect[1][1]);

    if (center != null) {
      if (center == 'both' || center == 'vertical') {
        top -= (container.clientHeight -
                (boundingRect[1][1] - boundingRect[0][1]).abs()) /
            2;
      }
      if (center == 'both' || center == 'horizontal') {
        left -= (container.clientWidth -
                (boundingRect[1][0] - boundingRect[0][0]).abs()) /
            2;
      }
    } else if (!request.allowNegativeOffset) {
      // Some bad PDF generators will create destinations with e.g. top values
      // that exceeds the page height. Ensure that offsets are not negative,
      // to prevent a previous page from becoming visible (fixes bug 874482).
      left = math.max(left, 0);
      top = math.max(top, 0);
    }
    _scrollIntoView(pageView, _PageSpot(left: left, top: top));
  }

  static String? _destinationName(List<dynamic> destArray) {
    if (destArray.length < 2) return null;
    final name = destArray[1];
    if (name is Map) return name['name']?.toString();
    return name?.toString();
  }

  static num? _destNum(List<dynamic> destArray, int index) {
    if (index >= destArray.length) return null;
    final value = destArray[index];
    return value is num ? value : null;
  }

  void _updateLocation(VisibleElement<PDFPageView> firstPage) {
    final currentScale = _currentScale;
    final currentScaleValue = _currentScaleValue;
    final Object normalizedScaleValue =
        _parseFloat(currentScaleValue) == currentScale
            ? (currentScale * 10000).round() / 100
            : currentScaleValue;

    final pageNumber = firstPage.id;
    final currentPageView = _pages[pageNumber - 1];
    final topLeft = currentPageView.getPagePoint(
      (container.scrollLeft - firstPage.x).toDouble(),
      (container.scrollTop - firstPage.y).toDouble(),
    );
    final intLeft = topLeft[0].round();
    final intTop = topLeft[1].round();

    var pdfOpenParams = '#page=$pageNumber';
    if (!isInPresentationMode) {
      pdfOpenParams +=
          '&zoom=${_scaleValueToString(normalizedScaleValue)},$intLeft,$intTop';
    }

    _location = PDFViewerLocation(
      pageNumber: pageNumber,
      scale: normalizedScaleValue,
      top: intTop,
      left: intLeft,
      rotation: _pagesRotation,
      pdfOpenParams: pdfOpenParams,
    );
  }

  void update() {
    final visible = _getVisiblePages();
    final visiblePages = visible.views, numVisiblePages = visiblePages.length;

    if (numVisiblePages == 0) return;
    final newCacheSize = math.max(_defaultCacheSize, 2 * numVisiblePages + 1);
    _buffer.resize(newCacheSize, idsToKeep: visible.ids);

    for (final page in visiblePages) {
      page.view.data!.updateVisibleArea(page.visibleArea);
    }
    for (final view in _buffer) {
      if (!visible.ids.contains(view.id)) view.updateVisibleArea(null);
    }

    renderingQueue.renderHighestPriority(_toVisiblePages(visible));

    final isSimpleLayout = _spreadMode == SpreadMode.none &&
        (_scrollMode == ScrollMode.page || _scrollMode == ScrollMode.vertical);
    final currentPageNumber = _currentPageNumber;
    var stillFullyVisible = false;

    for (final page in visiblePages) {
      if (page.percent < 100) break;
      if (page.id == currentPageNumber && isSimpleLayout) {
        stillFullyVisible = true;
        break;
      }
    }
    _setCurrentPageNumber(
      stillFullyVisible ? _currentPageNumber : visiblePages[0].id,
    );

    _updateLocation(visible.first!);
    eventBus.dispatch('updateviewarea', <String, Object?>{
      'source': this,
      'location': _location!.toMap(),
    });
  }

  Set<int>? _switchToEditAnnotationMode() {
    final visible = _getVisiblePages();
    final pagesToRefresh = <VisibleElement<PDFPageView>>[];
    final ids = visible.ids;
    for (final page in visible.views) {
      final view = page.view.data!;
      if (!view.hasEditableAnnotations()) {
        ids.remove(view.id);
        continue;
      }
      pagesToRefresh.add(page);
    }

    if (pagesToRefresh.isEmpty) return null;
    renderingQueue.renderHighestPriority(
      VisiblePages(
        views: <VisibleView>[
          for (final page in pagesToRefresh)
            VisibleView(id: page.id, view: page.view.data!),
        ],
        ids: ids,
      ),
    );

    return ids;
  }

  bool containsElement(web.Node? element) => container.contains(element);

  @override
  void focus() => container.focus();

  bool get _isContainerRtl =>
      web.window.getComputedStyle(container).direction == 'rtl';

  @override
  bool get isInPresentationMode =>
      presentationModeState == PresentationModeState.fullscreen;

  @override
  bool get isChangingPresentationMode =>
      presentationModeState == PresentationModeState.changing;

  bool get isHorizontalScrollbarEnabled => isInPresentationMode
      ? false
      : container.scrollWidth > container.clientWidth;

  bool get isVerticalScrollbarEnabled => isInPresentationMode
      ? false
      : container.scrollHeight > container.clientHeight;

  ViewerElement<PDFPageView> _viewerElementFor(PDFPageView view) {
    final cached = _viewerElements[view];
    if (cached != null && cached.id == view.id) return cached;
    return _viewerElements[view] = ViewerElement<PDFPageView>(
      id: view.id,
      div: DomElementGeometry(view.div),
      data: view,
    );
  }

  VisibleElements<PDFPageView> _getVisiblePages() {
    final views =
        _scrollMode == ScrollMode.page ? _scrollModePageState.pages : _pages;
    final horizontal = _scrollMode == ScrollMode.horizontal;
    final rtl = horizontal && _isContainerRtl;

    return getVisibleElements<PDFPageView>(
      scrollElement: ViewportGeometry.fromElement(container),
      views: <ViewerElement<PDFPageView>>[
        for (final view in views) _viewerElementFor(view),
      ],
      sortByVisibility: true,
      horizontal: horizontal,
      rtl: rtl,
    );
  }

  /// The visible pages, in the format used by the scroll/spread navigation.
  List<NavigationVisiblePage> getVisiblePagesForNavigation() =>
      <NavigationVisiblePage>[
        for (final page in _getVisiblePages().views)
          NavigationVisiblePage(
            id: page.id,
            y: page.y.round(),
            percent: page.percent,
            widthPercent: page.widthPercent,
          ),
      ];

  static VisiblePages _toVisiblePages(VisibleElements<PDFPageView> visible) {
    final first = visible.first, last = visible.last;
    return VisiblePages(
      views: <VisibleView>[
        for (final page in visible.views)
          VisibleView(id: page.id, view: page.view.data!),
      ],
      ids: visible.ids,
      first: first == null
          ? null
          : VisibleView(id: first.id, view: first.view.data!),
      last:
          last == null ? null : VisibleView(id: last.id, view: last.view.data!),
    );
  }

  void cleanup() {
    for (final pageView in _pages) {
      if (pageView.renderingState != RenderingState.finished) pageView.reset();
    }
  }

  void _cancelRendering() {
    for (final pageView in _pages) {
      pageView.cancelRendering();
    }
  }

  Future<pdfjs.PDFPageProxy?> _ensurePdfPageLoaded(PDFPageView pageView) async {
    final existing = pageView.pdfPage;
    if (existing != null) return existing;
    try {
      final pdfPage = await pdfDocument!.getPage(pageView.id);
      if (pageView.pdfPage == null) pageView.setPdfPage(pdfPage);
      return pdfPage;
    } catch (reason) {
      _consoleError('Unable to get page for page view: $reason');
      return null; // Page error -- there is nothing that can be done.
    }
  }

  bool _getScrollAhead(VisiblePages visible) {
    if (visible.views.isNotEmpty) {
      if (visible.first.id == 1) return true;
      if (visible.last.id == pagesCount) return false;
    }
    switch (_scrollMode) {
      case ScrollMode.page:
        return _scrollModePageState.scrollDown;
      case ScrollMode.horizontal:
        return scroll.right;
    }
    return scroll.down;
  }

  @override
  bool forceRendering([VisiblePages? currentlyVisiblePages]) {
    final visiblePages =
        currentlyVisiblePages ?? _toVisiblePages(_getVisiblePages());
    final scrollAhead = _getScrollAhead(visiblePages);
    final preRenderExtra =
        _spreadMode != SpreadMode.none && _scrollMode != ScrollMode.horizontal;

    final ignoreDetailViews =
        // If we are zooming, do not re-render the detail views. Re-renders on
        // zoom happen with a delay, and once the rendering happens it will also
        // trigger rendering of the detail views.
        _scaleTimeout != null ||
            // If we are scrolling and the rendering of a detail view was just
            // cancelled, it's because the user is scrolling too quickly and so
            // we constantly need to re-render a different area.
            // Don't attempt to re-render it: this will be done once the user
            // stops scrolling.
            (_scrollTimeout != null &&
                visiblePages.views.any((page) {
                  final view = page.view;
                  return view is PDFPageView &&
                      (view.detailView?.renderingCancelled ?? false);
                }));

    final view = renderingQueue.getHighestPriority(
      visiblePages,
      _pages,
      scrollAhead,
      preRenderExtra: preRenderExtra,
      ignoreDetailViews: ignoreDetailViews,
    );

    if (view != null) {
      final pageView = view is PDFPageDetailView
          ? view.pageView as PDFPageView
          : view as PDFPageView;
      unawaited(_ensurePdfPageLoaded(pageView).then((_) {
        renderingQueue.renderView(view);
      }));
      return true;
    }
    return false;
  }

  /// Whether all pages of the PDF document have identical widths and heights.
  @override
  bool get hasEqualPageSizes {
    if (_pages.isEmpty) return true;
    final firstPageView = _pages[0];
    for (var i = 1, ii = _pages.length; i < ii; ++i) {
      final pageView = _pages[i];
      if (pageView.width != firstPageView.width ||
          pageView.height != firstPageView.height) {
        return false;
      }
    }
    return true;
  }

  /// Returns sizes of the pages.
  List<PageOverview> getPagesOverview() {
    bool? initialOrientation;
    return <PageOverview>[
      for (final pageView in _pages)
        () {
          final viewport = pageView.pdfPage!.getViewport(scale: 1);
          final orientation = isPortraitOrientation(
            PageSize(width: viewport.width, height: viewport.height),
          );
          if (initialOrientation == null) {
            initialOrientation = orientation;
          } else if (enablePrintAutoRotate &&
              orientation != initialOrientation) {
            // Rotate to fit the initial orientation.
            return PageOverview(
              width: viewport.height,
              height: viewport.width,
              rotation: (viewport.rotation - 90).remainder(360),
            );
          }
          return PageOverview(
            width: viewport.width,
            height: viewport.height,
            rotation: viewport.rotation,
          );
        }(),
    ];
  }

  Future<OptionalContentConfig?> get optionalContentConfigPromise {
    final document = pdfDocument;
    if (document == null) return Future<OptionalContentConfig?>.value();
    final promise = _optionalContentConfigPromise;
    if (promise == null) {
      _consoleError('optionalContentConfigPromise: Not initialized yet.');
      // Prevent issues if the getter is accessed *before* the `onePageRendered`
      // promise has resolved; won't (normally) happen in the default viewer.
      return document.getOptionalContentConfig(intent: 'display');
    }
    return promise;
  }

  set optionalContentConfigPromise(Future<OptionalContentConfig?> promise) {
    if (pdfDocument == null) return;
    if (_optionalContentConfigPromise == null) {
      // Ignore the setter *before* the `onePageRendered` promise has resolved,
      // since it'll be overwritten anyway; won't happen in the default viewer.
      return;
    }
    final config =
        promise.then((value) => value ?? OptionalContentConfig(null));
    _optionalContentConfigPromise = config;

    refresh(optionalContentConfigPromise: config);

    eventBus.dispatch('optionalcontentconfigchanged', <String, Object?>{
      'source': this,
      'promise': config,
    });
  }

  @override
  Future<PDFOptionalContentConfig> get optionalContentConfig async {
    final config = await optionalContentConfigPromise;
    return ViewerOptionalContentConfig(config ?? OptionalContentConfig(null));
  }

  @override
  void replaceOptionalContentConfig(PDFOptionalContentConfig config) {
    if (config is ViewerOptionalContentConfig) {
      optionalContentConfigPromise =
          Future<OptionalContentConfig?>.value(config.config);
    }
  }

  /// One of the values in [ScrollMode].
  @override
  int get scrollMode => _scrollMode;

  /// The direction in which the document pages should be laid out within the
  /// scrolling container. The constants from [ScrollMode] should be used.
  @override
  set scrollMode(int mode) {
    if (_scrollMode == mode) return; // The Scroll mode didn't change.
    if (!isValidScrollMode(mode)) {
      throw ArgumentError('Invalid scroll mode: $mode');
    }
    if (pagesCount > PagesCountLimit.forceScrollModePage) {
      return; // Disabled for performance reasons.
    }
    _previousScrollMode = _scrollMode;

    _scrollMode = mode;
    eventBus.dispatch('scrollmodechanged', <String, Object?>{
      'source': this,
      'mode': mode,
    });

    updateScrollModeLayout(_currentPageNumber);
  }

  /// Applies the Scroll mode to the DOM (upstream `_updateScrollMode`);
  /// overridden by `PDFSinglePageViewer`.
  void updateScrollModeLayout([int? pageNumber]) {
    final scrollMode = _scrollMode;

    viewer.classList
      ..toggle('scrollHorizontal', scrollMode == ScrollMode.horizontal)
      ..toggle('scrollWrapped', scrollMode == ScrollMode.wrapped);

    if (pdfDocument == null || pageNumber == null || pageNumber == 0) return;

    if (scrollMode == ScrollMode.page) {
      _ensurePageViewVisible();
    } else if (_previousScrollMode == ScrollMode.page) {
      // Ensure that the current spreadMode is still applied correctly when
      // the *previous* scrollMode was `ScrollMode.PAGE`.
      updateSpreadModeLayout();
    }
    // Non-numeric scale values can be sensitive to the scroll orientation.
    // Call this before re-scrolling to the current page, to ensure that any
    // changes in scale don't move the current page.
    if (_currentScaleValue.isNotEmpty && _isNaNValue(_currentScaleValue)) {
      _setScale(_currentScaleValue, noScroll: true);
    }
    _setCurrentPageNumber(pageNumber, resetCurrentPageView: true);
    update();
  }

  /// One of the values in [SpreadMode].
  @override
  int get spreadMode => _spreadMode;

  /// Group the pages in spreads, starting with odd- or even-number pages
  /// (unless `SpreadMode.none` is used).
  @override
  set spreadMode(int mode) {
    if (_spreadMode == mode) return; // The Spread mode didn't change.
    if (!isValidSpreadMode(mode)) {
      throw ArgumentError('Invalid spread mode: $mode');
    }
    _spreadMode = mode;
    eventBus.dispatch('spreadmodechanged', <String, Object?>{
      'source': this,
      'mode': mode,
    });

    updateSpreadModeLayout(_currentPageNumber);
  }

  /// Applies the Spread mode to the DOM (upstream `_updateSpreadMode`);
  /// overridden by `PDFSinglePageViewer`.
  void updateSpreadModeLayout([int? pageNumber]) {
    if (pdfDocument == null) return;
    final pages = _pages;

    if (_scrollMode == ScrollMode.page) {
      _ensurePageViewVisible();
    } else {
      // Temporarily remove all the pages from the DOM.
      viewer.textContent = '';

      if (_spreadMode == SpreadMode.none) {
        for (final pageView in _pages) {
          viewer.append(pageView.div);
        }
      } else {
        final parity = _spreadMode - 1;
        web.HTMLElement? spread;
        for (var i = 0, ii = pages.length; i < ii; ++i) {
          if (spread == null) {
            spread = web.document.createElement('div') as web.HTMLDivElement
              ..className = 'spread';
            viewer.append(spread);
          } else if (i % 2 == parity) {
            spread = spread.cloneNode(false) as web.HTMLElement;
            viewer.append(spread);
          }
          spread.append(pages[i].div);
        }
      }
    }

    if (pageNumber == null || pageNumber == 0) return;
    // Non-numeric scale values can be sensitive to the scroll orientation.
    // Call this before re-scrolling to the current page, to ensure that any
    // changes in scale don't move the current page.
    if (_currentScaleValue.isNotEmpty && _isNaNValue(_currentScaleValue)) {
      _setScale(_currentScaleValue, noScroll: true);
    }
    _setCurrentPageNumber(pageNumber, resetCurrentPageView: true);
    update();
  }

  int _getPageAdvance(int currentPageNumber, {bool previous = false}) =>
      computePageAdvance(
        scrollMode: _scrollMode,
        spreadMode: _spreadMode,
        currentPageNumber: currentPageNumber,
        visiblePages: getVisiblePagesForNavigation,
        previous: previous,
      );

  /// Go to the next page, taking scroll/spread-modes into account.
  /// Returns whether navigation occurred.
  @override
  bool nextPage() {
    final currentPageNumber = _currentPageNumber, pagesCount = this.pagesCount;

    if (currentPageNumber >= pagesCount) return false;
    var advance = _getPageAdvance(currentPageNumber);
    if (advance == 0) advance = 1;

    this.currentPageNumber = math.min(currentPageNumber + advance, pagesCount);
    return true;
  }

  /// Go to the previous page, taking scroll/spread-modes into account.
  /// Returns whether navigation occurred.
  @override
  bool previousPage() {
    final currentPageNumber = _currentPageNumber;

    if (currentPageNumber <= 1) return false;
    var advance = _getPageAdvance(currentPageNumber, previous: true);
    if (advance == 0) advance = 1;

    this.currentPageNumber = math.max(currentPageNumber - advance, 1);
    return true;
  }

  /// Changes the current zoom level by the specified amount.
  ///
  /// Either [steps] or [scaleFactor] must be provided. [origin] holds the x
  /// and y coordinates of the scale transformation origin.
  void updateScale({
    int drawingDelay = -1,
    double? scaleFactor,
    int? steps,
    List<num>? origin,
  }) {
    if (steps == null && scaleFactor == null) {
      throw ArgumentError(
        'Invalid updateScale options: either `steps` or `scaleFactor` must be '
        'provided.',
      );
    }
    if (pdfDocument == null) return;
    var newScale = _currentScale;
    if (scaleFactor != null && scaleFactor > 0 && scaleFactor != 1) {
      newScale = (newScale * scaleFactor * 100).round() / 100;
    } else if (steps != null && steps != 0) {
      final delta = steps > 0 ? defaultScaleDelta : 1 / defaultScaleDelta;
      final round = steps > 0
          ? (double value) => value.ceilToDouble()
          : (double value) => value.floorToDouble();
      var remaining = steps.abs();
      do {
        newScale =
            round(double.parse((newScale * delta).toStringAsFixed(2)) * 10) /
                10;
      } while (--remaining > 0);
    }
    newScale = newScale.clamp(minScale, maxScale);
    _setScale(
      newScale,
      noScroll: false,
      drawingDelay: drawingDelay,
      origin: origin,
    );
  }

  /// Increase the current zoom level one, or more, times.
  @override
  void increaseScale({int drawingDelay = -1, int? steps, List<num>? origin}) {
    updateScale(drawingDelay: drawingDelay, steps: steps ?? 1, origin: origin);
  }

  /// Decrease the current zoom level one, or more, times.
  @override
  void decreaseScale({int drawingDelay = -1, int? steps, List<num>? origin}) {
    updateScale(
      drawingDelay: drawingDelay,
      steps: -(steps ?? 1),
      origin: origin,
    );
  }

  void _updateContainerHeightCss([int? height]) {
    final value = height ?? container.clientHeight;
    if (value != _previousContainerHeight) {
      _previousContainerHeight = value;
      docStyle.setProperty('--viewer-container-height', '${value}px');
    }
  }

  void _resizeObserverCallback(List<web.ResizeObserverEntry> entries) {
    for (final entry in entries) {
      if (entry.target == container) {
        final sizes = entry.borderBoxSize.toDart;
        if (sizes.isNotEmpty) {
          _updateContainerHeightCss(sizes.first.blockSize.floor());
        }
        _containerTopLeft = null;
        break;
      }
    }
  }

  /// `[offsetTop, offsetLeft]` of the container.
  List<int> get containerTopLeft => _containerTopLeft ??= <int>[
        container.offsetTop,
        container.offsetLeft,
      ];

  void _cleanupTimeouts() {
    _scaleTimeout?.cancel();
    _scaleTimeout = null;
    _scrollTimeout?.cancel();
    _scrollTimeout = null;
  }

  void _cleanupSwitchAnnotationEditorMode() {
    _switchAnnotationEditorModeAC?.abort();
    _switchAnnotationEditorModeAC = null;

    _switchAnnotationEditorModeTimeout?.cancel();
    _switchAnnotationEditorModeTimeout = null;
  }

  void _preloadEditingData(int mode) {
    switch (mode) {
      case AnnotationEditorType.stamp:
        unawaited(_mlManager?.loadModel('altText'));
      case AnnotationEditorType.signature:
        // Start to load the signature data.
        unawaited(_signatureManager?.loadSignatures());
    }
  }

  @override
  int get annotationEditorMode => _annotationEditorUIManager != null
      ? _annotationEditorMode
      : AnnotationEditorType.disable;

  @override
  set annotationEditorMode(int mode) => setAnnotationEditorMode(mode);

  /// Changes the annotation editor mode.
  ///
  /// [editId] is the ID of the existing annotation to edit; [isFromKeyboard]
  /// is true if the mode change is due to a keyboard action;
  /// [mustEnterInEditMode] is true if the editor must enter edit mode;
  /// [editComment] is true if the editor must enter comment edit mode.
  void setAnnotationEditorMode(
    int mode, {
    String? editId,
    bool isFromKeyboard = false,
    bool mustEnterInEditMode = false,
    bool editComment = false,
  }) {
    final uiManager = _annotationEditorUIManager;
    if (uiManager == null) {
      throw StateError('The AnnotationEditor is not enabled.');
    }
    if (_annotationEditorMode == mode) {
      return; // The AnnotationEditor mode didn't change.
    }
    if (!isValidAnnotationEditorMode(mode)) {
      throw ArgumentError('Invalid AnnotationEditor mode: $mode');
    }
    final pdfDocument = this.pdfDocument;
    if (pdfDocument == null) return;
    _preloadEditingData(mode);

    Future<void> updater() async {
      _cleanupSwitchAnnotationEditorMode();
      _annotationEditorMode = mode;
      await uiManager.updateMode(
        mode,
        editId: editId,
        isFromUser: true,
        isFromKeyboard: isFromKeyboard,
        mustEnterInEditMode: mustEnterInEditMode,
        editComment: editComment,
      );
      if (mode != _annotationEditorMode ||
          !identical(pdfDocument, this.pdfDocument)) {
        // Since `updateMode` is async, the active mode could have changed.
        return;
      }
      eventBus.dispatch('annotationeditormodechanged', <String, Object?>{
        'source': this,
        'mode': mode,
      });
    }

    if (mode == AnnotationEditorType.none ||
        _annotationEditorMode == AnnotationEditorType.none) {
      final isEditing = mode != AnnotationEditorType.none;
      if (!isEditing) {
        pdfDocument.annotationStorage.resetModifiedIds();
      }
      // We need to cleanup whatever pages being rendered.
      cleanup();
      for (final pageView in _pages) {
        pageView.toggleEditingMode(isEditing);
      }
      // We must call #switchToEditAnnotationMode unconditionally to ensure that
      // page is rendered if it's useful or not.
      final idsToRefresh = _switchToEditAnnotationMode();
      if (isEditing && idsToRefresh != null) {
        // We're editing so we must switch to editing mode when the rendering is
        // done.
        _cleanupSwitchAnnotationEditorMode();
        final ac = _switchAnnotationEditorModeAC = web.AbortController();
        final signal = web.AbortSignal.any(<web.AbortSignal>[
          _eventAbortController!.signal,
          ac.signal,
        ].toJS);

        eventBus.internalOn(
          'pagerendered',
          (Object? event) {
            final pageNumber = event is Map ? event['pageNumber'] : null;
            idsToRefresh.remove(pageNumber);
            if (idsToRefresh.isEmpty) {
              _switchAnnotationEditorModeTimeout =
                  Timer(Duration.zero, () => unawaited(updater()));
            }
          },
          signal: signal,
        );
        return;
      }
    }
    unawaited(updater());
  }

  /// Updates all the page views, e.g. after a scale/rotation change.
  void refresh({
    bool noUpdate = false,
    double scale = 0,
    int? rotation,
    Future<OptionalContentConfig>? optionalContentConfigPromise,
    int drawingDelay = -1,
  }) {
    if (pdfDocument == null) return;
    for (final pageView in _pages) {
      pageView.update(
        scale: scale,
        rotation: rotation,
        optionalContentConfigPromise: optionalContentConfigPromise,
        drawingDelay: drawingDelay,
      );
    }
    _cleanupTimeouts();

    if (!noUpdate) update();
  }

  static void _consoleError(String message) => web.console.error(message.toJS);

  /// JavaScript's `value | 0` for a string.
  static int _toInt32(String value) {
    final number = double.tryParse(value.trim());
    return number != null && number.isFinite ? number.truncate() : 0;
  }
}

final class _PageSpot {
  const _PageSpot({required this.left, required this.top});
  final num left;
  final num top;
}
