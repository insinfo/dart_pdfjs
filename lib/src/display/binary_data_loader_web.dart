// Copyright 2026. Apache License 2.0.

import 'binary_data_factory.dart';
import 'binary_data_loader_stub.dart' show BinaryDataFetch;

export 'binary_data_loader_stub.dart' show BinaryDataFetch;

/// Uses `fetch` with the base URLs given to `getDocument`, like the
/// `DOMBinaryDataFactory` of pdf.js.
BinaryDataFetch? createDefaultBinaryDataFetch({
  String? cMapUrl,
  String? standardFontDataUrl,
  String? wasmUrl,
}) {
  final factory = DOMBinaryDataFactory(
    cMapUrl: cMapUrl,
    standardFontDataUrl: standardFontDataUrl,
    wasmUrl: wasmUrl,
  );
  return (kind, filename) => factory.fetch(kind: kind, filename: filename);
}
