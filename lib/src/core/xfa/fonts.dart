// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:math' as math;

import '../../shared/js_compat.dart';
import '../../shared/util.dart';
import 'utils.dart';
import 'xfa_object.dart';

/// The `cssFontInfo` of a PDF font (`{fontFamily, fontWeight, italicAngle}`).
class XFACssFontInfo {
  const XFACssFontInfo({
    required this.fontFamily,
    required this.fontWeight,
    required this.italicAngle,
  });

  final String fontFamily;

  /// Upstream may be a number or a string (it is given to `parseFloat`).
  final Object? fontWeight;
  final Object? italicAngle;
}

/// A glyph as returned by [XFAPdfFont.charsToGlyphs].
abstract class XFAGlyph {
  num? get width;
  String get unicode;
}

/// The subset of the core `Font` API used by the XFA layout.
abstract class XFAPdfFont {
  XFACssFontInfo get cssFontInfo;
  String get name;
  String? get psName;

  /// `null` when the font has no line height (upstream: `undefined`).
  num? get lineHeight;

  /// `null` when the font has no line gap (upstream: `undefined`).
  num? get lineGap;
  num? get defaultWidth;

  List<String> encodeString(String str);
  List<XFAGlyph> charsToGlyphs(String chars);
}

/// A font family with its different styles (upstream: a plain object).
class XFATypeface {
  XFAPdfFont? regular;
  XFAPdfFont? bold;
  XFAPdfFont? italic;
  XFAPdfFont? bolditalic;

  void operator []=(String property, XFAPdfFont font) {
    switch (property) {
      case 'regular':
        regular = font;
      case 'bold':
        bold = font;
      case 'italic':
        italic = font;
      case 'bolditalic':
        bolditalic = font;
    }
  }
}

class FontFinder {
  FontFinder(List<XFAPdfFont> pdfFonts) {
    add(pdfFonts);
  }

  final Map<String, XFATypeface?> fonts = <String, XFATypeface?>{};
  final Map<String, XFATypeface> cache = <String, XFATypeface>{};
  final Set<String> warned = <String>{};
  XFATypeface? defaultFont;

  void add(List<XFAPdfFont> pdfFonts, [Set<String>? reallyMissingFonts]) {
    for (final pdfFont in pdfFonts) {
      addPdfFont(pdfFont);
    }
    for (final pdfFont in fonts.values) {
      if (pdfFont != null && pdfFont.regular == null) {
        pdfFont.regular = pdfFont.italic ?? pdfFont.bold ?? pdfFont.bolditalic;
      }
    }

    if (reallyMissingFonts == null || reallyMissingFonts.isEmpty) {
      return;
    }
    final myriad = fonts['PdfJS-Fallback-PdfJS-XFA'];
    for (final missing in reallyMissingFonts) {
      fonts[missing] = myriad;
    }
  }

  void addPdfFont(XFAPdfFont pdfFont) {
    final cssFontInfo = pdfFont.cssFontInfo;
    final name = cssFontInfo.fontFamily;
    final font = fonts[name] ??= XFATypeface();
    defaultFont ??= font;

    var property = '';
    final fontWeight = jsToNumber(cssFontInfo.fontWeight is String
        ? jsParseFloat(cssFontInfo.fontWeight as String)
        : cssFontInfo.fontWeight);
    final italicAngle = cssFontInfo.italicAngle is String
        ? jsParseFloat(cssFontInfo.italicAngle as String)
        : jsToNumber(cssFontInfo.italicAngle);
    if (italicAngle != 0) {
      property = fontWeight >= 700 ? 'bolditalic' : 'italic';
    } else if (fontWeight >= 700) {
      property = 'bold';
    }

    if (property.isEmpty) {
      final psName = pdfFont.psName;
      if (pdfFont.name.contains('Bold') ||
          (psName?.contains('Bold') ?? false)) {
        property = 'bold';
      }
      if (pdfFont.name.contains('Italic') ||
          pdfFont.name.endsWith('It') ||
          (psName?.contains('Italic') ?? false) ||
          (psName?.endsWith('It') ?? false)) {
        property += 'italic';
      }
    }

    if (property.isEmpty) {
      property = 'regular';
    }

    font[property] = pdfFont;
  }

