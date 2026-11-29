// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// The platform-neutral results of pdf.js' `CanvasDependencyTracker`
/// (`display/canvas_dependency_tracker.js`): the [BBoxReader] of the
/// recorded bounding boxes, and the [DependencyDebugMetadata] recorded for
/// the debugger.
///
/// They live in their own library, importable on the VM, because
/// `PDFPageProxy.recordedBBoxes` and the debugger hooks expose them, while
/// the trackers themselves need a canvas context.
library;

import 'dart:typed_data';

/// The value of an empty bounding box in the `Uint32List` view of the
/// bounding boxes: `<minX, minY, maxX, maxY> = <255, 255, 0, 0>`.
///
/// This is computed rathter than hard-coded to keep into
/// account the platform's endianess.
final int emptyBBox =
    Uint8List.fromList(const <int>[255, 255, 0, 0]).buffer.asUint32List()[0];

/// Reads the bounding boxes recorded for each operation, as fractions of the
/// canvas size (`0` is the left/top edge, `1` the right/bottom one).
///
/// Each bounding box is stored on 4 bytes (`<minX, minY, maxX, maxY>`, in
/// 1/256 of the canvas size).
class BBoxReader {
  BBoxReader(this._bboxes, this._coords);

  final Uint32List _bboxes;

  final Uint8ClampedList _coords;

  /// The number of operations.
  int get length => _bboxes.length;

  /// Whether the operation at [i] doesn't paint anything on the canvas.
  bool isEmpty(int i) => _bboxes[i] == emptyBBox;

  double minX(int i) => _coords[i * 4 + 0] / 256;

  double minY(int i) => _coords[i * 4 + 1] / 256;

  double maxX(int i) => (_coords[i * 4 + 2] + 1) / 256;

  double maxY(int i) => (_coords[i * 4 + 3] + 1) / 256;
}

/// The dependencies recorded, for the debugger, for an operation.
class DependencyDebugMetadata {
  /// The indices of the operations this operation depends on.
  final Set<int> dependencies = <int>{};

  /// Whether the operation renders something on the canvas.
  bool isRenderingOperation = false;
}
