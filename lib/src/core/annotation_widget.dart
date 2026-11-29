// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

part of 'annotation.dart';

/// The resources available to a form field (`_fieldResources` upstream).
class _FieldResources {
  _FieldResources({
    required this.localResources,
    required this.acroFormResources,
    required this.appearanceResources,
    required this.mergedResources,
  });

  final Object? localResources;
  final Object? acroFormResources;
  final Object? appearanceResources;
  final Dict mergedResources;
}

/// The cached data of a line used by `TextWidgetAnnotation._splitLine`.
class _LineCache {
  _LineCache({
    required this.line,
    required this.glyphs,
    required this.positions,
  });

  final String line;
  final List<Glyph> glyphs;
  final List<List<int>> positions;
}

/// The result of [WidgetAnnotation.getAppearance]: either the content of the
/// appearance stream, or the request to rely on /NeedAppearances (upstream
/// returns a string or `{ needAppearances: true }`).
class WidgetAppearance {
  const WidgetAppearance(this.content) : needAppearances = false;

  const WidgetAppearance.needAppearances()
      : content = null,
        needAppearances = true;

  final String? content;
  final bool needAppearances;

  @override
  String toString() => needAppearances ? '{needAppearances: true}' : '$content';
}

// The fonts used to generate appearances: a `Font` or an `ErrorFont`.
List<String> _encodeString(Object? font, String str) {
  if (font is Font) {
    return font.encodeString(str);
  }
  if (font is ErrorFont) {
    return font.encodeString(str);
  }
  throw FormatError('Missing font to encode "$str".');
}

List<Glyph> _charsToGlyphs(Object? font, String chars) {
  if (font is Font) {
    return font.charsToGlyphs(chars);
  }
  if (font is ErrorFont) {
    return font.charsToGlyphs(chars);
  }
  throw FormatError('Missing font to render "$chars".');
}

List<List<int>> _getCharPositions(Object? font, String chars) {
  if (font is Font) {
    return font.getCharPositions(chars);
  }
  throw FormatError('The font cannot compute the positions of "$chars".');
}

double _fontDescent(Object? font) =>
    font is Font ? font.descent.toDouble() : double.nan;

final RegExp _newLineRegExp = RegExp(r'\r\n?|\n');

/// `String.prototype.normalize("NFC")`.
String _normalizeNFC(String str) => toNFC(str);

class WidgetAnnotation extends Annotation {
  WidgetAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;
    final annotationGlobals = params.annotationGlobals;
    final data = this.data;
    _needAppearances = params.needAppearances;

    if (!data.containsKey('fieldName')) {
      data['fieldName'] = _constructFieldName(dict);
    }

    if (!data.containsKey('actions')) {
      data['actions'] = collectActions(xref, dict, annotationActionEventType);
    }

    Object? fieldValue = getInheritableProperty(
      dict: dict,
      key: 'V',
      getArray: true,
    );
    data['fieldValue'] = _decodeFormValue(fieldValue);

    final defaultFieldValue = getInheritableProperty(
      dict: dict,
      key: 'DV',
      getArray: true,
    );
    data['defaultFieldValue'] = _decodeFormValue(defaultFieldValue);

    final xfaDatasets = annotationGlobals.xfaDatasets;
    if (fieldValue == null && xfaDatasets != null) {
      // Try to figure out if we have something in the xfa dataset.
      final path = _title['str']!;
      if (path.isNotEmpty) {
        _hasValueFromXFA = true;
        data['fieldValue'] = fieldValue = xfaDatasets.getValue(path);
      }
    }

    // When no "V" entry exists, let the fieldValue fallback to the "DV" entry
    // (fixes issue13823.pdf).
    if (fieldValue == null && data['defaultFieldValue'] != null) {
      data['fieldValue'] = data['defaultFieldValue'];
    }

    final alternativeText = dict.get('TU');
    data['alternativeText'] =
        _truthy(alternativeText) ? _pdfString(alternativeText) : '';

    setDefaultAppearance(params);

    data['hasAppearance'] = data['hasAppearance'] == true ||
        (_needAppearances && data['fieldValue'] != null);

    final fieldType = getInheritableProperty(dict: dict, key: 'FT');
    data['fieldType'] = fieldType is Name ? fieldType.name : null;

    final localResources = getInheritableProperty(dict: dict, key: 'DR');
    final acroFormResources = annotationGlobals.acroForm.get('DR');
    final appearanceResources = (appearance?.dict as Dict?)?.get('Resources');

    _fieldResources = _FieldResources(
      localResources: localResources,
      acroFormResources: acroFormResources,
      appearanceResources: appearanceResources,
      mergedResources: Dict.merge(
        xref: xref,
        dictArray: <dynamic>[
          localResources,
          appearanceResources,
          acroFormResources,
        ],
        mergeSubDicts: true,
      ),
    );

    final fieldFlags =
        _toInteger(getInheritableProperty(dict: dict, key: 'Ff'));
    data['fieldFlags'] = fieldFlags == null || fieldFlags < 0 ? 0 : fieldFlags;

