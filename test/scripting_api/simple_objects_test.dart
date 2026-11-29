import 'package:dart_pdfjs/src/scripting_api/common.dart';
import 'package:dart_pdfjs/src/scripting_api/console.dart';
import 'package:dart_pdfjs/src/scripting_api/constants.dart';
import 'package:dart_pdfjs/src/scripting_api/error.dart';
import 'package:dart_pdfjs/src/scripting_api/fullscreen.dart';
import 'package:dart_pdfjs/src/scripting_api/print_params.dart';
import 'package:dart_pdfjs/src/scripting_api/thermometer.dart';
import 'package:test/test.dart';

void main() {
  group('NotSupportedError', () {
    test('names the unsupported feature', () {
      final error = NotSupportedError('app.execMenuItem');
      expect(error.name, 'NotSupportedError');
      expect(error.message, "app.execMenuItem isn't supported in PDF.js");
      expect(error.toString(), startsWith('NotSupportedError: '));
    });
  });

  group('common', () {
    test('creates independent action maps', () {
      final source = {
        'Format': ['AFNumber_Format(2)'],
      };
      final actions = createActionsMap(source);
      expect(actions, source);
      expect(identical(actions, source), isFalse);
      expect(createActionsMap(null), isEmpty);
    });

    test('infers the field type from the format action', () {
      int type(String? format) => getFieldType(
            format == null
                ? <String, List<String>>{}
                : {
                    'Format': [format],
                  },
          );
      expect(type(null), FieldType.none);
      expect(type('  AFNumber_Format(2, 0, 0, 0, "", true)'), FieldType.number);
      expect(type('AFPercent_Format(2, 0)'), FieldType.percent);
      expect(type('AFDate_FormatEx("mm/dd")'), FieldType.date);
      expect(type('AFTime_Format(0)'), FieldType.time);
      expect(type('AFSpecial_Format(0)'), FieldType.none);
    });
  });

  group('Console', () {
    late List<Map<String, dynamic>> sent;
    late Console console;

    setUp(() {
      sent = [];
      console = Console(<String, dynamic>{'send': sent.add});
    });

    test('prints strings and serializes other values', () {
      console.println('hello');
      console.println({'a': 1});
      console.println(null);
      expect(sent.map((m) => m['value']), [
        'PDF.js Console:: hello',
        'PDF.js Console:: {"a":1}',
        'PDF.js Console:: null',
      ]);
      expect(sent.every((m) => m['command'] == 'println'), isTrue);
    });

    test('falls back to toString for unserializable values', () {
      console.println(_Unserializable());
      expect(sent.single['value'], 'PDF.js Console:: custom');
    });

    test('clears the console', () {
      console.clear();
      expect(sent.single, {'id': 'clear'});
      console
        ..hide()
        ..show();
      expect(sent, hasLength(1));
    });
  });

  group('Thermometer', () {
    test('keeps its state and rejects writes to cancelled', () {
      final thermometer = Thermometer()
        ..duration = 10
        ..value = 3
        ..text = 'Working';
      expect(thermometer.cancelled, isFalse);
      expect(thermometer.duration, 10);
      expect(thermometer.value, 3);
      expect(thermometer.text, 'Working');
      expect(() => thermometer.cancelled = true, throwsStateError);
      thermometer
        ..begin()
        ..end();
    });
  });

  group('FullScreen', () {
    test('exposes read-only defaults and ignores writes', () {
      final fs = FullScreen();
      fs
        ..loop = true
        ..timeDelay = 1
        ..cursor = Cursor.visible;
      expect(fs.loop, isFalse);
      expect(fs.timeDelay, 3600);
      expect(fs.cursor, Cursor.hidden);
      expect(fs.isFullScreen, isTrue);
      expect(fs.clickAdvances, isTrue);
      expect(fs.escapeExits, isTrue);
      expect(fs.backgroundColor, isEmpty);
      expect(fs.transitions, hasLength(18));
      expect(fs.transitions.first, 'Replace');
      expect(() => fs.transitions = <String>[], throwsStateError);
      fs.transitions.clear();
      expect(fs.transitions, hasLength(18));
    });
  });

  group('PrintParams', () {
    test('uses the Acrobat defaults', () {
      final params = PrintParams(lastPage: 4);
      expect(params.lastPage, 4);
      expect(params.bitmapDPI, 150);
      expect(params.booklet.subsetTo, -1);
      expect(params.tileScale, 1.0);
      expect(params.transparencyLevel, 75);
      expect(params.constants['handling']!['booklet'], 6);
      expect(params.constants['flagValues']!['usePrintersMarks'], 1 << 16);
      expect(params.constants, hasLength(13));
    });
  });
}

class _Unserializable {
  @override
  String toString() => 'custom';
}
