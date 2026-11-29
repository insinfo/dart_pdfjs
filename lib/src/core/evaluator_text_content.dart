// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

part of 'evaluator.dart';

// Text extraction: `PartialEvaluator.getTextContent` and `TextState`.

/// `IDENTITY_MATRIX` as doubles.
const List<double> _identity = <double>[1, 0, 0, 1, 0, 0];

class TextState implements EvaluatorState {
  @override
  Float32List ctm =
      Float32List.fromList(IDENTITY_MATRIX.map((n) => n.toDouble()).toList());

  String? fontName;

  num fontSize = 0;

  String? loadedName;

  /// A `Font`, an `ErrorFont`, or `null` before the first `Tf`.
  Object? font;

  List<double> fontMatrix = List<double>.from(fontIdentityMatrix);

  // Typed, as these are updated for every glyph.
  Float64List textMatrix =
      Float64List.fromList(IDENTITY_MATRIX.map((n) => n.toDouble()).toList());

  Float64List textLineMatrix =
      Float64List.fromList(IDENTITY_MATRIX.map((n) => n.toDouble()).toList());

  double charSpacing = 0;

  double wordSpacing = 0;

  double leading = 0;

  double textHScale = 1;

  double textRise = 0;

  Font? get pdfFont => font is Font ? font as Font : null;

  void setTextMatrix(
      double a, double b, double c, double d, double e, double f) {
    final m = textMatrix;
    m[0] = a;
    m[1] = b;
    m[2] = c;
    m[3] = d;
    m[4] = e;
    m[5] = f;
  }

  void setTextLineMatrix(
      double a, double b, double c, double d, double e, double f) {
    final m = textLineMatrix;
    m[0] = a;
    m[1] = b;
    m[2] = c;
    m[3] = d;
    m[4] = e;
    m[5] = f;
  }

  void translateTextMatrix(double x, double y) {
    final m = textMatrix;
    m[4] = m[0] * x + m[2] * y + m[4];
    m[5] = m[1] * x + m[3] * y + m[5];
  }

  void translateTextLineMatrix(double x, double y) {
    final m = textLineMatrix;
    m[4] = m[0] * x + m[2] * y + m[4];
    m[5] = m[1] * x + m[3] * y + m[5];
  }

  void carriageReturn() {
    translateTextLineMatrix(0, -leading);
    textMatrix = Float64List.fromList(textLineMatrix);
  }

  @override
  TextState clone() {
    return TextState()
      ..ctm = ctm
      ..fontName = fontName
      ..fontSize = fontSize
      ..loadedName = loadedName
      ..font = font
      ..fontMatrix = List<double>.from(fontMatrix)
      ..textMatrix = Float64List.fromList(textMatrix)
      ..textLineMatrix = Float64List.fromList(textLineMatrix)
      ..charSpacing = charSpacing
      ..wordSpacing = wordSpacing
      ..leading = leading
      ..textHScale = textHScale
      ..textRise = textRise;
  }
}

/// Tracks the nesting of marked content across Form XObjects.
class MarkedContentData {
  int level = 0;
}

class _TextContentItem {
  bool initialized = false;
  final List<String> str = <String>[];
  double totalWidth = 0;
  double totalHeight = 0;
  double width = 0;
  double height = 0;
  bool vertical = false;
  List<double>? prevTransform;
  double prevTextRise = 0;
  double textAdvanceScale = 0;
  double spaceInFlowMin = 0;
  double spaceInFlowMax = 0;
  double trackingSpaceMin = double.infinity;
  double negativeSpaceMax = double.negativeInfinity;
  double notASpace = double.negativeInfinity;
  List<double>? transform;
  String? fontName;
  bool hasEOL = false;
}

double _hypot(double a, double b) => math.sqrt(a * a + b * b);

double _sign(double value) => value > 0
    ? 1
    : value < 0
        ? -1
        : value; // Keeps `0`, `-0` and `NaN`, as `Math.sign`.

class _TextContentBuilder {
  _TextContentBuilder({
    required this.evaluator,
    required BaseStream stream,
    required this.task,
    required this.resources,
    required this.stateManager,
    required this.includeMarkedContent,
    required this.sink,
    required this.seenStyles,
    required this.viewBox,
    required this.lang,
    required this.markedContentData,
    required this.disableNormalization,
    required this.keepWhiteSpace,
    required this.seenRefs,
    required this.intersector,
  }) : preprocessor =
            EvaluatorPreprocessor(stream, evaluator.xref, stateManager) {
    textContent = <String, dynamic>{
      'items': <Map<String, dynamic>>[],
      'styles': <String, dynamic>{},
      'lang': lang,
    };
  }

  final PartialEvaluator evaluator;
  final dynamic task;
  final Dict resources;
  final StateManager<TextState> stateManager;
  final bool includeMarkedContent;
  final dynamic sink;
  final Set<String> seenStyles;
  final List<num> viewBox;
  final String? lang;
  final MarkedContentData? markedContentData;
  final bool disableNormalization;
  final bool keepWhiteSpace;
  final RefSet seenRefs;
  final Intersector? intersector;
  final EvaluatorPreprocessor preprocessor;

  late Map<String, dynamic> textContent;
  final _TextContentItem textContentItem = _TextContentItem();

  // Without a sink, the chunks are accumulated and returned by [run].
  final List<Map<String, dynamic>> _allItems = <Map<String, dynamic>>[];
  final Map<String, dynamic> _allStyles = <String, dynamic>{};

