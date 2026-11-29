// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// The `saveDocument` cases of pdf.js' `test/unit/api_spec.js` that can run in
// the VM (the ones needing an `ImageBitmap` or linked test files are left
// out), plus checks of the AcroForm, editor and encryption save paths.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/writer.dart';
import 'package:dart_pdfjs/src/display/api.dart';
import 'package:dart_pdfjs/src/shared/util.dart'
    show AnnotationEditorType, PasswordException;
import 'package:test/test.dart';

const String _pdfsPath = 'test/assets/pdfs';

Uint8List? _readFixture(String name) {
  final file = File('$_pdfsPath/$name');
  return file.existsSync() ? file.readAsBytesSync() : null;
}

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

/// A one page document with an AcroForm made of a text field (6R), a
/// checkbox (7R) and a combo box (8R).
Uint8List _formPdf() => _pdfWithObjects([
      '<< /Type /Catalog /Pages 2 0 R /AcroForm 5 0 R >>',
      '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] '
          '/Resources << >> /Contents 4 0 R /Annots [6 0 R 7 0 R 8 0 R] >>',
      '<< /Length 0 >>\nstream\n\nendstream',
      '<< /Fields [6 0 R 7 0 R 8 0 R] /DA (/Helv 12 Tf 0 g) '
          '/DR << /Font << /Helv 9 0 R >> >> >>',
      '<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /F 4 '
          '/Rect [10 10 150 30] /DA (/Helv 12 Tf 0 g) /P 3 0 R >>',
      '<< /Type /Annot /Subtype /Widget /FT /Btn /T (check) /F 4 '
          '/Rect [10 50 30 70] /P 3 0 R /V /Off /AS /Off '
          '/AP << /N << /Yes 10 0 R /Off 11 0 R >> >> >>',
      '<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (choice) /F 4 '
          '/Rect [10 90 150 110] /DA (/Helv 12 Tf 0 g) /P 3 0 R '
          '/Opt [(Apple) (Banana) (Cherry)] /V (Apple) >>',
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica '
          '/Encoding /WinAnsiEncoding >>',
      '<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 15 >>\n'
          'stream\n0 0 20 20 re f\nendstream',
      '<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 0 >>\n'
          'stream\n\nendstream',
    ]);

/// A one page document without any form.
Uint8List _emptyPdf() => _pdfWithObjects([
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] '
          '/Resources << >> /Contents 4 0 R >>',
      '<< /Length 0 >>\nstream\n\nendstream',
    ]);

Map<String, dynamic> _newFreeText(String value, {int pageIndex = 0}) =>
    <String, dynamic>{
      'annotationType': AnnotationEditorType.freetext,
      'rect': <num>[12, 34, 56, 78],
      'rotation': 0,
      'fontSize': 10,
      'color': <int>[0, 0, 0],
      'value': value,
      'pageIndex': pageIndex,
    };

Future<PDFDocumentProxy> _open(Uint8List data, {String? password}) =>
    getDocument(DocumentInitParameters(data: data, password: password)).promise;

Future<Map<String, Map<String, dynamic>>> _annotationsById(
  PDFDocumentProxy doc, [
  int pageNumber = 1,
]) async {
  final page = await doc.getPage(pageNumber);
  final annotations = await page.getAnnotations();
  return <String, Map<String, dynamic>>{
    for (final annotation in annotations)
      annotation['id'] as String: annotation,
  };
}

/// Checks that [saved] is an incremental update of [original].
void _expectIncrementalUpdate(Uint8List original, Uint8List saved) {
  expect(saved.length, greaterThan(original.length));
  expect(saved.sublist(0, original.length), original);
  final update = latin1.decode(saved.sublist(original.length));
  expect(update, contains('startxref'));
  expect(update.trimRight(), endsWith('%%EOF'));
}

String _update(Uint8List original, Uint8List saved) =>
    latin1.decode(saved.sublist(original.length));

