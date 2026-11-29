// Copyright 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/operator_list.dart';
import 'package:dart_pdfjs/src/display/api.dart';
import 'package:dart_pdfjs/src/display/canvas_dependency_tracker.dart';
import 'package:dart_pdfjs/src/display/debugger_hooks.dart';
import 'package:dart_pdfjs/src/display/display_utils.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// A one-page PDF (50x50) built from [content], with the optional image
/// XObject `/Im0` (2x2 RGB).
Uint8List _pdf(
  String content, {
  bool withImage = false,
  bool withFont = false,
  bool withPattern = false,
}) {
  final output = BytesBuilder();
  final offsets = <int>[0];

  void writeText(String value) => output.add(latin1.encode(value));
  void object(int number, String body, [List<int>? streamBytes]) {
    offsets.add(output.length);
    writeText('$number 0 obj\n$body');
    if (streamBytes != null) {
      writeText('\nstream\n');
      output.add(streamBytes);
      writeText('\nendstream');
    }
    writeText('\nendobj\n');
  }

  writeText('%PDF-1.7\n');
  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  final resources = withImage
      ? '<< /XObject << /Im0 5 0 R >> >>'
      : withFont
          ? '<< /Font << /F1 << /Type /Font /Subtype /Type1 '
              '/BaseFont /Helvetica >> >> >>'
          : withPattern
              ? '<< /Pattern << /P0 5 0 R >> >>'
              : '<< >>';
  object(
    3,
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 50 50] '
    '/Resources $resources /Contents 4 0 R >>',
  );
  object(4, '<< /Length ${content.length} >>', latin1.encode(content));
  var size = 5;
  if (withImage) {
    object(
      5,
      '<< /Type /XObject /Subtype /Image /Width 2 /Height 2 '
      '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 12 >>',
      const [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255],
    );
    size = 6;
  } else if (withPattern) {
    const tile = '1 0 0 rg 0 0 5 5 re f 0 0 1 rg 5 5 5 5 re f';
    object(
      5,
      '<< /PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 10 10] '
      '/XStep 10 /YStep 10 /Resources << >> /Length ${tile.length} >>',
      latin1.encode(tile),
    );
    size = 6;
  }
  final xrefOffset = output.length;
  writeText('xref\n0 $size\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    writeText('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  writeText(
    'trailer\n<< /Size $size /Root 1 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );
  return output.takeBytes();
}

web.CanvasRenderingContext2D _context(int width, int height) {
  final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
    ..width = width
    ..height = height;
  return canvas.getContext('2d') as web.CanvasRenderingContext2D;
}

/// Renders the page 1 of [data] at scale 2 (on a 100x100 canvas).
Future<
    ({
      PDFDocumentProxy document,
      PDFPageProxy page,
      OperatorList operatorList,
      RenderTask task,
      web.CanvasRenderingContext2D context,
    })> _render(
  Uint8List data, {
  bool recordOperations = false,
  bool recordImages = false,
  bool pdfBug = false,
}) async {
  final document =
      await getDocument(DocumentInitParameters(data: data, pdfBug: pdfBug))
          .promise;
  final page = await document.getPage(1);
  final viewport = page.getViewport(scale: 2);
  final context = _context(viewport.width.ceil(), viewport.height.ceil());
  final operatorList = await page.getOperatorList();
  final task = page.render(RenderParameters(
    canvasContext: context,
    viewport: viewport,
    recordOperations: recordOperations,
    recordImages: recordImages,
  ));
  return (
    document: document,
    page: page,
    operatorList: operatorList,
    task: task,
    context: context,
  );
}

List<int> _pixel(web.CanvasRenderingContext2D context, int x, int y) =>
    context.getImageData(x, y, 1, 1).data.toDart.take(4).toList();

class _TestStepper implements PDFBugStepper {
  _TestStepper(this.pageIndex, this.breakPoints);

  final int pageIndex;
  final List<int> breakPoints;
  int currentIdx = -1;
  OperatorList? initialized;
  int updates = 0;
  final List<int> breaks = <int>[];
  void Function()? resume;
  BBoxReader? bboxes;
  Map<int, DependencyDebugMetadata>? metadata;

  @override
  int? nextBreakPoint;

  @override
  void init(OperatorList operatorList) {
    initialized = operatorList;
  }

  @override
  void updateOperatorList(OperatorList operatorList) {
    updates++;
  }

  @override
  int? getNextBreakPoint() {
    breakPoints.sort();
    for (final breakPoint in breakPoints) {
      if (breakPoint > currentIdx) {
        return breakPoint;
      }
    }
    return null;
  }

  @override
  void breakIt(int idx, void Function() callback) {
    currentIdx = idx;
    breaks.add(idx);
    resume = callback;
  }

  /// The "continue" command of the debugger.
  void continueRendering() {
    nextBreakPoint = getNextBreakPoint();
    final callback = resume!;
    resume = null;
    callback();
  }

  /// The "step" command of the debugger.
  void step() {
    nextBreakPoint = currentIdx + 1;
    final callback = resume!;
    resume = null;
    callback();
  }

  @override
  bool shouldSkip(int idx) => false;

  @override
  void setOperatorBBoxes(
    BBoxReader bboxes,
    Map<int, DependencyDebugMetadata> metadata,
  ) {
    this.bboxes = bboxes;
    this.metadata = metadata;
  }
}

class _TestStepperManager implements PDFBugStepperManager {
  _TestStepperManager(this.breakPoints);

  final List<int> breakPoints;
  final List<_TestStepper> steppers = <_TestStepper>[];

  @override
  bool enabled = true;

  @override
  PDFBugStepper create(int pageIndex) {
    final stepper = _TestStepper(pageIndex, List<int>.of(breakPoints));
    steppers.add(stepper);
    return stepper;
  }
}

class _TestStats implements PDFBugStats {
  @override
  bool enabled = true;

  final Map<int, String> added = <int, String>{};

  @override
  void add(int pageNumber, StatTimer? stat) {
    added[pageNumber] = stat.toString();
  }
}

void main() {
  tearDown(PDFBugGlobals.reset);

  group('CanvasBBoxTracker', () {
    test('records the bounding box of an operation', () {
      final ctx = _context(100, 100);
      final tracker = CanvasBBoxTracker(ctx.canvas, 3);
      tracker
          .resetBBox(1)
          .recordBBox(1, ctx, 10, 30, 20, 50)
          .recordOperation(1);
      final bboxes = tracker.take();

      expect(bboxes.length, 3);
      expect(bboxes.isEmpty(0), isTrue);
      expect(bboxes.isEmpty(1), isFalse);
      expect(bboxes.isEmpty(2), isTrue);
      // floor(10 * 256 / 100) = 25, ceil(30 * 256 / 100) = 77.
      expect(bboxes.minX(1), 25 / 256);
      expect(bboxes.maxX(1), 78 / 256);
      // floor(20 * 2.56) = 51, ceil(50 * 2.56) = 128.
      expect(bboxes.minY(1), 51 / 256);
      expect(bboxes.maxY(1), 129 / 256);
    });

    test('applies the canvas transform and the clip box', () {
      final ctx = _context(100, 100);
      final tracker = CanvasBBoxTracker(ctx.canvas, 4);
      ctx.translate(50, 0);
      tracker
          .save(0)
          .recordClipBox(1, ctx, 0, 25, 0, 100)
          .resetBBox(2)
          .recordBBox(2, ctx, -10, 40, 0, 10)
          .recordOperation(2)
          .restore(3);
      final bboxes = tracker.take();

      // The box [40, 90] is clipped to [50, 75].
      expect(bboxes.minX(2), 128 / 256);
      expect(bboxes.maxX(2), 193 / 256);
      // Without dependencies tracking, the save isn't expanded to the
      // operations it contains, and the restore copies the (empty) save.
      expect(bboxes.isEmpty(0), isTrue);
      expect(bboxes.isEmpty(3), isTrue);
      // The clip box is restored.
      expect(tracker.clipBox, <double>[
        double.negativeInfinity,
        double.negativeInfinity,
        double.infinity,
        double.infinity,
      ]);
    });

    test('drops the operations fully clipped out', () {
      final ctx = _context(100, 100);
      final tracker = CanvasBBoxTracker(ctx.canvas, 2)
        ..recordClipBox(0, ctx, 0, 10, 0, 10)
        ..recordClipBox(0, ctx, 50, 60, 50, 60)
        ..resetBBox(1)
        ..recordBBox(1, ctx, 0, 100, 0, 100)
        ..recordOperation(1);
      expect(tracker.take().isEmpty(1), isTrue);
    });

    test('grows the operations count, keeping the recorded boxes', () {
      final ctx = _context(100, 100);
      final tracker = CanvasBBoxTracker(ctx.canvas, 1)
        ..resetBBox(0)
        ..recordFullPageBBox(0)
        ..recordOperation(0)
        ..growOperationsCount(4);
      final bboxes = tracker.take();
      expect(bboxes.length, 4);
      expect(bboxes.minX(0), 0);
      expect(bboxes.maxX(0), 1);
      expect(bboxes.isEmpty(3), isTrue);
    });
  });

  group('CanvasDependencyTracker', () {
    test('records the dependencies of the rendering operations', () {
      final ctx = _context(100, 100);
      final tracker = CanvasDependencyTracker(
        CanvasBBoxTracker(ctx.canvas, 5),
        true,
      );
      tracker
        ..recordSimpleData('fillColor', 0)
        ..recordSimpleData('lineWidth', 1)
        ..recordIncrementalData('transform', 2)
        ..resetBBox(3)
        ..recordBBox(3, ctx, 10, 20, 10, 20)
        ..recordDependencies(3, Dependencies.fill)
        ..recordOperation(3);

      final metadata = tracker.takeDebugMetadata()!;
      expect(metadata[3]!.dependencies, <int>{0, 2});
      expect(metadata[3]!.isRenderingOperation, isTrue);
      final bboxes = tracker.take();
      // The dependencies are expanded to the box of their dependents.
      expect(bboxes.isEmpty(0), isFalse);
      expect(bboxes.minX(0), bboxes.minX(3));
      expect(bboxes.isEmpty(1), isTrue);
      expect(bboxes.isEmpty(2), isFalse);
    });

    test('scopes the graphics state data with save/restore', () {
      final ctx = _context(100, 100);
      final tracker = CanvasDependencyTracker(
        CanvasBBoxTracker(ctx.canvas, 8),
        true,
      );
      tracker
        ..recordSimpleData('fillColor', 0)
        ..recordIncrementalData('transform', 1)
        ..save(2)
        ..recordSimpleData('fillColor', 3)
        ..recordIncrementalData('transform', 4);
      expect(tracker.getSimpleIndex('fillColor'), 3);
      tracker
        ..resetBBox(5)
        ..recordBBox(5, ctx, 0, 1, 0, 1)
        ..recordDependencies(5, Dependencies.fill)
        ..recordOperation(5)
        ..restore(6)
        ..resetBBox(7)
        ..recordBBox(7, ctx, 0, 1, 0, 1)
        ..recordDependencies(7, Dependencies.fill)
        ..recordOperation(7);

      final metadata = tracker.takeDebugMetadata()!;
      // Inside the save: the inherited transform, the new fill color and the
      // enclosing save.
      expect(metadata[5]!.dependencies, <int>{3, 1, 4, 2});
      // The restore depends on the save.
      expect(metadata[6]!.dependencies, <int>{2});
      // After the restore, the outer state is back.
      expect(metadata[7]!.dependencies, <int>{0, 1});

      final bboxes = tracker.take();
      // The save contains the operation, and the restore copies the save.
      expect(bboxes.isEmpty(2), isFalse);
      expect(bboxes.minX(2), bboxes.minX(5));
      expect(bboxes.maxY(2), bboxes.maxY(5));
      expect(bboxes.minX(6), bboxes.minX(2));
      expect(bboxes.maxX(6), bboxes.maxX(2));
    });

    test('resets the incremental data', () {
      final ctx = _context(100, 100);
      final tracker = CanvasDependencyTracker(
        CanvasBBoxTracker(ctx.canvas, 6),
        true,
      );
      tracker
        ..recordIncrementalData('moveText', 0)
        ..save(1)
        ..recordIncrementalData('moveText', 2)
        ..resetIncrementalData('moveText')
        ..recordIncrementalData('moveText', 3)
        ..resetBBox(4)
        ..recordBBox(4, ctx, 0, 1, 0, 1)
        ..recordDependencies(4, Dependencies.showText)
        ..recordShowTextOperation(4)
        ..restore(5);
      expect(tracker.takeDebugMetadata()![4]!.dependencies, <int>{3, 1});
    });

    test('forced dependencies apply until the next restore', () {
      final ctx = _context(100, 100);
      final tracker = CanvasDependencyTracker(
        CanvasBBoxTracker(ctx.canvas, 6),
        true,
      );
      tracker
        ..save(0)
        ..recordFutureForcedDependency('clipMode', 1)
        ..resetBBox(2)
        ..recordBBox(2, ctx, 0, 1, 0, 1)
        ..recordOperation(2)
        ..restore(3)
        ..resetBBox(4)
        ..recordBBox(4, ctx, 0, 1, 0, 1)
        ..recordOperation(4);
      final metadata = tracker.takeDebugMetadata()!;
      expect(metadata[2]!.dependencies, <int>{1, 0});
      expect(metadata[4]!.dependencies, isEmpty);
    });

    test('named dependencies come from the `dependency` operations', () {
      final ctx = _context(100, 100);
      final tracker = CanvasDependencyTracker(
        CanvasBBoxTracker(ctx.canvas, 3),
        true,
      );
      tracker
        ..recordNamedData('img_p0_1', 0)
        ..recordNamedDependency(1, 'img_p0_1')
        ..recordNamedDependency(1, 'unknown')
        ..resetBBox(1)
        ..recordBBox(1, ctx, 0, 1, 0, 1)
        ..recordOperation(1);
      expect(tracker.takeDebugMetadata()![1]!.dependencies, <int>{0});
    });
  });

  group('CanvasNestedDependencyTracker', () {
    test('collapses the nested operations into the outer one', () {
      final ctx = _context(100, 100);
      final tracker = CanvasDependencyTracker(
        CanvasBBoxTracker(ctx.canvas, 4),
        true,
      );
      final nested = CanvasNestedDependencyTracker.wrap(tracker, 2);
      expect(
        identical(CanvasNestedDependencyTracker.wrap(nested, 3), nested),
        isTrue,
      );
      expect(
        identical(CanvasNestedDependencyTracker.wrap(nested, 3, true), nested),
        isFalse,
      );
      nested
        ..save(0)
        ..recordSimpleData('fillColor', 1)
        ..resetBBox(5)
        ..recordBBox(5, ctx, 10, 20, 10, 20)
        ..recordDependencies(5, Dependencies.fill)
        ..recordOperation(5)
        ..resetBBox(6)
        ..recordBBox(6, ctx, 30, 40, 30, 40)
        ..recordOperation(6)
        ..restore(7);
      tracker.recordOperation(2);

      final bboxes = tracker.take();
      // Both nested boxes are merged into the box of the operation 2.
      expect(bboxes.minX(2), 25 / 256);
      expect(bboxes.maxX(2), 104 / 256);
      expect(bboxes.isEmpty(0), isTrue);
      expect(bboxes.isEmpty(1), isTrue);
      // The fill color recorded by the nested list is scoped by its save.
      expect(tracker.getSimpleIndex('fillColor'), isNull);
    });
  });

  group('CanvasImagesTracker', () {
    test('records the corners of the images', () {
      final ctx = _context(100, 200);
      final images = CanvasImagesTracker(ctx.canvas);
      ctx
        ..translate(10, 120)
        ..scale(20, 40);
      final noClip = <double>[
        double.negativeInfinity,
        double.negativeInfinity,
        double.infinity,
        double.infinity,
      ];
      images.record(ctx, 1, 1, noClip);
      // Fully clipped out.
      images.record(ctx, 1, 1, <double>[0, 0, 1, 1]);
      final coords = images.take();
      expect(coords.length, 6);
      // Top left (10, 80), bottom left (10, 120), top right (30, 80).
      expect(coords[0], closeTo(0.1, 1e-6));
      expect(coords[1], closeTo(0.4, 1e-6));
      expect(coords[2], closeTo(0.1, 1e-6));
      expect(coords[3], closeTo(0.6, 1e-6));
      expect(coords[4], closeTo(0.3, 1e-6));
      expect(coords[5], closeTo(0.4, 1e-6));
    });
  });

  group('PDFPageProxy.render', () {
    test('records the bounding boxes with recordOperations', () async {
      final r = await _render(
        _pdf('1 0 0 rg 10 10 30 30 re f'),
        recordOperations: true,
      );
      await r.task.promise;
      final bboxes = r.page.recordedBBoxes!;
      expect(identical(r.task.recordedBBoxes, bboxes), isTrue);
      expect(bboxes.length, r.operatorList.fnArray.length);

      final colorIdx = r.operatorList.fnArray.indexOf(OPS.setFillRGBColor);
      final pathIdx = r.operatorList.fnArray.indexOf(OPS.constructPath);
      expect(bboxes.isEmpty(pathIdx), isFalse);
      // The square covers [10, 40] of the 50x50 page.
      expect(bboxes.minX(pathIdx), closeTo(0.2, 1 / 256));
      expect(bboxes.maxX(pathIdx), closeTo(0.8, 2 / 256));
      expect(bboxes.minY(pathIdx), closeTo(0.2, 1 / 256));
      expect(bboxes.maxY(pathIdx), closeTo(0.8, 2 / 256));
      // The fill color is a dependency of the fill: it gets the same box.
      expect(bboxes.minX(colorIdx), bboxes.minX(pathIdx));
      expect(bboxes.maxY(colorIdx), bboxes.maxY(pathIdx));

      // Only the first rendering records them.
      final viewport = r.page.getViewport(scale: 1);
      final task = r.page.render(RenderParameters(
        canvasContext: _context(50, 50),
        viewport: viewport,
        recordOperations: true,
      ));
      await task.promise;
      expect(task.recordedBBoxes, isNull);
      expect(identical(r.page.recordedBBoxes, bboxes), isTrue);
      await r.document.destroy();
    });

    test('does not record anything by default', () async {
      final r = await _render(_pdf('1 0 0 rg 10 10 30 30 re f'));
      await r.task.promise;
      expect(r.page.recordedBBoxes, isNull);
      expect(r.page.imageCoordinates, isNull);
      expect(r.page.stats, isNull);
      await r.document.destroy();
    });

    test('the bounding boxes drive partial rendering', () async {
      final r = await _render(
        _pdf('1 0 0 rg 0 0 10 10 re f 0 0 1 rg 40 40 10 10 re f'),
        recordOperations: true,
      );
      await r.task.promise;
      final bboxes = r.page.recordedBBoxes!;
      final paths = <int>[
        for (var i = 0; i < r.operatorList.fnArray.length; i++)
          if (r.operatorList.fnArray[i] == OPS.constructPath) i,
      ];
      expect(paths, hasLength(2));
      // Bottom left square (canvas bottom left), top right square.
      expect(bboxes.maxX(paths[0]), lessThan(0.3));
      expect(bboxes.minY(paths[0]), greaterThan(0.7));
      expect(bboxes.minX(paths[1]), greaterThan(0.7));
      expect(bboxes.maxY(paths[1]), lessThan(0.3));

      // Only render the operations intersecting the top right quarter.
      final context = _context(100, 100);
      final task = r.page.render(RenderParameters(
        canvasContext: context,
        viewport: r.page.getViewport(scale: 2),
        operationsFilter: (index) =>
            !bboxes.isEmpty(index) &&
            bboxes.maxX(index) >= 0.5 &&
            bboxes.maxY(index) <= 0.5,
      ));
      await task.promise;
      expect(_pixel(context, 90, 10), <int>[0, 0, 255, 255]);
      expect(_pixel(context, 10, 90), <int>[255, 255, 255, 255]);
      await r.document.destroy();
    });

    test('records the bounding boxes and dependencies of text', () async {
      final stepperManager = _TestStepperManager(const <int>[]);
      PDFBugGlobals.stepperManager = stepperManager;
      final r = await _render(
        _pdf(
          'BT /F1 10 Tf 0 0 1 rg 5 30 Td (HH) Tj ET 1 0 0 rg 0 0 5 5 re f',
          withFont: true,
        ),
        recordOperations: true,
        pdfBug: true,
      );
      await r.task.promise;
      final fnArray = r.operatorList.fnArray;
      final textIdx = fnArray.indexOf(OPS.showText);
      final fontIdx = fnArray.indexOf(OPS.setFont);
      final moveIdx = fnArray.indexOf(OPS.moveText);
      final beginIdx = fnArray.indexOf(OPS.beginText);
      final endIdx = fnArray.indexOf(OPS.endText);
      final colorIdx = fnArray.indexOf(OPS.setFillRGBColor);
      final bboxes = r.page.recordedBBoxes!;
      expect(bboxes.isEmpty(textIdx), isFalse);
      // The text starts at x = 5 and its baseline is at y = 30 (canvas y 20)
      // of the 50x50 page.
      expect(bboxes.minX(textIdx), closeTo(0.1, 0.03));
      expect(bboxes.maxX(textIdx), lessThan(0.6));
      expect(bboxes.minY(textIdx), lessThan(0.4));
      expect(bboxes.maxY(textIdx), greaterThan(0.38));
      expect(bboxes.maxY(textIdx), lessThan(0.5));

      final metadata = stepperManager.steppers.single.metadata!;
      expect(
        metadata[textIdx]!.dependencies,
        containsAll(<int>[fontIdx, moveIdx, colorIdx, beginIdx]),
      );
      // BT/ET wrap the text: they get its bounding box.
      expect(bboxes.minX(beginIdx), bboxes.minX(textIdx));
      expect(bboxes.minX(endIdx), bboxes.minX(textIdx));
      expect(metadata[endIdx]!.dependencies, contains(beginIdx));
      await r.document.destroy();
    });

    test('collapses the operations of a tiling pattern', () async {
      final stepperManager = _TestStepperManager(const <int>[]);
      PDFBugGlobals.stepperManager = stepperManager;
      final r = await _render(
        _pdf('/Pattern cs /P0 scn 10 10 30 30 re f', withPattern: true),
        recordOperations: true,
        pdfBug: true,
      );
      await r.task.promise;
      final fnArray = r.operatorList.fnArray;
      final patternIdx = fnArray.indexOf(OPS.setFillColorN);
      final pathIdx = fnArray.indexOf(OPS.constructPath);
      final bboxes = r.page.recordedBBoxes!;
      expect(bboxes.minX(pathIdx), closeTo(0.2, 1 / 256));
      expect(bboxes.maxX(pathIdx), closeTo(0.8, 2 / 256));
      expect(bboxes.minX(patternIdx), bboxes.minX(pathIdx));
      final metadata = stepperManager.steppers.single.metadata!;
      expect(metadata[pathIdx]!.dependencies, contains(patternIdx));
      // The tile operations don't leak into the page operations.
      for (final MapEntry(:key, :value) in metadata.entries) {
        expect(key, lessThan(fnArray.length));
        expect(value.dependencies.every((i) => i < fnArray.length), isTrue);
      }
      // The pattern is painted.
      final painted = <String>{
        for (var x = 21; x < 80; x += 4) _pixel(r.context, x, 50).join(','),
      };
      expect(painted, contains('255,0,0,255'));
      await r.document.destroy();
    });

    test('records the image coordinates with recordImages', () async {
      final r = await _render(
        _pdf('q 20 0 0 20 10 10 cm /Im0 Do Q', withImage: true),
        recordImages: true,
      );
      await r.task.promise;
      final coords = r.page.imageCoordinates!;
      expect(identical(r.task.imageCoordinates, coords), isTrue);
      expect(coords.length, 6);
      // The image covers x in [10, 30] and y in [20, 40] (canvas space) of
      // the 50x50 page.
      expect(coords[0], closeTo(0.2, 1e-3)); // top left
      expect(coords[1], closeTo(0.4, 1e-3));
      expect(coords[2], closeTo(0.2, 1e-3)); // bottom left
      expect(coords[3], closeTo(0.8, 1e-3));
      expect(coords[4], closeTo(0.6, 1e-3)); // top right
      expect(coords[5], closeTo(0.4, 1e-3));
      // No operation bounding boxes were requested.
      expect(r.page.recordedBBoxes, isNull);
      await r.document.destroy();
    });

    test('records the image dependency on its `dependency` operation',
        () async {
      final stepperManager = _TestStepperManager(const <int>[]);
      PDFBugGlobals.stepperManager = stepperManager;
      final r = await _render(
        _pdf('q 20 0 0 20 10 10 cm /Im0 Do Q', withImage: true),
        pdfBug: true,
      );
      await r.task.promise;
      final stepper = stepperManager.steppers.single;
      final fnArray = r.operatorList.fnArray;
      final imageIdx = fnArray.indexOf(OPS.paintImageXObject);
      final transformIdx = fnArray.indexOf(OPS.transform);
      final saveIdx = fnArray.indexOf(OPS.save);
      final dependencies = stepper.metadata![imageIdx]!.dependencies;
      expect(dependencies, containsAll(<int>[transformIdx, saveIdx]));
      if (fnArray.contains(OPS.dependency)) {
        expect(dependencies, contains(fnArray.indexOf(OPS.dependency)));
      }
      // The debugger alone doesn't keep the boxes on the page.
      expect(r.page.recordedBBoxes, isNull);
      await r.document.destroy();
    });
  });

  group('pdfBug', () {
    test('the stepper pauses and resumes the rendering', () async {
      final data = _pdf('1 0 0 rg 10 10 30 30 re f 0 0 1 rg 0 0 5 5 re f');
      final probe = await getDocument(data).promise;
      final fnArray =
          (await (await probe.getPage(1)).getOperatorList()).fnArray;
      await probe.destroy();
      final paths = <int>[
        for (var i = 0; i < fnArray.length; i++)
          if (fnArray[i] == OPS.constructPath) i,
      ];

      final stepperManager = _TestStepperManager(paths);
      PDFBugGlobals.stepperManager = stepperManager;
      final r = await _render(data, pdfBug: true);
      var finished = false;
      unawaited(r.task.promise.then((_) => finished = true));

      Future<void> settle() async {
        for (var i = 0; i < 5; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }

      await settle();
      final stepper = stepperManager.steppers.single;
      expect(stepper.pageIndex, 0);
      expect(stepper.initialized, isNotNull);
      expect(stepper.updates, 1);
      // Paused before the first fill.
      expect(stepper.breaks, <int>[paths[0]]);
      expect(finished, isFalse);
      expect(_pixel(r.context, 50, 50), <int>[255, 255, 255, 255]);

      // "Step": run the first fill and pause on the next operation.
      stepper.step();
      await settle();
      expect(stepper.breaks, <int>[paths[0], paths[0] + 1]);
      expect(finished, isFalse);
      expect(_pixel(r.context, 50, 50), <int>[255, 0, 0, 255]);

      // "Continue": pause on the next break point.
      stepper.continueRendering();
      await settle();
      expect(stepper.breaks.last, paths[1]);
      expect(finished, isFalse);
      expect(_pixel(r.context, 2, 97), <int>[255, 255, 255, 255]);

      stepper.continueRendering();
      await r.task.promise;
      expect(_pixel(r.context, 2, 97), <int>[0, 0, 255, 255]);

      // The recorded boxes and dependencies are given to the stepper.
      final bboxes = stepper.bboxes!;
      expect(bboxes.isEmpty(paths[0]), isFalse);
      final colorIdx = fnArray.indexOf(OPS.setFillRGBColor);
      expect(stepper.metadata![paths[0]]!.dependencies, contains(colorIdx));
      expect(stepper.metadata![paths[0]]!.isRenderingOperation, isTrue);
      expect(
          stepper.metadata![colorIdx]?.isRenderingOperation ?? false, isFalse);
      await r.document.destroy();
    });

    test('no stepper without the pdfBug parameter', () async {
      final stepperManager = _TestStepperManager(const <int>[0]);
      PDFBugGlobals.stepperManager = stepperManager;
      final r = await _render(_pdf('1 0 0 rg 10 10 30 30 re f'));
      await r.task.promise;
      expect(stepperManager.steppers, isEmpty);
      await r.document.destroy();
    });

    test('no stepper when the stepper manager is disabled', () async {
      final stepperManager = _TestStepperManager(const <int>[0])
        ..enabled = false;
      PDFBugGlobals.stepperManager = stepperManager;
      final r = await _render(_pdf('1 0 0 rg 10 10 30 30 re f'), pdfBug: true);
      await r.task.promise;
      expect(stepperManager.steppers, isEmpty);
      expect(r.page.recordedBBoxes, isNull);
      await r.document.destroy();
    });

    test('records the page stats', () async {
      final stats = _TestStats();
      PDFBugGlobals.stats = stats;
      final r = await _render(_pdf('1 0 0 rg 10 10 30 30 re f'), pdfBug: true);
      await r.task.promise;
      final names = <String>[
        for (final time in r.page.stats!.times) time['name'] as String,
      ];
      expect(names, containsAll(<String>['Page Request', 'Rendering']));
      expect(names.last, 'Overall');
      expect(stats.added.keys, <int>[1]);
      expect(stats.added[1], contains('Rendering'));

      r.page.cleanup(true);
      expect(r.page.stats!.times, isEmpty);
      await r.document.destroy();
    });
  });
}
