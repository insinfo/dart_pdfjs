// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:math' as math;
import 'dart:typed_data';

import '../shared/math_clamp.dart';
import '../shared/unicode_normalization.dart';
import '../shared/util.dart';
import 'base_stream.dart';
import 'cff_font.dart';
import 'cff_parser.dart';
import 'cmap.dart';
import 'encodings.dart';
import 'font_substitutions.dart' show FontSubstitutionInfo;
import 'font_renderer.dart' show CompiledFont, FontRendererFactory;
import 'fonts_utils.dart';
import 'glyf.dart' show GlyfTable;
import 'glyphlist.dart';
import 'metrics.dart';
import 'opentype_file_builder.dart';
import 'standard_fonts.dart';
import 'stream.dart';
import 'to_unicode_map.dart';
import 'type1_font.dart';
import 'unicode.dart';

// NOTE: In the Dart port the font `properties` are represented by a
// `Map<String, dynamic>`, which mirrors the plain JavaScript object used by
// PDF.js (the evaluator creates it, and the font parsing code amends it).

// Unicode Private Use Areas:
const List<List<int>> privateUseAreas = [
  [0xe000, 0xf8ff], // BMP (0)
  [0x100000, 0x10fffd], // PUP (16)
];

// PDF Glyph Space Units are one Thousandth of a TextSpace Unit
// except for Type 3 fonts
const int pdfGlyphSpaceUnits = 1000;

const List<String> exportDataProperties = [
  'ascent',
  'bbox',
  'black',
  'bold',
  // "charProcOperatorList" is handled separately, since it's not compiled.
  'cssFontInfo',
  'data',
  'defaultVMetrics',
  'defaultWidth',
  'descent',
  'disableFontFace',
  'fallbackName',
  'fontExtraProperties',
  'fontMatrix',
  'isInvalidPDFjsFont',
  'isType3Font',
  'italic',
  'loadedName',
  'mimetype',
  'missingFile',
  'name',
  'remeasure',
  'systemFontInfo',
  'vertical',
];

const List<String> exportDataExtraProperties = [
  'cMap',
  'composite',
  'defaultEncoding',
  'differences',
  'isMonospace',
  'isSerifFont',
  'isSymbolicFont',
  'seacMap',
  'subtype',
  'toFontChar',
  'toUnicode',
  'type',
  'vmetrics',
  'widths',
];

void adjustWidths(dynamic properties) {
  final fontMatrix = _get(properties, 'fontMatrix');
  if (fontMatrix is! List || fontMatrix.isEmpty) {
    return;
  }
  if (fontMatrix[0] == fontIdentityMatrix[0]) {
    return;
  }
  // adjusting width to fontMatrix scale
  final scale = 0.001 / (fontMatrix[0] as num);
  final glyphsWidths = _get(properties, 'widths');
  if (glyphsWidths is Map) {
    for (final glyph in glyphsWidths.keys.toList()) {
      final width = glyphsWidths[glyph];
      glyphsWidths[glyph] = (width is num ? width : double.nan) * scale;
    }
  }
  final defaultWidth = _get(properties, 'defaultWidth');
  _set(
    properties,
    'defaultWidth',
    (defaultWidth is num ? defaultWidth : double.nan) * scale,
  );
}

void adjustTrueTypeToUnicode(
  dynamic properties,
  bool isSymbolicFont,
  List<dynamic> nameRecords,
) {
  if (_truthy(_get(properties, 'isInternalFont'))) {
    return;
  }
  if (_truthy(_get(properties, 'hasIncludedToUnicodeMap'))) {
    return; // The font dictionary has a `ToUnicode` entry.
  }
  if (_truthy(_get(properties, 'hasEncoding'))) {
    return; // The font dictionary has an `Encoding` entry.
  }
  if (_get(properties, 'toUnicode') is IdentityToUnicodeMap) {
    return;
  }
  if (!isSymbolicFont) {
    return; // A non-symbolic font should default to `StandardEncoding`.
  }
  if (nameRecords.isEmpty) {
    return;
  }

  // Try to infer if the fallback encoding should really be `WinAnsiEncoding`.
  if (identical(_get(properties, 'defaultEncoding'), winAnsiEncoding)) {
    return;
  }
  for (final r in nameRecords) {
    if (!isWinNameRecord(r)) {
      return; // Not Windows, hence `WinAnsiEncoding` wouldn't make sense.
    }
  }
  const encoding = winAnsiEncoding;

  final toUnicode = <int, String>{};
  final glyphsUnicodeMap = getGlyphsUnicode();
  for (var charCode = 0; charCode < encoding.length; charCode++) {
    final glyphName = encoding[charCode];
    if (glyphName == '') {
      continue;
    }
    final unicode = glyphsUnicodeMap[glyphName];
    if (unicode == null) {
      continue;
    }
    toUnicode[charCode] = String.fromCharCode(unicode);
  }
  if (toUnicode.isNotEmpty) {
    (_get(properties, 'toUnicode') as BaseToUnicodeMap).amend(toUnicode);
  }
}

void adjustType1ToUnicode(dynamic properties, dynamic builtInEncoding) {
  if (_truthy(_get(properties, 'isInternalFont'))) {
    return;
  }
  if (_truthy(_get(properties, 'hasIncludedToUnicodeMap'))) {
    return; // The font dictionary has a `ToUnicode` entry.
  }
  if (identical(builtInEncoding, _get(properties, 'defaultEncoding'))) {
    return; // No point in trying to adjust `toUnicode` if the encodings match.
  }
  if (_get(properties, 'toUnicode') is IdentityToUnicodeMap) {
    return;
  }
  final toUnicode = <int, String>{};
  final glyphsUnicodeMap = getGlyphsUnicode();
  for (final (charCode, glyphName) in _sparseEntries(builtInEncoding)) {
    if (_truthy(_get(properties, 'hasEncoding'))) {
      if (_truthy(_get(properties, 'baseEncodingName')) ||
          _differenceAt(_get(properties, 'differences'), charCode) != null) {
        continue; // The font dictionary has an `Encoding`/`Differences` entry.
      }
    }
    if (glyphName is! String) {
      continue;
    }
    final unicode = getUnicodeForGlyph(glyphName, glyphsUnicodeMap);
    if (unicode != -1) {
      toUnicode[charCode] = String.fromCharCode(unicode);
    }
  }
  if (toUnicode.isNotEmpty) {
    (_get(properties, 'toUnicode') as BaseToUnicodeMap).amend(toUnicode);
  }
}

/// NOTE: This function should only be called at the *end* of font-parsing,
///       after e.g. `adjustType1ToUnicode` has run, to prevent any issues.
void amendFallbackToUnicode(dynamic properties) {
  final fallbackToUnicode = _get(properties, 'fallbackToUnicode');
  if (!_truthy(fallbackToUnicode)) {
    return;
  }
  final toUnicodeMap = _get(properties, 'toUnicode');
  if (toUnicodeMap is IdentityToUnicodeMap ||
      toUnicodeMap is! BaseToUnicodeMap) {
    return;
  }
  final toUnicode = <int, String>{};
  for (final (charCode, unicode) in _sparseEntries(fallbackToUnicode)) {
    if (toUnicodeMap.has(charCode)) {
      continue; // The font dictionary has a `ToUnicode` entry.
    }
    if (unicode != null) {
      toUnicode[charCode] = unicode.toString();
    }
  }
  if (toUnicode.isNotEmpty) {
    toUnicodeMap.amend(toUnicode);
  }
}

class Glyph {
  Glyph(
    this.originalCharCode,
    this.fontChar,
    this.unicode,
    this.accent,
    this.width,
    this.vmetric,
    this.operatorListId,
    this.isSpace,
    this.isInFont,
  );

  final int originalCharCode;
  final String fontChar;
  final String unicode;

  /// `null`, or a map with the `fontChar` (String) and `offset` (a map with the
  /// `x` and `y` entries) of the accent of a `seac` glyph.
  final dynamic accent;
  final num width;
  final dynamic vmetric;

  /// For Type3 fonts, the glyph name (or char code) of the glyph procedure.
  final dynamic operatorListId;
  final bool isSpace;
  final bool isInFont;
  UnicodeCategory? _category;

  /// This property, which is only used by `PartialEvaluator.getTextContent`,
  /// is purposely made non-serializable.
  UnicodeCategory get category => _category ??= getCharUnicodeCategory(unicode);
}

int int16(int b0, int b1) => (b0 << 8) + b1;

void writeSignedInt16(Uint8List bytes, int index, int value) {
  bytes[index + 1] = value & 0xff;
  bytes[index] = (value >> 8) & 0xff;
}

int signedInt16(int b0, int b1) {
  final value = (b0 << 8) + b1;
  return (value & (1 << 15)) != 0 ? value - 0x10000 : value;
}

void writeUint32(Uint8List bytes, int index, int value) {
  bytes[index + 3] = value & 0xff;
  bytes[index + 2] = (value >> 8) & 0xff;
  bytes[index + 1] = (value >> 16) & 0xff;
  bytes[index] = (value >> 24) & 0xff;
}

class TrueTypeTableBuilder {
  TrueTypeTableBuilder({int? exactLength, int? minLength}) {
    _hasExactLength = exactLength != null;
    _initBuf(exactLength ?? minLength ?? _bufLength);
  }

  late Uint8List _buf;
  late ByteData _view;
  int _bufLength = 1024;
  bool _hasExactLength = false;
  int _pos = 0;

  void _initBuf(int minLength) {
    if (_hasExactLength) {
      _bufLength = minLength;
    } else {
      // Compute the first power of two that is as big as the `minLength`.
      while (_bufLength < minLength) {
        _bufLength *= 2;
      }
    }
    final newBuf = Uint8List(_bufLength);
    if (_pos > 0) {
      newBuf.setRange(0, _pos, _buf);
    }
    _buf = newBuf;
    _view = ByteData.view(newBuf.buffer);
  }

  Uint8List get data => _buf.sublist(0, _pos);

  int get length => _pos;

  void skip(int n) {
    _ensure(_pos + n);
    _pos += n;
  }

  void setArray(List<int> arr) {
    final newPos = _pos + arr.length;
    _ensure(newPos);
    _buf.setRange(_pos, newPos, arr);
    _pos = newPos;
  }

  void setInt16(int val) {
    final newPos = _pos + 2;
    _ensure(newPos);
    _view.setInt16(_pos, val.toSigned(16));
    _pos = newPos;
  }

  void setSafeInt16(num val) {
    final newPos = _pos + 2;
    _ensure(newPos);
    // clamp value to the 16-bit int range
    _view.setInt16(_pos, _toInt16(mathClamp(val, -0x8000, 0x7fff)));
    _pos = newPos;
  }

  void setInt32(int val) {
    final newPos = _pos + 4;
    _ensure(newPos);
    _view.setInt32(_pos, val.toSigned(32));
    _pos = newPos;
  }

  void _ensure(int newPos) {
    if (_hasExactLength) {
      if (newPos > _bufLength) {
        throw RangeError('TrueTypeTableBuilder exact length exceeded.');
      }
      return;
    }
    if (newPos > _bufLength) {
      _initBuf(newPos);
    }
  }
}

bool isTrueTypeFile(BaseStream file) {
  final header = file.peekBytes(4), str = bytesToString(header);
  return str == '\x00\x01\x00\x00' || str == 'true';
}

bool isTrueTypeCollectionFile(BaseStream file) {
  final header = file.peekBytes(4);
  return bytesToString(header) == 'ttcf';
}

bool isOpenTypeFile(BaseStream file) {
  final header = file.peekBytes(4);
  return bytesToString(header) == 'OTTO';
}

bool isType1File(BaseStream file) {
  final header = file.peekBytes(2);
  if (header.length < 2) {
    return false;
  }
  // All Type1 font programs must begin with the comment '%!' (0x25 + 0x21).
  if (header[0] == 0x25 && header[1] == 0x21) {
    return true;
  }
  // ... obviously some fonts violate that part of the specification,
  // please refer to the comment in |Type1Font| below (pfb file header).
  if (header[0] == 0x80 && header[1] == 0x01) {
    return true;
  }
  return false;
}

/// Compared to other font formats, the header in CFF files is not constant
/// but contains version numbers. To reduce the possibility of misclassifying
/// font files as CFF, it's recommended to check for other font formats first.
bool isCFFFile(BaseStream file) {
  final header = file.peekBytes(4);
  if (header.length < 4) {
    return false;
  }
  if (/* major version, [1, 255] */ header[0] >= 1 &&
      /* minor version, [0, 255]; header[1] */
      /* header size, [0, 255]; header[2] */
      /* offset(0) size, [1, 4] */ header[3] >= 1 &&
      header[3] <= 4) {
    return true;
  }
  return false;
}

class FontFileType {
  const FontFileType(this.type, this.subtype);

  final String? type;
  final String? subtype;
}

class OpenTypeHeader {
  const OpenTypeHeader({
    required this.version,
    required this.numTables,
    required this.searchRange,
    required this.entrySelector,
    required this.rangeShift,
  });

  final String version;
  final int numTables;
  final int searchRange;
  final int entrySelector;
  final int rangeShift;
}

/// An OpenType table, as read from the font file. The `data` and `length` are
/// mutable since the tables are sanitized in place by `Font.checkAndRepair`.
class OpenTypeTable {
  OpenTypeTable({
    required this.tag,
    required this.checksum,
    required this.length,
    required this.offset,
    required this.data,
  });

  /// Creates a table that doesn't originate from the font file.
  OpenTypeTable.synthetic(this.tag, this.data)
      : checksum = 0,
        length = data.length,
        offset = 0,
        isSynthetic = true;

  final String tag;
  final int checksum;
  int length;
  final int offset;
  Uint8List data;

  /// Whether the table was created, rather than read from the font file.
  bool isSynthetic = false;

  ByteData get view => ByteData.sublistView(data);
}

class NameRecord {
  const NameRecord({
    required this.platform,
    required this.encoding,
    required this.language,
    required this.name,
    required this.length,
    required this.offset,
  });

  final int platform;
  final int encoding;
  final int language;
  final int name;
  final int length;
  final int offset;
}

class NameTableData {
  const NameTableData(this.names, this.records);

  final List<List<String?>> names;
  final List<NameRecord> records;
}

class TrueTypeCollectionHeader {
  TrueTypeCollectionHeader({
    required this.ttcTag,
    required this.majorVersion,
    required this.minorVersion,
    required this.numFonts,
    required this.offsetTable,
    this.dsigTag,
    this.dsigLength,
    this.dsigOffset,
  });

  final String ttcTag;
  final int majorVersion;
  final int minorVersion;
  final int numFonts;
  final List<int> offsetTable;
  final int? dsigTag;
  final int? dsigLength;
  final int? dsigOffset;
}

class TrueTypeCollectionFontData {
  const TrueTypeCollectionFontData({
    required this.header,
    required this.tables,
  });

  final OpenTypeHeader header;
  final Map<String, OpenTypeTable?> tables;
}

FontFileType getFontFileType(
  BaseStream file, {
  String? type,
  String? subtype,
  bool composite = false,
}) {
  String? fileType;
  String? fileSubtype;

  if (isTrueTypeFile(file) || isTrueTypeCollectionFile(file)) {
    fileType = composite ? 'CIDFontType2' : 'TrueType';
  } else if (isOpenTypeFile(file)) {
    fileType = composite ? 'CIDFontType2' : 'OpenType';
  } else if (isType1File(file)) {
    if (composite) {
      fileType = 'CIDFontType0';
    } else {
      fileType = type == 'MMType1' ? 'MMType1' : 'Type1';
    }
  } else if (isCFFFile(file)) {
    if (composite) {
      fileType = 'CIDFontType0';
      fileSubtype = 'CIDFontType0C';
    } else {
      fileType = type == 'MMType1' ? 'MMType1' : 'Type1';
      fileSubtype = 'Type1C';
    }
  } else {
    warn('getFontFileType: Unable to detect correct font file Type/Subtype.');
    fileType = type;
    fileSubtype = subtype;
  }

  return FontFileType(fileType, fileSubtype);
}

void applyStandardFontGlyphMap(Map<int, int> map, Map<int, int> glyphMap) {
  for (final entry in glyphMap.entries) {
    map[entry.key] = entry.value;
  }
}

Map<int, int> buildToFontChar(
  List<String> encoding,
  Map<String, int> glyphsUnicodeMap,
  dynamic differences,
) {
  final toFontChar = <int, int>{};
  int unicode;
  for (var i = 0, ii = encoding.length; i < ii; i++) {
    unicode = getUnicodeForGlyph(encoding[i], glyphsUnicodeMap);
    if (unicode != -1) {
      toFontChar[i] = unicode;
    }
  }
  for (final (charCode, glyphName) in _sparseEntries(differences)) {
    if (glyphName is! String) {
      continue;
    }
    unicode = getUnicodeForGlyph(glyphName, glyphsUnicodeMap);
    if (unicode != -1) {
      toFontChar[charCode] = unicode;
    }
  }
  return toFontChar;
}

// Please refer to:
//  - https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6name.html
bool isMacNameRecord(dynamic r) {
  if (r is NameRecord) {
    return r.platform == 1 && r.encoding == 0 && r.language == 0;
  }
  return _get(r, 'platform') == 1 &&
      _get(r, 'encoding') == 0 &&
      _get(r, 'language') == 0;
}

// Please refer to:
//  - https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6name.html
//  - https://learn.microsoft.com/en-us/typography/opentype/spec/name#windows-language-ids
bool isWinNameRecord(dynamic r) {
  if (r is NameRecord) {
    return r.platform == 3 && r.encoding == 1 && r.language == 0x409;
  }
  return _get(r, 'platform') == 3 &&
      _get(r, 'encoding') == 1 &&
      _get(r, 'language') == 0x409;
}

/// Returns an `int` for valid CID strings, otherwise the [cid] string itself.
dynamic convertCidString(int charCode, String cid, [bool shouldThrow = false]) {
  switch (cid.length) {
    case 1:
      return cid.codeUnitAt(0);
    case 2:
      return (cid.codeUnitAt(0) << 8) | cid.codeUnitAt(1);
  }
  final msg = 'Unsupported CID string (charCode $charCode): "$cid".';
  if (shouldThrow) {
    throw FormatError(msg);
  }
  warn(msg);
  return cid;
}

class AdjustMappingResult {
  AdjustMappingResult({
    required this.toFontChar,
    required this.charCodeToGlyphId,
    required this.toUnicodeExtraMap,
    required this.nextAvailableFontCharCode,
  });

  /// Maps original char codes (the value that will be read from commands such
  /// as show text) to the char codes that will be used in the font that we
  /// build.
  final Map<int, int> toFontChar;

  /// Maps the new font char codes to glyph ids.
  final Map<int, int> charCodeToGlyphId;
  final Map<int, int> toUnicodeExtraMap;
  int nextAvailableFontCharCode;
}

/// The code range [0xfb00, 0xfb4f] contains some ligature characters but not
/// all, see https://www.compart.com/en/unicode/block/U+FB00.
/// As in pdf.js, the map is built from the NFKD form of those code points (the
/// later entries override the earlier ones, e.g. U+FB05 and U+FB06 both
/// decompose to "st").
final Map<String, int> _ligatureToUnicode = () {
  final map = <String, int>{};
  for (var i = 0xfb00; i <= 0xfb4f; i++) {
    final normalized = toNFKD(String.fromCharCode(i));
    if (normalized.length > 1) {
      map[normalized] = i;
    }
  }
  return map;
}();

