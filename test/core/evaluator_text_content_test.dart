// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Focused tests for `PartialEvaluator.getTextContent`.

import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/evaluator.dart';
import 'package:dart_pdfjs/src/core/evaluator_normalize_unicode.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/stream.dart';
import 'package:test/test.dart';

import '../test_utils.dart';

Dict dict(Map<String, dynamic> values) {
  final result = Dict();
  for (final entry in values.entries) {
    result.set(entry.key, entry.value);
  }
  return result;
}

Dict helvetica({Dict? encoding}) => dict(<String, dynamic>{
      'Type': Name.get('Font'),
      'Subtype': Name.get('Type1'),
      'BaseFont': Name.get('Helvetica'),
      'FirstChar': 32,
      'LastChar': 126,
      'Widths': List<num>.filled(95, 500),
      if (encoding != null) 'Encoding': encoding,
    });

class RecordingSink {
  final List<Map<String, dynamic>> chunks = <Map<String, dynamic>>[];
  double desiredSize = 100;

  void enqueue(dynamic chunk, {double size = 1}) {
    chunks.add(Map<String, dynamic>.from(chunk as Map));
  }
}

PartialEvaluator evaluator() => PartialEvaluator(
      xref: XRefMock(),
      pageIndex: 0,
      idFactory: PageLocalIdFactory(0, Ref(12, 0), PDFGlobalIdFactory('d0')),
    );

Future<Map<String, dynamic>> textContent(
  String source, {
  Dict? resources,
  bool includeMarkedContent = false,
  bool disableNormalization = false,
  dynamic sink,
  List<num>? viewBox,
}) {
  return evaluator().getTextContent(
    stream: StringStream(source),
    resources: resources ??
        dict(<String, dynamic>{
          'Font': dict(<String, dynamic>{'F1': helvetica()}),
        }),
    includeMarkedContent: includeMarkedContent,
    disableNormalization: disableNormalization,
    sink: sink,
    viewBox: viewBox,
  );
}

List<Map<String, dynamic>> itemsOf(Map<String, dynamic> content) =>
    (content['items'] as List).cast<Map<String, dynamic>>();