    data['password'] = hasFieldFlag(AnnotationFieldFlag.password);
    data['readOnly'] = hasFieldFlag(AnnotationFieldFlag.readOnly);
    data['required'] = hasFieldFlag(AnnotationFieldFlag.required);
    data['hidden'] =
        _hasFlag(data['annotationFlags'] as int, AnnotationFlag.hidden) ||
            _hasFlag(data['annotationFlags'] as int, AnnotationFlag.noView);
  }

  late _FieldResources _fieldResources;
  bool _hasValueFromXFA = false;
  bool _hasText = false;

  /// Decode the given form value.
  ///
  /// [formValue] is the (possibly encoded) form value: a list of strings, a
  /// [Name] or a string.
  Object? _decodeFormValue(Object? formValue) {
    if (formValue is List) {
      return formValue.whereType<String>().map(stringToPDFString).toList();
    } else if (formValue is Name) {
      return stringToPDFString(formValue.name);
    } else if (formValue is String) {
      return stringToPDFString(formValue);
    }
    return null;
  }

  /// Check if a provided field flag is set.
  bool hasFieldFlag(int flag) => (data['fieldFlags'] as int? ?? 0) & flag != 0;

  @override
  bool _isViewable(int flags) {
    // We don't take into account the `NOVIEW` or `HIDDEN` flags here,
    // since the visibility can be changed by js code, hence in case
    // it's made viewable, we should render it (with visibility set to
    // hidden).
    // We don't take into account the `INVISIBLE` flag here, since we've a known
    // annotation type.
    return true;
  }

  @override
  bool mustBeViewed(AnnotationStorageMap? annotationStorage, bool renderForms) {
    if (renderForms) {
      return viewable;
    }
    return super.mustBeViewed(annotationStorage, renderForms) &&
        !_hasFlag(flags, AnnotationFlag.noView);
  }

  int _storageRotation(AnnotationStorageMap? annotationStorage) {
    final rotation =
        _toInteger(_storageEntry(annotationStorage, data['id'])?['rotation']);
    return rotation ?? this.rotation;
  }

  List<num> getRotationMatrix(AnnotationStorageMap? annotationStorage) {
    final rotation = _storageRotation(annotationStorage);

    return rotation == 0
        ? IDENTITY_MATRIX
        : _rotationMatrix(rotation, width, height);
  }

  String getBorderAndBackgroundAppearances(
    AnnotationStorageMap? annotationStorage,
  ) {
    final rotation = _storageRotation(annotationStorage);

    if (backgroundColor == null && borderColor == null) {
      return '';
    }
    final rect = rotation == 0 || rotation == 180
        ? '0 0 ${_js(width)} ${_js(height)} re'
        : '0 0 ${_js(height)} ${_js(width)} re';

    var str = '';
    if (backgroundColor != null) {
      str = '${getPdfColor(backgroundColor!, /* isFill */ true)} $rect f ';
    }

    if (borderColor != null) {
      final borderWidth = _truthy(borderStyle.width) ? borderStyle.width : 1;
      str += '${_js(borderWidth)} w '
          '${getPdfColor(borderColor!, /* isFill */ false)} $rect S ';
    }

    return str;
  }

  @override
  Future<AnnotationOperatorList> getOperatorList(
    PartialEvaluator evaluator,
    Object? task,
    int intent,
    AnnotationStorageMap? annotationStorage,
  ) async {
    // Do not render form elements on the canvas when interactive forms are
    // enabled. The display layer is responsible for rendering them instead.
    if (intent & RenderingIntentFlag.annotationsForms != 0 &&
        this is! SignatureWidgetAnnotation &&
        data['noHTML'] != true &&
        data['hasOwnCanvas'] != true) {
      return _emptyOpList(separateForm: true);
    }

    if (!_hasText) {
      return super.getOperatorList(evaluator, task, intent, annotationStorage);
    }

    final content =
        await getAppearance(evaluator, task, intent, annotationStorage);
    if (appearance != null && content == null) {
      return super.getOperatorList(evaluator, task, intent, annotationStorage);
    }

    final opList = OperatorList();

    // Even if there is an appearance stream, ignore it. This is the
    // behaviour used by Adobe Reader.
    if (_defaultAppearance.isEmpty || content?.content == null) {
      return (opList: opList, separateForm: false, separateCanvas: false);
    }

    final isUsingOwnCanvas = data['hasOwnCanvas'] == true &&
        intent & RenderingIntentFlag.display != 0;

    const matrix = <num>[1, 0, 0, 1, 0, 0];
    final bbox = <num>[0, 0, width, height];
    final rect = (data['rect'] as List).cast<num>();
    final transform = getTransformMatrix(rect, bbox, matrix);

    final oc = this.oc;
    if (oc != null) {
      final optionalContent = await evaluator.parseMarkedContentProps(
        oc,
        /* resources = */ Dict.empty,
      );
      opList
          .addOp(OPS.beginMarkedContentProps, <dynamic>['OC', optionalContent]);
    }

    opList.addOp(OPS.beginAnnotation, <dynamic>[
      data['id'],
      rect,
      transform,
      getRotationMatrix(annotationStorage),
      isUsingOwnCanvas,
    ]);

    final stream = StringStream(content!.content!);
    await evaluator.getOperatorList(
      stream: stream,
      task: task,
      resources: _fieldResources.mergedResources,
      operatorList: opList,
    );
    opList.addOp(OPS.endAnnotation, <dynamic>[]);

    if (oc != null) {
      opList.addOp(OPS.endMarkedContent, <dynamic>[]);
    }
    return (
      opList: opList,
      separateForm: false,
      separateCanvas: isUsingOwnCanvas,
    );
  }

  Dict? _getMKDict(int rotation) {
    final mk = Dict(null);
    if (rotation != 0) {
      mk.set('R', rotation);
    }
    mk.setIfArray('BC', getPdfColorArray(borderColor));
    mk.setIfArray('BG', getPdfColorArray(backgroundColor));
    return mk.size > 0 ? mk : null;
  }

  void amendSavedDict(AnnotationStorageMap? annotationStorage, Dict dict) {}

  Dict? setValue(Dict dict, Object? value, dynamic xref, RefSetCache changes) {
    final parent = getParentToUpdate(dict, ref!, xref);
    final parentDict = parent.dict;
    final parentRef = parent.ref;
    if (parentDict == null) {
      dict.set('V', value);
    } else if (!changes.has(parentRef)) {
      final newParentDict = parentDict.clone();
      newParentDict.set('V', value);
      changes.put(parentRef, <String, dynamic>{'data': newParentDict});
      return newParentDict;
    }

    return null;
  }

  @override
  Future<void> save(
    PartialEvaluator evaluator,
    Object? task,
    AnnotationStorageMap? annotationStorage,
    RefSetCache changes,
  ) async {
    final storageEntry = _storageEntry(annotationStorage, data['id']);
    final flags = _buildFlags(
      storageEntry?['noView'] as bool?,
      storageEntry?['noPrint'] as bool?,
    );
    Object? value = storageEntry?['value'];
    var rotation = _toInteger(storageEntry?['rotation']);
    if (value == data['fieldValue'] || value == null) {
      if (!_hasValueFromXFA && rotation == null && flags == null) {
        return;
      }
      if (!_truthy(value)) {
        value = data['fieldValue'];
      }
    }

    // Value can be an array (with choice list and multiple selections)
    if (rotation == null &&
        !_hasValueFromXFA &&
        value is List &&
        data['fieldValue'] is List &&
        isArrayEqual(value, data['fieldValue'] as List) &&
        flags == null) {
      return;
    }

    rotation ??= this.rotation;

    WidgetAppearance? appearance;
    if (!_needAppearances) {
      appearance = await getAppearance(
        evaluator,
        task,
        RenderingIntentFlag.save,
        annotationStorage,
      );
      if (appearance == null && flags == null) {
        // Appearance didn't change.
        return;
      }
    } else {
      // No need to create an appearance: the pdf has the flag /NeedAppearances
      // which means that it's up to the reader to produce an appearance.
    }

    var needAppearances = false;
    if (appearance?.needAppearances ?? false) {
      needAppearances = true;
      appearance = null;
    }

    final xref = evaluator.xref;

    final originalDict = ref != null ? xref.fetch(ref) : null;
    if (originalDict is! Dict) {
      return;
    }

    final dict = Dict(xref);
    for (final entry in originalDict.getRawEntries()) {
      if (entry.key != 'AP') {
        dict.set(entry.key, entry.value);
      }
    }
    if (flags != null) {
      dict.set('F', flags);
      if (appearance == null && !needAppearances) {
        final ap = originalDict.getRaw('AP');
        if (ap != null) {
          dict.set('AP', ap);
        }
      }
    }

    final xfa = <String, dynamic>{
      'path': data['fieldName'],
      'value': value,
    };

    final newParentDict = setValue(
      dict,
      value is List
          ? value.map((v) => stringToAsciiOrUTF16BE(v as String?)).toList()
          : stringToAsciiOrUTF16BE(value as String?),
      xref,
      changes,
    );
    amendSavedDict(annotationStorage, newParentDict ?? dict);

    final maybeMK = _getMKDict(rotation);
    if (maybeMK != null) {
      dict.set('MK', maybeMK);
    }

    changes.put(ref, <String, dynamic>{
      'data': dict,
      'xfa': xfa,
      'needAppearances': needAppearances,
    });
    if (appearance != null) {
      final newRef = xref.getNewTemporaryRef() as Ref;
      final ap = Dict(xref);
      dict.set('AP', ap);
      ap.set('N', newRef);

      final resources = _getSaveFieldResources(xref);
      final appearanceStream = StringStream(appearance.content!);
      final appearanceDict = Dict(xref);
      appearanceStream.dict = appearanceDict;
      appearanceDict.setIfName('Subtype', 'Form');
      appearanceDict.set('Resources', resources);
      final bbox = rotation % 180 == 0
          ? <num>[0, 0, width, height]
          : <num>[0, 0, height, width];
      appearanceDict.set('BBox', bbox);

      final rotationMatrix = getRotationMatrix(annotationStorage);
      if (!identical(rotationMatrix, IDENTITY_MATRIX)) {
        // The matrix isn't the identity one.
        appearanceDict.set('Matrix', rotationMatrix);
      }

      changes.put(newRef, <String, dynamic>{
        'data': appearanceStream,
        'xfa': null,
        'needAppearances': false,
      });
    }

    dict.set('M', 'D:${getModificationDate()}');
  }

  /// Generates the appearance of the field from its value
  /// (`_getAppearance` upstream); `null` means that the existing appearance
  /// stream is used.
  Future<WidgetAppearance?> getAppearance(
    PartialEvaluator evaluator,
    Object? task,
    int intent,
    AnnotationStorageMap? annotationStorage,
  ) async {
    if (data['password'] == true) {
      return null;
    }
    final storageEntry = _storageEntry(annotationStorage, data['id']);
    Object? value;
    int? rotation;
    if (storageEntry != null) {
      value = _truthy(storageEntry['formattedValue'])
          ? storageEntry['formattedValue']
          : storageEntry['value'];
      rotation = _toInteger(storageEntry['rotation']);
    }

    if (rotation == null && value == null && !_needAppearances) {
      if (!_hasValueFromXFA || appearance != null) {
        // The annotation hasn't been rendered so use the appearance.
        return null;
      }
    }

    // Empty or it has a trailing whitespace.
    final colors = getBorderAndBackgroundAppearances(annotationStorage);

    if (value == null) {
      // The annotation has its value in XFA datasets but not in the V field.
      value = data['fieldValue'];
      if (!_truthy(value)) {
        return WidgetAppearance('/Tx BMC q ${colors}Q EMC');
      }
    }

    if (value is List && value.length == 1) {
      value = value[0];
    }

    if (value is! String) {
      throw FormatError('Expected `value` to be a string.');
    }
    var text = value.trimRight();

    if (data['combo'] == true) {
      // The value can be one of the exportValue or any other values.
      final options = data['options'] as List;
      Map? option;
      for (final o in options) {
        if (o is Map && o['exportValue'] == text) {
          option = o;
          break;
        }
      }
      final displayValue = option?['displayValue'];
      if (_truthy(displayValue)) {
        text = displayValue as String;
      }
    }

    if (text.isEmpty) {
      // the field is empty: nothing to render
      return WidgetAppearance('/Tx BMC q ${colors}Q EMC');
    }

    rotation ??= this.rotation;

    var lineCount = -1;
    List<String> lines;

    // We could have a text containing for example some sequences of chars and
    // their diacritics (e.g. "é".normalize("NFKD") shows 1 char when it's 2).
    // Positioning diacritics is really something we don't want to do here.
    // So if a font has a glyph for a acute accent and one for "e" then we won't
    // get any encoding issues but we'll render "e" and then "´".
    // It's why we normalize the string. We use NFC to preserve the initial
    // string, (e.g. "²".normalize("NFC") === "²"
    // but "²".normalize("NFKC") === "2").
    //
    // TODO: it isn't a perfect solution, some chars like "ẹ́" will be
    // decomposed into two chars ("ẹ" and "´"), so we should detect such
    // situations and then use either FakeUnicodeFont or set the
    // /NeedAppearances flag.
    if (data['multiLine'] == true) {
      lines = text.split(_newLineRegExp).map(_normalizeNFC).toList();
      lineCount = lines.length;
    } else {
      lines = <String>[_normalizeNFC(text.replaceFirst(_newLineRegExp, ''))];
    }

    const defaultPadding = 1;
    const defaultHPadding = 2;
    num totalWidth = width;
    num totalHeight = height;

    if (rotation == 90 || rotation == 270) {
      (totalWidth, totalHeight) = (totalHeight, totalWidth);
    }

    if (_defaultAppearance.isEmpty) {
      // The DA is required and must be a string.
      // If there is no font named Helvetica in the resource dictionary,
      // the evaluator will fall back to a default font.
      // Doing so prevents exceptions and allows saving/printing
      // the file as expected.
      _setDefaultAppearanceData(
        parseDefaultAppearance(_defaultAppearance = '/Helvetica 0 Tf 0 g'),
      );
    }

    var font = await WidgetAnnotation._getFontData(
      evaluator,
      task,
      _defaultAppearanceData!,
      _fieldResources.mergedResources,
    );

    String defaultAppearance;
    num fontSize;
    num lineHeight;
    final encodedLines = <String>[];
    var encodingError = false;
    for (final line in lines) {
      final encodedString = _encodeString(font, line);
      if (encodedString.length > 1) {
        encodingError = true;
      }
      encodedLines.add(encodedString.join(''));
    }

    if (encodingError && intent & RenderingIntentFlag.save != 0) {
      // We don't have a way to render the field, so we just rely on the
      // /NeedAppearances trick to let the different software correctly render
      // this pdf.
      return const WidgetAppearance.needAppearances();
    }

    // We check that the font is able to encode the string.
    if (encodingError && _isOffscreenCanvasSupported) {
      // If it can't then we fallback on fake unicode font (mapped to sans-serif
      // for the rendering).
      // It means that a printed form can be rendered differently (it depends on
      // the sans-serif font) but at least we've something to render.
      // In an ideal world the associated font should correctly handle the
      // possible chars but a user can add a smiley or whatever.
      // We could try to embed a font but it means that we must have access
      // to the raw font file.
      final fontFamily = data['comb'] == true ? 'monospace' : 'sans-serif';
      final fakeUnicodeFont = FakeUnicodeFont(evaluator.xref, fontFamily);
      final resources = fakeUnicodeFont.createFontResources(lines.join(''));
      final newFont = resources.getRaw('Font') as Dict;

      final mergedResources = _fieldResources.mergedResources;
      if (mergedResources.has('Font')) {
        final oldFont = mergedResources.get('Font') as Dict;
        for (final entry in newFont.getRawEntries()) {
          oldFont.set(entry.key, entry.value);
        }
      } else {
        mergedResources.set('Font', newFont);
      }

      final fontName = fakeUnicodeFont.fontName.name;
      font = await WidgetAnnotation._getFontData(
        evaluator,
        task,
        DefaultAppearanceResult(fontName: fontName, fontSize: 0),
        resources,
      );

      for (var i = 0, ii = encodedLines.length; i < ii; i++) {
        encodedLines[i] = stringToUTF16String(lines[i]);
      }

      final current = _defaultAppearanceData!;
      final savedDefaultAppearance = DefaultAppearanceResult(
        fontSize: current.fontSize,
        fontName: current.fontName,
        fontColor: current.fontColor,
      );
      current.fontSize = 0;
      current.fontName = fontName;

      (defaultAppearance, fontSize, lineHeight) = _computeFontSize(
        totalHeight - 2 * defaultPadding,
        totalWidth - 2 * defaultHPadding,
        text,
        font,
        lineCount,
      );

      _setDefaultAppearanceData(savedDefaultAppearance);
    } else {
      if (!_isOffscreenCanvasSupported) {
        warn(
          '_getAppearance: OffscreenCanvas is not supported, annotation may '
          'not render correctly.',
        );
      }

      (defaultAppearance, fontSize, lineHeight) = _computeFontSize(
        totalHeight - 2 * defaultPadding,
        totalWidth - 2 * defaultHPadding,
        text,
        font,
        lineCount,
      );
    }

    var descent = _fontDescent(font);
    if (descent.isNaN) {
      descent = baselineFactor * lineHeight;
    } else {
      descent = math
          .max(baselineFactor * lineHeight, descent.abs() * fontSize)
          .toDouble();
    }

    // Take into account the space we have to compute the default vertical
    // padding.
    final defaultVPadding =
        math.min(((totalHeight - fontSize) / 2).floor(), defaultPadding);
    final alignment = data['textAlignment'] as int?;

    if (data['multiLine'] == true) {
      return WidgetAppearance(
        (this as TextWidgetAnnotation)._getMultilineAppearance(
          defaultAppearance,
          encodedLines,
          font,
          fontSize,
          totalWidth,
          totalHeight,
          alignment,
          defaultHPadding,
          defaultVPadding,
          descent,
          lineHeight,
          annotationStorage,
        ),
      );
    }

    if (data['comb'] == true) {
      return WidgetAppearance(
        (this as TextWidgetAnnotation)._getCombAppearance(
          defaultAppearance,
          font,
          encodedLines[0],
          fontSize,
          totalWidth,
          totalHeight,
          defaultHPadding,
          defaultVPadding,
          descent,
          lineHeight,
          alignment,
          bidi(lines[0]).dir == 'rtl',
          annotationStorage,
        ),
      );
    }

    final bottomPadding = defaultVPadding + descent;
    if (alignment == 0 || (alignment != null && alignment > 2)) {
      // Left alignment: nothing to do
      return WidgetAppearance(
        '/Tx BMC q ${colors}BT '
        '$defaultAppearance'
        ' 1 0 0 1 ${numberToString(defaultHPadding)} '
        '${numberToString(bottomPadding)} Tm '
        '(${escapeString(encodedLines[0])}) Tj'
        ' ET Q EMC',
      );
    }

    final prevInfo = _ShiftInfo();
    final renderedText = _renderText(
      encodedLines[0],
      font,
      fontSize,
      totalWidth,
      alignment,
      prevInfo,
      defaultHPadding,
      bottomPadding,
    );
    return WidgetAppearance(
      '/Tx BMC q ${colors}BT '
      '$defaultAppearance'
      ' 1 0 0 1 0 0 Tm $renderedText'
      ' ET Q EMC',
    );
  }

  static Future<Object?> _getFontData(
    PartialEvaluator evaluator,
    Object? task,
    DefaultAppearanceResult appearanceData,
    Dict resources,
  ) async {
    final operatorList = OperatorList();
    final initialState = EvalState();

    final fontName = appearanceData.fontName;
    final fontSize = appearanceData.fontSize;
    await evaluator.handleSetFont(
      resources,
      <dynamic>[
        if (fontName.isNotEmpty) Name.get(fontName) else null,
        fontSize
      ],
      /* fontRef = */ null,
      operatorList,
      task,
      initialState,
      /* fallbackFontDict = */ null,
    );

    return initialState.font;
  }

  double _getTextWidth(String text, Object? font) {
    var sum = 0.0;
    for (final glyph in _charsToGlyphs(font, text)) {
      sum += glyph.width;
    }
    return sum / 1000;
  }

  (String, num, num) _computeFontSize(
    num height,
    num width,
    String text,
    Object? font,
    int lineCount,
  ) {
    final defaultAppearanceData = _defaultAppearanceData!;
    num fontSize = defaultAppearanceData.fontSize;
    num lineHeight = (fontSize == 0 ? 12 : fontSize) * lineFactor;
    var numberOfLines = (height / lineHeight).round();

    if (fontSize == 0) {
      // A zero value for size means that the font shall be auto-sized:
      // its size shall be computed as a function of the height of the
      // annotation rectangle (see 12.7.3.3).

      double roundWithTwoDigits(num x) => (x * 100).floor() / 100;

      if (lineCount == -1) {
        // Get the text width for a font size of 1.
        final textWidth = _getTextWidth(text, font);

        // width / textWidth is the max font size to fit the width.
        // height / LINE_FACTOR is the max font size to fit the height.
        fontSize = roundWithTwoDigits(
          math.min(height / lineFactor, width / textWidth),
        );
        numberOfLines = 1;
      } else {
        final lines = text.split(_newLineRegExp);
        final cachedLines = <_LineCache>[];
        for (final line in lines) {
          final encoded = _encodeString(font, line).join('');
          final glyphs = _charsToGlyphs(font, encoded);
          final positions = _getCharPositions(font, encoded);
          cachedLines.add(
            _LineCache(line: encoded, glyphs: glyphs, positions: positions),
          );
        }

        bool isTooBig(num fsize) {
          // Return true when the text doesn't fit the given height.
          num totalHeight = 0;
          for (final cache in cachedLines) {
            final chunks = (this as TextWidgetAnnotation)
                ._splitLine(null, font, fsize, width, cache);
            totalHeight += chunks.length * fsize;
            if (totalHeight > height) {
              return true;
            }
          }
          return false;
        }

        // Hard to guess how many lines there are.
        // The field may have been sized to have 10 lines
        // and the user entered only 1 so if we get font size from
        // height and number of lines then we'll get something too big.
        // So we compute a fake number of lines based on height and
        // a font size equal to 12 (this is the default font size in
        // Acrobat).
        // Then we'll adjust font size to what we have really.
        numberOfLines = math.max(numberOfLines, lineCount);

        while (true) {
          lineHeight = height / numberOfLines;
          fontSize = roundWithTwoDigits(lineHeight / lineFactor);

          if (isTooBig(fontSize)) {
            numberOfLines++;
            continue;
          }

          break;
        }
      }

      _defaultAppearance = createDefaultAppearance(
        fontSize: fontSize,
        fontName: defaultAppearanceData.fontName,
        fontColor: defaultAppearanceData.fontColor,
      );
    }

    return (_defaultAppearance, fontSize, height / numberOfLines);
  }

  String _renderText(
    String text,
    Object? font,
    num fontSize,
    num totalWidth,
    int? alignment,
    _ShiftInfo prevInfo,
    num hPadding,
    num vPadding,
  ) {
    // TODO: we need to take into account (if possible) how the text
    // is rendered. For example in arabic, the cumulated width of some
    // glyphs isn't equal to the width of the rendered glyphs because
    // of ligatures.
    num shift;
    if (alignment == 1) {
      // Center
      final width = _getTextWidth(text, font) * fontSize;
      shift = (totalWidth - width) / 2;
    } else if (alignment == 2) {
      // Right
      final width = _getTextWidth(text, font) * fontSize;
      shift = totalWidth - width - hPadding;
    } else {
      shift = hPadding;
    }
    final shiftStr = numberToString(shift - prevInfo.shift);
    prevInfo.shift = shift;
    final vPaddingStr = numberToString(vPadding);

    return '$shiftStr $vPaddingStr Td (${escapeString(text)}) Tj';
  }

  Dict _getSaveFieldResources(dynamic xref) {
    assert(
      _defaultAppearanceData != null,
      'Expected `_defaultAppearanceData` to have been set.',
    );
    final localResources = _fieldResources.localResources;
    final appearanceResources = _fieldResources.appearanceResources;
    final acroFormResources = _fieldResources.acroFormResources;

    final fontName = _defaultAppearanceData?.fontName;
    if (fontName == null || fontName.isEmpty) {
      return localResources is Dict ? localResources : Dict.empty;
    }

    for (final resources in <Object?>[localResources, appearanceResources]) {
      if (resources is Dict) {
        final localFont = resources.get('Font');
        if (localFont is Dict && localFont.has(fontName)) {
          return resources;
        }
      }
    }
    if (acroFormResources is Dict) {
      final acroFormFont = acroFormResources.get('Font');
      if (acroFormFont is Dict && acroFormFont.has(fontName)) {
        final subFontDict = Dict(xref);
        subFontDict.set(fontName, acroFormFont.getRaw(fontName));

        final subResourcesDict = Dict(xref);
        subResourcesDict.set('Font', subFontDict);

        return Dict.merge(
          xref: xref,
          dictArray: <dynamic>[subResourcesDict, localResources],
          mergeSubDicts: true,
        );
      }
    }
    return localResources is Dict ? localResources : Dict.empty;
  }

  @override
  Map<String, dynamic>? getFieldObject() => null;
}

