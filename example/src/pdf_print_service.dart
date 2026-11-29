// Copyright 2016 Mozilla Foundation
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

/// Port of `web/pdf_print_service.js`.
///
/// PDF.js replaces `window.print` (and intercepts Ctrl/Cmd+P) when the module
/// is loaded. In Dart this is explicit: call [installPrintInterception] once
/// (and [uninstallPrintInterception] to restore the native behaviour).
///
/// Flow: `window.print()` -> "beforeprint" (the application then calls
/// [PDFPrintServiceFactory.createPrintService] and [PDFPrintService.layout])
/// -> [PDFPrintService.renderPages] -> [PDFPrintService.performPrint] (native
/// print) -> "afterprint" (the application destroys the service).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:web/web.dart' as web;

import 'l10n.dart';
import 'overlay_manager.dart';
import 'print_utils.dart';

PDFPrintService? _activeService;
web.HTMLDialogElement? _dialog;
web.HTMLElement? _cancelButton;
OverlayManager? _overlayManager;
L10n? _l10n;

// Renders the page to the canvas of the given print service, and returns
// the suggested dimensions of the output page.
Future<void> _renderPage(
  PDFPrintService activeServiceOnEntry,
  PrintDocument pdfDocument,
  int pageNumber,
  PageOverview size,
  int printResolution,
  Future<OptionalContentConfig?> optionalContentConfigPromise,
  Future<AnnotationStorage?> printAnnotationStoragePromise,
) async {
  final scratchCanvas = activeServiceOnEntry._scratchCanvas!;

  // The size of the canvas in pixels for printing.
  final printUnits = printResolution / PixelsPerInch.PDF;
  scratchCanvas.width = (size.width * printUnits).floor();
  scratchCanvas.height = (size.height * printUnits).floor();

  final ctx = scratchCanvas.getContext('2d')! as web.CanvasRenderingContext2D;
  ctx.save();
  ctx.fillStyle = 'rgb(255, 255, 255)'.toJS;
  ctx.fillRect(0, 0, scratchCanvas.width, scratchCanvas.height);
  ctx.restore();

  final (pdfPage, optionalContentConfig, printAnnotationStorage) = await (
    pdfDocument.getPage(pageNumber),
    optionalContentConfigPromise,
    printAnnotationStoragePromise,
  ).wait;
  // NOTE: the display API takes a resolved `optionalContentConfig` (instead
  // of `optionalContentConfigPromise`) and the `annotationStorage` doubles as
  // `printAnnotationStorage`.
  final renderContext = RenderParameters(
    canvasContext: ctx,
    transform: <num>[printUnits, 0, 0, printUnits, 0, 0],
    viewport: pdfPage.getViewport(scale: 1, rotation: size.rotation),
    intent: 'print',
    annotationMode: AnnotationMode.enableStorage,
    optionalContentConfig: optionalContentConfig,
    annotationStorage: printAnnotationStorage ?? pdfDocument.annotationStorage,
  );
  final renderTask = pdfPage.render(renderContext);

  try {
    await renderTask.promise;
  } catch (reason) {
    if (reason is! RenderingCancelledException) {
      web.console.error('$reason'.toJS);
    }
    rethrow;
  }
}

/// Renders the pages to images, which are printed by the browser.
class PDFPrintService implements PrintService {
  PDFPrintService({
    required this.pdfDocument,
    required this.pagesOverview,
    required this.printContainer,
    int? printResolution,
    Future<AnnotationStorage?>? printAnnotationStoragePromise,
  })  : _printResolution = printResolution == null || printResolution == 0
            ? 150
            : printResolution,
        _printAnnotationStoragePromise =
            printAnnotationStoragePromise ?? Future<AnnotationStorage?>.value(),
        _optionalContentConfigPromise =
            pdfDocument.getOptionalContentConfig(intent: 'print'),
        // The temporary canvas where renderPage paints one page at a time.
        _scratchCanvas =
            web.document.createElement('canvas') as web.HTMLCanvasElement;

  final PrintDocument pdfDocument;

  final List<PageOverview> pagesOverview;

  final web.HTMLElement printContainer;

  final int _printResolution;

  final Future<AnnotationStorage?> _printAnnotationStoragePromise;

  final Future<OptionalContentConfig?> _optionalContentConfigPromise;

  int currentPage = -1;

  web.HTMLCanvasElement? _scratchCanvas;

  web.HTMLStyleElement? _pageStyleSheet;

  List<String>? _blobURLs;

  /// The temporary canvas (`null` once destroyed).
  web.HTMLCanvasElement? get scratchCanvas => _scratchCanvas;

