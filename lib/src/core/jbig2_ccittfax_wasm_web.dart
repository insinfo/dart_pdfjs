// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Browser half of `jbig2_ccittfax_wasm.dart`: the minimal Emscripten
/// runtime needed by `jbig2.wasm`, replacing the generated JavaScript glue
/// `external/jbig2/jbig2.js` of pdf.js.
///
/// The glue is minified: the module imports its functions as `a.a` … `a.h`
/// and exports its memory and functions as `i` … `o`. The import section of
/// the module is checked with `wasm_binary_reader.dart` before the
/// instantiation, so that a rebuilt `jbig2.wasm` with other imports is
/// rejected (falling back to the pure Dart decoders) instead of failing in
/// the middle of a decoding.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'jbig2_ccittfax_wasm.dart' show JBig2WasmModule;
import 'wasm_binary_reader.dart';
import 'wasm_js.dart';

bool get isWebAssemblySupported => isJSWebAssemblyAvailable;

/// The exports of `jbig2.wasm` (see `assignWasmExports` in `jbig2.js`).
extension type _JBig2Exports._(JSObject _) implements JSObject {
  @JS('i')
  external JSWasmMemory get memory;

  /// `__wasm_call_ctors`, called by `initRuntime`.
  @JS('j')
  external void wasmCallCtors();

  @JS('k')
  external int malloc(int size);

  @JS('l')
  external void free(int ptr);

  @JS('m')
  external void jbig2Decode(
    int ptr,
    int size,
    int width,
    int height,
    int globalsPtr,
    int globalsSize,
  );

  @JS('n')
  external void ccittDecode(
    int ptr,
    int size,
    int width,
    int height,
    int k,
    int endOfLine,
    int encodedByteAlign,
    int blackIs1,
    int columns,
    int rows,
  );

  /// `__emscripten_timeout`.
  @JS('o')
  external void emscriptenTimeout(int which, double now);
}

extension on JSUint8Array {
  external JSUint8Array subarray(int begin, int end);

  @JS('set')
  external void setArray(JSUint8Array array, int offset);
}

/// `ExitStatus` of the Emscripten runtime.
final class _ExitStatus implements Exception {
  _ExitStatus(this.status);

  final String name = 'ExitStatus';
  final int status;

  String get message => 'Program terminated with exit($status)';

  @override
  String toString() => '$name: $message';
}

/// The import name of each function of the runtime, with the signature the
/// module must declare for it (see `wasmImports` in `jbig2.js`).
const Map<String, String> _importSignatures = {
  'a': '(i32) -> ()', // _proc_exit
  'b': '() -> ()', // __emscripten_runtime_keepalive_clear
  'c': '(i32, f64) -> (i32)', // __setitimer_js
  'd': '(i32) -> (i32)', // _emscripten_resize_heap
  'e': '() -> ()', // __abort_js
  'f': '(i32, i32, i32) -> ()', // _setLineData
  'g': '(i32) -> ()', // _createImageData
  'h': '(i32, i32, i32, i32) -> ()', // _setImageData
};

/// Checks that the runtime provides every import of the module [bytes].
void _checkImports(Uint8List bytes) {
  final info = WasmModuleInfo.parse(bytes);
  for (final import in info.imports) {
    final expected =
        import.module == 'a' ? _importSignatures[import.field] : null;
    final actual = info.importType(import)?.toString();
    if (import.kind != WasmExternalKind.function ||
        expected == null ||
        expected != actual) {
      throw StateError(
        'Unsupported jbig2.wasm import "${import.module}.${import.field}" '
        '(${actual ?? 'kind ${import.kind}'}).',
      );
    }
  }
}

final class _EmscriptenJBig2Module implements JBig2WasmModule {
  _EmscriptenJBig2Module(this._warn);

  final void Function(String message) _warn;

  late final _JBig2Exports _exports;

  late final JSWasmMemory _wasmMemory;

  // HEAPU8, updated by updateMemoryViews.
  late JSUint8Array _heapU8JS;

  late Uint8List _heapU8;

  @override
  Uint8List? imageData;

  bool _abort = false;

  int _exitStatus = 0;

  bool _noExitRuntime = true;

  int _runtimeKeepaliveCounter = 0;

  final Map<int, (Timer, double)> _timers = <int, (Timer, double)>{};

  void _err(String message) => _warn(message);

  void _updateMemoryViews() {
    _heapU8JS = JSUint8Array(_wasmMemory.buffer);
    _heapU8 = _heapU8JS.toDart;
  }

  Never _abortRuntime(String what) {
    what = 'Aborted($what)';
    _err(what);
    _abort = true;
    what += '. Build with -sASSERTIONS for more info.';
    throw StateError(what);
  }

  // __abort_js
  void _abortJs() {
    _abortRuntime('');
  }

  bool _keepRuntimeAlive() => _noExitRuntime || _runtimeKeepaliveCounter > 0;

  Never _quit(int status, Object toThrow) => throw toThrow;

  void _procExit(int code) {
    _exitStatus = code;
    if (!_keepRuntimeAlive()) {
      _abort = true;
    }
    _quit(code, _ExitStatus(code));
  }

  int? _handleException(Object e) {
    if (e is _ExitStatus || e == 'unwind') {
      return _exitStatus;
    }
    _quit(1, e);
  }

  void _maybeExit() {
    if (!_keepRuntimeAlive()) {
      try {
        _procExit(_exitStatus);
      } catch (e) {
        _handleException(e);
      }
    }
  }