/// `getRotationMatrix` of `core_utils`, for any of the supported rotations.
List<num> _rotationMatrix(int rotation, num width, num height) {
  if (rotation == 0) {
    return IDENTITY_MATRIX;
  }
  return getRotationMatrix(rotation, width, height);
}

class _ShiftInfo {
  num shift = 0;
}

final RegExp _afDateTimeRegExp = RegExp(
  r'''^AF(Date|Time)_(?:Keystroke|Format)(?:Ex)?\(['"]?([^'"]+)['"]?\);$''',
);

/// `parseInt(str, 10)`, or `null` for `NaN`.
int? _parseIntJs(String str) {
  final match = RegExp(r'^\s*([+-]?\d+)').firstMatch(str);
  return match == null ? null : int.tryParse(match.group(1)!);
}

class TextWidgetAnnotation extends WidgetAnnotation {
  TextWidgetAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;

    if (dict.has('PMD')) {
      // It's used to display a barcode but it isn't specified so we just hide
      // it to avoid any confusion.
      flags |= AnnotationFlag.hidden;
      data['hidden'] = true;
      warn('Barcodes are not supported');
    }

    data['hasOwnCanvas'] = data['readOnly'] == true && data['noHTML'] != true;
    _hasText = true;

    // The field value is always a string.
    if (data['fieldValue'] is! String) {
      data['fieldValue'] = '';
    }

