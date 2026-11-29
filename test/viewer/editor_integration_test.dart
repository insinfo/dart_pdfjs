// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// End-to-end test of the annotation editor in the viewer: the application
/// is booted with the real `example/index.html` markup and `viewer.css`, on
/// an in-memory PDF; ink, FreeText and highlight editors are created through
/// the UI, undone/redone, and the document is saved and reopened.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/pdfjs_web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/app_options.dart';
import '../../example/src/genericcom.dart';
import '../../example/src/genericl10n.dart';
import '../../example/src/viewer.dart';
import '../../example/src/viewer_storage.dart';
import 'viewer_test_utils.dart';

Future<String?> _fetchL10n(Uri url) async =>
    url.path.endsWith('.ftl') ? 'pdfjs-of-pages = of { \$pagesCount }\n' : null;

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

Future<String> _fetchText(String url) async {
  final response = await web.window.fetch(url.toJS).toDart;
  return (await response.text().toDart).toDart;
}

web.PointerEvent _pointer(String type, num x, num y) => web.PointerEvent(
      type,
      web.PointerEventInit(
        bubbles: true,
        cancelable: true,
        clientX: x.round(),
        clientY: y.round(),
        button: 0,
        pointerId: 1,
        pointerType: 'mouse',
        isPrimary: true,
      ),
    );

