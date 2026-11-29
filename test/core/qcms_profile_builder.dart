// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
//
// Helpers building small synthetic ICC profiles for the qcms/ICC tests.

import 'dart:convert';
import 'dart:typed_data';

/// Writes big-endian ICC data.
class IccWriter {
  final BytesBuilder _b = BytesBuilder();

  int get length => _b.length;

  void u8(int v) => _b.addByte(v & 0xff);

  void u16(int v) {
    u8(v >> 8);
    u8(v);
  }

  void u32(int v) {
    u16(v >> 16);
    u16(v);
  }

  void s15Fixed16(double v) => u32((v * 65536).round() & 0xffffffff);

  void sig(String s) {
    assert(s.length == 4);
    _b.add(latin1.encode(s));
  }

  void bytes(List<int> data) => _b.add(data);

  void pad4() {
    while (_b.length % 4 != 0) {
      u8(0);
    }
  }

  Uint8List take() => _b.takeBytes();
}

/// `XYZ ` tag.
Uint8List xyzTag(double x, double y, double z) {
  final w = IccWriter()
    ..sig('XYZ ')
    ..u32(0)
    ..s15Fixed16(x)
    ..s15Fixed16(y)
    ..s15Fixed16(z);
  return w.take();
}

/// `curv` element with a gamma value.
Uint8List curvGamma(double gamma) {
  final w = IccWriter()
    ..sig('curv')
    ..u32(0)
    ..u32(1)
    ..u16((gamma * 256).round());
  return w.take();
}

/// `curv` element with a table (an empty table is the identity).
Uint8List curvTable(List<int> table) {
  final w = IccWriter()
    ..sig('curv')
    ..u32(0)
    ..u32(table.length);
  table.forEach(w.u16);
  return w.take();
}

/// `para` element.
Uint8List paraCurve(int functionType, List<double> params) {
  final w = IccWriter()
    ..sig('para')
    ..u32(0)
    ..u16(functionType)
    ..u16(0);
  params.forEach(w.s15Fixed16);
  return w.take();
}

/// The sRGB transfer function as a type 3 `para` element.
Uint8List srgbParaCurve() =>
    paraCurve(3, [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045]);

/// `mft2` (lut16Type) tag; tables and CLUT values are u16.
Uint8List lut16Tag({
  required int inputChannels,
  required int outputChannels,
  required int gridPoints,
  required List<List<int>> inputTables,
  required List<int> clut,
  required List<List<int>> outputTables,
}) {
  final w = IccWriter()
    ..sig('mft2')
    ..u32(0)
    ..u8(inputChannels)
    ..u8(outputChannels)
    ..u8(gridPoints)
    ..u8(0);
  for (var i = 0; i < 9; i++) {
    w.s15Fixed16(i % 4 == 0 ? 1 : 0);
  }
  w
    ..u16(inputTables[0].length)
    ..u16(outputTables[0].length);
  for (final t in inputTables) {
    t.forEach(w.u16);
  }
  clut.forEach(w.u16);
  for (final t in outputTables) {
    t.forEach(w.u16);
  }
  return w.take();
}

/// `mft1` (lut8Type) tag; tables have 256 u8 entries.
Uint8List lut8Tag({
  required int inputChannels,
  required int outputChannels,
  required int gridPoints,
  required List<List<int>> inputTables,
  required List<int> clut,
  required List<List<int>> outputTables,
}) {
  final w = IccWriter()
    ..sig('mft1')
    ..u32(0)
    ..u8(inputChannels)
    ..u8(outputChannels)
    ..u8(gridPoints)
    ..u8(0);
  for (var i = 0; i < 9; i++) {
    w.s15Fixed16(i % 4 == 0 ? 1 : 0);
  }
  for (final t in inputTables) {
    t.forEach(w.u8);
  }
  clut.forEach(w.u8);
  for (final t in outputTables) {
    t.forEach(w.u8);
  }
  return w.take();
}

