// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:typed_data';

import '../shared/util.dart';
import 'colorspace.dart';
import 'qcms/cgats001_compat_profile.dart';
import 'qcms/qcms.dart';

/// An `ICCBased` color space converted to sRGB with the ICC profile.
///
/// Upstream pdf.js uses the qcms library compiled to WebAssembly; the Dart
/// port uses the pure Dart re-implementation in `qcms/`, which produces the
/// same results, so no wasm module has to be fetched. Like upstream, the
/// conversion uses the perceptual rendering intent.
class IccColorSpace extends ColorSpace {
  /// Creates the color space; throws when the profile can't be used for
  /// [numComps] components, so that the caller can fall back to the
  /// alternate color space.
  IccColorSpace(Uint8List iccProfile, String name, int numComps)
      : super(name, numComps) {
    if (!IccColorSpace.isUsable) {
      throw StateError('No ICC color space support');
    }

    final QcmsDataType inType;
    switch (numComps) {
      case 1:
        inType = QcmsDataType.gray8;
      case 3:
        inType = QcmsDataType.rgb8;
      case 4:
        inType = QcmsDataType.cmyk;
      default:
        throw ArgumentError('Unsupported number of components: $numComps');
    }
    final transformer = QcmsTransform.fromMemory(
      iccProfile,
      inType,
      QcmsIntent.perceptual,
    );
    if (transformer == null) {
      throw StateError('Failed to create ICC color space');
    }
    _transformer = transformer;
    _pixel = Uint8List(numComps);
  }

  late final QcmsTransform _transformer;

  late final Uint8List _pixel;

  static bool _enabled = true;

  /// Converts a component in `[0, 1]` (already scaled to `[0, 255]`) to the
  /// u8 value passed to qcms: the wasm bindings truncate the value, and
  /// out of range values are clamped here.
  static int _toU8(num value) {
    if (!(value > 0)) {
      return 0; // Also handles NaN.
    }
    return value >= 255 ? 255 : value.toInt();
  }

  @override
  void getRgbItem(
      List<num> src, int srcOffset, Uint8List dest, int destOffset) {
    final pixel = _pixel;
    for (var i = 0; i < pixel.length; i++) {
      pixel[i] = _toU8(src[srcOffset + i] * 255);
    }
    _transformer.convertPixel(pixel, 0, dest, destOffset);
  }

  @override
  void getRgbBuffer(
    List<num> src,
    int srcOffset,
    int count,
    Uint8List dest,
    int destOffset,
    int bits,
    int alpha01,
  ) {
    final length = count * numComps!;
    // Upstream copies the source into the wasm memory, hence converting in
    // place (`dest` sharing the buffer of `src`) is supported.
    final sameBuffer =
        src is TypedData && (src as TypedData).buffer == dest.buffer;
    final Uint8List bytes;
    if (bits == 8 && src is Uint8List && !sameBuffer) {
      bytes = Uint8List.sublistView(src, srcOffset, srcOffset + length);
    } else {
      // Note: unlike upstream, the scaling doesn't modify `src`.
      final scale = bits == 8 ? 1.0 : 255 / ((1 << bits) - 1);
      bytes = Uint8List(length);
      for (var i = 0; i < length; i++) {
        bytes[i] = _toU8(src[srcOffset + i] * scale);
      }
    }
    _transformer.convertArray(
      bytes,
      0,
      count,
      dest,
      destOffset,
      alpha01: alpha01,
      addAlpha: alpha01 != 0 && sameBuffer,
    );
  }

  @override
  int getOutputLength(int inputLength, int alpha01) {
    return (inputLength / numComps! * (3 + alpha01)).toInt();
  }

  /// Accepts the upstream API options for compatibility only: since the
  /// conversion is implemented in pure Dart, neither `useWasm`,
  /// `useWorkerFetch` nor `wasmUrl` are needed and ICC color spaces are
  /// always usable (unless disabled with [enabled]).
  static void setOptions({
    bool useWasm = true,
    bool useWorkerFetch = true,
    String? wasmUrl,
  }) {}

  /// Dart specific switch: when `false`, ICC profiles are ignored and the
  /// alternate color spaces are used (what upstream does when the qcms wasm
  /// module is not available).
  static bool get enabled => _enabled;

  static set enabled(bool value) => _enabled = value;

  static bool get isUsable => _enabled;
}

/// `DeviceCMYK` converted with a default CMYK ICC profile
/// (`CGATS001Compat-v2-micro.icc`, bundled with the Dart port).
class CmykICCBasedCS extends IccColorSpace {
  CmykICCBasedCS() : super(cgats001CompatProfile, 'DeviceCMYK', 4);

  static String? _iccUrl;

  /// Upstream fetches the default CMYK profile from `iccUrl`; the profile is
  /// bundled in the Dart port, but like upstream the CMYK ICC conversion is
  /// only enabled when the option is set.
  static void setOptions({String? iccUrl}) {
    _iccUrl = iccUrl;
  }

  static bool get isUsable {
    var isUsable = false;
    if (IccColorSpace.isUsable) {
      if (_iccUrl != null) {
        isUsable = true;
      } else {
        warn('No CMYK ICC profile support due to missing `iccUrl` API option');
      }
    }
    return isUsable;
  }
}
