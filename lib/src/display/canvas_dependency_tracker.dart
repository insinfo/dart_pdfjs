// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of pdf.js `display/canvas_dependency_tracker.js`: the trackers used
/// by [CanvasGraphics] to record, for each operation of an operator list,
/// the area of the canvas it paints and the operations it depends on.
///
/// The bounding boxes are used for partial rendering (the detail view of
/// the viewer only runs the operations intersecting the visible area) and,
/// with the dependencies, by the debugger's stepper.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../shared/util.dart' show Util, bboxInit;
import 'canvas_bbox_reader.dart';
import 'font_face_object.dart';

export 'canvas_bbox_reader.dart';

const String _forcedDependencyLabel = '__forcedDependency';

const List<double> _fontIdentityMatrix = <double>[0.001, 0, 0, 0.001, 0, 0];

/// The value stored by a `Uint8ClampedArray` for [value].
int _clampToByte(double value) {
  if (value.isNaN) {
    return 0;
  }
  if (value <= 0) {
    return 0;
  }
  if (value >= 255) {
    return 255;
  }
  return value.round();
}

void _expandBBox(
  Uint8ClampedList array,
  int index,
  double minX,
  double minY,
  double maxX,
  double maxY,
) {
  if (index < 0) {
    // An undefined index in pdf.js (see [DependencyTracker]).
    return;
  }
  array[index * 4 + 0] =
      _clampToByte(math.min(array[index * 4 + 0].toDouble(), minX));
  array[index * 4 + 1] =
      _clampToByte(math.min(array[index * 4 + 1].toDouble(), minY));
  array[index * 4 + 2] =
      _clampToByte(math.max(array[index * 4 + 2].toDouble(), maxX));
  array[index * 4 + 3] =
      _clampToByte(math.max(array[index * 4 + 3].toDouble(), maxY));
}

/// `Util.multiplyByDOMMatrix`.
List<double> _multiplyByDOMMatrix(List<double> m, web.DOMMatrix md) {
  return <double>[
    m[0] * md.a + m[2] * md.b,
    m[1] * md.a + m[3] * md.b,
    m[0] * md.c + m[2] * md.d,
    m[1] * md.c + m[3] * md.d,
    m[0] * md.e + m[2] * md.f + m[4],
    m[1] * md.e + m[3] * md.f + m[5],
  ];
}

/// `Util.domMatrixToTransform`.
List<double> _domMatrixToTransform(web.DOMMatrix dm) =>
    <double>[dm.a, dm.b, dm.c, dm.d, dm.e, dm.f];

/// `MathClamp`.
double _mathClamp(double v, double min, double max) =>
    math.min(math.max(v, min), max);

DependencyDebugMetadata? _ensureDebugMetadata(
  Map<int, DependencyDebugMetadata>? map,
  int key,
) =>
    map?.putIfAbsent(key, DependencyDebugMetadata.new);

/// Called when a save (or an open marker) is popped, with the index of the
/// save operation and the index of the operation popping it.
typedef OnSavePopped = void Function(int lastSave, int opIdx);

// NOTE: CanvasBBoxTracker, CanvasDependencyTracker and
// CanvasNestedDependencyTracker must all have the same interface.

/// The interface shared by [CanvasBBoxTracker], [CanvasDependencyTracker]
/// and [CanvasNestedDependencyTracker] (the `dependencyTracker` of
/// `CanvasGraphics` in pdf.js).
///
/// All the methods return the tracker itself, to allow chaining.
///
/// A negative operation index stands for the `undefined` index of pdf.js
/// (e.g. the `restore()` calls of `CanvasGraphics.#restoreInitialState`):
/// it is ignored when updating the bounding boxes and the debug metadata.
abstract interface class DependencyTracker {
  /// The current clip box, in canvas pixels (`[minX, minY, maxX, maxY]`).
  List<double> get clipBox;

  void growOperationsCount(int operationsCount);

  DependencyTracker save(int opIdx);

  DependencyTracker restore(int opIdx);

  DependencyTracker recordOpenMarker(int idx);

  int? getOpenMarker();

  DependencyTracker recordCloseMarker(int opIdx);

  // Marked content needs a separate stack from save/restore, because they
  // form two independent trees.
  DependencyTracker beginMarkedContent(int opIdx);

  DependencyTracker endMarkedContent(int opIdx);

  DependencyTracker pushBaseTransform(web.CanvasRenderingContext2D ctx);

  DependencyTracker popBaseTransform();

  DependencyTracker resetBBox(int idx);

  DependencyTracker recordClipBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    double minX,
    double maxX,
    double minY,
    double maxY,
  );

  DependencyTracker recordBBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    double minX,
    double maxX,
    double minY,
    double maxY,
  );

  DependencyTracker recordFullPageBBox(int idx);

  DependencyTracker recordOperation(int idx, [bool preserve = false]);

  DependencyTracker bboxToClipBoxDropOperation(
    int idx, [
    bool preserve = false,
  ]);

  BBoxReader take();

  Map<int, DependencyDebugMetadata>? takeDebugMetadata();

  /// [name] is a `SimpleDependency`: "lineWidth", "lineCap", "lineJoin",
  /// "miterLimit", "dash", "strokeAlpha", "fillColor", "fillAlpha",
  /// "globalCompositeOperation", "path", "filter", "font", "fontObj", ...
  DependencyTracker recordSimpleData(String name, int idx);

  /// [name] is an `IncrementalDependency`: "transform", "moveText" or
  /// "sameLineText".
  DependencyTracker recordIncrementalData(String name, int idx);

  DependencyTracker resetIncrementalData(String name, [int? idx]);

  DependencyTracker recordNamedData(String name, int idx);

  DependencyTracker recordSimpleDataFromNamed(
    String name,
    String depName,
    int fallbackIdx,
  );

  // All next operations, until the next .restore(), will depend on this
  DependencyTracker recordFutureForcedDependency(String name, int idx);

  // All next operations, until the next .restore(), will depend on all
  // the already recorded data with the given names.
  DependencyTracker inheritSimpleDataAsFutureForcedDependencies(
    List<String> names,
  );

  DependencyTracker inheritPendingDependenciesAsFutureForcedDependencies();

  DependencyTracker recordCharacterBBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    FontFaceObject? font, [
    double scale = 1,
    double x = 0,
    double y = 0,
    web.TextMetrics Function()? getMeasure,
  ]);

  int? getSimpleIndex(String dependencyName);

  DependencyTracker recordDependencies(int idx, List<String> dependencyNames);

  DependencyTracker recordNamedDependency(int idx, String name);

  DependencyTracker recordShowTextOperation(int idx, [bool preserve = false]);
}

