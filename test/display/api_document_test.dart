import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:test/test.dart';

Uint8List _pdf(List<String> bodies, {String trailer = ''}) {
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
  output.write('trailer\n<< /Size ${bodies.length + 1} /Root 1 0 R $trailer >>'
      '\nstartxref\n$xrefOffset\n%%EOF\n');
  return Uint8List.fromList(latin1.encode(output.toString()));
}

/// Two pages with an outline, named destinations, page labels, optional
/// content, viewer preferences and an open action.
Uint8List _richPdf() => _pdf([
      // 1: catalog
      '<< /Type /Catalog /Pages 2 0 R /Outlines 5 0 R '
          '/Dests << /chapter [4 0 R /XYZ 0 100 null] >> '
          '/PageLabels << /Nums [0 << /S /r >> 1 << /S /D /P (A-) >>] >> '
          '/PageMode /UseOutlines /PageLayout /TwoColumnLeft '
          '/ViewerPreferences << /HideToolbar true /Direction /R2L >> '
          '/OpenAction [4 0 R /Fit] /MarkInfo << /Marked true >> '
          '/OCProperties << /OCGs [7 0 R 8 0 R] '
          '/D << /Name (Default) /ON [7 0 R] /OFF [8 0 R] /Order [7 0 R] '
          '/RBGroups [[7 0 R 8 0 R]] >> >> >>',
      // 2: pages
      '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
      // 3, 4: pages
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>',
      // 5: outline root, 6: item
      '<< /Type /Outlines /First 6 0 R /Last 6 0 R /Count 1 >>',
      '<< /Title (Chapter 1) /Parent 5 0 R /Dest /chapter >>',
      // 7, 8: optional content groups
      '<< /Type /OCG /Name (Layer A) /Intent /View '
          '/Usage << /Print << /PrintState /OFF >> >> >>',
      '<< /Type /OCG /Name (Layer B) >>',
    ]);

void main() {
  late PDFDocumentProxy document;

  setUp(() async {
    document = await getDocument(_richPdf()).promise;
  });

  tearDown(() => document.destroy());

  test('exposes the catalog navigation data', () async {
    final destinations = await document.getDestinations();
    expect(destinations.keys, ['chapter']);
    final dest = await document.getDestination('chapter');
    expect(dest, hasLength(5));
    expect(await document.getPageIndex(dest![0] as Object), 1);
    expect(await document.getDestination('missing'), isNull);

    expect(await document.getPageLabels(), ['i', 'A-1']);
    expect(await document.getPageMode(), 'UseOutlines');
    expect(await document.getPageLayout(), 'TwoColumnLeft');
    expect(await document.getViewerPreferences(),
        {'HideToolbar': true, 'Direction': 'R2L'});
    final openAction = await document.getOpenAction();
    expect((openAction!['dest'] as List).length, 2);
    expect(await document.getMarkInfo(),
        {'Marked': true, 'UserProperties': false, 'Suspects': false});

    final outline = await document.getOutline();
    expect(outline, hasLength(1));
    expect((outline!.single as Map)['title'], 'Chapter 1');
    expect((outline.single as Map)['dest'], 'chapter');
  });

  test('caches the answers like pdf.js', () async {
    expect(identical(document.getOutline(), document.getOutline()), isFalse);
    expect(await document.getOutline(), same(await document.getOutline()));
  });

  test('reads the optional content configuration', () async {
    final config = await document.getOptionalContentConfig();
    expect(config.name, 'Default');
    final groups = {for (final entry in config.entries) entry.key: entry.value};
    expect(groups, hasLength(2));
    final a = groups.entries.firstWhere((g) => g.value.name == 'Layer A');
    final b = groups.entries.firstWhere((g) => g.value.name == 'Layer B');
    expect(a.value.visible, isTrue);
    expect(b.value.visible, isFalse);
    // Radio-button groups: turning B on turns A off.
    config.setVisibility(b.key, true);
    expect(config.getGroup(a.key)?.visible, isFalse);
    expect(config.getGroup(b.key)?.visible, isTrue);
  });

  test('reads metadata, fields and scripts', () async {
    final metadata = await document.getMetadata();
    expect(metadata.info['PDFFormatVersion'], '1.7');
    expect(metadata.metadata, isNull);
    expect(metadata.hasStructTree, isFalse);
    expect(await document.getPermissions(), isNull);
    expect(await document.getAttachments(), isNull);
    expect(await document.getFieldObjects(), isNull);
    expect(await document.hasJSActions(), isFalse);
    expect(await document.getCalculationOrderIds(), isNull);
    expect((await document.getDownloadInfo()).length, _richPdf().length);

    final page = await document.getPage(2);
    expect(page.refStr, '4R');
    expect(await page.getJSActions(), isNull);
    expect(await page.getStructTree(), isNull);
  });

  test('reports the permissions of an encrypted document', () async {
    final file = File('test/assets/pdfs/pr6531_1.pdf');
    if (!file.existsSync()) {
      markTestSkipped('pdf.js test corpus not available.');
      return;
    }
    final encrypted = await getDocument(<String, dynamic>{
      'data': file.readAsBytesSync(),
      'password': 'asdfasdf',
    }).promise;
    final permissions = await encrypted.getPermissions();
    // /P -1028 is 0xFFFFFBFC: everything but assembling is allowed.
    expect(permissions, contains(PermissionFlag.print));
    expect(permissions, isNot(contains(PermissionFlag.assemble)));
    await encrypted.destroy();
  });
}