  List<Map<String, dynamic>> get _items =>
      textContent['items'] as List<Map<String, dynamic>>;

  Map<String, dynamic> get _styles =>
      textContent['styles'] as Map<String, dynamic>;

  // Use a circular buffer (length === 2) to save the last chars in the
  // text stream.
  // This implementation of the circular buffer is using a fixed array
  // and the position of the next element:
  // function addElement(x) {
  //   buffer[pos] = x;
  //   pos = (pos + 1) % buffer.length;
  // }
  // It's a way faster than:
  // function addElement(x) {
  //   buffer.push(x);
  //   buffer.shift();
  // }
  //
  // It's useful to know when we need to add a whitespace in the
  // text chunk.
  final List<String> twoLastChars = <String>[' ', ' '];
  int twoLastCharsPos = 0;

  /// Save the last char.
  /// Returns true when the two last chars before adding the new one
  /// are a non-whitespace followed by a whitespace.
  bool saveLastChar(String char) {
    final nextPos = (twoLastCharsPos + 1) % 2;
    final ret =
        twoLastChars[twoLastCharsPos] != ' ' && twoLastChars[nextPos] == ' ';
    twoLastChars[twoLastCharsPos] = char;
    twoLastCharsPos = nextPos;

    return !keepWhiteSpace && ret;
  }

  bool shouldAddWhitepsace() {
    return !keepWhiteSpace &&
        twoLastChars[twoLastCharsPos] != ' ' &&
        twoLastChars[(twoLastCharsPos + 1) % 2] == ' ';
  }

  void resetLastChars() {
    twoLastChars[0] = twoLastChars[1] = ' ';
    twoLastCharsPos = 0;
  }

  // Used in addFakeSpaces.

  // A white <= fontSize * TRACKING_SPACE_FACTOR is a tracking space
  // so it doesn't count as a space.
  static const double trackingSpaceFactor = 0.102;

  // When a white <= fontSize * NOT_A_SPACE_FACTOR, there is no space
  // even if one is present in the text stream.
  static const double notASpaceFactor = 0.03;

  // A negative white < fontSize * NEGATIVE_SPACE_FACTOR induces
  // a break (a new chunk of text is created).
  // It doesn't change anything when the text is copied but
  // it improves potential mismatch between text layer and canvas.
  static const double negativeSpaceFactor = -0.2;

  // A white with a width in [fontSize * MIN_FACTOR; fontSize * MAX_FACTOR]
  // is a space which will be inserted in the current flow of words.
  // If the width is outside of this range then the flow is broken
  // (which means a new span in the text layer).
  // It's useful to adjust the best as possible the span in the layer
  // to what is displayed in the canvas.
  static const double spaceInFlowMinFactor = 0.102;
  static const double spaceInFlowMaxFactor = 0.6;

  // If a char is too high/too low compared to the previous we just create
  // a new chunk.
  // If the advance isn't in the +/-VERTICAL_SHIFT_RATIO * height range then
  // a new chunk is created.
  static const double verticalShiftRatio = 0.25;

  final List<String> showSpacedTextBuffer = <String>[];

  // The xobj is parsed iff it's needed, e.g. if there is a `DO` cmd.
  Dict? xobjs;
  final LocalImageCache emptyXObjectCache = LocalImageCache();
  final LocalGStateCache emptyGStateCache = LocalGStateCache();

  late TextState textState;
  TextState? currentTextState;

  bool get _ignoreErrors => evaluator._ignoreErrors;

  void pushWhitespace({
    double width = 0,
    double height = 0,
    List<double>? transform,
    String? fontName,
    bool useDefaults = true,
  }) {
    intersector?.addExtraChar(' ');
    _items.add(<String, dynamic>{
      'str': ' ',
      'dir': 'ltr',
      'width': width,
      'height': height,
      'transform': useDefaults
          ? (transform ?? textContentItem.prevTransform)
          : transform,
      'fontName':
          useDefaults ? (fontName ?? textContentItem.fontName) : fontName,
      'hasEOL': false,
    });
  }

  List<double> getCurrentTextTransform() {
    // 9.4.4 Text Space Details
    final font = textState.pdfFont;
    final fontSize = textState.fontSize.toDouble();
    // tsm = [fontSize * textHScale, 0, 0, fontSize, 0, textRise]
    final s0 = fontSize * textState.textHScale;
    const s1 = 0.0, s2 = 0.0, s4 = 0.0;
    var s3 = fontSize;
    final s5 = textState.textRise.toDouble();

    if (font != null &&
        font.isType3Font &&
        (fontSize <= 1 || TranslatedFont.isCharBBox(font)) &&
        !isArrayEqual(textState.fontMatrix, fontIdentityMatrix)) {
      final bbox = _toDoubles(font.bbox is List ? font.bbox as List : const []);
      final glyphHeight = bbox.length >= 4 ? bbox[3] - bbox[1] : 0.0;
      if (glyphHeight > 0) {
        s3 *= glyphHeight * textState.fontMatrix[3];
      }
    }

    // `Util.transform(ctm, Util.transform(textMatrix, tsm))`, computed with
    // the same operations but without the intermediate lists (this code is
    // hot).
    final m = textState.textMatrix;
    final m0 = m[0], m1 = m[1], m2 = m[2], m3 = m[3], m4 = m[4], m5 = m[5];
    final t0 = m0 * s0 + m2 * s1;
    final t1 = m1 * s0 + m3 * s1;
    final t2 = m0 * s2 + m2 * s3;
    final t3 = m1 * s2 + m3 * s3;
    final t4 = m0 * s4 + m2 * s5 + m4;
    final t5 = m1 * s4 + m3 * s5 + m5;
    final c = textState.ctm;
    final c0 = c[0], c1 = c[1], c2 = c[2], c3 = c[3], c4 = c[4], c5 = c[5];
    return <double>[
      c0 * t0 + c2 * t1,
      c1 * t0 + c3 * t1,
      c0 * t2 + c2 * t3,
      c1 * t2 + c3 * t3,
      c0 * t4 + c2 * t5 + c4,
      c1 * t4 + c3 * t5 + c5,
    ];
  }

