// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Name-based property access over the scripting objects.
///
/// In pdf.js the objects exposed to the PDF JavaScript code (`app`, `doc`,
/// the fields, ...) are wrapped in a JavaScript `Proxy` whose handler
/// ([ProxyHandler]) hides the private (`_`-prefixed) members, stores the
/// properties added by the scripts (the "expandos") and forwards the
/// modifications of the public properties to the viewer.
///
/// Dart has no `Proxy` and no reflection, so every scriptable class publishes
/// a table of its public members ([ScriptableObject.scriptingMembers]) and the
/// proxy ([ScriptingProxy]) resolves the names against it. A script evaluator
/// (see `initialization.dart`) is expected to use this layer to give a
/// JavaScript engine access to the object model.
///
/// What can't be reproduced without a JavaScript engine:
///  - functions stored as expandos are returned as is, pdf.js binds them to
///    the target object (`val.bind(obj)`): the evaluator must handle `this`;
///  - `undefined` and `null` are both represented by `null`;
///  - properties inherited from `Object.prototype` (`toString`, ...) are not
///    exposed.
library;

import 'pdf_object.dart';

/// A function callable from a script: it receives the JavaScript arguments.
typedef ScriptingFunction = Object? Function(List<Object?> args);

/// Evaluates some JavaScript code in the global scope of the sandbox (the
/// `globalEval` of pdf.js).
typedef ScriptingGlobalEval = Object? Function(String code);

/// Calls a function defined outside of the sandbox (`callExternalFunction`
/// in pdf.js, see `pdf.sandbox.external.js`): `send`, `alert`, `confirm`,
/// `prompt`, `setTimeout`, `clearTimeout`, `setInterval`, `clearInterval`.
typedef ScriptingExternalCall = Object? Function(
  String name,
  List<Object?> args,
);

/// Returns the argument at [index], `null` (i.e. `undefined`) if missing.
Object? scriptingArg(List<Object?> args, int index) =>
    index < args.length ? args[index] : null;

/// An object whose properties can be read and written by name, like a
/// JavaScript object.
abstract mixin class ScriptingValue {
  /// `obj[name]`.
  Object? getProperty(String name);

  /// `obj[name] = value`.
  bool setProperty(String name, Object? value);

  /// `name in obj`.
  bool hasProperty(String name);

  /// `delete obj[name]`.
  bool deleteProperty(String name);

  /// `Reflect.ownKeys(obj)`.
  List<String> ownKeys();

  Object? operator [](String name) => getProperty(name);

  void operator []=(String name, Object? value) {
    setProperty(name, value);
  }
}

/// A plain JavaScript object (`Object.create(null)` or an object literal).
class ScriptingPlainObject with ScriptingValue {
  ScriptingPlainObject([Map<String, Object?>? properties])
      : properties = properties ?? <String, Object?>{};

  final Map<String, Object?> properties;

  @override
  Object? getProperty(String name) => properties[name];

  @override
  bool setProperty(String name, Object? value) {
    properties[name] = value;
    return true;
  }

  @override
  bool hasProperty(String name) => properties.containsKey(name);

  @override
  bool deleteProperty(String name) {
    properties.remove(name);
    return true;
  }

  @override
  List<String> ownKeys() => properties.keys.toList();
}

/// `typeof value === "object" && value !== null` for the Dart
/// representations of JavaScript values.
bool jsIsObject(Object? value) =>
    value is Map ||
    value is List ||
    value is ScriptingValue ||
    value is DateTime ||
    value is RegExp;

/// `obj[name]` for the Dart representations of JavaScript objects.
Object? jsGetProperty(Object? obj, String name) => switch (obj) {
      final Map<Object?, Object?> map => map[name],
      final ScriptingValue value => value.getProperty(name),
      final List<Object?> list when name == 'length' => list.length,
      _ => null,
    };

/// Converts the `actions` object sent by the host (`{ eventName: [js] }`)
/// into a typed map.
Map<String, List<String>>? actionsFromData(Object? data) {
  if (data is Map<String, List<String>>) {
    return data;
  }
  if (data is! Map) {
    return null;
  }
  return <String, List<String>>{
    for (final MapEntry(:key, :value) in data.entries)
      if (key is String && value is List)
        key: value.whereType<String>().toList(),
  };
}

/// A public member of a scriptable object: either a data property, an
/// accessor or a method.
final class ScriptingMember {
  /// An own data property (a field assigned by the upstream constructor).
  ScriptingMember.field(
    Object? Function() getter,
    void Function(Object? value) setter,
  )   : _getter = getter,
        _setter = setter,
        _function = null,
        isOwn = true;

