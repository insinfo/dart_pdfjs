// Copyright 2026 Mozilla Foundation (original JS)
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:typed_data';

import 'base_stream.dart';
import 'brotli_decode.dart';
import 'decode_stream.dart';
import 'stream.dart' as pdf_stream;

/// Decoder of the `/BrotliDecode` filter.
class BrotliStream extends DecodeStream {
  bool _isAsync = DecodeStream.isDecompressionStreamSupported;

  BrotliStream(BaseStream str, [int? maybeLength]) : super(maybeLength ?? 0) {
    stream = str;
    dict = (str as dynamic).dict;
  }

  @override
  void readBlock([dynamic decoderOptions]) {
    // TODO: add some telemetry to measure how often we fallback here.
    // Get all bytes from the input stream
    final bytes = stream!.getBytes();
    final decodedData = brotliDecode(bytes);

    buffer = decodedData;
    bufferLength = buffer.length;
    isEof = true;
  }

  @override
  Future<Uint8List> getImageData(int length, [dynamic decoderOptions]) async {
    final data = await asyncGetBytes();
    if (data.length <= length) {
      return data;
    }
    return Uint8List.sublistView(data, 0, length);
  }

  /// Decompresses the whole stream, with the browser `DecompressionStream`
  /// when possible.
  ///
  /// Upstream returns `null` when `DecompressionStream` fails (the callers
  /// then read the stream itself); here the bytes decoded by the Dart decoder
  /// are returned instead, which is the same data.
  @override
  Future<Uint8List> asyncGetBytes() async {
    final (:decompressed, :compressed) =
        await asyncGetBytesFromDecompressionStream('brotli');
    if (decompressed != null) {
      // Also keep the data for the synchronous readers of this stream: the
      // underlying stream was entirely consumed above.
      buffer = decompressed;
      bufferLength = decompressed.length;
      isEof = true;
      return decompressed;
    }
    // DecompressionStream failed (for example because there are some extra
    // bytes after the end of the compressed data), so we fallback to our
    // decoder.
    // We already get the bytes from the underlying stream, so we just reuse
    // them to avoid get them again.
    _isAsync = false;
    // Restart the decoding from the beginning of the compressed data.
    buffer = Uint8List(0);
    bufferLength = 0;
    isEof = false;
    stream = pdf_stream.Stream(
      compressed,
      0,
      compressed.length,
      stream!.dict,
    );
    reset();
    return getBytes();
  }

  @override
  bool get isAsync => _isAsync;
}
