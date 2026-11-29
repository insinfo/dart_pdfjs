// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/pdf_manager.dart';
import 'package:dart_pdfjs/src/core/xfa/factory.dart';
import 'package:dart_pdfjs/src/core/xml_parser.dart';
import 'package:dart_pdfjs/src/display/api.dart';
import 'package:test/test.dart';

const _standardFontsDir = 'test/assets/standard_fonts/';
const _xfaPdfPath =
    'test/assets/pdfs/xfa_filled_imm1344e.pdf';

const _xdpOpen = '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">';
const _xdpClose = '</xdp:xdp>';

const _template = '''
<template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
  <subform name="root" mergeMode="matchTemplate" layout="tb">
    <pageSet>
      <pageArea name="first">
        <contentArea x="0pt" y="0pt" w="400pt" h="500pt"/>
        <medium stock="default" short="400pt" long="500pt"/>
      </pageArea>
      <pageArea name="second">
        <contentArea x="0pt" y="0pt" w="300pt" h="200pt"/>
        <medium stock="default" short="300pt" long="200pt"/>
      </pageArea>
    </pageSet>
    <subform name="form" layout="tb" w="300pt">
      <draw name="title" w="200pt" h="20pt">
        <font typeface="Myriad Pro" size="12pt"/>
        <value><text>Hello XFA</text></value>
      </draw>
      <field name="surname" w="200pt" h="20pt">
        <font typeface="Myriad Pro" size="10pt"/>
        <ui><textEdit/></ui>
      </field>
    </subform>
    <subform name="other" layout="tb" w="200pt">
      <breakBefore targetType="pageArea" target="second"/>
      <draw name="bye" w="100pt" h="20pt">
        <font typeface="Arial" size="10pt"/>
        <value><text>Bye</text></value>
      </draw>
    </subform>
  </subform>
</template>''';

const _datasets = '''
<xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
  <xfa:data>
    <root><form><surname>Doe</surname></form></root>
  </xfa:data>
</xfa:datasets>''';