/// Tracks the bounding boxes of the operations.
class CanvasBBoxTracker implements DependencyTracker {
  CanvasBBoxTracker(web.HTMLCanvasElement canvas, int operationsCount)
      : this.withSize(canvas.width, canvas.height, operationsCount);

  /// A tracker for a canvas of [canvasWidth]x[canvasHeight] pixels.
  CanvasBBoxTracker.withSize(
    this._canvasWidth,
    this._canvasHeight,
    int operationsCount,
  ) {
    _initializeBBoxes(operationsCount);
  }

  final List<List<double>> _baseTransformStack = <List<double>>[
    <double>[1, 0, 0, 1, 0, 0],
  ];

  // The clip boxes of the saved states: pdf.js chains them through their
  // prototype, each new clip box starting as a copy of its parent.
  final List<List<double>> _clipBoxStack = <List<double>>[];

  List<double> _clipBox = <double>[
    double.negativeInfinity,
    double.negativeInfinity,
    double.infinity,
    double.infinity,
  ];

  // Float64List<minX, minY, maxX, maxY>
  final Float64List _pendingBBox = Float64List.fromList(bboxInit);

  int _pendingBBoxIdx = -1;

  final int _canvasWidth;

  final int _canvasHeight;

  // Uint8ClampedList<minX, minY, maxX, maxY>
  late Uint8ClampedList _bboxesCoords;

  late Uint32List _bboxes;

  final List<int> _savesStack = <int>[];

  final List<int> _markedContentStack = <int>[];

  @override
  void growOperationsCount(int operationsCount) {
    if (operationsCount >= _bboxes.length) {
      _initializeBBoxes(operationsCount, _bboxes);
    }
  }

  void _initializeBBoxes(int operationsCount, [Uint32List? oldBBoxes]) {
    final buffer = Uint8ClampedList(operationsCount * 4).buffer;
    _bboxesCoords = buffer.asUint8ClampedList();
    _bboxes = buffer.asUint32List();
    if (oldBBoxes != null && oldBBoxes.isNotEmpty) {
      _bboxes.setAll(0, oldBBoxes);
      _bboxes.fillRange(oldBBoxes.length, _bboxes.length, emptyBBox);
    } else {
      _bboxes.fillRange(0, _bboxes.length, emptyBBox);
    }
  }

  @override
  List<double> get clipBox => _clipBox;

  void _copyBBox(int opIdx, int lastSave) {
    if (opIdx >= 0 && lastSave >= 0) {
      _bboxes[opIdx] = _bboxes[lastSave];
    }
  }

  @override
  CanvasBBoxTracker save(int opIdx) {
    _clipBoxStack.add(_clipBox);
    _clipBox = List<double>.of(_clipBox);
    _savesStack.add(opIdx);
    return this;
  }

  @override
  CanvasBBoxTracker restore(int opIdx, [OnSavePopped? onSavePopped]) {
    if (_clipBoxStack.isEmpty) {
      // Sometimes we call more .restore() than .save(), for
      // example when using CanvasGraphics' #restoreInitialState()
      return this;
    }
    _clipBox = _clipBoxStack.removeLast();

    if (_savesStack.isNotEmpty) {
      final lastSave = _savesStack.removeLast();
      onSavePopped?.call(lastSave, opIdx);
      _copyBBox(opIdx, lastSave);
    }
    return this;
  }

  @override
  CanvasBBoxTracker recordOpenMarker(int idx, [OnSavePopped? onSavePopped]) {
    _savesStack.add(idx);
    return this;
  }

  @override
  int? getOpenMarker() {
    if (_savesStack.isEmpty) {
      return null;
    }
    return _savesStack.last;
  }

  @override
  CanvasBBoxTracker recordCloseMarker(
    int opIdx, [
    OnSavePopped? onSavePopped,
  ]) {
    if (_savesStack.isNotEmpty) {
      final lastSave = _savesStack.removeLast();
      onSavePopped?.call(lastSave, opIdx);
      _copyBBox(opIdx, lastSave);
    }
    return this;
  }

  // Marked content needs a separate stack from save/restore, because they
  // form two independent trees.
  @override
  CanvasBBoxTracker beginMarkedContent(int opIdx) {
    _markedContentStack.add(opIdx);
    return this;
  }

  @override
  CanvasBBoxTracker endMarkedContent(int opIdx, [OnSavePopped? onSavePopped]) {
    if (_markedContentStack.isNotEmpty) {
      final lastSave = _markedContentStack.removeLast();
      onSavePopped?.call(lastSave, opIdx);
      _copyBBox(opIdx, lastSave);
    }
    return this;
  }

