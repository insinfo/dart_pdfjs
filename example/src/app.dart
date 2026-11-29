// Copyright 2012 Mozilla Foundation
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

/// Port of `web/app.js`: the `PDFViewerApplication`, which creates and wires
/// all the viewer components and handles the document lifecycle.
///
/// The `PDFDocumentProxy` calls go through [ViewerDocumentApi], which types
/// them for the viewer components (and can be replaced, e.g. in tests).
///
/// The editor-dependent managers (`AltTextManager`, `NewAltTextManager`,
/// `ImageAltTextSettings`, `CommentManager`, `SignatureManager`) are created
/// here, as upstream; the `AnnotationEditorUIManager` is created by the
/// [PDFViewer] when a document is loaded.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:dart_pdfjs/pdfjs_web.dart' show EditorAltTextManager;
import 'package:dart_pdfjs/src/display/touch_manager.dart';
import 'package:dart_pdfjs/src/shared/util.dart'
    show
        AnnotationEditorType,
        BaseException,
        InvalidPDFException,
        ResponseException;
import 'package:web/web.dart' as web;

import 'alt_text_manager.dart';
import 'annotation_editor_params.dart';
import 'base_pdf_page_view.dart' show PageColors;
import 'app_options.dart';
import 'base_tree_viewer.dart' show ViewerDownloadManager;
import 'caret_browsing.dart';
import 'comment_manager.dart';
import 'debugger.dart' show PDFBug;
import 'download_manager.dart';
import 'editor_undo_bar.dart';
import 'event_utils.dart';
import 'external_services.dart';
import 'generic_scripting.dart';
import 'generic_signature_storage.dart';
import 'genericcom.dart';
import 'l10n.dart';
import 'ml_manager.dart';
import 'new_alt_text_manager.dart';
import 'overlay_manager.dart';
import 'password_prompt.dart';
import 'pdf_attachment_viewer.dart';
import 'pdf_cursor_tools.dart';
import 'pdf_document_properties.dart';
import 'pdf_find_bar.dart';
import 'pdf_find_controller.dart';
import 'pdf_history.dart';
import 'pdf_layer_viewer.dart';
import 'pdf_link_service.dart';
import 'pdf_outline_viewer.dart';
import 'pdf_page_view.dart';
import 'pdf_presentation_mode.dart';
import 'pdf_print_service.dart';
import 'pdf_rendering_queue.dart';
import 'pdf_scripting_manager.dart';
import 'pdf_thumbnail_view.dart';
import 'pdf_thumbnail_viewer.dart';
import 'pdf_viewer.dart';
import 'preferences.dart';
import 'print_utils.dart';
import 'renderable_view.dart';
import 'secondary_toolbar.dart';
import 'signature_manager.dart';
import 'toolbar.dart';
import 'ui_utils.dart';
import 'view_history.dart';
import 'viewer_document.dart';
import 'viewer_storage.dart';
import 'views_manager.dart';
import 'package:dart_pdfjs/src/display/mouse_event_coordinates.dart';

const Duration _forceRenderingPagesLoadedTimeout =
    Duration(milliseconds: 10000);

/// The `viewOnLoad` option values.
abstract final class ViewOnLoad {
  static const int unknown = -1;
  static const int previous = 0; // Default value.
  static const int initial = 1;
}

/// The version reported in error messages (`PDF.js v${version}`).
const String pdfjsDartVersion = 'dart';

// ---------------------------------------------------------------------------
// Configuration (built by `getViewerConfiguration` in `viewer.dart`).
// ---------------------------------------------------------------------------

/// A group of DOM elements, keyed by their upstream configuration names.
///
/// Used for the dialogs of the editor-dependent managers, whose elements are
/// looked up exactly as `getViewerConfiguration()` does upstream (see e.g.
/// `AltTextDialogElements.fromMap`).
typedef ViewerElementGroup = Map<String, web.Element?>;

/// `viewsManager` part of the viewer configuration.
final class ViewsManagerConfiguration {
  const ViewsManagerConfiguration({
    required this.elements,
    this.manageMenu,
    this.addFilePicker,
    this.statusBar = const {},
    this.undoBar = const {},
    this.waitingBar = const {},
  });

  final ViewsManagerElements elements;
  final ThumbnailManageMenuOptions? manageMenu;
  final web.HTMLInputElement? addFilePicker;

  /// `viewsManagerStatusBar`, `viewsManagerUndoBar` and
  /// `viewsManagerWaitingBar`: not used by the Dart thumbnail viewer yet.
  final ViewerElementGroup statusBar;
  final ViewerElementGroup undoBar;
  final ViewerElementGroup waitingBar;

  web.HTMLElement get thumbnailsView => elements.thumbnailsView;
  web.HTMLElement get outlinesView => elements.outlinesView;
  web.HTMLElement get attachmentsView => elements.attachmentsView;
  web.HTMLElement get layersView => elements.layersView;
}

/// `passwordOverlay` part of the viewer configuration.
final class PasswordOverlayConfiguration {
  const PasswordOverlayConfiguration({
    required this.dialog,
    required this.label,
    required this.input,
    required this.submitButton,
    required this.cancelButton,
  });

  final web.HTMLDialogElement dialog;
  final web.HTMLElement label;
  final web.HTMLInputElement input;
  final web.HTMLButtonElement submitButton;
  final web.HTMLButtonElement cancelButton;
}

/// `documentProperties` part of the viewer configuration.
final class DocumentPropertiesConfiguration {
  const DocumentPropertiesConfiguration({
    required this.dialog,
    required this.closeButton,
    required this.fields,
  });

  final web.HTMLDialogElement dialog;
  final web.HTMLButtonElement closeButton;
  final Map<String, web.HTMLElement> fields;
}

/// `editorUndoBar` part of the viewer configuration.
final class EditorUndoBarConfiguration {
  const EditorUndoBarConfiguration({
    required this.container,
    required this.message,
    required this.undoButton,
    required this.closeButton,
  });

  final web.HTMLElement container;
  final web.HTMLElement message;
  final web.HTMLButtonElement undoButton;
  final web.HTMLButtonElement closeButton;
}

/// The typed counterpart of the object returned by upstream's
/// `getViewerConfiguration()`. Missing parts are `null`, and the
/// corresponding components aren't created.
final class ViewerConfiguration {
  const ViewerConfiguration({
    required this.appContainer,
    required this.principalContainer,
    required this.mainContainer,
    required this.viewerContainer,
    this.viewerAlert,
    this.toolbar,
    this.secondaryToolbar,
    this.imageAltTextSettingsSeparator,
    this.viewsManager,
    this.findBar,
    this.passwordOverlay,
    this.documentProperties,
    this.annotationEditorParams,
    this.printContainer,
    this.editorUndoBar,
    this.altTextDialog,
    this.newAltTextDialog,
    this.altTextSettingsDialog,
    this.addSignatureDialog,
    this.editSignatureDialog,
    this.editCommentDialog,
    this.editorCommentsSidebar,
  });

  final web.HTMLElement appContainer;
  final web.HTMLElement principalContainer;

  /// The scrollable `#viewerContainer`.
  final web.HTMLDivElement mainContainer;

  /// The `#viewer.pdfViewer` element.
  final web.HTMLDivElement viewerContainer;
  final web.HTMLElement? viewerAlert;
  final ToolbarOptions? toolbar;
  final SecondaryToolbarOptions? secondaryToolbar;
  final web.HTMLElement? imageAltTextSettingsSeparator;
  final ViewsManagerConfiguration? viewsManager;
  final PDFFindBarOptions? findBar;
  final PasswordOverlayConfiguration? passwordOverlay;
  final DocumentPropertiesConfiguration? documentProperties;
  final AnnotationEditorParamsOptions? annotationEditorParams;
  final web.HTMLElement? printContainer;
  final EditorUndoBarConfiguration? editorUndoBar;

  // The elements of the editor-dependent dialogs.
  final ViewerElementGroup? altTextDialog;
  final ViewerElementGroup? newAltTextDialog;
  final ViewerElementGroup? altTextSettingsDialog;
  final ViewerElementGroup? addSignatureDialog;
  final ViewerElementGroup? editSignatureDialog;
  final ViewerElementGroup? editCommentDialog;

  /// The comments sidebar part of upstream's `annotationEditorParams`.
  final ViewerElementGroup? editorCommentsSidebar;
}

// ---------------------------------------------------------------------------
// Document API.
// ---------------------------------------------------------------------------

/// The XMP metadata of a document, see `src/display/metadata.js`.
abstract interface class ViewerMetadata
    implements DocumentPropertiesMetadata, ScriptingMetadata {}

final class _PdfJsMetadata implements ViewerMetadata {
  const _PdfJsMetadata(this.metadata);

  final Metadata metadata;

  @override
  Object? get(String name) => metadata.get(name) as Object?;

  @override
  String getRaw() => metadata.getRaw() ?? '';
}

/// The open action of a document (`PDFDocumentProxy.getOpenAction`).
final class ViewerOpenAction {
  const ViewerOpenAction({this.dest, this.action});

  /// An explicit destination.
  final List<dynamic>? dest;

  /// A named action, e.g. `'Print'`.
  final String? action;
}

/// The result of `PDFDocumentProxy.getMetadata()`.
final class ViewerDocumentMetadata {
  const ViewerDocumentMetadata({
    required this.info,
    this.metadata,
    this.contentDispositionFilename,
    this.contentLength,
    this.hasStructTree = false,
  });

  final Map<String, Object?> info;
  final ViewerMetadata? metadata;
  final String? contentDispositionFilename;
  final int? contentLength;
  final bool hasStructTree;
}

/// The `PDFDocumentProxy` calls made by the application, typed for the
/// viewer components.
///
/// Every method forwards to the display API; subclasses can replace some of
/// them (e.g. in tests or for embedders).
class ViewerDocumentApi {
  const ViewerDocumentApi();

  /// `getDestination(id)`.
  Future<List<dynamic>?> getDestination(
    PDFDocumentProxy document,
    String id,
  ) =>
      document.getDestination(id);

  /// `getPageIndex(ref)`.
  Future<int> getPageIndex(PDFDocumentProxy document, Object ref) =>
      document.getPageIndex(ref);

  /// `getOutline()`.
  Future<List<dynamic>?> getOutline(PDFDocumentProxy document) =>
      document.getOutline();

  /// `getAttachments()`.
  Future<Map<String, dynamic>?> getAttachments(PDFDocumentProxy document) =>
      document.getAttachments();

  /// `getPageLabels()`.
  Future<List<String>?> getPageLabels(PDFDocumentProxy document) =>
      document.getPageLabels();

  /// `getPageLayout()`; `null` when the document doesn't specify one.
  Future<String?> getPageLayout(PDFDocumentProxy document) async {
    final layout = await document.getPageLayout();
    return layout.isEmpty ? null : layout;
  }

  /// `getPageMode()`.
  Future<String?> getPageMode(PDFDocumentProxy document) =>
      document.getPageMode();

  /// `getOpenAction()`.
  Future<ViewerOpenAction?> getOpenAction(PDFDocumentProxy document) async {
    final openAction = await document.getOpenAction();
    if (openAction == null) return null;
    final dest = openAction['dest'];
    final action = openAction['action'];
    return ViewerOpenAction(
      dest: dest is List ? List<dynamic>.from(dest) : null,
      action: action is String ? action : null,
    );
  }

  /// `getMetadata()`.
  Future<ViewerDocumentMetadata> getMetadata(PDFDocumentProxy document) async {
    final result = await document.getMetadata();
    final metadata = result.metadata;
    return ViewerDocumentMetadata(
      info: Map<String, Object?>.of(result.info),
      metadata: metadata == null ? null : _PdfJsMetadata(metadata),
      contentDispositionFilename: result.contentDispositionFilename,
      contentLength: result.contentLength,
      hasStructTree: result.hasStructTree,
    );
  }

  /// `getPermissions()`.
  Future<List<int>?> getPermissions(PDFDocumentProxy document) =>
      document.getPermissions();

  /// `getOptionalContentConfig({intent})`.
  Future<OptionalContentConfig> getOptionalContentConfig(
    PDFDocumentProxy document,
    String intent,
  ) =>
      document.getOptionalContentConfig(intent: intent);

  /// `getJSActions()`.
  Future<Map<String, List<String>>?> getJSActions(
    PDFDocumentProxy document,
  ) async =>
      scriptingJSActions(await document.getJSActions());

  /// `getFieldObjects()`.
  Future<FieldObjects?> getFieldObjects(PDFDocumentProxy document) async =>
      fieldObjectsFromApi(await document.getFieldObjects());

  /// `hasJSActions()`.
  Future<bool> hasJSActions(PDFDocumentProxy document) =>
      document.hasJSActions();

  /// `getDownloadInfo()`.
  Future<({int length})> getDownloadInfo(PDFDocumentProxy document) =>
      document.getDownloadInfo();

  /// `getData()`.
  Future<Uint8List> getData(PDFDocumentProxy document) => document.getData();

  /// `saveDocument()`: the document data including the annotation storage
  /// changes.
  Future<Uint8List> saveDocument(PDFDocumentProxy document) =>
      document.saveDocument();
}

// ---------------------------------------------------------------------------
// Adapters between the display API and the viewer components.
// ---------------------------------------------------------------------------

/// The `${num}R${gen}` key of a page reference (`{num, gen}` or a `Ref`).
String? _refKey(Object ref) {
  if (ref is Map) {
    final num = ref['num'];
    final gen = ref['gen'];
    if (num is int && gen is int) return gen == 0 ? '${num}R' : '${num}R$gen';
    return null;
  }
  if (ref is String) return ref;
  // `Ref` objects (core primitives) print as `${num}R${gen}`.
  return ref.toString();
}

/// The document, as far as links, outline and history are concerned.
final class _LinkDocument implements OutlineDocument {
  _LinkDocument(this.document, this.api, {required this.disableAutoFetch});

  final PDFDocumentProxy document;
  final ViewerDocumentApi api;

  /// `PDFDocumentProxy.cachedPageNumber` isn't available: the page numbers of
  /// the references resolved by [getPageIndex] are remembered instead.
  final Map<String, int> _pageRefCache = <String, int>{};

  @override
  final bool disableAutoFetch;

  @override
  int get pagesCount => document.numPages;

  @override
  Future<List<dynamic>?> getDestination(String name) =>
      api.getDestination(document, name);

  @override
  int? cachedPageNumber(Object reference) {
    final key = _refKey(reference);
    return key == null ? null : _pageRefCache[key];
  }

  @override
  Future<int> getPageIndex(Object reference) async {
    final index = await api.getPageIndex(document, reference);
    final key = _refKey(reference);
    if (key != null) _pageRefCache[key] = index + 1;
    return index;
  }
}

final class _LayerDocument implements LayerViewerDocument {
  const _LayerDocument(this.document);

  final PDFViewerDocument document;

  @override
  Future<OptionalContentConfig> getOptionalContentConfig({
    String intent = 'display',
  }) =>
      document.getOptionalContentConfig(intent: intent);
}

final class _PropertiesPage implements DocumentPropertiesPage {
  const _PropertiesPage(this.page);

  final PDFPageProxy page;

  @override
  List<num> get view => page.view;

  @override
  num get userUnit => page.userUnit;

  @override
  int get rotate => page.rotate;
}

final class _PropertiesDocument implements DocumentPropertiesDocument {
  _PropertiesDocument(this.document, this._metadata, this._contentLength);

  final PDFDocumentProxy document;
  final Future<DocumentMetadataResult> Function() _metadata;
  final Future<int> Function() _contentLength;

  @override
  int get numPages => document.numPages;

  @override
  Future<DocumentMetadataResult> getMetadata() => _metadata();

