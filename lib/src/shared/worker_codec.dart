// Copyright 2026. Apache License 2.0.

/// Conversion between Dart message values and JavaScript values that can go
/// through `postMessage` (the structured clone algorithm).
///
/// pdf.js posts plain JavaScript objects between the main thread and its
/// worker. The Dart port builds the same messages with Dart maps and lists;
/// this codec translates them at the boundary of a real Web Worker:
///
/// - `null`, `bool`, `num`, `String`, typed data and `ByteBuffer` map to their
///   JavaScript counterparts;
/// - `List`/`Set` become arrays and `Map`s with `String` keys become objects;
/// - maps with non-`String` keys, `DateTime` and the core classes found in
///   messages (`Ref`, `Name`, `Glyph`) use tagged objects and are rebuilt on
///   the receiving side. pdf.js receives plain objects there (the structured
///   clone of the class instances); rebuilding the Dart types instead keeps
///   the fake worker (which doesn't clone) and a real worker delivering the
///   very same values to the display layer.
///
/// Numbers keep dart2js semantics on decoding: integral values are `int`.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import '../core/fonts.dart' show Glyph;
import '../core/image_bitmap_web.dart' show isTransferableImage;
import '../core/primitives.dart';

const String _tagKey = '__dartPdfjsType';
const String _mapTag = 'Map';
const String _dateTag = 'Date';
const String _refTag = 'Ref';
const String _nameTag = 'Name';
const String _glyphTag = 'Glyph';

/// Encodes a Dart message so that it can be passed to `postMessage`.
JSAny? encodeWorkerMessage(Object? value) => _encode(value);

/// The `ImageBitmap`s and `VideoFrame`s of [transfers] (the transfer list of
/// pdf.js), which `postMessage` must transfer. Buffers are not transferred:
/// they are copied, which keeps the Dart views on the sending side usable.
JSArray<JSAny>? workerMessageTransfers(List<dynamic>? transfers) {
  if (transfers == null) {
    return null;
  }
  final images = <JSAny>[
    for (final value in transfers)
      if (isTransferableImage(value)) value as JSAny,
  ];
  return images.isEmpty ? null : images.toJS;
}

/// Decodes a value received from `MessageEvent.data`.
Object? decodeWorkerMessage(JSAny? value) => _decode(value);

JSAny? _encode(Object? value) {
  // The most frequent kinds first: plain values, lists and maps (typed data
  // must be tested before `Iterable`).
  switch (value) {
    case null:
      return null;
    case final num n:
      return n.toJS;
    case final String s:
      return s.toJS;
    case final bool b:
      return b.toJS;
    case final Glyph glyph:
      // `category` is purposely non-serializable, as in pdf.js.
      final object = JSObject();
      object.setProperty(_tagKey.toJS, _glyphTag.toJS);
      object.setProperty('originalCharCode'.toJS, glyph.originalCharCode.toJS);
      object.setProperty('fontChar'.toJS, glyph.fontChar.toJS);
      object.setProperty('unicode'.toJS, glyph.unicode.toJS);
      object.setProperty('accent'.toJS, _encode(glyph.accent));
      object.setProperty('width'.toJS, glyph.width.toJS);
      object.setProperty('vmetric'.toJS, _encode(glyph.vmetric));
      object.setProperty('operatorListId'.toJS, _encode(glyph.operatorListId));
      object.setProperty('isSpace'.toJS, glyph.isSpace.toJS);
      object.setProperty('isInFont'.toJS, glyph.isInFont.toJS);
      return object;
    case final TypedData data:
      return _encodeTypedData(data);
    case final List<Object?> list:
      final length = list.length;
      final array = JSArray<JSAny?>.withLength(length);
      for (var i = 0; i < length; i++) {
        array[i] = _encode(list[i]);
      }
      return array;
    case final Map<Object?, Object?> map:
      if (map.keys.every((key) => key is String)) {
        final object = JSObject();
        map.forEach((key, entry) {
          object.setProperty((key! as String).toJS, _encode(entry));
        });
        return object;
      }
      return _object({
        _tagKey: _mapTag,
        'entries': [
          for (final entry in map.entries) [entry.key, entry.value],
        ],
      });
    case final Ref ref:
      return _object({_tagKey: _refTag, 'num': ref.num, 'gen': ref.gen});
    case final Name name:
      return _object({_tagKey: _nameTag, 'name': name.name});
    case final ByteBuffer v:
      return v.toJS;
    case final DateTime date:
      return _object({
        _tagKey: _dateTag,
        'ms': date.millisecondsSinceEpoch,
        'utc': date.isUtc,
      });
    case final Iterable<Object?> list:
      return <JSAny?>[for (final item in list) _encode(item)].toJS;
  }
  if (isTransferableImage(value)) {
    // `ImageBitmap`/`VideoFrame` of the decoded images: cloned or
    // transferred by `postMessage` itself.
    return value as JSAny;
  }
  throw ArgumentError.value(
    value,
    'value',
    'Cannot send ${value.runtimeType} through the PDF worker',
  );
}

JSAny _encodeTypedData(TypedData data) {
  switch (data) {
    case final Uint8List v:
      return v.toJS;
    case final Uint8ClampedList v:
      return v.toJS;
    case final Int8List v:
      return v.toJS;
    case final Uint16List v:
      return v.toJS;
    case final Int16List v:
      return v.toJS;
    case final Uint32List v:
      return v.toJS;
    case final Int32List v:
      return v.toJS;
    case final Float32List v:
      return v.toJS;
    case final Float64List v:
      return v.toJS;
    case final ByteData v:
      return v.toJS;
  }
  throw ArgumentError.value(
    data,
    'value',
    'Cannot send ${data.runtimeType} through the PDF worker',
  );
}

