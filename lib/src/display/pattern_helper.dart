// Copyright 2014 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of pdf.js `display/pattern_helper.js`: the shading and tiling
/// patterns used by [CanvasGraphics].
///
/// Large mesh shadings are rasterized with WebGPU (`webgpu.dart`) once
/// [initGPU] has acquired a device; otherwise the CPU path is used.
library;

import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../shared/util.dart';
import 'canvas.dart';
import 'canvas_factory.dart';
import 'webgpu.dart';

abstract final class PathType {
  static const String fill = 'Fill';
  static const String stroke = 'Stroke';
  static const String shading = 'Shading';
}

// Helpers of `display/display_utils.js` that need a canvas context.

List<double> getCurrentTransform(web.CanvasRenderingContext2D ctx) {
  final m = ctx.getTransform();
  return <double>[m.a, m.b, m.c, m.d, m.e, m.f];
}

List<double> getCurrentTransformInverse(web.CanvasRenderingContext2D ctx) {
  final m = ctx.getTransform().invertSelf();
  return <double>[m.a, m.b, m.c, m.d, m.e, m.f];
}

/// A `DOMMatrix2DInit` dictionary for the matrix `[a, b, c, d, e, f]`.
web.DOMMatrix2DInit domMatrix2D(List<num> m) => web.DOMMatrix2DInit(
      a: m[0],
      b: m[1],
      c: m[2],
      d: m[3],
      e: m[4],
      f: m[5],
    );

/// Calls `ctx.setTransform(a, b, c, d, e, f)`.
void setTransformList(web.CanvasRenderingContext2D ctx, List<num> m) {
  ctx.setTransform(m[0].toJS, m[1], m[2], m[3], m[4], m[5]);
}

/// Calls `ctx.transform(a, b, c, d, e, f)`.
void transformList(web.CanvasRenderingContext2D ctx, List<num> m) {
  ctx.transform(m[0], m[1], m[2], m[3], m[4], m[5]);
}

/// `Math.ceil(value)`, guarded against the non-finite values that Dart can't
/// convert to an `int`.
int _ceil(num value) => value.isFinite ? value.ceil() : 0;

int _floor(num value) => value.isFinite ? value.floor() : 0;

List<double> _doubles(Object? value) =>
    <double>[for (final v in value! as List) (v as num).toDouble()];

List<double>? _doublesOrNull(Object? value) =>
    value is List ? _doubles(value) : null;

void applyBoundingBox(web.CanvasRenderingContext2D ctx, List<double>? bbox) {
  if (bbox == null) {
    return;
  }
  final width = bbox[2] - bbox[0];
  final height = bbox[3] - bbox[1];
  final region = web.Path2D();
  region.rect(bbox[0], bbox[1], width, height);
  ctx.clip(region);
}

/// A fill or stroke "color" which is a pattern (`getPattern` in pdf.js).
abstract interface class CanvasPatternPaint {
  bool isModifyingCurrentTransform();

  /// Returns the value to assign to `fillStyle`/`strokeStyle`: a
  /// `CanvasPattern`, a `CanvasGradient` or a CSS color string.
  JSAny getPattern(
    web.CanvasRenderingContext2D ctx,
    CanvasGraphics owner,
    List<double> inverse,
    String pathType,
    int opIdx,
  );
}

abstract class BaseShadingPattern implements CanvasPatternPaint {
  /// The pattern matrix (`setFill/StrokeColorN ['Shading', id, matrix]`).
  List<double>? matrix;

  @override
  bool isModifyingCurrentTransform() {
    return false;
  }
}

class RadialAxialShadingPattern extends BaseShadingPattern {
  RadialAxialShadingPattern(List<dynamic> ir)
      : _type = ir[1] as String,
        _bbox = _doublesOrNull(ir[2]),
        _colorStops = <(double, String)>[
          for (final stop in ir[3] as List)
            (((stop as List)[0] as num).toDouble(), stop[1] as String),
        ],
        _p0 = _doubles(ir[4]),
        _p1 = _doubles(ir[5]),
        _r0 = (ir[6] as num?)?.toDouble(),
        _r1 = (ir[7] as num?)?.toDouble();

  final String _type;
  final List<double>? _bbox;
  final List<(double, String)> _colorStops;
  final List<double> _p0;
  final List<double> _p1;
  final double? _r0;
  final double? _r1;

  bool isOriginBased() {
    return _p0[0] == 0 &&
        _p0[1] == 0 &&
        (!isRadial() || (_p1[0] == 0 && _p1[1] == 0));
  }

  bool isRadial() {
    return _type == 'radial';
  }

  // Return true when the a circle of a radial gradient isn't fully included in
  // the other circle, which means that the gradient is conic and we need to
  // draw the reversed gradient first to correctly render the pattern (see
  // #20851 and #257).
  bool areConic() {
    if (!isRadial()) {
      return false;
    }
    final dist = _hypot(_p0[0] - _p1[0], _p0[1] - _p1[1]);
    final r0 = _r0!, r1 = _r1!;
    return dist + r1 > r0 && dist + r0 > r1;
  }

