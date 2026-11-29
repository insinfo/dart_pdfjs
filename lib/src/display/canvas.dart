// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of pdf.js `display/canvas.js`: [CanvasGraphics] executes the
/// operator lists produced by the worker on a Canvas 2D context.
///
/// When a [DependencyTracker] is given, the bounding box and the
/// dependencies of each operation are recorded (for partial rendering and
/// the debugger); an [CanvasImagesTracker] records the location of the
/// images. A [PDFBugStepper] pauses the rendering on its break points.
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../core/fonts.dart' show Glyph;
import '../core/operator_list.dart';
import '../core/primitives.dart' show Name;
import '../shared/image_utils.dart';
import '../shared/util.dart';
import 'canvas_dependency_tracker.dart';
import 'canvas_factory.dart';
import 'debugger_hooks.dart' show PDFBugStepper;
import 'display_utils.dart' show PageViewport, PixelsPerInch;
import 'filter_factory.dart';
import 'font_loader.dart';
import 'optional_content_config.dart';
import 'pattern_helper.dart';
import 'pdf_objects.dart';

// <canvas> contexts store most of the state we need natively.
// However, PDF needs a bit more state, which we store here.
// Minimal font size that would be used during canvas fillText operations.
const int _minFontSize = 16;
// Maximum font size that would be used during canvas fillText operations.
const int _maxFontSize = 100;

// Defines the time the `executeOperatorList`-method is going to be executing
// before it stops and schedules a continue of execution.
const int _executionTime = 15; // ms
// Defines the number of steps before checking the execution time.
const int _executionSteps = 10;

const int _fullChunkHeight = 16;

// Used to get some coordinates.
final Float32List _xy = Float32List(2);

/// The methods mirrored by [mirrorContextOperations].
const List<String> _mirroredMethods = <String>[
  'save',
  'restore',
  'rotate',
  'scale',
  'translate',
  'transform',
  'setTransform',
  'resetTransform',
  'clip',
  'moveTo',
  'lineTo',
  'bezierCurveTo',
  'rect',
  'closePath',
  'beginPath',
];

final Expando<bool> _mirroredContexts = Expando<bool>('mirroring');

/// Overrides certain methods on a 2d ctx so that when they are called they
/// will also call the same method on the destCtx. The methods that are
/// overridden are all the transformation state modifiers, path creation, and
/// save/restore. We only forward these specific methods because they are the
/// only state modifiers that we cannot copy over when we switch contexts.
///
/// To remove mirroring call [removeContextMirroring].
///
/// The overrides are own properties of the JavaScript context object, as in
/// pdf.js, so every call made through `package:web` is forwarded.
void mirrorContextOperations(
  web.CanvasRenderingContext2D ctx,
  web.CanvasRenderingContext2D destCtx,
) {
  if (_mirroredContexts[ctx] == true) {
    throw StateError('Context is already forwarding operations.');
  }
  _mirroredContexts[ctx] = true;

  for (final name in _mirroredMethods) {
    final jsName = name.toJS;
    final original = ctx.getProperty<JSFunction>(jsName);
    JSAny? forward([
      JSAny? a,
      JSAny? b,
      JSAny? c,
      JSAny? d,
      JSAny? e,
      JSAny? f,
    ]) {
      // Drop the trailing `undefined` arguments, so that the overloads (e.g.
      // `setTransform(matrix)` and `clip(path, fillRule)`) resolve properly.
      final args = <JSAny?>[a, b, c, d, e, f];
      while (args.isNotEmpty && args.last == null) {
        args.removeLast();
      }
      destCtx.callMethodVarArgs<JSAny?>(jsName, args);
      return original.callMethodVarArgs<JSAny?>(
        'call'.toJS,
        <JSAny?>[ctx, ...args],
      );
    }

    ctx.setProperty(jsName, forward.toJS);
  }
}

void removeContextMirroring(web.CanvasRenderingContext2D ctx) {
  for (final name in _mirroredMethods) {
    ctx.delete(name.toJS);
  }
  _mirroredContexts[ctx] = null;
}

List<int> _drawImageAtIntegerCoords(
  web.CanvasRenderingContext2D ctx,
  web.CanvasImageSource srcImg,
  num srcX,
  num srcY,
  num srcW,
  num srcH,
  num destX,
  num destY,
  num destW,
  num destH,
) {
  final m = getCurrentTransform(ctx);
  final a = m[0], b = m[1], c = m[2], d = m[3], tx = m[4], ty = m[5];
  if (b == 0 && c == 0) {
    // top-left corner is at (X, Y) and
    // bottom-right one is at (X + width, Y + height).

    // If leftX is 4.321 then it's rounded to 4.
    // If width is 10.432 then it's rounded to 11 because
    // rightX = leftX + width = 14.753 which is rounded to 15
    // so after rounding the total width is 11 (15 - 4).
    // It's why we can't just floor/ceil uniformly, it just depends
    // on the values we've.

    final tlX = destX * a + tx;
    final rTlX = _round(tlX);
    final tlY = destY * d + ty;
    final rTlY = _round(tlY);
    final brX = (destX + destW) * a + tx;

    // Some pdf contains images with 1x1 images so in case of 0-width after
    // scaling we must fallback on 1 to be sure there is something.
    final rWidth = _orOne((_round(brX) - rTlX).abs());
    final brY = (destY + destH) * d + ty;
    final rHeight = _orOne((_round(brY) - rTlY).abs());

    // We must apply a transformation in order to apply it on the image itself.
    // For example if a == 1 && d == -1, it means that the image itself is
    // mirrored w.r.t. the x-axis.
    ctx.setTransform(a.sign.toJS, 0, 0, d.sign, rTlX, rTlY);
    ctx.drawImage(srcImg, srcX, srcY, srcW, srcH, 0, 0, rWidth, rHeight);
    ctx.setTransform(a.toJS, b, c, d, tx, ty);

    return <int>[rWidth, rHeight];
  }

  if (a == 0 && d == 0) {
    // This path is taken in issue9462.pdf (page 3).
    final tlX = destY * c + tx;
    final rTlX = _round(tlX);
    final tlY = destX * b + ty;
    final rTlY = _round(tlY);
    final brX = (destY + destH) * c + tx;
    final rWidth = _orOne((_round(brX) - rTlX).abs());
    final brY = (destX + destW) * b + ty;
    final rHeight = _orOne((_round(brY) - rTlY).abs());

    ctx.setTransform(0.toJS, b.sign, c.sign, 0, rTlX, rTlY);
    ctx.drawImage(srcImg, srcX, srcY, srcW, srcH, 0, 0, rHeight, rWidth);
    ctx.setTransform(a.toJS, b, c, d, tx, ty);

    return <int>[rHeight, rWidth];
  }

  // Not a scale matrix so let the render handle the case without rounding.
  ctx.drawImage(srcImg, srcX, srcY, srcW, srcH, destX, destY, destW, destH);

  final scaleX = _hypot(a, b);
  final scaleY = _hypot(c, d);
  return <int>[(scaleX * destW).round(), (scaleY * destH).round()];
}

/// The soft mask prepared by `beginGroup` for a group with `smask`.
class SMaskEntry {
  SMaskEntry({
    required this.canvas,
    required this.context,
    required this.offsetX,
    required this.offsetY,
    required this.subtype,
    required this.backdrop,
    required this.transferMap,
  });

  final web.HTMLCanvasElement canvas;
  final web.CanvasRenderingContext2D context;
  final int offsetX;
  final int offsetY;
  final String? subtype;
  final String? backdrop;
  final List<int>? transferMap;
  String? blendMode;
}

class CanvasExtraState {
  CanvasExtraState(int width, int height)
      : clipBox = Float32List.fromList(<double>[
          0,
          0,
          width.toDouble(),
          height.toDouble(),
        ]);

  CanvasExtraState._copy(CanvasExtraState other)
      : clipBox = Float32List.fromList(other.clipBox),
        minMax = Float32List.fromList(other.minMax),
        tilingPatternDims = other.tilingPatternDims == null
            ? null
            : List<double>.of(other.tilingPatternDims!),
        alphaIsShape = other.alphaIsShape,
        fontSize = other.fontSize,
        fontSizeScale = other.fontSizeScale,
        textMatrix = other.textMatrix,
        textMatrixScale = other.textMatrixScale,
        fontMatrix = other.fontMatrix,
        leading = other.leading,
        x = other.x,
        y = other.y,
        lineX = other.lineX,
        lineY = other.lineY,
        charSpacing = other.charSpacing,
        wordSpacing = other.wordSpacing,
        textHScale = other.textHScale,
        textRenderingMode = other.textRenderingMode,
        textRise = other.textRise,
        fillColor = other.fillColor,
        strokeColor = other.strokeColor,
        patternFill = other.patternFill,
        patternStroke = other.patternStroke,
        fillAlpha = other.fillAlpha,
        strokeAlpha = other.strokeAlpha,
        lineWidth = other.lineWidth,
        activeSMask = other.activeSMask,
        transferMaps = other.transferMaps,
        font = other.font,
        fontDirection = other.fontDirection;

  // Are soft masks and alpha values shapes or opacities?
  bool alphaIsShape = false;

  double fontSize = 0;

  double fontSizeScale = 1;

  List<double>? textMatrix;

  double textMatrixScale = 1;

  List<double> fontMatrix = fontIdentityMatrix;

  double leading = 0;

  // Current point (in user coordinates)
  double x = 0;

  double y = 0;

  // Start of text line (in text coordinates)
  double lineX = 0;

  double lineY = 0;

  // Character and word spacing
  double charSpacing = 0;

  double wordSpacing = 0;

  double textHScale = 1;

  int textRenderingMode = TextRenderingMode.fill;

  double textRise = 0;

  /// The fill and stroke colors: a CSS color string, a [CanvasPatternPaint]
  /// (after `setFillColorN`), or a [CanvasStyleValue].
  // Default fore and background colors
  Object fillColor = '#000000';

  Object strokeColor = '#000000';

  List<double>? tilingPatternDims;

  bool patternFill = false;

  bool patternStroke = false;

  // Note: fill alpha applies to all non-stroking operations
  double fillAlpha = 1;

  double strokeAlpha = 1;

  double lineWidth = 1;

  SMaskEntry? activeSMask;

  String transferMaps = 'none';

  Float32List minMax = Float32List.fromList(f32BboxInit);

  final Float32List clipBox;

  FontFaceObject? font;

  int fontDirection = 1;

  CanvasExtraState clone() => CanvasExtraState._copy(this);

  List<double> getPathBoundingBox([
    String pathType = PathType.fill,
    List<double>? transform,
  ]) {
    final box = List<double>.of(minMax);
    if (pathType == PathType.stroke) {
      if (transform == null) {
        throw StateError('Stroke bounding box must include transform.');
      }
      // Stroked paths can be outside of the path bounding box by 1/2 the line
      // width.
      Util.singularValueDecompose2dScale(transform, _xy);
      final xStrokePad = (_xy[0] * lineWidth) / 2;
      final yStrokePad = (_xy[1] * lineWidth) / 2;
      box[0] -= xStrokePad;
      box[1] -= yStrokePad;
      box[2] += xStrokePad;
      box[3] += yStrokePad;
    }
    return box;
  }

  void updateClipFromPath() {
    final intersect = Util.intersect(clipBox, getPathBoundingBox());
    startNewPathAndClipBox(intersect ?? const <double>[0, 0, 0, 0]);
  }

  bool isEmptyClip() {
    return minMax[0] == double.infinity;
  }

  void startNewPathAndClipBox(List<double> box) {
    clipBox.setAll(0, box);
    minMax.setAll(0, f32BboxInit);
  }

  List<double>? getClippedPathBoundingBox([
    String pathType = PathType.fill,
    List<double>? transform,
  ]) {
    return Util.intersect(clipBox, getPathBoundingBox(pathType, transform));
  }
}

/// The fields of the image data sent by the worker (`{width, height, kind,
/// data, interpolate, bitmap}`), or a DOM image source.
class _ImageData {
  _ImageData(Object image)
      : map = image is Map ? image : const <String, dynamic>{};

  final Map<dynamic, dynamic> map;

  int get width => (map['width'] as num).toInt();

  int get height => (map['height'] as num).toInt();

  int? get kind => (map['kind'] as num?)?.toInt();

  bool get interpolate => map['interpolate'] == true;

  web.CanvasImageSource? get bitmap {
    final bitmap = map['bitmap'];
    return bitmap is web.ImageBitmap ? bitmap : null;
  }

  Uint8List? get data {
    final data = map['data'];
    if (data is Uint8List) {
      return data;
    }
    if (data is Uint8ClampedList) {
      return Uint8List.view(data.buffer, data.offsetInBytes, data.length);
    }
    if (data is List) {
      return Uint8List.fromList(data.cast<int>());
    }
    return null;
  }
}

void _putBinaryImageData(
  web.CanvasRenderingContext2D ctx,
  Object imgData,
) {
  if (imgData is web.ImageData) {
    ctx.putImageData(imgData, 0, 0);
    return;
  }
  final image = _ImageData(imgData);

  // Put the image data to the canvas in chunks, rather than putting the
  // whole image at once.  This saves JS memory, because the ImageData object
  // is smaller. It also possibly saves C++ memory within the implementation
  // of putImageData(). (E.g. in Firefox we make two short-lived copies of
  // the data passed to putImageData()). |n| shouldn't be too small, however,
  // because too many putImageData() calls will slow things down.
  //
  // Note: as written, if the last chunk is partial, the putImageData() call
  // will (conceptually) put pixels past the bounds of the canvas.  But
  // that's ok; any such pixels are ignored.

  final height = image.height, width = image.width;
  final partialChunkHeight = height % _fullChunkHeight;
  final fullChunks = (height - partialChunkHeight) ~/ _fullChunkHeight;
  final totalChunks = partialChunkHeight == 0 ? fullChunks : fullChunks + 1;

  final dest = Uint8ClampedList(width * _fullChunkHeight * 4);
  void putChunk(int y) {
    ctx.putImageData(
      web.ImageData(dest.toJS, width, _fullChunkHeight.toJS),
      0,
      y,
    );
  }

  var srcPos = 0;
  int destPos;
  final src = image.data!;
  int i, j, thisChunkHeight, elemsInThisChunk;

  // There are multiple forms in which the pixel data can be passed, and
  // imgData.kind tells us which one this is.
  final kind = image.kind;
  if (kind == ImageKind.grayscale1bpp) {
    // Grayscale, 1 bit per pixel (i.e. black-and-white).
    final srcLength = src.lengthInBytes;
    final dest32 = Uint32List.view(dest.buffer, 0, dest.lengthInBytes >> 2);
    final dest32DataLength = dest32.length;
    final fullSrcDiff = (width + 7) >> 3;
    const white = 0xffffffff;
    final black = Endian.host == Endian.little ? 0xff000000 : 0x000000ff;

    for (i = 0; i < totalChunks; i++) {
      thisChunkHeight = i < fullChunks ? _fullChunkHeight : partialChunkHeight;
      destPos = 0;
      for (j = 0; j < thisChunkHeight; j++) {
        final srcDiff = srcLength - srcPos;
        var k = 0;
        final kEnd = srcDiff > fullSrcDiff ? width : srcDiff * 8 - 7;
        final kEndUnrolled = kEnd & ~7;
        var mask = 0;
        var srcByte = 0;
        for (; k < kEndUnrolled; k += 8) {
          srcByte = src[srcPos++];
          dest32[destPos++] = srcByte & 128 != 0 ? white : black;
          dest32[destPos++] = srcByte & 64 != 0 ? white : black;
          dest32[destPos++] = srcByte & 32 != 0 ? white : black;
          dest32[destPos++] = srcByte & 16 != 0 ? white : black;
          dest32[destPos++] = srcByte & 8 != 0 ? white : black;
          dest32[destPos++] = srcByte & 4 != 0 ? white : black;
          dest32[destPos++] = srcByte & 2 != 0 ? white : black;
          dest32[destPos++] = srcByte & 1 != 0 ? white : black;
        }
        for (; k < kEnd; k++) {
          if (mask == 0) {
            srcByte = src[srcPos++];
            mask = 128;
          }

          dest32[destPos++] = srcByte & mask != 0 ? white : black;
          mask >>= 1;
        }
      }
      // We ran out of input. Make all remaining pixels transparent.
      while (destPos < dest32DataLength) {
        dest32[destPos++] = 0;
      }

      putChunk(i * _fullChunkHeight);
    }
  } else if (kind == ImageKind.rgba32bpp) {
    // RGBA, 32-bits per pixel.
    j = 0;
    elemsInThisChunk = width * _fullChunkHeight * 4;
    for (i = 0; i < fullChunks; i++) {
      dest.setRange(0, elemsInThisChunk, src, srcPos);
      srcPos += elemsInThisChunk;

      putChunk(j);
      j += _fullChunkHeight;
    }
    if (i < totalChunks) {
      elemsInThisChunk = width * partialChunkHeight * 4;
      dest.setRange(0, elemsInThisChunk, src, srcPos);

      putChunk(j);
    }
  } else if (kind == ImageKind.rgb24bpp) {
    // RGB, 24-bits per pixel.
    thisChunkHeight = _fullChunkHeight;
    elemsInThisChunk = width * thisChunkHeight;
    for (i = 0; i < totalChunks; i++) {
      if (i >= fullChunks) {
        thisChunkHeight = partialChunkHeight;
        elemsInThisChunk = width * thisChunkHeight;
      }

      destPos = 0;
      for (j = elemsInThisChunk; j-- > 0;) {
        dest[destPos++] = src[srcPos++];
        dest[destPos++] = src[srcPos++];
        dest[destPos++] = src[srcPos++];
        dest[destPos++] = 255;
      }

      putChunk(i * _fullChunkHeight);
    }
  } else {
    throw StateError('bad image kind: $kind');
  }
}

