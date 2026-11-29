// Copyright 2026. Apache License 2.0.

/// End-to-end rendering of in-memory PDFs through `getDocument`: the worker
/// (fake or real) builds the operator lists, `CanvasGraphics` draws them.
@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/fonts.dart' show Glyph;
import 'package:dart_pdfjs/src/display/api.dart';
import 'package:dart_pdfjs/src/display/font_loader.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// Compiled by CI (and locally) with:
///   dart compile js test/fixtures/pdf_worker.dart -o build/test_worker/pdf.worker.js
const _workerSrc = '../../build/test_worker/pdf.worker.js';

/// A one-page PDF: object 1 is the catalog, 2 the page tree, 3 the page, 4
/// its content stream and 5, 6, ... the [objects] (a dictionary, and the
/// data of a stream).
Uint8List _pdf({
  required String content,
  String resources = '',
  List<(String, List<int>?)> objects = const <(String, List<int>?)>[],
  int width = 50,
  int height = 50,
}) {
  final output = BytesBuilder();
  final offsets = <int>[];

  void writeText(String value) => output.add(latin1.encode(value));
  void object(int number, String body, [List<int>? stream]) {
    offsets.add(output.length);
    writeText('$number 0 obj\n');
    if (stream != null) {
      writeText('$body\nstream\n');
      output.add(stream);
      writeText('\nendstream');
    } else {
      writeText(body);
    }
    writeText('\nendobj\n');
  }

  String streamDict(String dict, List<int> data) {
    final inner = dict.trim();
    assert(inner.startsWith('<<') && inner.endsWith('>>'));
    return '${inner.substring(0, inner.length - 2)} '
        '/Length ${data.length} >>';
  }

  writeText('%PDF-1.7\n');
  object(1, '<< /Type /Catalog /Pages 2 0 R >>');
  object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  object(
    3,
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $width $height] '
    '/Resources << $resources >> /Contents 4 0 R >>',
  );
  final contentBytes = latin1.encode(content);
  object(4, streamDict('<< >>', contentBytes), contentBytes);
  for (var i = 0; i < objects.length; i++) {
    final (dict, stream) = objects[i];
    object(5 + i, stream == null ? dict : streamDict(dict, stream), stream);
  }
  final size = 5 + objects.length;
  final xrefOffset = output.length;
  writeText('xref\n0 $size\n0000000000 65535 f \n');
  for (final offset in offsets) {
    writeText('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  writeText(
    'trailer\n<< /Size $size /Root 1 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );
  return output.takeBytes();
}

class _Rendering {
  _Rendering(this.document, this.page, this.context);

  final PDFDocumentProxy document;
  final PDFPageProxy page;
  final web.CanvasRenderingContext2D context;

  /// The color at the PDF user space point ([x], [y]) (scale 1).
  List<int> at(num x, num y) {
    final height = context.canvas.height;
    final p = context.getImageData(x.round(), height - y.round(), 1, 1).data;
    final data = p.toDart;
    return <int>[data[0], data[1], data[2], data[3]];
  }

  int count(bool Function(List<int> rgba) test) {
    final canvas = context.canvas;
    final data =
        context.getImageData(0, 0, canvas.width, canvas.height).data.toDart;
    var n = 0;
    for (var i = 0; i < data.length; i += 4) {
      if (test(<int>[data[i], data[i + 1], data[i + 2], data[i + 3]])) {
        n++;
      }
    }
    return n;
  }

  Future<void> destroy() => document.destroy();
}

Future<_Rendering> _render(Uint8List data) async {
  final document = await getDocument(data).promise;
  final page = await document.getPage(1);
  final viewport = page.getViewport(scale: 1);
  final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
    ..width = viewport.width.ceil()
    ..height = viewport.height.ceil();
  final context = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
  await page
      .render(RenderParameters(canvasContext: context, viewport: viewport))
      .promise;
  return _Rendering(document, page, context);
}

// The CFF font of pdf.js' FontLoader `_loadTestFont`, with a single glyph for
// '.' that fills its entire width and the height of the font box.
final List<int> _testFont = base64Decode(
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
);

/// The objects of a font embedding [_testFont] (objects 5 to 7).
List<(String, List<int>?)> _embeddedFont() => <(String, List<int>?)>[
      (
        '<< /Type /Font /Subtype /Type1 /BaseFont /PDFJSTest '
            '/FirstChar 46 /LastChar 46 /Widths [1000] '
            '/FontDescriptor 6 0 R >>',
        null
      ),
      (
        '<< /Type /FontDescriptor /FontName /PDFJSTest /Flags 4 '
            '/FontBBox [0 0 1000 800] /ItalicAngle 0 /Ascent 800 '
            '/Descent 0 /CapHeight 800 /StemV 80 /FontFile3 7 0 R >>',
        null
      ),
      ('<< /Subtype /OpenType >>', _testFont),
    ];

bool _isBlue(List<int> p) => p[2] > 200 && p[0] < 80 && p[1] < 80;

void main() {
  group('text', () {
    test('renders a standard (non-embedded) font with the system font',
        () async {
      final r = await _render(
        _pdf(
          content: 'BT /F1 30 Tf 0 0 1 rg 5 12 Td (HH) Tj ET',
          resources: '/Font << /F1 5 0 R >>',
          objects: <(String, List<int>?)>[
            (
              '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica '
                  '/Encoding /WinAnsiEncoding >>',
              null
            ),
          ],
        ),
      );

      final opList = await r.page.getOperatorList();
      final setFont = opList.fnArray.indexOf(OPS.setFont);
      final fontName = (opList.argsArray[setFont] as List)[0] as String;
      final font = r.page.commonObjs.get(fontName) as FontFaceObject;
      expect(font.missingFile, isTrue);
      // Without a font file, the worker substitutes a system font (as pdf.js
      // with `useSystemFonts`), which the font loader attaches to the
      // document through `loadSystemFont`.
      expect(font.systemFontInfo, isNotNull);
      expect(font.systemFontInfo!['baseFontName'], 'Helvetica');
      expect(font.attached, isTrue);
      expect(font.fallbackName, 'sans-serif');
      final showText = opList.fnArray.indexOf(OPS.showText);
      final glyphs = (opList.argsArray[showText] as List)[0] as List;
      expect(glyphs.whereType<Glyph>().map((g) => g.unicode).join(), 'HH');

      // Some blue ink was painted where the text is.
      expect(r.count(_isBlue), greaterThan(20));
      expect(r.at(40, 40), <int>[255, 255, 255, 255]);
      await r.destroy();
    });

    test('renders an embedded font through its FontFace', () async {
      final r = await _render(
        _pdf(
          width: 100,
          content: 'BT /F1 20 Tf 0 0 1 rg 5 10 Td (...) Tj ET',
          resources: '/Font << /F1 5 0 R >>',
          objects: _embeddedFont(),
        ),
      );

      final opList = await r.page.getOperatorList();
      final setFont = opList.fnArray.indexOf(OPS.setFont);
      final fontName = (opList.argsArray[setFont] as List)[0] as String;
      final font = r.page.commonObjs.get(fontName) as FontFaceObject;
      expect(font.missingFile, isFalse);
      expect(font.attached, isTrue);
      // The font data is released once the font face is loaded.
      expect(font.data, isNull);
      var registered = false;
      web.document.fonts.callMethod<JSAny?>(
        'forEach'.toJS,
        ((web.FontFace face) {
          if (face.family.replaceAll('"', '') == fontName) {
            registered = true;
          }
        }).toJS,
      );
      expect(registered, isTrue);

      // The three '.' glyphs fill [5, 65] × [10, 26].
      expect(_isBlue(r.at(15, 18)), isTrue);
      expect(_isBlue(r.at(55, 18)), isTrue);
      expect(r.at(15, 35), <int>[255, 255, 255, 255]);
      expect(r.at(85, 18), <int>[255, 255, 255, 255]);
      await r.destroy();
    });

    test('fills the glyph outlines with a pattern', () async {
      final r = await _render(
        _pdf(
          width: 100,
          content: 'BT /Pattern cs /P0 scn /F1 20 Tf 5 10 Td (...) Tj ET',
          resources: '/Font << /F1 5 0 R >> /Pattern << /P0 8 0 R >>',
          objects: <(String, List<int>?)>[
            ..._embeddedFont(),
            (
              '<< /Type /Pattern /PatternType 2 /Shading '
                  '<< /ShadingType 2 /ColorSpace /DeviceRGB '
                  '/Coords [0 0 100 0] /Function << /FunctionType 2 '
                  '/Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >> '
                  '/Extend [true true] >> >>',
              null
            ),
          ],
        ),
      );

      final left = r.at(8, 18), right = r.at(62, 18);
      expect(left[0], greaterThan(left[2]));
      expect(right[2], greaterThan(right[0]));
      expect(left[3], 255);
      expect(r.at(15, 35), <int>[255, 255, 255, 255]);
      await r.destroy();
    });

    test('clips to the glyph outlines (add to path mode)', () async {
      final r = await _render(
        _pdf(
          width: 100,
          content: 'BT 7 Tr /F1 20 Tf 5 10 Td (.) Tj ET '
              '0 1 0 rg 0 0 100 50 re f',
          resources: '/Font << /F1 5 0 R >>',
          objects: _embeddedFont(),
        ),
      );

      expect(r.at(15, 18), <int>[0, 255, 0, 255]);
      expect(r.at(40, 18), <int>[255, 255, 255, 255]);
      expect(r.at(15, 40), <int>[255, 255, 255, 255]);
      await r.destroy();
    });

    test('renders a Type3 font', () async {
      const glyph = '1000 0 0 0 1000 1000 d1 0 0 1000 1000 re f';
      final r = await _render(
        _pdf(
          width: 60,
          content: 'BT /F1 20 Tf 0 0.5 0 rg 10 10 Td (AA) Tj ET',
          resources: '/Font << /F1 5 0 R >>',
          objects: <(String, List<int>?)>[
            (
              '<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1000 1000] '
                  '/FontMatrix [0.001 0 0 0.001 0 0] '
                  '/CharProcs << /square 6 0 R >> '
                  '/Encoding << /Type /Encoding /Differences [65 /square] >> '
                  '/FirstChar 65 /LastChar 65 /Widths [1000] /Resources << >> >>',
              null
            ),
            ('<< >>', latin1.encode(glyph)),
          ],
        ),
      );

      expect(r.at(15, 20), <int>[0, 128, 0, 255]);
      expect(r.at(45, 20), <int>[0, 128, 0, 255]);
      expect(r.at(55, 20), <int>[255, 255, 255, 255]);
      expect(r.at(15, 40), <int>[255, 255, 255, 255]);
      await r.destroy();
    });

    test('renders the embedded font with a real worker', () async {
      final response = await web.window.fetch(_workerSrc.toJS).toDart;
      if (!response.ok) {
        markTestSkipped('Compile the test worker first: $_workerSrc');
        return;
      }
      GlobalWorkerOptions.workerSrc = _workerSrc;
      try {
        final r = await _render(
          _pdf(
            width: 100,
            content: 'BT /F1 20 Tf 0 0 1 rg 5 10 Td (..) Tj ET',
            resources: '/Font << /F1 5 0 R >>',
            objects: _embeddedFont(),
          ),
        );
        expect(_isBlue(r.at(15, 18)), isTrue);
        expect(_isBlue(r.at(40, 18)), isTrue);
        expect(r.at(55, 18), <int>[255, 255, 255, 255]);
        await r.destroy();
      } finally {
        GlobalWorkerOptions.workerSrc = '';
      }
    });
  });

  group('patterns and shadings', () {
    test('paints an axial shading (sh)', () async {
      final r = await _render(
        _pdf(
          content: '/Sh0 sh',
          resources: '/Shading << /Sh0 5 0 R >>',
          objects: <(String, List<int>?)>[
            (
              '<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 50 0] '
                  '/Function << /FunctionType 2 /Domain [0 1] /C0 [1 0 0] '
                  '/C1 [0 0 1] /N 1 >> /Extend [true true] >>',
              null
            ),
          ],
        ),
      );
      final left = r.at(2, 25), right = r.at(48, 25);
      expect(left[0], greaterThan(200));
      expect(left[2], lessThan(50));
      expect(right[2], greaterThan(200));
      expect(right[0], lessThan(50));
      await r.destroy();
    });

    test('fills with a tiling pattern', () async {
      const cell = '1 0 0 rg 0 0 5 5 re f';
      final r = await _render(
        _pdf(
          content: '/Pattern cs /P0 scn 0 0 50 50 re f',
          resources: '/Pattern << /P0 5 0 R >>',
          objects: <(String, List<int>?)>[
            (
              '<< /Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1 '
                  '/BBox [0 0 10 10] /XStep 10 /YStep 10 /Resources << >> >>',
              latin1.encode(cell),
            ),
          ],
        ),
      );
      expect(r.at(2, 2), <int>[255, 0, 0, 255]);
      expect(r.at(12, 2), <int>[255, 0, 0, 255]);
      expect(r.at(22, 32), <int>[255, 0, 0, 255]);
      expect(r.at(7, 8), <int>[255, 255, 255, 255]);
      await r.destroy();
    });
  });

  group('images and masks', () {
    test('paints an image mask with the fill color', () async {
      final r = await _render(
        _pdf(
          content: '0 0 1 rg q 40 0 0 40 5 5 cm /M0 Do Q',
          resources: '/XObject << /M0 5 0 R >>',
          objects: <(String, List<int>?)>[
            (
              '<< /Type /XObject /Subtype /Image /ImageMask true /Width 8 '
                  '/Height 8 /BitsPerComponent 1 >>',
              // 0 samples are painted: the left half of each row.
              List<int>.filled(8, 0x0f),
            ),
          ],
        ),
      );
      expect(r.at(10, 25), <int>[0, 0, 255, 255]);
      expect(r.at(40, 25), <int>[255, 255, 255, 255]);
      expect(r.at(2, 2), <int>[255, 255, 255, 255]);
      await r.destroy();
    });

    test('applies a luminosity soft mask group', () async {
      const mask = '1 1 1 rg 0 0 25 50 re f';
      final r = await _render(
        _pdf(
          content: 'q /GS0 gs 1 0 0 rg 0 0 50 50 re f Q',
          resources: '/ExtGState << /GS0 5 0 R >>',
          objects: <(String, List<int>?)>[
            (
              '<< /Type /ExtGState /SMask << /Type /Mask /S /Luminosity '
                  '/G 6 0 R >> >>',
              null
            ),
            (
              '<< /Type /XObject /Subtype /Form /BBox [0 0 50 50] '
                  '/Group << /S /Transparency /CS /DeviceRGB >> '
                  '/Resources << >> >>',
              latin1.encode(mask),
            ),
          ],
        ),
      );
      expect(r.at(10, 25), <int>[255, 0, 0, 255]);
      expect(r.at(40, 25), <int>[255, 255, 255, 255]);
      await r.destroy();
    });
  });
}