/// Rebuilds the char code to glyph ID map by moving all char codes to the
/// private use area. This is done to avoid issues with various problematic
/// unicode areas where either a glyph won't be drawn or is deformed by a
/// shaper.
AdjustMappingResult adjustMapping(
  Map<int, int> charCodeToGlyphId,
  bool Function(int glyphId) hasGlyph,
  int newGlyphZeroId,
  BaseToUnicodeMap toUnicode,
) {
  final newMap = <int, int>{};
  final toUnicodeExtraMap = <int, int>{};
  final toFontChar = <int, int>{};
  final usedGlyphIds = <int>{};
  var privateUseAreaIndex = 0;
  final privateUseOffetStart = privateUseAreas[privateUseAreaIndex][0];
  var nextAvailableFontCharCode = privateUseOffetStart;
  var privateUseOffetEnd = privateUseAreas[privateUseAreaIndex][1];
  bool isInPrivateArea(int code) =>
      (privateUseAreas[0][0] <= code && code <= privateUseAreas[0][1]) ||
      (privateUseAreas[1][0] <= code && code <= privateUseAreas[1][1]);

  for (final originalCharCode in _jsKeyOrder(charCodeToGlyphId)) {
    var glyphId = charCodeToGlyphId[originalCharCode]!;
    // For missing glyphs don't create the mappings so the glyph isn't
    // drawn.
    if (!hasGlyph(glyphId)) {
      continue;
    }
    if (nextAvailableFontCharCode > privateUseOffetEnd) {
      privateUseAreaIndex++;
      if (privateUseAreaIndex >= privateUseAreas.length) {
        warn('Ran out of space in font private use area.');
        break;
      }
      nextAvailableFontCharCode = privateUseAreas[privateUseAreaIndex][0];
      privateUseOffetEnd = privateUseAreas[privateUseAreaIndex][1];
    }
    final fontCharCode = nextAvailableFontCharCode++;
    if (glyphId == 0) {
      glyphId = newGlyphZeroId;
    }

    // Fix for bug 1778484:
    // The charcodes are moved into a private use area to fix some rendering
    // issues (https://github.com/mozilla/pdf.js/pull/9340) but when printing
    // to PDF the generated font will contain wrong chars. We can avoid that by
    // adding the unicode to the cmap and the print backend will then map the
    // glyph ids to the correct unicode.
    final unicodeStr = toUnicode.get(originalCharCode);
    int? unicode;
    if (unicodeStr != null && unicodeStr.isNotEmpty) {
      if (unicodeStr.length == 1) {
        unicode = unicodeStr.codeUnitAt(0);
      } else {
        unicode = _ligatureToUnicode[unicodeStr] ?? unicodeStr.runes.first;
      }
    }
    if (unicode != null &&
        unicode != 0 &&
        !isInPrivateArea(unicode) &&
        !usedGlyphIds.contains(glyphId)) {
      toUnicodeExtraMap[unicode] = glyphId;
      usedGlyphIds.add(glyphId);
    }

    newMap[fontCharCode] = glyphId;
    toFontChar[originalCharCode] = fontCharCode;
  }
  return AdjustMappingResult(
    toFontChar: toFontChar,
    charCodeToGlyphId: newMap,
    toUnicodeExtraMap: toUnicodeExtraMap,
    nextAvailableFontCharCode: nextAvailableFontCharCode,
  );
}

class CmapRange {
  CmapRange(this.start, this.end, this.codeIndices);

  int start;
  int end;
  final List<int> codeIndices;
}

List<CmapRange> getRanges(
  Map<int, int> glyphs,
  Map<int, int>? toUnicodeExtraMap,
  int numGlyphs,
) {
  // Array.sort() sorts by characters, not numerically, so convert to an
  // array of characters.
  final codes = <({int fontCharCode, int glyphId})>[];
  for (final entry in glyphs.entries) {
    // Remove an invalid glyph ID mappings to make OTS happy.
    if (entry.value >= numGlyphs) {
      continue;
    }
    codes.add((fontCharCode: entry.key, glyphId: entry.value));
  }
  if (toUnicodeExtraMap != null) {
    for (final entry in toUnicodeExtraMap.entries) {
      if (entry.value >= numGlyphs) {
        continue;
      }
      codes.add((fontCharCode: entry.key, glyphId: entry.value));
    }
  }
  // Some fonts have zero glyphs and are used only for text selection, but
  // there needs to be at least one to build a valid cmap table.
  if (codes.isEmpty) {
    codes.add((fontCharCode: 0, glyphId: 0));
  }
  _stableSort(codes, (a, b) => a.fontCharCode - b.fontCharCode);

  // Split the sorted codes into ranges.
  final ranges = <CmapRange>[];
  final length = codes.length;
  for (var n = 0; n < length;) {
    final start = codes[n].fontCharCode;
    final codeIndices = <int>[codes[n].glyphId];
    ++n;
    var end = start;
    while (n < length && end + 1 == codes[n].fontCharCode) {
      codeIndices.add(codes[n].glyphId);
      ++end;
      ++n;
      if (end == 0xffff) {
        break;
      }
    }
    ranges.add(CmapRange(start, end, codeIndices));
  }

  return ranges;
}

Uint8List createCmapTable(
  Map<int, int> glyphs,
  Map<int, int>? toUnicodeExtraMap,
  int numGlyphs,
) {
  final ranges = getRanges(glyphs, toUnicodeExtraMap, numGlyphs);
  final numTables = ranges.last.end > 0xffff ? 2 : 1;

  final cmap = TrueTypeTableBuilder(exactLength: 12);
  cmap.skip(2); // version, skip redundant "\x00\x00"
  cmap.setInt16(numTables); // numTables
  cmap.setArray([0x00, 0x03]); // platformID
  cmap.setArray([0x00, 0x01]); // encodingID
  cmap.setInt32(4 + numTables * 8); // start of the table record

  int i;
  for (i = ranges.length - 1; i >= 0; --i) {
    if (ranges[i].start <= 0xffff) {
      break;
    }
  }
  final bmpLength = i + 1;

  if (ranges[i].start < 0xffff && ranges[i].end == 0xffff) {
    ranges[i].end = 0xfffe;
  }
  final trailingRangesCount = ranges[i].end < 0xffff ? 1 : 0;
  final segCount = bmpLength + trailingRangesCount;
  final searchParams = OpenTypeFileBuilder.getSearchParams(segCount, 2);

  // Fill up the 4 parallel arrays describing the segments.
  final segmentsLength = bmpLength * 2 + trailingRangesCount * 2;
  final startCount = TrueTypeTableBuilder(exactLength: segmentsLength),
      endCount = TrueTypeTableBuilder(exactLength: segmentsLength),
      idDeltas = TrueTypeTableBuilder(exactLength: segmentsLength),
      idRangeOffsets = TrueTypeTableBuilder(exactLength: segmentsLength),
      glyphsIds = TrueTypeTableBuilder();
  var bias = 0;

  for (var i = 0, ii = bmpLength; i < ii; i++) {
    final range = ranges[i];
    final start = range.start, end = range.end, codes = range.codeIndices;
    startCount.setInt16(start);
    endCount.setInt16(end);
    var contiguous = true;
    for (var j = 1, jj = codes.length; j < jj; ++j) {
      if (codes[j] != codes[j - 1] + 1) {
        contiguous = false;
        break;
      }
    }
    if (!contiguous) {
      final offset = (segCount - i) * 2 + bias * 2;
      bias += end - start + 1;

      idDeltas.skip(2); // Skip redundant "\x00\x00"
      idRangeOffsets.setInt16(offset);

      for (var j = 0, jj = codes.length; j < jj; ++j) {
        glyphsIds.setInt16(codes[j]);
      }
    } else {
      final startCode = codes[0];

      idDeltas.setInt16((startCode - start) & 0xffff);
      idRangeOffsets.skip(2); // Skip redundant "\x00\x00"
    }
  }

  if (trailingRangesCount > 0) {
    endCount.setArray([0xff, 0xff]);
    startCount.setArray([0xff, 0xff]);
    idDeltas.setArray([0x00, 0x01]);
    idRangeOffsets.skip(2); // Skip redundant "\x00\x00"
  }

  final format314 = TrueTypeTableBuilder(
    exactLength: 12 +
        startCount.length +
        endCount.length +
        idDeltas.length +
        idRangeOffsets.length +
        glyphsIds.length,
  );
  format314.skip(2); // language, skip redundant "\x00\x00"
  format314.setInt16(2 * segCount);
  format314.setInt16(searchParams.range);
  format314.setInt16(searchParams.entry);
  format314.setInt16(searchParams.rangeShift);
  format314.setArray(endCount.data);
  format314.skip(2); // Skip redundant "\x00\x00"
  format314.setArray(startCount.data);
  format314.setArray(idDeltas.data);
  format314.setArray(idRangeOffsets.data);
  format314.setArray(glyphsIds.data);

  TrueTypeTableBuilder? cmap31012, format31012, header31012;
  if (numTables > 1) {
    cmap31012 = TrueTypeTableBuilder(exactLength: 8);
    cmap31012.setArray([0x00, 0x03]); // platformID
    cmap31012.setArray([0x00, 0x0a]); // encodingID
    // start of the table record
    cmap31012.setInt32(4 + numTables * 8 + 4 + format314.length);

    format31012 = TrueTypeTableBuilder();
    for (final range in ranges) {
      var start = range.start;
      final codes = range.codeIndices;
      var code = codes[0];
      for (var j = 1, jj = codes.length; j < jj; ++j) {
        if (codes[j] != codes[j - 1] + 1) {
          final end = range.start + j - 1;
          format31012.setInt32(start); // startCharCode
          format31012.setInt32(end); // endCharCode
          format31012.setInt32(code); // startGlyphID
          start = end + 1;
          code = codes[j];
        }
      }
      format31012.setInt32(start); // startCharCode
      format31012.setInt32(range.end); // endCharCode
      format31012.setInt32(code); // startGlyphID
    }

    header31012 = TrueTypeTableBuilder(exactLength: 16);
    header31012.setArray([0x00, 0x0c]); // format
    header31012.skip(2); // reserved, skip redundant "\x00\x00"
    header31012.setInt32(format31012.length + 16); // length
    header31012.skip(4); // language, skip redundant "\x00\x00\x00\x00"
    header31012.setInt32(format31012.length ~/ 12); // nGroups
  }

  final table = TrueTypeTableBuilder(
    exactLength: 4 +
        cmap.length +
        (cmap31012?.length ?? 0) +
        format314.length +
        (header31012?.length ?? 0) +
        (format31012?.length ?? 0),
  );
  table.setArray(cmap.data);
  table.setArray(cmap31012?.data ?? const <int>[]);
  table.setArray([0x00, 0x04]); // format
  table.setInt16(format314.length + 4); // length
  table.setArray(format314.data);
  table.setArray(header31012?.data ?? const <int>[]);
  table.setArray(format31012?.data ?? const <int>[]);
  return table.data;
}

/// [os2] is either an [OpenTypeTable], or a `Map` with the `offset` and
/// `data` entries.
bool validateOS2Table(dynamic os2, BaseStream file) {
  final int offset;
  final Uint8List data;
  if (os2 is OpenTypeTable) {
    offset = os2.offset;
    data = os2.data;
  } else {
    offset = _get(os2, 'offset') as int;
    data = _get(os2, 'data') as Uint8List;
  }
  file.pos = _streamStart(file) + offset;
  final version = file.getUint16();
  // TODO verify all OS/2 tables fields, but currently we validate only those
  // that give us issues
  file.skip(60); // skipping type, misc sizes, panose, unicode ranges
  final selection = file.getUint16();
  if (version < 4 && (selection & 0x0300) != 0) {
    return false;
  }
  final firstChar = file.getUint16();
  final lastChar = file.getUint16();
  if (firstChar > lastChar) {
    return false;
  }
  file.skip(6); // skipping sTypoAscender/Descender/LineGap
  final usWinAscent = file.getUint16();
  if (usWinAscent == 0) {
    // makes font unreadable by windows
    return false;
  }

  // OS/2 appears to be valid, resetting some fields
  _setByte(data, 8, 0); // IE rejects fonts if fsType != 0
  _setByte(data, 9, 0);
  return true;
}

Uint8List createOS2Table(
  dynamic properties,
  Map<int, dynamic>? charstrings, [
  Map<String, num>? override,
]) {
  override ??= {
    'unitsPerEm': 0,
    'yMax': 0,
    'yMin': 0,
    'ascent': 0,
    'descent': 0,
  };

  var ulUnicodeRange1 = 0;
  var ulUnicodeRange2 = 0;
  var ulUnicodeRange3 = 0;
  var ulUnicodeRange4 = 0;

  int? firstCharIndex;
  var lastCharIndex = 0;
  var position = -1;

  if (charstrings != null) {
    for (final code in _jsKeyOrder(charstrings)) {
      if (firstCharIndex == null ||
          firstCharIndex > code ||
          firstCharIndex == 0) {
        firstCharIndex = code;
      }
      if (lastCharIndex < code) {
        lastCharIndex = code;
      }

      position = getUnicodeRangeFor(code, position);
      if (position < 32) {
        ulUnicodeRange1 |= 1 << position;
      } else if (position < 64) {
        ulUnicodeRange2 |= 1 << (position - 32);
      } else if (position < 96) {
        ulUnicodeRange3 |= 1 << (position - 64);
      } else if (position < 123) {
        ulUnicodeRange4 |= 1 << (position - 96);
      } else {
        throw FormatError(
          'Unicode ranges Bits > 123 are reserved for internal usage',
        );
      }
    }
    if (lastCharIndex > 0xffff) {
      // OS2 only supports a 16 bit int. The spec says if supplementary
      // characters are used the field should just be set to 0xFFFF.
      lastCharIndex = 0xffff;
    }
  } else {
    // TODO
    firstCharIndex = 0;
    lastCharIndex = 255;
  }

  final bboxValue = _get(properties, 'bbox');
  final bbox = bboxValue is List && bboxValue.length >= 4
      ? bboxValue
      : const <num>[0, 0, 0, 0];
  final fontMatrix = _get(properties, 'fontMatrix');
  final unitsPerEm = _or(
    override['unitsPerEm'],
    fontMatrix is List
        ? 1 /
            fontMatrix
                .take(4)
                .map((value) => (value as num).abs())
                .fold<num>(double.negativeInfinity, math.max)
        : 1000,
  );

  // if the font units differ to the PDF glyph space units
  // then scale up the values
  final scale = _truthy(_get(properties, 'ascentScaled'))
      ? 1.0
      : unitsPerEm / pdfGlyphSpaceUnits;

  final propAscent = _num(_get(properties, 'ascent'));
  final propDescent = _num(_get(properties, 'descent'));
  final typoAscent = _or(
    override['ascent'],
    _jsRound(scale * _or(propAscent, _num(bbox[3]) ?? double.nan)),
  );
  var typoDescent = _or(
    override['descent'],
    _jsRound(scale * _or(propDescent, _num(bbox[1]) ?? double.nan)),
  );
  if (typoDescent > 0 &&
      (propDescent ?? double.nan) > 0 &&
      (_num(bbox[1]) ?? double.nan) < 0) {
    typoDescent = -typoDescent; // fixing incorrect descent
  }
  final winAscent = _or(override['yMax'], typoAscent);
  final winDescent = _or(
    override['yMin'] == null ? null : -override['yMin']!,
    -typoDescent,
  );

  final os2 = TrueTypeTableBuilder(exactLength: 96);
  os2.setArray([0x00, 0x03]); // version
  os2.setArray([0x02, 0x24]); // xAvgCharWidth
  os2.setArray([0x01, 0xf4]); // usWeightClass
  os2.setArray([0x00, 0x05]); // usWidthClass
  // fstype (0 to improve browser compatibility), skip redundant "\x00\x00"
  os2.skip(2);
  os2.setArray([0x02, 0x8a]); // ySubscriptXSize
  os2.setArray([0x02, 0xbb]); // ySubscriptYSize
  os2.skip(2); // ySubscriptXOffset, skip redundant "\x00\x00"
  os2.setArray([0x00, 0x8c]); // ySubscriptYOffset
  os2.setArray([0x02, 0x8a]); // ySuperScriptXSize
  os2.setArray([0x02, 0xbb]); // ySuperScriptYSize
  os2.skip(2); // ySuperScriptXOffset, skip redundant "\x00\x00"
  os2.setArray([0x01, 0xdf]); // ySuperScriptYOffset
  os2.setArray([0x00, 0x31]); // yStrikeOutSize
  os2.setArray([0x01, 0x02]); // yStrikeOutPosition
  os2.skip(2); // sFamilyClass, skip redundant "\x00\x00"
  os2.setArray([
    0x00,
    0x00,
    0x06,
    _truthy(_get(properties, 'fixedPitch')) ? 0x09 : 0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
  ]); // Panose
  os2.setInt32(ulUnicodeRange1); // ulUnicodeRange1 (Bits 0-31)
  os2.setInt32(ulUnicodeRange2); // ulUnicodeRange2 (Bits 32-63)
  os2.setInt32(ulUnicodeRange3); // ulUnicodeRange3 (Bits 64-95)
  os2.setInt32(ulUnicodeRange4); // ulUnicodeRange4 (Bits 96-127)
  os2.setArray([0x2a, 0x32, 0x31, 0x2a]); // achVendID
  // fsSelection
  os2.setInt16(_truthy(_get(properties, 'italicAngle')) ? 1 : 0);
  final firstChar = _num(_get(properties, 'firstChar'));
  final lastChar = _num(_get(properties, 'lastChar'));
  // usFirstCharIndex
  os2.setInt16(_toInt16(_or(firstCharIndex, firstChar ?? double.nan)));
  // usLastCharIndex
  os2.setInt16(_toInt16(_or(lastCharIndex, lastChar ?? double.nan)));
  os2.setInt16(_toInt16(typoAscent)); // sTypoAscender
  os2.setInt16(_toInt16(typoDescent)); // sTypoDescender
  os2.setArray([0x00, 0x64]); // sTypoLineGap (7%-10% of the unitsPerEM value)
  os2.setInt16(_toInt16(winAscent)); // usWinAscent
  os2.setInt16(_toInt16(winDescent)); // usWinDescent
  os2.skip(
    4 + // ulCodePageRange1 (Bits 0-31), skip redundant "\x00\x00\x00\x00"
        4, // ulCodePageRange2 (Bits 32-63), skip redundant "\x00\x00\x00\x00"
  );
  // sxHeight
  os2.setInt16(_toInt16(_num(_get(properties, 'xHeight')) ?? double.nan));
  // sCapHeight
  os2.setInt16(_toInt16(_num(_get(properties, 'capHeight')) ?? double.nan));
  os2.skip(2); // usDefaultChar, skip redundant "\x00\x00"
  // usBreakChar
  os2.setInt16(_toInt16(_or(firstCharIndex, firstChar ?? double.nan)));
  os2.setArray([0x00, 0x03]); // usMaxContext
  return os2.data;
}

Uint8List createPostTable(dynamic properties) {
  final post = TrueTypeTableBuilder(exactLength: 32);
  post.setArray([0x00, 0x03, 0x00, 0x00]); // Version number
  final italicAngle = _num(_get(properties, 'italicAngle')) ?? double.nan;
  post.setInt32(_toInt32((italicAngle * 65536).floorToDouble())); // italicAngle
  post.skip(
    2 + // underlinePosition, skip redundant "\x00\x00"
        2, // underlineThickness, skip redundant "\x00\x00"
  );
  post.setInt32(
      _truthy(_get(properties, 'fixedPitch')) ? 1 : 0); // isFixedPitch
  post.skip(
    4 + // minMemType42, skip redundant "\x00\x00\x00\x00"
        4 + // maxMemType42, skip redundant "\x00\x00\x00\x00"
        4 + // minMemType1, skip redundant "\x00\x00\x00\x00"
        4, // maxMemType1, skip redundant "\x00\x00\x00\x00"
  );
  return post.data;
}

final RegExp _invalidPostscriptNameChars =
    RegExp(r'[^\x21-\x7E]|[\[\](){}<>/%]');

String createPostscriptName(String name) {
  // See https://docs.microsoft.com/en-us/typography/opentype/spec/recom#name.
  final str = name.replaceAll(_invalidPostscriptNameChars, '');
  return str.length > 63 ? str.substring(0, 63) : str;
}