/// `mAB ` (or `mBA ` when [reversed]) tag. The CLUT has [clutPrecision]
/// bytes per value.
Uint8List lutMabTag({
  required int inputChannels,
  required int outputChannels,
  bool reversed = false,
  List<Uint8List>? aCurves,
  List<int>? gridPoints,
  List<int>? clut,
  int clutPrecision = 2,
  List<Uint8List>? mCurves,
  List<double>? matrix,
  required List<Uint8List> bCurves,
}) {
  final body = IccWriter();
  // Header (32 bytes) followed by the elements.
  const headerSize = 32;
  int place(void Function(IccWriter) write) {
    body.pad4();
    final offset = headerSize + body.length;
    write(body);
    return offset;
  }

  final bOffset = place((w) {
    for (final c in bCurves) {
      w
        ..bytes(c)
        ..pad4();
    }
  });
  final matrixOffset = matrix == null
      ? 0
      : place((w) {
          matrix.forEach(w.s15Fixed16);
        });
  final mOffset = mCurves == null
      ? 0
      : place((w) {
          for (final c in mCurves) {
            w
              ..bytes(c)
              ..pad4();
          }
        });
  final clutOffset = clut == null
      ? 0
      : place((w) {
          for (var i = 0; i < 16; i++) {
            w.u8(i < gridPoints!.length ? gridPoints[i] : 0);
          }
          w
            ..u8(clutPrecision)
            ..u8(0)
            ..u8(0)
            ..u8(0);
          clut.forEach(clutPrecision == 1 ? w.u8 : w.u16);
        });
  final aOffset = aCurves == null
      ? 0
      : place((w) {
          for (final c in aCurves) {
            w
              ..bytes(c)
              ..pad4();
          }
        });
  body.pad4();
  final w = IccWriter()
    ..sig(reversed ? 'mBA ' : 'mAB ')
    ..u32(0)
    ..u8(inputChannels)
    ..u8(outputChannels)
    ..u16(0)
    ..u32(bOffset)
    ..u32(matrixOffset)
    ..u32(mOffset)
    ..u32(clutOffset)
    ..u32(aOffset)
    ..bytes(body.take());
  return w.take();
}

/// Assembles an ICC profile from its tags.
Uint8List buildIccProfile({
  required String colorSpace,
  String pcs = 'XYZ ',
  String deviceClass = 'mntr',
  int version = 0x02100000,
  int renderingIntent = 0,
  required Map<String, Uint8List> tags,
}) {
  final entries = tags.entries.toList();
  final tableSize = 4 + 12 * entries.length;
  var offset = 128 + tableSize;
  final offsets = <int>[];
  for (final e in entries) {
    offset = (offset + 3) & ~3;
    offsets.add(offset);
    offset += e.value.length;
  }
  final size = (offset + 3) & ~3;

  final w = IccWriter()
    ..u32(size)
    ..sig('none')
    ..u32(version)
    ..sig(deviceClass)
    ..sig(colorSpace)
    ..sig(pcs);
  for (var i = 0; i < 12; i++) {
    w.u8(0); // date
  }
  w
    ..sig('acsp')
    ..u32(0) // platform
    ..u32(0) // flags
    ..u32(0) // manufacturer
    ..u32(0) // model
    ..u32(0) // attributes
    ..u32(0)
    ..u32(renderingIntent)
    ..s15Fixed16(0.9642)
    ..s15Fixed16(1.0)
    ..s15Fixed16(0.8249);
  while (w.length < 128) {
    w.u8(0);
  }
  w.u32(entries.length);
  for (var i = 0; i < entries.length; i++) {
    w
      ..sig(entries[i].key)
      ..u32(offsets[i])
      ..u32(entries[i].value.length);
  }
  for (var i = 0; i < entries.length; i++) {
    w.pad4();
    assert(w.length == offsets[i]);
    w.bytes(entries[i].value);
  }
  w.pad4();
  return w.take();
}

/// The D50 adapted sRGB colorants of the qcms built-in sRGB profile, as
/// s15Fixed16 values (`[[rX, rY, rZ], [gX, ...], [bX, ...]]`).
const List<List<double>> qcmsSrgbColorants = [
  [28564 / 65536, 14573 / 65536, 912 / 65536],
  [25252 / 65536, 46991 / 65536, 6365 / 65536],
  [9372 / 65536, 3970 / 65536, 46782 / 65536],
];

/// A v4 matrix/TRC RGB profile equivalent to sRGB.
Uint8List srgbLikeProfile({int version = 0x04300000, Uint8List? trc}) {
  final c = qcmsSrgbColorants;
  final curve = trc ?? srgbParaCurve();
  return buildIccProfile(
    colorSpace: 'RGB ',
    version: version,
    tags: {
      'rXYZ': xyzTag(c[0][0], c[0][1], c[0][2]),
      'gXYZ': xyzTag(c[1][0], c[1][1], c[1][2]),
      'bXYZ': xyzTag(c[2][0], c[2][1], c[2][2]),
      'wtpt': xyzTag(0.9642, 1.0, 0.8249),
      'rTRC': curve,
      'gTRC': curve,
      'bTRC': curve,
    },
  );
}

/// A gray profile with the given `kTRC` element.
Uint8List grayProfile(Uint8List trc) => buildIccProfile(
      colorSpace: 'GRAY',
      tags: {'wtpt': xyzTag(0.9642, 1.0, 0.8249), 'kTRC': trc},
    );
