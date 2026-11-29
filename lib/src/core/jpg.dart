// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:typed_data';
import '../shared/util.dart';
import 'colorspace.dart' show DeviceCmykCS;
import 'colorspace_utils.dart' show ColorSpaceUtils;
import 'jpeg_decoder.dart' as decoder;

class JpegError extends BaseException {
  JpegError(String msg) : super(msg, 'JpegError');
}

class JpegFrameComponent {
  JpegFrameComponent({
    required this.index,
    required this.h,
    required this.v,
    required this.quantizationId,
    required this.scaleX,
    required this.scaleY,
  });

  final int? index;
  final int h;
  final int v;
  final int quantizationId;
  final double scaleX;
  final double scaleY;
}

class JpegOptions {
  Int32List? decodeTransform;
  int? colorTransform;

  JpegOptions({this.decodeTransform, this.colorTransform});
}

class JpegImage {
  final JpegOptions options;
  int width = 0;
  int height = 0;
  int numComponents = 0;
  Map<String, dynamic>? jfif;
  Map<String, dynamic>? adobe;
  final List<JpegFrameComponent> components = [];
  Uint8List? _encodedData;

  JpegImage([JpegOptions? options]) : options = options ?? JpegOptions();

  void parse(Uint8List data) {
    _encodedData = Uint8List.fromList(data);
    if (data.length < 4) {
      throw JpegError('SOI not found');
    }

    final reader = _JpegReader(data);
    var fileMarker = reader.readUint16();
    if (fileMarker != 0xffd8) {
      throw JpegError('SOI not found');
    }

    _JpegFrame? frame;
    Map<String, dynamic>? parsedJfif;
    Map<String, dynamic>? parsedAdobe;
    var numSOSMarkers = 0;

    while (reader.offset < data.length) {
      fileMarker = reader.readMarker();
      if (fileMarker == 0xffd9) {
        break;
      }

      switch (fileMarker) {
        case >= 0xffe0 && <= 0xffef:
        case 0xfffe:
          final appData = reader.readDataBlock();
          if (fileMarker == 0xffe0 &&
              _startsWith(appData, [0x4a, 0x46, 0x49, 0x46, 0])) {
            parsedJfif = {
              'version': {
                'major': appData.length > 5 ? appData[5] : 0,
                'minor': appData.length > 6 ? appData[6] : 0
              },
              'densityUnits': appData.length > 7 ? appData[7] : 0,
              'xDensity':
                  appData.length > 9 ? (appData[8] << 8) | appData[9] : 0,
              'yDensity':
                  appData.length > 11 ? (appData[10] << 8) | appData[11] : 0,
              'thumbWidth': appData.length > 12 ? appData[12] : 0,
              'thumbHeight': appData.length > 13 ? appData[13] : 0,
            };
          } else if (fileMarker == 0xffee &&
              _startsWith(appData, [0x41, 0x64, 0x6f, 0x62, 0x65])) {
            parsedAdobe = {
              'version':
                  appData.length > 6 ? (appData[5] << 8) | appData[6] : 0,
              'flags0': appData.length > 8 ? (appData[7] << 8) | appData[8] : 0,
              'flags1':
                  appData.length > 10 ? (appData[9] << 8) | appData[10] : 0,
              'transformCode': appData.length > 11 ? appData[11] : 0,
            };
          }
          break;

        case 0xffdb: // DQT
        case 0xffc4: // DHT
        case 0xffcc: // DAC
          reader.skipDataBlock();
          break;

        case 0xffdd: // DRI
          reader.skipDataBlock();
          break;

        case 0xffc0:
        case 0xffc1:
        case 0xffc2:
          if (frame != null) {
            throw JpegError('Only single frame JPEGs supported');
          }
          frame = _readFrame(reader, fileMarker);
          break;

        case 0xffda: // SOS
          if (frame == null) {
            throw JpegError('SOS marker found before SOF marker');
          }
          reader.skipDataBlock();
          numSOSMarkers++;
          reader.skipScanData();
          break;

        case 0xffdc: // DNL
          reader.skipDataBlock();
          break;

        case 0xffff:
          break;

        default:
          if (fileMarker >= 0xffd0 && fileMarker <= 0xffd7) {
            break;
          }
          throw JpegError(
            'JpegImage.parse - unknown marker: ${fileMarker.toRadixString(16)}',
          );
      }
    }

    if (frame == null) {
      throw JpegError('JpegImage.parse - no frame data found.');
    }

    width = frame.samplesPerLine;
    height = frame.scanLines;
    jfif = parsedJfif;
    adobe = parsedAdobe;
    components
      ..clear()
      ..addAll(frame.components);
    numComponents = components.length;

    if (numSOSMarkers == 0) {
      warn('JpegImage.parse - no scan data found.');
    }
  }