  web.CanvasGradient _createGradient(
    web.CanvasRenderingContext2D ctx, [
    List<double>? transform,
  ]) {
    late web.CanvasGradient grad;
    var firstPoint = _p0;
    var secondPoint = _p1;
    if (transform != null) {
      firstPoint = List<double>.of(firstPoint);
      secondPoint = List<double>.of(secondPoint);
      Util.applyTransform(firstPoint, transform);
      Util.applyTransform(secondPoint, transform);
    }
    if (_type == 'axial') {
      grad = ctx.createLinearGradient(
        firstPoint[0],
        firstPoint[1],
        secondPoint[0],
        secondPoint[1],
      );
    } else if (_type == 'radial') {
      var r0 = _r0!;
      var r1 = _r1!;
      if (transform != null) {
        final scale = Float32List(2);
        Util.singularValueDecompose2dScale(transform, scale);
        r0 *= scale[0];
        r1 *= scale[0];
      }
      grad = ctx.createRadialGradient(
        firstPoint[0],
        firstPoint[1],
        r0,
        secondPoint[0],
        secondPoint[1],
        r1,
      );
    }

    for (final (offset, color) in _colorStops) {
      grad.addColorStop(offset, color);
    }
    return grad;
  }

  web.CanvasGradient _createReversedGradient(
    web.CanvasRenderingContext2D ctx, [
    List<double>? transform,
  ]) {
    // Swapped circles: (p1, r1) → (p0, r0), with color stops reversed.
    var firstPoint = _p1;
    var secondPoint = _p0;
    if (transform != null) {
      firstPoint = List<double>.of(firstPoint);
      secondPoint = List<double>.of(secondPoint);
      Util.applyTransform(firstPoint, transform);
      Util.applyTransform(secondPoint, transform);
    }
    var r0 = _r1!;
    var r1 = _r0!;
    if (transform != null) {
      final scale = Float32List(2);
      Util.singularValueDecompose2dScale(transform, scale);
      r0 *= scale[0];
      r1 *= scale[0];
    }
    final grad = ctx.createRadialGradient(
      firstPoint[0],
      firstPoint[1],
      r0,
      secondPoint[0],
      secondPoint[1],
      r1,
    );
    final reversedStops = <(double, String)>[
      for (final (t, c) in _colorStops) (1 - t, c),
    ].reversed;
    for (final (t, c) in reversedStops) {
      grad.addColorStop(t, c);
    }
    return grad;
  }

  @override
  JSAny getPattern(
    web.CanvasRenderingContext2D ctx,
    CanvasGraphics owner,
    List<double> inverse,
    String pathType,
    int opIdx,
  ) {
    JSAny pattern;
    if (pathType == PathType.stroke || pathType == PathType.fill) {
      if (isOriginBased()) {
        var transf = Util.transform(inverse, owner.baseTransform!);
        final matrix = this.matrix;
        if (matrix != null) {
          transf = Util.transform(transf, matrix);
        }
        const precision = 1e-3;
        final n1 = _hypot(transf[0], transf[1]);
        final n2 = _hypot(transf[2], transf[3]);
        final ps = (transf[0] * transf[2] + transf[1] * transf[3]) / (n1 * n2);
        if (ps.abs() < precision) {
          // The images of the basis vectors are orthogonal.
          if (isRadial()) {
            // If the images of the basis vectors are a square then the
            // circles are transformed to circles and we can use a gradient
            // directly.
            if ((n1 - n2).abs() < precision) {
              return _createGradient(ctx, transf);
            }
          } else {
            // The rectangles are transformed to rectangles and we can use a
            // gradient directly.
            return _createGradient(ctx, transf);
          }
        }
      }

      final ownerBBox = owner.current.getClippedPathBoundingBox(
            pathType,
            getCurrentTransform(ctx),
          ) ??
          const <double>[0, 0, 0, 0];
      // Create a canvas that is only as big as the current path. This doesn't
      // allow us to cache the pattern, but it generally creates much smaller
      // canvases and saves memory use. See bug 1722807 for an example.
      final width = math.max(_ceil(ownerBBox[2] - ownerBBox[0]), 1);
      final height = math.max(_ceil(ownerBBox[3] - ownerBBox[1]), 1);

      final tmpCanvas = owner.canvasFactory.create(width, height);

      final tmpCtx = tmpCanvas.context!;
      tmpCtx.clearRect(0, 0, tmpCtx.canvas.width, tmpCtx.canvas.height);
      tmpCtx.beginPath();
      tmpCtx.rect(0, 0, tmpCtx.canvas.width, tmpCtx.canvas.height);
      // Non shading fill patterns are positioned relative to the base transform
      // (usually the page's initial transform), but we may have created a
      // smaller canvas based on the path, so we must account for the shift.
      tmpCtx.translate(-ownerBBox[0], -ownerBBox[1]);
      inverse = Util.transform(inverse, <double>[
        1,
        0,
        0,
        1,
        ownerBBox[0],
        ownerBBox[1],
      ]);

      transformList(tmpCtx, owner.baseTransform!);
      final matrix = this.matrix;
      if (matrix != null) {
        transformList(tmpCtx, matrix);
      }
      applyBoundingBox(tmpCtx, _bbox);

      if (areConic()) {
        tmpCtx.fillStyle = _createReversedGradient(tmpCtx);
        tmpCtx.fill();
      }
      tmpCtx.fillStyle = _createGradient(tmpCtx);
      tmpCtx.fill();

      final canvasPattern = ctx.createPattern(tmpCanvas.canvas!, 'no-repeat')!;
      owner.canvasFactory.destroy(tmpCanvas);
      canvasPattern.setTransform(domMatrix2D(inverse));
      pattern = canvasPattern;
    } else {
      // Shading fills are applied relative to the current matrix which is also
      // how canvas gradients work, so there's no need to do anything special
      // here.
      if (areConic()) {
        // Draw the reversed gradient first so the normal gradient can
        // correctly overlay it (see _isCircleCenterOutside for details).
        ctx.save();
        applyBoundingBox(ctx, _bbox);
        ctx.fillStyle = _createReversedGradient(ctx);
        ctx.fillRect(-1e10, -1e10, 2e10, 2e10);
        ctx.restore();
      }
      applyBoundingBox(ctx, _bbox);
      pattern = _createGradient(ctx);
    }
    return pattern;
  }
}

