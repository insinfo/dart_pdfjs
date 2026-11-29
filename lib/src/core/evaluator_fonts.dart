// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

part of 'evaluator.dart';

// Font loading and translation: the font-related methods of the upstream
// `PartialEvaluator` (`loadFont`, `preEvaluateFont`, `translateFont`,
// `extractDataStructures`, `extractWidths`, ...).

/// The result of [PartialEvaluatorFonts.preEvaluateFont].
class PreEvaluatedFont {
  PreEvaluatedFont({
    required this.descriptor,
    required this.dict,
    required this.baseDict,
    required this.composite,
    required this.type,
    required this.firstChar,
    required this.lastChar,
    required this.toUnicode,
    required this.hash,
  });

  Dict? descriptor;
  Dict dict;
  Dict baseDict;
  bool composite;
  final String type;
  final int firstChar;
  final int lastChar;
  final dynamic toUnicode;
  final String hash;
  Map<String, dynamic>? cssFontInfo;
}

/// The metrics returned by [PartialEvaluatorFonts.getBaseFontMetrics].
class BaseFontMetrics {
  const BaseFontMetrics({
    required this.defaultWidth,
    required this.monospace,
    required this.widths,
  });

  final num defaultWidth;
  final bool monospace;

  /// Glyph name to width.
  final Map<String, num> widths;
}

class _FontAlias {
  _FontAlias(this.fontID);

  final String fontID;
  Ref? aliasRef;
}

// Properties that upstream attaches directly to the (shared) font `Dict`s.
final Expando<String> _fontDictLoadedName = Expando<String>('loadedName');
final Expando<String> _fontDictCacheKey = Expando<String>('cacheKey');
final Expando<Map<String, _FontAlias>> _descriptorFontAliases =
    Expando<Map<String, _FontAlias>>('fontAliases');

String? getStandardFontName(String name) {
  final fontName = normalizeFontName(name);
  final stdFontMap = getStdFontMap();
  return stdFontMap[fontName];
}

bool isKnownFontName(String name) {
  final fontName = normalizeFontName(name);
  return getStdFontMap()[fontName] != null ||
      getNonStdFontMap()[fontName] != null ||
      getSerifFonts()[fontName] != null ||
      getSymbolsFonts()[fontName] != null;
}

extension PartialEvaluatorFonts on PartialEvaluator {
  Future<Uint8List> _fetchBinaryData(String url) async {
    final fetcher = PartialEvaluator.binaryDataFetcher;
    if (fetcher == null) {
      throw FormatError(
        'Unable to fetch "$url": no binary data fetcher is configured.',
      );
    }
    return fetcher(url);
  }

  Future<Map<String, dynamic>> fetchBuiltInCMap(String name) async {
    final cachedData = builtInCMapCache[name];
    if (cachedData is Map<String, dynamic>) {
      return cachedData;
    }
    Map<String, dynamic> data;

    if (options['useWorkerFetch'] == true) {
      // Only compressed CMaps are (currently) supported here.
      data = <String, dynamic>{
        'cMapData': await _fetchBinaryData('${options['cMapUrl']}$name.bcmap'),
        'isCompressed': true,
      };
    } else {
      if (handler == null) {
        throw FormatError('Unable to fetch the "$name" CMap without handler.');
      }
      // Get the data on the main-thread instead.
      final cMapPacked = options['cMapPacked'] == true;
      data = <String, dynamic>{
        'cMapData': await handler.sendWithPromise('FetchBinaryData', {
          'kind': 'cMapUrl',
          'filename': '$name${cMapPacked ? '.bcmap' : ''}',
        }),
        'isCompressed': cMapPacked,
      };
    }
    // Cache the CMap data, to avoid fetching it repeatedly.
    builtInCMapCache[name] = data;

    return data;
  }

  Future<Stream?> fetchStandardFontData(String name) async {
    final cachedData = standardFontDataCache[name];
    if (cachedData is Uint8List) {
      return Stream(cachedData);
    }

    // The symbol fonts are not consistent across platforms, always load the
    // standard font data for them.
    if (options['useSystemFonts'] == true &&
        name != 'Symbol' &&
        name != 'ZapfDingbats') {
      return null;
    }

    final standardFontNameToFileName = getFontNameToFileMap(),
        filename = standardFontNameToFileName[name];
    Uint8List data;

    try {
      if (options['useWorkerFetch'] == true) {
        data = await _fetchBinaryData(
          '${options['standardFontDataUrl']}$filename',
        );
      } else {
        if (handler == null) {
          throw FormatError('Unable to fetch "$filename" without handler.');
        }
        // Get the data on the main-thread instead.
        final result = await handler.sendWithPromise('FetchBinaryData', {
          'kind': 'standardFontDataUrl',
          'filename': filename,
        });
        data = result is Uint8List
            ? result
            : Uint8List.fromList((result as List).cast<int>());
      }
    } catch (ex) {
      warn('$ex');
      return null;
    }
    // Cache the "raw" standard font data, to avoid fetching it repeatedly
    // (see e.g. issue 11399).
    standardFontDataCache[name] = data;

    return Stream(data);
  }

  /// `CMapFactory.create` for the given [encoding].
  ///
  /// Dart: when a predefined CMap cannot be fetched (no transport configured
  /// for the built-in CMaps), the two-byte character boundaries are retained
  /// through an Identity CMap instead of failing the entire font.
  Future<CMap> _createCMap(dynamic encoding) async {
    try {
      return await CMapFactory.create(
        encoding: encoding,
        fetchBuiltInCMap: fetchBuiltInCMap,
        useCMap: null,
      );
    } catch (ex) {
      if (ex is MissingDataException || encoding is! Name) {
        rethrow;
      }
      warn('Unable to load the "${encoding.name}" CMap: "$ex".');
      return IdentityCMap(encoding.name.endsWith('-V'), 2);
    }
  }