  @override
  Future<DocumentPropertiesPage> getPage(int pageNumber) async =>
      _PropertiesPage(await document.getPage(pageNumber));

  @override
  Future<int> getDownloadLength() => _contentLength();
}

/// Adapts the [PDFScriptingManager], which consumes a [ScriptingDocument], to
/// the [PDFViewerScripting] contract of the viewer.
final class _ViewerScripting implements PDFViewerScripting {
  _ViewerScripting(this._manager, this._lookup);

  final PDFScriptingManager _manager;
  final ScriptingDocument? Function(PDFViewerDocument document) _lookup;

  @override
  Future<void> setDocument(PDFViewerDocument? pdfDocument) =>
      _manager.setDocument(pdfDocument == null ? null : _lookup(pdfDocument));
}

/// A rendered page view, as the source of a thumbnail image.
final class _ThumbnailSource implements ThumbnailSourcePageView {
  _ThumbnailSource(this.pageView, PDFPageProxy page)
      : pdfPage = PdfJsThumbnailPage(page);

  final PDFPageView pageView;

  @override
  final ThumbnailPdfPage pdfPage;

  @override
  web.HTMLCanvasElement? get thumbnailCanvas => pageView.thumbnailCanvas;

  @override
  double get scale => pageView.scale;
}

/// Adapts the [DownloadManager] to the tree viewers.
final class _TreeDownloadManager implements ViewerDownloadManager {
  const _TreeDownloadManager(this.manager);

  final DownloadManager manager;

  @override
  void openOrDownloadData(Object? content, String filename) {
    if (content is Uint8List) {
      manager.openOrDownloadData(content, filename);
    } else if (content is List<int>) {
      manager.openOrDownloadData(Uint8List.fromList(content), filename);
    }
  }
}

Object? _value(Object? data, String key) => data is Map ? data[key] : null;

int? _intValue(Object? data, String key) {
  final value = _value(data, key);
  return value is num ? value.toInt() : null;
}

bool _boolValue(Object? data, String key) => _value(data, key) == true;

int _toInt(Object? value, [int fallback = 0]) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

void _consoleError(String message) => web.console.error(message.toJS);

void _consoleWarn(String message) => web.console.warn(message.toJS);

const Set<String> _hostedViewerOrigins = {
  'null',
  'http://mozilla.github.io',
  'https://mozilla.github.io',
};

String _originOf(Uri uri) {
  try {
    return uri.origin;
  } catch (_) {
    return 'null';
  }
}

// ---------------------------------------------------------------------------
// The application.
// ---------------------------------------------------------------------------

/// The viewer application, see `PDFViewerApplication` in `web/app.js`.
class PDFViewerApplication {
  PDFViewerApplication({
    BaseExternalServices? externalServices,
    BasePreferences? preferences,
    this.documentApi = const ViewerDocumentApi(),
    this.viewHistoryStorage,
    this.printServiceFactory = const PDFPrintServiceFactory(),
  })  : _externalServices = externalServices,
        preferences = preferences ?? Preferences(),
        initialBookmark = _locationHash(),
        _title = web.document.title {
    initCom(this);
  }

  static String? _locationHash() {
    final hash = web.document.location?.hash ?? '';
    return hash.isEmpty ? null : hash.substring(1);
  }

  /// The display-API methods that the application can't call directly.
  final ViewerDocumentApi documentApi;

  /// Storage of the [ViewHistory] (default: `localStorage`).
  final ViewerStorage? viewHistoryStorage;
  final PDFPrintServiceFactory printServiceFactory;

  String? initialBookmark;
  int? initialRotation;
  final Completer<void> _initializedCapability = Completer<void>();
  ViewerConfiguration? _appConfig;

  PDFDocumentProxy? pdfDocument;
  PDFDocumentLoadingTask? pdfLoadingTask;
  PDFPrintService? printService;
  late final PDFViewer pdfViewer;
  PDFThumbnailViewer? pdfThumbnailViewer;
  late final PDFRenderingQueue pdfRenderingQueue;
  PDFPresentationMode? pdfPresentationMode;
  PDFDocumentProperties? pdfDocumentProperties;
  late final PDFLinkService pdfLinkService;
  PDFHistory? pdfHistory;
  ViewsManager? viewsManager;
  PDFOutlineViewer? pdfOutlineViewer;
  PDFAttachmentViewer? pdfAttachmentViewer;
  PDFLayerViewer? pdfLayerViewer;
  PDFCursorTools? pdfCursorTools;
  late final PDFScriptingManager pdfScriptingManager;
  ViewHistory? store;
  late final DownloadManager downloadManager;
  late final OverlayManager overlayManager;
  final BasePreferences preferences;
  Toolbar? toolbar;
  SecondaryToolbar? secondaryToolbar;
  late final EventBus eventBus;
  late final L10n l10n;
  AnnotationEditorParams? annotationEditorParams;
  late final PDFFindController findController;
  PDFFindBar? findBar;
  PasswordPrompt? passwordPrompt;
  EditorUndoBar? editorUndoBar;
  bool isInitialViewSet = false;
  final bool isViewerEmbedded = !identical(web.window.parent, web.window);
  String url = '';
  String baseUrl = '';
  ViewerMLManager? mlManager;
  ImageAltTextSettings? imageAltTextSettings;
  String _downloadUrl = '';
  web.AbortController? _eventBusAbortController;
  web.AbortController? _windowAbortController;
  web.AbortController? _globalAbortController = web.AbortController();
  Map<String, Object?>? documentInfo;
  ViewerMetadata? metadata;
  String? _contentDispositionFilename;
  int? _contentLength;
  bool _saveInProgress = false;
  double _wheelUnusedTicks = 0;
  double _wheelUnusedFactor = 1;
  TouchManager? _touchManager;
  double _touchUnusedTicks = 0;
  double _touchUnusedFactor = 1;
  bool _hasAnnotationEditors = false;
  String _title;
  Future<AnnotationStorage?>? _printAnnotationStoragePromise;
  bool _isCtrlKeyDown = false;
  CaretBrowsingMode? _caretBrowsing;
  bool _isScrolling = false;
  Future<bool>? _printPermissionPromise;
  bool _annotationStorageModified = false;
  bool _documentLoadEventUnblocked = false;
  web.HTMLInputElement? _openFileInput;
  int _lastScrollTop = 0;
  int _lastScrollLeft = 0;
  bool _documentLoaded = false;
  AppOptionEventListener? _appOptionsListener;

  /// The adapters of the current document, one instance per document since
  /// several components compare documents by identity.
  PdfJsViewerDocument? _viewerDocument;
  PDFDocumentScriptingAdapter? _scriptingDocument;

  ViewerConfiguration get appConfig {
    final config = _appConfig;
    if (config == null) {
      throw StateError('PDFViewerApplication is not initialized.');
    }
    return config;
  }

  BaseExternalServices? _externalServices;

  /// The external services; the generic ones by default.
  BaseExternalServices get externalServices =>
      _externalServices ??= ExternalServices(
        scriptingFactory: () => GenericScripting(),
      );

  bool get initialized => _initializedCapability.isCompleted;

  Future<void> get initializedPromise => _initializedCapability.future;

  /// The viewer document adapter of the current document.
  PDFViewerDocument? get viewerDocument => _viewerDocument;

  /// Called once when the document is loaded.
  Future<void> initialize(ViewerConfiguration appConfig) async {
    _appConfig = appConfig;

    // Ensure that `Preferences`, and indirectly `AppOptions`, have initialized
    // before creating e.g. the various viewer components.
    try {
      await preferences.initializedPromise;
    } catch (ex) {
      _consoleError('initialize: $ex');
    }
    if (AppOptions.get('pdfBugEnabled') == true) {
      await _parseHashParams();
    }

    final mode = switch (AppOptions.get('viewerCssTheme')) {
      1 => 'light',
      2 => 'dark',
      _ => null,
    };
    if (mode != null) {
      docStyle.setProperty('color-scheme', mode);
    }

    // MLManager: the generic viewer has none, except the fake one used for
    // testing (`enableFakeMLManager`).
    if (AppOptions.get('enableFakeMLManager') == true) {
      mlManager = MLManager.getFakeMLManager(
        enableGuessAltText: AppOptions.get('enableGuessAltText') == true,
        enableAltTextModelDownload:
            AppOptions.get('enableAltTextModelDownload') == true,
      );
    }

    // Ensure that the `L10n`-instance has been initialized before creating
    // e.g. the various viewer components.
    l10n = await externalServices.createL10n();
    (web.document.documentElement! as web.HTMLElement).dir =
        l10n.getDirection();
    // Connect Fluent, when necessary, and translate what we already have.
    unawaited(l10n.translate(appConfig.appContainer));

    if (isViewerEmbedded &&
        AppOptions.get('externalLinkTarget') == LinkTarget.none.index) {
      // Prevent external links from "replacing" the viewer,
      // when it's embedded in e.g. an <iframe> or an <object>.
      AppOptions.set('externalLinkTarget', LinkTarget.top.index);
    }
    await _initializeViewerComponents();

    // Bind the various event handlers *after* the viewer has been
    // initialized, to prevent errors if an event arrives too soon.
    bindEvents();
    bindWindowEvents();

    _initializedCapability.complete();
  }

  /// The debugger, once loaded (`_PDFBug` in pdf.js).
  bool _pdfBugLoaded = false;

  /// `loadPDFBug` of pdf.js: the debugger is compiled with the viewer, hence
  /// "loading" it only registers its tools (see [PDFBug.install]) and sets
  /// the URL of its style sheet, next to [AppOptions] `debuggerSrc`.
  void _loadPDFBug() {
    if (_pdfBugLoaded) {
      return;
    }
    final debuggerSrc = AppOptions.get('debuggerSrc');
    if (debuggerSrc is String && debuggerSrc.isNotEmpty) {
      PDFBug.cssUrl = debuggerSrc.replaceFirst(RegExp(r'\.mjs$'), '.css');
    }
    PDFBug.install();
    _pdfBugLoaded = true;
  }

  /// Potentially parse special debugging flags in the hash section of the URL.
  Future<void> _parseHashParams() async {
    final hash = _locationHash();
    if (hash == null) {
      return;
    }
    final mainContainer = appConfig.mainContainer;
    final viewerContainer = appConfig.viewerContainer;
    final params = parseQueryString(hash);

    // Parameters that need to be handled manually.
    if (params['disableworker'] == 'true') {
      // Parse the documents on the main thread ("fake" worker).
      AppOptions.set('workerSrc', '');
      AppOptions.set('workerPort', null);
    }
    final textLayer = params['textlayer'];
    if (textLayer != null) {
      switch (textLayer) {
        case 'off':
          AppOptions.set('textLayerMode', TextLayerMode.disable);
        case 'visible':
        case 'shadow':
        case 'hover':
          viewerContainer.classList.add('textLayer-$textLayer');
          try {
            _loadPDFBug();
            PDFBug.loadCSS();
          } catch (ex) {
            _consoleError('_parseHashParams: $ex');
          }
      }
    }
    final pdfBug = params['pdfbug'];
    if (pdfBug != null) {
      final enabled = pdfBug.split(',');
      try {
        _loadPDFBug();
        PDFBug.init(mainContainer, enabled);
      } catch (ex) {
        _consoleError('_parseHashParams: $ex');
      }

      final debugOpts = <String, Object?>{
        'pdfBug': true,
        'fontExtraProperties': true,
      };
      if (PDFBugGlobals.stepperManager?.enabled ?? false) {
        debugOpts['minDurationToUpdateCanvas'] = 0;
      }
      AppOptions.setAll(debugOpts);
    }
    final locale = params['locale'];
    if (locale != null) {
      AppOptions.set('localeProperties', <String, String>{'lang': locale});
    }

    // Parameters that can be handled automatically.
    final opts = <String, Object? Function(String)>{
      'disableAutoFetch': (x) => x == 'true',
      'disableFontFace': (x) => x == 'true',
      'disableHistory': (x) => x == 'true',
      'disableRange': (x) => x == 'true',
      'disableStream': (x) => x == 'true',
      'verbosity': (x) => int.tryParse(x) ?? 0,
    };
    for (final MapEntry(key: name, value: check) in opts.entries) {
      final value = params[name.toLowerCase()];
      if (value != null) {
        AppOptions.set(name, check(value));
      }
    }
  }

