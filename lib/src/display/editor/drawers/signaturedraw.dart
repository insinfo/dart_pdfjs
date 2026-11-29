// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/drawers/signaturedraw.js`.
///
/// The image processing (contours extraction, Douglas-Peucker, bilateral
/// filter, threshold guessing) and [SignatureExtractor.processDrawnLines] are
/// pure Dart; rasterizing an image or a text uses an `OffscreenCanvas` and the
/// signature (de)compression uses the browser `CompressionStream` API, hence
/// this library requires a browser.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../../shared/util.dart';
import 'contour.dart';
import 'inkdraw.dart';
import 'outline.dart';

const int _baseHeaderLength = 8;
const int _pointsPropertiesNumber = 3;

/// A drawn (or extracted) curve: the points `[x0, y0, x1, y1, ...]` (upstream
/// `{ points }`).
class SignatureCurve {
  final List<double> points;

  const SignatureCurve(this.points);
}

/// The lines given to [SignatureExtractor.processDrawnLines] (upstream
/// `{ curves, thickness, width, height }`): the curves are in a
/// `width x height` coordinate system.
class SignatureLines {
  final List<SignatureCurve> curves;

  /// The thickness of the drawn lines (`null` for contours).
  final double? thickness;

  final double width;

  final double height;

  const SignatureLines({
    required this.curves,
    this.thickness,
    required this.width,
    required this.height,
  });
}

/// The result of [SignatureExtractor.processDrawnLines] (upstream
/// `{ outline, newCurves, areContours, thickness, width, height }`).
class SignatureOutlineData {
  /// The outline: a [ContourDrawOutline] when [areContours] is true, an
  /// [InkDrawOutline] otherwise.
  final InkDrawOutline outline;

  /// The (possibly smoothed) curves, in the `width x height` coordinate
  /// system.
  final List<List<double>> newCurves;

  final bool areContours;

  final double thickness;

  final double width;

  final double height;

  const SignatureOutlineData({
    required this.outline,
    required this.newCurves,
    required this.areContours,
    required this.thickness,
    required this.width,
    required this.height,
  });
}

/// The font used by [SignatureExtractor.extractContoursFromText] (upstream
/// `{ fontFamily, fontStyle, fontWeight }`).
class SignatureFontInfo {
  final String fontFamily;

  final String fontStyle;

  final String fontWeight;

  const SignatureFontInfo({
    required this.fontFamily,
    this.fontStyle = 'normal',
    this.fontWeight = 'normal',
  });
}

/// The data given to [SignatureExtractor.compressSignature] and returned by
/// [SignatureExtractor.decompressSignature] (upstream
/// `{ outlines, areContours, thickness, width, height }`).
///
/// The coordinates are supposed to be positive integers.
class SignatureCompressionData {
  final List<List<double>> outlines;

  final bool areContours;

  final double thickness;

  final double width;

  final double height;

  const SignatureCompressionData({
    required this.outlines,
    required this.areContours,
    required this.thickness,
    required this.width,
    required this.height,
  });
}

/// A contour found by the Suzuki's algorithm.
class _Contour {
  final bool isHole;
  final List<double> points;
  final int id;
  int parent;

  _Contour({
    required this.isHole,
    required this.points,
    required this.id,
    required this.parent,
  });
}

/// Basic text editor in order to create a Signature annotation.
abstract final class SignatureExtractor {
  static const int _maxDim = 512;
  static const double _sigmaSFactor = 0.02;
  static const double _sigmaR = 25;
  static const int _kernelSize = 16;

  static int _neighborIndexToId(int i0, int j0, int i, int j) {
    /*
      The idea is to map the neighbors of a pixel into a unique id.
        3 2 1
        4 X 0
        5 6 7
    */

    i -= i0;
    j -= j0;

    if (i == 0) {
      return j > 0 ? 0 : 4;
    }

    if (i == 1) {
      return j + 6;
    }

    return 2 - j;
  }

  static final Int32List _neighborIdToIndex = Int32List.fromList([
    0, 1, -1, 1, -1, 0, -1, -1, 0, -1, 1, -1, 1, 0, 1, 1, //
  ]);

