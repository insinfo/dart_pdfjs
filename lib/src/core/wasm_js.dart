// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Minimal `dart:js_interop` bindings of the JavaScript `WebAssembly` API
/// (`WebAssembly.Module`, `Instance`, `Memory`, `instantiate`), used by the
/// Wasm parts of the core (`postscript/wasm_compiler_web.dart`,
/// `jbig2_ccittfax_wasm_web.dart`).
///
/// Web only: import it through a conditional import
/// (`if (dart.library.js_interop)`) so that the core keeps compiling on the
/// VM.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

/// Whether the global `WebAssembly` object exists (it may be disabled, e.g.
/// by a Content Security Policy without `wasm-unsafe-eval`, or by the
/// browser settings).
bool get isJSWebAssemblyAvailable => globalContext.has('WebAssembly');

/// `WebAssembly.Module`: a compiled, stateless module.
@JS('WebAssembly.Module')
extension type JSWasmModule._(JSObject _) implements JSObject {
  /// Synchronous compilation; only allowed for small modules (< 4 KB in most
  /// browsers) on the main thread.
  external JSWasmModule(JSAny bytes);
}

/// `WebAssembly.Instance`: a module instantiated with its imports.
@JS('WebAssembly.Instance')
extension type JSWasmInstance._(JSObject _) implements JSObject {
  /// Synchronous instantiation.
  external JSWasmInstance(JSWasmModule module, [JSObject? importObject]);

  /// The exported functions, memories, tables and globals, by name.
  external JSObject get exports;
}

/// `WebAssembly.Memory`: a resizable `ArrayBuffer`.
@JS('WebAssembly.Memory')
extension type JSWasmMemory._(JSObject _) implements JSObject {
  /// The current buffer; it is detached (and replaced) when the memory
  /// grows.
  external JSArrayBuffer get buffer;

  /// Grows the memory by [delta] pages of 64 KiB, returning the previous
  /// size in pages; throws a `RangeError` when it cannot grow.
  external int grow(int delta);
}

/// The `{module, instance}` pair resolved by `WebAssembly.instantiate`.
extension type JSWasmInstantiatedSource._(JSObject _) implements JSObject {
  external JSWasmModule get module;
  external JSWasmInstance get instance;
}

@JS('WebAssembly.instantiate')
external JSPromise<JSWasmInstantiatedSource> _instantiate(
  JSAny bytes, [
  JSObject? importObject,
]);

/// `WebAssembly.instantiate(bytes, importObject)`: asynchronous compilation
/// and instantiation, without the size limit of [JSWasmModule].
Future<JSWasmInstance> instantiateWasm(
  Uint8List bytes, [
  JSObject? importObject,
]) async {
  final source = await _instantiate(bytes.toJS, importObject).toDart;
  return source.instance;
}

/// The typed accessors of an `Instance.exports` object.
extension JSWasmExports on JSObject {
  /// The exported function [name].
  JSFunction exportedFunction(String name) {
    final value = this[name];
    if (value == null || !value.isA<JSFunction>()) {
      throw StateError('Missing Wasm export function "$name".');
    }
    return value as JSFunction;
  }

  /// The exported memory [name].
  JSWasmMemory exportedMemory(String name) {
    final value = this[name];
    if (value == null || !value.isA<JSObject>()) {
      throw StateError('Missing Wasm export memory "$name".');
    }
    return value as JSWasmMemory;
  }
}
