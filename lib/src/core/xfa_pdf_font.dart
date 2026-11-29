// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Adapters exposing the core [Font] through the small font interfaces used
/// by the XFA layout (see `xfa/fonts.dart`).
///
/// Upstream `XFAFactory.setFonts` receives the core `Font` objects directly
/// (JavaScript duck typing); the Dart XFA port declares the subset of the
/// `Font` API it relies on as [XFAPdfFont]/[XFAGlyph] instead, so that the
/// `xfa/` library doesn't depend on the font parsing code.
library;

import 'fonts.dart';
import 'xfa/fonts.dart';

/// Wraps a core [Glyph] as an [XFAGlyph].
class XfaPdfGlyph implements XFAGlyph {
  const XfaPdfGlyph(this.glyph);

  final Glyph glyph;

  @override
  num? get width => glyph.width;

  @override
  String get unicode => glyph.unicode;
}

/// Wraps a core [Font] loaded with a `cssFontInfo` (see
/// `PDFDocument.loadXfaResources`) as an [XFAPdfFont].
class XfaPdfFont implements XFAPdfFont {
  XfaPdfFont(this.font);

  /// Returns an adapter for [font], or `null` when it can't be used by the
  /// XFA layout: an `ErrorFont`, or a font without (valid) `cssFontInfo`.
  static XfaPdfFont? fromFont(Object? font) {
    if (font is! Font) {
      return null;
    }
    final cssFontInfo = font.cssFontInfo;
    if (cssFontInfo is! Map || cssFontInfo['fontFamily'] is! String) {
      return null;
    }
    return XfaPdfFont(font);
  }

  final Font font;

  @override
  XFACssFontInfo get cssFontInfo {
    // The evaluator may amend the `cssFontInfo` (e.g. the `-PdfJS-XFA` suffix
    // of the substituted fonts), hence it's read every time.
    final info = font.cssFontInfo as Map;
    return XFACssFontInfo(
      fontFamily: info['fontFamily'] as String,
      fontWeight: info['fontWeight'],
      italicAngle: info['italicAngle'],
    );
  }

  @override
  String get name => font.name;

  @override
  String? get psName => font.psName;

  @override
  num? get lineHeight => font.lineHeight;

  @override
  num? get lineGap => font.lineGap;

  @override
  num? get defaultWidth => font.defaultWidth;

  @override
  List<String> encodeString(String str) => font.encodeString(str);

  @override
  List<XFAGlyph> charsToGlyphs(String chars) => [
        for (final glyph in font.charsToGlyphs(chars)) XfaPdfGlyph(glyph),
      ];
}
