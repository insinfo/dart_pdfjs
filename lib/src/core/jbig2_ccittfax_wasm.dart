// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of pdf.js `src/core/jbig2_ccittFax_wasm.js`: decodes the JBIG2 and
/// CCITTFax images with `jbig2.wasm`, PDFium's decoders compiled to
/// WebAssembly with Emscripten (`external/jbig2/` upstream).
///
/// The module is fetched from the `wasmUrl` API option, by the worker itself
/// (`useWorkerFetch`) or by the main thread (`FetchBinaryData` message of
/// kind `wasmUrl`), exactly like upstream. The Emscripten JavaScript glue
/// (`external/jbig2/jbig2.js`) is replaced by a minimal Emscripten runtime
/// written in Dart (`jbig2_ccittfax_wasm_web.dart`), which provides the
/// imports of the module (memory growth, abort, exit, timers and the image
/// data callbacks) and instantiates it through the JavaScript `WebAssembly`
/// API. Outside the browsers there is no such API: [decode] then throws and
/// `Jbig2Stream`/`CCITTFaxStream` use the pure Dart decoders, as upstream
/// does whenever the Wasm decoder is unavailable.
library;

import 'dart:async';
import 'dart:typed_data';

import '../shared/message_handler.dart';
import '../shared/util.dart';
import 'ccitt.dart' show CCITTFaxDecoderOptions;
import 'evaluator.dart' show PartialEvaluator;
import 'jbig2.dart' show Jbig2Error;
import 'jbig2_ccittfax_wasm_stub.dart'
    if (dart.library.js_interop) 'jbig2_ccittfax_wasm_web.dart' as platform;

/// The instantiated Emscripten module (`Module` in the Emscripten glue):
/// the exports used by [JBig2CCITTFaxWasmImage.decode] and the image data
/// produced by the decoders.
abstract interface class JBig2WasmModule {
  /// `Module._malloc`.
  int malloc(int size);

  /// `Module._free`.
  void free(int ptr);

  /// `Module.writeArrayToMemory`.
  void writeArrayToMemory(Uint8List array, int ptr);

  /// `Module._jbig2_decode`.
  void jbig2Decode(
    int ptr,
    int size,
    int width,
    int height,
    int globalsPtr,
    int globalsSize,
  );

  /// `Module._ccitt_decode`.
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
  );

  /// `Module.imageData`, set by the decoders (through the imported
  /// `_createImageData`/`_setImageData`/`_setLineData` functions).
  Uint8List? imageData;
}

class JBig2CCITTFaxWasmImage {
  static const String _filename = 'jbig2.wasm';

  static Uint8List? _buffer;

  static MessageHandler? _handler;

  static Future<JBig2WasmModule?>? _modulePromise;

  static bool _useWasm = true;

  static bool _useWorkerFetch = true;

  static String? _wasmUrl;

  /// Whether this platform can run the Wasm decoders at all (the JavaScript
  /// `WebAssembly` API is available). When it can't, the streams use the
  /// pure Dart decoders directly.
  static bool get isSupported => platform.isWebAssemblySupported;

  static void setOptions({
    Object? handler,
    bool useWasm = true,
    bool useWorkerFetch = true,
    String? wasmUrl,
  }) {
    _useWasm = useWasm;
    _useWorkerFetch = useWorkerFetch;
    _wasmUrl = wasmUrl;

    if (!useWorkerFetch) {
      _handler = handler is MessageHandler ? handler : null;
    }
  }

  static Future<JBig2WasmModule?> _instantiateWasm() async {
    try {
      var buffer = _buffer;
      if (buffer == null) {
        if (_useWorkerFetch) {
          final fetcher = PartialEvaluator.binaryDataFetcher;
          if (fetcher == null) {
            throw StateError('No binary data fetcher is configured.');
          }
          buffer = await fetcher('$_wasmUrl$_filename');
        } else {
          final handler = _handler;
          if (handler == null) {
            throw StateError('Unable to fetch "$_filename" without handler.');
          }
          final data = await handler.sendWithPromise(
            'FetchBinaryData',
            <String, dynamic>{'kind': 'wasmUrl', 'filename': _filename},
          );
          buffer = data is Uint8List
              ? data
              : Uint8List.fromList((data as List).cast<int>());
        }
        _buffer = buffer;
      }
      return await platform.instantiateJBig2Wasm(buffer, warn);
    } catch (reason) {
      warn('JBig2Image#instantiateWasm: $reason');
      return null;
    } finally {
      _handler = null;
    }
  }

  /// Decodes a JBIG2 image ([globals] being the `JBIG2Globals` data), or a
  /// CCITTFax one when [ccittOptions] is given. The JBIG2 output has the
  /// PDF polarity (0 is black) and needs no inversion.
  static Future<Uint8List> decode(
    Uint8List bytes,
    int width,
    int height,
    Uint8List? globals, [
    CCITTFaxDecoderOptions? ccittOptions,
  ]) async {
    final module = await (_modulePromise ??=
        _useWasm ? _instantiateWasm() : Future<JBig2WasmModule?>.value());
    if (module == null) {
      throw Jbig2Error('JBig2 failed to initialize');
    }
    var ptr = 0, globalsPtr = 0;

    try {
      final size = bytes.length;
      ptr = module.malloc(size);
      module.writeArrayToMemory(bytes, ptr);

      if (ccittOptions != null) {
        module.ccittDecode(
          ptr,
          size,
          width,
          height,
          ccittOptions.k,
          ccittOptions.endOfLine ? 1 : 0,
          ccittOptions.encodedByteAlign ? 1 : 0,
          ccittOptions.blackIs1 ? 1 : 0,
          ccittOptions.columns,
          ccittOptions.rows,
        );
      } else {
        final globalsSize = globals != null ? globals.length : 0;
        if (globalsSize > 0) {
          globalsPtr = module.malloc(globalsSize);
          module.writeArrayToMemory(globals!, globalsPtr);
        }
        module.jbig2Decode(ptr, size, width, height, globalsPtr, globalsSize);
      }
      final imageData = module.imageData;
      if (imageData == null) {
        throw Jbig2Error('Unknown error');
      }
      module.imageData = null;

      return imageData;
    } finally {
      if (ptr != 0) {
        module.free(ptr);
      }
      if (globalsPtr != 0) {
        module.free(globalsPtr);
      }
    }
  }

  static void cleanup() {
    _modulePromise = null;
  }

  /// Also forgets the fetched module bytes (which [cleanup] keeps, as
  /// upstream), so that the next [decode] fetches it again. For the tests.
  static void resetForTesting() {
    cleanup();
    _buffer = null;
    _handler = null;
  }
}