    // Determine the alignment of text in the field.
    var alignment = _toInteger(getInheritableProperty(dict: dict, key: 'Q'));
    if (alignment == null || alignment < 0 || alignment > 2) {
      alignment = null;
    }
    data['textAlignment'] = alignment;

    // Determine the maximum length of text in the field.
    var maximumLength =
        _toInteger(getInheritableProperty(dict: dict, key: 'MaxLen'));
    if (maximumLength == null || maximumLength < 0) {
      maximumLength = 0;
    }
    data['maxLen'] = maximumLength;

    // Process field flags for the display layer.
    data['multiLine'] = hasFieldFlag(AnnotationFieldFlag.multiline);
    data['comb'] = hasFieldFlag(AnnotationFieldFlag.comb) &&
        data['multiLine'] != true &&
        data['password'] != true &&
        !hasFieldFlag(AnnotationFieldFlag.fileSelect) &&
        data['maxLen'] != 0;
    data['doNotScroll'] = hasFieldFlag(AnnotationFieldFlag.doNotScroll);

    // Check if we have a date or time.
    final actions = data['actions'] as Map<String, List<String>>?;

    if (actions == null) {
      return;
    }

    final format = actions['Format'];
    final keystroke = actions['Keystroke'];
    var canUseHTMLDateTime = false;
    if ((format?.length == 1 &&
            keystroke?.length == 1 &&
            _afDateTimeRegExp.hasMatch(format![0]) &&
            _afDateTimeRegExp.hasMatch(keystroke![0])) ||
        (format?.isEmpty == true &&
            keystroke?.length == 1 &&
            _afDateTimeRegExp.hasMatch(keystroke![0])) ||
        (keystroke?.isEmpty == true &&
            format?.length == 1 &&
            _afDateTimeRegExp.hasMatch(format![0]))) {
      // If the Format and Keystroke actions are the same, we can just use
      // the Format action.
      canUseHTMLDateTime = true;
    }
    final actionsToVisit = <String>[];
    if (format != null) {
      actionsToVisit.addAll(format);
    }
    if (keystroke != null) {
      actionsToVisit.addAll(keystroke);
    }
    if (canUseHTMLDateTime) {
      actions.remove('Keystroke');
      actions['Format'] = actionsToVisit;
    }

