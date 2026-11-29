// Copyright 2026. Apache License 2.0.

/// The browser APIs used by pdf.js to send decoded images to the main
/// thread as `ImageBitmap`s (`PDFImage.createBitmap`, `OffscreenCanvas`) and
/// to decode JPEG images natively (`JpegStream.getTransferableImage`,
/// `ImageDecoder`).
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

bool get isOffscreenCanvasSupported =>
    globalContext.has('OffscreenCanvas');

/// `PDFImage.createBitmap` for RGBA pixels: draws [rgba] (`4 * width *
/// height` bytes) on an `OffscreenCanvas` and returns the `ImageBitmap`.
Object createRgbaBitmap(Uint8List rgba, int width, int height) {
  final canvas = web.OffscreenCanvas(width, height);
  final ctx = canvas.getContext('2d')! as web.OffscreenCanvasRenderingContext2D;
  final pixels = Uint8ClampedList.view(
    rgba.buffer,
    rgba.offsetInBytes,
    width * height * 4,
  );
  ctx.putImageData(web.ImageData(pixels.toJS, width, height.toJS), 0, 0);
  return canvas.transferToImageBitmap();
}

@JS('ImageDecoder')
extension type _ImageDecoder._(JSObject _) implements JSObject {
  external factory _ImageDecoder(JSObject init);

  external static JSPromise<JSBoolean> isTypeSupported(String type);

  external JSPromise<JSObject> decode();

  external void close();
}

Future<bool>? _jpegSupported;

/// `ImageDecoder.isTypeSupported("image/jpeg")` (`false` without the API).
Future<bool> isJpegImageDecoderSupported() => _jpegSupported ??= () async {
      if (!globalContext.has('ImageDecoder')) {
        return false;
      }
      try {
        return (await _ImageDecoder.isTypeSupported('image/jpeg').toDart)
            .toDart;
      } catch (_) {
        return false;
      }
    }();

/// Decodes a JPEG image with `ImageDecoder` and returns its `VideoFrame`.
Future<Object?> decodeJpeg(Uint8List data) async {
  _ImageDecoder? decoder;
  try {
    final init = JSObject()
      ..setProperty('data'.toJS, data.toJS)
      ..setProperty('type'.toJS, 'image/jpeg'.toJS)
      ..setProperty('preferAnimation'.toJS, false.toJS);
    decoder = _ImageDecoder(init);
    final result = await decoder.decode().toDart;
    return result.getProperty<JSObject>('image'.toJS);
  } finally {
    decoder?.close();
  }
}

/// Whether [value] is an `ImageBitmap` or a `VideoFrame`, which go through
/// `postMessage` as they are (and are transferred).
bool isTransferableImage(Object? value) {
  if (value == null || value is num || value is String || value is bool) {
    return false;
  }
  try {
    final jsValue = value as JSAny;
    return (globalContext.has('ImageBitmap') &&
            jsValue.instanceOfString('ImageBitmap')) ||
        (globalContext.has('VideoFrame') &&
            jsValue.instanceOfString('VideoFrame'));
  } catch (_) {
    return false;
  }
}