  void _callUserCallback(void Function() func) {
    if (_abort) {
      return;
    }
    try {
      func();
    } catch (e) {
      _handleException(e);
    } finally {
      _maybeExit();
    }
  }

  static double _emscriptenGetNow() =>
      ((globalContext['performance'] as JSObject)
              .callMethod<JSNumber>('now'.toJS))
          .toDartDouble;

  int _setitimerJs(int which, double timeoutMs) {
    final timer = _timers.remove(which);
    timer?.$1.cancel();
    if (timeoutMs == 0) {
      return 0;
    }
    final id = Timer(
      Duration(microseconds: (timeoutMs * 1000).round()),
      () {
        _timers.remove(which);
        try {
          _callUserCallback(
            () => _exports.emscriptenTimeout(which, _emscriptenGetNow()),
          );
        } catch (e) {
          // Upstream lets the exception escape from the `setTimeout`
          // callback; report it instead of failing the zone.
          _err('$e');
        }
      },
    );
    _timers[which] = (id, timeoutMs);
    return 0;
  }

  void _createImageData(int size) {
    imageData = Uint8List(size);
  }

  static const int _heapMax = 2147483648;

  static int _alignMemory(num size, int alignment) =>
      (size / alignment).ceil() * alignment;

  bool _growMemory(int size) {
    final oldHeapSize = _wasmMemory.buffer.toDart.lengthInBytes;
    final pages = ((size - oldHeapSize + 65535) / 65536).truncate();
    try {
      _wasmMemory.grow(pages);
      _updateMemoryViews();
      return true;
    } catch (_) {
      return false;
    }
  }

  int _emscriptenResizeHeap(int requestedSize) {
    final oldSize = _heapU8.length;
    requestedSize &= 0xffffffff;
    const maxHeapSize = _heapMax;
    if (requestedSize > maxHeapSize) {
      return 0;
    }
    for (var cutDown = 1; cutDown <= 4; cutDown *= 2) {
      var overGrownHeapSize = oldSize * (1 + .2 / cutDown);
      if (overGrownHeapSize > requestedSize + 100663296) {
        overGrownHeapSize = (requestedSize + 100663296).toDouble();
      }
      final newSize = _alignMemory(
        requestedSize > overGrownHeapSize ? requestedSize : overGrownHeapSize,
        65536,
      );
      if (_growMemory(newSize < maxHeapSize ? newSize : maxHeapSize)) {
        return 1;
      }
    }
    return 0;
  }

  void _setImageData(int arrayPtr, int pitch8, int pitch32, int height) {
    if (pitch32 == pitch8) {
      imageData = Uint8List.fromList(
        _heapU8JS.subarray(arrayPtr, arrayPtr + pitch32 * height).toDart,
      );
      return;
    }
    final destSize = pitch8 * height;
    final data = imageData = Uint8List(destSize);
    for (var srcStart = arrayPtr, destStart = 0;
        destStart < destSize;
        srcStart += pitch32, destStart += pitch8) {
      data.setRange(destStart, destStart + pitch8, _heapU8, srcStart);
    }
  }

  void _setLineData(int linePtr, int pitch8, int offset) {
    imageData!.setRange(offset, offset + pitch8, _heapU8, linePtr);
  }

  JSObject _getWasmImports() {
    final wasmImports = JSObject()
      ..['e'] = _abortJs.toJS
      ..['b'] = (() {
        _noExitRuntime = false;
        _runtimeKeepaliveCounter = 0;
      }).toJS
      ..['c'] = _setitimerJs.toJS
      ..['g'] = _createImageData.toJS
      ..['d'] = _emscriptenResizeHeap.toJS
      ..['a'] = _procExit.toJS
      ..['h'] = _setImageData.toJS
      ..['f'] = _setLineData.toJS;
    return JSObject()..['a'] = wasmImports;
  }

  Future<void> instantiate(Uint8List bytes) async {
    _checkImports(bytes);
    final instance = await instantiateWasm(bytes, _getWasmImports());
    // receiveInstance: assignWasmExports + updateMemoryViews.
    _exports = instance.exports as _JBig2Exports;
    _wasmMemory = _exports.memory;
    _updateMemoryViews();
    // run → initRuntime.
    _exports.wasmCallCtors();
  }

  @override
  int malloc(int size) => _exports.malloc(size);

  @override
  void free(int ptr) => _exports.free(ptr);

  @override
  void writeArrayToMemory(Uint8List array, int ptr) {
    _heapU8JS.setArray(array.toJS, ptr);
  }

  @override
  void jbig2Decode(
    int ptr,
    int size,
    int width,
    int height,
    int globalsPtr,
    int globalsSize,
  ) =>
      _exports.jbig2Decode(ptr, size, width, height, globalsPtr, globalsSize);

  @override
  void ccittDecode(
    int ptr,
    int size,
    int width,
    int height,
    int k,
    int endOfLine,
    int encodedByteAlign,
    int blackIs1,
    int columns,
    int rows,
  ) =>
      _exports.ccittDecode(
        ptr,
        size,
        width,
        height,
        k,
        endOfLine,
        encodedByteAlign,
        blackIs1,
        columns,
        rows,
      );
}

/// Instantiates `jbig2.wasm` ([bytes]) with the Dart Emscripten runtime
/// (`JBig2({warn, instantiateWasm})` upstream).
Future<JBig2WasmModule> instantiateJBig2Wasm(
  Uint8List bytes,
  void Function(String message) warn,
) async {
  final module = _EmscriptenJBig2Module(warn);
  await module.instantiate(bytes);
  return module;
}
