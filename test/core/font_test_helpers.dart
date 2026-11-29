// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Helpers that build small synthetic font programs (TrueType and Type1) for
// the font unit tests, since the PDF.js test corpus isn't distributed with
// the Dart port.

import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/fonts.dart';
import 'package:dart_pdfjs/src/core/opentype_file_builder.dart';

/// The location of the (optional, git-ignored) PDF.js reference checkout.
const String pdfjsReferencePath = 'test/assets';

/// Returns the bytes of a file of the PDF.js reference checkout, or `null`
/// when the checkout isn't available.
Uint8List? readReferenceFile(String relativePath) {
  final file = File('$pdfjsReferencePath/$relativePath');
  return file.existsSync() ? file.readAsBytesSync() : null;
}

class _Writer {
  final BytesBuilder _builder = BytesBuilder();

  int get length => _builder.length;

  void uint8(int value) => _builder.addByte(value & 0xff);

  void uint16(int value) {
    uint8(value >> 8);
    uint8(value);
  }

  void int16(int value) => uint16(value & 0xffff);

  void uint32(int value) {
    uint16(value >> 16);
    uint16(value);
  }

  void bytes(List<int> data) => _builder.add(data);

  Uint8List toBytes() => _builder.toBytes();
}

/// A simple TrueType glyph with a single (closed) contour.
class SyntheticGlyph {
  const SyntheticGlyph(this.points, {this.instructions = const <int>[]});

  /// An empty glyph (without any outline).
  const SyntheticGlyph.empty()
      : points = const <(int, int)>[],
        instructions = const <int>[];

  final List<(int, int)> points;
  final List<int> instructions;

  Uint8List encode() {
    if (points.isEmpty) {
      return Uint8List(0);
    }
    final xs = points.map((p) => p.$1);
    final ys = points.map((p) => p.$2);
    final w = _Writer()
      ..int16(1) // numberOfContours
      ..int16(xs.reduce((a, b) => a < b ? a : b))
      ..int16(ys.reduce((a, b) => a < b ? a : b))
      ..int16(xs.reduce((a, b) => a > b ? a : b))
      ..int16(ys.reduce((a, b) => a > b ? a : b))
      ..uint16(points.length - 1) // endPtsOfContours
      ..uint16(instructions.length)
      ..bytes(instructions);
    for (var i = 0; i < points.length; i++) {
      w.uint8(0x01); // on-curve, both coordinates as int16 deltas
    }
    var prev = 0;
    for (final (x, _) in points) {
      w.int16(x - prev);
      prev = x;
    }
    prev = 0;
    for (final (_, y) in points) {
      w.int16(y - prev);
      prev = y;
    }
    // Pad to an even length (short loca offsets).
    if (w.length.isOdd) {
      w.uint8(0);
    }
    return w.toBytes();
  }
}