  static int _clockwiseNonZero(
    Int32List buf,
    int width,
    int i0,
    int j0,
    int i,
    int j,
    int offset,
  ) {
    final id = _neighborIndexToId(i0, j0, i, j);
    for (var k = 0; k < 8; k++) {
      final kk = (-k + id - offset + 16) % 8;
      final shiftI = _neighborIdToIndex[2 * kk];
      final shiftJ = _neighborIdToIndex[2 * kk + 1];
      if (buf[(i0 + shiftI) * width + (j0 + shiftJ)] != 0) {
        return kk;
      }
    }
    return -1;
  }

  static int _counterClockwiseNonZero(
    Int32List buf,
    int width,
    int i0,
    int j0,
    int i,
    int j,
    int offset,
  ) {
    final id = _neighborIndexToId(i0, j0, i, j);
    for (var k = 0; k < 8; k++) {
      final kk = (k + id + offset + 16) % 8;
      final shiftI = _neighborIdToIndex[2 * kk];
      final shiftJ = _neighborIdToIndex[2 * kk + 1];
      if (buf[(i0 + shiftI) * width + (j0 + shiftJ)] != 0) {
        return kk;
      }
    }
    return -1;
  }

  /// Find the contours of the pixels darker than [threshold] in the gray
  /// image [buf] (`width x height`).
  static List<SignatureCurve> findContours(
    List<int> buf,
    int width,
    int height,
    int threshold,
  ) =>
      [
        for (final c in _findContours(buf, width, height, threshold))
          SignatureCurve(c.points)
      ];

  static List<_Contour> _findContours(
    List<int> buf,
    int width,
    int height,
    int threshold,
  ) {
    // Based on the Suzuki's algorithm:
    //  https://web.archive.org/web/20231213161741/https://www.nevis.columbia.edu/~vgenty/public/suzuki_et_al.pdf

    final n = buf.length;
    final types = Int32List(n);
    for (var i = 0; i < n; i++) {
      types[i] = buf[i] <= threshold ? 1 : 0;
    }

    for (var i = 1; i < height - 1; i++) {
      types[i * width] = types[i * width + width - 1] = 0;
    }
    for (var i = 0; i < width; i++) {
      types[i] = types[width * height - 1 - i] = 0;
    }

    var nbd = 1;
    int lnbd;
    final contours = <_Contour>[];

    for (var i = 1; i < height - 1; i++) {
      lnbd = 1;
      for (var j = 1; j < width - 1; j++) {
        final ij = i * width + j;
        final pix = types[ij];
        if (pix == 0) {
          continue;
        }

        var i2 = i;
        var j2 = j;

        if (pix == 1 && types[ij - 1] == 0) {
          // Outer border.
          nbd += 1;
          j2 -= 1;
        } else if (pix >= 1 && types[ij + 1] == 0) {
          // Hole border.
          nbd += 1;
          j2 += 1;
          if (pix > 1) {
            lnbd = pix;
          }
        } else {
          if (pix != 1) {
            lnbd = pix.abs();
          }
          continue;
        }

        final points = <double>[j.toDouble(), i.toDouble()];
        final isHole = j2 == j + 1;
        final contour = _Contour(
          isHole: isHole,
          points: points,
          id: nbd,
          parent: 0,
        );
        contours.add(contour);

        _Contour? contour0;
        for (final c in contours) {
          if (c.id == lnbd) {
            contour0 = c;
            break;
          }
        }

        if (contour0 == null) {
          contour.parent = isHole ? lnbd : 0;
        } else if (contour0.isHole) {
          contour.parent = isHole ? contour0.parent : lnbd;
        } else {
          contour.parent = isHole ? lnbd : contour0.parent;
        }

        final k = _clockwiseNonZero(types, width, i, j, i2, j2, 0);
        if (k == -1) {
          types[ij] = -nbd;
          if (types[ij] != 1) {
            lnbd = types[ij].abs();
          }
          continue;
        }

        var shiftI = _neighborIdToIndex[2 * k];
        var shiftJ = _neighborIdToIndex[2 * k + 1];
        final i1 = i + shiftI;
        final j1 = j + shiftJ;
        i2 = i1;
        j2 = j1;
        var i3 = i;
        var j3 = j;

        while (true) {
          final kk = _counterClockwiseNonZero(types, width, i3, j3, i2, j2, 1);
          shiftI = _neighborIdToIndex[2 * kk];
          shiftJ = _neighborIdToIndex[2 * kk + 1];
          final i4 = i3 + shiftI;
          final j4 = j3 + shiftJ;
          points.addAll([j4.toDouble(), i4.toDouble()]);
          final ij3 = i3 * width + j3;
          if (types[ij3 + 1] == 0) {
            types[ij3] = -nbd;
          } else if (types[ij3] == 1) {
            types[ij3] = nbd;
          }

          if (i4 == i && j4 == j && i3 == i1 && j3 == j1) {
            if (types[ij] != 1) {
              lnbd = types[ij].abs();
            }
            break;
          } else {
            i2 = i3;
            j2 = j3;
            i3 = i4;
            j3 = j4;
          }
        }
      }
    }
    return contours;
  }