void main() {
  group('getData', () {
    test('returns the original data', () async {
      final data = _formPdf();
      final doc = await _open(Uint8List.fromList(data));
      expect(await doc.getData(), data);
      await doc.destroy();
    });
  });

  group('saveDocument', () {
    test('returns the original data when nothing has been modified', () async {
      final data = _formPdf();
      final doc = await _open(Uint8List.fromList(data));
      // A warning is emitted, as in pdf.js, since the storage is empty.
      expect(await doc.saveDocument(), data);
      await doc.destroy();
    });

    test('resets the modified state of the annotation storage', () async {
      final doc = await _open(_formPdf());
      var resetCount = 0;
      doc.annotationStorage.onResetModified = () => resetCount++;
      doc.annotationStorage.setValue('6R', {'value': 'foo'});
      await doc.saveDocument();
      expect(resetCount, 1);
      await doc.destroy();
    });

    test('saves text, checkbox and choice fields in an incremental update',
        () async {
      final data = _formPdf();
      var doc = await _open(Uint8List.fromList(data));
      doc.annotationStorage
        ..setValue('6R', {'value': 'Hello World'})
        ..setValue('7R', {'value': true})
        ..setValue('8R', {'value': 'Cherry'});

      final saved = await doc.saveDocument();
      await doc.destroy();

      _expectIncrementalUpdate(data, saved);
      final update = _update(data, saved);
      // The modified widgets are written again with their new values and
      // appearance streams.
      expect(update, contains('6 0 obj'));
      expect(update, contains('/V (Hello World)'));
      expect(update, contains('(Hello World) Tj'));
      expect(update, contains('7 0 obj'));
      expect(update, contains('/V /Yes /AS /Yes'));
      expect(update, contains('8 0 obj'));
      expect(update, contains('/V (Cherry)'));
      expect(update, contains('(Cherry) Tj'));
      expect(update, contains('/Prev ${_startXRef(data)}'));

      doc = await _open(saved);
      expect(doc.numPages, 1);
      final annotations = await _annotationsById(doc);
      expect(annotations['6R']!['fieldValue'], 'Hello World');
      expect(annotations['6R']!['hasAppearance'], isTrue);
      expect(annotations['7R']!['fieldValue'], 'Yes');
      expect(annotations['8R']!['fieldValue'], <String>['Cherry']);
      await doc.destroy();
    });

    test('saves a document twice (chained incremental updates)', () async {
      final data = _formPdf();
      var doc = await _open(Uint8List.fromList(data));
      doc.annotationStorage.setValue('6R', {'value': 'first'});
      final first = await doc.saveDocument();
      await doc.destroy();

      doc = await _open(Uint8List.fromList(first));
      doc.annotationStorage.setValue('6R', {'value': 'second'});
      final second = await doc.saveDocument();
      await doc.destroy();

      _expectIncrementalUpdate(first, second);
      doc = await _open(second);
      final annotations = await _annotationsById(doc);
      expect(annotations['6R']!['fieldValue'], 'second');
      await doc.destroy();
    });

    test('saves new editor annotations (free text and ink)', () async {
      final data = _emptyPdf();
      var doc = await _open(Uint8List.fromList(data));
      doc.annotationStorage
        ..setValue(
          'pdfjs_internal_editor_0',
          _newFreeText('Hello PDF.js World!'),
        )
        ..setValue('pdfjs_internal_editor_1', <String, dynamic>{
          'annotationType': AnnotationEditorType.ink,
          'rect': <num>[12, 34, 56, 78],
          'rotation': 0,
          'thickness': 1,
          'opacity': 1,
          'color': <int>[0, 0, 0],
          'paths': <String, dynamic>{
            // The four first values (NaN in the editor serialization, which
            // `AnnotationStorage.serializable` can't hash) are unused.
            'lines': <List<num>>[
              <num>[0, 0, 0, 0, 10, 11, 12, 13, 14, 15, 16, 17],
            ],
            'points': <List<num>>[
              <num>[1, 2, 3, 4, 5, 6, 7, 8],
            ],
          },
          'pageIndex': 0,
        });

      final saved = await doc.saveDocument();
      await doc.destroy();

      _expectIncrementalUpdate(data, saved);
      final update = _update(data, saved);
      expect(update, contains('/Subtype /FreeText'));
      expect(update, contains('/Subtype /Ink'));
      // The page is written again with the new annotations.
      expect(update, contains('3 0 obj'));

      doc = await _open(saved);
      expect(doc.numPages, 1);
      final page = await doc.getPage(1);
      final annotations = await page.getAnnotations();
      expect(annotations, hasLength(2));
      final freeText =
          annotations.firstWhere((a) => a['subtype'] == 'FreeText');
      expect(
        (freeText['contentsObj'] as Map)['str'],
        'Hello PDF.js World!',
      );
      final ink = annotations.firstWhere((a) => a['subtype'] == 'Ink');
      expect(ink['inkLists'], hasLength(1));
      await doc.destroy();
    });

    test("doesn't alter the annotation storage", () async {
      final doc = await _open(_formPdf());
      doc.annotationStorage.setValue('pdfjs_internal_editor_0', {
        ..._newFreeText('foo'),
        'id': '6R',
      });
      await doc.saveDocument();
      // The worker removes the `id` from its copy of the data only.
      expect(
        (doc.annotationStorage.getRawValue('pdfjs_internal_editor_0')
            as Map)['id'],
        '6R',
      );
      await doc.destroy();
    });

    test('write a value in an annotation, save the pdf and load it', () async {
      final bytes = _readFixture('evaljs.pdf');
      if (bytes == null) {
        markTestSkipped('evaljs.pdf is missing');
        return;
      }
      var pdfDoc = await _open(bytes);
      const value = 'Hello World';

      pdfDoc.annotationStorage.setValue('55R', {'value': value});

      final data = await pdfDoc.saveDocument();
      await pdfDoc.destroy();

      pdfDoc = await _open(data);
      final annotations = await _annotationsById(pdfDoc);
      final field = annotations['55R'];
      expect(field, isNotNull);
      expect(field!['fieldValue'], value);

      await pdfDoc.destroy();
    });

    test(
        'edit and write an existing annotation, save the pdf and check that '
        "the Annot array doesn't contain dup entries", () async {
      final bytes = _readFixture('issue14438.pdf');
      if (bytes == null) {
        markTestSkipped('issue14438.pdf is missing');
        return;
      }
      var pdfDoc = await _open(bytes);
      pdfDoc.annotationStorage.setValue('pdfjs_internal_editor_0', {
        ..._newFreeText('Hello PDF.js World!'),
        'id': '10R',
      });
      pdfDoc.annotationStorage.setValue(
        'pdfjs_internal_editor_1',
        _newFreeText('Hello PDF.js World!'),
      );

      final data = await pdfDoc.saveDocument();
      await pdfDoc.destroy();

      pdfDoc = await _open(data);
      final page = await pdfDoc.getPage(1);
      final ids = [
        for (final annotation in await page.getAnnotations())
          annotation['id'] as String,
      ];

      // pdf.js checks the raw `/Annots` array (`getAnnotArray`), which isn't
      // exposed here: the annotations data, built from it, must contain the
      // existing annotations once and a single new one.
      const existing = <String>[
        '4R', '10R', '17R', '20R', '21R', '22R', '25R', '28R', '29R', //
        '30R', '33R', '36R', '37R', '42R', '43R', '44R', '47R', '50R',
        '51R', '54R', '55R', '58R', '59R', '62R', '63R', '66R', '69R',
        '72R', '75R', '78R',
      ];
      expect(ids.toSet(), hasLength(ids.length));
      expect(ids, containsAll(existing));
      expect(ids, hasLength(existing.length + 1));
      expect(ids.where((id) => !existing.contains(id)), ['140R']);

      await pdfDoc.destroy();
    });

    test(
        'write a new annotation, save the pdf and check that the text '
        'content is correct', () async {
      final bytes = _readFixture('empty.pdf');
      if (bytes == null) {
        markTestSkipped('empty.pdf is missing');
        return;
      }
      // This test helps to check that the text stream is correctly compressed
      // when saving. pdf.js uses `CompressionStream`, the Dart writer the
      // `customStreamCompressor` hook.
      final previousCompressor = customStreamCompressor;
      customStreamCompressor =
          (data) async => Uint8List.fromList(zlib.encode(data));
      addTearDown(() => customStreamCompressor = previousCompressor);

      const paragraph = '''
      The Mozilla Manifesto Addendum
      Pledge for a Healthy Internet

      The open, global internet is the most powerful communication and collaboration resource we have ever seen.
      It embodies some of our deepest hopes for human progress.
      It enables new opportunities for learning, building a sense of shared humanity, and solving the pressing problems
      facing people everywhere.

      Over the last decade we have seen this promise fulfilled in many ways.
      We have also seen the power of the internet used to magnify divisiveness,
      incite violence, promote hatred, and intentionally manipulate fact and reality.
      We have learned that we should more explicitly set out our aspirations for the human experience of the internet.
      We do so now.
      ''';
      final manifesto = '\n$paragraph' * 100;
      expect(manifesto.length, 79300);

      var pdfDoc = await _open(bytes);
      // The initial document size (indirectly) affects the length check below.
      var typedArray = await pdfDoc.getData();
      expect(typedArray.length, lessThan(5000));

      pdfDoc.annotationStorage.setValue('pdfjs_internal_editor_0', {
        'annotationType': AnnotationEditorType.freetext,
        'rect': <num>[10, 10, 500, 500],
        'rotation': 0,
        'fontSize': 1,
        'color': <int>[0, 0, 0],
        'value': manifesto,
        'pageIndex': 0,
      });
      final data = await pdfDoc.saveDocument();
      await pdfDoc.destroy();

      pdfDoc = await _open(data);
      // Ensure that the Annotation text-content was actually compressed.
      typedArray = await pdfDoc.getData();
      expect(typedArray.length, lessThan(90000));

      final page = await pdfDoc.getPage(1);
      final annotations = await page.getAnnotations();

      expect((annotations[0]['contentsObj'] as Map)['str'], manifesto);

      await pdfDoc.destroy();
    });

    test('write an highlight annotation and delete its popup', () async {
      final bytes = _readFixture('highlight_popup.pdf');
      if (bytes == null) {
        markTestSkipped('highlight_popup.pdf is missing');
        return;
      }
      var pdfDoc = await _open(bytes);
      pdfDoc.annotationStorage.setValue('pdfjs_internal_editor_0', {
        'deleted': true,
        'id': '24R',
        'pageIndex': 0,
        'popupRef': '25R',
      });
      final data = await pdfDoc.saveDocument();
      await pdfDoc.destroy();

      pdfDoc = await _open(data);
      final page = await pdfDoc.getPage(1);
      final annotations = await page.getAnnotations();

      expect(annotations, isEmpty);
      await pdfDoc.destroy();
    });

    test(
        'write a new annotation with alt text in a non-tagged pdf, save and '
        'check the structure tree', () async {
      final bytes = _readFixture('empty.pdf');
      if (bytes == null) {
        markTestSkipped('empty.pdf is missing');
        return;
      }
      // pdf.js uses a stamp annotation, which needs an `ImageBitmap`; any
      // new annotation with accessibility data takes the same path.
      var pdfDoc = await _open(bytes);
      pdfDoc.annotationStorage.setValue('pdfjs_internal_editor_0', {
        ..._newFreeText('Hello'),
        'structTreeParentId': null,
        'accessibilityData': {'type': 'Figure', 'alt': 'Hello World'},
      });

      final data = await pdfDoc.saveDocument();
      await pdfDoc.destroy();

      pdfDoc = await _open(data);
      final page = await pdfDoc.getPage(1);
      final annotations = await page.getAnnotations();
      final tree = await page.getStructTree();

      expect(tree, {
        'children': [
          {
            'role': 'Figure',
            'children': [
              {
                'type': 'annotation',
                'id': 'pdfjs_internal_id_${annotations.single['id']}',
              },
            ],
            'alt': 'Hello World',
          },
        ],
        'role': 'Root',
      });

      await pdfDoc.destroy();
    });

    test(
        'write a new annotation with alt text in a tagged pdf, save and '
        'check the structure tree', () async {
      final data = _pdfWithObjects([
        '<< /Type /Catalog /Pages 2 0 R /StructTreeRoot 5 0 R '
            '/MarkInfo << /Marked true >> >>',
        '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] '
            '/Resources << >> /Contents 4 0 R /StructParents 0 >>',
        '<< /Length 39 >>\nstream\n'
            '/P <</MCID 0>> BDC 0 0 10 10 re f EMC\nendstream',
        '<< /Type /StructTreeRoot /K [6 0 R] /ParentTree 7 0 R '
            '/ParentTreeNextKey 1 >>',
        '<< /Type /StructElem /S /P /P 5 0 R /Pg 3 0 R /K 0 >>',
        '<< /Nums [0 [6 0 R]] >>',
      ]);
      var pdfDoc = await _open(Uint8List.fromList(data));
      final page0 = await pdfDoc.getPage(1);
      final originalTree = await page0.getStructTree();
      pdfDoc.annotationStorage.setValue('pdfjs_internal_editor_0', {
        ..._newFreeText('Hello'),
        'structTreeParentId': null,
        'accessibilityData': {'type': 'Figure', 'alt': 'Hello World'},
      });

      final saved = await pdfDoc.saveDocument();
      await pdfDoc.destroy();
      _expectIncrementalUpdate(data, saved);

      pdfDoc = await _open(saved);
      final page = await pdfDoc.getPage(1);
      final annotations = await page.getAnnotations();
      final tree = await page.getStructTree();
      final children = tree!['children'] as List;
      expect(children, hasLength(2));
      expect(children.first, (originalTree!['children'] as List).first);
      expect(children.last, {
        'role': 'Figure',
        'children': [
          {
            'type': 'annotation',
            'id': 'pdfjs_internal_id_${annotations.single['id']}',
          },
        ],
        'alt': 'Hello World',
      });

      await pdfDoc.destroy();
    });

    for (final (name, password) in [
      ('pr6531_2.pdf', 'asdfasdf'),
      ('issue6010_1.pdf', 'abc'),
    ]) {
      test('saves the encrypted document $name', () async {
        final bytes = _readFixture(name);
        if (bytes == null) {
          markTestSkipped('$name is missing');
          return;
        }
        var doc = await _open(Uint8List.fromList(bytes), password: password);
        final numPages = doc.numPages;
        final before = await _annotationsById(doc);
        doc.annotationStorage.setValue(
          'pdfjs_internal_editor_0',
          _newFreeText('Encrypted Hello World'),
        );
        final saved = await doc.saveDocument();
        await doc.destroy();

        _expectIncrementalUpdate(bytes, saved);
        // The new strings are encrypted.
        expect(_update(bytes, saved), isNot(contains('Encrypted Hello')));

        await expectLater(
          _open(Uint8List.fromList(saved)),
          throwsA(isA<PasswordException>()),
        );

        doc = await _open(saved, password: password);
        expect(doc.numPages, numPages);
        final after = await _annotationsById(doc);
        expect(after.keys, containsAll(before.keys));
        final added = after.values.where(
          (a) => !before.containsKey(a['id']) && a['subtype'] == 'FreeText',
        );
        expect(added, hasLength(1));
        expect(
          (added.single['contentsObj'] as Map)['str'],
          'Encrypted Hello World',
        );
        await doc.destroy();
      });
    }
  });
}

/// The offset of the last cross-reference section of [data].
int _startXRef(Uint8List data) {
  final match =
      RegExp(r'startxref\s+(\d+)').allMatches(latin1.decode(data)).last;
  return int.parse(match.group(1)!);
}
