// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:typed_data';

import '../shared/util.dart';
import 'base_stream.dart';
import 'cff_parser.dart';
import 'cmap.dart';
import 'core_utils.dart';
import 'fonts_utils.dart';
import 'stream.dart';
import 'type1_parser.dart';

class _FoundBlock {
  const _FoundBlock(this.found, this.length);

  final bool found;
  final int length;
}

_FoundBlock _findBlock(
  Uint8List streamBytes,
  List<int> signature,
  int startIndex,
) {
  final streamBytesLength = streamBytes.length;
  final signatureLength = signature.length;
  final scanLength = streamBytesLength - signatureLength;

  // NOTE: Negative indices never match in JavaScript (they read `undefined`),
  // hence starting at zero is equivalent.
  var i = startIndex < 0 ? 0 : startIndex;
  var found = false;
  while (i < scanLength) {
    var j = 0;
    while (j < signatureLength && streamBytes[i + j] == signature[j]) {
      j++;
    }
    if (j >= signatureLength) {
      // `signature` found, skip over whitespace.
      i += j;
      while (i < streamBytesLength && isWhiteSpace(streamBytes[i])) {
        i++;
      }
      found = true;
      break;
    }
    i++;
  }
  return _FoundBlock(found, i);
}

class _StreamBlock {
  const _StreamBlock(this.stream, this.length);

  final Stream stream;
  final int length;
}

_StreamBlock _getHeaderBlock(BaseStream stream, int? suggestedLength) {
  const eexecSignature = [0x65, 0x65, 0x78, 0x65, 0x63];

  final streamStartPos = stream.pos; // Save the initial stream position.
  Uint8List? headerBytes;
  int? headerBytesLength;
  _FoundBlock block;
  try {
    headerBytes = stream.getBytes(suggestedLength);
    headerBytesLength = headerBytes.length;
  } catch (_) {
    // Ignore errors if the `suggestedLength` is huge enough that a Uint8Array
    // cannot hold the result of `getBytes`, and fallback to simply checking
    // the entire stream (fixes issue3928.pdf).
  }

  if (headerBytes != null &&
      suggestedLength != null &&
      headerBytesLength == suggestedLength) {
    // Most of the time `suggestedLength` is correct, so to speed things up we
    // initially only check the last few bytes to see if the header was found.
    // Otherwise we (potentially) check the entire stream to prevent errors in
    // `Type1Parser` (fixes issue5686.pdf).
    block = _findBlock(
      headerBytes,
      eexecSignature,
      suggestedLength - 2 * eexecSignature.length,
    );

    if (block.found && block.length == suggestedLength) {
      return _StreamBlock(Stream(headerBytes), suggestedLength);
    }
  }
  warn('Invalid "Length1" property in Type1 font -- trying to recover.');
  stream.pos = streamStartPos; // Reset the stream position.

  const scanBlockLength = 2048;
  int? actualLength;
  while (true) {
    final scanBytes = stream.peekBytes(scanBlockLength);
    block = _findBlock(scanBytes, eexecSignature, 0);

    if (block.length == 0) {
      break;
    }
    stream.pos += block.length; // Update the stream position.

    if (block.found) {
      actualLength = stream.pos - streamStartPos;
      break;
    }
  }
  stream.pos = streamStartPos; // Reset the stream position.

  if (actualLength != null && actualLength != 0) {
    return _StreamBlock(Stream(stream.getBytes(actualLength)), actualLength);
  }
  warn('Unable to recover "Length1" property in Type1 font -- using as is.');
  final bytes = stream.getBytes(suggestedLength);
  return _StreamBlock(Stream(bytes), suggestedLength ?? bytes.length);
}

_StreamBlock _getEexecBlock(BaseStream stream, int? suggestedLength) {
  // We should ideally parse the eexec block to ensure that `suggestedLength`
  // is correct, so we don't truncate the block data if it's too small.
  // However, this would also require checking if the fixed-content portion
  // exists (using the 'Length3' property), and ensuring that it's valid.
  //
  // Given that `suggestedLength` almost always is correct, all the validation
  // would require a great deal of unnecessary parsing for most fonts.
  // To save time, we always fetch the entire stream instead, which also avoid
  // issues if `suggestedLength` is huge (see comment in `getHeaderBlock`).
  //
  // NOTE: This means that the function can include the fixed-content portion
  // in the returned eexec block. In practice this does *not* seem to matter,
  // since `Type1Parser_extractFontProgram` will skip over any non-commands.
  final eexecBytes = stream.getBytes();
  if (eexecBytes.isEmpty) {
    throw FormatError('getEexecBlock - no font program found.');
  }
  return _StreamBlock(Stream(eexecBytes), eexecBytes.length);
}

int? _intProperty(Map<String, dynamic> properties, String key) {
  final value = properties[key];
  return value is num ? value.toInt() : null;
}

