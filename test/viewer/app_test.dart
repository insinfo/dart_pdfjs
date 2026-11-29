@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/app_options.dart';
import '../../example/src/genericcom.dart';
import '../../example/src/genericl10n.dart';
import '../../example/src/ui_utils.dart';
import '../../example/src/viewer.dart';
import '../../example/src/viewer_storage.dart';
import 'app_test_dom.dart';
import 'viewer_test_utils.dart';

const String _testFtl = r'''
pdfjs-of-pages = of { $pagesCount }
pdfjs-loading-error = An error occurred while loading the PDF.
pdfjs-invalid-file-error = Invalid or corrupted PDF file.
''';

final RegExp _isolation = RegExp('[\u2068\u2069]');

Future<String?> _fetchL10n(Uri url) async =>
    url.path.endsWith('.ftl') ? _testFtl : null;

/// Polls [condition] until it holds (or fails after [timeout]).
Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > timeout) {
      fail('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void _click(web.HTMLElement element) => element.click();

void main() {
  late AppTestDom dom;

  setUp(() {
    AppOptions.reset();
    AppOptions.setAll(<String, Object?>{
      // Parse on the main thread ("fake" worker).
      'workerSrc': '',
      'disableHistory': true,
      'minDurationToUpdateCanvas': 0,
      'defaultZoomDelay': -1,
      'localeProperties': <String, String>{'lang': 'en-US'},
    });
    dom = AppTestDom();
  });

  tearDown(() {
    dom.dispose();
  });

  group('getViewerConfiguration', () {
    test('builds every part from the viewer markup', () {
      final config = getViewerConfiguration();
      expect(config.appContainer, web.document.body);
      expect(config.principalContainer.id, 'mainContainer');
      expect(config.mainContainer.id, 'viewerContainer');
      expect(config.viewerContainer.id, 'viewer');
      expect(config.viewerAlert?.id, 'viewer-alert');
      expect(config.toolbar?.pageNumber.id, 'pageNumber');
      expect(config.toolbar?.numPages.id, 'numPages');
      expect(config.toolbar?.editorHighlightColorPicker?.id,
          'editorHighlightColorPicker');
      expect(config.secondaryToolbar?.openFileButton.id, 'secondaryOpenFile');
      expect(config.secondaryToolbar?.viewBookmarkButton.id, 'viewBookmark');
      expect(config.imageAltTextSettingsSeparator?.id,
          'imageAltTextSettingsSeparator');
      final viewsManager = config.viewsManager!;
      expect(viewsManager.elements.thumbnailsView.id, 'thumbnailsView');
      expect(viewsManager.elements.toggleButton.id, 'viewsManagerToggleButton');
      expect(viewsManager.manageMenu?.exportSelected.id,
          'viewsManagerStatusActionExport');
      expect(viewsManager.addFilePicker?.id, 'viewsManagerAddFilePicker');
      expect(viewsManager.waitingBar['label']?.id,
          'viewsManagerStatusWaitingLabel');
      expect(config.findBar?.findField.id, 'findInput');
      expect(config.passwordOverlay?.dialog.id, 'passwordDialog');
      expect(config.documentProperties?.fields, hasLength(14));
      expect(config.documentProperties?.fields['linearized']?.id,
          'linearizedField');
      expect(
          config.annotationEditorParams?.editorInkColor.id, 'editorInkColor');
      expect(config.editorUndoBar?.undoButton.id, 'editorUndoBarUndoButton');
      expect(config.printContainer?.id, 'printContainer');
      // The editor-dependent dialogs are not part of the fixture.
      expect(config.addSignatureDialog?['dialog'], isNull);
    });

    test('leaves out the parts whose elements are missing', () {
      web.document.getElementById('findbar')!.remove();
      web.document.getElementById('viewsManagerStatusActionCut')!.remove();
      final config = getViewerConfiguration();
      expect(config.findBar, isNull);
      expect(config.viewsManager, isNotNull);
      expect(config.viewsManager!.manageMenu, isNull);
      expect(config.toolbar, isNotNull);
    });

    test('requires the viewer containers', () {
      web.document.getElementById('viewer')!.remove();
      expect(getViewerConfiguration, throwsStateError);
    });
  });

  group('PDFViewerApplication', () {
    late PDFViewerApplication app;
    late EventRecorder recorder;
    late MemoryViewerStorage historyStorage;
    late Uint8List pdf;

    setUpAll(() {
      pdf = buildTestPdf(const [
        TestPdfPage(width: 200, height: 300),
        TestPdfPage(width: 200, height: 300),
        TestPdfPage(width: 200, height: 300),
      ]);
    });

    setUp(() async {
      historyStorage = MemoryViewerStorage();
      app = PDFViewerApplication(
        preferences: Preferences(storage: MemoryViewerStorage()),
        externalServices: ExternalServices(
          l10nFactory: (lang) => GenericL10n(
            null,
            config: const GenericL10nConfig(fetcher: _fetchL10n),
          ),
        ),
        viewHistoryStorage: historyStorage,
      );
      await app.initialize(getViewerConfiguration());
      recorder = EventRecorder(app.eventBus, const [
        'documentinit',
        'documentloaded',
        'documenterror',
        'metadataloaded',
        'pagesinit',
        'pagesloaded',
        'pagechanging',
        'pagerendered',
        'scalechanging',
        'rotationchanging',
        'sidebarviewchanged',
        'updateviewarea',
        'updatefindmatchescount',
      ]);
    });

    tearDown(() async {
      await app.testingClose();
    });

    Future<void> openTestPdf() async {
      final initialized = recorder.next('documentinit');
      await app.open(data: pdf, filename: 'test.pdf');
      await initialized;
    }

    test('initializes the viewer components', () {
      expect(app.initialized, isTrue);
      expect(app.toolbar, isNotNull);
      expect(app.secondaryToolbar, isNotNull);
      expect(app.viewsManager, isNotNull);
      expect(app.pdfThumbnailViewer, isNotNull);
      expect(app.pdfOutlineViewer, isNotNull);
      expect(app.pdfAttachmentViewer, isNotNull);
      expect(app.pdfLayerViewer, isNotNull);
      expect(app.findBar, isNotNull);
      expect(app.passwordPrompt, isNotNull);
      expect(app.pdfDocumentProperties, isNotNull);
      expect(app.pdfCursorTools, isNotNull);
      expect(app.editorUndoBar, isNotNull);
      // The browsing history is disabled (and the test runs in an iframe).
      expect(app.pdfHistory, isNull);
      // The annotation editor is enabled (`annotationEditorMode` is `NONE`
      // by default), hence its toolbar buttons are visible.
      expect(app.annotationEditorParams, isNotNull);
      expect(
        web.document
            .getElementById('editorModeButtons')!
            .classList
            .contains('hidden'),
        isFalse,
      );
    });

    test('opens a PDF and updates the toolbars', () async {
      await openTestPdf();
      expect(app.pdfDocument, isNotNull);
      expect(app.pagesCount, 3);
      expect(app.pdfViewer.pagesCount, 3);
      expect(recorder.named('pagesinit'), hasLength(1));
      await recorder.next('documentloaded', includePast: true);
      await recorder.next('metadataloaded', includePast: true);
      expect(app.documentInfo?['PDFFormatVersion'], '1.7');

      final toolbar = app.appConfig.toolbar!;
      expect(toolbar.pageNumber.value, '1');
      expect(toolbar.pageNumber.max, '3');
      expect(
        jsonDecode(toolbar.numPages.getAttribute('data-l10n-args')!),
        {'pagesCount': 3},
      );
      expect(toolbar.previous.disabled, isTrue);
      expect(toolbar.next.disabled, isFalse);
      // The default scale is applied.
      expect(app.pdfViewer.currentScaleValue, 'auto');
      // The toolbar is translated.
      // (Fluent isolates the placeables with FSI/PDI characters.)
      await _until(
        () =>
            toolbar.numPages.textContent?.replaceAll(_isolation, '') == 'of 3',
      );

      // The secondary toolbar knows the page count too.
      final secondary = app.appConfig.secondaryToolbar!;
      expect(secondary.firstPageButton.disabled, isTrue);
      expect(secondary.lastPageButton.disabled, isFalse);
    });

    test('zooms in, out and resets', () async {
      await openTestPdf();
      final toolbar = app.appConfig.toolbar!;
      app.pdfViewer.currentScale = 1;
      _click(toolbar.zoomIn);
      expect(app.pdfViewer.currentScale, 1.1);
      expect(toolbar.customScaleOption.selected, isTrue);
      _click(toolbar.zoomOut);
      expect(app.pdfViewer.currentScale, 1);

      app.zoomIn();
      app.zoomIn();
      expect(app.pdfViewer.currentScale, 1.3);
      app.zoomOut();
      expect(app.pdfViewer.currentScale, 1.1);

      app.zoomReset();
      expect(app.pdfViewer.currentScaleValue, defaultScaleValue);
      final scaleSelect = toolbar.scaleSelect;
      expect(scaleSelect.value, 'auto');

      // Selecting a preset in the toolbar changes the viewer scale.
      scaleSelect.value = 'page-fit';
      scaleSelect.dispatchEvent(web.Event('change'));
      expect(app.pdfViewer.currentScaleValue, 'page-fit');
    });

    test('rotates the pages', () async {
      await openTestPdf();
      final secondary = app.appConfig.secondaryToolbar!;
      _click(secondary.pageRotateCwButton);
      expect(app.pdfViewer.pagesRotation, 90);
      expect(app.pdfThumbnailViewer!.pagesRotation, 90);
      expect(recorder.named('rotationchanging').last['pagesRotation'], 90);

      _click(secondary.pageRotateCcwButton);
      _click(secondary.pageRotateCcwButton);
      expect(app.pdfViewer.pagesRotation, 270);
      app.rotatePages(90);
      expect(app.pdfViewer.pagesRotation, 0);
    });

    test('navigates between pages through the toolbars', () async {
      await openTestPdf();
      final toolbar = app.appConfig.toolbar!;
      _click(toolbar.next);
      expect(app.page, 2);
      expect(toolbar.pageNumber.value, '2');
      expect(toolbar.previous.disabled, isFalse);

      toolbar.pageNumber.value = '3';
      toolbar.pageNumber.dispatchEvent(web.Event('change'));
      expect(app.page, 3);
      expect(toolbar.next.disabled, isTrue);

      _click(toolbar.previous);
      expect(app.page, 2);

      // An invalid page number restores the current one.
      toolbar.pageNumber.value = '';
      toolbar.pageNumber.dispatchEvent(web.Event('change'));
      expect(app.page, 2);
      expect(toolbar.pageNumber.value, '2');

      final secondary = app.appConfig.secondaryToolbar!;
      _click(secondary.lastPageButton);
      expect(app.page, 3);
      _click(secondary.firstPageButton);
      expect(app.page, 1);
      expect(recorder.named('pagechanging').map((e) => e['pageNumber']),
          containsAllInOrder(<int>[2, 3, 2, 3, 1]));
    });

    test('switches the sidebar views', () async {
      await openTestPdf();
      final viewsManager = app.viewsManager!;
      _click(app.appConfig.viewsManager!.elements.toggleButton);
      expect(viewsManager.isOpen, isTrue);
      expect(viewsManager.visibleView, SidebarView.thumbs);
      await app.pdfThumbnailViewer!.documentLoaded;
      expect(app.pdfThumbnailViewer!.thumbnailsCount, 3);
      expect(app.pdfRenderingQueue.isThumbnailViewEnabled, isTrue);

      // The 'pagemode' hash parameter.
      app.eventBus.dispatch('pagemode', <String, Object?>{'mode': 'none'});
      expect(viewsManager.isOpen, isFalse);
      app.pdfLinkService.setHash('pagemode=thumbs');
      expect(viewsManager.visibleView, SidebarView.thumbs);
    });

    test('stores the view in the view history', () async {
      await openTestPdf();
      app.page = 2;
      await _until(() =>
          (historyStorage.values['pdfjs.history'] ?? '').contains('"page":2'));
      final history =
          jsonDecode(historyStorage.values['pdfjs.history']!) as Map;
      final files = history['files'] as List;
      expect(files.single['fingerprint'], app.pdfDocument!.fingerprints.first);
    });

    test('opens the document properties', () async {
      await openTestPdf();
      await recorder.next('metadataloaded', includePast: true);
      app.eventBus.dispatch('documentproperties', <String, Object?>{});
      final fields = app.appConfig.documentProperties!.fields;
      await _until(() => fields['pageCount']!.textContent == '3');
      expect(fields['fileName']!.textContent, 'test.pdf');
      expect(fields['version']!.textContent, '1.7');
      expect(
          app.overlayManager.active, app.appConfig.documentProperties!.dialog);
      await app.pdfDocumentProperties!.close();
    });

    test('renders the pages, their text layer and finds text', () async {
      final initialized = recorder.next('documentinit');
      await app.open(
        data: buildTestPdf(const [
          TestPdfPage(content: 'BT /F1 12 Tf 10 100 Td (Hello world) Tj ET'),
          TestPdfPage(content: 'BT /F1 12 Tf 10 100 Td (Hello again) Tj ET'),
        ]),
        filename: 'text.pdf',
      );
      await initialized;
      final rendered = await recorder.next(
        'pagerendered',
        test: (event) => event['pageNumber'] == 1,
        includePast: true,
      );
      expect(rendered['error'], isNull);
      final pageView = app.pdfViewer.getPageView(0)!;
      await _until(
        () => (pageView.div.querySelector('.textLayer')?.textContent ?? '')
            .contains('Hello world'),
      );
      expect(app.appConfig.toolbar!.pageNumber.value, '1');

      // Find, through the find bar.
      final findBar = app.appConfig.findBar!;
      _click(findBar.toggleButton);
      expect(app.findBar!.opened, isTrue);
      final counted = recorder.next(
        'updatefindmatchescount',
        test: (event) => (event['matchesCount'] as Map)['total'] == 2,
      );
      findBar.findField.value = 'Hello';
      findBar.findField.dispatchEvent(web.Event('input'));
      await counted;
      app.findBar!.close();
      expect(app.findBar!.opened, isFalse);
    });

    test('reports invalid documents', () async {
      final error = recorder.next('documenterror');
      await expectLater(
        app.open(data: Uint8List.fromList(utf8.encode('not a PDF file'))),
        throwsA(anything),
      );
      final event = await error;
      expect(event['message'], isA<String>());
      expect(app.pdfDocument, isNull);
    });

    test('close() resets the viewer', () async {
      await openTestPdf();
      final toolbar = app.appConfig.toolbar!;
      await app.close();
      expect(app.pdfDocument, isNull);
      expect(app.pdfLoadingTask, isNull);
      expect(app.store, isNull);
      expect(app.isInitialViewSet, isFalse);
      expect(app.pdfViewer.pagesCount, 0);
      expect(app.toolbar!.pagesCount, 0);
      expect(toolbar.pageNumber.max, '0');
      expect(
        app.appConfig.secondaryToolbar!.viewBookmarkButton.classList
            .contains('hidden'),
        isTrue,
      );

      // Another document can be opened afterwards.
      await openTestPdf();
      expect(app.pagesCount, 3);
    });

    test('opening a document closes the previous one', () async {
      await openTestPdf();
      final first = app.pdfDocument;
      final initialized = recorder.next('documentinit');
      await app.open(
        data: buildTestPdf(const [TestPdfPage(), TestPdfPage()]),
        filename: 'second.pdf',
      );
      await initialized;
      expect(app.pdfDocument, isNot(same(first)));
      expect(app.pagesCount, 2);
      expect(app.toolbar!.pagesCount, 2);
    });

    test('closes the secondary toolbar on outside clicks', () async {
      await openTestPdf();
      final secondary = app.appConfig.secondaryToolbar!;
      _click(secondary.toggleButton);
      expect(app.secondaryToolbar!.isOpen, isTrue);
      app.appConfig.viewerContainer.dispatchEvent(
        web.MouseEvent('click', web.MouseEventInit(bubbles: true)),
      );
      expect(app.secondaryToolbar!.isOpen, isFalse);
    });

    test('dispatches the window resize to the viewer', () async {
      await openTestPdf();
      final scale = app.pdfViewer.currentScale;
      dom.host.style.width = '400px';
      web.window.dispatchEvent(web.Event('resize'));
      await nextFrames();
      expect(app.pdfViewer.currentScaleValue, 'auto');
      expect(app.pdfViewer.currentScale, lessThanOrEqualTo(scale));
    });
  });

  test('bootstrapViewer runs the application with the page DOM', () async {
    final app = PDFViewerApplication(
      preferences: Preferences(storage: MemoryViewerStorage()),
      externalServices: ExternalServices(
        l10nFactory: (lang) => GenericL10n(
          null,
          config: const GenericL10nConfig(fetcher: _fetchL10n),
        ),
      ),
      viewHistoryStorage: MemoryViewerStorage(),
    );
    // No default document: only the initialization runs.
    AppOptions.set('defaultUrl', '');
    final loaded = Completer<void>();
    final listener = ((web.Event _) => loaded.complete()).toJS;
    // The event is dispatched at the embedding document.
    final target = web.window.parent!.document;
    target.addEventListener('webviewerloaded', listener);
    addTearDown(() => target.removeEventListener('webviewerloaded', listener));
    bootstrapViewer(app);
    await app.initializedPromise;
    expect(loaded.isCompleted, isTrue);
    expect(app.appConfig.viewerContainer.id, 'viewer');
    // Without a document, the bookmark button is hidden.
    expect(
      app.appConfig.secondaryToolbar!.viewBookmarkButton.classList
          .contains('hidden'),
      isTrue,
    );
    await app.testingClose();
  });
}