/// Builds a TrueType font file, with the glyphs mapped in a (3, [cmapEncodingId])
/// format 4 `cmap` subtable through [cmap] (char code to glyph id).
Uint8List buildTrueTypeFont({
  required List<SyntheticGlyph> glyphs,
  required Map<int, int> cmap,
  List<int>? advanceWidths,
  int unitsPerEm = 1000,
  int ascent = 800,
  int descent = -200,
  int lineGap = 0,
  int headVersion = 0x00010000,
  int indexToLocFormat = 0,
  bool includeOS2 = false,
  bool includePost = true,
  Uint8List? fpgm,
  Uint8List? prep,
  Uint8List? extraLocaBytes,
  String name = 'Synthetic',
  int cmapEncodingId = 1,
}) {
  final numGlyphs = glyphs.length;
  final glyf = _Writer();
  final offsets = <int>[];
  for (final glyph in glyphs) {
    offsets.add(glyf.length);
    glyf.bytes(glyph.encode());
  }
  offsets.add(glyf.length);

  final loca = _Writer();
  for (final offset in offsets) {
    if (indexToLocFormat == 0) {
      loca.uint16(offset >> 1);
    } else {
      loca.uint32(offset);
    }
  }
  if (extraLocaBytes != null) {
    loca.bytes(extraLocaBytes);
  }

  final head = _Writer()
    ..uint32(headVersion)
    ..uint32(0x00010000) // fontRevision
    ..uint32(0) // checkSumAdjustment
    ..uint32(0x5f0f3cf5) // magicNumber
    ..uint16(0) // flags
    ..uint16(unitsPerEm)
    ..bytes(Uint8List(16)) // created + modified
    ..int16(0) // xMin
    ..int16(descent) // yMin
    ..int16(1000) // xMax
    ..int16(ascent) // yMax
    ..uint16(0) // macStyle
    ..uint16(8) // lowestRecPPEM
    ..int16(2) // fontDirectionHint
    ..int16(indexToLocFormat)
    ..int16(0); // glyphDataFormat

  final hhea = _Writer()
    ..uint32(0x00010000)
    ..int16(ascent)
    ..int16(descent)
    ..int16(lineGap)
    ..uint16(1000) // advanceWidthMax
    ..int16(0) // minLeftSideBearing
    ..int16(0) // minRightSideBearing
    ..int16(1000) // xMaxExtent
    ..int16(1) // caretSlopeRise
    ..int16(0) // caretSlopeRun
    ..int16(0) // caretOffset
    ..bytes(Uint8List(8)) // reserved
    ..int16(0) // metricDataFormat
    ..uint16(numGlyphs); // numberOfHMetrics

  final maxp = _Writer()
    ..uint32(0x00010000)
    ..uint16(numGlyphs)
    ..uint16(64) // maxPoints
    ..uint16(4) // maxContours
    ..uint16(0) // maxCompositePoints
    ..uint16(0) // maxCompositeContours
    ..uint16(2) // maxZones
    ..uint16(0) // maxTwilightPoints
    ..uint16(0) // maxStorage
    ..uint16(8) // maxFunctionDefs
    ..uint16(0) // maxInstructionDefs
    ..uint16(64) // maxStackElements
    ..uint16(0) // maxSizeOfInstructions
    ..uint16(0) // maxComponentElements
    ..uint16(0); // maxComponentDepth

  final hmtx = _Writer();
  for (var i = 0; i < numGlyphs; i++) {
    hmtx
      ..uint16(advanceWidths != null ? advanceWidths[i] : 500)
      ..int16(0);
  }

  // cmap (3, 1) format 4, one segment per mapping plus the final 0xFFFF one.
  final codes = cmap.keys.toList()..sort();
  final segCount = codes.length + 1;
  final format4 = _Writer()
    ..uint16(4)
    ..uint16(16 + segCount * 8)
    ..uint16(0) // language
    ..uint16(segCount * 2)
    ..uint16(0) // searchRange (unused by the sanitizer)
    ..uint16(0) // entrySelector
    ..uint16(0); // rangeShift
  for (final code in codes) {
    format4.uint16(code);
  }
  format4
    ..uint16(0xffff)
    ..uint16(0); // reservedPad
  for (final code in codes) {
    format4.uint16(code);
  }
  format4.uint16(0xffff);
  for (final code in codes) {
    format4.uint16((cmap[code]! - code) & 0xffff);
  }
  format4.uint16(1);
  for (var i = 0; i < segCount; i++) {
    format4.uint16(0); // idRangeOffset
  }
  final cmapTable = _Writer()
    ..uint16(0) // version
    ..uint16(1) // numTables
    ..uint16(3)
    ..uint16(cmapEncodingId)
    ..uint32(12)
    ..bytes(format4.toBytes());

  final builder = OpenTypeFileBuilder('\x00\x01\x00\x00')
    ..addTable('head', head.toBytes())
    ..addTable('hhea', hhea.toBytes())
    ..addTable('maxp', maxp.toBytes())
    ..addTable('hmtx', hmtx.toBytes())
    ..addTable('loca', loca.toBytes())
    ..addTable('glyf', glyf.toBytes())
    ..addTable('cmap', cmapTable.toBytes())
    ..addTable('name', createNameTable(name));
  if (includePost) {
    builder.addTable(
      'post',
      Uint8List.fromList([0, 3, 0, 0, ...List<int>.filled(28, 0)]),
    );
  }
  if (includeOS2) {
    builder.addTable(
      'OS/2',
      createOS2Table({
        'bbox': [0, descent, 1000, ascent],
        'ascent': ascent,
        'descent': descent,
      }, cmap),
    );
  }
  if (fpgm != null) {
    builder.addTable('fpgm', fpgm);
  }
  if (prep != null) {
    builder.addTable('prep', prep);
  }
  return builder.toArray();
}