class _MeshContext extends MeshTransformContext {
  const _MeshContext({
    required this.coords,
    required this.colors,
    required super.offsetX,
    required super.offsetY,
    required super.scaleX,
    required super.scaleY,
  });

  final List<double> coords;
  final List<int> colors;
}

void _drawTriangle(
  Uint8ClampedList bytes,
  int dataWidth,
  _MeshContext context,
  int p1,
  int p2,
  int p3,
  int c1,
  int c2,
  int c3,
) {
  // Very basic Gouraud-shaded triangle rasterization algorithm.
  final coords = context.coords, colors = context.colors;
  final rowSize = dataWidth * 4;
  int tmp;
  if (coords[p1 * 2 + 1] > coords[p2 * 2 + 1]) {
    tmp = p1;
    p1 = p2;
    p2 = tmp;
    tmp = c1;
    c1 = c2;
    c2 = tmp;
  }
  if (coords[p2 * 2 + 1] > coords[p3 * 2 + 1]) {
    tmp = p2;
    p2 = p3;
    p3 = tmp;
    tmp = c2;
    c2 = c3;
    c3 = tmp;
  }
  if (coords[p1 * 2 + 1] > coords[p2 * 2 + 1]) {
    tmp = p1;
    p1 = p2;
    p2 = tmp;
    tmp = c1;
    c1 = c2;
    c2 = tmp;
  }
  final x1 = (coords[p1 * 2] + context.offsetX) * context.scaleX;
  final y1 = (coords[p1 * 2 + 1] + context.offsetY) * context.scaleY;
  final x2 = (coords[p2 * 2] + context.offsetX) * context.scaleX;
  final y2 = (coords[p2 * 2 + 1] + context.offsetY) * context.scaleY;
  final x3 = (coords[p3 * 2] + context.offsetX) * context.scaleX;
  final y3 = (coords[p3 * 2 + 1] + context.offsetY) * context.scaleY;
  if (y1 >= y3 || !y1.isFinite || !y3.isFinite) {
    return;
  }
  final c1r = colors[c1 * 4],
      c1g = colors[c1 * 4 + 1],
      c1b = colors[c1 * 4 + 2];
  final c2r = colors[c2 * 4],
      c2g = colors[c2 * 4 + 1],
      c2b = colors[c2 * 4 + 2];
  final c3r = colors[c3 * 4],
      c3g = colors[c3 * 4 + 1],
      c3b = colors[c3 * 4 + 2];

  final minY = y1.round(), maxY = y3.round();
  double xa, car, cag, cab;
  double xb, cbr, cbg, cbb;
  for (var y = minY; y <= maxY; y++) {
    if (y < y2) {
      final k = y < y1 ? 0.0 : (y1 - y) / (y1 - y2);
      xa = x1 - (x1 - x2) * k;
      car = c1r - (c1r - c2r) * k;
      cag = c1g - (c1g - c2g) * k;
      cab = c1b - (c1b - c2b) * k;
    } else {
      double k;
      if (y > y3) {
        k = 1;
      } else if (y2 == y3) {
        k = 0;
      } else {
        k = (y2 - y) / (y2 - y3);
      }
      xa = x2 - (x2 - x3) * k;
      car = c2r - (c2r - c3r) * k;
      cag = c2g - (c2g - c3g) * k;
      cab = c2b - (c2b - c3b) * k;
    }

    double k;
    if (y < y1) {
      k = 0;
    } else if (y > y3) {
      k = 1;
    } else {
      k = (y1 - y) / (y1 - y3);
    }
    xb = x1 - (x1 - x3) * k;
    cbr = c1r - (c1r - c3r) * k;
    cbg = c1g - (c1g - c3g) * k;
    cbb = c1b - (c1b - c3b) * k;
    if (!xa.isFinite || !xb.isFinite) {
      continue;
    }
    final x1_ = math.min(xa, xb).round();
    final x2_ = math.max(xa, xb).round();
    var j = rowSize * y + x1_ * 4;
    for (var x = x1_; x <= x2_; x++) {
      k = (xa - x) / (xa - xb);
      if (k < 0 || k.isNaN) {
        k = 0;
      } else if (k > 1) {
        k = 1;
      }
      // Out of bounds writes are ignored by the JavaScript typed arrays.
      if (j >= 0 && j + 3 < bytes.length) {
        bytes[j] = (car - (car - cbr) * k).toInt();
        bytes[j + 1] = (cag - (cag - cbg) * k).toInt();
        bytes[j + 2] = (cab - (cab - cbb) * k).toInt();
        bytes[j + 3] = 255;
      }
      j += 4;
    }
  }
}