void _putBinaryImageMask(web.CanvasRenderingContext2D ctx, _ImageData imgData) {
  final bitmap = imgData.bitmap;
  if (bitmap != null) {
    // The bitmap has been created in the worker.
    ctx.drawImage(bitmap, 0, 0);
    return;
  }

  // Slow path: OffscreenCanvas isn't available in the worker.
  final height = imgData.height, width = imgData.width;
  final partialChunkHeight = height % _fullChunkHeight;
  final fullChunks = (height - partialChunkHeight) ~/ _fullChunkHeight;
  final totalChunks = partialChunkHeight == 0 ? fullChunks : fullChunks + 1;

  final dest = Uint8ClampedList(width * _fullChunkHeight * 4);
  final dest32 = Uint32List.view(dest.buffer);
  var srcPos = 0;
  final src = imgData.data!;

  for (var i = 0; i < totalChunks; i++) {
    final thisChunkHeight =
        i < fullChunks ? _fullChunkHeight : partialChunkHeight;

    // Expand the mask so it can be used by the canvas.  Any required
    // inversion has already been handled.

    srcPos = convertBlackAndWhiteToRGBA(
      src: src,
      srcPos: srcPos,
      dest: dest32,
      width: width,
      height: thisChunkHeight,
      nonBlackColor: 0,
    )['srcPos']!;

    ctx.putImageData(
      web.ImageData(dest.toJS, width, _fullChunkHeight.toJS),
      0,
      i * _fullChunkHeight,
    );
  }
}

void _copyCtxState(
  web.CanvasRenderingContext2D sourceCtx,
  web.CanvasRenderingContext2D destCtx,
) {
  destCtx.strokeStyle = sourceCtx.strokeStyle;
  destCtx.fillStyle = sourceCtx.fillStyle;
  destCtx.globalAlpha = sourceCtx.globalAlpha;
  destCtx.lineWidth = sourceCtx.lineWidth;
  destCtx.lineCap = sourceCtx.lineCap;
  destCtx.lineJoin = sourceCtx.lineJoin;
  destCtx.miterLimit = sourceCtx.miterLimit;
  destCtx.globalCompositeOperation = sourceCtx.globalCompositeOperation;
  destCtx.font = sourceCtx.font;
  destCtx.filter = sourceCtx.filter;
  destCtx.setLineDash(sourceCtx.getLineDash());
  destCtx.lineDashOffset = sourceCtx.lineDashOffset;
}

void _resetCtxToDefault(web.CanvasRenderingContext2D ctx) {
  ctx.strokeStyle = ctx.fillStyle = '#000000'.toJS;
  ctx.globalAlpha = 1;
  ctx.lineWidth = 1;
  ctx.lineCap = 'butt';
  ctx.lineJoin = 'miter';
  ctx.miterLimit = 10;
  ctx.globalCompositeOperation = 'source-over';
  ctx.font = '10px sans-serif';
  ctx.setLineDash(<JSNumber>[].toJS);
  ctx.lineDashOffset = 0;
  final filter = ctx.filter;
  if (filter != 'none' && filter != '') {
    ctx.filter = 'none';
  }
}

bool _getImageSmoothingEnabled(List<double> transform, bool interpolate) {
  // In section 8.9.5.3 of the PDF spec, it's mentioned that the interpolate
  // flag should be used when the image is upscaled.
  // In Firefox, smoothing is always used when downscaling images (bug 1360415).

  if (interpolate) {
    return true;
  }

  Util.singularValueDecompose2dScale(transform, _xy);
  // Round to a 32bit float so that `<=` check below will pass for numbers that
  // are very close, but not exactly the same 64bit floats.
  final actualScale = Float32List.fromList(<double>[
    web.window.devicePixelRatio * PixelsPerInch.PDF_TO_CSS_UNITS,
  ])[0];
  // `XY` is a Float32Array.
  return _xy[0] <= actualScale && _xy[1] <= actualScale;
}

const List<String> _lineCapStyles = <String>['butt', 'round', 'square'];
const List<String> _lineJoinStyles = <String>['miter', 'round', 'bevel'];

enum _ClipMode { normal, evenOdd }

class _ScaledImage {
  _ScaledImage(this.img, this.paintWidth, this.paintHeight, this.tmpCanvas);

  final web.CanvasImageSource img;
  final int paintWidth;
  final int paintHeight;
  final CanvasAndContext? tmpCanvas;
}

class _MaskCanvas {
  _MaskCanvas(this.canvas, this.canvasEntry, this.offsetX, this.offsetY);

  final web.HTMLCanvasElement canvas;
  final CanvasAndContext? canvasEntry;
  final int offsetX;
  final int offsetY;
}

class _PendingTextPath {
  _PendingTextPath(this.transform, this.x, this.y, this.fontSize, this.path);

  final List<double> transform;
  final double x;
  final double y;
  final double fontSize;
  final web.Path2D? path;
}

/// Annotation canvas created when `hasOwnCanvas` is set.
class _AnnotationCanvas {
  _AnnotationCanvas(this.entry, this.savedCtx);

  final CanvasAndContext entry;
  final web.CanvasRenderingContext2D savedCtx;
}

/// The `Path2D` built for each `constructPath` path array (pdf.js stores it
/// back in the operator list).
final Expando<web.Path2D> _cachedPaths = Expando<web.Path2D>('Path2D');

/// The `fnArray` of the operator list IRs received from a real worker
/// (decoded as `List<dynamic>`), converted once.
final Expando<List<int>> _cachedFnArrays = Expando<List<int>>('fnArray');

BaseFilterFactory? _defaultFilterFactory;

class CanvasGraphics {
  CanvasGraphics(
    this.ctx, {
    PDFObjects? commonObjs,
    PDFObjects? objs,
    BaseCanvasFactory? canvasFactory,
    BaseFilterFactory? filterFactory,
    this.optionalContentConfig,
    List<bool>? markedContentStack,
    this.annotationCanvasMap,
    this.pageColors,
    this.dependencyTracker,
    this.imagesTracker,
  })  : commonObjs = commonObjs ?? PDFObjects(),
        objs = objs ?? PDFObjects(),
        canvasFactory = canvasFactory ?? DOMCanvasFactory(),
        filterFactory = filterFactory ??
            (_defaultFilterFactory ??= DOMFilterFactory(docId: 'canvas')),
        markedContentStack = markedContentStack ?? <bool>[] {
    current = CanvasExtraState(ctx.canvas.width, ctx.canvas.height);
  }

  web.CanvasRenderingContext2D ctx;
  late CanvasExtraState current;
  final List<CanvasExtraState> stateStack = <CanvasExtraState>[];
  _ClipMode? pendingClip;
  bool pendingEOFill = false;
  final PDFObjects commonObjs;
  final PDFObjects objs;
  final BaseCanvasFactory canvasFactory;
  final BaseFilterFactory filterFactory;

  /// The contexts of the transparency groups being painted (`null` when a
  /// group is drawn directly on its parent canvas).
  final List<web.CanvasRenderingContext2D?> groupStack =
      <web.CanvasRenderingContext2D?>[];

  // Patterns are painted relative to the initial page/form transform, see
  // PDF spec 8.7.2 NOTE 1.
  List<double>? baseTransform;
  final List<List<double>?> baseTransformStack = <List<double>?>[];
  int groupLevel = 0;
  final List<SMaskEntry> smaskStack = <SMaskEntry>[];
  SMaskEntry? tempSMask;
  final List<CanvasAndContext> smaskGroupCanvases = <CanvasAndContext>[];
  CanvasAndContext? smaskPreparedEntry;
  SMaskEntry? smaskPreparedFor;
  int smaskPreparedOffsetX = 0;
  int smaskPreparedOffsetY = 0;
  CanvasAndContext? smaskScratchCanvas;
  web.CanvasRenderingContext2D? suspendedCtx;
  bool contentVisible = true;

  /// The visibility of the marked content sequences being painted.
  final List<bool> markedContentStack;
  final OptionalContentConfig? optionalContentConfig;
  final Map<String, BaseShadingPattern> cachedPatterns =
      <String, BaseShadingPattern>{};

  /// Receives the canvases of the annotations having their own canvas.
  final Map<String, web.HTMLCanvasElement>? annotationCanvasMap;
  double viewportScale = 1;
  double outputScaleX = 1;
  double outputScaleY = 1;

  /// `{foreground, background}` colors for the high contrast mode.
  final ({String? foreground, String? background})? pageColors;

  final List<double> _cachedScaleForStroking = <double>[-1, 0];
  double? _cachedGetSinglePixelWidth;
  final Map<Object, Map<String, web.HTMLCanvasElement>> _cachedBitmapsMap =
      <Object, Map<String, web.HTMLCanvasElement>>{};

  CanvasAndContext? transparentCanvasEntry;
  web.HTMLCanvasElement? transparentCanvas;
  web.CanvasRenderingContext2D? compositeCtx;
  _AnnotationCanvas? _annotationCanvas;
  List<_PendingTextPath>? _pendingTextPaths;

  /// Records the bounding boxes and the dependencies of the operations, if
  /// any. It is temporarily replaced by a [CanvasNestedDependencyTracker]
  /// while nested operator lists (Type3 glyphs, tiling patterns) run.
  DependencyTracker? dependencyTracker;

  /// Records the location of the images, if any.
  final CanvasImagesTracker? imagesTracker;

  /// Set on the graphics of a tiling pattern tile, whose dependency tracker
  /// is scoped by a save done when it is created, and restored once its
  /// drawing ends (`TilingPattern._renderTileCanvas` in pdf.js).
  bool _restoreDependencyTrackerOnEndDrawing = false;

  Object? getObject(int opIdx, Object? data, [Object? fallback]) {
    if (data is String) {
      dependencyTracker?.recordNamedDependency(opIdx, data);
      return data.startsWith('g_') ? commonObjs.get(data) : objs.get(data);
    }
    return fallback;
  }

  void beginDrawing({
    List<num>? transform,
    PageViewport? viewport,
    bool transparency = false,
    String? background,
  }) {
    // For pdfs that use blend modes we have to clear the canvas else certain
    // blend modes can look wrong since we'd be blending with a white
    // backdrop. The problem with a transparent backdrop though is we then
    // don't get sub pixel anti aliasing on text, creating temporary
    // transparent canvas when we have blend modes.
    final width = ctx.canvas.width;
    final height = ctx.canvas.height;

    final savedFillStyle = ctx.fillStyle;
    ctx.fillStyle = (background ?? '#ffffff').toJS;
    ctx.fillRect(0, 0, width, height);
    ctx.fillStyle = savedFillStyle;

    if (transparency) {
      final transparentCanvas =
          transparentCanvasEntry = canvasFactory.create(width, height);
      compositeCtx = ctx;
      this.transparentCanvas = transparentCanvas.canvas;
      ctx = transparentCanvas.context!;
      ctx.save();
      // The transform can be applied before rendering, transferring it to
      // the new canvas.
      transformList(ctx, getCurrentTransform(compositeCtx!));
    }

    ctx.save();
    _resetCtxToDefault(ctx);
    if (transform != null) {
      transformList(ctx, transform);
      outputScaleX = transform[0].toDouble();
      outputScaleY = transform[3].toDouble();
    }
    if (viewport != null) {
      transformList(ctx, viewport.transform);
      viewportScale = viewport.scale;
    }

    baseTransform = getCurrentTransform(ctx);
  }

  /// Executes the operator list ([OperatorList], or its `{fnArray,
  /// argsArray}` IR) from [executionStartIdx], and returns the index of the
  /// first operator which wasn't executed.
  ///
  /// When [continueCallback] is given, the execution stops (and the callback
  /// is called) after a few milliseconds, or as soon as a dependency isn't
  /// resolved yet (the callback is then called on its resolution).
  ///
  /// The [stepper] of the debugger, if any, stops the execution on its break
  /// points (it calls [continueCallback] to resume it).
  int executeOperatorList(
    Object operatorList, {
    int executionStartIdx = 0,
    void Function()? continueCallback,
    PDFBugStepper? stepper,
    bool Function(int index)? operationsFilter,
  }) {
    final List<int> fnArray;
    final List<Object?> argsArray;
    if (operatorList is OperatorList) {
      fnArray = operatorList.fnArray;
      argsArray = operatorList.argsArray;
    } else if (operatorList is Map) {
      final fns = operatorList['fnArray'] as List;
      fnArray = fns is List<int>
          ? fns
          : _cachedFnArrays[fns] ??= <int>[
              for (final fn in fns) (fn as num).toInt(),
            ];
      argsArray = (operatorList['argsArray'] as List).cast<Object?>();
    } else {
      throw ArgumentError.value(operatorList, 'operatorList');
    }
    var i = executionStartIdx;
    final argsArrayLen = argsArray.length;
    if (fnArray.length != argsArrayLen) {
      throw StateError('Operator and argument arrays have different lengths.');
    }

    // Sometimes the OperatorList to execute is empty.
    if (argsArrayLen == i) {
      return i;
    }

    final chunkOperations =
        argsArrayLen - i > _executionSteps && continueCallback != null;
    final endTime = chunkOperations
        ? DateTime.now().millisecondsSinceEpoch + _executionTime
        : 0;
    var steps = 0;

    while (true) {
      if (stepper != null) {
        if (i == stepper.nextBreakPoint) {
          stepper.breakIt(i, continueCallback ?? () {});
          return i;
        }
        if (stepper.shouldSkip(i)) {
          if (++i == argsArrayLen) {
            return i;
          }
          continue;
        }
      }

      if (operationsFilter == null || operationsFilter(i)) {
        final fnId = fnArray[i];
        // TODO: There is a `undefined` coming from somewhere.
        final fnArgs = argsArray[i];

        if (fnId != OPS.dependency) {
          _dispatch(fnId, i, fnArgs is List ? fnArgs : const <Object?>[]);
        } else {
          for (final depObjId in (fnArgs as List?) ?? const <Object?>[]) {
            final id = depObjId as String;
            dependencyTracker?.recordNamedData(id, i);
            final objsPool = id.startsWith('g_') ? commonObjs : objs;

            // If the promise isn't resolved yet, add the continueCallback
            // to the promise and bail out.
            if (!objsPool.has(id)) {
              if (continueCallback != null) {
                objsPool.get(id, (_) => continueCallback());
              } else {
                // Throws, as `PDFObjects.get` does without a callback.
                objsPool.get(id);
              }
              return i;
            }
          }
        }
      }

      i++;

      // If the entire operatorList was executed, stop as were done.
      if (i == argsArrayLen) {
        return i;
      }

      // If the execution took longer then a certain amount of time and
      // `continueCallback` is specified, interrupt the execution.
      if (chunkOperations && ++steps > _executionSteps) {
        if (DateTime.now().millisecondsSinceEpoch > endTime) {
          continueCallback();
          return i;
        }
        steps = 0;
      }

      // If the operatorList isn't executed completely yet OR the execution
      // time was short enough, do another execution round.
    }
  }

