// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// DOM side of pdf.js `display/font_loader.js`: the [FontLoader] attaching
/// the embedded fonts to the document, and the DOM methods of
/// [FontFaceObject] (native `FontFace`, `@font-face` rule, glyph `Path2D`s).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../shared/util.dart' show DrawOPS, warn;
import 'font_face_object.dart' show FontFaceObject;
import 'obj_bin_transform_display.dart' show FontPathInfo;
import 'pdf_objects.dart';

export 'font_face_object.dart' show FontFaceObject;

class _LoadingRequest {
  _LoadingRequest(this.callback);

  final void Function() callback;
  bool done = false;
  late final void Function() complete;
}

class FontLoader {
  FontLoader({
    web.Document? ownerDocument,
    web.HTMLStyleElement? styleElement, // For testing only.
  })  : _document = ownerDocument ?? web.document,
        styleElement = styleElement;

  final web.Document _document;

  final Set<String> _systemFonts = <String>{};

  final Set<web.FontFace> nativeFontFaces = <web.FontFace>{};

  web.HTMLStyleElement? styleElement;

  final List<_LoadingRequest> loadingRequests = <_LoadingRequest>[];

  int loadTestFontId = 0;

  void addNativeFontFace(web.FontFace nativeFontFace) {
    nativeFontFaces.add(nativeFontFace);
    _document.fonts.add(nativeFontFace);
  }

  void removeNativeFontFace(web.FontFace nativeFontFace) {
    nativeFontFaces.remove(nativeFontFace);
    _document.fonts.delete(nativeFontFace);
  }

  void insertRule(String rule) {
    var styleElement = this.styleElement;
    if (styleElement == null) {
      styleElement = this.styleElement =
          _document.createElement('style') as web.HTMLStyleElement;
      _document.documentElement!
          .getElementsByTagName('head')
          .item(0)!
          .append(styleElement);
    }
    final styleSheet = styleElement.sheet!;
    styleSheet.insertRule(rule, styleSheet.cssRules.length);
  }

  void clear() {
    for (final nativeFontFace in nativeFontFaces) {
      _document.fonts.delete(nativeFontFace);
    }
    nativeFontFaces.clear();
    _systemFonts.clear();

    // Note: ChildNode.remove doesn't throw if the parentNode is undefined.
    styleElement?.remove();
    styleElement = null;
  }

  Future<void> loadSystemFont(FontFaceObject font) async {
    final info = font.systemFontInfo;
    if (info == null || _systemFonts.contains(info['loadedName'])) {
      return;
    }
    assert(
      !font.disableFontFace,
      "loadSystemFont shouldn't be called when `disableFontFace` is set.",
    );

    if (isFontLoadingAPISupported) {
      final loadedName = info['loadedName'] as String;
      final src = info['src'] as String;
      final style = info['style'];
      final descriptors = web.FontFaceDescriptors();
      if (style is Map) {
        final fontStyle = style['style'];
        final fontWeight = style['weight'];
        if (fontStyle is String) {
          descriptors.style = fontStyle;
        }
        if (fontWeight != null) {
          descriptors.weight = '$fontWeight';
        }
      }
      final fontFace = web.FontFace(loadedName, src.toJS, descriptors);
      addNativeFontFace(fontFace);
      try {
        await fontFace.load().toDart;
        _systemFonts.add(loadedName);
        font.inspectFont?.call(font);
      } catch (_) {
        warn(
          'Cannot load system font: ${info['baseFontName']}, installing it '
          'could help to improve PDF rendering.',
        );

        removeNativeFontFace(fontFace);
      }
      return;
    }

    throw UnsupportedError(
      'Not implemented: loadSystemFont without the Font Loading API.',
    );
  }

  Future<void> bind(FontFaceObject font) async {
    // Add the font to the DOM only once; skip if the font is already loaded.
    if (font.attached || (font.missingFile && font.systemFontInfo == null)) {
      return;
    }
    font.attached = true;

    if (font.systemFontInfo != null) {
      await loadSystemFont(font);
      return;
    }

    if (isFontLoadingAPISupported) {
      final nativeFontFace = font.createNativeFontFace();
      if (nativeFontFace != null) {
        addNativeFontFace(nativeFontFace);
        try {
          await nativeFontFace.loaded.toDart;
        } catch (ex) {
          warn("Failed to load font '${nativeFontFace.family}': '$ex'.");

          // When font loading failed, fall back to the built-in font renderer.
          font.disableFontFace = true;
          rethrow;
        }
      }
      return; // The font was, asynchronously, loaded.
    }

    // !this.isFontLoadingAPISupported
    final rule = font.createFontFaceRule();
    if (rule != null) {
      insertRule(rule);

      if (isSyncFontLoadingSupported) {
        return; // The font was, synchronously, loaded.
      }
      final completer = Completer<void>();
      final request = _queueLoadingCallback(completer.complete);
      _prepareFontLoadEvent(font, request);
      await completer.future;
      // The font was, asynchronously, loaded.
    }
  }

