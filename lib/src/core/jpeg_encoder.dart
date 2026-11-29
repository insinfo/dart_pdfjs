// Copyright 2026. Apache License 2.0.

/// A baseline (sequential, Huffman) JPEG encoder in pure Dart.
///
/// pdf.js encodes the bitmaps of new stamp annotations with
/// `OffscreenCanvas.convertToBlob({ type: "image/jpeg", quality: 1 })`. That
/// browser API isn't available in the core (VM or worker builds), so this
/// encoder produces the `DCTDecode` data instead: JFIF, YCbCr without chroma
/// subsampling (4:4:4), the IJG quantization tables scaled by the quality and
/// the standard Huffman tables of ITU-T T.81 Annex K.
library;

import 'dart:math' as math;
import 'dart:typed_data';

const List<int> _zigZag = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, //
  12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
  35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
  58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
];

// Annex K.1 quantization tables (natural order).
const List<int> _lumaQuant = [
  16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, //
  14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
  18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
  49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99,
];

const List<int> _chromaQuant = [
  17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, //
  24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
];

// Annex K.3 Huffman tables: code counts per length (1..16) and values.
const List<int> _dcLumaCounts = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0];
const List<int> _dcLumaValues = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
const List<int> _dcChromaCounts = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0];
const List<int> _dcChromaValues = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
const List<int> _acLumaCounts = [
  0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d, //
];
const List<int> _acLumaValues = [
  0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, //
  0x13, 0x51, 0x61, 0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08,
  0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0, 0x24, 0x33, 0x62, 0x72,
  0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
  0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45,
  0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59,
  0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75,
  0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
  0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3,
  0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6,
  0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9,
  0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
  0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4,
  0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
];
const List<int> _acChromaCounts = [
  0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77, //
];
const List<int> _acChromaValues = [
  0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, //
  0x51, 0x07, 0x61, 0x71, 0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91,
  0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0, 0x15, 0x62, 0x72, 0xd1,
  0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
  0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44,
  0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58,
  0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74,
  0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
  0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a,
  0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4,
  0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7,
  0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
  0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4,
  0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
];

/// A Huffman code table: `codes[symbol]` and `sizes[symbol]`.
class _HuffmanTable {
  _HuffmanTable(List<int> counts, List<int> values)
      : codes = List<int>.filled(256, 0),
        sizes = List<int>.filled(256, 0) {
    var code = 0;
    var k = 0;
    for (var length = 1; length <= 16; length++) {
      for (var i = 0; i < counts[length - 1]; i++) {
        final symbol = values[k++];
        codes[symbol] = code;
        sizes[symbol] = length;
        code++;
      }
      code <<= 1;
    }
  }

  final List<int> codes;
  final List<int> sizes;
}

final _HuffmanTable _dcLuma = _HuffmanTable(_dcLumaCounts, _dcLumaValues);
final _HuffmanTable _dcChroma = _HuffmanTable(_dcChromaCounts, _dcChromaValues);
final _HuffmanTable _acLuma = _HuffmanTable(_acLumaCounts, _acLumaValues);
final _HuffmanTable _acChroma = _HuffmanTable(_acChromaCounts, _acChromaValues);

/// The IJG scaling of a quantization table for [quality] (1..100).
List<int> _scaleQuant(List<int> table, int quality) {
  final q = quality.clamp(1, 100);
  final scale = q < 50 ? 5000 ~/ q : 200 - q * 2;
  return [
    for (final value in table) ((value * scale + 50) ~/ 100).clamp(1, 255),
  ];
}

class _BitWriter {
  final BytesBuilder _bytes = BytesBuilder(copy: false);
  int _buffer = 0;
  int _count = 0;

  void writeByte(int value) => _bytes.addByte(value & 0xff);

  void writeWord(int value) {
    writeByte(value >> 8);
    writeByte(value);
  }

  void writeBytes(List<int> values) => _bytes.add(values);

  void writeBits(int code, int size) {
    _buffer = (_buffer << size) | (code & ((1 << size) - 1));
    _count += size;
    while (_count >= 8) {
      final byte = (_buffer >> (_count - 8)) & 0xff;
      _bytes.addByte(byte);
      if (byte == 0xff) {
        _bytes.addByte(0); // Byte stuffing.
      }
      _count -= 8;
    }
    _buffer &= (1 << _count) - 1;
  }

