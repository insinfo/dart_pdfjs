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

/// Port of `web/pdf_scripting_manager.js`.
///
/// The manager connects the viewer to a scripting sandbox. The sandbox itself
/// is pluggable through [ScriptingBackend] (see `generic_scripting.dart`),
/// since there is no QuickJS/JavaScript sandbox in the Dart port.
///
/// ## Consumer contracts
///
/// * [ScriptingPDFViewer] — implemented by the viewer (`PDFViewer`). Only the
///   members actually used by the manager are required: `currentPageNumber`
///   (get/set), `pagesCount`, `currentScaleValue` (get/set, a `String` such as
///   `'page-fit'` or `'1.5'`), `spreadMode` (get/set, a [SpreadMode] value),
///   `isInPresentationMode`, `isChangingPresentationMode`, `pagesPromise`,
///   `nextPage()`, `previousPage()`, `increaseScale()`, `decreaseScale()` and
///   `getPageView(index)` returning a [ScriptingPageView] (anything exposing
///   `renderingState`, e.g. `PDFPageView`).
/// * [ScriptingDocument] — the document; [PDFDocumentScriptingAdapter] wraps
///   a [PDFDocumentProxy] (its scripting data can be overridden through
///   callbacks, e.g. in tests).
/// * [ScriptingBackend] — what `ExternalServices.createScripting()` must
///   return (e.g. `GenericScripting`).
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:web/web.dart' as web;

import 'event_utils.dart';
import 'external_services.dart';
import 'renderable_view.dart';
import 'ui_utils.dart';

/// The scripting object created by `ExternalServices.createScripting()`.
///
/// Mirrors the (implicit) interface of `GenericScripting` / `FirefoxScripting`
/// in PDF.js.
abstract interface class ScriptingBackend {
  /// Creates the sandbox with the document [data] (`objects`,
  /// `calculationOrder`, `appInfo` and `docInfo`).
  Future<void> createSandbox(Map<String, Object?> data);

  /// Sends [event] (e.g. `{id: 'doc', name: 'Open'}`) to the sandbox.
  Future<void> dispatchEventInSandbox(Map<String, Object?> event);

  /// Destroys the sandbox.
  Future<void> destroySandbox();
}

/// A page view, as far as scripting is concerned.
abstract interface class ScriptingPageView {
  RenderingState get renderingState;
}

/// The viewer, as far as scripting is concerned (implemented by `PDFViewer`).
abstract interface class ScriptingPDFViewer {
  int get currentPageNumber;

  set currentPageNumber(int value);

  int get pagesCount;

  String get currentScaleValue;

  set currentScaleValue(String value);

  int get spreadMode;

  set spreadMode(int value);

  bool get isInPresentationMode;

  bool get isChangingPresentationMode;

  /// Resolved once all the pages are loaded; `null` without a document.
  Future<void>? get pagesPromise;

  void nextPage();

  void previousPage();

  void increaseScale();

  void decreaseScale();

  /// Returns the page view for the zero-based [index], if any.
  ScriptingPageView? getPageView(int index);
}

/// One page, as far as scripting is concerned.
abstract interface class ScriptingPage {
  /// The page JavaScript actions (`PO`/`PC`, ...), or `null`.
  Future<Map<String, List<String>>?> getJSActions();
}

/// The `metadata` part of [ScriptingDocumentMetadata] (see `Metadata` in
/// `src/display/metadata.js`).
abstract interface class ScriptingMetadata {
  /// The raw XMP metadata.
  String getRaw();

  Object? get(String name);
}

/// The result of [ScriptingDocument.getMetadata].
final class ScriptingDocumentMetadata {
  const ScriptingDocumentMetadata({
    required this.info,
    this.metadata,
    this.contentDispositionFilename,
    this.contentLength,
  });

  final Map<String, Object?> info;
  final ScriptingMetadata? metadata;
  final String? contentDispositionFilename;
  final int? contentLength;
}

/// The document, as far as scripting is concerned.
abstract interface class ScriptingDocument {
  int get numPages;

  AnnotationStorage get annotationStorage;

  /// The form field objects, keyed by field name, or `null` without fields.
  Future<Map<String, Object?>?> getFieldObjects();

  Future<bool> hasJSActions();

  Future<List<String>?> getCalculationOrderIds();

