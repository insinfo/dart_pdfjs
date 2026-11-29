// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:async';
import 'dart:typed_data';

import '../core/operator_list.dart';
import '../shared/message_handler.dart';
import '../shared/util.dart'
    show
        AnnotationMode,
        PasswordException,
        PasswordResponses,
        RenderingIntentFlag,
        warn;
import 'annotation_storage.dart';
import 'api_utils.dart';
import 'binary_data_loader_stub.dart'
    if (dart.library.js_interop) 'binary_data_loader_web.dart' as binary_data;
import 'canvas_backend_stub.dart'
    if (dart.library.js_interop) 'canvas_backend.dart' as canvas_backend;
import 'canvas_bbox_reader.dart';
import 'debugger_hooks.dart';
import 'display_utils.dart';
import 'filter_factory_default_stub.dart'
    if (dart.library.js_interop) 'filter_factory_default_web.dart'
    as filter_factory;
import 'metadata.dart';
import 'optional_content_config.dart';
import 'pdf_objects.dart';
import 'webgpu_stub.dart' if (dart.library.js_interop) 'webgpu.dart' as webgpu
    show initGPU;
import 'pdf_worker.dart';
import 'source_loader_stub.dart'
    if (dart.library.js_interop) 'source_loader_web.dart' as source_loader;
import 'worker_options.dart';
import 'worker_transport.dart';
import 'xfa_text.dart';

export 'canvas_backend_stub.dart'
    if (dart.library.js_interop) 'canvas_backend.dart' show CanvasPageRenderer;
export 'pdf_worker.dart' show LoopbackPort, PDFWorker;
export 'worker_options.dart' show GlobalWorkerOptions;

/// Data accepted by [getDocument].
///
/// Browser builds fetch [url] directly. Other platforms can supply [urlLoader]
/// to choose their HTTP client, while [data] works on every platform.
class DocumentInitParameters {
  final Uint8List? data;
  final Uri? url;
  final String? password;
  final String? docBaseUrl;
  final bool enableXfa;
  final Map<String, dynamic> evaluatorOptions;
  final FutureOr<Uint8List> Function(Uri url)? urlLoader;

  /// The worker used to parse the document. When omitted, a worker is
  /// created for the document from [GlobalWorkerOptions] (falling back to a
  /// fake worker running on the main thread) and destroyed with it.
  final PDFWorker? worker;

  /// Base URL of the built-in CMap files (`.bcmap`), needed by CJK fonts that
  /// use predefined CMaps. pdf.js ships them in `external/bcmaps/`.
  final String? cMapUrl;

  /// Whether the files at [cMapUrl] are binary-packed (`.bcmap`).
  final bool cMapPacked;

  /// Base URL of the standard font files (`external/standard_fonts/` in
  /// pdf.js), used for non-embedded standard fonts.
  final String? standardFontDataUrl;

  /// Whether system fonts may be used for non-embedded standard fonts.
  final bool useSystemFonts;

  /// Base URL of the WebAssembly files (`external/jbig2/jbig2.wasm` in
  /// pdf.js, the PDFium JBIG2/CCITTFax decoders).
  final String? wasmUrl;

  /// Attempt to use WebAssembly (the `jbig2.wasm` decoders and the compiled
  /// PostScript functions) in order to improve performance; the pure Dart
  /// implementations are used otherwise, and outside the browsers.
  final bool useWasm;

  /// Base URL of the predefined ICC profiles (`external/iccs/` in pdf.js).
  /// Setting it enables the ICC conversion of DeviceCMYK with the
  /// `CGATS001Compat-v2-micro.icc` profile (embedded in this port), as pdf.js
  /// does once that profile can be fetched.
  final String? iccUrl;

  /// Render mesh shadings with WebGPU when available.
  final bool enableWebGPU;

  /// Reject when malformed content is encountered instead of skipping it.
  final bool stopAtErrors;

  /// Custom loader for CMap and standard font files. Defaults to `fetch` in
  /// browsers and to [urlLoader] elsewhere.
  final binary_data.BinaryDataFetch? fetchBinaryData;

  /// Enables special hooks for debugging PDF.js (see `web/debugger.mjs` and
  /// [PDFBugGlobals]): the page stats, the font inspector and the stepper.
  final bool pdfBug;

  DocumentInitParameters({
    dynamic data,
    dynamic url,
    this.password,
    this.docBaseUrl,
    this.enableXfa = false,
    this.evaluatorOptions = const {},
    this.urlLoader,
    this.worker,
    this.cMapUrl,
    this.cMapPacked = true,
    this.standardFontDataUrl,
    this.useSystemFonts = true,
    this.wasmUrl,
    this.useWasm = true,
    this.iccUrl,
    this.enableWebGPU = false,
    this.stopAtErrors = false,
    this.fetchBinaryData,
    this.pdfBug = false,
  })  : data = data == null ? null : getDataProp(data),
        url = url == null ? null : getUrlProp(url) {
    if (this.data == null && this.url == null) {
      throw ArgumentError('DocumentInitParameters requires data or url.');
    }
    if (this.data != null && this.url != null) {
      throw ArgumentError('Specify either data or url, not both.');
    }
  }
}

/// Rendering arguments shared by the built-in canvas renderer and custom
/// renderers.
class RenderParameters {
  final dynamic canvasContext;
  final PageViewport viewport;
  final List<num>? transform;
  final String background;
  final String intent;
  final AnnotationStorage? annotationStorage;
  final bool Function(int index)? operationsFilter;

  /// The visibility of the optional content groups. All the content is
  /// visible when omitted.
  final OptionalContentConfig? optionalContentConfig;

  /// Which annotations are rendered (an [AnnotationMode] value): all their
  /// appearances by default, like pdf.js.
  final int annotationMode;

  /// Overrides the background and foreground colors (`{'background': ...,
  /// 'foreground': ...}`), for high-contrast modes.
  final Map<String, String>? pageColors;

  /// Canvases (`HTMLCanvasElement`) of the annotations rendered in their own
  /// canvas, keyed by annotation id; filled while rendering.
  final Map<String, Object>? annotationCanvasMap;

