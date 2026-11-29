// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'package:dart_pdfjs/src/scripting_api/initialization.dart';
import 'package:dart_pdfjs/src/scripting_api/proxy.dart';

/// A script of the tests: the Dart translation of a JavaScript action.
typedef TestScript = Object? Function(ScriptingGlobalScope scope);

/// Plays the role of the viewer in `test/unit/scripting_spec.js`: the
/// messages sent by the sandbox are stored in [sendQueue] (by command or by
/// id, merging the messages with the same id) and the scripts are evaluated
/// by looking up their Dart translation in [scripts].
class TestHost {
  int _ref = 1;

  final Map<Object?, Map<String, Object?>> sendQueue =
      <Object?, Map<String, Object?>>{};

  /// The calls to the host functions other than `send` and `alert`.
  final List<(String, List<Object?>)> calls = <(String, List<Object?>)>[];

  final Map<String, TestScript> scripts = <String, TestScript>{};

  /// The return value of the `confirm` and `prompt` host functions.
  Object? dialogResult;

  String getId() => '${_ref++}R';

  Object? externalCall(String name, List<Object?> args) {
    switch (name) {
      case 'send':
        final detail =
            Map<String, Object?>.of(args[0]! as Map<String, Object?>);
        final command = detail['command'];
        if (command != null) {
          sendQueue[command] = detail;
        } else {
          final id = detail['id'];
          final prev = sendQueue[id];
          if (prev != null) {
            prev.addAll(detail);
          } else {
            sendQueue[id] = detail;
          }
        }
      case 'alert':
        sendQueue['alert'] = <String, Object?>{
          'command': 'alert',
          'value': args[0],
        };
      default:
        calls.add((name, args));
        if (name == 'confirm' || name == 'prompt') {
          return dialogResult;
        }
    }
    return null;
  }

  Object? evaluate(String code, ScriptingGlobalScope scope) {
    final script = scripts[code];
    if (script == null) {
      throw StateError('Unknown script: $code');
    }
    return script(scope);
  }

  ScriptingSandbox createSandbox(Map<String, Object?> data) => initSandbox(
        data: data,
        externalCall: externalCall,
        evaluator: evaluate,
      );
}

/// The default `appInfo` of the tests.
const Map<String, Object?> appInfo = <String, Object?>{
  'language': 'en-US',
  'platform': 'Linux x86_64',
};

/// `event` in a script.
ScriptingValue eventOf(ScriptingGlobalScope scope) =>
    scope['event']! as ScriptingValue;

/// `event.source.value = event.value;`
void copyEventValueToSource(ScriptingGlobalScope scope) {
  final event = eventOf(scope);
  (event['source']! as ScriptingValue)['value'] = event['value'];
}