  _TextContentItem ensureTextContentItem() {
    if (textContentItem.initialized) {
      return textContentItem;
    }
    final font = textState.pdfFont;
    final loadedName = textState.loadedName;
    if (loadedName != null && !seenStyles.contains(loadedName)) {
      seenStyles.add(loadedName);
      final style = <String, dynamic>{
        'fontFamily': font?.fallbackName,
        'ascent': font?.ascent,
        'descent': font?.descent,
        'vertical': font?.vertical ?? false,
      };
      _styles[loadedName] = style;
      final systemFontInfo = font?.systemFontInfo;
      if (evaluator.options['fontExtraProperties'] == true &&
          systemFontInfo is Map) {
        style['fontSubstitution'] = systemFontInfo['css'];
        style['fontSubstitutionLoadedName'] = systemFontInfo['loadedName'];
      }
    }
    textContentItem.fontName = loadedName;

    final trm = textContentItem.transform = getCurrentTextTransform();
    if (font == null || !font.vertical) {
      textContentItem.width = textContentItem.totalWidth = 0;
      textContentItem.height =
          textContentItem.totalHeight = _hypot(trm[2], trm[3]);
      textContentItem.vertical = false;
    } else {
      textContentItem.width =
          textContentItem.totalWidth = _hypot(trm[0], trm[1]);
      textContentItem.height = textContentItem.totalHeight = 0;
      textContentItem.vertical = true;
    }

    final scaleLineX =
        _hypot(textState.textLineMatrix[0], textState.textLineMatrix[1]);
    final scaleCtmX = _hypot(textState.ctm[0], textState.ctm[1]);
    textContentItem.textAdvanceScale = scaleCtmX * scaleLineX;

    final fontSize = textState.fontSize.toDouble();
    textContentItem.trackingSpaceMin = fontSize * trackingSpaceFactor;
    textContentItem.notASpace = fontSize * notASpaceFactor;
    textContentItem.negativeSpaceMax = fontSize * negativeSpaceFactor;
    textContentItem.spaceInFlowMin = fontSize * spaceInFlowMinFactor;
    textContentItem.spaceInFlowMax = fontSize * spaceInFlowMaxFactor;
    textContentItem.hasEOL = false;

    textContentItem.initialized = true;
    return textContentItem;
  }

  void updateAdvanceScale() {
    if (!textContentItem.initialized) {
      return;
    }

    final scaleLineX =
        _hypot(textState.textLineMatrix[0], textState.textLineMatrix[1]);
    final scaleCtmX = _hypot(textState.ctm[0], textState.ctm[1]);
    final scaleFactor = scaleCtmX * scaleLineX;
    if (scaleFactor == textContentItem.textAdvanceScale) {
      return;
    }

    if (!textContentItem.vertical) {
      textContentItem.totalWidth +=
          textContentItem.width * textContentItem.textAdvanceScale;
      textContentItem.width = 0;
    } else {
      textContentItem.totalHeight +=
          textContentItem.height * textContentItem.textAdvanceScale;
      textContentItem.height = 0;
    }

    textContentItem.textAdvanceScale = scaleFactor;
  }

  Map<String, dynamic> runBidiTransform(_TextContentItem textChunk) {
    var text = textChunk.str.join();
    if (!disableNormalization) {
      text = normalizeUnicode(text);
    }
    final bidiResult = bidi(text, -1, textChunk.vertical);
    return <String, dynamic>{
      'str': bidiResult.str,
      'dir': bidiResult.dir,
      'width': textChunk.totalWidth.abs(),
      'height': textChunk.totalHeight.abs(),
      'transform': textChunk.transform,
      'fontName': textChunk.fontName,
      'hasEOL': textChunk.hasEOL,
    };
  }

  Future<void> handleSetFont(String? fontName, dynamic fontRef) async {
    final translated = await evaluator.loadFont(
      fontName,
      fontRef,
      resources,
      task,
    );

    textState.loadedName = translated.loadedName;
    textState.font = translated.font;
    final fontMatrix = translated.pdfFont?.fontMatrix;
    textState.fontMatrix = fontMatrix is List
        ? _toDoubles(fontMatrix)
        : List<double>.from(fontIdentityMatrix);
  }

  List<double> applyInverseRotation(double x, double y, List<double> matrix) {
    final scale = _hypot(matrix[0], matrix[1]);
    return <double>[
      (matrix[0] * x + matrix[1] * y) / scale,
      (matrix[2] * x + matrix[3] * y) / scale,
    ];
  }