  @override
  CanvasBBoxTracker pushBaseTransform(web.CanvasRenderingContext2D ctx) {
    _baseTransformStack.add(
      _multiplyByDOMMatrix(_baseTransformStack.last, ctx.getTransform()),
    );
    return this;
  }

  @override
  CanvasBBoxTracker popBaseTransform() {
    if (_baseTransformStack.length > 1) {
      _baseTransformStack.removeLast();
    }
    return this;
  }

  @override
  CanvasBBoxTracker resetBBox(int idx) {
    if (_pendingBBoxIdx != idx) {
      _pendingBBoxIdx = idx;
      _pendingBBox.setAll(0, bboxInit);
    }
    return this;
  }

  @override
  CanvasBBoxTracker recordClipBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    double minX,
    double maxX,
    double minY,
    double maxY,
  ) {
    final transform =
        _multiplyByDOMMatrix(_baseTransformStack.last, ctx.getTransform());
    final clipBox = List<double>.of(bboxInit);
    Util.axialAlignedBoundingBox(
      <double>[minX, minY, maxX, maxY],
      transform,
      clipBox,
    );
    final intersection = Util.intersect(_clipBox, clipBox);
    if (intersection != null) {
      _clipBox[0] = intersection[0];
      _clipBox[1] = intersection[1];
      _clipBox[2] = intersection[2];
      _clipBox[3] = intersection[3];
    } else {
      _clipBox[0] = _clipBox[1] = double.infinity;
      _clipBox[2] = _clipBox[3] = double.negativeInfinity;
    }
    return this;
  }

  @override
  CanvasBBoxTracker recordBBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    double minX,
    double maxX,
    double minY,
    double maxY,
  ) {
    final clipBox = _clipBox;
    if (clipBox[0] == double.infinity) {
      return this;
    }

    final transform =
        _multiplyByDOMMatrix(_baseTransformStack.last, ctx.getTransform());
    if (clipBox[0] == double.negativeInfinity) {
      Util.axialAlignedBoundingBox(
        <double>[minX, minY, maxX, maxY],
        transform,
        _pendingBBox,
      );
      return this;
    }

    final bbox = List<double>.of(bboxInit);
    Util.axialAlignedBoundingBox(
      <double>[minX, minY, maxX, maxY],
      transform,
      bbox,
    );

    _pendingBBox[0] = _mathClamp(bbox[0], clipBox[0], _pendingBBox[0]);
    _pendingBBox[1] = _mathClamp(bbox[1], clipBox[1], _pendingBBox[1]);
    _pendingBBox[2] = _mathClamp(bbox[2], _pendingBBox[2], clipBox[2]);
    _pendingBBox[3] = _mathClamp(bbox[3], _pendingBBox[3], clipBox[3]);
    return this;
  }

  @override
  CanvasBBoxTracker recordFullPageBBox(int idx) {
    _pendingBBox[0] = math.max(0, _clipBox[0]);
    _pendingBBox[1] = math.max(0, _clipBox[1]);
    _pendingBBox[2] = math.min(_canvasWidth.toDouble(), _clipBox[2]);
    _pendingBBox[3] = math.min(_canvasHeight.toDouble(), _clipBox[3]);
    return this;
  }

  @override
  CanvasBBoxTracker recordOperation(
    int idx, [
    bool preserve = false,
    List<Iterable<int>>? dependencyLists,
  ]) {
    if (_pendingBBoxIdx != idx) {
      return this;
    }

    final minX = ((_pendingBBox[0] * 256) / _canvasWidth).floorToDouble();
    final minY = ((_pendingBBox[1] * 256) / _canvasHeight).floorToDouble();
    final maxX = ((_pendingBBox[2] * 256) / _canvasWidth).ceilToDouble();
    final maxY = ((_pendingBBox[3] * 256) / _canvasHeight).ceilToDouble();

    _expandBBox(_bboxesCoords, idx, minX, minY, maxX, maxY);
    if (dependencyLists != null) {
      for (final dependencies in dependencyLists) {
        for (final depIdx in dependencies) {
          if (depIdx != idx) {
            _expandBBox(_bboxesCoords, depIdx, minX, minY, maxX, maxY);
          }
        }
      }
    }

    if (!preserve) {
      _pendingBBoxIdx = -1;
    }

    return this;
  }

  @override
  CanvasBBoxTracker bboxToClipBoxDropOperation(
    int idx, [
    bool preserve = false,
  ]) {
    if (_pendingBBoxIdx == idx) {
      _pendingBBoxIdx = -1;

      _clipBox[0] = math.max(_clipBox[0], _pendingBBox[0]);
      _clipBox[1] = math.max(_clipBox[1], _pendingBBox[1]);
      _clipBox[2] = math.min(_clipBox[2], _pendingBBox[2]);
      _clipBox[3] = math.min(_clipBox[3], _pendingBBox[3]);
    }
    return this;
  }

  @override
  BBoxReader take() => BBoxReader(_bboxes, _bboxesCoords);

  @override
  Map<int, DependencyDebugMetadata>? takeDebugMetadata() {
    throw StateError('Unreachable');
  }

  @override
  CanvasBBoxTracker recordSimpleData(String name, int idx) => this;

  @override
  CanvasBBoxTracker recordIncrementalData(String name, int idx) => this;

  @override
  CanvasBBoxTracker resetIncrementalData(String name, [int? idx]) => this;

  @override
  CanvasBBoxTracker recordNamedData(String name, int idx) => this;

  @override
  CanvasBBoxTracker recordSimpleDataFromNamed(
    String name,
    String depName,
    int fallbackIdx,
  ) =>
      this;

  @override
  CanvasBBoxTracker recordFutureForcedDependency(String name, int idx) => this;

  @override
  CanvasBBoxTracker inheritSimpleDataAsFutureForcedDependencies(
    List<String> names,
  ) =>
      this;

  @override
  CanvasBBoxTracker inheritPendingDependenciesAsFutureForcedDependencies() =>
      this;

  @override
  CanvasBBoxTracker recordCharacterBBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    FontFaceObject? font, [
    double scale = 1,
    double x = 0,
    double y = 0,
    web.TextMetrics Function()? getMeasure,
  ]) =>
      this;

  @override
  int? getSimpleIndex(String dependencyName) => null;

  @override
  CanvasBBoxTracker recordDependencies(
    int idx,
    List<String> dependencyNames,
  ) =>
      this;

  @override
  CanvasBBoxTracker recordNamedDependency(int idx, String name) => this;

  @override
  CanvasBBoxTracker recordShowTextOperation(
    int idx, [
    bool preserve = false,
  ]) =>
      this;
}

