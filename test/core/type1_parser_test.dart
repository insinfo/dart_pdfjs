// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/fonts_utils.dart';
import 'package:dart_pdfjs/src/core/stream.dart';
import 'package:dart_pdfjs/src/core/type1_parser.dart';
import 'package:test/test.dart';

import 'font_test_helpers.dart';

void main() {
  group('Type1Parser', () {
    test('splits tokens', () {
      final stream = StringStream('/BlueValues[-17 0]noaccess def');
      final parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      expect(parser.getToken(), '/');
      expect(parser.getToken(), 'BlueValues');
      expect(parser.getToken(), '[');
      expect(parser.getToken(), '-17');
      expect(parser.getToken(), '0');
      expect(parser.getToken(), ']');
      expect(parser.getToken(), 'noaccess');
      expect(parser.getToken(), 'def');
      expect(parser.getToken(), isNull);
    });

    test('handles glued tokens', () {
      final stream = StringStream('dup/CharStrings');
      final parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      expect(parser.getToken(), 'dup');
      expect(parser.getToken(), '/');
      expect(parser.getToken(), 'CharStrings');
    });

    test('ignores whitespace', () {
      final stream = StringStream('\nab   c\t');
      final parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      expect(parser.getToken(), 'ab');
      expect(parser.getToken(), 'c');
    });

    test('parses numbers', () {
      final stream = StringStream('123');
      final parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      expect(parser.readNumber(), 123);
    });

    test('parses booleans', () {
      final stream = StringStream('true false');
      final parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      expect(parser.readBoolean(), 1);
      expect(parser.readBoolean(), 0);
    });

    test('parses number arrays', () {
      var stream = StringStream('[1 2]');
      var parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      expect(parser.readNumberArray(), [1, 2]);
      // Variation on spacing.
      stream = StringStream('[ 1 2 ]');
      parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      expect(parser.readNumberArray(), [1, 2]);
    });

    test('skips comments', () {
      final stream = StringStream(
        '%!PS-AdobeFont-1.0: CMSY10 003.002\n'
        '%%Title: CMSY10\n'
        '%Version: 003.002\n'
        'FontDirectory',
      );
      final parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      expect(parser.getToken(), 'FontDirectory');
    });

    test('parses font program', () {
      final stream = StringStream(
        '/ExpansionFactor  99\n'
        '/Subrs 1 array\n'
        'dup 0 1 RD x noaccess put\n'
        'end\n'
        '/CharStrings 46 dict dup begin\n'
        '/.notdef 1 RD x ND\n'
        'end',
      );
      final parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      final program = parser.extractFontProgram(<String, dynamic>{});
      expect(program.charstrings.length, 1);
      expect(program.properties['privateData']['ExpansionFactor'], 99);
    });

    test('parses font header font matrix', () {
      final stream = StringStream(
        '/FontMatrix [0.001 0 0 0.001 0 0 ]readonly def\n',
      );
      final parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      final props = <String, dynamic>{};
      parser.extractFontHeader(props);
      expect(props['fontMatrix'], [0.001, 0, 0, 0.001, 0, 0]);
    });

    test('parses font header encoding', () {
      final stream = StringStream(
        '/Encoding 256 array\n'
        '0 1 255 {1 index exch /.notdef put} for\n'
        'dup 33 /arrowright put\n'
        'readonly def\n',
      );
      final parser = Type1Parser(stream, false, SEAC_ANALYSIS_ENABLED);
      final props = <String, dynamic>{'overridableEncoding': true};
      parser.extractFontHeader(props);
      expect(props['builtInEncoding'][33], 'arrowright');
    });
  });

  group('Type1Parser (Dart port)', () {
    test('parses a named encoding and the font bounding box', () {
      final parser = Type1Parser(
        StringStream(
          '/Encoding StandardEncoding def\n/FontBBox {-10 -250 1000 900}\n',
        ),
        false,
        SEAC_ANALYSIS_ENABLED,
      );
      final props = <String, dynamic>{};
      parser.extractFontHeader(props);
      expect(props['builtInEncoding'][65], 'A');
      expect(props['ascent'], 900);
      expect(props['descent'], -250);
      expect(props['ascentScaled'], isTrue);
    });

    test('reads integers and numbers like JavaScript', () {
      final parser = Type1Parser(
        StringStream('12abc -7 3.5e1 foo'),
        false,
        SEAC_ANALYSIS_ENABLED,
      );
      expect(parser.readInt(), 12);
      expect(parser.readInt(), -7);
      expect(parser.readNumber(), 35);
      expect(parser.readNumber(), isNaN);
    });

    test('decrypts the eexec block and converts charstrings to Type2', () {
      final font = buildType1Font(
        charStrings: {
          '.notdef': [0, 250, 'hsbw', 'endchar'],
          'A': [
            50, 600, 'hsbw', //
            100, 0, 'rmoveto', 400, 0, 'rlineto', -200, 700, 'rlineto',
            'closepath', 'endchar',
          ],
          'B': [50, 500, 'hsbw', 0, 'callsubr', 'endchar'],
          'acute': [0, 333, 'hsbw', 'endchar'],
          'Aacute': [50, 600, 'hsbw', 50, 100, 200, 65, 194, 'seac'],
          'half': [0, 1000, 'hsbw', 1000, 3, 'div', 0, 'rmoveto', 'endchar'],
        },
        encoding: {65: 'A', 66: 'B', 67: 'Aacute'},
        subrs: [
          [100, 100, 'rmoveto', 300, 0, 'rlineto', 'closepath', 'return'],
        ],
        privateEntries: '/StdVW [80] def\n/ForceBold true def\n',
      );
      final eexec = Stream(Uint8List.sublistView(font.data, font.length1));
      final parser = Type1Parser(eexec, true, SEAC_ANALYSIS_ENABLED);
      final props = <String, dynamic>{
        'builtInEncoding': <String?>[...List<String?>.filled(65, null), 'A'],
        'widths': <int, num>{},
        'firstChar': 0,
        'lastChar': 255,
      };
      final program = parser.extractFontProgram(props);

      expect(program.privateData['lenIV'], 4);
      expect(program.privateData['StdVW'], 80);
      expect(program.privateData['ForceBold'], 1);
      expect(program.subrs, hasLength(1));

      final names = program.charstrings.map((c) => c.glyphName).toList();
      expect(names.first, '.notdef');
      expect(names, containsAll(['A', 'B', 'acute', 'Aacute', 'half']));

      final glyphA = program.charstrings.firstWhere((c) => c.glyphName == 'A');
      expect(glyphA.width, 600);
      expect(glyphA.lsb, 50);
      // hsbw is converted into `width lsb hmoveto` (Type2 `28 hi lo` numbers).
      expect(glyphA.charstring.sublist(0, 7), [28, 2, 88, 28, 0, 50, 22]);
      expect(glyphA.charstring.last, 14); // endchar
      // The missing width (from the font dictionary) is replaced.
      expect(props['widths'][65], 600);

      final glyphB = program.charstrings.firstWhere((c) => c.glyphName == 'B');
      // The subroutine is inlined, i.e. there's no callsubr in the output.
      expect(glyphB.charstring, isNot(contains(10)));
      expect(glyphB.charstring, contains(21)); // rmoveto

      final aacute =
          program.charstrings.firstWhere((c) => c.glyphName == 'Aacute');
      // seac: adx is adjusted by `lsb - asb`.
      expect(aacute.seac, [100, 200, 65, 194]);
      expect(aacute.charstring, [28, 2, 88, 28, 0, 50, 22, 14]);

      final half = program.charstrings.firstWhere((c) => c.glyphName == 'half');
      // Non-integer values are encoded as 16.16 fixed point numbers.
      expect(half.charstring, contains(255));
    });

    test('replaces erroneous charstrings with endchar', () {
      final font = buildType1Font(
        charStrings: {
          '.notdef': [0, 250, 'hsbw', 'endchar'],
          // callsubr without an existing subroutine.
          'bad': [0, 500, 'hsbw', 5, 'callsubr', 'endchar'],
        },
        encoding: const {},
      );
      final eexec = Stream(Uint8List.sublistView(font.data, font.length1));
      final program = Type1Parser(eexec, true, SEAC_ANALYSIS_ENABLED)
          .extractFontProgram(<String, dynamic>{});
      final bad = program.charstrings.firstWhere((c) => c.glyphName == 'bad');
      expect(bad.charstring, [14]);
    });
  });
}