  /// Render the page in editing mode.
  final bool isEditing;

  /// Record the location of images in the PDF (see
  /// [PDFPageProxy.imageCoordinates]).
  final bool recordImages;

  /// Record the dependencies and bounding boxes of all PDF operations that
  /// render onto the canvas (see [PDFPageProxy.recordedBBoxes]).
  final bool recordOperations;

  const RenderParameters({
    required this.canvasContext,
    required this.viewport,
    this.transform,
    this.background = '#ffffff',
    this.intent = 'display',
    this.annotationStorage,
    this.operationsFilter,
    this.optionalContentConfig,
    this.annotationMode = AnnotationMode.enable,
    this.pageColors,
    this.annotationCanvasMap,
    this.isEditing = false,
    this.recordImages = false,
    this.recordOperations = false,
  });
}

/// What a rendering records, as decided by [PDFPageProxy.render] (the
/// `dependencyTracker`/`imagesTracker` parameters and the `pdfBug` option of
/// pdf.js' `InternalRenderTask`).
class PDFRenderingSetup {
  const PDFRenderingSetup({
    required this.pageIndex,
    this.pdfBug = false,
    this.recordOperations = false,
    this.recordDebugMetadata = false,
    this.recordImages = false,
  });

  /// The index of the rendered page.
  final int pageIndex;

  /// Whether the debugging hooks are enabled: a stepper is created when
  /// [PDFBugGlobals.stepperManager] is enabled.
  final bool pdfBug;

  /// Record the bounding boxes and the dependencies of the operations
  /// (`CanvasDependencyTracker`).
  final bool recordOperations;

  /// Also record the dependencies metadata used by the debugger's stepper.
  final bool recordDebugMetadata;

  /// Record the location of the images (`CanvasImagesTracker`).
  final bool recordImages;
}

/// A renderer able to record the bounding boxes of the operations and the
/// location of the images, and to run the debugger's stepper.
abstract interface class PDFRecordingPageRenderer implements PDFPageRenderer {
  /// Set before [render] is called.
  set renderingSetup(PDFRenderingSetup setup);

  /// The stepper of the debugger, once the rendering started.
  PDFBugStepper? get stepper;

  /// The bounding boxes recorded so far, if [PDFRenderingSetup
  /// .recordOperations] was set and the rendering started.
  BBoxReader? takeRecordedBBoxes();

  /// The dependencies recorded for the debugger, if any.
  Map<int, DependencyDebugMetadata>? takeDebugMetadata();

  /// The coordinates of the images, if [PDFRenderingSetup.recordImages] was
  /// set and the rendering started.
  Float32List? takeImageCoordinates();
}

/// An adapter that consumes a core [OperatorList].
///
/// [CanvasGraphics] implements this contract in web builds. Keeping the
/// contract explicit also makes page rendering deterministic in tests and
/// allows non-canvas targets to provide their own backend.
abstract interface class PDFPageRenderer {
  FutureOr<void> render(
    OperatorList operatorList,
    RenderParameters parameters,
  );

  void cancel([dynamic reason]) {}
}

/// A renderer that draws the operator list in chunks and can pause between
/// them (pdf.js' `InternalRenderTask._continue`).
///
/// [RenderTask] installs [continueHook]: the renderer calls it with the
/// function that resumes the rendering, each time it starts or resumes a
/// chunk; the hook forwards it to [RenderTask.onContinue] when it is set.
abstract interface class PDFContinuablePageRenderer implements PDFPageRenderer {
  set continueHook(void Function(void Function() next)? hook);
}

typedef PDFPageRendererFactory = PDFPageRenderer Function(
  RenderParameters parameters,
);

PDFPageRenderer _createCanvasRenderer(RenderParameters parameters) {
  return canvas_backend.createCanvasPageRenderer(parameters);
}

PDFPageRendererFactory? _defaultRendererFactory = _createCanvasRenderer;

/// Registers the display backend used when [PDFPageProxy.render] does not
/// receive an explicit renderer factory.
void setDefaultPageRendererFactory(PDFPageRendererFactory? factory) {
  _defaultRendererFactory = factory;
}

/// Restores the built-in browser Canvas 2D backend after a custom renderer.
void resetDefaultPageRendererFactory() {
  _defaultRendererFactory = _createCanvasRenderer;
}

/// A cancellable handle returned immediately by [PDFPageProxy.render].
class RenderTask {
  final Completer<void> _completer = Completer<void>();
  PDFPageRenderer? _renderer;
  bool _cancelled = false;
  bool _settled = false;

  /// Callback for incremental rendering: called each time the rendering is
  /// about to start or resume a chunk, with the function that continues it.
  /// Not calling that function pauses the rendering (the viewer uses it to
  /// render the pages by priority).
  void Function(void Function() cont)? onContinue;

  Future<void> get promise => _completer.future;
  bool get cancelled => _cancelled;

  BBoxReader? _recordedBBoxes;
  Float32List? _imageCoordinates;

  /// The bounding boxes recorded by this rendering, when it was started with
  /// [RenderParameters.recordOperations] (and the page had none yet).
  BBoxReader? get recordedBBoxes => _recordedBBoxes;

  /// The coordinates of the images (see [PDFPageProxy.imageCoordinates])
  /// recorded by this rendering, when it was started with
  /// [RenderParameters.recordImages] (and the page had none yet).
  Float32List? get imageCoordinates => _imageCoordinates;

  void cancel([int extraDelay = 0]) {
    if (_settled || _cancelled) return;
    _cancelled = true;
    final exception = RenderingCancelledException(
      'Rendering cancelled, page rendering is no longer required.',
      extraDelay,
    );
    _renderer?.cancel(exception);
    _fail(exception);
  }

  void _attach(PDFPageRenderer renderer) {
    _renderer = renderer;
    if (renderer is PDFContinuablePageRenderer) {
      renderer.continueHook = (next) {
        final callback = onContinue;
        if (callback != null) {
          callback(next);
        } else {
          next();
        }
      };
    }
    if (_cancelled) {
      renderer.cancel(RenderingCancelledException('Rendering cancelled.'));
    }
  }

