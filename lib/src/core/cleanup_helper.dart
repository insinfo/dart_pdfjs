// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'jbig2_ccittfax_wasm.dart';
import 'primitives.dart';
import 'unicode.dart';

void clearGlobalCaches() {
  clearPrimitiveCaches();
  clearUnicodeCaches();

  // Remove the global `JBig2CCITTFaxWasmImage` instance, since it may hold
  // references to the WebAssembly module.
  JBig2CCITTFaxWasmImage.cleanup();
}