Uint8List createNameTable(String name, [List<List<String?>>? proto]) {
  proto ??= [<String?>[], <String?>[]]; // no strings and unicode strings

  String protoAt(int list, int index, String fallback) {
    final values = proto![list];
    final value = index < values.length ? values[index] : null;
    return value == null || value.isEmpty ? fallback : value;
  }

  final strings = <String>[
    protoAt(0, 0, 'Original licence'), // 0.Copyright
    protoAt(0, 1, name), // 1.Font family
    protoAt(0, 2, 'Unknown'), // 2.Font subfamily (font weight)
    protoAt(0, 3, 'uniqueID'), // 3.Unique ID
    protoAt(0, 4, name), // 4.Full font name
    protoAt(0, 5, 'Version 0.11'), // 5.Version
    protoAt(0, 6, createPostscriptName(name)), // 6.Postscript name
    protoAt(0, 7, 'Unknown'), // 7.Trademark
    protoAt(0, 8, 'Unknown'), // 8.Manufacturer
    protoAt(0, 9, 'Unknown'), // 9.Designer
  ];
  final stringsBytes = strings.map(stringToBytes).toList();

  // Mac want 1-byte per character strings while Windows want
  // 2-bytes per character, so duplicate the names table
  final stringsUnicodeBytes = <Uint8List>[];
  String str;
  for (var i = 0, ii = strings.length; i < ii; i++) {
    str = protoAt(1, i, strings[i]);

    final strUnicode = TrueTypeTableBuilder(exactLength: str.length * 2);
    for (var j = 0, jj = str.length; j < jj; j++) {
      strUnicode.setInt16(str.codeUnitAt(j));
    }
    stringsUnicodeBytes.add(strUnicode.data);
  }

  final namesBytes = [stringsBytes, stringsUnicodeBytes];
  const platformsBytes = [
    [0x00, 0x01],
    [0x00, 0x03],
  ];
  const encodingsBytes = [
    [0x00, 0x00],
    [0x00, 0x01],
  ];
  const languagesBytes = [
    [0x00, 0x00],
    [0x04, 0x09],
  ];

  // Build the name records field
  final nameRecords = <Uint8List>[];
  var strOffset = 0;
  for (var i = 0, ii = platformsBytes.length; i < ii; i++) {
    final strs = namesBytes[i];
    for (var j = 0, jj = strs.length; j < jj; j++) {
      final strBytes = strs[j];
      final nameRecord = TrueTypeTableBuilder(
        exactLength: 6 +
            platformsBytes[i].length +
            encodingsBytes[i].length +
            languagesBytes[i].length,
      );
      nameRecord.setArray(platformsBytes[i]); // platform ID
      nameRecord.setArray(encodingsBytes[i]); // encoding ID
      nameRecord.setArray(languagesBytes[i]); // language ID
      nameRecord.setInt16(j); // name ID
      nameRecord.setInt16(strBytes.length);
      nameRecord.setInt16(strOffset);

      nameRecords.add(nameRecord.data);
      strOffset += strBytes.length;
    }
  }

  final namesRecordCount = stringsBytes.length * platformsBytes.length;
  int sumLength(List<Uint8List> arrays) =>
      arrays.fold<int>(0, (sum, arr) => sum + arr.length);
  final nameTable = TrueTypeTableBuilder(
    exactLength: 6 +
        sumLength(nameRecords) +
        sumLength(stringsBytes) +
        sumLength(stringsUnicodeBytes),
  );
  nameTable.skip(2); // format, skip redundant "\x00\x00"
  nameTable.setInt16(namesRecordCount); // Number of names Record
  nameTable.setInt16(namesRecordCount * 12 + 6); // Storage
  for (final arr in nameRecords) {
    nameTable.setArray(arr);
  }
  for (final arr in stringsBytes) {
    nameTable.setArray(arr);
  }
  for (final arr in stringsUnicodeBytes) {
    nameTable.setArray(arr);
  }
  return nameTable.data;
}

// ---------------------------------------------------------------------------
// OpenType file reading helpers (nested functions of `checkAndRepair` in
// PDF.js, exposed here for testing and reuse).
// ---------------------------------------------------------------------------

const List<String> validOpenTypeTables = [
  'OS/2',
  'cmap',
  'head',
  'hhea',
  'hmtx',
  'maxp',
  'name',
  'post',
  'loca',
  'glyf',
  'fpgm',
  'prep',
  'cvt ',
  'CFF ',
];

Map<String, OpenTypeTable?> readOpenTypeTables(
  BaseStream file,
  int numTables,
) {
  final tables = <String, OpenTypeTable?>{
    'OS/2': null,
    'cmap': null,
    'head': null,
    'hhea': null,
    'hmtx': null,
    'maxp': null,
    'name': null,
    'post': null,
  };

  for (var i = 0; i < numTables; i++) {
    final table = readTableEntry(file);
    if (!validOpenTypeTables.contains(table.tag)) {
      continue; // skipping table if it's not a required or optional table
    }
    if (table.length == 0) {
      continue; // skipping empty tables
    }
    tables[table.tag] = table;
  }
  return tables;
}

OpenTypeTable readTableEntry(BaseStream file) {
  final tag = file.getString(4);

  final checksum = _readUint32(file);
  final offset = _readUint32(file);
  final length = _readUint32(file);

  // Read the table associated data
  final previousPosition = file.pos;
  file.pos = _streamStart(file);
  file.skip(offset);
  final data = file.getBytes(length);
  file.pos = previousPosition;

  if (tag == 'head') {
    // clearing checksum adjustment
    _setByte(data, 8, 0);
    _setByte(data, 9, 0);
    _setByte(data, 10, 0);
    _setByte(data, 11, 0);
    if (data.length > 17) {
      data[17] |= 0x20; // Set font optimized for cleartype flag.
    }
  }

  return OpenTypeTable(
    tag: tag,
    checksum: checksum,
    length: length,
    offset: offset,
    data: data,
  );
}

OpenTypeHeader readOpenTypeHeader(BaseStream ttf) {
  return OpenTypeHeader(
    version: ttf.getString(4),
    numTables: ttf.getUint16(),
    searchRange: ttf.getUint16(),
    entrySelector: ttf.getUint16(),
    rangeShift: ttf.getUint16(),
  );
}

TrueTypeCollectionHeader readTrueTypeCollectionHeader(BaseStream ttc) {
  final ttcTag = ttc.getString(4);
  assert_(ttcTag == 'ttcf', 'Must be a TrueType Collection font.');

  final majorVersion = ttc.getUint16();
  final minorVersion = ttc.getUint16();
  final numFonts = _readUint32(ttc);
  final offsetTable = <int>[];
  for (var i = 0; i < numFonts; i++) {
    offsetTable.add(_readUint32(ttc));
  }

  switch (majorVersion) {
    case 1:
      return TrueTypeCollectionHeader(
        ttcTag: ttcTag,
        majorVersion: majorVersion,
        minorVersion: minorVersion,
        numFonts: numFonts,
        offsetTable: offsetTable,
      );
    case 2:
      return TrueTypeCollectionHeader(
        ttcTag: ttcTag,
        majorVersion: majorVersion,
        minorVersion: minorVersion,
        numFonts: numFonts,
        offsetTable: offsetTable,
        dsigTag: _readUint32(ttc),
        dsigLength: _readUint32(ttc),
        dsigOffset: _readUint32(ttc),
      );
  }
  throw FormatError('Invalid TrueType Collection majorVersion: $majorVersion.');
}

TrueTypeCollectionFontData readTrueTypeCollectionData(
  BaseStream ttc,
  String fontName,
) {
  final header = readTrueTypeCollectionHeader(ttc);
  final numFonts = header.numFonts, offsetTable = header.offsetTable;
  final fontNameParts = fontName.split('+');
  ({String name, TrueTypeCollectionFontData data})? fallbackData;

  for (var i = 0; i < numFonts; i++) {
    ttc.pos = _streamStart(ttc) + offsetTable[i];
    final potentialHeader = readOpenTypeHeader(ttc);
    final potentialTables = readOpenTypeTables(ttc, potentialHeader.numTables);

    final potentialNameTable = potentialTables['name'];
    if (potentialNameTable == null) {
      throw FormatError(
        'TrueType Collection font must contain a "name" table.',
      );
    }
    final nameTable = readNameTable(ttc, potentialNameTable).names;

    for (var j = 0, jj = nameTable.length; j < jj; j++) {
      for (var k = 0, kk = nameTable[j].length; k < kk; k++) {
        final nameEntry = nameTable[j][k]?.replaceAll(RegExp(r'\s'), '');
        if (nameEntry == null || nameEntry.isEmpty) {
          continue;
        }
        if (nameEntry == fontName) {
          return TrueTypeCollectionFontData(
            header: potentialHeader,
            tables: potentialTables,
          );
        }
        if (fontNameParts.length < 2) {
          continue;
        }
        for (final part in fontNameParts) {
          if (nameEntry == part) {
            fallbackData = (
              name: part,
              data: TrueTypeCollectionFontData(
                header: potentialHeader,
                tables: potentialTables,
              ),
            );
          }
        }
      }
    }
  }
  if (fallbackData != null) {
    warn(
      'TrueType Collection does not contain "$fontName" font, '
      'falling back to "${fallbackData.name}" font instead.',
    );
    return fallbackData.data;
  }
  throw FormatError('TrueType Collection does not contain "$fontName" font.');
}

NameTableData readNameTable(BaseStream font, OpenTypeTable nameTable) {
  final start = _streamStart(font) + nameTable.offset;
  font.pos = start;

  final names = <List<String?>>[<String?>[], <String?>[]];
  final records = <NameRecord>[];
  final length = nameTable.length, end = start + length;
  final format = font.getUint16();
  const format0HeaderLength = 6;
  if (format != 0 || length < format0HeaderLength) {
    // unsupported name table format or table "too" small
    return NameTableData(names, records);
  }
  final numRecords = font.getUint16();
  final stringsStart = font.getUint16();
  const nameRecordLength = 12;

  for (var i = 0; i < numRecords && font.pos + nameRecordLength <= end; i++) {
    final r = NameRecord(
      platform: font.getUint16(),
      encoding: font.getUint16(),
      language: font.getUint16(),
      name: font.getUint16(),
      length: font.getUint16(),
      offset: font.getUint16(),
    );
    // using only Macintosh and Windows platform/encoding names
    if (isMacNameRecord(r) || isWinNameRecord(r)) {
      records.add(r);
    }
  }
  for (var i = 0, ii = records.length; i < ii; i++) {
    final record = records[i];
    if (record.length <= 0) {
      continue; // Nothing to process, ignoring.
    }
    final pos = start + stringsStart + record.offset;
    if (pos + record.length > end) {
      continue; // outside of name table, ignoring
    }
    font.pos = pos;
    final nameIndex = record.name;
    if (record.encoding != 0) {
      // unicode
      final str = StringBuffer();
      for (var j = 0, jj = record.length; j < jj; j += 2) {
        str.writeCharCode(font.getUint16() & 0xffff);
      }
      _setListAt(names[1], nameIndex, str.toString());
    } else {
      _setListAt(names[0], nameIndex, font.getString(record.length));
    }
  }
  return NameTableData(names, records);
}

// ---------------------------------------------------------------------------
// The remaining nested helper functions of `Font.checkAndRepair`.
// ---------------------------------------------------------------------------

typedef _CmapMapping = ({int charCode, int glyphId});

typedef _CmapTable = ({
  int platformId,
  int encodingId,
  List<_CmapMapping> mappings,
  bool hasShortCmap,
});

const _CmapTable _emptyCmapTable = (
  platformId: -1,
  encodingId: -1,
  mappings: <_CmapMapping>[],
  hasShortCmap: false,
);

/// Read the appropriate subtable from the cmap according to 9.6.6.4 from
/// PDF spec
_CmapTable _readCmapTable(
  OpenTypeTable? cmap,
  BaseStream file,
  bool isSymbolicFont,
  bool hasEncoding,
) {
  if (cmap == null) {
    warn('No cmap table available.');
    return _emptyCmapTable;
  }
  var start = _streamStart(file) + cmap.offset;
  file.pos = start;

  file.skip(2); // version
  final numTables = file.getUint16();

  ({int platformId, int encodingId, int offset})? potentialTable;
  var canBreak = false;
  // There's an order of preference in terms of which cmap subtable to
  // use:
  // - non-symbolic fonts the preference is a 3,1 table then a 1,0 table
  // - symbolic fonts the preference is a 3,0 table then a 1,0 table
  // The following takes advantage of the fact that the tables are sorted
  // to work.
  for (var i = 0; i < numTables; i++) {
    final platformId = file.getUint16();
    final encodingId = file.getUint16();
    final offset = _readUint32(file);
    var useTable = false;

    // Sometimes there are multiple of the same type of table. Default
    // to choosing the first table and skip the rest.
    if (potentialTable?.platformId == platformId &&
        potentialTable?.encodingId == encodingId) {
      continue;
    }

    if (platformId == 0 &&
        (encodingId == /* Unicode Default */ 0 ||
            encodingId == /* Unicode 1.1 */ 1 ||
            encodingId == /* Unicode BMP */ 3)) {
      useTable = true;
      // Continue the loop since there still may be a higher priority
      // table.
    } else if (platformId == 1 && encodingId == 0) {
      useTable = true;
      // Continue the loop since there still may be a higher priority
      // table.
    } else if (platformId == 3 &&
        encodingId == 1 &&
        (hasEncoding || potentialTable == null)) {
      useTable = true;
      if (!isSymbolicFont) {
        canBreak = true;
      }
    } else if (isSymbolicFont && platformId == 3 && encodingId == 0) {
      useTable = true;

      var correctlySorted = true;
      if (i < numTables - 1) {
        final nextBytes = file.peekBytes(2);
        final nextPlatformId =
            nextBytes.length == 2 ? int16(nextBytes[0], nextBytes[1]) : 0;
        if (nextPlatformId < platformId) {
          correctlySorted = false;
        }
      }
      if (correctlySorted) {
        canBreak = true;
      }
    }

    if (useTable) {
      potentialTable = (
        platformId: platformId,
        encodingId: encodingId,
        offset: offset,
      );
    }
    if (canBreak) {
      break;
    }
  }

  if (potentialTable != null) {
    file.pos = start + potentialTable.offset;
  }
  if (potentialTable == null || file.peekByte() == -1) {
    warn('Could not find a preferred cmap table.');
    return _emptyCmapTable;
  }

  final format = file.getUint16();
  var hasShortCmap = false;
  final mappings = <_CmapMapping>[];
  int j, glyphId;

  // TODO(mack): refactor this cmap subtable reading logic out
  if (format == 0) {
    file.skip(2 + 2); // length + language

    for (j = 0; j < 256; j++) {
      final index = file.getByte();
      if (index <= 0) {
        continue;
      }
      mappings.add((charCode: j, glyphId: index));
    }
    hasShortCmap = true;
  } else if (format == 2) {
    file.skip(2 + 2); // length + language

    final subHeaderKeys = <int>[];
    var maxSubHeaderKey = 0;
    // Read subHeaderKeys. If subHeaderKeys[i] === 0, then i is a
    // single-byte character. Otherwise, i is the first byte of a
    // multi-byte character, and the value is 8*index into
    // subHeaders.
    for (var i = 0; i < 256; i++) {
      final subHeaderKey = file.getUint16() >> 3;
      subHeaderKeys.add(subHeaderKey);
      maxSubHeaderKey = math.max(subHeaderKey, maxSubHeaderKey);
    }
    // Read subHeaders. The number of entries is determined
    // dynamically based on the subHeaderKeys found above.
    final subHeaders =
        <({int firstCode, int entryCount, int idDelta, int idRangePos})>[];
    for (var i = 0; i <= maxSubHeaderKey; i++) {
      final firstCode = file.getUint16();
      final entryCount = file.getUint16();
      final idDelta = signedInt16(file.getByte(), file.getByte());
      final pos = file.pos;
      final idRangePos = pos + file.getUint16();
      subHeaders.add((
        firstCode: firstCode,
        entryCount: entryCount,
        idDelta: idDelta,
        idRangePos: idRangePos,
      ));
    }
    for (var i = 0; i < 256; i++) {
      if (subHeaderKeys[i] == 0) {
        // i is a single-byte code.
        file.pos = subHeaders[0].idRangePos + 2 * i;
        glyphId = file.getUint16();
        mappings.add((charCode: i, glyphId: glyphId));
      } else {
        // i is the first byte of a two-byte code.
        final s = subHeaders[subHeaderKeys[i]];
        for (j = 0; j < s.entryCount; j++) {
          final charCode = (i << 8) + j + s.firstCode;
          file.pos = s.idRangePos + 2 * j;
          glyphId = file.getUint16();
          if (glyphId != 0) {
            glyphId = (glyphId + s.idDelta).remainder(65536);
          }
          mappings.add((charCode: charCode, glyphId: glyphId));
        }
      }
    }
  } else if (format == 4) {
    file.skip(2 + 2); // length + language

    // re-creating the table in format 4 since the encoding
    // might be changed
    final segCount = file.getUint16() >> 1;
    file.skip(6); // skipping range fields
    final ends = <int>[], starts = <int>[], deltas = <int>[];
    final offsetIndices = <int>[];
    int segIndex;
    for (segIndex = 0; segIndex < segCount; segIndex++) {
      ends.add(file.getUint16());
    }
    file.skip(2);
    for (segIndex = 0; segIndex < segCount; segIndex++) {
      starts.add(file.getUint16());
    }

    for (segIndex = 0; segIndex < segCount; segIndex++) {
      deltas.add(file.getUint16());
    }

    var offsetsCount = 0;
    int offsetIndex;
    for (segIndex = 0; segIndex < segCount; segIndex++) {
      final rangeOffset = file.getUint16();
      if (rangeOffset == 0) {
        offsetIndices.add(-1);
        continue;
      }

      offsetIndex = (rangeOffset >> 1) - (segCount - segIndex);
      offsetIndices.add(offsetIndex);
      offsetsCount = math.max(
        offsetsCount,
        offsetIndex + ends[segIndex] - starts[segIndex] + 1,
      );
    }

    final offsets = <int>[];
    for (j = 0; j < offsetsCount; j++) {
      offsets.add(file.getUint16());
    }

    for (segIndex = 0; segIndex < segCount; segIndex++) {
      start = starts[segIndex];
      final end = ends[segIndex];
      final delta = deltas[segIndex];
      offsetIndex = offsetIndices[segIndex];

      for (j = start; j <= end; j++) {
        if (j == 0xffff) {
          continue;
        }

        if (offsetIndex < 0) {
          glyphId = (j + delta) & 0xffff;
        } else {
          final k = offsetIndex + j - start;
          // An out-of-range offset is `undefined` in JavaScript, which
          // results in a zero glyph id (since `NaN & 0xffff === 0`).
          glyphId =
              k >= 0 && k < offsets.length ? (offsets[k] + delta) & 0xffff : 0;
        }
        mappings.add((charCode: j, glyphId: glyphId));
      }
    }
  } else if (format == 6) {
    file.skip(2 + 2); // length + language

    // Format 6 is a 2-bytes dense mapping, which means the font data
    // lives glue together even if they are pretty far in the unicode
    // table. (This looks weird, so I can have missed something), this
    // works on Linux but seems to fails on Mac so let's rewrite the
    // cmap table to a 3-1-4 style
    final firstCode = file.getUint16();
    final entryCount = file.getUint16();

    for (j = 0; j < entryCount; j++) {
      glyphId = file.getUint16();
      final charCode = firstCode + j;

      mappings.add((charCode: charCode, glyphId: glyphId));
    }
  } else if (format == 12) {
    file.skip(2 + 4 + 4); // reserved + length + language

    final nGroups = _readUint32(file);
    for (j = 0; j < nGroups; j++) {
      final startCharCode = _readUint32(file);
      final endCharCode = _readUint32(file);
      var glyphCode = _readUint32(file);

      for (var charCode = startCharCode; charCode <= endCharCode; charCode++) {
        mappings.add((charCode: charCode, glyphId: glyphCode++));
      }
    }
  } else {
    warn('cmap table has unsupported format: $format');
    return _emptyCmapTable;
  }

  // removing duplicate entries
  _stableSort(mappings, (a, b) => a.charCode - b.charCode);
  final finalMappings = <_CmapMapping>[];
  final seenCharCodes = <int>{};
  for (final map in mappings) {
    final charCode = map.charCode;

    if (seenCharCodes.contains(charCode)) {
      continue;
    }
    seenCharCodes.add(charCode);
    finalMappings.add(map);
  }

  return (
    platformId: potentialTable.platformId,
    encodingId: potentialTable.encodingId,
    mappings: finalMappings,
    hasShortCmap: hasShortCmap,
  );
}