  void _complete() {
    if (_settled || _cancelled) return;
    _settled = true;
    _completer.complete();
  }

  void _fail(Object error, [StackTrace? stackTrace]) {
    if (_settled) return;
    _settled = true;
    _completer.completeError(error, stackTrace);
  }
}

/// A cancellable handle for asynchronous document loading.
class PDFDocumentLoadingTask {
  final String docId;
  final Completer<PDFDocumentProxy> _completer = Completer<PDFDocumentProxy>();
  WorkerTransport? _transport;
  PDFWorker? _ownedWorker;
  bool _destroyed = false;
  void Function(Map<String, int> progress)? onProgress;

  /// Called when the document needs a password: [PasswordResponses
  /// .needPassword] when none was given, [PasswordResponses
  /// .incorrectPassword] when it was wrong. Call `updatePassword` with the
  /// new password to retry, or with an [Exception] to abort loading. Without
  /// a callback the loading fails with a `PasswordException`.
  void Function(void Function(Object? password) updatePassword, int reason)?
      onPassword;

  PDFDocumentLoadingTask._(this.docId);

  Future<PDFDocumentProxy> get promise => _completer.future;
  bool get destroyed => _destroyed;

  Future<void> destroy() async {
    if (_destroyed) return;
    _destroyed = true;
    final transport = _transport;
    if (transport != null) {
      await transport.destroy();
    } else {
      _ownedWorker?.destroy();
    }
    if (!_completer.isCompleted) {
      _completer.completeError(StateError('Loading task destroyed.'));
    } else {
      try {
        final document = await _completer.future;
        await document.destroy();
      } catch (_) {
        // The original loading error remains the authoritative error.
      }
    }
  }

  void _complete(PDFDocumentProxy document) {
    if (_destroyed || _completer.isCompleted) return;
    _completer.complete(document);
  }

  void _fail(Object error, StackTrace stackTrace) {
    if (_completer.isCompleted) return;
    _completer.completeError(error, stackTrace);
  }
}

int _nextDocumentId = 0;

/// Starts loading a PDF document.
///
/// [source] may be a [Uint8List], [ByteBuffer], `List<int>`, String containing
/// binary bytes, URI/String URL, a parameter map, or [DocumentInitParameters].
PDFDocumentLoadingTask getDocument(dynamic source) {
  final parameters = _normalizeSource(source);
  final task = PDFDocumentLoadingTask._('d${++_nextDocumentId}');
  scheduleMicrotask(() => _loadDocument(task, parameters));
  return task;
}

DocumentInitParameters _normalizeSource(dynamic source) {
  if (source is DocumentInitParameters) return source;
  if (source is Uint8List || source is ByteBuffer || source is List<int>) {
    return DocumentInitParameters(data: source);
  }
  if (source is Uri) return DocumentInitParameters(url: source);
  if (source is String) {
    final uri = Uri.tryParse(source);
    if (uri != null && uri.hasScheme) {
      return DocumentInitParameters(url: uri);
    }
    return DocumentInitParameters(data: source);
  }
  if (source is Map) {
    return DocumentInitParameters(
      data: source['data'],
      url: source['url'],
      password: source['password'] as String?,
      docBaseUrl: source['docBaseUrl'] as String?,
      enableXfa: source['enableXfa'] == true,
      evaluatorOptions:
          (source['evaluatorOptions'] as Map?)?.cast<String, dynamic>() ??
              const {},
      urlLoader: source['urlLoader'] as FutureOr<Uint8List> Function(Uri)?,
      worker: source['worker'] as PDFWorker?,
      cMapUrl: source['cMapUrl'] as String?,
      cMapPacked: source['cMapPacked'] as bool? ?? true,
      standardFontDataUrl: source['standardFontDataUrl'] as String?,
      useSystemFonts: source['useSystemFonts'] as bool? ?? true,
      wasmUrl: source['wasmUrl'] as String?,
      useWasm: source['useWasm'] != false,
      iccUrl: source['iccUrl'] as String?,
      enableWebGPU: source['enableWebGPU'] == true,
      stopAtErrors: source['stopAtErrors'] == true,
      fetchBinaryData:
          source['fetchBinaryData'] as binary_data.BinaryDataFetch?,
      pdfBug: source['pdfBug'] == true,
    );
  }
  throw ArgumentError('Invalid getDocument source.');
}