  bool? _isFontLoadingAPISupported;

  bool get isFontLoadingAPISupported {
    // `document.fonts` is always available in the browsers supported by the
    // `web` package; the CSS path is used when a test passes `styleElement`.
    return _isFontLoadingAPISupported ??= styleElement == null;
  }

  bool? _isSyncFontLoadingSupported;

  bool get isSyncFontLoadingSupported {
    // Firefox, from version 14, supports synchronous font loading.
    return _isSyncFontLoadingSupported ??=
        web.window.navigator.userAgent.contains('Firefox');
  }

  _LoadingRequest _queueLoadingCallback(void Function() callback) {
    final loadingRequests = this.loadingRequests;
    final request = _LoadingRequest(callback);
    void completeRequest() {
      assert(!request.done, 'completeRequest() cannot be called twice.');
      request.done = true;

      // Sending all completed requests in order of how they were queued.
      while (loadingRequests.isNotEmpty && loadingRequests.first.done) {
        final otherRequest = loadingRequests.removeAt(0);
        Timer.run(otherRequest.callback);
      }
    }

    request.complete = completeRequest;
    loadingRequests.add(request);
    return request;
  }

  // This is a CFF font with 1 glyph for '.' that fills its entire width
  // and height.
  static final String _loadTestFont = latin1.decode(base64Decode(
    'T1RUTwALAIAAAwAwQ0ZGIDHtZg4AAAOYAAAAgUZGVE1lkzZwAAAEHAAAABxHREVGABQA'
    'FQAABDgAAAAeT1MvMlYNYwkAAAEgAAAAYGNtYXABDQLUAAACNAAAAUJoZWFk/xVFDQAA'
    'ALwAAAA2aGhlYQdkA+oAAAD0AAAAJGhtdHgD6AAAAAAEWAAAAAZtYXhwAAJQAAAAARgA'
    'AAAGbmFtZVjmdH4AAAGAAAAAsXBvc3T/hgAzAAADeAAAACAAAQAAAAEAALZRFsRfDzz1'
    'AAsD6AAAAADOBOTLAAAAAM4KHDwAAAAAA+gDIQAAAAgAAgAAAAAAAAABAAADIQAAAFoD'
    '6AAAAAAD6AABAAAAAAAAAAAAAAAAAAAAAQAAUAAAAgAAAAQD6AH0AAUAAAKKArwAAACM'
    'AooCvAAAAeAAMQECAAACAAYJAAAAAAAAAAAAAQAAAAAAAAAAAAAAAFBmRWQAwAAuAC4D'
    'IP84AFoDIQAAAAAAAQAAAAAAAAAAACAAIAABAAAADgCuAAEAAAAAAAAAAQAAAAEAAAAA'
    'AAEAAQAAAAEAAAAAAAIAAQAAAAEAAAAAAAMAAQAAAAEAAAAAAAQAAQAAAAEAAAAAAAUA'
    'AQAAAAEAAAAAAAYAAQAAAAMAAQQJAAAAAgABAAMAAQQJAAEAAgABAAMAAQQJAAIAAgAB'
    'AAMAAQQJAAMAAgABAAMAAQQJAAQAAgABAAMAAQQJAAUAAgABAAMAAQQJAAYAAgABWABY'
    'AAAAAAAAAwAAAAMAAAAcAAEAAAAAADwAAwABAAAAHAAEACAAAAAEAAQAAQAAAC7//wAA'
    'AC7////TAAEAAAAAAAABBgAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAMAAAAAAAD/gwAyAAAAAQAAAAAAAAAAAAAAAAAA'
    'AAABAAQEAAEBAQJYAAEBASH4DwD4GwHEAvgcA/gXBIwMAYuL+nz5tQXkD5j3CBLnEQAC'
    'AQEBIVhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYAAABAQAADwACAQEEE/t3'
    'Dov6fAH6fAT+fPp8+nwHDosMCvm1Cvm1DAz6fBQAAAAAAAABAAAAAMmJbzEAAAAAzgTj'
    'FQAAAADOBOQpAAEAAAAAAAAADAAUAAQAAAABAAAAAgABAAAAAAAAAAAD6AAAAAAAAA==',
  ));

