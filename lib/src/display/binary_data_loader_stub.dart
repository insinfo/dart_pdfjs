// Copyright 2026. Apache License 2.0.

import 'dart:typed_data';

/// Fetches `<base url of kind><filename>` (built-in CMaps, standard fonts).
typedef BinaryDataFetch = Future<Uint8List> Function(
  String kind,
  String filename,
);

/// No built-in fetching outside the browser: embedders pass
/// `DocumentInitParameters.fetchBinaryData` or a `urlLoader`.
BinaryDataFetch? createDefaultBinaryDataFetch({
  String? cMapUrl,
  String? standardFontDataUrl,
  String? wasmUrl,
}) =>
    null;