  static void _douglasPeuckerHelper(
    List<double> points,
    int start,
    int end,
    List<double> output,
  ) {
    // Based on the Douglas-Peucker algorithm:
    //  https://en.wikipedia.org/wiki/Ramer%E2%80%93Douglas%E2%80%93Peucker_algorithm
    if (end - start <= 4) {
      for (var i = start; i < end - 2; i += 2) {
        output.addAll([points[i], points[i + 1]]);
      }
      return;
    }

    final ax = points[start];
    final ay = points[start + 1];
    final abx = points[end - 4] - ax;
    final aby = points[end - 3] - ay;
    final dist = math.sqrt(abx * abx + aby * aby);
    final nabx = abx / dist;
    final naby = aby / dist;
    final aa = nabx * ay - naby * ax;

    // Guessing the epsilon value.
    // See "A novel framework for making dominant point detection methods
    // non-parametric".
    final m = aby / abx;
    final invS = 1 / dist;
    final phi = math.atan(m);
    final cosPhi = math.cos(phi);
    final sinPhi = math.sin(phi);
    final tmax = invS * (cosPhi.abs() + sinPhi.abs());
    final poly = invS * (1 - tmax + tmax * tmax);
    final partialPhi = math.max(
      math.atan((sinPhi + cosPhi).abs() * poly),
      math.atan((sinPhi - cosPhi).abs() * poly),
    );

    var dmax = 0.0;
    var index = start;
    for (var i = start + 2; i < end - 2; i += 2) {
      final d = (aa - nabx * points[i + 1] + naby * points[i]).abs();
      if (d > dmax) {
        index = i;
        dmax = d;
      }
    }

    final threshold = dist * partialPhi;
    if (dmax > threshold * threshold) {
      _douglasPeuckerHelper(points, start, index + 2, output);
      _douglasPeuckerHelper(points, index, end, output);
    } else {
      output.addAll([ax, ay]);
    }
  }

  /// Simplify the polyline [points] (Douglas-Peucker); returns `null` when
  /// the result has at most two points.
  static List<double>? douglasPeucker(List<double> points) {
    final output = <double>[];
    final len = points.length;
    _douglasPeuckerHelper(points, 0, len, output);
    output.addAll([points[len - 2], points[len - 1]]);
    return output.length <= 4 ? null : output;
  }

  /// Apply a bilateral filter on the gray image [buf]; returns the filtered
  /// image and its histogram.
  static (Uint8List, Uint32List) bilateralFilter(
    List<int> buf,
    int width,
    int height,
    double sigmaS,
    double sigmaR,
    int kernelSize,
  ) {
    // The bilateral filter is a nonlinear filter that does spatial averaging.
    // Its main interest is to preserve edges while removing noise.
    // See https://en.wikipedia.org/wiki/Bilateral_filter for more details.
    // sigmaS is the standard deviation of the spatial gaussian.
    // sigmaR is the standard deviation of the range (in term of pixel
    // intensity) gaussian.

    // Create a gaussian kernel
    final kernel = Float32List(kernelSize * kernelSize);
    final sigmaS2 = -2 * sigmaS * sigmaS;
    final halfSize = kernelSize >> 1;

    for (var i = 0; i < kernelSize; i++) {
      final x = (i - halfSize) * (i - halfSize);
      for (var j = 0; j < kernelSize; j++) {
        kernel[i * kernelSize + j] =
            math.exp((x + (j - halfSize) * (j - halfSize)) / sigmaS2);
      }
    }

    // Create the range values to be used with the distance between pixels.
    // It's a way faster with a lookup table than computing the exponential.
    final rangeValues = Float32List(256);
    final sigmaR2 = -2 * sigmaR * sigmaR;
    for (var i = 0; i < 256; i++) {
      rangeValues[i] = math.exp((i * i) / sigmaR2);
    }

    final n = buf.length;
    final out = Uint8List(n);

    // We compute the histogram here instead of doing it later: it's slightly
    // faster.
    final histogram = Uint32List(256);
    for (var i = 0; i < height; i++) {
      for (var j = 0; j < width; j++) {
        final ij = i * width + j;
        final center = buf[ij];
        var sum = 0.0;
        var norm = 0.0;

        for (var k = 0; k < kernelSize; k++) {
          final y = i + k - halfSize;
          if (y < 0 || y >= height) {
            continue;
          }
          for (var l = 0; l < kernelSize; l++) {
            final x = j + l - halfSize;
            if (x < 0 || x >= width) {
              continue;
            }
            final neighbour = buf[y * width + x];
            final w = kernel[k * kernelSize + l] *
                rangeValues[(neighbour - center).abs()];
            sum += neighbour * w;
            norm += w;
          }
        }

        // `Math.round` rounds half-way cases towards +∞.
        final pix = out[ij] = (sum / norm + 0.5).floor();
        histogram[pix]++;
      }
    }

    return (out, histogram);
  }

