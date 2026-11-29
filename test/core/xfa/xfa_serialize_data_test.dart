// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'package:dart_pdfjs/src/core/xfa/data.dart';
import 'package:dart_pdfjs/src/core/xfa/parser.dart';
import 'package:dart_pdfjs/src/core/xfa/som.dart';
import 'package:dart_pdfjs/src/core/xfa/xfa_object.dart';
import 'package:test/test.dart';

void main() {
  group('Data serializer', () {
    test('should serialize data with an annotationStorage', () {
      const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <foo>bar</foo>
    <xfa:data>
      <Receipt>
        <Page>1</Page>
        <Detail PartNo="GS001">
          <Description>Giant Slingshot</Description>
          <Units>1</Units>
          <Unit_Price>250.00</Unit_Price>
          <Total_Price>250.00</Total_Price>
          <àé></àé>
        </Detail>
        <Page>2</Page>
        <Detail PartNo="RRB-LB">
          <Description>Road Runner Bait, large bag</Description>
          <Units>5</Units>
          <Unit_Price>12.00</Unit_Price>
          <Total_Price>60.00</Total_Price>
        </Detail>
        <Sub_Total>310.00</Sub_Total>
        <Tax>24.80</Tax>
        <Total_Price>334.80</Total_Price>
      </Receipt>
    </xfa:data>
    <bar>foo</bar>
  </xfa:datasets>
</xdp:xdp>
    ''';
      final root = XFAParser().parse(xml)!;
      final data = (root['datasets']! as XFAObject)['data']! as XFAObject;
      final dataHandler = DataHandler(root, data);

      final storage = <String, Object?>{};
      for (final (path, value) in [
        ('Receipt.Detail[0].Units', '12&3'),
        ('Receipt.Detail[0].Unit_Price', '456>'),
        ('Receipt.Detail[0].Total_Price', '789'),
        ('Receipt.Detail[0].àé', '1011'),
        ('Receipt.Detail[1].PartNo', 'foo-bar😀'),
        ('Receipt.Detail[1].Description', 'hello world'),
      ]) {
        storage[searchNode(root, data, path)![0].$uid] = {'value': value};
      }

      final serialized = dataHandler.serialize(storage);
      const expected =
          '<xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/"><foo>bar</foo><bar>foo</bar><xfa:data><Receipt><Page>1</Page><Detail PartNo="GS001"><Description>Giant Slingshot</Description><Units>12&amp;3</Units><Unit_Price>456&gt;</Unit_Price><Total_Price>789</Total_Price><\xC3\xA0\xC3\xA9>1011</\xC3\xA0\xC3\xA9></Detail><Page>2</Page><Detail PartNo="foo-bar&#x1F600;"><Description>hello world</Description><Units>5</Units><Unit_Price>12.00</Unit_Price><Total_Price>60.00</Total_Price></Detail><Sub_Total>310.00</Sub_Total><Tax>24.80</Tax><Total_Price>334.80</Total_Price></Receipt></xfa:data></xfa:datasets>';

      expect(serialized, expected);
    });
  });
}