  Future<void> _initializeViewerComponents() async {
    final appConfig = this.appConfig;
    final abortSignal = _globalAbortController!.signal;

    final mlManager = this.mlManager;
    final eventBus = this.eventBus = EventBus();
    mlManager?.setEventBus(eventBus, abortSignal);
    AppOptions.eventDispatcher = _appOptionsListener =
        (String name, Map<String, Object?> detail) =>
            eventBus.dispatch(name, detail);

    final overlayManager = this.overlayManager = OverlayManager();

    final renderingQueue = pdfRenderingQueue = PDFRenderingQueue();
    renderingQueue.onIdle = _cleanup;

    final externalLinkTarget = _toInt(AppOptions.get('externalLinkTarget'));
    final linkService = pdfLinkService = PDFLinkService(
      eventBus: eventBus,
      externalLinkTarget: externalLinkTarget >= 0 &&
              externalLinkTarget < LinkTarget.values.length
          ? LinkTarget.values[externalLinkTarget]
          : LinkTarget.none,
      externalLinkRel: AppOptions.get('externalLinkRel') as String?,
      ignoreDestinationZoom: AppOptions.get('ignoreDestinationZoom') == true,
      onError: _consoleError,
    );

    final downloadManager = this.downloadManager = DownloadManager();

    findController = PDFFindController(
      linkService: linkService,
      eventBus: eventBus,
    );

    final pdfScriptingManager = this.pdfScriptingManager = PDFScriptingManager(
      eventBus: eventBus,
      externalServices: externalServices,
      docProperties: _scriptingDocProperties,
    );

    final container = appConfig.mainContainer;
    final viewer = appConfig.viewerContainer;
    final annotationEditorMode = _toInt(AppOptions.get('annotationEditorMode'));
    final hasForcedColors = AppOptions.get('forcePageColors') == true ||
        web.window.matchMedia('(forced-colors: active)').matches;
    final pageColors = hasForcedColors
        ? PageColors(
            background: AppOptions.get('pageColorsBackground')! as String,
            foreground: AppOptions.get('pageColorsForeground')! as String,
          )
        : null;
    final enableMerge = AppOptions.get('enableMerge') == true;
    final enableSplitMerge = AppOptions.get('enableSplitMerge') == true;

    EditorAltTextManager? altTextManager;
    if (AppOptions.get('enableUpdatedAddImage') == true) {
      final elements = appConfig.newAltTextDialog == null
          ? null
          : NewAltTextDialogElements.fromMap(appConfig.newAltTextDialog!);
      altTextManager = elements != null
          ? NewAltTextManager(elements, overlayManager, eventBus)
          : null;
    } else {
      final elements = appConfig.altTextDialog == null
          ? null
          : AltTextDialogElements.fromMap(appConfig.altTextDialog!);
      altTextManager = elements != null
          ? AltTextManager(elements, container, overlayManager, eventBus)
          : null;
    }

    final undoBarConfig = appConfig.editorUndoBar;
    if (undoBarConfig != null) {
      editorUndoBar = EditorUndoBar(
        container: undoBarConfig.container,
        message: undoBarConfig.message,
        undoButton: undoBarConfig.undoButton,
        closeButton: undoBarConfig.closeButton,
        eventBus: eventBus,
      );
    }

    SignatureManager? signatureManager;
    final addSignatureElements = appConfig.addSignatureDialog == null
        ? null
        : SignatureManagerElements.fromMap(appConfig.addSignatureDialog!);
    final editSignatureElements = appConfig.editSignatureDialog == null
        ? null
        : EditSignatureElements.fromMap(appConfig.editSignatureDialog!);
    if (AppOptions.get('enableSignatureEditor') == true &&
        addSignatureElements != null &&
        editSignatureElements != null) {
      final services = externalServices;
      final signatureStorage = services is ExternalServices
          ? services.createSignatureStorageFor(eventBus, abortSignal)
          : services.createSignatureStorage();
      if (signatureStorage is SignatureStorage) {
        signatureManager = SignatureManager(
          addSignatureElements,
          editSignatureElements,
          appConfig.annotationEditorParams?.editorSignatureAddSignature,
          overlayManager,
          l10n,
          signatureStorage,
          eventBus,
        );
      }
    }

    final editCommentElements = appConfig.editCommentDialog == null
        ? null
        : CommentDialogElements.fromMap(appConfig.editCommentDialog!);
    final commentManager =
        AppOptions.get('enableComment') == true && editCommentElements != null
            ? CommentManager(
                dialogElements: editCommentElements,
                sidebarElements: appConfig.editorCommentsSidebar == null
                    ? null
                    : CommentSidebarElements.fromMap(
                        appConfig.editorCommentsSidebar!,
                        commentToolbarButton:
                            appConfig.toolbar?.editorCommentButton,
                        learnMoreUrl:
                            AppOptions.get('commentLearnMoreUrl') as String?,
                      ),
                eventBus: eventBus,
                linkService: linkService,
                overlayManager: overlayManager,
                ltr: l10n.getDirection() == 'ltr',
                hasForcedColors: hasForcedColors,
                globalAbortSignal: abortSignal,
              )
            : null;

    final maxCanvasPixels = AppOptions.get('maxCanvasPixels') as num?;
    final maxCanvasDim = AppOptions.get('maxCanvasDim') as num?;
    final capCanvasAreaFactor = AppOptions.get('capCanvasAreaFactor') as num?;
    final pdfViewer = this.pdfViewer = PDFViewer(
      PDFViewerOptions(
        container: container,
        viewer: viewer,
        viewerAlert: appConfig.viewerAlert,
        eventBus: eventBus,
        renderingQueue: renderingQueue,
        linkService: linkService,
        downloadManager: downloadManager,
        altTextManager: altTextManager,
        commentManager: commentManager,
        signatureManager: signatureManager,
        editorUndoBar: editorUndoBar,
        findController: findController,
        scriptingManager: AppOptions.get('enableScripting') == true
            ? _ViewerScripting(
                pdfScriptingManager,
                (document) => identical(document, _viewerDocument)
                    ? _scriptingDocument
                    : null,
              )
            : null,
        l10n: l10n,
        textLayerMode: _toInt(AppOptions.get('textLayerMode')),
        annotationMode: _toInt(AppOptions.get('annotationMode')),
        annotationEditorMode: annotationEditorMode,
        annotationEditorHighlightColors:
            AppOptions.get('highlightEditorColors') as String?,
        enableHighlightFloatingButton:
            AppOptions.get('enableHighlightFloatingButton') == true,
        enableUpdatedAddImage: AppOptions.get('enableUpdatedAddImage') == true,
        enableNewAltTextWhenAddingImage:
            AppOptions.get('enableNewAltTextWhenAddingImage') == true,
        imageResourcesPath: AppOptions.get('imageResourcesPath') as String,
        enablePrintAutoRotate: AppOptions.get('enablePrintAutoRotate') == true,
        maxCanvasPixels: maxCanvasPixels,
        maxCanvasDim: maxCanvasDim,
        capCanvasAreaFactor: capCanvasAreaFactor,
        enableDetailCanvas: AppOptions.get('enableDetailCanvas') == true,
        enablePermissions: AppOptions.get('enablePermissions') == true,
        enableOptimizedPartialRendering:
            AppOptions.get('enableOptimizedPartialRendering') == true,
        imagesRightClickMinSize:
            _toInt(AppOptions.get('imagesRightClickMinSize'), -1),
        pageColors: pageColors,
        mlManager: mlManager,
        abortSignal: abortSignal,
        supportsPinchToZoom: supportsPinchToZoom,
        enableAutoLinking: AppOptions.get('enableAutoLinking') == true,
        minDurationToUpdateCanvas:
            _toInt(AppOptions.get('minDurationToUpdateCanvas'), 500),
      ),
    );

    renderingQueue.setViewer(pdfViewer);
    linkService.setViewer(pdfViewer);
    pdfScriptingManager.setViewer(pdfViewer);

    final viewsManagerConfig = appConfig.viewsManager;
    if (viewsManagerConfig != null) {
      final thumbnailViewer = pdfThumbnailViewer = PDFThumbnailViewer(
        PDFThumbnailViewerOptions(
          container: viewsManagerConfig.thumbnailsView as web.HTMLDivElement,
          eventBus: eventBus,
          renderingQueue: renderingQueue,
          linkService: PDFThumbnailViewerLinkServiceAdapter(linkService),
          maxCanvasPixels: maxCanvasPixels?.toInt(),
          maxCanvasDim: maxCanvasDim?.toInt(),
          pageColors: pageColors,
          abortSignal: abortSignal,
          enableSplitMerge: enableSplitMerge,
          manageMenu: viewsManagerConfig.manageMenu,
        ),
      );
      renderingQueue.setThumbnailViewer(thumbnailViewer);
    }

    // The browsing history is only enabled when the viewer is standalone,
    // i.e. not when it is embedded in a web page.
    if (!isViewerEmbedded && AppOptions.get('disableHistory') != true) {
      final history = pdfHistory = PDFHistory(
        linkService: linkService,
        eventBus: eventBus,
      );
      linkService.setHistory(history);
    }

    final findBarConfig = appConfig.findBar;
    if (!supportsIntegratedFind && findBarConfig != null) {
      findBar = PDFFindBar(
        findBarConfig,
        appConfig.principalContainer,
        eventBus,
      );
    }

    final editorParamsConfig = appConfig.annotationEditorParams;
    if (editorParamsConfig != null) {
      if (annotationEditorMode != AnnotationEditorType.disable) {
        final editorSignatureButton = appConfig.toolbar?.editorSignatureButton;
        if (editorSignatureButton != null &&
            AppOptions.get('enableSignatureEditor') == true) {
          (editorSignatureButton.parentElement as web.HTMLElement?)?.hidden =
              false.toJS;
        }
        final editorCommentButton = appConfig.toolbar?.editorCommentButton;
        if (editorCommentButton != null &&
            AppOptions.get('enableComment') == true) {
          (editorCommentButton.parentElement as web.HTMLElement?)?.hidden =
              false.toJS;
        }
        annotationEditorParams =
            AnnotationEditorParams(editorParamsConfig, eventBus);
      } else {
        for (final id in const ['editorModeButtons', 'editorModeSeparator']) {
          web.document.getElementById(id)?.classList.add('hidden');
        }
      }
    }

    final altTextSettingsElements = appConfig.altTextSettingsDialog == null
        ? null
        : ImageAltTextSettingsElements.fromMap(
            appConfig.altTextSettingsDialog!);
    if (mlManager != null &&
        appConfig.secondaryToolbar != null &&
        altTextSettingsElements != null) {
      imageAltTextSettings = ImageAltTextSettings(
        altTextSettingsElements,
        overlayManager,
        eventBus,
        mlManager,
      );
    }

    final propertiesConfig = appConfig.documentProperties;
    if (propertiesConfig != null) {
      pdfDocumentProperties = PDFDocumentProperties(
        dialog: propertiesConfig.dialog,
        fields: propertiesConfig.fields,
        closeButton: propertiesConfig.closeButton,
        overlayManager: overlayManager,
        eventBus: eventBus,
        l10n: l10n,
        fileNameLookup: () => _docFilename,
        titleLookup: () => _docTitle,
      );
    }

    if (appConfig.secondaryToolbar != null) {
      pdfCursorTools = PDFCursorTools(
        container: container,
        eventBus: eventBus,
        cursorToolOnLoad: _toInt(AppOptions.get('cursorToolOnLoad')),
      );
    }

    final toolbarConfig = appConfig.toolbar;
    if (toolbarConfig != null) {
      toolbar = Toolbar(
        toolbarConfig,
        eventBus,
        toolbarDensity: _toInt(AppOptions.get('toolbarDensity')),
      );
    }

    final secondaryToolbarConfig = appConfig.secondaryToolbar;
    if (secondaryToolbarConfig != null) {
      if (AppOptions.get('enableAltText') == true) {
        secondaryToolbarConfig.imageAltTextSettingsButton.classList
            .remove('hidden');
        appConfig.imageAltTextSettingsSeparator?.classList.remove('hidden');
      }

      secondaryToolbar = SecondaryToolbar(secondaryToolbarConfig, eventBus);
    }

    if (supportsFullscreen && appConfig.secondaryToolbar != null) {
      pdfPresentationMode = PDFPresentationMode(
        container: container,
        pdfViewer: pdfViewer,
        eventBus: eventBus,
      );
    }

    final passwordConfig = appConfig.passwordOverlay;
    if (passwordConfig != null) {
      passwordPrompt = PasswordPrompt(
        dialog: passwordConfig.dialog,
        label: passwordConfig.label as web.HTMLParagraphElement,
        input: passwordConfig.input,
        submitButton: passwordConfig.submitButton,
        cancelButton: passwordConfig.cancelButton,
        overlayManager: overlayManager,
        isViewerEmbedded: isViewerEmbedded,
      );
    }

    final treeDownloadManager = _TreeDownloadManager(downloadManager);
    if (viewsManagerConfig != null) {
      pdfOutlineViewer = PDFOutlineViewer(
        container: viewsManagerConfig.outlinesView as web.HTMLDivElement,
        eventBus: eventBus,
        l10n: l10n,
        linkService: linkService,
        downloadManager: treeDownloadManager,
      );
      pdfAttachmentViewer = PDFAttachmentViewer(
        container: viewsManagerConfig.attachmentsView as web.HTMLDivElement,
        eventBus: eventBus,
        l10n: l10n,
        downloadManager: treeDownloadManager,
      );
      pdfLayerViewer = PDFLayerViewer(
        container: viewsManagerConfig.layersView as web.HTMLDivElement,
        eventBus: eventBus,
        l10n: l10n,
      );

      final views = viewsManager = ViewsManager(
        elements: viewsManagerConfig.elements,
        eventBus: eventBus,
        l10n: l10n,
        enableMerge: enableMerge,
        enableSplitMerge: enableSplitMerge,
        globalAbortSignal: abortSignal,
      );
      views.onToggled = forceRendering;
      views.onUpdateThumbnails = () {
        final thumbnailViewer = pdfThumbnailViewer;
        if (thumbnailViewer == null) return;
        // Use the rendered pages to set the corresponding thumbnail images.
        for (final pageView in pdfViewer.getCachedPageViews()) {
          if (pageView.renderingState == RenderingState.finished) {
            _setThumbnailImage(pageView);
          }
        }
        thumbnailViewer.scrollThumbnailIntoView(pdfViewer.currentPageNumber);
      };
    }

    // `PdfTextExtractor` is only used by the Firefox built-in viewer (and the
    // integration tests), hence it's not created in the generic viewer.

    // `PDFPrintServiceFactory.initGlobals(PDFViewerApplication)` upstream.
    printServiceFactory.initGlobals(
      overlayManager: overlayManager,
      l10n: l10n,
    );
    // `pdf_print_service.js` replaces `window.print` when it is loaded.
    if (supportsPrinting) {
      installPrintInterception();
    }
  }

  void _setThumbnailImage(PDFPageView pageView) {
    final page = pageView.pdfPage;
    if (page == null) return;
    unawaited(
      pdfThumbnailViewer
          ?.getThumbnail(pageView.id - 1)
          ?.setImage(_ThumbnailSource(pageView, page)),
    );
  }

  /// Initializes the application and opens the default (or `?file=`) PDF.
  Future<void> run(ViewerConfiguration config) async {
    await initialize(config);

    final appConfig = this.appConfig;
    final eventBus = this.eventBus;
    final queryString = web.document.location?.search ?? '';
    final params =
        parseQueryString(queryString.isEmpty ? '' : queryString.substring(1));
    var file =
        params['file'] ?? (AppOptions.get('defaultUrl') as String? ?? '');
    final parsed = Uri.tryParse(file);
    if (parsed == null || !parsed.hasScheme) {
      file = Uri.encodeComponent(file).replaceAll('%2F', '/');
    }
    try {
      _validateFileURL(file);
    } catch (_) {
      return;
    }

    final fileInput = _openFileInput =
        web.document.createElement('input') as web.HTMLInputElement
          ..id = 'fileInput'
          ..hidden = true.toJS
          ..type = 'file'
          ..value = '';
    web.document.body!.append(fileInput);

    fileInput.addEventListener(
      'change',
      ((web.Event evt) {
        final files = fileInput.files;
        if (files == null || files.length == 0) {
          return;
        }
        eventBus.dispatch('fileinputchange', <String, Object?>{
          'source': fileInput,
          'fileInput': fileInput,
        });
      }).toJS,
    );

    // Enable dragging-and-dropping a new PDF file onto the viewerContainer.
    appConfig.mainContainer.addEventListener(
      'dragover',
      ((web.DragEvent evt) {
        final dataTransfer = evt.dataTransfer;
        if (dataTransfer == null) return;
        final items = dataTransfer.items;
        for (var i = 0; i < items.length; i++) {
          if (items[i].type == 'application/pdf') {
            dataTransfer.dropEffect =
                dataTransfer.effectAllowed == 'copy' ? 'copy' : 'move';
            stopEvent(evt);
            return;
          }
        }
      }).toJS,
    );
    appConfig.mainContainer.addEventListener(
      'drop',
      ((web.DragEvent evt) {
        final dataTransfer = evt.dataTransfer;
        final files = dataTransfer?.files;
        if (files == null ||
            files.length == 0 ||
            files.item(0)!.type != 'application/pdf') {
          return;
        }
        stopEvent(evt);
        eventBus.dispatch('fileinputchange', <String, Object?>{
          'source': appConfig.mainContainer,
          'fileInput': dataTransfer,
        });
      }).toJS,
    );

    if (AppOptions.get('supportsDocumentFonts') != true) {
      AppOptions.set('disableFontFace', true);
      unawaited(l10n.get('pdfjs-web-fonts-disabled').then((msg) {
        if (msg != null) _consoleWarn(msg);
      }));
    }

    void togglePrintingButtons(bool visible) {
      appConfig.toolbar?.print.classList.toggle('hidden', !visible);
      appConfig.secondaryToolbar?.printButton.classList
          .toggle('hidden', !visible);
    }

    if (!supportsPrinting) {
      togglePrintingButtons(false);
    } else {
      eventBus.on('printingallowed', (data) {
        togglePrintingButtons(_boolValue(data, 'isAllowed'));
      });
    }

    if (!supportsFullscreen) {
      appConfig.secondaryToolbar?.presentationModeButton.classList
          .add('hidden');
    }

    if (supportsIntegratedFind) {
      appConfig.findBar?.toggleButton.classList.add('hidden');
    }

    if (file.isNotEmpty) {
      // Errors are reported through `documenterror` and the console.
      unawaited(open(url: file).catchError((Object _) {}));
    } else {
      _hideViewBookmark();
    }
  }

