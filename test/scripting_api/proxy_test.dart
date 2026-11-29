import 'package:dart_pdfjs/src/scripting_api/pdf_object.dart';
import 'package:dart_pdfjs/src/scripting_api/proxy.dart';
import 'package:test/test.dart';

class _Target extends PDFObject with ScriptableObject {
  _Target([super.data]);

  Object? value = 1;

  Object? delay = false;

  Object? _secret = 'secret';

  int calls = 0;

  @override
  late final Map<String, ScriptingMember> scriptingMembers =
      <String, ScriptingMember>{
    'value': ScriptingMember.field(() => value, (v) => value = v),
    'delay': ScriptingMember.field(() => delay, (v) => delay = v),
    '_secret': ScriptingMember.field(() => _secret, (v) => _secret = v),
    'computed': ScriptingMember.accessor(() => 42),
    'run': ScriptingMember.method((args) => ++calls + args.length),
  };
}

void main() {
  late List<Map<String, dynamic>> sent;
  late _Target target;
  late ScriptingProxy proxy;

  setUp(() {
    sent = <Map<String, dynamic>>[];
    target = _Target(<String, dynamic>{'id': '1R', 'send': sent.add});
    proxy = ScriptingProxy(target);
  });

  group('ProxyHandler', () {
    test('returns the public members and the expandos', () {
      expect(proxy['value'], 1);
      expect(proxy['computed'], 42);
      expect(proxy['_secret'], isNull);
      expect(proxy.hasProperty('_secret'), isFalse);
      expect(proxy['unknown'], isNull);
      expect(proxy.hasProperty('unknown'), isFalse);

      proxy['custom'] = 'x';
      expect(target.expandos['custom'], 'x');
      expect(proxy['custom'], 'x');
      expect(proxy.hasProperty('custom'), isTrue);
      expect(sent, isEmpty);
    });

    test('calls the methods', () {
      expect(proxy.call('run', <Object?>[1, 2]), 3);
      final run = proxy['run']! as ScriptingFunction;
      expect(run(const <Object?>[]), 2);
      expect(() => proxy.call('value'), throwsArgumentError);
    });

    test('sends the modified properties', () {
      proxy['value'] = 2;
      expect(target.value, 2);
      expect(sent, <Map<String, dynamic>>[
        <String, dynamic>{'id': '1R', 'value': 2},
      ]);

      // delay isn't sent.
      proxy['delay'] = true;
      expect(target.delay, isTrue);
      expect(sent, hasLength(1));

      // Private names are stored as expandos.
      proxy['_secret'] = 'other';
      expect(target.expandos['_secret'], 'other');
      expect(target._secret, 'secret');

      // Accessors without setter ignore the assignment.
      proxy['computed'] = 1;
      expect(proxy['computed'], 42);

      // Replacing a method isn't sent.
      sent.clear();
      proxy['run'] = 'not a function';
      expect(proxy['run'], 'not a function');
      expect(sent, isEmpty);
    });

    test("doesn't send without id", () {
      final noId = _Target(<String, dynamic>{'send': sent.add});
      ScriptingProxy(noId)['value'] = 3;
      expect(noId.value, 3);
      expect(sent, isEmpty);
    });

    test('lists the own keys and deletes the expandos', () {
      proxy['custom'] = 1;
      expect(proxy.ownKeys(), <String>['custom', 'value', 'delay']);
      expect(proxy.deleteProperty('custom'), isFalse);
      expect(proxy.hasProperty('custom'), isFalse);
      expect(proxy.deleteProperty('value'), isFalse);
      expect(proxy['value'], 1);
    });

    test('implements the other traps', () {
      final handler = proxy.handler;
      expect(handler.getPrototypeOf(target), isNull);
      expect(handler.setPrototypeOf(target, null), isFalse);
      expect(handler.isExtensible(target), isTrue);
      expect(handler.preventExtensions(target), isFalse);
      expect(handler.getOwnPropertyDescriptor(target, 'value')!.value, 1);
      expect(handler.getOwnPropertyDescriptor(target, '_secret'), isNull);
      handler.defineProperty(
        target,
        'defined',
        const ScriptingPropertyDescriptor(value: 5),
      );
      expect(proxy['defined'], 5);
    });
  });

  group('helpers', () {
    test('jsIsObject and jsGetProperty', () {
      expect(jsIsObject(<String, Object?>{}), isTrue);
      expect(jsIsObject(<Object?>[]), isTrue);
      expect(jsIsObject('a'), isFalse);
      expect(jsIsObject(null), isFalse);
      expect(jsGetProperty(<String, Object?>{'a': 1}, 'a'), 1);
      expect(jsGetProperty(ScriptingPlainObject({'a': 2}), 'a'), 2);
      expect(jsGetProperty(<Object?>[1, 2], 'length'), 2);
      expect(jsGetProperty(3, 'a'), isNull);
    });

    test('actionsFromData', () {
      expect(actionsFromData(null), isNull);
      expect(
        actionsFromData(<String, Object?>{
          'Keystroke': <Object?>['a', 1],
        }),
        <String, List<String>>{
          'Keystroke': <String>['a'],
        },
      );
    });

    test('WrappedObject keeps the object and its proxy', () {
      final wrapped = WrappedObject<_Target>(target);
      expect(wrapped.wrapped.target, same(target));
      expect(wrapped.obj, same(target));
    });
  });
}