void main() {
  late String bodyHtml;
  late web.HTMLLinkElement stylesheet;
  late Uint8List pdf;

  setUpAll(() async {
    // The real viewer markup (without its scripts) and stylesheet.
    final html = await _fetchText('../../example/index.html');
    final doc = web.DOMParser().parseFromString(html.toJS, 'text/html');
    final scripts = doc.querySelectorAll('script');
    for (var i = scripts.length - 1; i >= 0; i--) {
      (scripts.item(i)! as web.Element).remove();
    }
    bodyHtml = doc.body!.innerHTML.toString();

    stylesheet = web.document.createElement('link') as web.HTMLLinkElement
      ..rel = 'stylesheet'
      ..href = '../../example/viewer.css';
    final loaded = Completer<void>();
    stylesheet.addEventListener(
      'load',
      ((web.Event _) => loaded.complete()).toJS,
    );
    web.document.head!.append(stylesheet);
    await loaded.future;

    pdf = buildTestPdf(const [
      TestPdfPage(
        width: 400,
        height: 400,
        content: 'BT /F1 24 Tf 50 300 Td (Hello World) Tj ET',
      ),
    ]);
  });

  tearDownAll(() => stylesheet.remove());

  late PDFViewerApplication app;
  late EventRecorder recorder;
  late AnnotationEditorUIManager uiManager;

  setUp(() async {
    AppOptions.reset();
    AppOptions.setAll(<String, Object?>{
      // Parse on the main thread ("fake" worker).
      'workerSrc': '',
      'disableHistory': true,
      'minDurationToUpdateCanvas': 0,
      'defaultZoomDelay': -1,
      'localeProperties': <String, String>{'lang': 'en-US'},
      'enableHighlightFloatingButton': false,
    });
    web.document.body!.innerHTML = bodyHtml.toJS;
    web.document.body!.style
      ..width = '1000px'
      ..height = '800px';

    app = PDFViewerApplication(
      preferences: Preferences(storage: MemoryViewerStorage()),
      externalServices: ExternalServices(
        l10nFactory: (lang) => GenericL10n(
          null,
          config: const GenericL10nConfig(fetcher: _fetchL10n),
        ),
        signatureStorage: MemoryViewerStorage(),
      ),
      viewHistoryStorage: MemoryViewerStorage(),
    );
    await app.initialize(getViewerConfiguration());
    recorder = EventRecorder(app.eventBus, const [
      'annotationeditoruimanager',
      'annotationeditorlayerrendered',
      'annotationeditormodechanged',
      'annotationeditorstateschanged',
      'documentinit',
      'pagerendered',
      'textlayerrendered',
    ]);

    final managerEvent = recorder.next('annotationeditoruimanager');
    await app.open(data: pdf, filename: 'editor.pdf');
    uiManager = (await managerEvent)['uiManager']! as AnnotationEditorUIManager;
    await recorder.next('annotationeditorlayerrendered', includePast: true);
    await recorder.next('textlayerrendered', includePast: true);
  });

  tearDown(() async {
    await app.testingClose();
    web.document.body!.innerHTML = ''.toJS;
  });

  web.HTMLDivElement editorLayerDiv() =>
      web.document.querySelector('.page[data-page-number="1"] '
          '.annotationEditorLayer')! as web.HTMLDivElement;

  Future<void> switchMode(int mode) async {
    final changed = recorder.next(
      'annotationeditormodechanged',
      test: (data) => data['mode'] == mode,
    );
    app.eventBus.dispatch('switchannotationeditormode', <String, Object?>{
      'source': null,
      'mode': mode,
    });
    await changed;
  }

  void clickEditorButton(String id) {
    (web.document.getElementById(id)! as web.HTMLButtonElement).click();
  }

  void draw(List<(num, num)> points) {
    final div = editorLayerDiv();
    void send(String type, num x, num y) {
      final rect = div.getBoundingClientRect();
      div.dispatchEvent(_pointer(type, rect.left + x, rect.top + y));
    }

    send('pointerdown', points.first.$1, points.first.$2);
    for (final (x, y) in points.skip(1)) {
      send('pointermove', x, y);
    }
    send('pointerup', points.last.$1, points.last.$2);
  }

  int count(String selector) => web.document.querySelectorAll(selector).length;

  test('the editor is enabled and its toolbar buttons are shown', () async {
    expect(app.pdfViewer.annotationEditorMode, AnnotationEditorType.none);
    expect(
      web.document
          .getElementById('editorModeButtons')!
          .classList
          .contains('hidden'),
      isFalse,
    );
    expect(app.annotationEditorParams, isNotNull);
    // The layers of the page are built for the editor.
    final page = web.document.querySelector('.page[data-page-number="1"]')!;
    expect(page.querySelector('.canvasWrapper'), isNotNull);
    expect(page.querySelector('.annotationEditorLayer'), isNotNull);
    expect(uiManager.getLayer(0), isNotNull);
    // The main highlight color picker is created by the toolbar.
    expect(
      web.document.querySelector('#editorHighlightColorPicker > .dropdown'),
      isNotNull,
    );
  });

  test('the toolbar buttons switch the editing mode', () async {
    var changed = recorder.next(
      'annotationeditormodechanged',
      test: (data) => data['mode'] == AnnotationEditorType.ink,
    );
    clickEditorButton('editorInkButton');
    await changed;
    expect(uiManager.getMode(), AnnotationEditorType.ink);
    expect(
      web.document
          .getElementById('editorInkButton')!
          .classList
          .contains('toggled'),
      isTrue,
    );
    expect(editorLayerDiv().hidden.dartify(), isFalse);
    expect(app.pdfViewer.getPageView(0)!.isEditing, isTrue);

    changed = recorder.next(
      'annotationeditormodechanged',
      test: (data) => data['mode'] == AnnotationEditorType.none,
    );
    clickEditorButton('editorInkButton');
    await changed;
    expect(uiManager.getMode(), AnnotationEditorType.none);
  });

  test('ink: draw, undo, redo, change the parameters', () async {
    await switchMode(AnnotationEditorType.ink);
    // The draw layer is a child of the canvas wrapper.
    draw(<(num, num)>[(100, 100), (150, 120), (200, 180), (250, 200)]);
    expect(
      count('.page[data-page-number="1"] .canvasWrapper svg.draw'),
      1,
    );
    final editor = uiManager.getLayer(0)!.endDrawingSession();
    expect(editor, isA<InkEditor>());
    expect(count('.annotationEditorLayer .inkEditor'), 1);

    // Undo/redo through the "editingaction" event (as the context menu).
    app.eventBus.dispatch('editingaction', <String, Object?>{'name': 'undo'});
    await _until(() => count('.annotationEditorLayer .inkEditor') == 0);
    app.eventBus.dispatch('editingaction', <String, Object?>{'name': 'redo'});
    await _until(() => count('.annotationEditorLayer .inkEditor') == 1);

    // The thickness input updates the selected editor.
    uiManager.selectAll();
    final thickness = web.document.getElementById('editorInkThickness')!
        as web.HTMLInputElement
      ..value = '10';
    thickness.dispatchEvent(web.Event('input'));
    expect((editor! as InkEditor).serialize()!['thickness'], 10);

    await switchMode(AnnotationEditorType.none);
    expect(app.pdfDocument!.annotationStorage.size, 1);
  });

  test('freetext: create an editor with a click and commit it', () async {
    await switchMode(AnnotationEditorType.freetext);
    final div = editorLayerDiv();
    final rect = div.getBoundingClientRect();
    div
      ..dispatchEvent(_pointer('pointerdown', rect.left + 60, rect.top + 60))
      ..dispatchEvent(_pointer('pointerup', rect.left + 60, rect.top + 60));
    await _until(() => count('.annotationEditorLayer .freeTextEditor') == 1);
    final internal = web.document.querySelector(
      '.annotationEditorLayer .freeTextEditor .internal',
    )! as web.HTMLDivElement;
    expect(internal.getAttribute('contenteditable'), 'true');
    // The FreeText parameters are applied to the new editor.
    final editorDiv =
        web.document.querySelector('.freeTextEditor')! as web.HTMLDivElement;
    expect(
      editorDiv.style.getPropertyValue('--freetext-color').isNotEmpty ||
          internal.style.color.isNotEmpty,
      isTrue,
    );

    internal.textContent = 'Hello Dart';
    final editor = uiManager.getActive()! as FreeTextEditor;
    editor.commitOrRemove();
    await switchMode(AnnotationEditorType.none);
    expect(editor.isEmpty(), isFalse);
    expect(editor.content, 'Hello Dart');
    expect(count('.annotationEditorLayer .freeTextEditor'), 1);

    // Undo removes the editor, redo brings it back.
    uiManager.undo();
    await _until(() => count('.annotationEditorLayer .freeTextEditor') == 0);
    uiManager.redo();
    await _until(() => count('.annotationEditorLayer .freeTextEditor') == 1);
  });

  test('highlight: highlight the selected text', () async {
    await switchMode(AnnotationEditorType.highlight);
    final span = web.document.querySelector(
      '.page[data-page-number="1"] .textLayer span[role="presentation"]',
    );
    expect(span, isNotNull);
    final range = web.document.createRange()..selectNodeContents(span!);
    web.window.getSelection()!
      ..removeAllRanges()
      ..addRange(range);
    app.eventBus.dispatch('editingaction', <String, Object?>{
      'name': 'highlightSelection',
    });
    await _until(() => count('.annotationEditorLayer .highlightEditor') == 1);
    // The highlight is drawn in the draw layer.
    expect(
      count('.page[data-page-number="1"] .canvasWrapper svg.highlight'),
      1,
    );
    await switchMode(AnnotationEditorType.none);
  });

  test('the comment and signature managers are connected', () async {
    // Both are enabled by default, hence their toolbar buttons are shown.
    expect(
      (web.document.getElementById('editorComment')! as web.HTMLElement)
          .hidden
          .dartify(),
      isFalse,
    );
    expect(
      (web.document.getElementById('editorSignature')! as web.HTMLElement)
          .hidden
          .dartify(),
      isFalse,
    );
    expect(uiManager.hasCommentManager(), isTrue);
    expect(uiManager.signatureManager, isNotNull);
    expect(uiManager.getCommentDialogElement()?.id, 'commentManagerDialog');

    // The comment mode shows the comments sidebar.
    final sidebar = web.document.getElementById('editorCommentsSidebar')!
        as web.HTMLElement;
    await switchMode(AnnotationEditorType.popup);
    expect(sidebar.hidden.dartify(), isFalse);
    await switchMode(AnnotationEditorType.none);
    expect(sidebar.hidden.dartify(), isTrue);

    // The signature mode loads the saved signatures (none here).
    await switchMode(AnnotationEditorType.signature);
    expect(uiManager.getMode(), AnnotationEditorType.signature);
    await switchMode(AnnotationEditorType.none);
  });

  test('saves the editors and reopens the document', () async {
    // Ink.
    await switchMode(AnnotationEditorType.ink);
    draw(<(num, num)>[(100, 200), (150, 220), (200, 260)]);
    uiManager.getLayer(0)!.endDrawingSession();

    // FreeText.
    await switchMode(AnnotationEditorType.freetext);
    final div = editorLayerDiv();
    final rect = div.getBoundingClientRect();
    div
      ..dispatchEvent(_pointer('pointerdown', rect.left + 60, rect.top + 300))
      ..dispatchEvent(_pointer('pointerup', rect.left + 60, rect.top + 300));
    await _until(() => count('.freeTextEditor .internal') == 1);
    (web.document.querySelector('.freeTextEditor .internal')!
            as web.HTMLDivElement)
        .textContent = 'Saved text';
    uiManager.getActive()!.commitOrRemove();

    // Highlight.
    await switchMode(AnnotationEditorType.highlight);
    final span = web.document.querySelector(
      '.page[data-page-number="1"] .textLayer span[role="presentation"]',
    )!;
    web.window.getSelection()!
      ..removeAllRanges()
      ..addRange(web.document.createRange()..selectNodeContents(span));
    uiManager.highlightSelection('test');
    await _until(() => count('.highlightEditor') == 1);

    await switchMode(AnnotationEditorType.none);
    expect(app.pdfDocument!.annotationStorage.size, 3);

    final data = await app.pdfDocument!.saveDocument();
    final reopened =
        await getDocument(DocumentInitParameters(data: data)).promise;
    addTearDown(reopened.destroy);
    final page = await reopened.getPage(1);
    final annotations = await page.getAnnotations();
    final types = annotations.map((a) => a['annotationType']).toList();
    expect(
      types,
      containsAll(<int>[
        AnnotationType.ink,
        AnnotationType.freetext,
        AnnotationType.highlight,
      ]),
    );
    final freeText = annotations
        .firstWhere((a) => a['annotationType'] == AnnotationType.freetext);
    final contents = freeText['contentsObj'];
    expect(contents is Map ? contents['str'] : null, 'Saved text');
  });
}