  /// The document-level JavaScript actions, or `null`.
  Future<Map<String, List<String>>?> getJSActions();

  Future<ScriptingDocumentMetadata> getMetadata();

  Future<({int length})> getDownloadInfo();

  Future<ScriptingPage> getPage(int pageNumber);
}

typedef FieldObjectsLookup = Future<Map<String, Object?>?> Function();
typedef CalculationOrderLookup = Future<List<String>?> Function();
typedef JSActionsLookup = Future<Map<String, List<String>>?> Function();
typedef PageJSActionsLookup = Future<Map<String, List<String>>?> Function(
  int pageNumber,
);
typedef MetadataLookup = Future<ScriptingDocumentMetadata> Function();
typedef DownloadLengthLookup = Future<int> Function();

/// Adapts a [PDFDocumentProxy] to [ScriptingDocument].
///
/// Every value comes from the corresponding `PDFDocumentProxy` /
/// `PDFPageProxy` method by default; the optional callbacks replace them
/// (e.g. in tests).
final class PDFDocumentScriptingAdapter implements ScriptingDocument {
  PDFDocumentScriptingAdapter(
    this.document, {
    FieldObjectsLookup? fieldObjects,
    Future<bool> Function()? hasJSActions,
    CalculationOrderLookup? calculationOrderIds,
    JSActionsLookup? jsActions,
    PageJSActionsLookup? pageJSActions,
    MetadataLookup? metadata,
    DownloadLengthLookup? downloadLength,
  })  : _fieldObjects = fieldObjects,
        _hasJSActions = hasJSActions,
        _calculationOrderIds = calculationOrderIds,
        _jsActions = jsActions,
        _pageJSActions = pageJSActions,
        _metadata = metadata,
        _downloadLength = downloadLength;

  final PDFDocumentProxy document;
  final FieldObjectsLookup? _fieldObjects;
  final Future<bool> Function()? _hasJSActions;
  final CalculationOrderLookup? _calculationOrderIds;
  final JSActionsLookup? _jsActions;
  final PageJSActionsLookup? _pageJSActions;
  final MetadataLookup? _metadata;
  final DownloadLengthLookup? _downloadLength;

  @override
  int get numPages => document.numPages;

  @override
  AnnotationStorage get annotationStorage => document.annotationStorage;

  @override
  Future<Map<String, Object?>?> getFieldObjects() async {
    final lookup = _fieldObjects;
    return lookup != null ? lookup() : document.getFieldObjects();
  }

  @override
  Future<bool> hasJSActions() {
    final lookup = _hasJSActions;
    return lookup != null ? lookup() : document.hasJSActions();
  }

  @override
  Future<List<String>?> getCalculationOrderIds() {
    final lookup = _calculationOrderIds;
    return lookup != null ? lookup() : document.getCalculationOrderIds();
  }

  @override
  Future<Map<String, List<String>>?> getJSActions() async {
    final lookup = _jsActions;
    return lookup != null
        ? lookup()
        : scriptingJSActions(await document.getJSActions());
  }

  @override
  Future<ScriptingDocumentMetadata> getMetadata() async {
    final lookup = _metadata;
    if (lookup != null) return lookup();
    final result = await document.getMetadata();
    final metadata = result.metadata;
    return ScriptingDocumentMetadata(
      info: Map<String, Object?>.of(result.info),
      metadata: metadata == null ? null : _ScriptingMetadataAdapter(metadata),
      contentDispositionFilename: result.contentDispositionFilename,
      contentLength: result.contentLength,
    );
  }

  @override
  Future<({int length})> getDownloadInfo() async {
    final lookup = _downloadLength;
    return lookup != null
        ? (length: await lookup())
        : document.getDownloadInfo();
  }

  @override
  Future<ScriptingPage> getPage(int pageNumber) async {
    if (pageNumber < 1 || pageNumber > numPages) {
      throw RangeError.range(pageNumber, 1, numPages, 'pageNumber');
    }
    return _AdapterScriptingPage(
      _pageJSActions ??
          (pageNumber) async => scriptingJSActions(
                await (await document.getPage(pageNumber)).getJSActions(),
              ),
      pageNumber,
    );
  }
}

