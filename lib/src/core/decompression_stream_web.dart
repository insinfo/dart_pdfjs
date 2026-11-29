// Copyright 2026. Apache License 2.0.

/// The browser `DecompressionStream` (Compression Streams API), used by
/// pdf.js `DecodeStream.asyncGetBytesFromDecompressionStream`.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Whether the `DecompressionStream` API is available.
bool get isSupported => globalContext.has('DecompressionStream');

/// Decompresses [bytes] with `new DecompressionStream(format)`, or returns
/// `null` when the API is missing or the data can't be decompressed (for
/// example because there are extra bytes after the end of the compressed
/// data).
Future<Uint8List?> decompress(Uint8List bytes, String format) async {
  try {
    final decompressor = web.DecompressionStream(format);
    final readable = web.Blob(<JSAny>[bytes.toJS].toJS)
        .stream()
        .pipeThrough(web.ReadableWritablePair(
          readable: decompressor.readable,
          writable: decompressor.writable,
        ));
    final buffer = await web.Response(readable).arrayBuffer().toDart;
    return buffer.toDart.asUint8List();
  } catch (_) {
    return null;
  }
}