  Future<TranslatedFont> loadFont(
    String? fontName,
    dynamic font,
    Dict resources,
    dynamic task, [
    Dict? fallbackFontDict,
    Map<String, dynamic>? cssFontInfo,
  ]) {
    Future<TranslatedFont> errorFont() async => TranslatedFont(
          loadedName: 'g_font_error',
          font: ErrorFont('Font "$fontName" is not available.'),
          dict: font is Dict ? font : null,
        );

    Ref? fontRef;
    if (font != null) {
      // Loading by ref.
      if (font is Ref) {
        fontRef = font;
      }
    } else {
      // Loading by name.
      final fontRes = resources.get('Font');
      if (fontRes is Dict && fontName != null) {
        final raw = fontRes.getRaw(fontName);
        if (raw is Ref) {
          fontRef = raw;
        } else {
          font = raw;
        }
      }
    }
    if (fontRef != null) {
      if (type3FontRefs?.has(fontRef) ?? false) {
        return errorFont();
      }

      if (fontCache.has(fontRef)) {
        return fontCache.get(fontRef) as Future<TranslatedFont>;
      }

      try {
        font = xref.fetchIfRef(fontRef);
      } catch (ex) {
        if (ex is MissingDataException) {
          rethrow;
        }
        warn('loadFont - lookup failed: "$ex".');
      }
    }

    if (font is! Dict) {
      if (!_ignoreErrors && !parsingType3Font) {
        warn('Font "$fontName" is not available.');
        return errorFont();
      }
      warn(
        'Font "$fontName" is not available -- attempting to fallback to a '
        'default font.',
      );

      // Falling back to a default font to avoid completely broken rendering,
      // but note that there're no guarantees that things will look "correct".
      font = fallbackFontDict ?? PartialEvaluator.fallbackFontDict;
    }
    final Dict fontDict = font;

    // We are holding `font.cacheKey` references only for `fontRef`s that
    // are not actually `Ref`s, but rather `Dict`s. See explanation below.
    final existingCacheKey = _fontDictCacheKey[fontDict];
    if (existingCacheKey != null && fontCache.has(existingCacheKey)) {
      return fontCache.get(existingCacheKey) as Future<TranslatedFont>;
    }

    final completer = Completer<TranslatedFont>();

    PreEvaluatedFont preEvaluatedFont;
    try {
      preEvaluatedFont = preEvaluateFont(fontDict);
      preEvaluatedFont.cssFontInfo = cssFontInfo;
    } catch (reason) {
      if (reason is MissingDataException) {
        rethrow;
      }
      warn('loadFont - preEvaluateFont failed: "$reason".');
      return errorFont();
    }
    final descriptor = preEvaluatedFont.descriptor;
    final hash = preEvaluatedFont.hash;

    final fontRefIsRef = fontRef != null;
    String fontID;

    if (hash.isNotEmpty && descriptor != null) {
      final fontAliases =
          _descriptorFontAliases[descriptor] ??= <String, _FontAlias>{};

      final alias = fontAliases[hash];
      if (alias != null) {
        final aliasFontRef = alias.aliasRef;
        if (fontRefIsRef &&
            aliasFontRef != null &&
            fontCache.has(aliasFontRef)) {
          fontCache.putAlias(fontRef, aliasFontRef);
          return fontCache.get(fontRef) as Future<TranslatedFont>;
        }
      } else {
        fontAliases[hash] = _FontAlias(idFactory.createFontId());
      }

      if (fontRefIsRef) {
        fontAliases[hash]!.aliasRef = fontRef;
      }
      fontID = fontAliases[hash]!.fontID;
    } else {
      fontID = idFactory.createFontId();
    }
    assert(fontID.startsWith('f'), 'The "fontID" must be (correctly) defined.');

    // Workaround for bad PDF generators that reference fonts incorrectly,
    // where `fontRef` is a `Dict` rather than a `Ref` (fixes bug946506.pdf).
    // In this case we cannot put the font into `this.fontCache` (which is
    // a `RefSetCache`), since it's not possible to use a `Dict` as a key.
    //
    // However, if we don't cache the font it's not possible to remove it
    // when `cleanup` is triggered from the API, which causes issues on
    // subsequent rendering operations (see issue7403.pdf) and would force us
    // to unnecessarily load the same fonts over and over.
    //
    // Instead, we cheat a bit by using a modified `fontID` as a key in
    // `this.fontCache`, to allow the font to be cached.
    // NOTE: This works because `RefSetCache` calls `toString()` on provided
    //       keys. Also, since `fontRef` is used when getting cached fonts,
    //       we'll not accidentally match fonts cached with the `fontID`.
    if (fontRefIsRef) {
      fontCache.put(fontRef, completer.future);
    } else {
      final cacheKey = 'cacheKey_$fontID';
      _fontDictCacheKey[fontDict] = cacheKey;
      fontCache.put(cacheKey, completer.future);
    }

    // Keep track of each font we translated so the caller can
    // load them asynchronously before calling display on a page.
    final loadedName = '${idFactory.getDocId()}_$fontID';
    _fontDictLoadedName[fontDict] = loadedName;

    () async {
      try {
        final translatedFont = await translateFont(preEvaluatedFont);
        final translated = TranslatedFont(
          loadedName: loadedName,
          font: translatedFont,
          dict: fontDict,
        );

        if (translatedFont.isType3Font) {
          try {
            await translated.loadType3Data(this, resources, task);
          } catch (reason) {
            throw FormatError('Type3 font load error: $reason');
          }
        }
        completer.complete(translated);
      } catch (reason) {
        // TODO reject?
        warn('loadFont - translateFont failed: "$reason".');

        completer.complete(
          TranslatedFont(
            loadedName: loadedName,
            font: ErrorFont(reason is FormatError ? reason.message : '$reason'),
            dict: fontDict,
          ),
        );
      }
    }();
    return completer.future;
  }