/// Parses the table directory of an OpenType font.
Map<String, Uint8List> readFontTables(Uint8List font) {
  final view = ByteData.sublistView(font);
  final numTables = view.getUint16(4);
  final tables = <String, Uint8List>{};
  for (var i = 0; i < numTables; i++) {
    final p = 12 + i * 16;
    final tag = String.fromCharCodes(font.sublist(p, p + 4));
    final offset = view.getUint32(p + 8);
    final length = view.getUint32(p + 12);
    tables[tag] = Uint8List.sublistView(font, offset, offset + length);
  }
  return tables;
}

/// Looks up [code] in the (3, 1) format 4 subtable of a `cmap` table.
int? lookupCmapFormat4(Uint8List cmap, int code) {
  final view = ByteData.sublistView(cmap);
  final numTables = view.getUint16(2);
  for (var t = 0; t < numTables; t++) {
    final offset = view.getUint32(4 + t * 8 + 4);
    if (view.getUint16(offset) != 4) {
      continue;
    }
    final segCount = view.getUint16(offset + 6) >> 1;
    final ends = offset + 14;
    final starts = ends + segCount * 2 + 2;
    final deltas = starts + segCount * 2;
    final rangeOffsets = deltas + segCount * 2;
    for (var i = 0; i < segCount; i++) {
      final end = view.getUint16(ends + i * 2);
      final start = view.getUint16(starts + i * 2);
      if (code < start || code > end) {
        continue;
      }
      final delta = view.getUint16(deltas + i * 2);
      final rangeOffset = view.getUint16(rangeOffsets + i * 2);
      if (rangeOffset == 0) {
        return (code + delta) & 0xffff;
      }
      final glyphPos = rangeOffsets + i * 2 + rangeOffset + (code - start) * 2;
      final glyphId = view.getUint16(glyphPos);
      return glyphId == 0 ? 0 : (glyphId + delta) & 0xffff;
    }
  }
  return null;
}

// --- Type1 ---------------------------------------------------------------

/// Encodes a Type1 charstring program, given as numbers (`int`) and
/// command names (`String`).
List<int> encodeType1CharString(List<Object> program) {
  const commands = {
    'hstem': [1],
    'vstem': [3],
    'vmoveto': [4],
    'rlineto': [5],
    'hlineto': [6],
    'vlineto': [7],
    'rrcurveto': [8],
    'closepath': [9],
    'callsubr': [10],
    'return': [11],
    'hsbw': [13],
    'endchar': [14],
    'rmoveto': [21],
    'hmoveto': [22],
    'vhcurveto': [30],
    'hvcurveto': [31],
    'dotsection': [12, 0],
    'seac': [12, 6],
    'sbw': [12, 7],
    'div': [12, 12],
    'callothersubr': [12, 16],
    'pop': [12, 17],
  };
  final out = <int>[];
  for (final item in program) {
    if (item is String) {
      out.addAll(commands[item]!);
      continue;
    }
    final v = item as int;
    if (v >= -107 && v <= 107) {
      out.add(v + 139);
    } else if (v >= 108 && v <= 1131) {
      final w = v - 108;
      out
        ..add((w >> 8) + 247)
        ..add(w & 0xff);
    } else if (v >= -1131 && v <= -108) {
      final w = -v - 108;
      out
        ..add((w >> 8) + 251)
        ..add(w & 0xff);
    } else {
      out
        ..add(255)
        ..add((v >> 24) & 0xff)
        ..add((v >> 16) & 0xff)
        ..add((v >> 8) & 0xff)
        ..add(v & 0xff);
    }
  }
  return out;
}