Future<void> _loadDocument(
  PDFDocumentLoadingTask task,
  DocumentInitParameters parameters,
) async {
  try {
    // As in pdf.js, the GPU is initialized while the document loads.
    final gpuFuture =
        parameters.enableWebGPU ? webgpu.initGPU() : Future<bool>.value(false);
    var bytes = parameters.data;
    if (bytes == null) {
      final loader = parameters.urlLoader;
      bytes = loader != null
          ? await loader(parameters.url!)
          : await source_loader.loadPdfUrl(
              parameters.url!,
              onProgress: task.onProgress,
            );
    }
    if (task.destroyed) return;
    task.onProgress?.call({'loaded': bytes.length, 'total': bytes.length});

    var worker = parameters.worker;
    if (worker == null) {
      final port = GlobalWorkerOptions.workerPort;
      if (port is ComObj) {
        worker = PDFWorker.fromPort(port: port);
      } else {
        worker = task._ownedWorker = PDFWorker();
      }
    }
    await worker.promise;
    final hasGPU = await gpuFuture;
    if (task.destroyed) return;

    final docId = task.docId;
    final workerId = await worker.messageHandler.sendWithPromise(
      'GetDocRequest',
      <String, dynamic>{
        'docId': docId,
        'source': <String, dynamic>{
          'data': bytes,
          'docId': docId,
          'password': parameters.password,
          'docBaseUrl': parameters.docBaseUrl ?? parameters.url?.toString(),
          'enableXfa': parameters.enableXfa,
          'evaluatorOptions': <String, dynamic>{
            // As in pdf.js, the content is evaluated leniently unless
            // `stopAtErrors` is set.
            'ignoreErrors': !parameters.stopAtErrors,
            'cMapPacked': parameters.cMapPacked,
            'useSystemFonts': parameters.useSystemFonts,
            // The worker asks the main thread for CMaps and standard fonts
            // (`FetchBinaryData`), which works with real and fake workers.
            'useWorkerFetch': false,
            'useWasm': parameters.useWasm,
            // As in pdf.js, only given to the worker when it fetches the
            // files itself; otherwise it asks the main thread for them.
            'wasmUrl': parameters.evaluatorOptions['useWorkerFetch'] == true
                ? parameters.wasmUrl
                : null,
            'isOffscreenCanvasSupported':
                FeatureTest.isOffscreenCanvasSupported,
            'isImageDecoderSupported': FeatureTest.isImageDecoderSupported,
            'iccUrl': parameters.iccUrl,
            'hasGPU': hasGPU,
            ...parameters.evaluatorOptions,
          },
        },
      },
    );
    if (task.destroyed) return;

    final messageHandler =
        MessageHandler(docId, workerId as String, worker.port);
    final transport = task._transport = WorkerTransport(
      messageHandler: messageHandler,
      worker: worker,
      docId: docId,
      ownsWorker: identical(worker, task._ownedWorker),
      fetchBinaryData: _binaryDataFetch(parameters),
      pdfBug: parameters.pdfBug,
    );
    final info = await _readyWithPassword(task, transport);
    if (task.destroyed) return;
    final metadata = await transport.getMetadata();
    if (task.destroyed) return;
    final documentInfo = metadata.isNotEmpty && metadata[0] is Map
        ? Map<String, dynamic>.from(metadata[0] as Map)
        : <String, dynamic>{};
    task._complete(PDFDocumentProxy._(transport, info, documentInfo));
  } catch (error, stackTrace) {
    if (!task.destroyed) {
      await task._transport?.destroy();
      if (task._transport == null) task._ownedWorker?.destroy();
    }
    task._fail(error, stackTrace);
  }
}

/// Waits for the worker to parse the document, asking
/// [PDFDocumentLoadingTask.onPassword] for a password as long as the worker
/// reports a [PasswordException] (`PasswordRequest` in pdf.js).
Future<WorkerDocumentInfo> _readyWithPassword(
  PDFDocumentLoadingTask task,
  WorkerTransport transport,
) async {
  while (true) {
    try {
      return await transport.ready();
    } on PasswordException catch (exception) {
      final onPassword = task.onPassword;
      if (onPassword == null || task.destroyed) rethrow;
      final response = Completer<Object?>();
      onPassword((password) {
        if (!response.isCompleted) response.complete(password);
      }, exception.code);
      final password = await response.future;
      if (password is Exception || password is Error) {
        throw password!;
      }
      await transport.messageHandler.sendWithPromise(
        'UpdatePassword',
        password?.toString() ?? '',
      );
    }
  }
}

binary_data.BinaryDataFetch? _binaryDataFetch(
  DocumentInitParameters parameters,
) {
  final custom = parameters.fetchBinaryData;
  if (custom != null) return custom;
  if (parameters.cMapUrl == null &&
      parameters.standardFontDataUrl == null &&
      parameters.wasmUrl == null) {
    return null;
  }
  final loader = parameters.urlLoader;
  if (loader != null) {
    return (kind, filename) async {
      final base = kind == 'cMapUrl'
          ? parameters.cMapUrl
          : kind == 'standardFontDataUrl'
              ? parameters.standardFontDataUrl
              : kind == 'wasmUrl'
                  ? parameters.wasmUrl
                  : null;
      if (base == null || base.isEmpty) {
        throw StateError('Ensure that the `$kind` API parameter is provided.');
      }
      return loader(Uri.parse('$base$filename'));
    };
  }
  return binary_data.createDefaultBinaryDataFetch(
    cMapUrl: parameters.cMapUrl,
    standardFontDataUrl: parameters.standardFontDataUrl,
    wasmUrl: parameters.wasmUrl,
  );
}

/// The pages to take from a document, see [PDFDocumentProxy.extractPages].
class PageInfo {
  const PageInfo({
    this.document,
    this.password,
    this.includePages,
    this.excludePages,
    this.pageIndices,
    this.insertAfter,
  });

  /// The data of another PDF file, or `null` for the current document.
  final Uint8List? document;

  /// The password of [document], if any.
  final String? password;

  /// Included ranges (inclusive `[start, end]` lists) or indices (`int`).
  final List<Object>? includePages;

  /// Excluded ranges (inclusive `[start, end]` lists) or indices (`int`).
  final List<Object>? excludePages;

  /// Position of the pages in the final document.
  final List<int>? pageIndices;

  /// 0-based index in the base sequential document after which to insert
  /// the pages. Cannot be combined with [pageIndices].
  final int? insertAfter;

  Map<String, dynamic> toMessage() => <String, dynamic>{
        'document': document,
        if (password != null) 'password': password,
        if (includePages != null) 'includePages': includePages,
        if (excludePages != null) 'excludePages': excludePages,
        if (pageIndices != null) 'pageIndices': pageIndices,
        if (insertAfter != null) 'insertAfter': insertAfter,
      };
}

/// Public facade for a parsed PDF document.
class PDFDocumentProxy {
  final WorkerTransport _transport;
  final WorkerDocumentInfo _info;
  final Map<String, dynamic> _documentInfo;
  final Map<int, PDFPageProxy> _pageCache = {};
  final Map<int, Future<PDFPageProxy>> _pagePromises = {};
  final AnnotationStorage annotationStorage = AnnotationStorage();
  bool _destroyed = false;

  PDFDocumentProxy._(this._transport, this._info, this._documentInfo);

  int get numPages => _info.numPages;
  List<String?> get fingerprints => _info.fingerprints;

  /// True if only XFA form.
  bool get isPureXfa => _info.htmlForXfa != null;

  /// NOTE: This is (mostly) intended to support printing of XFA forms.
  ///
  /// An object representing a HTML tree structure to render the XFA
  /// (`{name, attributes, children}`, whose children are the pages), or
  /// `null` when no XFA form exists.
  Map<String, Object?>? get allXfaHtml => _asXfaHtml(_info.htmlForXfa);
  String? get fingerprint => fingerprints.firstOrNull;
  bool get destroyed => _destroyed;

