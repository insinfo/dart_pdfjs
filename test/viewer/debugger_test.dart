// Copyright 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:dart_pdfjs/src/core/operator_list.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/debugger.dart';

/// A one-page PDF (50x50) showing "Hi" in Helvetica, then filling a square.
Uint8List _textPdf() {
  const content = 'BT /F1 10 Tf 5 30 Td (Hi) Tj ET 1 0 0 rg 10 0 10 10 re f';
  final output = BytesBuilder();
  final offsets = <int>[0];

  void writeText(String value) => output.add(latin1.encode(value));
  void object(int number, String body) {
    offsets.add(output.length);
    writeText('$number 0 obj\n$body\nendobj\n');
  }

  writeText('%PDF-1.7\n');
  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  object(
    3,
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] '
    '/Resources << /Font << /F1 << /Type /Font /Subtype /Type1 '
    '/BaseFont /Helvetica >> >> >> /Contents 4 0 R >>',
  );
  object(
    4,
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
  );
  final xrefOffset = output.length;
  writeText('xref\n0 5\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    writeText('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  writeText(
    'trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n$xrefOffset\n%%EOF\n',
  );
  return output.takeBytes();
}

web.HTMLElement _el(String tag) =>
    web.document.createElement(tag) as web.HTMLElement;

List<web.Element> _all(web.Element? root, String selector) {
  final nodes = root == null
      ? web.document.querySelectorAll(selector)
      : root.querySelectorAll(selector);
  return <web.Element>[
    for (var i = 0; i < nodes.length; i++) nodes.item(i)! as web.Element,
  ];
}

void _keydown(int keyCode) {
  // `KeyboardEvent.keyCode` can't be set through the constructor.
  final event = web.KeyboardEvent('keydown');
  _defineProperty(
    event,
    'keyCode'.toJS,
    <String, Object?>{'value': keyCode}.jsify(),
  );
  web.document.dispatchEvent(event);
}

@JS('Object.defineProperty')
external void _defineProperty(JSObject object, JSString name, JSAny? desc);

OperatorList _operatorList() => OperatorList()
  ..addOp(OPS.save, null)
  ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
  ..addOp(OPS.constructPath, <Object?>[
    OPS.fill,
    <Object?>[
      Float32List.fromList(<double>[0, 1, 1, 1, 5, 1, 1, 5, 5]),
    ],
    Float32List.fromList(<double>[1, 1, 5, 5]),
  ])
  ..addOp(OPS.restore, null);

