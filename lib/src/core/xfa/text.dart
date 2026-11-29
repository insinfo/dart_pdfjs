// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:math' as math;

import '../../shared/js_compat.dart';
import 'fonts.dart';
import 'xfa_object.dart';

const double _widthFactor = 1.02;

/// A paragraph margin (`{top, bottom, left, right}` upstream); `NaN` stands
/// for an unset value.
class XFAParaMargin {
  XFAParaMargin({
    this.top = 0,
    this.bottom = 0,
    this.left = 0,
    this.right = 0,
  });

  XFAParaMargin.unset()
      : top = double.nan,
        bottom = double.nan,
        left = double.nan,
        right = double.nan;

  double top;
  double bottom;
  double left;
  double right;
}

/// A plain font description (upstream: an object literal with the
/// `typeface`, `posture`, `weight`, `size` and `letterSpacing` properties).
class XFATextFont implements XFAFontDescription {
  XFATextFont({
    this.typeface,
    this.posture,
    this.weight,
    this.size,
    this.letterSpacing,
  });

  @override
  String? typeface;
  @override
  String? posture;
  @override
  String? weight;
  @override
  double? size;
  @override
  double? letterSpacing;
}

typedef XFATextMeasureResult = ({double width, double height, bool isBroken});

class _FontInfo {
  _FontInfo(
    XFAFontDescription? xfaFont,
    XFAParaMargin? margin,
    this.lineHeight,
    FontFinder? fontFinder,
  ) : paraMargin = margin ?? XFAParaMargin() {
    if (xfaFont == null) {
      _setDefaultFont(fontFinder);
      return;
    }

    this.xfaFont = XFATextFont(
      typeface: xfaFont.typeface,
      posture: xfaFont.posture,
      weight: xfaFont.weight,
      size: xfaFont.size,
      letterSpacing: xfaFont.letterSpacing,
    );
    final typeface = fontFinder?.find(xfaFont.typeface ?? '');
    if (typeface == null) {
      _setDefaultFont(fontFinder);
      return;
    }

    pdfFont = selectFont(xfaFont, typeface);

    if (pdfFont == null) {
      _setDefaultFont(fontFinder);
    }
  }

  void _setDefaultFont(FontFinder? fontFinder) {
    final (font, description) = defaultFont(fontFinder);
    pdfFont = font;
    xfaFont = description;
  }

  double? lineHeight;
  final XFAParaMargin paraMargin;
  XFAPdfFont? pdfFont;
  late XFATextFont xfaFont;

  (XFAPdfFont?, XFATextFont) defaultFont(FontFinder? fontFinder) {
    // TODO: Add a default font based on Liberation.
    final font = fontFinder?.find('Helvetica', false) ??
        fontFinder?.find('Myriad Pro', false) ??
        fontFinder?.find('Arial', false) ??
        fontFinder?.getDefault();
    final regular = font?.regular;
    if (regular != null) {
      final info = regular.cssFontInfo;
      final xfaFont = XFATextFont(
        typeface: info.fontFamily,
        posture: 'normal',
        weight: 'normal',
        size: 10,
        letterSpacing: 0,
      );
      return (regular, xfaFont);
    }

    final xfaFont = XFATextFont(
      typeface: 'Courier',
      posture: 'normal',
      weight: 'normal',
      size: 10,
      letterSpacing: 0,
    );
    return (null, xfaFont);
  }
}

class _FontSelector {
  _FontSelector(
    XFAFontDescription? defaultXfaFont,
    XFAParaMargin? defaultParaMargin,
    double? defaultLineHeight,
    this.fontFinder,
  ) : stack = [
          _FontInfo(
            defaultXfaFont,
            defaultParaMargin,
            defaultLineHeight,
            fontFinder,
          ),
        ];

  final FontFinder? fontFinder;
  final List<_FontInfo> stack;

  void pushData(
    XFATextFont xfaFont,
    XFAParaMargin margin,
    double? lineHeight,
  ) {
    final lastFont = stack.last;
    final last = lastFont.xfaFont;
    if (!jsTruthy(xfaFont.typeface)) xfaFont.typeface = last.typeface;
    if (!jsTruthy(xfaFont.posture)) xfaFont.posture = last.posture;
    if (!jsTruthy(xfaFont.weight)) xfaFont.weight = last.weight;
    if (!jsTruthy(xfaFont.size)) xfaFont.size = last.size;
    if (!jsTruthy(xfaFont.letterSpacing)) {
      xfaFont.letterSpacing = last.letterSpacing;
    }

    if (margin.top.isNaN) margin.top = lastFont.paraMargin.top;
    if (margin.bottom.isNaN) margin.bottom = lastFont.paraMargin.bottom;
    if (margin.left.isNaN) margin.left = lastFont.paraMargin.left;
    if (margin.right.isNaN) margin.right = lastFont.paraMargin.right;

    final fontInfo = _FontInfo(
      xfaFont,
      margin,
      jsTruthy(lineHeight) ? lineHeight : lastFont.lineHeight,
      fontFinder,
    );
    fontInfo.pdfFont ??= lastFont.pdfFont;

    stack.add(fontInfo);
  }

  void popFont() {
    stack.removeLast();
  }

  _FontInfo topFont() => stack.last;
}

typedef _Glyph = (
  double width,
  double lineHeight,
  double firstLineHeight,
  String char,
  bool isEOL,
);

final RegExp _lineSeparators = RegExp('[ \n]');

/// Compute a text area dimensions based on font metrics.
class TextMeasure {
  TextMeasure(
    XFAObject? defaultXfaFont,
    XFAParaMargin? defaultParaMargin,
    double? defaultLineHeight,
    FontFinder? fonts,
  ) : fontSelector = _FontSelector(
          defaultXfaFont is XFAFontDescription
              ? defaultXfaFont as XFAFontDescription
              : null,
          defaultParaMargin,
          defaultLineHeight,
          fonts,
        );