  /// Whether the document is parsed on the main thread.
  bool get usesFakeWorker => _transport.worker.isFake;

  Future<PDFPageProxy> getPage(int pageNumber) async {
    _ensureActive();
    if (pageNumber < 1 || pageNumber > numPages) {
      throw RangeError.range(pageNumber, 1, numPages, 'pageNumber');
    }
    final cached = _pageCache[pageNumber];
    if (cached != null) return cached;
    final page = await _pagePromises.putIfAbsent(pageNumber, () async {
      final info = await _transport.getPage(pageNumber - 1);
      return PDFPageProxy._(this, pageNumber - 1, info);
    });
    _ensureActive();
    return _pageCache.putIfAbsent(pageNumber, () => page);
  }

  Map<String, dynamic> getDocumentInfo() {
    _ensureActive();
    return Map<String, dynamic>.unmodifiable(_documentInfo);
  }

  /// Builds a new PDF from pages of this document and/or other documents,
  /// see [PageInfo]. Resolves with the full data of the new document, or
  /// `null` if it couldn't be created.
  final Map<String, Future<Object?>> _methodPromises = {};

  /// Sends [action] to the worker once and caches the answer, like the
  /// `#methodPromises` of pdf.js' `WorkerTransport`.
  Future<T> _cached<T>(String action, T Function(Object? data) convert) {
    _ensureActive();
    return _methodPromises
        .putIfAbsent(
          action,
          () => _transport.messageHandler
              .sendWithPromise(action, null)
              .then<Object?>(convert),
        )
        .then((value) => value as T);
  }

  /// The named destinations of the document (`name -> explicit destination`).
  Future<Map<String, dynamic>> getDestinations() => _cached(
        'GetDestinations',
        (data) => data is Map ? Map<String, dynamic>.from(data) : {},
      );

  /// The explicit destination for the named destination [id], or `null`.
  Future<List<dynamic>?> getDestination(String id) async {
    _ensureActive();
    final data = await _transport.messageHandler
        .sendWithPromise('GetDestination', <String, dynamic>{'id': id});
    return data is List ? List<dynamic>.from(data) : null;
  }

  /// The zero-based index of the page whose reference is [ref] (`{num, gen}`
  /// or a core `Ref`).
  Future<int> getPageIndex(Object ref) async {
    _ensureActive();
    final (refNum, refGen) = switch (ref) {
      final Map<dynamic, dynamic> map => (map['num'], map['gen']),
      _ => ((ref as dynamic).num, (ref as dynamic).gen),
    };
    if (refNum is! int || refGen is! int || refNum < 0 || refGen < 0) {
      throw ArgumentError('Invalid pageIndex request.');
    }
    final index = await _transport.messageHandler.sendWithPromise(
      'GetPageIndex',
      <String, dynamic>{'num': refNum, 'gen': refGen},
    );
    return (index as num).toInt();
  }

  /// The page labels, or `null` when the document has none.
  Future<List<String>?> getPageLabels() => _cached(
        'GetPageLabels',
        (data) => data is List ? data.cast<String>() : null,
      );

  /// The `/PageLayout` of the document (`''` when missing).
  Future<String> getPageLayout() =>
      _cached('GetPageLayout', (data) => data is String ? data : '');

  /// The `/PageMode` of the document (`'UseNone'` by default).
  Future<String> getPageMode() =>
      _cached('GetPageMode', (data) => data is String ? data : 'UseNone');

  /// The viewer preferences, or `null`.
  Future<Map<String, dynamic>?> getViewerPreferences() => _cached(
        'GetViewerPreferences',
        (data) => data is Map ? Map<String, dynamic>.from(data) : null,
      );

  /// The `/OpenAction` of the document (`{dest, action}`), or `null`.
  Future<Map<String, dynamic>?> getOpenAction() async {
    _ensureActive();
    final data =
        await _transport.messageHandler.sendWithPromise('GetOpenAction', null);
    return data is Map ? Map<String, dynamic>.from(data) : null;
  }

  /// The file attachments (`filename -> {rawFilename, filename, content,
  /// description}`), or `null`.
  Future<Map<String, dynamic>?> getAttachments() => _cached(
        'GetAttachments',
        (data) => data is Map ? Map<String, dynamic>.from(data) : null,
      );

  /// The document-level JavaScript actions, or `null`.
  Future<Map<String, dynamic>?> getJSActions() => _cached(
        'GetDocJSActions',
        (data) => data is Map ? Map<String, dynamic>.from(data) : null,
      );

  /// The document outline (bookmarks) tree, or `null`.
  Future<List<dynamic>?> getOutline() => _cached(
        'GetOutline',
        (data) => data is List ? List<dynamic>.from(data) : null,
      );

  /// The optional content (layers) configuration for [intent].
  Future<OptionalContentConfig> getOptionalContentConfig({
    String intent = 'display',
  }) async {
    final renderingIntent = PDFPageProxy._renderingIntent(
      intent,
      AnnotationMode.enable,
      annotationStorage,
    ).renderingIntent;
    final data = await _cached<Object?>(
      'GetOptionalContentConfig',
      (data) => data,
    );
    return OptionalContentConfig(
      data is Map ? Map<String, dynamic>.from(data) : null,
      renderingIntent,
    );
  }

  /// The permission flags (`PermissionFlag` values), or `null` when the
  /// document has no permissions.
  Future<List<int>?> getPermissions() => _cached(
        'GetPermissions',
        (data) => data is List ? data.cast<int>() : null,
      );

  /// The document information dictionary and XMP metadata.
  Future<
      ({
        Map<String, dynamic> info,
        Metadata? metadata,
        String? contentDispositionFilename,
        int? contentLength,
        bool hasStructTree,
      })> getMetadata() => _cached('GetMetadata', (data) {
        final results = data! as List;
        final metadata = results[1];
        return (
          info: results[0] is Map
              ? Map<String, dynamic>.from(results[0] as Map)
              : <String, dynamic>{},
          metadata: metadata is Map
              ? Metadata(
                  parsedData: metadata['parsedData'] is Map
                      ? Map<String, dynamic>.from(metadata['parsedData'] as Map)
                      : null,
                  rawData: metadata['rawData'] as String?,
                )
              : null,
          contentDispositionFilename: null,
          contentLength: null,
          hasStructTree: results.length > 2 && results[2] == true,
        );
      });