  void _prepareFontLoadEvent(FontFaceObject font, _LoadingRequest request) {
    // Hack begin
    // There's currently no event when a font has finished downloading so the
    // following code is a dirty hack to 'guess' when a font is ready.
    // It's assumed fonts are loaded in order, so add a known test font after
    // the desired fonts and then test for the loading of that test font.

    int int32(String data, int offset) {
      return ((data.codeUnitAt(offset) << 24) |
              (data.codeUnitAt(offset + 1) << 16) |
              (data.codeUnitAt(offset + 2) << 8) |
              (data.codeUnitAt(offset + 3) & 0xff))
          .toSigned(32);
    }

    String string32(int value) {
      return String.fromCharCodes(<int>[
        (value >> 24) & 0xff,
        (value >> 16) & 0xff,
        (value >> 8) & 0xff,
        value & 0xff,
      ]);
    }

    String spliceString(String s, int offset, int remove, String insert) {
      final chunk1 = s.substring(0, offset);
      final chunk2 = s.substring(offset + remove);
      return chunk1 + insert + chunk2;
    }

    int i;

    // The temporary canvas is used to determine if fonts are loaded.
    final canvas = _document.createElement('canvas') as web.HTMLCanvasElement;
    canvas.width = 1;
    canvas.height = 1;
    final ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;

    var called = 0;
    void isFontReady(String name, void Function() callback) {
      // With setTimeout clamping this gives the font ~100ms to load.
      if (++called > 30) {
        warn('Load test font never loaded.');
        callback();
        return;
      }
      ctx.font = '30px $name';
      ctx.fillText('.', 0, 20);
      final imageData = ctx.getImageData(0, 0, 1, 1);
      if (imageData.data.toDart[3] > 0) {
        callback();
        return;
      }
      Timer.run(() => isFontReady(name, callback));
    }

    final loadTestFontId =
        'lt${DateTime.now().millisecondsSinceEpoch}${this.loadTestFontId++}';
    // Chromium seems to cache fonts based on a hash of the actual font data,
    // so the font must be modified for each load test else it will appear to
    // be loaded already.
    // TODO: This could maybe be made faster by avoiding the btoa of the full
    // font by splitting it in chunks before hand and padding the font id.
    var data = _loadTestFont;
    const commentOffset = 976; // has to be on 4 byte boundary (for checksum)
    data = spliceString(
      data,
      commentOffset,
      loadTestFontId.length,
      loadTestFontId,
    );
    // CFF checksum is important for IE, adjusting it
    const cffChecksumOffset = 16;
    const xxxxValue = 0x58585858; // the "comment" filled with 'X'
    var checksum = int32(data, cffChecksumOffset);
    final ii = loadTestFontId.length - 3;
    for (i = 0; i < ii; i += 4) {
      checksum = (checksum - xxxxValue + int32(loadTestFontId, i)).toSigned(32);
    }
    if (i < loadTestFontId.length) {
      // align to 4 bytes boundary
      checksum = (checksum - xxxxValue + int32('${loadTestFontId}XXX', i))
          .toSigned(32);
    }
    data = spliceString(data, cffChecksumOffset, 4, string32(checksum));

    final url = 'url(data:font/opentype;base64,'
        '${base64Encode(latin1.encode(data))});';
    final rule = '@font-face {font-family:"$loadTestFontId";src:$url}';
    insertRule(rule);

    final div = _document.createElement('div') as web.HTMLDivElement;
    div.style.visibility = 'hidden';
    div.style.width = div.style.height = '10px';
    div.style.position = 'absolute';
    div.style.top = div.style.left = '0px';

    for (final name in <String?>[font.loadedName, loadTestFontId]) {
      final span = _document.createElement('span') as web.HTMLSpanElement;
      span.textContent = 'Hi';
      span.style.fontFamily = name ?? '';
      div.append(span);
    }
    _document.body!.append(div);

    isFontReady(loadTestFontId, () {
      div.remove();
      request.complete();
    });
    // Hack end
  }
}