  /// The histogram of the gray image [buf].
  static Uint32List getHistogram(List<int> buf) {
    final histogram = Uint32List(256);
    for (final g in buf) {
      histogram[g]++;
    }
    return histogram;
  }

  /// Convert a RGBA buffer containing a grayscale image into a gray buffer
  /// with a normalized contrast.
  static Uint8ClampedList toUint8(List<int> buf) {
    // We have a RGBA buffer, containing a grayscale image.
    // We want to convert it into a basic G buffer.
    // Also, we want to normalize the values between 0 and 255 in order to
    // increase the contrast.
    final n = buf.length;
    final out = Uint8ClampedList(n >> 2);
    var max = double.negativeInfinity;
    var min = double.infinity;
    for (var i = 0, ii = out.length; i < ii; i++) {
      final pix = out[i] = buf[i << 2];
      max = math.max(max, pix.toDouble());
      min = math.min(min, pix.toDouble());
    }
    final ratio = 255 / (max - min);
    for (var i = 0, ii = out.length; i < ii; i++) {
      out[i] = _toClampedByte((out[i] - min) * ratio);
    }

    return out;
  }

  /// The conversion done when a number is stored in an `Uint8ClampedArray`
  /// (clamping and rounding half to even).
  static int _toClampedByte(double v) {
    if (v.isNaN || v <= 0) {
      return 0;
    }
    if (v >= 255) {
      return 255;
    }
    final f = v.floor();
    final diff = v - f;
    if (diff > 0.5) {
      return f + 1;
    }
    if (diff < 0.5) {
      return f;
    }
    return f.isEven ? f : f + 1;
  }

  /// Guess the threshold separating the background from the foreground.
  static int guessThreshold(List<int> histogram) {
    // We want to find the threshold that will separate the background from the
    // foreground.
    // We could have used Otsu's method, but unfortunately it doesn't work well
    // when the background has too much shade of greys.
    // So the idea is to find a maximum in the black part of the histogram and
    // figure out the value which will be the first one of the white part.

    int i;
    var bigM = double.negativeInfinity;
    var bigL = double.negativeInfinity;
    final min = histogram.indexWhere((v) => v != 0);
    if (min == -1) {
      // An empty histogram: upstream ends up returning -2.
      return -2;
    }
    var pos = min;
    var spos = min;
    for (i = min; i < 256; i++) {
      final v = histogram[i];
      if (v > bigM) {
        if (i - pos > bigL) {
          bigL = (i - pos).toDouble();
          spos = i - 1;
        }
        bigM = v.toDouble();
        pos = i;
      }
    }
    for (i = spos - 1; i >= 0; i--) {
      if (histogram[i] > histogram[i + 1]) {
        break;
      }
    }

    return i;
  }

  static double _log2(double x) {
    final r = math.log(x) / math.ln2;
    final rounded = r.roundToDouble();
    return math.pow(2, rounded) == x ? rounded : r;
  }

  // `Math.round` rounds half-way cases towards +∞.
  static int _jsRound(double x) => (x + 0.5).floor();