/// The `SimpleDependency` indices of a graphics state: pdf.js chains them
/// through their prototype, so that a saved state sees (and can shadow) the
/// values of its parent.
class _SimpleData {
  _SimpleData([this._parent]);

  final _SimpleData? _parent;

  final Map<String, int> _own = <String, int>{};

  _SimpleData? get parent => _parent;

  bool contains(String name) =>
      _own.containsKey(name) || (_parent?.contains(name) ?? false);

  int? operator [](String name) => _own[name] ?? _parent?[name];

  void operator []=(String name, int idx) {
    _own[name] = idx;
  }
}

/// An `IncrementalDependency` list of a graphics state.
///
/// In pdf.js the list of a saved state is an object whose prototype is the
/// list of the parent state: it sees the indices of its parent (until it is
/// reset) followed by its own ones.
class _IncrementalList {
  _IncrementalList([this._parent]);

  final _IncrementalList? _parent;

  bool _inheritParent = true;

  final List<int> _own = <int>[];

  void add(int idx) => _own.add(idx);

  void clear() {
    _inheritParent = false;
    _own.clear();
  }

  void forEach(void Function(int idx) action) {
    if (_inheritParent) {
      _parent?.forEach(action);
    }
    _own.forEach(action);
  }
}

/// The `InternalIncrementalDependency` lists of a graphics state.
class _IncrementalData {
  _IncrementalData([this.parent])
      : lists = <String, _IncrementalList>{
          for (final name in _names)
            name: _IncrementalList(parent?.lists[name]),
        };

  static const List<String> _names = <String>[
    'transform',
    'moveText',
    'sameLineText',
    _forcedDependencyLabel,
  ];

  final _IncrementalData? parent;

  final Map<String, _IncrementalList> lists;
}

/// Tracks the dependencies (the graphics state operations they rely on) of
/// the operations, besides their bounding boxes.
class CanvasDependencyTracker implements DependencyTracker {
  CanvasDependencyTracker(this._bboxTracker,
      [bool recordDebugMetadata = false]) {
    if (recordDebugMetadata) {
      final debugMetadata = _debugMetadata = <int, DependencyDebugMetadata>{};
      _recordDebugMetadataDepenencyAfterRestore = (lastSave, opIdx) {
        if (opIdx >= 0 && lastSave >= 0) {
          _ensureDebugMetadata(debugMetadata, opIdx)!
              .dependencies
              .add(lastSave);
        }
      };
    }
  }

  /// Record<SimpleDependency, number>
  _SimpleData _simple = _SimpleData();

  /// Record<InternalIncrementalDependency, number[]>
  _IncrementalData _incremental = _IncrementalData();

  final Map<String, int> _namedDependencies = <String, int>{};

  final Set<int> _pendingDependencies = <int>{};

  final Map<FontFaceObject, bool> _fontBBoxTrustworthy =
      <FontFaceObject, bool>{};

  Map<int, DependencyDebugMetadata>? _debugMetadata;

  OnSavePopped? _recordDebugMetadataDepenencyAfterRestore;

  final CanvasBBoxTracker _bboxTracker;

  @override
  List<double> get clipBox => _bboxTracker.clipBox;

  @override
  void growOperationsCount(int operationsCount) {
    _bboxTracker.growOperationsCount(operationsCount);
  }

  @override
  CanvasDependencyTracker save(int opIdx) {
    _simple = _SimpleData(_simple);
    _incremental = _IncrementalData(_incremental);
    _bboxTracker.save(opIdx);

    return this;
  }

  @override
  CanvasDependencyTracker restore(int opIdx) {
    _bboxTracker.restore(opIdx, _recordDebugMetadataDepenencyAfterRestore);

    final previous = _simple.parent;
    if (previous == null) {
      // Sometimes we call more .restore() than .save(), for
      // example when using CanvasGraphics' #restoreInitialState()
      return this;
    }
    _simple = previous;
    _incremental = _incremental.parent!;

    return this;
  }

  @override
  CanvasDependencyTracker recordOpenMarker(int opIdx) {
    _bboxTracker.recordOpenMarker(
      opIdx,
      _recordDebugMetadataDepenencyAfterRestore,
    );
    return this;
  }

  @override
  int? getOpenMarker() => _bboxTracker.getOpenMarker();

  @override
  CanvasDependencyTracker recordCloseMarker(int opIdx) {
    _bboxTracker.recordCloseMarker(
      opIdx,
      _recordDebugMetadataDepenencyAfterRestore,
    );
    return this;
  }

  @override
  CanvasDependencyTracker beginMarkedContent(int opIdx) {
    _bboxTracker.beginMarkedContent(opIdx);
    return this;
  }