/// Type1Font is also a CIDFontType0.
class Type1Font {
  Type1Font(String name, BaseStream file, Map<String, dynamic> properties) {
    // Some bad generators embed pfb file as is, we have to strip 6-byte header.
    // Also, length1 and length2 might be off by 6 bytes as well.
    // http://www.math.ubc.ca/~cass/piscript/type1.pdf
    const pfbHeaderSize = 6;
    var headerBlockLength = _intProperty(properties, 'length1');
    int? eexecBlockLength = _intProperty(properties, 'length2');
    var pfbHeader = file.peekBytes(pfbHeaderSize);
    final pfbHeaderPresent =
        pfbHeader.length >= 2 && pfbHeader[0] == 0x80 && pfbHeader[1] == 0x01;
    if (pfbHeaderPresent) {
      file.skip(pfbHeaderSize);
      headerBlockLength = _readPfbLength(pfbHeader);
    }

    // Get the data block containing glyphs and subrs information
    final headerBlock = _getHeaderBlock(file, headerBlockLength);
    final headerBlockParser = Type1Parser(
      headerBlock.stream,
      false,
      SEAC_ANALYSIS_ENABLED,
    );
    headerBlockParser.extractFontHeader(properties);

    if (pfbHeaderPresent) {
      pfbHeader = file.getBytes(pfbHeaderSize);
      eexecBlockLength = _readPfbLength(pfbHeader);
    }

    // Decrypt the data blocks and retrieve it's content
    final eexecBlock = _getEexecBlock(file, eexecBlockLength);
    final eexecBlockParser = Type1Parser(
      eexecBlock.stream,
      true,
      SEAC_ANALYSIS_ENABLED,
    );
    final data = eexecBlockParser.extractFontProgram(properties);
    for (final entry in data.properties.entries) {
      properties[entry.key] = entry.value;
    }
    _rawFileLength = headerBlock.length + eexecBlock.length;

    charstrings = data.charstrings;
    final type2Charstrings = getType2Charstrings(charstrings);
    final subrs = getType2Subrs(data.subrs);

    this.data = wrap(name, type2Charstrings, charstrings, subrs, properties);
    seacs = getSeacs(data.charstrings);
  }

  late final int _rawFileLength;

  late final List<Type1CharStringObject> charstrings;

  late final Uint8List data;

  /// Sparse list (indexed by glyph id) of the `seac` data of the glyphs.
  late final List<List<num>?> seacs;

  static int _readPfbLength(Uint8List pfbHeader) {
    if (pfbHeader.length < 6) {
      return 0;
    }
    return ((pfbHeader[5] << 24) |
            (pfbHeader[4] << 16) |
            (pfbHeader[3] << 8) |
            pfbHeader[2])
        .toSigned(32);
  }

  int get numGlyphs => charstrings.length + 1;

  List<String> getCharset() {
    final charset = <String>['.notdef'];
    for (final charstring in charstrings) {
      charset.add(charstring.glyphName);
    }
    return charset;
  }

  Map<int, int> getGlyphMapping(Map<String, dynamic> properties) {
    final charstrings = this.charstrings;

    if (properties['composite'] == true) {
      final charCodeToGlyphId = <int, int>{};
      final cMap = properties['cMap'] as CMap;
      // Map CIDs directly to GIDs.
      for (var glyphId = 0, charstringsLen = charstrings.length;
          glyphId < charstringsLen;
          glyphId++) {
        final charCode = cMap.charCodeOf(glyphId);
        // Add 1 because glyph 0 is duplicated.
        charCodeToGlyphId[charCode] = glyphId + 1;
      }
      return charCodeToGlyphId;
    }

    final glyphNames = <String>['.notdef'];
    Map<int, int>? builtInEncoding;
    int glyphId;
    for (glyphId = 0; glyphId < charstrings.length; glyphId++) {
      glyphNames.add(charstrings[glyphId].glyphName);
    }
    final encoding = properties['builtInEncoding'];
    if (encoding is List) {
      builtInEncoding = <int, int>{};
      for (var charCode = 0; charCode < encoding.length; charCode++) {
        final glyphName = encoding[charCode];
        if (glyphName == null) {
          continue;
        }
        glyphId = glyphNames.indexOf(glyphName as String);
        if (glyphId >= 0) {
          builtInEncoding[charCode] = glyphId;
        }
      }
    } else if (encoding is Map) {
      builtInEncoding = <int, int>{};
      for (final entry in encoding.entries) {
        glyphId = glyphNames.indexOf(entry.value as String);
        if (glyphId >= 0) {
          builtInEncoding[entry.key as int] = glyphId;
        }
      }
    }

    return type1FontGlyphMapping(properties, builtInEncoding, glyphNames);
  }

  bool hasGlyphId(int id) {
    if (id < 0 || id >= numGlyphs) {
      return false;
    }
    if (id == 0) {
      // notdef is always defined.
      return true;
    }
    final glyph = charstrings[id - 1];
    return glyph.charstring.isNotEmpty;
  }