  XFATypeface? getDefault() => defaultFont;

  XFATypeface? find(String fontName, [bool mustWarn = true]) {
    var font = fonts[fontName] ?? cache[fontName];
    if (font != null) {
      return font;
    }

    final pattern = RegExp(
      r',|-|_| |bolditalic|bold|italic|regular|it',
      caseSensitive: false,
    );
    var name = fontName.replaceAll(pattern, '');
    font = fonts[name];
    if (font != null) {
      cache[fontName] = font;
      return font;
    }
    name = name.toLowerCase();

    final maybe = <XFATypeface>[];
    void searchFamilies() {
      for (final MapEntry(key: family, value: pdfFont) in fonts.entries) {
        if (pdfFont != null &&
            family.replaceAll(pattern, '').toLowerCase().startsWith(name)) {
          maybe.add(pdfFont);
        }
      }
    }

    void searchRegularNames() {
      for (final pdfFont in fonts.values) {
        if (pdfFont != null &&
            (pdfFont.regular?.name
                    .replaceAll(pattern, '')
                    .toLowerCase()
                    .startsWith(name) ??
                false)) {
          maybe.add(pdfFont);
        }
      }
    }

    searchFamilies();

    if (maybe.isEmpty) {
      searchRegularNames();
    }

    if (maybe.isEmpty) {
      name = name.replaceAll(RegExp('psmt|mt', caseSensitive: false), '');
      searchFamilies();
    }

    if (maybe.isEmpty) {
      searchRegularNames();
    }

    if (maybe.isNotEmpty) {
      if (maybe.length != 1 && mustWarn) {
        warn('XFA - Too many choices to guess the correct font: $fontName');
      }
      cache[fontName] = maybe[0];
      return maybe[0];
    }

    if (mustWarn && !warned.contains(fontName)) {
      warned.add(fontName);
      warn('XFA - Cannot find the font: $fontName');
    }
    return null;
  }
}

/// The font properties used by [selectFont] and [getMetrics] (implemented
/// by the template `Font` element and by the plain font descriptions of
/// `text.dart`).
abstract class XFAFontDescription {
  String? get typeface;
  String? get posture;
  String? get weight;
  double? get size;
  double? get letterSpacing;
}

XFAPdfFont? selectFont(XFAFontDescription xfaFont, XFATypeface? typeface) {
  if (xfaFont.posture == 'italic') {
    if (xfaFont.weight == 'bold') {
      return typeface?.bolditalic;
    }
    return typeface?.italic;
  } else if (xfaFont.weight == 'bold') {
    return typeface?.bold;
  }

  return typeface?.regular;
}

typedef XFAFontMetrics = ({
  double lineHeight,
  double lineGap,
  double lineNoGap
});

XFAFontMetrics getMetrics(XFAObject? xfaFont, [bool real = false]) {
  XFAPdfFont? pdfFont;
  if (xfaFont != null && xfaFont is XFAFontDescription) {
    final description = xfaFont as XFAFontDescription;
    final name = stripQuotes(description.typeface ?? '');
    final typeface = xfaFont.$globalData!.fontFinder!.find(name);
    pdfFont = selectFont(description, typeface);
  }

  if (pdfFont == null) {
    return (lineHeight: 12, lineGap: 2, lineNoGap: 10);
  }

  final description = xfaFont as XFAFontDescription;
  final fontSize = description.size;
  final double size = jsTruthy(fontSize) ? fontSize! : 10.0;
  final fontLineHeight = pdfFont.lineHeight;
  final double lineHeight = jsTruthy(fontLineHeight)
      ? math.max(real ? 0.0 : 1.2, fontLineHeight!.toDouble())
      : 1.2;
  final lineGap = pdfFont.lineGap?.toDouble() ?? 0.2;
  return (
    lineHeight: lineHeight * size,
    lineGap: lineGap * size,
    lineNoGap: math.max(1.0, lineHeight - lineGap) * size,
  );
}