  void _validateFileURL(String file) {
    if (file.isEmpty) {
      return;
    }
    final location = Uri.base;
    final viewerOrigin = _originOf(location);
    if (_hostedViewerOrigins.contains(viewerOrigin)) {
      // Hosted or local viewer, allow for any file locations
      return;
    }
    final fileOrigin = _originOf(location.resolve(file));
    if (fileOrigin == viewerOrigin) {
      return;
    }
    const message = "file origin does not match viewer's";

    unawaited(
      _documentError('pdfjs-loading-error', <String, Object?>{
        'message': message,
      }),
    );
    // Removing of the following line will not guarantee that the viewer will
    // start accepting URLs from foreign origin -- CORS headers on the remote
    // server must be properly configured.
    throw StateError(message);
  }

  void updateZoom({int? steps, double? scaleFactor, List<num>? origin}) {
    if (pdfViewer.isInPresentationMode) {
      return;
    }
    pdfViewer.updateScale(
      drawingDelay: _toInt(AppOptions.get('defaultZoomDelay'), -1),
      steps: steps,
      scaleFactor: scaleFactor,
      origin: origin,
    );
  }

  void zoomIn() => updateZoom(steps: 1);

  void zoomOut() => updateZoom(steps: -1);

  void zoomReset() {
    if (pdfViewer.isInPresentationMode) {
      return;
    }
    pdfViewer.currentScaleValue = defaultScaleValue;
  }

  void touchPinchCallback(
    List<double> origin,
    double prevDistance,
    double distance,
  ) {
    if (supportsPinchToZoom) {
      final newScaleFactor = _accumulateFactor(
        pdfViewer.currentScale,
        distance / prevDistance,
        isTouch: true,
      );
      updateZoom(scaleFactor: newScaleFactor, origin: origin);
    } else {
      const pixelsPerLineScale = 30;
      final ticks = _accumulateTicks(
        (distance - prevDistance) / pixelsPerLineScale,
        isTouch: true,
      );
      updateZoom(steps: ticks, origin: origin);
    }
  }

  void touchPinchEndCallback() {
    _touchUnusedTicks = 0;
    _touchUnusedFactor = 1;
  }

  int get pagesCount => pdfDocument?.numPages ?? 0;

  int get page => pdfViewer.currentPageNumber;

  set page(int value) => pdfViewer.currentPageNumber = value;

  late final bool supportsPrinting =
      AppOptions.get('supportsPrinting') == true &&
          printServiceFactory.supportsPrinting;

  late final bool supportsFullscreen = web.document.fullscreenEnabled;

  late final bool supportsPinchToZoom =
      AppOptions.get('supportsPinchToZoom') == true;

  late final bool supportsIntegratedFind =
      AppOptions.get('supportsIntegratedFind') == true;

  late final ProgressBar? loadingBar = () {
    final barElement =
        web.document.getElementById('loadingBar') as web.HTMLElement?;
    return barElement == null ? null : ProgressBar(barElement);
  }();

  late final bool supportsMouseWheelZoomCtrlKey =
      AppOptions.get('supportsMouseWheelZoomCtrlKey') == true;

  late final bool supportsMouseWheelZoomMetaKey =
      AppOptions.get('supportsMouseWheelZoomMetaKey') == true;

  bool get supportsCaretBrowsingMode =>
      AppOptions.get('supportsCaretBrowsingMode') == true;

  void moveCaret({required bool isUp, required bool select}) {
    final caretBrowsing = _caretBrowsing ??= CaretBrowsingMode(
      _globalAbortController?.signal ?? web.AbortController().signal,
      appConfig.mainContainer,
      appConfig.viewerContainer,
      appConfig.toolbar?.container,
    );
    caretBrowsing.moveCaret(isUp: isUp, select: select);
  }

  void setTitleUsingUrl([String url = '', String? downloadUrl]) {
    this.url = url;
    baseUrl = _stripHash(url);
    if (downloadUrl != null) {
      _downloadUrl = downloadUrl == url ? baseUrl : _stripHash(downloadUrl);
    }
    if (isDataScheme(url)) {
      _hideViewBookmark();
    }

    var title = getPdfFilenameFromUrl(url, '');
    if (title.isEmpty) {
      try {
        title = Uri.decodeComponent(getFilenameFromUrl(url));
      } catch (_) {
        // decodeURIComponent may throw URIError.
      }
    }
    setTitle(title.isNotEmpty ? title : url); // Always fallback to the raw URL.
  }

  /// `updateUrlHash(url, "", /* allowRel = */ true)`.
  static String _stripHash(String url) {
    final index = url.indexOf('#');
    return index < 0 ? url : url.substring(0, index);
  }

  void setTitle([String? title]) {
    _title = title ??= _title;

    if (isViewerEmbedded) {
      // Embedded PDF viewers should not be changing their parent page's title.
      return;
    }
    final hasChangesIndicator = _hasChanges() && !pdfRenderingQueue.printing;
    web.document.title = '${hasChangesIndicator ? '* ' : ''}$title';
  }

  String get _docFilename =>
      // Use `this.url` instead of `this.baseUrl` to perform filename detection
      // based on the reference fragment as ultimate fallback if needed.
      _contentDispositionFilename ?? getPdfFilenameFromUrl(url);

  String? get _docTitle {
    final title = metadata?.get('dc:title');
    if (title is String && title.isNotEmpty) {
      // Ghostscript can produce invalid 'dc:title' Metadata entries:
      //  - The title may be "Untitled" (fixes bug 1031612).
      //  - The title may contain incorrectly encoded characters, which thus
      //    looks broken, hence we ignore the Metadata entry when it contains
      //    characters from the Specials Unicode block (fixes bug 1605526).
      if (title != 'Untitled' && !RegExp('[￰-￿]').hasMatch(title)) {
        return title;
      }
    }
    final infoTitle = documentInfo?['Title'];
    return infoTitle is String ? infoTitle : null;
  }

  void _hideViewBookmark() {
    final secondaryToolbar = _appConfig?.secondaryToolbar;
    // URL does not reflect proper document location - hiding some buttons.
    secondaryToolbar?.viewBookmarkButton.classList.add('hidden');

    // Avoid displaying multiple consecutive separators in the secondaryToolbar.
    if (secondaryToolbar?.presentationModeButton.classList.contains('hidden') ??
        false) {
      web.document
          .getElementById('viewBookmarkSeparator')
          ?.classList
          .add('hidden');
    }
  }

  /// Closes opened PDF document.
  ///
  /// Returns a future, which is resolved when all destruction is completed.
  Future<void> close() async {
    _unblockDocumentLoadEvent();
    _hideViewBookmark();

    final loadingTask = pdfLoadingTask;
    if (loadingTask == null) {
      return;
    }
    if (_hasChanges() && _annotationStorageModified) {
      try {
        // Trigger saving, to prevent data loss in forms; see issue 12257.
        await downloadOrSave();
      } catch (_) {
        // Ignoring errors, to ensure that document closing won't break.
      }
    }
    final promises = <Future<void>>[];

    promises.add(loadingTask.destroy());
    pdfLoadingTask = null;

    if (pdfDocument != null) {
      pdfDocument = null;

      pdfThumbnailViewer?.setDocument(null);
      pdfViewer.setDocument(null);
      pdfLinkService.setDocument(null);
      pdfDocumentProperties?.setDocument(null);
    }
    _viewerDocument = null;
    _scriptingDocument = null;
    _documentLoaded = false;
    pdfLinkService.externalLinkEnabled = true;
    store = null;
    isInitialViewSet = false;
    url = '';
    baseUrl = '';
    _downloadUrl = '';
    documentInfo = null;
    metadata = null;
    _contentDispositionFilename = null;
    _contentLength = null;
    _saveInProgress = false;
    _hasAnnotationEditors = false;

    final destroyPromise = pdfScriptingManager.destroyPromise;
    if (destroyPromise != null) promises.add(destroyPromise);
    final passwordPrompt = this.passwordPrompt;
    if (passwordPrompt != null) promises.add(passwordPrompt.close());

    setTitle();
    viewsManager?.reset();
    pdfOutlineViewer?.reset();
    pdfAttachmentViewer?.reset();
    pdfLayerViewer?.reset();

    pdfHistory?.reset();
    findBar?.reset();
    toolbar?.reset();
    secondaryToolbar?.reset();
    if (_pdfBugLoaded) {
      PDFBug.cleanup();
    }

    await Future.wait(promises);
  }

  /// Opens a new PDF document, from a [url] or from [data].
  ///
  /// [originalUrl] is the URL used for the title and the file name (e.g. the
  /// name of a file opened from the file system, see `onFileInputChange`).
  ///
  /// Returns a future that is resolved when the document is opened.
  Future<void> open({
    String? url,
    Uint8List? data,
    String? originalUrl,
    String? filename,
    String? password,
  }) async {
    if (pdfLoadingTask != null) {
      // We need to destroy already opened document.
      await close();
    }
    // Set the necessary global worker parameters, using the available options.
    final workerParams = AppOptions.getAll(kind: OptionKind.worker);
    final workerSrc = workerParams['workerSrc'];
    if (workerSrc is String) {
      GlobalWorkerOptions.workerSrc = workerSrc;
    }
    GlobalWorkerOptions.workerPort = workerParams['workerPort'];

    if (url != null) {
      setTitleUsingUrl(originalUrl ?? url, url);
    } else if (filename != null) {
      _contentDispositionFilename = filename;
      setTitle(filename);
    }

    // Set the necessary API parameters, using all the available options.
    final apiParams = AppOptions.getAll(kind: OptionKind.api);
    final cMapUrl = apiParams['cMapUrl'];
    final standardFontDataUrl = apiParams['standardFontDataUrl'];
    final docBaseUrl = apiParams['docBaseUrl'];
    final useSystemFonts = apiParams['useSystemFonts'];
    final loadingTask = getDocument(
      DocumentInitParameters(
        data: data,
        url: url == null || data != null ? null : Uri.base.resolve(url),
        password: password,
        docBaseUrl:
            docBaseUrl is String && docBaseUrl.isNotEmpty ? docBaseUrl : null,
        enableXfa: apiParams['enableXfa'] == true,
        cMapUrl: _resolveUrl(cMapUrl),
        cMapPacked: apiParams['cMapPacked'] != false,
        standardFontDataUrl: _resolveUrl(standardFontDataUrl),
        useSystemFonts: useSystemFonts is bool ? useSystemFonts : true,
        pdfBug: apiParams['pdfBug'] == true,
        wasmUrl: _resolveUrl(apiParams['wasmUrl']),
        useWasm: apiParams['useWasm'] != false,
        iccUrl: _resolveUrl(apiParams['iccUrl']),
        enableWebGPU: apiParams['enableWebGPU'] == true,
        evaluatorOptions: <String, dynamic>{
          if (apiParams['isOffscreenCanvasSupported'] == false)
            'isOffscreenCanvasSupported': false,
          'fontExtraProperties': apiParams['fontExtraProperties'] == true,
        },
      ),
    );
    pdfLoadingTask = loadingTask;

    loadingTask.onPassword = (updateCallback, reason) {
      if (isViewerEmbedded) {
        // The load event can't be triggered until the password is entered, so
        // if the viewer is in an iframe and its visibility depends on the
        // onload callback then the viewer never shows (bug 1801341).
        _unblockDocumentLoadEvent();
      }

      final passwordPrompt = this.passwordPrompt;
      if (passwordPrompt == null) {
        updateCallback(StateError('No password prompt is available.'));
        return;
      }
      pdfLinkService.externalLinkEnabled = false;
      unawaited(() async {
        await passwordPrompt.setUpdateCallback(updateCallback, reason);
        await passwordPrompt.open();
      }());
    };

    loadingTask.onProgress = (Map<String, int> evt) {
      final loaded = evt['loaded'] ?? 0;
      final total = evt['total'] ?? 0;
      progress(
        total > 0 ? math.min(100, (loaded / total * 100).round()) : double.nan,
      );
    };

    try {
      final document = await loadingTask.promise;
      if (!identical(loadingTask, pdfLoadingTask)) {
        return; // A different PDF file was opened meanwhile.
      }
      load(document);
    } catch (reason) {
      if (!identical(loadingTask, pdfLoadingTask)) {
        return; // Ignore errors for previously opened PDF files.
      }
      final loadingBar = this.loadingBar;
      if (loadingBar != null && loadingBar.percent.isNaN) {
        // Avoid the "indeterminate" loadingBar being displayed on error.
        loadingBar.percent = 0;
      }

      var key = 'pdfjs-loading-error';
      if (reason is InvalidPDFException) {
        key = 'pdfjs-invalid-file-error';
      } else if (reason is ResponseException) {
        key = reason.missing
            ? 'pdfjs-missing-file-error'
            : 'pdfjs-unexpected-response-error';
      }
      await _documentError(key, <String, Object?>{
        'message': reason is BaseException ? reason.message : '$reason',
      });
      rethrow;
    }
  }

  Future<void> download() async {
    Uint8List? data;
    try {
      // GAP: `PDFDocumentLoadingTask.getData()` doesn't exist, hence the
      // data is only available once the document is loaded.
      final document = pdfDocument;
      if (document != null) data = await documentApi.getData(document);
    } catch (_) {
      // When the PDF document isn't ready, simply download using the URL.
    }
    try {
      downloadManager.download(data, _downloadUrl, _docFilename);
    } catch (ex) {
      _consoleError('download: $ex');
    }
  }

  Future<void> save() async {
    if (_saveInProgress) {
      return;
    }
    _saveInProgress = true;
    await pdfScriptingManager.dispatchWillSave();

    try {
      final document = pdfDocument;
      if (document == null) {
        throw StateError('The PDF document is not loaded.');
      }
      final data = await documentApi.saveDocument(document);
      downloadManager.download(data, _downloadUrl, _docFilename);
    } catch (reason) {
      // When the PDF document isn't ready, fallback to a "regular" download.
      _consoleError('Error when saving the document: $reason');
      await download();
    } finally {
      await pdfScriptingManager.dispatchDidSave();
      _saveInProgress = false;
    }
  }

  Future<void> downloadOrSave() async {
    final classList = appConfig.appContainer.classList;
    classList.add('wait');

    final thumbnailViewer = pdfThumbnailViewer;
    if (thumbnailViewer != null && thumbnailViewer.hasStructuralChanges()) {
      await onSavePages(<String, Object?>{
        'data': thumbnailViewer.getStructuralChanges(),
      });
    } else {
      await ((pdfDocument?.annotationStorage.size ?? 0) > 0
          ? save()
          : download());
    }
    classList.remove('wait');
  }

  /// Report the error; used for errors affecting loading and/or parsing of
  /// the entire PDF document.
  Future<void> _documentError(
    String? key, [
    Map<String, Object?>? moreInfo,
  ]) async {
    _unblockDocumentLoadEvent();

    final message = await _otherError(key ?? 'pdfjs-loading-error', moreInfo);

    eventBus.dispatch('documenterror', <String, Object?>{
      'source': this,
      'message': message,
      'reason': moreInfo?['message'],
    });
  }

  /// Report the error; used for errors affecting e.g. only a single page.
  ///
  /// [key] is the localization key for the error and [moreInfo] further
  /// information about the error that is more technical; it should have a
  /// `message` and optionally a `stack` entry.
  ///
  /// Returns a (localized) error message that is human readable.
  Future<String> _otherError(
    String key, [
    Map<String, Object?>? moreInfo,
  ]) async {
    String? message;
    try {
      message = await l10n.get(key);
    } catch (_) {
      // Localization errors are not fatal.
    }
    message ??= key;

    final moreInfoText = ['PDF.js v$pdfjsDartVersion (build: ?)'];
    if (moreInfo != null) {
      moreInfoText.add('Message: ${moreInfo['message']}');

      final stack = moreInfo['stack'];
      if (stack != null) {
        moreInfoText.add('Stack: $stack');
      } else {
        final filename = moreInfo['filename'];
        if (filename != null) {
          moreInfoText.add('File: $filename');
        }
        final lineNumber = moreInfo['lineNumber'];
        if (lineNumber != null) {
          moreInfoText.add('Line: $lineNumber');
        }
      }
    }

    _consoleError('$message\n\n${moreInfoText.join('\n')}');
    return message;
  }