  PreEvaluatedFont preEvaluateFont(Dict dict) {
    final baseDict = dict;
    var type = dict.get('Subtype');
    if (type is! Name) {
      throw FormatError('invalid font Subtype');
    }

    var composite = false;
    MurmurHash3_64? hash;
    if (type.name == 'Type0') {
      // If font is a composite
      //  - get the descendant font
      //  - set the type according to the descendant font
      //  - get the FontDescriptor from the descendant font
      final df = dict.get('DescendantFonts');
      if (df == null) {
        throw FormatError('Descendant fonts are not specified');
      }
      final descendant = df is List ? xref.fetchIfRef(df[0]) : df;

      if (descendant is! Dict) {
        throw FormatError('Descendant font is not a dictionary.');
      }
      dict = descendant;
      type = dict.get('Subtype');
      if (type is! Name) {
        throw FormatError('invalid font Subtype');
      }
      composite = true;
    }

    final firstCharValue = dict.get('FirstChar');
    final firstChar = firstCharValue is int ? firstCharValue : 0;
    final lastCharValue = dict.get('LastChar');
    final lastChar =
        lastCharValue is int ? lastCharValue : (composite ? 0xffff : 0xff);
    final descriptorValue = dict.get('FontDescriptor');
    final descriptor = descriptorValue is Dict ? descriptorValue : null;
    final toUnicode = dict.get('ToUnicode') ?? baseDict.get('ToUnicode');

    if (descriptor != null) {
      hash = MurmurHash3_64();

      final encoding = baseDict.getRaw('Encoding');
      if (encoding is Name) {
        hash.update(encoding.name);
      } else if (encoding is Ref) {
        hash.update(encoding.toString());
      } else if (encoding is Dict) {
        for (final entry in encoding.getRawValues()) {
          if (entry is Name) {
            hash.update(entry.name);
          } else if (entry is Ref) {
            hash.update(entry.toString());
          } else if (entry is List) {
            // 'Differences' array (fixes bug1157493.pdf).
            final diffBuf = <String>[];
            for (final diffEntry in entry) {
              if (diffEntry is Name) {
                diffBuf.add(diffEntry.name);
              } else if (diffEntry is num || diffEntry is Ref) {
                diffBuf.add(_jsNumberString(diffEntry));
              } else {
                diffBuf.add('');
              }
            }
            hash.update(diffBuf.join(','));
          }
        }
      }

      hash.update('$firstChar-$lastChar'); // Fixes issue10665_reduced.pdf

      if (toUnicode is BaseStream) {
        final bytes = toUnicode.getBytes();
        toUnicode.reset();
        hash.update(bytes);
      } else if (toUnicode is Name) {
        hash.update(toUnicode.name);
      }

      final widths = dict.get('Widths') ?? baseDict.get('Widths');
      if (widths is List) {
        final widthsBuf = <String>[];
        for (final entry in widths) {
          if (entry is num || entry is Ref) {
            widthsBuf.add(_jsNumberString(entry));
          }
        }
        hash.update(widthsBuf.join(','));
      }

      if (composite) {
        hash.update('compositeFont');

        final compositeWidths = dict.get('W') ?? baseDict.get('W');
        if (compositeWidths is List) {
          final widthsBuf = <String>[];
          for (final entry in compositeWidths) {
            if (entry is num || entry is Ref) {
              widthsBuf.add(_jsNumberString(entry));
            } else if (entry is List) {
              final subWidthsBuf = <String>[];
              for (final element in entry) {
                if (element is num || element is Ref) {
                  subWidthsBuf.add(_jsNumberString(element));
                }
              }
              widthsBuf.add('[${subWidthsBuf.join(',')}]');
            }
          }
          hash.update(widthsBuf.join(','));
        }

        final cidToGidMap =
            dict.getRaw('CIDToGIDMap') ?? baseDict.getRaw('CIDToGIDMap');
        if (cidToGidMap is Name) {
          hash.update(cidToGidMap.name);
        } else if (cidToGidMap is Ref) {
          hash.update(cidToGidMap.toString());
        } else if (cidToGidMap is BaseStream) {
          final bytes = cidToGidMap.getBytes();
          cidToGidMap.reset();
          hash.update(bytes);
        }
      }

      if (type.name == 'Type3') {
        // Type3 fonts with the same metrics/encoding but different CharProcs
        // must not be aliased, since their glyphs may render completely
        // differently (e.g. one font uses SMask glyph programs, another uses
        // plain paths, see issue 19634).
        final charProcs = baseDict.get('CharProcs');
        if (charProcs is Dict) {
          for (final entry in charProcs.getRawEntries()) {
            hash.update(
              entry.value is Ref
                  ? '${entry.key}\u0000${entry.value}'
                  : entry.key,
            );
          }
        }
      }
    }

    return PreEvaluatedFont(
      descriptor: descriptor,
      dict: dict,
      baseDict: baseDict,
      composite: composite,
      type: type.name,
      firstChar: firstChar,
      lastChar: lastChar,
      toUnicode: toUnicode,
      hash: hash != null ? hash.hexdigest() : '',
    );
  }