  @override
  CanvasDependencyTracker endMarkedContent(int opIdx) {
    _bboxTracker.endMarkedContent(
      opIdx,
      _recordDebugMetadataDepenencyAfterRestore,
    );
    return this;
  }

  @override
  CanvasDependencyTracker pushBaseTransform(web.CanvasRenderingContext2D ctx) {
    _bboxTracker.pushBaseTransform(ctx);
    return this;
  }

  @override
  CanvasDependencyTracker popBaseTransform() {
    _bboxTracker.popBaseTransform();
    return this;
  }

  @override
  CanvasDependencyTracker recordSimpleData(String name, int idx) {
    _simple[name] = idx;
    return this;
  }

  @override
  CanvasDependencyTracker recordIncrementalData(String name, int idx) {
    _incremental.lists[name]!.add(idx);
    return this;
  }

  @override
  CanvasDependencyTracker resetIncrementalData(String name, [int? idx]) {
    _incremental.lists[name]!.clear();
    return this;
  }

  @override
  CanvasDependencyTracker recordNamedData(String name, int idx) {
    _namedDependencies[name] = idx;
    return this;
  }

  @override
  CanvasDependencyTracker recordSimpleDataFromNamed(
    String name,
    String depName,
    int fallbackIdx,
  ) {
    _simple[name] = _namedDependencies[depName] ?? fallbackIdx;
    return this;
  }

  // All next operations, until the next .restore(), will depend on this
  @override
  CanvasDependencyTracker recordFutureForcedDependency(String name, int idx) {
    recordIncrementalData(_forcedDependencyLabel, idx);
    return this;
  }

  // All next operations, until the next .restore(), will depend on all
  // the already recorded data with the given names.
  @override
  CanvasDependencyTracker inheritSimpleDataAsFutureForcedDependencies(
    List<String> names,
  ) {
    for (final name in names) {
      if (_simple.contains(name)) {
        recordFutureForcedDependency(name, _simple[name]!);
      }
    }
    return this;
  }

  @override
  CanvasDependencyTracker
      inheritPendingDependenciesAsFutureForcedDependencies() {
    for (final dep in _pendingDependencies) {
      recordFutureForcedDependency(_forcedDependencyLabel, dep);
    }
    return this;
  }

  @override
  CanvasDependencyTracker resetBBox(int idx) {
    _bboxTracker.resetBBox(idx);
    return this;
  }