  void progress(num percent) {
    final loadingBar = this.loadingBar;
    // When we transition from full request to range requests, it's possible
    // that we discard some of the loaded data. This can cause the loading
    // bar to move backwards. So prevent this by only updating the bar if it
    // increases.
    if (loadingBar == null ||
        (!percent.isNaN && percent <= loadingBar.percent)) {
      return;
    }
    loadingBar.percent = percent;

    // When disableAutoFetch is enabled, it's not uncommon for the entire file
    // to never be fetched (depends on e.g. the file structure). In this case
    // the loading bar will not be completely filled, nor will it be hidden.
    // To prevent displaying a partially filled loading bar permanently, we
    // hide it when no data has been loaded during a certain amount of time.
    if (_viewerDocument?.disableAutoFetch ??
        AppOptions.get('disableAutoFetch') == true) {
      loadingBar.setDisableAutoFetch();
    }
  }

  void load(PDFDocumentProxy pdfDocument) {
    this.pdfDocument = pdfDocument;
    final api = documentApi;
    final disableAutoFetch = AppOptions.get('disableAutoFetch') == true;

    // The page-level data (annotations, structure tree, XFA) comes from the
    // `PDFPageProxy` methods.
    final viewerDocument = _viewerDocument = PdfJsViewerDocument(
      pdfDocument,
      disableAutoFetch: disableAutoFetch,
      optionalContentConfig: (intent) =>
          api.getOptionalContentConfig(pdfDocument, intent),
      permissions: () => api.getPermissions(pdfDocument),
      fieldObjects: () => api.getFieldObjects(pdfDocument),
      hasJSActions: () => api.hasJSActions(pdfDocument),
    );
    _scriptingDocument = PDFDocumentScriptingAdapter(
      pdfDocument,
      fieldObjects: () async => await api.getFieldObjects(pdfDocument),
      hasJSActions: () => api.hasJSActions(pdfDocument),
      jsActions: () => api.getJSActions(pdfDocument),
      metadata: () async {
        final result = await api.getMetadata(pdfDocument);
        return ScriptingDocumentMetadata(
          info: result.info,
          metadata: result.metadata,
          contentDispositionFilename: result.contentDispositionFilename,
          contentLength: result.contentLength,
        );
      },
      downloadLength: () async =>
          (await api.getDownloadInfo(pdfDocument)).length,
    );

    final printPermission = Completer<bool>();
    _printPermissionPromise = printPermission.future;
    eventBus.internalOn(
      'printingallowed',
      (data) {
        if (!printPermission.isCompleted) {
          printPermission.complete(_boolValue(data, 'isAllowed'));
        }
      },
      once: true,
    );

    // Since the `setInitialView` call below depends on this being resolved,
    // fetch it early to avoid delaying initial rendering of the PDF document.
    final pageLayoutPromise =
        api.getPageLayout(pdfDocument).catchError((Object _) => null);
    final pageModePromise =
        api.getPageMode(pdfDocument).catchError((Object _) => null);
    final openActionPromise =
        api.getOpenAction(pdfDocument).catchError((Object _) => null);

    toolbar?.setPagesCount(pdfDocument.numPages, false);
    secondaryToolbar?.setPagesCount(pdfDocument.numPages);

    pdfLinkService.setDocument(
      _LinkDocument(pdfDocument, api, disableAutoFetch: disableAutoFetch),
    );
    pdfDocumentProperties?.setDocument(
      _PropertiesDocument(
        pdfDocument,
        () async {
          final result = await api.getMetadata(pdfDocument);
          return DocumentMetadataResult(
            info: result.info,
            metadata: result.metadata,
            contentLength: result.contentLength,
          );
        },
        () async => (await api.getDownloadInfo(pdfDocument)).length,
      ),
    );

    final pdfViewer = this.pdfViewer;
    pdfViewer.setDocument(viewerDocument);
    final firstPagePromise = pdfViewer.firstPagePromise!;
    final onePageRendered = pdfViewer.onePageRendered!;
    final pagesPromise = pdfViewer.pagesPromise!;

    pdfThumbnailViewer?.setDocument(PdfJsThumbnailDocument(pdfDocument));

    unawaited(api.getDownloadInfo(pdfDocument).then((info) async {
      if (!identical(pdfDocument, this.pdfDocument)) return;
      _contentLength = info.length; // Ensure that the correct length is used.
      loadingBar?.hide();

      await firstPagePromise;
      if (!identical(pdfDocument, this.pdfDocument)) return;
      _documentLoaded = true;
      eventBus.dispatch('documentloaded', <String, Object?>{'source': this});
    }).catchError((Object _) {}));

    final store = this.store = ViewHistory(
      pdfDocument.fingerprints.firstOrNull ?? '',
      storage: viewHistoryStorage,
    );
    final storedPromise = store
        .getMultiple(<String, Object?>{
          'page': null,
          'zoom': defaultScaleValue,
          'scrollLeft': '0',
          'scrollTop': '0',
          'rotation': null,
          'sidebarView': SidebarView.unknown,
          'scrollMode': ScrollMode.unknown,
          'spreadMode': SpreadMode.unknown,
        })
        .then<Map<String, Object?>?>((value) => value)
        .catchError((Object _) {
          /* Unable to read from storage; ignoring errors. */
          return null;
        });

    unawaited(firstPagePromise.then((PDFPageProxy _) async {
      loadingBar?.setWidth(appConfig.viewerContainer);
      _initializeAnnotationStorageCallbacks(pdfDocument);

      try {
        await animationStarted;
        final stored = await storedPromise;
        final pageLayout = await pageLayoutPromise;
        final pageMode = await pageModePromise;
        final openAction = await openActionPromise;
        if (!identical(pdfDocument, this.pdfDocument)) return;

        final viewOnLoad = _toInt(AppOptions.get('viewOnLoad'));

        _initializePdfHistory(
          fingerprint: pdfDocument.fingerprints.firstOrNull ?? '',
          viewOnLoad: viewOnLoad,
          initialDest: openAction?.dest,
        );
        final initialBookmark = this.initialBookmark;

        // Initialize the default values, from user preferences.
        final zoom = AppOptions.get('defaultZoomValue') as String? ?? '';
        String? hash = zoom.isNotEmpty ? 'zoom=$zoom' : null;

        int? rotation;
        var sidebarView = _toInt(AppOptions.get('sidebarViewOnLoad'), -1);
        var scrollMode = _toInt(AppOptions.get('scrollModeOnLoad'), -1);
        var spreadMode = _toInt(AppOptions.get('spreadModeOnLoad'), -1);

        final storedPage = stored?['page'];
        if (storedPage != null &&
            storedPage != 0 &&
            viewOnLoad != ViewOnLoad.initial) {
          hash =
              'page=$storedPage&zoom=${zoom.isNotEmpty ? zoom : stored!['zoom']},'
              '${stored!['scrollLeft']},${stored['scrollTop']}';

          rotation = int.tryParse('${stored['rotation']}');
          // Always let user preference take precedence over the view history.
          if (sidebarView == SidebarView.unknown) {
            sidebarView = _toInt(stored['sidebarView']);
          }
          if (scrollMode == ScrollMode.unknown) {
            scrollMode = _toInt(stored['scrollMode']);
          }
          if (spreadMode == SpreadMode.unknown) {
            spreadMode = _toInt(stored['spreadMode']);
          }
        }
        // Always let the user preference/view history take precedence.
        if (pageMode != null && sidebarView == SidebarView.unknown) {
          sidebarView = apiPageModeToSidebarView(pageMode);
        }
        if (pageLayout != null &&
            scrollMode == ScrollMode.unknown &&
            spreadMode == SpreadMode.unknown) {
          final modes = apiPageLayoutToViewerModes(pageLayout);
          // TODO: Try to improve page-switching when using the mouse-wheel
          // and/or arrow-keys before allowing the document to control this.
          // scrollMode = modes.scrollMode;
          spreadMode = modes.spreadMode;
        }

        setInitialView(
          hash,
          rotation: rotation,
          sidebarView: sidebarView,
          scrollMode: scrollMode,
          spreadMode: spreadMode,
        );
        eventBus.dispatch('documentinit', <String, Object?>{'source': this});

        // For documents with different page sizes, once all pages are
        // resolved, ensure that the correct location becomes visible on load.
        // (To reduce the risk, in very large and/or slow loading documents,
        //  that the location changes *after* the user has started interacting
        //  with the viewer, wait for either `pagesPromise` or a timeout.)
        await Future.any<void>([
          pagesPromise.catchError((Object _) {}),
          Future<void>.delayed(_forceRenderingPagesLoadedTimeout),
        ]);
        if (initialBookmark == null && hash == null) {
          return;
        }
        if (pdfViewer.hasEqualPageSizes) {
          return;
        }
        this.initialBookmark = initialBookmark;

        // ignore: no_self_assignments
        pdfViewer.currentScaleValue = pdfViewer.currentScaleValue;
        // Re-apply the initial document location.
        setInitialView(hash);
      } catch (_) {
        // Ensure that the document is always completely initialized,
        // even if there are any errors thrown above.
        if (identical(pdfDocument, this.pdfDocument)) setInitialView(null);
      } finally {
        // At this point, rendering of the initial page(s) should always have
        // started (and may even have completed).
        // To prevent any future issues, e.g. the document being completely
        // blank on load, always trigger rendering here.
        if (identical(pdfDocument, this.pdfDocument)) pdfViewer.update();
      }
    }, onError: (Object _) {}));

    unawaited(pagesPromise.then(
      (_) {
        _unblockDocumentLoadEvent();

        unawaited(_initializeAutoPrint(pdfDocument, openActionPromise));
      },
      onError: (Object reason) {
        unawaited(_documentError('pdfjs-loading-error', <String, Object?>{
          'message': '$reason',
        }));
      },
    ));

    unawaited(onePageRendered.then((double timestamp) {
      externalServices.reportTelemetry(<String, dynamic>{
        'type': 'pageInfo',
        'timestamp': timestamp,
      });

      final outlineViewer = pdfOutlineViewer;
      if (outlineViewer != null) {
        unawaited(api.getOutline(pdfDocument).then((outline) {
          if (!identical(pdfDocument, this.pdfDocument)) {
            return; // The document was closed while the outline resolved.
          }
          outlineViewer.render(
            outline: outline,
            document: pdfLinkService.pdfDocument as OutlineDocument?,
          );
        }));
      }
      final attachmentViewer = pdfAttachmentViewer;
      if (attachmentViewer != null) {
        unawaited(api.getAttachments(pdfDocument).then((attachments) {
          if (!identical(pdfDocument, this.pdfDocument)) {
            return; // The document was closed while the attachments resolved.
          }
          attachmentViewer.render(attachments: attachments);
        }));
      }
      final layerViewer = pdfLayerViewer;
      if (layerViewer != null) {
        // Ensure that the layers accurately reflects the current state in the
        // viewer itself, rather than the default state provided by the API.
        unawaited(
          pdfViewer.optionalContentConfigPromise.then((optionalContentConfig) {
            if (!identical(pdfDocument, this.pdfDocument)) {
              return; // The document was closed while the layers resolved.
            }
            layerViewer.render(
              optionalContentConfig: optionalContentConfig,
              pdfDocument: _LayerDocument(viewerDocument),
            );
          }),
        );
      }
    }, onError: (Object _) {}));

    unawaited(_initializePageLabels(pdfDocument));
    unawaited(_initializeMetadata(pdfDocument));
  }

  /// The document properties used to create the scripting sandbox.
  Future<Map<String, Object?>?> _scriptingDocProperties(
    ScriptingDocument document,
  ) async {
    final pdfDocument = this.pdfDocument;
    if (documentInfo == null) {
      // It should be *extremely* rare for metadata to not have been resolved
      // when this code runs, but ensure that we handle that case here.
      final completer = Completer<void>();
      eventBus.internalOn(
        'metadataloaded',
        (_) => completer.complete(),
        once: true,
      );
      await completer.future;
      if (!identical(pdfDocument, this.pdfDocument)) {
        return null; // The document was closed while the metadata resolved.
      }
    }
    if (_contentLength == null && !_documentLoaded) {
      // Always waiting for the entire PDF document to be loaded will, most
      // likely, delay sandbox-creation too much in the general case for all
      // PDF documents which are not provided as binary data to the API.
      // Hence we'll simply have to trust that the `contentLength` (as provided
      // by the server), when it exists, is accurate enough here.
      final completer = Completer<void>();
      eventBus.internalOn(
        'documentloaded',
        (_) => completer.complete(),
        once: true,
      );
      await completer.future;
      if (!identical(pdfDocument, this.pdfDocument)) {
        return null; // The document was closed while the downloadInfo resolved.
      }
    }

    return <String, Object?>{
      ...?documentInfo,
      'baseURL': baseUrl,
      'filesize': _contentLength,
      'filename': _docFilename,
      'metadata': metadata?.getRaw(),
      'authors': metadata?.get('dc:creator'),
      'numPages': pagesCount,
      'URL': url,
    };
  }

  Future<void> _initializeAutoPrint(
    PDFDocumentProxy pdfDocument,
    Future<ViewerOpenAction?> openActionPromise,
  ) async {
    final openAction = await openActionPromise;
    final jsActions = pdfViewer.enableScripting
        ? null
        : await documentApi.getJSActions(pdfDocument);

    if (!identical(pdfDocument, this.pdfDocument)) {
      return; // The document was closed while the auto print data resolved.
    }
    var triggerAutoPrint = openAction?.action == 'Print';

    if (jsActions != null) {
      _consoleWarn('Warning: JavaScript support is not enabled');

      // Hack to support auto printing.
      for (final MapEntry(key: name, value: actions) in jsActions.entries) {
        if (triggerAutoPrint) {
          break;
        }
        switch (name) {
          case 'WillClose':
          case 'WillSave':
          case 'DidSave':
          case 'WillPrint':
          case 'DidPrint':
            continue;
        }
        triggerAutoPrint = actions.any(autoPrintRegExp.hasMatch);
      }
    }

    if (triggerAutoPrint) {
      await triggerPrinting();
    }
  }

  Future<void> _initializeMetadata(PDFDocumentProxy pdfDocument) async {
    final ViewerDocumentMetadata(
      :info,
      :metadata,
      :contentDispositionFilename,
      :contentLength,
      :hasStructTree,
    ) = await documentApi.getMetadata(pdfDocument);

    if (!identical(pdfDocument, this.pdfDocument)) {
      return; // The document was closed while the metadata resolved.
    }
    externalServices.reportTelemetry(<String, dynamic>{
      'type': 'taggedPDF',
      'data': hasStructTree,
    });
    documentInfo = info;
    this.metadata = metadata;
    _contentDispositionFilename ??= contentDispositionFilename;
    _contentLength ??= contentLength; // See `getDownloadInfo`-call above.

    String describe(Object? xmp, Object? fallback) {
      final value = xmp is String && xmp.isNotEmpty
          ? xmp
          : (fallback is String && fallback.isNotEmpty ? fallback : '-');
      return value.trim();
    }

    // Provides some basic debug information
    web.console.log(
      'PDF ${pdfDocument.fingerprints.firstOrNull} [${info['PDFFormatVersion']} '
              '${describe(metadata?.get('pdf:producer'), info['Producer'])} / '
              '${describe(metadata?.get('xmp:creatortool'), info['Creator'])}'
              '] (PDF.js: $pdfjsDartVersion [?])'
          .toJS,
    );
    final pdfTitle = _docTitle;

    if (pdfTitle != null && pdfTitle.isNotEmpty) {
      setTitle('$pdfTitle - ${_contentDispositionFilename ?? _title}');
    } else if (_contentDispositionFilename != null) {
      setTitle(_contentDispositionFilename);
    }

    if (info['IsXFAPresent'] == true &&
        info['IsAcroFormPresent'] != true &&
        !pdfDocument.isPureXfa) {
      if (AppOptions.get('enableXfa') == true) {
        _consoleWarn('Warning: XFA Foreground documents are not supported');
      } else {
        _consoleWarn('Warning: XFA support is not enabled');
      }
    } else if ((info['IsAcroFormPresent'] == true ||
            info['IsXFAPresent'] == true) &&
        !pdfViewer.renderForms) {
      _consoleWarn('Warning: Interactive form support is not enabled');
    }

    if (info['IsSignaturesPresent'] == true) {
      _consoleWarn('Warning: Digital signatures validation is not supported');
    }

    eventBus.dispatch('metadataloaded', <String, Object?>{'source': this});
  }