  List<List<num>?> getSeacs(List<Type1CharStringObject> charstrings) {
    final seacMap = <List<num>?>[];
    for (var i = 0, ii = charstrings.length; i < ii; i++) {
      final charstring = charstrings[i];
      final seac = charstring.seac;
      if (seac != null) {
        // Offset by 1 for .notdef
        while (seacMap.length <= i + 1) {
          seacMap.add(null);
        }
        seacMap[i + 1] = seac;
      }
    }
    return seacMap;
  }

  List<List<int>> getType2Charstrings(
    List<Type1CharStringObject> type1Charstrings,
  ) {
    final type2Charstrings = <List<int>>[];
    for (final type1Charstring in type1Charstrings) {
      type2Charstrings.add(type1Charstring.charstring);
    }
    return type2Charstrings;
  }

  List<List<int>> getType2Subrs(List<Uint8List?> type1Subrs) {
    var bias = 0;
    final count = type1Subrs.length;
    if (count < 1133) {
      bias = 107;
    } else if (count < 33769) {
      bias = 1131;
    } else {
      bias = 32768;
    }

    // Add a bunch of empty subrs to deal with the Type2 bias
    final type2Subrs = <List<int>>[];
    int i;
    for (i = 0; i < bias; i++) {
      type2Subrs.add(const [0x0b]);
    }

    for (i = 0; i < count; i++) {
      final subr = type1Subrs[i];
      if (subr == null) {
        // Missing (sparse) subroutines are `undefined` in JavaScript, which
        // makes `CFFIndex.add` throw.
        throw FormatError('Type1 font is missing the subroutine #$i.');
      }
      type2Subrs.add(subr);
    }

    return type2Subrs;
  }

  Uint8List wrap(
    String name,
    List<List<int>> glyphs,
    List<Type1CharStringObject> charstrings,
    List<List<int>> subrs,
    Map<String, dynamic> properties,
  ) {
    final cff = CFF(_rawFileLength);
    cff.header = CFFHeader(1, 0, 4, 4);

    cff.names = [name];

    final strings = CFFStrings();
    final topDict = CFFTopDict(strings);
    // CFF strings IDs 0...390 are predefined names, so refering
    // to entries in our own String INDEX starts at SID 391.
    topDict.setByName('version', 391);
    topDict.setByName('Notice', 392);
    topDict.setByName('FullName', 393);
    topDict.setByName('FamilyName', 394);
    topDict.setByName('Weight', 395);
    topDict.setByName('Encoding', null); // placeholder
    topDict.setByName('FontMatrix', properties['fontMatrix']);
    topDict.setByName('FontBBox', properties['bbox']);
    topDict.setByName('charset', null); // placeholder
    topDict.setByName('CharStrings', null); // placeholder
    topDict.setByName('Private', null); // placeholder
    cff.topDict = topDict;

    strings.add('Version 0.11'); // Version
    strings.add('See original notice'); // Notice
    strings.add(name); // FullName
    strings.add(name); // FamilyName
    strings.add('Medium'); // Weight
    cff.strings = strings;

    cff.globalSubrIndex = CFFIndex();

    final count = glyphs.length;
    final charsetArray = <String>['.notdef'];
    for (var i = 0; i < count; i++) {
      final glyphName = charstrings[i].glyphName;
      final index = CFFStandardStrings.indexOf(glyphName);
      if (index == -1) {
        strings.add(glyphName);
      }
      charsetArray.add(glyphName);
    }
    cff.charset = CFFCharset(false, 0, charsetArray);

    final charStringsIndex = CFFIndex();
    charStringsIndex.add([0x8b, 0x0e]); // .notdef
    for (var i = 0; i < count; i++) {
      charStringsIndex.add(glyphs[i]);
    }
    cff.charStrings = charStringsIndex;

    final privateDict = CFFPrivateDict(strings);
    privateDict.setByName('Subrs', null); // placeholder
    const fields = [
      'BlueValues',
      'OtherBlues',
      'FamilyBlues',
      'FamilyOtherBlues',
      'StemSnapH',
      'StemSnapV',
      'BlueShift',
      'BlueFuzz',
      'BlueScale',
      'LanguageGroup',
      'ExpansionFactor',
      'ForceBold',
      'StdHW',
      'StdVW',
    ];
    final privateData = properties['privateData'];
    for (final field in fields) {
      if (privateData is! Map || !privateData.containsKey(field)) {
        continue;
      }
      var value = privateData[field];
      if (value is List) {
        // All of the private dictionary array data in CFF must be stored as
        // "delta-encoded" numbers.
        final values = List<num>.from(value);
        for (var j = values.length - 1; j > 0; j--) {
          values[j] -= values[j - 1]; // ... difference from previous value
        }
        privateData[field] = value = values;
      }
      privateDict.setByName(field, value);
    }
    cff.topDict!.privateDict = privateDict;

    final subrIndex = CFFIndex();
    for (final subr in subrs) {
      subrIndex.add(subr);
    }
    privateDict.subrsIndex = subrIndex;

    final compiler = CFFCompiler(cff);
    return compiler.compile();
  }
}
