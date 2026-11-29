// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Platform-neutral part of pdf.js `FontFaceObject` (`display/font_loader.js`).
///
/// The worker exports each translated font as a map (see `Font.exportData`
/// in the core): `{buffer, charProcOperatorList, extra}`. pdf.js compiles the
/// `buffer` entry into a binary `FontInfo`; the Dart port keeps it as a map,
/// which this class reads through typed getters.
///
/// Creating the native `FontFace` (or the `@font-face` rule) and the glyph
/// `Path2D`s is DOM work, done by the extension methods of
/// `display/font_loader.dart`. This library stays importable on the VM.
library;

import 'dart:typed_data';

class FontFaceObject {
  FontFaceObject(
    Map<String, dynamic> exportedData, {
    this.inspectFont,
  })  : exportedData = Map<String, dynamic>.unmodifiable(exportedData),
        _fontData = _fontInfo(exportedData),
        charProcOperatorList = _charProcs(exportedData['charProcOperatorList']),
        extra = exportedData['extra'] is Map
            ? Map<String, dynamic>.from(exportedData['extra'] as Map)
            : null;

  /// The map sent by the worker in the `commonobj` message.
  final Map<String, dynamic> exportedData;

  /// The translated font properties (`FontInfo` in pdf.js).
  final Map<String, dynamic> _fontData;

  /// Called when the font face is created, like pdf.js' `FontInspector`.
  final void Function(FontFaceObject font, [String? url])? inspectFont;

  /// For Type3 fonts, the operator list (IR) of each glyph procedure, keyed
  /// by glyph name.
  final Map<String, Map<String, dynamic>>? charProcOperatorList;

  /// The extra properties exported when `fontExtraProperties` is set.
  final Map<String, dynamic>? extra;

  /// Glyph paths compiled by the renderer, keyed by character. The values
  /// are `Path2D` objects in browser builds.
  final Map<String, Object?> compiledGlyphs = <String, Object?>{};

  /// Whether the font has been attached to the document (native font face
  /// or CSS rule).
  bool attached = false;

  bool? _disableFontFace;

  bool _dataCleared = false;

  static Map<String, dynamic> _fontInfo(Map<String, dynamic> exportedData) {
    final buffer = exportedData['buffer'];
    if (buffer is Map) {
      return Map<String, dynamic>.from(buffer);
    }
    // Plain (already flattened) font data.
    return exportedData;
  }

  static Map<String, Map<String, dynamic>>? _charProcs(Object? value) {
    if (value is! Map) {
      return null;
    }
    return <String, Map<String, dynamic>>{
      for (final entry in value.entries)
        if (entry.value is Map)
          '${entry.key}': Map<String, dynamic>.from(entry.value as Map),
    };
  }

  bool _bool(String key) => _fontData[key] == true;

  double? _number(String key) {
    final value = _fontData[key];
    return value is num ? value.toDouble() : null;
  }

  List<double>? _numbers(String key) {
    final value = _fontData[key];
    if (value is! List) {
      return null;
    }
    return <double>[for (final v in value) (v as num).toDouble()];
  }

  String? _string(String key) {
    final value = _fontData[key];
    return value is String ? value : null;
  }

  bool get black => _bool('black');

  bool get bold => _bool('bold');

  bool get disableFontFace => _disableFontFace ?? _bool('disableFontFace');

  set disableFontFace(bool value) {
    _disableFontFace = value;
  }

  bool get fontExtraProperties => _bool('fontExtraProperties');

  bool get isInvalidPDFjsFont => _bool('isInvalidPDFjsFont');

  bool get isType3Font => _bool('isType3Font');

  bool get italic => _bool('italic');

  bool get missingFile => _bool('missingFile');

  bool get remeasure => _bool('remeasure');

  bool get vertical => _bool('vertical');

  double? get ascent => _number('ascent');

  double? get defaultWidth => _number('defaultWidth');

  double? get descent => _number('descent');

  List<double>? get bbox => _numbers('bbox');

  List<double>? get fontMatrix => _numbers('fontMatrix');

  /// The CSS family to use when the embedded font can't be used.
  String get fallbackName => _string('fallbackName') ?? 'sans-serif';

  /// The unique font name used by the renderer (`g_<docId>_f<n>`).
  String? get loadedName => _string('loadedName');

  String? get mimetype => _string('mimetype');

  String? get name => _string('name');

  /// The sanitized font file, or `null` when it is missing (or was released
  /// by [clearData]).
  Uint8List? get data {
    if (_dataCleared) {
      return null;
    }
    final value = _fontData['data'];
    if (value is Uint8List) {
      return value;
    }
    if (value is ByteBuffer) {
      return value.asUint8List();
    }
    if (value is List) {
      return Uint8List.fromList(value.cast<int>());
    }
    return null;
  }

  /// Releases the font file once it has been attached to the DOM.
  void clearData() {
    _dataCleared = true;
  }

  /// `{fontFamily, fontWeight, italicAngle, ...}` for XFA fonts.
  Map<String, dynamic>? get cssFontInfo {
    final value = _fontData['cssFontInfo'];
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  /// `{css, loadedName, baseFontName, src, style, guessFallback}` for
  /// non-embedded fonts that can be substituted with a system font.
  Map<String, dynamic>? get systemFontInfo {
    final value = _fontData['systemFontInfo'];
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  List<double>? get defaultVMetrics => _numbers('defaultVMetrics');
}

/// The `FontLoader` used where no DOM is available (VM builds).
///
/// The worker transport imports this class, or the DOM implementation of
/// `display/font_loader.dart` in browser builds, through a conditional
/// import. There is nothing to attach on the VM, so [bind] only marks the
/// font as attached.
class FontLoader {
  Future<void> bind(FontFaceObject font) async {
    font.attached = true;
  }

  void clear() {}
}