  bool compareWithLastPosition(double glyphWidth) {
    final currentTransform = getCurrentTextTransform();
    var posX = currentTransform[4];
    var posY = currentTransform[5];

    // Check if the glyph is in the viewbox.
    final vertical = textState.pdfFont?.vertical ?? false;
    if (vertical) {
      if (posX < viewBox[0] ||
          posX > viewBox[2] ||
          posY + glyphWidth < viewBox[1] ||
          posY > viewBox[3]) {
        return false;
      }
    } else if (posX + glyphWidth < viewBox[0] ||
        posX > viewBox[2] ||
        posY < viewBox[1] ||
        posY > viewBox[3]) {
      return false;
    }

    final prevTransform = textContentItem.prevTransform;
    if (textState.font == null || prevTransform == null) {
      return true;
    }

    var lastPosX = prevTransform[4];
    var lastPosY = prevTransform[5];

    if (lastPosX == posX && lastPosY == posY) {
      return true;
    }

    var rotate = -1;
    // Take into account the rotation is the current transform.
    if (currentTransform[0] != 0 &&
        currentTransform[1] == 0 &&
        currentTransform[2] == 0) {
      rotate = currentTransform[0] > 0 ? 0 : 180;
    } else if (currentTransform[1] != 0 &&
        currentTransform[0] == 0 &&
        currentTransform[3] == 0) {
      rotate = currentTransform[1] > 0 ? 90 : 270;
    }

    switch (rotate) {
      case 0:
        break;
      case 90:
        final tmpPos = posX;
        posX = posY;
        posY = tmpPos;
        final tmpLast = lastPosX;
        lastPosX = lastPosY;
        lastPosY = tmpLast;
        break;
      case 180:
        posX = -posX;
        posY = -posY;
        lastPosX = -lastPosX;
        lastPosY = -lastPosY;
        break;
      case 270:
        final tmpPos = posX;
        posX = -posY;
        posY = -tmpPos;
        final tmpLast = lastPosX;
        lastPosX = -lastPosY;
        lastPosY = -tmpLast;
        break;
      default:
        // This is not a 0, 90, 180, 270 rotation so:
        //  - remove the scale factor from the matrix to get a rotation matrix
        //  - apply the inverse (which is the transposed) to the positions
        // and we can then compare positions of the glyphs to detect
        // a whitespace.
        final pos = applyInverseRotation(posX, posY, currentTransform);
        posX = pos[0];
        posY = pos[1];
        final last = applyInverseRotation(lastPosX, lastPosY, prevTransform);
        lastPosX = last[0];
        lastPosY = last[1];
    }

    if (vertical) {
      final advanceY = (lastPosY - posY) / textContentItem.textAdvanceScale;
      final advanceX = posX - lastPosX;

      // When the total height of the current chunk is negative
      // then we're writing from bottom to top.
      final textOrientation = _sign(textContentItem.height != 0
          ? textContentItem.height
          : textContentItem.totalHeight);
      if (advanceY < textOrientation * textContentItem.negativeSpaceMax) {
        if (advanceX.abs() >
            0.5 * textContentItem.width /* not the same column */) {
          appendEOL();
          return true;
        }

        resetLastChars();
        flushTextContentItem();
        return true;
      }

      if (advanceX.abs() > textContentItem.width) {
        appendEOL();
        return true;
      }

      if (advanceY <= textOrientation * textContentItem.notASpace) {
        // The real spacing between 2 consecutive chars is thin enough to be
        // considered a non-space.
        resetLastChars();
      }

      if (advanceY <= textOrientation * textContentItem.trackingSpaceMin) {
        if (shouldAddWhitepsace()) {
          // The space is very thin, hence it deserves to have its own span in
          // order to avoid too much shift between the canvas and the text
          // layer.
          resetLastChars();
          flushTextContentItem();
          pushWhitespace(height: advanceY.abs());
        } else {
          textContentItem.height += advanceY;
        }
      } else if (!addFakeSpaces(
        advanceY,
        textContentItem.prevTransform,
        textOrientation,
      )) {
        if (textContentItem.str.isEmpty) {
          resetLastChars();
          pushWhitespace(height: advanceY.abs());
        } else {
          textContentItem.height += advanceY;
        }
      }

      if (advanceX.abs() > textContentItem.width * verticalShiftRatio) {
        flushTextContentItem();
      }

      return true;
    }

    final advanceX = (posX - lastPosX) / textContentItem.textAdvanceScale;
    final advanceY = posY - lastPosY;

    // When the total width of the current chunk is negative
    // then we're writing from right to left.
    final textOrientation = _sign(textContentItem.width != 0
        ? textContentItem.width
        : textContentItem.totalWidth);
    if (advanceX < textOrientation * textContentItem.negativeSpaceMax) {
      if (advanceY.abs() >
          0.5 * textContentItem.height /* not the same line */) {
        appendEOL();
        return true;
      }

      // We're moving back so in case the last char was a whitespace
      // we cancel it: it doesn't make sense to insert it.
      resetLastChars();
      flushTextContentItem();
      return true;
    }

    // Compensate for a textRise change (e.g. superscript/subscript dropping
    // back to baseline): textRise is baked into posY/lastPosY via tsm[5] in
    // getCurrentTextTransform(), scaled by the Y component of the CTM×TM
    // product, which equals currentTransform[3] / textState.fontSize.
    // Without this correction a superscript whose textRise exceeds the line
    // height triggers a spurious EOL when the rise returns to 0.
    final textRiseDelta = textState.textRise - textContentItem.prevTextRise;
    final advanceYCorrected = textRiseDelta == 0
        ? advanceY
        : advanceY - (currentTransform[3] / textState.fontSize) * textRiseDelta;
    if (advanceYCorrected.abs() > textContentItem.height) {
      appendEOL();
      return true;
    }

    if (advanceX <= textOrientation * textContentItem.notASpace) {
      // The real spacing between 2 consecutive chars is thin enough to be
      // considered a non-space.
      resetLastChars();
    }

    if (advanceX <= textOrientation * textContentItem.trackingSpaceMin) {
      if (shouldAddWhitepsace()) {
        // The space is very thin, hence it deserves to have its own span in
        // order to avoid too much shift between the canvas and the text
        // layer.
        resetLastChars();
        flushTextContentItem();
        pushWhitespace(width: advanceX.abs());
      } else {
        textContentItem.width += advanceX;
      }
    } else if (!addFakeSpaces(
      advanceX,
      textContentItem.prevTransform,
      textOrientation,
    )) {
      if (textContentItem.str.isEmpty) {
        resetLastChars();
        pushWhitespace(width: advanceX.abs());
      } else {
        textContentItem.width += advanceX;
      }
    }

    if (advanceY.abs() > textContentItem.height * verticalShiftRatio) {
      flushTextContentItem();
    }

    return true;
  }