void main() {
  late web.HTMLElement container;
  late web.HTMLElement viewer;
  late web.HTMLElement page;

  setUp(() {
    PDFBug.reset();
    try {
      web.window.sessionStorage.removeItem('pdfjsBreakPoints');
    } catch (_) {}
    container = _el('div')..id = 'mainContainer';
    viewer = _el('div')..id = 'viewer';
    page = _el('div')..setAttribute('data-page-number', '1');
    viewer.append(page);
    container.append(viewer);
    web.document.body!.append(container);
  });

  tearDown(() {
    PDFBug.reset();
    container.remove();
    for (final link in _all(null, 'link[href="debugger.css"]')) {
      link.remove();
    }
  });

  group('PDFBug', () {
    test('init builds the panels of the enabled tools', () {
      PDFBug.init(container, <String>['all']);

      final ui = container.querySelector('#PDFBug')!;
      final buttons = _all(ui, '.controls button');
      expect(
        buttons.map((b) => b.textContent),
        <String>['Font Inspector', 'Stepper', 'Stats'],
      );
      expect(buttons[0].classList.contains('active'), isTrue);
      final panels = _all(ui, '.panels > div');
      expect(panels, hasLength(3));
      expect((panels[0] as web.HTMLElement).hidden, false.toJS);
      expect((panels[1] as web.HTMLElement).hidden, true.toJS);
      expect(container.style.right, 'var(--panel-width)');
      expect(PDFBug.tools.every((tool) => tool.enabled), isTrue);
      // `loadCSS`
      expect(_all(null, 'link[href="debugger.css"]'), hasLength(1));

      // Selecting another panel.
      (buttons[2] as web.HTMLElement).click();
      expect(buttons[2].classList.contains('active'), isTrue);
      expect(buttons[0].classList.contains('active'), isFalse);
      expect(PDFBug.stats.active, isTrue);
      expect(PDFBug.fontInspector.active, isFalse);
      expect((panels[2] as web.HTMLElement).hidden, false.toJS);
    });

    test('enable sorts the tools by the order they are enabled', () {
      PDFBug.init(container, <String>['Stats', 'Stepper']);

      expect(PDFBug.tools.map((tool) => tool.id), <String>[
        'Stats',
        'Stepper',
        'FontInspector',
      ]);
      expect(PDFBug.stats.enabled, isTrue);
      expect(PDFBug.stepperManager.enabled, isTrue);
      expect(PDFBug.fontInspector.enabled, isFalse);
      final panels = _all(container, '#PDFBug .panels > div');
      expect(
        panels[2].textContent,
        startsWith('Font Inspector is disabled. To enable add "FontInspector"'),
      );
    });

    test('install registers the tools for the display layer', () {
      expect(PDFBugGlobals.stepperManager, isNull);
      PDFBug.install();
      expect(PDFBugGlobals.fontInspector, same(PDFBug.fontInspector));
      expect(PDFBugGlobals.stepperManager, same(PDFBug.stepperManager));
      expect(PDFBugGlobals.stats, same(PDFBug.stats));
    });
  });

  group('FontInspector', () {
    test('lists the fonts and highlights their text', () async {
      final span = _el('span')..setAttribute('data-font-name', 'g_d0_f1');
      final other = _el('span')..setAttribute('data-font-name', 'g_d0_f2');
      page
        ..append(span)
        ..append(other);

      PDFBug.init(container, <String>['FontInspector']);
      final panel = PDFBug.fontInspector.panel!;

      PDFBug.fontInspector.fontAdded(
        FontFaceObject(<String, dynamic>{
          'loadedName': 'g_d0_f1',
          'name': 'Helvetica',
          'type': 'Type1',
          'mimetype': 'font/opentype',
          'data': Uint8List.fromList(<int>[0, 1, 2, 3]),
        }),
      );
      PDFBug.fontInspector.fontAdded(
        FontFaceObject(<String, dynamic>{
          'loadedName': 'g_d0_f2',
          'name': 'Times',
          'type': 'TrueType',
        }),
        'url(data:font/opentype;base64,AAAA);',
      );

      final fonts = _all(panel, ':scope > div > div');
      expect(fonts, hasLength(2));
      expect(fonts[0].querySelector('span')!.textContent, 'g_d0_f1');
      final rows = _all(fonts[0], 'tr');
      expect(rows.map((row) => row.textContent), <String>[
        'nameHelvetica',
        'typeType1',
      ]);
      final download = fonts[0].querySelector('a')! as web.HTMLAnchorElement;
      expect(download.textContent, 'Download');
      expect(download.href, startsWith('blob:'));
      final cssDownload = fonts[1].querySelector('a')! as web.HTMLAnchorElement;
      expect(cssDownload.href, 'data:font/opentype;base64,AAAA');

      // The panel is active: the text is hidden until a font is selected.
      expect(span.className, 'debuggerHideText');
      final checkbox = fonts[0].querySelector('input')! as web.HTMLInputElement;
      checkbox.click();
      expect(span.className, 'debuggerShowText');
      expect(other.className, 'debuggerHideText');

      // Clicking on the text toggles its font.
      span.click();
      expect(checkbox.checked, isFalse);
      expect(span.className, 'debuggerHideText');

      PDFBug.cleanup();
      expect(_all(panel, ':scope > div > div'), isEmpty);
      // Deactivating the panel removes the selection.
      PDFBug.selectPanel(PDFBug.stats);
      expect(span.className, '');
    });

    test('receives the fonts loaded by the display layer', () async {
      PDFBug.init(container, <String>['FontInspector']);
      PDFBug.install();
      final document = await getDocument(
        DocumentInitParameters(
          data: _textPdf(),
          pdfBug: true,
          useSystemFonts: false,
          standardFontDataUrl:
              Uri.base.resolve('../assets/standard_fonts/').toString(),
          evaluatorOptions: const <String, dynamic>{
            'fontExtraProperties': true,
          },
        ),
      ).promise;
      final pdfPage = await document.getPage(1);
      final viewport = pdfPage.getViewport(scale: 1);
      final canvas =
          web.document.createElement('canvas') as web.HTMLCanvasElement
            ..width = 50
            ..height = 50;
      await pdfPage
          .render(RenderParameters(
            canvasContext: canvas.getContext('2d'),
            viewport: viewport,
          ))
          .promise;

      final fonts = _all(PDFBug.fontInspector.panel!, ':scope > div > div');
      expect(fonts, isNotEmpty);
      expect(fonts.first.querySelector('span')!.textContent, startsWith('g_'));
      await document.destroy();
    });
  });

  group('Stepper', () {
    test('shows the operator list and pauses on the break points', () {
      PDFBug.init(container, <String>['Stepper']);
      final manager = PDFBug.stepperManager;
      final stepper = manager.create(0);
      expect(stepper.pageContainer, same(page));
      expect(stepper.panel.id, 'stepper0');

      final operatorList = _operatorList();
      stepper.init(operatorList);
      final lines = _all(stepper.panel, 'tr.line');
      expect(lines, hasLength(4));
      String fnOf(web.Element line) => line.children.item(2)!.textContent!;
      expect(lines.map(fnOf), <String>[
        'save',
        '  setFillRGBColor',
        '  constructPath',
        'restore',
      ]);
      expect(lines[1].children.item(3)!.textContent, '["#ff0000"]');
      expect(lines[2].children.item(3)!.textContent, contains('→ fill'));
      expect(
        lines[2].children.item(3)!.textContent,
        contains('minMax: [1,1,5,5]'),
      );

      // Break points are saved in the session storage.
      final checkbox =
          lines[2].querySelector('input.points')! as web.HTMLInputElement;
      checkbox.click();
      expect(stepper.breakPoints, <int>[2]);
      expect(
        jsonDecode(web.window.sessionStorage.getItem('pdfjsBreakPoints')!),
        <String, Object?>{
          '0': <int>[2],
        },
      );
      (lines[3].querySelector('input.points')! as web.HTMLInputElement).click();
      expect(stepper.getNextBreakPoint(), 2);

      // "s" steps to the next operation.
      var resumed = 0;
      stepper.breakIt(2, () => resumed++);
      expect(
        (lines[2] as web.HTMLElement).style.backgroundColor,
        'rgb(251, 250, 207)',
      );
      _keydown(83);
      expect(resumed, 1);
      expect(stepper.nextBreakPoint, 3);
      expect((lines[2] as web.HTMLElement).style.backgroundColor, '');
      // The listener is removed once used.
      _keydown(83);
      expect(resumed, 1);

      // "c" continues to the next break point.
      stepper.breakIt(3, () => resumed++);
      _keydown(67);
      expect(resumed, 2);
      expect(stepper.nextBreakPoint, isNull);

      // A new stepper restores the saved break points.
      PDFBug.reset();
      PDFBug.init(container, <String>['Stepper']);
      final restored = PDFBug.stepperManager.create(0);
      expect(restored.breakPoints, <int>[2, 3]);
    });

    test('shows the recorded bounding boxes and dependencies', () {
      PDFBug.init(container, <String>['Stepper']);
      final stepper = PDFBug.stepperManager.create(0);
      stepper.init(_operatorList());

      final ctx = (web.document.createElement('canvas') as web.HTMLCanvasElement
            ..width = 100
            ..height = 100)
          .getContext('2d')! as web.CanvasRenderingContext2D;
      // Bounding boxes and metadata as recorded by `CanvasDependencyTracker`.
      final bboxes = BBoxReaderForTest.create(ctx);
      final metadata = <int, DependencyDebugMetadata>{
        2: DependencyDebugMetadata()
          ..dependencies.addAll(<int>[1, 0])
          ..isRenderingOperation = true,
        3: DependencyDebugMetadata()..dependencies.add(0),
      };
      stepper.setOperatorBBoxes(bboxes, metadata);

      final layer = page.querySelector('.pdfBugGroupsLayer')!;
      final boxes = _all(layer, 'div');
      // The empty bounding box (operation 1) isn't shown.
      expect(boxes.map((box) => box.getAttribute('data-idx')),
          containsAll(<String>['0', '2', '3']));
      expect(boxes.map((box) => box.getAttribute('data-idx')),
          isNot(contains('1')));
      final box = boxes.firstWhere((b) => b.getAttribute('data-idx') == '2')
          as web.HTMLElement;
      double percent(String value) =>
          double.parse(value.substring(0, value.length - 1));
      expect(percent(box.style.left), closeTo(25 / 256 * 100, 1e-3));
      expect(percent(box.style.top), closeTo(51 / 256 * 100, 1e-3));

      // Hovering an operation highlights its dependencies and dependents.
      final line = _all(stepper.panel, 'tr.line')[2];
      line.children.item(1)!.dispatchEvent(
            web.MouseEvent('mouseover', web.MouseEventInit(bubbles: true)),
          );
      final style = stepper.hoverStyle!.innerText;
      expect(style, contains('#stepper0 tr[data-idx="2"]'));
      expect(style, contains('#stepper0 tr[data-idx="0"]'));
      expect(style, contains('repeating-linear-gradient'));
      expect(style, contains('.pdfBugGroupsLayer [data-idx="2"]'));

      // Toggling the boxes.
      final toggle =
          stepper.panel.querySelector('label input')! as web.HTMLInputElement;
      toggle.click();
      expect(page.classList.contains('showDebugBoxes'), isTrue);
    });

    test('steps through the rendering of a page', () async {
      PDFBug.init(container, <String>['Stepper', 'Stats']);
      PDFBug.install();
      final data = _textPdf();
      final document =
          await getDocument(DocumentInitParameters(data: data, pdfBug: true))
              .promise;
      final pdfPage = await document.getPage(1);
      final fnArray = (await pdfPage.getOperatorList()).fnArray;
      final pathIdx = fnArray.indexOf(OPS.constructPath);
      web.window.sessionStorage.setItem(
        'pdfjsBreakPoints',
        jsonEncode(<String, List<int>>{
          '0': <int>[pathIdx],
        }),
      );
      // The saved break points are read by `init`.
      PDFBug.reset();
      PDFBug.init(container, <String>['Stepper', 'Stats']);
      PDFBug.install();

      final viewport = pdfPage.getViewport(scale: 2);
      final canvas =
          web.document.createElement('canvas') as web.HTMLCanvasElement
            ..width = 100
            ..height = 100;
      final ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
      final task = pdfPage.render(RenderParameters(
        canvasContext: ctx,
        viewport: viewport,
      ));
      var finished = false;
      unawaited(task.promise.then((_) => finished = true));
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final stepper = PDFBug.stepperManager.steppers.single;
      expect(finished, isFalse);
      expect(stepper.currentIdx, pathIdx);
      // The stepper panel is selected when breaking.
      expect(PDFBug.stepperManager.active, isTrue);
      final current =
          _all(stepper.panel, 'tr.line')[pathIdx] as web.HTMLElement;
      expect(current.style.backgroundColor, 'rgb(251, 250, 207)');
      expect(
        ctx.getImageData(30, 90, 1, 1).data.toDart.take(4).toList(),
        <int>[255, 255, 255, 255],
      );

      _keydown(67); // continue
      await task.promise;
      expect(
        ctx.getImageData(30, 90, 1, 1).data.toDart.take(4).toList(),
        <int>[255, 0, 0, 255],
      );
      // The bounding boxes are shown on the page.
      expect(_all(page, '.pdfBugGroupsLayer div'), isNotEmpty);
      // The stats of the page are shown.
      final stats = _all(PDFBug.stats.panel!, '.stats');
      expect(stats, hasLength(1));
      expect(stats.single.querySelector('.title')!.textContent, 'Page: 1');
      expect(stats.single.textContent, contains('Rendering'));
      await document.destroy();
    });
  });

  group('Stats', () {
    test('shows the stats of the pages, sorted by page', () {
      PDFBug.init(container, <String>['Stats']);
      final stats = PDFBug.stats;
      StatTimer timer(String name) => StatTimer()
        ..time(name)
        ..timeEnd(name);

      stats.add(2, timer('Overall'));
      stats.add(1, timer('Rendering'));
      stats.add(2, timer('Page Request'));
      stats.add(3, null);
      final entries = _all(stats.panel!, '.stats');
      expect(
        entries.map((e) => e.querySelector('.title')!.textContent),
        <String>['Page: 1', 'Page: 2'],
      );
      expect(entries[1].textContent, contains('Page Request'));
      expect(entries[1].textContent, isNot(contains('Overall')));

      stats.cleanup();
      expect(_all(stats.panel!, '.stats'), isEmpty);
    });
  });
}

/// Builds a [BBoxReader] (normally obtained from the canvas trackers) with
/// the boxes of the operations 0 (the save), 2 (the fill) and 3 (the
/// restore); the operation 1 is empty.
abstract final class BBoxReaderForTest {
  static BBoxReader create(web.CanvasRenderingContext2D ctx) {
    final coords = Uint8ClampedList(4 * 4);
    final bboxes = coords.buffer.asUint32List();
    // <minX, minY, maxX, maxY> in 1/256 of the canvas size.
    coords.setAll(0, <int>[25, 51, 76, 127]);
    coords.setAll(4, <int>[255, 255, 0, 0]);
    coords.setAll(8, <int>[25, 51, 76, 127]);
    coords.setAll(12, <int>[25, 51, 76, 127]);
    final reader = BBoxReader(bboxes, coords);
    expect(reader.isEmpty(1), isTrue);
    return reader;
  }
}