void _sanitizeMetrics(
  BaseStream file,
  OpenTypeTable? header,
  OpenTypeTable? metrics,
  OpenTypeTable? headTable,
  int numGlyphs,
  bool dupFirstEntry,
) {
  if (header == null) {
    // NOTE: PDF.js sets `metrics.data = null` here, however the missing
    // "hhea" table is rejected (below) by `checkAndRepair` regardless.
    return;
  }

  file.pos = _streamStart(file) + header.offset;
  file.pos += 4; // version
  file.pos += 2; // ascent
  file.pos += 2; // descent
  file.pos += 2; // linegap
  file.pos += 2; // adv_width_max
  file.pos += 2; // min_sb1
  file.pos += 2; // min_sb2
  file.pos += 2; // max_extent
  file.pos += 2; // caret_slope_rise
  file.pos += 2; // caret_slope_run
  final caretOffset = file.getUint16();
  file.pos += 8; // reserved
  file.pos += 2; // format
  var numOfMetrics = file.getUint16();

  if (caretOffset != 0) {
    if (headTable == null) {
      throw FormatError('Required "head" table is not found');
    }
    final macStyle =
        int16(_byteAt(headTable.data, 44), _byteAt(headTable.data, 45));
    if ((macStyle & 2) == 0) {
      // Suppress OTS warnings about the `caretOffset` in the hhea-table.
      _setByte(header.data, 22, 0);
      _setByte(header.data, 23, 0);
    }
  }

  if (numOfMetrics > numGlyphs) {
    info(
      'The numOfMetrics ($numOfMetrics) should not be '
      'greater than the numGlyphs ($numGlyphs).',
    );
    // Reduce numOfMetrics if it is greater than numGlyphs
    numOfMetrics = numGlyphs;
    _setByte(header.data, 34, (numOfMetrics & 0xff00) >> 8);
    _setByte(header.data, 35, numOfMetrics & 0x00ff);
  }

  if (metrics == null) {
    // `metrics.length` throws a `TypeError` in JavaScript.
    throw FormatError('Required "hmtx" table is not found');
  }
  final numOfSidebearings = numGlyphs - numOfMetrics;
  final numMissing =
      numOfSidebearings - ((metrics.length - numOfMetrics * 4) >> 1);

  if (numMissing > 0) {
    // For each missing glyph, we set both the width and lsb to 0 (zero).
    // Since we need to add two properties for each glyph, this explains
    // the use of |numMissing * 2| when initializing the typed array.
    final entries = Uint8List(metrics.length + numMissing * 2);
    entries.setRange(
      0,
      math.min(metrics.data.length, entries.length),
      metrics.data,
    );
    if (dupFirstEntry) {
      // Set the sidebearing value of the duplicated glyph.
      entries[metrics.length] = _byteAt(metrics.data, 2);
      entries[metrics.length + 1] = _byteAt(metrics.data, 3);
    }
    metrics.data = entries;
  }
}

({int length, int sizeOfInstructions}) _sanitizeGlyph(
  Uint8List source,
  int sourceStart,
  int sourceEnd,
  Uint8List dest,
  int destStart,
  bool hintsValid,
) {
  const emptyProfile = (length: 0, sizeOfInstructions: 0);
  if (sourceStart < 0 ||
      sourceStart >= source.length ||
      sourceEnd > source.length ||
      sourceEnd - sourceStart <= 12) {
    // If the offsets are wrong or the glyph is too small, remove it.
    return emptyProfile;
  }
  final glyf = Uint8List.sublistView(source, sourceStart, sourceEnd);
  int at(int index) => index < glyf.length ? glyf[index] : 0;

  // Sanitize the glyph bounding box.
  final xMin = signedInt16(glyf[2], glyf[3]);
  final yMin = signedInt16(glyf[4], glyf[5]);
  final xMax = signedInt16(glyf[6], glyf[7]);
  final yMax = signedInt16(glyf[8], glyf[9]);

  if (xMin > xMax) {
    writeSignedInt16(glyf, 2, xMax);
    writeSignedInt16(glyf, 6, xMin);
  }
  if (yMin > yMax) {
    writeSignedInt16(glyf, 4, yMax);
    writeSignedInt16(glyf, 8, yMin);
  }

  final contoursCount = signedInt16(glyf[0], glyf[1]);
  if (contoursCount < 0) {
    if (contoursCount < -1) {
      // OTS doesn't like contour count to be less than -1.
      // The glyph data offsets are very likely wrong and
      // having something lower than -1, very likely, implies
      // to have some garbage data.
      return emptyProfile;
    }
    // complex glyph, writing as is
    dest.setRange(destStart, destStart + glyf.length, glyf);
    return (length: glyf.length, sizeOfInstructions: 0);
  }

  int i, j = 10, flagsCount = 0;
  for (i = 0; i < contoursCount; i++) {
    final endPoint = (at(j) << 8) | at(j + 1);
    flagsCount = endPoint + 1;
    j += 2;
  }
  // skipping instructions
  final instructionsStart = j;
  final instructionsLength = (at(j) << 8) | at(j + 1);
  final sizeOfInstructions = instructionsLength;
  j += 2 + instructionsLength;
  final instructionsEnd = j;
  // validating flags
  var coordinatesLength = 0;
  for (i = 0; i < flagsCount; i++) {
    if (j >= glyf.length) {
      // Not enough data for the flags (reading `undefined` in JavaScript).
      return (length: 0, sizeOfInstructions: sizeOfInstructions);
    }
    final flag = glyf[j++];
    if ((flag & 0xc0) != 0) {
      // reserved flags must be zero, cleaning up
      glyf[j - 1] = flag & 0x3f;
    }
    var xLength = 2;
    if ((flag & 2) != 0) {
      xLength = 1;
    } else if ((flag & 16) != 0) {
      xLength = 0;
    }
    var yLength = 2;
    if ((flag & 4) != 0) {
      yLength = 1;
    } else if ((flag & 32) != 0) {
      yLength = 0;
    }
    final xyLength = xLength + yLength;
    coordinatesLength += xyLength;
    if ((flag & 8) != 0) {
      if (j >= glyf.length) {
        return (length: 0, sizeOfInstructions: sizeOfInstructions);
      }
      final repeat = glyf[j++];
      if (repeat == 0) {
        // The repeat count should be non-zero when the repeat flag is set.
        glyf[j - 1] ^= 8;
      }
      i += repeat;
      coordinatesLength += repeat * xyLength;
    }
  }
  // glyph without coordinates will be rejected
  if (coordinatesLength == 0) {
    return (length: 0, sizeOfInstructions: sizeOfInstructions);
  }
  var glyphDataLength = j + coordinatesLength;
  if (glyphDataLength > glyf.length) {
    // not enough data for coordinates
    return (length: 0, sizeOfInstructions: sizeOfInstructions);
  }
  if (!hintsValid && instructionsLength > 0) {
    dest.setRange(destStart, destStart + instructionsStart, glyf);
    dest.setRange(
      destStart + instructionsStart,
      destStart + instructionsStart + 2,
      const [0, 0],
    );
    dest.setRange(
      destStart + instructionsStart + 2,
      destStart + instructionsStart + 2 + glyphDataLength - instructionsEnd,
      glyf,
      instructionsEnd,
    );
    glyphDataLength -= instructionsLength;
    if (glyf.length - glyphDataLength > 3) {
      glyphDataLength = (glyphDataLength + 3) & ~3;
    }
    return (length: glyphDataLength, sizeOfInstructions: sizeOfInstructions);
  }
  if (glyf.length - glyphDataLength > 3) {
    // truncating and aligning to 4 bytes the long glyph data
    glyphDataLength = (glyphDataLength + 3) & ~3;
    dest.setRange(destStart, destStart + glyphDataLength, glyf);
    return (length: glyphDataLength, sizeOfInstructions: sizeOfInstructions);
  }
  // glyph data is fine
  dest.setRange(destStart, destStart + glyf.length, glyf);
  return (length: glyf.length, sizeOfInstructions: sizeOfInstructions);
}

void _sanitizeHead(OpenTypeTable head, int numGlyphs, int locaLength) {
  final data = head.data;

  // Validate version:
  // Should always be 0x00010000
  if (data.length < 4) {
    // `DataView.getInt32` throws a `RangeError` in JavaScript.
    throw RangeError('Invalid "head" table length: ${data.length}.');
  }
  final view = head.view;
  final version = view.getInt32(0);
  if (version >> 16 != 1) {
    info('Attempting to fix invalid version in head table: $version');
    view.setInt32(0, 0x00010000);
  }

  if (data.length < 52) {
    // `indexToLocFormat` is `NaN` in JavaScript, which isn't fixed below.
    return;
  }
  final indexToLocFormat = signedInt16(data[50], data[51]);
  if (indexToLocFormat < 0 || indexToLocFormat > 1) {
    info(
      'Attempting to fix invalid indexToLocFormat in head table: '
      '$indexToLocFormat',
    );

    // The value of indexToLocFormat should be 0 if the loca table
    // consists of short offsets, and should be 1 if the loca table
    // consists of long offsets.
    //
    // The number of entries in the loca table should be numGlyphs + 1.
    //
    // Using this information, we can work backwards to deduce if the
    // size of each offset in the loca table, and thus figure out the
    // appropriate value for indexToLocFormat.

    final numGlyphsPlusOne = numGlyphs + 1;
    if (locaLength == numGlyphsPlusOne << 1) {
      // 0x0000 indicates the loca table consists of short offsets
      data[50] = 0;
      data[51] = 0;
    } else if (locaLength == numGlyphsPlusOne << 2) {
      // 0x0001 indicates the loca table consists of long offsets
      data[50] = 0;
      data[51] = 1;
    } else {
      throw FormatError(
        'Could not fix indexToLocFormat: $indexToLocFormat',
      );
    }
  }
}

({Set<int> missingGlyphs, int maxSizeOfInstructions}) _sanitizeGlyphLocations(
  OpenTypeTable loca,
  OpenTypeTable glyf,
  int numGlyphs,
  bool isGlyphLocationsLong,
  bool hintsValid,
  bool dupFirstEntry,
  int maxSizeOfInstructions,
) {
  final int itemSize;
  final int Function(Uint8List data, int offset) itemDecode;
  final void Function(Uint8List data, int offset, int value) itemEncode;
  if (isGlyphLocationsLong) {
    itemSize = 4;
    itemDecode = (data, offset) => ((data[offset] << 24) |
            (data[offset + 1] << 16) |
            (data[offset + 2] << 8) |
            data[offset + 3])
        .toSigned(32);
    itemEncode = (data, offset, value) {
      data[offset] = (value >>> 24) & 0xff;
      data[offset + 1] = (value >> 16) & 0xff;
      data[offset + 2] = (value >> 8) & 0xff;
      data[offset + 3] = value & 0xff;
    };
  } else {
    itemSize = 2;
    itemDecode =
        (data, offset) => (data[offset] << 9) | (data[offset + 1] << 1);
    itemEncode = (data, offset, value) {
      data[offset] = (value >> 9) & 0xff;
      data[offset + 1] = (value >> 1) & 0xff;
    };
  }
  // The first glyph is duplicated.
  final numGlyphsOut = dupFirstEntry ? numGlyphs + 1 : numGlyphs;
  final locaDataSize = itemSize * (1 + numGlyphsOut);
  // Resize loca table to account for duplicated glyph.
  final locaData = Uint8List(locaDataSize);
  locaData.setRange(
    0,
    math.min(locaDataSize, loca.data.length),
    loca.data,
  );
  loca.data = locaData;
  // removing the invalid glyphs
  final oldGlyfData = glyf.data;
  final oldGlyfDataLength = oldGlyfData.length;
  final newGlyfData = Uint8List(oldGlyfDataLength);

  // The spec says the offsets should be in ascending order, however
  // this is not true for some fonts or they use the offset of 0 to mark a
  // glyph as missing. OTS requires the offsets to be in order and not to
  // be zero, so we must sort and rebuild the loca table and potentially
  // re-arrange the glyf data.
  int i;
  final locaEntries = <_LocaEntry>[];
  // There are numGlyphs + 1 loca table entries.
  for (var i = 0, j = 0; i < numGlyphs + 1; i++, j += itemSize) {
    var offset = itemDecode(locaData, j);
    if (offset > oldGlyfDataLength) {
      offset = oldGlyfDataLength;
    }
    locaEntries.add(_LocaEntry(i, offset));
  }
  _stableSort(locaEntries, (a, b) => a.offset - b.offset);
  // Now the offsets are sorted, calculate the end offset of each glyph.
  // The last loca entry's endOffset is not calculated since it's the end
  // of the data and will be stored on the previous entry's endOffset.
  for (i = 0; i < numGlyphs; i++) {
    locaEntries[i].endOffset = locaEntries[i + 1].offset;
  }
  // Re-sort so glyphs aren't out of order.
  _stableSort(locaEntries, (a, b) => a.index - b.index);
  // Calculate the endOffset of the "first" glyph correctly when there are
  // *multiple* empty ones at the start of the data (fixes issue14618.pdf).
  for (i = 0; i < numGlyphs; i++) {
    final entry = locaEntries[i];
    if (entry.offset != 0 || entry.endOffset != 0) {
      break;
    }
    final nextOffset = locaEntries[i + 1].offset;
    if (nextOffset == 0) {
      continue;
    }
    locaEntries[i].endOffset = nextOffset;
    break;
  }

  // If the last offset is 0 in the loca table then we can't compute the
  // endOffset for the last glyph. So in such a case we set the endOffset
  // to the end of the data (fixes issue #17671).
  if (locaEntries.length >= 2) {
    final last = locaEntries[locaEntries.length - 2];
    if (last.offset != 0 && last.endOffset == 0) {
      last.endOffset = oldGlyfDataLength;
    }
  }

  final missingGlyphs = <int>{};
  var writeOffset = 0;
  itemEncode(locaData, 0, writeOffset);
  for (var i = 0, j = itemSize; i < numGlyphs; i++, j += itemSize) {
    final glyphProfile = _sanitizeGlyph(
      oldGlyfData,
      locaEntries[i].offset,
      locaEntries[i].endOffset,
      newGlyfData,
      writeOffset,
      hintsValid,
    );
    final newLength = glyphProfile.length;
    if (newLength == 0) {
      missingGlyphs.add(i);
    }
    if (glyphProfile.sizeOfInstructions > maxSizeOfInstructions) {
      maxSizeOfInstructions = glyphProfile.sizeOfInstructions;
    }
    writeOffset += newLength;
    itemEncode(locaData, j, writeOffset);
  }

  if (writeOffset == 0) {
    // glyf table cannot be empty -- redoing the glyf and loca tables
    // to have single glyph with one point
    final simpleGlyph = Uint8List.fromList([
      0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 49, 0, //
    ]);
    for (var i = 0, j = itemSize; i < numGlyphsOut; i++, j += itemSize) {
      itemEncode(locaData, j, simpleGlyph.length);
    }
    glyf.data = simpleGlyph;
  } else if (dupFirstEntry) {
    // Browsers will not display a glyph at position 0. Typically glyph 0
    // is notdef, but a number of fonts put a valid glyph there so it must
    // be duplicated and appended.
    final firstEntryLength = itemDecode(locaData, itemSize);
    if (newGlyfData.length > firstEntryLength + writeOffset) {
      glyf.data = Uint8List.sublistView(
        newGlyfData,
        0,
        firstEntryLength + writeOffset,
      );
    } else {
      glyf.data = Uint8List(firstEntryLength + writeOffset);
      glyf.data.setRange(0, writeOffset, newGlyfData);
    }
    glyf.data.setRange(
      writeOffset,
      writeOffset + firstEntryLength,
      newGlyfData,
    );
    itemEncode(
      loca.data,
      locaData.length - itemSize,
      writeOffset + firstEntryLength,
    );
  } else {
    glyf.data = Uint8List.sublistView(newGlyfData, 0, writeOffset);
  }
  return (
    missingGlyphs: missingGlyphs,
    maxSizeOfInstructions: maxSizeOfInstructions,
  );
}

class _LocaEntry {
  _LocaEntry(this.index, this.offset);

  final int index;
  final int offset;
  int endOffset = 0;
}

bool _readPostScriptTable(
  BaseStream font,
  OpenTypeTable post,
  Map<String, dynamic> propertiesObj,
  int maxpNumGlyphs,
) {
  final start = _streamStart(font) + post.offset;
  font.pos = start;

  final length = post.length, end = start + length;
  final version = _readUint32(font);
  // skip rest to the tables
  font.skip(28);

  List<String?>? glyphNames;
  var valid = true;
  int i;

  switch (version) {
    case 0x00010000:
      glyphNames = MacStandardGlyphOrdering;
      break;
    case 0x00020000:
      final numGlyphs = font.getUint16();
      if (numGlyphs != maxpNumGlyphs) {
        valid = false;
        break;
      }
      final glyphNameIndexes = <int>[];
      for (i = 0; i < numGlyphs; ++i) {
        final index = font.getUint16();
        if (index >= 32768) {
          valid = false;
          break;
        }
        glyphNameIndexes.add(index);
      }
      if (!valid) {
        break;
      }
      final customNames = <String>[];
      while (font.pos < end) {
        final strLen = font.getByte();
        if (strLen < 0) {
          break; // End of the font data.
        }
        final str = font.getString(strLen);
        customNames.add(str);
      }
      glyphNames = <String?>[];
      for (i = 0; i < numGlyphs; ++i) {
        final j = glyphNameIndexes[i];
        if (j < 258) {
          glyphNames.add(MacStandardGlyphOrdering[j]);
          continue;
        }
        glyphNames
            .add(j - 258 < customNames.length ? customNames[j - 258] : null);
      }
      break;
    case 0x00030000:
      break;
    default:
      warn('Unknown/unsupported post table version $version');
      valid = false;
      final defaultEncoding = propertiesObj['defaultEncoding'];
      if (defaultEncoding is List) {
        glyphNames = defaultEncoding.cast<String?>();
      }
      break;
  }
  if (glyphNames == null) {
    propertiesObj.remove('glyphNames');
  } else {
    propertiesObj['glyphNames'] = glyphNames;
  }
  return valid;
}

const List<int> _ttOpsStackDeltas = [
  0, 0, 0, 0, 0, 0, 0, 0, -2, -2, -2, -2, 0, 0, -2, -5, // 0x00
  -1, -1, -1, -1, -1, -1, -1, -1, 0, 0, -1, 0, -1, -1, -1, -1, // 0x10
  1, -1, -999, 0, 1, 0, -1, -2, 0, -1, -2, -1, -1, 0, -1, -1, // 0x20
  0, 0, -999, -999, -1, -1, -1, -1, -2, -999, -2, -2, -999, 0, -2, -2, // 0x30
  0, 0, -2, 0, -2, 0, 0, 0, -2, -1, -1, 1, 1, 0, 0, -1, // 0x40
  -1, -1, -1, -1, -1, -1, 0, 0, -1, 0, -1, -1, 0, -999, -1, -1, // 0x50
  -1, -1, -1, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 0x60
  -2, -999, -999, -999, -999, -999, -1, -1, -2, -2, 0, 0, 0, 0, -1, -1, // 0x70
  -999, -2, -2, 0, 0, -1, -2, -2, 0, 0, 0, -1, -1, -1, -2, // 0x80
];
// 0xC0-DF == -1 and 0xE0-FF == -2

class _TTProgramCounter {
  _TTProgramCounter(this.data, this.i, [this.stackTop = 0]);

  final Uint8List data;
  final int i;
  final int stackTop;
}

class _TTContext {
  /// Keyed by the function id; a `null` key corresponds to the `NaN` (or
  /// `undefined`) function id of the JavaScript implementation.
  final Map<int?, _TTProgramCounter> functionsDefined = {};
  final Set<int> functionsUsed = {};
  final Map<int, int> functionsStackDeltas = {};
  bool tooComplexToFollowFunctions = false;
  bool hintsValid = true;

