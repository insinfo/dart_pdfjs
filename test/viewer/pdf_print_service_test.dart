@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:dart_pdfjs/src/core/operator_list.dart' show OperatorList;
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/overlay_manager.dart';
import '../../example/src/pdf_print_service.dart';
import '../../example/src/print_utils.dart';

Uint8List _paintedPdf({int pages = 1}) {
  const content = '1 0 0 rg 10 10 30 30 re f';
  final output = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[0];
  var length = latin1.encode(output.toString()).length;

  void object(int number, String body) {
    offsets.add(length);
    final value = '$number 0 obj\n$body\nendobj\n';
    output.write(value);
    length += latin1.encode(value).length;
  }

  final kids = [for (var i = 0; i < pages; i++) '${3 + 2 * i} 0 R'].join(' ');
  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [$kids] /Count $pages >>');
  for (var i = 0; i < pages; i++) {
    object(
      3 + 2 * i,
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] '
      '/Resources << >> /Contents ${4 + 2 * i} 0 R >>',
    );
    object(
      4 + 2 * i,
      '<< /Length ${content.length} >>\nstream\n$content\nendstream',
    );
  }
  final size = 3 + 2 * pages;
  final xrefOffset = length;
  output
    ..write('xref\n0 $size\n')
    ..write('0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    output.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  output.write(
    'trailer\n<< /Size $size /Root 1 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );
  return Uint8List.fromList(latin1.encode(output.toString()));
}

final class _XfaDocument implements XfaPrintDocument {
  _XfaDocument(this.allXfaHtml);

  @override
  final Map<String, dynamic>? allXfaHtml;

  @override
  final AnnotationStorage annotationStorage = AnnotationStorage();
}

final class _PureXfaDocument implements PrintDocument {
  _PureXfaDocument(this.allXfaHtml);

  @override
  final Map<String, dynamic>? allXfaHtml;

  @override
  final AnnotationStorage annotationStorage = AnnotationStorage();

  @override
  bool get isPureXfa => true;

  @override
  int get numPages => 1;

  @override
  Future<PDFPageProxy> getPage(int pageNumber) =>
      throw UnimplementedError('not used for XFA');

  @override
  Future<OptionalContentConfig?> getOptionalContentConfig({
    String intent = 'display',
  }) async =>
      null;
}

Map<String, dynamic> _xfaHtml() => <String, dynamic>{
      'name': 'div',
      'children': [
        {
          'name': 'div',
          'attributes': {
            'class': ['xfaPage'],
            'style': {'width': '200px', 'height': '100px'},
          },
          'children': [
            {
              'name': 'span',
              'attributes': {'id': 'x1'},
              'value': 'Hello XFA',
            },
          ],
        },
      ],
    };

const _factory = PDFPrintServiceFactory();

/// Records the render parameters and paints the red square of the test PDF.
///
/// The print service is tested independently of the canvas backend: only the
/// plumbing (canvas size, transform, intent, storage) matters here.
final class _RecordingRenderer implements PDFPageRenderer {
  _RecordingRenderer(this.log);

  final List<RenderParameters> log;

  @override
  void render(OperatorList operatorList, RenderParameters parameters) {
    log.add(parameters);
    final ctx = parameters.canvasContext as web.CanvasRenderingContext2D;
    final t = parameters.transform!;
    ctx.save();
    ctx.setTransform(t[0].toDouble().toJS, t[1], t[2], t[3], t[4], t[5]);
    ctx.fillStyle = 'rgb(255, 0, 0)'.toJS;
    // The square spans [10, 40] in PDF space (y flipped by the viewport).
    ctx.fillRect(10, 10, 30, 30);
    ctx.restore();
  }

  @override
  void cancel([dynamic reason]) {}
}