  /// The `/MarkInfo` flags, or `null`.
  Future<Map<String, dynamic>?> getMarkInfo() async {
    _ensureActive();
    final data =
        await _transport.messageHandler.sendWithPromise('GetMarkInfo', null);
    return data is Map ? Map<String, dynamic>.from(data) : null;
  }

  /// The form fields grouped by name, or `null` when there are none.
  Future<Map<String, dynamic>?> getFieldObjects() => _cached(
        'GetFieldObjects',
        (data) => data is Map ? Map<String, dynamic>.from(data) : null,
      );

  /// Whether the document or its fields have JavaScript actions.
  Future<bool> hasJSActions() =>
      _cached('HasJSActions', (data) => data == true);

  /// The ids of the fields with a calculation order (`/CO`), or `null`.
  Future<List<String>?> getCalculationOrderIds() => _cached(
        'GetCalculationOrderIds',
        (data) => data is List ? data.cast<String>() : null,
      );

  /// The length of the document data (`{length}`), as pdf.js resolves it
  /// once the data is loaded.
  Future<({int length})> getDownloadInfo() async {
    final data =
        await _transport.messageHandler.sendWithPromise('GetData', null);
    return (length: (data as List).length);
  }

  /// Resolves with the raw data of the PDF document.
  Future<Uint8List> getData() {
    _ensureActive();
    return _transport.getData();
  }

  /// Resolves with the full data of the saved document: the values of the
  /// [annotationStorage] (form fields, editor annotations, XFA data) are
  /// written in an incremental update.
  Future<Uint8List> saveDocument() async {
    _ensureActive();
    if (annotationStorage.size <= 0) {
      warn(
        'saveDocument called while `annotationStorage` is empty, '
        'please use the getData-method instead.',
      );
    }
    final map = annotationStorage.serializable['map'];
    try {
      return await _transport.saveDocument(
        isPureXfa: isPureXfa,
        numPages: numPages,
        annotationStorage: map,
        // There's no full reader (content disposition filename) here.
        filename: null,
      );
    } finally {
      annotationStorage.resetModified();
    }
  }

  /// The annotations of the given `AnnotationType`s in the whole document,
  /// skipping the pages in [pageIndexesToSkip] (`null` when the document has
  /// no annotations).
  Future<List<Map<String, dynamic>>?> getAnnotationsByType(
    Set<int> types, [
    Set<int>? pageIndexesToSkip,
  ]) async {
    _ensureActive();
    final data = await _transport.messageHandler.sendWithPromise(
      'GetAnnotationsByType',
      <String, dynamic>{
        'types': types.toList(),
        'pageIndexesToSkip': pageIndexesToSkip?.toList(),
      },
    );
    return data is List
        ? [for (final item in data) Map<String, dynamic>.from(item as Map)]
        : null;
  }

  Object? _filterFactory;
  bool _filterFactoryCreated = false;

  /// The SVG filter factory of the document (a `DOMFilterFactory` in
  /// browsers, `null` elsewhere), used for transfer maps and high-contrast
  /// modes.
  Object? get filterFactory {
    if (!_filterFactoryCreated) {
      _filterFactoryCreated = true;
      _filterFactory =
          filter_factory.createDefaultFilterFactory(_transport.docId);
    }
    return _filterFactory;
  }

  Future<Uint8List?> extractPages(List<PageInfo> pageInfos) async {
    _ensureActive();
    final storage = annotationStorage.size > 0
        ? annotationStorage.serializable['map']
        : null;
    try {
      return await _transport.extractPages(
        [for (final pageInfo in pageInfos) pageInfo.toMessage()],
        annotationStorage: storage,
      );
    } finally {
      annotationStorage.resetModified();
    }
  }

  Future<void> cleanup({bool keepLoadedFonts = false}) async {
    _ensureActive();
    for (final page in _pageCache.values) {
      page._resetCaches();
    }
    await _transport.startCleanup(
      keepLoadedFonts: keepLoadedFonts || isPureXfa,
    );
  }

  Future<void> destroy() async {
    if (_destroyed) return;
    _destroyed = true;
    for (final page in _pageCache.values) {
      page._destroy();
    }
    _pageCache.clear();
    _pagePromises.clear();
    await _transport.destroy();
  }

  void _ensureActive() {
    if (_destroyed) throw StateError('PDF document has been destroyed.');
  }
}

final Expando<({PDFObjects commonObjs, PDFObjects objs, bool transparency})>
    _renderObjects =
    Expando<({PDFObjects commonObjs, PDFObjects objs, bool transparency})>(
        'renderObjects');

/// The document and page objects (fonts, images, ...) referenced by an
/// operator list obtained from [PDFPageProxy.getOperatorList].
///
/// Renderers use them to resolve the object ids found in the arguments.
({PDFObjects commonObjs, PDFObjects objs, bool transparency})? renderObjectsFor(
  OperatorList operatorList,
) =>
    _renderObjects[operatorList];

/// Public facade for one PDF page. Page numbers are one-based while
/// [pageIndex] follows the zero-based core convention.
class PDFPageProxy {
  final PDFDocumentProxy _owner;
  final WorkerPageInfo _info;
  final Set<RenderTask> _renderTasks = {};
  final Map<String, Future<OperatorList>> _operatorLists = {};
  bool _destroyed = false;

  final int pageIndex;

  PDFPageProxy._(this._owner, this.pageIndex, this._info)
      : _stats = _owner._transport.pdfBug ? StatTimer() : null;

  StatTimer? _stats;

  /// Whether the debugging hooks (`pdfBug`) are enabled for the document.
  bool get pdfBug => _owner._transport.pdfBug;

  /// The bounding boxes of the operations, as recorded by the first
  /// rendering started with [RenderParameters.recordOperations].
  BBoxReader? recordedBBoxes;

