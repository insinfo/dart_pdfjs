import 'package:dart_pdfjs/src/scripting_api/constants.dart';
import 'package:dart_pdfjs/src/scripting_api/initialization.dart';
import 'package:dart_pdfjs/src/scripting_api/proxy.dart';
import 'package:dart_pdfjs/src/shared/js_compat.dart';
import 'package:test/test.dart';

import 'scripting_test_utils.dart';

void main() {
  late TestHost host;

  setUp(() {
    host = TestHost();
  });

  // Port of the "Sandbox" group of test/unit/scripting_spec.js.
  group('Sandbox', () {
    test('should send a value, execute an action and get back a new value', () {
      int compute(int n) {
        var s = 0;
        for (var i = 0; i < n; i++) {
          s += i;
        }
        return s;
      }

      const number = 123;
      const expected = ((number - 1) * number) ~/ 2;
      final refId = host.getId();
      const script = 'function compute(n) {...}'
          'event.value = compute(parseInt(event.value));';
      host.scripts[script] = (scope) {
        final event = eventOf(scope);
        event['value'] = compute(jsParseInt(event['value']! as String).toInt());
        return null;
      };

      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            <String, Object?>{
              'id': refId,
              'value': '',
              'actions': <String, Object?>{
                'Keystroke': <Object?>[script],
              },
              'type': 'text',
            },
          ],
        },
        'calculationOrder': <Object?>[],
        'appInfo': appInfo,
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '$number',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey(refId), isTrue);
      expect(host.sendQueue[refId], <String, Object?>{
        'id': refId,
        'siblings': null,
        'value': expected,
        'formattedValue': null,
      });
    });
  });

  group('initSandbox', () {
    ScriptingSandbox create() => host.createSandbox(<String, Object?>{
          'appInfo': appInfo,
          'objects': <String, Object?>{},
          'calculationOrder': <Object?>[],
        });

    test('builds the global object', () {
      final global = create().global;
      expect(global['app'], isA<ScriptingProxy>());
      expect(
          (global['util']! as ScriptingProxy).call('printf', <Object?>[
            '%d-%s',
            3,
            'x',
          ]),
          '3-x');
      expect(
        (global['color']! as ScriptingValue)['red'],
        <Object?>['RGB', 1, 0, 0],
      );
      expect(
        global.callFunction('ColorConvert', <Object?>[
          <Object?>['G', 0.5],
          'RGB',
        ]),
        <Object?>['RGB', 0.5, 0.5, 0.5],
      );
      expect(
        global.callFunction('ColorEqual', <Object?>[
          <Object?>['G', 0],
          <Object?>['RGB', 0, 0, 0],
        ]),
        isTrue,
      );
      expect((global['border']! as ScriptingValue)['s'], Border.s);
      expect((global['zoomtype']! as ScriptingValue)['fitW'], ZoomType.fitW);
      expect(
        (global['ADBE']! as ScriptingValue)['Reader_Value_Asked'],
        isTrue,
      );
      expect(global['global'], isA<ScriptingPlainObject>());
      expect(global['event'], isNull);
      expect(global.hasProperty('AFNumber_Format'), isTrue);
      expect(global.callFunction('AFMakeNumber', <Object?>['1,5']), 1.5);
      expect(global['IDS_AM'], 'am');
      expect(global['RE_ZIP_ENTRY'], GlobalConstants.RE_ZIP_ENTRY);
      expect(global.ownKeys(), containsAll(<String>['event', 'numFields']));
    });

    test('keeps the constants read-only', () {
      final global = create().global;
      expect(global.setProperty('IDS_AM', 'x'), isFalse);
      expect(global['IDS_AM'], 'am');
      expect(global.setProperty('getField', 'x'), isFalse);
      expect(global['getField'], isA<ScriptingFunction>());
      expect(global.deleteProperty('IDS_AM'), isFalse);

      // The global functions can be replaced.
      global['AFMakeNumber'] = 'replaced';
      expect(global['AFMakeNumber'], 'replaced');
      global['myVar'] = 1;
      expect(global.deleteProperty('myVar'), isTrue);
      expect(global.hasProperty('myVar'), isFalse);
    });

    test('exposes the doc members in the global scope', () {
      final sandbox = create();
      final global = sandbox.global;
      expect(global['numFields'], 0);
      global['calculate'] = false;
      expect(sandbox.doc.calculate, isFalse);
      expect(
        () => global['title'] = 'x',
        throwsA(isA<StateError>()),
      );
      expect(global.callFunction('getNthTemplate'), isNull);
    });

    test('exposes the current event', () {
      final sandbox = create();
      sandbox.app.eventDispatcher.formatAll();
      final event = sandbox.global['event']! as ScriptingProxy;
      expect(event['name'], isNull);
      sandbox.global['event'] = null;
      expect(sandbox.app.eventDispatcher.event, isNull);
      expect(sandbox.global.setProperty('event', 5), isFalse);
    });

    test('works with the console', () {
      final console = create().global['console']! as ScriptingProxy;
      console.call('println', <Object?>['hello']);
      expect(host.sendQueue['println'], <String, Object?>{
        'command': 'println',
        'value': 'PDF.js Console:: hello',
      });
    });

    test('reports the errors to the host', () {
      final sandbox = create();
      sandbox.call('unknown', null);
      expect(
        host.sendQueue['error']!['value'],
        contains('functions[unknown] is not a function'),
      );
    });

    test('reports a missing evaluator', () {
      final sandbox = initSandbox(
        data: <String, Object?>{
          'objects': <String, Object?>{
            'field': <Object?>[
              <String, Object?>{
                'id': '1R',
                'value': '',
                'actions': <String, Object?>{
                  'Keystroke': <Object?>['event.rc = false;'],
                },
                'type': 'text',
              },
            ],
          },
          'appInfo': appInfo,
          'calculationOrder': <Object?>[],
        },
        externalCall: host.externalCall,
      );
      sandbox.dispatchEvent(<String, Object?>{
        'id': '1R',
        'name': 'Keystroke',
        'value': 'a',
        'willCommit': true,
      });
      expect(
        host.sendQueue['error']!['value'],
        allOf(
          startsWith('Error when executing "Keystroke" for field "1R"'),
          contains('No script evaluator'),
        ),
      );
      // The event has been processed anyway.
      expect(host.sendQueue['1R']!['value'], 'a');
    });
  });
}