  Future<void> _initializePageLabels(PDFDocumentProxy pdfDocument) async {
    final labels = await documentApi.getPageLabels(pdfDocument);

    if (!identical(pdfDocument, this.pdfDocument)) {
      return; // The document was closed while the page labels resolved.
    }
    if (labels == null || AppOptions.get('disablePageLabels') == true) {
      return;
    }
    final numLabels = labels.length;
    // Ignore page labels that correspond to standard page numbering,
    // or page labels that are all empty.
    var standardLabels = 0, emptyLabels = 0;
    for (var i = 0; i < numLabels; i++) {
      final label = labels[i];
      if (label == '${i + 1}') {
        standardLabels++;
      } else if (label.isEmpty) {
        emptyLabels++;
      } else {
        break;
      }
    }
    if (standardLabels >= numLabels || emptyLabels >= numLabels) {
      return;
    }

    pdfViewer.setPageLabels(labels);
    pdfThumbnailViewer?.setPageLabels(labels);

    // Changing toolbar page display to use labels and we need to set
    // the label of the current page.
    toolbar?.setPagesCount(numLabels, true);
    toolbar?.setPageNumber(
      pdfViewer.currentPageNumber,
      pdfViewer.currentPageLabel,
    );
  }

  void _initializePdfHistory({
    required String fingerprint,
    required int viewOnLoad,
    List<dynamic>? initialDest,
  }) {
    final pdfHistory = this.pdfHistory;
    if (pdfHistory == null) {
      return;
    }
    pdfHistory.initialize(
      fingerprint: fingerprint,
      resetHistory: viewOnLoad == ViewOnLoad.initial,
      updateUrl: AppOptions.get('historyUpdateUrl') == true,
    );

    final historyBookmark = pdfHistory.initialBookmark;
    if (historyBookmark != null) {
      initialBookmark = historyBookmark;

      initialRotation = pdfHistory.initialRotation;
    }

    // Always let the browser history/document hash take precedence.
    if (initialDest != null &&
        initialBookmark == null &&
        viewOnLoad == ViewOnLoad.unknown) {
      initialBookmark = jsonEncode(initialDest);
      // TODO: Re-factor the `PDFHistory` initialization to remove this hack
      // that's currently necessary to prevent weird initial history state.
      pdfHistory.push(explicitDest: initialDest, pageNumber: null);
    }
  }

  bool _hasChanges() =>
      (pdfDocument?.annotationStorage.size ?? 0) > 0 ||
      (pdfThumbnailViewer?.hasStructuralChanges() ?? false);

  void _initializeAnnotationStorageCallbacks(PDFDocumentProxy pdfDocument) {
    if (!identical(pdfDocument, this.pdfDocument)) {
      return;
    }
    final annotationStorage = pdfDocument.annotationStorage;

    annotationStorage.onSetModified = () {
      _annotationStorageModified = true;
    };
    annotationStorage.onResetModified = () {
      _annotationStorageModified = false;
    };
    annotationStorage.onAnnotationEditor = (dynamic typeStr) {
      _hasAnnotationEditors = typeStr != null && typeStr != '';
      setTitle();
    };
  }

  void setInitialView(
    String? storedHash, {
    int? rotation,
    int? sidebarView,
    int? scrollMode,
    int? spreadMode,
  }) {
    void setRotation(int? angle) {
      if (angle != null && isValidRotation(angle)) {
        pdfViewer.pagesRotation = angle;
      }
    }

    void setViewerModes(int? scroll, int? spread) {
      if (scroll != null && isValidScrollMode(scroll)) {
        pdfViewer.scrollMode = scroll;
      }
      if (spread != null && isValidSpreadMode(spread)) {
        pdfViewer.spreadMode = spread;
      }
    }

    isInitialViewSet = true;
    viewsManager?.setInitialView(sidebarView ?? SidebarView.none);

    setViewerModes(scrollMode, spreadMode);

    final initialBookmark = this.initialBookmark;
    if (initialBookmark != null) {
      setRotation(initialRotation);
      initialRotation = null;

      pdfLinkService.setHash(initialBookmark);
      this.initialBookmark = null;
    } else if (storedHash != null) {
      setRotation(rotation);

      pdfLinkService.setHash(storedHash);
    }

    // Ensure that the correct page number is displayed in the UI,
    // even if the active page didn't change during document load.
    toolbar?.setPageNumber(
      pdfViewer.currentPageNumber,
      pdfViewer.currentPageLabel,
    );
    secondaryToolbar?.setPageNumber(pdfViewer.currentPageNumber);

    if (pdfViewer.currentScaleValue.isEmpty) {
      // Scale was not initialized: invalid bookmark or scale was not specified.
      // Setting the default one.
      pdfViewer.currentScaleValue = defaultScaleValue;
    }
  }

  void _cleanup() {
    final pdfDocument = this.pdfDocument;
    if (pdfDocument == null) {
      return; // run cleanup when document is loaded
    }
    pdfViewer.cleanup();
    pdfThumbnailViewer?.cleanup();

    unawaited(
      pdfDocument
          .cleanup(
            keepLoadedFonts: AppOptions.get('fontExtraProperties') == true,
          )
          .catchError((Object _) {}),
    );
  }

  void forceRendering() {
    pdfRenderingQueue.printing = printService != null;
    pdfRenderingQueue.isThumbnailViewEnabled =
        viewsManager?.visibleView == SidebarView.thumbs;
    pdfRenderingQueue.renderHighestPriority();
  }

  void beforePrint() {
    final pdfDocument = this.pdfDocument;
    _printAnnotationStoragePromise =
        pdfScriptingManager.dispatchWillPrint().catchError((Object _) {
      /* Avoid breaking printing; ignoring errors. */
    }).then<AnnotationStorage?>((_) => pdfDocument?.annotationStorage.print);

    if (printService != null) {
      // There is no way to suppress beforePrint/afterPrint events,
      // but PDFPrintService may generate double events -- this will ignore
      // the second event that will be coming from native window.print().
      return;
    }

    if (!supportsPrinting || !pdfViewer.printingAllowed) {
      unawaited(_otherError('pdfjs-printing-not-supported'));
      return;
    }

    // The beforePrint is a sync method and we need to know layout before
    // returning from this method. Ensure that we can get sizes of the pages.
    if (pdfDocument == null || !pdfViewer.pageViewsReady) {
      unawaited(l10n.get('pdfjs-printing-not-ready').then((msg) {
        web.window.alert(msg ?? '');
      }));
      return;
    }
    final printContainer = appConfig.printContainer;
    if (printContainer == null) {
      return;
    }

    final service = printService = printServiceFactory.createPrintService(
      pdfDocument: PDFDocumentPrintAdapter(
        pdfDocument,
        isPureXfa: pdfDocument.isPureXfa,
        allXfaHtml: pdfDocument.allXfaHtml,
      ),
      pagesOverview: pdfViewer.getPagesOverview(),
      printContainer: printContainer,
      printResolution: _toInt(AppOptions.get('printResolution'), 150),
      printAnnotationStoragePromise: _printAnnotationStoragePromise,
    );
    forceRendering();
    // Disable the editor-indicator during printing (fixes bug 1790552).
    setTitle();

    service.layout();

    if (_hasAnnotationEditors) {
      externalServices.reportTelemetry(<String, dynamic>{
        'type': 'editing',
        'data': <String, dynamic>{'type': 'print'},
      });
    }
  }

  void afterPrint() {
    final printAnnotationStoragePromise = _printAnnotationStoragePromise;
    if (printAnnotationStoragePromise != null) {
      unawaited(printAnnotationStoragePromise.then((_) {
        unawaited(pdfScriptingManager.dispatchDidPrint());
      }));
      _printAnnotationStoragePromise = null;
    }

    final service = printService;
    if (service != null) {
      service.destroy();
      printService = null;

      pdfDocument?.annotationStorage.resetModified();
    }
    forceRendering();
    // Re-enable the editor-indicator after printing (fixes bug 1790552).
    setTitle();
  }

  void rotatePages(int delta) {
    pdfViewer.pagesRotation = (pdfViewer.pagesRotation + delta) % 360;
    // Note that the thumbnail viewer is updated, and rendering is triggered,
    // in the 'rotationchanging' event handler.
  }

  void requestPresentationMode() {
    unawaited(pdfPresentationMode?.request());
  }

  Future<void> triggerPrinting() async {
    if (supportsPrinting && (await _printPermissionPromise ?? false)) {
      web.window.print();
    }
  }

  void bindEvents() {
    if (_eventBusAbortController != null) {
      return;
    }
    final ac = _eventBusAbortController = web.AbortController();
    final signal = ac.signal;

    void on(String name, EventBusListener listener) =>
        eventBus.internalOn(name, listener, signal: signal);

    on('resize', (_) => _onResize());
    on('hashchange', _onHashchange);
    on('beforeprint', (_) => beforePrint());
    on('afterprint', (_) => afterPrint());
    on('pagerender', _onPageRender);
    on('pagerendered', _onPageRendered);
    on('updateviewarea', _onUpdateViewarea);
    on('pagechanging', _onPageChanging);
    on('scalechanging', _onScaleChanging);
    on('rotationchanging', _onRotationChanging);
    on('sidebarviewchanged', _onSidebarViewChanged);
    on('pagemode', _onPageMode);
    on('namedaction', _onNamedAction);
    on('presentationmodechanged', (evt) {
      pdfViewer.presentationModeState =
          _intValue(evt, 'state') ?? PresentationModeState.unknown;
    });
    on('presentationmode', (_) => requestPresentationMode());
    on('switchannotationeditormode', _onSwitchAnnotationEditorMode);
    on('print', (_) => unawaited(triggerPrinting()));
    on('download', (_) => unawaited(downloadOrSave()));
    on('firstpage', (_) => page = 1);
    on('lastpage', (_) => page = pagesCount);
    on('nextpage', (_) => pdfViewer.nextPage());
    on('previouspage', (_) => pdfViewer.previousPage());
    on('zoomin', (_) => zoomIn());
    on('zoomout', (_) => zoomOut());
    on('zoomreset', (_) => zoomReset());
    on('pagenumberchanged', _onPageNumberChanged);
    on('scalechanged', (evt) {
      final value = _value(evt, 'value');
      if (value != null) pdfViewer.currentScaleValue = '$value';
    });
    on('rotatecw', (_) => rotatePages(90));
    on('rotateccw', (_) => rotatePages(-90));
    on('optionalcontentconfig', (evt) {
      final promise = _value(evt, 'promise');
      if (promise is Future<OptionalContentConfig?>) {
        pdfViewer.optionalContentConfigPromise = promise;
      }
    });
    on('switchscrollmode', (evt) {
      final mode = _intValue(evt, 'mode');
      if (mode != null) pdfViewer.scrollMode = mode;
    });
    on('scrollmodechanged', (evt) => _onViewerModesChanged('scrollMode', evt));
    on('switchspreadmode', (evt) {
      final mode = _intValue(evt, 'mode');
      if (mode != null) pdfViewer.spreadMode = mode;
    });
    on('spreadmodechanged', (evt) => _onViewerModesChanged('spreadMode', evt));
    on('imagealttextsettings', (_) {
      unawaited(imageAltTextSettings?.open(
        enableGuessAltText: AppOptions.get('enableGuessAltText') == true,
        enableNewAltTextWhenAddingImage:
            AppOptions.get('enableNewAltTextWhenAddingImage') == true,
      ));
    });
    on('documentproperties', (_) => unawaited(pdfDocumentProperties?.open()));
    on('findfromurlhash', _onFindFromUrlHash);
    on('updatefindmatchescount', _onUpdateFindMatchesCount);
    on('updatefindcontrolstate', _onUpdateFindControlState);

    on('fileinputchange', _onFileInputChange);
    on('openfile', (_) => _openFileInput?.click());
    on('pagesedited', onPagesEdited);
    on('saveextractedpages', (evt) => unawaited(onSavePages(evt)));
    on('saveandload', (evt) => unawaited(onSaveAndLoad(evt)));
  }

  void bindWindowEvents() {
    if (_windowAbortController != null) {
      return;
    }
    final controller = _windowAbortController = web.AbortController();
    final signal = controller.signal;
    final mainContainer = appConfig.mainContainer;
    final window = web.window;

    void listen(
      web.EventTarget target,
      String type,
      void Function(web.Event event) listener, {
      bool? passive,
      web.AbortSignal? abortSignal,
    }) {
      target.addEventListener(
        type,
        listener.toJS,
        web.AddEventListenerOptions(
          passive: passive ?? false,
          signal: abortSignal ?? signal,
        ),
      );
    }

    _touchManager = TouchManager(
      // Upstream listens on `window`; the root element receives the same
      // (bubbling) touch events.
      container: web.document.documentElement!,
      isPinchingDisabled: () => pdfViewer.isInPresentationMode,
      isPinchingStopped: () => overlayManager.active != null,
      onPinching: touchPinchCallback,
      onPinchEnd: touchPinchEndCallback,
    );

    void addWindowResolutionChange([web.Event? evt]) {
      if (signal.aborted) return;
      if (evt != null) {
        pdfViewer.refresh();
      }
      final mediaQueryList = window.matchMedia(
        '(resolution: ${OutputScale.pixelRatio}dppx)',
      );
      mediaQueryList.addEventListener(
        'change',
        ((web.Event event) => addWindowResolutionChange(event)).toJS,
        web.AddEventListenerOptions(once: true, signal: signal),
      );
    }

    addWindowResolutionChange();

    listen(window, 'wheel', (evt) => _onWheel(evt as web.WheelEvent),
        passive: false);
    listen(window, 'click', _onClick);
    listen(window, 'keydown', (evt) => _onKeyDown(evt as web.KeyboardEvent));
    listen(window, 'keyup', (evt) => _onKeyUp(evt as web.KeyboardEvent));
    listen(
      window,
      'resize',
      (_) => eventBus.dispatch('resize', <String, Object?>{'source': window}),
    );
    listen(window, 'hashchange', (_) {
      final hash = web.document.location?.hash ?? '';
      eventBus.dispatch('hashchange', <String, Object?>{
        'source': window,
        'hash': hash.isEmpty ? '' : hash.substring(1),
      });
    });
    listen(
      window,
      'beforeprint',
      (_) =>
          eventBus.dispatch('beforeprint', <String, Object?>{'source': window}),
    );
    listen(
      window,
      'afterprint',
      (_) =>
          eventBus.dispatch('afterprint', <String, Object?>{'source': window}),
    );
    listen(window, 'updatefromsandbox', (evt) {
      eventBus.dispatch('updatefromsandbox', <String, Object?>{
        'source': window,
        'detail': (evt as web.CustomEvent).detail.dartify(),
      });
    });
    listen(window, 'beforeunload', (evt) {
      _onBeforeUnload(evt as web.BeforeUnloadEvent);
    });

    if (!(web.document.documentElement! as JSObject).has('onscrollend')) {
      return;
    }
    // Using the values lastScrollTop and lastScrollLeft is a workaround to
    // https://bugzilla.mozilla.org/show_bug.cgi?id=1881974.
    // TODO: remove them once the bug is fixed.
    _lastScrollTop = mainContainer.scrollTop.round();
    _lastScrollLeft = mainContainer.scrollLeft.round();

    Timer? scrollendTimeout;
    web.AbortController? scrollAbortController;
    void scrollend([web.Event? _]) {
      _lastScrollTop = mainContainer.scrollTop.round();
      _lastScrollLeft = mainContainer.scrollLeft.round();
      scrollendTimeout?.cancel();
      if (_isScrolling) {
        scrollAbortController?.abort();
        scrollAbortController = null;
        _isScrolling = false;
      }
    }

    void scroll(web.Event _) {
      if (_isCtrlKeyDown) {
        return;
      }
      if (_lastScrollTop == mainContainer.scrollTop.round() &&
          _lastScrollLeft == mainContainer.scrollLeft.round()) {
        return;
      }

      if (!_isScrolling) {
        final scrollController = scrollAbortController = web.AbortController();
        final abortSignal = web.AbortSignal.any(
          <web.AbortSignal>[scrollController.signal, signal].toJS,
        );

        listen(mainContainer, 'scrollend', scrollend, abortSignal: abortSignal);
        listen(mainContainer, 'blur', scrollend, abortSignal: abortSignal);
        _isScrolling = true;
      }
      scrollendTimeout?.cancel();
      // Why 100 ? Because of:
      // https://developer.chrome.com/blog/scrollend-a-new-javascript-event
      // Maybe we could find a better value... ideally the `scrollend` event
      // should be correctly fired.
      scrollendTimeout = Timer(const Duration(milliseconds: 100), scrollend);
    }

    listen(mainContainer, 'scroll', scroll, passive: true);
  }

