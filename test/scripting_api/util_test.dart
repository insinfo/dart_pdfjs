import 'package:dart_pdfjs/src/scripting_api/util.dart';
import 'package:test/test.dart';

void main() {
  final util = Util();

  group('Util.printd', () {
    test('prints a date according to a format', () {
      final date = DateTime(2007, 4, 15, 3, 14, 15);
      expect(util.printd(0, date), 'D:20070415031415');
      expect(util.printd(1, date), '2007.04.15 03:14:15');
      expect(util.printd(2, date), '4/15/07 3:14:15 am');
      expect(util.printd('mmmm mmm mm m', date), 'April Apr 04 4');
      expect(util.printd('dddd ddd dd d', date), 'Sunday Sun 15 15');
    });

    test('prints 12-hour clocks and meridiem markers', () {
      final date = DateTime(2021, 12, 31, 23, 5, 9);
      expect(util.printd('hh:M:s t HH H yy', date), '11:5:9 p 23 23 21');
      expect(util.printd('h tt', DateTime(2021, 1, 1)), '12 am');
    });
  });

  group('Util.scand', () {
    test('parses a date according to a format', () {
      final date = DateTime(2007, 4, 15, 3, 14, 15);
      expect(util.scand(0, 'D:20070415031415'), date);
      expect(util.scand(1, '2007.04.15 03:14:15'), date);
      expect(util.scand(2, '4/15/07 3:14:15 am'), date);
      expect(util.scand('mmddyyyy', '07/15/2007'), DateTime(2007, 7, 15, 12));
      expect(util.scand('mmddyyyy', '07a15b2007'), DateTime(2007, 7, 15, 12));
    });

    test('parses month names and pm hours', () {
      expect(
        util.scand('mmmm d, yyyy h:MM tt', 'March 3, 2020 2:05 PM'),
        DateTime(2020, 3, 3, 14, 5),
      );
      expect(util.scand('mmm yy', 'Feb 21'), DateTime(2021, 2));
    });

    test('returns null when strict parsing or guessing fails', () {
      expect(util.scandInternal('mm/dd', '1/2/3', strict: true), isNull);
      expect(util.scand('mm/dd', 'no digits'), isNull);
      // Doesn't match the format and 13 isn't a valid month to guess with.
      expect(util.scand('mm/dd', '13-01'), isNull);
    });

    test('overflows out-of-range components like JavaScript Date', () {
      expect(util.scand('mm/dd', '13/01'), DateTime(2001));
    });

    test('maps two-digit years like the JavaScript Date constructor', () {
      expect(util.scand('yyyy', '0050'), DateTime(1950));
    });

    test('accepts dates and timestamps', () {
      final date = DateTime(2001, 2, 3);
      expect(util.scand('yyyy', date), date);
      expect(
        util.scand('yyyy', 0),
        DateTime.fromMillisecondsSinceEpoch(0),
      );
    });
  });

  group('Util.printf', () {
    test('prints some data according to a format', () {
      expect(
        util.printf('Integer numbers: %d, %d,...', [1.234, 56.789]),
        'Integer numbers: 1, 56,...',
      );
      expect(
        util.printf('Hex numbers: %x, %x,...', [1234, 56789]),
        'Hex numbers: 4D2, DDD5,...',
      );
      expect(
        util.printf('Hex numbers with 0x: %#x, %#x,...', [1234, 56789]),
        'Hex numbers with 0x: 0x4D2, 0xDDD5,...',
      );
      expect(
        util.printf('Decimal number: %,0+.3f', [1234567.89123]),
        'Decimal number: +1,234,567.891',
      );
      expect(
        util.printf('Decimal number: %,0+8.3f', [1.234567]),
        'Decimal number: +  1.235',
      );
      expect(
        util.printf('Decimal number: %,0.2f', [-12.34567]),
        'Decimal number: -12.35',
      );
      expect(
          util.printf('Decimal number: %,0.0f', [4.95]), 'Decimal number: 5');
      expect(
          util.printf('Decimal number: %,0.0f', [4.49]), 'Decimal number: 4');
      expect(
          util.printf('Decimal number: %,0.0f', [-4.95]), 'Decimal number: -5');
      expect(
          util.printf('Decimal number: %,0.0f', [-4.49]), 'Decimal number: -4');
    });

    test('prints a string with no argument', () {
      expect(util.printf('hello world'), 'hello world');
    });

    test('prints a string with a percent', () {
      expect(util.printf('%%s'), '%%s');
    });

    test('supports separators, padding and strings', () {
      expect(util.printf('%,2.2f', [1234567.891]), '1.234.567,89');
      expect(util.printf('%,1d', [1234567]), '1234567');
      expect(util.printf("%,4d", [1234567]), "1'234'567");
      expect(util.printf('%05d|% d|%s', [42, 7, 'x']), '00042| 7|x');
      expect(util.printf('%s and %s', [3.0, 'y']), '3 and y');
      expect(util.printf('%#.0f', [2]), '2.');
      expect(util.printf('%08x', [255]), '000000FF');
    });

    test('validates its arguments', () {
      expect(() => util.printf(1), throwsArgumentError);
      expect(() => util.printf('%d %d', [1]), throwsStateError);
    });
  });

  group('Util.printx', () {
    test('prints some data according to a format', () {
      expect(
        util.printx('9 (999) 999-9999', 'aaa14159697489zzz'),
        '1 (415) 969-7489',
      );
    });

    test('changes case and escapes mask characters', () {
      expect(util.printx('>AAA<AAA=AAA', 'abcDEFgHi'), 'ABCdefgHi');
      expect(util.printx(r'X\9X', 'a-b'), 'a9b');
      expect(util.printx('??*', 'abcdef'), 'abcdef');
      expect(util.printx('999', null), '');
    });
  });

  test('exposes the time constants and the external call', () {
    void external() {}
    expect(Util.millisecondsInDay, 86400000);
    expect(Util.millisecondsInWeek, 604800000);
    expect(Util(<String, dynamic>{'externalCall': external}).externalCall,
        same(external));
  });
}
