import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/annotation.dart';
import 'package:dart_pdfjs/src/core/jpeg_decoder.dart';
import 'package:dart_pdfjs/src/core/jpeg_encoder.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:test/test.dart';

Uint8List _gradient(int width, int height) {
  final rgb = Uint8List(width * height * 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 3;
      rgb[i] = (255 * x / math.max(1, width - 1)).round();
      rgb[i + 1] = (255 * y / math.max(1, height - 1)).round();
      rgb[i + 2] = 128;
    }
  }
  return rgb;
}

/// The mean absolute error per channel between two RGB buffers.
double _meanError(Uint8List a, Uint8List b) {
  var sum = 0;
  for (var i = 0; i < a.length; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / a.length;
}

void main() {
  group('encodeJpeg', () {
    for (final (width, height) in [(1, 1), (8, 8), (13, 7), (64, 33)]) {
      test('round-trips a ${width}x$height gradient', () {
        final rgb = _gradient(width, height);
        final jpeg = encodeJpeg(rgb, width, height);
        expect(jpeg.sublist(0, 2), [0xff, 0xd8]); // SOI
        expect(jpeg.sublist(jpeg.length - 2), [0xff, 0xd9]); // EOI
        final image = JpegDecoder.decode(jpeg);
        expect(image.width, width);
        expect(image.height, height);
        expect(image.format, JpegPixelFormat.rgb);
        expect(_meanError(image.pixels, rgb), lessThan(2));
      });
    }

    test('encodes high-contrast patterns (stuffing, long AC runs)', () {
      const width = 32, height = 32;
      final rgb = Uint8List(width * height * 3);
      final random = math.Random(42);
      for (var i = 0; i < width * height; i++) {
        final value = (i ~/ width + i % width).isEven ? 255 : 0;
        rgb[i * 3] = value;
        rgb[i * 3 + 1] = random.nextInt(256);
        rgb[i * 3 + 2] = 255 - value;
      }
      final image = JpegDecoder.decode(encodeJpeg(rgb, width, height));
      expect(_meanError(image.pixels, rgb), lessThan(6));
    });

    test('compresses smaller with a lower quality', () {
      final rgb = _gradient(64, 64);
      final best = encodeJpeg(rgb, 64, 64);
      final low = encodeJpeg(rgb, 64, 64, quality: 30);
      expect(low.length, lessThan(best.length));
      expect(best.length, lessThan(rgb.length));
    });

    test('rejects invalid input', () {
      expect(() => encodeJpeg(Uint8List(3), 0, 1), throwsArgumentError);
      expect(() => encodeJpeg(Uint8List(3), 2, 2), throwsArgumentError);
    });
  });

  group('StampAnnotation.createImage', () {
    test('stores the bitmap as a DCTDecode image with an alpha SMask',
        () async {
      const width = 10, height = 6;
      final rgba = Uint8List(width * height * 4);
      for (var i = 0; i < width * height; i++) {
        rgba
          ..[i * 4] = 200
          ..[i * 4 + 1] = 40
          ..[i * 4 + 2] = 10
          ..[i * 4 + 3] = i.isEven ? 255 : 128;
      }
      final image = await StampAnnotation.createImage(
        StampBitmap(width: width, height: height, rgba: rgba),
        null,
      );
      final dict = image.imageStream!.dict! as Dict;
      expect((dict.get('Filter') as Name).name, 'DCTDecode');
      expect((dict.get('ColorSpace') as Name).name, 'DeviceRGB');
      final jpeg = image.imageStream!.getBytes();
      final decoded = JpegDecoder.decode(Uint8List.fromList(jpeg));
      expect(decoded.width, width);
      expect(decoded.height, height);
      // Opaque pixels keep their color (drawn on white like upstream).
      expect((decoded.pixels[0] - 200).abs(), lessThan(8));
      final alpha = image.smaskStream!.getBytes();
      expect(alpha.sublist(0, 2), [255, 128]);
    });

    test('has no SMask for opaque bitmaps', () async {
      final rgba = Uint8List(4 * 4)..fillRange(0, 16, 255);
      final image = await StampAnnotation.createImage(
        StampBitmap(width: 2, height: 2, rgba: rgba),
        null,
      );
      expect(image.smaskStream, isNull);
    });
  });
}
