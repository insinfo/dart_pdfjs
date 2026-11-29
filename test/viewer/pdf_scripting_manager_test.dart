@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/event_utils.dart';
import '../../example/src/external_services.dart';
import '../../example/src/generic_scripting.dart';
import '../../example/src/pdf_scripting_manager.dart';
import '../../example/src/renderable_view.dart';
import '../../example/src/ui_utils.dart';

final class _RecordingBackend implements ScriptingBackend {
  final List<Map<String, Object?>> created = [];
  final List<Map<String, Object?>> events = [];
  int destroyed = 0;
  bool failCreate = false;

  /// Called for every dispatched event (e.g. to answer "WillPrint").
  void Function(Map<String, Object?> event)? onEvent;

  @override
  Future<void> createSandbox(Map<String, Object?> data) async {
    if (failCreate) throw StateError('boom');
    created.add(data);
  }

  @override
  Future<void> dispatchEventInSandbox(Map<String, Object?> event) async {
    events.add(event);
    onEvent?.call(event);
  }

  @override
  Future<void> destroySandbox() async {
    destroyed++;
  }

  List<String> get names => [
        for (final event in events)
          '${event['name']}'
              '${event['pageNumber'] == null ? '' : ':${event['pageNumber']}'}',
      ];
}

final class _Services extends BaseExternalServices {
  _Services(this.factory);

  final Object Function() factory;
  int calls = 0;

  @override
  Object createScripting() {
    calls++;
    return factory();
  }
}

final class _PageView implements ScriptingPageView {
  _PageView(this.renderingState);

  @override
  RenderingState renderingState;
}

final class _Viewer implements ScriptingPDFViewer {
  _Viewer(int count)
      : pageViews = [
          for (var i = 0; i < count; i++) _PageView(RenderingState.finished),
        ];

  final List<_PageView> pageViews;
  final List<String> calls = [];

  @override
  int currentPageNumber = 1;

  @override
  int get pagesCount => pageViews.length;

  @override
  String currentScaleValue = 'auto';

  @override
  int spreadMode = SpreadMode.none;

  @override
  bool isInPresentationMode = false;

  @override
  bool isChangingPresentationMode = false;

  final Completer<void> pagesCompleter = Completer<void>();

  @override
  Future<void>? get pagesPromise => pagesCompleter.future;

  @override
  void nextPage() => calls.add('nextPage');

  @override
  void previousPage() => calls.add('previousPage');

  @override
  void increaseScale() => calls.add('increaseScale');

  @override
  void decreaseScale() => calls.add('decreaseScale');

  @override
  ScriptingPageView? getPageView(int index) =>
      index >= 0 && index < pageViews.length ? pageViews[index] : null;
}

final class _Page implements ScriptingPage {
  _Page(this.actions, this.log);

  final Map<String, List<String>>? actions;
  final List<int> log;

  @override
  Future<Map<String, List<String>>?> getJSActions() async => actions;
}

final class _Metadata implements ScriptingMetadata {
  @override
  String getRaw() => '<x:xmpmeta/>';

  @override
  Object? get(String name) => name == 'dc:creator' ? ['Alice'] : null;
}

final class _Document implements ScriptingDocument {
  _Document({
    this.fieldObjects,
    this.docActions,
    this.calculationOrder,
  });

  final Map<String, Object?>? fieldObjects;
  final Map<String, List<String>>? docActions;
  final List<String>? calculationOrder;
  final List<int> pageActionLookups = [];

  @override
  int get numPages => 3;

  @override
  final AnnotationStorage annotationStorage = AnnotationStorage();

  @override
  Future<Map<String, Object?>?> getFieldObjects() async => fieldObjects;

  @override
  Future<bool> hasJSActions() async => docActions != null;

  @override
  Future<List<String>?> getCalculationOrderIds() async => calculationOrder;

  @override
  Future<Map<String, List<String>>?> getJSActions() async => docActions;

  @override
  Future<ScriptingDocumentMetadata> getMetadata() async =>
      ScriptingDocumentMetadata(
        info: {'Title': 'Form'},
        metadata: _Metadata(),
        contentLength: 0,
      );

  @override
  Future<({int length})> getDownloadInfo() async => (length: 1234);

  @override
  Future<ScriptingPage> getPage(int pageNumber) async {
    pageActionLookups.add(pageNumber);
    return _Page({
      'PageOpen': ['open $pageNumber'],
    }, pageActionLookups);
  }
}