  Uint8List getData(Map<String, dynamic> params) {
    final encoded = _encodedData;
    if (encoded == null) throw JpegError('JPEG data has not been parsed.');
    try {
      final image = decoder.JpegDecoder.decode(
        encoded,
        colorTransform: options.colorTransform ?? -1,
      );
      final targetWidth =
          params['width'] is int ? params['width'] as int : image.width;
      final targetHeight =
          params['height'] is int ? params['height'] as int : image.height;
      final forceRgba = params['forceRGBA'] == true;
      final forceRgb = params['forceRGB'] == true;
      final isSourcePdf = params['isSourcePDF'] == true;
      final channels = image.bytesPerPixel;
      if (channels > 4) {
        throw JpegError('Unsupported color mode');
      }
      // `_getLinearizedBlockData`: the components at the requested size.
      final data = _resample(image, targetWidth, targetHeight);

      // decodeTransform contains pairs of multiplier (-256..256) and additive.
      var transform = options.decodeTransform;
      // In PDF files, JPEG images with CMYK colour spaces are usually inverted
      // (this can be observed by extracting the raw image data). Since the
      // `/Decode` array of the image dictionary already takes care of that,
      // only the images that don't come from a PDF file are inverted here.
      if (!isSourcePdf && channels == 4 && transform == null) {
        transform =
            Int32List.fromList([-256, 255, -256, 255, -256, 255, -256, 255]);
      }
      if (transform != null) {
        for (var i = 0; i < data.length;) {
          for (var j = 0, k = 0; j < channels; j++, i++, k += 2) {
            final value = ((data[i] * transform[k]) >> 8) + transform[k + 1];
            // `Uint8ClampedArray` upstream.
            data[i] = value < 0 ? 0 : (value > 255 ? 255 : value);
          }
        }
      }

      final pixelCount = targetWidth * targetHeight;
      if (channels == 1 && (forceRgba || forceRgb)) {
        final step = forceRgba ? 4 : 3;
        final output = Uint8List(pixelCount * step);
        for (var i = 0, p = 0; i < pixelCount; i++, p += step) {
          final gray = data[i];
          output[p] = gray;
          output[p + 1] = gray;
          output[p + 2] = gray;
          if (forceRgba) output[p + 3] = 255;
        }
        return output;
      }
      if (channels == 3 && forceRgba) {
        // The YCbCr conversion was done by the decoder.
        final output = Uint8List(pixelCount * 4);
        for (var i = 0, p = 0, q = 0; i < pixelCount; i++, p += 4, q += 3) {
          output[p] = data[q];
          output[p + 1] = data[q + 1];
          output[p + 2] = data[q + 2];
          output[p + 3] = 255;
        }
        return output;
      }
      if (channels == 4 && (forceRgba || forceRgb)) {
        // `_convertCmykToRgba` / `_convertCmykToRgb` (the YCCK conversion
        // was done by the decoder).
        final cmyk = ColorSpaceUtils.cmyk;
        if (forceRgba) {
          cmyk.getRgbBuffer(data, 0, pixelCount, data, 0, 8, 1);
          if (cmyk is DeviceCmykCS) {
            // The alpha-component isn't updated by `DeviceCmykCS`.
            for (var i = 3; i < data.length; i += 4) {
              data[i] = 255;
            }
          }
          return data;
        }
        cmyk.getRgbBuffer(data, 0, pixelCount, data, 0, 8, 0);
        return Uint8List.sublistView(data, 0, pixelCount * 3);
      }
      return data;
    } on decoder.JpegDecodeException catch (error) {
      throw JpegError(error.message);
    }
  }

  /// Nearest-neighbour resampling of the decoded components to the given
  /// size. The result (the decoder's own buffer when the size is unchanged)
  /// may be modified in place.
  static Uint8List _resample(decoder.JpegImage image, int width, int height) {
    final channels = image.bytesPerPixel;
    final pixels = image.pixels;
    final sourceWidth = image.width;
    final sourceHeight = image.height;
    if (width == sourceWidth && height == sourceHeight) {
      return pixels;
    }
    final output = Uint8List(width * height * channels);
    // The source column of every target column, computed once.
    final sourceColumns = Int32List(width);
    for (var x = 0; x < width; x++) {
      sourceColumns[x] = (x * sourceWidth ~/ width) * channels;
    }
    var target = 0;
    for (var y = 0; y < height; y++) {
      final sourceRow = (y * sourceHeight ~/ height) * sourceWidth * channels;
      for (var x = 0; x < width; x++) {
        final source = sourceRow + sourceColumns[x];
        for (var channel = 0; channel < channels; channel++) {
          output[target++] = pixels[source + channel];
        }
      }
    }
    return output;
  }