/// The inverse of the Type1 `decrypt` function.
Uint8List type1Encrypt(List<int> plain, int key, int discardNumber) {
  const c1 = 52845, c2 = 22719;
  var r = key;
  final input = <int>[...List<int>.filled(discardNumber, 0), ...plain];
  final out = Uint8List(input.length);
  for (var i = 0; i < input.length; i++) {
    final c = input[i] ^ (r >> 8);
    out[i] = c;
    r = ((c + r) * c1 + c2) & 0xffff;
  }
  return out;
}

/// The result of [buildType1Font].
class SyntheticType1Font {
  const SyntheticType1Font(this.data, this.length1, this.length2);

  final Uint8List data;
  final int length1;
  final int length2;
}

/// Builds a Type1 font program (without PFB headers), whose glyphs are given
/// by [charStrings] (glyph name to Type1 charstring program).
SyntheticType1Font buildType1Font({
  required Map<String, List<Object>> charStrings,
  required Map<int, String> encoding,
  List<List<Object>> subrs = const [],
  String name = 'Synthetic',
  String privateEntries = '',
}) {
  final header = StringBuffer()
    ..writeln('%!PS-AdobeFont-1.0: $name 001.000')
    ..writeln('12 dict begin')
    ..writeln('/FontName /$name def')
    ..writeln('/PaintType 0 def')
    ..writeln('/FontType 1 def')
    ..writeln('/FontMatrix [0.001 0 0 0.001 0 0] readonly def')
    ..writeln('/FontBBox {0 -200 1000 800} readonly def')
    ..writeln('/Encoding 256 array')
    ..writeln('0 1 255 {1 index exch /.notdef put} for');
  for (final entry in encoding.entries) {
    header.writeln('dup ${entry.key} /${entry.value} put');
  }
  header
    ..writeln('readonly def')
    ..writeln('currentdict end')
    ..write('currentfile eexec\n');
  final headerBytes = Uint8List.fromList(header.toString().codeUnits);

  final private = BytesBuilder();
  void text(String str) => private.add(str.codeUnits);
  text('dup /Private 8 dict dup begin\n');
  text('/RD {string currentfile exch readstring pop} executeonly def\n');
  text('/ND {noaccess def} executeonly def\n');
  text('/NP {noaccess put} executeonly def\n');
  text('/lenIV 4 def\n');
  text(privateEntries);
  text('/Subrs ${subrs.length} array\n');
  for (var i = 0; i < subrs.length; i++) {
    final encoded = type1Encrypt(encodeType1CharString(subrs[i]), 4330, 4);
    text('dup $i ${encoded.length} RD ');
    private.add(encoded);
    text(' NP\n');
  }
  text('end\n');
  text('/CharStrings ${charStrings.length} dict dup begin\n');
  for (final entry in charStrings.entries) {
    final encoded = type1Encrypt(encodeType1CharString(entry.value), 4330, 4);
    text('/${entry.key} ${encoded.length} RD ');
    private.add(encoded);
    text(' ND\n');
  }
  text('end\nend\nmark currentfile closefile\n');
  final eexec = type1Encrypt(private.toBytes(), 55665, 4);

  final data = Uint8List(headerBytes.length + eexec.length)
    ..setRange(0, headerBytes.length, headerBytes)
    ..setRange(headerBytes.length, headerBytes.length + eexec.length, eexec);
  return SyntheticType1Font(data, headerBytes.length, eexec.length);
}

/// Wraps a Type1 font program into the PFB format.
Uint8List toPfb(SyntheticType1Font font) {
  final w = _Writer();
  void segment(int type, List<int> bytes) {
    w
      ..uint8(0x80)
      ..uint8(type)
      ..uint8(bytes.length)
      ..uint8(bytes.length >> 8)
      ..uint8(bytes.length >> 16)
      ..uint8(bytes.length >> 24)
      ..bytes(bytes);
  }

  segment(1, font.data.sublist(0, font.length1));
  segment(2, font.data.sublist(font.length1));
  w
    ..uint8(0x80)
    ..uint8(3);
  return w.toBytes();
}