  /// Calls the method of [fnId] (`CanvasGraphics.prototype[OPS[op]]` in
  /// pdf.js). The operators without a method are ignored.
  void _dispatch(int fnId, int opIdx, List<Object?> a) {
    switch (fnId) {
      case OPS.setLineWidth:
        setLineWidth(opIdx, _num(a[0]));
      case OPS.setLineCap:
        setLineCap(opIdx, _int(a[0]));
      case OPS.setLineJoin:
        setLineJoin(opIdx, _int(a[0]));
      case OPS.setMiterLimit:
        setMiterLimit(opIdx, _num(a[0]));
      case OPS.setDash:
        setDash(opIdx, _nums(a[0]), _num(a[1]));
      case OPS.setRenderingIntent:
        setRenderingIntent(opIdx, a.isEmpty ? null : a[0]);
      case OPS.setFlatness:
        setFlatness(opIdx, a.isEmpty ? null : a[0]);
      case OPS.setGState:
        setGState(opIdx, a[0] as List);
      case OPS.save:
        save(opIdx);
      case OPS.restore:
        restore(opIdx);
      case OPS.transform:
        transform(
          opIdx,
          _num(a[0]),
          _num(a[1]),
          _num(a[2]),
          _num(a[3]),
          _num(a[4]),
          _num(a[5]),
        );
      case OPS.constructPath:
        constructPath(
          opIdx,
          _int(a[0]),
          a[1] as List,
          a.length > 2 && a[2] != null ? _nums(a[2]) : null,
        );
      case OPS.closePath:
        closePath(opIdx);
      case OPS.stroke:
      case OPS.closeStroke:
      case OPS.fill:
      case OPS.eoFill:
      case OPS.fillStroke:
      case OPS.eoFillStroke:
      case OPS.closeFillStroke:
      case OPS.closeEOFillStroke:
      case OPS.endPath:
      case OPS.rawFillPath:
        _paintPath(fnId, opIdx, a.isNotEmpty ? _path(a[0]) : null);
      case OPS.clip:
        clip(opIdx);
      case OPS.eoClip:
        eoClip(opIdx);
      case OPS.beginText:
        beginText(opIdx);
      case OPS.endText:
        endText(opIdx);
      case OPS.setCharSpacing:
        setCharSpacing(opIdx, _num(a[0]));
      case OPS.setWordSpacing:
        setWordSpacing(opIdx, _num(a[0]));
      case OPS.setHScale:
        setHScale(opIdx, _num(a[0]));
      case OPS.setLeading:
        setLeading(opIdx, _num(a[0]));
      case OPS.setFont:
        setFont(opIdx, a[0] as String, _num(a[1]));
      case OPS.setTextRenderingMode:
        setTextRenderingMode(opIdx, _int(a[0]));
      case OPS.setTextRise:
        setTextRise(opIdx, _num(a[0]));
      case OPS.moveText:
        moveText(opIdx, _num(a[0]), _num(a[1]));
      case OPS.setLeadingMoveText:
        setLeadingMoveText(opIdx, _num(a[0]), _num(a[1]));
      case OPS.setTextMatrix:
        setTextMatrix(opIdx, _nums(a[0]));
      case OPS.nextLine:
        nextLine(opIdx);
      case OPS.showText:
        showText(opIdx, a[0] as List);
      case OPS.setCharWidth:
        setCharWidth(opIdx, _num(a[0]), _num(a[1]));
      case OPS.setCharWidthAndBounds:
        setCharWidthAndBounds(
          opIdx,
          _num(a[0]),
          _num(a[1]),
          _num(a[2]),
          _num(a[3]),
          _num(a[4]),
          _num(a[5]),
        );
      case OPS.setStrokeColorN:
        setStrokeColorN(opIdx, a);
      case OPS.setFillColorN:
        setFillColorN(opIdx, a);
      case OPS.setStrokeRGBColor:
        setStrokeRGBColor(opIdx, a[0] as String);
      case OPS.setStrokeTransparent:
        setStrokeTransparent(opIdx);
      case OPS.setFillRGBColor:
        setFillRGBColor(opIdx, a[0] as String);
      case OPS.setFillTransparent:
        setFillTransparent(opIdx);
      case OPS.shadingFill:
        shadingFill(opIdx, a[0]);
      case OPS.beginInlineImage:
        beginInlineImage();
      case OPS.beginImageData:
        beginImageData();
      case OPS.paintFormXObjectBegin:
        paintFormXObjectBegin(
          opIdx,
          a.isNotEmpty && a[0] != null ? _nums(a[0]) : null,
          a.length > 1 && a[1] != null ? _nums(a[1]) : null,
        );
      case OPS.paintFormXObjectEnd:
        paintFormXObjectEnd(opIdx);
      case OPS.beginGroup:
        beginGroup(opIdx, a[0] as Map);
      case OPS.endGroup:
        endGroup(opIdx, a[0] as Map);
      case OPS.beginAnnotation:
        beginAnnotation(
          opIdx,
          a[0] as String,
          a[1] == null ? null : _nums(a[1]),
          _nums(a[2]),
          _nums(a[3]),
          a.length > 4 && a[4] == true,
        );
      case OPS.endAnnotation:
        endAnnotation(opIdx);
      case OPS.paintImageMaskXObject:
        paintImageMaskXObject(opIdx, a[0] as Map);
      case OPS.paintImageMaskXObjectGroup:
        paintImageMaskXObjectGroup(opIdx, a[0] as List);
      case OPS.paintImageXObject:
        paintImageXObject(opIdx, a[0]);
      case OPS.paintInlineImageXObject:
        paintInlineImageXObject(opIdx, a[0] as Object);
      case OPS.paintInlineImageXObjectGroup:
        paintInlineImageXObjectGroup(opIdx, a[0] as Object, a[1] as List);
      case OPS.paintImageXObjectRepeat:
        paintImageXObjectRepeat(
          opIdx,
          a[0],
          _num(a[1]),
          _num(a[2]),
          _nums(a[3]),
        );
      case OPS.paintImageMaskXObjectRepeat:
        paintImageMaskXObjectRepeat(
          opIdx,
          a[0] as Map,
          _num(a[1]),
          _num(a[2]),
          _num(a[3]),
          _num(a[4]),
          _nums(a[5]),
        );
      case OPS.paintSolidColorImageMask:
        paintSolidColorImageMask(opIdx);
      case OPS.markPoint:
        markPoint(opIdx, a.isEmpty ? null : a[0]);
      case OPS.markPointProps:
        markPointProps(
          opIdx,
          a.isEmpty ? null : a[0],
          a.length > 1 ? a[1] : null,
        );
      case OPS.beginMarkedContent:
        beginMarkedContent(opIdx, a.isEmpty ? null : a[0]);
      case OPS.beginMarkedContentProps:
        beginMarkedContentProps(opIdx, a[0], a.length > 1 ? a[1] : null);
      case OPS.endMarkedContent:
        endMarkedContent(opIdx);
      case OPS.beginCompat:
        beginCompat(opIdx);
      case OPS.endCompat:
        endCompat(opIdx);
    }
  }

  void _paintPath(int op, int opIdx, web.Path2D? path) {
    switch (op) {
      case OPS.stroke:
        stroke(opIdx, path!);
      case OPS.closeStroke:
        closeStroke(opIdx, path!);
      case OPS.fill:
        fill(opIdx, path!);
      case OPS.eoFill:
        eoFill(opIdx, path!);
      case OPS.fillStroke:
        fillStroke(opIdx, path!);
      case OPS.eoFillStroke:
        eoFillStroke(opIdx, path!);
      case OPS.closeFillStroke:
        closeFillStroke(opIdx, path!);
      case OPS.closeEOFillStroke:
        closeEOFillStroke(opIdx, path!);
      case OPS.endPath:
        endPath(opIdx, path);
      case OPS.rawFillPath:
        rawFillPath(opIdx, path!);
    }
  }

  void _restoreInitialState() {
    // Finishing all opened operations such as SMask group painting.
    while (stateStack.isNotEmpty || inSMaskMode) {
      restore();
    }

    current.activeSMask = null;
    ctx.restore();

    final transparentCanvas = this.transparentCanvas;
    if (transparentCanvas != null) {
      ctx = compositeCtx!;
      ctx.save();
      ctx.setTransform(1.toJS, 0, 0, 1, 0, 0); // Avoid apply transform twice
      ctx.drawImage(transparentCanvas, 0, 0);
      ctx.restore();
      canvasFactory.destroy(transparentCanvasEntry!);
      this.transparentCanvas = null;
      transparentCanvasEntry = null;
    }
  }

  void endDrawing() {
    _restoreInitialState();

    if (_restoreDependencyTrackerOnEndDrawing) {
      _restoreDependencyTrackerOnEndDrawing = false;
      dependencyTracker?.restore(-1);
    }

    // Destroy all smask group canvases now that rendering is complete.
    // These cannot be destroyed eagerly because activeSMask is part of
    // CanvasExtraState and is shared (via Object.create prototype chain) across
    // save/restore state copies.
    for (final canvas in smaskGroupCanvases) {
      canvasFactory.destroy(canvas);
    }
    smaskGroupCanvases.clear();
    _clearPreparedSMask();
    tempSMask = null;
    smaskStack.clear();

    cachedPatterns.clear();

    for (final cache in _cachedBitmapsMap.values) {
      for (final canvas in cache.values) {
        canvas.width = canvas.height = 0;
      }
      cache.clear();
    }
    _cachedBitmapsMap.clear();
    _drawFilter();
  }

  void _drawFilter() {
    final pageColors = this.pageColors;
    if (pageColors != null) {
      final hcmFilterId = filterFactory.addHCMFilter(
        pageColors.foreground,
        pageColors.background,
      );
      if (hcmFilterId != 'none') {
        final savedFilter = ctx.filter;
        ctx.filter = hcmFilterId;
        ctx.drawImage(ctx.canvas, 0, 0);
        ctx.filter = savedFilter;
      }
    }
  }

  _ScaledImage _scaleImage(
    web.CanvasImageSource img,
    List<double> inverseTransform,
  ) {
    // Vertical or horizontal scaling shall not be more than 2 to not lose the
    // pixels during drawImage operation, painting on the temporary canvas(es)
    // that are twice smaller in size.

    final width = _imageDimension(img, 'width');
    final height = _imageDimension(img, 'height');
    final widthScale = math.max(
      _hypot(inverseTransform[0], inverseTransform[1]),
      1,
    );
    final heightScale = math.max(
      _hypot(inverseTransform[2], inverseTransform[3]),
      1,
    );

    // Pre-compute each step's output dimensions.
    final scaleSteps = <(int, int)>[];
    num ws = widthScale, hs = heightScale;
    var pw = width, ph = height;
    while ((ws > 2 && pw > 1) || (hs > 2 && ph > 1)) {
      var nw = pw, nh = ph;
      if (ws > 2 && pw > 1) {
        nw = (pw / 2).ceil();
        ws /= pw / nw;
      }
      if (hs > 2 && ph > 1) {
        nh = (ph / 2).ceil();
        hs /= ph / nh;
      }
      scaleSteps.add((nw, nh));
      pw = nw;
      ph = nh;
    }

    if (scaleSteps.isEmpty) {
      return _ScaledImage(img, width, height, null);
    }

    if (scaleSteps.length == 1) {
      final (newWidth, newHeight) = scaleSteps[0];
      final tmpCanvas = canvasFactory.create(newWidth, newHeight);
      tmpCanvas.context!.drawImage(
        img,
        0,
        0,
        width,
        height,
        0,
        0,
        newWidth,
        newHeight,
      );
      return _ScaledImage(tmpCanvas.canvas!, newWidth, newHeight, tmpCanvas);
    }

    // More than 2 steps: ping-pong between two reused canvas entries.
    // canvasFactory.reset() resizes (and implicitly clears) a canvas without
    // creating a new JS object or calling getContext() again.
    var readEntry = canvasFactory.create(1, 1);
    var writeEntry = canvasFactory.create(1, 1);
    var paintWidth = width, paintHeight = height;
    var source = img;

    for (final (newWidth, newHeight) in scaleSteps) {
      canvasFactory.reset(writeEntry, newWidth, newHeight);
      writeEntry.context!.drawImage(
        source,
        0,
        0,
        paintWidth,
        paintHeight,
        0,
        0,
        newWidth,
        newHeight,
      );
      final swap = readEntry;
      readEntry = writeEntry;
      writeEntry = swap;
      source = readEntry.canvas!;
      paintWidth = newWidth;
      paintHeight = newHeight;
    }

    // writeEntry is now the stale buffer — destroy it.
    canvasFactory.destroy(writeEntry);
    return _ScaledImage(readEntry.canvas!, paintWidth, paintHeight, readEntry);
  }

  _MaskCanvas _createMaskCanvas(int opIdx, _ImageData img, int count) {
    final ctx = this.ctx;
    final width = img.width, height = img.height;
    final fillColor = current.fillColor;
    final isPatternFill = current.patternFill;
    final currentTransform = getCurrentTransform(ctx);

    Map<String, web.HTMLCanvasElement>? cache;
    String? cacheKey;
    web.CanvasImageSource? scaled;
    CanvasAndContext? maskCanvas;
    final bitmap = img.bitmap;
    final data = img.data;
    if ((bitmap != null || data != null) && count > 1) {
      final Object mainKey = bitmap ?? data!.buffer;
      // We're reusing the same image several times, so we can cache it.
      // In case we've a pattern fill we just keep the scaled version of
      // the image.
      // Only the scaling part matters, the translation part is just used
      // to compute offsets (but not when filling patterns see #15573).
      // TODO: handle the case of a pattern fill if it's possible.
      cacheKey = jsonEncode(
        isPatternFill
            ? currentTransform
            : <Object>[currentTransform.sublist(0, 4), '$fillColor'],
      );

      cache = _cachedBitmapsMap.putIfAbsent(
        mainKey,
        () => <String, web.HTMLCanvasElement>{},
      );
      final cachedImage = cache[cacheKey];
      if (cachedImage != null && !isPatternFill) {
        final offsetX = _round(
          math.min(currentTransform[0], currentTransform[2]) +
              currentTransform[4],
        );
        final offsetY = _round(
          math.min(currentTransform[1], currentTransform[3]) +
              currentTransform[5],
        );

        dependencyTracker?.recordDependencies(
          opIdx,
          Dependencies.transformAndFill,
        );
        return _MaskCanvas(cachedImage, null, offsetX, offsetY);
      }
      scaled = cachedImage;
    }

    if (scaled == null) {
      maskCanvas = canvasFactory.create(width, height);
      _putBinaryImageMask(maskCanvas.context!, img);
    }

    // Create the mask canvas at the size it will be drawn at and also set
    // its transform to match the current transform so if there are any
    // patterns applied they will be applied relative to the correct
    // transform.

    var maskToCanvas = Util.transform(currentTransform, <double>[
      1 / width,
      0,
      0,
      -1 / height,
      0,
      0,
    ]);
    maskToCanvas = Util.transform(
        maskToCanvas, <double>[1, 0, 0, 1, 0, -height.toDouble()]);
    final minMax = List<double>.of(f32BboxInit);
    Util.axialAlignedBoundingBox(
      <double>[0, 0, width.toDouble(), height.toDouble()],
      maskToCanvas,
      minMax,
    );
    final minX = minMax[0], minY = minMax[1], maxX = minMax[2];
    final maxY = minMax[3];
    final drawnWidth = _orOne(_round(maxX - minX));
    final drawnHeight = _orOne(_round(maxY - minY));
    final fillCanvas = canvasFactory.create(drawnWidth, drawnHeight);
    final fillCtx = fillCanvas.context!;

    // The offset will be the top-left coordinate mask.
    // If objToCanvas is [a,b,c,d,e,f] then:
    //   - offsetX = min(a, c) + e
    //   - offsetY = min(b, d) + f
    final offsetX = minX;
    final offsetY = minY;
    fillCtx.translate(-offsetX, -offsetY);
    transformList(fillCtx, maskToCanvas);

    CanvasAndContext? scaledEntry;
    if (scaled == null) {
      // Pre-scale if needed to improve image smoothing.
      final scaleResult = _scaleImage(
        maskCanvas!.canvas!,
        getCurrentTransformInverse(fillCtx),
      );
      scaled = scaleResult.img;
      scaledEntry = scaleResult.tmpCanvas;
      if (scaledEntry != null) {
        // _scaleImage created a new canvas; maskCanvas is no longer needed.
        canvasFactory.destroy(maskCanvas);
        maskCanvas = null;
      }
      if (cache != null && isPatternFill) {
        cache[cacheKey!] = scaled as web.HTMLCanvasElement;
        scaledEntry = null; // bitmap cache owns the canvas now
        maskCanvas = null; // bitmap cache may own maskCanvas.canvas (= scaled)
      }
    }

    fillCtx.imageSmoothingEnabled = _getImageSmoothingEnabled(
      getCurrentTransform(fillCtx),
      img.interpolate,
    );

    _drawImageAtIntegerCoords(
      fillCtx,
      scaled,
      0,
      0,
      _imageDimension(scaled, 'width'),
      _imageDimension(scaled, 'height'),
      0,
      0,
      width,
      height,
    );
    if (scaledEntry != null) {
      canvasFactory.destroy(scaledEntry);
    }
    if (maskCanvas != null) {
      // scaled === maskCanvas.canvas and not owned by the bitmap cache.
      canvasFactory.destroy(maskCanvas);
    }
    fillCtx.globalCompositeOperation = 'source-in';

    final inverse =
        Util.transform(getCurrentTransformInverse(fillCtx), <double>[
      1,
      0,
      0,
      1,
      -offsetX,
      -offsetY,
    ]);
    fillCtx.fillStyle = isPatternFill
        ? (fillColor as CanvasPatternPaint)
            .getPattern(ctx, this, inverse, PathType.fill, opIdx)
        : _style(fillColor);

    fillCtx.fillRect(0, 0, width, height);

    final canvas = fillCanvas.canvas!;
    if (cache != null && !isPatternFill) {
      // The fill canvas is put in the cache associated to the mask image
      // so it mustn't be used again.
      cache[cacheKey!] = canvas;
    }

    dependencyTracker?.recordDependencies(
      opIdx,
      Dependencies.transformAndFill,
    );

    // Round the offsets to avoid drawing fractional pixels.
    return _MaskCanvas(
      canvas,
      // canvasEntry is null when the bitmap cache owns the canvas.
      cache != null && !isPatternFill ? null : fillCanvas,
      _round(offsetX),
      _round(offsetY),
    );
  }

  // Graphics state
  void setLineWidth(int opIdx, double width) {
    dependencyTracker?.recordSimpleData('lineWidth', opIdx);
    if (width != current.lineWidth) {
      _cachedScaleForStroking[0] = -1;
    }
    current.lineWidth = width;
    ctx.lineWidth = width;
  }

  void setLineCap(int opIdx, int style) {
    dependencyTracker?.recordSimpleData('lineCap', opIdx);
    ctx.lineCap = _lineCapStyles[style];
  }