  /// Pads the last byte with 1-bits.
  void flushBits() {
    if (_count > 0) {
      writeBits((1 << (8 - _count)) - 1, 8 - _count);
    }
  }

  Uint8List takeBytes() => _bytes.takeBytes();
}

/// The cosine table of the forward DCT: `c(u) * cos((2x + 1)uπ / 16) / 2`.
final List<double> _dctTable = () {
  final table = List<double>.filled(64, 0);
  for (var u = 0; u < 8; u++) {
    final cu = u == 0 ? 1 / math.sqrt2 : 1.0;
    for (var x = 0; x < 8; x++) {
      table[u * 8 + x] = cu * math.cos((2 * x + 1) * u * math.pi / 16) / 2;
    }
  }
  return table;
}();

/// Forward DCT and quantization of a block (level-shifted samples), giving
/// the coefficients in zig-zag order.
List<int> _fdctQuantize(List<double> block, List<int> quant) {
  final temp = List<double>.filled(64, 0);
  // Rows.
  for (var y = 0; y < 8; y++) {
    for (var u = 0; u < 8; u++) {
      var sum = 0.0;
      for (var x = 0; x < 8; x++) {
        sum += block[y * 8 + x] * _dctTable[u * 8 + x];
      }
      temp[y * 8 + u] = sum;
    }
  }
  final output = List<int>.filled(64, 0);
  // Columns, then quantization.
  for (var u = 0; u < 8; u++) {
    for (var v = 0; v < 8; v++) {
      var sum = 0.0;
      for (var y = 0; y < 8; y++) {
        sum += temp[y * 8 + u] * _dctTable[v * 8 + y];
      }
      final index = v * 8 + u;
      // Baseline Huffman tables code AC magnitudes up to 10 bits.
      output[index] = (sum / quant[index]).round().clamp(-1023, 1023);
    }
  }
  return [for (final index in _zigZag) output[index]];
}

int _bitLength(int value) {
  var v = value.abs();
  var length = 0;
  while (v > 0) {
    length++;
    v >>= 1;
  }
  return length;
}

int _magnitudeBits(int value, int length) =>
    value >= 0 ? value : value + (1 << length) - 1;

int _encodeBlock(
  _BitWriter writer,
  List<int> coefficients,
  int previousDc,
  _HuffmanTable dc,
  _HuffmanTable ac,
) {
  final diff = coefficients[0] - previousDc;
  final dcLength = _bitLength(diff);
  writer.writeBits(dc.codes[dcLength], dc.sizes[dcLength]);
  if (dcLength > 0) {
    writer.writeBits(_magnitudeBits(diff, dcLength), dcLength);
  }

  var run = 0;
  for (var k = 1; k < 64; k++) {
    final value = coefficients[k];
    if (value == 0) {
      run++;
      continue;
    }
    while (run > 15) {
      writer.writeBits(ac.codes[0xf0], ac.sizes[0xf0]); // ZRL
      run -= 16;
    }
    final length = _bitLength(value);
    final symbol = (run << 4) | length;
    writer.writeBits(ac.codes[symbol], ac.sizes[symbol]);
    writer.writeBits(_magnitudeBits(value, length), length);
    run = 0;
  }
  if (run > 0) {
    writer.writeBits(ac.codes[0], ac.sizes[0]); // EOB
  }
  return coefficients[0];
}

void _writeHuffmanTable(
  _BitWriter writer,
  int tableClassAndId,
  List<int> counts,
  List<int> values,
) {
  writer
    ..writeByte(tableClassAndId)
    ..writeBytes(counts)
    ..writeBytes(values);
}

