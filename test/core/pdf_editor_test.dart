// Copyright 2026. Apache License 2.0.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/core_utils.dart';
import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/editor/pdf_editor.dart';
import 'package:dart_pdfjs/src/core/name_number_tree.dart';
import 'package:dart_pdfjs/src/core/pdf_manager.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/worker.dart';
import 'package:dart_pdfjs/src/display/api.dart' as api;
import 'package:dart_pdfjs/src/shared/message_handler.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

/// Builds a classic (xref table) PDF file from numbered object bodies.
Uint8List _buildPdf(
  Map<int, String> objects, {
  int root = 1,
  String trailerExtra = '',
}) {
  final output = BytesBuilder();
  void write(String value) => output.add(latin1.encode(value));
  write('%PDF-1.7\n');
  final size = objects.keys.reduce((a, b) => a > b ? a : b) + 1;
  final offsets = List<int?>.filled(size, null);
  for (final MapEntry(key: number, value: body) in objects.entries) {
    offsets[number] = output.length;
    write('$number 0 obj\n$body\nendobj\n');
  }
  final xrefOffset = output.length;
  write('xref\n0 $size\n0000000000 65535 f \n');
  for (var i = 1; i < size; i++) {
    final offset = offsets[i];
    write(offset == null
        ? '0000000000 00001 f \n'
        : '${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  write('trailer\n<< /Size $size /Root $root 0 R $trailerExtra>>\n'
      'startxref\n$xrefOffset\n%%EOF\n');
  return output.toBytes();
}

String _streamObject(String content, [String dictExtra = '']) =>
    '<< /Length ${content.length} $dictExtra>>\nstream\n$content\nendstream';

String _pageText(int document, int page) => 'Document $document:Page $page';

/// Object numbers used by [_simpleDoc]: 1 Catalog, 2 Pages, 3 Font, then
/// for the page `i` (0-based) the page `4 + 2 * i` and its content `5 + 2 * i`.
int _pageObj(int pageIndex) => 4 + 2 * pageIndex;

Uint8List _simpleDoc(
  int documentNumber,
  int numPages, {
  String catalogExtra = '',
  String pagesExtra = '',
  String Function(int pageIndex)? pageExtra,
  Map<int, String> extraObjects = const {},
  String trailerExtra = '',
}) {
  final kids = [for (var i = 0; i < numPages; i++) '${_pageObj(i)} 0 R'];
  final objects = <int, String>{
    1: '<< /Type /Catalog /Pages 2 0 R $catalogExtra>>',
    2: '<< /Type /Pages /Kids [${kids.join(' ')}] /Count $numPages '
        '$pagesExtra>>',
    3: '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  };
  for (var i = 0; i < numPages; i++) {
    final hasMediaBox = pagesExtra.contains('/MediaBox');
    objects[_pageObj(i)] = '<< /Type /Page /Parent 2 0 R '
        '${hasMediaBox ? '' : '/MediaBox [0 0 200 200] '}'
        '/Resources << /Font << /F1 3 0 R >> >> '
        '/Contents ${_pageObj(i) + 1} 0 R ${pageExtra?.call(i) ?? ''}>>';
    objects[_pageObj(i) + 1] = _streamObject(
        'BT /F1 12 Tf 10 10 Td (${_pageText(documentNumber, i + 1)}) Tj ET');
  }
  objects.addAll(extraObjects);
  return _buildPdf(objects, trailerExtra: trailerExtra);
}

var _docCounter = 0;

Future<PDFDocument> _load(Uint8List data) async {
  final manager = LocalPdfManager(source: data, docId: 'doc${_docCounter++}');
  final document = PDFDocument(manager, manager.stream);
  manager.pdfDocument = document;
  document.checkHeader();
  document.parseStartXRef();
  try {
    document.parse();
  } on XRefParseException {
    document.parse(true);
  }
  await document.checkFirstPage();
  await document.checkLastPage();
  return document;
}

Future<int> _numPages(PDFDocument document) async => await document.numPages;

Future<String> _content(PDFDocument document, int pageIndex) async {
  final page = await document.getPage(pageIndex);
  final stream = await page.getContentStream();
  stream.reset();
  return latin1.decode(stream.getBytes());
}

/// Returns, for each page, the "Document x:Page y" marker of its content.
Future<List<String>> _pageTexts(PDFDocument document) async {
  final texts = <String>[];
  for (var i = 0, ii = await _numPages(document); i < ii; i++) {
    final content = await _content(document, i);
    final match = RegExp(r'\((Document \d+:Page \d+)\)').firstMatch(content);
    texts.add(match?.group(1) ?? '');
  }
  return texts;
}

Future<PDFDocument> _extract(
  List<PageInfo> pageInfos, {
  bool useObjectStreams = true,
  String title = '',
  String author = '',
}) async {
  final data = await PDFEditor(
    useObjectStreams: useObjectStreams,
    title: title,
    author: author,
  ).extractPages(pageInfos);
  return _load(data);
}

Dict _rootDict(PDFDocument document) => document.xref.trailer!.get('Root');

class _Event {
  const _Event(this.data);
  final dynamic data;
}

class _Port implements ComObj {
  final List<void Function(dynamic)> _listeners = [];
  _Port? peer;

  @override
  void addEventListener(String type, Function(dynamic) listener,
      {dynamic signal}) {
    _listeners.add(listener);
  }

  @override
  void postMessage(dynamic data, [List<dynamic>? transfers]) {
    final target = peer;
    if (target == null) return;
    scheduleMicrotask(() {
      for (final listener in List.of(target._listeners)) {
        listener(_Event(data));
      }
    });
  }
}

void main() {
  group('PDFEditor - merge pdfs', () {
    late PDFDocument doc1, doc2, doc3;

    setUp(() async {
      doc1 = await _load(_simpleDoc(1, 3));
      doc2 = await _load(_simpleDoc(2, 3));
      doc3 = await _load(_simpleDoc(3, 3));
    });

    test('should merge three PDFs', () async {
      var newDoc = await _extract([
        PageInfo(document: doc1),
        PageInfo(document: doc2),
        PageInfo(document: doc3),
      ]);
      expect(await _numPages(newDoc), 9);
      expect(await _pageTexts(newDoc), [
        for (var i = 1; i <= 9; i++)
          _pageText(((i - 1) ~/ 3) + 1, ((i - 1) % 3) + 1),
      ]);

      newDoc = await _extract([
        PageInfo(document: doc3),
        PageInfo(document: doc2),
        PageInfo(document: doc1),
      ]);
      expect(await _numPages(newDoc), 9);
      expect(await _pageTexts(newDoc), [
        for (var i = 1; i <= 9; i++)
          _pageText(((10 - i - 1) ~/ 3) + 1, ((i - 1) % 3) + 1),
      ]);

      newDoc = await _extract([
        PageInfo(document: doc1, includePages: [0]),
        PageInfo(document: doc2, includePages: [0]),
        PageInfo(document: doc3, includePages: [0]),
      ]);
      expect(await _pageTexts(newDoc), [
        for (var i = 1; i <= 3; i++) _pageText(i, 1),
      ]);

      newDoc = await _extract([
        PageInfo(document: doc1, excludePages: [0]),
        PageInfo(document: doc2, excludePages: [0]),
        PageInfo(document: doc3, excludePages: [0]),
      ]);
      expect(await _pageTexts(newDoc), [
        for (var i = 1; i <= 6; i++)
          _pageText(((i - 1) ~/ 2) + 1, ((i - 1) % 2) + 2),
      ]);
    });

    test('should merge two PDFs with page included ranges', () async {
      final newDoc = await _extract([
        PageInfo(document: doc1, includePages: [
          [0, 1],
        ]),
        PageInfo(document: doc2, includePages: [
          [1, 2],
          0,
        ]),
      ]);
      expect(await _pageTexts(newDoc), [
        _pageText(1, 1),
        _pageText(1, 2),
        _pageText(2, 1),
        _pageText(2, 2),
        _pageText(2, 3),
      ]);
    });

    test('should merge two PDFs with page excluded ranges', () async {
      final newDoc = await _extract([
        PageInfo(document: doc1, excludePages: [
          [1, 2],
        ]),
        PageInfo(document: doc2, excludePages: [
          [0, 1],
        ]),
      ]);
      expect(await _pageTexts(newDoc), [_pageText(1, 1), _pageText(2, 3)]);
    });

    test('ignores null documents', () async {
      final newDoc = await _extract([
        const PageInfo(document: null),
        PageInfo(document: doc2, includePages: [1]),
      ]);
      expect(await _pageTexts(newDoc), [_pageText(2, 2)]);
    });

    test('should reorder pages with pageIndices', () async {
      var newDoc = await _extract([
        PageInfo(document: doc1, pageIndices: [2, 0, 1]),
      ]);
      expect(await _pageTexts(newDoc), [
        _pageText(1, 2),
        _pageText(1, 3),
        _pageText(1, 1),
      ]);

      // Interleave the pages of two documents.
      newDoc = await _extract([
        PageInfo(document: doc1, pageIndices: [0, 2, 4]),
        PageInfo(document: doc2, pageIndices: [1, 3, 5]),
      ]);
      expect(await _pageTexts(newDoc), [
        _pageText(1, 1),
        _pageText(2, 1),
        _pageText(1, 2),
        _pageText(2, 2),
        _pageText(1, 3),
        _pageText(2, 3),
      ]);

      // Pages without an explicit index take the first free slot.
      newDoc = await _extract([
        PageInfo(document: doc1, includePages: [0], pageIndices: [1]),
        PageInfo(document: doc2, includePages: [0, 1], pageIndices: [2]),
      ]);
      expect(await _pageTexts(newDoc), [
        _pageText(2, 2),
        _pageText(1, 1),
        _pageText(2, 1),
      ]);
    });

    test('should insert pages with insertAfter', () async {
      var newDoc = await _extract([
        PageInfo(document: doc1),
        PageInfo(document: doc2, includePages: [0], insertAfter: 0),
      ]);
      expect(await _pageTexts(newDoc), [
        _pageText(1, 1),
        _pageText(2, 1),
        _pageText(1, 2),
        _pageText(1, 3),
      ]);

      // insertAfter values are relative to the base sequence.
      newDoc = await _extract([
        PageInfo(document: doc1),
        PageInfo(document: doc3, includePages: [0], insertAfter: 1),
        PageInfo(
            document: doc2,
            includePages: [
              [0, 1],
            ],
            insertAfter: -1),
      ]);
      expect(await _pageTexts(newDoc), [
        _pageText(2, 1),
        _pageText(2, 2),
        _pageText(1, 1),
        _pageText(1, 2),
        _pageText(3, 1),
        _pageText(1, 3),
      ]);
    });

    test('writes xref streams and object streams by default', () async {
      final data = await PDFEditor().extractPages([PageInfo(document: doc1)]);
      final text = latin1.decode(data);
      expect(text, startsWith('%PDF-1.7\n%\xfa\xde\xfa\xce'));
      expect(text, contains('/Type /XRef'));
      expect(text, contains('/Type /ObjStm'));
      expect(text, isNot(contains('\ntrailer\n')));
      final newDoc = await _load(data);
      expect(await _pageTexts(newDoc), [
        for (var i = 1; i <= 3; i++) _pageText(1, i),
      ]);
    });

    test('writes a classic xref table without object streams', () async {
      final data = await PDFEditor(useObjectStreams: false)
          .extractPages([PageInfo(document: doc2)]);
      final text = latin1.decode(data);
      expect(text, contains('\nxref\n'));
      expect(text, contains('\ntrailer\n'));
      expect(text, isNot(contains('/Type /ObjStm')));
      final newDoc = await _load(data);
      expect(await _pageTexts(newDoc), [
        for (var i = 1; i <= 3; i++) _pageText(2, i),
      ]);
    });

    test('sets the document info and fingerprints', () async {
      final source = await _load(_simpleDoc(
        1,
        2,
        extraObjects: {
          50: '<< /Title (Old title) /Subject (Topic) '
              '/ModDate (D:20200101000000Z) >>',
        },
        trailerExtra: '/Info 50 0 R ',
      ));
      var newDoc = await _extract([PageInfo(document: source)]);
      var info = newDoc.documentInfo;
      expect(info['Title'], 'Old title');
      expect(info['Subject'], 'Topic');
      expect(info['ModDate'], isNull);
      expect(info['Producer'], 'Firefox');
      expect(info['Creator'], 'PDF.js');
      expect(info['CreationDate'], matches(RegExp(r'^\d{14}$')));

      final ids = newDoc.xref.trailer!.get('ID') as List;
      expect(ids, hasLength(2));
      expect((ids[0] as String).length, 16);
      final fingerprints = newDoc.fingerprints;
      expect(fingerprints[0], hasLength(32));
      expect(fingerprints[0], isNot(source.fingerprints[0]));

      // The info of the source isn't kept when merging different files.
      newDoc = await _extract(
        [PageInfo(document: source), PageInfo(document: doc1)],
        title: 'New title',
        author: 'Somebody',
      );
      info = newDoc.documentInfo;
      expect(info['Title'], 'New title');
      expect(info['Author'], 'Somebody');
      expect(info['Subject'], isNull);
    });

    test('should handle a huge number of pages', () async {
      final big = await _load(_simpleDoc(7, 40));
      final newDoc = await _extract([
        PageInfo(document: big),
        PageInfo(document: doc1, includePages: [0]),
      ]);
      expect(await _numPages(newDoc), 41);
      final pagesDict = _rootDict(newDoc).get('Pages') as Dict;
      expect(pagesDict.get('Count'), 41);
      final kids = pagesDict.get('Kids') as List;
      expect(kids.length, lessThanOrEqualTo(16));
      final texts = await _pageTexts(newDoc);
      expect(texts.sublist(0, 40), [
        for (var i = 1; i <= 40; i++) _pageText(7, i),
      ]);
      expect(texts.last, _pageText(1, 1));
    });
  });

  group('PDFEditor - page properties', () {
    test('copies the inherited page attributes', () async {
      final source = await _load(_simpleDoc(
        1,
        2,
        pagesExtra: '/MediaBox [0 0 300 400] /Rotate 90 ',
        pageExtra: (i) => i == 1
            ? '/CropBox [10 10 290 390] /UserUnit 2 '
            : '/CropBox [0 0 300 400] ',
      ));
      final newDoc = await _extract([PageInfo(document: source)]);
      final page0 = await newDoc.getPage(0);
      final page1 = await newDoc.getPage(1);
      expect(page0.pageDict.getRaw('MediaBox'), [0, 0, 300, 400]);
      expect(page0.pageDict.getRaw('Rotate'), 90);
      // The CropBox is the MediaBox: it isn't written.
      expect(page0.pageDict.has('CropBox'), isFalse);
      expect(page1.pageDict.getRaw('CropBox'), [10, 10, 290, 390]);
      expect(page1.userUnit, 2);
      expect(page1.rotate, 90);
      expect(page0.pageDict.has('Parent'), isTrue);
      final resources = page0.resources;
      final font = (resources.get('Font') as Dict).get('F1') as Dict;
      expect((font.get('BaseFont') as Name).name, 'Helvetica');
    });

    test('should keep page labels for a single file', () async {
      final source = await _load(_simpleDoc(
        1,
        4,
        catalogExtra: '/PageLabels << /Nums [0 << /S /r >> '
            '2 << /S /D /St 5 >>] >> ',
      ));
      expect(source.catalog!.pageLabels, ['i', 'ii', '5', '6']);
      var newDoc = await _extract([
        PageInfo(document: source, excludePages: [2]),
      ]);
      expect(newDoc.catalog!.pageLabels, ['i', 'ii', '6']);

      newDoc = await _extract([
        PageInfo(document: source, includePages: [
          [2, 3],
        ]),
      ]);
      expect(newDoc.catalog!.pageLabels, ['5', '6']);

      // Page labels are dropped when merging several files.
      newDoc = await _extract([
        PageInfo(document: source),
        PageInfo(document: source),
      ]);
      expect(newDoc.catalog!.pageLabels, isNull);
    });
  });

  group('PDFEditor - destinations and links', () {
    // Page 1 has a link to the named destination "dest1" (page 2) and a link
    // with an explicit destination to page 3.
    Uint8List linksDoc() => _simpleDoc(
          1,
          3,
          catalogExtra: '/Names << /Dests 30 0 R >> ',
          pageExtra: (i) => i == 0 ? '/Annots [31 0 R 32 0 R] ' : '',
          extraObjects: {
            30: '<< /Names [(dest1) [${_pageObj(1)} 0 R /Fit] '
                '(dest3) [${_pageObj(2)} 0 R /XYZ 0 0 0]] >>',
            31: '<< /Type /Annot /Subtype /Link /Rect [0 0 10 10] '
                '/Dest (dest1) >>',
            32: '<< /Type /Annot /Subtype /Link /Rect [0 0 10 10] '
                '/A << /S /GoTo /D [${_pageObj(2)} 0 R /Fit] >> >>',
          },
        );

    test('removes links to deleted pages', () async {
      final source = await _load(linksDoc());
      final newDoc = await _extract([
        PageInfo(document: source, excludePages: [2]),
      ]);
      final page0 = await newDoc.getPage(0);
      final annots = page0.pageDict.get('Annots') as List;
      expect(annots, hasLength(1));
      final link = newDoc.xref.fetch(annots[0] as Ref) as Dict;
      expect(link.get('Dest'), 'dest1');
      final destinations = newDoc.catalog!.destinations;
      expect(destinations.keys, ['dest1']);
      final page1 = await newDoc.getPage(1);
      expect((destinations['dest1'] as List)[0], page1.ref);
    });

    test('keeps the links to kept pages', () async {
      final source = await _load(linksDoc());
      final newDoc = await _extract([PageInfo(document: source)]);
      final page0 = await newDoc.getPage(0);
      final page2 = await newDoc.getPage(2);
      final annots = page0.pageDict.get('Annots') as List;
      expect(annots, hasLength(2));
      final link = newDoc.xref.fetch(annots[1] as Ref) as Dict;
      final dest = (link.get('A') as Dict).get('D') as List;
      expect(dest[0], page2.ref);
      // "dest3" isn't used by any link or outline item.
      expect(newDoc.catalog!.destinations.keys, ['dest1']);
    });

    test('deduplicates the named destinations', () async {
      final source = await _load(linksDoc());
      final newDoc = await _extract([
        PageInfo(document: source, includePages: [
          [0, 1],
        ]),
        PageInfo(document: source, includePages: [
          [0, 1],
        ]),
      ]);
      expect(await _numPages(newDoc), 4);
      final destinations = newDoc.catalog!.destinations;
      expect(destinations.keys.toSet(), {'dest1', 'dest1_p4'});
      final page1 = await newDoc.getPage(1);
      final page3 = await newDoc.getPage(3);
      expect((destinations['dest1'] as List)[0], page1.ref);
      expect((destinations['dest1_p4'] as List)[0], page3.ref);

      final page2 = await newDoc.getPage(2);
      final annots = page2.pageDict.get('Annots') as List;
      expect(annots, hasLength(1));
      final link = newDoc.xref.fetch(annots[0] as Ref) as Dict;
      expect(link.get('Dest'), 'dest1_p4');
    });
  });

  group('PDFEditor - outlines', () {
    Uint8List outlineDoc() => _simpleDoc(
          1,
          3,
          catalogExtra: '/Outlines 40 0 R ',
          extraObjects: {
            40: '<< /Type /Outlines /First 41 0 R /Last 44 0 R /Count 4 >>',
            41: '<< /Title (Chapter 1) /Parent 40 0 R /Next 42 0 R '
                '/Dest [${_pageObj(0)} 0 R /Fit] /F 2 >>',
            42: '<< /Title (Chapter 3) /Parent 40 0 R /Prev 41 0 R /Next 44 0 R '
                '/First 43 0 R /Last 43 0 R /Count 1 '
                '/Dest [${_pageObj(2)} 0 R /Fit] >>',
            43: '<< /Title (Section) /Parent 42 0 R '
                '/Dest [${_pageObj(1)} 0 R /Fit] >>',
            44: '<< /Title (Link) /Parent 40 0 R /Prev 42 0 R '
                '/A << /S /URI /URI (https://example.com/) >> >>',
          },
        );

    test('filters the outline items', () async {
      final source = await _load(outlineDoc());
      final newDoc = await _extract([
        PageInfo(document: source, excludePages: [2]),
      ]);
      final outline = newDoc.catalog!.documentOutline!;
      expect([for (final item in outline) item['title']],
          ['Chapter 1', 'Chapter 3', 'Link']);
      final page0 = await newDoc.getPage(0);
      final page1 = await newDoc.getPage(1);
      expect((outline[0]['dest'] as List)[0], page0.ref);
      expect(outline[0]['bold'], isTrue);
      // The destination of "Chapter 3" is gone but it has a kept child.
      expect(outline[1]['dest'], isNull);
      final children = outline[1]['items'] as List;
      expect(children, hasLength(1));
      expect(children[0]['title'], 'Section');
      expect((children[0]['dest'] as List)[0], page1.ref);

      final outlines = _rootDict(newDoc).get('Outlines') as Dict;
      expect(outlines.get('Count'), 4);
      expect(outline[2]['url'], 'https://example.com/');
    });

    test('drops the outline when nothing points to the kept pages', () async {
      final source = await _load(outlineDoc());
      final newDoc = await _extract([
        PageInfo(document: source, includePages: [2]),
      ]);
      final outline = newDoc.catalog!.documentOutline!;
      expect(
          [for (final item in outline) item['title']], ['Chapter 3', 'Link']);
      expect(outline[0]['items'], isEmpty);
    });
  });

  group('PDFEditor - struct trees', () {
    Uint8List taggedDoc() => _simpleDoc(
          1,
          2,
          catalogExtra: '/StructTreeRoot 60 0 R /MarkInfo << /Marked true >> ',
          pageExtra: (i) => '/StructParents $i ',
          extraObjects: {
            60: '<< /Type /StructTreeRoot /K 61 0 R /ParentTree 64 0 R '
                '/ParentTreeNextKey 2 /IDTree << /Names [(id1) 62 0 R] >> '
                '/RoleMap << /Para /P >> >>',
            61: '<< /Type /StructElem /S /Document /P 60 0 R '
                '/K [62 0 R 63 0 R] >>',
            62: '<< /Type /StructElem /S /Para /P 61 0 R /ID (id1) '
                '/Pg ${_pageObj(0)} 0 R /K 0 >>',
            63: '<< /Type /StructElem /S /Para /P 61 0 R '
                '/Pg ${_pageObj(1)} 0 R /K 0 >>',
            64: '<< /Nums [0 [62 0 R] 1 [63 0 R]] >>',
          },
        );

    test('keeps the struct tree of the kept pages', () async {
      final source = await _load(taggedDoc());
      final newDoc = await _extract([
        PageInfo(document: source, includePages: [1]),
      ]);
      final root = _rootDict(newDoc).get('StructTreeRoot') as Dict;
      final rootKids = root.get('K') as List;
      expect(rootKids, hasLength(1));
      final document = newDoc.xref.fetch(rootKids[0] as Ref) as Dict;
      expect((document.get('S') as Name).name, 'Document');
      final para = document.get('K') as Dict;
      expect((para.get('S') as Name).name, 'Para');
      final page0 = await newDoc.getPage(0);
      expect(para.getRaw('Pg'), page0.ref);
      expect(page0.pageDict.get('StructParents'), 0);
      final parentTree = NumberTree(root.getRaw('ParentTree'), newDoc.xref);
      final entries = parentTree.getAll();
      expect(entries.keys, [0]);
      expect((entries[0] as List)[0], document.getRaw('K'));
      expect(para.getRaw('P'), rootKids[0]);
      expect(document.getRaw('P'), _rootDict(newDoc).getRaw('StructTreeRoot'));
      expect(root.get('ParentTreeNextKey'), 1);
      // "id1" belongs to the removed paragraph.
      expect(root.has('IDTree'), isFalse);
      final roleMap = root.get('RoleMap') as Dict;
      expect((roleMap.get('Para') as Name).name, 'P');
      expect(newDoc.catalog!.structTreeRoot, isNotNull);
    });

    test('merges and deduplicates the struct trees', () async {
      final source = await _load(taggedDoc());
      final newDoc = await _extract([
        PageInfo(document: source),
        PageInfo(document: source),
      ]);
      final root = _rootDict(newDoc).get('StructTreeRoot') as Dict;
      final kids = root.get('K') as List;
      expect(kids, hasLength(2));
      final parentTree = NumberTree(root.getRaw('ParentTree'), newDoc.xref);
      expect(parentTree.getAll().keys.toSet(), {0, 1, 2, 3});
      for (var i = 0; i < 4; i++) {
        final page = await newDoc.getPage(i);
        expect(page.pageDict.get('StructParents'), i);
      }
      final idTree = NameTree(root.getRaw('IDTree'), newDoc.xref);
      expect(idTree.getAll().keys.toSet(), {'id1', 'id1_1'});
      final secondDocument = newDoc.xref.fetch(kids[1] as Ref) as Dict;
      final secondPara = (secondDocument.get('K') as List)[0] as Ref;
      expect(idTree.getRaw('id1_1'), secondPara);
      expect((newDoc.xref.fetch(secondPara) as Dict).get('ID'), 'id1_1');
    });
  });

  group('PDFEditor - new annotations', () {
    test('save an ink annotation on a cloned page', () async {
      final source = await _load(_simpleDoc(1, 1));
      Map<String, dynamic> ink(int pageIndex) => <String, dynamic>{
            'annotationType': AnnotationEditorType.ink,
            'rect': [50, 50, 200, 200],
            'rotation': 0,
            'structTreeParentId': null,
            'popupRef': '',
            'color': [0, 0, 255],
            'opacity': 1,
            'thickness': 2,
            'paths': <String, dynamic>{
              'lines': [
                Float32List.fromList([
                  0, 0, 0, 0, 50, 200, //
                  double.nan, double.nan, double.nan, double.nan, 200, 50,
                ]),
              ],
              'points': [
                [50, 200, 100, 100, 200, 50],
              ],
            },
            'isCopy': true,
            'pageIndex': pageIndex,
          };
      final data = await PDFEditor().extractPages(
        [
          PageInfo(document: source, includePages: [0], pageIndices: [0]),
          PageInfo(document: source, includePages: [0], pageIndices: [1]),
        ],
        {
          'pdfjs_internal_editor_0': ink(0),
          'pdfjs_internal_editor_1': ink(1),
        },
      );
      final newDoc = await _load(data);
      expect(await _numPages(newDoc), 2);
      for (var i = 0; i < 2; i++) {
        final page = await newDoc.getPage(i);
        final annots = page.pageDict.get('Annots') as List;
        expect(annots, hasLength(1));
        final annot = newDoc.xref.fetch(annots[0] as Ref) as Dict;
        expect((annot.get('Subtype') as Name).name, 'Ink');
      }
    });
  });

  group('PDFEditor - forms and attachments', () {
    Uint8List formDoc() => _simpleDoc(
          1,
          2,
          catalogExtra: '/AcroForm << /Fields [70 0 R] '
              '/DA (/Helv 0 Tf 0 g) /NeedAppearances true >> '
              '/Names << /EmbeddedFiles << /Names [(a.txt) 72 0 R] >> >> ',
          pageExtra: (i) => i == 0 ? '/Annots [70 0 R] ' : '',
          extraObjects: {
            70: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) '
                '/Rect [0 0 50 20] /V (value) >>',
            71: _streamObject('Hello'),
            72: '<< /Type /Filespec /F (a.txt) /EF << /F 71 0 R >> >>',
          },
        );

    test('should merge the AcroForms', () async {
      final source = await _load(formDoc());
      var newDoc = await _extract([
        PageInfo(document: source),
        PageInfo(document: source),
      ]);
      final acroForm = newDoc.catalog!.acroForm!;
      final fields = acroForm.get('Fields') as List;
      expect(fields, hasLength(2));
      expect(acroForm.get('DA'), '/Helv 0 Tf 0 g');
      expect(acroForm.get('NeedAppearances'), isTrue);
      final page0 = await newDoc.getPage(0);
      final page2 = await newDoc.getPage(2);
      expect((page0.pageDict.get('Annots') as List)[0], fields[0]);
      expect((page2.pageDict.get('Annots') as List)[0], fields[1]);
      final field = newDoc.xref.fetch(fields[1] as Ref) as Dict;
      expect(field.get('V'), 'value');

      // No field left.
      newDoc = await _extract([
        PageInfo(document: source, includePages: [1]),
      ]);
      expect(newDoc.catalog!.acroForm, isNull);
    });

    test('should merge the embedded files', () async {
      final source = await _load(formDoc());
      final newDoc = await _extract([
        PageInfo(document: source),
        PageInfo(document: source),
      ]);
      final embeddedFiles = newDoc.catalog!.rawEmbeddedFiles!;
      expect(embeddedFiles.keys.toSet(), {'a.txt', 'a.txt_1'});
      final attachments = newDoc.catalog!.attachments;
      expect(attachments, isNotNull);
    });
  });

  group('PDFEditor - worker', () {
    test('handles the ExtractPages message', () async {
      final first = _Port();
      final second = _Port();
      first.peer = second;
      second.peer = first;
      final display = MessageHandler('doc', 'doc_worker', first);
      final workerHandler = MessageHandler('doc_worker', 'doc', second);
      final data = _simpleDoc(1, 3);
      final manager = LocalPdfManager(source: data, docId: 'doc');
      manager.pdfDocument = PDFDocument(manager, manager.stream);
      final document = WorkerDocumentHandler(
        docId: 'doc',
        handler: workerHandler,
        pdfManager: manager,
      )..registerActions();
      await display.sendWithPromise('Ready', null);

      final result = await display.sendWithPromise('ExtractPages', {
        'pageInfos': [
          {
            'document': null,
            'includePages': [2],
          },
          {
            'document': _simpleDoc(2, 2),
            'excludePages': [0],
          },
        ],
      });
      expect(result, isA<Uint8List>());
      final newDoc = await _load(result as Uint8List);
      expect(await _pageTexts(newDoc), [_pageText(1, 3), _pageText(2, 2)]);
      expect(document.activeTaskCount, 0);

      expect(await display.sendWithPromise('ExtractPages', {}), isNull);
      // An invalid document is skipped.
      final partial = await display.sendWithPromise('ExtractPages', {
        'pageInfos': {
          'document': Uint8List.fromList(latin1.encode('not a pdf')),
        },
      });
      expect(partial, anyOf(isNull, isA<Uint8List>()));
    });
  });

  group('PDFDocumentProxy.extractPages', () {
    test('extracts and merges pages through the worker', () async {
      final document = await api.getDocument(_simpleDoc(1, 3)).promise;
      try {
        final data = await document.extractPages([
          const api.PageInfo(includePages: [
            [1, 2],
          ]),
          api.PageInfo(
            document: _simpleDoc(2, 2),
            includePages: [1],
            insertAfter: 0,
          ),
        ]);
        expect(data, isNotNull);
        final newDoc = await _load(data!);
        expect(await _pageTexts(newDoc), [
          _pageText(1, 2),
          _pageText(2, 2),
          _pageText(1, 3),
        ]);
        final proxy = await api.getDocument(data).promise;
        expect(proxy.numPages, 3);
        await proxy.destroy();
      } finally {
        await document.destroy();
      }
    });
  });

  group('PDFEditor - pdf.js test files', () {
    const pdfsPath = 'test/assets/pdfs/';
    Future<PDFDocument?> loadTestPdf(String name) async {
      final file = io.File('$pdfsPath$name');
      if (!file.existsSync()) {
        return null;
      }
      return _load(file.readAsBytesSync());
    }

    test('should merge three PDFs (doc_x_3_pages.pdf)', () async {
      final doc1 = await loadTestPdf('doc_1_3_pages.pdf');
      final doc2 = await loadTestPdf('doc_2_3_pages.pdf');
      final doc3 = await loadTestPdf('doc_3_3_pages.pdf');
      if (doc1 == null || doc2 == null || doc3 == null) {
        markTestSkipped('pdf.js test files are not available.');
        return;
      }
      final newDoc = await _extract([
        PageInfo(document: doc1),
        PageInfo(document: doc2, includePages: [0]),
        PageInfo(document: doc3, excludePages: [0]),
      ]);
      expect(await _numPages(newDoc), 6);
      final sourcePages = [
        (doc1, 0),
        (doc1, 1),
        (doc1, 2),
        (doc2, 0),
        (doc3, 1),
        (doc3, 2),
      ];
      for (var i = 0; i < sourcePages.length; i++) {
        final (source, index) = sourcePages[i];
        expect(await _content(newDoc, i), await _content(source, index));
      }
    });

    /// The destinations of the link annotations of a page.
    Future<List<Object?>> linkDests(PDFDocument doc, int pageIndex) async {
      final page = await doc.getPage(pageIndex);
      final annots = page.pageDict.get('Annots');
      return [
        if (annots is List)
          for (final annotRef in annots)
            if (doc.xref.fetchIfRef(annotRef) case final Dict annot
                when isName(annot.get('Subtype'), 'Link'))
              annot.get('A') is Dict
                  ? (annot.get('A') as Dict).get('D')
                  : annot.get('Dest'),
      ];
    }

    /// The fully qualified names of the fields of the widgets of a page.
    Future<List<String>> fieldNames(PDFDocument doc, int pageIndex) async {
      final page = await doc.getPage(pageIndex);
      final annots = page.pageDict.get('Annots');
      final names = <String>[];
      for (final annotRef in annots is List ? annots : const []) {
        final annot = doc.xref.fetchIfRef(annotRef);
        if (annot is! Dict || !isName(annot.get('Subtype'), 'Widget')) {
          continue;
        }
        final parts = <String>[];
        Object? field = annot;
        while (field is Dict) {
          final t = field.get('T');
          if (t is String) {
            parts.insert(0, t);
          }
          field = field.get('Parent');
        }
        names.add(parts.join('.'));
      }
      return names..sort();
    }

    test('extract page and check labels (labelled_pages.pdf)', () async {
      final doc = await loadTestPdf('labelled_pages.pdf');
      if (doc == null) {
        markTestSkipped('pdf.js test files are not available.');
        return;
      }
      expect(doc.catalog!.pageLabels, [
        'i', 'ii', 'iii', 'iv', '1', '2', '3', 'a', 'b', '4', '5', //
      ]);
      final newDoc = await _extract([
        PageInfo(document: doc, includePages: [0, 1, 5, 7, 10]),
      ]);
      expect(newDoc.catalog!.pageLabels, ['i', 'ii', '1', 'a', '5']);
    });

    test('keeps colliding deduplicated destination names unique', () async {
      final doc = await loadTestPdf('named_dest_collision_for_editor.pdf');
      if (doc == null) {
        markTestSkipped('pdf.js test files are not available.');
        return;
      }
      expect(
          doc.catalog!.destinations.keys.toList()..sort(), ['foo', 'foo_p2']);
      final newDoc = await _extract([
        PageInfo(document: doc),
        PageInfo(document: doc),
      ]);
      expect(newDoc.catalog!.destinations.keys.toList()..sort(),
          ['foo', 'foo_p2', 'foo_p2_1', 'foo_p2_p2']);
      expect(await linkDests(newDoc, 1), ['foo_p2_1', 'foo_p2_p2']);
    });

    test('extract page and check destinations (issue6204.pdf)', () async {
      final doc = await loadTestPdf('issue6204.pdf');
      if (doc == null) {
        markTestSkipped('pdf.js test files are not available.');
        return;
      }
      var newDoc = await _extract([
        PageInfo(document: doc),
        PageInfo(document: doc),
      ]);
      expect(await _numPages(newDoc), 4);
      Future<void> checkDestinations(
        PDFDocument newDoc,
        Map<String, int> expected,
        List<String> expectedLinks,
      ) async {
        final destinations = newDoc.catalog!.destinations;
        expect(destinations.keys.toSet(), expected.keys.toSet());
        for (final MapEntry(:key, :value) in expected.entries) {
          final page = await newDoc.getPage(value);
          final dest = destinations[key] as List;
          expect(dest[0], page.ref);
          expect((dest[1] as Name).name, 'XYZ');
          expect(dest.sublist(2), [0, 375, null]);
        }
        for (var i = 0; i < expectedLinks.length; i++) {
          expect(await linkDests(newDoc, i), [expectedLinks[i]]);
        }
      }

      final expectedLinks = ['Page.2', 'Page.1', 'Page.2_p4', 'Page.1_p3'];
      await checkDestinations(
        newDoc,
        {'Page.1': 0, 'Page.2': 1, 'Page.1_p3': 2, 'Page.2_p4': 3},
        expectedLinks,
      );

      newDoc = await _extract([
        PageInfo(document: newDoc),
        PageInfo(document: newDoc),
      ]);
      expect(await _numPages(newDoc), 8);
      await checkDestinations(
        newDoc,
        {
          'Page.1': 0,
          'Page.2': 1,
          'Page.1_p3': 2,
          'Page.2_p4': 3,
          'Page.1_p5': 4,
          'Page.2_p6': 5,
          'Page.1_p3_p7': 6,
          'Page.2_p4_p8': 7,
        },
        [
          ...expectedLinks,
          'Page.2_p6',
          'Page.1_p5',
          'Page.2_p4_p8',
          'Page.1_p3_p7',
        ],
      );
    });

    test('extract page 2 and check AcroForm Fields T entries', () async {
      final doc = await loadTestPdf('form_two_pages.pdf');
      if (doc == null) {
        markTestSkipped('pdf.js test files are not available.');
        return;
      }
      final origPage1FieldNames = await fieldNames(doc, 0);
      final origPage2FieldNames = await fieldNames(doc, 1);
      expect(origPage2FieldNames, isNotEmpty);

      var newDoc = await _extract([
        PageInfo(document: doc, includePages: [1]),
      ]);
      expect(await _numPages(newDoc), 1);
      expect(await fieldNames(newDoc, 0), origPage2FieldNames);
      final fields = newDoc.catalog!.acroForm!.get('Fields') as List;
      expect(fields, isNotEmpty);

      final doc2 = await loadTestPdf('form_two_pages.pdf');
      newDoc = await _extract([
        PageInfo(document: doc2, includePages: [1]),
        PageInfo(document: doc2, includePages: [0]),
      ]);
      expect(await fieldNames(newDoc, 0), origPage2FieldNames);
      expect(await fieldNames(newDoc, 1), origPage1FieldNames);
    });

    test('outlines (outlines_for_editor.pdf)', () async {
      final doc = await loadTestPdf('outlines_for_editor.pdf');
      if (doc == null) {
        markTestSkipped('pdf.js test files are not available.');
        return;
      }
      final originalOutline = doc.catalog!.documentOutline!;
      var newDoc = await _extract([PageInfo(document: doc)]);
      var outline = newDoc.catalog!.documentOutline!;
      expect(outline, hasLength(7));
      expect(outline[0]['title'], 'Page 1 - explicit dest');
      expect(((outline[0]['dest'] as List)[1] as Name).name, 'XYZ');
      expect(outline[1]['title'], 'Page 2 - named dest');
      expect(outline[1]['dest'], isA<String>());
      expect(outline[2]['title'], 'External URL');
      expect(outline[2]['dest'], isNull);
      // pdf.js normalizes the URL with `new URL()` (trailing slash).
      expect(outline[2]['url'], startsWith('https://mozilla.org'));
      expect(outline[3]['action'], 'NextPage');
      expect(outline[4]['unsafeUrl'], contains('other.pdf'));
      final chapter = outline[5];
      expect(chapter['title'], 'Chapter');
      expect(chapter['dest'], isA<String>());
      expect(chapter['items'], hasLength(3));
      expect(chapter['count'], originalOutline[5]['count']);
      final section2 = (chapter['items'] as List)[1] as Map;
      expect(section2['title'], 'Section 2');
      expect(section2['bold'], isTrue);
      expect(section2['italic'], isTrue);
      final noDestParent = outline[6];
      expect(noDestParent['dest'], isNull);
      expect(noDestParent['items'], hasLength(1));
      expect(noDestParent['count'], originalOutline[6]['count']);

      newDoc = await _extract([
        PageInfo(document: doc, includePages: [0, 1]),
      ]);
      outline = newDoc.catalog!.documentOutline!;
      expect(outline, hasLength(6));
      final titles = [for (final item in outline) item['title']];
      expect(titles, isNot(contains('No dest parent')));
      expect(titles,
          containsAll(['External URL', 'Next Page action', 'Remote PDF link']));
      final newChapter = outline.firstWhere((i) => i['title'] == 'Chapter');
      expect([for (final i in newChapter['items'] as List) i['title']],
          ['Section 1']);
    });

    test('preserves EmbeddedFiles (attachment.pdf)', () async {
      final doc = await loadTestPdf('attachment.pdf');
      if (doc == null) {
        markTestSkipped('pdf.js test files are not available.');
        return;
      }
      final names = doc.catalog!.rawEmbeddedFiles!.keys.toSet();
      final newDoc = await _extract([
        PageInfo(document: doc),
        PageInfo(document: doc),
      ]);
      final newNames = newDoc.catalog!.rawEmbeddedFiles!.keys.toSet();
      expect(newNames, hasLength(names.length * 2));
      expect(newNames.containsAll(names), isTrue);
    });

    test('should not crash with null entries in arrays', () async {
      final doc = await loadTestPdf('extractPages_null_in_array.pdf');
      if (doc == null) {
        markTestSkipped('pdf.js test files are not available.');
        return;
      }
      final newDoc = await _extract([PageInfo(document: doc)]);
      expect(await _numPages(newDoc), await _numPages(doc));
    });

    test('should extract pages from tracemonkey.pdf', () async {
      final doc = await loadTestPdf('tracemonkey.pdf');
      if (doc == null) {
        markTestSkipped('pdf.js test files are not available.');
        return;
      }
      final newDoc = await _extract([
        PageInfo(document: doc, includePages: [
          [1, 3],
          [5, 6],
        ]),
      ]);
      expect(await _numPages(newDoc), 5);
      final kept = [1, 2, 3, 5, 6];
      for (var i = 0; i < kept.length; i++) {
        expect(await _content(newDoc, i), await _content(doc, kept[i]));
      }
    });
  });
}