  /// Mirrors the `length` of the (sparse) JavaScript arrays.
  static int _jsLength(Iterable<int?> keys) {
    var length = 0;
    for (final key in keys) {
      if (key != null && key >= 0 && key + 1 > length) {
        length = key + 1;
      }
    }
    return length;
  }

  int get functionsDefinedLength => _jsLength(functionsDefined.keys);

  int get functionsUsedLength => _jsLength(functionsUsed);
}

/// Converts a (possibly `NaN`, i.e. `null`) stack value to a function id.
int? _ttFunctionId(num? value) =>
    value != null && value.isFinite && value == value.truncate()
        ? value.toInt()
        : null;

void _sanitizeTTProgram(OpenTypeTable table, _TTContext ttContext) {
  var data = table.data;
  var i = 0;
  int n;
  int? funcId;
  _TTProgramCounter? pc;
  var lastEndf = 0, lastDeff = 0;
  // `null` entries correspond to `NaN` (or `undefined`) in JavaScript.
  final stack = <num?>[];
  final callstack = <_TTProgramCounter>[];
  final functionsCalled = <int?>[];
  var tooComplexToFollowFunctions = ttContext.tooComplexToFollowFunctions;
  var inFDEF = false, ifLevel = 0, inELSE = 0;
  // Reading past the end of the data yields `undefined` in JavaScript.
  int? at(int index) => index < data.length ? data[index] : null;
  num? lastValue() => stack.isEmpty ? null : stack.last;
  num? pop() => stack.isEmpty ? null : stack.removeLast();
  var invalidPosition = false;

  for (final ii = data.length; i < ii;) {
    final op = data[i++];
    // The TrueType instruction set docs can be found at
    // https://developer.apple.com/fonts/TTRefMan/RM05/Chap5.html
    if (op == 0x40) {
      // NPUSHB - pushes n bytes
      final count = at(i++);
      if (count == null) {
        invalidPosition = true; // `i += undefined` is `NaN` in JavaScript.
        break;
      }
      n = count;
      if (inFDEF || inELSE != 0) {
        i += n;
      } else {
        for (var j = 0; j < n; j++) {
          stack.add(at(i++));
        }
      }
    } else if (op == 0x41) {
      // NPUSHW - pushes n words
      final count = at(i++);
      if (count == null) {
        invalidPosition = true;
        break;
      }
      n = count;
      if (inFDEF || inELSE != 0) {
        i += n * 2;
      } else {
        for (var j = 0; j < n; j++) {
          final b0 = at(i++), b1 = at(i++);
          stack.add(b0 == null || b1 == null ? null : signedInt16(b0, b1));
        }
      }
    } else if ((op & 0xf8) == 0xb0) {
      // PUSHB - pushes bytes
      n = op - 0xb0 + 1;
      if (inFDEF || inELSE != 0) {
        i += n;
      } else {
        for (var j = 0; j < n; j++) {
          stack.add(at(i++));
        }
      }
    } else if ((op & 0xf8) == 0xb8) {
      // PUSHW - pushes words
      n = op - 0xb8 + 1;
      if (inFDEF || inELSE != 0) {
        i += n * 2;
      } else {
        for (var j = 0; j < n; j++) {
          final b0 = at(i++), b1 = at(i++);
          stack.add(b0 == null || b1 == null ? null : signedInt16(b0, b1));
        }
      }
    } else if (op == 0x2b && !tooComplexToFollowFunctions) {
      // CALL
      if (!inFDEF && inELSE == 0) {
        // collecting information about which functions are used
        final value = lastValue();
        funcId = _ttFunctionId(value);
        if (value == null || value.isNaN) {
          info('TT: CALL empty stack (or invalid entry).');
        } else {
          if (funcId != null) {
            ttContext.functionsUsed.add(funcId);
          }
          if (funcId != null &&
              ttContext.functionsStackDeltas.containsKey(funcId)) {
            final newStackLength =
                stack.length + ttContext.functionsStackDeltas[funcId]!;
            if (newStackLength < 0) {
              warn('TT: CALL invalid functions stack delta.');
              ttContext.hintsValid = false;
              return;
            }
            if (newStackLength < stack.length) {
              stack.length = newStackLength;
            } else {
              while (stack.length < newStackLength) {
                stack.add(null);
              }
            }
          } else if (funcId != null &&
              ttContext.functionsDefined.containsKey(funcId) &&
              !functionsCalled.contains(funcId)) {
            callstack.add(_TTProgramCounter(data, i, stack.length - 1));
            functionsCalled.add(funcId);
            pc = ttContext.functionsDefined[funcId];
            if (pc == null) {
              warn('TT: CALL non-existent function');
              ttContext.hintsValid = false;
              return;
            }
            data = pc.data;
            i = pc.i;
          }
        }
      }
    } else if (op == 0x2c && !tooComplexToFollowFunctions) {
      // FDEF
      if (inFDEF || inELSE != 0) {
        warn('TT: nested FDEFs not allowed');
        tooComplexToFollowFunctions = true;
      }
      inFDEF = true;
      // collecting information about which functions are defined
      lastDeff = i;
      funcId = _ttFunctionId(pop());
      ttContext.functionsDefined[funcId] = _TTProgramCounter(data, i);
    } else if (op == 0x2d) {
      // ENDF - end of function
      if (inFDEF) {
        inFDEF = false;
        lastEndf = i;
      } else {
        pc = callstack.isEmpty ? null : callstack.removeLast();
        if (pc == null) {
          warn('TT: ENDF bad stack');
          ttContext.hintsValid = false;
          return;
        }
        funcId = functionsCalled.isEmpty ? null : functionsCalled.removeLast();
        data = pc.data;
        i = pc.i;
        if (funcId != null) {
          ttContext.functionsStackDeltas[funcId] = stack.length - pc.stackTop;
        }
      }
    } else if (op == 0x89) {
      // IDEF - instruction definition
      if (inFDEF || inELSE != 0) {
        warn('TT: nested IDEFs not allowed');
        tooComplexToFollowFunctions = true;
      }
      inFDEF = true;
      // recording it as a function to track ENDF
      lastDeff = i;
    } else if (op == 0x58) {
      // IF
      ++ifLevel;
    } else if (op == 0x1b) {
      // ELSE
      inELSE = ifLevel;
    } else if (op == 0x59) {
      // EIF
      if (inELSE == ifLevel) {
        inELSE = 0;
      }
      --ifLevel;
    } else if (op == 0x1c) {
      // JMPR
      if (!inFDEF && inELSE == 0) {
        final offset = lastValue();
        // only jumping forward to prevent infinite loop
        if (offset != null && offset > 0) {
          i += offset.toInt() - 1;
        }
      }
    }
    // Adjusting stack not exactly, but just enough to get function id
    if (!inFDEF && inELSE == 0) {
      var stackDelta = 0;
      if (op <= 0x8e) {
        stackDelta = _ttOpsStackDeltas[op];
      } else if (op >= 0xc0 && op <= 0xdf) {
        stackDelta = -1;
      } else if (op >= 0xe0) {
        stackDelta = -2;
      }
      if (op >= 0x71 && op <= 0x75) {
        final value = pop();
        if (value != null && !value.isNaN) {
          stackDelta = (-value * 2).toInt();
        }
      }
      while (stackDelta < 0 && stack.isNotEmpty) {
        stack.removeLast();
        stackDelta++;
      }
      while (stackDelta > 0) {
        stack.add(null); // pushing any number into stack
        stackDelta--;
      }
    }
  }
  ttContext.tooComplexToFollowFunctions = tooComplexToFollowFunctions;
  final content = <Uint8List>[data];
  if (!invalidPosition && i > data.length) {
    content.add(Uint8List(i - data.length));
  }
  if (lastDeff > lastEndf) {
    warn('TT: complementing a missing function tail');
    // new function definition started, but not finished
    // complete function by [CLEAR, ENDF]
    content.add(Uint8List.fromList([0x22, 0x2d]));
  }
  _foldTTTable(table, content);
}

void _checkInvalidFunctions(_TTContext ttContext, int maxFunctionDefs) {
  if (ttContext.tooComplexToFollowFunctions) {
    return;
  }
  if (ttContext.functionsDefinedLength > maxFunctionDefs) {
    warn('TT: more functions defined than expected');
    ttContext.hintsValid = false;
    return;
  }
  for (var j = 0, jj = ttContext.functionsUsedLength; j < jj; j++) {
    if (j > maxFunctionDefs) {
      warn('TT: invalid function id: $j');
      ttContext.hintsValid = false;
      return;
    }
    if (ttContext.functionsUsed.contains(j) &&
        !ttContext.functionsDefined.containsKey(j)) {
      warn('TT: undefined function: $j');
      ttContext.hintsValid = false;
      return;
    }
  }
}

void _foldTTTable(OpenTypeTable table, List<Uint8List> content) {
  if (content.length > 1) {
    // concatenating the content items
    var newLength = 0;
    for (var j = 0, jj = content.length; j < jj; j++) {
      newLength += content[j].length;
    }
    newLength = (newLength + 3) & ~3;
    final result = Uint8List(newLength);
    var pos = 0;
    for (var j = 0, jj = content.length; j < jj; j++) {
      result.setRange(pos, pos + content[j].length, content[j]);
      pos += content[j].length;
    }
    table.data = result;
    table.length = newLength;
  }
}

bool _sanitizeTTPrograms(
  OpenTypeTable? fpgm,
  OpenTypeTable? prep,
  OpenTypeTable? cvt,
  int maxFunctionDefs,
) {
  final ttContext = _TTContext();
  if (fpgm != null) {
    _sanitizeTTProgram(fpgm, ttContext);
  }
  if (prep != null) {
    _sanitizeTTProgram(prep, ttContext);
  }
  if (fpgm != null) {
    _checkInvalidFunctions(ttContext, maxFunctionDefs);
  }
  if (cvt != null && (cvt.length & 1) != 0) {
    final cvtData = Uint8List(cvt.length + 1);
    cvtData.setRange(0, math.min(cvt.data.length, cvt.length), cvt.data);
    cvt.data = cvtData;
  }
  return ttContext.hintsValid;
}

// The glyph map for ArialBlack differs slightly from the glyph map used for
// other well-known standard fonts. Hence we use this (incomplete) CID to GID
// mapping to adjust the glyph map for non-embedded ArialBlack fonts.
// NOTE: Ported from `getSupplementalGlyphMapForArialBlack` in standard_fonts.js.
const Map<int, int> _supplementalGlyphMapForArialBlack = {
  227: 322,
  264: 261,
  291: 346,
};

// The glyph map for Calibri (a Windows font) differs from the glyph map used
// in the standard fonts. Hence we use this (incomplete) CID to GID mapping to
// adjust the glyph map for non-embedded Calibri fonts.
// NOTE: Ported from `getSupplementalGlyphMapForCalibri` in standard_fonts.js.
const Map<int, int> _supplementalGlyphMapForCalibri = {
  1: 32,
  4: 65,
  5: 192,
  6: 193,
  9: 196,
  17: 66,
  18: 67,
  21: 268,
  24: 68,
  28: 69,
  29: 200,
  30: 201,
  32: 282,
  38: 70,
  39: 71,
  44: 72,
  47: 73,
  48: 204,
  49: 205,
  58: 74,
  60: 75,
  62: 76,
  68: 77,
  69: 78,
  75: 79,
  76: 210,
  80: 214,
  87: 80,
  89: 81,
  90: 82,
  92: 344,
  94: 83,
  97: 352,
  100: 84,
  104: 85,
  109: 220,
  115: 86,
  116: 87,
  121: 88,
  122: 89,
  124: 221,
  127: 90,
  129: 381,
  258: 97,
  259: 224,
  260: 225,
  263: 228,
  268: 261,
  271: 98,
  272: 99,
  273: 263,
  275: 269,
  282: 100,
  286: 101,
  287: 232,
  288: 233,
  290: 283,
  295: 281,
  296: 102,
  336: 103,
  346: 104,
  349: 105,
  350: 236,
  351: 237,
  361: 106,
  364: 107,
  367: 108,
  371: 322,
  373: 109,
  374: 110,
  381: 111,
  382: 242,
  383: 243,
  386: 246,
  393: 112,
  395: 113,
  396: 114,
  398: 345,
  400: 115,
  401: 347,
  403: 353,
  410: 116,
  437: 117,
  442: 252,
  448: 118,
  449: 119,
  454: 120,
  455: 121,
  457: 253,
  460: 122,
  462: 382,
  463: 380,
  853: 44,
  855: 58,
  856: 46,
  876: 47,
  878: 45,
  882: 45,
  894: 40,
  895: 41,
  896: 91,
  897: 93,
  923: 64,
  940: 163,
  1004: 48,
  1005: 49,
  1006: 50,
  1007: 51,
  1008: 52,
  1009: 53,
  1010: 54,
  1011: 55,
  1012: 56,
  1013: 57,
  1081: 37,
  1085: 43,
  1086: 45,
};

/// The data of a `seac` (standard encoding accented character) glyph, see
/// `Font.convert`.
class SeacInfo {
  const SeacInfo({
    required this.baseFontCharCode,
    required this.accentFontCharCode,
    required this.accentOffset,
  });

  final int baseFontCharCode;
  final int accentFontCharCode;

  /// A map with the `x` and `y` entries.
  final Map<String, num> accentOffset;
}

/// 'Font' is the class the outside world should use, it encapsulate all the
/// font decoding logics whatever type it is (assuming the font type is
/// supported).
///
/// The [properties] must be a `Map<String, dynamic>` (see the note at the top
/// of this file), which is amended during the font parsing.
class Font {
  Font(this.name, this.file, this.properties, [dynamic evaluatorOptions]) {
    final props = _propertiesMap(properties);
    psName = null;
    mimetype = null;
    disableFontFace = _get(evaluatorOptions, 'disableFontFace') == true;
    fontExtraProperties = _get(evaluatorOptions, 'fontExtraProperties') == true;

    loadedName = props['loadedName']?.toString();
    isType3Font = props['isType3Font'] == true;
    missingFile = false;
    cssFontInfo = props['cssFontInfo'];

    final flags = _int(props['flags']) ?? 0;
    var isSerifFont = (flags & FontFlags.Serif) != 0;
    // Fallback to checking the font name, in order to improve text-selection,
    // since the /Flags-entry is often wrong (fixes issue13845.pdf).
    if (!isSerifFont && !_truthy(props['isSimulatedFlags'])) {
      final stdFontMap = getStdFontMap(),
          nonStdFontMap = getNonStdFontMap(),
          serifFonts = getSerifFonts();
      for (final namePart in name.split('+')) {
        var fontName = normalizeFontName(namePart);
        fontName = stdFontMap[fontName] ?? nonStdFontMap[fontName] ?? fontName;
        fontName = fontName.split('-').first;
        if (serifFonts[fontName] == true) {
          isSerifFont = true;
          break;
        }
      }
    }
    this.isSerifFont = isSerifFont;

    isSymbolicFont = (flags & FontFlags.Symbolic) != 0;
    isMonospace = (flags & FontFlags.FixedPitch) != 0;

    String? type = props['type'] as String?;
    String? subtype = props['subtype'] as String?;
    this.type = type;
    this.subtype = subtype;
    // Upstream keeps a plain object; `getFontSubstitution` returns a typed
    // `FontSubstitutionInfo`, which the worker codec cannot send.
    final substitution = props['systemFontInfo'];
    this.systemFontInfo = substitution is FontSubstitutionInfo
        ? substitution.toMap()
        : substitution;

    final matches = RegExp(r'^InvalidPDFjsFont_(.*)_\d+$').firstMatch(name);
    isInvalidPDFjsFont = matches != null;
    if (isInvalidPDFjsFont) {
      fallbackName = matches!.group(1)!;
    } else if (isMonospace) {
      fallbackName = 'monospace';
    } else if (this.isSerifFont) {
      fallbackName = 'serif';
    } else {
      fallbackName = 'sans-serif';
    }

    final systemFontInfo = this.systemFontInfo;
    if (systemFontInfo is Map && _truthy(systemFontInfo['guessFallback'])) {
      // Once the fallback name is guessed, we don't want to guess it again.
      systemFontInfo['guessFallback'] = false;
      systemFontInfo['css'] = '${systemFontInfo['css']},$fallbackName';
    }

    differences = props['differences'] ?? <int, String>{};
    widths = (props['widths'] as Map?) ?? <dynamic, dynamic>{};
    defaultWidth = _num(props['defaultWidth']) ?? 0;
    composite = props['composite'] == true;
    cMap = props['cMap'] as CMap?;
    capHeight = (_num(props['capHeight']) ?? double.nan) / pdfGlyphSpaceUnits;
    ascent = (_num(props['ascent']) ?? double.nan) / pdfGlyphSpaceUnits;
    descent = (_num(props['descent']) ?? double.nan) / pdfGlyphSpaceUnits;
    lineHeight = ascent - descent;
    fontMatrix = props['fontMatrix'];
    bbox = props['bbox'];
    defaultEncoding = (props['defaultEncoding'] as List?) ?? standardEncoding;

    var toUnicode = props['toUnicode'] as BaseToUnicodeMap?;
    if (toUnicode == null) {
      // NOTE: The evaluator always provides a `toUnicode` map, however ensure
      // that the font and its properties share the same one.
      props['toUnicode'] = toUnicode = ToUnicodeMap();
    }
    this.toUnicode = toUnicode;
    toFontChar = <int, dynamic>{};

    if (props['type'] == 'Type3') {
      for (var charCode = 0; charCode < 256; charCode++) {
        toFontChar[charCode] = _or(
          _differenceAt(differences, charCode),
          charCode < defaultEncoding.length ? defaultEncoding[charCode] : null,
        );
      }
      return;
    }

    cidEncoding = props['cidEncoding']?.toString() ?? '';
    cidToGidMap = _cidToGidMap(props['cidToGidMap']) ?? <int, int>{};
    vertical = _truthy(props['vertical']);
    if (vertical) {
      vmetrics = props['vmetrics'];
      defaultVMetrics = props['defaultVMetrics'];
    }

    final file = this.file;
    if (file == null || file.isEmpty) {
      if (file != null) {
        // Some bad PDF generators will include empty font files,
        // attempting to recover by assuming that no file exists.
        warn('Font file is empty in "$name" ($loadedName)');
      }
      fallbackToSystemFont(props);
      return;
    }

    // Parse the font file to determine the correct type/subtype, rather than
    // relying on the (often incorrect) data in the font dictionary; (see e.g.
    //  issue6782.pdf, issue7598.pdf, and issue9949.pdf).
    final fileType = getFontFileType(
      file,
      type: type,
      subtype: subtype,
      composite: composite,
    );
    type = fileType.type;
    subtype = fileType.subtype;

    if (type != this.type || subtype != this.subtype) {
      info(
        'Inconsistent font file Type/SubType, expected: '
        '${this.type}/${this.subtype} but found: $type/$subtype.',
      );
    }

    Uint8List data;
    try {
      switch (type) {
        case 'MMType1':
        case 'Type1':
        case 'CIDFontType0':
          if (type == 'MMType1') {
            info('MMType1 font ($name), falling back to Type1.');
          }
          mimetype = 'font/opentype';

          final Object cff = subtype == 'Type1C' || subtype == 'CIDFontType0C'
              ? CFFFont(file, props)
              : Type1Font(name, file, props);

          adjustWidths(props);

          // Wrap the CFF data inside an OTF font file
          data = convert(name, cff, props);
          break;

        case 'OpenType':
        case 'TrueType':
        case 'CIDFontType2':
          mimetype = 'font/opentype';

          // Repair the TrueType file. It is can be damaged in the point of
          // view of the sanitizer
          data = checkAndRepair(name, file, props);

          adjustWidths(props);

          if (isOpenType == true) {
            type = 'OpenType';
          }
          break;

        default:
          throw FormatError('Font $type is not supported');
      }
    } catch (e) {
      warn('$e');
      fallbackToSystemFont(props);
      return;
    }

    amendFallbackToUnicode(props);
    this.data = data;

    // Transfer some properties again that could change during font conversion
    this.type = type;
    this.subtype = subtype;
    fontMatrix = props['fontMatrix'];
    widths = (props['widths'] as Map?) ?? widths;
    defaultWidth = _num(props['defaultWidth']) ?? defaultWidth;
    this.toUnicode =
        (props['toUnicode'] as BaseToUnicodeMap?) ?? this.toUnicode;
    seacMap = props['seacMap'];
  }