  Future<Font> translateFont(PreEvaluatedFont preEvaluated) async {
    var descriptor = preEvaluated.descriptor;
    var dict = preEvaluated.dict;
    var baseDict = preEvaluated.baseDict;
    var composite = preEvaluated.composite;
    final type = preEvaluated.type;
    final firstChar = preEvaluated.firstChar;
    final lastChar = preEvaluated.lastChar;
    final toUnicode = preEvaluated.toUnicode;
    final cssFontInfo = preEvaluated.cssFontInfo;

    final isType3Font = type == 'Type3';

    if (descriptor == null) {
      if (isType3Font) {
        // FontDescriptor is only required for Type3 fonts when the document
        // is a tagged pdf.
        descriptor = Dict.empty;
      } else {
        // Before PDF 1.5 if the font was one of the base 14 fonts, having a
        // FontDescriptor was not required.
        // This case is here for compatibility.
        final baseFontNameValue = dict.get('BaseFont');
        if (baseFontNameValue is! Name) {
          throw FormatError('Base font is not specified');
        }

        // Using base font name as a font name.
        final baseFontName = normalizeFontName(baseFontNameValue.name);
        final metrics = getBaseFontMetrics(baseFontName);

        // Simulating descriptor flags attribute
        final fontNameWoStyle = baseFontName.split('-').first;
        final flags = (isSerifFont(fontNameWoStyle) ? FontFlags.Serif : 0) |
            (metrics.monospace ? FontFlags.FixedPitch : 0) |
            (getSymbolsFonts()[fontNameWoStyle] == true
                ? FontFlags.Symbolic
                : FontFlags.Nonsymbolic);

        final properties = <String, dynamic>{
          'type': type,
          'name': baseFontName,
          'loadedName': _fontDictLoadedName[baseDict],
          'systemFontInfo': null,
          'widths': metrics.widths,
          'defaultWidth': metrics.defaultWidth,
          'isSimulatedFlags': true,
          'flags': flags,
          'firstChar': firstChar,
          'lastChar': lastChar,
          'toUnicode': toUnicode,
          'xHeight': 0,
          'capHeight': 0,
          'italicAngle': 0,
          'isType3Font': isType3Font,
        };
        final widths = dict.get('Widths');

        final standardFontName = getStandardFontName(baseFontName);
        Stream? file;
        if (standardFontName != null) {
          file = await fetchStandardFontData(standardFontName);
          properties['isInternalFont'] = file != null;
        }
        if (properties['isInternalFont'] != true &&
            options['useSystemFonts'] == true) {
          properties['systemFontInfo'] = getFontSubstitution(
            systemFontCache,
            idFactory,
            options['standardFontDataUrl'] as String?,
            baseFontName,
            standardFontName,
            type,
          );
        }

        final newProperties = await extractDataStructures(dict, properties);
        if (widths is List) {
          final glyphWidths = <int, num>{};
          var j = firstChar;
          for (final w in widths) {
            final width = _fetchIfRef(w);
            if (width is num) {
              glyphWidths[j] = width;
            }
            j++;
          }
          newProperties['widths'] = glyphWidths;
        } else {
          newProperties['widths'] =
              buildCharCodeToWidth(metrics.widths, newProperties);
        }
        return Font(baseFontName, file, newProperties, options);
      }
    }

    // According to the spec if 'FontDescriptor' is declared, 'FirstChar',
    // 'LastChar' and 'Widths' should exist too, but some PDF encoders seem
    // to ignore this rule when a variant of a standard font is used.
    // TODO Fill the width array depending on which of the base font this is
    // a variant.

    var fontName = descriptor.get('FontName');
    var baseFont = dict.get('BaseFont');
    // Some bad PDFs have a string as the font name.
    if (fontName is String) {
      fontName = Name.get(fontName);
    }
    if (baseFont is String) {
      baseFont = Name.get(baseFont);
    }

    final fontNameStr = fontName is Name ? fontName.name : null;
    final baseFontStr = baseFont is Name ? baseFont.name : null;
    if (isType3Font) {
      if (fontNameStr == null) {
        // Since the /FontDescriptor is optional in Type3 fonts, ensure that we
        // always have a "valid" /FontName (fixes issue19954.pdf).
        fontName = Name.get(type);
      }
    } else if (fontNameStr != baseFontStr) {
      info(
        'The FontDescriptor\'s FontName is "$fontNameStr" but '
        'should be the same as the Font\'s BaseFont "$baseFontStr".',
      );
      // - Workaround for cases where e.g. fontNameStr = 'Arial' and
      //   baseFontStr = 'Arial,Bold' (needed when no font file is embedded).
      //
      // - Workaround for cases where e.g. fontNameStr = 'wg09np' and
      //   baseFontStr = 'Wingdings-Regular' (fixes issue7454.pdf).
      if (fontNameStr != null &&
          baseFontStr != null &&
          (baseFontStr.startsWith(fontNameStr) ||
              (!isKnownFontName(fontNameStr) &&
                  isKnownFontName(baseFontStr)))) {
        fontName = null;
      }
      fontName ??= baseFont;
    }

    if (fontName is! Name) {
      throw FormatError('invalid font name');
    }

    BaseStream? fontFile;
    String? subtype;
    dynamic length1, length2, length3;
    try {
      final fontFileValue =
          descriptor.get('FontFile', 'FontFile2', 'FontFile3');

      if (fontFileValue != null) {
        if (fontFileValue is! BaseStream) {
          throw FormatError('FontFile should be a stream');
        } else {
          fontFile = fontFileValue;
          if (fontFile.isAsync) {
            final bytes = await fontFile.asyncGetBytes();
            fontFile = Stream(bytes, 0, bytes.length, fontFile.dict);
          }
          if (fontFile.isEmpty) {
            throw FormatError('FontFile is empty');
          }
        }
      }
    } catch (ex) {
      if (!_ignoreErrors || ex is MissingDataException) {
        rethrow;
      }
      warn('translateFont - fetching "${fontName.name}" font file: "$ex".');
      fontFile = null;
    }
    var isInternalFont = false;
    List<double>? glyphScaleFactors;
    FontSubstitutionInfo? systemFontInfo;
    if (fontFile != null) {
      final fontFileDict = fontFile.dict;
      if (fontFileDict != null) {
        final subtypeEntry = fontFileDict.get('Subtype');
        if (subtypeEntry is Name) {
          subtype = subtypeEntry.name;
        }
        length1 = fontFileDict.get('Length1');
        length2 = fontFileDict.get('Length2');
        length3 = fontFileDict.get('Length3');
      }
    } else if (cssFontInfo != null) {
      // We've a missing XFA font.
      final standardFontName = getXfaFontName(fontName.name);
      if (standardFontName != null) {
        cssFontInfo['fontFamily'] = '${cssFontInfo['fontFamily']}-PdfJS-XFA';
        cssFontInfo['metrics'] = standardFontName.metrics;
        glyphScaleFactors = standardFontName.factors;
        fontFile = await fetchStandardFontData(standardFontName.name);
        isInternalFont = fontFile != null;

        // We're using a substitution font but for example widths (if any)
        // are related to the glyph positions in the font.
        // So we overwrite everything here to be sure that widths are
        // correct.
        baseDict = dict = getXfaFontDict(fontName.name);
        composite = true;
      }
    } else if (!isType3Font) {
      final standardFontName = getStandardFontName(fontName.name);
      if (standardFontName != null) {
        fontFile = await fetchStandardFontData(standardFontName);
        isInternalFont = fontFile != null;
      }
      if (!isInternalFont && options['useSystemFonts'] == true) {
        systemFontInfo = getFontSubstitution(
          systemFontCache,
          idFactory,
          options['standardFontDataUrl'] as String?,
          fontName.name,
          standardFontName,
          type,
        );
      }
    }

    final fontMatrix = _toDoubles(
      lookupMatrix(dict.getArray('FontMatrix'), fontIdentityMatrix) as List,
    );
    final bboxValue = lookupNormalRect(
      descriptor.getArray('FontBBox') ?? dict.getArray('FontBBox'),
      isType3Font ? const <num>[0, 0, 0, 0] : null,
    );
    final bbox = bboxValue is List ? _toDoubles(bboxValue) : null;
    final ascent = descriptor.get('Ascent');
    final descent = descriptor.get('Descent');
    final xHeight = descriptor.get('XHeight');
    final capHeight = descriptor.get('CapHeight');
    final flags = descriptor.get('Flags');
    final italicAngle = descriptor.get('ItalicAngle');

    final properties = <String, dynamic>{
      'type': type,
      'name': fontName.name,
      'subtype': subtype,
      'file': fontFile,
      'length1': length1,
      'length2': length2,
      'length3': length3,
      'isInternalFont': isInternalFont,
      'loadedName': _fontDictLoadedName[baseDict] ??
          _fontDictLoadedName[preEvaluated.baseDict],
      'composite': composite,
      'fixedPitch': false,
      'fontMatrix': fontMatrix,
      'firstChar': firstChar,
      'lastChar': lastChar,
      'toUnicode': toUnicode,
      'bbox': bbox,
      if (ascent is num) 'ascent': ascent,
      if (descent is num) 'descent': descent,
      'xHeight': xHeight is num ? xHeight : 0,
      'capHeight': capHeight is num ? capHeight : 0,
      'flags': flags is int ? flags : 0,
      'italicAngle': italicAngle is num ? italicAngle : 0,
      'isType3Font': isType3Font,
      'cssFontInfo': cssFontInfo,
      'scaleFactors': glyphScaleFactors,
      'systemFontInfo': systemFontInfo,
    };

    if (composite) {
      final cidEncoding = baseDict.get('Encoding');
      if (cidEncoding is Name) {
        properties['cidEncoding'] = cidEncoding.name;
      }
      final cMap = await _createCMap(cidEncoding);
      properties['cMap'] = cMap;
      properties['vertical'] = cMap.vertical;
    }

    final newProperties = await extractDataStructures(dict, properties);
    extractWidths(dict, descriptor, newProperties);

    return Font(fontName.name, fontFile, newProperties, options);
  }

