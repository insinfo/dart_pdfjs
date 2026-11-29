// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Outside the browsers there is no `WebAssembly` API: the compiled modules
/// can't be instantiated and `PDFFunctionFactory` uses the evaluator of
/// `js_evaluator.dart`.
library;

import 'dart:typed_data';

import 'js_evaluator.dart' show PostScriptJsFunction;

bool get isWebAssemblySupported => false;

PostScriptJsFunction? instantiatePostScriptWasm(
  Uint8List bytes,
  int nIn,
  int nOut,
) =>
    null;