  final String name;
  final BaseStream? file;
  final dynamic properties;
  final Map<String, List<Glyph>> _charsCache = <String, List<Glyph>>{};
  final Map<int, Glyph> _glyphCache = <int, Glyph>{};

  String? psName;
  String? mimetype;
  bool disableFontFace = false;
  bool fontExtraProperties = false;
  String? loadedName;
  bool isType3Font = false;
  bool missingFile = false;
  dynamic cssFontInfo;
  bool isSerifFont = false;
  bool isSymbolicFont = false;
  bool isMonospace = false;
  String? type;
  String? subtype;
  dynamic systemFontInfo;
  bool isInvalidPDFjsFont = false;
  String fallbackName = 'sans-serif';

  /// Char code to glyph name map (usually a `Map<int, String>`).
  dynamic differences = const <int, String>{};

  /// Char code (or glyph name) to width map.
  Map<dynamic, dynamic> widths = <dynamic, dynamic>{};
  num defaultWidth = 0;
  bool composite = false;
  CMap? cMap;
  num capHeight = double.nan;
  num ascent = double.nan;
  num descent = double.nan;
  num lineHeight = double.nan;

  /// Only set for (successfully parsed) TrueType/OpenType fonts.
  num? lineGap;
  dynamic fontMatrix;
  dynamic bbox;
  List<dynamic> defaultEncoding = standardEncoding;
  BaseToUnicodeMap toUnicode = ToUnicodeMap();

  /// Maps the original char codes to the char codes used in the font file
  /// (`int`), or for Type3 fonts to the glyph names (`String`).
  Map<int, dynamic> toFontChar = <int, dynamic>{};
  String cidEncoding = '';

  /// NOTE: The Dart port keeps the `/CIDToGIDMap` of composite fonts, which is
  /// used when the font file is missing (see [charToGlyph]).
  Map<int, int> cidToGidMap = <int, int>{};
  bool vertical = false;
  dynamic vmetrics;
  dynamic defaultVMetrics;

  /// `null`, or a `Map<int, SeacInfo>` (see [convert]).
  dynamic seacMap;
  dynamic charProcOperatorList;

  /// The sanitized font file (a `Uint8List`), when it's not missing.
  dynamic data;
  bool? bold;
  bool? italic;
  bool? black;
  bool? remeasure;
  bool? isOpenType;

  CompiledFont? _renderer;
  num? _spaceWidthCache;

  CompiledFont get renderer =>
      _renderer ??= FontRendererFactory.create(this, SEAC_ANALYSIS_ENABLED);

  Map<String, dynamic> _getExportData(List<String> props) {
    final data = <String, dynamic>{};
    for (final prop in props) {
      final value = _fontGet(prop);
      // Ignore properties that haven't been explicitly set.
      if (value != null) {
        data[prop] = value;
      }
    }
    return data;
  }

  /// NOTE: PDF.js compiles the `buffer` entry using `compileFontInfo`, the Dart
  /// port keeps it as a map (which the display layer consumes directly).
  Map<String, dynamic> exportData() {
    return {
      'buffer': _getExportData(exportDataProperties),
      'charProcOperatorList': charProcOperatorList,
      if (fontExtraProperties)
        'extra': _getExportData(exportDataExtraProperties),
    };
  }

  void fallbackToSystemFont(dynamic properties) {
    final props = _propertiesMap(properties);
    missingFile = true;
    // The file data is not specified. Trying to fix the font name
    // to be used with the canvas.font.
    final name = this.name, type = this.type;
    var fontName = normalizeFontName(name);
    final stdFontMap = getStdFontMap(), nonStdFontMap = getNonStdFontMap();
    final isStandardFont = _truthy(stdFontMap[fontName]);
    final isMappedToStandardFont = _truthy(nonStdFontMap[fontName]) &&
        _truthy(stdFontMap[nonStdFontMap[fontName]]);

    fontName =
        _or(stdFontMap[fontName], _or(nonStdFontMap[fontName], fontName));

    final fontBasicMetricsMap = getFontBasicMetrics();
    final metrics = fontBasicMetricsMap[fontName];
    if (metrics != null) {
      if (ascent.isNaN) {
        ascent = metrics.ascent / pdfGlyphSpaceUnits;
      }
      if (descent.isNaN) {
        descent = metrics.descent / pdfGlyphSpaceUnits;
      }
      if (capHeight.isNaN) {
        capHeight = metrics.capHeight / pdfGlyphSpaceUnits;
      }
    }

    bold = RegExp('bold', caseSensitive: false).hasMatch(fontName);
    italic = RegExp('oblique|italic', caseSensitive: false).hasMatch(fontName);

    // Use 'name' instead of 'fontName' here because the original
    // name ArialBlack for example will be replaced by Helvetica.
    black = RegExp('Black').hasMatch(name);

    // Use 'name' instead of 'fontName' here because the original
    // name ArialNarrow for example will be replaced by Helvetica.
    final isNarrow = RegExp('Narrow').hasMatch(name);

    // if at least one width is present, remeasure all chars when exists
    remeasure = (!isStandardFont || isNarrow) && widths.isNotEmpty;
    if ((isStandardFont || isMappedToStandardFont) &&
        type == 'CIDFontType2' &&
        cidEncoding.startsWith('Identity-')) {
      final cidToGidMap = _cidToGidMap(props['cidToGidMap']);
      // Standard fonts might be embedded as CID font without glyph mapping.
      // Building one based on GlyphMapForStandardFonts.
      final map = <int, int>{};
      applyStandardFontGlyphMap(map, getGlyphMapForStandardFonts());

      if (RegExp(r'Arial-?Black', caseSensitive: false).hasMatch(name)) {
        applyStandardFontGlyphMap(map, _supplementalGlyphMapForArialBlack);
      } else if (RegExp('Calibri', caseSensitive: false).hasMatch(name)) {
        applyStandardFontGlyphMap(map, _supplementalGlyphMapForCalibri);
      }

      // Always update the glyph mapping with the `cidToGidMap` when it exists
      // (fixes issue12418_reduced.pdf).
      if (cidToGidMap != null) {
        for (final charCode in map.keys.toList()) {
          final cid = map[charCode]!;
          final gid = cidToGidMap[cid];
          if (gid != null) {
            map[charCode] = gid;
          }
        }
        // When the /CIDToGIDMap is "incomplete", fallback to the included
        // /ToUnicode-map regardless of its encoding (fixes issue11915.pdf).
        if (cidToGidMap.length != toUnicode.length &&
            _truthy(props['hasIncludedToUnicodeMap']) &&
            toUnicode is IdentityToUnicodeMap) {
          toUnicode.forEach((charCode, unicodeCharCode) {
            final code = _toInt(charCode);
            final cid = map[code];
            if (cid == null || cidToGidMap[cid] == null) {
              map[code] = unicodeCharCode;
            }
          });
        }
      }

      if (toUnicode is! IdentityToUnicodeMap) {
        toUnicode.forEach((charCode, unicodeCharCode) {
          map[_toInt(charCode)] = unicodeCharCode;
        });
      }
      toFontChar = map;
      // NOTE: The `ToUnicodeMap` of the Dart port only stores strings, which
      // is what `String.fromCharCode` produces in `charToGlyph` anyway.
      toUnicode = ToUnicodeMap(<int, String>{
        for (final entry in map.entries)
          entry.key: String.fromCharCode(entry.value & 0xffff),
      });
    } else if (RegExp('Symbol', caseSensitive: false).hasMatch(fontName)) {
      toFontChar = buildToFontChar(
        symbolSetEncoding,
        getGlyphsUnicode(),
        differences,
      );
    } else if (RegExp('Dingbats', caseSensitive: false).hasMatch(fontName)) {
      toFontChar = buildToFontChar(
        zapfDingbatsEncoding,
        getDingbatsGlyphsUnicode(),
        differences,
      );
    } else if (isStandardFont || isMappedToStandardFont) {
      final map = buildToFontChar(
        _stringList(defaultEncoding),
        getGlyphsUnicode(),
        differences,
      );

      if (type == 'CIDFontType2' &&
          !cidEncoding.startsWith('Identity-') &&
          toUnicode is! IdentityToUnicodeMap) {
        toUnicode.forEach((charCode, unicodeCharCode) {
          map[_toInt(charCode)] = unicodeCharCode;
        });
      }
      toFontChar = map;
    } else {
      final glyphsUnicodeMap = getGlyphsUnicode();
      final map = <int, int>{};
      toUnicode.forEach((charCode, unicodeCharCode) {
        final code = _toInt(charCode);
        if (!composite) {
          final glyphName = _or(
            _differenceAt(differences, code),
            code >= 0 && code < defaultEncoding.length
                ? defaultEncoding[code]
                : null,
          );
          final unicode = getUnicodeForGlyph(
            glyphName is String ? glyphName : '',
            glyphsUnicodeMap,
          );
          if (unicode != -1) {
            unicodeCharCode = unicode;
          }
        }
        map[code] = unicodeCharCode;
      });

      // Attempt to improve the glyph mapping for (some) composite fonts that
      // appear to lack meaningful ToUnicode data.
      if (composite && toUnicode is IdentityToUnicodeMap) {
        if (RegExp('Tahoma|Verdana', caseSensitive: false).hasMatch(name)) {
          // Fixes issue15719.pdf and issue11242_reduced.pdf.
          applyStandardFontGlyphMap(map, getGlyphMapForStandardFonts());
        }
      }
      toFontChar = map;
    }

    amendFallbackToUnicode(props);
    loadedName = fontName.split('-').first;
  }

  Uint8List checkAndRepair(String name, BaseStream font, dynamic properties) {
    final props = _propertiesMap(properties);

    // The following steps modify the original font data, making copy
    font = Stream(Uint8List.fromList(font.getBytes()));

    OpenTypeHeader header;
    Map<String, OpenTypeTable?> tables;
    if (isTrueTypeCollectionFile(font)) {
      final ttcData = readTrueTypeCollectionData(font, this.name);
      header = ttcData.header;
      tables = ttcData.tables;
    } else {
      header = readOpenTypeHeader(font);
      tables = readOpenTypeTables(font, header.numTables);
    }

    final isTrueType = tables['CFF '] == null;
    if (!isTrueType) {
      // OpenType font (skip composite fonts with non-default glyph mapping).
      if ((header.version == 'OTTO' && !_truthy(props['composite'])) ||
          tables['head'] == null ||
          tables['hhea'] == null ||
          tables['maxp'] == null ||
          tables['post'] == null) {
        // No major tables: throwing everything at `CFFFont`.
        return convert(
          name,
          CFFFont(Stream(tables['CFF ']!.data), props),
          props,
        );
      }

      tables.remove('glyf');
      tables.remove('loca');
      tables.remove('fpgm');
      tables.remove('prep');
      tables.remove('cvt ');
      isOpenType = true;
    } else {
      if (tables['loca'] == null) {
        throw FormatError('Required "loca" table is not found');
      }
      if (tables['glyf'] == null) {
        warn('Required "glyf" table is not found -- trying to recover.');
        // Note: We use `sanitizeGlyphLocations` to add dummy glyf data below.
        tables['glyf'] = OpenTypeTable.synthetic('glyf', Uint8List(0));
      }
      isOpenType = false;
    }

    final maxp = tables['maxp'];
    if (maxp == null) {
      throw FormatError('Required "maxp" table is not found');
    }

    int? numGlyphsFromCFF;
    if (!isTrueType) {
      try {
        // Trying to repair CFF file
        final cffTable = tables['CFF ']!;
        final parser = CFFParser(cffTable.data, props, SEAC_ANALYSIS_ENABLED);
        final cff = parser.parse();
        cff.duplicateFirstGlyph();
        final compiler = CFFCompiler(cff);
        cffTable.data = compiler.compile();
        numGlyphsFromCFF = cff.charStringCount;
      } catch (_) {
        warn('Failed to compile font ${props['loadedName']}');
      }
    }

    font.pos = _streamStart(font) + maxp.offset;
    var version = font.getInt32().toSigned(32);
    final numGlyphs = numGlyphsFromCFF ?? font.getUint16();
    if (version == 0x00005000 && maxp.length != 6) {
      maxp.data =
          Uint8List.sublistView(maxp.data, 0, math.min(6, maxp.data.length));
      maxp.length = 6;
    }

    if (version != 0x00010000 && version != 0x00005000) {
      // https://learn.microsoft.com/en-us/typography/opentype/spec/maxp
      if (maxp.length == 6) {
        version = 0x0005000;
      } else if (maxp.length >= 32) {
        version = 0x00010000;
      } else {
        throw FormatError('"maxp" table has a wrong version number');
      }
      if (maxp.data.length >= 4) {
        writeUint32(maxp.data, 0, version);
      }
    }

    final head = tables['head'];
    if (head == null) {
      // NOTE: Accessing the missing table throws a `TypeError` in JavaScript.
      throw FormatError('Required "head" table is not found');
    }
    var isGlyphLocationsLong =
        int16(_byteAt(head.data, 50), _byteAt(head.data, 51));
    final loca = tables['loca'];
    if (loca != null) {
      final locaLength =
          isGlyphLocationsLong != 0 ? (numGlyphs + 1) * 4 : (numGlyphs + 1) * 2;
      if (loca.length != locaLength) {
        warn("Incorrect 'loca' table length -- attempting to fix it.");
        // The length of the loca table is wrong (see #13425), so we check if we
        // have enough space to fix it.
        final sortedTables = tables.values
            .whereType<OpenTypeTable>()
            .where((table) => !table.isSynthetic)
            .toList();
        _stableSort(sortedTables, (a, b) => a.offset - b.offset);
        final locaIndex = sortedTables.indexOf(loca);
        final nextTable = locaIndex + 1 < sortedTables.length
            ? sortedTables[locaIndex + 1]
            : null;
        if (nextTable != null && loca.offset + locaLength < nextTable.offset) {
          final previousPos = font.pos;
          font.pos = _streamStart(font);
          font.skip(loca.offset);
          loca.data = font.getBytes(locaLength);
          loca.length = locaLength;
          font.pos = previousPos;
        }
      }
    }

    final scaleFactors = props['scaleFactors'];
    if (scaleFactors is List &&
        scaleFactors.length == numGlyphs &&
        isTrueType) {
      final glyfTable = tables['glyf']!;
      final glyphs = GlyfTable(
        glyfTable: glyfTable.data,
        isGlyphLocationsLong: isGlyphLocationsLong != 0,
        locaTable: loca!.data,
        numGlyphs: numGlyphs,
      );
      final factors = <double>[
        for (final factor in scaleFactors) (factor as num).toDouble(),
      ];
      glyphs.scale(factors);

      final written = glyphs.write();
      glyfTable.data = written.glyf;
      loca.data = written.loca;

      if (written.isLocationLong != (isGlyphLocationsLong != 0)) {
        _setByte(head.data, 50, 0);
        isGlyphLocationsLong = written.isLocationLong ? 1 : 0;
        _setByte(head.data, 51, isGlyphLocationsLong);
      }

      final hmtx = tables['hmtx'];
      if (hmtx == null) {
        throw FormatError('Required "hmtx" table is not found');
      }
      final metrics = hmtx.data;

      for (var i = 0; i < numGlyphs; i++) {
        final j = 4 * i;
        final advanceWidth = _jsRound(
          factors[i] * int16(_byteAt(metrics, j), _byteAt(metrics, j + 1)),
        ).toInt();
        _setByte(metrics, j, (advanceWidth >> 8) & 0xff);
        _setByte(metrics, j + 1, advanceWidth & 0xff);
        final lsb = _jsRound(
          factors[i] *
              signedInt16(_byteAt(metrics, j + 2), _byteAt(metrics, j + 3)),
        ).toInt();
        _setByte(metrics, j + 3, lsb);
        _setByte(metrics, j + 2, lsb >> 8);
      }
    }

    // Glyph 0 is duplicated and appended.
    var numGlyphsOut = numGlyphs + 1;
    var dupFirstEntry = true;
    if (numGlyphsOut > 0xffff) {
      dupFirstEntry = false;
      numGlyphsOut = numGlyphs;
      warn('Not enough space in glyfs to duplicate first glyph.');
    }
    var maxFunctionDefs = 0;
    var maxSizeOfInstructions = 0;
    if (version >= 0x00010000 && maxp.length >= 32) {
      // maxZones can be invalid
      font.pos += 8;
      final maxZones = font.getUint16();
      if (maxZones > 2) {
        // reset to 2 if font has invalid maxZones
        _setByte(maxp.data, 14, 0);
        _setByte(maxp.data, 15, 2);
      }
      font.pos += 4;
      maxFunctionDefs = font.getUint16();
      font.pos += 4;
      maxSizeOfInstructions = font.getUint16();
    }

    _setByte(maxp.data, 4, numGlyphsOut >> 8);
    _setByte(maxp.data, 5, numGlyphsOut & 255);

    final hintsValid = _sanitizeTTPrograms(
      tables['fpgm'],
      tables['prep'],
      tables['cvt '],
      maxFunctionDefs,
    );
    if (!hintsValid) {
      tables.remove('fpgm');
      tables.remove('prep');
      tables.remove('cvt ');
    }

    // Ensure the hmtx table contains the advance width and
    // sidebearings information for numGlyphs in the maxp table
    _sanitizeMetrics(
      font,
      tables['hhea'],
      tables['hmtx'],
      head,
      numGlyphsOut,
      dupFirstEntry,
    );

    _sanitizeHead(head, numGlyphs, isTrueType ? loca!.length : 0);

    var missingGlyphs = <int>{};
    if (isTrueType) {
      final glyphsInfo = _sanitizeGlyphLocations(
        loca!,
        tables['glyf']!,
        numGlyphs,
        isGlyphLocationsLong != 0,
        hintsValid,
        dupFirstEntry,
        maxSizeOfInstructions,
      );
      missingGlyphs = glyphsInfo.missingGlyphs;

      // Some fonts have incorrect maxSizeOfInstructions values, so we use
      // the computed value instead.
      if (version >= 0x00010000 && maxp.length >= 32) {
        _setByte(maxp.data, 26, glyphsInfo.maxSizeOfInstructions >> 8);
        _setByte(maxp.data, 27, glyphsInfo.maxSizeOfInstructions & 255);
      }
    }
    final hhea = tables['hhea'];
    if (hhea == null) {
      throw FormatError('Required "hhea" table is not found');
    }

    // Sanitizer reduces the glyph advanceWidth to the maxAdvanceWidth
    // Sometimes it's 0. That needs to be fixed
    if (hhea.data.length > 11 && hhea.data[10] == 0 && hhea.data[11] == 0) {
      hhea.data[10] = 0xff;
      hhea.data[11] = 0xff;
    }

    // Extract some more font properties from the OpenType head and
    // hhea tables; yMin and descent value are always negative.
    final headData = head.data, hheaData = hhea.data;
    final metricsOverride = <String, num>{
      'unitsPerEm': int16(_byteAt(headData, 18), _byteAt(headData, 19)),
      'yMax': signedInt16(_byteAt(headData, 42), _byteAt(headData, 43)),
      'yMin': signedInt16(_byteAt(headData, 38), _byteAt(headData, 39)),
      'ascent': signedInt16(_byteAt(hheaData, 4), _byteAt(hheaData, 5)),
      'descent': signedInt16(_byteAt(hheaData, 6), _byteAt(hheaData, 7)),
      'lineGap': signedInt16(_byteAt(hheaData, 8), _byteAt(hheaData, 9)),
    };
    final unitsPerEm = metricsOverride['unitsPerEm']!;

    // PDF FontDescriptor metrics lie -- using data from actual font.
    ascent = metricsOverride['ascent']! / unitsPerEm;
    descent = metricsOverride['descent']! / unitsPerEm;
    lineGap = metricsOverride['lineGap']! / unitsPerEm;

    final cssFontInfo = this.cssFontInfo;
    if (_truthy(_get(cssFontInfo, 'lineHeight'))) {
      final cssMetrics = _get(cssFontInfo, 'metrics');
      lineHeight = _num(_get(cssMetrics, 'lineHeight')) ?? double.nan;
      lineGap = _num(_get(cssMetrics, 'lineGap'));
    } else {
      lineHeight = ascent - descent + lineGap!;
    }

    // The 'post' table has glyphs names.
    final post = tables['post'];
    if (post != null) {
      _readPostScriptTable(font, post, props, numGlyphs);
    }

    // The original 'post' table is not needed, replace it.
    tables['post'] = OpenTypeTable.synthetic('post', createPostTable(props));

    final charCodeToGlyphId = <int, int>{};

    // Helper function to try to skip mapping of empty glyphs.
    bool hasGlyph(int glyphId) => !missingGlyphs.contains(glyphId);

    if (_truthy(props['composite'])) {
      final cidToGidMap = _cidToGidMap(props['cidToGidMap']) ?? <int, int>{};
      final isCidToGidMapEmpty = cidToGidMap.isEmpty;

      final cMap = props['cMap'] as CMap?;
      if (cMap == null) {
        throw FormatError('Composite font is missing a "cMap".');
      }
      cMap.forEach((charCode, cidValue) {
        var cid = cidValue;
        if (cid is String) {
          cid = convertCidString(charCode, cid, /* shouldThrow = */ true);
        }
        if (cid is! int) {
          return;
        }
        if (cid > 0xffff) {
          throw FormatError('Max size of CID is 65,535');
        }
        var glyphId = -1;
        if (isCidToGidMapEmpty) {
          glyphId = cid;
        } else if (cidToGidMap[cid] != null) {
          glyphId = cidToGidMap[cid]!;
        }

        if (glyphId >= 0 && glyphId < numGlyphs && hasGlyph(glyphId)) {
          charCodeToGlyphId[charCode] = glyphId;
        }
      });
    } else {
      // Most of the following logic in this code branch is based on the
      // 9.6.6.4 of the PDF spec.
      final cmapTable = _readCmapTable(
        tables['cmap'],
        font,
        isSymbolicFont,
        _truthy(props['hasEncoding']),
      );
      final cmapPlatformId = cmapTable.platformId;
      final cmapEncodingId = cmapTable.encodingId;
      final cmapMappings = cmapTable.mappings;
      var baseEncoding = const <String>[];
      var forcePostTable = false;
      final baseEncodingName = props['baseEncodingName'];
      if (_truthy(props['hasEncoding']) &&
          (baseEncodingName == 'MacRomanEncoding' ||
              baseEncodingName == 'WinAnsiEncoding')) {
        baseEncoding = getEncoding(baseEncodingName as String)!;
      }

      // If the font has an encoding and is not symbolic then follow the rules
      // in section 9.6.6.4 of the spec on how to map 3,1 and 1,0 cmaps.
      if (_truthy(props['hasEncoding']) &&
          !isSymbolicFont &&
          ((cmapPlatformId == 3 && cmapEncodingId == 1) ||
              (cmapPlatformId == 1 && cmapEncodingId == 0))) {
        final glyphsUnicodeMap = getGlyphsUnicode();
        for (var charCode = 0; charCode < 256; charCode++) {
          dynamic glyphName;
          final difference = _differenceAt(differences, charCode);
          if (difference != null) {
            glyphName = difference;
          } else if (baseEncoding.isNotEmpty && baseEncoding[charCode] != '') {
            glyphName = baseEncoding[charCode];
          } else {
            glyphName = standardEncoding[charCode];
          }
          if (glyphName is! String || glyphName.isEmpty) {
            continue;
          }
          // Ensure that non-standard glyph names are resolved to valid ones.
          final standardGlyphName = recoverGlyphName(
            glyphName,
            glyphsUnicodeMap,
          );

          int? unicodeOrCharCode;
          if (cmapPlatformId == 3 && cmapEncodingId == 1) {
            unicodeOrCharCode = glyphsUnicodeMap[standardGlyphName];
          } else if (cmapPlatformId == 1 && cmapEncodingId == 0) {
            // TODO: the encoding needs to be updated with mac os table.
            unicodeOrCharCode = macRomanEncoding.indexOf(standardGlyphName);
          }

          if (unicodeOrCharCode == null) {
            // Not a valid glyph name, fallback to using the /ToUnicode map
            // when no post-table exists (fixes issue13316_reduced.pdf).
            if (props['glyphNames'] == null &&
                _truthy(props['hasIncludedToUnicodeMap']) &&
                toUnicode is! IdentityToUnicodeMap) {
              final unicode = toUnicode.get(charCode);
              if (unicode != null && unicode.isNotEmpty) {
                unicodeOrCharCode = unicode.runes.first;
              }
            }

            if (unicodeOrCharCode == null) {
              continue; // No valid glyph mapping found.
            }
          }

          for (final mapping in cmapMappings) {
            if (mapping.charCode != unicodeOrCharCode) {
              continue;
            }
            charCodeToGlyphId[charCode] = mapping.glyphId;
            break;
          }
        }
      } else if (cmapPlatformId == 0) {
        // Default Unicode semantics, use the charcodes as is.
        for (final mapping in cmapMappings) {
          charCodeToGlyphId[mapping.charCode] = mapping.glyphId;
        }
        // Always prefer the BaseEncoding/Differences arrays, when they exist
        // (fixes issue13433.pdf).
        forcePostTable = true;
      } else if (cmapPlatformId == 3 && cmapEncodingId == 0) {
        // When a (3, 0) cmap table is present, it is used instead but the
        // spec has special rules for char codes in the range of 0xF000 to
        // 0xF0FF and it says the (3, 0) table should map the values from
        // the (1, 0) table by prepending 0xF0 to the char codes. To reverse
        // this, the upper bits of the char code are cleared, but only for the
        // special range since some PDFs have char codes outside of this range
        // (e.g. 0x2013) which when masked would overwrite other values in the
        // cmap.
        for (final mapping in cmapMappings) {
          var charCode = mapping.charCode;
          if (charCode >= 0xf000 && charCode <= 0xf0ff) {
            charCode &= 0xff;
          }
          charCodeToGlyphId[charCode] = mapping.glyphId;
        }
      } else {
        // When there is only a (1, 0) cmap table, the char code is a single
        // byte and it is used directly as the char code.
        for (final mapping in cmapMappings) {
          charCodeToGlyphId[mapping.charCode] = mapping.glyphId;
        }
      }

      // Last, try to map any missing charcodes using the post table.
      final glyphNames = props['glyphNames'];
      if (glyphNames is List &&
          (baseEncoding.isNotEmpty || _differencesLength(differences) > 0)) {
        for (var i = 0; i < 256; ++i) {
          if (!forcePostTable && charCodeToGlyphId.containsKey(i)) {
            continue;
          }
          final glyphName = _or(
            _differenceAt(differences, i),
            i < baseEncoding.length ? baseEncoding[i] : null,
          );
          if (glyphName is! String || glyphName.isEmpty) {
            continue;
          }
          final glyphId = glyphNames.indexOf(glyphName);
          if (glyphId > 0 && hasGlyph(glyphId)) {
            charCodeToGlyphId[i] = glyphId;
          }
        }
      }
    }

    // NOTE: PDF.js checks `charCodeToGlyphId.length === 0` here, in order to
    // define at least one glyph, however since `charCodeToGlyphId` is a plain
    // object (without a `length`) that never happens; `getRanges` always adds
    // a mapping for empty fonts anyway.

    // Typically glyph 0 is duplicated and the mapping must be updated, but if
    // there isn't enough room to duplicate, the glyph id is left the same. In
    // this case, glyph 0 may not work correctly, but that is better than
    // having the whole font fail.
    var glyphZeroId = numGlyphsOut - 1;
    if (!dupFirstEntry) {
      glyphZeroId = 0;
    }

    // When `cssFontInfo` is set, the font is used to render text in the HTML
    // view (e.g. with Xfa) so nothing must be moved in the private use area.
    if (!_truthy(props['cssFontInfo'])) {
      // Converting glyphs and ids into font's cmap table
      final newMapping = adjustMapping(
        charCodeToGlyphId,
        hasGlyph,
        glyphZeroId,
        toUnicode,
      );
      toFontChar = Map<int, dynamic>.of(newMapping.toFontChar);
      tables['cmap'] = OpenTypeTable.synthetic(
        'cmap',
        createCmapTable(
          newMapping.charCodeToGlyphId,
          newMapping.toUnicodeExtraMap,
          numGlyphsOut,
        ),
      );

      final os2 = tables['OS/2'];
      if (os2 == null || !validateOS2Table(os2, font)) {
        tables['OS/2'] = OpenTypeTable.synthetic(
          'OS/2',
          createOS2Table(
            props,
            newMapping.charCodeToGlyphId,
            metricsOverride,
          ),
        );
      }
    }

    // Re-creating 'name' table
    final nameTable = tables['name'];
    if (nameTable == null) {
      tables['name'] = OpenTypeTable.synthetic(
        'name',
        createNameTable(this.name),
      );
    } else {
      // ... using existing 'name' table as prototype
      final nameData = readNameTable(font, nameTable);
      final namePrototype = nameData.names, nameRecords = nameData.records;

      nameTable.data = createNameTable(name, namePrototype);
      final psName = namePrototype[0].length > 6 ? namePrototype[0][6] : null;
      this.psName = psName == null || psName.isEmpty ? null : psName;

      if (!_truthy(props['composite'])) {
        // For TrueType fonts that do not include `ToUnicode` or `Encoding`
        // data, attempt to use the name-table to improve text selection.
        adjustTrueTypeToUnicode(props, isSymbolicFont, nameRecords);
      }
    }

    final builder = OpenTypeFileBuilder(header.version);
    for (final entry in tables.entries) {
      final table = entry.value;
      if (table == null) {
        // NOTE: Accessing the `data` of the missing table throws a `TypeError`
        // in JavaScript.
        throw FormatError('The "${entry.key}" table is missing.');
      }
      builder.addTable(entry.key, table.data);
    }
    return builder.toArray();
  }