  Future<Map<String, dynamic>> extractDataStructures(
    Dict dict,
    Map<String, dynamic> properties,
  ) async {
    Uint8List? cidToGidBytes;
    // 9.10.2
    final toUnicodePromise = readToUnicode(properties['toUnicode']);

    if (properties['composite'] == true) {
      // CIDSystemInfo helps to match CID to glyphs
      final cidSystemInfo = dict.get('CIDSystemInfo');
      if (cidSystemInfo is Dict && properties['cidSystemInfo'] == null) {
        final registry = cidSystemInfo.get('Registry');
        final ordering = cidSystemInfo.get('Ordering');
        properties['cidSystemInfo'] = <String, dynamic>{
          'registry': stringToPDFString(registry is String ? registry : ''),
          'ordering': stringToPDFString(ordering is String ? ordering : ''),
          'supplement': cidSystemInfo.get('Supplement'),
        };
      }

      try {
        final cidToGidMap = dict.get('CIDToGIDMap');
        if (cidToGidMap is BaseStream) {
          cidToGidBytes = cidToGidMap.getBytes();
        }
      } catch (ex) {
        if (!_ignoreErrors || ex is MissingDataException) {
          rethrow;
        }
        warn('extractDataStructures - ignoring CIDToGIDMap data: "$ex".');
      }
    }

    // Based on 9.6.6 of the spec the encoding can come from multiple places
    // and depends on the font type. The base encoding and differences are
    // read here, but the encoding that is actually used is chosen during
    // glyph mapping in the font.
    // TODO: Loading the built in encoding in the font would allow the
    // differences to be merged in here not require us to hold on to it.
    final differences = <int, String>{};
    String? baseEncodingName;
    if (dict.has('Encoding')) {
      final encoding = dict.get('Encoding');
      if (encoding is Dict) {
        final baseEncoding = encoding.get('BaseEncoding');
        baseEncodingName = baseEncoding is Name ? baseEncoding.name : null;
        // Load the differences between the base and original
        if (encoding.has('Differences')) {
          final diffEncoding = encoding.get('Differences');
          var index = 0;
          for (final entry in diffEncoding is List ? diffEncoding : const []) {
            final data = _fetchIfRef(entry);
            if (data is num) {
              index = data.toInt();
            } else if (data is Name) {
              differences[index++] = data.name;
            } else {
              throw FormatError("Invalid entry in 'Differences' array: $data");
            }
          }
        }
      } else if (encoding is Name) {
        baseEncodingName = encoding.name;
      } else {
        const msg = 'Encoding is not a Name nor a Dict';

        if (!_ignoreErrors) {
          throw FormatError(msg);
        }
        warn(msg);
      }
      // According to table 114 if the encoding is a named encoding it must be
      // one of these predefined encodings.
      if (baseEncodingName != 'MacRomanEncoding' &&
          baseEncodingName != 'MacExpertEncoding' &&
          baseEncodingName != 'WinAnsiEncoding') {
        baseEncodingName = null;
      }
    }

    final propertiesName = properties['name'] as String?;
    final nonEmptyFile = properties['file'] != null;
    final nonEmbeddedFont =
            !nonEmptyFile || properties['isInternalFont'] == true,
        isSymbolsFontName = getSymbolsFonts()[propertiesName] == true;
    // Ignore an incorrectly specified named encoding for non-embedded
    // symbol fonts (fixes issue16464.pdf).
    if (baseEncodingName != null && nonEmbeddedFont && isSymbolsFontName) {
      baseEncodingName = null;
    }

    // Ignore incorrectly specified WinAnsiEncoding for non-embedded CJK fonts
    // (fixes issue20489). Some chinese fonts often have WinAnsiEncoding in the
    // PDF even though they should use Identity-H or GB-EUC-H encoding.
    if (baseEncodingName == 'WinAnsiEncoding' &&
        nonEmbeddedFont &&
        propertiesName != null &&
        propertiesName.isNotEmpty &&
        propertiesName.codeUnitAt(0) >= 0xb7) {
      final fontName = propertiesName;
      // This list is built from some names from Pdfium and mupdf:
      //  - https://pdfium.googlesource.com/pdfium/+/master/core/fpdfapi/font/cpdf_font.cpp#41
      //  - https://fossies.org/linux/mupdf/source/pdf/pdf-font.c#l_820
      const chineseFontNames = <String>[
        '\xCB\xCE\xCC\xE5', // SimSun
        '\xBA\xDA\xCC\xE5', // SimHei
        '\xBF\xAC\xCC\xE5', // SimKai
        '\xB7\xC2\xCB\xCE', // SimFang
        '\xBF\xAC\xCC\xE5_GB2312', // SimKai
        '\xB7\xC2\xCB\xCE_GB2312', // SimFang
        '\xC1\xA5\xCA\xE9', // SimLi
        '\xD0\xC2\xCB\xCE', // SimSun
        '\xB7\xC2\xCB\xCE\xCC\xE5', // SimFang variant
        '\xD0\xA1\xB1\xEA\xCB\xCE', // XiaoBiaoSong
      ];

      // Check for common Chinese font names and their GBK-encoded equivalents
      // (which may appear as Latin-1 when incorrectly decoded).
      if (chineseFontNames.contains(fontName)) {
        baseEncodingName = null;
        properties['defaultEncoding'] = 'Adobe-GB1-UCS2';
        properties['composite'] = true;
        properties['cidEncoding'] = 'GBK-EUC-H';
        final cMap = await _createCMap(Name.get('GBK-EUC-H'));
        properties['cMap'] = cMap;
        properties['vertical'] = cMap.vertical;
        properties['cidSystemInfo'] = <String, dynamic>{
          'registry': 'Adobe',
          'ordering': 'GB1',
          'supplement': 0,
        };
      }
    }

    if (baseEncodingName != null) {
      properties['defaultEncoding'] = getEncoding(baseEncodingName);
    } else {
      var flags = properties['flags'] as int? ?? 0;
      var isSymbolicFont = (flags & FontFlags.Symbolic) != 0;
      final isNonsymbolicFont = (flags & FontFlags.Nonsymbolic) != 0;

      // The PDF specs state that the flags Symbolic and Nonsymbolic must be
      // mutually exclusive. However, some fonts are marked as both.
      // In that case we ignore the Symbolic flag when there is a Differences
      // entry (which indicates that the font is used as a non-symbolic
      // font).
      if (properties['type'] == 'TrueType' &&
          isSymbolicFont &&
          isNonsymbolicFont &&
          differences.isNotEmpty) {
        flags &= ~FontFlags.Symbolic;
        properties['flags'] = flags;
        isSymbolicFont = false;
      }

      // According to "Table 114" in section "9.6.6.1 General" (under
      // "9.6.6 Character Encoding") of the PDF specification, a Nonsymbolic
      // font should use the `StandardEncoding` if no encoding is specified.
      var encoding = standardEncoding;
      if (properties['type'] == 'TrueType' && !isNonsymbolicFont) {
        encoding = winAnsiEncoding;
      }
      // The Symbolic attribute can be misused for regular fonts
      // Heuristic: we have to check if the font is a standard one also
      if (isSymbolicFont || isSymbolsFontName) {
        encoding = macRomanEncoding;
        if (nonEmbeddedFont && propertiesName != null) {
          if (RegExp('Symbol', caseSensitive: false).hasMatch(propertiesName)) {
            encoding = symbolSetEncoding;
          } else if (RegExp('Dingbats', caseSensitive: false)
              .hasMatch(propertiesName)) {
            encoding = zapfDingbatsEncoding;
          } else if (RegExp('Wingdings', caseSensitive: false)
              .hasMatch(propertiesName)) {
            encoding = winAnsiEncoding;
          }
        }
      }
      properties['defaultEncoding'] = encoding;
    }

    properties['differences'] = differences;
    properties['baseEncodingName'] = baseEncodingName;
    properties['hasEncoding'] =
        baseEncodingName != null || differences.isNotEmpty;
    properties['dict'] = dict;

    properties['toUnicode'] = await toUnicodePromise;

    final builtToUnicode = await buildToUnicode(properties);
    properties['toUnicode'] = builtToUnicode;

    if (cidToGidBytes != null) {
      properties['cidToGidMap'] =
          readCidToGidMap(cidToGidBytes, builtToUnicode);
    }
    return properties;
  }