/// Encodes an RGB image (3 bytes per pixel, row-major) as a baseline JPEG.
///
/// [quality] follows the IJG scale (1..100); pdf.js uses the maximal quality
/// (`quality: 1` of `convertToBlob`), the default here.
Uint8List encodeJpeg(
  Uint8List rgb,
  int width,
  int height, {
  int quality = 100,
}) {
  if (width <= 0 || height <= 0 || width > 0xffff || height > 0xffff) {
    throw ArgumentError('Invalid JPEG dimensions ${width}x$height.');
  }
  if (rgb.length < width * height * 3) {
    throw ArgumentError('Not enough RGB data for ${width}x$height.');
  }
  final lumaQuant = _scaleQuant(_lumaQuant, quality);
  final chromaQuant = _scaleQuant(_chromaQuant, quality);
  final writer = _BitWriter();

  // SOI, APP0 (JFIF 1.1, no thumbnail).
  writer
    ..writeWord(0xffd8)
    ..writeWord(0xffe0)
    ..writeWord(16)
    ..writeBytes(const [0x4a, 0x46, 0x49, 0x46, 0x00, 1, 1, 0])
    ..writeWord(1)
    ..writeWord(1)
    ..writeBytes(const [0, 0]);

  // DQT: both tables, 8-bit precision, zig-zag order.
  writer
    ..writeWord(0xffdb)
    ..writeWord(2 + 2 * 65)
    ..writeByte(0)
    ..writeBytes([for (final index in _zigZag) lumaQuant[index]])
    ..writeByte(1)
    ..writeBytes([for (final index in _zigZag) chromaQuant[index]]);

  // SOF0: 8-bit, three components without subsampling.
  writer
    ..writeWord(0xffc0)
    ..writeWord(17)
    ..writeByte(8)
    ..writeWord(height)
    ..writeWord(width)
    ..writeByte(3)
    ..writeBytes(const [1, 0x11, 0, 2, 0x11, 1, 3, 0x11, 1]);

  // DHT: the four standard tables.
  final dhtLength = 2 +
      4 * 17 +
      _dcLumaValues.length +
      _acLumaValues.length +
      _dcChromaValues.length +
      _acChromaValues.length;
  writer
    ..writeWord(0xffc4)
    ..writeWord(dhtLength);
  _writeHuffmanTable(writer, 0x00, _dcLumaCounts, _dcLumaValues);
  _writeHuffmanTable(writer, 0x10, _acLumaCounts, _acLumaValues);
  _writeHuffmanTable(writer, 0x01, _dcChromaCounts, _dcChromaValues);
  _writeHuffmanTable(writer, 0x11, _acChromaCounts, _acChromaValues);

  // SOS.
  writer
    ..writeWord(0xffda)
    ..writeWord(12)
    ..writeByte(3)
    ..writeBytes(const [1, 0x00, 2, 0x11, 3, 0x11])
    ..writeBytes(const [0, 63, 0]);

  final y = List<double>.filled(64, 0);
  final cb = List<double>.filled(64, 0);
  final cr = List<double>.filled(64, 0);
  var dcY = 0, dcCb = 0, dcCr = 0;
  for (var by = 0; by < height; by += 8) {
    for (var bx = 0; bx < width; bx += 8) {
      for (var row = 0; row < 8; row++) {
        // Edge blocks repeat the last row/column.
        final py = math.min(by + row, height - 1);
        for (var col = 0; col < 8; col++) {
          final px = math.min(bx + col, width - 1);
          final offset = (py * width + px) * 3;
          final r = rgb[offset], g = rgb[offset + 1], b = rgb[offset + 2];
          final index = row * 8 + col;
          // JFIF RGB -> YCbCr, level-shifted by 128.
          y[index] = 0.299 * r + 0.587 * g + 0.114 * b - 128;
          cb[index] = -0.168736 * r - 0.331264 * g + 0.5 * b;
          cr[index] = 0.5 * r - 0.418688 * g - 0.081312 * b;
        }
      }
      dcY = _encodeBlock(
          writer, _fdctQuantize(y, lumaQuant), dcY, _dcLuma, _acLuma);
      dcCb = _encodeBlock(
          writer, _fdctQuantize(cb, chromaQuant), dcCb, _dcChroma, _acChroma);
      dcCr = _encodeBlock(
          writer, _fdctQuantize(cr, chromaQuant), dcCr, _dcChroma, _acChroma);
    }
  }
  writer
    ..flushBits()
    ..writeWord(0xffd9); // EOI
  return writer.takeBytes();
}