  /// An accessor defined on the prototype. Without [setter], assignments are
  /// silently ignored (like a non-writable property in sloppy mode).
  ScriptingMember.accessor(
    Object? Function() getter, [
    void Function(Object? value)? setter,
  ])  : _getter = getter,
        _setter = setter,
        _function = null,
        isOwn = false;

  /// A method defined on the prototype.
  ScriptingMember.method(ScriptingFunction function)
      : _getter = null,
        _setter = null,
        _function = function,
        isOwn = false;

  /// A method ignoring its arguments and returning `undefined`.
  ScriptingMember.action(void Function() action)
      : _getter = null,
        _setter = null,
        _function = ((_) {
          action();
          return null;
        }),
        isOwn = false;

  final Object? Function()? _getter;
  final void Function(Object? value)? _setter;
  final ScriptingFunction? _function;

  /// Whether the member is an own property of the object (listed by
  /// `ownKeys`), as opposed to a prototype accessor or method.
  final bool isOwn;

  bool get isMethod => _function != null;

  /// The value of the property or the (bound) method.
  Object? read() => _function ?? _getter!();

  void write(Object? value) {
    _setter?.call(value);
  }
}

/// An object which can be the target of a [ScriptingProxy].
///
/// The hooks with a default implementation correspond to the private members
/// used by the upstream proxy handler (`_send`, `_id`, `_siblings`,
/// `_getValue`, `_kidIds`/`_appObjects` and `_expandos`).
abstract mixin class ScriptableObject {
  /// The public members of the object, i.e. the names for which
  /// `prop in obj` is true in JavaScript (private names start with `_` and
  /// must not be listed).
  Map<String, ScriptingMember> get scriptingMembers;

  /// The properties added by the scripts.
  Map<String, dynamic> get expandos;

  ScriptingSend? get send;

  Object? get id;

  /// The ids of the other widgets of the same field.
  List<Object?>? get siblings => null;

  /// The value sent to the host when `value` is modified (`_getValue`).
  Object? getValue() => readMember('value');

  /// The proxies of the kids of a container field: a modification of the
  /// container is dispatched to them.
  Iterable<ScriptingProxy> get kidProxies => const <ScriptingProxy>[];

  // A method replaced by a script becomes an own property of the object.
  final Map<String, Object?> _methodOverrides = <String, Object?>{};

  bool hasExpando(String name) => expandos.containsKey(name);

  Object? getExpando(String name) => expandos[name];

  void setExpando(String name, Object? value) {
    expandos[name] = value;
  }

  void deleteExpando(String name) {
    expandos.remove(name);
  }

  Iterable<String> get expandoNames => expandos.keys;

  /// Whether [name] is a public member of the object.
  bool hasMember(String name) =>
      !name.startsWith('_') &&
      (_methodOverrides.containsKey(name) ||
          scriptingMembers.containsKey(name));

  /// Reads a public member, returns `null` if there is none.
  Object? readMember(String name) {
    if (_methodOverrides.containsKey(name)) {
      return _methodOverrides[name];
    }
    return scriptingMembers[name]?.read();
  }

  /// Writes a public member.
  void writeMember(String name, Object? value) {
    final member = scriptingMembers[name];
    if (member == null || member.isMethod) {
      _methodOverrides[name] = value;
      return;
    }
    member.write(value);
  }

  /// The names of the own public properties.
  Iterable<String> get ownMemberNames => <String>[
        for (final MapEntry(:key, :value) in scriptingMembers.entries)
          if (value.isOwn) key,
        ..._methodOverrides.keys,
      ];
}

/// The `{ configurable, enumerable, value }` descriptor returned by
/// [ProxyHandler.getOwnPropertyDescriptor].
final class ScriptingPropertyDescriptor {
  const ScriptingPropertyDescriptor({
    required this.value,
    this.configurable = true,
    this.enumerable = true,
  });

  final Object? value;
  final bool configurable;
  final bool enumerable;
}

/// The handler of the proxies wrapping the scripting objects.
class ProxyHandler {
  /// The handler shared by the objects created outside of a sandbox.
  static final ProxyHandler standard = ProxyHandler();

  // Don't dispatch an event for those properties.
  //  - delay: allow to delay field redraw until delay is set to false.
  //    Likely it's useless to implement that stuff.
  final Set<String> nosend = <String>{'delay'};

