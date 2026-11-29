// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Tests for the font file conversion/repair code of `fonts.dart` (TrueType
// sanitizing, Type1 and CFF to OpenType conversion), the standard font
// metrics and, when the (git-ignored) PDF.js reference checkout is present,
// the fonts of `test/font/*_spec.js` and `external/standard_fonts`.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/cff_parser.dart';
import 'package:dart_pdfjs/src/core/cmap.dart';
import 'package:dart_pdfjs/src/core/encodings.dart';
import 'package:dart_pdfjs/src/core/fonts.dart';
import 'package:dart_pdfjs/src/core/metrics.dart';
import 'package:dart_pdfjs/src/core/opentype_file_builder.dart';
import 'package:dart_pdfjs/src/core/standard_fonts.dart';
import 'package:dart_pdfjs/src/core/stream.dart';
import 'package:dart_pdfjs/src/core/to_unicode_map.dart';
import 'package:test/test.dart';

import 'font_test_helpers.dart';

Map<String, dynamic> simpleProperties({
  String type = 'TrueType',
  String? subtype,
  int flags = 32,
  Map<int, String>? differences,
  BaseToUnicodeMap? toUnicode,
  Map<int, num>? widths,
  bool hasEncoding = false,
  String? baseEncodingName,
  List<String> defaultEncoding = standardEncoding,
}) {
  return <String, dynamic>{
    'loadedName': 'g_d0_f1',
    'type': type,
    'subtype': subtype,
    'flags': flags,
    'differences': differences ?? <int, String>{},
    'defaultEncoding': defaultEncoding,
    'baseEncodingName': baseEncodingName,
    'hasEncoding': hasEncoding,
    'toUnicode': toUnicode ?? ToUnicodeMap(<int, String>{}),
    'widths': widths ?? <int, num>{},
    'defaultWidth': 0,
    'firstChar': 0,
    'lastChar': 255,
    'fontMatrix': const [0.001, 0, 0, 0.001, 0, 0],
    'bbox': const [0, -200, 1000, 800],
    'ascent': 800,
    'descent': -200,
    'capHeight': 700,
    'xHeight': 500,
    'italicAngle': 0,
    'composite': false,
  };
}

const _square = SyntheticGlyph([(0, 0), (500, 0), (500, 700), (0, 700)]);
const _triangle = SyntheticGlyph([(0, 0), (300, 700), (600, 0)]);
const _diamond = SyntheticGlyph([(300, 0), (600, 350), (300, 700), (0, 350)]);

SyntheticType1Font buildTestType1Font() {
  return buildType1Font(
    charStrings: {
      '.notdef': [0, 250, 'hsbw', 'endchar'],
      'A': [
        50, 600, 'hsbw', //
        100, 0, 'rmoveto', 400, 0, 'rlineto', -200, 700, 'rlineto',
        'closepath', 'endchar',
      ],
      'B': [50, 500, 'hsbw', 0, 'callsubr', 'endchar'],
      'acute': [
        0, 333, 'hsbw', //
        100, 600, 'rmoveto', 100, 100, 'rlineto', 50, -50, 'rlineto',
        'closepath', 'endchar',
      ],
      'Aacute': [50, 600, 'hsbw', 50, 100, 200, 65, 194, 'seac'],
    },
    encoding: {65: 'A', 66: 'B', 67: 'Aacute', 194: 'acute'},
    subrs: [
      [
        100,
        100,
        'rmoveto',
        300,
        0,
        'rlineto',
        0,
        300,
        'rlineto',
        'closepath',
        'return'
      ],
    ],
  );
}

int glyphIdOf(Font font, int charCode) {
  final tables = readFontTables(font.data as Uint8List);
  final fontChar = font.charsToGlyphs(String.fromCharCode(charCode)).single;
  return lookupCmapFormat4(tables['cmap']!, fontChar.fontChar.codeUnitAt(0))!;
}

int uint16At(Uint8List data, int offset) =>
    ByteData.sublistView(data).getUint16(offset);

int int16At(Uint8List data, int offset) =>
    ByteData.sublistView(data).getInt16(offset);