  void setLineJoin(int opIdx, int style) {
    dependencyTracker?.recordSimpleData('lineJoin', opIdx);
    ctx.lineJoin = _lineJoinStyles[style];
  }

  void setMiterLimit(int opIdx, double limit) {
    dependencyTracker?.recordSimpleData('miterLimit', opIdx);
    ctx.miterLimit = limit;
  }

  void setDash(int opIdx, List<double> dashArray, double dashPhase) {
    dependencyTracker?.recordSimpleData('dash', opIdx);
    final ctx = this.ctx;
    ctx.setLineDash(<JSNumber>[for (final d in dashArray) d.toJS].toJS);
    ctx.lineDashOffset = dashPhase;
  }

  void setRenderingIntent(int opIdx, Object? intent) {
    // This operation is ignored since we haven't found a use case for it yet.
  }

  void setFlatness(int opIdx, Object? flatness) {
    // This operation is ignored since we haven't found a use case for it yet.
  }

  void setGState(int opIdx, List<Object?> states) {
    for (final state in states) {
      final entry = state! as List;
      final key = entry[0] as String;
      final value = entry.length > 1 ? entry[1] : null;
      switch (key) {
        case 'LW':
          setLineWidth(opIdx, _num(value));
        case 'LC':
          setLineCap(opIdx, _int(value));
        case 'LJ':
          setLineJoin(opIdx, _int(value));
        case 'ML':
          setMiterLimit(opIdx, _num(value));
        case 'D':
          final dash = value! as List;
          setDash(opIdx, _nums(dash[0]), _num(dash[1]));
        case 'RI':
          setRenderingIntent(opIdx, value);
        case 'FL':
          setFlatness(opIdx, value);
        case 'Font':
          final font = value! as List;
          setFont(opIdx, font[0] as String, _num(font[1]));
        case 'CA':
          dependencyTracker?.recordSimpleData('strokeAlpha', opIdx);
          current.strokeAlpha = _num(value);
        case 'ca':
          dependencyTracker?.recordSimpleData('fillAlpha', opIdx);
          ctx.globalAlpha = current.fillAlpha = _num(value);
        case 'BM':
          dependencyTracker?.recordSimpleData(
            'globalCompositeOperation',
            opIdx,
          );
          ctx.globalCompositeOperation = value! as String;
        case 'SMask':
          dependencyTracker?.recordSimpleData('SMask', opIdx);
          final activeSMask =
              current.activeSMask = value == true ? tempSMask : null;
          if (activeSMask != null) {
            // Save the current blend mode so that it can be applied when
            // compositing the SMask result back to the main canvas.
            activeSMask.blendMode = ctx.globalCompositeOperation;
          }
          tempSMask = null;
          checkSMaskState(opIdx);
        case 'TR':
          dependencyTracker?.recordSimpleData('filter', opIdx);
          ctx.filter = current.transferMaps =
              filterFactory.addFilter(_transferMaps(value));
      }
    }
  }

  bool get inSMaskMode => suspendedCtx != null;

  void _clearPreparedSMask() {
    final smaskPreparedEntry = this.smaskPreparedEntry;
    if (smaskPreparedEntry != null) {
      canvasFactory.destroy(smaskPreparedEntry);
      this.smaskPreparedEntry = null;
    }
    smaskPreparedFor = null;
    smaskPreparedOffsetX = 0;
    smaskPreparedOffsetY = 0;
  }

  void _ensurePreparedSMask(SMaskEntry smask, int width, int height) {
    if (identical(smask, smaskPreparedFor)) {
      return;
    }
    _clearPreparedSMask();
    _prepareSMaskCanvas(smask, width, height);
  }

  void checkSMaskState([int opIdx = 0]) {
    final inSMaskMode = this.inSMaskMode;
    final activeSMask = current.activeSMask;
    if (activeSMask != null && !inSMaskMode) {
      beginSMaskMode(opIdx);
    } else if (activeSMask == null && inSMaskMode) {
      endSMaskMode();
    } else if (activeSMask != null && inSMaskMode) {
      // The active SMask may have changed while SMask mode stayed active
      // (e.g. a direct SMask A->B replacement, or a restore() that surfaces
      // a different saved mask). _ensurePreparedSMask is a no-op when the
      // same mask object is re-encountered.
      _ensurePreparedSMask(activeSMask, ctx.canvas.width, ctx.canvas.height);
    }
  }

  /// Backdrop cases use a layer-sized canvas so that the backdrop color
  /// correctly extends to pixels outside the mask canvas bounds.
  /// Filter-only cases use a mask-sized canvas to avoid a large allocation when
  /// the mask is small relative to the page; `composeSMask` then uses
  /// `smaskPreparedOffsetX/Y` to translate dirty-box coordinates into the
  /// smaller canvas's coordinate space. Plain-alpha masks with no backdrop or
  /// transfer map need no canvas at all.
  void _prepareSMaskCanvas(SMaskEntry smask, int width, int height) {
    final maskCanvas = smask.canvas;
    final subtype = smask.subtype;
    final backdrop = smask.backdrop;
    final transferMap = smask.transferMap;
    final hasFilter =
        subtype == 'Luminosity' || (subtype == 'Alpha' && transferMap != null);
    if (backdrop == null && !hasFilter) {
      // No canvas to prepare, but record the mask so that checkSMaskState's
      // identity check does not keep re-entering the rebuild path for the same
      // plain-alpha mask on every restore()/setGState() call.
      smaskPreparedFor = smask;
      return;
    }

    CanvasAndContext preparedEntry;
    int offsetX, offsetY;

    if (backdrop != null && hasFilter) {
      // Both backdrop and filter: must apply backdrop BEFORE filter (spec
      // order). Use a layer-sized intermediate so that pixels outside the
      // mask canvas bounds get the backdrop color before filtering.
      final srcEntry = canvasFactory.create(width, height);
      final sCtx = srcEntry.context!;
      sCtx.drawImage(maskCanvas, smask.offsetX, smask.offsetY);
      sCtx.globalCompositeOperation = 'destination-atop';
      sCtx.fillStyle = backdrop.toJS;
      sCtx.fillRect(0, 0, width, height);
      sCtx.globalCompositeOperation = 'source-over';

      preparedEntry = canvasFactory.create(width, height);
      final pCtx = preparedEntry.context!;
      pCtx.filter = subtype == 'Alpha'
          ? filterFactory.addAlphaFilter(transferMap)
          : filterFactory.addLuminosityFilter(transferMap);
      pCtx.drawImage(srcEntry.canvas!, 0, 0);
      pCtx.filter = 'none';
      canvasFactory.destroy(srcEntry);
      offsetX = offsetY = 0;
    } else if (hasFilter) {
      // Filter only, no backdrop: use a mask-sized canvas to avoid allocating
      // a full width × height page canvas for what may be a small mask. The
      // mask is drawn at (0, 0) and composeSMask compensates via
      // smaskPreparedOffsetX/Y.
      preparedEntry = canvasFactory.create(
        maskCanvas.width,
        maskCanvas.height,
      );
      final pCtx = preparedEntry.context!;
      pCtx.filter = subtype == 'Alpha'
          ? filterFactory.addAlphaFilter(transferMap)
          : filterFactory.addLuminosityFilter(transferMap);
      pCtx.drawImage(maskCanvas, 0, 0);
      pCtx.filter = 'none';
      offsetX = smask.offsetX;
      offsetY = smask.offsetY;
    } else {
      // Backdrop only (no filter): layer-sized canvas. destination-atop on
      // the full width × height fills every transparent pixel — including those
      // outside the mask canvas bounds — with the backdrop color.
      preparedEntry = canvasFactory.create(width, height);
      final pCtx = preparedEntry.context!;
      pCtx.drawImage(maskCanvas, smask.offsetX, smask.offsetY);
      pCtx.globalCompositeOperation = 'destination-atop';
      pCtx.fillStyle = backdrop!.toJS;
      pCtx.fillRect(0, 0, width, height);
      pCtx.globalCompositeOperation = 'source-over';
      offsetX = offsetY = 0;
    }

    smaskPreparedEntry = preparedEntry;
    smaskPreparedFor = smask;
    smaskPreparedOffsetX = offsetX;
    smaskPreparedOffsetY = offsetY;
  }

  /// Replaces the current drawing canvas with a temporary scratch canvas and
  /// suspends the main context. Drawing operations on the scratch canvas are
  /// composited back via `compose()`. The scratch canvas mirrors many
  /// operations onto the suspended canvas to keep their graphics-state stacks
  /// in sync, so that clipping paths and transformations remain correct when
  /// soft mask mode ends.
  void beginSMaskMode([int opIdx = 0]) {
    if (inSMaskMode) {
      throw StateError('beginSMaskMode called while already in smask mode');
    }
    final mainCtx = ctx;
    final drawnWidth = mainCtx.canvas.width;
    final drawnHeight = mainCtx.canvas.height;
    final scratchCanvas = canvasFactory.create(drawnWidth, drawnHeight);
    smaskScratchCanvas = scratchCanvas;
    suspendedCtx = mainCtx;
    final scratchCtx = ctx = scratchCanvas.context!;
    scratchCtx.setTransform(mainCtx.getTransform());
    _copyCtxState(mainCtx, scratchCtx);
    mirrorContextOperations(scratchCtx, mainCtx);

    _ensurePreparedSMask(current.activeSMask!, drawnWidth, drawnHeight);

    setGState(opIdx, <Object?>[
      <Object?>['BM', 'source-over'],
    ]);
  }

  void endSMaskMode() {
    if (!inSMaskMode) {
      throw StateError('endSMaskMode called while not in smask mode');
    }
    // The soft mask is done, now restore the suspended canvas as the main
    // drawing canvas.
    removeContextMirroring(ctx);
    _copyCtxState(ctx, suspendedCtx!);
    ctx = suspendedCtx!;

    suspendedCtx = null;
    canvasFactory.destroy(smaskScratchCanvas!);
    smaskScratchCanvas = null;
    _clearPreparedSMask();
  }

  void compose([List<double>? dirtyBox]) {
    final smask = current.activeSMask;
    if (smask == null) {
      return;
    }

    if (dirtyBox == null) {
      dirtyBox = <double>[
        0,
        0,
        ctx.canvas.width.toDouble(),
        ctx.canvas.height.toDouble(),
      ];
    } else {
      dirtyBox = <double>[
        _floor(dirtyBox[0]).toDouble(),
        _floor(dirtyBox[1]).toDouble(),
        _ceil(dirtyBox[2]).toDouble(),
        _ceil(dirtyBox[3]).toDouble(),
      ];
    }
    final suspendedCtx = this.suspendedCtx!;

    composeSMask(suspendedCtx, smask, ctx, dirtyBox);
    // Whatever was drawn has been moved to the suspended canvas, now clear it
    // out of the current canvas. Only the dirty box region needs clearing —
    // everything outside it is already transparent.
    ctx.save();
    ctx.setTransform(1.toJS, 0, 0, 1, 0, 0);
    ctx.clearRect(
      dirtyBox[0],
      dirtyBox[1],
      dirtyBox[2] - dirtyBox[0],
      dirtyBox[3] - dirtyBox[1],
    );
    ctx.restore();
  }

  void composeSMask(
    web.CanvasRenderingContext2D ctx,
    SMaskEntry smask,
    web.CanvasRenderingContext2D layerCtx,
    List<double> layerBox,
  ) {
    final layerOffsetX = layerBox[0];
    final layerOffsetY = layerBox[1];
    final layerWidth = layerBox[2] - layerOffsetX;
    final layerHeight = layerBox[3] - layerOffsetY;
    if (layerWidth == 0 || layerHeight == 0) {
      return;
    }

    final preparedEntry = smaskPreparedEntry;
    if (preparedEntry != null) {
      // Fast path: backdrop and/or filter pre-applied. For layer-sized entries
      // (backdrop cases) smaskPreparedOffsetX/Y are 0 so source and destination
      // coordinates are identical. For mask-sized entries (filter-only) we
      // subtract the mask's layer offset to convert the dirty-box position into
      // the smaller canvas's coordinate space.
      // Out-of-bounds source pixels are treated as transparent by the specs,
      // which is correct for a no-backdrop mask.
      final srcX = layerOffsetX - smaskPreparedOffsetX;
      final srcY = layerOffsetY - smaskPreparedOffsetY;
      layerCtx.save();
      layerCtx.globalAlpha = 1;
      layerCtx.setTransform(1.toJS, 0, 0, 1, 0, 0);
      final clip = web.Path2D();
      clip.rect(layerOffsetX, layerOffsetY, layerWidth, layerHeight);
      layerCtx.clip(clip);
      layerCtx.globalCompositeOperation = 'destination-in';
      layerCtx.drawImage(
        preparedEntry.canvas!,
        srcX,
        srcY,
        layerWidth,
        layerHeight,
        layerOffsetX,
        layerOffsetY,
        layerWidth,
        layerHeight,
      );
      layerCtx.restore();
    } else {
      genericComposeSMask(
        smask.context,
        layerCtx,
        layerWidth,
        layerHeight,
        layerOffsetX,
        layerOffsetY,
        smask.offsetX,
        smask.offsetY,
      );
    }

    ctx.save();
    ctx.globalAlpha = 1;
    ctx.globalCompositeOperation = smask.blendMode ?? 'source-over';
    ctx.setTransform(1.toJS, 0, 0, 1, 0, 0);
    // Only blit the dirty box region — the rest of the scratch canvas is
    // still transparent from the clearRect in compose().
    ctx.drawImage(
      layerCtx.canvas,
      layerOffsetX,
      layerOffsetY,
      layerWidth,
      layerHeight,
      layerOffsetX,
      layerOffsetY,
      layerWidth,
      layerHeight,
    );
    ctx.restore();
  }

  void genericComposeSMask(
    web.CanvasRenderingContext2D maskCtx,
    web.CanvasRenderingContext2D layerCtx,
    double width,
    double height,
    double layerOffsetX,
    double layerOffsetY,
    int maskOffsetX,
    int maskOffsetY,
  ) {
    // This path is only reached when there is no backdrop and no filter
    // (those cases are handled by the _prepareSMaskCanvas fast path).
    // A simple destination-in blit of the mask onto the layer suffices.
    final maskCanvas = maskCtx.canvas;
    final maskX = layerOffsetX - maskOffsetX;
    final maskY = layerOffsetY - maskOffsetY;

    layerCtx.save();
    layerCtx.globalAlpha = 1;
    layerCtx.setTransform(1.toJS, 0, 0, 1, 0, 0);
    final clip = web.Path2D();
    clip.rect(layerOffsetX, layerOffsetY, width, height);
    layerCtx.clip(clip);
    layerCtx.globalCompositeOperation = 'destination-in';
    layerCtx.drawImage(
      maskCanvas,
      maskX,
      maskY,
      width,
      height,
      layerOffsetX,
      layerOffsetY,
      width,
      height,
    );
    layerCtx.restore();
  }

  /// [opIdx] is omitted by the internal calls (`undefined` in pdf.js).
  void save([int? opIdx]) {
    if (inSMaskMode) {
      // SMask mode may be turned on/off causing us to lose graphics state.
      // Copy the temporary canvas state to the main(suspended) canvas to keep
      // it in sync.
      _copyCtxState(ctx, suspendedCtx!);
    }
    ctx.save();
    final old = current;
    stateStack.add(old);
    current = old.clone();
    dependencyTracker?.save(opIdx ?? -1);
  }

  /// [opIdx] is omitted by the internal calls (`undefined` in pdf.js).
  void restore([int? opIdx]) {
    dependencyTracker?.restore(opIdx ?? -1);

    if (stateStack.isEmpty) {
      if (inSMaskMode) {
        endSMaskMode();
      }
      return;
    }

    current = stateStack.removeLast();
    ctx.restore();
    if (inSMaskMode) {
      // Graphics state is stored on the main(suspended) canvas. Restore its
      // state then copy it over to the temporary canvas.
      _copyCtxState(suspendedCtx!, ctx);
      // The scratch canvas may have been freshly created by beginSMaskMode
      // (called from checkSMaskState during a previous endGroup), in which
      // case its save/restore stack is empty and ctx.restore() above was a
      // no-op. Explicitly sync the CTM from the main canvas so that any CTM
      // change that the mirrored restore applied to the main canvas is also
      // reflected on the scratch canvas.
      ctx.setTransform(suspendedCtx!.getTransform());
    }
    checkSMaskState(opIdx ?? -1);

    // Ensure that the clipping path is reset (fixes issue6413.pdf).
    pendingClip = null;

    _cachedScaleForStroking[0] = -1;
    _cachedGetSinglePixelWidth = null;
  }

  void transform(
    int opIdx,
    double a,
    double b,
    double c,
    double d,
    double e,
    double f,
  ) {
    dependencyTracker?.recordIncrementalData('transform', opIdx);
    ctx.transform(a, b, c, d, e, f);

    _cachedScaleForStroking[0] = -1;
    _cachedGetSinglePixelWidth = null;
  }

