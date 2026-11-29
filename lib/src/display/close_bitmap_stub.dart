// Copyright 2026. Apache License 2.0.

/// Closes a decoded image (`ImageBitmap.close()`), outside the browsers.
void closeBitmap(Object bitmap) {
  try {
    (bitmap as dynamic).close();
  } on NoSuchMethodError {
    // Not closable.
  }
}