  /// The location of the images, as recorded by the first rendering started
  /// with [RenderParameters.recordImages]: 6 values per image, the
  /// coordinates (as fractions of the canvas size) of its top left, bottom
  /// left and top right corners.
  Float32List? imageCoordinates;

  /// Returns page stats, if enabled (`pdfBug`); returns `null` otherwise.
  StatTimer? get stats => _stats;

  int get pageNumber => pageIndex + 1;
  int get rotate => _info.rotate;
  double get userUnit => _info.userUnit;
  List<num> get view => _info.view;
  String? get refStr => _info.refStr;

  /// The page reference (`{num, gen}` or a core `Ref`).
  Object? get ref => _info.ref;

  /// The page-level JavaScript actions, or `null`.
  Future<Map<String, dynamic>?> getJSActions() async {
    _ensureActive();
    final data = await _owner._transport.messageHandler.sendWithPromise(
      'GetPageJSActions',
      <String, dynamic>{'pageIndex': pageIndex},
    );
    return data is Map ? Map<String, dynamic>.from(data) : null;
  }

  /// The structure (accessibility) tree of the page, or `null`.
  Future<Map<String, dynamic>?> getStructTree() async {
    _ensureActive();
    final data = await _owner._transport.messageHandler.sendWithPromise(
      'GetStructTree',
      <String, dynamic>{'pageIndex': pageIndex},
    );
    return data is Map ? Map<String, dynamic>.from(data) : null;
  }

  bool get destroyed => _destroyed;

  /// True if only XFA form.
  bool get isPureXfa => _owner.isPureXfa;

  /// Resolves with a fake DOM object (a tree structure where elements are
  /// maps with a name, attributes (class, style, ...), value and children,
  /// very similar to a HTML DOM tree), or `null` if no XFA exists.
  Future<Map<String, Object?>?> getXfa() async {
    final children = _owner.allXfaHtml?['children'];
    return children is List && pageIndex < children.length
        ? _asXfaHtml(children[pageIndex])
        : null;
  }

  /// Objects private to this page (images, ...).
  PDFObjects get objs => _owner._transport.pageObjs(pageIndex);

  /// Objects shared by all pages of the document (fonts, ...).
  PDFObjects get commonObjs => _owner._transport.commonObjs;

  PageViewport getViewport({
    required double scale,
    int? rotation,
    double offsetX = 0,
    double offsetY = 0,
    bool dontFlip = false,
  }) {
    _ensureActive();
    if (!scale.isFinite || scale <= 0) {
      throw ArgumentError.value(scale, 'scale', 'must be positive and finite');
    }
    return PageViewport(
      viewBox: view,
      userUnit: userUnit,
      scale: scale,
      rotation: rotation ?? rotate,
      offsetX: offsetX,
      offsetY: offsetY,
      dontFlip: dontFlip,
    );
  }

  /// The operator list of the page, as produced by the worker.
  ///
  /// [intent] is `'display'` (the default), `'print'` or `'any'`;
  /// [annotationMode] selects the annotations whose appearance is included.
  Future<OperatorList> getOperatorList({
    String intent = 'display',
    int annotationMode = AnnotationMode.enable,
    bool isEditing = false,
  }) =>
      _getOperatorList(
        intent,
        annotationMode,
        isOpList: true,
        isEditing: isEditing,
      );

  Future<OperatorList> _getOperatorList(
    String intent,
    int annotationMode, {
    required bool isOpList,
    AnnotationStorage? annotationStorage,
    bool isEditing = false,
  }) async {
    _ensureActive();
    final (:renderingIntent, :cacheKey, :storageMap, :modifiedIds) =
        _renderingIntent(
      intent,
      annotationMode,
      annotationStorage ?? _owner.annotationStorage,
      isEditing: isEditing,
      isOpList: isOpList,
    );
    final future = _operatorLists.putIfAbsent(cacheKey, () async {
      _stats?.time('Page Request');
      final opList = await _owner._transport.getOperatorList(
        pageIndex,
        intent: renderingIntent,
        cacheKey: cacheKey,
        annotationStorage: storageMap,
        modifiedIds: modifiedIds,
      );
      _renderObjects[opList] = (
        commonObjs: commonObjs,
        objs: objs,
        transparency: _owner._transport.transparencyFor(pageIndex, cacheKey),
      );
      _stats?.timeEnd('Page Request');
      return opList;
    });
    try {
      final opList = await future;
      _ensureActive();
      return opList;
    } catch (_) {
      _operatorLists.remove(cacheKey);
      rethrow;
    }
  }

  /// Port of `WorkerTransport.getRenderingIntent` of pdf.js.
  static ({
    int renderingIntent,
    String cacheKey,
    Object? storageMap,
    Object? modifiedIds,
  }) _renderingIntent(
    String intent,
    int annotationMode,
    AnnotationStorage annotationStorage, {
    bool isEditing = false,
    bool isOpList = false,
  }) {
    var renderingIntent = RenderingIntentFlag.display; // Default value.
    Map<String, dynamic>? serializable;

    switch (intent) {
      case 'any':
        renderingIntent = RenderingIntentFlag.any;
      case 'display':
        break;
      case 'print':
        renderingIntent = RenderingIntentFlag.print;
      default:
        print('Warning: getRenderingIntent - invalid intent: $intent');
    }

    switch (annotationMode) {
      case AnnotationMode.disable:
        renderingIntent += RenderingIntentFlag.annotationsDisable;
      case AnnotationMode.enable:
        break;
      case AnnotationMode.enableForms:
        renderingIntent += RenderingIntentFlag.annotationsForms;
      case AnnotationMode.enableStorage:
        renderingIntent += RenderingIntentFlag.annotationsStorage;
        serializable = annotationStorage.serializable;
      default:
        print('Warning: getRenderingIntent - invalid annotationMode: '
            '$annotationMode');
    }

    if (isEditing) {
      renderingIntent += RenderingIntentFlag.isEditing;
    }
    if (isOpList) {
      renderingIntent += RenderingIntentFlag.opList;
    }

    final modified = annotationStorage.modifiedIds;
    final cacheKey = [
      renderingIntent,
      serializable?['hash'] ?? '',
      modified['hash'] ?? '',
    ].join('_');

    return (
      renderingIntent: renderingIntent,
      cacheKey: cacheKey,
      storageMap: serializable?['map'],
      modifiedIds: modified['ids'],
    );
  }

