// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:typed_data';

import '../shared/util.dart';
import 'base_stream.dart';
import 'cff_parser.dart';
import 'cmap.dart';
import 'fonts_utils.dart';

class CFFFont {
  CFFFont(BaseStream file, this.properties) {
    final bytes = file.getBytes();
    final parser = CFFParser(bytes, properties, SEAC_ANALYSIS_ENABLED);
    cff = parser.parse();
    cff.duplicateFirstGlyph();
    final compiler = CFFCompiler(cff);
    seacs = cff.seacs;
    try {
      data = compiler.compile();
    } catch (_) {
      warn('Failed to compile font ${properties['loadedName']}');
      // There may have just been an issue with the compiler, set the data
      // anyway and hope the font loaded.
      data = bytes;
    }
    _createBuiltInEncoding();
  }

  final Map<String, dynamic> properties;

  late final CFF cff;

  late final Uint8List data;

  /// Sparse list (indexed by glyph id) of the `seac` data of the glyphs.
  late final List<dynamic> seacs;

  int get numGlyphs => cff.charStrings!.count;

  List<dynamic> getCharset() => cff.charset!.charset;

  /// NOTE: The [properties] argument is unused, since the properties are
  /// stored in the instance, but it's accepted for API compatibility with
  /// `Type1Font.getGlyphMapping`.
  Map<int, int> getGlyphMapping([Map<String, dynamic>? properties]) {
    final cff = this.cff;
    final props = this.properties;
    final cidToGidMap = props['cidToGidMap'];
    final cMap = props['cMap'] as CMap?;
    final charsets = cff.charset!.charset;
    Map<int, int> charCodeToGlyphId;
    int glyphId;

    if (props['composite'] == true) {
      Map<int, int>? invCidToGidMap;
      if (cidToGidMap is List && cidToGidMap.isNotEmpty) {
        invCidToGidMap = <int, int>{};
        for (var i = 0, ii = cidToGidMap.length; i < ii; i++) {
          final gid = cidToGidMap[i];
          if (gid is int) {
            invCidToGidMap[gid] = i;
          }
        }
      } else if (cidToGidMap is Map && cidToGidMap.isNotEmpty) {
        invCidToGidMap = <int, int>{};
        final cids = cidToGidMap.keys.whereType<int>().toList()..sort();
        for (final cid in cids) {
          final gid = cidToGidMap[cid];
          if (gid is int) {
            invCidToGidMap[gid] = cid;
          }
        }
      }

      charCodeToGlyphId = <int, int>{};
      int charCode;
      if (cff.isCIDFont) {
        // If the font is actually a CID font then we should use the charset
        // to map CIDs to GIDs.
        for (glyphId = 0; glyphId < charsets.length; glyphId++) {
          final cid = charsets[glyphId];
          charCode = cMap!.charCodeOf(cid);

          if (invCidToGidMap?[charCode] != null) {
            // According to the PDF specification, see Table 117, it's not clear
            // that a /CIDToGIDMap should be used with any non-TrueType fonts,
            // however it's necessary to do so in order to fix issue 15559.
            //
            // It seems, in the CFF-case, that the /CIDToGIDMap needs to be used
            // "inverted" compared to the TrueType-case. Here it thus seem to be
            // a charCode mapping, rather than the normal CID to GID mapping.
            charCode = invCidToGidMap![charCode]!;
          }
          charCodeToGlyphId[charCode] = glyphId;
        }
      } else {
        // If it is NOT actually a CID font then CIDs should be mapped
        // directly to GIDs.
        for (glyphId = 0; glyphId < cff.charStrings!.count; glyphId++) {
          charCode = cMap!.charCodeOf(glyphId);
          charCodeToGlyphId[charCode] = glyphId;
        }
      }
      return charCodeToGlyphId;
    }

    dynamic encoding = cff.encoding?.encoding;
    if (props['isInternalFont'] == true) {
      encoding = props['defaultEncoding'];
    }
    charCodeToGlyphId = type1FontGlyphMapping(props, encoding, charsets);
    return charCodeToGlyphId;
  }

  bool hasGlyphId(int id) => cff.hasGlyphId(id);

  void _createBuiltInEncoding() {
    final charset = cff.charset;
    final encoding = cff.encoding;
    if (charset == null || encoding == null) {
      return;
    }
    final charsets = charset.charset, encodings = encoding.encoding;
    final map = <String?>[];

    final charCodes = encodings.keys.toList()..sort();
    for (final charCode in charCodes) {
      final glyphId = encodings[charCode]!;
      if (glyphId >= 0 && glyphId < charsets.length) {
        final glyphName = charsets[glyphId];
        if (glyphName is String && glyphName.isNotEmpty && charCode >= 0) {
          while (map.length <= charCode) {
            map.add(null);
          }
          map[charCode] = glyphName;
        }
      }
    }
    if (map.isNotEmpty) {
      properties['builtInEncoding'] = map;
    }
  }
}