  static web.OffscreenCanvasRenderingContext2D _get2DContext(
    web.OffscreenCanvas canvas, [
    Map<String, Object?>? options,
  ]) =>
      canvas.getContext('2d', options?.jsify())
          as web.OffscreenCanvasRenderingContext2D;

  /// `bitmap.width` / `bitmap.height` of any canvas image source
  /// (`ImageBitmap`, `HTMLImageElement` for SVG files, canvases, ...).
  static int _sourceSize(web.CanvasImageSource source, String name) =>
      source.getProperty<JSNumber>(name.toJS).toDartInt;

  static (Uint8ClampedList, int, int) _getGrayPixels(
    web.CanvasImageSource image,
  ) {
    final originalBitmap = image;
    web.CanvasImageSource bitmap = image;
    final width = _sourceSize(bitmap, 'width'),
        height = _sourceSize(bitmap, 'height');
    const maxDim = _maxDim;
    var newWidth = width;
    var newHeight = height;

    if (width > maxDim || height > maxDim) {
      var prevWidth = width;
      var prevHeight = height;

      var steps = _log2(math.max(width, height) / maxDim);
      final isteps = steps.floorToDouble();
      steps = steps == isteps ? isteps - 1 : isteps;
      for (var i = 0; i < steps; i++) {
        newWidth = (prevWidth / 2).ceil();
        newHeight = (prevHeight / 2).ceil();

        final offscreen = web.OffscreenCanvas(newWidth, newHeight);
        final ctx = _get2DContext(offscreen);
        ctx.drawImage(
          bitmap,
          0,
          0,
          prevWidth,
          prevHeight,
          0,
          0,
          newWidth,
          newHeight,
        );
        prevWidth = newWidth;
        prevHeight = newHeight;

        // Release the resources associated with the bitmap.
        if (!identical(bitmap, originalBitmap)) {
          (bitmap as web.ImageBitmap).close();
        }
        bitmap = offscreen.transferToImageBitmap();
      }

      final ratio = math.min(maxDim / newWidth, maxDim / newHeight);
      newWidth = _jsRound(newWidth * ratio);
      newHeight = _jsRound(newHeight * ratio);
    }
    final offscreen = web.OffscreenCanvas(newWidth, newHeight);
    final ctx = _get2DContext(offscreen, {'willReadFrequently': true});
    ctx.fillStyle = 'white'.toJS;
    ctx.fillRect(0, 0, newWidth, newHeight);
    ctx.filter = 'grayscale(1)';
    ctx.drawImage(
      bitmap,
      0,
      0,
      _sourceSize(bitmap, 'width'),
      _sourceSize(bitmap, 'height'),
      0,
      0,
      newWidth,
      newHeight,
    );
    final grayImage = ctx.getImageData(0, 0, newWidth, newHeight).data.toDart;
    final uint8Buf = toUint8(grayImage);

    return (uint8Buf, newWidth, newHeight);
  }

  static double _orIfFalsy(double value, double fallback) =>
      value == 0 || value.isNaN ? fallback : value;

  /// Rasterize [text] with the given font and extract its contours.
  static SignatureOutlineData? extractContoursFromText(
    String text,
    SignatureFontInfo fontInfo,
    double pageWidth,
    double pageHeight,
    int rotation,
    double innerMargin,
  ) {
    var canvas = web.OffscreenCanvas(1, 1);
    var ctx = _get2DContext(canvas, {'alpha': false});
    const fontSize = 200;
    final font = '${fontInfo.fontStyle} ${fontInfo.fontWeight} '
        '${fontSize}px ${fontInfo.fontFamily}';
    ctx.font = font;
    final metrics = ctx.measureText(text);

    // We rescale the canvas to make "sure" the text fits.
    const scale = 1.5;
    final canvasWidth = (math.max(
              _orIfFalsy(
                metrics.actualBoundingBoxLeft.abs() +
                    metrics.actualBoundingBoxRight.abs(),
                0,
              ),
              metrics.width,
            ) *
            scale)
        .ceil();
    final canvasHeight = (math.max(
              _orIfFalsy(
                metrics.actualBoundingBoxAscent.abs() +
                    metrics.actualBoundingBoxDescent.abs(),
                fontSize.toDouble(),
              ),
              _orIfFalsy(
                metrics.fontBoundingBoxAscent.abs() +
                    metrics.fontBoundingBoxDescent.abs(),
                fontSize.toDouble(),
              ),
            ) *
            scale)
        .ceil();
    canvas = web.OffscreenCanvas(canvasWidth, canvasHeight);
    ctx = _get2DContext(canvas, {'alpha': true, 'willReadFrequently': true});
    ctx.font = font;
    ctx.filter = 'grayscale(1)';
    ctx.fillStyle = 'white'.toJS;
    ctx.fillRect(0, 0, canvasWidth, canvasHeight);
    ctx.fillStyle = 'black'.toJS;
    ctx.fillText(
      text,
      (canvasWidth * (scale - 1)) / 2,
      (canvasHeight * (3 - scale)) / 2,
    );

    final uint8Buf = toUint8(
      ctx.getImageData(0, 0, canvasWidth, canvasHeight).data.toDart,
    );
    final histogram = getHistogram(uint8Buf);
    final threshold = guessThreshold(histogram);

    final contourList =
        findContours(uint8Buf, canvasWidth, canvasHeight, threshold);

    return processDrawnLines(
      lines: SignatureLines(
        curves: contourList,
        width: canvasWidth.toDouble(),
        height: canvasHeight.toDouble(),
      ),
      pageWidth: pageWidth,
      pageHeight: pageHeight,
      rotation: rotation,
      innerMargin: innerMargin,
      mustSmooth: true,
      areContours: true,
    );
  }