  void buildTextContentItem(String? chars, double extraSpacing) {
    final current = currentTextState!;
    if (!identical(current, textState) &&
        (current.fontSize != textState.fontSize ||
            (current.fontName != textState.fontName &&
                (current.pdfFont?.name != textState.pdfFont?.name ||
                    current.pdfFont?.vertical !=
                        textState.pdfFont?.vertical)))) {
      flushTextContentItem();
      currentTextState = textState.clone();
    }

    final font = textState.pdfFont;
    final vertical = font?.vertical ?? false;
    final baseCharSpacing =
        vertical ? -textState.charSpacing : textState.charSpacing;
    if (chars == null || chars.isEmpty) {
      // Just move according to the space we have.
      final charSpacing = baseCharSpacing + extraSpacing;
      if (charSpacing != 0) {
        if (!vertical) {
          textState.translateTextMatrix(charSpacing * textState.textHScale, 0);
        } else {
          textState.translateTextMatrix(0, -charSpacing);
        }
      }

      if (keepWhiteSpace) {
        compareWithLastPosition(0);
      }

      return;
    }

    if (font == null) {
      // An `ErrorFont` has no glyphs.
      return;
    }
    final glyphs = font.charsToGlyphs(chars);
    final scale = textState.fontMatrix[0] * textState.fontSize;

    for (var i = 0, ii = glyphs.length; i < ii; i++) {
      final glyph = glyphs[i];
      final category = glyph.category;
      final originalCharCode = glyph.originalCharCode;

      if (category.isInvisibleFormatMark) {
        continue;
      }
      var charSpacing = baseCharSpacing + (i + 1 == ii ? extraSpacing : 0);

      var glyphWidth = glyph.width.toDouble();
      if (vertical) {
        final vmetric = glyph.vmetric;
        glyphWidth = vmetric is List && vmetric.isNotEmpty
            ? (vmetric[0] as num).toDouble()
            : -glyphWidth;
      }
      var scaledDim = glyphWidth * scale;

      if (originalCharCode == 0x20) {
        charSpacing += textState.wordSpacing;
      }

      if (!keepWhiteSpace && category.isWhitespace) {
        // Don't push a " " in the textContentItem
        // (except when it's between two non-spaces chars),
        // it will be done (if required) in next call to
        // compareWithLastPosition.
        // This way we can merge real spaces and spaces due to cursor moves.
        if (!vertical) {
          charSpacing += scaledDim;
          textState.translateTextMatrix(charSpacing * textState.textHScale, 0);
        } else {
          charSpacing += -scaledDim;
          textState.translateTextMatrix(0, -charSpacing);
        }
        saveLastChar(' ');
        continue;
      }

      if (!category.isZeroWidthDiacritic &&
          !compareWithLastPosition(scaledDim)) {
        // The glyph is not in page so just skip it but move the cursor.
        if (!vertical) {
          textState.translateTextMatrix(scaledDim * textState.textHScale, 0);
        } else {
          textState.translateTextMatrix(0, scaledDim);
        }
        continue;
      }

      // Must be called after compareWithLastPosition because
      // the textContentItem could have been flushed.
      final textChunk = ensureTextContentItem();
      if (category.isZeroWidthDiacritic) {
        scaledDim = 0;
      }

      if (!vertical) {
        scaledDim *= textState.textHScale;
        intersector?.addGlyph(
          getCurrentTextTransform(),
          scaledDim,
          0,
          glyph.unicode,
        );
        textState.translateTextMatrix(scaledDim, 0);
        textChunk.width += scaledDim;
      } else {
        intersector?.addGlyph(
          getCurrentTextTransform(),
          0,
          scaledDim,
          glyph.unicode,
        );
        textState.translateTextMatrix(0, scaledDim);
        scaledDim = scaledDim.abs();
        textChunk.height += scaledDim;
      }

      if (scaledDim != 0) {
        // Save the position of the last visible character.
        textChunk.prevTransform = getCurrentTextTransform();
        textChunk.prevTextRise = textState.textRise;
      }

      final glyphUnicode = glyph.unicode;
      if (saveLastChar(glyphUnicode)) {
        // The two last chars are a non-whitespace followed by a whitespace
        // and then this non-whitespace, so we insert a whitespace here.
        // Replaces all whitespaces with standard spaces (0x20), to avoid
        // alignment issues between the textLayer and the canvas if the text
        // contains e.g. tabs (fixes issue6612.pdf).
        textChunk.str.add(' ');
        intersector?.addExtraChar(' ');
      }

      if (intersector == null) {
        textChunk.str.add(glyphUnicode);
      }

      if (charSpacing != 0) {
        if (!vertical) {
          textState.translateTextMatrix(charSpacing * textState.textHScale, 0);
        } else {
          textState.translateTextMatrix(0, -charSpacing);
        }
      }
    }
  }