/// Converts the JavaScript actions returned by the display API
/// (`name -> [script, ...]`) to their typed form.
Map<String, List<String>>? scriptingJSActions(Map<String, dynamic>? actions) {
  if (actions == null) return null;
  return <String, List<String>>{
    for (final MapEntry(:key, :value) in actions.entries)
      if (value is List) key: value.map((script) => '$script').toList(),
  };
}

final class _ScriptingMetadataAdapter implements ScriptingMetadata {
  const _ScriptingMetadataAdapter(this.metadata);

  final Metadata metadata;

  @override
  String getRaw() => metadata.getRaw() ?? '';

  @override
  Object? get(String name) => metadata.get(name) as Object?;
}

final class _AdapterScriptingPage implements ScriptingPage {
  _AdapterScriptingPage(this._lookup, this.pageNumber);

  final int pageNumber;
  final PageJSActionsLookup _lookup;

  @override
  Future<Map<String, List<String>>?> getJSActions() => _lookup(pageNumber);
}

/// The function used to lookup the necessary document properties (see
/// `docProperties` in `generic_scripting.dart`). It may return `null`, e.g.
/// when the document was closed in the meantime.
typedef ScriptingDocPropertiesLookup = Future<Map<String, Object?>?> Function(
  ScriptingDocument pdfDocument,
);

/// Connects the viewer, the document and the scripting sandbox.
class PDFScriptingManager {
  /// [eventBus] is the application event bus. [externalServices] is the
  /// factory used when initializing scripting; its `createScripting` method
  /// must return a [ScriptingBackend]. [docProperties] is the function used to
  /// lookup the necessary document properties.
  PDFScriptingManager({
    required EventBus eventBus,
    BaseExternalServices? externalServices,
    ScriptingDocPropertiesLookup? docProperties,
  })  : _eventBus = eventBus,
        _externalServices = externalServices,
        _docProperties = docProperties;

  Completer<void>? _closeCapability;

  Completer<void>? _destroyCapability;

  final ScriptingDocPropertiesLookup? _docProperties;

  web.AbortController? _eventAbortController;

  final EventBus _eventBus;

  final BaseExternalServices? _externalServices;

  ScriptingDocument? _pdfDocument;

  ScriptingPDFViewer? _pdfViewer;

  bool _ready = false;

  ScriptingBackend? _scripting;

  Completer<void>? _willPrintCapability;

  final Set<int> _pageOpenPending = <int>{};

  final Map<int, Future<void>?> _visitedPages = <int, Future<void>?>{};

  void setViewer(ScriptingPDFViewer? pdfViewer) {
    _pdfViewer = pdfViewer;
  }