class _MeshCanvas {
  _MeshCanvas({
    required this.canvasEntry,
    required this.offsetX,
    required this.offsetY,
    required this.scaleX,
    required this.scaleY,
  });

  final CanvasAndContext canvasEntry;
  final double offsetX;
  final double offsetY;
  final double scaleX;
  final double scaleY;
}

class MeshShadingPattern extends BaseShadingPattern {
  /// Meshes with at most this number of vertices (16 triangles) are always
  /// rasterized on the CPU, even when [isGPUReady].
  static const int gpuMinVertexCount = 48;

  MeshShadingPattern(List<dynamic> ir)
      : _posData = _float32List(ir[2]),
        _colData = _uint8List(ir[3]),
        _vertexCount = (ir[4] as num).toInt(),
        _bounds = _doubles(ir[5]),
        _bbox = _doublesOrNull(ir[6]),
        _background = ir[7] is List ? (ir[7] as List).cast<int>() : null {
    // Pre-compile the mesh pipeline now that we know GPU-renderable content
    // is present; no-op if the GPU is not available or already compiled.
    loadMeshShader();
  }

  // The worker packs the vertex streams as typed arrays (ready to be uploaded
  // to the GPU); other lists are converted.
  static Float32List _float32List(Object? value) =>
      value is Float32List ? value : Float32List.fromList(_doubles(value));

  static Uint8List _uint8List(Object? value) => value is Uint8List
      ? value
      : Uint8List.fromList((value! as List).cast<int>());

  final Float32List _posData;
  final Uint8List _colData;
  final int _vertexCount;
  final List<double> _bounds;
  final List<double>? _bbox;
  final List<int>? _background;

  _MeshCanvas _createMeshCanvas(
    List<double> combinedScale,
    List<int>? backgroundColor,
    BaseCanvasFactory canvasFactory,
  ) {
    // we will increase scale on some weird factor to let antialiasing take
    // care of "rough" edges
    const expectedScale = 1.1;
    // MAX_PATTERN_SIZE is used to avoid OOM situation.
    const maxPatternSize = 3000; // 10in @ 300dpi shall be enough
    // We need to keep transparent border around our pattern for fill():
    // createPattern with 'no-repeat' will bleed edges across entire area.
    const borderSize = 2;

    final offsetX = _floor(_bounds[0]);
    final offsetY = _floor(_bounds[1]);
    final boundsWidth = _ceil(_bounds[2]) - offsetX;
    final boundsHeight = _ceil(_bounds[3]) - offsetY;

    // Ensure that the shading has non-zero width and height, to prevent errors
    // in `pattern_helper.js` (fixes issue17848.pdf).
    var width = math.min(
      _ceil((boundsWidth * combinedScale[0] * expectedScale).abs()),
      maxPatternSize,
    );
    if (width == 0) width = 1;
    var height = math.min(
      _ceil((boundsHeight * combinedScale[1] * expectedScale).abs()),
      maxPatternSize,
    );
    if (height == 0) height = 1;
    final scaleX = boundsWidth != 0 ? boundsWidth / width : 1.0;
    final scaleY = boundsHeight != 0 ? boundsHeight / height : 1.0;

    final context = _MeshContext(
      coords: _posData,
      colors: _colData,
      offsetX: -offsetX.toDouble(),
      offsetY: -offsetY.toDouble(),
      scaleX: 1 / scaleX,
      scaleY: 1 / scaleY,
    );

    final paddedWidth = width + borderSize * 2;
    final paddedHeight = height + borderSize * 2;
    final tmpCanvas = canvasFactory.create(paddedWidth, paddedHeight);

    // Use the GPU path when there are more than 16 triangles (> 48 vertices).
    // With small meshes the GPU overhead is significant and the CPU path is
    // faster. The texture has to move from the GPU to the main thread and it's
    // costly. So it's frequent to have a lot of mesh-based shading patterns
    // when rendering some 3D surfaces (see bug 2030745).
    if (isGPUReady() && _vertexCount > gpuMinVertexCount) {
      tmpCanvas.context!.drawImage(
        drawMeshWithGPU(
          _posData,
          _colData,
          _vertexCount,
          context,
          backgroundColor,
          paddedWidth,
          paddedHeight,
          borderSize,
        ),
        0,
        0,
      );
    } else {
      final bytes = Uint8ClampedList(width * height * 4);
      if (backgroundColor != null) {
        for (var i = 0, ii = bytes.length; i < ii; i += 4) {
          bytes[i] = backgroundColor[0];
          bytes[i + 1] = backgroundColor[1];
          bytes[i + 2] = backgroundColor[2];
          bytes[i + 3] = 255;
        }
      }
      for (var i = 0, ii = _vertexCount; i < ii; i += 3) {
        _drawTriangle(bytes, width, context, i, i + 1, i + 2, i, i + 1, i + 2);
      }
      tmpCanvas.context!.putImageData(
        web.ImageData(bytes.toJS, width, height.toJS),
        borderSize,
        borderSize,
      );
    }

    return _MeshCanvas(
      canvasEntry: tmpCanvas,
      offsetX: offsetX - borderSize * scaleX,
      offsetY: offsetY - borderSize * scaleY,
      scaleX: scaleX,
      scaleY: scaleY,
    );
  }

