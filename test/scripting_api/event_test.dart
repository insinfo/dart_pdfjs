import 'package:dart_pdfjs/src/scripting_api/event.dart';
import 'package:dart_pdfjs/src/scripting_api/proxy.dart';
import 'package:test/test.dart';

import 'scripting_test_utils.dart';

void main() {
  late TestHost host;

  setUp(() {
    host = TestHost();
  });

  Map<String, Object?> textField(
    String id,
    Map<String, List<String>> actions, {
    Object? value = '',
  }) =>
      <String, Object?>{
        'id': id,
        'value': value,
        'actions': actions,
        'type': 'text',
      };

  group('Event', () {
    test('is built from the data sent by the host', () {
      final event = Event(<String, Object?>{
        'name': 'Keystroke',
        'value': 'abc',
        'change': 'd',
        'selStart': 3,
        'willCommit': true,
      });
      expect(event.name, 'Keystroke');
      expect(event.value, 'abc');
      expect(event.change, 'd');
      expect(event.selStart, 3);
      expect(event.selEnd, -1);
      expect(event.willCommit, isTrue);
      expect(event.rc, isTrue);
      expect(event.type, 'Field');
      expect(event.richChange, isEmpty);

      final empty = Event();
      expect(empty.value, '');
      expect(empty.change, '');
      expect(empty.changeEx, isNull);
      expect(empty.commitKey, 0);
      expect(empty.source, isNull);
    });

    test('is accessible through its proxy', () {
      final event = Event(<String, Object?>{'value': 'x'});
      event.wrapped['rc'] = false;
      event.wrapped['custom'] = 1;
      expect(event.rc, isFalse);
      expect(event.wrapped['value'], 'x');
      expect(event.wrapped['custom'], 1);
      expect(event.wrapped.ownKeys(), containsAll(<String>['custom', 'rc']));
    });

    test('can have a read-only value', () {
      final event = Event(<String, Object?>{'value': 'x'})..freezeValue();
      event.value = 'y';
      expect(event.value, 'x');
    });
  });

  group('EventDispatcher.mergeChange', () {
    test('merges the change according to the selection', () {
      final sandbox = host.createSandbox(<String, Object?>{
        'appInfo': appInfo,
        'objects': <String, Object?>{},
        'calculationOrder': <Object?>[],
      });
      final dispatcher = sandbox.app.eventDispatcher;
      Object merge(Map<String, Object?> data) =>
          dispatcher.mergeChange(Event(data));

      expect(
        merge(<String, Object?>{
          'value': 'hell',
          'change': 'o',
          'selStart': 4,
          'selEnd': 4,
        }),
        'hello',
      );
      expect(
        merge(<String, Object?>{
          'value': 'abcdef',
          'change': 'X',
          'selStart': 1,
          'selEnd': 3,
        }),
        'aXdef',
      );
      // Out of range selections are clamped like String.prototype.substring.
      expect(
        merge(<String, Object?>{
          'value': 'ab',
          'change': 'X',
          'selStart': 5,
          'selEnd': 9,
        }),
        'abX',
      );
      expect(merge(<String, Object?>{'value': 12, 'change': '3'}), '3');
      final list = <Object?>['a'];
      expect(merge(<String, Object?>{'value': list}), same(list));
    });
  });

  // Port of the "Events" group of test/unit/scripting_spec.js.
  group('Events', () {
    test('should trigger an event and modify the source', () {
      final refId = host.getId();
      host.scripts['event.source.value = "123";'] = (scope) {
        (eventOf(scope)['source']! as ScriptingValue)['value'] = '123';
        return null;
      };
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            textField(refId, <String, List<String>>{
              'test': <String>['event.source.value = "123";'],
            }),
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });

      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '',
        'name': 'test',
        'willCommit': true,
      });

      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'value': '123',
      });
    });

    test('should trigger a Keystroke event and invalidate it', () {
      final refId = host.getId();
      host.scripts['event.rc = false;'] = (scope) {
        eventOf(scope)['rc'] = false;
        return null;
      };
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            textField(refId, <String, List<String>>{
              'Keystroke': <String>['event.rc = false;'],
            }),
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': 'hell',
        'name': 'Keystroke',
        'willCommit': false,
        'change': 'o',
        'selStart': 4,
        'selEnd': 4,
      });

      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'siblings': null,
        'value': 'hell',
        'selRange': <Object?>[4, 4],
      });
    });

    test('should trigger a Keystroke event and change it', () {
      final refId = host.getId();
      host.scripts['event.change = "a";'] = (scope) {
        eventOf(scope)['change'] = 'a';
        return null;
      };
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            textField(refId, <String, List<String>>{
              'Keystroke': <String>['event.change = "a";'],
            }),
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': 'hell',
        'name': 'Keystroke',
        'willCommit': false,
        'change': 'o',
        'selStart': 4,
        'selEnd': 4,
      });

      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'siblings': null,
        'value': 'hella',
        'selRange': <Object?>[5, 5],
      });
    });

    test('should trigger an invalid commit Keystroke event', () {
      final refId = host.getId();
      host.scripts['event.rc = false;'] = (scope) {
        eventOf(scope)['rc'] = false;
        return null;
      };
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            textField(refId, <String, List<String>>{
              'test': <String>['event.rc = false;'],
            }),
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '',
        'name': 'test',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey(refId), isFalse);
    });

    test('should trigger a valid commit Keystroke event', () {
      final refId1 = host.getId();
      final refId2 = host.getId();
      host.scripts['event.value = "world";'] = (scope) {
        eventOf(scope)['value'] = 'world';
        return null;
      };
      host.scripts['event.value = "hello";'] = (scope) {
        eventOf(scope)['value'] = 'hello';
        return null;
      };
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field1': <Object?>[
            textField(refId1, <String, List<String>>{
              'Validate': <String>['event.value = "world";'],
            }),
          ],
          'field2': <Object?>[
            textField(refId2, <String, List<String>>{
              'Calculate': <String>['event.value = "hello";'],
            }),
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[refId2],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId1,
        'value': 'hello',
        'name': 'Keystroke',
        'willCommit': true,
      });

      expect(host.sendQueue.containsKey(refId1), isTrue);
      expect(host.sendQueue[refId1], <String, Object?>{
        'id': refId1,
        'siblings': null,
        'value': 'world',
        'formattedValue': null,
      });
      // The calculated field has been updated too.
      expect(host.sendQueue[refId2], <String, Object?>{
        'id': refId2,
        'siblings': null,
        'value': 'hello',
        'formattedValue': null,
      });
    });
  });

  group('EventDispatcher', () {
    test('clears the field when a commit is invalid', () {
      final refId = host.getId();
      host.scripts['event.rc = false;'] = (scope) {
        eventOf(scope)['rc'] = false;
        return null;
      };
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            textField(refId, <String, List<String>>{
              'Keystroke': <String>['event.rc = false;'],
            }),
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': 'abc',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'siblings': null,
        'value': '',
        'formattedValue': null,
        'selRange': <Object?>[0, 0],
      });
    });

    test('keeps the value read-only for Focus events', () {
      final refId = host.getId();
      host.scripts[
              'event.value = "changed"; event.source.value = event.value;'] =
          (scope) {
        eventOf(scope)['value'] = 'changed';
        copyEventValueToSource(scope);
        return null;
      };
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            textField(refId, <String, List<String>>{
              'Focus': <String>[
                'event.value = "changed"; event.source.value = event.value;',
              ],
            }),
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': 'original',
        'name': 'Focus',
      });
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'value': 'original',
      });
    });

    test('runs the format actions when the document is opened', () {
      final refId = host.getId();
      host.scripts['format'] = (scope) {
        final event = eventOf(scope);
        event['value'] = '[${event['value']}]';
        return null;
      };
      host.scripts['open'] = (scope) {
        scope['opened'] = true;
        return null;
      };
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            textField(
              refId,
              <String, List<String>>{
                'Format': <String>['format'],
              },
              value: 'v',
            ),
          ],
        },
        'docInfo': <String, Object?>{
          'actions': <String, Object?>{
            'OpenAction': <Object?>['open'],
          },
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      sandbox.dispatchEvent(<String, Object?>{'id': 'doc', 'name': 'Open'});
      // formatAll replaced the current event.
      expect(sandbox.app.eventDispatcher.event!.name, 'Format');
      expect(sandbox.global['opened'], isTrue);
      // formatAll doesn't change the value of the fields.
      expect(host.sendQueue.containsKey(refId), isFalse);
      expect(sandbox.doc.getField('field')!['value'], 'v');
      expect(sandbox.doc.userActivation, isTrue);
    });

    test('resets the fields on a ResetForm app event', () {
      final refId = host.getId();
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            <String, Object?>{
              'id': refId,
              'value': 'abc',
              'defaultValue': 'def',
              'type': 'text',
            },
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': 'app',
        'name': 'ResetForm',
        'ids': <Object?>[refId, 'unknown'],
      });
      expect(sandbox.doc.getField('field')!['value'], 'def');
    });
  });
}