/// The DOM methods of pdf.js' `FontFaceObject`.
extension FontFaceObjectDom on FontFaceObject {
  web.FontFace? createNativeFontFace() {
    final data = this.data;
    if (data == null || disableFontFace) {
      return null;
    }
    web.FontFace nativeFontFace;
    final cssFontInfo = this.cssFontInfo;
    if (cssFontInfo == null) {
      nativeFontFace = web.FontFace(
        loadedName ?? '',
        data.toJS,
        web.FontFaceDescriptors(),
      );
    } else {
      final css = web.FontFaceDescriptors(
        weight: '${cssFontInfo['fontWeight']}',
      );
      final italicAngle = cssFontInfo['italicAngle'];
      if (_truthy(italicAngle)) {
        css.style = 'oblique ${italicAngle}deg';
      }
      nativeFontFace = web.FontFace(
        '${cssFontInfo['fontFamily']}',
        data.toJS,
        css,
      );
    }

    inspectFont?.call(this);
    return nativeFontFace;
  }

  String? createFontFaceRule() {
    final data = this.data;
    if (data == null || disableFontFace) {
      return null;
    }
    // Add the @font-face rule to the document.
    final url = 'url(data:$mimetype;base64,${base64Encode(data)});';
    String rule;
    final cssFontInfo = this.cssFontInfo;
    if (cssFontInfo == null) {
      rule = '@font-face {font-family:"$loadedName";src:$url}';
    } else {
      var css = 'font-weight: ${cssFontInfo['fontWeight']};';
      final italicAngle = cssFontInfo['italicAngle'];
      if (_truthy(italicAngle)) {
        css += 'font-style: oblique ${italicAngle}deg;';
      }
      rule = '@font-face {font-family:"${cssFontInfo['fontFamily']}";'
          '${css}src:$url}';
    }

    inspectFont?.call(this, url);
    return rule;
  }

  web.Path2D getPathGenerator(PDFObjects objs, String character) {
    final compiled = compiledGlyphs[character];
    if (compiled != null) {
      return compiled as web.Path2D;
    }

    final objId = '${loadedName}_path_$character';
    Object? cmds;
    try {
      cmds = objs.get(objId);
    } catch (ex) {
      warn('getPathGenerator - ignoring character: "$ex".');
    }
    final path = makePathFromDrawOPS(_fontPath(cmds));

    if (!fontExtraProperties) {
      // Remove the raw path-string, since we don't need it anymore.
      objs.delete(objId);
    }
    compiledGlyphs[character] = path;
    return path;
  }
}

bool _truthy(Object? value) =>
    value != null && value != false && value != 0 && value != '';

/// The path data of a `FontPath` common object: a `FontPathInfo`, the
/// buffer it wraps, or the path array itself.
List<num>? _fontPath(Object? cmds) {
  if (cmds is FontPathInfo) {
    return cmds.path;
  }
  if (cmds is ByteBuffer) {
    return FontPathInfo(cmds).path;
  }
  if (cmds is Float32List) {
    return cmds;
  }
  if (cmds is TypedData) {
    return FontPathInfo(
      Uint8List.fromList(
        cmds.buffer.asUint8List(cmds.offsetInBytes, cmds.lengthInBytes),
      ).buffer,
    ).path;
  }
  if (cmds is Map) {
    return _fontPath(cmds['path']);
  }
  if (cmds is List) {
    return cmds.cast<num>();
  }
  return null;
}

/// Builds a `Path2D` from a path in the `DrawOPS` encoding
/// (`display/display_utils.js`).
web.Path2D makePathFromDrawOPS(List<num>? data) {
  // Using a SVG string is slightly slower than using the following loop.
  final path = web.Path2D();
  if (data == null) {
    return path;
  }
  for (var i = 0, ii = data.length; i < ii;) {
    switch (data[i++].toInt()) {
      case DrawOPS.moveTo:
        path.moveTo(data[i++], data[i++]);
      case DrawOPS.lineTo:
        path.lineTo(data[i++], data[i++]);
      case DrawOPS.curveTo:
        path.bezierCurveTo(
          data[i++],
          data[i++],
          data[i++],
          data[i++],
          data[i++],
          data[i++],
        );
      case DrawOPS.quadraticCurveTo:
        path.quadraticCurveTo(data[i++], data[i++], data[i++], data[i++]);
      case DrawOPS.closePath:
        path.closePath();
      default:
        warn('Unrecognized drawing path operator: ${data[i - 1]}');
    }
  }
  return path;
}
