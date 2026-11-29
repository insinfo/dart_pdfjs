import 'package:dart_pdfjs/src/scripting_api/app.dart';
import 'package:dart_pdfjs/src/scripting_api/app_utils.dart';
import 'package:dart_pdfjs/src/scripting_api/initialization.dart';
import 'package:dart_pdfjs/src/scripting_api/proxy.dart';
import 'package:test/test.dart';

import 'scripting_test_utils.dart';

Matcher _readOnly(String message) => throwsA(
      isA<StateError>().having((e) => e.message, 'message', message),
    );

void main() {
  late TestHost host;

  setUp(() {
    host = TestHost();
  });

  ScriptingSandbox create({Map<String, Object?> info = appInfo}) =>
      host.createSandbox(<String, Object?>{
        'appInfo': info,
        'objects': <String, Object?>{},
        'calculationOrder': <Object?>[],
      });

  // Port of the "App" group of test/unit/scripting_spec.js.
  group('App', () {
    test('should test language', () {
      final app = create().global['app']! as ScriptingValue;
      expect(app['language'], 'ENU');
      expect(
        () => app['language'] = 'hello',
        _readOnly('app.language is read-only'),
      );
    });

    test('should test platform', () {
      final app = create().global['app']! as ScriptingValue;
      expect(app['platform'], 'UNIX');
      expect(
        () => app['platform'] = 'hello',
        _readOnly('app.platform is read-only'),
      );
    });

    test("shouldn't display an alert", () {
      final refId = host.getId();
      host.scripts['app.alert(event.value);'] = (scope) =>
          (scope['app']! as ScriptingProxy)
              .call('alert', <Object?>[eventOf(scope)['value']]);
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            <String, Object?>{
              'id': refId,
              'value': '',
              'actions': <String, Object?>{
                'Validate': <Object?>['app.alert(event.value);'],
              },
              'type': 'text',
              'name': 'MyField',
            },
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
        'dispatchEventName': '_dispatchMe',
      });

      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': 'hello',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey('alert'), isTrue);
      expect(host.sendQueue['alert'], <String, Object?>{
        'command': 'alert',
        'value': 'hello',
      });
      host.sendQueue
        ..remove(refId)
        ..remove('alert');

      sandbox.dispatchEvent(<String, Object?>{
        'id': refId,
        'value': '',
        'name': 'Keystroke',
        'willCommit': true,
      });
      expect(host.sendQueue.containsKey('alert'), isFalse);
      host.sendQueue.remove(refId);
    });
  });

  group('App properties', () {
    test('maps the language and the platform', () {
      String language(String value) => create(
            info: <String, Object?>{'language': value, 'platform': 'Win32'},
          ).app.language;
      expect(language('zh-CN'), 'CHS');
      expect(language('zh_TW'), 'CHT');
      expect(language('fr-FR'), 'FRA');
      expect(language('pt-BR'), 'PTB');
      expect(language('pt-PT'), 'ENU');
      // As in pdf.js, Swedish isn't recognized.
      expect(language('sv-SE'), 'ENU');
      expect(
        create(info: <String, Object?>{
          'language': 'en',
          'platform': 'MacIntel'
        }).app.platform,
        'MAC',
      );
      expect(
        create(info: <String, Object?>{'language': 'en', 'platform': 'Win32'})
            .app
            .platform,
        'WIN',
      );
    });

    test('exposes the viewer information and sub-objects', () {
      final sandbox = create();
      final app = sandbox.app;
      expect(app.viewerType, viewerType);
      expect(app.viewerVersion, viewerVersion);
      expect(app.formsVersion, formsVersion);
      expect(app.constants['align']!['right'], 2);
      expect(app.activeDocs.single, same(sandbox.document.wrapped));
      expect(app.fs['isFullScreen'], isTrue);
      expect(app.fs, same(app.fs));
      expect(
        () => app.fs['transitions'] = <Object?>[],
        _readOnly('fullscreen.transitions is read-only'),
      );
      expect(app.thermometer['duration'], 100);
      app.thermometer['duration'] = 10;
      expect(app.thermometer['duration'], 10);
      expect(
          () => app.viewerType = 'x', _readOnly('app.viewerType is read-only'));

      app.calculate = false;
      expect(sandbox.doc.calculate, isFalse);
      app.toolbarHorizontal = true;
      expect(app.toolbar, isTrue);
      app.runtimeHighlightColor = <Object?>['RGB', 1, 0, 0];
      expect(app.runtimeHighlightColor, <Object?>['RGB', 1, 0, 0]);
      app.runtimeHighlightColor = <Object?>['RGB', 2];
      expect(app.runtimeHighlightColor, <Object?>['RGB', 1, 0, 0]);
    });
  });

  group('App dialogs', () {
    test('need a user activation', () {
      final sandbox = create();
      final app = sandbox.app;
      expect(app.alert('hello'), 0);
      expect(host.sendQueue.containsKey('alert'), isFalse);

      sandbox.doc.userActivation = true;
      expect(app.alert(<String, Object?>{'cMsg': 'hi', 'nType': 0}), 1);
      expect(host.sendQueue['alert']!['value'], 'hi');
      expect(sandbox.doc.userActivation, isFalse);

      sandbox.doc.userActivation = true;
      host.dialogResult = true;
      expect(app.alert('sure?', 0, 2), 4);
      sandbox.doc.userActivation = true;
      host.dialogResult = false;
      expect(app.alert('sure?', 0, 3), 3);

      sandbox.doc.userActivation = true;
      host.dialogResult = 'answer';
      expect(app.response('question?', '', 'default'), 'answer');
      expect(host.calls.last.$1, 'prompt');
      expect(host.calls.last.$2, <Object?>['question?', 'default']);
    });

    test('execute menu items', () {
      final sandbox = create();
      final app = sandbox.app;
      sandbox.doc.userActivation = true;
      app.execMenuItem('FitPage');
      expect(host.sendQueue['zoom'], <String, Object?>{
        'command': 'zoom',
        'value': 'page-fit',
      });
      sandbox.doc.userActivation = true;
      app.execMenuItem('NextPage');
      expect(host.sendQueue.containsKey('NextPage'), isTrue);
      app.execMenuItem('Print');
      expect(host.sendQueue.containsKey('print'), isFalse);
    });
  });

  group('App timers', () {
    test('register and clear the timeouts', () {
      final runs = <String>[];
      host.scripts['tick()'] = (scope) => runs.add('tick');
      final sandbox = create();
      final app = sandbox.app;

      final timeout = app.setTimeOut('tick()', 10);
      final setTimeoutCall = host.calls.lastWhere((c) => c.$1 == 'setTimeout');
      final callbackId = setTimeoutCall.$2[0]! as int;
      expect(callbackId, greaterThan(userActivationCallbackId));
      expect(setTimeoutCall.$2[1], 10);

      sandbox.doc.userActivation = true;
      sandbox.timeoutCallback(callbackId, false);
      expect(runs, <String>['tick']);
      // The user activation is restored after the callback.
      expect(sandbox.doc.userActivation, isTrue);
      // A timeout runs only once.
      sandbox.timeoutCallback(callbackId, false);
      expect(runs, <String>['tick']);

      app.clearTimeOut(timeout);
      expect(host.calls.last.$1, 'clearTimeout');
      expect(host.calls.last.$2, <Object?>[callbackId]);

      final interval = app.setInterval(
          <String, Object?>{'cExpr': 'tick()', 'nMilliseconds': 5});
      final intervalId =
          host.calls.lastWhere((c) => c.$1 == 'setInterval').$2[0]! as int;
      sandbox.timeoutCallback(intervalId, true);
      sandbox.timeoutCallback(intervalId, true);
      expect(runs, <String>['tick', 'tick', 'tick']);
      app.clearInterval(interval);
      expect(host.calls.last.$1, 'clearInterval');
      expect(host.calls.last.$2, <Object?>[intervalId]);

      expect(() => app.setTimeOut(12), throwsArgumentError);
      expect(() => app.setTimeOut('x', '12'), throwsArgumentError);
    });

    test('the user activation callback disables the activation', () {
      final sandbox = create();
      sandbox.doc.userActivation = true;
      sandbox.timeoutCallback(userActivationCallbackId, false);
      expect(sandbox.doc.userActivation, isFalse);
    });

    test('returns opaque timeout objects', () {
      final app = create().app;
      expect(app.setTimeOut('x'), isA<ScriptingTimeout>());
      // Clearing something else is a no-op.
      app.clearTimeOut(42);
    });
  });
}