  /// Extract the contours of the signature contained in [bitmap].
  static SignatureOutlineData? process(
    web.CanvasImageSource bitmap,
    double pageWidth,
    double pageHeight,
    int rotation,
    double innerMargin,
  ) {
    final (uint8Buf, width, height) = _getGrayPixels(bitmap);
    final (buffer, histogram) = bilateralFilter(
      uint8Buf,
      width,
      height,
      math.sqrt(width * width + height * height) * _sigmaSFactor,
      _sigmaR,
      _kernelSize,
    );

    final threshold = guessThreshold(histogram);
    final contourList = findContours(buffer, width, height, threshold);

    return processDrawnLines(
      lines: SignatureLines(
        curves: contourList,
        width: width.toDouble(),
        height: height.toDouble(),
      ),
      pageWidth: pageWidth,
      pageHeight: pageHeight,
      rotation: rotation,
      innerMargin: innerMargin,
      mustSmooth: true,
      areContours: true,
    );
  }

  /// Build the outline of the given [lines]; returns `null` when there's
  /// nothing to draw.
  static SignatureOutlineData? processDrawnLines({
    required SignatureLines lines,
    required double pageWidth,
    required double pageHeight,
    required int rotation,
    required double innerMargin,
    required bool mustSmooth,
    required bool areContours,
  }) {
    if (rotation % 180 != 0) {
      final tmp = pageWidth;
      pageWidth = pageHeight;
      pageHeight = tmp;
    }

    final curves = lines.curves, width = lines.width, height = lines.height;
    final thickness = lines.thickness ?? 0;
    final linesAndPoints = <InkDrawLine>[];
    final ratio = math.min(pageWidth / width, pageHeight / height);
    final xScale = ratio / pageWidth;
    final yScale = ratio / pageHeight;
    final newCurves = <List<double>>[];

    for (final SignatureCurve(:points) in curves) {
      final reducedPoints = mustSmooth ? douglasPeucker(points) : points;
      if (reducedPoints == null) {
        continue;
      }
      newCurves.add(reducedPoints);

      final len = reducedPoints.length;
      final newPoints = Float32List(len);
      final line = Float32List(3 * (len == 2 ? 2 : len - 2));
      linesAndPoints.add(InkDrawLine(line, newPoints));

      const nan = double.nan;
      if (len == 2) {
        newPoints[0] = reducedPoints[0] * xScale;
        newPoints[1] = reducedPoints[1] * yScale;
        line.setAll(0, [nan, nan, nan, nan, newPoints[0], newPoints[1]]);
        continue;
      }

      var x1 = reducedPoints[0] * xScale;
      var y1 = reducedPoints[1] * yScale;
      var x2 = reducedPoints[2] * xScale;
      var y2 = reducedPoints[3] * yScale;
      newPoints.setAll(0, [x1, y1, x2, y2]);

      line.setAll(0, [nan, nan, nan, nan, x1, y1]);
      for (var i = 4; i < len; i += 2) {
        final x = reducedPoints[i] * xScale;
        final y = reducedPoints[i + 1] * yScale;
        newPoints[i] = x;
        newPoints[i + 1] = y;
        line.setAll(
          (i - 2) * 3,
          Outline.createBezierPoints(x1, y1, x2, y2, x, y),
        );
        x1 = x2;
        y1 = y2;
        x2 = x;
        y2 = y;
      }
    }

    if (linesAndPoints.isEmpty) {
      return null;
    }

    final outline = areContours ? ContourDrawOutline() : InkDrawOutline();

    outline.build(
      linesAndPoints,
      pageWidth,
      pageHeight,
      1,
      rotation,
      areContours ? 0 : thickness,
      innerMargin,
    );

    return SignatureOutlineData(
      outline: outline,
      newCurves: newCurves,
      areContours: areContours,
      thickness: thickness,
      width: width,
      height: height,
    );
  }