  Map<int, String> _simpleFontToUnicode(
    Map<String, dynamic> properties, [
    bool forceGlyphs = false,
  ]) {
    assert(properties['composite'] != true, 'Must be a simple font.');

    final toUnicode = <int, String>{};
    final defaultEncoding = properties['defaultEncoding'];
    final encoding = <int, String>{
      if (defaultEncoding is List)
        for (var i = 0; i < defaultEncoding.length; i++)
          i: '${defaultEncoding[i]}',
    };
    final baseEncodingName = properties['baseEncodingName'] as String?;
    // Merge in the differences array.
    final differences = properties['differences'] as Map<int, String>;
    for (final entry in differences.entries) {
      final glyphName = entry.value;
      if (glyphName == '.notdef') {
        // Skip .notdef to prevent rendering errors, e.g. boxes appearing
        // where there should be spaces (fixes issue5256.pdf).
        continue;
      }
      encoding[entry.key] = glyphName;
    }
    final glyphsUnicodeMap = getGlyphsUnicode();
    final charcodes = encoding.keys.toList()..sort();
    for (final charcode in charcodes) {
      // a) Map the character code to a character name.
      var glyphName = encoding[charcode]!;
      if (glyphName.isEmpty) {
        continue;
      }
      // b) Look up the character name in the Adobe Glyph List (see the
      //    Bibliography) to obtain the corresponding Unicode value.
      var unicode = glyphsUnicodeMap[glyphName];
      if (unicode != null) {
        toUnicode[charcode] = String.fromCharCode(unicode);
        continue;
      }
      // (undocumented) c) Few heuristics to recognize unknown glyphs
      // NOTE: Adobe Reader does not do this step, but OSX Preview does
      num code = 0;
      switch (glyphName[0]) {
        case 'G': // Gxx glyph
          if (glyphName.length == 3) {
            code = _parseIntJs(glyphName.substring(1), 16);
          }
          break;
        case 'g': // g00xx glyph
          if (glyphName.length == 5) {
            code = _parseIntJs(glyphName.substring(1), 16);
          }
          break;
        case 'C': // Cdd{d} glyph
        case 'c': // cdd{d} glyph
          if (glyphName.length >= 3 && glyphName.length <= 4) {
            final codeStr = glyphName.substring(1);

            if (forceGlyphs) {
              code = _parseIntJs(codeStr, 16);
              break;
            }
            // Normally the Cdd{d}/cdd{d} glyphName format will contain
            // regular, i.e. base 10, charCodes (see issue4550.pdf)...
            code = num.tryParse(codeStr) ?? double.nan;

            // ... however some PDF generators violate that assumption by
            // containing glyph, i.e. base 16, codes instead.
            // In that case we need to re-parse the *entire* encoding to
            // prevent broken text-selection (fixes issue9655_reduced.pdf).
            if (code.isNaN && !_parseIntJs(codeStr, 16).isNaN) {
              return _simpleFontToUnicode(properties, /* forceGlyphs */ true);
            }
          }
          break;
        case 'u': // 'uniXXXX'/'uXXXX{XX}' glyphs
          unicode = getUnicodeForGlyph(glyphName, glyphsUnicodeMap);
          if (unicode != -1) {
            code = unicode;
          }
          break;
        default:
          // Support (some) non-standard ligatures.
          switch (glyphName) {
            case 'f_h':
            case 'f_t':
            case 'T_h':
              toUnicode[charcode] = glyphName.replaceAll('_', '');
              continue;
          }
          break;
      }
      if (code > 0 && code <= 0x10ffff && code == code.truncate()) {
        final intCode = code.toInt();
        // If `baseEncodingName` is one the predefined encodings, and `code`
        // equals `charcode`, using the glyph defined in the baseEncoding
        // seems to yield a better `toUnicode` mapping (fixes issue 5070).
        if (baseEncodingName != null && intCode == charcode) {
          final baseEncoding = getEncoding(baseEncodingName);
          if (baseEncoding != null && charcode < baseEncoding.length) {
            glyphName = baseEncoding[charcode];
            if (glyphName.isNotEmpty) {
              final mapped = glyphsUnicodeMap[glyphName];
              toUnicode[charcode] = String.fromCharCode(mapped ?? 0);
              continue;
            }
          }
        }
        toUnicode[charcode] = String.fromCharCode(intCode);
      }
    }
    return toUnicode;
  }