JSObject _object(Map<String, Object?> map) {
  final object = JSObject();
  for (final entry in map.entries) {
    object.setProperty(entry.key.toJS, _encode(entry.value));
  }
  return object;
}

Object? _decode(JSAny? value) {
  if (value == null || value.isUndefinedOrNull) {
    return null;
  }
  if (value.typeofEquals('number')) {
    return _number((value as JSNumber).toDartDouble);
  }
  if (value.typeofEquals('string')) {
    return (value as JSString).toDart;
  }
  if (value.typeofEquals('boolean')) {
    return (value as JSBoolean).toDart;
  }
  if (!value.typeofEquals('object')) {
    throw ArgumentError('Unsupported value received from the PDF worker');
  }
  if (_isArray(value)) {
    final array = value as JSArray<JSAny?>;
    final length = array.length;
    final list = List<dynamic>.filled(length, null, growable: true);
    for (var i = 0; i < length; i++) {
      list[i] = _decode(array[i]);
    }
    return list;
  }
  // A single `ArrayBuffer.isView` test instead of one `instanceof` per typed
  // array kind: most of the values are plain objects.
  if (_isView(value)) {
    return _decodeView(value as JSObject);
  }
  final object = value as JSObject;
  final tag = object.getProperty<JSAny?>(_tagKey.toJS);
  if (tag != null && tag.typeofEquals('string')) {
    switch ((tag as JSString).toDart) {
      case _mapTag:
        final entries = _decode(object.getProperty('entries'.toJS));
        return <dynamic, dynamic>{
          for (final entry in entries! as List<dynamic>)
            (entry as List<dynamic>)[0]: entry[1],
        };
      case _refTag:
        return Ref.get(
          _decode(object.getProperty('num'.toJS))! as int,
          _decode(object.getProperty('gen'.toJS))! as int,
        );
      case _nameTag:
        return Name.get(_decode(object.getProperty('name'.toJS)));
      case _glyphTag:
        Object? field(String name) => _decode(object.getProperty(name.toJS));
        return Glyph(
          field('originalCharCode')! as int,
          field('fontChar')! as String,
          field('unicode')! as String,
          field('accent'),
          field('width')! as num,
          field('vmetric'),
          field('operatorListId'),
          field('isSpace') == true,
          field('isInFont') == true,
        );
      case _dateTag:
        final ms = _decode(object.getProperty('ms'.toJS))! as num;
        return DateTime.fromMillisecondsSinceEpoch(
          ms.toInt(),
          isUtc: _decode(object.getProperty('utc'.toJS)) == true,
        );
    }
  }
  // The structured clone of a plain object has the `Object` prototype; only
  // the other objects need the (slower) `instanceof` tests.
  if (!_isPlainObject(object)) {
    if (value.instanceOfString('ArrayBuffer')) {
      return (value as JSArrayBuffer).toDart;
    }
    if (isTransferableImage(value)) {
      return value;
    }
  }
  final keys = _keys(object);
  final length = keys.length;
  final map = <String, dynamic>{};
  for (var i = 0; i < length; i++) {
    final key = keys[i];
    map[key.toDart] = _decode(object.getProperty(key));
  }
  return map;
}

Object _decodeView(JSObject view) {
  final constructor = view.getProperty<JSObject>('constructor'.toJS);
  switch (constructor.getProperty<JSString>('name'.toJS).toDart) {
    case 'Uint8Array':
      return (view as JSUint8Array).toDart;
    case 'Uint8ClampedArray':
      return (view as JSUint8ClampedArray).toDart;
    case 'Int8Array':
      return (view as JSInt8Array).toDart;
    case 'Uint16Array':
      return (view as JSUint16Array).toDart;
    case 'Int16Array':
      return (view as JSInt16Array).toDart;
    case 'Uint32Array':
      return (view as JSUint32Array).toDart;
    case 'Int32Array':
      return (view as JSInt32Array).toDart;
    case 'Float32Array':
      return (view as JSFloat32Array).toDart;
    case 'Float64Array':
      return (view as JSFloat64Array).toDart;
    case 'DataView':
      return (view as JSDataView).toDart;
  }
  throw ArgumentError('Unsupported value received from the PDF worker');
}

/// Whether this code is compiled to JavaScript, where integral doubles are
/// already `int`s (so [_number] doesn't change the value).
const bool _isJavaScript = identical(1, 1.0);

num _number(double value) {
  if (_isJavaScript) {
    return value;
  }
  if (value.isFinite &&
      value == value.truncateToDouble() &&
      value.abs() <= 9007199254740991 &&
      !(value == 0 && value.isNegative)) {
    return value.toInt();
  }
  return value;
}

@JS('Object.keys')
external JSArray<JSString> _keys(JSObject object);

@JS('Object.getPrototypeOf')
external JSAny? _getPrototypeOf(JSObject object);

@JS('Object.prototype')
external JSObject get _objectPrototype;

bool _isPlainObject(JSObject object) {
  final prototype = _getPrototypeOf(object);
  return prototype == null || prototype.strictEquals(_objectPrototype).toDart;
}

@JS('Array.isArray')
external bool _isArray(JSAny value);

@JS('ArrayBuffer.isView')
external bool _isView(JSAny value);