  /// JavaScript's `ToInt32`-like truncation used when storing a number in an
  /// integer typed array (`NaN` and infinities become 0).
  static int _toInt(num value) => value.isFinite ? value.truncate() : 0;

  /// Build the uncompressed binary representation of a signature (the
  /// header followed by the coordinate differences).
  static List<Uint8List> _encodeSignature(SignatureCompressionData data) {
    final outlines = data.outlines;
    // We create a single array containing all the outlines.
    // The format is the following:
    // - 4 bytes: data length.
    // - 4 bytes: version.
    // - 4 bytes: width.
    // - 4 bytes: height.
    // - 4 bytes: 0 if it's a contour, 1 if it's an ink.
    // - 4 bytes: thickness.
    // - 4 bytes: number of drawings.
    // - 4 bytes: size of the buffer containing the diff of the coordinates.
    // - 4 bytes: number of points in the first drawing.
    // - 4 bytes: x coordinate of the first point.
    // - 4 bytes: y coordinate of the first point.
    // - 4 bytes: number of points in the second drawing.
    // - 4 bytes: x coordinate of the first point.
    // - 4 bytes: y coordinate of the first point.
    // - ...
    // - The buffer containing the diff of the coordinates.

    // The coordinates are supposed to be positive integers.

    // We also compute the min and max difference between two points.
    // This will help us to determine the type of the buffer (Int8, Int16 or
    // Int32) in order to minimize the amount of data we have.
    var minDiff = double.infinity;
    var maxDiff = double.negativeInfinity;
    var outlinesLength = 0;
    for (final points in outlines) {
      outlinesLength += points.length;
      for (var i = 2, ii = points.length; i < ii; i++) {
        final dx = points[i] - points[i - 2];
        minDiff = math.min(minDiff, dx);
        maxDiff = math.max(maxDiff, dx);
      }
    }

    int bytesPerElement;
    if (minDiff >= -128 && maxDiff <= 127) {
      bytesPerElement = Int8List.bytesPerElement;
    } else if (minDiff >= -32768 && maxDiff <= 32767) {
      bytesPerElement = Int16List.bytesPerElement;
    } else {
      bytesPerElement = Int32List.bytesPerElement;
    }

    final len = outlines.length;
    final headerLength = _baseHeaderLength + _pointsPropertiesNumber * len;
    final header = Uint32List(headerLength);

    var offset = 0;
    header[offset++] = headerLength * Uint32List.bytesPerElement +
        (outlinesLength - 2 * len) * bytesPerElement;
    header[offset++] = 0; // Version.
    header[offset++] = _toInt(data.width);
    header[offset++] = _toInt(data.height);
    header[offset++] = data.areContours ? 0 : 1;
    header[offset++] =
        data.thickness.isFinite ? math.max(0, data.thickness.floor()) : 0;
    header[offset++] = len;
    header[offset++] = bytesPerElement;
    for (final points in outlines) {
      header[offset++] = points.length - 2;
      header[offset++] = _toInt(points[0]);
      header[offset++] = _toInt(points[1]);
    }

    final chunks = <Uint8List>[header.buffer.asUint8List()];
    for (final points in outlines) {
      final count = points.length - 2;
      final List<int> diffs = switch (bytesPerElement) {
        Int8List.bytesPerElement => Int8List(count),
        Int16List.bytesPerElement => Int16List(count),
        _ => Int32List(count),
      };
      for (var i = 2, ii = points.length; i < ii; i++) {
        diffs[i - 2] = _toInt(points[i] - points[i - 2]);
      }
      chunks.add((diffs as TypedData).buffer.asUint8List());
    }
    return chunks;
  }