  @override
  CanvasDependencyTracker recordClipBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    double minX,
    double maxX,
    double minY,
    double maxY,
  ) {
    _bboxTracker.recordClipBox(idx, ctx, minX, maxX, minY, maxY);
    return this;
  }

  @override
  CanvasDependencyTracker recordBBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    double minX,
    double maxX,
    double minY,
    double maxY,
  ) {
    _bboxTracker.recordBBox(idx, ctx, minX, maxX, minY, maxY);
    return this;
  }

  @override
  CanvasDependencyTracker recordCharacterBBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    FontFaceObject? font, [
    double scale = 1,
    double x = 0,
    double y = 0,
    web.TextMetrics Function()? getMeasure,
  ]) {
    // A `null` font forces the usage of [getMeasure] (pdf.js passes a fake
    // `{ bbox: null }` font when the character has already been measured).
    final fontBBox = font?.bbox;
    bool? isBBoxTrustworthy;
    List<double>? computedBBox;

    if (fontBBox != null) {
      isBBoxTrustworthy =
          // Only use the bounding box defined by the font if it
          // has a non-empty area.
          fontBBox[2] != fontBBox[0] && fontBBox[3] != fontBBox[1]
              ? _fontBBoxTrustworthy[font!]
              : false;

      if (isBBoxTrustworthy != false) {
        computedBBox = <double>[0, 0, 0, 0];
        Util.axialAlignedBoundingBox(
          fontBBox,
          font!.fontMatrix ?? _fontIdentityMatrix,
          computedBBox,
        );
        if (scale != 1 || x != 0 || y != 0) {
          Util.scaleMinMax(<double>[scale, 0, 0, -scale, x, y], computedBBox);
        }

        if (isBBoxTrustworthy == true) {
          return recordBBox(
            idx,
            ctx,
            computedBBox[0],
            computedBBox[2],
            computedBBox[1],
            computedBBox[3],
          );
        }
      }
    }

    if (getMeasure == null) {
      // We have no way of telling how big this character actually is, record
      // a full page bounding box.
      return recordFullPageBBox(idx);
    }

    final measure = getMeasure();

    if (fontBBox != null && computedBBox != null && isBBoxTrustworthy == null) {
      // If it's the first time we can compare the font bbox with the actual
      // bbox measured when drawing it, check if the one recorded in the font
      // is large enough to cover the actual bbox. If it is, we assume that the
      // font is well-formed and we can use the declared bbox without having to
      // measure it again for every character.
      final trustworthy = isBBoxTrustworthy =
          computedBBox[0] <= x - measure.actualBoundingBoxLeft &&
              computedBBox[2] >= x + measure.actualBoundingBoxRight &&
              computedBBox[1] <= y - measure.actualBoundingBoxAscent &&
              computedBBox[3] >= y + measure.actualBoundingBoxDescent;
      _fontBBoxTrustworthy[font!] = trustworthy;
      if (trustworthy) {
        return recordBBox(
          idx,
          ctx,
          computedBBox[0],
          computedBBox[2],
          computedBBox[1],
          computedBBox[3],
        );
      }
    }

    // The font has no bbox or it is not trustworthy, so we need to
    // return the bounding box based on .measureText().
    return recordBBox(
      idx,
      ctx,
      x - measure.actualBoundingBoxLeft,
      x + measure.actualBoundingBoxRight,
      y - measure.actualBoundingBoxAscent,
      y + measure.actualBoundingBoxDescent,
    );
  }

  @override
  CanvasDependencyTracker recordFullPageBBox(int idx) {
    _bboxTracker.recordFullPageBBox(idx);
    return this;
  }

  @override
  int? getSimpleIndex(String dependencyName) => _simple[dependencyName];

  @override
  CanvasDependencyTracker recordDependencies(
    int idx,
    List<String> dependencyNames,
  ) {
    final pendingDependencies = _pendingDependencies;
    final simple = _simple;
    final incremental = _incremental.lists;
    for (final name in dependencyNames) {
      if (simple.contains(name)) {
        pendingDependencies.add(simple[name]!);
      } else if (incremental.containsKey(name)) {
        incremental[name]!.forEach(pendingDependencies.add);
      }
    }

    return this;
  }

  @override
  CanvasDependencyTracker recordNamedDependency(int idx, String name) {
    final dependency = _namedDependencies[name];
    if (dependency != null) {
      _pendingDependencies.add(dependency);
    }

    return this;
  }

  @override
  CanvasDependencyTracker recordOperation(int idx, [bool preserve = false]) {
    recordDependencies(idx, const <String>[_forcedDependencyLabel]);

    final debugMetadata = _debugMetadata;
    if (debugMetadata != null && idx >= 0) {
      final metadata = _ensureDebugMetadata(debugMetadata, idx)!;
      metadata.dependencies
        ..addAll(_pendingDependencies)
        ..addAll(_bboxTracker._savesStack)
        ..addAll(_bboxTracker._markedContentStack)
        ..remove(idx)
        ..removeWhere((dependency) => dependency < 0);
      metadata.isRenderingOperation = true;
    }

    final needsCleanup = !preserve && idx == _bboxTracker._pendingBBoxIdx;

    _bboxTracker.recordOperation(idx, preserve, <Iterable<int>>[
      _pendingDependencies,
      _bboxTracker._savesStack,
      _bboxTracker._markedContentStack,
    ]);

    if (needsCleanup) {
      _pendingDependencies.clear();
    }

    return this;
  }

  @override
  CanvasDependencyTracker recordShowTextOperation(
    int idx, [
    bool preserve = false,
  ]) {
    final deps = List<int>.of(_pendingDependencies);
    recordOperation(idx, preserve);
    recordIncrementalData('sameLineText', idx);
    for (final dep in deps) {
      recordIncrementalData('sameLineText', dep);
    }
    return this;
  }

  @override
  CanvasDependencyTracker bboxToClipBoxDropOperation(
    int idx, [
    bool preserve = false,
  ]) {
    final needsCleanup = !preserve && idx == _bboxTracker._pendingBBoxIdx;
    _bboxTracker.bboxToClipBoxDropOperation(idx);
    if (needsCleanup) {
      _pendingDependencies.clear();
    }
    return this;
  }

  @override
  BBoxReader take() {
    _fontBBoxTrustworthy.clear();
    return _bboxTracker.take();
  }

  @override
  Map<int, DependencyDebugMetadata>? takeDebugMetadata() => _debugMetadata;
}

/// Used to track dependencies of nested operations list, that
/// should actually all map to the index of the operation that
/// contains the nested list.
class CanvasNestedDependencyTracker implements DependencyTracker {
  CanvasNestedDependencyTracker._(
    this._dependencyTracker,
    this._opIdx,
    this._ignoreBBoxes,
  );

  /// The tracker of the operations nested in the operation [opIdx].
  ///
  /// The goal of CanvasNestedDependencyTracker is to collapse all operations
  /// into a single one: if [dependencyTracker] is already a
  /// CanvasNestedDependencyTracker (with the same [ignoreBBoxes]), it is
  /// returned as is, since that is already happening.
  static DependencyTracker wrap(
    DependencyTracker dependencyTracker,
    int opIdx, [
    bool ignoreBBoxes = false,
  ]) {
    if (dependencyTracker is CanvasNestedDependencyTracker &&
        dependencyTracker._ignoreBBoxes == ignoreBBoxes) {
      return dependencyTracker;
    }
    return CanvasNestedDependencyTracker._(
      dependencyTracker,
      opIdx,
      ignoreBBoxes,
    );
  }

  final DependencyTracker _dependencyTracker;

  final int _opIdx;

  final bool _ignoreBBoxes;

  int _nestingLevel = 0;

  int _savesLevel = 0;

  @override
  List<double> get clipBox => _dependencyTracker.clipBox;

  @override
  void growOperationsCount(int operationsCount) {
    throw StateError('Unreachable');
  }

  @override
  CanvasNestedDependencyTracker save(int opIdx) {
    _savesLevel++;
    _dependencyTracker.save(_opIdx);
    return this;
  }