  void unbindEvents() {
    _eventBusAbortController?.abort();
    _eventBusAbortController = null;
  }

  void unbindWindowEvents() {
    _windowAbortController?.abort();
    _windowAbortController = null;
    _touchManager?.destroy();
    _touchManager = null;
  }

  /// Tears the application down (upstream: used by the integration tests).
  Future<void> testingClose() async {
    unbindEvents();
    unbindWindowEvents();

    _globalAbortController?.abort();
    _globalAbortController = null;
    if (identical(AppOptions.eventDispatcher, _appOptionsListener)) {
      AppOptions.eventDispatcher = null;
    }

    findBar?.close();
    uninstallPrintInterception();

    await Future.wait<void>([
      l10n.destroy().catchError((Object _) {}),
      close(),
    ]);
  }

  void onPagesEdited(Object? data) {
    final mapper = _value(data, 'pagesMapper');
    final pageNumbers = _value(data, 'pageNumbers');
    pdfViewer.onPagesEdited(
      data is PagesEditedEvent
          ? data
          : PagesEditedEvent(
              type: _value(data, 'type') as String? ?? '',
              pagesMapper: mapper is ViewerPagesMapper ? mapper : null,
              hasBeenCut: _boolValue(data, 'hasBeenCut'),
              pageNumbers: pageNumbers is List
                  ? pageNumbers.whereType<int>().toList()
                  : const <int>[],
            ),
    );
  }

  /// The pages to extract, from a `saveextractedpages`/`saveandload` event.
  static List<PageInfo>? _extractParams(Object? data) {
    final params = _value(data, 'data');
    if (params is List<PageInfo>) return params;
    if (params is PageInfo) return <PageInfo>[params];
    final pageNumbers = _value(data, 'pageNumbers');
    if (pageNumbers is List && pageNumbers.isNotEmpty) {
      return <PageInfo>[
        PageInfo(
          includePages: <Object>[
            for (final pageNumber in pageNumbers.whereType<int>())
              pageNumber - 1,
          ],
        ),
      ];
    }
    return null;
  }

  Future<void> onSavePages(Object? data) async {
    final pdfDocument = this.pdfDocument;
    final extractParams = _extractParams(data);
    if (pdfDocument == null || extractParams == null) {
      return;
    }
    final modifiedPdfBytes = await pdfDocument.extractPages(extractParams);
    if (modifiedPdfBytes == null) {
      _consoleError(
        'Something wrong happened when saving the edited PDF.\n'
        'Please file a bug.',
      );
      return;
    }
    downloadManager.download(modifiedPdfBytes, _downloadUrl, _docFilename);
  }

  Future<void> onSaveAndLoad(Object? data) async {
    final pdfDocument = this.pdfDocument;
    final extractParams = _extractParams(data);
    if (pdfDocument == null || extractParams == null) {
      return;
    }
    final modifiedPdfBytes = await pdfDocument.extractPages(extractParams);
    if (modifiedPdfBytes == null) {
      _consoleError(
        'Something wrong happened when saving the edited PDF.\n'
        'Please file a bug.',
      );
      return;
    }
    await open(data: modifiedPdfBytes, filename: _docFilename);
  }

  int _accumulateTicks(double ticks, {bool isTouch = false}) {
    var unused = isTouch ? _touchUnusedTicks : _wheelUnusedTicks;
    // If the direction changed, reset the accumulated ticks.
    if ((unused > 0 && ticks < 0) || (unused < 0 && ticks > 0)) {
      unused = 0;
    }
    unused += ticks;
    final wholeTicks = unused.truncate();
    unused -= wholeTicks;
    if (isTouch) {
      _touchUnusedTicks = unused;
    } else {
      _wheelUnusedTicks = unused;
    }
    return wholeTicks;
  }

  double _accumulateFactor(
    double previousScale,
    double factor, {
    bool isTouch = false,
  }) {
    if (factor == 1) {
      return 1;
    }
    var unused = isTouch ? _touchUnusedFactor : _wheelUnusedFactor;
    // If the direction changed, reset the accumulated factor.
    if ((unused > 1 && factor < 1) || (unused < 1 && factor > 1)) {
      unused = 1;
    }

    final newFactor =
        (previousScale * factor * unused * 100).floor() / (100 * previousScale);
    unused = factor / newFactor;
    if (isTouch) {
      _touchUnusedFactor = unused;
    } else {
      _wheelUnusedFactor = unused;
    }
    return newFactor;
  }

  /// Should be called *after* all pages have loaded, or if an error occurred,
  /// to unblock the "load" event; see https://bugzilla.mozilla.org/show_bug.cgi?id=1618553
  ///
  /// `document.blockUnblockOnload` only exists in Firefox, hence this only
  /// ensures that the method is only ever run once.
  void _unblockDocumentLoadEvent() {
    if (_documentLoadEventUnblocked) return;
    _documentLoadEventUnblocked = true;
    final document = web.document as JSObject;
    if (document.has('blockUnblockOnload')) {
      document.callMethod('blockUnblockOnload'.toJS, false.toJS);
    }
  }

  /// Used together with the integration-tests, to enable awaiting full
  /// initialization of the scripting/sandbox.
  bool get scriptingReady => pdfScriptingManager.ready;

  // -------------------------------------------------------------------------
  // Event handlers (the `onXxx` functions of `web/app.js`).
  // -------------------------------------------------------------------------

  void _onFileInputChange(Object? evt) {
    if (pdfViewer.isInPresentationMode) {
      return; // Opening a new PDF file isn't supported in Presentation Mode.
    }
    // Either an `<input type="file">` or a `DataTransfer`: both have `files`.
    final fileInput = _value(evt, 'fileInput');
    if (fileInput is! JSObject) return;
    final files = fileInput.getProperty<web.FileList?>('files'.toJS);
    final file = files == null || files.length == 0 ? null : files.item(0);
    if (file == null) return;

    unawaited(
      open(
        url: web.URL.createObjectURL(file),
        originalUrl: Uri.encodeComponent(file.name),
      ).catchError((Object _) {}),
    );
  }

  void _onPageRender(Object? evt) {
    // If the page is (the most) visible when it starts rendering,
    // ensure that the page number input loading indicator is displayed.
    if (_intValue(evt, 'pageNumber') == page) {
      toolbar?.updateLoadingIndicatorState(true);
    }
  }

  void _onPageRendered(Object? evt) {
    final pageNumber = _intValue(evt, 'pageNumber');
    if (pageNumber == null) return;
    // If the page is still visible when it has finished rendering,
    // ensure that the page number input loading indicator is hidden.
    if (pageNumber == page) {
      toolbar?.updateLoadingIndicatorState(false);
    }

    // Use the rendered page to set the corresponding thumbnail image.
    if (!_boolValue(evt, 'isDetailView') &&
        viewsManager?.visibleView == SidebarView.thumbs) {
      final pageView = pdfViewer.getPageView(pageNumber - 1);
      if (pageView != null) {
        _setThumbnailImage(pageView);
      }
    }

    final error = _value(evt, 'error');
    if (error != null) {
      unawaited(_otherError('pdfjs-rendering-error', <String, Object?>{
        'message': '$error',
      }));
    }
  }

  void _onPageMode(Object? evt) {
    // Handle the 'pagemode' hash parameter, see also `PDFLinkService_setHash`.
    final mode = _value(evt, 'mode');
    final int view;
    switch (mode) {
      case 'thumbs':
        view = SidebarView.thumbs;
      case 'bookmarks':
      case 'outline': // non-standard
        view = SidebarView.outline;
      case 'attachments': // non-standard
        view = SidebarView.attachments;
      case 'layers': // non-standard
        view = SidebarView.layers;
      case 'none':
        view = SidebarView.none;
      default:
        _consoleError('Invalid "pagemode" hash parameter: $mode');
        return;
    }
    viewsManager?.switchView(view, forceOpen: true);
  }

  void _onNamedAction(Object? evt) {
    // Processing a couple of named actions that might be useful, see also
    // `PDFLinkService.executeNamedAction`.
    switch (_value(evt, 'action')) {
      case 'GoToPage':
        appConfig.toolbar?.pageNumber.select();

      case 'Find':
        if (!supportsIntegratedFind) {
          findBar?.toggle();
        }

      case 'Print':
        unawaited(triggerPrinting());

      case 'SaveAs':
        unawaited(downloadOrSave());
    }
  }

  void _onSwitchAnnotationEditorMode(Object? evt) {
    final mode = _intValue(evt, 'mode');
    if (mode == null ||
        pdfViewer.annotationEditorMode == AnnotationEditorType.disable) {
      return; // The AnnotationEditor is not enabled.
    }
    pdfViewer.setAnnotationEditorMode(
      mode,
      editId: _value(evt, 'editId') as String?,
      isFromKeyboard: _boolValue(evt, 'isFromKeyboard'),
      mustEnterInEditMode: _boolValue(evt, 'mustEnterInEditMode'),
      editComment: _boolValue(evt, 'editComment'),
    );
  }

  void _onSidebarViewChanged(Object? evt) {
    final view = _intValue(evt, 'view');
    pdfRenderingQueue.isThumbnailViewEnabled = view == SidebarView.thumbs;

    if (isInitialViewSet) {
      // Only update the storage when the document has been loaded *and*
      // rendered.
      unawaited(store?.set('sidebarView', view).catchError((Object _) {
        // Unable to write to storage.
      }));
    }
  }

  void _onUpdateViewarea(Object? evt) {
    final location = _value(evt, 'location');
    if (location is! Map) return;
    if (isInitialViewSet) {
      // Only update the storage when the document has been loaded *and*
      // rendered.
      unawaited(store?.setMultiple(<String, Object?>{
        'page': location['pageNumber'],
        'zoom': location['scale'],
        'scrollLeft': location['left'],
        'scrollTop': location['top'],
        'rotation': location['rotation'],
      }).catchError((Object _) {
        // Unable to write to storage.
      }));
    }
    final secondaryToolbar = _appConfig?.secondaryToolbar;
    final pdfOpenParams = location['pdfOpenParams'];
    if (secondaryToolbar != null && pdfOpenParams is String) {
      secondaryToolbar.viewBookmarkButton.href =
          pdfLinkService.getAnchorUrl(pdfOpenParams);
    }
  }

  void _onViewerModesChanged(String name, Object? evt) {
    if (isInitialViewSet && !pdfViewer.isInPresentationMode) {
      // Only update the storage when the document has been loaded *and*
      // rendered.
      unawaited(store?.set(name, _intValue(evt, 'mode')).catchError(
        (Object _) {
          // Unable to write to storage.
        },
      ));
    }
  }

  void _onResize() {
    if (pdfRenderingQueue.printing && web.window.matchMedia('print').matches) {
      // Work-around issue 15324 by ignoring "resize" events during printing.
      return;
    }

    if (pdfDocument == null) {
      return;
    }
    final currentScaleValue = pdfViewer.currentScaleValue;
    if (currentScaleValue == 'auto' ||
        currentScaleValue == 'page-fit' ||
        currentScaleValue == 'page-width') {
      // Note: the scale is constant for 'page-actual'.
      pdfViewer.currentScaleValue = currentScaleValue;
    }
    pdfViewer.update();
  }

  void _onHashchange(Object? evt) {
    final hash = _value(evt, 'hash');
    if (hash is! String || hash.isEmpty) {
      return;
    }
    if (!isInitialViewSet) {
      initialBookmark = hash;
    } else if (!(pdfHistory?.popStateInProgress ?? false)) {
      pdfLinkService.setHash(hash);
    }
  }

  void _onPageNumberChanged(Object? evt) {
    final value = '${_value(evt, 'value') ?? ''}';
    // Note that for `<input type="number">` HTML elements, an empty string will
    // be returned for non-number inputs; hence we simply do nothing in that
    // case.
    if (value.isNotEmpty) {
      pdfLinkService.goToPage(value);
    }

    // Ensure that the page number input displays the correct value, even if the
    // value entered by the user was invalid (e.g. a floating point number).
    if (value != '${pdfViewer.currentPageNumber}' &&
        value != pdfViewer.currentPageLabel) {
      toolbar?.setPageNumber(
        pdfViewer.currentPageNumber,
        pdfViewer.currentPageLabel,
      );
    }
  }

  void _onFindFromUrlHash(Object? evt) {
    eventBus.dispatch('find', <String, Object?>{
      'source': _value(evt, 'source'),
      'type': '',
      'query': _value(evt, 'query'),
      'caseSensitive': false,
      'entireWord': false,
      'highlightAll': true,
      'findPrevious': false,
      'matchDiacritics': true,
    });
  }

  void _onUpdateFindMatchesCount(Object? evt) {
    final matchesCount = _value(evt, 'matchesCount');
    if (supportsIntegratedFind) {
      externalServices.updateFindMatchesCount(
        matchesCount is Map
            ? Map<String, dynamic>.from(matchesCount)
            : <String, dynamic>{},
      );
    } else {
      findBar?.updateResultsCount(matchesCount);
    }
  }

  void _onUpdateFindControlState(Object? evt) {
    final state = _value(evt, 'state');
    final previous = _boolValue(evt, 'previous');
    final matchesCount = _value(evt, 'matchesCount');
    if (supportsIntegratedFind) {
      externalServices.updateFindControlState(<String, dynamic>{
        'result': state,
        'findPrevious': previous,
        'entireWord': _value(evt, 'entireWord'),
        'matchesCount': matchesCount,
        'rawQuery': _value(evt, 'rawQuery'),
      });
    } else {
      findBar?.updateUIState(
        state is FindState ? state : null,
        previous,
        matchesCount,
      );
    }
  }

