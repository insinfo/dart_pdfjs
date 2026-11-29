@TestOn('browser')
library;

import 'dart:async';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/event_utils.dart';
import '../../example/src/pdf_page_view.dart';
import '../../example/src/pdf_rendering_queue.dart';
import '../../example/src/renderable_view.dart';
import '../../example/src/ui_utils.dart';
import 'viewer_test_utils.dart';

void main() {
  late PDFDocumentProxy document;
  late web.HTMLDivElement container;
  late EventBus eventBus;
  late EventRecorder recorder;

  setUpAll(() async {
    installViewerTestCss();
    document = await getDocument(buildTestPdf(const [
      TestPdfPage(width: 200, height: 300),
      TestPdfPage(width: 300, height: 200, rotate: 90),
    ])).promise;
  });

  tearDownAll(() async {
    await document.destroy();
  });

  setUp(() {
    container = web.document.createElement('div') as web.HTMLDivElement
      ..className = 'pdfViewer';
    web.document.body!.append(container);
    eventBus = EventBus();
    recorder = EventRecorder(eventBus, const [
      'pagerender',
      'pagerendered',
      'textlayerrendered',
      'annotationlayerrendered',
    ]);
  });

  tearDown(() => container.remove());

  Future<PDFPageView> createPageView({
    int pageNumber = 1,
    double scale = 1,
    num? maxCanvasPixels,
    int textLayerMode = TextLayerMode.enable,
    int annotationMode = AnnotationMode.enableForms,
    PDFRenderingQueue? renderingQueue,
  }) async {
    final page = await document.getPage(pageNumber);
    final pageView = PDFPageView(PDFPageViewOptions(
      container: container,
      eventBus: eventBus,
      id: pageNumber,
      scale: scale,
      defaultViewport:
          page.getViewport(scale: scale * PixelsPerInch.PDF_TO_CSS_UNITS),
      renderingQueue: renderingQueue,
      maxCanvasPixels: maxCanvasPixels,
      textLayerMode: textLayerMode,
      annotationMode: annotationMode,
      minDurationToUpdateCanvas: Duration.zero,
    ));
    pageView.setPdfPage(page);
    return pageView;
  }

  test('creates the page element with its attributes and dimensions', () async {
    final pageView = await createPageView(scale: 1.5);
    final div = pageView.div;
    expect(div.className, 'page');
    expect(div.getAttribute('data-page-number'), '1');
    expect(div.getAttribute('role'), 'region');
    expect(div.getAttribute('data-l10n-id'), 'pdfjs-page-landmark');
    expect(div.getAttribute('data-l10n-args'), '{"page":1}');
    expect(identical(div.parentElement, container) || div.parentNode != null,
        isTrue);
    // Standalone page views set the initial scale factor on the container.
    expect(
      container.style.getPropertyValue('--scale-factor'),
      '${1.5 * PixelsPerInch.PDF_TO_CSS_UNITS}',
    );
    expect(div.style.width, contains('--total-scale-factor'));
    expect(pageView.width, closeTo(200 * 1.5 * 4 / 3, 1e-9));
    expect(pageView.height, closeTo(300 * 1.5 * 4 / 3, 1e-9));
    // The CSS layout matches the viewport size.
    final rect = div.getBoundingClientRect();
    expect(rect.width - 18, closeTo(pageView.width, 1));
    expect(rect.height - 18, closeTo(pageView.height, 1));
    expect(pageView.renderingState, RenderingState.initial);
    expect(pageView.renderingId, 'page1');
  });

  test('applies the intrinsic page rotation and flips the dimensions',
      () async {
    final pageView = await createPageView(pageNumber: 2);
    expect(pageView.pdfPageRotate, 90);
    expect(pageView.viewport.rotation, 90);
    // A 300x200 page rotated by 90 degrees is displayed as 200x300.
    expect(pageView.width, closeTo(200 * 4 / 3, 1e-9));
    expect(pageView.height, closeTo(300 * 4 / 3, 1e-9));
  });

  test('update changes the scale and rotation of the viewport', () async {
    final pageView = await createPageView();
    pageView.update(scale: 2);
    expect(pageView.scale, 2);
    expect(pageView.viewport.scale, closeTo(2 * 4 / 3, 1e-9));
    expect(container.style.getPropertyValue('--scale-factor'),
        '${2 * PixelsPerInch.PDF_TO_CSS_UNITS}');

    pageView.update(rotation: 90);
    expect(pageView.rotation, 90);
    expect(pageView.viewport.rotation, 90);
    expect(pageView.width, closeTo(300 * 2 * 4 / 3, 1e-9));
    expect(pageView.height, closeTo(200 * 2 * 4 / 3, 1e-9));

    // A zero scale keeps the current scale.
    pageView.update(rotation: 0);
    expect(pageView.scale, 2);
  });

  test('draws the canvas and the text layer and dispatches the events',
      () async {
    final pageView = await createPageView();
    final rendered = recorder.next('pagerendered');
    final textLayer = recorder.next('textlayerrendered');
    await pageView.draw();
    final event = await rendered;
    expect(event['pageNumber'], 1);
    expect(event['cssTransform'], isFalse);
    expect(event['isDetailView'], isFalse);
    expect(identical(event['source'], pageView), isTrue);
    expect(recorder.named('pagerender'), hasLength(1));
    expect(pageView.renderingState, RenderingState.finished);

    final div = pageView.div;
    expect(div.getAttribute('data-loaded'), 'true');
    final wrapper = div.querySelector('.canvasWrapper');
    expect(wrapper, isNotNull);
    final canvas = wrapper!.querySelector('canvas') as web.HTMLCanvasElement?;
    expect(canvas, isNotNull);
    expect(canvas!.getAttribute('role'), 'presentation');
    final ratio = web.window.devicePixelRatio;
    expect(canvas.width, closeTo(pageView.width * ratio, ratio + 1));
    expect(canvas.height, closeTo(pageView.height * ratio, ratio + 1));
    expect(pageView.thumbnailCanvas, canvas);

    expect((await textLayer)['pageNumber'], 1);
    // The layers are ordered: canvasWrapper, textLayer, annotationLayer.
    await recorder.next('annotationlayerrendered', includePast: true);
    final classes = [
      for (var i = 0; i < div.children.length; i++)
        div.children.item(i)!.className,
    ];
    expect(classes.indexOf('canvasWrapper'), 0);
    expect(classes.indexOf('textLayer'), greaterThan(0));
    expect(
      classes.indexOf('annotationLayer'),
      greaterThan(classes.indexOf('textLayer')),
    );
  });

  test('disabled text and annotation layers are not created', () async {
    final pageView = await createPageView(
      textLayerMode: TextLayerMode.disable,
      annotationMode: AnnotationMode.disable,
    );
    await pageView.draw();
    expect(pageView.textLayer, isNull);
    expect(pageView.annotationLayer, isNull);
    expect(pageView.div.querySelector('.textLayer'), isNull);
  });

  test('reset removes the layers unless they are kept', () async {
    final pageView = await createPageView();
    await pageView.draw();
    await recorder.next('textlayerrendered', includePast: true);
    final textLayerDiv = pageView.textLayer!.div;

    pageView.reset(keepTextLayer: true, keepCanvasWrapper: true);
    expect(pageView.renderingState, RenderingState.initial);
    expect(pageView.div.hasAttribute('data-loaded'), isFalse);
    expect(pageView.div.contains(textLayerDiv), isTrue);
    expect(textLayerDiv.hasAttribute('hidden'), isTrue);
    expect(pageView.div.querySelector('.canvasWrapper'), isNotNull);
    expect(pageView.canvas, isNotNull);

    pageView.reset();
    expect(pageView.textLayer, isNull);
    expect(pageView.canvas, isNull);
    expect(pageView.div.children.length, 0);
  });

  test('CSS-only zooming transforms the existing canvas', () async {
    // `maxCanvasPixels: 0` selects CSS-only zooming.
    final pageView = await createPageView(maxCanvasPixels: 0);
    await pageView.draw();
    final canvas = pageView.canvasElement!;
    // The canvas has the originally intended size of the page.
    expect(
        canvas.width, closeTo(pageView.width * web.window.devicePixelRatio, 2));

    final rendered = recorder.next(
      'pagerendered',
      test: (event) => event['cssTransform'] == true,
    );
    pageView.update(scale: 2, rotation: 90);
    final event = await rendered;
    expect(event['cssTransform'], isTrue);
    // The page wasn't re-rendered, only transformed.
    expect(identical(pageView.canvasElement, canvas), isTrue);
    expect(pageView.renderingState, RenderingState.finished);
    expect(canvas.style.transform, startsWith('rotate(90deg) scale('));
  });

  test('postponed drawing keeps the layers and finishes later', () async {
    final pageView = await createPageView();
    await pageView.draw();
    pageView.update(scale: 1.5, drawingDelay: 400);
    // The canvas is kept, CSS-scaled, until the delayed re-rendering.
    expect(pageView.canvas, isNotNull);
    expect(pageView.renderingState, RenderingState.finished);
    pageView.update(scale: 1.5);
    expect(pageView.renderingState, RenderingState.initial);
  });

  test('restricted scaling creates a detail view for the visible area',
      () async {
    final pageView = await createPageView(scale: 4, maxCanvasPixels: 10000);
    await pageView.draw();
    expect(pageView.detailView, isNull);
    pageView.updateVisibleArea(
      const VisibleArea(minX: 0, minY: 0, maxX: 100, maxY: 100),
    );
    expect(pageView.detailView, isNotNull);
    expect(pageView.detailView!.renderingId, 'detail1');
    expect(pageView.detailView!.renderingState, RenderingState.initial);
    pageView.updateVisibleArea(null);
    expect(pageView.detailView, isNull);
  });

  test('page labels and page numbers update the attributes', () async {
    final pageView = await createPageView();
    pageView.setPageLabel('iv');
    expect(pageView.pageLabel, 'iv');
    expect(pageView.div.getAttribute('data-page-label'), 'iv');
    expect(pageView.div.getAttribute('data-l10n-args'), '{"page":"iv"}');
    pageView.setPageLabel(null);
    expect(pageView.div.hasAttribute('data-page-label'), isFalse);
    expect(pageView.div.getAttribute('data-l10n-args'), '{"page":1}');

    pageView.updatePageNumber(5);
    expect(pageView.id, 5);
    expect(pageView.renderingId, 'page5');
    expect(pageView.div.getAttribute('data-page-number'), '5');
    expect(pageView.textHighlighter.pageIndex, 4);
  });

  test('getPagePoint converts viewport to PDF coordinates', () async {
    final pageView = await createPageView();
    final point = pageView.getPagePoint(0, 0);
    expect(point[0], closeTo(0, 1e-9));
    expect(point[1], closeTo(300, 1e-9));
  });

  test('integrates with the rendering queue priority', () async {
    final queue = PDFRenderingQueue();
    final pageView = await createPageView(renderingQueue: queue);
    final rendered = recorder.next('pagerendered');
    expect(queue.renderView(pageView), isTrue);
    expect(queue.isHighestPriority(pageView), isTrue);
    await rendered;
    expect(pageView.renderingState, RenderingState.finished);
    expect(queue.renderView(pageView), isFalse);
    // Let the queue look for the next view before disposing it.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    queue.dispose();
  });

  test('draw without a page fails and finishes', () async {
    final page = await document.getPage(1);
    final pageView = PDFPageView(PDFPageViewOptions(
      container: container,
      eventBus: eventBus,
      id: 1,
      defaultViewport: page.getViewport(scale: 1),
    ));
    await expectLater(pageView.draw(), throwsStateError);
    expect(pageView.renderingState, RenderingState.finished);
  });

  test('clone copies the options and the page', () async {
    final pageView = await createPageView(scale: 1.25);
    final clone = pageView.clone(3);
    expect(clone.id, 3);
    expect(clone.scale, 1.25);
    expect(identical(clone.pdfPage, pageView.pdfPage), isTrue);
    expect(clone.div.parentNode, isNull);
  });
}
