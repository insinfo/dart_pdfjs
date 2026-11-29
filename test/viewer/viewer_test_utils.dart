// Shared helpers for the PDFPageView/PDFViewer browser tests.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../example/src/event_utils.dart';

/// One page of a generated test document.
final class TestPdfPage {
  const TestPdfPage({
    this.width = 200,
    this.height = 300,
    this.rotate = 0,
    this.content,
  });

  final num width;
  final num height;
  final int rotate;
  final String? content;
}

/// Builds a PDF with the given pages, in memory.
///
/// A page with [TestPdfPage.content] gets a Helvetica font resource, so that
/// `Tj` operators can be used to produce text content.
Uint8List buildTestPdf(List<TestPdfPage> pages, {String? language}) {
  final output = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[0];
  var length = latin1.encode(output.toString()).length;

  void object(int number, String body) {
    offsets.add(length);
    final value = '$number 0 obj\n$body\nendobj\n';
    output.write(value);
    length += latin1.encode(value).length;
  }

  // Objects: 1 catalog, 2 pages, 3 font, then (page, contents) pairs.
  final kids = <String>[];
  for (var i = 0; i < pages.length; i++) {
    kids.add('${4 + 2 * i} 0 R');
  }
  final lang = language == null ? '' : ' /Lang ($language)';
  object(1, '<< /Type /Catalog /Pages 2 0 R$lang >>');
  object(
    2,
    '<< /Type /Pages /Kids [${kids.join(' ')}] /Count ${pages.length} >>',
  );
  object(
    3,
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica '
    '/Encoding /WinAnsiEncoding >>',
  );
  for (var i = 0; i < pages.length; i++) {
    final page = pages[i];
    final pageNumber = 4 + 2 * i;
    final content = page.content ?? '';
    final rotate = page.rotate == 0 ? '' : ' /Rotate ${page.rotate}';
    object(
      pageNumber,
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${page.width} '
      '${page.height}]$rotate /Resources << /Font << /F1 3 0 R >> >> '
      '/Contents ${pageNumber + 1} 0 R >>',
    );
    object(
      pageNumber + 1,
      '<< /Length ${content.length} >>\nstream\n$content\nendstream',
    );
  }
  final size = offsets.length;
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

/// The layout rules of `web/pdf_viewer.css` needed by the viewer tests.
const String viewerTestCss = '''
:root {
  --viewer-container-height: 0;
  --page-margin: 1px auto -8px;
  --page-border: 9px solid transparent;
  --spreadHorizontalWrapped-margin-LR: -3.5px;
}
[data-main-rotation="90"] { transform: rotate(90deg) translateY(-100%); }
[data-main-rotation="180"] { transform: rotate(180deg) translate(-100%, -100%); }
[data-main-rotation="270"] { transform: rotate(270deg) translateX(-100%); }
#hiddenCopyElement { position: absolute; width: 0; height: 0; display: none; }
.pdfViewer { --scale-factor: 1; --page-bg-color: unset; }
.pdfViewer .canvasWrapper { overflow: hidden; width: 100%; height: 100%; }
.pdfViewer .canvasWrapper canvas {
  position: absolute; top: 0; left: 0; margin: 0; display: block;
  width: 100%; height: 100%;
}
.pdfViewer .page {
  --user-unit: 1;
  --total-scale-factor: calc(var(--scale-factor) * var(--user-unit));
  --scale-round-x: 1px;
  --scale-round-y: 1px;
  direction: ltr;
  width: 816px;
  height: 1056px;
  margin: var(--page-margin);
  position: relative;
  overflow: visible;
  border: var(--page-border);
  background-clip: content-box;
  background-color: white;
}
.pdfViewer .dummyPage {
  position: relative; width: 0; height: var(--viewer-container-height);
}
.pdfViewer.removePageBorders .page { margin: 0 auto 10px; border: none; }
.pdfViewer:is(.scrollHorizontal, .scrollWrapped), .spread {
  margin-inline: 3.5px; text-align: center;
}
.pdfViewer.scrollHorizontal, .spread { white-space: nowrap; }
.pdfViewer.removePageBorders,
.pdfViewer:is(.scrollHorizontal, .scrollWrapped) .spread { margin-inline: 0; }
.spread :is(.page, .dummyPage),
.pdfViewer:is(.scrollHorizontal, .scrollWrapped) :is(.page, .spread) {
  display: inline-block; vertical-align: middle;
}
.spread .page,
.pdfViewer:is(.scrollHorizontal, .scrollWrapped) .page {
  margin-inline: var(--spreadHorizontalWrapped-margin-LR);
}
.textLayer, .annotationLayer {
  position: absolute; inset: 0; overflow: clip;
}
''';

web.HTMLStyleElement? _style;

/// Injects [viewerTestCss] once.
void installViewerTestCss() {
  if (_style != null) return;
  final style =
      _style = web.document.createElement('style') as web.HTMLStyleElement;
  style.textContent = viewerTestCss;
  web.document.head!.append(style);
}

/// An absolutely positioned viewer container with its `.pdfViewer` child.
final class TestViewerDom {
  TestViewerDom({int width = 600, int height = 500}) {
    installViewerTestCss();
    container = web.document.createElement('div') as web.HTMLDivElement
      ..id = 'viewerContainer';
    container.style
      ..position = 'absolute'
      ..top = '0'
      ..left = '0'
      ..width = '${width}px'
      ..height = '${height}px'
      ..overflow = 'auto';
    viewer = web.document.createElement('div') as web.HTMLDivElement
      ..className = 'pdfViewer';
    container.append(viewer);
    web.document.body!.append(container);
  }

  late final web.HTMLDivElement container;
  late final web.HTMLDivElement viewer;

  void dispose() => container.remove();
}

/// Records every event dispatched on [eventBus] for the given names.
final class EventRecorder {
  EventRecorder(this.eventBus, Iterable<String> names) {
    for (final name in names) {
      eventBus.on(name, (Object? data) {
        events.add((name, data));
        _controller.add((name, data));
      });
    }
  }

  final EventBus eventBus;
  final List<(String, Object?)> events = [];
  final StreamController<(String, Object?)> _controller =
      StreamController<(String, Object?)>.broadcast();

  Iterable<Map<Object?, Object?>> named(String name) => events
      .where((event) => event.$1 == name)
      .map((event) => event.$2)
      .whereType<Map<Object?, Object?>>();

  /// Waits for the next event named [name] matching [test] (or returns one
  /// that was already recorded, when [includePast] is set).
  Future<Map<Object?, Object?>> next(
    String name, {
    bool Function(Map<Object?, Object?> data)? test,
    bool includePast = false,
    Duration timeout = const Duration(seconds: 10),
  }) {
    if (includePast) {
      for (final data in named(name)) {
        if (test == null || test(data)) return Future.value(data);
      }
    }
    return _controller.stream
        .where((event) => event.$1 == name && event.$2 is Map)
        .map((event) => event.$2! as Map<Object?, Object?>)
        .firstWhere((data) => test == null || test(data))
        .timeout(timeout);
  }
}

/// Waits for two animation frames, letting `watchScroll` and layout settle.
Future<void> nextFrames([int count = 2]) async {
  for (var i = 0; i < count; i++) {
    final completer = Completer<void>();
    web.window.requestAnimationFrame(((num _) => completer.complete()).toJS);
    await completer.future;
  }
}