  Future<void> setDocument(ScriptingDocument? pdfDocument) async {
    if (_pdfDocument != null) {
      await _destroyScripting();
    }
    _pdfDocument = pdfDocument;

    if (pdfDocument == null) {
      return;
    }
    final Map<String, Object?>? objects;
    final List<String>? calculationOrder;
    final Map<String, List<String>>? docActions;
    try {
      (objects, calculationOrder, docActions) = await (
        pdfDocument.getFieldObjects(),
        pdfDocument.getCalculationOrderIds(),
        pdfDocument.getJSActions(),
      ).wait;
    } on ParallelWaitError<
        (Map<String, Object?>?, List<String>?, Map<String, List<String>>?),
        (AsyncError?, AsyncError?, AsyncError?)> catch (e) {
      // Match `Promise.all`, which rejects with the first error.
      final error = e.errors.$1 ?? e.errors.$2 ?? e.errors.$3;
      Error.throwWithStackTrace(error!.error, error.stackTrace);
    }

    if (objects == null && docActions == null) {
      // No FieldObjects or JavaScript actions were found in the document.
      await _destroyScripting();
      return;
    }
    if (!identical(pdfDocument, _pdfDocument)) {
      return; // The document was closed while the data resolved.
    }
    try {
      _scripting = _initScripting();
    } catch (error) {
      web.console.error('setDocument: $error'.toJS);

      await _destroyScripting();
      return;
    }
    final eventBus = _eventBus;

    final eventAbortController = _eventAbortController = web.AbortController();
    final signal = eventAbortController.signal;

    eventBus.internalOn(
      'updatefromsandbox',
      (event) {
        if (event is Map && event['source'] == web.window) {
          final detail = event['detail'];
          if (detail is Map) {
            unawaited(_updateFromSandbox(Map<String, Object?>.from(detail)));
          }
        }
      },
      signal: signal,
    );
    eventBus.internalOn(
      'dispatcheventinsandbox',
      (event) {
        final detail = event is Map ? event['detail'] : null;
        if (detail is Map) {
          unawaited(
            _scripting?.dispatchEventInSandbox(
              Map<String, Object?>.from(detail),
            ),
          );
        }
      },
      signal: signal,
    );

    eventBus.internalOn(
      'pagechanging',
      (event) {
        final pageNumber = _intProperty(event, 'pageNumber');
        final previous = _intProperty(event, 'previous');
        if (pageNumber == previous) {
          return; // The current page didn't change.
        }
        if (previous != null) unawaited(_dispatchPageClose(previous));
        if (pageNumber != null) unawaited(_dispatchPageOpen(pageNumber));
      },
      signal: signal,
    );
    eventBus.internalOn(
      'pagerendered',
      (event) {
        final pageNumber = _intProperty(event, 'pageNumber');
        if (pageNumber == null || !_pageOpenPending.contains(pageNumber)) {
          return; // No pending "PageOpen" event for the newly rendered page.
        }
        if (pageNumber != _pdfViewer?.currentPageNumber) {
          return; // The newly rendered page is no longer the current one.
        }
        unawaited(_dispatchPageOpen(pageNumber));
      },
      signal: signal,
    );
    eventBus.internalOn(
      'pagesdestroy',
      (_) {
        unawaited(() async {
          final currentPageNumber = _pdfViewer?.currentPageNumber;
          if (currentPageNumber != null) {
            await _dispatchPageClose(currentPageNumber);
          }

          await _scripting?.dispatchEventInSandbox(<String, Object?>{
            'id': 'doc',
            'name': 'WillClose',
          });

          final closeCapability = _closeCapability;
          if (closeCapability != null && !closeCapability.isCompleted) {
            closeCapability.complete();
          }
        }());
      },
      signal: signal,
    );

    try {
      final docPropertiesLookup = _docProperties;
      if (docPropertiesLookup == null) {
        throw StateError('No `docProperties` function was provided.');
      }
      final docProperties = await docPropertiesLookup(pdfDocument);
      if (!identical(pdfDocument, _pdfDocument)) {
        return; // The document was closed while the properties resolved.
      }

      final navigator = web.window.navigator;
      await _scripting!.createSandbox(<String, Object?>{
        'objects': objects,
        'calculationOrder': calculationOrder,
        'appInfo': <String, Object?>{
          'platform': navigator.platform,
          'language': navigator.language,
        },
        'docInfo': <String, Object?>{
          ...?docProperties,
          'actions': docActions,
        },
      });

      eventBus.dispatch('sandboxcreated', <String, Object?>{'source': this});
    } catch (error) {
      web.console.error('setDocument: $error'.toJS);

      await _destroyScripting();
      return;
    }

    await _scripting?.dispatchEventInSandbox(<String, Object?>{
      'id': 'doc',
      'name': 'Open',
    });
    final currentPageNumber = _pdfViewer?.currentPageNumber;
    if (currentPageNumber != null) {
      await _dispatchPageOpen(currentPageNumber, initialize: true);
    }

    // Defer this slightly, to ensure that scripting is *fully* initialized.
    scheduleMicrotask(() {
      if (identical(pdfDocument, _pdfDocument)) {
        _ready = true;
      }
    });
  }

  Future<void> dispatchWillSave() async {
    await _scripting?.dispatchEventInSandbox(<String, Object?>{
      'id': 'doc',
      'name': 'WillSave',
    });
  }

  Future<void> dispatchDidSave() async {
    await _scripting?.dispatchEventInSandbox(<String, Object?>{
      'id': 'doc',
      'name': 'DidSave',
    });
  }

  /// Dispatches "WillPrint" and waits for the sandbox to report
  /// `WillPrintFinished`.
  Future<void> dispatchWillPrint() async {
    final scripting = _scripting;
    if (scripting == null) {
      return;
    }
    await _willPrintCapability?.future;
    final capability = _willPrintCapability = Completer<void>();
    // Avoid reporting an unhandled error when scripting is destroyed before
    // the capability is awaited below; the error is still propagated.
    capability.future.ignore();
    try {
      await scripting.dispatchEventInSandbox(<String, Object?>{
        'id': 'doc',
        'name': 'WillPrint',
      });
    } catch (_) {
      if (!capability.isCompleted) capability.complete();
      if (identical(_willPrintCapability, capability)) {
        _willPrintCapability = null;
      }
      rethrow;
    }

    await capability.future;
  }