  // Path
  void constructPath(
    int opIdx,
    int op,
    List<Object?> data,
    List<double>? minMax,
  ) {
    var path = _cachedPaths[data] ?? _path(data.isEmpty ? null : data[0]);
    if (minMax == null) {
      // The path is empty, so no need to update the current minMax.
      path ??= web.Path2D();
      if (op != OPS.stroke && op != OPS.closeStroke) {
        current.tilingPatternDims = null;
      }
      _paintPath(op, opIdx, path);
      return;
    }

    final dependencyTracker = this.dependencyTracker;
    if (dependencyTracker != null) {
      final outerExtraSize = op == OPS.stroke ? current.lineWidth / 2 : 0;
      dependencyTracker
          .resetBBox(opIdx)
          .recordBBox(
            opIdx,
            ctx,
            minMax[0] - outerExtraSize,
            minMax[2] + outerExtraSize,
            minMax[1] - outerExtraSize,
            minMax[3] + outerExtraSize,
          )
          .recordDependencies(opIdx, const <String>['transform']);
    }

    if (path == null) {
      path = makePathFromDrawOPS(_numsOrNull(data[0]));
      _cachedPaths[data] = path;
    }
    Util.axialAlignedBoundingBox(
      minMax,
      getCurrentTransform(ctx),
      current.minMax,
    );

    final tilingDims = current.tilingPatternDims;
    final fillColor = current.fillColor;
    if (tilingDims != null &&
        op != OPS.stroke &&
        op != OPS.closeStroke &&
        fillColor is TilingPattern) {
      // Intersect with clip box to get the actual fill area, then convert
      // to pattern space.
      final clippedBBox = Util.intersect(current.clipBox, current.minMax);
      if (clippedBBox == null) {
        current.tilingPatternDims = null;
      } else {
        fillColor.updatePatternDims(clippedBBox, tilingDims);
      }
    }

    _paintPath(op, opIdx, path);
  }

  void closePath(int opIdx) {
    ctx.closePath();
  }

  void stroke(int opIdx, web.Path2D path, [bool consumePath = true]) {
    final ctx = this.ctx;
    final strokeColor = current.strokeColor;
    // For stroke we want to temporarily change the global alpha to the
    // stroking alpha.
    ctx.globalAlpha = current.strokeAlpha;
    if (contentVisible) {
      if (strokeColor is CanvasPatternPaint) {
        final baseTransform = strokeColor.isModifyingCurrentTransform()
            ? getCurrentTransform(ctx)
            : null;
        ctx.save();
        ctx.strokeStyle = strokeColor.getPattern(
          ctx,
          this,
          getCurrentTransformInverse(ctx),
          PathType.stroke,
          opIdx,
        );
        if (baseTransform != null) {
          final newPath = web.Path2D();
          newPath.addPath(
            path,
            domMatrix2D(
              Util.transform(
                getCurrentTransformInverse(ctx),
                baseTransform,
              ),
            ),
          );
          path = newPath;
        }
        rescaleAndStroke(path, /* saveRestore */ false);
        ctx.restore();
      } else {
        rescaleAndStroke(path, /* saveRestore */ true);
      }
    }

    dependencyTracker?.recordDependencies(opIdx, Dependencies.stroke);

    if (consumePath) {
      this.consumePath(
        opIdx,
        path,
        current.getClippedPathBoundingBox(
          PathType.stroke,
          getCurrentTransform(this.ctx),
        ),
      );
    }

    // Restore the global alpha to the fill alpha
    ctx.globalAlpha = current.fillAlpha;
  }

  void closeStroke(int opIdx, web.Path2D path) {
    stroke(opIdx, path);
  }

  void fill(int opIdx, web.Path2D path, [bool consumePath = true]) {
    final ctx = this.ctx;
    final fillColor = current.fillColor;
    final isPatternFill = current.patternFill;
    var needRestore = false;
    final intersect = current.getClippedPathBoundingBox();

    dependencyTracker?.recordDependencies(opIdx, Dependencies.fill);

    if (isPatternFill && fillColor is CanvasPatternPaint) {
      final dims = current.tilingPatternDims;
      final tileIdx = dims != null && fillColor is TilingPattern
          ? fillColor.canSkipPatternCanvas(dims)
          : null;
      if (tileIdx != null) {
        // Draw the tile directly, skipping the pattern canvas.
        // NOTE: in pdf.js, `TilingPattern.drawPattern` nests the dependency
        // tracker itself, so that the operations of the tile are recorded
        // as the operation `opIdx`.
        final dependencyTracker = this.dependencyTracker;
        if (dependencyTracker != null) {
          this.dependencyTracker =
              CanvasNestedDependencyTracker.wrap(dependencyTracker, opIdx);
        }
        (fillColor as TilingPattern)
            .drawPattern(this, path, pendingEOFill, tileIdx, opIdx);
        if (dependencyTracker != null) {
          this.dependencyTracker = dependencyTracker;
        }
        pendingEOFill = false;
        if (consumePath) {
          this.consumePath(opIdx, path, intersect);
        }
        current.tilingPatternDims = null;
        return;
      }
      final baseTransform = fillColor.isModifyingCurrentTransform()
          ? getCurrentTransform(ctx)
          : null;
      dependencyTracker?.save(opIdx);
      ctx.save();
      ctx.fillStyle = fillColor.getPattern(
        ctx,
        this,
        getCurrentTransformInverse(ctx),
        PathType.fill,
        opIdx,
      );
      if (baseTransform != null) {
        final newPath = web.Path2D();
        newPath.addPath(
          path,
          domMatrix2D(
            Util.transform(getCurrentTransformInverse(ctx), baseTransform),
          ),
        );
        path = newPath;
      }
      needRestore = true;
    }

    if (contentVisible && intersect != null) {
      if (pendingEOFill) {
        ctx.fill(path, 'evenodd');
        pendingEOFill = false;
      } else {
        ctx.fill(path);
      }
    }

    if (needRestore) {
      ctx.restore();
      dependencyTracker?.restore(opIdx);
    }
    if (consumePath) {
      this.consumePath(opIdx, path, intersect);
    }
  }

  void eoFill(int opIdx, web.Path2D path) {
    pendingEOFill = true;
    fill(opIdx, path);
  }

  void fillStroke(int opIdx, web.Path2D path) {
    fill(opIdx, path, false);
    stroke(opIdx, path, false);

    consumePath(opIdx, path);
  }

  void eoFillStroke(int opIdx, web.Path2D path) {
    pendingEOFill = true;
    fillStroke(opIdx, path);
  }

  void closeFillStroke(int opIdx, web.Path2D path) {
    fillStroke(opIdx, path);
  }

  void closeEOFillStroke(int opIdx, web.Path2D path) {
    pendingEOFill = true;
    fillStroke(opIdx, path);
  }

  void endPath(int opIdx, [web.Path2D? path]) {
    consumePath(opIdx, path);
  }

  void rawFillPath(int opIdx, web.Path2D path) {
    ctx.fill(path);
    dependencyTracker
        ?.recordDependencies(opIdx, Dependencies.rawFillPath)
        .recordOperation(opIdx);
  }

  // Clipping
  void clip(int opIdx) {
    dependencyTracker?.recordFutureForcedDependency('clipMode', opIdx);
    pendingClip = _ClipMode.normal;
  }

  void eoClip(int opIdx) {
    dependencyTracker?.recordFutureForcedDependency('clipMode', opIdx);
    pendingClip = _ClipMode.evenOdd;
  }

  // Text
  void beginText(int opIdx) {
    current.textMatrix = null;
    current.textMatrixScale = 1;
    current.x = current.lineX = 0;
    current.y = current.lineY = 0;

    dependencyTracker
        ?.recordOpenMarker(opIdx)
        .resetIncrementalData('sameLineText')
        .resetIncrementalData('moveText', opIdx);
  }

  void endText(int opIdx) {
    final paths = _pendingTextPaths;
    final ctx = this.ctx;

    final dependencyTracker = this.dependencyTracker;
    if (dependencyTracker != null) {
      if (paths != null) {
        final openMarker = dependencyTracker.getOpenMarker();
        if (openMarker != null) {
          dependencyTracker.recordFutureForcedDependency(
            'textClip',
            openMarker,
          );
        }
        dependencyTracker.recordFutureForcedDependency('textClip', opIdx);
      }
      dependencyTracker.recordCloseMarker(opIdx);
    }

    if (paths != null) {
      final newPath = web.Path2D();
      final invTransf = getCurrentTransformInverse(ctx);
      for (final pending in paths) {
        final path = pending.path;
        if (path == null) {
          continue; // Skip empty paths.
        }
        newPath.addPath(
          path,
          domMatrix2D(
            Util.transform(
              Util.transform(invTransf, pending.transform),
              <double>[
                pending.fontSize,
                0,
                0,
                -pending.fontSize,
                pending.x,
                pending.y,
              ],
            ),
          ),
        );
      }

      ctx.clip(newPath);
    }
    _pendingTextPaths = null;
  }

  void setCharSpacing(int opIdx, double spacing) {
    dependencyTracker?.recordSimpleData('charSpacing', opIdx);
    current.charSpacing = spacing;
  }

  void setWordSpacing(int opIdx, double spacing) {
    dependencyTracker?.recordSimpleData('wordSpacing', opIdx);
    current.wordSpacing = spacing;
  }

  void setHScale(int opIdx, double scale) {
    dependencyTracker?.recordSimpleData('hScale', opIdx);
    current.textHScale = scale / 100;
  }

  void setLeading(int opIdx, double leading) {
    dependencyTracker?.recordSimpleData('leading', opIdx);
    current.leading = -leading;
  }

  void setFont(int opIdx, String fontRefName, double size) {
    dependencyTracker
        ?.recordSimpleData('font', opIdx)
        .recordSimpleDataFromNamed('fontObj', fontRefName, opIdx);
    final fontObj = _fontObject(commonObjs.get(fontRefName));
    final current = this.current;

    current.fontMatrix = fontObj.fontMatrix ?? fontIdentityMatrix;

    // A valid matrix needs all main diagonal elements to be non-zero
    // This also ensures we bypass FF bugzilla bug #719844.
    if (current.fontMatrix[0] == 0 || current.fontMatrix[3] == 0) {
      warn('Invalid font matrix for font $fontRefName');
    }

    // The spec for Tf (setFont) says that 'size' specifies the font 'scale',
    // and in some docs this can be negative (inverted x-y axes).
    if (size < 0) {
      size = -size;
      current.fontDirection = -1;
    } else {
      current.fontDirection = 1;
    }

    current.font = fontObj;
    current.fontSize = size;

    if (fontObj.isType3Font) {
      return; // we don't need ctx.font for Type3 fonts
    }

    final name = fontObj.loadedName ?? 'sans-serif';
    final systemCss = fontObj.systemFontInfo?['css'];
    final typeface =
        systemCss is String ? systemCss : '"$name", ${fontObj.fallbackName}';

    var bold = 'normal';
    if (fontObj.black) {
      bold = '900';
    } else if (fontObj.bold) {
      bold = 'bold';
    }
    final italic = fontObj.italic ? 'italic' : 'normal';

    // Some font backends cannot handle fonts below certain size.
    // Keeping the font at minimal size and using the fontSizeScale to change
    // the current transformation matrix before the fillText/strokeText.
    // See https://bugzilla.mozilla.org/show_bug.cgi?id=726227
    var browserFontSize = size;
    if (size < _minFontSize) {
      browserFontSize = _minFontSize.toDouble();
    } else if (size > _maxFontSize) {
      browserFontSize = _maxFontSize.toDouble();
    }
    current.fontSizeScale = size / browserFontSize;

    ctx.font = '$italic $bold ${_cssNumber(browserFontSize)}px $typeface';
  }

  void setTextRenderingMode(int opIdx, int mode) {
    dependencyTracker?.recordSimpleData('textRenderingMode', opIdx);
    current.textRenderingMode = mode;
  }

  void setTextRise(int opIdx, double rise) {
    dependencyTracker?.recordSimpleData('textRise', opIdx);
    current.textRise = rise;
  }

  void moveText(int opIdx, double x, double y) {
    dependencyTracker
        ?.resetIncrementalData('sameLineText')
        .recordIncrementalData('moveText', opIdx);
    current.x = current.lineX += x;
    current.y = current.lineY += y;
  }

  void setLeadingMoveText(int opIdx, double x, double y) {
    setLeading(opIdx, -y);
    moveText(opIdx, x, y);
  }

  void setTextMatrix(int opIdx, List<double> matrix) {
    dependencyTracker
        ?.resetIncrementalData('sameLineText')
        .recordSimpleData('textMatrix', opIdx);
    final current = this.current;
    current.textMatrix = matrix;
    current.textMatrixScale = _hypot(matrix[0], matrix[1]);

    current.x = current.lineX = 0;
    current.y = current.lineY = 0;
  }

  void nextLine(int opIdx) {
    moveText(opIdx, 0, current.leading);

    final dependencyTracker = this.dependencyTracker;
    dependencyTracker?.recordIncrementalData(
      'moveText',
      // 'leading' affects 'nextLine' operations. Rather than dealing
      // with transitive dependencies, just mark everything that depends on
      // the 'moveText' operation as depending on the 'leading' value.
      dependencyTracker.getSimpleIndex('leading') ?? opIdx,
    );
  }

  web.Path2D _getScaledPath(
    web.Path2D path,
    List<double> currentTransform,
    List<double> transform,
  ) {
    final newPath = web.Path2D();
    newPath.addPath(
      path,
      domMatrix2D(
        Util.transform(Util.inverseTransform(transform), currentTransform),
      ),
    );
    return newPath;
  }

  void paintChar(
    int opIdx,
    String character,
    double x,
    double y,
    List<double>? patternFillTransform,
    List<double>? patternStrokeTransform,
  ) {
    final ctx = this.ctx;
    final current = this.current;
    final font = current.font!;
    final textRenderingMode = current.textRenderingMode;
    final fontSize = current.fontSize / current.fontSizeScale;
    final fillStrokeMode = textRenderingMode & TextRenderingMode.fillStrokeMask;
    final isAddToPathSet =
        textRenderingMode & TextRenderingMode.addToPathFlag != 0;
    final patternFill = current.patternFill && !font.missingFile;
    final patternStroke = current.patternStroke && !font.missingFile;

    web.Path2D? path;
    if ((font.disableFontFace ||
            isAddToPathSet ||
            patternFill ||
            patternStroke) &&
        !font.missingFile) {
      path = font.getPathGenerator(commonObjs, character);
    }

    if (path != null &&
        (font.disableFontFace || patternFill || patternStroke)) {
      ctx.save();
      ctx.translate(x, y);
      ctx.scale(fontSize, -fontSize);

      dependencyTracker?.recordCharacterBBox(opIdx, ctx, font);

      List<double>? currentTransform;
      if (fillStrokeMode == TextRenderingMode.fill ||
          fillStrokeMode == TextRenderingMode.fillStroke) {
        if (patternFillTransform != null) {
          currentTransform = getCurrentTransform(ctx);
          setTransformList(ctx, patternFillTransform);
          final scaledPath = _getScaledPath(
            path,
            currentTransform,
            patternFillTransform,
          );
          ctx.fill(scaledPath);
        } else {
          ctx.fill(path);
        }
      }
      if (fillStrokeMode == TextRenderingMode.stroke ||
          fillStrokeMode == TextRenderingMode.fillStroke) {
        if (patternStrokeTransform != null) {
          currentTransform ??= getCurrentTransform(ctx);
          setTransformList(ctx, patternStrokeTransform);
          final a = currentTransform[0], b = currentTransform[1];
          final c = currentTransform[2], d = currentTransform[3];
          final invPatternTransform = Util.inverseTransform(
            patternStrokeTransform,
          );
          final transf = Util.transform(
            <double>[a, b, c, d, 0, 0],
            invPatternTransform,
          );
          Util.singularValueDecompose2dScale(transf, _xy);

          // Cancel the pattern scaling of the line width.
          // If sx and sy are different, unfortunately we can't do anything and
          // we'll have a rendering bug.
          ctx.lineWidth *= math.max(_xy[0], _xy[1]) / fontSize;
          ctx.stroke(
            _getScaledPath(path, currentTransform, patternStrokeTransform),
          );
        } else {
          ctx.lineWidth /= fontSize;
          ctx.stroke(path);
        }
      }
      ctx.restore();
    } else {
      if (fillStrokeMode == TextRenderingMode.fill ||
          fillStrokeMode == TextRenderingMode.fillStroke) {
        ctx.fillText(character, x, y);
        dependencyTracker?.recordCharacterBBox(
          opIdx,
          ctx,
          font,
          fontSize,
          x,
          y,
          () => ctx.measureText(character),
        );
      }
      if (fillStrokeMode == TextRenderingMode.stroke ||
          fillStrokeMode == TextRenderingMode.fillStroke) {
        dependencyTracker
            ?.recordCharacterBBox(
              opIdx,
              ctx,
              font,
              fontSize,
              x,
              y,
              () => ctx.measureText(character),
            )
            .recordDependencies(opIdx, Dependencies.stroke);
        ctx.strokeText(character, x, y);
      }
    }

    if (isAddToPathSet) {
      final paths = _pendingTextPaths ??= <_PendingTextPath>[];
      paths.add(
        _PendingTextPath(getCurrentTransform(ctx), x, y, fontSize, path),
      );
      dependencyTracker?.recordCharacterBBox(
        opIdx,
        ctx,
        font,
        fontSize,
        x,
        y,
      );
    }
  }