  @override
  CanvasNestedDependencyTracker restore(int opIdx) {
    if (_savesLevel > 0) {
      _dependencyTracker.restore(_opIdx);
      _savesLevel--;
    }
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordOpenMarker(int idx) {
    _nestingLevel++;
    return this;
  }

  @override
  int? getOpenMarker() =>
      _nestingLevel > 0 ? _opIdx : _dependencyTracker.getOpenMarker();

  @override
  CanvasNestedDependencyTracker recordCloseMarker(int idx) {
    _nestingLevel--;
    return this;
  }

  @override
  CanvasNestedDependencyTracker beginMarkedContent(int opIdx) => this;

  @override
  CanvasNestedDependencyTracker endMarkedContent(int opIdx) => this;

  @override
  CanvasNestedDependencyTracker pushBaseTransform(
    web.CanvasRenderingContext2D ctx,
  ) {
    _dependencyTracker.pushBaseTransform(ctx);
    return this;
  }

  @override
  CanvasNestedDependencyTracker popBaseTransform() {
    _dependencyTracker.popBaseTransform();
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordSimpleData(String name, int idx) {
    _dependencyTracker.recordSimpleData(name, _opIdx);
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordIncrementalData(String name, int idx) {
    _dependencyTracker.recordIncrementalData(name, _opIdx);
    return this;
  }

  @override
  CanvasNestedDependencyTracker resetIncrementalData(
    String name, [
    int? idx,
  ]) {
    _dependencyTracker.resetIncrementalData(name, _opIdx);
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordNamedData(String name, int idx) {
    // Nested dependencies are not visible to the outside.
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordSimpleDataFromNamed(
    String name,
    String depName,
    int fallbackIdx,
  ) {
    _dependencyTracker.recordSimpleDataFromNamed(name, depName, _opIdx);
    return this;
  }

  // All next operations, until the next .restore(), will depend on this
  @override
  CanvasNestedDependencyTracker recordFutureForcedDependency(
    String name,
    int idx,
  ) {
    _dependencyTracker.recordFutureForcedDependency(name, _opIdx);
    return this;
  }

  // All next operations, until the next .restore(), will depend on all
  // the already recorded data with the given names.
  @override
  CanvasNestedDependencyTracker inheritSimpleDataAsFutureForcedDependencies(
    List<String> names,
  ) {
    _dependencyTracker.inheritSimpleDataAsFutureForcedDependencies(names);
    return this;
  }

  @override
  CanvasNestedDependencyTracker
      inheritPendingDependenciesAsFutureForcedDependencies() {
    _dependencyTracker.inheritPendingDependenciesAsFutureForcedDependencies();
    return this;
  }

  @override
  CanvasNestedDependencyTracker resetBBox(int idx) {
    if (!_ignoreBBoxes) {
      _dependencyTracker.resetBBox(_opIdx);
    }
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordClipBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    double minX,
    double maxX,
    double minY,
    double maxY,
  ) {
    if (!_ignoreBBoxes) {
      _dependencyTracker.recordClipBox(_opIdx, ctx, minX, maxX, minY, maxY);
    }
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordBBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    double minX,
    double maxX,
    double minY,
    double maxY,
  ) {
    if (!_ignoreBBoxes) {
      _dependencyTracker.recordBBox(_opIdx, ctx, minX, maxX, minY, maxY);
    }
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordCharacterBBox(
    int idx,
    web.CanvasRenderingContext2D ctx,
    FontFaceObject? font, [
    double scale = 1,
    double x = 0,
    double y = 0,
    web.TextMetrics Function()? getMeasure,
  ]) {
    if (!_ignoreBBoxes) {
      _dependencyTracker.recordCharacterBBox(
        _opIdx,
        ctx,
        font,
        scale,
        x,
        y,
        getMeasure,
      );
    }
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordFullPageBBox(int idx) {
    if (!_ignoreBBoxes) {
      _dependencyTracker.recordFullPageBBox(_opIdx);
    }
    return this;
  }

  @override
  int? getSimpleIndex(String dependencyName) =>
      _dependencyTracker.getSimpleIndex(dependencyName);

  @override
  CanvasNestedDependencyTracker recordDependencies(
    int idx,
    List<String> dependencyNames,
  ) {
    _dependencyTracker.recordDependencies(_opIdx, dependencyNames);
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordNamedDependency(int idx, String name) {
    _dependencyTracker.recordNamedDependency(_opIdx, name);
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordOperation(
    int idx, [
    bool preserve = false,
  ]) {
    _dependencyTracker.recordOperation(_opIdx, true);
    return this;
  }

  @override
  CanvasNestedDependencyTracker recordShowTextOperation(
    int idx, [
    bool preserve = false,
  ]) {
    _dependencyTracker.recordShowTextOperation(_opIdx, true);
    return this;
  }

  @override
  CanvasNestedDependencyTracker bboxToClipBoxDropOperation(
    int idx, [
    bool preserve = false,
  ]) {
    if (!_ignoreBBoxes) {
      _dependencyTracker.bboxToClipBoxDropOperation(_opIdx, true);
    }
    return this;
  }

  @override
  BBoxReader take() {
    throw StateError('Unreachable');
  }

  @override
  Map<int, DependencyDebugMetadata>? takeDebugMetadata() {
    throw StateError('Unreachable');
  }
}

/// The dependencies of the various kinds of operations.
abstract final class Dependencies {
  static const List<String> stroke = <String>[
    'path',
    'transform',
    'filter',
    'strokeColor',
    'strokeAlpha',
    'lineWidth',
    'lineCap',
    'lineJoin',
    'miterLimit',
    'dash',
  ];

  static const List<String> fill = <String>[
    'path',
    'transform',
    'filter',
    'fillColor',
    'fillAlpha',
    'globalCompositeOperation',
    'SMask',
  ];

  static const List<String> imageXObject = <String>[
    'transform',
    'SMask',
    'filter',
    'fillAlpha',
    'strokeAlpha',
    'globalCompositeOperation',
  ];

  static const List<String> rawFillPath = <String>[
    'filter',
    'fillColor',
    'fillAlpha',
  ];

  static const List<String> showText = <String>[
    'transform',
    'leading',
    'charSpacing',
    'wordSpacing',
    'hScale',
    'textRise',
    'moveText',
    'textMatrix',
    'font',
    'fontObj',
    'filter',
    'fillColor',
    'textRenderingMode',
    'SMask',
    'fillAlpha',
    'strokeAlpha',
    'globalCompositeOperation',
    //
    'sameLineText',
  ];

  static const List<String> transform = <String>['transform'];

  static const List<String> transformAndFill = <String>[
    'transform',
    'fillColor',
  ];
}

/// Track the locations of images in the canvas. For each image it computes
/// a bounding box as a potentially rotated rectangle, matching the rotation of
/// the current canvas transform.
///
/// NOTE: pdf.js stores the coordinates in a `Float16Array` when available;
/// Dart has no 16-bit float typed list, hence a [Float32List] is used.
class CanvasImagesTracker {
  CanvasImagesTracker(web.HTMLCanvasElement canvas)
      : this.withSize(canvas.width, canvas.height);

  /// A tracker for a canvas of [canvasWidth]x[canvasHeight] pixels.
  CanvasImagesTracker.withSize(this._canvasWidth, this._canvasHeight);

  final int _canvasWidth;

  final int _canvasHeight;

  int _capacity = 4;

  int _count = 0;

  // Array of [x1, y1, x2, y2, x3, y3] coordinates.
  // We need three points to be able to represent a rectangle with a transform
  // applied.
  Float32List _coords = Float32List(4 * 6);

  void record(
    web.CanvasRenderingContext2D ctx,
    num width,
    num height,
    List<double> clipBox,
  ) {
    if (_count == _capacity) {
      _capacity *= 2;
      final newCoords = Float32List(_capacity * 6);
      newCoords.setAll(0, _coords);
      _coords = newCoords;
    }

    final transform = _domMatrixToTransform(ctx.getTransform());

    // We want top left, bottom left, top right.
    // (0, 0) is the bottom left corner.
    List<double>? coords;

    if (clipBox[0] != double.infinity) {
      final bbox = List<double>.of(bboxInit);
      Util.axialAlignedBoundingBox(
        <num>[0, -height, width, 0],
        transform,
        bbox,
      );

      final finalBBox = Util.intersect(clipBox, bbox);
      if (finalBBox == null) {
        // The image is fully clipped out.
        return;
      }

      final [minX, minY, maxX, maxY] = finalBBox;

      if (minX != bbox[0] ||
          minY != bbox[1] ||
          maxX != bbox[2] ||
          maxY != bbox[3]) {
        // The clip box affects the image drawing. We need to compute a
        // transform that takes the image bbox and fits it into the final bbox,
        // so that we can then apply it to the original image shape (the
        // non-axially-aligned rectangle).
        final rotationAngle = math.atan2(transform[1], transform[0]);

        // Normalize the angle to be between 0 and 90 degrees.
        final sin = math.sin(rotationAngle).abs();
        final cos = math.cos(rotationAngle).abs();

        if (sin < 1e-6 ||
            cos < 1e-6 ||
            // The logic in the `else` case gives more accurate bounding boxes
            // for rotated images, but the equation it uses does not give a
            // result when the rotation is exactly 45 degrees, because there
            // are infinite possible rectangles that can fit into the same
            // bbox with that same 45deg rotation. Fallback to returning the
            // whole bbox.
            (sin - cos).abs() < 1e-6) {
          coords = <double>[minX, minY, minX, maxY, maxX, minY];
        } else {
          // We cannot just scale the bbox into the original bbox, because that
          // would not preserve the 90deg corners if they have been rotated.
          // We instead need to find the transform that maps the original
          // rectangle into the only rectangle that is rotated by the expected
          // angle and fits into the final bbox.
          //
          // This represents the final bbox, with the top-left corner having
          // coordinates (minX, minY) and the bottom-right corner having
          // coordinates (maxX, maxY). Alpha is the rotation angle, and a and b
          // are helper variables used to compute the effective transform.
          //
          //               ------------b----------
          //              +-----------------------*----+
          //            | |                _ -‾    \   |
          //            a |           _ -‾          \  |
          //            | |alpha _ -‾                \ |
          //            | | _ -‾                      \|
          //              |\                       _ -‾|
          //              | \                 _ -‾     |
          //              |  \           _ -‾          |
          //              |   \     _ -‾               |
          //              +----*-----------------------+

          final finalBBoxWidth = maxX - minX;
          final finalBBoxHeight = maxY - minY;

          final sin2 = sin * sin;
          final cos2 = cos * cos;
          final cosSin = cos * sin;
          final denom = cos2 - sin2;

          final a = (finalBBoxHeight * cos2 - finalBBoxWidth * cosSin) / denom;
          final b = (finalBBoxHeight * cosSin - finalBBoxWidth * sin2) / denom;

          coords = <double>[minX + b, minY, minX, minY + a, maxX, maxY - a];
        }
      }
    }

    if (coords == null) {
      coords = <double>[
        0,
        -height.toDouble(),
        0,
        0,
        width.toDouble(),
        -height.toDouble(),
      ];
      Util.applyTransform(coords, transform, 0);
      Util.applyTransform(coords, transform, 2);
      Util.applyTransform(coords, transform, 4);
    }
    coords[0] /= _canvasWidth;
    coords[1] /= _canvasHeight;
    coords[2] /= _canvasWidth;
    coords[3] /= _canvasHeight;
    coords[4] /= _canvasWidth;
    coords[5] /= _canvasHeight;
    _coords.setAll(_count * 6, coords);
    _count++;
  }

  /// The coordinates of the recorded images: 6 values (3 points, as fractions
  /// of the canvas size) per image.
  Float32List take() => Float32List.sublistView(_coords, 0, _count * 6);
}