    for (final formatAction in actionsToVisit) {
      final m = _afDateTimeRegExp.firstMatch(formatAction);
      if (m == null) {
        continue;
      }
      final isDate = m.group(1) == 'Date';
      var format = m.group(2)!;
      final number = _parseIntJs(format);
      if (number != null &&
          number > 0 &&
          '$number'.length == m.group(2)!.length) {
        final formats = isDate ? dateFormats : timeFormats;
        format = number < formats.length ? formats[number] : format;
      }
      data['datetimeFormat'] = format;
      if (!canUseHTMLDateTime) {
        // The datetime format will just be used as a tooltip.
        break;
      }
      if (isDate) {
        // We can have a date and a time so we'll use a time input in this
        // case.
        if (RegExp('HH|MM|ss|h').hasMatch(format)) {
          data['datetimeType'] = 'datetime-local';
          data['timeStep'] = RegExp('ss').hasMatch(format) ? 1 : 60;
        } else {
          data['datetimeType'] = 'date';
        }
        break;
      }
      data['datetimeType'] = 'time';
      data['timeStep'] = RegExp('ss').hasMatch(format) ? 1 : 60;
      break;
    }
  }

  @override
  bool get hasTextContent => appearance != null && !_needAppearances;

  String _getCombAppearance(
    String defaultAppearance,
    Object? font,
    String text,
    num fontSize,
    num width,
    num height,
    num hPadding,
    num vPadding,
    num descent,
    num lineHeight,
    int? alignment,
    bool isRTL,
    AnnotationStorageMap? annotationStorage,
  ) {
    final combWidth = width / (data['maxLen'] as int);
    // Empty or it has a trailing whitespace.
    final colors = getBorderAndBackgroundAppearances(annotationStorage);

    final buf = <String>[];
    final positions = _getCharPositions(font, text);
    for (final position in positions) {
      buf.add('(${escapeString(text.substring(position[0], position[1]))}) Tj');
    }
    final ordered = isRTL ? buf.reversed.toList() : buf;

    final textWidth = combWidth * positions.length;
    num hShift = hPadding;
    if (alignment == 1) {
      hShift += ((width - textWidth) / (2 * combWidth)).floor() * combWidth;
    } else if (alignment == 2) {
      hShift += width - textWidth;
    }

    final renderedComb = ordered.join(' ${numberToString(combWidth)} 0 Td ');
    return '/Tx BMC q ${colors}BT '
        '$defaultAppearance'
        ' 1 0 0 1 ${numberToString(hShift)} '
        '${numberToString(vPadding + descent)} Tm $renderedComb'
        ' ET Q EMC';
  }

  String _getMultilineAppearance(
    String defaultAppearance,
    List<String> lines,
    Object? font,
    num fontSize,
    num width,
    num height,
    int? alignment,
    num hPadding,
    num vPadding,
    num descent,
    num lineHeight,
    AnnotationStorageMap? annotationStorage,
  ) {
    final buf = <String>[];
    final totalWidth = width - 2 * hPadding;
    final prevInfo = _ShiftInfo();
    for (var i = 0, ii = lines.length; i < ii; i++) {
      final line = lines[i];
      final chunks = _splitLine(line, font, fontSize, totalWidth);
      for (var j = 0, jj = chunks.length; j < jj; j++) {
        final chunk = chunks[j];
        final vShift =
            i == 0 && j == 0 ? -vPadding - (lineHeight - descent) : -lineHeight;
        buf.add(
          _renderText(
            chunk,
            font,
            fontSize,
            width,
            alignment,
            prevInfo,
            hPadding,
            vShift,
          ),
        );
      }
    }

    // Empty or it has a trailing whitespace.
    final colors = getBorderAndBackgroundAppearances(annotationStorage);
    final renderedText = buf.join('\n');

    return '/Tx BMC q ${colors}BT '
        '$defaultAppearance'
        ' 1 0 0 1 0 ${numberToString(height)} Tm $renderedText'
        ' ET Q EMC';
  }

  List<String> _splitLine(
    String? line,
    Object? font,
    num fontSize,
    num width, [
    _LineCache? cache,
  ]) {
    final text = cache?.line ?? line!;

    final glyphs = cache?.glyphs ?? _charsToGlyphs(font, text);

    if (glyphs.length <= 1) {
      // Nothing to split
      return <String>[text];
    }

    final positions = cache?.positions ?? _getCharPositions(font, text);
    final scale = fontSize / 1000;
    final chunks = <String>[];

    var lastSpacePosInStringStart = -1,
        lastSpacePosInStringEnd = -1,
        lastSpacePos = -1,
        startChunk = 0;
    num currentWidth = 0;

    for (var i = 0, ii = glyphs.length; i < ii; i++) {
      final start = positions[i][0];
      final end = positions[i][1];
      final glyph = glyphs[i];
      final glyphWidth = glyph.width * scale;
      if (glyph.unicode == ' ') {
        if (currentWidth + glyphWidth > width) {
          // We can break here
          chunks.add(text.substring(startChunk, start));
          startChunk = start;
          currentWidth = glyphWidth;
          lastSpacePosInStringStart = -1;
          lastSpacePos = -1;
        } else {
          currentWidth += glyphWidth;
          lastSpacePosInStringStart = start;
          lastSpacePosInStringEnd = end;
          lastSpacePos = i;
        }
      } else if (currentWidth + glyphWidth > width) {
        // We must break to the last white position (if available)
        if (lastSpacePosInStringStart != -1) {
          chunks.add(text.substring(startChunk, lastSpacePosInStringEnd));
          startChunk = lastSpacePosInStringEnd;
          i = lastSpacePos + 1;
          lastSpacePosInStringStart = -1;
          currentWidth = 0;
        } else {
          // Just break in the middle of the word
          chunks.add(text.substring(startChunk, start));
          startChunk = start;
          currentWidth = glyphWidth;
        }
      } else {
        currentWidth += glyphWidth;
      }
    }

    if (startChunk < text.length) {
      chunks.add(text.substring(startChunk, text.length));
    }

    return chunks;
  }

  @override
  Future<void> extractTextContent(
    PartialEvaluator evaluator,
    Object? task,
    List<num> viewBox,
  ) async {
    await super.extractTextContent(evaluator, task, viewBox);
    final text = data['textContent'] as List<String>?;
    if (text == null) {
      return;
    }

    // The text extractor doesn't handle empty lines correctly, so if the
    // content we get is more or less (modulo whitespaces) the same as the
    // field value we just ignore it.
    final allText = text.join('\n');
    final fieldValue = data['fieldValue'] as String;
    if (allText == fieldValue) {
      return;
    }
    final regex = allText.replaceAllMapped(
      RegExp(r'([.*+?^${}()|[\]\\])|(\s+)'),
      (m) => m.group(1) != null ? '\\${m.group(1)}' : r'\s+',
    );
    if (RegExp('^\\s*$regex\\s*\$').hasMatch(fieldValue)) {
      data['textContent'] = fieldValue.split('\n');
    }
  }

  @override
  Map<String, dynamic>? getFieldObject() {
    final defaultFieldValue = data['defaultFieldValue'];
    return <String, dynamic>{
      'id': data['id'],
      'value': data['fieldValue'],
      'defaultValue': _truthy(defaultFieldValue) ? defaultFieldValue : '',
      'multiline': data['multiLine'],
      'password': data['password'],
      'charLimit': data['maxLen'],
      'comb': data['comb'],
      'editable': data['readOnly'] != true,
      'hidden': data['hidden'],
      'name': data['fieldName'],
      'rect': data['rect'],
      'actions': data['actions'],
      'page': data['pageIndex'],
      'strokeColor': data['borderColor'],
      'fillColor': data['backgroundColor'],
      'rotation': rotation,
      'datetimeFormat': data['datetimeFormat'],
      'hasDatetimeHTML': _truthy(data['datetimeType']),
      'type': 'text',
    };
  }
}