  @override
  bool isModifyingCurrentTransform() {
    return true;
  }

  @override
  JSAny getPattern(
    web.CanvasRenderingContext2D ctx,
    CanvasGraphics owner,
    List<double> inverse,
    String pathType,
    int opIdx,
  ) {
    applyBoundingBox(ctx, _bbox);
    final scale = Float32List(2);
    final matrix = this.matrix;
    if (pathType == PathType.shading) {
      Util.singularValueDecompose2dScale(getCurrentTransform(ctx), scale);
    } else if (matrix != null) {
      // Obtain scale from matrix and current transformation matrix.
      Util.singularValueDecompose2dScale(matrix, scale);
      final matrixScaleX = scale[0], matrixScaleY = scale[1];
      Util.singularValueDecompose2dScale(owner.baseTransform!, scale);
      scale[0] *= matrixScaleX;
      scale[1] *= matrixScaleY;
    } else {
      Util.singularValueDecompose2dScale(owner.baseTransform!, scale);
    }

    // Rasterizing on the main thread since sending/queue large canvases
    // might cause OOM.
    final temporaryPatternCanvas = _createMeshCanvas(
      <double>[scale[0], scale[1]],
      pathType == PathType.shading ? null : _background,
      owner.canvasFactory,
    );

    if (pathType != PathType.shading) {
      setTransformList(ctx, owner.baseTransform!);
      if (matrix != null) {
        transformList(ctx, matrix);
      }
    }

    ctx.translate(
      temporaryPatternCanvas.offsetX,
      temporaryPatternCanvas.offsetY,
    );
    ctx.scale(temporaryPatternCanvas.scaleX, temporaryPatternCanvas.scaleY);

    final pattern = ctx.createPattern(
      temporaryPatternCanvas.canvasEntry.canvas!,
      'no-repeat',
    )!;
    owner.canvasFactory.destroy(temporaryPatternCanvas.canvasEntry);
    return pattern;
  }
}

class DummyShadingPattern extends BaseShadingPattern {
  @override
  JSAny getPattern(
    web.CanvasRenderingContext2D ctx,
    CanvasGraphics owner,
    List<double> inverse,
    String pathType,
    int opIdx,
  ) {
    return 'hotpink'.toJS;
  }
}

BaseShadingPattern getShadingPattern(List<dynamic> ir) {
  switch (ir[0]) {
    case 'RadialAxial':
      return RadialAxialShadingPattern(ir);
    case 'Mesh':
      return MeshShadingPattern(ir);
    case 'Dummy':
      return DummyShadingPattern();
  }
  throw StateError('Unknown IR type: ${ir[0]}');
}

abstract final class PaintType {
  static const int colored = 1;
  static const int uncolored = 2;
}

/// Creates the [CanvasGraphics] that renders a pattern cell.
typedef CanvasGraphicsFactory = CanvasGraphics Function(
  web.CanvasRenderingContext2D ctx,
  int renderingOpIdx,
);

class _SizeAndScale {
  const _SizeAndScale(this.scale, this.size);

  final double scale;
  final int size;
}

class _PatternCanvas {
  _PatternCanvas({
    required this.canvasEntry,
    required this.scaleX,
    required this.scaleY,
    required this.offsetX,
    required this.offsetY,
  });

  final CanvasAndContext canvasEntry;
  final double scaleX;
  final double scaleY;
  final double offsetX;
  final double offsetY;
}

class TilingPattern implements CanvasPatternPaint {
  TilingPattern(
    List<dynamic> ir,
    this.ctx,
    this.canvasGraphicsFactory,
    this.baseTransform,
  )   : color = ir[1] as String?,
        operatorList = ir[2] as Object,
        matrix = _doublesOrNull(ir[3]),
        bbox = _doubles(ir[4]),
        xstep = (ir[5] as num).toDouble(),
        ystep = (ir[6] as num).toDouble(),
        paintType = (ir[7] as num).toInt(),
        tilingType = (ir[8] as num).toInt(),
        needsIsolation = ir.length > 9 ? (ir[9] as bool?) ?? true : true {
    // baseTransform * patternMatrix.
    final matrix = this.matrix;
    patternBaseMatrix =
        matrix != null ? Util.transform(baseTransform, matrix) : baseTransform;
  }