  Object? get(ScriptableObject obj, String prop) {
    // script may add some properties to the object
    if (obj.hasExpando(prop)) {
      // Note: pdf.js binds the functions to obj, see the library comment.
      return obj.getExpando(prop);
    }

    if (!prop.startsWith('_') && obj.hasMember(prop)) {
      // return only public properties
      // i.e. the ones not starting with a '_'
      return obj.readMember(prop);
    }

    return null;
  }

  bool set(ScriptableObject obj, String prop, Object? value) {
    // If the field is a container for other fields then
    // dispatch the kids.
    for (final kid in obj.kidProxies) {
      kid.setProperty(prop, value);
    }

    if (!prop.startsWith('_') && obj.hasMember(prop)) {
      final old = obj.readMember(prop);
      obj.writeMember(prop, value);
      final send = obj.send;
      if (!nosend.contains(prop) &&
          send != null &&
          obj.id != null &&
          old is! Function) {
        final data = <String, dynamic>{'id': obj.id};
        data[prop] = prop == 'value' ? obj.getValue() : obj.readMember(prop);

        // send the updated value to the other side
        final siblings = obj.siblings;
        if (siblings == null) {
          send(data);
        } else {
          data['siblings'] = siblings;
          send(data);
        }
      }
    } else {
      obj.setExpando(prop, value);
    }
    return true;
  }

  bool has(ScriptableObject obj, String prop) =>
      obj.hasExpando(prop) || (!prop.startsWith('_') && obj.hasMember(prop));

  Object? getPrototypeOf(ScriptableObject obj) => null;

  bool setPrototypeOf(ScriptableObject obj, Object? proto) => false;

  bool isExtensible(ScriptableObject obj) => true;

  bool preventExtensions(ScriptableObject obj) => false;

  ScriptingPropertyDescriptor? getOwnPropertyDescriptor(
    ScriptableObject obj,
    String prop,
  ) {
    if (obj.hasExpando(prop)) {
      return ScriptingPropertyDescriptor(value: obj.getExpando(prop));
    }

    if (!prop.startsWith('_') && obj.hasMember(prop)) {
      return ScriptingPropertyDescriptor(value: obj.readMember(prop));
    }

    return null;
  }

  bool defineProperty(
    ScriptableObject obj,
    String key,
    ScriptingPropertyDescriptor descriptor,
  ) {
    obj.setExpando(key, descriptor.value);
    return true;
  }

  /// As in pdf.js, the trap doesn't report success (it returns `undefined`).
  bool deleteProperty(ScriptableObject obj, String prop) {
    if (obj.hasExpando(prop)) {
      obj.deleteExpando(prop);
    }
    return false;
  }

  List<String> ownKeys(ScriptableObject obj) => <String>[
        ...obj.expandoNames,
        ...obj.ownMemberNames.where((k) => !k.startsWith('_')),
      ];
}

/// The equivalent of `new Proxy(target, handler)`.
final class ScriptingProxy with ScriptingValue {
  ScriptingProxy(this.target, [ProxyHandler? handler])
      : handler = handler ?? ProxyHandler.standard;

  /// The wrapped object.
  final ScriptableObject target;

  final ProxyHandler handler;

  @override
  Object? getProperty(String name) => handler.get(target, name);

  @override
  bool setProperty(String name, Object? value) =>
      handler.set(target, name, value);

  @override
  bool hasProperty(String name) => handler.has(target, name);

  @override
  bool deleteProperty(String name) => handler.deleteProperty(target, name);

  @override
  List<String> ownKeys() => handler.ownKeys(target);

  /// Calls the method [name] with [args], like `proxy[name](...args)`.
  Object? call(String name, [List<Object?> args = const <Object?>[]]) {
    final function = getProperty(name);
    if (function is! ScriptingFunction) {
      throw ArgumentError('$name is not a function');
    }
    return function(args);
  }
}

/// The `{ obj, wrapped }` pairs used by pdf.js to keep a scripting object
/// together with its proxy.
final class WrappedObject<T extends ScriptableObject> {
  WrappedObject(this.obj, [ProxyHandler? handler])
      : wrapped = ScriptingProxy(obj, handler);

  final T obj;

  final ScriptingProxy wrapped;
}

/// Exposes an already ported [PDFObject] (`Color`, `Util`, ...) through a
/// [ScriptingProxy] using the given member table.
final class ScriptableAdapter with ScriptableObject {
  ScriptableAdapter(this.object, this.scriptingMembers);

  final PDFObject object;

  @override
  final Map<String, ScriptingMember> scriptingMembers;

  @override
  Map<String, dynamic> get expandos => object.expandos;

  @override
  ScriptingSend? get send => object.send;

  @override
  Object? get id => object.id;
}
