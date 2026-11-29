// Copyright 2026. Apache License 2.0.

/// Outside the browsers there is no `DecompressionStream`: the streams use
/// their pure Dart decoders.
library;

import 'dart:typed_data';

bool get isSupported => false;

Future<Uint8List?> decompress(Uint8List bytes, String format) async => null;