  /// The injected `@page` rule (`null` before [layout] or after [destroy]).
  web.HTMLStyleElement? get pageStyleSheet => _pageStyleSheet;

  @override
  void layout() {
    throwIfInactive();

    final body = web.document.querySelector('body')!;
    body.setAttribute('data-pdfjsprinting', 'true');

    final PageOverview(:width, :height) = pagesOverview[0];
    final hasEqualPageSizes = pagesOverview.every(
      (size) => size.width == width && size.height == height,
    );
    if (!hasEqualPageSizes) {
      web.console.warn(
        'Not all pages have the same size. The printed result may be '
                'incorrect!'
            .toJS,
      );
    }

    // Insert a @page + size rule to make sure that the page size is correctly
    // set. Note that we assume that all pages have the same size, because
    // variable-size pages are not supported yet (e.g. in Chrome & Firefox).
    // TODO(robwu): Use named pages when size calculation bugs get resolved
    // (e.g. https://crbug.com/355116) AND when support for named pages is
    // added (http://www.w3.org/TR/css3-page/#using-named-pages).
    // In browsers where @page + size is not supported, the next stylesheet
    // will be ignored and the user has to select the correct paper size in
    // the UI if wanted.
    final pageStyleSheet = _pageStyleSheet =
        web.document.createElement('style') as web.HTMLStyleElement;
    pageStyleSheet.textContent =
        '@page { size: ${_cssNumber(width)}pt ${_cssNumber(height)}pt;}';
    body.append(pageStyleSheet);
  }

  @override
  void destroy() {
    if (!identical(_activeService, this)) {
      // |activeService| cannot be replaced without calling destroy() first,
      // so if it differs then an external consumer has a stale reference to us.
      return;
    }
    printContainer.textContent = '';

    final body = web.document.querySelector('body');
    body?.removeAttribute('data-pdfjsprinting');

    _pageStyleSheet?.remove();
    _pageStyleSheet = null;

    final blobURLs = _blobURLs;
    if (blobURLs != null) {
      for (final url in blobURLs) {
        web.URL.revokeObjectURL(url);
      }
      _blobURLs = null;
    }
    final scratchCanvas = _scratchCanvas;
    if (scratchCanvas != null) {
      scratchCanvas.width = scratchCanvas.height = 0;
    }
    _scratchCanvas = null;
    _activeService = null;
    unawaited(
      _ensureOverlay().then((_) => _overlayManager!.closeIfActive(_dialog!)),
    );
  }

  @override
  Future<void> renderPages() async {
    if (pdfDocument.isPureXfa) {
      getXfaHtmlForPrinting(printContainer, pdfDocument);
      return;
    }

    final pageCount = pagesOverview.length;
    while (true) {
      throwIfInactive();
      if (++currentPage >= pageCount) {
        _renderProgress(pageCount, pageCount);
        return;
      }
      final index = currentPage;
      _renderProgress(index, pageCount);
      await _renderPage(
        this,
        pdfDocument,
        /* pageNumber = */ index + 1,
        pagesOverview[index],
        _printResolution,
        _optionalContentConfigPromise,
        _printAnnotationStoragePromise,
      );
      await useRenderedPage();
    }
  }

  /// Converts the scratch canvas into an image appended to the container.
  Future<void> useRenderedPage() {
    throwIfInactive();
    final img = web.document.createElement('img') as web.HTMLImageElement;
    _scratchCanvas!.toBlob(
      ((web.Blob? blob) {
        if (blob == null) return;
        final blobURL = web.URL.createObjectURL(blob);
        img.src = blobURL;
        // Defer revocation until after printing completes (in destroy()) to
        // avoid broken print images in Firefox when a service worker is
        // registered, since Firefox re-fetches blob URLs when rendering the
        // print dialog. See https://github.com/mozilla/pdf.js/issues/19988
        (_blobURLs ??= <String>[]).add(blobURL);
      }).toJS,
    );

    final wrapper = web.document.createElement('div') as web.HTMLDivElement;
    wrapper.className = 'printedPage';
    wrapper.append(img);
    printContainer.append(wrapper);

    final completer = Completer<void>();
    img.onload = ((web.Event _) {
      if (!completer.isCompleted) completer.complete();
    }).toJS;
    img.onerror = ((web.Event event) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Unable to load the printed page.'));
      }
    }).toJS;

    final promise = completer.future;
    // Avoid "Uncaught promise" messages in the console.
    promise.ignore();
    return promise;
  }

  @override
  Future<void> performPrint() {
    throwIfInactive();
    final completer = Completer<void>();
    // Push window.print in the macrotask queue to avoid being affected by
    // the deprecation of running print() code in a microtask, see
    // https://github.com/mozilla/pdf.js/issues/7547.
    Timer.run(() {
      if (!active) {
        completer.complete();
        return;
      }
      _callNativePrint();
      // Delay promise resolution in case print() was not synchronous.
      Timer(const Duration(milliseconds: 20), completer.complete); // Tidy-up.
    });
    return completer.future;
  }

  bool get active => identical(this, _activeService);

  void throwIfInactive() {
    if (!active) {
      throw StateError('This print request was cancelled or completed.');
    }
  }
}