  final List<_Glyph> glyphs = <_Glyph>[];
  final _FontSelector fontSelector;
  double extraHeight = 0;

  void pushData(
    XFATextFont xfaFont,
    XFAParaMargin margin,
    double? lineHeight,
  ) {
    fontSelector.pushData(xfaFont, margin, lineHeight);
  }

  /// Upstream calls a non-existing `measure.pushFont(...)` from the `<b>` and
  /// `<i>` xhtml elements; it's implemented here as a [pushData] without
  /// margin and line height.
  void pushFont(XFATextFont xfaFont) {
    pushData(xfaFont, XFAParaMargin.unset(), null);
  }

  void popFont([Object? xfaFont]) {
    fontSelector.popFont();
  }

  void addPara() {
    final lastFont = fontSelector.topFont();
    extraHeight += lastFont.paraMargin.top + lastFont.paraMargin.bottom;
  }

  void addString(String? str) {
    if (str == null || str.isEmpty) {
      return;
    }

    final lastFont = fontSelector.topFont();
    final fontSize = lastFont.xfaFont.size ?? 0;
    final pdfFont = lastFont.pdfFont;
    if (pdfFont != null) {
      final letterSpacing = lastFont.xfaFont.letterSpacing ?? 0;
      final fontLineHeight =
          jsTruthy(pdfFont.lineHeight) ? pdfFont.lineHeight!.toDouble() : 1.2;
      final lineHeight = jsTruthy(lastFont.lineHeight)
          ? lastFont.lineHeight!
          : math.max(1.2, fontLineHeight) * fontSize;
      final lineGap = pdfFont.lineGap?.toDouble() ?? 0.2;
      final noGap = fontLineHeight - lineGap;
      final firstLineHeight = math.max(1, noGap) * fontSize;
      final scale = fontSize / 1000;
      final defaultWidth = pdfFont.defaultWidth;
      final fallbackWidth = jsTruthy(defaultWidth)
          ? defaultWidth!.toDouble()
          : (pdfFont.charsToGlyphs(' ')[0].width ?? 0).toDouble();

      for (final line in str.split(_lineSeparators)) {
        final encodedLine = pdfFont.encodeString(line).join('');
        final lineGlyphs = pdfFont.charsToGlyphs(encodedLine);

        for (final glyph in lineGlyphs) {
          final glyphWidth = glyph.width;
          final width =
              jsTruthy(glyphWidth) ? glyphWidth!.toDouble() : fallbackWidth;
          glyphs.add((
            width * scale + letterSpacing,
            lineHeight,
            firstLineHeight,
            glyph.unicode,
            false,
          ));
        }

        glyphs.add((0, 0, 0, '\n', true));
      }
      glyphs.removeLast();
      return;
    }

    // When we have no font in the pdf, just use the font size as default width.
    for (final line in str.split(_lineSeparators)) {
      for (final char in line.split('')) {
        glyphs.add((fontSize, 1.2 * fontSize, fontSize, char, false));
      }

      glyphs.add((0, 0, 0, '\n', true));
    }
    glyphs.removeLast();
  }

  XFATextMeasureResult compute(double maxWidth) {
    var lastSpacePos = -1;
    var lastSpaceWidth = 0.0;
    var width = 0.0;
    var height = 0.0;
    var currentLineWidth = 0.0;
    var currentLineHeight = 0.0;
    var isBroken = false;
    var isFirstLine = true;

    for (var i = 0, ii = glyphs.length; i < ii; i++) {
      final (glyphWidth, lineHeight, firstLineHeight, char, isEOL) = glyphs[i];
      final isSpace = char == ' ';
      final glyphHeight = isFirstLine ? firstLineHeight : lineHeight;
      if (isEOL) {
        width = math.max(width, currentLineWidth);
        currentLineWidth = 0;
        height += currentLineHeight;
        currentLineHeight = glyphHeight;
        lastSpacePos = -1;
        lastSpaceWidth = 0;
        isFirstLine = false;
        continue;
      }

      if (isSpace) {
        if (currentLineWidth + glyphWidth > maxWidth) {
          // We can break here but the space is not taken into account.
          width = math.max(width, currentLineWidth);
          currentLineWidth = 0;
          height += currentLineHeight;
          currentLineHeight = glyphHeight;
          lastSpacePos = -1;
          lastSpaceWidth = 0;
          isBroken = true;
          isFirstLine = false;
        } else {
          currentLineHeight = math.max(glyphHeight, currentLineHeight);
          lastSpaceWidth = currentLineWidth;
          currentLineWidth += glyphWidth;
          lastSpacePos = i;
        }
        continue;
      }

      if (currentLineWidth + glyphWidth > maxWidth) {
        // We must break to the last white position (if available)
        height += currentLineHeight;
        currentLineHeight = glyphHeight;
        if (lastSpacePos != -1) {
          i = lastSpacePos;
          width = math.max(width, lastSpaceWidth);
          currentLineWidth = 0;
          lastSpacePos = -1;
          lastSpaceWidth = 0;
        } else {
          // Just break in the middle of the word
          width = math.max(width, currentLineWidth);
          currentLineWidth = glyphWidth;
        }
        isBroken = true;
        isFirstLine = false;

        continue;
      }

      currentLineWidth += glyphWidth;
      currentLineHeight = math.max(glyphHeight, currentLineHeight);
    }

    width = math.max(width, currentLineWidth);
    height += currentLineHeight + extraHeight;

    return (width: _widthFactor * width, height: height, isBroken: isBroken);
  }
}