  // 10in @ 300dpi shall be enough.
  static const int maxPatternSize = 3000;

  final String? color;

  /// The operator list (IR) of the pattern cell.
  final Object operatorList;
  final List<double>? matrix;
  final List<double> bbox;
  final double xstep;
  final double ystep;
  final int paintType;
  final int tilingType;
  final bool needsIsolation;
  final web.CanvasRenderingContext2D ctx;
  final CanvasGraphicsFactory canvasGraphicsFactory;
  final List<double> baseTransform;
  late final List<double> patternBaseMatrix;

  // Returns [n, m] tile index if the fill area fits within one tile,
  // null otherwise.
  List<int>? canSkipPatternCanvas(List<double> dims) {
    final width = dims[0], height = dims[1];
    final offsetX = dims[2], offsetY = dims[3];
    final x0 = bbox[0], y0 = bbox[1], x1 = bbox[2], y1 = bbox[3];
    final absXStep = xstep.abs();
    final absYStep = ystep.abs();

    // dims is in pattern space, so compare directly with xstep/ystep.
    if (width > absXStep + 1e-6 || height > absYStep + 1e-6) {
      return null;
    }

    // Tile n covers [x0+n·xstep, x1+n·xstep]; find the range intersecting
    // [offsetX, offsetX+width].
    final nXFirst = _floor((offsetX - x1) / absXStep) + 1;
    final nXLast = _ceil((offsetX + width - x0) / absXStep) - 1;
    final nYFirst = _floor((offsetY - y1) / absYStep) + 1;
    final nYLast = _ceil((offsetY + height - y0) / absYStep) - 1;
    return nXLast <= nXFirst && nYLast <= nYFirst
        ? <int>[nXFirst, nYFirst]
        : null;
  }

  // Converts clippedBBox from device space to pattern space and stores it
  // as [width, height, offsetX, offsetY] in dims.
  void updatePatternDims(List<double> clippedBBox, List<double> dims) {
    final inv = Util.inverseTransform(patternBaseMatrix);
    final c1 = <double>[clippedBBox[0], clippedBBox[1]];
    final c2 = <double>[clippedBBox[2], clippedBBox[3]];
    Util.applyTransform(c1, inv);
    Util.applyTransform(c2, inv);
    dims[0] = (c2[0] - c1[0]).abs();
    dims[1] = (c2[1] - c1[1]).abs();
    dims[2] = math.min(c1[0], c2[0]);
    dims[3] = math.min(c1[1], c2[1]);
  }

  // Renders the tile operators onto a fresh canvas and returns it.
  CanvasAndContext _renderTileCanvas(
    CanvasGraphics owner,
    int opIdx,
    _SizeAndScale dimx,
    _SizeAndScale dimy,
  ) {
    final x0 = bbox[0], y0 = bbox[1], x1 = bbox[2], y1 = bbox[3];
    final tmpCanvas = owner.canvasFactory.create(dimx.size, dimy.size);
    final tmpCtx = tmpCanvas.context!;
    final graphics = canvasGraphicsFactory(tmpCtx, opIdx);
    graphics.groupLevel = owner.groupLevel;

    setFillAndStrokeStyleToContext(graphics, paintType, color);

    tmpCtx.translate(-dimx.scale * x0, -dimy.scale * y0);
    // 0: sub-ops are indexed under the top-level opIdx from
    // createCanvasGraphics.
    graphics.transform(0, dimx.scale, 0, 0, dimy.scale, 0, 0);

    // Required to balance the save/restore in CanvasGraphics beginDrawing.
    tmpCtx.save();

    clipBbox(graphics, x0, y0, x1, y1);
    graphics.baseTransform = getCurrentTransform(graphics.ctx);
    graphics.executeOperatorList(operatorList);

    graphics.endDrawing();
    tmpCtx.restore();

    return tmpCanvas;
  }

  List<double> _getCombinedScales() {
    final scale = Float32List(2);
    Util.singularValueDecompose2dScale(
      matrix ?? const <double>[1, 0, 0, 1, 0, 0],
      scale,
    );
    final matrixScaleX = scale[0], matrixScaleY = scale[1];
    Util.singularValueDecompose2dScale(baseTransform, scale);
    return <double>[matrixScaleX * scale[0], matrixScaleY * scale[1]];
  }