void main() {
  group('normalizeUnicode', () {
    test('decomposes ligatures and compatibility spaces', () {
      expect(normalizeUnicode('ﬁle ﬀ'), 'file ff');
      expect(normalizeUnicode('a b c'), 'a b c');
      expect(normalizeUnicode('ﬅ'), 'ſt');
      expect(normalizeUnicode('plain'), 'plain');
    });
  });

  group('getTextContent', () {
    test('reports marked content when requested', () async {
      final result = await textContent(
        '/P <</MCID 2>> BDC BT /F1 10 Tf (a) Tj ET EMC '
        '/Artifact BMC EMC EMC',
        includeMarkedContent: true,
      );
      final items = itemsOf(result);
      expect(items[0], <String, dynamic>{
        'type': 'beginMarkedContentProps',
        'id': 'p12R_mc2',
        'tag': 'P',
      });
      expect(items[1]['str'], 'a');
      expect(items[2], <String, dynamic>{'type': 'endMarkedContent'});
      expect(items[3], <String, dynamic>{
        'type': 'beginMarkedContent',
        'tag': 'Artifact',
      });
      expect(items[4], <String, dynamic>{'type': 'endMarkedContent'});
      // The unbalanced EMC is ignored.
      expect(items, hasLength(5));
    });

    test('omits marked content by default', () async {
      final result = await textContent(
        '/P <</MCID 2>> BDC BT /F1 10 Tf (a) Tj ET EMC',
      );
      expect(itemsOf(result).single['str'], 'a');
    });

    test('extracts the text of Form XObjects in order', () async {
      final form = Stream(
        Uint8List.fromList('BT /F1 10 Tf 0 0 Td (form) Tj ET'.codeUnits),
      )..dict = dict(<String, dynamic>{
          'Subtype': Name.get('Form'),
          'Matrix': <dynamic>[1, 0, 0, 1, 0, 100],
        });
      final resources = dict(<String, dynamic>{
        'Font': dict(<String, dynamic>{'F1': helvetica()}),
        'XObject': dict(<String, dynamic>{'Fm': form}),
      });
      final result = await textContent(
        'BT /F1 10 Tf 0 300 Td (before) Tj ET /Fm Do '
        'BT /F1 10 Tf 0 0 Td (after) Tj ET',
        resources: resources,
      );
      final items = itemsOf(result);
      expect(
        items.where((item) => item['str'] != '').map((item) => item['str']),
        <String>['before', 'form', 'after'],
      );
      final formItem = items.firstWhere((item) => item['str'] == 'form');
      // The Form matrix is applied to the text position.
      expect(formItem['transform'][5], 100);
    });

    test('ignores image XObjects', () async {
      final image = Stream(Uint8List(3))
        ..dict = dict(<String, dynamic>{
          'Subtype': Name.get('Image'),
          'Width': 1,
          'Height': 1,
        });
      final resources = dict(<String, dynamic>{
        'Font': dict(<String, dynamic>{'F1': helvetica()}),
        'XObject': dict(<String, dynamic>{'Im': image}),
      });
      final result = await textContent(
        '/Im Do BT /F1 10 Tf (x) Tj ET /Im Do',
        resources: resources,
      );
      expect(itemsOf(result).single['str'], 'x');
    });

    test('uses the font of an ExtGState', () async {
      final fontRef = Ref(3, 0);
      final xref = XRefMock(<dynamic>[
        XRefMockEntry(ref: fontRef, data: helvetica()),
      ]);
      final resources = dict(<String, dynamic>{
        'ExtGState': dict(<String, dynamic>{
          'GS1': dict(<String, dynamic>{
            'Font': <dynamic>[fontRef, 20],
          }),
        }),
      });
      final result = await PartialEvaluator(
        xref: xref,
        pageIndex: 0,
      ).getTextContent(
        stream: StringStream('BT /GS1 gs (ab) Tj ET'),
        resources: resources,
      );
      final item = itemsOf(result).single;
      expect(item['str'], 'ab');
      expect(item['width'], closeTo(20, 1e-6));
      expect(item['height'], closeTo(20, 1e-6));
    });

    test('normalizes ligatures unless disabled', () async {
      final encoding = dict(<String, dynamic>{
        'Type': Name.get('Encoding'),
        'Differences': <dynamic>[65, Name.get('fi')],
      });
      final resources = dict(<String, dynamic>{
        'Font': dict(<String, dynamic>{'F1': helvetica(encoding: encoding)}),
      });
      final normalized = await textContent(
        'BT /F1 10 Tf (Ale) Tj ET',
        resources: resources,
      );
      expect(itemsOf(normalized).single['str'], 'file');
      final raw = await textContent(
        'BT /F1 10 Tf (Ale) Tj ET',
        resources: resources,
        disableNormalization: true,
      );
      expect(itemsOf(raw).single['str'], 'ﬁle');
    });

    test('skips glyphs outside of the view box', () async {
      final result = await textContent(
        'BT /F1 10 Tf 0 0 Td (in) Tj 1000 0 Td (out) Tj ET',
        viewBox: const <num>[0, 0, 500, 500],
      );
      expect(itemsOf(result).single['str'], 'in');
    });

    test('streams the chunks to a sink', () async {
      final sink = RecordingSink();
      final result = await textContent(
        'BT /F1 10 Tf (one) Tj 0 -20 Td (two) Tj ET',
        sink: sink,
      );
      expect(result['items'], isEmpty);
      final streamed = sink.chunks
          .expand((chunk) => (chunk['items'] as List).cast<Map>())
          .where((item) => item['str'] != '')
          .map((item) => item['str'])
          .toList();
      expect(streamed, <String>['one', 'two']);
      expect(sink.chunks.first['styles'], isNotEmpty);
    });

    test('handles rotated text', () async {
      final result = await textContent(
        'BT /F1 10 Tf 0 1 -1 0 100 100 Tm (ab) Tj ( cd) Tj ET',
      );
      final item = itemsOf(result).single;
      expect(item['str'], 'ab cd');
      expect(item['transform'], <double>[0, 10, -10, 0, 100, 100]);
    });

    test('extracts vertical text of an Identity-V font', () async {
      final descendant = dict(<String, dynamic>{
        'Type': Name.get('Font'),
        'Subtype': Name.get('CIDFontType2'),
        'BaseFont': Name.get('MSMincho'),
        'CIDSystemInfo': dict(<String, dynamic>{
          'Registry': 'Adobe',
          'Ordering': 'Identity',
          'Supplement': 0,
        }),
        'FontDescriptor': dict(<String, dynamic>{
          'Type': Name.get('FontDescriptor'),
          'FontName': Name.get('MSMincho'),
          'Flags': 4,
          'Ascent': 880,
          'Descent': -120,
        }),
        'DW': 1000,
      });
      final font = dict(<String, dynamic>{
        'Type': Name.get('Font'),
        'Subtype': Name.get('Type0'),
        'BaseFont': Name.get('MSMincho'),
        'Encoding': Name.get('Identity-V'),
        'DescendantFonts': <dynamic>[descendant],
      });
      final resources = dict(<String, dynamic>{
        'Font': dict(<String, dynamic>{'F1': font}),
      });
      final result = await textContent(
        'BT /F1 10 Tf 100 500 Td <00410042> Tj ET',
        resources: resources,
      );
      final item = itemsOf(result).single;
      expect(item['str'], 'AB');
      expect(item['height'], closeTo(20, 1e-6));
      final style =
          (result['styles'] as Map<String, dynamic>)[item['fontName']];
      expect(style['vertical'], isTrue);
    });

    test('reports a missing font', () async {
      expect(
        () => textContent('BT (x) Tj ET'),
        throwsA(isA<Exception>()
            .having((e) => '$e', 'message', contains('Missing setFont'))),
      );
    });
  });
}