  void appendEOL() {
    intersector?.addExtraChar('\n');
    resetLastChars();
    if (textContentItem.initialized) {
      textContentItem.hasEOL = true;
      flushTextContentItem();
    } else {
      _items.add(<String, dynamic>{
        'str': '',
        'dir': 'ltr',
        'width': 0,
        'height': 0,
        'transform': getCurrentTextTransform(),
        'fontName': textState.loadedName,
        'hasEOL': true,
      });
    }
  }

  bool addFakeSpaces(
    double width,
    List<double>? transf,
    double textOrientation,
  ) {
    if (textOrientation * textContentItem.spaceInFlowMin <= width &&
        width <= textOrientation * textContentItem.spaceInFlowMax) {
      if (textContentItem.initialized) {
        resetLastChars();
        textContentItem.str.add(' ');
        intersector?.addExtraChar(' ');
      }
      return false;
    }

    final fontName = textContentItem.fontName;

    var height = 0.0;
    if (textContentItem.vertical) {
      height = width;
      width = 0;
    }

    flushTextContentItem();
    resetLastChars();
    pushWhitespace(
      width: width.abs(),
      height: height.abs(),
      transform: transf ?? getCurrentTextTransform(),
      fontName: fontName,
      useDefaults: false,
    );

    return true;
  }

  void flushTextContentItem() {
    if (!textContentItem.initialized) {
      return;
    }

    // Do final text scaling.
    if (!textContentItem.vertical) {
      textContentItem.totalWidth +=
          textContentItem.width * textContentItem.textAdvanceScale;
    } else {
      textContentItem.totalHeight +=
          textContentItem.height * textContentItem.textAdvanceScale;
    }

    _items.add(runBidiTransform(textContentItem));
    textContentItem.initialized = false;
    textContentItem.str.clear();
  }

  void enqueueChunk([bool batch = false]) {
    final length = _items.length;
    if (length == 0) {
      return;
    }
    if (batch && length < textChunkBatchSize) {
      return;
    }
    if (sink != null) {
      sink.enqueue(textContent, size: length.toDouble());
    } else {
      _allItems.addAll(_items);
      _allStyles.addAll(_styles);
    }
    textContent = <String, dynamic>{
      'items': <Map<String, dynamic>>[],
      'styles': <String, dynamic>{},
      'lang': lang,
    };
  }

  double _sinkDesiredSize() {
    final value = sink?.desiredSize;
    return value is num ? value.toDouble() : 0;
  }

  static double _number(dynamic value) =>
      value is num ? value.toDouble() : double.nan;