  void _onScaleChanging(Object? evt) {
    final scale = _value(evt, 'scale');
    toolbar?.setPageScale(
      _value(evt, 'presetValue') as String?,
      scale is num ? scale.toDouble() : defaultScale,
    );

    pdfViewer.update();
  }

  void _onRotationChanging(Object? evt) {
    final pagesRotation = _intValue(evt, 'pagesRotation');
    if (pdfThumbnailViewer != null && pagesRotation != null) {
      pdfThumbnailViewer!.pagesRotation = pagesRotation;
    }

    forceRendering();
    // Ensure that the active page doesn't change during rotation.
    final pageNumber = _intValue(evt, 'pageNumber');
    if (pageNumber != null) pdfViewer.currentPageNumber = pageNumber;
  }

  void _onPageChanging(Object? evt) {
    final pageNumber = _intValue(evt, 'pageNumber');
    if (pageNumber == null) return;
    final pageLabel = _value(evt, 'pageLabel') as String?;
    toolbar?.setPageNumber(pageNumber, pageLabel);
    secondaryToolbar?.setPageNumber(pageNumber);

    if (viewsManager?.visibleView == SidebarView.thumbs) {
      pdfThumbnailViewer?.scrollThumbnailIntoView(pageNumber);
    }

    // Show/hide the loading indicator in the page number input element.
    final currentPage = pdfViewer.getPageView(pageNumber - 1);
    toolbar?.updateLoadingIndicatorState(
      currentPage?.renderingState == RenderingState.running,
    );
  }

  void _onWheel(web.WheelEvent evt) {
    if (pdfViewer.isInPresentationMode) {
      return;
    }

    // Pinch-to-zoom on a trackpad maps to a wheel event with ctrlKey set to
    // true
    // https://developer.mozilla.org/en-US/docs/Web/API/WheelEvent#browser_compatibility
    // Hence if ctrlKey is true but ctrl key hasn't been pressed then we can
    // infer that we have a pinch-to-zoom.
    // But the ctrlKey could have been pressed outside of the browser window,
    // hence we try to do some magic to guess if the scaleFactor is likely
    // coming from a pinch-to-zoom or not.

    // It is important that we query deltaMode before delta{X,Y}, so that
    // Firefox doesn't switch to DOM_DELTA_PIXEL mode for compat with other
    // browsers, see https://bugzilla.mozilla.org/show_bug.cgi?id=1392460.
    final deltaMode = evt.deltaMode;

    // The following formula is a bit strange but it comes from:
    // https://searchfox.org/mozilla-central/rev/d62c4c4d5547064487006a1506287da394b64724/widget/InputData.cpp#618-626
    var scaleFactor = math.exp(-evt.deltaY / 100);

    final isPinchToZoom = evt.ctrlKey &&
        !_isCtrlKeyDown &&
        deltaMode == web.WheelEvent.DOM_DELTA_PIXEL &&
        evt.deltaX == 0 &&
        (scaleFactor - 1).abs() < 0.05 &&
        evt.deltaZ == 0;
    final origin = <num>[evt.exactClientX, evt.exactClientY];

    if (isPinchToZoom ||
        (evt.ctrlKey && supportsMouseWheelZoomCtrlKey) ||
        (evt.metaKey && supportsMouseWheelZoomMetaKey)) {
      // Only zoom the pages, not the entire viewer.
      evt.preventDefault();
      // NOTE: this check must be placed *after* preventDefault.
      if (_isScrolling ||
          web.document.visibilityState == 'hidden' ||
          overlayManager.active != null) {
        return;
      }

      if (isPinchToZoom && supportsPinchToZoom) {
        scaleFactor = _accumulateFactor(pdfViewer.currentScale, scaleFactor);
        updateZoom(scaleFactor: scaleFactor, origin: origin);
      } else {
        final delta = normalizeWheelEventDirection(evt);

        var ticks = 0;
        if (deltaMode == web.WheelEvent.DOM_DELTA_LINE ||
            deltaMode == web.WheelEvent.DOM_DELTA_PAGE) {
          // For line-based devices, use one tick per event, because different
          // OSs have different defaults for the number lines. But we generally
          // want one "clicky" roll of the wheel (which produces one event) to
          // adjust the zoom by one step.
          //
          // If we're getting fractional lines (I can't think of a scenario
          // this might actually happen), be safe and use the accumulator.
          ticks =
              delta.abs() >= 1 ? delta.sign.toInt() : _accumulateTicks(delta);
        } else {
          // pixel-based devices
          const pixelsPerLineScale = 30;
          ticks = _accumulateTicks(delta / pixelsPerLineScale);
        }

        updateZoom(steps: ticks, origin: origin);
      }
    }
  }

  void _closeSecondaryToolbar(web.Event evt) {
    final secondaryToolbar = this.secondaryToolbar;
    if (secondaryToolbar == null || !secondaryToolbar.isOpen) {
      return;
    }
    final target = evt.target as web.Node?;
    final toolbarConfig = appConfig.toolbar;
    final secondaryToolbarConfig = appConfig.secondaryToolbar;
    if (pdfViewer.containsElement(target) ||
        ((toolbarConfig?.container.contains(target) ?? false) &&
            !(secondaryToolbarConfig?.toolbar.contains(target) ?? false) &&
            // TODO: change the `contains` for an equality check when the bug:
            //  https://bugzilla.mozilla.org/show_bug.cgi?id=1921984
            // is fixed.
            !(secondaryToolbarConfig?.toggleButton.contains(target) ??
                false))) {
      secondaryToolbar.close();
    }
  }

  void _closeEditorUndoBar(web.Event evt) {
    final editorUndoBar = this.editorUndoBar;
    if (editorUndoBar == null || !editorUndoBar.isOpen) {
      return;
    }
    if (appConfig.secondaryToolbar?.toolbar.contains(evt.target as web.Node?) ??
        false) {
      editorUndoBar.hide();
    }
  }

  void _onBeforeUnload(web.BeforeUnloadEvent evt) {
    if (_hasChanges()) {
      evt.preventDefault();
      evt.returnValue = '';
    }
  }

  void _onClick(web.Event evt) {
    _closeSecondaryToolbar(evt);
    _closeEditorUndoBar(evt);
  }

  void _onKeyUp(web.KeyboardEvent evt) {
    // evt.ctrlKey is false hence we use evt.key.
    if (evt.key == 'Control') {
      _isCtrlKeyDown = false;
    }
  }

  void _onKeyDown(web.KeyboardEvent evt) {
    _isCtrlKeyDown = evt.key == 'Control';

    final editorUndoBar = this.editorUndoBar;
    if (editorUndoBar != null &&
        editorUndoBar.isOpen &&
        evt.keyCode != 9 &&
        evt.keyCode != 16 &&
        !((evt.keyCode == 13 || evt.keyCode == 32) &&
            getActiveOrFocusedElement() ==
                appConfig.editorUndoBar?.undoButton)) {
      // Hide undo bar on keypress except for Shift, Tab, Shift+Tab.
      // Also avoid hiding if the undo button is triggered.
      editorUndoBar.hide();
    }

    if (overlayManager.active != null) {
      return;
    }
    final isViewerInPresentationMode = pdfViewer.isInPresentationMode;

    var handled = false, ensureViewerFocused = false;
    final cmd = (evt.ctrlKey ? 1 : 0) |
        (evt.altKey ? 2 : 0) |
        (evt.shiftKey ? 4 : 0) |
        (evt.metaKey ? 8 : 0);

    // First, handle the key bindings that are independent whether an input
    // control is selected or not.
    if (cmd == 1 || cmd == 8 || cmd == 5 || cmd == 12) {
      // either CTRL or META key with optional SHIFT.
      switch (evt.keyCode) {
        case 70: // f
          if (!supportsIntegratedFind && !evt.shiftKey) {
            findBar?.open();
            handled = true;
          }
        case 71: // g
          if (!supportsIntegratedFind) {
            final state = findController.state;
            if (state != null) {
              eventBus.dispatch('find', <String, Object?>{
                'source': web.window,
                'type': 'again',
                'query': state.query,
                'caseSensitive': state.caseSensitive,
                'entireWord': state.entireWord,
                'highlightAll': state.highlightAll,
                'matchDiacritics': state.matchDiacritics,
                'findPrevious': cmd == 5 || cmd == 12,
              });
            }
            handled = true;
          }
        case 61: // FF/Mac '='
        case 107: // FF '+' and '='
        case 187: // Chrome '+'
        case 171: // FF with German keyboard
          zoomIn();
          handled = true;
        case 173: // FF/Mac '-'
        case 109: // FF '-'
        case 189: // Chrome '-'
          zoomOut();
          handled = true;
        case 48: // '0'
        case 96: // '0' on Numpad of Swedish keyboard
          if (!isViewerInPresentationMode) {
            // keeping it unhandled (to restore page zoom to 100%)
            Timer.run(() {
              // ... and resetting the scale after browser adjusts its scale
              zoomReset();
            });
            handled = false;
          }

        case 38: // up arrow
          if (isViewerInPresentationMode || page > 1) {
            page = 1;
            handled = true;
            ensureViewerFocused = true;
          }
        case 40: // down arrow
          if (isViewerInPresentationMode || page < pagesCount) {
            page = pagesCount;
            handled = true;
            ensureViewerFocused = true;
          }
      }
    }

    // CTRL or META without shift
    if (cmd == 1 || cmd == 8) {
      switch (evt.keyCode) {
        case 83: // s
          eventBus
              .dispatch('download', <String, Object?>{'source': web.window});
          handled = true;

        case 79: // o
          eventBus
              .dispatch('openfile', <String, Object?>{'source': web.window});
          handled = true;
      }
    }

    // CTRL+ALT or Option+Command
    if (cmd == 3 || cmd == 10) {
      switch (evt.keyCode) {
        case 80: // p
          requestPresentationMode();
          handled = true;
          externalServices.reportTelemetry(<String, dynamic>{
            'type': 'buttons',
            'data': <String, dynamic>{'id': 'presentationModeKeyboard'},
          });
        case 71: // g
          // focuses input#pageNumber field
          final toolbarConfig = appConfig.toolbar;
          if (toolbarConfig != null) {
            toolbarConfig.pageNumber.select();
            handled = true;
          }
      }
    }

    if (handled) {
      if (ensureViewerFocused && !isViewerInPresentationMode) {
        pdfViewer.focus();
      }
      evt.preventDefault();
      return;
    }

    // Some shortcuts should not get handled if a control/input element
    // is selected.
    final curElement = getActiveOrFocusedElement();
    final curElementTagName = curElement?.tagName.toUpperCase();
    if (curElementTagName == 'INPUT' ||
        curElementTagName == 'TEXTAREA' ||
        curElementTagName == 'SELECT' ||
        (curElementTagName == 'BUTTON' && evt.keyCode == /* Space = */ 32) ||
        ((curElement as web.HTMLElement?)?.isContentEditable ?? false)) {
      // Make sure that the secondary toolbar is closed when Escape is pressed.
      if (evt.keyCode != /* Esc = */ 27) {
        return;
      }
    }

    // No control key pressed at all.
    if (cmd == 0) {
      var turnPage = 0, turnOnlyIfPageFit = false;
      switch (evt.keyCode) {
        case 38: // up arrow
        case 33: // pg up
          if (evt.keyCode == 38 && supportsCaretBrowsingMode) {
            moveCaret(isUp: true, select: false);
            handled = true;
            break;
          }
          // vertical scrolling using arrow/pg keys
          if (pdfViewer.isVerticalScrollbarEnabled) {
            turnOnlyIfPageFit = true;
          }
          turnPage = -1;
        case 8: // backspace
          if (!isViewerInPresentationMode) {
            turnOnlyIfPageFit = true;
          }
          turnPage = -1;
        case 37: // left arrow
        case 75: // 'k'
        case 80: // 'p'
          if (evt.keyCode == 37) {
            if (supportsCaretBrowsingMode) {
              return;
            }
            // horizontal scrolling using arrow keys
            if (pdfViewer.isHorizontalScrollbarEnabled) {
              turnOnlyIfPageFit = true;
            }
          }
          turnPage = -1;
        case 27: // esc key
          if (secondaryToolbar?.isOpen ?? false) {
            secondaryToolbar!.close();
            handled = true;
          }
          if (!supportsIntegratedFind && (findBar?.opened ?? false)) {
            findBar!.close();
            handled = true;
          }
        case 40: // down arrow
        case 34: // pg down
          if (evt.keyCode == 40 && supportsCaretBrowsingMode) {
            moveCaret(isUp: false, select: false);
            handled = true;
            break;
          }
          // vertical scrolling using arrow/pg keys
          if (pdfViewer.isVerticalScrollbarEnabled) {
            turnOnlyIfPageFit = true;
          }
          turnPage = 1;
        case 32: // spacebar
          if (!isViewerInPresentationMode) {
            turnOnlyIfPageFit = true;
          }
          turnPage = 1;
        case 39: // right arrow
        case 74: // 'j'
        case 78: // 'n'
          if (evt.keyCode == 39) {
            if (supportsCaretBrowsingMode) {
              return;
            }
            // horizontal scrolling using arrow keys
            if (pdfViewer.isHorizontalScrollbarEnabled) {
              turnOnlyIfPageFit = true;
            }
          }
          turnPage = 1;

        case 36: // home
          if (isViewerInPresentationMode || page > 1) {
            page = 1;
            handled = true;
            ensureViewerFocused = true;
          }
        case 35: // end
          if (isViewerInPresentationMode || page < pagesCount) {
            page = pagesCount;
            handled = true;
            ensureViewerFocused = true;
          }

        case 83: // 's'
          pdfCursorTools?.switchTool(CursorTool.select);
        case 72: // 'h'
          pdfCursorTools?.switchTool(CursorTool.hand);

        case 82: // 'r'
          rotatePages(90);

        case 115: // F4
          viewsManager?.toggle();
      }

      if (turnPage != 0 &&
          (!turnOnlyIfPageFit || pdfViewer.currentScaleValue == 'page-fit')) {
        if (turnPage > 0) {
          pdfViewer.nextPage();
        } else {
          pdfViewer.previousPage();
        }
        handled = true;
      }
    }

    // shift-key
    if (cmd == 4) {
      switch (evt.keyCode) {
        case 32: // spacebar
          if (!isViewerInPresentationMode &&
              pdfViewer.currentScaleValue != 'page-fit') {
            break;
          }
          pdfViewer.previousPage();

          handled = true;

        case 38: // up arrow
          moveCaret(isUp: true, select: true);
          handled = true;
        case 40: // down arrow
          moveCaret(isUp: false, select: true);
          handled = true;
        case 82: // 'r'
          rotatePages(-90);
      }
    }

    if (!handled && !isViewerInPresentationMode) {
      // 33=Page Up  34=Page Down  35=End    36=Home
      // 37=Left     38=Up         39=Right  40=Down
      // 32=Spacebar
      if ((evt.keyCode >= 33 && evt.keyCode <= 40) ||
          (evt.keyCode == 32 && curElementTagName != 'BUTTON')) {
        ensureViewerFocused = true;
      }
    }

    if (ensureViewerFocused && !pdfViewer.containsElement(curElement)) {
      // The page container is not focused, but a page navigation key has been
      // pressed. Change the focus to the viewer container to make sure that
      // navigation by keyboard works as expected.
      pdfViewer.focus();
    }

    if (handled) {
      evt.preventDefault();
    }
  }
}

/// Resolves a resource base URL option against the viewer page.
String? _resolveUrl(Object? value) => value is String && value.isNotEmpty
    ? Uri.base.resolve(value).toString()
    : null;