  /// Builds a char code to unicode map based on section 9.10 of the spec.
  Future<BaseToUnicodeMap> buildToUnicode(
    Map<String, dynamic> properties,
  ) async {
    final toUnicode = properties['toUnicode'];
    properties['hasIncludedToUnicodeMap'] =
        toUnicode is BaseToUnicodeMap && toUnicode.length > 0;

    // Section 9.10.2 Mapping Character Codes to Unicode Values
    if (properties['hasIncludedToUnicodeMap'] == true) {
      // Some fonts contain incomplete ToUnicode data, causing issues with
      // text-extraction. For simple fonts, containing encoding information,
      // use a fallback ToUnicode map to improve this (fixes issue8229.pdf).
      if (properties['composite'] != true &&
          properties['hasEncoding'] == true) {
        properties['fallbackToUnicode'] = _simpleFontToUnicode(properties);
      }
      return toUnicode as BaseToUnicodeMap;
    }

    // According to the spec if the font is a simple font we should only map
    // to unicode if the base encoding is MacRoman, MacExpert, or WinAnsi or
    // the differences array only contains adobe standard or symbol set names,
    // in practice it seems better to always try to create a toUnicode map
    // based of the default encoding.
    if (properties['composite'] != true /* is simple font */) {
      return ToUnicodeMap(_simpleFontToUnicode(properties));
    }

    // If the font is a composite font that uses one of the predefined CMaps
    // listed in Table 118 (except Identity–H and Identity–V) or whose
    // descendant CIDFont uses the Adobe-GB1, Adobe-CNS1, Adobe-Japan1, or
    // Adobe-Korea1 character collection:
    final cMap = properties['cMap'] as CMap?;
    final cidSystemInfo = properties['cidSystemInfo'] as Map?;
    final ordering = cidSystemInfo?['ordering'];
    if (cMap != null &&
        ((cMap.builtInCMap && cMap is! IdentityCMap) ||
            // The font is supposed to have a CIDSystemInfo dictionary, but some
            // PDFs don't include it (fixes issue 17689), hence the `?'.
            (cidSystemInfo?['registry'] == 'Adobe' &&
                (ordering == 'GB1' ||
                    ordering == 'CNS1' ||
                    ordering == 'Japan1' ||
                    ordering == 'Korea1')))) {
      // Then:
      // a) Map the character code to a character identifier (CID) according
      // to the font’s CMap.
      // b) Obtain the registry and ordering of the character collection used
      // by the font’s CMap (for example, Adobe and Japan1) from its
      // CIDSystemInfo dictionary.
      final registry = cidSystemInfo?['registry'];
      // c) Construct a second CMap name by concatenating the registry and
      // ordering obtained in step (b) in the format registry–ordering–UCS2
      // (for example, Adobe–Japan1–UCS2).
      final ucs2CMapName = Name.get('$registry-$ordering-UCS2');
      // d) Obtain the CMap with the name constructed in step (c) (available
      // from the ASN Web site; see the Bibliography).
      CMap ucs2CMap;
      try {
        ucs2CMap = await CMapFactory.create(
          encoding: ucs2CMapName,
          fetchBuiltInCMap: fetchBuiltInCMap,
          useCMap: null,
        );
      } catch (ex) {
        if (ex is MissingDataException) {
          rethrow;
        }
        // Dart: no CMap transport; use "the viewer's choice" below.
        warn('Unable to load the "${ucs2CMapName.name}" CMap: "$ex".');
        return IdentityToUnicodeMap(
          properties['firstChar'] as int? ?? 0,
          properties['lastChar'] as int? ?? 0xffff,
        );
      }
      final toUnicodeMap = <int, String>{};
      final buf = <int>[];
      cMap.forEach((charcode, cid) {
        final cidValue = cid is int ? cid : 0;
        if (cidValue > 0xffff) {
          throw FormatError('Max size of CID is 65,535');
        }
        // e) Map the CID obtained in step (a) according to the CMap
        // obtained in step (d), producing a Unicode value.
        final ucs2 = ucs2CMap.lookup(cidValue);
        if (ucs2 is String && ucs2.isNotEmpty) {
          buf.clear();
          // Support multi-byte entries (fixes issue16176.pdf).
          for (var i = 0, ii = ucs2.length; i < ii; i += 2) {
            buf.add(
              (ucs2.codeUnitAt(i) << 8) +
                  (i + 1 < ii ? ucs2.codeUnitAt(i + 1) : 0),
            );
          }
          toUnicodeMap[charcode] = String.fromCharCodes(buf);
        }
      });
      return ToUnicodeMap(toUnicodeMap);
    }

    // The viewer's choice, just use an identity map.
    return IdentityToUnicodeMap(
      properties['firstChar'] as int? ?? 0,
      properties['lastChar'] as int? ?? 0xffff,
    );
  }

  Future<BaseToUnicodeMap?> readToUnicode(dynamic cmapObj) async {
    if (cmapObj == null) {
      return null;
    }
    if (cmapObj is BaseToUnicodeMap) {
      return cmapObj;
    }
    if (cmapObj is Name) {
      final cmap = await _createCMap(cmapObj);

      if (cmap is IdentityCMap) {
        return IdentityToUnicodeMap(0, 0xffff);
      }
      return ToUnicodeMap(cmap.getMap());
    }
    if (cmapObj is BaseStream) {
      try {
        final cmap = await CMapFactory.create(
          encoding: cmapObj,
          fetchBuiltInCMap: fetchBuiltInCMap,
          useCMap: null,
        );

        if (cmap is IdentityCMap) {
          return IdentityToUnicodeMap(0, 0xffff);
        }
        final map = <int, String>{};
        // Convert UTF-16BE
        // NOTE: cmap can be a sparse array, so use forEach instead of
        // `for(;;)` to iterate over all keys.
        cmap.forEach((charCode, token) {
          // Some cmaps contain *only* CID characters (fixes issue9367.pdf).
          if (token is int) {
            map[charCode] = String.fromCharCode(token);
            return;
          }
          if (token is! String) {
            return;
          }
          // Add back omitted leading zeros on odd length tokens
          // (fixes issue #18099)
          if (token.length % 2 != 0) {
            token = '\u0000$token';
          }
          final str = <int>[];
          final String tokenStr = token;
          for (var k = 0; k + 1 < tokenStr.length; k += 2) {
            final w1 =
                (tokenStr.codeUnitAt(k) << 8) | tokenStr.codeUnitAt(k + 1);
            if ((w1 & 0xf800) != 0xd800) {
              // w1 < 0xD800 || w1 > 0xDFFF
              str.add(w1);
              continue;
            }
            k += 2;
            final w2 = k + 1 < tokenStr.length
                ? (tokenStr.codeUnitAt(k) << 8) | tokenStr.codeUnitAt(k + 1)
                : 0;
            str.add(((w1 & 0x3ff) << 10) + (w2 & 0x3ff) + 0x10000);
          }
          map[charCode] = String.fromCharCodes(str);
        });
        return ToUnicodeMap(map);
      } catch (reason) {
        if (reason is AbortException) {
          return null;
        }
        if (_ignoreErrors && reason is! MissingDataException) {
          warn('readToUnicode - ignoring ToUnicode data: "$reason".');
          return null;
        }
        rethrow;
      }
    }
    return null;
  }

  Map<int, int> readCidToGidMap(
    Uint8List glyphsData,
    BaseToUnicodeMap toUnicode,
  ) {
    // Extract the encoding from the CIDToGIDMap

    // Set encoding 0 to later verify the font has an encoding
    final result = <int, int>{};
    for (var j = 0, jj = glyphsData.length; j < jj; j++) {
      final glyphID = (glyphsData[j++] << 8) | (j < jj ? glyphsData[j] : 0);
      final code = j >> 1;
      if (glyphID == 0 && !toUnicode.has(code)) {
        continue;
      }
      result[code] = glyphID;
    }
    return result;
  }