String _cssNumber(double value) =>
    value == value.truncateToDouble() ? '${value.toInt()}' : '$value';

// --- window.print interception -------------------------------------------

JSFunction? _nativePrint;
void Function()? _nativePrintOverride;
JSFunction? _keydownListener;
JSFunction? _stopPropagationListener;

/// Whether [installPrintInterception] is in effect.
bool get isPrintInterceptionInstalled => _nativePrint != null;

/// Replaces `window.print` with the print-service aware implementation and
/// intercepts Ctrl/Cmd+P, as PDF.js does when `pdf_print_service.js` loads.
///
/// [nativePrint] replaces the call to the original `window.print` made by
/// [PDFPrintService.performPrint] (Dart-specific, for embedders and tests).
void installPrintInterception({void Function()? nativePrint}) {
  if (isPrintInterceptionInstalled) return;
  final window = web.window as JSObject;
  _nativePrint = window.getProperty<JSFunction>('print'.toJS);
  _nativePrintOverride = nativePrint;
  window.setProperty('print'.toJS, _windowPrint.toJS);

  final keydownListener = _keydownListener = ((web.KeyboardEvent event) {
    // Intercept Cmd/Ctrl + P in all browsers.
    // Also intercept Cmd/Ctrl + Shift + P in Chrome and Opera
    if (event.keyCode == /* P= */ 80 &&
        (event.ctrlKey || event.metaKey) &&
        !event.altKey &&
        (!event.shiftKey || window.has('chrome') || window.has('opera'))) {
      web.window.print();

      event.preventDefault();
      event.stopImmediatePropagation();
    }
  }).toJS;
  web.window.addEventListener(
    'keydown',
    keydownListener,
    true.toJS,
  );

  if (window.has('onbeforeprint')) {
    // Do not propagate before/afterprint events when they are not triggered
    // from within this polyfill. (FF / Chrome 63+).
    final stopPropagationIfNeeded =
        _stopPropagationListener = ((web.Event event) {
      if (!_isCustomPrintEvent(event)) {
        event.stopImmediatePropagation();
      }
    }).toJS;
    web.window.addEventListener('beforeprint', stopPropagationIfNeeded);
    web.window.addEventListener('afterprint', stopPropagationIfNeeded);
  }
}

/// Restores the native `window.print` and removes the listeners installed by
/// [installPrintInterception] (Dart-specific).
void uninstallPrintInterception() {
  final nativePrint = _nativePrint;
  if (nativePrint == null) return;
  (web.window as JSObject).setProperty('print'.toJS, nativePrint);
  _nativePrint = null;
  _nativePrintOverride = null;

  final keydownListener = _keydownListener;
  if (keydownListener != null) {
    web.window.removeEventListener('keydown', keydownListener, true.toJS);
    _keydownListener = null;
  }
  final stopPropagationListener = _stopPropagationListener;
  if (stopPropagationListener != null) {
    web.window.removeEventListener('beforeprint', stopPropagationListener);
    web.window.removeEventListener('afterprint', stopPropagationListener);
    _stopPropagationListener = null;
  }
}

bool _isCustomPrintEvent(web.Event event) {
  if (!event.isA<web.CustomEvent>()) return false;
  final detail = (event as web.CustomEvent).detail;
  return detail.isA<JSString>() && (detail as JSString).toDart == 'custom';
}

void _callNativePrint() {
  final override = _nativePrintOverride;
  if (override != null) {
    override();
    return;
  }
  final nativePrint = _nativePrint;
  if (nativePrint != null) {
    nativePrint.callAsFunction(web.window);
  } else {
    web.window.print();
  }
}