  Future<void> dispatchDidPrint() async {
    await _scripting?.dispatchEventInSandbox(<String, Object?>{
      'id': 'doc',
      'name': 'DidPrint',
    });
  }

  Future<void>? get destroyPromise => _destroyCapability?.future;

  bool get ready => _ready;

  Future<void> _updateFromSandbox(Map<String, Object?> detail) async {
    final pdfViewer = _pdfViewer;
    if (pdfViewer == null) {
      return;
    }
    // Ignore some events, see below, that don't make sense in PresentationMode.
    final isInPresentationMode =
        pdfViewer.isInPresentationMode || pdfViewer.isChangingPresentationMode;

    final id = detail['id'];
    final siblings = detail['siblings'];
    final command = detail['command'];
    final value = detail['value'];
    if (id == null || id == '') {
      switch (command) {
        case 'alert':
          // Kept for compatibility with older sandboxes, which reported
          // alerts through `updatefromsandbox`.
          if (value is String) {
            web.window.alert(value);
          }
        case 'clear':
          web.console.clear();
        case 'error':
          web.console.error('$value'.toJS);
        case 'layout':
          if (!isInPresentationMode) {
            final modes = apiPageLayoutToViewerModes(value as String?);
            pdfViewer.spreadMode = modes.spreadMode;
          }
        case 'page-num':
          if (value is num) {
            pdfViewer.currentPageNumber = value.toInt() + 1;
          }
        case 'print':
          await pdfViewer.pagesPromise;
          _eventBus.dispatch('print', <String, Object?>{'source': this});
        case 'println':
          web.console.log('$value'.toJS);
        case 'zoom':
          if (!isInPresentationMode && value != null) {
            pdfViewer.currentScaleValue = '$value';
          }
        case 'SaveAs':
          _eventBus.dispatch('download', <String, Object?>{'source': this});
        case 'FirstPage':
          pdfViewer.currentPageNumber = 1;
        case 'LastPage':
          pdfViewer.currentPageNumber = pdfViewer.pagesCount;
        case 'NextPage':
          pdfViewer.nextPage();
        case 'PrevPage':
          pdfViewer.previousPage();
        case 'ZoomViewIn':
          if (!isInPresentationMode) {
            pdfViewer.increaseScale();
          }
        case 'ZoomViewOut':
          if (!isInPresentationMode) {
            pdfViewer.decreaseScale();
          }
        case 'AutoScroll':
          // Not supported by the viewer (as in PDF.js); ignored.
          break;
        case 'WillPrintFinished':
          final capability = _willPrintCapability;
          if (capability != null && !capability.isCompleted) {
            capability.complete();
          }
          _willPrintCapability = null;
      }
      return;
    }

    if (isInPresentationMode && _isTruthy(detail['focus'])) {
      return;
    }
    final elementDetail = Map<String, Object?>.of(detail)
      ..remove('id')
      ..remove('siblings');

    final ids = <String>[
      '$id',
      if (siblings is List)
        for (final sibling in siblings) '$sibling',
    ];
    for (final elementId in ids) {
      final element = web.document.querySelector(
        '[data-element-id="$elementId"]',
      );
      if (element != null) {
        element.dispatchEvent(
          web.CustomEvent(
            'updatefromsandbox',
            web.CustomEventInit(detail: elementDetail.jsify()),
          ),
        );
      } else {
        // The element hasn't been rendered yet, use the AnnotationStorage.
        _pdfDocument?.annotationStorage.setValue(elementId, elementDetail);
      }
    }
  }