  void extractWidths(
    Dict dict,
    Dict descriptor,
    Map<String, dynamic> properties,
  ) {
    Map<Object, num> glyphsWidths = <int, num>{};
    num defaultWidth = 0;
    final glyphsVMetrics = <int, List<num>>{};
    List<num>? defaultVMetrics;
    if (properties['composite'] == true) {
      final dw = dict.get('DW');
      defaultWidth = dw is num ? dw.ceil() : 1000;

      final widths = dict.get('W');
      if (widths is List) {
        for (var i = 0, ii = widths.length; i < ii; i++) {
          final startValue = _fetchIfRef(widths[i++]);
          if (startValue is! int) {
            break; // Invalid /W data.
          }
          var start = startValue;
          if (i >= ii) {
            break;
          }
          final code = _fetchIfRef(widths[i]);

          if (code is List) {
            for (final c in code) {
              final width = _fetchIfRef(c);
              if (width is num) {
                glyphsWidths[start] = width;
              }
              start++;
            }
          } else if (code is int) {
            final width = ++i < ii ? _fetchIfRef(widths[i]) : null;
            if (width is! num) {
              continue;
            }
            for (var j = start; j <= code; j++) {
              glyphsWidths[j] = width;
            }
          } else {
            break; // Invalid /W data.
          }
        }
      }

      if (properties['vertical'] == true) {
        final dw2 = dict.getArray('DW2');
        final vmetrics = isNumberArray(dw2, 2)
            ? (dw2 as List).cast<num>()
            : const <num>[880, -1000];
        defaultVMetrics = <num>[vmetrics[1], defaultWidth * 0.5, vmetrics[0]];
        final w2 = dict.get('W2');
        if (w2 is List) {
          for (var i = 0, ii = w2.length; i < ii; i++) {
            final startValue = _fetchIfRef(w2[i++]);
            if (startValue is! int) {
              break; // Invalid /W2 data.
            }
            var start = startValue;
            if (i >= ii) {
              break;
            }
            final code = _fetchIfRef(w2[i]);

            if (code is List) {
              for (var j = 0, jj = code.length; j < jj; j++) {
                final vmetric = <dynamic>[
                  _fetchIfRef(code[j++]),
                  j < jj ? _fetchIfRef(code[j++]) : null,
                  j < jj ? _fetchIfRef(code[j]) : null,
                ];
                if (isNumberArray(vmetric, null)) {
                  glyphsVMetrics[start] = vmetric.cast<num>();
                }
                start++;
              }
            } else if (code is int) {
              final vmetric = <dynamic>[
                ++i < ii ? _fetchIfRef(w2[i]) : null,
                ++i < ii ? _fetchIfRef(w2[i]) : null,
                ++i < ii ? _fetchIfRef(w2[i]) : null,
              ];
              if (!isNumberArray(vmetric, null)) {
                continue;
              }
              for (var j = start; j <= code; j++) {
                glyphsVMetrics[j] = vmetric.cast<num>();
              }
            } else {
              break; // Invalid /W2 data.
            }
          }
        }
      }
    } else {
      final widths = dict.get('Widths');
      if (widths is List) {
        var j = properties['firstChar'] as int? ?? 0;
        for (final w in widths) {
          final width = _fetchIfRef(w);
          if (width is num) {
            glyphsWidths[j] = width;
          }
          j++;
        }
        final missingWidth = descriptor.get('MissingWidth');
        defaultWidth = missingWidth is num ? missingWidth : 0;
      } else {
        // Trying get the BaseFont metrics (see comment above).
        final baseFontName = dict.get('BaseFont');
        if (baseFontName is Name) {
          final metrics = getBaseFontMetrics(baseFontName.name);

          glyphsWidths = buildCharCodeToWidth(metrics.widths, properties);
          defaultWidth = metrics.defaultWidth;
        }
      }
    }

    // Heuristic: detection of monospace font by checking all non-zero widths
    var isMonospace = true;
    var firstWidth = defaultWidth;
    for (final glyphWidth in glyphsWidths.values) {
      if (glyphWidth == 0) {
        continue;
      }
      if (firstWidth == 0) {
        firstWidth = glyphWidth;
        continue;
      }
      if (firstWidth != glyphWidth) {
        isMonospace = false;
        break;
      }
    }
    final flags = properties['flags'] as int? ?? 0;
    if (isMonospace) {
      properties['flags'] = flags | FontFlags.FixedPitch;
    } else {
      // Clear the flag.
      properties['flags'] = flags & ~FontFlags.FixedPitch;
    }

    properties['defaultWidth'] = defaultWidth;
    properties['widths'] = glyphsWidths;
    properties['defaultVMetrics'] = defaultVMetrics;
    properties['vmetrics'] = glyphsVMetrics;
  }

  bool isSerifFont(String baseFontName) {
    // Simulating descriptor flags attribute
    final fontNameWoStyle = baseFontName.split('-').first;
    return getSerifFonts().containsKey(fontNameWoStyle) ||
        RegExp('serif', caseSensitive: false).hasMatch(fontNameWoStyle);
  }

  BaseFontMetrics getBaseFontMetrics(String name) {
    num defaultWidth = 0;
    var widths = <String, num>{};
    var monospace = false;

    var fontName = normalizeFontName(name);
    final stdFontMap = getStdFontMap();
    fontName = stdFontMap[fontName] ?? fontName;
    final metrics = getMetrics();

    final glyphWidths = metrics[fontName] ??
        // Use default fonts for looking up font metrics if the passed
        // font is not a base font
        metrics[isSerifFont(name) ? 'Times-Roman' : 'Helvetica'];

    if (glyphWidths is num) {
      defaultWidth = glyphWidths;
      monospace = true;
    } else if (glyphWidths is Map) {
      widths = glyphWidths.cast<String, num>(); // expand lazy widths array
    }

    return BaseFontMetrics(
      defaultWidth: defaultWidth,
      monospace: monospace,
      widths: widths,
    );
  }

  Map<int, num> buildCharCodeToWidth(
    Map<String, num> widthsByGlyphName,
    Map<String, dynamic> properties,
  ) {
    final widths = <int, num>{};
    final differences =
        properties['differences'] as Map<int, String>? ?? const <int, String>{};
    final encoding = properties['defaultEncoding'];
    for (var charCode = 0; charCode < 256; charCode++) {
      final difference = differences[charCode];
      if (difference != null) {
        final width = widthsByGlyphName[difference];
        if (width != null && width != 0) {
          widths[charCode] = width;
          continue;
        }
      }
      if (encoding is List && charCode < encoding.length) {
        final width = widthsByGlyphName['${encoding[charCode]}'];
        if (width != null && width != 0) {
          widths[charCode] = width;
          continue;
        }
      }
    }
    return widths;
  }
}

/// The JavaScript `toString()` of a number (or `Ref`), as used for hashing.
String _jsNumberString(dynamic value) {
  if (value is double && value == value.truncateToDouble() && value.isFinite) {
    return value.toInt().toString();
  }
  return value.toString();
}

/// JavaScript `parseInt(str, radix)`: parses the longest valid prefix,
/// returning `NaN` when there is none.
double _parseIntJs(String str, int radix) {
  final match = RegExp(radix == 16 ? r'^[+-]?[0-9a-fA-F]+' : r'^[+-]?[0-9]+')
      .firstMatch(str.trim());
  if (match == null) {
    return double.nan;
  }
  return (int.tryParse(match.group(0)!, radix: radix) ?? double.nan).toDouble();
}