  // Draws a single tile directly onto owner, clipped to path.
  void drawPattern(
    CanvasGraphics owner,
    web.Path2D path,
    bool useEOFill,
    List<int> tile,
    int opIdx,
  ) {
    final n = tile[0], m = tile[1];
    final x0 = bbox[0], y0 = bbox[1], x1 = bbox[2], y1 = bbox[3];

    owner.save(opIdx);
    if (useEOFill) {
      owner.ctx.clip(path, 'evenodd');
    } else {
      owner.ctx.clip(path);
    }
    // Position tile (n, m) in device space; the clip above is unaffected
    // by setTransform.
    setTransformList(owner.ctx, patternBaseMatrix);
    owner.ctx.translate(n * xstep, m * ystep);
    if (needsIsolation ||
        owner.ctx.globalAlpha != 1 ||
        owner.ctx.globalCompositeOperation != 'source-over' ||
        owner.inSMaskMode) {
      final bboxWidth = x1 - x0;
      final bboxHeight = y1 - y0;
      final combinedScales = _getCombinedScales();
      final dimx = getSizeAndScale(
        bboxWidth,
        ctx.canvas.width,
        combinedScales[0],
      );
      final dimy = getSizeAndScale(
        bboxHeight,
        ctx.canvas.height,
        combinedScales[1],
      );
      // Isolate blend modes from the main canvas.
      final tmpCanvas = _renderTileCanvas(owner, opIdx, dimx, dimy);
      owner.ctx.drawImage(tmpCanvas.canvas!, x0, y0, bboxWidth, bboxHeight);
      owner.canvasFactory.destroy(tmpCanvas);
    } else {
      // No blend modes or transparency: render the tile directly onto owner.
      setFillAndStrokeStyleToContext(owner, paintType, color);
      clipBbox(owner, x0, y0, x1, y1);
      owner.baseTransformStack.add(owner.baseTransform);
      owner.baseTransform = getCurrentTransform(owner.ctx);
      owner.executeOperatorList(operatorList);
      owner.baseTransform = owner.baseTransformStack.removeLast();
    }

    owner.restore(opIdx);
  }

  _PatternCanvas createPatternCanvas(CanvasGraphics owner, int opIdx) {
    final x0 = bbox[0], y0 = bbox[1], x1 = bbox[2], y1 = bbox[3];
    final width = x1 - x0;
    final height = y1 - y0;
    final xstep = this.xstep.abs();
    final ystep = this.ystep.abs();

    info('TilingType: $tilingType');

    // A tiling pattern as defined by PDF spec 8.7.2 is a cell whose size is
    // described by bbox, and may repeat regularly by shifting the cell by
    // xstep and ystep.
    // Because the HTML5 canvas API does not support pattern repetition with
    // gaps in between, we use the xstep/ystep instead of the bbox's size.
    //
    // This has the following consequences (similarly for ystep):
    //
    // - If xstep is the same as bbox, then there is no observable difference.
    //
    // - If xstep is larger than bbox, then the pattern canvas is partially
    //   empty: the area bounded by bbox is painted, the outside area is void.
    //
    // - If xstep is smaller than bbox, then the pixels between xstep and the
    //   bbox boundary will be missing. This is INCORRECT behavior.
    //   "Figures on adjacent tiles should not overlap" (PDF spec 8.7.3.1),
    //   but overlapping cells without common pixels are still valid.

    // Obtain scale from matrix and current transformation matrix.
    final combinedScales = _getCombinedScales();
    final combinedScaleX = combinedScales[0];
    final combinedScaleY = combinedScales[1];

    // Use width and height values that are as close as possible to the end
    // result when the pattern is used. Too low value makes the pattern look
    // blurry. Too large value makes it look too crispy.
    var canvasWidth = width,
        canvasHeight = height,
        redrawHorizontally = false,
        redrawVertically = false;

    if (_ceil(xstep * combinedScaleX) >= _ceil(width * combinedScaleX)) {
      canvasWidth = xstep;
    } else {
      redrawHorizontally = true;
    }
    if (_ceil(ystep * combinedScaleY) >= _ceil(height * combinedScaleY)) {
      canvasHeight = ystep;
    } else {
      redrawVertically = true;
    }

    final dimx = getSizeAndScale(
      canvasWidth,
      ctx.canvas.width,
      combinedScaleX,
    );
    final dimy = getSizeAndScale(
      canvasHeight,
      ctx.canvas.height,
      combinedScaleY,
    );

    final tmpCanvas = _renderTileCanvas(owner, opIdx, dimx, dimy);

    if (redrawHorizontally || redrawVertically) {
      // The tile is overlapping itself, so we create a new tile with
      // dimensions xstep * ystep.
      // Then we draw the overlapping parts of the original tile on the new
      // tile.
      // Just as a side note, the code here works correctly even if we don't
      // have to redraw the tile horizontally or vertically. In that case, the
      // original tile is drawn on the new tile only once, but it's useless.
      final image = tmpCanvas.canvas!;
      if (redrawHorizontally) {
        canvasWidth = xstep;
      }
      if (redrawVertically) {
        canvasHeight = ystep;
      }

      final dimx2 = getSizeAndScale(
        canvasWidth,
        ctx.canvas.width,
        combinedScaleX,
      );
      final dimy2 = getSizeAndScale(
        canvasHeight,
        ctx.canvas.height,
        combinedScaleY,
      );

      final xSize = dimx2.size;
      final ySize = dimy2.size;
      final tmpCanvas2 = owner.canvasFactory.create(xSize, ySize);
      final tmpCtx2 = tmpCanvas2.context!;
      final ii = redrawHorizontally ? _floor(width / xstep) : 0;
      final jj = redrawVertically ? _floor(height / ystep) : 0;

      // Draw the overlapping parts of the original tile on the new tile.
      for (var i = 0; i <= ii; i++) {
        for (var j = 0; j <= jj; j++) {
          tmpCtx2.drawImage(
            image,
            xSize * i,
            ySize * j,
            xSize,
            ySize,
            0,
            0,
            xSize,
            ySize,
          );
        }
      }
      owner.canvasFactory.destroy(tmpCanvas);
      return _PatternCanvas(
        canvasEntry: tmpCanvas2,
        scaleX: dimx2.scale,
        scaleY: dimy2.scale,
        offsetX: x0,
        offsetY: y0,
      );
    }

    return _PatternCanvas(
      canvasEntry: tmpCanvas,
      scaleX: dimx.scale,
      scaleY: dimy.scale,
      offsetX: x0,
      offsetY: y0,
    );
  }

