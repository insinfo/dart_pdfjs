// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// End-to-end: editors put in the annotation storage of a real document are
/// serialized (`AnnotationStorage.serializable`) and saved by
/// `PDFDocumentProxy.saveDocument`.
@TestOn('browser')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/display/api.dart';
import 'package:dart_pdfjs/src/display/editor/annotation_editor_layer.dart';
import 'package:dart_pdfjs/src/display/editor/editors.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

import 'editor_test_utils.dart';

Uint8List _pdfWithObjects(List<String> bodies) {
  final output = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  for (var i = 0; i < bodies.length; i++) {
    offsets.add(output.length);
    output.write('${i + 1} 0 obj\n${bodies[i]}\nendobj\n');
  }
  final xrefOffset = output.length;
  output.write('xref\n0 ${bodies.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    output.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  output.write('trailer\n<< /Size ${bodies.length + 1} /Root 1 0 R >>\n'
      'startxref\n$xrefOffset\n%%EOF\n');
  return Uint8List.fromList(latin1.encode(output.toString()));
}

/// A one page (612x792) document without any annotation.
Uint8List _emptyPdf() => _pdfWithObjects([
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
          '/Resources << >> /Contents 4 0 R >>',
      '<< /Length 0 >>\nstream\n\nendstream',
    ]);

Future<PDFDocumentProxy> _open(Uint8List data) =>
    getDocument(DocumentInitParameters(data: data)).promise;

void main() {
  late EditorFixture fixture;

  setUpAll(() {
    AnnotationEditorLayer.resetEditorTypes();
    registerDefaultEditorTypes();
  });

  setUp(() {
    AnnotationEditorLayer.initialized = false;
    fixture = EditorFixture();
    fixture.uiManager.viewParameters.realScale = 1;
  });

  tearDown(() {
    fixture.dispose();
  });

  test('saves an ink editor and a highlight editor', () async {
    final layer = fixture.addLayer(withDrawLayer: true);
    await fixture.uiManager.updateMode(AnnotationEditorType.ink);
    final ink = (await layer.deserialize({
      'annotationType': AnnotationEditorType.ink,
      'color': [255, 0, 0],
      'thickness': 3,
      'opacity': 1,
      'paths': {
        'points': [
          [100.0, 500.0, 200.0, 520.0, 300.0, 480.0, 320.0, 400.0],
        ],
      },
      'rect': [97.0, 397.0, 323.0, 523.0],
      'rotation': 0,
      'pageIndex': 0,
    }))! as InkEditor;
    layer.add(ink);
    final highlight = (await layer.deserialize({
      'annotationType': AnnotationEditorType.highlight,
      'color': [255, 255, 0],
      'opacity': 1,
      'quadPoints': [
        61.2, 712.8, 244.8, 712.8, 61.2, 696.96, 244.8, 696.96, //
      ],
      'rect': [61.2, 696.96, 244.8, 712.8],
      'rotation': 0,
      'pageIndex': 0,
    }))! as HighlightEditor;
    layer.add(highlight);

    // The serialized ink lines contain NaN.
    final lines =
        ((ink.serialize()!['paths']! as Map)['lines'] as List).single as List;
    expect((lines.first as double).isNaN, isTrue);

    final data = _emptyPdf();
    var doc = await _open(Uint8List.fromList(data));
    doc.annotationStorage
      ..setValue(ink.id, ink)
      ..setValue(highlight.id, highlight);
    final serializable = doc.annotationStorage.serializable;
    expect((serializable['map'] as Map).length, 2);
    expect(serializable['hash'], isNotEmpty);

    final saved = await doc.saveDocument();
    await doc.destroy();
    final update = latin1.decode(saved.sublist(data.length));
    expect(update, contains('/Subtype /Ink'));
    expect(update, contains('/Subtype /Highlight'));

    doc = await _open(saved);
    final page = await doc.getPage(1);
    final annotations = await page.getAnnotations();
    final inkAnnotation = annotations.firstWhere((a) => a['subtype'] == 'Ink');
    final inkLists = inkAnnotation['inkLists'] as List;
    expect(inkLists, hasLength(1));
    final points = [for (final v in inkLists.single as List) v as num];
    expect(points[0], closeTo(100, 0.1));
    expect(points[1], closeTo(500, 0.1));
    expect(
      annotations.where((a) => a['subtype'] == 'Highlight'),
      hasLength(1),
    );
    await doc.destroy();
  });
}