  Future<void> _dispatchPageOpen(
    int pageNumber, {
    bool initialize = false,
  }) async {
    final pdfDocument = _pdfDocument;
    final visitedPages = _visitedPages;

    if (initialize) {
      _closeCapability = Completer<void>();
    }
    if (_closeCapability == null) {
      return; // Scripting isn't fully initialized yet.
    }
    final pageView = _pdfViewer?.getPageView(/* index = */ pageNumber - 1);

    if (pageView?.renderingState != RenderingState.finished) {
      _pageOpenPending.add(pageNumber);
      return; // Wait for the page to finish rendering.
    }
    _pageOpenPending.remove(pageNumber);

    final actionsPromise = () async {
      // Avoid sending, and thus serializing, the `actions` data more than once.
      // NOTE: PDF.js reads them from `pageView.pdfPage`; the Dart viewer page
      // views expose the display-API page, so the document is used instead.
      final actions = !visitedPages.containsKey(pageNumber)
          ? await (await pdfDocument?.getPage(pageNumber))?.getJSActions()
          : null;
      if (!identical(pdfDocument, _pdfDocument)) {
        return; // The document was closed while the actions resolved.
      }

      await _scripting?.dispatchEventInSandbox(<String, Object?>{
        'id': 'page',
        'name': 'PageOpen',
        'pageNumber': pageNumber,
        'actions': actions,
      });
    }();
    visitedPages[pageNumber] = actionsPromise;
  }

  Future<void> _dispatchPageClose(int pageNumber) async {
    final pdfDocument = _pdfDocument;
    final visitedPages = _visitedPages;

    if (_closeCapability == null) {
      return; // Scripting isn't fully initialized yet.
    }
    if (_pageOpenPending.contains(pageNumber)) {
      return; // The page is still rendering; no "PageOpen" event dispatched.
    }
    final actionsPromise = visitedPages[pageNumber];
    if (actionsPromise == null) {
      return; // The "PageClose" event must be preceded by a "PageOpen" event.
    }
    visitedPages[pageNumber] = null;

    // Ensure that the "PageOpen" event is dispatched first.
    await actionsPromise;
    if (!identical(pdfDocument, _pdfDocument)) {
      return; // The document was closed while the actions resolved.
    }

    await _scripting?.dispatchEventInSandbox(<String, Object?>{
      'id': 'page',
      'name': 'PageClose',
      'pageNumber': pageNumber,
    });
  }

  ScriptingBackend _initScripting() {
    _destroyCapability = Completer<void>();

    if (_scripting != null) {
      throw StateError('#initScripting: Scripting already exists.');
    }
    final externalServices = _externalServices;
    if (externalServices == null) {
      throw StateError('#initScripting: No external services available.');
    }
    final scripting = externalServices.createScripting();
    if (scripting is! ScriptingBackend) {
      throw StateError(
        '#initScripting: `createScripting` must return a ScriptingBackend.',
      );
    }
    return scripting;
  }

  Future<void> _destroyScripting() async {
    final scripting = _scripting;
    if (scripting == null) {
      _pdfDocument = null;

      _completeDestroyCapability();
      return;
    }
    final closeCapability = _closeCapability;
    if (closeCapability != null) {
      try {
        await Future.any<void>([
          closeCapability.future,
          // Avoid the scripting/sandbox-destruction hanging indefinitely.
          Future<void>.delayed(const Duration(seconds: 1)),
        ]);
      } catch (_) {
        // Ignore any errors, to ensure that the sandbox is always destroyed.
      }
      _closeCapability = null;
    }
    _pdfDocument = null;

    try {
      await scripting.destroySandbox();
    } catch (_) {}

    final willPrintCapability = _willPrintCapability;
    if (willPrintCapability != null && !willPrintCapability.isCompleted) {
      willPrintCapability.completeError(StateError('Scripting destroyed.'));
    }
    _willPrintCapability = null;

    _eventAbortController?.abort();
    _eventAbortController = null;

    _pageOpenPending.clear();
    _visitedPages.clear();

    _scripting = null;
    _ready = false;

    _completeDestroyCapability();
  }

  void _completeDestroyCapability() {
    final destroyCapability = _destroyCapability;
    if (destroyCapability != null && !destroyCapability.isCompleted) {
      destroyCapability.complete();
    }
  }
}

int? _intProperty(Object? event, String name) {
  if (event is! Map) return null;
  final value = event[name];
  return value is num ? value.toInt() : null;
}

bool _isTruthy(Object? value) =>
    value != null &&
    value != false &&
    value != 0 &&
    value != '' &&
    !(value is double && value.isNaN);