  _SizeAndScale getSizeAndScale(double step, int realOutputSize, double scale) {
    // MAX_PATTERN_SIZE is used to avoid OOM situation.
    // Use the destination canvas's size if it is bigger than the hard-coded
    // limit of MAX_PATTERN_SIZE to avoid clipping patterns that cover the
    // whole canvas.
    final maxSize = math.max(maxPatternSize, realOutputSize);
    var size = _ceil(step * scale);
    if (size >= maxSize) {
      size = maxSize;
    } else {
      scale = size / step;
    }
    // A canvas can't be empty (pdf.js relies on a zero-sized canvas being
    // created silently).
    return _SizeAndScale(scale, math.max(size, 1));
  }

  void clipBbox(
    CanvasGraphics graphics,
    double x0,
    double y0,
    double x1,
    double y1,
  ) {
    final bboxWidth = x1 - x0;
    final bboxHeight = y1 - y0;
    final clip = web.Path2D();
    clip.rect(x0, y0, bboxWidth, bboxHeight);
    Util.axialAlignedBoundingBox(
      <double>[x0, y0, x1, y1],
      getCurrentTransform(graphics.ctx),
      graphics.current.minMax,
    );
    graphics.ctx.clip(clip);
    graphics.current.updateClipFromPath();
  }

  void setFillAndStrokeStyleToContext(
    CanvasGraphics graphics,
    int paintType,
    String? color,
  ) {
    final context = graphics.ctx, current = graphics.current;
    current.patternFill = current.patternStroke = false;
    switch (paintType) {
      case PaintType.colored:
        final fillStyle = ctx.fillStyle, strokeStyle = ctx.strokeStyle;
        context.fillStyle = fillStyle;
        current.fillColor = _styleColor(fillStyle);
        context.strokeStyle = strokeStyle;
        current.strokeColor = _styleColor(strokeStyle);
      case PaintType.uncolored:
        final value = (color ?? '#000000').toJS;
        context.fillStyle = context.strokeStyle = value;
        // Set color needed by image masks (fixes issues 3226 and 8741).
        current.fillColor = current.strokeColor = color ?? '#000000';
      default:
        throw FormatError('Unsupported paint type: $paintType');
    }
  }

  @override
  bool isModifyingCurrentTransform() {
    return false;
  }

  @override
  JSAny getPattern(
    web.CanvasRenderingContext2D ctx,
    CanvasGraphics owner,
    List<double> inverse,
    String pathType,
    int opIdx,
  ) {
    // PDF spec 8.7.2: prepend inverse CTM to patternBaseMatrix to position
    // the CSS pattern.
    final matrix = pathType != PathType.shading
        ? Util.transform(inverse, patternBaseMatrix)
        : inverse;

    final temporaryPatternCanvas = createPatternCanvas(owner, opIdx);

    // Rescale and so that the ctx.createPattern call generates a pattern with
    // the desired size.
    final domMatrix = Util.transform(matrix, <double>[
      1 / temporaryPatternCanvas.scaleX,
      0,
      0,
      1 / temporaryPatternCanvas.scaleY,
      temporaryPatternCanvas.offsetX,
      temporaryPatternCanvas.offsetY,
    ]);

    final pattern = ctx.createPattern(
      temporaryPatternCanvas.canvasEntry.canvas!,
      'repeat',
    )!;
    owner.canvasFactory.destroy(temporaryPatternCanvas.canvasEntry);
    pattern.setTransform(domMatrix2D(domMatrix));

    return pattern;
  }
}

/// A `fillStyle`/`strokeStyle` value which isn't a CSS color string (a
/// `CanvasGradient` or `CanvasPattern` read back from a context).
class CanvasStyleValue {
  const CanvasStyleValue(this.value);

  final JSAny value;
}

/// The color stored in `CanvasExtraState.fillColor/strokeColor` for a
/// `fillStyle`/`strokeStyle` value: the CSS string, or the JS object
/// (gradient/pattern) itself.
Object _styleColor(JSAny style) => style.typeofEquals('string')
    ? (style as JSString).toDart
    : CanvasStyleValue(style);

double _hypot(double x, double y) => math.sqrt(x * x + y * y);