class ButtonWidgetAnnotation extends WidgetAnnotation {
  ButtonWidgetAnnotation(AnnotationParams params) : super(params) {
    checkedAppearance = null;
    uncheckedAppearance = null;

    final isRadio = hasFieldFlag(AnnotationFieldFlag.radio),
        isPushButton = hasFieldFlag(AnnotationFieldFlag.pushButton);

    data['checkBox'] = !isRadio && !isPushButton;
    data['radioButton'] = isRadio && !isPushButton;
    data['pushButton'] = isPushButton;
    data['isTooltipOnly'] = false;

    if (data['checkBox'] == true) {
      _processCheckBox(params);
    } else if (data['radioButton'] == true) {
      _processRadioButton(params);
    } else if (data['pushButton'] == true) {
      data['hasOwnCanvas'] = true;
      data['noHTML'] = false;
      _processPushButton(params);
    } else {
      warn('Invalid field flags for button widget annotation');
    }
  }

  BaseStream? checkedAppearance;
  BaseStream? uncheckedAppearance;

  /// The parent (radio buttons group) reference.
  Object? parent;

  @override
  Future<AnnotationOperatorList> getOperatorList(
    PartialEvaluator evaluator,
    Object? task,
    int intent,
    AnnotationStorageMap? annotationStorage,
  ) async {
    if (data['pushButton'] == true) {
      // We use normalAppearance to render the button (upstream passes `false`
      // as the annotation storage).
      return super.getOperatorList(evaluator, task, intent, null);
    }

    Object? value;
    var hasValue = false;
    int? rotation;
    if (annotationStorage != null) {
      final storageEntry = _storageEntry(annotationStorage, data['id']);
      // `undefined` (no value in the entry) differs from `null` upstream.
      hasValue = storageEntry == null || storageEntry.containsKey('value');
      value = storageEntry?['value'];
      rotation = _toInteger(storageEntry?['rotation']);
    } else {
      hasValue = true;
    }

    if (hasValue && value == null && appearance != null) {
      // Nothing in the annotationStorage.
      // But we've a default appearance so use it.
      return super.getOperatorList(evaluator, task, intent, annotationStorage);
    }

    if (value == null) {
      // There is no default appearance so use the one derived
      // from the field value.
      value = data['checkBox'] == true
          ? data['fieldValue'] == data['exportValue']
          : data['fieldValue'] == data['buttonValue'];
    }

    final stateAppearance =
        _truthy(value) ? checkedAppearance : uncheckedAppearance;
    if (stateAppearance != null) {
      final savedAppearance = this.appearance;
      final appearanceDict = stateAppearance.dict as Dict;
      final savedMatrix =
          lookupMatrix(appearanceDict.getArray('Matrix'), IDENTITY_MATRIX);

      if (rotation != null && rotation != 0) {
        appearanceDict.set(
          'Matrix',
          this.getRotationMatrix(annotationStorage),
        );
      }

      this.appearance = stateAppearance;
      final operatorList =
          super.getOperatorList(evaluator, task, intent, annotationStorage);
      this.appearance = savedAppearance;
      appearanceDict.set('Matrix', savedMatrix);
      return operatorList;
    }

    // No appearance
    return _emptyOpList();
  }

  @override
  Future<void> save(
    PartialEvaluator evaluator,
    Object? task,
    AnnotationStorageMap? annotationStorage,
    RefSetCache changes,
  ) async {
    if (data['checkBox'] == true) {
      await _saveCheckbox(evaluator, task, annotationStorage, changes);
      return;
    }

    if (data['radioButton'] == true) {
      await _saveRadioButton(evaluator, task, annotationStorage, changes);
    }
  }

  Future<void> _saveCheckbox(
    PartialEvaluator evaluator,
    Object? task,
    AnnotationStorageMap? annotationStorage,
    RefSetCache changes,
  ) async {
    if (annotationStorage == null) {
      return;
    }
    final storageEntry = _storageEntry(annotationStorage, data['id']);
    final flags = _buildFlags(
      storageEntry?['noView'] as bool?,
      storageEntry?['noPrint'] as bool?,
    );
    var rotation = _toInteger(storageEntry?['rotation']);
    var value = storageEntry?['value'] as bool?;

    if (rotation == null && flags == null) {
      if (value == null) {
        return;
      }

      final defaultValue = data['fieldValue'] == data['exportValue'];
      if (defaultValue == value) {
        return;
      }
    }

    var dict = ref != null ? evaluator.xref.fetch(ref) : null;
    if (dict is! Dict) {
      return;
    }
    dict = dict.clone();

    rotation ??= this.rotation;
    value ??= data['fieldValue'] == data['exportValue'];

    final xfa = <String, dynamic>{
      'path': data['fieldName'],
      'value': value ? data['exportValue'] : '',
    };

    final name = Name.get(value ? data['exportValue'] as String : 'Off');
    setValue(dict, name, evaluator.xref, changes);

    dict.set('AS', name);
    dict.set('M', 'D:${getModificationDate()}');
    if (flags != null) {
      dict.set('F', flags);
    }

    final maybeMK = _getMKDict(rotation);
    if (maybeMK != null) {
      dict.set('MK', maybeMK);
    }

    changes.put(ref, <String, dynamic>{
      'data': dict,
      'xfa': xfa,
      'needAppearances': false,
    });
  }

  Future<void> _saveRadioButton(
    PartialEvaluator evaluator,
    Object? task,
    AnnotationStorageMap? annotationStorage,
    RefSetCache changes,
  ) async {
    if (annotationStorage == null) {
      return;
    }
    final storageEntry = _storageEntry(annotationStorage, data['id']);
    final flags = _buildFlags(
      storageEntry?['noView'] as bool?,
      storageEntry?['noPrint'] as bool?,
    );
    var rotation = _toInteger(storageEntry?['rotation']);
    var value = storageEntry?['value'] as bool?;

    if (rotation == null && flags == null) {
      if (value == null) {
        return;
      }

      final defaultValue = data['fieldValue'] == data['buttonValue'];
      if (defaultValue == value) {
        return;
      }
    }

    var dict = ref != null ? evaluator.xref.fetch(ref) : null;
    if (dict is! Dict) {
      return;
    }
    dict = dict.clone();

    value ??= data['fieldValue'] == data['buttonValue'];

    rotation ??= this.rotation;

    final xfa = <String, dynamic>{
      'path': data['fieldName'],
      'value': value ? data['buttonValue'] : '',
    };

    final name = Name.get(value ? data['buttonValue'] as String : 'Off');
    if (value) {
      setValue(dict, name, evaluator.xref, changes);
    }

    dict.set('AS', name);
    dict.set('M', 'D:${getModificationDate()}');
    if (flags != null) {
      dict.set('F', flags);
    }

    final maybeMK = _getMKDict(rotation);
    if (maybeMK != null) {
      dict.set('MK', maybeMK);
    }

    changes.put(ref, <String, dynamic>{
      'data': dict,
      'xfa': xfa,
      'needAppearances': false,
    });
  }

  void _getDefaultCheckedAppearance(AnnotationParams params, String type) {
    final width = this.width, height = this.height;
    final bbox = <num>[0, 0, width, height];

    // Ratio used to have a mark slightly smaller than the bbox.
    const fontRatio = 0.8;
    final fontSize = math.min(width, height) * fontRatio;

    // Char Metrics
    // Widths came from widths for ZapfDingbats.
    // Heights are guessed with Fontforge and FoxitDingbats.pfb.
    num metricsWidth, metricsHeight;
    String char;
    if (type == 'check') {
      // Char 33 (2713 in unicode)
      metricsWidth = 0.755 * fontSize;
      metricsHeight = 0.705 * fontSize;
      char = '\x33';
    } else if (type == 'disc') {
      // Char 6C (25CF in unicode)
      metricsWidth = 0.791 * fontSize;
      metricsHeight = 0.705 * fontSize;
      char = '\x6C';
    } else {
      throw StateError(
        '_getDefaultCheckedAppearance - unsupported type: $type',
      );
    }

    // Values to center the glyph in the bbox.
    final xShift = numberToString((width - metricsWidth) / 2);
    final yShift = numberToString((height - metricsHeight) / 2);

    final appearance = 'q BT /PdfJsZaDb ${_js(fontSize)} Tf 0 g $xShift '
        '$yShift Td ($char) Tj ET Q';

    final appearanceStreamDict = Dict(params.xref);
    appearanceStreamDict.set('FormType', 1);
    appearanceStreamDict.setIfName('Subtype', 'Form');
    appearanceStreamDict.setIfName('Type', 'XObject');
    appearanceStreamDict.set('BBox', bbox);
    appearanceStreamDict.set('Matrix', <num>[1, 0, 0, 1, 0, 0]);
    appearanceStreamDict.set('Length', appearance.length);

    final resources = Dict(params.xref);
    final font = Dict(params.xref);
    font.set('PdfJsZaDb', fallbackFontDict);
    resources.set('Font', font);

    appearanceStreamDict.set('Resources', resources);

    final checked = StringStream(appearance);
    checked.dict = appearanceStreamDict;
    checkedAppearance = checked;

    _streams.add(checked);
  }

