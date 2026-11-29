@TestOn('browser')
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/event_utils.dart';
import '../../example/src/pdf_link_service.dart';
import '../../example/src/pdf_single_page_viewer.dart';
import '../../example/src/pdf_viewer.dart';
import '../../example/src/renderable_view.dart';
import '../../example/src/ui_utils.dart';
import '../../example/src/viewer_document.dart';
import 'viewer_test_utils.dart';

void main() {
  late PDFDocumentProxy proxy;
  late PDFDocumentProxy textProxy;
  late TestViewerDom dom;
  late EventBus eventBus;
  late EventRecorder recorder;
  final viewers = <PDFViewer>[];

  setUpAll(() async {
    installViewerTestCss();
    proxy = await getDocument(buildTestPdf(
      [
        for (var i = 0; i < 6; i++) const TestPdfPage(width: 200, height: 300),
        const TestPdfPage(width: 400, height: 200),
      ],
      language: 'pt-BR',
    )).promise;
    textProxy = await getDocument(buildTestPdf(const [
      TestPdfPage(content: 'BT /F1 12 Tf 10 100 Td (Hello) Tj ET'),
      TestPdfPage(content: 'BT /F1 12 Tf 10 100 Td (World) Tj ET'),
    ])).promise;
  });

  tearDownAll(() async {
    await proxy.destroy();
    await textProxy.destroy();
  });

  setUp(() {
    dom = TestViewerDom();
    eventBus = EventBus();
    recorder = EventRecorder(eventBus, const [
      'pagesinit',
      'pagesloaded',
      'pagechanging',
      'pagerendered',
      'scalechanging',
      'rotationchanging',
      'scrollmodechanged',
      'spreadmodechanged',
      'updateviewarea',
      'pagesdestroy',
      'printingallowed',
    ]);
  });

  tearDown(() {
    for (final viewer in viewers) {
      viewer.setDocument(null);
    }
    viewers.clear();
    dom.dispose();
  });

  Future<PDFViewer> createViewer({
    PDFDocumentProxy? document,
    bool singlePage = false,
    bool enablePrintAutoRotate = false,
    bool removePageBorders = false,
    PDFLinkService? linkService,
  }) async {
    final options = PDFViewerOptions(
      container: dom.container,
      eventBus: eventBus,
      linkService: linkService,
      enablePrintAutoRotate: enablePrintAutoRotate,
      removePageBorders: removePageBorders,
      minDurationToUpdateCanvas: 0,
    );
    final viewer =
        singlePage ? PDFSinglePageViewer(options) : PDFViewer(options);
    viewers.add(viewer);
    final pagesInit = recorder.next('pagesinit');
    viewer.setDocument(PdfJsViewerDocument(document ?? proxy));
    await pagesInit;
    return viewer;
  }

  double pageWidth(PDFViewer viewer, int index) =>
      viewer.getPageView(index)!.div.getBoundingClientRect().width;

  test('setDocument creates one page view per page', () async {
    final viewer = await createViewer();
    expect(viewer.pagesCount, 7);
    expect(dom.viewer.querySelectorAll('.page').length, 7);
    expect(viewer.currentPageNumber, 1);
    expect(viewer.getPageView(0)!.pdfPage, isNotNull);
    expect(web.document.getElementById('hiddenCopyElement'), isNotNull);
    expect(recorder.named('printingallowed').single['isAllowed'], isTrue);
    expect(viewer.printingAllowed, isTrue);

    final loaded = await recorder.next('pagesloaded', includePast: true);
    expect(loaded['pagesCount'], 7);
    await viewer.pagesPromise;
    expect(viewer.pageViewsReady, isTrue);
    expect(viewer.hasEqualPageSizes, isFalse);
    // The document language is applied to the viewer.
    await Future<void>.delayed(Duration.zero);
    expect(dom.viewer.lang, 'pt-BR');
  });

  test('renders the visible pages through the rendering queue', () async {
    final viewer = await createViewer();
    final rendered = await recorder.next(
      'pagerendered',
      test: (event) => event['pageNumber'] == 1,
      includePast: true,
    );
    expect(rendered['cssTransform'], isFalse);
    expect(await viewer.onePageRendered, isA<double>());
    expect(viewer.getPageView(0)!.renderingState, RenderingState.finished);
    expect(viewer.getCachedPageViews(), contains(viewer.getPageView(0)));
    // Invisible pages, far below the viewport, are not rendered.
    expect(viewer.getPageView(6)!.renderingState, RenderingState.initial);
  });

  test('numeric and preset scales resize the pages', () async {
    final viewer = await createViewer();
    viewer.currentScale = 2;
    expect(viewer.currentScale, 2);
    expect(viewer.currentScaleValue, '2');
    final scaleEvent = recorder.named('scalechanging').last;
    expect(scaleEvent['scale'], 2);
    expect(scaleEvent['presetValue'], isNull);
    expect(pageWidth(viewer, 0) - 18, closeTo(200 * 2 * 4 / 3, 1));
    expect(
      dom.viewer.style.getPropertyValue('--scale-factor'),
      '${2 * 4 / 3}',
    );

    viewer.currentScaleValue = 'page-width';
    final expected =
        (dom.container.clientWidth - scrollbarPadding) / (200 * 4 / 3);
    expect(viewer.currentScale, closeTo(expected, 1e-9));
    expect(viewer.currentScaleValue, 'page-width');
    expect(recorder.named('scalechanging').last['presetValue'], 'page-width');

    viewer.currentScaleValue = 'page-fit';
    final fitHeight =
        (dom.container.clientHeight - verticalPadding) / (300 * 4 / 3);
    expect(viewer.currentScale, closeTo(math.min(expected, fitHeight), 1e-9));

    viewer.currentScaleValue = 'auto';
    expect(
        viewer.currentScale, closeTo(math.min(expected, maxAutoScale), 1e-9));

    viewer.currentScaleValue = 'page-actual';
    expect(viewer.currentScale, 1);
  });

  test('increaseScale/decreaseScale follow the zoom steps', () async {
    final viewer = await createViewer();
    viewer.currentScale = 1;
    viewer.increaseScale();
    expect(viewer.currentScale, 1.1);
    // 1.1 * 1.1 = 1.21 -> 1.3, then 1.3 * 1.1 = 1.43 -> 1.5 (rounded up).
    viewer.increaseScale(steps: 2);
    expect(viewer.currentScale, 1.5);
    // 1.5 / 1.1 = 1.36 -> 1.3 (rounded down).
    viewer.decreaseScale();
    expect(viewer.currentScale, 1.3);
    viewer.updateScale(scaleFactor: 2);
    expect(viewer.currentScale, 2.6);
    viewer.currentScale = 0.1;
    viewer.decreaseScale();
    expect(viewer.currentScale, minScale);
    expect(() => viewer.updateScale(), throwsArgumentError);
  });

  test('pagesRotation rotates all the pages', () async {
    final viewer = await createViewer();
    viewer.currentScale = 1;
    final before = viewer.getPageView(0)!;
    expect(before.width, closeTo(200 * 4 / 3, 1e-9));
    viewer.pagesRotation = 90;
    expect(viewer.pagesRotation, 90);
    expect(before.width, closeTo(300 * 4 / 3, 1e-9));
    expect(before.height, closeTo(200 * 4 / 3, 1e-9));
    final event = recorder.named('rotationchanging').single;
    expect(event['pagesRotation'], 90);
    expect(event['pageNumber'], 1);

    viewer.pagesRotation = -90;
    expect(viewer.pagesRotation, 270);
    expect(() => viewer.pagesRotation = 45, throwsArgumentError);
  });

  test('currentPageNumber scrolls to the page and dispatches pagechanging',
      () async {
    final viewer = await createViewer();
    viewer.currentScale = 1;
    viewer.currentPageNumber = 3;
    expect(viewer.currentPageNumber, 3);
    final event = recorder.named('pagechanging').last;
    expect(event['pageNumber'], 3);
    expect(event['previous'], 1);
    final pageDiv = viewer.getPageView(2)!.div;
    expect(
      dom.container.scrollTop,
      closeTo(pageDiv.offsetTop + pageDiv.clientTop, 2),
    );

    // Invalid page numbers are ignored.
    viewer.currentPageNumber = 42;
    expect(viewer.currentPageNumber, 3);

    // The scroll handler updates the view area and the location.
    final viewArea = await recorder.next('updateviewarea');
    final location = viewArea['location']! as Map<Object?, Object?>;
    expect(location['pageNumber'], 3);
    expect(location['pdfOpenParams'], startsWith('#page=3&zoom=100,'));
    expect(viewer.location!.pageNumber, 3);
  });

  test('nextPage/previousPage navigate and stop at the bounds', () async {
    final viewer = await createViewer();
    expect(viewer.previousPage(), isFalse);
    expect(viewer.nextPage(), isTrue);
    expect(viewer.currentPageNumber, 2);
    viewer.currentPageNumber = 7;
    expect(viewer.nextPage(), isFalse);
    expect(viewer.previousPage(), isTrue);
    expect(viewer.currentPageNumber, 6);
  });

  test('page labels map to page numbers', () async {
    final viewer = await createViewer();
    final labels = ['i', 'ii', '1', '2', '3', '4', '5'];
    viewer.setPageLabels(labels);
    expect(viewer.pageLabelToPageNumber('ii'), 2);
    expect(viewer.pageLabelToPageNumber('x'), isNull);
    expect(viewer.getPageView(1)!.pageLabel, 'ii');
    viewer.currentPageLabel = '1';
    expect(viewer.currentPageNumber, 3);
    expect(viewer.currentPageLabel, '1');
    expect(recorder.named('pagechanging').last['pageLabel'], '1');

    // Invalid labels are rejected.
    viewer.setPageLabels(['a']);
    expect(viewer.currentPageLabel, isNull);
  });

  test('scroll modes toggle the layout classes', () async {
    final viewer = await createViewer();
    viewer.scrollMode = ScrollMode.horizontal;
    expect(dom.viewer.classList.contains('scrollHorizontal'), isTrue);
    expect(recorder.named('scrollmodechanged').last['mode'],
        ScrollMode.horizontal);
    final first = viewer.getPageView(0)!.div.getBoundingClientRect();
    final second = viewer.getPageView(1)!.div.getBoundingClientRect();
    expect(second.left, greaterThan(first.left));
    expect(second.top, closeTo(first.top, 1));

    viewer.scrollMode = ScrollMode.wrapped;
    expect(dom.viewer.classList.contains('scrollHorizontal'), isFalse);
    expect(dom.viewer.classList.contains('scrollWrapped'), isTrue);

    viewer.scrollMode = ScrollMode.page;
    expect(dom.viewer.querySelectorAll('.page').length, 1);
    viewer.currentPageNumber = 4;
    final pages = dom.viewer.querySelectorAll('.page');
    expect(pages.length, 1);
    expect(
      (pages.item(0)! as web.Element).getAttribute('data-page-number'),
      '4',
    );

    viewer.scrollMode = ScrollMode.vertical;
    expect(dom.viewer.querySelectorAll('.page').length, 7);
    expect(viewer.currentPageNumber, 4);
    expect(() => viewer.scrollMode = 42, throwsArgumentError);
  });

  test('spread modes group the pages in spreads', () async {
    final viewer = await createViewer();
    viewer.spreadMode = SpreadMode.odd;
    expect(recorder.named('spreadmodechanged').last['mode'], SpreadMode.odd);
    var spreads = dom.viewer.querySelectorAll('.spread');
    expect(spreads.length, 4);
    expect((spreads.item(0)! as web.Element).children.length, 2);
    expect((spreads.item(3)! as web.Element).children.length, 1);

    viewer.spreadMode = SpreadMode.even;
    spreads = dom.viewer.querySelectorAll('.spread');
    expect(spreads.length, 4);
    expect((spreads.item(0)! as web.Element).children.length, 1);
    expect((spreads.item(1)! as web.Element).children.length, 2);

    // In page mode only the current spread is displayed.
    viewer
      ..spreadMode = SpreadMode.odd
      ..scrollMode = ScrollMode.page
      ..currentPageNumber = 4;
    final pages = dom.viewer.querySelectorAll('.page');
    expect(pages.length, 2);
    expect(
      (pages.item(0)! as web.Element).getAttribute('data-page-number'),
      '3',
    );

    viewer.spreadMode = SpreadMode.none;
    expect(dom.viewer.querySelectorAll('.spread').length, 0);
    expect(() => viewer.spreadMode = 7, throwsArgumentError);
  });

  test('spread navigation advances by whole spreads when visible', () async {
    final viewer = await createViewer();
    viewer
      ..spreadMode = SpreadMode.odd
      ..currentScaleValue = 'page-fit';
    viewer.currentPageNumber = 1;
    viewer.update();
    expect(viewer.nextPage(), isTrue);
    expect(viewer.currentPageNumber, 3);
    // Page 3 is a left-hand side page: going back shows the previous spread
    // through its right-hand side page.
    expect(viewer.previousPage(), isTrue);
    expect(viewer.currentPageNumber, 2);
    expect(viewer.previousPage(), isTrue);
    expect(viewer.currentPageNumber, 1);
  });

  test('scrollPageIntoView handles explicit destinations', () async {
    final viewer = await createViewer();
    viewer.currentScale = 1;
    viewer.scrollPageIntoView(const PDFViewerScrollRequest(
      pageNumber: 2,
      destination: [
        null,
        {'name': 'XYZ'},
        0,
        150,
        2,
      ],
    ));
    expect(viewer.currentPageNumber, 2);
    expect(viewer.currentScale, 2);
    final pageDiv = viewer.getPageView(1)!.div;
    // y=150 (of 300) is the middle of the page, at the top of the container.
    expect(
      dom.container.scrollTop,
      closeTo(pageDiv.offsetTop + pageDiv.clientTop + 150 * 2 * 4 / 3, 2),
    );

    viewer.scrollPageIntoView(const PDFViewerScrollRequest(
      pageNumber: 1,
      destination: [
        null,
        {'name': 'Fit'},
      ],
    ));
    expect(viewer.currentScaleValue, 'page-fit');
    expect(viewer.currentPageNumber, 1);

    viewer.scrollPageIntoView(const PDFViewerScrollRequest(
      pageNumber: 1,
      destination: [
        null,
        {'name': 'FitH'},
        100,
      ],
      ignoreDestinationZoom: true,
    ));
    expect(viewer.currentScaleValue, 'page-fit');
  });

  test('works with the link service', () async {
    final linkService = PDFLinkService(eventBus: eventBus);
    final viewer = await createViewer(linkService: linkService);
    linkService
      ..setViewer(viewer)
      ..setDocument(CallbackPDFLinkDocument(
        pagesCount: 7,
        getDestination: (name) => null,
        cachedPageNumber: (reference) => null,
        getPageIndex: (reference) => 0,
      ));
    linkService.goToPage(5);
    expect(viewer.currentPageNumber, 5);
    linkService.setHash('page=2&zoom=150');
    expect(viewer.currentPageNumber, 2);
    expect(viewer.currentScale, 1.5);
  });

  test('getPagesOverview reports the page sizes for printing', () async {
    final viewer = await createViewer(enablePrintAutoRotate: true);
    await viewer.pagesPromise;
    final overview = viewer.getPagesOverview();
    expect(overview, hasLength(7));
    expect(overview.first.width, 200);
    expect(overview.first.height, 300);
    expect(overview.first.rotation, 0);
    // The landscape page is rotated to the initial (portrait) orientation.
    expect(overview.last.width, 200);
    expect(overview.last.height, 400);
    expect(overview.last.rotation, -90);
  });

  test('getAllText extracts the text of every page', () async {
    final viewer = await createViewer(document: textProxy);
    final text = await viewer.getAllText();
    expect(text, 'Hello\nWorld');
  });

  test('removePageBorders and setDocument(null) reset the view', () async {
    final viewer = await createViewer(removePageBorders: true);
    expect(dom.viewer.classList.contains('removePageBorders'), isTrue);
    viewer.setDocument(null);
    expect(recorder.named('pagesdestroy'), hasLength(1));
    expect(viewer.pagesCount, 0);
    expect(dom.viewer.children.length, 0);
    expect(viewer.pagesPromise, isNull);
    expect(web.document.getElementById('hiddenCopyElement'), isNull);
  });

  test('optional content changes refresh the pages', () async {
    final viewer = await createViewer();
    await viewer.onePageRendered;
    final config = await viewer.optionalContentConfigPromise;
    expect(config, isNotNull);
    final changed = recorder.next('pagerendered', includePast: false);
    viewer.optionalContentConfigPromise = Future.value(config);
    expect(
        viewer.getPageView(0)!.renderingState, isNot(RenderingState.finished));
    await changed;
  });

  group('PDFSinglePageViewer', () {
    test('displays a single page and ignores scroll/spread modes', () async {
      final viewer = await createViewer(singlePage: true);
      expect(viewer.scrollMode, ScrollMode.page);
      expect(dom.viewer.querySelectorAll('.page').length, 1);
      viewer
        ..scrollMode = ScrollMode.wrapped
        ..spreadMode = SpreadMode.odd;
      expect(viewer.scrollMode, ScrollMode.page);
      expect(viewer.spreadMode, SpreadMode.none);
      expect(recorder.named('scrollmodechanged'), isEmpty);

      expect(viewer.nextPage(), isTrue);
      expect(viewer.currentPageNumber, 2);
      final pages = dom.viewer.querySelectorAll('.page');
      expect(pages.length, 1);
      expect(
        (pages.item(0)! as web.Element).getAttribute('data-page-number'),
        '2',
      );
    });
  });
}
