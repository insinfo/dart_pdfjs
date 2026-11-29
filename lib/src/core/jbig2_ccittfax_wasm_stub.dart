// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Outside the browsers there is no `WebAssembly` API: `jbig2.wasm` can't be
/// instantiated and the streams use the pure Dart JBIG2/CCITTFax decoders.
library;

import 'dart:typed_data';

import 'jbig2_ccittfax_wasm.dart' show JBig2WasmModule;

bool get isWebAssemblySupported => false;

Future<JBig2WasmModule> instantiateJBig2Wasm(
  Uint8List bytes,
  void Function(String message) warn,
) =>
    Future<JBig2WasmModule>.error(
      UnsupportedError('WebAssembly is not available on this platform.'),
    );