Future<void> _settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late EventBus eventBus;
  late _RecordingBackend backend;
  late _Services services;
  late _Viewer viewer;
  late PDFScriptingManager manager;

  setUp(() {
    eventBus = EventBus();
    backend = _RecordingBackend();
    services = _Services(() => backend);
    viewer = _Viewer(3);
    manager = PDFScriptingManager(
      eventBus: eventBus,
      externalServices: services,
      docProperties: docProperties,
    )..setViewer(viewer);
  });

  void fromSandbox(Map<String, Object?> detail) {
    eventBus.dispatch('updatefromsandbox', {
      'source': web.window,
      'detail': detail,
    });
  }

  _Document formDocument() => _Document(
        fieldObjects: {
          'name': [
            {'id': '10R'},
          ],
        },
        docActions: {
          'Open': ['app.alert(1)'],
        },
        calculationOrder: ['10R'],
      );

  test('skips scripting for documents without fields or actions', () async {
    await manager.setDocument(_Document());
    expect(services.calls, 0);
    expect(manager.destroyPromise, isNull);
    expect(manager.ready, isFalse);
  });

  test('creates the sandbox and dispatches Open/PageOpen', () async {
    final created = <Object?>[];
    eventBus.on('sandboxcreated', created.add);
    final document = formDocument();

    await manager.setDocument(document);
    expect(services.calls, 1);
    expect(backend.created, hasLength(1));
    final data = backend.created.single;
    expect(data['objects'], document.fieldObjects);
    expect(data['calculationOrder'], ['10R']);
    expect(
        (data['appInfo']! as Map)['language'], web.window.navigator.language);
    final docInfo = data['docInfo']! as Map;
    expect(docInfo['Title'], 'Form');
    expect(docInfo['filesize'], 1234);
    expect(docInfo['filename'], 'document.pdf');
    expect(docInfo['metadata'], '<x:xmpmeta/>');
    expect(docInfo['authors'], ['Alice']);
    expect(docInfo['numPages'], 3);
    expect(docInfo['actions'], document.docActions);
    expect(created, hasLength(1));

    await _settle();
    expect(backend.names, ['Open', 'PageOpen:1']);
    expect(backend.events[1]['actions'], {
      'PageOpen': ['open 1'],
    });
    expect(manager.ready, isTrue);
  });

  test('page changes dispatch PageClose/PageOpen once per visit', () async {
    final document = formDocument();
    await manager.setDocument(document);
    await _settle();

    eventBus.dispatch('pagechanging', {'pageNumber': 2, 'previous': 1});
    await _settle();
    expect(backend.names, ['Open', 'PageOpen:1', 'PageClose:1', 'PageOpen:2']);

    eventBus.dispatch('pagechanging', {'pageNumber': 1, 'previous': 2});
    await _settle();
    // Both run concurrently; the revisited page has no actions to resolve.
    expect(
        backend.names.skip(4), unorderedEquals(['PageClose:2', 'PageOpen:1']));
    // The actions are only sent the first time a page is opened.
    expect(
      backend.events
          .skip(4)
          .firstWhere((event) => event['name'] == 'PageOpen')['actions'],
      isNull,
    );
    expect(document.pageActionLookups, [1, 2]);

    // No change, no event.
    eventBus.dispatch('pagechanging', {'pageNumber': 1, 'previous': 1});
    await _settle();
    expect(backend.events, hasLength(6));
  });

  test('PageOpen waits for the page to be rendered', () async {
    viewer.pageViews[0].renderingState = RenderingState.running;
    await manager.setDocument(formDocument());
    await _settle();
    expect(backend.names, ['Open']);

    // Rendering of another page is ignored.
    eventBus.dispatch('pagerendered', {'pageNumber': 2});
    await _settle();
    expect(backend.names, ['Open']);

    viewer.pageViews[0].renderingState = RenderingState.finished;
    eventBus.dispatch('pagerendered', {'pageNumber': 1});
    await _settle();
    expect(backend.names, ['Open', 'PageOpen:1']);
  });

  test('handles viewer commands from the sandbox', () async {
    final prints = <Object?>[];
    final downloads = <Object?>[];
    eventBus
      ..on('print', prints.add)
      ..on('download', downloads.add);
    await manager.setDocument(formDocument());
    await _settle();

    fromSandbox({'command': 'page-num', 'value': 2});
    expect(viewer.currentPageNumber, 3);
    fromSandbox({'command': 'FirstPage'});
    expect(viewer.currentPageNumber, 1);
    fromSandbox({'command': 'LastPage'});
    expect(viewer.currentPageNumber, 3);
    fromSandbox({'command': 'zoom', 'value': 'page-fit'});
    expect(viewer.currentScaleValue, 'page-fit');
    fromSandbox({'command': 'zoom', 'value': 1.5});
    expect(viewer.currentScaleValue, '1.5');
    fromSandbox({'command': 'layout', 'value': 'TwoPageLeft'});
    expect(viewer.spreadMode, SpreadMode.odd);
    fromSandbox({'command': 'NextPage'});
    fromSandbox({'command': 'PrevPage'});
    fromSandbox({'command': 'ZoomViewIn'});
    fromSandbox({'command': 'ZoomViewOut'});
    fromSandbox({'command': 'AutoScroll'});
    expect(viewer.calls,
        ['nextPage', 'previousPage', 'increaseScale', 'decreaseScale']);

    fromSandbox({'command': 'SaveAs'});
    expect(downloads, hasLength(1));
    expect((downloads.single! as Map)['source'], same(manager));

    fromSandbox({'command': 'print'});
    await _settle();
    expect(prints, isEmpty, reason: 'waits for the pages to be loaded');
    viewer.pagesCompleter.complete();
    await _settle();
    expect(prints, hasLength(1));

    // Events that don't come from the window are ignored.
    eventBus.dispatch('updatefromsandbox', {
      'source': manager,
      'detail': {'command': 'FirstPage'},
    });
    expect(viewer.currentPageNumber, 3);
  });

  test('ignores layout and zoom changes in presentation mode', () async {
    await manager.setDocument(formDocument());
    await _settle();
    viewer.isInPresentationMode = true;

    fromSandbox({'command': 'zoom', 'value': 'page-fit'});
    fromSandbox({'command': 'layout', 'value': 'TwoPageLeft'});
    fromSandbox({'command': 'ZoomViewIn'});
    expect(viewer.currentScaleValue, 'auto');
    expect(viewer.spreadMode, SpreadMode.none);
    expect(viewer.calls, isEmpty);
    fromSandbox({'command': 'page-num', 'value': 1});
    expect(viewer.currentPageNumber, 2);
  });

  test('updates rendered elements and the annotation storage', () async {
    final document = formDocument();
    await manager.setDocument(document);
    await _settle();

    final element = web.document.createElement('input')
      ..setAttribute('data-element-id', '10R');
    web.document.body!.append(element);
    addTearDown(() => element.remove());
    final received = <Object?>[];
    element.addEventListener(
      'updatefromsandbox',
      ((web.CustomEvent event) {
        received.add(event.detail.dartify());
      }).toJS,
    );

    fromSandbox({
      'id': '10R',
      'siblings': ['11R'],
      'value': 'hello',
    });
    expect(received, [
      {'value': 'hello'},
    ]);
    expect(document.annotationStorage.getValue('11R', null), {
      'value': 'hello',
    });

    // In presentation mode, focus changes are ignored.
    viewer.isInPresentationMode = true;
    fromSandbox({'id': '10R', 'focus': true});
    expect(received, hasLength(1));
  });

  test('forwards dispatcheventinsandbox and save/print events', () async {
    await manager.setDocument(formDocument());
    await _settle();
    backend.events.clear();

    eventBus.dispatch('dispatcheventinsandbox', {
      'source': null,
      'detail': {'id': '10R', 'name': 'Keystroke'},
    });
    await manager.dispatchWillSave();
    await manager.dispatchDidSave();
    await manager.dispatchDidPrint();
    expect(backend.names, ['Keystroke', 'WillSave', 'DidSave', 'DidPrint']);
  });

  test('dispatchWillPrint waits for WillPrintFinished', () async {
    await manager.setDocument(formDocument());
    await _settle();
    var finished = false;
    final willPrint = manager.dispatchWillPrint().then((_) => finished = true);
    await _settle();
    expect(backend.names.last, 'WillPrint');
    expect(finished, isFalse);

    fromSandbox({'command': 'WillPrintFinished'});
    await willPrint;
    expect(finished, isTrue);
  });

  test('dispatchWillPrint fails when scripting is destroyed', () async {
    await manager.setDocument(formDocument());
    await _settle();
    final willPrint = manager.dispatchWillPrint();
    await _settle();
    final destroy = manager.setDocument(null);
    // Unblock the 1s "close" timeout by simulating the pages destruction.
    eventBus.dispatch('pagesdestroy');
    await expectLater(willPrint, throwsStateError);
    await destroy;
  });

  test('pagesdestroy closes the document and setDocument(null) destroys',
      () async {
    await manager.setDocument(formDocument());
    await _settle();

    eventBus.dispatch('pagesdestroy');
    await _settle();
    expect(backend.names, ['Open', 'PageOpen:1', 'PageClose:1', 'WillClose']);

    await manager.setDocument(null);
    expect(backend.destroyed, 1);
    expect(manager.ready, isFalse);
    await manager.destroyPromise;

    // Listeners were removed.
    viewer.currentPageNumber = 2;
    fromSandbox({'command': 'FirstPage'});
    expect(viewer.currentPageNumber, 2);
    await manager.dispatchWillSave();
    expect(backend.events, hasLength(4));
  });

  test('a failing sandbox creation destroys the scripting', () async {
    backend.failCreate = true;
    await manager.setDocument(formDocument());
    expect(backend.destroyed, 1);
    await manager.dispatchWillPrint(); // Returns immediately.
    expect(backend.events, isEmpty);
  });

  group('GenericScripting', () {
    test('delegates to the backend and its send callback', () async {
      final sandbox = _FakeSandbox();
      final sent = <Map<String, Object?>>[];
      ScriptingSandboxSend? capturedSend;
      final scripting = GenericScripting(
        backendFactory: (send) {
          capturedSend = send;
          return sandbox;
        },
        send: sent.add,
      );
      await scripting.createSandbox({'objects': null});
      expect(sandbox.log, ['create']);
      await scripting.dispatchEventInSandbox({'name': 'Open'});
      expect(sandbox.log, ['create'], reason: 'dispatched asynchronously');
      await _settle();
      expect(sandbox.log, ['create', 'dispatch:Open']);
      await scripting.destroySandbox();
      expect(sandbox.log.last, 'nuke');

      capturedSend!({'command': 'FirstPage'});
      expect(sent, [
        {'command': 'FirstPage'},
      ]);
    });

    test('default send dispatches a window event', () async {
      final details = <Object?>[];
      final listener = ((web.CustomEvent event) {
        details.add(event.detail.dartify());
      }).toJS;
      web.window.addEventListener('updatefromsandbox', listener);
      addTearDown(
        () => web.window.removeEventListener('updatefromsandbox', listener),
      );
      dispatchUpdateFromSandboxEvent({'command': 'zoom', 'value': 2});
      expect(details, [
        {'command': 'zoom', 'value': 2},
      ]);
    });

    test('the default backend is unsupported', () async {
      final unsupported = PDFScriptingManager(
        eventBus: eventBus,
        externalServices: _Services(GenericScripting.new),
        docProperties: docProperties,
      )..setViewer(viewer);
      await unsupported.setDocument(formDocument());
      expect(unsupported.ready, isFalse);
      await unsupported.dispatchWillPrint(); // No scripting: returns.
      await expectLater(
        GenericScripting().createSandbox(const {}),
        throwsUnsupportedError,
      );
    });
  });

  test('PDFDocumentScriptingAdapter wraps a real document', () async {
    final proxy = await getDocument(_tinyPdf()).promise;
    addTearDown(proxy.destroy);

    final plain = PDFDocumentScriptingAdapter(proxy);
    expect(plain.numPages, 1);
    expect(plain.annotationStorage, same(proxy.annotationStorage));
    expect(await plain.getFieldObjects(), isNull);
    expect(await plain.getJSActions(), isNull);
    expect(await plain.hasJSActions(), isFalse);
    expect(await (await plain.getPage(1)).getJSActions(), isNull);
    // Without scripting data, no sandbox is created.
    await manager.setDocument(plain);
    expect(services.calls, 0);

    final adapter = PDFDocumentScriptingAdapter(
      proxy,
      jsActions: () async => {
        'Open': ['1'],
      },
      pageJSActions: (pageNumber) async => {
        'PageOpen': ['page $pageNumber'],
      },
      downloadLength: () async => 99,
    );
    await manager.setDocument(adapter);
    await _settle();
    expect(backend.names, ['Open', 'PageOpen:1']);
    expect(backend.events[1]['actions'], {
      'PageOpen': ['page 1'],
    });
    final docInfo = backend.created.single['docInfo']! as Map;
    expect(docInfo['filesize'], 99);
    expect(docInfo['numPages'], 1);
    await expectLater(adapter.getPage(2), throwsRangeError);
    await manager.setDocument(null);
  });
}

Uint8List _tinyPdf() {
  final output = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  void object(int number, String body) {
    offsets.add(latin1.encode(output.toString()).length);
    output.write('$number 0 obj\n$body\nendobj\n');
  }

  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  object(3, '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] >>');
  final xrefOffset = latin1.encode(output.toString()).length;
  output.write('xref\n0 4\n0000000000 65535 f \n');
  for (final offset in offsets) {
    output.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  output.write('trailer\n<< /Size 4 /Root 1 0 R >>\n'
      'startxref\n$xrefOffset\n%%EOF\n');
  return Uint8List.fromList(latin1.encode(output.toString()));
}

final class _FakeSandbox implements SandboxBackend {
  final List<String> log = [];

  @override
  void create(Map<String, Object?> data) => log.add('create');

  @override
  void dispatchEvent(Map<String, Object?> event) =>
      log.add('dispatch:${event['name']}');

  @override
  void nukeSandbox() => log.add('nuke');
}
