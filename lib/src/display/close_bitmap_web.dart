// Copyright 2026. Apache License 2.0.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// Closes a decoded image: `ImageBitmap.close()` / `VideoFrame.close()`
/// (a dynamic Dart call doesn't reach the JavaScript method).
void closeBitmap(Object bitmap) {
  try {
    final object = bitmap as JSObject;
    if (object.has('close')) {
      object.callMethod<JSAny?>('close'.toJS);
    }
  } catch (_) {
    // Not closable.
  }
}
