// Ported to Dart, 2026. Apache License 2.0.

// Regression test: the `systemFontInfo` of a substituted (non-embedded) font
// must be sent by the worker as a plain object, as upstream does. A typed
// `FontSubstitutionInfo` cannot go through the worker codec: sending the
// font failed and the page rendering waited forever for it.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/pdf_manager.dart';
import 'package:dart_pdfjs/src/core/worker.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

Uint8List _buildPdf(Map<int, String> objects) {
  final output = BytesBuilder();
  void write(String value) => output.add(latin1.encode(value));
  write('%PDF-1.7\n');
  final size = objects.length + 1;
  final offsets = <int>[0];
  for (final MapEntry(key: number, value: body) in objects.entries) {
    offsets.add(output.length);
    write('$number 0 obj\n$body\nendobj\n');
  }
  final xrefOffset = output.length;
  write('xref\n0 $size\n0000000000 65535 f \n');
  for (var i = 1; i < size; i++) {
    write('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
  }
  write('trailer\n<< /Size $size /Root 1 0 R >>\n'
      'startxref\n$xrefOffset\n%%EOF\n');
  return output.toBytes();
}

/// Records the messages of the worker-side handler.
class _Handler {
  final List<List<dynamic>> fonts = [];

  void send(String name, dynamic data, [List<dynamic>? transfers]) {
    if (name == 'commonobj' && data is List && data[1] == 'Font') {
      fonts.add(data);
    }
  }

  Future<dynamic> sendWithPromise(String name, dynamic data,
          [List<dynamic>? transfers]) async =>
      null;
}

/// Whether [value] only holds what the structured clone of the worker codec
/// accepts.
bool _isCloneable(Object? value) => switch (value) {
      null || bool() || num() || String() || TypedData() || ByteBuffer() =>
        true,
      List() => value.every(_isCloneable),
      Map() => value.keys.every((key) => key is String) &&
          value.values.every(_isCloneable),
      _ => false,
    };

void main() {
  test('sends the system font info of a substituted font as a plain object',
      () async {
    const content = 'BT /F1 12 Tf 10 10 Td (Hello) Tj ET';
    final data = _buildPdf({
      1: '<< /Type /Catalog /Pages 2 0 R >>',
      2: '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      3: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] '
          '/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>',
      4: '<< /Length ${content.length} >>\nstream\n$content\nendstream',
      5: '<< /Type /Font /Subtype /TrueType /BaseFont /Arial-BoldMT '
          '/FirstChar 32 /LastChar 126 /Encoding /WinAnsiEncoding >>',
    });
    final manager = LocalPdfManager(
      source: data,
      docId: 'sysfont',
      evaluatorOptions: const {'useSystemFonts': true},
    );
    final document = PDFDocument(manager, manager.stream);
    manager.pdfDocument = document;
    document.checkHeader();
    document.parseStartXRef();
    document.parse();
    final page = await document.getPage(0);
    final handler = _Handler();
    await page.getOperatorList(
      handler: handler,
      task: WorkerTask('GetOperatorList'),
      intent: RenderingIntentFlag.display,
    );

    expect(handler.fonts, hasLength(1));
    final fontData = handler.fonts.single[2] as Map;
    final info = (fontData['buffer'] as Map)['systemFontInfo'];
    expect(info, isA<Map<String, dynamic>>());
    info as Map;
    expect(info['loadedName'], isA<String>());
    expect(info['baseFontName'], isA<String>());
    expect(info['css'], contains('sans-serif'));
    expect(info['guessFallback'], isFalse);
    expect(info['style'], {'style': 'normal', 'weight': 'bold'});
    expect(_isCloneable(fontData), isTrue);
  });
}
