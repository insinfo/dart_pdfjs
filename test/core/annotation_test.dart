// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Document-level annotation tests: the integration of the annotations in
// `Page` (`getAnnotationsData`, `getOperatorList`), the form fields of
// `PDFDocument` and the `GetAnnotations` worker action. The unit tests of
// `annotation.js` are in `annotation_spec_test.dart`.

import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/annotation.dart';
import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/pdf_manager.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/worker.dart';
import 'package:dart_pdfjs/src/display/api.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

const _pdfsPath = 'test/assets/pdfs/';
const _standardFontsDir = 'test/assets/standard_fonts/';

Uint8List _pdf(String name) => File('$_pdfsPath$name').readAsBytesSync();

class _CoreManager extends LocalPdfManager {
  _CoreManager(Uint8List data) : super(source: data, docId: 'annot_test');
}

Future<PDFDocument> _coreDocument(String name) async {
  final manager = _CoreManager(_pdf(name));
  final document = PDFDocument(manager, manager.stream);
  manager.pdfDocument = document;
  document.checkHeader();
  document.parseStartXRef();
  document.parse();
  await document.checkFirstPage();
  await document.checkLastPage();
  return document;
}

Future<Uint8List> _fetchBinaryData(String kind, String filename) {
  if (kind != 'standardFontDataUrl') {
    throw StateError('Unexpected binary data: $kind');
  }
  return File('$_standardFontsDir$filename').readAsBytes();
}

void main() {
  group('Page annotations', () {
    test('parses the annotations, with the popups last', () async {
      final document = await _coreDocument('annotation-link-text-popup.pdf');
      final page = await document.getPage(0);

      expect(page.annotations, isNotEmpty);
      final annotations = await page.parsedAnnotations;
      expect(annotations, hasLength(page.annotations.length));

      final types = annotations.map((a) => a.data['annotationType']).toList();
      expect(types, contains(AnnotationType.link));
      expect(types, contains(AnnotationType.text));
      expect(types, contains(AnnotationType.popup));
      // Ensure that PopupAnnotations are handled last (issue 11362).
      final firstPopup = types.indexOf(AnnotationType.popup);
      expect(
        types.sublist(firstPopup).every((t) => t == AnnotationType.popup),
        isTrue,
      );
      // The promise is cached.
      expect(identical(await page.parsedAnnotations, annotations), isTrue);
    });

    test('returns the annotations data for the display intent', () async {
      final document = await _coreDocument('annotation-link-text-popup.pdf');
      final page = await document.getPage(0);

      final data = await page.getAnnotationsData(
        null,
        WorkerTask('GetAnnotations'),
        RenderingIntentFlag.display,
      );
      expect(data, isNotEmpty);
      for (final annotation in data) {
        expect(annotation['id'], isA<String>());
        expect(annotation['rect'], anyOf(isNull, hasLength(4)));
        expect(annotation['subtype'], isA<String>());
        expect(annotation['borderStyle'], isA<Map<String, dynamic>>());
      }
      final link = data.firstWhere(
        (a) => a['annotationType'] == AnnotationType.link,
      );
      expect(
        link.containsKey('url') || link.containsKey('dest'),
        isTrue,
      );
      final popup = data.firstWhere(
        (a) => a['annotationType'] == AnnotationType.popup,
      );
      expect(popup['parentRect'], hasLength(4));
    });

    test('adds the annotations operator lists to the page', () async {
      final document = await _coreDocument('annotation-square-circle.pdf');
      final page = await document.getPage(0);
      final annotations = await page.parsedAnnotations;
      expect(annotations, isNotEmpty);

      final display = await page.getOperatorList(
        task: WorkerTask('GetOperatorList'),
        intent: RenderingIntentFlag.display,
      );
      final begin =
          display.fnArray.where((fn) => fn == OPS.beginAnnotation).length;
      expect(begin, greaterThan(0));
      expect(
        display.fnArray.where((fn) => fn == OPS.endAnnotation).length,
        begin,
      );
      expect(display, isA<PageOperatorList>());
      expect(
        (display as PageOperatorList).separateAnnots,
        <String, bool>{'form': false, 'canvas': false},
      );

      final disabled = await page.getOperatorList(
        task: WorkerTask('GetOperatorList'),
        intent: RenderingIntentFlag.display |
            RenderingIntentFlag.annotationsDisable,
      );
      expect(disabled.fnArray, isNot(contains(OPS.beginAnnotation)));
    });

    test('hides the annotations through the annotation storage', () async {
      final document = await _coreDocument('annotation-square-circle.pdf');
      final page = await document.getPage(0);
      final annotations = await page.parsedAnnotations;
      final storage = <String, dynamic>{
        for (final annotation in annotations)
          annotation.data['id'] as String: <String, dynamic>{'noView': true},
      };

      final opList = await page.getOperatorList(
        task: WorkerTask('GetOperatorList'),
        intent: RenderingIntentFlag.display,
        annotationStorage: storage,
      );
      expect(opList.fnArray, isNot(contains(OPS.beginAnnotation)));
    });

    test('collects the form fields of the document', () async {
      final document = await _coreDocument('acroform_calculation_order.pdf');

      final fieldObjects = await document.fieldObjects;
      expect(fieldObjects, isNotNull);
      final allFields = fieldObjects!['allFields'] as Map;
      expect(allFields, isNotEmpty);
      for (final fields in allFields.values) {
        for (final field in fields as List) {
          expect((field as Map)['id'], isA<String>());
          expect(field['type'], isA<String>());
        }
      }
      expect(fieldObjects['orphanFields'], isA<RefSetCache>());

      final ids = document.calculationOrderIds;
      expect(ids, isNotNull);
      expect(ids, <String>['6R']);
      // The fields don't have any JavaScript action.
      expect(await document.hasJSActions, isFalse);
      // The widgets are on the first page (`Catalog.getPageIndex`).
      final widgets = (allFields['group'] as List)
          .cast<Map>()
          .where((field) => field['type'] == 'text');
      expect(widgets, hasLength(2));
      expect(widgets.map((field) => field['page']), everyElement(0));
    });

    test('creates the annotation globals once', () async {
      final document = await _coreDocument('annotation-button-widget.pdf');
      final globals = await document.annotationGlobals;
      expect(globals, isNotNull);
      expect(globals!.acroForm, isNot(same(Dict.empty)));
      expect(identical(await document.annotationGlobals, globals), isTrue);
    });
  });

  group('GetAnnotations', () {
    test('sends the annotations data through the worker', () async {
      final document = await getDocument(
        DocumentInitParameters(
          data: _pdf('annotation-link-text-popup.pdf'),
          fetchBinaryData: _fetchBinaryData,
        ),
      ).promise;
      final page = await document.getPage(1);

      final annotations = await page.getAnnotations();
      expect(annotations, isNotEmpty);
      expect(
        annotations.map((a) => a['annotationType']),
        containsAll(<int>[AnnotationType.link, AnnotationType.popup]),
      );

      final printAnnotations = await page.getAnnotations(intent: 'print');
      expect(printAnnotations.length, lessThanOrEqualTo(annotations.length));
      await document.destroy();
    });
  });

  group('jsNumberToString', () {
    test('formats numbers like JavaScript', () {
      expect(jsNumberToString(5.0), '5');
      expect(jsNumberToString(-0.0), '0');
      expect(jsNumberToString(2.5), '2.5');
      expect(jsNumberToString(0.1 + 0.2), '0.30000000000000004');
      expect(jsNumberToString(double.nan), 'NaN');
      expect(jsNumberToString(double.infinity), 'Infinity');
    });
  });
}