  /// Decode the uncompressed binary representation of a signature.
  static SignatureCompressionData _decodeSignature(Uint8List data) {
    // We take a bit too much data for the header but it's fine.
    final header = Uint32List.view(data.buffer, 0, data.length >> 2);
    final version = header[1];
    if (version != 0) {
      throw FormatException('Invalid version: $version');
    }
    final width = header[2];
    final height = header[3];
    final areContours = header[4] == 0;
    final thickness = header[5];
    final numberOfDrawings = header[6];
    final bufferType = header[7];
    final outlines = <List<double>>[];
    final diffsOffset =
        (_baseHeaderLength + _pointsPropertiesNumber * numberOfDrawings) *
            Uint32List.bytesPerElement;
    final List<int> diffs;

    switch (bufferType) {
      case Int8List.bytesPerElement:
        diffs = Int8List.view(data.buffer, diffsOffset);
      case Int16List.bytesPerElement:
        diffs = Int16List.view(
          data.buffer,
          diffsOffset,
          (data.lengthInBytes - diffsOffset) ~/ Int16List.bytesPerElement,
        );
      case Int32List.bytesPerElement:
        diffs = Int32List.view(
          data.buffer,
          diffsOffset,
          (data.lengthInBytes - diffsOffset) ~/ Int32List.bytesPerElement,
        );
      default:
        throw FormatException('Invalid buffer type: $bufferType');
    }

    var offset = 0;
    for (var i = 0; i < numberOfDrawings; i++) {
      final len = header[_pointsPropertiesNumber * i + _baseHeaderLength];
      final points = Float32List(len + 2);
      outlines.add(points);

      for (var j = 0; j < _pointsPropertiesNumber - 1; j++) {
        points[j] =
            header[_pointsPropertiesNumber * i + _baseHeaderLength + j + 1]
                .toDouble();
      }
      for (var j = 0; j < len; j++) {
        points[j + 2] = points[j] + diffs[offset++];
      }
    }

    return SignatureCompressionData(
      areContours: areContours,
      thickness: thickness.toDouble(),
      outlines: outlines,
      width: width.toDouble(),
      height: height.toDouble(),
    );
  }

  /// Compress a signature (deflate-raw) and encode it in base64.
  static Future<String> compressSignature(
    SignatureCompressionData data,
  ) async {
    final chunks = _encodeSignature(data);

    final cs = web.CompressionStream('deflate-raw');
    final writer = cs.writable.getWriter();
    await writer.ready.toDart;

    // The writes aren't awaited: they resolve once the readable side is
    // consumed (below).
    for (final chunk in chunks) {
      unawaited(writer.write(chunk.toJS).toDart);
    }
    unawaited(writer.close().toDart);

    final buffer = await web.Response(cs.readable).arrayBuffer().toDart;
    return base64Encode(buffer.toDart.asUint8List());
  }

  /// Decode a signature produced by [compressSignature]; returns `null` (and
  /// warns) when the data is invalid.
  static Future<SignatureCompressionData?> decompressSignature(
    String signatureData,
  ) async {
    try {
      final bytes = base64Decode(signatureData);
      final ds = web.DecompressionStream('deflate-raw');
      final writer = ds.writable.getWriter();
      await writer.ready.toDart;

      // We can't await writer.write() because it'll block until the reader
      // starts which happens few lines below.
      unawaited(
        writer.write(bytes.toJS).toDart.then((_) async {
          await writer.ready.toDart;
          await writer.close().toDart;
        }).catchError((Object _) {}),
      );

      final buffer = await web.Response(ds.readable).arrayBuffer().toDart;
      final decompressed = buffer.toDart.asUint8List();
      // Upstream allocates the declared length (the first 4 bytes) and copies
      // the decompressed chunks into it.
      final declaredLength =
          ByteData.sublistView(decompressed, 0, 4).getUint32(0, Endian.host);
      if (decompressed.length > declaredLength) {
        throw RangeError('offset is out of bounds');
      }
      final data = Uint8List(declaredLength)..setAll(0, decompressed);
      return _decodeSignature(data);
    } catch (e) {
      warn('decompressSignature: $e');
      return null;
    }
  }
}