  /// Runs the extraction. Returns the text content when no `sink` is given
  /// (upstream always streams the chunks to a sink).
  Future<Map<String, dynamic>> run() async {
    final timeSlotManager = TimeSlotManager();

    void resume() {
      enqueueChunk(/* batch = */ true);
      PartialEvaluator._ensureNotTerminated(task);
      timeSlotManager.reset();
    }

    try {
      PartialEvaluator._ensureNotTerminated(task);
      timeSlotManager.reset();

      final operation = EvaluatorOperation();
      while (true) {
        if (timeSlotManager.check()) {
          await Future<void>.delayed(Duration.zero);
          resume();
        }
        // The arguments parsed by read() are not used beyond this loop, so
        // we can reuse the same array on every iteration, thus avoiding
        // unnecessary allocations.
        operation.args = <dynamic>[];
        if (!preprocessor.read(operation)) {
          break;
        }

        // preprocessor.read() already handles save, restore and transform
        // operations, so we don't need to worry about them here.

        textState = stateManager.state;
        currentTextState ??= textState.clone();
        final fn = operation.fn;
        final args = operation.args;

        switch (fn) {
          case OPS.setFont:
            // Optimization to ignore multiple identical Tf commands.
            final fontNameArg = args.isNotEmpty && args[0] is Name
                ? (args[0] as Name).name
                : null;
            final fontSizeArg =
                args.length > 1 && args[1] is num ? args[1] as num : double.nan;
            if (textState.font != null &&
                fontNameArg == textState.fontName &&
                fontSizeArg == textState.fontSize) {
              break;
            }

            textState.fontName = fontNameArg;
            textState.fontSize = fontSizeArg;
            await handleSetFont(fontNameArg, null);
            resume();
            continue;
          case OPS.setTextRise:
            textState.textRise = _number(args[0]);
            break;
          case OPS.setHScale:
            textState.textHScale = _number(args[0]) / 100;
            break;
          case OPS.setLeading:
            textState.leading = _number(args[0]);
            break;
          case OPS.moveText:
            textState.translateTextLineMatrix(
                _number(args[0]), _number(args[1]));
            textState.textMatrix =
                Float64List.fromList(textState.textLineMatrix);
            break;
          case OPS.setLeadingMoveText:
            textState.leading = -_number(args[1]);
            textState.translateTextLineMatrix(
                _number(args[0]), _number(args[1]));
            textState.textMatrix =
                Float64List.fromList(textState.textLineMatrix);
            break;
          case OPS.nextLine:
            textState.carriageReturn();
            break;
          case OPS.setTextMatrix:
            final m = _toDoubles(args);
            textState.setTextMatrix(m[0], m[1], m[2], m[3], m[4], m[5]);
            textState.setTextLineMatrix(m[0], m[1], m[2], m[3], m[4], m[5]);
            updateAdvanceScale();
            break;
          case OPS.setCharSpacing:
            textState.charSpacing = _number(args[0]);
            break;
          case OPS.setWordSpacing:
            textState.wordSpacing = _number(args[0]);
            break;
          case OPS.beginText:
            textState.textMatrix = Float64List.fromList(_identity);
            textState.textLineMatrix = Float64List.fromList(_identity);
            break;
          case OPS.showSpacedText:
            if (stateManager.state.font == null) {
              evaluator.ensureStateFont(stateManager.state);
              continue;
            }

            final spaceFactor =
                ((textState.pdfFont?.vertical ?? false) ? 1 : -1) *
                    textState.fontSize /
                    1000;
            final elements =
                args.isNotEmpty && args[0] is List ? args[0] as List : const [];
            for (var i = 0, ii = elements.length; i < ii; i++) {
              final item = elements[i];
              if (item is String) {
                showSpacedTextBuffer.add(item);
              } else if (item is num && item != 0) {
                // PDF Specification 5.3.2 states:
                // The number is expressed in thousandths of a unit of text
                // space.
                // This amount is subtracted from the current horizontal or
                // vertical coordinate, depending on the writing mode.
                // In the default coordinate system, a positive adjustment
                // has the effect of moving the next glyph painted either to
                // the left or down by the given amount.
                final str = showSpacedTextBuffer.join();
                showSpacedTextBuffer.clear();
                buildTextContentItem(str, item * spaceFactor);
              }
            }

            if (showSpacedTextBuffer.isNotEmpty) {
              final str = showSpacedTextBuffer.join();
              showSpacedTextBuffer.clear();
              buildTextContentItem(str, 0);
            }
            break;
          case OPS.showText:
            if (stateManager.state.font == null) {
              evaluator.ensureStateFont(stateManager.state);
              continue;
            }
            buildTextContentItem(PartialEvaluator._textOperand(args[0]), 0);
            break;
          case OPS.nextLineShowText:
            if (stateManager.state.font == null) {
              evaluator.ensureStateFont(stateManager.state);
              continue;
            }
            textState.carriageReturn();
            buildTextContentItem(PartialEvaluator._textOperand(args[0]), 0);
            break;
          case OPS.nextLineSetSpacingShowText:
            if (stateManager.state.font == null) {
              evaluator.ensureStateFont(stateManager.state);
              continue;
            }
            textState.wordSpacing = _number(args[0]);
            textState.charSpacing = _number(args[1]);
            textState.carriageReturn();
            buildTextContentItem(PartialEvaluator._textOperand(args[2]), 0);
            break;
          case OPS.paintXObject:
            flushTextContentItem();
            if (xobjs == null) {
              final value = resources.get('XObject');
              xobjs = value is Dict ? value : Dict.empty;
            }

            final isValidName = args.isNotEmpty && args[0] is Name;
            final name = isValidName ? (args[0] as Name).name : '';

            if (isValidName && emptyXObjectCache.getByName(name) != null) {
              break;
            }

            try {
              await _handleXObject(isValidName, name);
            } catch (reason) {
              if (reason is AbortException) {
                // Ignored, as upstream.
              } else if (_ignoreErrors && reason is! MissingDataException) {
                // Error(s) in the XObject -- allow text-extraction to
                // continue.
                warn('getTextContent - ignoring XObject: "$reason".');
              } else {
                rethrow;
              }
            }
            resume();
            continue;
          case OPS.setGState:
            final isValidName = args.isNotEmpty && args[0] is Name;
            final name = isValidName ? (args[0] as Name).name : '';

            if (isValidName && emptyGStateCache.getByName(name) != null) {
              break;
            }

            try {
              if (!isValidName) {
                throw FormatError('GState must be referred to by name.');
              }

              final extGState = resources.get('ExtGState');
              if (extGState is! Dict) {
                throw FormatError('ExtGState should be a dictionary.');
              }

              final gState = extGState.get(name);
              // TODO: Attempt to lookup cached GStates by reference as well,
              //       if and only if there are PDF documents where doing so
              //       would significantly improve performance.
              if (gState is! Dict) {
                throw FormatError('GState should be a dictionary.');
              }

              final gStateFont = gState.get('Font');
              if (gStateFont == null) {
                emptyGStateCache.set(name, gState.objId, true);
              } else {
                flushTextContentItem();

                final fontValue = gStateFont as List;
                textState.fontName = null;
                textState.fontSize = fontValue.length > 1 && fontValue[1] is num
                    ? fontValue[1] as num
                    : double.nan;
                await handleSetFont(null, fontValue[0]);
              }
            } catch (reason) {
              if (reason is AbortException) {
                // Ignored, as upstream.
              } else if (_ignoreErrors && reason is! MissingDataException) {
                // Error(s) in the ExtGState -- allow text-extraction to
                // continue.
                warn('getTextContent - ignoring ExtGState: "$reason".');
              } else {
                rethrow;
              }
            }
            resume();
            continue;
          case OPS.beginMarkedContent:
            flushTextContentItem();
            if (includeMarkedContent) {
              markedContentData!.level++;

              _items.add(<String, dynamic>{
                'type': 'beginMarkedContent',
                'tag': args.isNotEmpty && args[0] is Name
                    ? (args[0] as Name).name
                    : null,
              });
            }
            break;
          case OPS.beginMarkedContentProps:
            flushTextContentItem();
            if (includeMarkedContent) {
              markedContentData!.level++;

              dynamic mcid;
              if (args.length > 1 && args[1] is Dict) {
                mcid = (args[1] as Dict).get('MCID');
              }
              _items.add(<String, dynamic>{
                'type': 'beginMarkedContentProps',
                'id': mcid is int
                    ? '${evaluator.idFactory.getPageObjId()}_mc$mcid'
                    : null,
                'tag': args.isNotEmpty && args[0] is Name
                    ? (args[0] as Name).name
                    : null,
              });
            }
            break;
          case OPS.endMarkedContent:
            flushTextContentItem();
            if (includeMarkedContent) {
              if (markedContentData!.level == 0) {
                // Handle unbalanced beginMarkedContent/endMarkedContent
                // operators (fixes issue15629.pdf).
                break;
              }
              markedContentData!.level--;

              _items.add(<String, dynamic>{'type': 'endMarkedContent'});
            }
            break;
        } // switch
        if (sink != null && _items.length >= _sinkDesiredSize()) {
          // Wait for ready, if we reach highWaterMark (`next(deferred)`
          // upstream: enqueue the batch, then wait for `sink.ready`).
          enqueueChunk(/* batch = */ true);
          await _readyOf(sink);
          resume();
        }
      } // while
      flushTextContentItem();
      enqueueChunk();
    } catch (reason) {
      if (reason is AbortException) {
        return _result();
      }
      if (_ignoreErrors && reason is! MissingDataException) {
        // Error(s) in the TextContent -- allow text-extraction to continue.
        warn(
          'getTextContent - ignoring errors during '
          '"${PartialEvaluator._taskName(task)}" task: "$reason".',
        );

        flushTextContentItem();
        enqueueChunk();
        return _result();
      }
      rethrow;
    }
    return _result();
  }