  /// [font] is either a [Type1Font] or a [CFFFont].
  Uint8List convert(String fontName, Object font, dynamic properties) {
    final props = _propertiesMap(properties);
    final Type1Font? type1Font = font is Type1Font ? font : null;
    final CFFFont? cffFont = font is CFFFont ? font : null;
    if (type1Font == null && cffFont == null) {
      throw ArgumentError.value(font, 'font', 'Must be a Type1Font or CFFFont');
    }

    // TODO: Check the charstring widths to determine this.
    props['fixedPitch'] = false;

    if (_truthy(props['builtInEncoding'])) {
      // For Type1 fonts that do not include either `ToUnicode` or `Encoding`
      // data, attempt to use the `builtInEncoding` to improve text selection.
      adjustType1ToUnicode(props, props['builtInEncoding']);
    }

    // Type 1 fonts have a notdef inserted at the beginning, so glyph 0
    // becomes glyph 1. In a CFF font glyph 0 is appended to the end of the
    // char strings.
    var glyphZeroId = 1;
    if (cffFont != null) {
      glyphZeroId = cffFont.numGlyphs - 1;
    }
    final mapping = cffFont != null
        ? cffFont.getGlyphMapping(props)
        : type1Font!.getGlyphMapping(props);
    AdjustMappingResult? newMapping;
    var newCharCodeToGlyphId = mapping;
    Map<int, int>? toUnicodeExtraMap;

    // When `cssFontInfo` is set, the font is used to render text in the HTML
    // view (e.g. with Xfa) so nothing must be moved in the private use area.
    if (!_truthy(props['cssFontInfo'])) {
      newMapping = adjustMapping(
        mapping,
        cffFont != null ? cffFont.hasGlyphId : type1Font!.hasGlyphId,
        glyphZeroId,
        toUnicode,
      );
      toFontChar = Map<int, dynamic>.of(newMapping.toFontChar);
      newCharCodeToGlyphId = newMapping.charCodeToGlyphId;
      toUnicodeExtraMap = newMapping.toUnicodeExtraMap;
    }
    final numGlyphs =
        cffFont != null ? cffFont.numGlyphs : type1Font!.numGlyphs;

    List<int>? getCharCodes(Map<int, int> charCodeToGlyphId, int glyphId) {
      List<int>? charCodes;
      for (final charCode in _jsKeyOrder(charCodeToGlyphId)) {
        if (glyphId == charCodeToGlyphId[charCode]) {
          (charCodes ??= <int>[]).add(charCode);
        }
      }
      return charCodes;
    }

    int createCharCode(Map<int, int> charCodeToGlyphId, int glyphId) {
      for (final charCode in _jsKeyOrder(charCodeToGlyphId)) {
        if (glyphId == charCodeToGlyphId[charCode]) {
          return charCode;
        }
      }
      newMapping!.charCodeToGlyphId[newMapping.nextAvailableFontCharCode] =
          glyphId;
      return newMapping.nextAvailableFontCharCode++;
    }

    final List<dynamic> seacs =
        cffFont != null ? cffFont.seacs : type1Font!.seacs;
    if (newMapping != null && SEAC_ANALYSIS_ENABLED && seacs.isNotEmpty) {
      final matrixValue = props['fontMatrix'];
      final matrix = <num>[
        for (final value in matrixValue is List && matrixValue.length >= 6
            ? matrixValue
            : fontIdentityMatrix)
          value as num,
      ];
      final charset =
          cffFont != null ? cffFont.getCharset() : type1Font!.getCharset();
      final seacMap = <int, SeacInfo>{};
      for (var glyphId = 0; glyphId < seacs.length; glyphId++) {
        final seac = seacs[glyphId];
        if (seac is! List || seac.length < 4) {
          continue;
        }
        final baseGlyphName = _standardEncodingAt(seac[2]);
        final accentGlyphName = _standardEncodingAt(seac[3]);
        final baseGlyphId =
            baseGlyphName == null ? -1 : charset.indexOf(baseGlyphName);
        final accentGlyphId =
            accentGlyphName == null ? -1 : charset.indexOf(accentGlyphName);
        if (baseGlyphId < 0 || accentGlyphId < 0) {
          continue;
        }
        final seac0 = seac[0] as num, seac1 = seac[1] as num;
        final accentOffset = <String, num>{
          'x': seac0 * matrix[0] + seac1 * matrix[2] + matrix[4],
          'y': seac0 * matrix[1] + seac1 * matrix[3] + matrix[5],
        };

        final charCodes = getCharCodes(mapping, glyphId);
        if (charCodes == null) {
          // There's no point in mapping it if the char code was never mapped
          // to begin with.
          continue;
        }
        for (final charCode in charCodes) {
          // Find a fontCharCode that maps to the base and accent glyphs.
          // If one doesn't exists, create it.
          final charCodeToGlyphId = newMapping.charCodeToGlyphId;
          final baseFontCharCode = createCharCode(
            charCodeToGlyphId,
            baseGlyphId,
          );
          final accentFontCharCode = createCharCode(
            charCodeToGlyphId,
            accentGlyphId,
          );
          seacMap[charCode] = SeacInfo(
            baseFontCharCode: baseFontCharCode,
            accentFontCharCode: accentFontCharCode,
            accentOffset: accentOffset,
          );
        }
      }
      props['seacMap'] = seacMap;
    }

    final fontMatrix = props['fontMatrix'];
    final unitsPerEm = fontMatrix is List
        ? 1 /
            fontMatrix
                .take(4)
                .map((value) => (value as num).abs())
                .fold<num>(double.negativeInfinity, math.max)
        : 1000;

    final builder = OpenTypeFileBuilder('\x4F\x54\x54\x4F');
    // PostScript Font Program
    builder.addTable('CFF ', cffFont != null ? cffFont.data : type1Font!.data);
    // OS/2 and Windows Specific metrics
    builder.addTable('OS/2', createOS2Table(props, newCharCodeToGlyphId));
    // Character to glyphs mapping
    builder.addTable(
      'cmap',
      createCmapTable(newCharCodeToGlyphId, toUnicodeExtraMap, numGlyphs),
    );
    final ascent = _num(props['ascent']) ?? double.nan;
    final descent = _num(props['descent']) ?? double.nan;
    final italicAngle = _num(props['italicAngle']) ?? double.nan;
    // Font header
    builder.addTable('head', () {
      const dateArr = [0x00, 0x00, 0x00, 0x00, 0x9e, 0x0b, 0x7e, 0x27];

      final head = TrueTypeTableBuilder(exactLength: 54);
      head.setArray([0x00, 0x01, 0x00, 0x00]); // Version number
      head.setArray([0x00, 0x00, 0x10, 0x00]); // fontRevision
      // checksumAdjustement, skip redundant "\x00\x00\x00\x00"
      head.skip(4);
      head.setArray([0x5f, 0x0f, 0x3c, 0xf5]); // magicNumber
      head.skip(2); // Flags, skip redundant "\x00\x00"
      head.setSafeInt16(unitsPerEm); // unitsPerEM
      head.setArray(dateArr); // creation date
      head.setArray(dateArr); // modifification date
      head.skip(2); // xMin, skip redundant "\x00\x00"
      head.setSafeInt16(descent); // yMin
      head.setArray([0x0f, 0xff]); // xMax
      head.setSafeInt16(ascent); // yMax
      head.setInt16(_truthy(italicAngle) ? 2 : 0); // macStyle
      head.setArray([0x00, 0x11]); // lowestRecPPEM
      head.skip(
        2 + // fontDirectionHint, skip redundant "\x00\x00"
            2 + // indexToLocFormat, skip redundant "\x00\x00"
            2, // glyphDataFormat, skip redundant "\x00\x00"
      );
      return head.data;
    }());

    // Horizontal header
    builder.addTable('hhea', () {
      final hhea = TrueTypeTableBuilder(exactLength: 36);
      hhea.setArray([0x00, 0x01, 0x00, 0x00]); // Version number
      hhea.setSafeInt16(ascent); // Typographic Ascent
      hhea.setSafeInt16(descent); // Typographic Descent
      hhea.skip(2); // Line Gap, skip redundant "\x00\x00"
      hhea.setArray([0xff, 0xff]); // advanceWidthMax
      hhea.skip(
        2 + // minLeftSidebearing, skip redundant "\x00\x00"
            2 + // minRightSidebearing, skip redundant "\x00\x00"
            2, // xMaxExtent, skip redundant "\x00\x00"
      );
      // caretSlopeRise
      hhea.setSafeInt16(_num(props['capHeight']) ?? double.nan);
      // caretSlopeRun
      hhea.setSafeInt16(
        math.tan(italicAngle) * (_num(props['xHeight']) ?? double.nan),
      );
      hhea.skip(
        2 + // caretOffset, skip redundant "\x00\x00"
            2 + // -reserved-, skip redundant "\x00\x00"
            2 + // -reserved-, skip redundant "\x00\x00"
            2 + // -reserved-, skip redundant "\x00\x00"
            2 + // -reserved-, skip redundant "\x00\x00"
            2, // metricDataFormat, skip redundant "\x00\x00"
      );
      hhea.setInt16(numGlyphs); // Number of HMetrics
      return hhea.data;
    }());

    // Horizontal metrics
    builder.addTable('hmtx', () {
      final charstrings = type1Font?.charstrings;
      final cffWidths = cffFont?.cff.widths;

      final hmtx = TrueTypeTableBuilder(exactLength: numGlyphs * 4);
      // Fake .notdef (width=0 and lsb=0) first, skip redundant assignment.
      hmtx.skip(4);

      for (var i = 1, ii = numGlyphs; i < ii; i++) {
        num width = 0;
        if (charstrings != null) {
          width = _or(charstrings[i - 1].width, 0);
        } else if (cffWidths != null) {
          width = _or(i < cffWidths.length ? cffWidths[i] : null, 0).ceil();
        }
        hmtx.setInt16(_toInt16(width));
        hmtx.skip(2); // Use lsb=0, skip redundant assignment.
      }
      return hmtx.data;
    }());

    // Maximum profile
    builder.addTable('maxp', () {
      final maxp = TrueTypeTableBuilder(exactLength: 6);
      maxp.setArray([0x00, 0x00, 0x50, 0x00]); // Version number
      maxp.setInt16(numGlyphs); // Num of glyphs
      return maxp.data;
    }());

    // Naming tables
    builder.addTable('name', createNameTable(fontName));

    // PostScript information
    builder.addTable('post', createPostTable(props));

    return builder.toArray();
  }

