// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// The Canvas 2D renderer of [PDFPageProxy.render]: the drawing loop of
/// pdf.js' `InternalRenderTask` (`display/api.js`).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../core/operator_list.dart';
import 'api.dart';
import 'canvas.dart';
import 'canvas_dependency_tracker.dart';
import 'canvas_factory.dart';
import 'debugger_hooks.dart';

/// Browser Canvas 2D implementation used by [PDFPageProxy.render].
class CanvasPageRenderer
    implements PDFContinuablePageRenderer, PDFRecordingPageRenderer {
  CanvasPageRenderer(this.context);

  final web.CanvasRenderingContext2D context;
  CanvasGraphics? _graphics;
  bool _cancelled = false;
  bool _running = false;
  PDFRenderingSetup? _setup;
  PDFBugStepper? _stepper;

  @override
  void Function(void Function() next)? continueHook;

  @override
  set renderingSetup(PDFRenderingSetup setup) {
    _setup = setup;
  }

  @override
  PDFBugStepper? get stepper => _stepper;

  /// The graphics state of the last rendering, if any.
  CanvasGraphics? get graphics => _graphics;

  @override
  BBoxReader? takeRecordedBBoxes() => _graphics?.dependencyTracker?.take();

  @override
  Map<int, DependencyDebugMetadata>? takeDebugMetadata() =>
      _graphics?.dependencyTracker?.takeDebugMetadata();

  @override
  Float32List? takeImageCoordinates() => _graphics?.imagesTracker?.take();

  /// Renders [operatorList]. The rendering completes synchronously, unless
  /// it has to wait for a dependency (font, image, ...) or takes long enough
  /// to be split in chunks; a future is returned in that case.
  @override
  FutureOr<void> render(
    OperatorList operatorList,
    RenderParameters parameters,
  ) {
    if (_cancelled) return null;
    // Fonts and images referenced by id live in the document/page objects
    // filled by the worker transport.
    final objects = renderObjectsFor(operatorList);

    // `PDFPageProxy.render` in pdf.js: the trackers recording the bounding
    // boxes, the dependencies and the images.
    final setup = _setup;
    final canvas = context.canvas;
    final operationsCount = operatorList.fnArray.length;
    final shouldRecordOperations = setup?.recordOperations ?? false;
    final shouldRecordImages = setup?.recordImages ?? false;
    DependencyTracker? dependencyTracker;
    CanvasBBoxTracker? bboxTracker;
    if (shouldRecordOperations || shouldRecordImages) {
      bboxTracker = CanvasBBoxTracker(canvas, operationsCount);
    }
    if (shouldRecordOperations) {
      dependencyTracker = CanvasDependencyTracker(
        bboxTracker!,
        setup?.recordDebugMetadata ?? false,
      );
    }

    // `InternalRenderTask.initializeGraphics` in pdf.js.
    final stepperManager = PDFBugGlobals.stepperManager;
    if ((setup?.pdfBug ?? false) &&
        stepperManager != null &&
        stepperManager.enabled) {
      final stepper = _stepper = stepperManager.create(setup!.pageIndex);
      stepper.init(operatorList);
      stepper.nextBreakPoint = stepper.getNextBreakPoint();
    }

    final graphics = _graphics = CanvasGraphics(
      context,
      commonObjs: objects?.commonObjs,
      objs: objects?.objs,
      canvasFactory: DOMCanvasFactory(),
      optionalContentConfig: parameters.optionalContentConfig,
      annotationCanvasMap:
          parameters.annotationCanvasMap?.cast<String, web.HTMLCanvasElement>(),
      pageColors: parameters.pageColors == null
          ? null
          : (
              foreground: parameters.pageColors!['foreground'],
              background: parameters.pageColors!['background'],
            ),
      dependencyTracker: dependencyTracker ?? bboxTracker,
      imagesTracker: shouldRecordImages ? CanvasImagesTracker(canvas) : null,
    );
    graphics.beginDrawing(
      transform: parameters.transform,
      viewport: parameters.viewport,
      // Pages using blend modes are rendered on a transparent backdrop
      // (`StartRenderPage` in pdf.js).
      transparency: objects?.transparency ?? false,
      background: parameters.background,
    );
    // `InternalRenderTask.operatorListChanged` in pdf.js (the whole operator
    // list is available at once here).
    graphics.dependencyTracker?.growOperationsCount(operationsCount);
    _stepper?.updateOperatorList(operatorList);

    _running = true;
    final done = Completer<void>();
    var operatorListIdx = 0;

    void next() {
      if (_cancelled) {
        if (!done.isCompleted) done.complete();
        return;
      }
      final length = operatorList.argsArray.length;
      try {
        operatorListIdx = graphics.executeOperatorList(
          operatorList,
          executionStartIdx: operatorListIdx,
          // Called when the rendering pauses (for a font/image dependency or
          // at the end of a time slice): resume through the continue hook.
          continueCallback: () {
            scheduleMicrotask(() => _continue(next));
          },
          stepper: _stepper,
          operationsFilter: parameters.operationsFilter,
        );
      } catch (error, stackTrace) {
        _finish(graphics);
        if (!done.isCompleted) done.completeError(error, stackTrace);
        return;
      }
      // Otherwise the canvas paused and will call `continueCallback`.
      if (operatorListIdx == length) {
        _finish(graphics);
        if (!done.isCompleted) done.complete();
      }
    }

    _continue(next);
    return done.future;
  }

  /// `InternalRenderTask._continue`: lets [RenderTask.onContinue] decide when
  /// the next chunk runs.
  void _continue(void Function() next) {
    if (_cancelled) {
      next();
      return;
    }
    final hook = continueHook;
    if (hook != null) {
      hook(next);
    } else {
      next();
    }
  }

  void _finish(CanvasGraphics graphics) {
    if (!_running) return;
    _running = false;
    graphics.endDrawing();
  }

  @override
  void cancel([dynamic reason]) {
    _cancelled = true;
    final graphics = _graphics;
    if (graphics != null) {
      _finish(graphics);
    }
  }
}

PDFPageRenderer createCanvasPageRenderer(RenderParameters parameters) {
  final context = parameters.canvasContext;
  if (context is! web.CanvasRenderingContext2D) {
    throw ArgumentError.value(
      context,
      'canvasContext',
      'must be a CanvasRenderingContext2D',
    );
  }
  return CanvasPageRenderer(context);
}
