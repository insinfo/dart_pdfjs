import 'package:dart_pdfjs/src/shared/js_compat.dart';
import 'package:test/test.dart';

void main() {
  test('jsStringToNumber follows Number()', () {
    expect(jsStringToNumber(''), 0);
    expect(jsStringToNumber('  \n'), 0);
    expect(jsStringToNumber(' 12.5 '), 12.5);
    expect(jsStringToNumber('0x1F'), 31);
    expect(jsStringToNumber('0b101'), 5);
    expect(jsStringToNumber('-Infinity'), double.negativeInfinity);
    expect(jsStringToNumber('.5e1'), 5);
    expect(jsStringToNumber('12px').isNaN, isTrue);
    expect(jsStringToNumber('-0x10').isNaN, isTrue);
    expect(jsStringToNumber('NaN').isNaN, isTrue);
  });

  test('jsParseFloat and jsParseInt read numeric prefixes', () {
    expect(jsParseFloat('  3.14abc'), 3.14);
    expect(jsParseFloat('-Infinityx'), double.negativeInfinity);
    expect(jsParseFloat('0x10'), 0);
    expect(jsParseFloat('').isNaN, isTrue);
    expect(jsParseInt(' 42.9'), 42);
    expect(jsParseInt('-0x1A'), -26);
    expect(jsParseInt('x1').isNaN, isTrue);
  });

  test('jsNumberToString prints like Number.prototype.toString', () {
    expect(jsNumberToString(5.0), '5');
    expect(jsNumberToString(-0.0), '0');
    expect(jsNumberToString(0.1), '0.1');
    expect(jsNumberToString(1e21), '1e+21');
    expect(jsNumberToString(123456789012345680000.0), '123456789012345680000');
    expect(jsNumberToString(double.nan), 'NaN');
    expect(jsNumberToString(double.negativeInfinity), '-Infinity');
    expect(jsToString(null), 'null');
    expect(jsToString(2.0), '2');
  });

  test('jsToFixed, jsTrunc and jsSign match Math/Number helpers', () {
    expect(jsToFixed(1.005, 2), '1.00');
    expect(jsToFixed(0.5, 0), '1');
    expect(jsToFixed(-0.0, 1), '0.0');
    expect(jsTrunc(-4.7), -4);
    expect(jsSign(-3), -1);
    expect(jsSign(0), 0);
    expect(jsSign(double.nan).isNaN, isTrue);
  });

  test('jsTruthy and jsToNumber coerce values', () {
    expect(jsTruthy(0), isFalse);
    expect(jsTruthy(double.nan), isFalse);
    expect(jsTruthy(''), isFalse);
    expect(jsTruthy('0'), isTrue);
    expect(jsTruthy(<int>[]), isTrue);
    expect(jsToNumber(null), 0);
    expect(jsToNumber(true), 1);
    expect(jsToNumber(<int>[]).isNaN, isTrue);
  });

  test('jsLocalDate mirrors the Date constructor', () {
    expect(jsLocalDate(99, 0), DateTime(1999));
    expect(jsLocalDate(2020, 12, 1), DateTime(2021));
    expect(jsLocalDate(2020, 1, 30), DateTime(2020, 3, 1));
    expect(jsDay(DateTime(2007, 4, 15)), 0);
    expect(jsDay(DateTime(2007, 4, 21)), 6);
  });

  test('jsValueToString mirrors String()', () {
    expect(jsValueToString(null), 'null');
    expect(jsValueToString(3.0), '3');
    expect(jsValueToString(true), 'true');
    expect(
        jsValueToString(<Object?>[
          1,
          null,
          'a',
          <Object?>[2.5, 3]
        ]),
        '1,,a,2.5,3');
    expect(
      jsValueToString(DateTime(2007, 4, 15, 3, 14, 15)),
      startsWith('Sun Apr 15 2007 03:14:15 GMT'),
    );
  });

  test('jsSubstring clamps and swaps the indices', () {
    expect(jsSubstring('hello', 1, 3), 'el');
    expect(jsSubstring('hello', 3, 1), 'el');
    expect(jsSubstring('hello', -2, 99), 'hello');
    expect(jsSubstring('hello', double.nan, 2), 'he');
    expect(jsSubstring('hello', 2), 'llo');
    expect(jsSubstring('hello', 1.7, 3.2), 'el');
  });

  test('jsRound rounds halves towards +Infinity', () {
    expect(jsRound(2.5), 3);
    expect(jsRound(-2.5), -2);
    expect(jsRound(-2.6), -3);
    expect(jsRound(0.49999999999999994), 0);
    expect(jsRound(-0.2).isNegative, isTrue);
    expect(jsRound(double.nan).isNaN, isTrue);
    expect(jsRound(double.infinity), double.infinity);
  });

  test('jsSumPrecise sums exactly', () {
    expect(jsSumPrecise(<num>[0.1, 0.2]), 0.30000000000000004);
    expect(jsSumPrecise(<num>[1e20, 0.1, -1e20]), 0.1);
    expect(jsSumPrecise(<num>[1, 2, 3]), 6);
    expect(jsSumPrecise(<num>[1e308, 1e308, -1e308]), 1e308);
    expect(jsSumPrecise(<num>[1e308, 1e308]), double.infinity);
    expect(jsSumPrecise(<num>[]).isNegative, isTrue);
    expect(jsSumPrecise(<num>[-0.0, -0.0]).isNegative, isTrue);
    expect(jsSumPrecise(<num>[-0.0, 0]).isNegative, isFalse);
    expect(jsSumPrecise(<num>[double.infinity, 1]), double.infinity);
    expect(
      jsSumPrecise(<num>[double.infinity, double.negativeInfinity]).isNaN,
      isTrue,
    );
    expect(jsSumPrecise(<num>[double.nan, 1]).isNaN, isTrue);
  });

  test('jsDateParse follows V8 for the ES format', () {
    expect(jsDateParse('2020-01-02'), DateTime.utc(2020, 1, 2).toLocal());
    expect(jsDateParse('2020-01'), DateTime.utc(2020).toLocal());
    expect(jsDateParse('2020-01-02T03:04'), DateTime(2020, 1, 2, 3, 4));
    expect(
      jsDateParse('2020-01-02T03:04:05.678Z'),
      DateTime.utc(2020, 1, 2, 3, 4, 5, 678).toLocal(),
    );
    expect(
      jsDateParse('2020-01-02T03:04:05+0100'),
      DateTime.utc(2020, 1, 2, 2, 4, 5).toLocal(),
    );
    expect(
      jsDateParse('2020-01-02T03:04:05-02:30'),
      DateTime.utc(2020, 1, 2, 5, 34, 5).toLocal(),
    );
    expect(jsDateParse('2020-01-02T24:00'), DateTime(2020, 1, 3));
    expect(jsDateParse('2020-01-02T25:00'), isNull);
    expect(jsDateParse('2020-13-02'), isNull);
  });

  test('jsDateParse follows V8 for the legacy formats', () {
    expect(
      jsDateParse('Sun Apr 15 2007 03:14:15'),
      DateTime(2007, 4, 15, 3, 14, 15),
    );
    expect(
      jsDateParse('Sun Apr 15 2007 03:14:15 GMT+0200 (CEST)'),
      DateTime.utc(2007, 4, 15, 1, 14, 15).toLocal(),
    );
    expect(jsDateParse('4/15/2007'), DateTime(2007, 4, 15));
    expect(jsDateParse('4/15/07 3:14 PM'), DateTime(2007, 4, 15, 15, 14));
    expect(jsDateParse('April 15, 2007'), DateTime(2007, 4, 15));
    expect(jsDateParse('15 April 2007'), DateTime(2007, 4, 15));
    expect(jsDateParse('2007/04/15 10:00'), DateTime(2007, 4, 15, 10));
    expect(jsDateParse('2007-04-15 10:00'), DateTime(2007, 4, 15, 10));
    // KJS compatibility: the default year is 2001.
    expect(jsDateParse('4/15'), DateTime(2001, 4, 15));
    expect(jsDateParse('1.9.2021'), DateTime(2021, 1, 9));
    expect(
      jsDateParse('Apr 15 2007 10:00 PST'),
      DateTime.utc(2007, 4, 15, 18).toLocal(),
    );
    expect(
      jsDateParse('15 Apr 2007 10:00:00 UTC'),
      DateTime.utc(2007, 4, 15, 10).toLocal(),
    );
    expect(jsDateParse('2/31/2020'), DateTime(2020, 3, 2));
    expect(jsDateParse('not a date'), isNull);
    expect(jsDateParse(''), isNull);
    expect(jsDateParse('12 foo'), isNull);
  });

  test('jsToUint8Clamped stores like a Uint8ClampedArray', () {
    expect(jsToUint8Clamped(76.5), 76);
    expect(jsToUint8Clamped(77.5), 78);
    expect(jsToUint8Clamped(76.50001), 77);
    expect(jsToUint8Clamped(0.5), 0);
    expect(jsToUint8Clamped(1.5), 2);
    expect(jsToUint8Clamped(-3), 0);
    expect(jsToUint8Clamped(300), 255);
    expect(jsToUint8Clamped(double.nan), 0);
    expect(jsToUint8Clamped(double.infinity), 255);
    expect((0.3 * 255).toUint8Clamped(), 76);
  });
}