  /// Whether the browser `ImageDecoder` can decode [data] like pdf.js
  /// would: `null` when it can't (CMYK images, or RGB ones without color
  /// transform), otherwise the position of the EXIF block (if any), which
  /// must be blanked so that its orientation isn't applied.
  static JpegImageDecoderInfo? canUseImageDecoder(
    Uint8List data, [
    int? colorTransform = -1,
  ]) {
    final view = ByteData.sublistView(data);
    JpegImageDecoderInfo? exifOffsets;
    var offset = 0;
    int? numComponents;
    var fileMarker = view.getUint16(offset);
    offset += 2;
    if (fileMarker != /* SOI (Start of Image) = */ 0xffd8) {
      throw JpegError('SOI not found');
    }
    fileMarker = view.getUint16(offset);
    offset += 2;

    markerLoop:
    while (fileMarker != /* EOI (End of Image) = */ 0xffd9) {
      switch (fileMarker) {
        case 0xffe1: // APP1 - Exif
          final block = _readDataBlock(data, view, offset);
          offset = block.newOffset;
          final appData = block.appData;

          // 'Exif\x00\x00'
          if (appData.length >= 6 &&
              appData[0] == 0x45 &&
              appData[1] == 0x78 &&
              appData[2] == 0x69 &&
              appData[3] == 0x66 &&
              appData[4] == 0 &&
              appData[5] == 0) {
            if (exifOffsets != null) {
              throw JpegError('Duplicate EXIF-blocks found.');
            }
            // Don't do the EXIF-block replacement here, see `JpegStream`,
            // since that can modify the original PDF document.
            exifOffsets = JpegImageDecoderInfo(
              exifStart: block.oldOffset + 6,
              exifEnd: block.newOffset,
            );
          }
          fileMarker = view.getUint16(offset);
          offset += 2;
          continue markerLoop;
        case 0xffc0: // SOF0 (Start of Frame, Baseline DCT)
        case 0xffc1: // SOF1 (Start of Frame, Extended DCT)
        case 0xffc2: // SOF2 (Start of Frame, Progressive DCT)
          // Skip marker length, precision, scanLines and samplesPerLine.
          numComponents = data[offset + (2 + 1 + 2 + 2)];
          break markerLoop;
        case 0xffff: // Fill bytes
          if (data[offset] != 0xff) {
            // Avoid skipping a valid marker.
            offset--;
          }
      }
      offset = _skipData(data, view, offset);
      fileMarker = view.getUint16(offset);
      offset += 2;
    }
    if (numComponents == 4) {
      return null;
    }
    if (numComponents == 3 && colorTransform == 0) {
      return null;
    }
    return exifOffsets ?? const JpegImageDecoderInfo();
  }
}

/// The result of [JpegImage.canUseImageDecoder] (`exifOffsets || {}` in
/// pdf.js).
class JpegImageDecoderInfo {
  const JpegImageDecoderInfo({this.exifStart, this.exifEnd});

  final int? exifStart;
  final int? exifEnd;
}

/// `findNextFileMarker` of pdf.js.
({String? invalid, int marker, int offset})? _findNextFileMarker(
  Uint8List data,
  ByteData view,
  int currentPos, [
  int? startPos,
]) {
  final maxPos = data.length - 1;
  final start = startPos ?? currentPos;
  var newPos = start < currentPos ? start : currentPos;

  if (currentPos >= maxPos) {
    return null; // Don't attempt to read non-existent data and just return.
  }
  final currentMarker = view.getUint16(currentPos);
  if (currentMarker >= 0xffc0 && currentMarker <= 0xfffe) {
    return (invalid: null, marker: currentMarker, offset: currentPos);
  }
  var newMarker = view.getUint16(newPos);
  while (!(newMarker >= 0xffc0 && newMarker <= 0xfffe)) {
    if (++newPos >= maxPos) {
      return null; // Don't attempt to read non-existent data and just return.
    }
    newMarker = view.getUint16(newPos);
  }
  return (
    invalid: currentMarker.toRadixString(16),
    marker: newMarker,
    offset: newPos,
  );
}