  /// The estimated width of the space character.
  num get spaceWidth {
    final cached = _spaceWidthCache;
    if (cached != null) {
      return cached;
    }
    // trying to estimate space character width
    const possibleSpaceReplacements = ['space', 'minus', 'one', 'i', 'I'];
    dynamic width;
    for (final glyphName in possibleSpaceReplacements) {
      // if possible, getting width by glyph name
      if (widths.containsKey(glyphName)) {
        width = widths[glyphName];
        break;
      }
      final glyphsUnicodeMap = getGlyphsUnicode();
      final glyphUnicode = glyphsUnicodeMap[glyphName]!;
      // finding the charcode via unicodeToCID map
      var charcode = 0;
      final cMap = this.cMap;
      if (composite && cMap != null && cMap.contains(glyphUnicode)) {
        final lookedUp = cMap.lookup(glyphUnicode);
        final code = lookedUp is String
            ? convertCidString(glyphUnicode, lookedUp)
            : lookedUp;
        charcode = code is int ? code : 0;
      }
      // ... via toUnicode map
      if (charcode == 0) {
        charcode = toUnicode.charCodeOf(glyphUnicode);
      }
      // setting it to unicode if negative or undefined
      if (charcode <= 0) {
        charcode = glyphUnicode;
      }
      // trying to get width via charcode
      width = widths[charcode];
      if (_truthy(width)) {
        break; // the non-zero width found
      }
    }
    return _spaceWidthCache =
        width is num && _truthy(width) ? width : defaultWidth;
  }

  /// NOTE: This method is private (`_charToGlyph`) in PDF.js.
  Glyph charToGlyph(int charcode, [bool isSpace = false]) {
    var glyph = _glyphCache[charcode];
    // All `Glyph`-properties, except `isSpace` in multi-byte strings,
    // depend indirectly on the `charcode`.
    if (glyph != null && glyph.isSpace == isSpace) {
      return glyph;
    }
    dynamic fontCharCode;
    dynamic operatorListId;

    var widthCode = charcode;
    final cMap = this.cMap;
    if (cMap != null && cMap.contains(charcode)) {
      final lookedUp = cMap.lookup(charcode);
      final code =
          lookedUp is String ? convertCidString(charcode, lookedUp) : lookedUp;
      // NOTE: An unsupported CID string is used as-is in JavaScript, which
      // results in an `undefined` width below.
      widthCode = code is int ? code : -1;
    }
    final widthValue = widths[widthCode];
    num width = widthValue is num ? widthValue : defaultWidth;
    final vmetric = _or(_mapGet(vmetrics, widthCode), defaultVMetrics);

    final unicodeValue = toUnicode.get(charcode);
    var unicode = unicodeValue == null || unicodeValue.isEmpty
        ? String.fromCharCode(charcode & 0xffff)
        : unicodeValue;

    var isInFont = toFontChar[charcode] != null;
    // First try the toFontChar map, if it's not there then try falling
    // back to the char code.
    fontCharCode = _or(toFontChar[charcode], charcode);
    if (missingFile) {
      // NOTE: Dart-specific extension, for non-embedded composite fonts use
      // the glyph ids from the /CIDToGIDMap (when it exists).
      if (composite && cidToGidMap.containsKey(widthCode)) {
        fontCharCode = cidToGidMap[widthCode]!;
        isInFont = fontCharCode != 0;
      }

      final glyphName = _or(
        _differenceAt(differences, charcode),
        charcode < defaultEncoding.length ? defaultEncoding[charcode] : null,
      );
      if ((glyphName == '.notdef' || glyphName == '') && type == 'Type1') {
        // .notdef glyphs should be invisible in non-embedded Type1 fonts, so
        // replace them with spaces.
        fontCharCode = 0x20;

        if (glyphName == '') {
          // Ensure that other relevant glyph properties are also updated
          // (fixes issue18059.pdf).
          if (width == 0 || width.isNaN) {
            width = spaceWidth;
          }
          unicode = String.fromCharCode(fontCharCode as int);
        }
      }
      if (fontCharCode is int) {
        fontCharCode = mapSpecialUnicodeValues(fontCharCode);
      }
    }

    if (isType3Font) {
      // Font char code in this case is actually a glyph name.
      operatorListId = fontCharCode;
    }

    Map<String, dynamic>? accent;
    final seac = _mapGet(seacMap, charcode);
    if (seac != null) {
      isInFont = true;
      final int accentFontCharCode;
      final dynamic accentOffset;
      if (seac is SeacInfo) {
        fontCharCode = seac.baseFontCharCode;
        accentFontCharCode = seac.accentFontCharCode;
        accentOffset = seac.accentOffset;
      } else {
        fontCharCode = _get(seac, 'baseFontCharCode');
        accentFontCharCode = _get(seac, 'accentFontCharCode') as int;
        accentOffset = _get(seac, 'accentOffset');
      }
      accent = {
        'fontChar': String.fromCharCode(accentFontCharCode),
        'offset': accentOffset,
      };
    }

    var fontChar = '';
    if (fontCharCode is int) {
      if (fontCharCode >= 0 && fontCharCode <= 0x10ffff) {
        fontChar = String.fromCharCode(fontCharCode);
      } else {
        warn('charToGlyph - invalid fontCharCode: $fontCharCode');
      }
    }

    if (missingFile && vertical && fontChar.length == 1) {
      final verticalChar = getVerticalPresentationForm(fontChar.codeUnitAt(0));
      if (verticalChar != null && verticalChar != 0) {
        fontChar = unicode = String.fromCharCode(verticalChar);
      }
    }

    glyph = Glyph(
      charcode,
      fontChar,
      unicode,
      accent,
      width,
      vmetric,
      operatorListId,
      isSpace,
      isInFont,
    );
    _glyphCache[charcode] = glyph;
    return glyph;
  }

  List<Glyph> charsToGlyphs(String chars) {
    // If we translated this string before, just grab it from the cache.
    final cached = _charsCache[chars];
    if (cached != null) {
      return cached;
    }
    final glyphs = <Glyph>[];

    final cMap = this.cMap;
    if (cMap != null) {
      // Composite fonts have multi-byte strings, convert the string from
      // single-byte to multi-byte.
      final c = CharCodeOut();
      final ii = chars.length;
      var i = 0;
      while (i < ii) {
        cMap.readCharCode(chars, i, c);
        final charcode = c.charcode, length = c.length;
        i += length;
        // Space is char with code 0x20 and length 1 in multiple-byte codes.
        final glyph = charToGlyph(
          charcode,
          length == 1 && chars.codeUnitAt(i - 1) == 0x20,
        );
        glyphs.add(glyph);
      }
    } else {
      for (var i = 0, ii = chars.length; i < ii; ++i) {
        final charcode = chars.codeUnitAt(i);
        final glyph = charToGlyph(charcode, charcode == 0x20);
        glyphs.add(glyph);
      }
    }

    // Enter the translated string into the cache.
    _charsCache[chars] = glyphs;
    return glyphs;
  }

  /// Chars can have different sizes (depends on the encoding).
  /// [chars] a string encoded with font encoding.
  /// Returns the positions of each char in the string.
  List<List<int>> getCharPositions(String chars) {
    // This function doesn't use a cache because
    // it's called only when saving or printing.
    final positions = <List<int>>[];

    final cMap = this.cMap;
    if (cMap != null) {
      final c = CharCodeOut();
      var i = 0;
      while (i < chars.length) {
        cMap.readCharCode(chars, i, c);
        final length = c.length;
        positions.add([i, i + length]);
        i += length;
      }
    } else {
      for (var i = 0, ii = chars.length; i < ii; ++i) {
        positions.add([i, i + 1]);
      }
    }

    return positions;
  }

  Iterable<Glyph> get glyphCacheValues => _glyphCache.values;

  /// Encode a js string using font encoding.
  /// The resulting array contains an encoded string at even positions
  /// (can be empty) and a non-encoded one at odd positions.
  /// [str] a js string.
  /// Returns an array of encoded strings or non-encoded ones.
  List<String> encodeString(String str) {
    final buffers = <String>[];
    final currentBuf = StringBuffer();

    // buffers will contain: encoded, non-encoded, encoded, ...
    // currentBuf is pushed in buffers each time there is a change.
    // So when buffers.length is odd then the last string is an encoded one
    // and currentBuf contains non-encoded chars.
    bool hasCurrentBufErrors() => buffers.length % 2 == 1;

    final toUnicode = this.toUnicode;
    int getCharCode(int unicode) => toUnicode is IdentityToUnicodeMap
        ? toUnicode.charCodeOf(unicode)
        : toUnicode.charCodeOf(String.fromCharCode(unicode));

    for (var i = 0, ii = str.length; i < ii; i++) {
      final unicode = _codePointAt(str, i);
      if (unicode > 0xd7ff && (unicode < 0xe000 || unicode > 0xfffd)) {
        // unicode is represented by two uint16
        i++;
      }
      final charCode = getCharCode(unicode);
      if (charCode != -1) {
        if (hasCurrentBufErrors()) {
          buffers.add(currentBuf.toString());
          currentBuf.clear();
        }
        final charCodeLength = cMap?.getCharCodeLength(charCode) ?? 1;
        for (var j = charCodeLength - 1; j >= 0; j--) {
          currentBuf.writeCharCode((charCode >> (8 * j)) & 0xff);
        }
        continue;
      }

      // unicode can't be encoded
      if (!hasCurrentBufErrors()) {
        buffers.add(currentBuf.toString());
        currentBuf.clear();
      }
      currentBuf.writeCharCode(unicode);
    }

    buffers.add(currentBuf.toString());

    return buffers;
  }

  dynamic _fontGet(String prop) {
    switch (prop) {
      case 'ascent':
        return ascent;
      case 'bbox':
        return bbox;
      case 'black':
        return black;
      case 'bold':
        return bold;
      case 'cssFontInfo':
        return cssFontInfo;
      case 'data':
        return data;
      case 'defaultVMetrics':
        return defaultVMetrics;
      case 'defaultWidth':
        return defaultWidth;
      case 'descent':
        return descent;
      case 'disableFontFace':
        return disableFontFace;
      case 'fallbackName':
        return fallbackName;
      case 'fontExtraProperties':
        return fontExtraProperties;
      case 'fontMatrix':
        return fontMatrix;
      case 'isInvalidPDFjsFont':
        return isInvalidPDFjsFont;
      case 'isType3Font':
        return isType3Font;
      case 'italic':
        return italic;
      case 'loadedName':
        return loadedName;
      case 'mimetype':
        return mimetype;
      case 'missingFile':
        return missingFile;
      case 'name':
        return name;
      case 'remeasure':
        return remeasure;
      case 'systemFontInfo':
        return systemFontInfo;
      case 'vertical':
        return vertical;
      case 'cMap':
        return cMap;
      case 'composite':
        return composite;
      case 'defaultEncoding':
        return defaultEncoding;
      case 'differences':
        return differences;
      case 'isMonospace':
        return isMonospace;
      case 'isSerifFont':
        return isSerifFont;
      case 'isSymbolicFont':
        return isSymbolicFont;
      case 'seacMap':
        return seacMap;
      case 'subtype':
        return subtype;
      case 'toFontChar':
        return toFontChar;
      case 'toUnicode':
        return toUnicode;
      case 'type':
        return type;
      case 'vmetrics':
        return vmetrics;
      case 'widths':
        return widths;
    }
    return null;
  }
}

class ErrorFont {
  ErrorFont(this.error)
      : loadedName = 'g_font_error',
        missingFile = true;

  final dynamic error;
  final String loadedName;
  final bool missingFile;

  List<Glyph> charsToGlyphs([String chars = '']) => const <Glyph>[];

  List<String> encodeString(String chars) => [chars];

  Map<String, dynamic> exportData() => {'error': error};
}

// ---------------------------------------------------------------------------
// Private helpers.
// ---------------------------------------------------------------------------

Map<String, dynamic> _propertiesMap(dynamic properties) {
  if (properties is Map<String, dynamic>) {
    return properties;
  }
  if (properties is Map) {
    return properties.cast<String, dynamic>();
  }
  throw ArgumentError.value(
    properties,
    'properties',
    'The font properties must be a Map<String, dynamic>',
  );
}

dynamic _get(dynamic obj, String key) {
  if (obj == null) {
    return null;
  }
  if (obj is Map) {
    return obj[key];
  }
  try {
    switch (key) {
      case 'fontMatrix':
        return obj.fontMatrix;
      case 'widths':
        return obj.widths;
      case 'defaultWidth':
        return obj.defaultWidth;
      case 'isInternalFont':
        return obj.isInternalFont;
      case 'hasIncludedToUnicodeMap':
        return obj.hasIncludedToUnicodeMap;
      case 'hasEncoding':
        return obj.hasEncoding;
      case 'toUnicode':
        return obj.toUnicode;
      case 'defaultEncoding':
        return obj.defaultEncoding;
      case 'baseEncodingName':
        return obj.baseEncodingName;
      case 'differences':
        return obj.differences;
      case 'fallbackToUnicode':
        return obj.fallbackToUnicode;
      case 'platform':
        return obj.platform;
      case 'encoding':
        return obj.encoding;
      case 'language':
        return obj.language;
      case 'disableFontFace':
        return obj.disableFontFace;
      case 'fontExtraProperties':
        return obj.fontExtraProperties;
    }
  } on NoSuchMethodError {
    // The property doesn't exist, i.e. it's `undefined` in JavaScript.
  }
  return null;
}

void _set(dynamic obj, String key, dynamic value) {
  if (obj is Map) {
    obj[key] = value;
    return;
  }
  try {
    switch (key) {
      case 'defaultWidth':
        obj.defaultWidth = value;
        return;
    }
  } on NoSuchMethodError {
    // Ignore unknown properties.
  }
}

/// Mirrors the JavaScript truthiness of [value].
bool _truthy(dynamic value) {
  if (value == null || value == false) {
    return false;
  }
  if (value is num) {
    return value != 0 && !value.isNaN;
  }
  if (value is String) {
    return value.isNotEmpty;
  }
  return true;
}

/// Mirrors the JavaScript `a || b` expression.
T _or<T>(T? a, T b) => _truthy(a) ? a as T : b;

num? _num(dynamic value) => value is num ? value : null;

int? _int(dynamic value) =>
    value is num && value.isFinite ? value.toInt() : null;

int _toInt(dynamic value) =>
    value is int ? value : int.tryParse(value.toString()) ?? -1;

/// Mirrors JavaScript's `Math.round`.
num _jsRound(num value) =>
    value.isFinite ? (value + 0.5).floorToDouble() : value;

/// Mirrors JavaScript's `ToInt16` conversion, as done by `DataView.setInt16`.
int _toInt16(num value) {
  if (!value.isFinite) {
    return 0;
  }
  return value.truncate().toSigned(16);
}

/// Mirrors JavaScript's `ToInt32` conversion.
int _toInt32(num value) {
  if (!value.isFinite) {
    return 0;
  }
  return value.truncate().toSigned(32);
}

/// Mirrors reading a typed array in JavaScript, where an out-of-range index
/// is `undefined` (which becomes zero in the bitwise operations of the
/// callers).
int _byteAt(Uint8List data, int index) =>
    index >= 0 && index < data.length ? data[index] : 0;

/// Mirrors writing a typed array in JavaScript, where an out-of-range index is
/// ignored.
void _setByte(Uint8List data, int index, int value) {
  if (index >= 0 && index < data.length) {
    data[index] = value & 0xff;
  }
}

int _readUint32(BaseStream stream) => stream.getInt32() & 0xffffffff;

int _streamStart(BaseStream stream) => stream is Stream ? stream.start : 0;

void _setListAt<T>(List<T?> list, int index, T value) {
  while (list.length <= index) {
    list.add(null);
  }
  list[index] = value;
}

dynamic _mapGet(dynamic obj, int key) {
  if (obj is Map) {
    return obj[key] ?? obj[key.toString()];
  }
  if (obj is List) {
    return key >= 0 && key < obj.length ? obj[key] : null;
  }
  return null;
}

/// Returns the (non-null) glyph name of the [differences] for [charCode].
String? _differenceAt(dynamic differences, int charCode) {
  final value = _mapGet(differences, charCode);
  return value is String ? value : null;
}

/// Mirrors the `length` of the (sparse) JavaScript `differences` array.
int _differencesLength(dynamic differences) {
  if (differences is List) {
    return differences.length;
  }
  if (differences is Map) {
    var length = 0;
    for (final key in differences.keys) {
      final code = _toInt(key);
      if (code + 1 > length) {
        length = code + 1;
      }
    }
    return length;
  }
  return 0;
}

/// Iterates a (sparse) `List`, or a `Map` keyed by char codes, in the order
/// of a JavaScript `for...in` loop.
Iterable<(int, dynamic)> _sparseEntries(dynamic obj) sync* {
  if (obj is List) {
    for (var i = 0; i < obj.length; i++) {
      if (obj[i] != null) {
        yield (i, obj[i]);
      }
    }
  } else if (obj is Map) {
    final entries = <int, dynamic>{};
    for (final entry in obj.entries) {
      final key = entry.key;
      final code = key is int ? key : int.tryParse(key.toString());
      if (code != null && entry.value != null) {
        entries[code] = entry.value;
      }
    }
    for (final code in _jsKeyOrder(entries)) {
      yield (code, entries[code]);
    }
  }
}

/// Returns the keys of [map] in the iteration order of a JavaScript object,
/// i.e. the (non-negative) integer keys in ascending order followed by the
/// remaining keys in insertion order.
List<int> _jsKeyOrder(Map<int, dynamic> map) {
  final indices = <int>[], others = <int>[];
  for (final key in map.keys) {
    (key >= 0 ? indices : others).add(key);
  }
  indices.sort();
  return indices..addAll(others);
}

/// A stable sort, like `Array.prototype.sort` in JavaScript.
void _stableSort<T>(List<T> list, int Function(T a, T b) compare) {
  final indexed = List<(int, T)>.generate(
    list.length,
    (i) => (i, list[i]),
    growable: false,
  );
  indexed.sort((a, b) {
    final result = compare(a.$2, b.$2);
    return result != 0 ? result : a.$1 - b.$1;
  });
  for (var i = 0; i < indexed.length; i++) {
    list[i] = indexed[i].$2;
  }
}

Map<int, int>? _cidToGidMap(dynamic value) {
  if (value is Map) {
    if (value.isEmpty) {
      return null;
    }
    final map = <int, int>{};
    for (final entry in value.entries) {
      final key = entry.key, gid = entry.value;
      if (key is int && gid is int) {
        map[key] = gid;
      }
    }
    return map;
  }
  if (value is List) {
    if (value.isEmpty) {
      return null;
    }
    final map = <int, int>{};
    for (var i = 0; i < value.length; i++) {
      final gid = value[i];
      if (gid is int) {
        map[i] = gid;
      }
    }
    return map;
  }
  return null;
}

List<String> _stringList(List<dynamic> list) => <String>[
      for (final value in list) value is String ? value : '',
    ];

String? _standardEncodingAt(dynamic index) {
  if (index is! num || !index.isFinite || index != index.truncate()) {
    return null;
  }
  final i = index.toInt();
  return i >= 0 && i < standardEncoding.length ? standardEncoding[i] : null;
}

/// Mirrors JavaScript's `String.prototype.codePointAt`.
int _codePointAt(String str, int index) {
  final first = str.codeUnitAt(index);
  if (first >= 0xd800 && first <= 0xdbff && index + 1 < str.length) {
    final second = str.codeUnitAt(index + 1);
    if (second >= 0xdc00 && second <= 0xdfff) {
      return (first - 0xd800) * 0x400 + second - 0xdc00 + 0x10000;
    }
  }
  return first;
}