  bool? _isFontSubpixelAAEnabled;

  bool get isFontSubpixelAAEnabled {
    final cached = _isFontSubpixelAAEnabled;
    if (cached != null) {
      return cached;
    }
    // Checks if anti-aliasing is enabled when scaled text is painted.
    // On Windows GDI scaled fonts looks bad.
    final tmpCanvas = canvasFactory.create(10, 10);
    final ctx = tmpCanvas.context!;
    ctx.scale(1.5, 1);
    ctx.fillText('I', 0, 10);
    final data = ctx.getImageData(0, 0, 10, 10).data.toDart;
    canvasFactory.destroy(tmpCanvas);
    var enabled = false;
    for (var i = 3; i < data.length; i += 4) {
      if (data[i] > 0 && data[i] < 255) {
        enabled = true;
        break;
      }
    }
    return _isFontSubpixelAAEnabled = enabled;
  }

  void showText(int opIdx, List<Object?> glyphs) {
    final dependencyTracker = this.dependencyTracker;
    if (dependencyTracker != null) {
      dependencyTracker
          .recordDependencies(opIdx, Dependencies.showText)
          .resetBBox(opIdx);
      if (this.current.textRenderingMode & TextRenderingMode.addToPathFlag !=
          0) {
        dependencyTracker
            .recordFutureForcedDependency('textClip', opIdx)
            .inheritPendingDependenciesAsFutureForcedDependencies();
      }
    }

    final current = this.current;
    final font = current.font!;
    if (font.isType3Font) {
      showType3Text(opIdx, glyphs);
      dependencyTracker?.recordShowTextOperation(opIdx);
      return;
    }

    final fontSize = current.fontSize;
    if (fontSize == 0) {
      dependencyTracker?.recordOperation(opIdx);
      return;
    }

    final ctx = this.ctx;
    final fontSizeScale = current.fontSizeScale;
    final charSpacing = current.charSpacing;
    final wordSpacing = current.wordSpacing;
    final fontDirection = current.fontDirection;
    final textHScale = current.textHScale * fontDirection;
    final glyphsLength = glyphs.length;
    final vertical = font.vertical;
    final spacingDir = vertical ? 1 : -1;
    final defaultVMetrics = font.defaultVMetrics;
    final widthAdvanceScale = fontSize * current.fontMatrix[0];

    final simpleFillText =
        current.textRenderingMode == TextRenderingMode.fill &&
            !font.disableFontFace &&
            !current.patternFill;

    ctx.save();
    final textMatrix = current.textMatrix;
    if (textMatrix != null) {
      transformList(ctx, textMatrix);
    }
    ctx.translate(current.x, current.y + current.textRise);

    if (fontDirection > 0) {
      ctx.scale(textHScale, -1);
    } else {
      ctx.scale(textHScale, 1);
    }

    List<double>? patternFillTransform, patternStrokeTransform;

    // Only compute pattern transforms if the text rendering mode actually
    // uses fill/stroke. This avoids expensive pattern calculations each call
    // when a patternFill/patternStroke is set, but unused.
    final fillStrokeMode =
        current.textRenderingMode & TextRenderingMode.fillStrokeMask;
    final needsFill = fillStrokeMode == TextRenderingMode.fill ||
        fillStrokeMode == TextRenderingMode.fillStroke;
    final needsStroke = fillStrokeMode == TextRenderingMode.stroke ||
        fillStrokeMode == TextRenderingMode.fillStroke;

    var lineWidth = current.lineWidth;
    final scale = current.textMatrixScale;
    if (scale == 0 || lineWidth == 0) {
      if (needsStroke) {
        lineWidth = getSinglePixelWidth();
      }
    } else {
      lineWidth /= scale;
    }

    if (fontSizeScale != 1.0) {
      ctx.scale(fontSizeScale, fontSizeScale);
      lineWidth /= fontSizeScale;
    }

    ctx.lineWidth = lineWidth;

    final fillColor = current.fillColor;
    if (needsFill && current.patternFill && fillColor is CanvasPatternPaint) {
      ctx.save();
      final pattern = fillColor.getPattern(
        ctx,
        this,
        getCurrentTransformInverse(ctx),
        PathType.fill,
        opIdx,
      );
      patternFillTransform = getCurrentTransform(ctx);
      ctx.restore();
      ctx.fillStyle = pattern;
    }

    final strokeColor = current.strokeColor;
    if (needsStroke &&
        current.patternStroke &&
        strokeColor is CanvasPatternPaint) {
      ctx.save();
      final pattern = strokeColor.getPattern(
        ctx,
        this,
        getCurrentTransformInverse(ctx),
        PathType.stroke,
        opIdx,
      );
      patternStrokeTransform = getCurrentTransform(ctx);
      ctx.restore();
      ctx.strokeStyle = pattern;
    }

    if (font.isInvalidPDFjsFont) {
      final chars = StringBuffer();
      var width = 0.0;
      for (final glyph in glyphs) {
        if (glyph is Glyph) {
          chars.write(glyph.unicode);
          width += glyph.width;
        }
      }
      final joinedChars = chars.toString();
      ctx.fillText(joinedChars, 0, 0);
      if (dependencyTracker != null) {
        final measure = ctx.measureText(joinedChars);
        dependencyTracker
            .recordBBox(
              opIdx,
              this.ctx,
              -measure.actualBoundingBoxLeft,
              measure.actualBoundingBoxRight,
              -measure.actualBoundingBoxAscent,
              measure.actualBoundingBoxDescent,
            )
            .recordShowTextOperation(opIdx);
      }
      current.x += width * widthAdvanceScale * textHScale;
      ctx.restore();
      compose();
      return;
    }

    var x = 0.0;
    int i;
    for (i = 0; i < glyphsLength; ++i) {
      final glyph = glyphs[i];
      if (glyph is num) {
        x += (spacingDir * glyph * fontSize) / 1000;
        continue;
      }
      if (glyph is! Glyph) {
        continue;
      }

      var restoreNeeded = false;
      final spacing = (glyph.isSpace ? wordSpacing : 0) + charSpacing;
      final character = glyph.fontChar;
      final accent = glyph.accent;
      double scaledX, scaledY;
      var width = glyph.width.toDouble();
      if (vertical) {
        final glyphVMetric = _numsOrNull(glyph.vmetric);
        final vmetric = glyphVMetric ?? defaultVMetrics!;
        final vx = -(glyphVMetric != null ? vmetric[1] : width * 0.5) *
            widthAdvanceScale;
        final vy = vmetric[2] * widthAdvanceScale;

        width = -vmetric[0];
        scaledX = vx / fontSizeScale;
        scaledY = (x + vy) / fontSizeScale;
      } else {
        scaledX = x / fontSizeScale;
        scaledY = 0;
      }

      web.TextMetrics? measure;

      if (font.remeasure && width > 0) {
        final measured = measure = ctx.measureText(character);

        // Some standard fonts may not have the exact width: rescale per
        // character if measured width is greater than expected glyph width
        // and subpixel-aa is enabled, otherwise just center the glyph.
        final measuredWidth =
            ((measured.width * 1000) / fontSize) * fontSizeScale;
        if (width < measuredWidth && isFontSubpixelAAEnabled) {
          final characterScaleX = width / measuredWidth;
          restoreNeeded = true;
          ctx.save();
          ctx.scale(characterScaleX, 1);
          scaledX /= characterScaleX;
        } else if (width != measuredWidth) {
          scaledX +=
              (((width - measuredWidth) / 2000) * fontSize) / fontSizeScale;
        }
      }

      // Only attempt to draw the glyph if it is actually in the embedded font
      // file or if there isn't a font file so the fallback font is shown.
      if (contentVisible && (glyph.isInFont || font.missingFile)) {
        if (simpleFillText && accent == null) {
          // common case
          ctx.fillText(character, scaledX, scaledY);

          dependencyTracker?.recordCharacterBBox(
            opIdx,
            ctx,
            // If we already measured the character, force usage of that
            measure != null ? null : font,
            fontSize / fontSizeScale,
            scaledX,
            scaledY,
            () => measure ?? ctx.measureText(character),
          );
        } else {
          paintChar(
            opIdx,
            character,
            scaledX,
            scaledY,
            patternFillTransform,
            patternStrokeTransform,
          );
          if (accent is Map) {
            final offset = accent['offset'] as Map;
            final scaledAccentX =
                scaledX + (fontSize * _num(offset['x'])) / fontSizeScale;
            final scaledAccentY =
                scaledY - (fontSize * _num(offset['y'])) / fontSizeScale;
            paintChar(
              opIdx,
              accent['fontChar'] as String,
              scaledAccentX,
              scaledAccentY,
              patternFillTransform,
              patternStrokeTransform,
            );
          }
        }
      }

      final charWidth = vertical
          ? width * widthAdvanceScale - spacing * fontDirection
          : width * widthAdvanceScale + spacing * fontDirection;
      x += charWidth;

      if (restoreNeeded) {
        ctx.restore();
      }
    }
    if (vertical) {
      current.y -= x;
    } else {
      current.x += x * textHScale;
    }
    ctx.restore();
    compose();

    dependencyTracker?.recordShowTextOperation(opIdx);
  }

  void showType3Text(int opIdx, List<Object?> glyphs) {
    // Type3 fonts - each glyph is a "mini-PDF"
    final ctx = this.ctx;
    final current = this.current;
    final font = current.font!;
    final fontSize = current.fontSize;
    final fontDirection = current.fontDirection;
    final spacingDir = font.vertical ? 1 : -1;
    final charSpacing = current.charSpacing;
    final wordSpacing = current.wordSpacing;
    final textHScale = current.textHScale * fontDirection;
    final fontMatrix = current.fontMatrix;
    final glyphsLength = glyphs.length;
    final isTextInvisible =
        current.textRenderingMode == TextRenderingMode.invisible;
    double width, spacingLength;

    if (isTextInvisible || fontSize == 0) {
      return;
    }
    _cachedScaleForStroking[0] = -1;
    _cachedGetSinglePixelWidth = null;

    ctx.save();
    final textMatrix = current.textMatrix;
    if (textMatrix != null) {
      transformList(ctx, textMatrix);
    }
    ctx.translate(current.x, current.y + current.textRise);

    ctx.scale(textHScale, fontDirection);

    // Type3 fonts have their own operator list. Avoid mixing it up with the
    // dependency tracker of the main operator list.
    final dependencyTracker = this.dependencyTracker;
    this.dependencyTracker = dependencyTracker != null
        ? CanvasNestedDependencyTracker.wrap(dependencyTracker, opIdx)
        : null;

    for (var i = 0; i < glyphsLength; ++i) {
      final glyph = glyphs[i];
      if (glyph is num) {
        spacingLength = (spacingDir * glyph * fontSize) / 1000;
        this.ctx.translate(spacingLength, 0);
        current.x += spacingLength * textHScale;
        continue;
      }
      if (glyph is! Glyph) {
        continue;
      }

      final spacing = (glyph.isSpace ? wordSpacing : 0) + charSpacing;
      final operatorList =
          font.charProcOperatorList?['${glyph.operatorListId}'];
      if (operatorList == null) {
        warn('Type3 character "${glyph.operatorListId}" is not available.');
      } else if (contentVisible) {
        save();
        ctx.scale(fontSize, fontSize);
        transformList(ctx, fontMatrix);
        executeOperatorList(operatorList);
        restore();
      }

      final p = <double>[glyph.width.toDouble(), 0];
      Util.applyTransform(p, fontMatrix);
      width = p[0] * fontSize + spacing;

      ctx.translate(width, 0);
      current.x += width * textHScale;
    }
    ctx.restore();
    if (dependencyTracker != null) {
      this.dependencyTracker = dependencyTracker;
    }
  }

  // Type3 fonts
  void setCharWidth(int opIdx, double xWidth, double yWidth) {
    // We can safely ignore this since the width should be the same
    // as the width in the Widths array.
  }

  void setCharWidthAndBounds(
    int opIdx,
    double xWidth,
    double yWidth,
    double llx,
    double lly,
    double urx,
    double ury,
  ) {
    final clip = web.Path2D();
    clip.rect(llx, lly, urx - llx, ury - lly);
    ctx.clip(clip);
    dependencyTracker
        ?.recordBBox(opIdx, ctx, llx, urx, lly, ury)
        .recordClipBox(opIdx, ctx, llx, urx, lly, ury);
    endPath(opIdx);
  }

  // Color
  CanvasPatternPaint getColorN_Pattern(int opIdx, List<Object?> ir) {
    CanvasPatternPaint pattern;
    if (ir[0] == 'TilingPattern') {
      final baseTransform = this.baseTransform ?? getCurrentTransform(ctx);
      CanvasGraphics createCanvasGraphics(
        web.CanvasRenderingContext2D ctx,
        int renderingOpIdx,
      ) {
        final dependencyTracker = this.dependencyTracker;
        final graphics = CanvasGraphics(
          ctx,
          commonObjs: commonObjs,
          objs: objs,
          canvasFactory: canvasFactory,
          filterFactory: filterFactory,
          optionalContentConfig: optionalContentConfig,
          markedContentStack: markedContentStack,
          dependencyTracker: dependencyTracker != null
              ? CanvasNestedDependencyTracker.wrap(
                  dependencyTracker,
                  renderingOpIdx,
                  /* ignoreBBoxes */ true,
                )
              : null,
        );
        // NOTE: in pdf.js, `TilingPattern._renderTileCanvas` saves the
        // dependency tracker of the tile before running its operator list,
        // and restores it after `endDrawing`; the port of `pattern_helper`
        // doesn't, hence it is done here.
        final nestedTracker = graphics.dependencyTracker;
        if (nestedTracker != null) {
          nestedTracker.save(renderingOpIdx);
          graphics._restoreDependencyTrackerOnEndDrawing = true;
        }
        return graphics;
      }

      pattern = TilingPattern(ir, ctx, createCanvasGraphics, baseTransform);
    } else {
      pattern = _getPattern(
        opIdx,
        ir[1],
        ir.length > 2 && ir[2] != null ? _nums(ir[2]) : null,
      );
    }
    return pattern;
  }

  void setStrokeColorN(int opIdx, List<Object?> args) {
    dependencyTracker?.recordSimpleData('strokeColor', opIdx);
    current.strokeColor = getColorN_Pattern(opIdx, args);
    current.patternStroke = true;
  }

  void setFillColorN(int opIdx, List<Object?> args) {
    dependencyTracker?.recordSimpleData('fillColor', opIdx);
    final pattern = current.fillColor = getColorN_Pattern(opIdx, args);
    current.patternFill = true;
    current.tilingPatternDims =
        pattern is TilingPattern ? <double>[0, 0, 0, 0] : null;
  }

  void setStrokeRGBColor(int opIdx, String color) {
    dependencyTracker?.recordSimpleData('strokeColor', opIdx);
    ctx.strokeStyle = color.toJS;
    current.strokeColor = color;
    current.patternStroke = false;
  }

  void setStrokeTransparent(int opIdx) {
    dependencyTracker?.recordSimpleData('strokeColor', opIdx);
    ctx.strokeStyle = 'transparent'.toJS;
    current.strokeColor = 'transparent';
    current.patternStroke = false;
  }

  void setFillRGBColor(int opIdx, String color) {
    dependencyTracker?.recordSimpleData('fillColor', opIdx);
    ctx.fillStyle = color.toJS;
    current.fillColor = color;
    current.patternFill = false;
    current.tilingPatternDims = null;
  }

  void setFillTransparent(int opIdx) {
    dependencyTracker?.recordSimpleData('fillColor', opIdx);
    ctx.fillStyle = 'transparent'.toJS;
    current.fillColor = 'transparent';
    current.patternFill = false;
    current.tilingPatternDims = null;
  }

  /// [objId] is the id of a `Pattern` object, or the shading IR itself
  /// (when the operator list was built without a worker channel).
  BaseShadingPattern _getPattern(
    int opIdx,
    Object? objId, [
    List<double>? matrix,
  ]) {
    BaseShadingPattern pattern;
    final cached = objId is String ? cachedPatterns[objId] : null;
    if (cached != null) {
      pattern = cached;
    } else {
      final ir = getObject(opIdx, objId, objId);
      pattern = getShadingPattern(ir! as List);
      if (objId is String) {
        cachedPatterns[objId] = pattern;
      }
    }
    if (matrix != null) {
      pattern.matrix = matrix;
    }
    return pattern;
  }

  void shadingFill(int opIdx, Object? objId) {
    if (!contentVisible) {
      return;
    }
    final ctx = this.ctx;

    save(opIdx);
    final pattern = _getPattern(opIdx, objId);
    ctx.fillStyle = pattern.getPattern(
      ctx,
      this,
      getCurrentTransformInverse(ctx),
      PathType.shading,
      opIdx,
    );

    // NOTE: pdf.js falls back to a huge rectangle (`-1e10, -1e10, 2e10,
    // 2e10`) when there is no inverse, which `getCurrentTransformInverse`
    // always returns.
    final inv = getCurrentTransformInverse(ctx);
    final width = ctx.canvas.width, height = ctx.canvas.height;
    final minMax = List<double>.of(f32BboxInit);
    Util.axialAlignedBoundingBox(
      <double>[0, 0, width.toDouble(), height.toDouble()],
      inv,
      minMax,
    );
    final x0 = minMax[0], y0 = minMax[1], x1 = minMax[2], y1 = minMax[3];

    this.ctx.fillRect(x0, y0, x1 - x0, y1 - y0);

    dependencyTracker
        ?.resetBBox(opIdx)
        // TODO: Track proper bbox
        .recordFullPageBBox(opIdx)
        .recordDependencies(opIdx, Dependencies.transform)
        .recordDependencies(opIdx, Dependencies.fill)
        .recordOperation(opIdx);

    compose(current.getClippedPathBoundingBox());
    restore(opIdx);
  }