  Map<String, dynamic> _result() => <String, dynamic>{
        'items': _allItems,
        'styles': _allStyles,
        'lang': lang,
      };

  Future<void> _handleXObject(bool isValidName, String name) async {
    if (!isValidName) {
      throw FormatError('XObject must be referred to by name.');
    }

    var xobj = xobjs!.getRaw(name);
    if (xobj is Ref) {
      if (emptyXObjectCache.getByRef(xobj) != null) {
        return;
      }

      final globalImage =
          evaluator.globalImageCache.getData(xobj, evaluator.pageIndex);
      if (globalImage != null) {
        return;
      }

      xobj = evaluator.xref.fetch(xobj);
    }

    if (xobj is! BaseStream || xobj.dict == null) {
      throw FormatError('XObject should be a stream');
    }
    final dict = xobj.dict!;
    final dictRef = dict.objId;

    final type = dict.get('Subtype');
    if (type is! Name) {
      throw FormatError('XObject should have a Name subtype');
    }

    if (type.name != 'Form') {
      emptyXObjectCache.set(name, dictRef, true);
      return;
    }

    // Use a new `StateManager` to prevent incorrect positioning
    // of textItems *after* the Form XObject, since errors in the
    // data can otherwise prevent `restore` operators from
    // executing.
    // NOTE: Only an issue when `options.ignoreErrors === true`.
    final currentState = stateManager.state.clone();
    final xObjStateManager = StateManager<TextState>(currentState);

    final matrix = lookupMatrix(dict.getArray('Matrix'), null);
    if (matrix is List) {
      xObjStateManager.transform(matrix);
    }

    final localResources = dict.get('Resources');

    // Enqueue the `textContent` chunk before parsing the /Form
    // XObject.
    enqueueChunk();
    final sinkWrapper = sink == null ? null : _TextContentSinkWrapper(sink);

    final nested = await evaluator.getTextContent(
      stream: xobj,
      task: task,
      resources: localResources is Dict ? localResources : resources,
      stateManager: xObjStateManager,
      includeMarkedContent: includeMarkedContent,
      sink: sinkWrapper,
      seenStyles: seenStyles,
      viewBox: viewBox,
      lang: lang,
      markedContentData: markedContentData,
      disableNormalization: disableNormalization,
      keepWhiteSpace: keepWhiteSpace,
      prevRefs: seenRefs,
    );
    final nestedItems = nested['items'] as List<Map<String, dynamic>>;
    if (sinkWrapper == null) {
      _allItems.addAll(nestedItems);
      _allStyles.addAll(nested['styles'] as Map<String, dynamic>);
    }
    if (!(sinkWrapper?.enqueueInvoked ?? nestedItems.isNotEmpty)) {
      emptyXObjectCache.set(name, dictRef, true);
    }
  }
}

class _TextContentSinkWrapper {
  _TextContentSinkWrapper(this.sink);

  final dynamic sink;
  bool enqueueInvoked = false;

  void enqueue(dynamic chunk, {double size = 1}) {
    enqueueInvoked = true;
    sink.enqueue(chunk, size: size);
  }

  dynamic get desiredSize => sink.desiredSize ?? 0;

  /// The `ready` promise of the sink (resolved at once for the sinks without
  /// one).
  Future<void> get ready => _readyOf(sink);
}

/// The `ready` promise of [sink], or a resolved future for the sinks without
/// backpressure.
Future<void> _readyOf(dynamic sink) {
  final dynamic target = sink;
  try {
    final dynamic value = target.ready;
    if (value is Future) {
      return value.then((_) {});
    }
  } on NoSuchMethodError {
    // A sink without backpressure.
  }
  return Future<void>.value();
}
