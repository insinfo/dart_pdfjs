// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Browser half of `wasm_compiler.dart`: synchronously instantiates the
/// generated module through the JavaScript `WebAssembly` API and wraps it
/// (`_makeWrapper` upstream).
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import '../wasm_js.dart';
import 'js_evaluator.dart' show PostScriptJsFunction;
import 'wasm_compiler.dart' show psWasmMathImports;

bool get isWebAssemblySupported => isJSWebAssemblyAvailable;

// Import object for WebAssembly instantiation — only the functions declared
// in psWasmMathImports, keyed by their field name.
final JSObject _mathImportObject = () {
  final math = globalContext['Math'] as JSObject;
  final functions = JSObject();
  for (final import in psWasmMathImports) {
    functions[import.field] = math[import.field];
  }
  return JSObject()..['Math'] = functions;
}();

/// Build a wrapper around a compiled Wasm instance.
///
/// The returned function has the signature `(src, srcOffset, dest,
/// destOffset)`. It reads nIn f64 inputs from `src` starting at `srcOffset`,
/// and writes nOut clamped f64 outputs to `dest` starting at `destOffset`.
PostScriptJsFunction _makeWrapper(JSObject exports, int nIn, int nOut) {
  final fn = exports.exportedFunction('fn');
  final mem = exports.exportedMemory('mem');
  // The module never grows its memory, so the view stays valid.
  final outView = JSFloat64Array(mem.buffer, 0, nOut).toDart;

  // Unrolled for common arities (1-4) to avoid loop overhead.
  final void Function(List<num> dest, int destOffset) writeOut;
  switch (nOut) {
    case 1:
      writeOut = (dest, destOffset) {
        dest[destOffset] = outView[0];
      };
    case 2:
      writeOut = (dest, destOffset) {
        dest[destOffset] = outView[0];
        dest[destOffset + 1] = outView[1];
      };
    case 3:
      writeOut = (dest, destOffset) {
        dest[destOffset] = outView[0];
        dest[destOffset + 1] = outView[1];
        dest[destOffset + 2] = outView[2];
      };
    case 4:
      writeOut = (dest, destOffset) {
        dest[destOffset] = outView[0];
        dest[destOffset + 1] = outView[1];
        dest[destOffset + 2] = outView[2];
        dest[destOffset + 3] = outView[3];
      };
    default:
      writeOut = (dest, destOffset) {
        for (var i = 0; i < nOut; i++) {
          dest[destOffset + i] = outView[i];
        }
      };
  }

  JSNumber arg(List<num> src, int index) => src[index].toDouble().toJS;

  // Specialize the call site for each arity so that the engine sees a
  // fixed-argument call rather than a spread.
  switch (nIn) {
    case 0:
      return (src, srcOffset, dest, destOffset) {
        fn.callAsFunction();
        writeOut(dest, destOffset);
      };
    case 1:
      return (src, srcOffset, dest, destOffset) {
        fn.callAsFunction(null, arg(src, srcOffset));
        writeOut(dest, destOffset);
      };
    case 2:
      return (src, srcOffset, dest, destOffset) {
        fn.callAsFunction(
          null,
          arg(src, srcOffset),
          arg(src, srcOffset + 1),
        );
        writeOut(dest, destOffset);
      };
    case 3:
      return (src, srcOffset, dest, destOffset) {
        fn.callAsFunction(
          null,
          arg(src, srcOffset),
          arg(src, srcOffset + 1),
          arg(src, srcOffset + 2),
        );
        writeOut(dest, destOffset);
      };
    case 4:
      return (src, srcOffset, dest, destOffset) {
        fn.callAsFunction(
          null,
          arg(src, srcOffset),
          arg(src, srcOffset + 1),
          arg(src, srcOffset + 2),
          arg(src, srcOffset + 3),
        );
        writeOut(dest, destOffset);
      };
    default:
      // Fallback for unusual arities: pre-allocate once, copy per call.
      final inBuf = JSArray<JSNumber>.withLength(nIn);
      return (src, srcOffset, dest, destOffset) {
        for (var i = 0; i < nIn; i++) {
          inBuf[i] = arg(src, srcOffset + i);
        }
        // `callMethod` would drop the `null` this argument.
        fn.callMethodVarArgs<JSAny?>('apply'.toJS, [null, inBuf]);
        writeOut(dest, destOffset);
      };
  }
}

PostScriptJsFunction? instantiatePostScriptWasm(
  Uint8List bytes,
  int nIn,
  int nOut,
) {
  try {
    final instance = JSWasmInstance(
      JSWasmModule(bytes.toJS),
      _mathImportObject,
    );
    return _makeWrapper(instance.exports, nIn, nOut);
  } catch (_) {
    return null;
  }
}