  // Images
  void beginInlineImage() {
    throw StateError('Should not call beginInlineImage');
  }

  void beginImageData() {
    throw StateError('Should not call beginImageData');
  }

  void paintFormXObjectBegin(
    int opIdx,
    List<double>? matrix,
    List<double>? bbox,
  ) {
    if (!contentVisible) {
      return;
    }
    save(opIdx);
    baseTransformStack.add(baseTransform);

    if (matrix != null) {
      transform(
        opIdx,
        matrix[0],
        matrix[1],
        matrix[2],
        matrix[3],
        matrix[4],
        matrix[5],
      );
    }
    final formTransform = baseTransform = getCurrentTransform(ctx);

    if (bbox != null) {
      Util.axialAlignedBoundingBox(bbox, formTransform, current.minMax);
      final x0 = bbox[0], y0 = bbox[1], x1 = bbox[2], y1 = bbox[3];
      final clip = web.Path2D();
      clip.rect(x0, y0, x1 - x0, y1 - y0);
      ctx.clip(clip);
      dependencyTracker?.recordClipBox(opIdx, ctx, x0, x1, y0, y1);
      endPath(opIdx);
    }
  }

  void paintFormXObjectEnd(int opIdx) {
    if (!contentVisible) {
      return;
    }
    restore(opIdx);
    baseTransform = baseTransformStack.removeLast();
  }

  void beginGroup(int opIdx, Map<dynamic, dynamic> group) {
    if (!contentVisible) {
      return;
    }

    save(opIdx);
    // If there's an active soft mask we don't want it enabled for the group, so
    // clear it out. The mask and suspended canvas will be restored in endGroup.
    final inSMaskMode = this.inSMaskMode;
    if (inSMaskMode) {
      endSMaskMode();
      current.activeSMask = null;
    }

    final currentCtx = ctx;
    // TODO non-isolated groups - according to Rik at adobe non-isolated
    // group results aren't usually that different and they even have tools
    // that ignore this setting. Notes from Rik on implementing:
    // - When you encounter an transparency group, create a new canvas with
    // the dimensions of the bbox
    // - copy the content from the previous canvas to the new canvas
    // - draw as usual
    // - remove the backdrop alpha:
    // alphaNew = 1 - (1 - alpha)/(1 - alphaBackdrop) with 'alpha' the alpha
    // value of your transparency group and 'alphaBackdrop' the alpha of the
    // backdrop
    // - remove background color:
    // colorNew = color - alphaNew *colorBackdrop /(1 - alphaNew)
    final isolated = group['isolated'] == true;
    if (!isolated) {
      info('TODO: Support non-isolated groups.');
    }

    // TODO knockout - supposedly possible with the clever use of compositing
    // modes.
    if (group['knockout'] == true) {
      warn('Knockout groups not supported.');
    }

    final groupMatrix = _numsOrNull(group['matrix']);
    final groupBBox = _numsOrNull(group['bbox']);
    final smask = group['smask'] is Map ? group['smask'] as Map : null;
    final needsIsolation = group['needsIsolation'] == true;

    if (!needsIsolation &&
        currentCtx.globalAlpha == 1 &&
        currentCtx.globalCompositeOperation == 'source-over' &&
        !inSMaskMode) {
      if (groupBBox != null) {
        var clip = web.Path2D();
        final x0 = groupBBox[0], y0 = groupBBox[1];
        final x1 = groupBBox[2], y1 = groupBBox[3];
        clip.rect(x0, y0, x1 - x0, y1 - y0);
        if (groupMatrix != null) {
          final path = web.Path2D();
          path.addPath(clip, domMatrix2D(groupMatrix));
          clip = path;
        }
        currentCtx.clip(clip);
      }
      groupStack.add(null); // null = no intermediate canvas
      groupLevel++;
      return;
    }

    final currentTransform = getCurrentTransform(currentCtx);
    if (groupMatrix != null) {
      transformList(currentCtx, groupMatrix);
    }

    // Clip the bounding box to the current canvas.
    final canvasBounds = <double>[
      0,
      0,
      currentCtx.canvas.width.toDouble(),
      currentCtx.canvas.height.toDouble(),
    ];

    List<double> bounds;
    if (groupBBox != null) {
      bounds = List<double>.of(f32BboxInit);
      Util.axialAlignedBoundingBox(
        groupBBox,
        getCurrentTransform(currentCtx),
        bounds,
      );

      bounds =
          Util.intersect(bounds, canvasBounds) ?? const <double>[0, 0, 0, 0];
    } else {
      bounds = canvasBounds;
    }

    // Based on the current transform figure out how big the bounding box
    // will actually be.
    // Use ceil in case we're between sizes so we don't create canvas that is
    // too small and make the canvas at least 1x1 pixels.
    final offsetX = _floor(bounds[0]);
    final offsetY = _floor(bounds[1]);
    final drawnWidth = math.max(_ceil(bounds[2]) - offsetX, 1);
    final drawnHeight = math.max(_ceil(bounds[3]) - offsetY, 1);

    current.startNewPathAndClipBox(<double>[
      0,
      0,
      drawnWidth.toDouble(),
      drawnHeight.toDouble(),
    ]);

    final scratchCanvas = canvasFactory.create(drawnWidth, drawnHeight);
    if (smask != null) {
      smaskGroupCanvases.add(scratchCanvas);
    }
    final groupCtx = scratchCanvas.context!;

    // Since we created a new canvas that is just the size of the bounding box
    // we have to translate the group ctx.
    groupCtx.translate(-offsetX, -offsetY);
    transformList(groupCtx, currentTransform);

    if (!isolated && smask == null && inSMaskMode && needsIsolation) {
      // For non-isolated groups that need isolation and are entered from SMask
      // mode, copy the current canvas background so that inner blend modes
      // (e.g. "screen") interact correctly with the background rather than
      // compositing onto a transparent canvas.
      // Groups without needsIsolation have no inner blend modes; their content
      // is composited correctly via the SMask in endGroup without a copy.
      groupCtx.save();
      groupCtx.setTransform(1.toJS, 0, 0, 1, 0, 0);
      groupCtx.drawImage(currentCtx.canvas, -offsetX, -offsetY);
      groupCtx.restore();
    }

    // Apply the bbox to the group context.
    if (groupBBox != null) {
      var clip = web.Path2D();
      final x0 = groupBBox[0], y0 = groupBBox[1];
      final x1 = groupBBox[2], y1 = groupBBox[3];
      clip.rect(x0, y0, x1 - x0, y1 - y0);
      if (groupMatrix != null) {
        final path = web.Path2D();
        path.addPath(clip, domMatrix2D(groupMatrix));
        clip = path;
      }
      groupCtx.clip(clip);
    }

    if (smask != null) {
      // Saving state and cached mask to be used in setGState.
      smaskStack.add(
        SMaskEntry(
          canvas: scratchCanvas.canvas!,
          context: groupCtx,
          offsetX: offsetX,
          offsetY: offsetY,
          subtype: smask['subtype'] as String?,
          backdrop:
              smask['backdrop'] is String ? smask['backdrop'] as String : null,
          transferMap: smask['transferMap'] is List
              ? (smask['transferMap'] as List).cast<int>()
              : null,
        ),
      );
    }
    if (smask == null ||
        // When this is not an SMask group, we only need to update the current
        // transform if recording operations bboxes, so they the bboxes have
        // the correct transform applied.
        dependencyTracker != null) {
      // Setup the current ctx so when the group is popped we draw it at the
      // right location.
      currentCtx.setTransform(1.toJS, 0, 0, 1, 0, 0);
      currentCtx.translate(offsetX, offsetY);
      currentCtx.save();
    }
    // The transparency group inherits all off the current graphics state
    // except the blend mode, soft mask, and alpha constants.
    _copyCtxState(currentCtx, groupCtx);
    ctx = groupCtx;
    dependencyTracker
        ?.inheritSimpleDataAsFutureForcedDependencies(const <String>[
      'fillAlpha',
      'strokeAlpha',
      'globalCompositeOperation',
    ]).pushBaseTransform(currentCtx);
    setGState(opIdx, <Object?>[
      <Object?>['BM', 'source-over'],
      <Object?>['ca', 1],
      <Object?>['CA', 1],
      <Object?>['TR', null],
    ]);
    groupStack.add(currentCtx);
    groupLevel++;
  }

  void endGroup(int opIdx, Map<dynamic, dynamic> group) {
    if (!contentVisible) {
      return;
    }
    groupLevel--;
    final groupCtx = this.ctx;
    final ctx = groupStack.removeLast();
    if (ctx == null) {
      // Simple group: content was drawn directly on the parent canvas.
      restore(opIdx);
      return;
    }

    this.ctx = ctx;
    // Turn off image smoothing to avoid sub pixel interpolation which can
    // look kind of blurry for some pdfs.
    this.ctx.imageSmoothingEnabled = false;

    dependencyTracker?.popBaseTransform();

    if (group['smask'] is Map) {
      tempSMask = smaskStack.removeLast();
      restore(opIdx);
      if (dependencyTracker != null) {
        this.ctx.restore();
        // beginSMaskMode() may have been called inside restore(opIdx) above
        // (via checkSMaskState), creating a fresh scratch canvas. If so,
        // the mirrored ctx.restore() just synced main's CTM but left the
        // scratch at the stale CTM set by beginSMaskMode(). Re-sync it.
        if (inSMaskMode) {
          this.ctx.setTransform(suspendedCtx!.getTransform());
        }
      }
    } else {
      this.ctx.restore();
      final currentMtx = getCurrentTransform(this.ctx);
      restore(opIdx);
      this.ctx.save();
      setTransformList(this.ctx, currentMtx);
      final dirtyBox = List<double>.of(f32BboxInit);
      Util.axialAlignedBoundingBox(
        <double>[
          0,
          0,
          groupCtx.canvas.width.toDouble(),
          groupCtx.canvas.height.toDouble(),
        ],
        currentMtx,
        dirtyBox,
      );
      this.ctx.drawImage(groupCtx.canvas, 0, 0);
      this.ctx.restore();
      canvasFactory.destroy(
        CanvasAndContext(canvas: groupCtx.canvas, context: groupCtx),
      );
      compose(dirtyBox);
    }
  }

  void beginAnnotation(
    int opIdx,
    String id,
    List<double>? rect,
    List<double> transform,
    List<double> matrix,
    bool hasOwnCanvas,
  ) {
    // The annotations are drawn just after the page content.
    // The page content drawing can potentially have set a transform,
    // a clipping path, whatever...
    // So in order to have something clean, we restore the initial state.
    _restoreInitialState();
    _resetCtxToDefault(ctx);

    ctx.save();
    save(opIdx);

    final baseTransform = this.baseTransform;
    if (baseTransform != null) {
      setTransformList(ctx, baseTransform);
    }

    if (rect != null) {
      final width = rect[2] - rect[0];
      final height = rect[3] - rect[1];

      final annotationCanvasMap = this.annotationCanvasMap;
      if (hasOwnCanvas && annotationCanvasMap != null) {
        transform = List<double>.of(transform);
        transform[4] -= rect[0];
        transform[5] -= rect[1];

        rect = List<double>.of(rect);
        rect[0] = rect[1] = 0;
        rect[2] = width;
        rect[3] = height;

        Util.singularValueDecompose2dScale(getCurrentTransform(ctx), _xy);
        final viewportScale = this.viewportScale;
        final canvasWidth = math.max(
          _ceil(width * outputScaleX * viewportScale),
          1,
        );
        final canvasHeight = math.max(
          _ceil(height * outputScaleY * viewportScale),
          1,
        );

        final annotationCanvas = _annotationCanvas = _AnnotationCanvas(
          canvasFactory.create(canvasWidth, canvasHeight),
          ctx,
        );
        annotationCanvasMap[id] = annotationCanvas.entry.canvas!;
        ctx = annotationCanvas.entry.context!;
        ctx.save();
        ctx.setTransform(_xy[0].toJS, 0, 0, -_xy[1], 0, height * _xy[1]);

        _resetCtxToDefault(ctx);
      } else {
        _resetCtxToDefault(ctx);

        // Consume a potential path before clipping.
        endPath(opIdx);

        final clip = web.Path2D();
        clip.rect(rect[0], rect[1], width, height);
        ctx.clip(clip);
      }
    }

    current = CanvasExtraState(ctx.canvas.width, ctx.canvas.height);

    baseTransformStack.add(this.baseTransform);
    this.transform(
      opIdx,
      transform[0],
      transform[1],
      transform[2],
      transform[3],
      transform[4],
      transform[5],
    );
    this.transform(
      opIdx,
      matrix[0],
      matrix[1],
      matrix[2],
      matrix[3],
      matrix[4],
      matrix[5],
    );
    this.baseTransform = getCurrentTransform(ctx);
  }

  void endAnnotation(int opIdx) {
    final annotationCanvas = _annotationCanvas;
    if (annotationCanvas != null) {
      ctx.restore();
      _drawFilter();

      ctx = annotationCanvas.savedCtx;
      _annotationCanvas = null;
    }
    baseTransform = baseTransformStack.removeLast();
  }

  void paintImageMaskXObject(int opIdx, Map<dynamic, dynamic> img) {
    if (!contentVisible) {
      return;
    }

    final count = (img['count'] as num?)?.toInt() ?? 0;
    final image = _ImageData(getObject(opIdx, img['data'], img)!);

    final ctx = this.ctx;
    final mask = _createMaskCanvas(opIdx, image, count);
    final maskCanvas = mask.canvas;

    ctx.save();
    // The mask is drawn with the transform applied. Reset the current
    // transform to draw to the identity.
    ctx.setTransform(1.toJS, 0, 0, 1, 0, 0);
    ctx.drawImage(maskCanvas, mask.offsetX, mask.offsetY);
    dependencyTracker
        ?.resetBBox(opIdx)
        .recordBBox(
          opIdx,
          this.ctx,
          mask.offsetX.toDouble(),
          (mask.offsetX + maskCanvas.width).toDouble(),
          mask.offsetY.toDouble(),
          (mask.offsetY + maskCanvas.height).toDouble(),
        )
        .recordOperation(opIdx);
    ctx.restore();
    final canvasEntry = mask.canvasEntry;
    if (canvasEntry != null) {
      canvasFactory.destroy(canvasEntry);
    }
    compose();
  }

  void paintImageMaskXObjectRepeat(
    int opIdx,
    Map<dynamic, dynamic> img,
    double scaleX,
    double skewX,
    double skewY,
    double scaleY,
    List<double> positions,
  ) {
    if (!contentVisible) {
      return;
    }

    final image = _ImageData(getObject(opIdx, img['data'], img)!);

    final ctx = this.ctx;
    ctx.save();
    final currentTransform = getCurrentTransform(ctx);
    ctx.transform(scaleX, skewX, skewY, scaleY, 0, 0);
    final mask = _createMaskCanvas(
      opIdx,
      image,
      (img['count'] as num?)?.toInt() ?? 0,
    );

    ctx.setTransform(
      1.toJS,
      0,
      0,
      1,
      mask.offsetX - currentTransform[4],
      mask.offsetY - currentTransform[5],
    );
    dependencyTracker?.resetBBox(opIdx);
    for (var i = 0, ii = positions.length; i < ii; i += 2) {
      final trans = Util.transform(currentTransform, <double>[
        scaleX,
        skewX,
        skewY,
        scaleY,
        positions[i],
        positions[i + 1],
      ]);

      // Here we want to apply the transform at the origin,
      // hence no additional computation is necessary.
      ctx.drawImage(mask.canvas, trans[4], trans[5]);
      dependencyTracker?.recordBBox(
        opIdx,
        this.ctx,
        trans[4],
        trans[4] + mask.canvas.width,
        trans[5],
        trans[5] + mask.canvas.height,
      );
    }
    ctx.restore();
    final canvasEntry = mask.canvasEntry;
    if (canvasEntry != null) {
      canvasFactory.destroy(canvasEntry);
    }
    compose();

    dependencyTracker?.recordOperation(opIdx);
  }