  void _processCheckBox(AnnotationParams params) {
    final customAppearance = params.dict.get('AP');
    if (customAppearance is! Dict) {
      return;
    }

    final normalAppearance = customAppearance.get('N');
    if (normalAppearance is! Dict) {
      return;
    }

    // See https://bugzilla.mozilla.org/show_bug.cgi?id=1722036.
    // If we've an AS and a V then take AS.
    final asValue = _decodeFormValue(params.dict.get('AS'));
    if (asValue is String) {
      data['fieldValue'] = asValue;
    }

    final yes = data['fieldValue'] != null && data['fieldValue'] != 'Off'
        ? data['fieldValue']
        : 'Yes';

    final exportValues =
        _decodeFormValue(normalAppearance.getKeys().toList()) as List<String>;
    if (exportValues.isEmpty) {
      exportValues.addAll(<String>['Off', '$yes']);
    } else if (exportValues.length == 1) {
      if (exportValues[0] == 'Off') {
        exportValues.add('$yes');
      } else {
        exportValues.insert(0, 'Off');
      }
    } else if (exportValues.contains(yes)) {
      exportValues
        ..clear()
        ..addAll(<String>['Off', '$yes']);
    } else {
      final otherYes = exportValues.firstWhere((v) => v != 'Off');
      exportValues
        ..clear()
        ..addAll(<String>['Off', otherYes]);
    }

    // Don't use a "V" entry pointing to a non-existent appearance state,
    // see e.g. bug1720411.pdf where it's an *empty* Name-instance.
    if (!exportValues.contains(data['fieldValue'])) {
      data['fieldValue'] = 'Off';
    }

    data['exportValue'] = exportValues[1];

    final checked = normalAppearance.get(exportValues[1]);
    checkedAppearance = checked is BaseStream ? checked : null;
    final unchecked = normalAppearance.get('Off');
    uncheckedAppearance = unchecked is BaseStream ? unchecked : null;

    if (checkedAppearance != null) {
      _streams.add(checkedAppearance!);
    } else {
      _getDefaultCheckedAppearance(params, 'check');
    }
    if (uncheckedAppearance != null) {
      _streams.add(uncheckedAppearance!);
    }
    _fallbackFontDict = fallbackFontDict;
    if (data['defaultFieldValue'] == null) {
      data['defaultFieldValue'] = 'Off';
    }
  }

  void _processRadioButton(AnnotationParams params) {
    data['buttonValue'] = null;

    // The parent field's `V` entry holds a `Name` object with the appearance
    // state of whichever child field is currently in the "on" state.
    final fieldParent = params.dict.get('Parent');
    if (fieldParent is Dict) {
      parent = params.dict.getRaw('Parent');
      final fieldParentValue = fieldParent.get('V');
      if (fieldParentValue is Name) {
        data['fieldValue'] = _decodeFormValue(fieldParentValue);
      }
    }

    // The button's value corresponds to its appearance state.
    final appearanceStates = params.dict.get('AP');
    if (appearanceStates is! Dict) {
      return;
    }
    final normalAppearance = appearanceStates.get('N');
    if (normalAppearance is! Dict) {
      return;
    }
    for (final key in normalAppearance.getKeys()) {
      if (key != 'Off') {
        data['buttonValue'] = _decodeFormValue(key);
        break;
      }
    }

    final buttonValue = data['buttonValue'] as String?;
    final checked =
        buttonValue != null ? normalAppearance.get(buttonValue) : null;
    checkedAppearance = checked is BaseStream ? checked : null;
    final unchecked = normalAppearance.get('Off');
    uncheckedAppearance = unchecked is BaseStream ? unchecked : null;

    if (checkedAppearance != null) {
      _streams.add(checkedAppearance!);
    } else {
      _getDefaultCheckedAppearance(params, 'disc');
    }
    if (uncheckedAppearance != null) {
      _streams.add(uncheckedAppearance!);
    }
    _fallbackFontDict = fallbackFontDict;
    if (data['defaultFieldValue'] == null) {
      data['defaultFieldValue'] = 'Off';
    }
  }

  void _processPushButton(AnnotationParams params) {
    final dict = params.dict;
    final annotationGlobals = params.annotationGlobals;

    if (!dict.has('A') &&
        !dict.has('AA') &&
        !_truthy(data['alternativeText'])) {
      warn('Push buttons without action dictionaries are not supported');
      return;
    }

    data['isTooltipOnly'] = !dict.has('A') && !dict.has('AA');

    Catalog.parseDestDictionary(
      destDict: dict,
      resultObj: data,
      docBaseUrl: annotationGlobals.baseUrl,
      docAttachments: annotationGlobals.attachments,
    );
  }

  @override
  Map<String, dynamic>? getFieldObject() {
    var type = 'button';
    Object? exportValues;
    if (data['checkBox'] == true) {
      type = 'checkbox';
      exportValues = data['exportValue'];
    } else if (data['radioButton'] == true) {
      type = 'radiobutton';
      exportValues = data['buttonValue'];
    }
    final fieldValue = data['fieldValue'];
    return <String, dynamic>{
      'id': data['id'],
      'value': _truthy(fieldValue) ? fieldValue : 'Off',
      'defaultValue': data['defaultFieldValue'],
      'exportValues': exportValues,
      'editable': data['readOnly'] != true,
      'name': data['fieldName'],
      'rect': data['rect'],
      'hidden': data['hidden'],
      'actions': data['actions'],
      'page': data['pageIndex'],
      'strokeColor': data['borderColor'],
      'fillColor': data['backgroundColor'],
      'rotation': rotation,
      'type': type,
    };
  }

  late final Dict fallbackFontDict = () {
    final dict = Dict();
    dict.setIfName('BaseFont', 'ZapfDingbats');
    dict.setIfName('Type', 'FallbackType');
    dict.setIfName('Subtype', 'FallbackType');
    dict.setIfName('Encoding', 'ZapfDingbatsEncoding');
    return dict;
  }();
}

class ChoiceWidgetAnnotation extends WidgetAnnotation {
  ChoiceWidgetAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;
    final xref = params.xref;

    final indices = dict.getArray('I');
    this.indices = indices is List ? indices : null;
    hasIndices = indices is List && indices.isNotEmpty;

    // Determine the options. The options array may consist of strings or
    // arrays. If the array consists of arrays, then the first element of
    // each array is the export value and the second element of each array is
    // the display value. If the array consists of strings, then these
    // represent both the export and display value. In this case, we convert
    // it to an array of arrays as well for convenience in the display layer.
    // Note that the specification does not state that the `Opt` field is
    // inheritable, but in practice PDF generators do make annotations
    // inherit the options from a parent annotation (issue 8094).
    var options = <Map<String, dynamic>>[];
    data['options'] = options;

    final opt = getInheritableProperty(dict: dict, key: 'Opt');
    if (opt is List) {
      for (var i = 0, ii = opt.length; i < ii; i++) {
        final option = xref.fetchIfRef(opt[i]);
        final isOptionArray = option is List;

        options.add(<String, dynamic>{
          'exportValue': _decodeFormValue(
            isOptionArray ? xref.fetchIfRef(option[0]) : option,
          ),
          'displayValue': _decodeFormValue(
            isOptionArray ? xref.fetchIfRef(option[1]) : option,
          ),
        });
      }
    }