void main() {
  group('TrueType repair (checkAndRepair)', () {
    test('rebuilds the font, moving the glyphs to the private use area', () {
      final props = simpleProperties(
        toUnicode: ToUnicodeMap(<int, String>{0x41: 'A', 0x42: 'B'}),
      );
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle, _diamond],
          cmap: {0x41: 1, 0x42: 2},
          advanceWidths: [500, 600, 700],
        )),
        props,
      );

      expect(font.missingFile, isFalse);
      expect(font.type, 'TrueType');
      expect(font.isOpenType, isFalse);
      expect(font.psName, 'Synthetic');
      expect(font.ascent, closeTo(0.8, 1e-9));
      expect(font.descent, closeTo(-0.2, 1e-9));
      expect(font.lineGap, 0);
      expect(font.lineHeight, closeTo(1.0, 1e-9));

      final data = font.data as Uint8List;
      final tables = readFontTables(data);
      expect(
        tables.keys,
        containsAll(['OS/2', 'cmap', 'glyf', 'head', 'hhea', 'hmtx', 'loca']),
      );
      expect(tables.keys, containsAll(['maxp', 'name', 'post']));

      // The glyph 0 is duplicated and appended.
      expect(uint16At(tables['maxp']!, 4), 4);
      expect(tables['loca']!.length, (4 + 1) * 2);
      // The hmtx table is extended for the duplicated glyph.
      expect(tables['hmtx']!.length, 3 * 4 + 2);
      // The 'post' table is replaced by a version 3.0 one.
      expect(ByteData.sublistView(tables['post']!).getUint32(0), 0x00030000);
      // The OS/2 table is created.
      expect(uint16At(tables['OS/2']!, 0), 3);

      final glyphA = font.charsToGlyphs('A').single;
      expect(glyphA.isInFont, isTrue);
      expect(glyphA.fontChar.codeUnitAt(0), 0xe000);
      expect(glyphA.unicode, 'A');
      expect(font.charsToGlyphs('B').single.fontChar.codeUnitAt(0), 0xe001);
      expect(glyphIdOf(font, 0x41), 1);
      expect(glyphIdOf(font, 0x42), 2);
      // The unicode values are added to the cmap too (bug 1778484).
      expect(lookupCmapFormat4(tables['cmap']!, 0x41), 1);

      expect(font.charsToGlyphs('Z').single.isInFont, isFalse);

      // The repaired font can be rendered.
      final path = font.renderer.getPathJs(glyphA.fontChar);
      expect(path, isNotEmpty);
    });

    test('skips empty glyphs and invalid glyph data', () {
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, SyntheticGlyph.empty(), _triangle],
          cmap: {0x41: 1, 0x42: 2},
        )),
        simpleProperties(),
      );
      expect(font.missingFile, isFalse);
      expect(font.charsToGlyphs('A').single.isInFont, isFalse);
      expect(font.charsToGlyphs('B').single.isInFont, isTrue);
    });

    test('maps the char codes through the encoding for (3, 1) cmaps', () {
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle, _diamond],
          cmap: {0x41: 1, 0x42: 2},
        )),
        simpleProperties(
          hasEncoding: true,
          baseEncodingName: 'WinAnsiEncoding',
          differences: {0x30: 'B'},
        ),
      );
      expect(glyphIdOf(font, 0x30), 2);
      expect(glyphIdOf(font, 0x41), 1);
      expect(font.charsToGlyphs('1').single.isInFont, isFalse);
    });

    test('uses the (3, 0) cmap of symbolic fonts', () {
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle],
          cmap: {0xf041: 1},
          cmapEncodingId: 0,
        )),
        simpleProperties(flags: 4),
      );
      expect(font.isSymbolicFont, isTrue);
      expect(glyphIdOf(font, 0x41), 1);
    });

    test('fixes the head table version and the loca table length', () {
      final props = simpleProperties();
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle],
          cmap: {0x41: 1},
          headVersion: 0x00020000,
          extraLocaBytes: Uint8List(6),
        )),
        props,
      );
      expect(font.missingFile, isFalse);
      final tables = readFontTables(font.data as Uint8List);
      expect(ByteData.sublistView(tables['head']!).getUint32(0), 0x00010000);
      expect(tables['loca']!.length, (3 + 1) * 2);
      expect(glyphIdOf(font, 0x41), 1);
    });

    test('uses long loca offsets', () {
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle],
          cmap: {0x41: 1},
          indexToLocFormat: 1,
        )),
        simpleProperties(),
      );
      expect(font.missingFile, isFalse);
      final tables = readFontTables(font.data as Uint8List);
      expect(tables['loca']!.length, (3 + 1) * 4);
      expect(glyphIdOf(font, 0x41), 1);
    });

    test('scales the metrics with the font units', () {
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle],
          cmap: {0x41: 1},
          unitsPerEm: 2048,
          ascent: 1638,
          descent: -410,
          lineGap: 67,
        )),
        simpleProperties(),
      );
      expect(font.ascent, closeTo(1638 / 2048, 1e-9));
      expect(font.descent, closeTo(-410 / 2048, 1e-9));
      expect(font.lineGap, closeTo(67 / 2048, 1e-9));
      expect(font.lineHeight, closeTo((1638 + 410 + 67) / 2048, 1e-9));
    });

    test('validates an existing OS/2 table', () {
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle],
          cmap: {0x41: 1},
          includeOS2: true,
        )),
        simpleProperties(),
      );
      final os2 = readFontTables(font.data as Uint8List)['OS/2']!;
      // fsType is reset.
      expect(uint16At(os2, 8), 0);
    });

    test('complements a function definition without ENDF (font_fpgm)', () {
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle],
          cmap: {0x41: 1},
          // PUSHB[0] 0, FDEF, PUSHB[0] 1 (truncated in the middle of the
          // function).
          fpgm: Uint8List.fromList([0xb0, 0x00, 0x2c, 0xb0, 0x01]),
        )),
        simpleProperties(),
      );
      expect(font.missingFile, isFalse);
      final fpgm = readFontTables(font.data as Uint8List)['fpgm']!;
      expect(fpgm.length % 4, 0);
      expect(fpgm.sublist(0, 7), [0xb0, 0x00, 0x2c, 0xb0, 0x01, 0x22, 0x2d]);
    });

    test('drops the hinting tables when they use undefined functions', () {
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [
            _square,
            SyntheticGlyph([(0, 0), (300, 700), (600, 0)],
                instructions: [0x4b]),
          ],
          cmap: {0x41: 1},
          // PUSHB[0] 5, CALL -- the function 5 isn't defined.
          fpgm: Uint8List.fromList([0xb0, 0x05, 0x2b, 0x00]),
          prep: Uint8List.fromList([0x4b, 0x00, 0x00, 0x00]),
        )),
        simpleProperties(),
      );
      expect(font.missingFile, isFalse);
      final tables = readFontTables(font.data as Uint8List);
      expect(tables.containsKey('fpgm'), isFalse);
      expect(tables.containsKey('prep'), isFalse);
      // The glyph instructions are removed, since the hints are invalid.
      final loca = tables['loca']!, glyf = tables['glyf']!;
      final start = uint16At(loca, 2) * 2;
      expect(uint16At(glyf, start + 12), 0); // instructionLength
      expect(glyphIdOf(font, 0x41), 1);
    });

    test('maps CIDs through the cidToGidMap of composite fonts', () {
      final props = simpleProperties(type: 'CIDFontType2')
        ..['composite'] = true
        ..['cMap'] = IdentityCMap(false, 2)
        ..['cidToGidMap'] = <int, int>{1: 2, 2: 1}
        ..['toUnicode'] = IdentityToUnicodeMap(0, 0xffff);
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle, _diamond],
          cmap: {0x41: 1},
        )),
        props,
      );
      expect(font.missingFile, isFalse);
      expect(font.type, 'CIDFontType2');
      final tables = readFontTables(font.data as Uint8List);
      final glyphs = font.charsToGlyphs(String.fromCharCodes([0, 1, 0, 2]));
      expect(glyphs, hasLength(2));
      expect(glyphs.every((glyph) => glyph.isInFont), isTrue);
      expect(
          lookupCmapFormat4(tables['cmap']!, glyphs[0].fontChar.codeUnitAt(0)),
          2);
      expect(
          lookupCmapFormat4(tables['cmap']!, glyphs[1].fontChar.codeUnitAt(0)),
          1);
      // The CID 3 has no glyph.
      expect(font.charToGlyph(3).isInFont, isFalse);
    });

    test('maps CIDs directly to glyph ids without a cidToGidMap', () {
      final props = simpleProperties(type: 'CIDFontType2')
        ..['composite'] = true
        ..['cMap'] = IdentityCMap(false, 2)
        ..['toUnicode'] = IdentityToUnicodeMap(0, 0xffff);
      final font = Font(
        'Synthetic',
        Stream(buildTrueTypeFont(
          glyphs: const [_square, _triangle, _diamond],
          cmap: {0x41: 1},
        )),
        props,
      );
      final tables = readFontTables(font.data as Uint8List);
      final glyph = font.charToGlyph(2);
      expect(glyph.isInFont, isTrue);
      expect(
          lookupCmapFormat4(tables['cmap']!, glyph.fontChar.codeUnitAt(0)), 2);
    });

    test('selects a font of a TrueType collection', () {
      final first = buildTrueTypeFont(
        glyphs: const [_square, _triangle],
        cmap: {0x41: 1},
        name: 'First',
      );
      final second = buildTrueTypeFont(
        glyphs: const [_square, _triangle, _diamond],
        cmap: {0x41: 2},
        name: 'Second',
      );
      final ttc = BytesBuilder()
        ..add('ttcf'.codeUnits)
        ..add([0, 1, 0, 0, 0, 0, 0, 2]);
      final headerLength = 12 + 2 * 4;
      final offsets = [headerLength, headerLength + first.length];
      for (final offset in offsets) {
        ttc.add([
          offset >> 24,
          offset >> 16 & 0xff,
          offset >> 8 & 0xff,
          offset & 0xff
        ]);
      }
      final bytes = Uint8List.fromList([...ttc.toBytes(), ...first, ...second]);
      // Adjust the table offsets, which are relative to the collection.
      final view = ByteData.sublistView(bytes);
      for (final start in offsets) {
        final numTables = view.getUint16(start + 4);
        for (var i = 0; i < numTables; i++) {
          final p = start + 12 + i * 16 + 8;
          view.setUint32(p, view.getUint32(p) + start);
        }
      }

      final font = Font('Second', Stream(bytes), simpleProperties());
      expect(font.missingFile, isFalse);
      expect(font.psName, 'Second');
      expect(glyphIdOf(font, 0x41), 2);
    });
  });

  group('Type1 conversion (Type1Font)', () {
    Font buildFont(Uint8List data, Map<String, dynamic> props) =>
        Font('Synthetic', Stream(data), props);

    void expectConvertedType1(Font font, Map<String, dynamic> props) {
      expect(font.missingFile, isFalse);
      expect(font.mimetype, 'font/opentype');
      expect(font.type, 'Type1');
      final data = font.data as Uint8List;
      expect(String.fromCharCodes(data.sublist(0, 4)), 'OTTO');
      final tables = readFontTables(data);
      expect(
        tables.keys,
        containsAll(['CFF ', 'OS/2', 'cmap', 'head', 'hhea', 'hmtx']),
      );
      expect(tables.keys, containsAll(['maxp', 'name', 'post']));

      // .notdef + the five glyphs of the font program (including its own
      // .notdef glyph).
      expect(uint16At(tables['maxp']!, 4), 6);
      expect(uint16At(tables['hhea']!, 34), 6);

      // The CFF data can be parsed again.
      final cff = CFFParser(tables['CFF ']!, <String, dynamic>{}, true).parse();
      expect(cff.charStrings!.count, 6);
      expect(cff.charset!.charset, contains('Aacute'));

      expect(props['builtInEncoding'][65], 'A');
      expect(props['fixedPitch'], isFalse);
      // The missing widths are taken from the font program.
      expect(font.widths[65], 600);
      expect(font.widths[66], 500);

      final glyphA = font.charsToGlyphs('A').single;
      expect(glyphA.isInFont, isTrue);
      expect(glyphA.width, 600);
      expect(glyphA.fontChar.codeUnitAt(0), greaterThanOrEqualTo(0xe000));
      expect(glyphIdOf(font, 0x41), 2); // [.notdef, .notdef, A, ...]

      // hmtx: the widths of the charstrings.
      final hmtx = tables['hmtx']!;
      expect(uint16At(hmtx, 2 * 4), 600);

      // The toUnicode map is completed with the built-in encoding.
      expect(font.toUnicode.get(67), 'Á');

      // seac glyphs are rendered with an accent.
      final aacute = font.charsToGlyphs('C').single;
      expect(aacute.isInFont, isTrue);
      final accent = aacute.accent as Map<String, dynamic>;
      expect((accent['offset'] as Map)['x'], closeTo(0.1, 1e-9));
      expect((accent['offset'] as Map)['y'], closeTo(0.2, 1e-9));
      expect(font.seacMap, isA<Map<int, SeacInfo>>());
      final seac = (font.seacMap as Map<int, SeacInfo>)[67]!;
      expect(aacute.fontChar.codeUnitAt(0), seac.baseFontCharCode);
      expect(lookupCmapFormat4(tables['cmap']!, seac.baseFontCharCode), 2);

      final path = font.renderer.getPathJs(glyphA.fontChar);
      expect(path, isNotEmpty);
    }

    test('converts a Type1 font program', () {
      final type1 = buildTestType1Font();
      final props = simpleProperties(type: 'Type1', flags: 4)
        ..['length1'] = type1.length1
        ..['length2'] = type1.length2;
      final font = buildFont(type1.data, props);
      expectConvertedType1(font, props);
    });

    test('converts a Type1 font program with PFB headers', () {
      final type1 = buildTestType1Font();
      final props = simpleProperties(type: 'Type1', flags: 4);
      final font = buildFont(toPfb(type1), props);
      expectConvertedType1(font, props);
    });

    test('recovers from an invalid Length1 entry', () {
      final type1 = buildTestType1Font();
      final props = simpleProperties(type: 'Type1', flags: 4)
        ..['length1'] = type1.length1 + 37
        ..['length2'] = type1.length2;
      final font = buildFont(type1.data, props);
      expectConvertedType1(font, props);
    });

    test('falls back to Type1 for MMType1 fonts', () {
      final type1 = buildTestType1Font();
      final props = simpleProperties(type: 'MMType1')
        ..['length1'] = type1.length1;
      final font = buildFont(type1.data, props);
      expect(font.missingFile, isFalse);
      expect(font.type, 'MMType1');
      expect(glyphIdOf(font, 0x41), 2);
    });

    test('uses the font dictionary encoding over the built-in one', () {
      final type1 = buildTestType1Font();
      final props = simpleProperties(
        type: 'Type1',
        hasEncoding: true,
        differences: {0x61: 'B'},
      )..['length1'] = type1.length1;
      final font = buildFont(type1.data, props);
      expect(glyphIdOf(font, 0x61), 3);
      expect(glyphIdOf(font, 0x41), 2); // StandardEncoding
    });
  });

  group('CFF conversion (CFFFont)', () {
    Uint8List cffProgram() {
      final type1 = buildTestType1Font();
      final props = simpleProperties(type: 'Type1')
        ..['length1'] = type1.length1;
      final font = Font('Synthetic', Stream(type1.data), props);
      return Uint8List.fromList(
        readFontTables(font.data as Uint8List)['CFF ']!,
      );
    }

    test('converts a bare CFF font program (Type1C)', () {
      final props = simpleProperties(type: 'Type1', subtype: 'Type1C');
      final font = Font('SyntheticC', Stream(cffProgram()), props);
      expect(font.missingFile, isFalse);
      expect(font.subtype, 'Type1C');
      final data = font.data as Uint8List;
      expect(String.fromCharCodes(data.sublist(0, 4)), 'OTTO');
      final tables = readFontTables(data);
      // The first glyph is duplicated by `CFFFont`.
      expect(uint16At(tables['maxp']!, 4), 7);
      expect(props['builtInEncoding'][65], 'A');
      expect(font.charsToGlyphs('A').single.isInFont, isTrue);
      expect(glyphIdOf(font, 0x41), 2);
      expect(font.renderer.getPathJs(font.charsToGlyphs('A').single.fontChar),
          isNotEmpty);
    });

    test('converts an OpenType (CFF-based) font file', () {
      final otf = OpenTypeFileBuilder('OTTO')..addTable('CFF ', cffProgram());
      final props = simpleProperties(type: 'OpenType');
      final font = Font('SyntheticOTF', Stream(otf.toArray()), props);
      expect(font.missingFile, isFalse);
      expect(font.type, 'OpenType');
      expect(glyphIdOf(font, 0x41), 2);
    });
  });

  group('standard font metrics', () {
    test('provides the glyph widths of the standard 14 fonts', () {
      final metrics = getMetrics();
      expect(metrics.keys, hasLength(14));
      expect(metrics['Courier'], 600);
      expect(metrics['Helvetica']['A'], 667);
      expect(metrics['Helvetica']['space'], 278);
      expect(metrics['Times-Roman']['space'], 250);
      expect(metrics['ZapfDingbats']['a1'], 974);
    });

    test('provides the basic metrics of the standard 14 fonts', () {
      final metrics = getFontBasicMetrics();
      expect(metrics.keys, hasLength(14));
      expect(metrics['Helvetica']!.ascent, 718);
      expect(metrics['Helvetica']!.descent, -207);
      expect(metrics['Times-Bold']!.capHeight, 676);
      expect(metrics['Courier']!.xHeight, -426);
      expect(metrics['Symbol']!.ascent, isNaN);
    });

    test('uses the basic metrics for non-embedded standard fonts', () {
      final props = simpleProperties(type: 'Type1')
        ..remove('ascent')
        ..remove('descent')
        ..remove('capHeight');
      final font = Font('Arial,Bold', null, props);
      expect(font.missingFile, isTrue);
      expect(font.loadedName, 'Helvetica');
      expect(font.bold, isTrue);
      expect(font.ascent, closeTo(0.718, 1e-9));
      expect(font.descent, closeTo(-0.207, 1e-9));
      expect(font.capHeight, closeTo(0.718, 1e-9));
    });

    test('keeps the descriptor metrics when they exist', () {
      final font = Font('Helvetica', null, simpleProperties(type: 'Type1'));
      expect(font.ascent, closeTo(0.8, 1e-9));
    });

    test('maps the Symbol and ZapfDingbats encodings', () {
      final symbol = Font('Symbol', null, simpleProperties(type: 'Type1'));
      expect(symbol.toFontChar[0x61], 0x03b1); // alpha
      final dingbats =
          Font('ZapfDingbats', null, simpleProperties(type: 'Type1'));
      expect(dingbats.toFontChar[0x21], 0x2701); // a1
    });

    test('builds a glyph map for non-embedded standard CID fonts', () {
      final props = simpleProperties(type: 'CIDFontType2')
        ..['composite'] = true
        ..['cidEncoding'] = 'Identity-H'
        ..['cMap'] = IdentityCMap(false, 2)
        ..['toUnicode'] = IdentityToUnicodeMap(0, 0xffff);
      final font = Font('Arial', null, props);
      expect(font.missingFile, isTrue);
      expect(font.toFontChar[3], getGlyphMapForStandardFonts()[3]);
      expect(font.charToGlyph(3).fontChar, ' ');
    });

    test('replaces .notdef glyphs of non-embedded Type1 fonts by spaces', () {
      final props = simpleProperties(type: 'Type1', widths: {0x41: 667});
      final font = Font('Helvetica', null, props);
      // Char code 1 is undefined in StandardEncoding.
      final glyph = font.charToGlyph(1);
      expect(glyph.fontChar, ' ');
      expect(glyph.unicode, ' ');
    });
  });

  group('reference fonts', () {
    final serif = readReferenceFile(
      'standard_fonts/FoxitSerif.pfb',
    );
    // NOTE: The Foxit "pfb" files are actually bare CFF font programs.
    test('converts FoxitSerif.pfb', () {
      final props = simpleProperties(type: 'Type1');
      final font = Font('FoxitSerif', Stream(serif!), props);
      expect(font.missingFile, isFalse);
      expect(font.subtype, 'Type1C');
      final glyph = font.charsToGlyphs('A').single;
      expect(glyph.isInFont, isTrue);
      expect(font.renderer.getPathJs(glyph.fontChar), isNotEmpty);
    }, skip: serif == null ? 'The PDF.js reference fonts are missing' : false);

    final symbol = readReferenceFile(
      'standard_fonts/FoxitSymbol.pfb',
    );
    test('converts FoxitSymbol.pfb (symbolic font)', () {
      // As done by PDF.js for the standard font data.
      final props = simpleProperties(
        type: 'Type1',
        flags: 4,
        defaultEncoding: symbolSetEncoding,
      )..['isInternalFont'] = true;
      final font = Font('FoxitSymbol', Stream(symbol!), props);
      expect(font.missingFile, isFalse);
      expect(font.charsToGlyphs('a').single.isInFont, isTrue);
    }, skip: symbol == null ? 'The PDF.js reference fonts are missing' : false);

    final liberation = readReferenceFile(
      'standard_fonts/LiberationSans-Regular.ttf',
    );
    test('repairs LiberationSans-Regular.ttf', () {
      final props = simpleProperties(
        hasEncoding: true,
        baseEncodingName: 'WinAnsiEncoding',
        defaultEncoding: winAnsiEncoding,
      );
      final font = Font('LiberationSans', Stream(liberation!), props);
      expect(font.missingFile, isFalse);
      expect(font.psName, 'LiberationSans');
      final glyph = font.charsToGlyphs('A').single;
      expect(glyph.isInFont, isTrue);
      expect(font.renderer.getPathJs(glyph.fontChar), isNotEmpty);
      expect(font.charsToGlyphs('\u0080').single.isInFont, isTrue); // Euro
    },
        skip: liberation == null
            ? 'The PDF.js reference fonts are missing'
            : false);

    Map<String, Uint8List>? specFonts(String specFile) {
      final file = File('$pdfjsReferencePath/font/$specFile');
      if (!file.existsSync()) {
        return null;
      }
      final source = file.readAsStringSync();
      final fonts = <String, Uint8List>{};
      final regExp = RegExp(
        r'const (font\d+) = Uint8Array\.fromBase64\(\s*//[^\n]*\n\s*"([^"]+)"',
      );
      for (final match in regExp.allMatches(source)) {
        fonts[match.group(1)!] = base64.decode(match.group(2)!);
      }
      return fonts;
    }

    Map<String, dynamic> specProperties(String type) {
      return <String, dynamic>{
        'loadedName': 'font',
        'type': type,
        'differences': <int, String>{},
        'defaultEncoding': <String>[],
        if (type == 'CIDFontType2') ...{
          'cMap': IdentityCMap(false, 2),
          'composite': true,
        },
        'toUnicode': ToUnicodeMap(<int, String>{}),
        'xHeight': 0,
        'capHeight': 0,
        'italicAngle': 0,
      };
    }

    final os2Fonts = specFonts('font_os2_spec.js');
    group('font_os2', () {
      test('has invalid version number', () {
        final font = Font(
          'font',
          Stream(os2Fonts!['font2154']!),
          specProperties('TrueType'),
          <String, dynamic>{},
        );
        expect(font.missingFile, isFalse);
        final os2 = readFontTables(font.data as Uint8List)['OS/2']!;
        expect(uint16At(os2, 0), 3);
      });

      test('has invalid selection attributes presence', () {
        final font = Font(
          'font',
          Stream(os2Fonts!['font1282']!),
          specProperties('CIDFontType2'),
          <String, dynamic>{},
        );
        expect(font.missingFile, isFalse);
        final os2 = readFontTables(font.data as Uint8List)['OS/2']!;
        expect(uint16At(os2, 0), 3);
      });
    }, skip: os2Fonts == null ? 'The PDF.js test fonts are missing' : false);

    final postFonts = specFonts('font_post_spec.js');
    group('font_post', () {
      void expectPostVersion3(Font font) {
        expect(font.missingFile, isFalse);
        final post = readFontTables(font.data as Uint8List)['post']!;
        expect(ByteData.sublistView(post).getUint32(0), 0x00030000);
      }

      test('has invalid version number', () {
        expectPostVersion3(Font(
          'font',
          Stream(postFonts!['font2109']!),
          specProperties('CIDFontType2'),
          <String, dynamic>{},
        ));
      });

      test('has invalid glyph name indexes', () {
        expectPostVersion3(Font(
          'font',
          Stream(postFonts!['font2189']!),
          specProperties('TrueType'),
          <String, dynamic>{},
        ));
      });

      test('has right amount of glyphs specified', () {
        expectPostVersion3(Font(
          'font',
          Stream(postFonts!['font2374']!),
          specProperties('TrueType'),
          <String, dynamic>{},
        ));
      });
    }, skip: postFonts == null ? 'The PDF.js test fonts are missing' : false);

    final fpgmFonts = specFonts('font_fpgm_spec.js');
    group('font_fpgm', () {
      test('table was truncated in the middle of functions', () {
        final font = Font(
          'font',
          Stream(fpgmFonts!['font2324']!),
          specProperties('CIDFontType2'),
          <String, dynamic>{},
        );
        expect(font.missingFile, isFalse);
        final fpgm = readFontTables(font.data as Uint8List)['fpgm']!;
        // Ignoring the (zero, i.e. SVTCA[0]) padding, the last instruction
        // must be ENDF.
        var end = fpgm.length;
        while (end > 0 && fpgm[end - 1] == 0) {
          end--;
        }
        expect(fpgm[end - 1], 0x2d);
      });
    }, skip: fpgmFonts == null ? 'The PDF.js test fonts are missing' : false);
  });
}