  void paintImageMaskXObjectGroup(int opIdx, List<Object?> images) {
    if (!contentVisible) {
      return;
    }
    final ctx = this.ctx;

    final fillColor = current.fillColor;
    final isPatternFill = current.patternFill;

    dependencyTracker
        ?.resetBBox(opIdx)
        .recordDependencies(opIdx, Dependencies.transformAndFill);

    for (final entry in images) {
      final image = entry! as Map;
      final width = (image['width'] as num).toInt();
      final height = (image['height'] as num).toInt();
      final transform = _nums(image['transform']);

      final maskCanvas = canvasFactory.create(width, height);
      final maskCtx = maskCanvas.context!;
      maskCtx.save();

      final img = _ImageData(getObject(opIdx, image['data'], image)!);
      _putBinaryImageMask(maskCtx, img);

      maskCtx.globalCompositeOperation = 'source-in';

      maskCtx.fillStyle = isPatternFill
          ? (fillColor as CanvasPatternPaint).getPattern(
              maskCtx,
              this,
              getCurrentTransformInverse(ctx),
              PathType.fill,
              opIdx,
            )
          : _style(fillColor);
      maskCtx.fillRect(0, 0, width, height);

      maskCtx.restore();

      ctx.save();
      transformList(ctx, transform);
      ctx.scale(1, -1);
      _drawImageAtIntegerCoords(
        ctx,
        maskCanvas.canvas!,
        0,
        0,
        width,
        height,
        0,
        -1,
        1,
        1,
      );
      canvasFactory.destroy(maskCanvas);

      dependencyTracker?.recordBBox(
        opIdx,
        ctx,
        0,
        width.toDouble(),
        0,
        height.toDouble(),
      );
      ctx.restore();
    }
    compose();
    dependencyTracker?.recordOperation(opIdx);
  }

  void paintImageXObject(int opIdx, Object? objId) {
    if (!contentVisible) {
      return;
    }
    // NOTE: Without a worker channel, the image data replaces the object id.
    final imgData = getObject(opIdx, objId, objId is Map ? objId : null);
    if (imgData == null) {
      warn("Dependent image isn't ready yet");
      return;
    }

    paintInlineImageXObject(opIdx, imgData);
  }

  void paintImageXObjectRepeat(
    int opIdx,
    Object? objId,
    double scaleX,
    double scaleY,
    List<double> positions,
  ) {
    if (!contentVisible) {
      return;
    }
    final imgData = getObject(opIdx, objId, objId is Map ? objId : null);
    if (imgData == null) {
      warn("Dependent image isn't ready yet");
      return;
    }

    final image = _ImageData(imgData);
    final width = image.width;
    final height = image.height;
    final map = <Map<String, Object>>[];
    for (var i = 0, ii = positions.length; i < ii; i += 2) {
      map.add(<String, Object>{
        'transform': <double>[
          scaleX,
          0,
          0,
          scaleY,
          positions[i],
          positions[i + 1],
        ],
        'x': 0,
        'y': 0,
        'w': width,
        'h': height,
      });
    }
    paintInlineImageXObjectGroup(opIdx, imgData, map);
  }

  web.HTMLCanvasElement applyTransferMapsToCanvas(
    web.CanvasRenderingContext2D ctx,
  ) {
    if (current.transferMaps != 'none') {
      ctx.filter = current.transferMaps;
      ctx.drawImage(ctx.canvas, 0, 0);
      ctx.filter = 'none';
    }
    return ctx.canvas;
  }

  (web.CanvasImageSource, CanvasAndContext?) applyTransferMapsToBitmap(
    _ImageData imgData,
  ) {
    final bitmap = imgData.bitmap!;
    if (current.transferMaps == 'none') {
      return (bitmap, null);
    }
    final width = imgData.width, height = imgData.height;
    final tmpCanvas = canvasFactory.create(width, height);
    final tmpCtx = tmpCanvas.context!;
    tmpCtx.filter = current.transferMaps;
    tmpCtx.drawImage(bitmap, 0, 0);
    tmpCtx.filter = 'none';

    return (tmpCanvas.canvas!, tmpCanvas);
  }

  void paintInlineImageXObject(int opIdx, Object imgData) {
    if (!contentVisible) {
      return;
    }
    final isElement = imgData is web.HTMLElement;
    final image = _ImageData(imgData);
    final width = isElement
        ? _imageDimension(imgData as web.CanvasImageSource, 'width')
        : image.width;
    final height = isElement
        ? _imageDimension(imgData as web.CanvasImageSource, 'height')
        : image.height;
    final ctx = this.ctx;

    save(opIdx);

    // The filter, if any, will be applied in applyTransferMapsToBitmap.
    // It must be applied to the image before rescaling else some artifacts
    // could appear.
    // The final restore will reset it to its value.
    final filter = ctx.filter;
    if (filter != 'none' && filter != '') {
      ctx.filter = 'none';
    }

    // scale the image to the unit square
    ctx.scale(1 / width, -1 / height);

    web.CanvasImageSource imgToPaint;
    CanvasAndContext? inlineImgCanvas;
    if (!isElement && image.bitmap != null) {
      final (img, canvasEntry) = applyTransferMapsToBitmap(image);
      imgToPaint = img;
      inlineImgCanvas = canvasEntry;
    } else if (isElement) {
      imgToPaint = imgData as web.CanvasImageSource;
    } else {
      final tmpCanvas = canvasFactory.create(width, height);
      _putBinaryImageData(tmpCanvas.context!, imgData);
      imgToPaint = applyTransferMapsToCanvas(tmpCanvas.context!);
      inlineImgCanvas = tmpCanvas;
    }

    final scaled = _scaleImage(imgToPaint, getCurrentTransformInverse(ctx));
    ctx.imageSmoothingEnabled = _getImageSmoothingEnabled(
      getCurrentTransform(ctx),
      image.interpolate,
    );

    final dependencyTracker = this.dependencyTracker;
    if (dependencyTracker != null) {
      dependencyTracker
          .resetBBox(opIdx)
          .recordBBox(
            opIdx,
            ctx,
            0,
            width.toDouble(),
            -height.toDouble(),
            0,
          )
          .recordDependencies(opIdx, Dependencies.imageXObject)
          .recordOperation(opIdx);
      imagesTracker?.record(ctx, width, height, dependencyTracker.clipBox);
    }

    _drawImageAtIntegerCoords(
      ctx,
      scaled.img,
      0,
      0,
      scaled.paintWidth,
      scaled.paintHeight,
      0,
      -height,
      width,
      height,
    );
    final scaledCanvas = scaled.tmpCanvas;
    if (scaledCanvas != null) {
      canvasFactory.destroy(scaledCanvas);
    }
    if (inlineImgCanvas != null) {
      canvasFactory.destroy(inlineImgCanvas);
    }
    compose();
    restore(opIdx);
  }

  void paintInlineImageXObjectGroup(
    int opIdx,
    Object imgData,
    List<Object?> map,
  ) {
    if (!contentVisible) {
      return;
    }
    final ctx = this.ctx;
    final image = _ImageData(imgData);
    web.CanvasImageSource imgToPaint;
    CanvasAndContext? inlineImgCanvas;
    final bitmap = image.bitmap;
    if (bitmap != null) {
      imgToPaint = bitmap;
    } else {
      final w = image.width;
      final h = image.height;

      final tmpCanvas = canvasFactory.create(w, h);
      _putBinaryImageData(tmpCanvas.context!, imgData);
      imgToPaint = applyTransferMapsToCanvas(tmpCanvas.context!);
      inlineImgCanvas = tmpCanvas;
    }

    dependencyTracker?.resetBBox(opIdx);

    for (final item in map) {
      final entry = item! as Map;
      ctx.save();
      transformList(ctx, _nums(entry['transform']));
      ctx.scale(1, -1);
      _drawImageAtIntegerCoords(
        ctx,
        imgToPaint,
        entry['x'] as num,
        entry['y'] as num,
        entry['w'] as num,
        entry['h'] as num,
        0,
        -1,
        1,
        1,
      );
      dependencyTracker?.recordBBox(opIdx, ctx, 0, 1, -1, 0);
      ctx.restore();
    }
    if (inlineImgCanvas != null) {
      canvasFactory.destroy(inlineImgCanvas);
    }
    dependencyTracker?.recordOperation(opIdx);
    compose();
  }

  void paintSolidColorImageMask(int opIdx) {
    if (!contentVisible) {
      return;
    }
    dependencyTracker
        ?.resetBBox(opIdx)
        .recordBBox(opIdx, ctx, 0, 1, 0, 1)
        .recordDependencies(opIdx, Dependencies.fill)
        .recordOperation(opIdx);
    ctx.fillRect(0, 0, 1, 1);
    compose();
  }

  // Marked content

  void markPoint(int opIdx, Object? tag) {
    // TODO Marked content.
  }

  void markPointProps(int opIdx, Object? tag, Object? properties) {
    // TODO Marked content.
  }

  void beginMarkedContent(int opIdx, Object? tag) {
    dependencyTracker?.beginMarkedContent(opIdx);
    markedContentStack.add(true);
  }

  void beginMarkedContentProps(int opIdx, Object? tag, Object? properties) {
    dependencyTracker?.beginMarkedContent(opIdx);
    if (tag == 'OC' || (tag is Name && tag.name == 'OC')) {
      markedContentStack.add(
        optionalContentConfig?.isVisible(
              properties is Map ? Map<String, dynamic>.from(properties) : null,
            ) ??
            true,
      );
    } else {
      markedContentStack.add(true);
    }
    contentVisible = isContentVisible();
  }

  void endMarkedContent(int opIdx) {
    dependencyTracker?.endMarkedContent(opIdx);
    if (markedContentStack.isNotEmpty) {
      markedContentStack.removeLast();
    }
    contentVisible = isContentVisible();
  }

  // Compatibility

  void beginCompat(int opIdx) {
    // TODO ignore undefined operators (should we do that anyway?)
  }

  void endCompat(int opIdx) {
    // TODO stop ignoring undefined operators
  }

  // Helper functions

  void consumePath(int opIdx, web.Path2D? path, [List<double>? clipBox]) {
    final isEmpty = current.isEmptyClip();
    final pendingClip = this.pendingClip;
    if (pendingClip != null) {
      current.updateClipFromPath();
    }
    if (pendingClip == null) {
      compose(clipBox);
    }
    final ctx = this.ctx;
    if (pendingClip != null) {
      if (!isEmpty) {
        if (path == null) {
          ctx.clip();
        } else if (pendingClip == _ClipMode.evenOdd) {
          ctx.clip(path, 'evenodd');
        } else {
          ctx.clip(path);
        }
      }
      this.pendingClip = null;
      dependencyTracker
          ?.bboxToClipBoxDropOperation(opIdx)
          .recordFutureForcedDependency('clipPath', opIdx);
    } else {
      dependencyTracker?.recordOperation(opIdx);
    }

    current.startNewPathAndClipBox(current.clipBox);
  }

  double getSinglePixelWidth() {
    var cached = _cachedGetSinglePixelWidth;
    if (cached == null) {
      final m = getCurrentTransform(ctx);
      if (m[1] == 0 && m[2] == 0) {
        // Fast path
        cached = 1 / math.min(m[0].abs(), m[3].abs());
      } else {
        final absDet = (m[0] * m[3] - m[2] * m[1]).abs();
        final normX = _hypot(m[0], m[2]);
        final normY = _hypot(m[1], m[3]);
        cached = math.max(normX, normY) / absDet;
      }
      _cachedGetSinglePixelWidth = cached;
    }
    return cached;
  }

  List<double> getScaleForStroking() {
    // A pixel has thicknessX = thicknessY = 1;
    // A transformed pixel is a parallelogram and the thicknesses
    // corresponds to the heights.
    // The goal of this function is to rescale before setting the
    // lineWidth in order to have both thicknesses greater or equal
    // to 1 after transform.
    if (_cachedScaleForStroking[0] == -1) {
      final lineWidth = current.lineWidth;
      final m = ctx.getTransform();
      final a = m.a, b = m.b, c = m.c, d = m.d;
      double scaleX, scaleY;

      if (b == 0 && c == 0) {
        // Fast path
        final normX = a.abs();
        final normY = d.abs();
        if (normX == normY) {
          if (lineWidth == 0) {
            scaleX = scaleY = 1 / normX;
          } else {
            final scaledLineWidth = normX * lineWidth;
            scaleX = scaleY = scaledLineWidth < 1 ? 1 / scaledLineWidth : 1;
          }
        } else if (lineWidth == 0) {
          scaleX = 1 / normX;
          scaleY = 1 / normY;
        } else {
          final scaledXLineWidth = normX * lineWidth;
          final scaledYLineWidth = normY * lineWidth;
          scaleX = scaledXLineWidth < 1 ? 1 / scaledXLineWidth : 1;
          scaleY = scaledYLineWidth < 1 ? 1 / scaledYLineWidth : 1;
        }
      } else {
        // A pixel (base (x, y)) is transformed by M into a parallelogram:
        //  - its area is |det(M)|;
        //  - heightY (orthogonal to Mx) has a length: |det(M)| / norm(Mx);
        //  - heightX (orthogonal to My) has a length: |det(M)| / norm(My).
        // heightX and heightY are the thicknesses of the transformed pixel
        // and they must be both greater or equal to 1.
        final absDet = (a * d - b * c).abs();
        final normX = _hypot(a, b);
        final normY = _hypot(c, d);
        if (lineWidth == 0) {
          scaleX = normY / absDet;
          scaleY = normX / absDet;
        } else {
          final baseArea = lineWidth * absDet;
          scaleX = normY > baseArea ? normY / baseArea : 1;
          scaleY = normX > baseArea ? normX / baseArea : 1;
        }
      }
      _cachedScaleForStroking[0] = scaleX;
      _cachedScaleForStroking[1] = scaleY;
    }
    return _cachedScaleForStroking;
  }

  // Rescale before stroking in order to have a final lineWidth
  // with both thicknesses greater or equal to 1.
  void rescaleAndStroke(web.Path2D path, bool saveRestore) {
    final ctx = this.ctx;
    final lineWidth = current.lineWidth;
    final scales = getScaleForStroking();
    final scaleX = scales[0], scaleY = scales[1];

    if (scaleX == scaleY) {
      ctx.lineWidth = (lineWidth == 0 ? 1 : lineWidth) * scaleX;
      ctx.stroke(path);
      return;
    }

    final dashes = ctx.getLineDash().toDart;
    if (saveRestore) {
      ctx.save();
    }

    ctx.scale(scaleX, scaleY);
    final newPath = web.Path2D();
    newPath.addPath(
      path,
      domMatrix2D(<double>[1 / scaleX, 0, 0, 1 / scaleY, 0, 0]),
    );

    // How the dashed line is rendered depends on the current transform...
    // so we added a rescale to handle too thin lines and consequently
    // the way the line is dashed will be modified.
    // If scaleX === scaleY, the dashed lines will be rendered correctly
    // else we'll have some bugs (but only with too thin lines).
    // Here we take the max... why not taking the min... or something else.
    // Anyway, as said it's buggy when scaleX !== scaleY.
    if (dashes.isNotEmpty) {
      final scale = math.max(scaleX, scaleY);
      ctx.setLineDash(
        <JSNumber>[for (final x in dashes) (x.toDartDouble / scale).toJS].toJS,
      );
      ctx.lineDashOffset /= scale;
    }

    ctx.lineWidth = lineWidth == 0 ? 1 : lineWidth;
    ctx.stroke(newPath);

    if (saveRestore) {
      ctx.restore();
    }
  }

  bool isContentVisible() {
    for (var i = markedContentStack.length - 1; i >= 0; i--) {
      if (!markedContentStack[i]) {
        return false;
      }
    }
    return true;
  }
}

FontFaceObject _fontObject(Object? fontObj) {
  if (fontObj is FontFaceObject) {
    return fontObj;
  }
  if (fontObj is Map) {
    return FontFaceObject(Map<String, dynamic>.from(fontObj));
  }
  // An error message (font loading failed in the worker): render with the
  // default font, as pdf.js does with the `undefined` font properties.
  return FontFaceObject(const <String, dynamic>{});
}

JSAny _style(Object color) {
  if (color is String) {
    return color.toJS;
  }
  if (color is CanvasStyleValue) {
    return color.value;
  }
  throw ArgumentError.value(color, 'color');
}

/// Converts the `TR` entry of `setGState` (a list of `Uint8List`, `null`
/// meaning the identity) to the tables of `FilterFactory.addFilter`.
List<List<int>>? _transferMaps(Object? value) {
  if (value is! List || value.isEmpty) {
    return null;
  }
  final identity = List<int>.generate(256, (i) => i);
  return <List<int>>[
    for (final map in value) map is List ? map.cast<int>() : identity,
  ];
}

web.Path2D? _path(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is List) {
    return makePathFromDrawOPS(value.cast<num>());
  }
  return value as web.Path2D;
}

int _imageDimension(web.CanvasImageSource img, String name) {
  final value = img.getProperty<JSNumber?>(name.toJS);
  return value?.toDartInt ?? 0;
}

double _num(Object? value) => (value! as num).toDouble();

int _int(Object? value) => (value! as num).toInt();

List<double> _nums(Object? value) =>
    <double>[for (final v in value! as List) (v as num).toDouble()];

List<double>? _numsOrNull(Object? value) => value is List ? _nums(value) : null;

/// `Math.round`, with the non-finite values mapped to 0.
int _round(num value) => value.isFinite ? (value + 0.5).floor() : 0;

int _floor(num value) => value.isFinite ? value.floor() : 0;

int _ceil(num value) => value.isFinite ? value.ceil() : 0;

int _orOne(int value) => value == 0 ? 1 : value;

double _hypot(double x, double y) => math.sqrt(x * x + y * y);

/// Formats a font size like JavaScript does (no trailing `.0`).
String _cssNumber(double value) =>
    value == value.truncateToDouble() ? '${value.toInt()}' : '$value';
