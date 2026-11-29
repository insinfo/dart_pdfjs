import 'package:test/test.dart';

import 'package:dart_pdfjs/src/core/core_utils.dart';

void main() {
  group('validateFontName', () {
    test('accepts CSS custom identifiers and quoted names', () {
      expect(validateFontName('Helvetica'), isTrue);
      expect(validateFontName('Liberation Sans'), isTrue);
      expect(validateFontName(r'Font\ Name'), isTrue);
      expect(validateFontName('"Times New Roman"'), isTrue);
      expect(validateFontName("'Courier New'"), isTrue);
    });

    test('rejects invalid custom identifiers', () {
      expect(validateFontName('123Font'), isFalse);
      expect(validateFontName('-5Font'), isFalse);
      expect(validateFontName('--Font'), isFalse);
      expect(validateFontName('Bad;Font'), isFalse);
      expect(validateFontName('Bad(Font)'), isFalse);
    });

    test('rejects unescaped matching quotes inside quoted strings', () {
      expect(validateFontName('"Bad " Font"'), isFalse);
      expect(validateFontName("'Bad ' Font'"), isFalse);
      expect(validateFontName(r'"Good \" Font"'), isTrue);
    });
  });

  group('validateCSSFont', () {
    test('converts numeric weights like JavaScript', () {
      final info = <String, dynamic>{
        'fontFamily': 'Myriad Pro',
        'fontWeight': 700.0,
        'italicAngle': 12.0,
      };
      expect(validateCSSFont(info), isTrue);
      expect(info['fontWeight'], '700');
      expect(info['italicAngle'], '12');
    });

    test('falls back on invalid weights and angles', () {
      final info = <String, dynamic>{
        'fontFamily': 'Arial',
        'fontWeight': 0,
        'italicAngle': double.nan,
      };
      expect(validateCSSFont(info), isTrue);
      expect(info['fontWeight'], '400');
      expect(info['italicAngle'], '14');
      info['italicAngle'] = '-12.5deg';
      expect(validateCSSFont(info), isTrue);
      expect(info['italicAngle'], '-12.5deg');
      info['italicAngle'] = 120;
      expect(validateCSSFont(info), isTrue);
      expect(info['italicAngle'], '14');
    });
  });
}
