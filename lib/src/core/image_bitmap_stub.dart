// Copyright 2026. Apache License 2.0.

/// Outside the browsers there is neither `OffscreenCanvas` nor
/// `ImageDecoder`: the images are sent as pixel data.
library;

import 'dart:typed_data';

bool get isOffscreenCanvasSupported => false;

Object createRgbaBitmap(Uint8List rgba, int width, int height) =>
    throw UnsupportedError('OffscreenCanvas is not available.');

Future<bool> isJpegImageDecoderSupported() async => false;

Future<Object?> decodeJpeg(Uint8List data) async => null;

bool isTransferableImage(Object? value) => false;