  /// The annotations data of the page.
  ///
  /// [intent] is one of `'display'` (the default), `'print'` or `'any'`; see
  /// `Page.getAnnotationsData` in the core for the shape of the data.
  Future<List<Map<String, dynamic>>> getAnnotations({
    String intent = 'display',
  }) {
    _ensureActive();
    final renderingIntent = switch (intent) {
      'any' => RenderingIntentFlag.any,
      'print' => RenderingIntentFlag.print,
      _ => RenderingIntentFlag.display,
    };
    return _owner._transport.getAnnotations(pageIndex, renderingIntent);
  }

  Future<Map<String, dynamic>> getTextContent({
    bool normalizeWhitespace = false,
    bool includeMarkedContent = false,
  }) {
    _ensureActive();
    if (_owner.isPureXfa) {
      // TODO: We need to revisit this once the XFA foreground patch lands and
      // only do this for non-foreground XFA.
      return getXfa().then(XfaText.textContent);
    }
    return _owner._transport.getTextContent(
      pageIndex,
      normalizeWhitespace: normalizeWhitespace,
      includeMarkedContent: includeMarkedContent,
    );
  }

  RenderTask render(
    RenderParameters parameters, {
    PDFPageRendererFactory? rendererFactory,
  }) {
    _ensureActive();
    final factory = rendererFactory ?? _defaultRendererFactory;
    if (factory == null) {
      throw StateError(
        'No PDF page renderer is registered. Import the canvas backend or '
        'pass rendererFactory.',
      );
    }
    _stats?.time('Overall');

    final recordForDebugger =
        pdfBug && (PDFBugGlobals.stepperManager?.enabled ?? false);
    final shouldRecordOperations = recordedBBoxes == null &&
        (parameters.recordOperations || recordForDebugger);
    final shouldRecordImages =
        imageCoordinates == null && parameters.recordImages;

    final task = RenderTask();
    _renderTasks.add(task);
    Future<void>(() async {
      PDFPageRenderer? renderer;
      Object? error;
      StackTrace? stackTrace;
      try {
        if (task.cancelled) return;
        renderer = factory(parameters);
        if (renderer is PDFRecordingPageRenderer) {
          renderer.renderingSetup = PDFRenderingSetup(
            pageIndex: pageIndex,
            pdfBug: pdfBug,
            recordOperations: shouldRecordOperations,
            recordDebugMetadata: recordForDebugger,
            recordImages: shouldRecordImages,
          );
        }
        task._attach(renderer);
        if (task.cancelled) return;
        final opList = await _getOperatorList(
          parameters.intent,
          parameters.annotationMode,
          isOpList: false,
          annotationStorage: parameters.annotationStorage,
          isEditing: parameters.isEditing,
        );
        if (task.cancelled) return;
        _stats?.time('Rendering');
        await renderer.render(opList, parameters);
      } catch (caught, stack) {
        error = caught;
        stackTrace = stack;
      } finally {
        _renderTasks.remove(task);
        _completeRendering(
          task,
          renderer,
          parameters,
          failed: error != null || task.cancelled,
          recordOperations: shouldRecordOperations,
          recordImages: shouldRecordImages,
        );
        if (error != null) {
          task._fail(error, stackTrace);
        } else {
          task._complete();
        }
      }
    });
    return task;
  }

  /// The `complete` callback of `PDFPageProxy.render` in pdf.js: keeps what
  /// the rendering recorded, and reports the stats.
  void _completeRendering(
    RenderTask task,
    PDFPageRenderer? renderer,
    RenderParameters parameters, {
    required bool failed,
    required bool recordOperations,
    required bool recordImages,
  }) {
    if (renderer is PDFRecordingPageRenderer) {
      if (recordOperations) {
        final bboxes = renderer.takeRecordedBBoxes();
        if (bboxes != null) {
          renderer.stepper?.setOperatorBBoxes(
            bboxes,
            renderer.takeDebugMetadata() ?? <int, DependencyDebugMetadata>{},
          );

          // NOTE: pdf.js also keeps the bounding boxes of a cancelled
          // rendering, which are incomplete; they are only kept here when
          // the rendering completed.
          if (parameters.recordOperations && !failed) {
            recordedBBoxes = task._recordedBBoxes = bboxes;
          }
        }
      }

      if (recordImages && !failed) {
        imageCoordinates =
            task._imageCoordinates = renderer.takeImageCoordinates();
      }
    }

    final stats = _stats;
    if (stats != null) {
      stats.timeEnd('Rendering');
      stats.timeEnd('Overall');

      final statsTool = PDFBugGlobals.stats;
      if (statsTool != null && statsTool.enabled) {
        statsTool.add(pageNumber, stats);
      }
    }
  }

  /// Releases the cached operator lists and page objects.
  ///
  /// [resetStats] resets the page stats, if enabled.
  void cleanup([bool resetStats = false]) {
    _ensureActive();
    _resetCaches();
    if (resetStats && _stats != null) {
      _stats = StatTimer();
    }
  }

  void _resetCaches() {
    _operatorLists.clear();
    objs.clear();
  }

  void _destroy() {
    if (_destroyed) return;
    _destroyed = true;
    for (final task in _renderTasks.toList()) {
      task.cancel();
    }
    _renderTasks.clear();
    _operatorLists.clear();
  }

  void _ensureActive() {
    _owner._ensureActive();
    if (_destroyed) throw StateError('PDF page has been destroyed.');
  }
}

/// The XFA HTML trees are JSON-like maps; after a structured clone (real
/// worker) their keys may not be typed as `String`.
Map<String, Object?>? _asXfaHtml(Object? value) => switch (value) {
      final Map<String, Object?> map => map,
      final Map<Object?, Object?> map => map.cast<String, Object?>(),
      _ => null,
    };