void _windowPrint() {
  if (_activeService != null) {
    web.console.warn(
      'Ignored window.print() because of a pending print job.'.toJS,
    );
    return;
  }
  unawaited(
    _ensureOverlay().then((_) async {
      if (_activeService != null) {
        await _overlayManager!.open(_dialog!);
      }
    }),
  );

  try {
    _dispatchEvent('beforeprint');
  } finally {
    final activeServiceOnEntry = _activeService;
    if (activeServiceOnEntry == null) {
      web.console.error('Expected print service to be initialized.'.toJS);
      unawaited(
        _ensureOverlay().then((_) => _overlayManager!.closeIfActive(_dialog!)),
      );
    } else {
      unawaited(() async {
        try {
          await activeServiceOnEntry.renderPages();
          await activeServiceOnEntry.performPrint();
        } catch (_) {
          // Ignore any error messages.
        }
        // aborts acts on the "active" print request, so we need to check
        // whether the print request (activeServiceOnEntry) is still active.
        // Without the check, an unrelated print request (created after
        // aborting this print request while the pages were being generated)
        // would be aborted.
        if (activeServiceOnEntry.active) {
          _abort();
        }
      }());
    }
  }
}

void _dispatchEvent(String eventType) {
  final event = web.CustomEvent(
    eventType,
    web.CustomEventInit(
      bubbles: false,
      cancelable: false,
      detail: 'custom'.toJS,
    ),
  );
  web.window.dispatchEvent(event);
}

void _abort() {
  final activeService = _activeService;
  if (activeService != null) {
    activeService.destroy();
    _dispatchEvent('afterprint');
  }
}

void _renderProgress(int index, int total) {
  final dialog = _dialog ??= _printServiceDialog();
  if (dialog == null) {
    return; // No progress dialog in this embedding.
  }
  final progress = (100 * index / total).round();
  final progressBar = dialog.querySelector('progress');
  final progressPerc = dialog.querySelector('.relative-progress');
  if (progressBar != null) {
    (progressBar as web.HTMLProgressElement).value = progress.toDouble();
  }
  if (progressPerc != null) {
    progressPerc.setAttribute(
      'data-l10n-args',
      jsonEncode(<String, Object?>{'progress': progress}),
    );
    final l10n = _l10n;
    if (l10n != null) unawaited(l10n.translateOnce(progressPerc));
  }
}

web.HTMLDialogElement? _printServiceDialog() {
  final element = web.document.getElementById('printServiceDialog');
  return element == null ? null : element as web.HTMLDialogElement;
}

Future<void>? _overlayPromise;

Future<void> _ensureOverlay() {
  var overlayPromise = _overlayPromise;
  if (overlayPromise == null) {
    final overlayManager = _overlayManager;
    if (overlayManager == null) {
      throw StateError('The overlay manager has not yet been initialized.');
    }
    final dialog = _dialog ??= _printServiceDialog();
    if (dialog == null) {
      throw StateError('The print service dialog is not available.');
    }

    overlayPromise = _overlayPromise = overlayManager.register(
      dialog,
      canForceClose: true,
    );

    final cancelButton = _cancelButton ??=
        web.document.getElementById('printCancel') as web.HTMLElement?;
    cancelButton?.onclick = ((web.Event _) => _abort()).toJS;
    dialog.addEventListener('close', ((web.Event _) => _abort()).toJS);
  }
  return overlayPromise;
}

/// The print service factory of the generic viewer.
final class PDFPrintServiceFactory implements BasePrintServiceFactory {
  const PDFPrintServiceFactory();

  /// The service currently printing, if any.
  static PDFPrintService? get activeService => _activeService;

  /// Stores the viewer parts used by the print service: the overlay manager
  /// and, optionally, the localization and the progress dialog/cancel button
  /// (looked up as `#printServiceDialog`/`#printCancel` when omitted).
  @override
  void initGlobals({
    required OverlayManager overlayManager,
    L10n? l10n,
    web.HTMLDialogElement? dialog,
    web.HTMLElement? cancelButton,
  }) {
    if (!identical(_overlayManager, overlayManager) ||
        (dialog != null && !identical(dialog, _dialog))) {
      // Dart-specific: allow re-initialization (e.g. a new viewer instance).
      _overlayPromise = null;
    }
    _overlayManager = overlayManager;
    _l10n = l10n;
    if (dialog != null) _dialog = dialog;
    if (cancelButton != null) _cancelButton = cancelButton;
  }

  @override
  bool get supportsPrinting => true;

  @override
  PDFPrintService createPrintService({
    required PrintDocument pdfDocument,
    required List<PageOverview> pagesOverview,
    required web.HTMLElement printContainer,
    int? printResolution,
    Future<AnnotationStorage?>? printAnnotationStoragePromise,
  }) {
    if (_activeService != null) {
      throw StateError('The print service is created and active.');
    }
    return _activeService = PDFPrintService(
      pdfDocument: pdfDocument,
      pagesOverview: pagesOverview,
      printContainer: printContainer,
      printResolution: printResolution,
      printAnnotationStoragePromise: printAnnotationStoragePromise,
    );
  }
}