/// Builds a pure XFA document: `/NeedsRendering true`, no AcroForm fields
/// (except, optionally, an invisible document signature) and the XFA packets
/// stored either as an array of streams or as a single XDP stream.
Uint8List _xfaPdf({
  bool singleStream = false,
  bool withFonts = true,
  bool withSignature = false,
  bool needsRendering = true,
}) {
  final output = StringBuffer('%PDF-1.7\n');
  final offsets = <int, int>{};
  var length = output.length;

  void object(int number, String body) {
    offsets[number] = length;
    final value = '$number 0 obj\n$body\nendobj\n';
    output.write(value);
    length += latin1.encode(value).length;
  }

  String stream(String data) =>
      '<< /Length ${latin1.encode(data).length} >>\nstream\n$data\nendstream';

  final xfa = singleStream
      ? '5 0 R'
      : '[ (xdp:xdp) 5 0 R (template) 6 0 R (datasets) 7 0 R '
          '(</xdp:xdp>) 8 0 R ]';
  final dr = withFonts ? '/DR << /Font << /MyriadPro 9 0 R >> >>' : '';
  final fields = withSignature ? '/Fields [11 0 R] /SigFlags 3' : '';
  object(
    1,
    '<< /Type /Catalog /Pages 2 0 R '
    '/NeedsRendering $needsRendering '
    '/AcroForm << /XFA $xfa $dr $fields >> >>',
  );
  object(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  object(
    3,
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
    '/Resources << >> /Contents 4 0 R >>',
  );
  object(4, stream(''));
  if (singleStream) {
    object(5, stream('$_xdpOpen$_template$_datasets$_xdpClose'));
  } else {
    object(5, stream(_xdpOpen));
    object(6, stream(_template));
    object(7, stream(_datasets));
    object(8, stream(_xdpClose));
  }
  object(
    9,
    '<< /Type /Font /Subtype /TrueType /BaseFont /MyriadPro-Regular '
    '/Encoding /WinAnsiEncoding /FontDescriptor 10 0 R >>',
  );
  object(
    10,
    '<< /Type /FontDescriptor /FontName /MyriadPro-Regular '
    '/FontFamily (Myriad Pro) /FontWeight 400 /ItalicAngle 0 /Flags 32 '
    '/Ascent 952 /Descent -268 /CapHeight 674 /StemV 88 '
    '/FontBBox [-157 -250 1126 952] >>',
  );
  object(
    11,
    '<< /FT /Sig /T (signature) /Rect [0 0 0 0] >>',
  );
  final size = 12;
  final xrefOffset = length;
  output
    ..write('xref\n0 $size\n')
    ..write('0000000000 65535 f \n');
  for (var i = 1; i < size; i++) {
    final offset = offsets[i];
    output.write(
      offset == null
          ? '0000000000 65535 f \n'
          : '${offset.toString().padLeft(10, '0')} 00000 n \n',
    );
  }
  output.write(
    'trailer\n<< /Size $size /Root 1 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );
  return Uint8List.fromList(latin1.encode(output.toString()));
}

Future<Uint8List> _fetchBinaryData(String kind, String filename) async {
  if (kind != 'standardFontDataUrl') {
    throw StateError('Unexpected binary data: $kind');
  }
  return File('$_standardFontsDir$filename').readAsBytes();
}

Future<PDFDocumentProxy> _open(Uint8List data, {bool enableXfa = true}) =>
    getDocument(
      DocumentInitParameters(
        data: data,
        enableXfa: enableXfa,
        fetchBinaryData: _fetchBinaryData,
      ),
    ).promise;

Map<String, Object?> _attributes(Object? node) =>
    (node! as Map<String, Object?>)['attributes']! as Map<String, Object?>;

Map<String, Object?> _style(Object? node) =>
    _attributes(node)['style']! as Map<String, Object?>;

/// Depth-first search of the first node matching [test].
Map<String, Object?>? _find(
  Object? node,
  bool Function(Map<String, Object?> node) test,
) {
  if (node is! Map<String, Object?>) {
    return null;
  }
  if (test(node)) {
    return node;
  }
  final children = node['children'];
  if (children is List) {
    for (final child in children) {
      final found = _find(child, test);
      if (found != null) {
        return found;
      }
    }
  }
  return null;
}

/// The style of the nearest ancestor of the [text] node defining the font.
Map<String, Object?>? _fontStyle(Object? root, String text) {
  Map<String, Object?>? search(Object? node, Map<String, Object?>? style) {
    if (node is! Map<String, Object?>) {
      return null;
    }
    final nodeStyle = (node['attributes'] as Map?)?['style'];
    if (nodeStyle is Map<String, Object?> &&
        nodeStyle.containsKey('fontSize')) {
      style = nodeStyle;
    }
    if (node['value'] == text) {
      return style;
    }
    for (final child in (node['children'] as List?) ?? const <Object?>[]) {
      final found = search(child, style);
      if (found != null) {
        return found;
      }
    }
    return null;
  }

  return search(root, null);
}

class _CoreManager extends LocalPdfManager {
  _CoreManager(Uint8List data, {required super.enableXfa})
      : super(source: data, docId: 'xfa_test');
}

Future<PDFDocument> _coreDocument(
  Uint8List data, {
  bool enableXfa = true,
}) async {
  final manager = _CoreManager(data, enableXfa: enableXfa);
  final document = PDFDocument(manager, manager.stream);
  manager.pdfDocument = document;
  document.checkHeader();
  document.parseStartXRef();
  document.parse();
  await document.checkFirstPage();
  await document.checkLastPage();
  return document;
}

void main() {
  group('PDFDocument XFA', () {
    test('exposes the XFA packets', () async {
      final document = await _coreDocument(_xfaPdf());
      expect(document.formInfo['hasXfa'], isTrue);
      expect(document.formInfo['hasAcroForm'], isFalse);

      final data = document.xfaData!;
      expect(data.keys, ['xdp:xdp', 'template', 'datasets', '/xdp:xdp']);
      expect(data['template'], contains('<subform name="root"'));
      expect(data['/xdp:xdp'], _xdpClose);

      final datasets = document.xfaDatasets!;
      expect(datasets.getValue('root.form.surname'), 'Doe');
    });

    test('creates a factory for pure XFA documents only', () async {
      final xfa = await _coreDocument(_xfaPdf());
      expect(xfa.xfaFactory, isNotNull);
      expect(identical(xfa.xfaFactory, xfa.xfaFactory), isTrue);
      expect(xfa.isPureXfa, isTrue);
      expect(await xfa.numPages, 2);

      final disabled = await _coreDocument(_xfaPdf(), enableXfa: false);
      expect(disabled.xfaFactory, isNull);
      expect(disabled.isPureXfa, isFalse);
      expect(await disabled.numPages, 1);
      expect(await disabled.htmlForXfa, isNull);

      final noRendering = await _coreDocument(_xfaPdf(needsRendering: false));
      expect(noRendering.isPureXfa, isFalse);
    });

    test('ignores the invisible document signatures', () async {
      final document = await _coreDocument(_xfaPdf(withSignature: true));
      expect(document.formInfo['hasFields'], isTrue);
      expect(document.formInfo['hasSignatures'], isTrue);
      expect(document.formInfo['hasAcroForm'], isFalse);
      expect(document.isPureXfa, isTrue);
    });

    test('supports a single XDP stream', () async {
      final document = await _coreDocument(_xfaPdf(singleStream: true));
      expect(document.xfaData!.keys, ['xdp:xdp']);
      expect(document.isPureXfa, isTrue);
      expect(await document.numPages, 2);
    });

    test('creates the pages from the XFA layout', () async {
      final document = await _coreDocument(_xfaPdf());
      expect(await document.numPages, 2);
      final page = await document.getPage(0);
      expect(page.xfaFactory, same(document.xfaFactory));
      expect(page.ref, isNull);
      expect(page.view, [0, 0, 400, 500]);
      expect((await document.getPage(1)).view, [0, 0, 300, 200]);
    });

    test('serializes the XFA data', () async {
      final document = await _coreDocument(_xfaPdf());
      final html = await document.htmlForXfa;
      final input = _find(html, (node) => node['name'] == 'input')!;
      final dataId = _attributes(input)['dataId']! as String;

      final serialized = document.serializeXfaData({
        dataId: {'value': 'Smith'},
      })!;
      expect(serialized, contains('<surname>Smith</surname>'));
    });
  });

  group('Truncated XML', () {
    test('does not throw a RangeError', () {
      for (final xml in [
        '<a><b',
        '<a><',
        '<a><?xml',
        '<a><?xml ?',
        '<a><!-',
        '<a><![CDA',
        '<a><b c="d"',
        '<a><b/',
      ]) {
        expect(
          () => SimpleXMLParser(hasAttributes: true).parseFromString(xml),
          returnsNormally,
          reason: xml,
        );
      }
      final factory = XFAFactory({
        'xdp:xdp': '$_xdpOpen<template xmlns="http://www.xfa.org/schema/'
            'xfa-template/3.3"><subform',
      });
      expect(factory.isValid(), isFalse);
    });
  });

  group('XFA through the display API', () {
    test('loads a pure XFA document', () async {
      final document = await _open(_xfaPdf());
      addTearDown(document.destroy);

      expect(document.isPureXfa, isTrue);
      expect(document.numPages, 2);

      final html = document.allXfaHtml!;
      expect(html['name'], 'div');
      final pages = html['children']! as List<Object?>;
      expect(pages, hasLength(2));
      expect(_style(pages[0])['width'], '400px');
      expect(_style(pages[0])['height'], '500px');

      final page = await document.getPage(1);
      expect(page.isPureXfa, isTrue);
      expect(page.view, [0, 0, 400, 500]);
      expect(await page.getXfa(), same(pages[0]));
      expect(await (await document.getPage(2)).getXfa(), same(pages[1]));

      // The text content of the XFA pages comes from the HTML tree.
      final text = await page.getTextContent();
      final strings = [
        for (final item in text['items'] as List) (item as Map)['str'],
      ];
      expect(strings, contains('Hello XFA'));

      // The datasets are bound to the form fields.
      final input = _find(pages[0], (node) => node['name'] == 'input')!;
      expect(_attributes(input)['value'], 'Doe');
    });

    test('loads the XFA fonts', () async {
      final document = await _open(_xfaPdf());
      addTearDown(document.destroy);

      final title = _fontStyle(document.allXfaHtml, 'Hello XFA')!;
      // The font of the AcroForm resources (substituted by a standard font).
      expect(title['fontFamily'], '"Myriad Pro-PdfJS-XFA"');
      expect(title['lineHeight'], 1.2);

      // Arial isn't in the resources: it's loaded from the standard fonts.
      final bye = _fontStyle(document.allXfaHtml, 'Bye')!;
      expect(bye['fontFamily'], '"Arial-PdfJS-XFA"');
    });

    test('renders the XFA without the AcroForm fonts', () async {
      final document = await _open(_xfaPdf(withFonts: false));
      addTearDown(document.destroy);
      expect(document.isPureXfa, isTrue);
      final title = _fontStyle(document.allXfaHtml, 'Hello XFA')!;
      // Without any font, the default one is used.
      expect(title.containsKey('fontFamily'), isFalse);
      expect(title['fontSize'], '11.88px');
    });

    test('is disabled without enableXfa', () async {
      final document = await _open(_xfaPdf(), enableXfa: false);
      addTearDown(document.destroy);
      expect(document.isPureXfa, isFalse);
      expect(document.allXfaHtml, isNull);
      expect(document.numPages, 1);
      final page = await document.getPage(1);
      expect(page.isPureXfa, isFalse);
      expect(await page.getXfa(), isNull);
      expect(page.view, [0, 0, 612, 792]);
    });

    test(
      'loads xfa_filled_imm1344e.pdf',
      () async {
        final document = await _open(File(_xfaPdfPath).readAsBytesSync());
        addTearDown(document.destroy);
        expect(document.isPureXfa, isTrue);
        expect(document.numPages, greaterThanOrEqualTo(2));
        final pages = document.allXfaHtml!['children']! as List<Object?>;
        expect(pages, hasLength(document.numPages));
        final page = await document.getPage(1);
        final xfa = (await page.getXfa())!;
        final style = _style(xfa);
        expect(page.view, [
          0,
          0,
          int.parse((style['width']! as String).replaceAll('px', '')),
          int.parse((style['height']! as String).replaceAll('px', '')),
        ]);
        expect(_find(xfa, (node) => node['name'] == 'input'), isNotNull);
      },
      skip: File(_xfaPdfPath).existsSync() ? false : 'Missing $_xfaPdfPath',
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