/// `readDataBlock` of pdf.js.
({Uint8List appData, int oldOffset, int newOffset}) _readDataBlock(
  Uint8List data,
  ByteData view,
  int offset,
) {
  final length = view.getUint16(offset);
  offset += 2;
  var endOffset = offset + length - 2;

  final fileMarker = _findNextFileMarker(data, view, endOffset, offset);
  if (fileMarker?.invalid != null) {
    warn('readDataBlock - incorrect length, current marker is: '
        '${fileMarker!.invalid}');
    endOffset = fileMarker.offset;
  }
  if (endOffset > data.length) {
    endOffset = data.length;
  }
  final array = Uint8List.sublistView(data, offset, endOffset);
  return (appData: array, oldOffset: offset, newOffset: offset + array.length);
}

/// `skipData` of pdf.js.
int _skipData(Uint8List data, ByteData view, int offset) {
  final length = view.getUint16(offset);
  offset += 2;
  final endOffset = offset + length - 2;

  final fileMarker = _findNextFileMarker(data, view, endOffset, offset);
  if (fileMarker?.invalid != null) {
    return fileMarker!.offset;
  }
  return endOffset;
}

class _JpegFrame {
  _JpegFrame({
    required this.samplesPerLine,
    required this.scanLines,
    required this.components,
  });

  final int samplesPerLine;
  final int scanLines;
  final List<JpegFrameComponent> components;
}

class _JpegReader {
  _JpegReader(this.data);

  final Uint8List data;
  int offset = 0;

  int readUint16() {
    if (offset + 1 >= data.length) {
      throw JpegError('unexpected end of JPEG data');
    }
    final value = (data[offset] << 8) | data[offset + 1];
    offset += 2;
    return value;
  }

  int readMarker() {
    while (offset < data.length && data[offset] != 0xff) {
      offset++;
    }
    while (offset < data.length && data[offset] == 0xff) {
      offset++;
    }
    if (offset >= data.length) {
      return 0xffd9;
    }
    return 0xff00 | data[offset++];
  }

  Uint8List readDataBlock() {
    final length = readUint16();
    if (length < 2 || offset + length - 2 > data.length) {
      throw JpegError('invalid JPEG data block length');
    }
    final block = Uint8List.sublistView(data, offset, offset + length - 2);
    offset += length - 2;
    return block;
  }

  void skipDataBlock() {
    readDataBlock();
  }

  void skipScanData() {
    while (offset + 1 < data.length) {
      if (data[offset] == 0xff) {
        final next = data[offset + 1];
        if (next == 0x00) {
          offset += 2;
          continue;
        }
        if (next >= 0xd0 && next <= 0xd7) {
          offset += 2;
          continue;
        }
        return;
      }
      offset++;
    }
  }
}

_JpegFrame _readFrame(_JpegReader reader, int marker) {
  final length = reader.readUint16();
  final frameEnd = reader.offset + length - 2;
  if (length < 8 || frameEnd > reader.data.length) {
    throw JpegError('invalid SOF marker length');
  }

  final precision = reader.data[reader.offset++];
  if (precision != 8) {
    throw JpegError('only 8-bit JPEG images are supported');
  }
  final scanLines = reader.readUint16();
  final samplesPerLine = reader.readUint16();
  final componentsCount = reader.data[reader.offset++];
  if (componentsCount <= 0) {
    throw JpegError('invalid JPEG component count');
  }

  var maxH = 0;
  var maxV = 0;
  final rawComponents = <({int id, int h, int v, int qId})>[];
  for (var i = 0; i < componentsCount; i++) {
    if (reader.offset + 2 >= frameEnd) {
      throw JpegError('invalid JPEG component data');
    }
    final componentId = reader.data[reader.offset++];
    final sampling = reader.data[reader.offset++];
    final h = sampling >> 4;
    final v = sampling & 15;
    final qId = reader.data[reader.offset++];
    if (h == 0 || v == 0) {
      throw JpegError('invalid JPEG component sampling');
    }
    if (h > maxH) maxH = h;
    if (v > maxV) maxV = v;
    rawComponents.add((id: componentId, h: h, v: v, qId: qId));
  }
  reader.offset = frameEnd;

  final components = <JpegFrameComponent>[
    for (final component in rawComponents)
      JpegFrameComponent(
        index: component.id,
        h: component.h,
        v: component.v,
        quantizationId: component.qId,
        scaleX: component.h / maxH,
        scaleY: component.v / maxV,
      )
  ];

  return _JpegFrame(
    samplesPerLine: samplesPerLine,
    scanLines: scanLines,
    components: components,
  );
}

bool _startsWith(Uint8List data, List<int> prefix) {
  if (data.length < prefix.length) {
    return false;
  }
  for (var i = 0; i < prefix.length; i++) {
    if (data[i] != prefix[i]) {
      return false;
    }
  }
  return true;
}