void main() {
  late OverlayManager overlayManager;
  late web.HTMLDialogElement dialog;
  late web.HTMLDivElement printContainer;
  late PDFDocumentProxy document;
  final renders = <RenderParameters>[];

  setUpAll(() async {
    overlayManager = OverlayManager();
    dialog = web.document.createElement('dialog') as web.HTMLDialogElement
      ..id = 'printServiceDialog'
      ..innerHTML = '<progress max="100" value="0"></progress>'
              '<span class="relative-progress"></span>'
              '<button id="printCancel">Cancel</button>'
          .toJS;
    web.document.body!.append(dialog);
    _factory.initGlobals(overlayManager: overlayManager);
    setDefaultPageRendererFactory((_) => _RecordingRenderer(renders));
    document = await getDocument(_paintedPdf(pages: 2)).promise;
  });

  tearDownAll(() async {
    resetDefaultPageRendererFactory();
    dialog.remove();
    await overlayManager.dispose();
    await document.destroy();
  });

  setUp(() {
    renders.clear();
    printContainer = web.document.createElement('div') as web.HTMLDivElement
      ..id = 'printContainer';
    web.document.body!.append(printContainer);
  });

  tearDown(() {
    PDFPrintServiceFactory.activeService?.destroy();
    printContainer.remove();
    uninstallPrintInterception();
  });

  PDFPrintService createService({
    List<PageOverview>? pagesOverview,
    int printResolution = 72,
  }) =>
      _factory.createPrintService(
        pdfDocument: PDFDocumentPrintAdapter(document),
        pagesOverview: pagesOverview ??
            const [
              PageOverview(width: 50, height: 50, rotation: 0),
              PageOverview(width: 50, height: 50, rotation: 0),
            ],
        printContainer: printContainer,
        printResolution: printResolution,
      );

  test('only one service may be active at a time', () {
    expect(_factory.supportsPrinting, isTrue);
    final service = createService();
    expect(service.active, isTrue);
    expect(PDFPrintServiceFactory.activeService, same(service));
    expect(createService, throwsStateError);

    service.destroy();
    expect(service.active, isFalse);
    expect(service.layout, throwsStateError);
    final next = createService();
    expect(next.active, isTrue);
  });

  test('layout injects the @page size rule and destroy removes it', () {
    final service = createService();
    service.layout();
    final body = web.document.body!;
    expect(body.getAttribute('data-pdfjsprinting'), 'true');
    final style = service.pageStyleSheet!;
    expect(style.textContent, '@page { size: 50pt 50pt;}');
    expect(style.parentNode, same(body));

    service.destroy();
    expect(body.hasAttribute('data-pdfjsprinting'), isFalse);
    expect(style.isConnected, isFalse);
    expect(service.pageStyleSheet, isNull);
  });

  test('renderPages renders every page into an image', () async {
    final service = createService(printResolution: 144);
    service.layout();
    await service.renderPages();

    final pages = printContainer.querySelectorAll('.printedPage');
    expect(pages.length, 2);
    expect(renders, hasLength(2));
    expect(renders.first.intent, 'print');
    expect(renders.first.transform, [2, 0, 0, 2, 0, 0]);
    expect(renders.first.viewport.width, 50);
    expect(renders.first.viewport.rotation, 0);
    expect(renders.first.annotationStorage, same(document.annotationStorage));
    expect(renders.first.annotationMode, AnnotationMode.enableStorage);
    expect(renders.first.optionalContentConfig, isNotNull);
    final img = printContainer.querySelector('.printedPage img')!
        as web.HTMLImageElement;
    expect(img.src, startsWith('blob:'));
    expect(img.naturalWidth, 100, reason: '50pt at 144 DPI');
    expect(img.naturalHeight, 100);

    // The red square is drawn at the print resolution.
    final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
      ..width = 100
      ..height = 100;
    final ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
    ctx.drawImage(img, 0, 0);
    final inside = ctx.getImageData(50, 50, 1, 1).data.toDart;
    expect(inside.sublist(0, 3), [255, 0, 0]);
    final outside = ctx.getImageData(5, 5, 1, 1).data.toDart;
    expect(outside.sublist(0, 3), [255, 255, 255]);

    final progress =
        dialog.querySelector('progress')! as web.HTMLProgressElement;
    expect(progress.value, 100);
    expect(
      jsonDecode(
        dialog.querySelector('.relative-progress')!.getAttribute(
              'data-l10n-args',
            )!,
      ),
      {'progress': 100},
    );

    service.destroy();
    expect(printContainer.childNodes.length, 0);
    expect(service.scratchCanvas, isNull);
    await expectLater(service.renderPages(), throwsStateError);
  });

  test('warns about, but prints, mixed page sizes', () async {
    final service = createService(
      pagesOverview: const [
        PageOverview(width: 50, height: 50, rotation: 0),
        PageOverview(width: 60, height: 50, rotation: 90),
      ],
    );
    service.layout();
    expect(service.pageStyleSheet!.textContent, '@page { size: 50pt 50pt;}');
    await service.renderPages();
    final images = printContainer.querySelectorAll('img');
    expect(images.length, 2);
    expect(renders.last.viewport.rotation, 90);
    expect(renders.last.transform, [1, 0, 0, 1, 0, 0]);
  });

  test('pure XFA documents are printed from the XFA tree', () async {
    final service = _factory.createPrintService(
      pdfDocument: _PureXfaDocument(_xfaHtml()),
      pagesOverview: const [PageOverview(width: 150, height: 75, rotation: 0)],
      printContainer: printContainer,
    );
    await service.renderPages();
    final page = printContainer.querySelector('.xfaPrintedPage');
    expect(page, isNotNull);
    expect(page!.textContent, contains('Hello XFA'));
    expect(printContainer.querySelector('.printedPage'), isNull);
  });

  group('window.print interception', () {
    test('prints through the active service', () async {
      final printedImages = <int>[];
      var dialogWasOpen = false;
      installPrintInterception(
        nativePrint: () {
          printedImages.add(printContainer.querySelectorAll('img').length);
          dialogWasOpen = dialog.open;
        },
      );
      expect(isPrintInterceptionInstalled, isTrue);

      final afterPrint = Completer<void>();
      final beforePrintListener = ((web.Event _) {
        createService().layout();
      }).toJS;
      final afterPrintListener = ((web.Event _) {
        if (!afterPrint.isCompleted) afterPrint.complete();
      }).toJS;
      web.window
        ..addEventListener('beforeprint', beforePrintListener)
        ..addEventListener('afterprint', afterPrintListener);
      addTearDown(() {
        web.window
          ..removeEventListener('beforeprint', beforePrintListener)
          ..removeEventListener('afterprint', afterPrintListener);
      });

      web.window.print();
      expect(PDFPrintServiceFactory.activeService, isNotNull);
      // A second request is ignored while printing.
      web.window.print();

      await afterPrint.future.timeout(const Duration(seconds: 10));
      expect(printedImages, [2]);
      expect(dialogWasOpen, isTrue);
      expect(PDFPrintServiceFactory.activeService, isNull);
      expect(printContainer.childNodes.length, 0);
      await Future<void>.delayed(Duration.zero);
      expect(dialog.open, isFalse);
    });

    test('native before/afterprint events are not propagated', () {
      installPrintInterception(nativePrint: () {});
      var received = 0;
      final listener = ((web.Event _) => received++).toJS;
      web.window.addEventListener('beforeprint', listener);
      addTearDown(
        () => web.window.removeEventListener('beforeprint', listener),
      );

      web.window.dispatchEvent(web.Event('beforeprint'));
      expect(received, 0);
      web.window.dispatchEvent(
        web.CustomEvent(
          'beforeprint',
          web.CustomEventInit(detail: 'custom'.toJS),
        ),
      );
      expect(received, 1);
    });

    test('cancelling aborts the print job', () async {
      var printed = false;
      installPrintInterception(nativePrint: () => printed = true);
      final afterPrint = Completer<void>();
      final beforePrintListener = ((web.Event _) {
        createService().layout();
      }).toJS;
      final afterPrintListener = ((web.Event _) {
        if (!afterPrint.isCompleted) afterPrint.complete();
      }).toJS;
      web.window
        ..addEventListener('beforeprint', beforePrintListener)
        ..addEventListener('afterprint', afterPrintListener);
      addTearDown(() {
        web.window
          ..removeEventListener('beforeprint', beforePrintListener)
          ..removeEventListener('afterprint', afterPrintListener);
      });

      web.window.print();
      (web.document.getElementById('printCancel')! as web.HTMLElement).click();
      await afterPrint.future.timeout(const Duration(seconds: 10));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(printed, isFalse);
      expect(PDFPrintServiceFactory.activeService, isNull);
    });

    test('uninstall restores the native window.print', () {
      installPrintInterception(nativePrint: () {});
      uninstallPrintInterception();
      expect(isPrintInterceptionInstalled, isFalse);
    });
  });

  group('print_utils', () {
    test('getXfaPageViewport uses the page style size', () {
      final page = (_xfaHtml()['children'] as List).first as Map;
      final viewport = getXfaPageViewport(
        Map<String, dynamic>.from(page),
        scale: 2,
      );
      expect(viewport.width, 400);
      expect(viewport.height, 200);
    });

    test('getXfaHtmlForPrinting renders one printed page per XFA page', () {
      final storage = _XfaDocument(_xfaHtml());
      getXfaHtmlForPrinting(printContainer, storage);
      final pages = printContainer.querySelectorAll('.xfaPrintedPage');
      expect(pages.length, 1);
      final layer = printContainer.querySelector('.xfaPrintedPage > .xfaLayer');
      expect(layer, isNotNull);
      expect(layer!.textContent, 'Hello XFA');
      expect(
        printContainer.querySelector('[data-element-id="x1"]'),
        isNotNull,
      );
    });

    test('getXfaHtmlForPrinting ignores non-XFA documents', () {
      getXfaHtmlForPrinting(printContainer, _XfaDocument(null));
      expect(printContainer.childNodes.length, 0);
    });
  });
}
