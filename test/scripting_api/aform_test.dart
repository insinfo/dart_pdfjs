import 'package:dart_pdfjs/src/scripting_api/event.dart';
import 'package:dart_pdfjs/src/scripting_api/initialization.dart';
import 'package:test/test.dart';

import 'scripting_test_utils.dart';

// Port of the "AForm" group of test/unit/scripting_spec.js. The scripts of
// the fields are translated to Dart closures calling the global functions of
// the sandbox; the other cases call the AForm functions directly.
void main() {
  late TestHost host;

  setUp(() {
    host = TestHost();
  });

  ScriptingSandbox emptySandbox() => host.createSandbox(<String, Object?>{
        'appInfo': appInfo,
        'objects': <String, Object?>{},
        'calculationOrder': <Object?>[],
      });

  /// Registers [code] as calling the global function [name] with [args],
  /// optionally followed by `event.source.value = event.value;`.
  void call(
    String code,
    String name,
    List<Object?> args, {
    bool copyToSource = false,
  }) {
    host.scripts[code] = (scope) {
      scope.callFunction(name, args);
      if (copyToSource) {
        copyEventValueToSource(scope);
      }
      return null;
    };
  }

  ScriptingSandbox fieldSandbox(
    String refId,
    Map<String, List<String>> actions, {
    String? name,
    List<Object?> calculationOrder = const <Object?>[],
  }) =>
      host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            <String, Object?>{
              'id': refId,
              'value': '',
              'actions': actions,
              'type': 'text',
              if (name != null) 'name': name,
            },
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': calculationOrder,
      });

  group('AFParseDateEx', () {
    test('should parse a date with a format', () {
      final aform = emptySandbox().aform;
      void check(String date, String format, DateTime expected) {
        final value = aform.AFParseDateEx(date, format)!;
        expect(
          (value.year, value.month, value.day),
          (expected.year, expected.month, expected.day),
          reason: '$date / $format',
        );
      }

      check('05', 'dd', DateTime(2000, 1, 5));
      check('12', 'mm', DateTime(2000, 12, 1));
      check('2022', 'yyyy', DateTime(2022, 1, 1));
      check(r'a1$9bbbb21', 'dd/mm/yyyy', DateTime(2021, 9, 1));
      check('1/2/2024', 'dd/mm/yyyy', DateTime(2024, 2, 1));
      check('01/2/2024', 'dd/mm/yyyy', DateTime(2024, 2, 1));
      check('1/02/2024', 'dd/mm/yyyy', DateTime(2024, 2, 1));
      check('01/02/2024', 'dd/mm/yyyy', DateTime(2024, 2, 1));

      // Commented out upstream (the date parser of the browsers disagree),
      // but the date is guessed from the format before Date.parse is used.
      check('1.9.2021', 'dd/mm/yyyy', DateTime(2021, 9, 1));
    });

    test('falls back to Date.parse', () {
      final aform = emptySandbox().aform;
      expect(
        aform.AFParseDateEx('Sun Apr 15 2007 03:14:15', 'm/d'),
        DateTime(2007, 4, 15, 3, 14, 15),
      );
      expect(aform.AFParseDateEx('not a date', 'm/d'), isNull);
    });
  });

  group('AFExtractNums', () {
    test('should extract numbers', () {
      final aform = emptySandbox().aform;
      expect(aform.AFExtractNums('123 456 789'), <String>['123', '456', '789']);
      expect(aform.AFExtractNums('123.456'), <String>['123', '456']);
      expect(aform.AFExtractNums('123'), <String>['123']);
      expect(aform.AFExtractNums('.123'), <String>['0', '123']);
      expect(aform.AFExtractNums(',123'), <String>['0', '123']);
    });

    test('handles numbers and non-strings', () {
      final aform = emptySandbox().aform;
      expect(aform.AFExtractNums(12), <Object>[12]);
      expect(aform.AFExtractNums(''), isNull);
      expect(aform.AFExtractNums(null), isNull);
      expect(aform.AFExtractNums('abc'), isNull);
    });
  });

  group('AFMakeNumber', () {
    test('should convert string to number', () {
      final aform = emptySandbox().aform;
      expect(aform.AFMakeNumber('123.456'), 123.456);
      expect(aform.AFMakeNumber(123.456), 123.456);
      expect(aform.AFMakeNumber('-123.456'), -123.456);
      expect(aform.AFMakeNumber('-123,456'), -123.456);
      expect(aform.AFMakeNumber('not a number'), isNull);
      expect(aform.AFMakeNumber(' 12px '), 12);
      expect(aform.AFMakeNumber('Infinity'), isNull);
      expect(aform.AFMakeNumber(true), isNull);
    });
  });

  group('AFMakeArrayFromList', () {
    test('should split a string into an array of strings', () {
      final aform = emptySandbox().aform;
      expect(
        aform.AFMakeArrayFromList('aaaa,  bbbbbbb,cc,ddd, e'),
        <String>['aaaa', ' bbbbbbb', 'cc', 'ddd', 'e'],
      );
      final list = <Object?>['a'];
      expect(aform.AFMakeArrayFromList(list), same(list));
    });
  });

  group('AFNumber_format', () {
    test('should format a number', () {
      final refId = host.getId();
      call(
        'test1',
        'AFNumber_Format',
        <Object?>[2, 0, 0, 0, '€', false],
        copyToSource: true,
      );
      call(
        'test2',
        'AFNumber_Format',
        <Object?>[1, 3, 0, 0, r'$', true],
        copyToSource: true,
      );
      call(
        'test3',
        'AFNumber_Format',
        <Object?>[2, 0, 1, 0, '€', false],
        copyToSource: true,
      );
      call(
        'test4',
        'AFNumber_Format',
        <Object?>[2, 0, 2, 0, '€', false],
        copyToSource: true,
      );
      call(
        'test5',
        'AFNumber_Format',
        <Object?>[2, 0, 3, 0, '€', false],
        copyToSource: true,
      );
      host.scripts['test6'] = (scope) {
        eventOf(scope)['value'] = 0;
        scope
            .callFunction('AFNumber_Format', <Object?>[2, 0, 0, 0, '€', false]);
        copyEventValueToSource(scope);
        return null;
      };
      final sandbox = fieldSandbox(refId, <String, List<String>>{
        for (final name in [
          'test1',
          'test2',
          'test3',
          'test4',
          'test5',
          'test6'
        ])
          name: <String>[name],
      });

      void check(String value, String name, Map<String, Object?> expected) {
        sandbox.dispatchEvent(<String, Object?>{
          'id': refId,
          'value': value,
          'name': name,
        });
        expect(host.sendQueue.containsKey(refId), isTrue);
        expect(host.sendQueue[refId], <String, Object?>{
          'id': refId,
          ...expected,
        });
        host.sendQueue.remove(refId);
      }

      check('0', 'test1', <String, Object?>{'value': '0.00€'});
      check('', 'test6', <String, Object?>{'value': '0.00€'});
      check('123456.789', 'test1', <String, Object?>{'value': '123,456.79€'});
      check('223456.789', 'test2', <String, Object?>{'value': r'$223456,8'});
      check('-323456.789', 'test3', <String, Object?>{
        'value': '323,456.79€',
        'textColor': <Object?>['RGB', 1, 0, 0],
      });
      check('-423456.789', 'test4', <String, Object?>{
        'value': '(423,456.79€)',
      });
      check('-52345.678', 'test5', <String, Object?>{
        'value': '(52,345.68€)',
        'textColor': <Object?>['RGB', 1, 0, 0],
      });
    });

    test('can be called directly from Dart', () {
      final sandbox = emptySandbox();
      final event = sandbox.app.eventDispatcher.event =
          Event(<String, Object?>{'value': '-1234.5'});
      sandbox.aform.AFNumber_Format(2, 0, 0, 0, r'$', true);
      expect(event.value, r'-$1,234.50');

      event.value = 'abc';
      sandbox.aform.AFNumber_Format(2, 0, 0, 0, '', false);
      expect(event.value, '');
    });
  });

  group('AFNumber_Keystroke', () {
    test('should validate a number on a keystroke event', () {
      final refId = host.getId();
      call('validate', 'AFNumber_Keystroke', <Object?>[
        null,
        0,
        null,
        null,
        null,
        null,
      ]);
      final sandbox = fieldSandbox(
        refId,
        <String, List<String>>{
          'Validate': <String>['validate'],
        },
        name: 'MyField',
      );
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '123456.789',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'siblings': null,
        'value': '123456.789',
        'formattedValue': null,
      });
    });

    test('should not validate a number on a keystroke event', () {
      final refId = host.getId();
      call('validate', 'AFNumber_Keystroke', <Object?>[
        null,
        0,
        null,
        null,
        null,
        null,
      ]);
      final sandbox = fieldSandbox(
        refId,
        <String, List<String>>{
          'Validate': <String>['validate'],
        },
        name: 'MyField',
      );
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '123s456.789',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey('alert'), isTrue);
      expect(host.sendQueue['alert'], <String, Object?>{
        'command': 'alert',
        'value':
            'The value entered does not match the format of the field [ MyField ]',
      });
    });

    test('converts comma separated numbers on commit', () {
      final sandbox = emptySandbox();
      final event = sandbox.app.eventDispatcher.event =
          Event(<String, Object?>{'value': '12,5', 'willCommit': true});
      sandbox.aform.AFNumber_Keystroke(null, 2);
      expect(event.rc, isTrue);
      expect(event.value, 12.5);

      final keystroke = sandbox.app.eventDispatcher.event = Event(
        <String, Object?>{
          'value': '12',
          'change': 'a',
          'selStart': 2,
          'selEnd': 2,
        },
      );
      sandbox.aform.AFPercent_Keystroke(2, 0);
      expect(keystroke.rc, isFalse);
    });
  });

  group('AFPercent_Format', () {
    test('should format a percentage', () {
      final refId = host.getId();
      call(
        'test1',
        'AFPercent_Format',
        <Object?>[2, 1, false],
        copyToSource: true,
      );
      call(
        'test2',
        'AFPercent_Format',
        <Object?>[2, 1, true],
        copyToSource: true,
      );
      final sandbox = fieldSandbox(refId, <String, List<String>>{
        'test1': <String>['test1'],
        'test2': <String>['test2'],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '0.456789',
        'name': 'test1',
      });
      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'value': '45.68%',
      });
      host.sendQueue.remove(refId);

      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '0.456789',
        'name': 'test2',
      });
      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'value': '%45.68',
      });
    });

    test('handles the edge cases', () {
      final sandbox = emptySandbox();
      final aform = sandbox.aform;
      final event = sandbox.app.eventDispatcher.event =
          Event(<String, Object?>{'value': '0.5'});
      aform.AFPercent_Format('2', 1);
      expect(event.value, '0.5');
      aform.AFPercent_Format(600, 1);
      expect(event.value, '%');
      event.value = 'abc';
      aform.AFPercent_Format(2, 1);
      expect(event.value, '%');
      expect(() => aform.AFPercent_Format(-1, 0), throwsArgumentError);
    });
  });

  group('AFDate_Format', () {
    test('should format a date', () {
      final refId = host.getId();
      call('test1', 'AFDate_Format', <Object?>[0], copyToSource: true);
      call('test2', 'AFDate_Format', <Object?>[12], copyToSource: true);
      final sandbox = fieldSandbox(refId, <String, List<String>>{
        'test1': <String>['test1'],
        'test2': <String>['test2'],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': 'Sun Apr 15 2007 03:14:15',
        'name': 'test1',
      });
      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'value': '4/15',
      });
      host.sendQueue.remove(refId);

      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': 'Sun Apr 15 2007 03:14:15',
        'name': 'test2',
      });
      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'value': '4/15/07 3:14 am',
      });
    });

    test('should format a date (cFormat)', () {
      final refId = host.getId();
      const format = 'AFDate_FormatEx("mm.dd.yyyy");';
      const keystroke = 'AFDate_KeystrokeEx("mm.dd.yyyy");';
      call(format, 'AFDate_FormatEx', <Object?>['mm.dd.yyyy']);
      call(keystroke, 'AFDate_KeystrokeEx', <Object?>['mm.dd.yyyy']);
      final actions = <String, List<String>>{
        'Format': <String>[format],
        'Keystroke': <String>[keystroke],
      };

      void check(String value, String formattedValue) {
        final sandbox = fieldSandbox(refId, actions);
        sandbox.dispatchEvent(<String, Object?>{
          'id': refId,
          'value': value,
          'name': 'Keystroke',
          'willCommit': true,
        });
        expect(host.sendQueue.containsKey(refId), isTrue);
        expect(host.sendQueue[refId], <String, Object?>{
          'id': refId,
          'siblings': null,
          'value': value,
          'formattedValue': formattedValue,
        });
        host.sendQueue.remove(refId);
      }

      check('12.06.2023', '12.06.2023');
      check('12.06.202', '12.06.0202');
      check('02.06.2023', '02.06.2023');
      check('2.6.2023', '02.06.2023');
    });

    test('rejects an invalid date on commit', () {
      final sandbox = emptySandbox();
      sandbox.doc.userActivation = true;
      final event = sandbox.app.eventDispatcher.event = Event(
        <String, Object?>{'value': 'no date here', 'willCommit': true},
      );
      sandbox.aform.AFDate_Keystroke(1);
      expect(event.rc, isFalse);
      expect(
        host.sendQueue['alert']!['value'],
        'Invalid date / time: please ensure that the date / time exists. '
        'Field  should match format m/d/yy',
      );
    });

    test('formats a time', () {
      final sandbox = emptySandbox();
      final event = sandbox.app.eventDispatcher.event =
          Event(<String, Object?>{'value': '14:05'});
      sandbox.aform.AFTime_Format(0);
      expect(event.value, '14:05');
      event.value = '2:05 pm';
      sandbox.aform.AFTime_Format(1);
      expect(event.value, '2:05 pm');
      // Without am/pm the date is guessed from the format, where only the
      // minutes (MM) are recognized: 12 is the default hour.
      event.value = '14:05';
      sandbox.aform.AFTime_Format(1);
      expect(event.value, '12:14 pm');
    });
  });

  group('AFRange_Validate', () {
    test('should validate a number in range [a, b]', () {
      final refId = host.getId();
      call('validate', 'AFRange_Validate', <Object?>[true, 123, true, 456]);
      final sandbox = fieldSandbox(refId, <String, List<String>>{
        'Validate': <String>['validate'],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '321',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'siblings': null,
        'value': '321',
        'formattedValue': null,
      });
    });

    test('should invalidate a number out of range [a, b]', () {
      final refId = host.getId();
      call('validate', 'AFRange_Validate', <Object?>[true, 123, true, 456]);
      final sandbox = fieldSandbox(refId, <String, List<String>>{
        'Validate': <String>['validate'],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '12',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey('alert'), isTrue);
      expect(host.sendQueue['alert'], <String, Object?>{
        'command': 'alert',
        'value': 'Invalid value: must be greater than or equal to 123 and less '
            'than or equal to 456.',
      });
    });

    test('checks a single bound', () {
      final sandbox = emptySandbox();
      sandbox.doc.userActivation = true;
      final event = sandbox.app.eventDispatcher.event =
          Event(<String, Object?>{'value': '500'});
      sandbox.aform.AFRange_Validate(false, 0, true, 456);
      expect(event.rc, isFalse);
      expect(
        host.sendQueue['alert']!['value'],
        'Invalid value: must be less than or equal to 456.',
      );
    });
  });

  group('AFSimple', () {
    test('computes simple operations', () {
      final aform = emptySandbox().aform;
      expect(aform.AFSimple('AVG', 1, '2'), 1.5);
      expect(aform.AFSimple('SUM', 1, 2), 3);
      expect(aform.AFSimple('PRD', 3, 2), 6);
      expect(aform.AFSimple('MIN', 3, 2), 2);
      expect(aform.AFSimple('MAX', 3, 2), 3);
      expect(() => aform.AFSimple('FOO', 3, 2), throwsArgumentError);
      expect(() => aform.AFSimple('SUM', 'a', 2), throwsArgumentError);
    });
  });

  group('AFSimple_Calculate', () {
    Map<String, Object?> text(String id, [List<String>? calculate]) =>
        <String, Object?>{
          'id': id,
          'value': '',
          'actions': <String, Object?>{
            if (calculate != null) 'Calculate': calculate,
          },
          'type': 'text',
        };

    void testFunction(String cFunction, List<int> expected) {
      final refIds = <String>[for (var i = 0; i < 5; i++) host.getId()];
      call('calc1', 'AFSimple_Calculate', <Object?>[
        cFunction,
        <Object?>['field1', 'field2', 'field3', 'unknown'],
      ]);
      call('calc2', 'AFSimple_Calculate', <Object?>[
        cFunction,
        'field1, field2, field3, unknown',
      ]);
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field1': <Object?>[text(refIds[0])],
          'field2': <Object?>[text(refIds[1])],
          'field3': <Object?>[text(refIds[2])],
          'field4': <Object?>[
            text(refIds[3], <String>['calc1'])
          ],
          'field5': <Object?>[
            text(refIds[4], <String>['calc2'])
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[refIds[3], refIds[4]],
      });

      for (var i = 0; i < 3; i++) {
        sandbox.dispatchEvent(<String, Object?>{
          'id': refIds[i],
          'value': '${i + 1}',
          'name': 'Keystroke',
          'willCommit': true,
        });
        expect(host.sendQueue.containsKey(refIds[3]), isTrue);
        expect(host.sendQueue[refIds[3]], <String, Object?>{
          'id': refIds[3],
          'siblings': null,
          'value': expected[i],
          'formattedValue': null,
        });
      }

      expect(host.sendQueue.containsKey(refIds[4]), isTrue);
      expect(host.sendQueue[refIds[4]], <String, Object?>{
        'id': refIds[4],
        'siblings': null,
        'value': expected[2],
        'formattedValue': null,
      });
    }

    test('should compute the sum of several fields', () {
      testFunction('SUM', <int>[1, 3, 6]);
    });

    test('should compute the sum of several fields in fields tree', () {
      final refIds = <String>[for (var i = 0; i < 6; i++) host.getId()];
      call('calc', 'AFSimple_Calculate', <Object?>['SUM', 'field1']);
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field1': <Object?>[
            <String, Object?>{
              'id': refIds[0],
              'kidIds': <Object?>[refIds[1], refIds[2]],
            },
          ],
          'field1.field2': <Object?>[
            <String, Object?>{
              'id': refIds[1],
              'kidIds': <Object?>[refIds[3]],
            },
          ],
          'field1.field3': <Object?>[text(refIds[2])],
          'field1.field2.field4': <Object?>[
            <String, Object?>{
              'id': refIds[3],
              'kidIds': <Object?>[refIds[4]],
            },
          ],
          'field1.field2.field4.field5': <Object?>[text(refIds[4])],
          'field6': <Object?>[
            text(refIds[5], <String>['calc'])
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[refIds[5]],
      });

      sandbox.dispatchEvent(<String, Object?>{
        'id': refIds[2],
        'value': '123',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey(refIds[5]), isTrue);
      expect(host.sendQueue[refIds[5]], <String, Object?>{
        'id': refIds[5],
        'siblings': null,
        'value': 123,
        'formattedValue': null,
      });

      sandbox.dispatchEvent(<String, Object?>{
        'id': refIds[4],
        'value': '456',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey(refIds[5]), isTrue);
      expect(host.sendQueue[refIds[5]], <String, Object?>{
        'id': refIds[5],
        'siblings': null,
        'value': 579,
        'formattedValue': null,
      });
    });

    test('should compute the max of several fields', () {
      testFunction('MAX', <int>[1, 2, 3]);
    });

    test('computes the other functions and rounds the result', () {
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'a': <Object?>[text(host.getId())],
          'b': <Object?>[text(host.getId())],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      sandbox.doc.getField('a')!['value'] = '0.1';
      sandbox.doc.getField('b')!['value'] = '0.2';
      final event = sandbox.app.eventDispatcher.event = Event();
      final aform = sandbox.aform;
      aform.AFSimple_Calculate('SUM', <Object?>['a', 'b']);
      expect(event.value, 0.3);
      aform.AFSimple_Calculate('AVG', 'a, b');
      expect(event.value, 0.15);
      aform.AFSimple_Calculate('PRD', 'a, b');
      expect(event.value, 0.02);
      aform.AFSimple_Calculate('MIN', 'a, b');
      expect(event.value, 0.1);
      aform.AFSimple_Calculate('SUM', 'unknown');
      expect(event.value, 0);
      expect(
        () => aform.AFSimple_Calculate('FOO', 'a'),
        throwsArgumentError,
      );
    });
  });

  /// Types [changes] one character at a time, then an extra `A` which must
  /// be rejected.
  void typeAndReject(String script, String changes) {
    final refId = host.getId();
    final sandbox = fieldSandbox(refId, <String, List<String>>{
      'Keystroke': <String>[script],
    });

    var value = '';
    var i = 0;
    for (; i < changes.length; i++) {
      final change = changes[i];
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': value,
        'change': change,
        'name': 'Keystroke',
        'willCommit': false,
        'selStart': i,
        'selEnd': i,
      });
      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId]!['value'], '$value$change',
          reason: 'change "$change" of "$changes"');
      host.sendQueue.remove(refId);
      value += change;
    }

    sandbox.dispatchEvent(<String, Object?>{
      'id': refId,
      'value': value,
      'change': 'A',
      'name': 'Keystroke',
      'willCommit': false,
      'selStart': i,
      'selEnd': i,
    });
    expect(host.sendQueue.containsKey(refId), isTrue);
    expect(host.sendQueue[refId], <String, Object?>{
      'id': refId,
      'siblings': null,
      'value': value,
      'selRange': <Object?>[i, i],
    });

    host.sendQueue.remove(refId);
  }

  group('AFSpecial_KeystrokeEx', () {
    test('should validate a phone number on a keystroke event', () {
      final refId = host.getId();
      call('keystroke', 'AFSpecial_KeystrokeEx', <Object?>['9AXO']);
      final sandbox = fieldSandbox(refId, <String, List<String>>{
        'Keystroke': <String>['keystroke'],
      });

      void keystroke(String value, String change, int sel) {
        sandbox.dispatchEvent(<String, Object?>{
          'id': refId,
          'value': value,
          'change': change,
          'name': 'Keystroke',
          'willCommit': false,
          'selStart': sel,
          'selEnd': sel,
        });
        expect(host.sendQueue.containsKey(refId), isTrue);
      }

      keystroke('', '3', 0);
      host.sendQueue.remove(refId);
      keystroke('3', 'F', 1);
      host.sendQueue.remove(refId);
      keystroke('3F', '?', 2);
      host.sendQueue.remove(refId);
      keystroke('3F?', '@', 3);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'siblings': null,
        'value': '3F?',
        'selRange': <Object?>[3, 3],
      });
      host.sendQueue.remove(refId);
      keystroke('3F?', '0', 3);
      host.sendQueue.remove(refId);

      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '3F?0',
        'name': 'Keystroke',
        'willCommit': true,
        'selStart': 4,
        'selEnd': 4,
      });
      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'siblings': null,
        'value': '3F?0',
        'formattedValue': null,
      });
    });
  });

  group('AFSpecial_Keystroke', () {
    test('should validate a zip code on a keystroke event', () {
      call('zip', 'AFSpecial_Keystroke', <Object?>[0]);
      typeAndReject('zip', '12345');
    });

    test('should validate a US phone number (long) on a keystroke event', () {
      call('phone', 'AFSpecial_Keystroke', <Object?>[2]);
      typeAndReject('phone', '(123) 456-7890');
    });

    test(
        'should validate a US phone number with digits only (long) on a '
        'keystroke event', () {
      call('phone', 'AFSpecial_Keystroke', <Object?>[2]);
      typeAndReject('phone', '1234567890');
    });

    test(
        'should validate a US phone number with digits and dashes (long) on '
        'a keystroke event', () {
      call('phone', 'AFSpecial_Keystroke', <Object?>[2]);
      typeAndReject('phone', '123-456-7890');
    });

    test('should validate a US phone number (short) on a keystroke event', () {
      call('phone', 'AFSpecial_Keystroke', <Object?>[2]);
      typeAndReject('phone', '123-4567');
    });

    test(
        'should validate a US phone number with digits only (short) on a '
        'keystroke event', () {
      call('phone', 'AFSpecial_Keystroke', <Object?>[2]);
      typeAndReject('phone', '1234567');
    });
  });

  group('AFSpecial_Format', () {
    test('formats zip codes, phone and social security numbers', () {
      final sandbox = emptySandbox();
      final event = sandbox.app.eventDispatcher.event = Event();
      String format(int psf, String value) {
        event.value = value;
        sandbox.aform.AFSpecial_Format(psf);
        return event.value! as String;
      }

      expect(format(0, '123456'), '12345');
      expect(format(1, '123456789'), '12345-6789');
      expect(format(2, '1234567890'), '(123) 456-7890');
      expect(format(2, '1234567'), '123-4567');
      expect(format(3, '123456789'), '123-45-6789');
      expect(() => format(4, '1'), throwsArgumentError);
    });
  });

  group('eMailValidate', () {
    test('should validate an e-mail address', () {
      final aform = emptySandbox().aform;
      expect(aform.eMailValidate(123), isFalse);
      expect(aform.eMailValidate('foo@bar.com'), isTrue);
      expect(aform.eMailValidate('foo bar'), isFalse);
    });
  });

  group('AFExactMatch', () {
    test('should check matching between regexs and a string', () {
      final aform = emptySandbox().aform;
      expect(aform.AFExactMatch(RegExp(r'\d+'), '123'), isTrue);
      expect(aform.AFExactMatch(RegExp(r'\d+'), 'foo'), 0);
      expect(
        aform.AFExactMatch(<Object?>[RegExp(r'\d+'), RegExp('[fo]*')], 'foo'),
        2,
      );
      expect(
        aform.AFExactMatch(<Object?>[RegExp(r'\d+'), RegExp('[fo]*')], 'bar'),
        0,
      );
    });
  });

  group('AFMergeChange', () {
    test('merges the change of the current event', () {
      final sandbox = emptySandbox();
      final aform = sandbox.aform;
      sandbox.app.eventDispatcher.event = Event(<String, Object?>{
        'value': 'ac',
        'change': 'b',
        'selStart': 1,
        'selEnd': 1,
      });
      expect(aform.AFMergeChange(), 'abc');
      expect(
        aform.AFMergeChange(
          Event(<String, Object?>{'value': 12, 'willCommit': true}),
        ),
        '12',
      );
    });

    test('throws without event', () {
      final aform = emptySandbox().aform;
      expect(aform.AFMergeChange, throwsStateError);
    });
  });
}