    if (!hasIndices) {
      // The field value can be `null` if no item is selected, a string if one
      // item is selected or an array of strings if multiple items are selected.
      // For consistency in the API and convenience in the display layer, we
      // always make the field value an array with zero, one or multiple items.
      final fieldValue = data['fieldValue'];
      if (fieldValue is String) {
        data['fieldValue'] = <String>[fieldValue];
      } else if (!_truthy(fieldValue)) {
        data['fieldValue'] = <String>[];
      }
    } else {
      // The specs say that we should have an indices array only with
      // multiselectable Choice and the "V" entry should have the
      // precedence, but Acrobat itself is using it whatever the
      // the "V" entry is (see bug 1770750).
      final fieldValue = <Object?>[];
      data['fieldValue'] = fieldValue;
      final ii = options.length;
      for (final i in this.indices!) {
        final index = _toInteger(i);
        if (index != null && index >= 0 && index < ii) {
          fieldValue.add(options[index]['exportValue']);
        }
      }
    }

    // It's a workaround for the issue #19083.
    // Normally a choice widget is a mix of a text field and a listbox,
    // So in the case where the V entry isn't an option we should just set it
    // as the text field value.
    final fieldValue = data['fieldValue'] as List;
    if (options.isEmpty && fieldValue.isNotEmpty) {
      // If there are no options, then the field value is the only option.
      options = fieldValue
          .map(
            (value) => <String, dynamic>{
              'exportValue': value,
              'displayValue': value,
            },
          )
          .toList();
      data['options'] = options;
    }

    // Process field flags for the display layer.
    data['combo'] = hasFieldFlag(AnnotationFieldFlag.combo);
    data['multiSelect'] = hasFieldFlag(AnnotationFieldFlag.multiSelect);
    _hasText = true;
  }

  List<dynamic>? indices;
  bool hasIndices = false;

  List<Map<String, dynamic>> get _options =>
      (data['options'] as List).cast<Map<String, dynamic>>();

  @override
  Map<String, dynamic>? getFieldObject() {
    final type = data['combo'] == true ? 'combobox' : 'listbox';
    final fieldValue = data['fieldValue'] as List;
    final value = fieldValue.isNotEmpty ? fieldValue[0] : null;
    return <String, dynamic>{
      'id': data['id'],
      'value': value,
      'defaultValue': data['defaultFieldValue'],
      'editable': data['readOnly'] != true,
      'name': data['fieldName'],
      'rect': data['rect'],
      'numItems': fieldValue.length,
      'multipleSelection': data['multiSelect'],
      'hidden': data['hidden'],
      'actions': data['actions'],
      'items': data['options'],
      'page': data['pageIndex'],
      'strokeColor': data['borderColor'],
      'fillColor': data['backgroundColor'],
      'rotation': rotation,
      'type': type,
    };
  }

  @override
  void amendSavedDict(AnnotationStorageMap? annotationStorage, Dict dict) {
    if (!hasIndices) {
      return;
    }
    final value = _storageEntry(annotationStorage, data['id'])?['value'];
    final values = value is List ? value : <Object?>[value];
    final indices = <int>[];
    final options = _options;
    for (var i = 0, j = 0, ii = options.length; i < ii; i++) {
      if (j < values.length && options[i]['exportValue'] == values[j]) {
        indices.add(i);
        j += 1;
      }
    }
    dict.set('I', indices);
  }

  @override
  Future<WidgetAppearance?> getAppearance(
    PartialEvaluator evaluator,
    Object? task,
    int intent,
    AnnotationStorageMap? annotationStorage,
  ) async {
    if (data['combo'] == true) {
      return super.getAppearance(evaluator, task, intent, annotationStorage);
    }

    Object? exportedValue;
    int? rotation;
    final storageEntry = _storageEntry(annotationStorage, data['id']);
    if (storageEntry != null) {
      rotation = _toInteger(storageEntry['rotation']);
      exportedValue = storageEntry['value'];
    }

    if (rotation == null && exportedValue == null && !_needAppearances) {
      // The annotation hasn't been rendered so use the appearance
      return null;
    }

    List exportedValues;
    if (exportedValue == null) {
      exportedValues = data['fieldValue'] as List;
    } else if (exportedValue is! List) {
      exportedValues = <Object?>[exportedValue];
    } else {
      exportedValues = exportedValue;
    }

    const defaultPadding = 1;
    const defaultHPadding = 2;
    num totalWidth = width;
    num totalHeight = height;

    if (rotation == 90 || rotation == 270) {
      (totalWidth, totalHeight) = (totalHeight, totalWidth);
    }

    final options = _options;
    final lineCount = options.length;
    final valueIndices = <int>[];
    for (var i = 0; i < lineCount; i++) {
      final exportValue = options[i]['exportValue'];
      if (exportedValues.contains(exportValue)) {
        valueIndices.add(i);
      }
    }

    if (_defaultAppearance.isEmpty) {
      // The DA is required and must be a string.
      // If there is no font named Helvetica in the resource dictionary,
      // the evaluator will fall back to a default font.
      // Doing so prevents exceptions and allows saving/printing
      // the file as expected.
      _setDefaultAppearanceData(
        parseDefaultAppearance(_defaultAppearance = '/Helvetica 0 Tf 0 g'),
      );
    }

    final font = await WidgetAnnotation._getFontData(
      evaluator,
      task,
      _defaultAppearanceData!,
      _fieldResources.mergedResources,
    );

    String defaultAppearance;
    num fontSize = _defaultAppearanceData!.fontSize;
    if (fontSize == 0) {
      final lineHeight = (totalHeight - defaultPadding) / lineCount;
      var lineWidth = -1.0;
      String? value;
      for (final option in options) {
        final displayValue = option['displayValue'] as String? ?? '';
        final width = _getTextWidth(displayValue, font);
        if (width > lineWidth) {
          lineWidth = width;
          value = displayValue;
        }
      }

      (defaultAppearance, fontSize, _) = _computeFontSize(
        lineHeight,
        totalWidth - 2 * defaultHPadding,
        value ?? '',
        font,
        -1,
      );
    } else {
      defaultAppearance = _defaultAppearance;
    }

    final lineHeight = fontSize * lineFactor;
    final vPadding = (lineHeight - fontSize) / 2;
    final numberOfVisibleLines = (totalHeight / lineHeight).floor();

    var firstIndex = 0;
    if (valueIndices.isNotEmpty) {
      final minIndex = valueIndices.reduce(math.min);
      final maxIndex = valueIndices.reduce(math.max);

      firstIndex = math.max(0, maxIndex - numberOfVisibleLines + 1);
      if (firstIndex > minIndex) {
        firstIndex = minIndex;
      }
    }
    final end = math.min(firstIndex + numberOfVisibleLines + 1, lineCount);

    final buf = <String>[
      '/Tx BMC q',
      '1 1 ${_js(totalWidth)} ${_js(totalHeight)} re W n',
    ];

    if (valueIndices.isNotEmpty) {
      // This value has been copied/pasted from annotation-choice-widget.pdf.
      // It corresponds to rgb(153, 193, 218).
      buf.add('0.600006 0.756866 0.854904 rg');

      // Highlight the lines in filling a blue rectangle at the selected
      // positions.
      for (final index in valueIndices) {
        if (firstIndex <= index && index < end) {
          buf.add(
            '1 ${_js(totalHeight - (index - firstIndex + 1) * lineHeight)} '
            '${_js(totalWidth)} ${_js(lineHeight)} re f',
          );
        }
      }
    }
    buf.addAll(<String>[
      'BT',
      defaultAppearance,
      '1 0 0 1 0 ${_js(totalHeight)} Tm',
    ]);

    final prevInfo = _ShiftInfo();
    for (var i = firstIndex; i < end; i++) {
      final displayValue = options[i]['displayValue'] as String? ?? '';
      final vpadding = i == firstIndex ? vPadding : 0;
      buf.add(
        _renderText(
          displayValue,
          font,
          fontSize,
          totalWidth,
          0,
          prevInfo,
          defaultHPadding,
          -lineHeight + vpadding,
        ),
      );
    }

    buf.add('ET Q EMC');

    return WidgetAppearance(buf.join('\n'));
  }
}

class SignatureWidgetAnnotation extends WidgetAnnotation {
  SignatureWidgetAnnotation(AnnotationParams params) : super(params) {
    // Unset the fieldValue since it's (most likely) a `Dict` which is
    // non-serializable and will thus cause errors when sending annotations
    // to the main-thread (issue 10347).
    data['fieldValue'] = null;
    data['hasOwnCanvas'] = data['noRotate'];
    data['noHTML'] = data['hasOwnCanvas'] != true;
  }

  @override
  Map<String, dynamic>? getFieldObject() {
    return <String, dynamic>{
      'id': data['id'],
      'value': null,
      'page': data['pageIndex'],
      'type': 'signature',
    };
  }
}
