// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'package:dart_pdfjs/src/core/xfa/factory.dart';
import 'package:dart_pdfjs/src/core/xfa/xfa_object.dart';
import 'package:test/test.dart';

/// Upstream compares with `toEqual` which ignores `undefined` properties:
/// remove the `null` entries.
Map<String, Object?> _clean(Object? map) => {
      for (final MapEntry(:key, :value)
          in (map! as Map<String, Object?>).entries)
        if (value != null) key: value,
    };

XFAHtml _attributes(Object? node) =>
    (node! as XFAHtml)['attributes']! as XFAHtml;

XFAStyle _style(Object? node) => _attributes(node)['style']! as XFAStyle;

List<Object?> _childrenOf(Object? node) =>
    (node! as XFAHtml)['children']! as List<Object?>;

XFAHtml? _searchHtmlNode(
  Object? root,
  String name,
  Object? value, [
  bool byAttributes = false,
  List<int>? nth,
]) {
  nth ??= [0];
  if (root is! XFAHtml) {
    return null;
  }
  if ((!byAttributes && root[name] == value) ||
      (byAttributes && (root['attributes'] as XFAHtml?)?[name] == value)) {
    if (nth[0]-- == 0) {
      return root;
    }
  }
  final children = root['children'];
  if (children is! List<Object?>) {
    return null;
  }
  for (final child in children) {
    final node = _searchHtmlNode(child, name, value, byAttributes, nth);
    if (node != null) {
      return node;
    }
  }
  return null;
}

String _getXml(String href) => '''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="0pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
          <draw name="url" y="5.928mm" x="128.388mm" w="71.237mm" h="9.528mm">
            <value>
              <exData contentType="text/html">
                <body xmlns="http://www.w3.org/1999/xhtml">
                  <a href="$href">$href</a>
                </body>
              </exData>
            </value>
          </draw>
        </pageArea>
      </pageSet>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';

void main() {
  group('XFAFactory', () {
    group('toHTML', () {
      test('should convert some basic properties to CSS', () async {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="123pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
          <draw y="1pt" w="11pt" h="22pt" rotate="90" x="2pt">
            <assist><toolTip>A tooltip !!</toolTip></assist>
            <font size="7pt" typeface="FooBar" baselineShift="2pt">
              <fill>
                <color value="12,23,34"/>
                <solid/>
              </fill>
            </font>
            <value/>
            <margin topInset="1pt" bottomInset="2pt" leftInset="3pt" rightInset="4pt"/>
            <para spaceAbove="1pt" spaceBelow="2pt" textIndent="3pt" marginLeft="4pt" marginRight="5pt"/>
          </draw>
        </pageArea>
      </pageSet>
      <subform name="second">
        <breakBefore targetType="pageArea" startNew="1"/>
        <subform>
          <draw w="1pt" h="1pt"><value><text>foo</text></value></draw>
        </subform>
      </subform>
      <subform name="third">
        <breakBefore targetType="pageArea" startNew="1"/>
        <subform>
          <draw w="1pt" h="1pt"><value><text>bar</text></value></draw>
        </subform>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final factory = XFAFactory({'xdp:xdp': xml});
        factory.setFonts([]);

        expect(await factory.getNumPages(), 2);

        final pages = await factory.getPages();
        final page1 = _childrenOf(pages)[0];
        expect(_clean(_style(page1)), {
          'height': '789px',
          'width': '456px',
        });

        expect(_childrenOf(page1).length, 2);
        final container = _childrenOf(page1)[1];
        expect(_attributes(container)['class'], ['xfaContentarea']);
        expect(_clean(_style(container)), {
          'height': '789px',
          'width': '456px',
          'left': '123px',
          'top': '0px',
        });

        final wrapper = _childrenOf(page1)[0];
        final draw = _childrenOf(wrapper)[0];

        expect(_attributes(wrapper)['class'], ['xfaWrapper']);
        expect(_clean(_style(wrapper)), {
          'alignSelf': 'start',
          'height': '22px',
          'left': '2px',
          'position': 'absolute',
          'top': '1px',
          'transform': 'rotate(-90deg)',
          'transformOrigin': 'top left',
          'width': '11px',
        });

        expect(_attributes(draw)['class'], [
          'xfaDraw',
          'xfaFont',
          'xfaWrapped',
        ]);
        expect(_attributes(draw)['title'], 'A tooltip !!');
        expect(_clean(_style(draw)), {
          'color': '#0c1722',
          'fontFamily': '"FooBar"',
          'fontKerning': 'none',
          'letterSpacing': '0px',
          'fontStyle': 'normal',
          'fontWeight': 'normal',
          'fontSize': '6.93px',
          'padding': '1px 4px 2px 3px',
          'verticalAlign': '2px',
        });

        // draw element must be on each page.
        expect(
          _clean(_style(draw)),
          _clean(
            _style(
              _childrenOf(_childrenOf(_childrenOf(pages)[1])[0])[0],
            ),
          ),
        );
      });

      test('should have an alt attribute from toolTip', () async {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="0pt" w="456pt" h="789pt"/>
          <draw name="BA-Logo" y="5.928mm" x="128.388mm" w="71.237mm" h="9.528mm">
            <value>
              <image contentType="image/png">iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVQYV2NgYAAAAAMAAWgmWQ0AAAAASUVORK5CYII=</image>
            </value>
            <assist><toolTip>alt text</toolTip></assist>
          </draw>
        </pageArea>
      </pageSet>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final factory = XFAFactory({'xdp:xdp': xml});

        expect(await factory.getNumPages(), 1);

        final pages = await factory.getPages();
        final field = _searchHtmlNode(pages, 'name', 'img');

        expect(_attributes(field)['alt'], 'alt text');
      });

      test('should have a aria heading role and level', () async {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="0pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
          <draw name="BA-Logo" y="5.928mm" x="128.388mm" w="71.237mm" h="9.528mm">
            <value><text>foo</text></value>
            <assist role="H2"></assist>
          </draw>
        </pageArea>
      </pageSet>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final factory = XFAFactory({'xdp:xdp': xml});

        expect(await factory.getNumPages(), 1);

        final pages = await factory.getPages();
        final page1 = _childrenOf(pages)[0];
        final wrapper = _childrenOf(page1)[0];
        final draw = _childrenOf(wrapper)[0];

        expect(_attributes(draw)['role'], 'heading');
        expect(_attributes(draw)['aria-level'], '2');
      });

      test('should have aria table role', () async {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="0pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
          <font size="7pt" typeface="FooBar" baselineShift="2pt">
          </font>
        </pageArea>
      </pageSet>
      <subform name="table" mergeMode="matchTemplate" layout="table">
        <subform layout="row" name="row1">
          <assist role="TH"></assist>
          <draw name="header1" y="5.928mm" x="128.388mm" w="71.237mm" h="9.528mm">
            <value><text>Header Col 1</text></value>
          </draw>
          <draw name="header2" y="5.928mm" x="128.388mm" w="71.237mm" h="9.528mm">
            <value><text>Header Col 2</text></value>
          </draw>
        </subform>
        <subform layout="row" name="row2">
          <draw name="cell1" y="5.928mm" x="128.388mm" w="71.237mm" h="9.528mm">
            <value><text>Cell 1</text></value>
          </draw>
          <draw name="cell2" y="5.928mm" x="128.388mm" w="71.237mm" h="9.528mm">
            <value><text>Cell 2</text></value>
          </draw>
        </subform>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final factory = XFAFactory({'xdp:xdp': xml});
        factory.setFonts([]);

        expect(await factory.getNumPages(), 1);

        final pages = await factory.getPages();
        final table = _searchHtmlNode(pages, 'xfaName', 'table', true);
        expect(_attributes(table)['role'], 'table');
        final headerRow = _searchHtmlNode(pages, 'xfaName', 'row1', true);
        expect(_attributes(headerRow)['role'], 'row');
        final headerCell = _searchHtmlNode(pages, 'xfaName', 'header2', true);
        expect(_attributes(headerCell)['role'], 'columnheader');
        final row = _searchHtmlNode(pages, 'xfaName', 'row2', true);
        expect(_attributes(row)['role'], 'row');
        final cell = _searchHtmlNode(pages, 'xfaName', 'cell2', true);
        expect(_attributes(cell)['role'], 'cell');
      });

      test('should have a maxLength property', () async {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="0pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
          <field y="1pt" w="11pt" h="22pt" x="2pt">
            <ui>
              <textEdit multiLine="0"/>
            </ui>
            <value>
              <text maxChars="123"/>
            </value>
          </field>
        </pageArea>
      </pageSet>
      <subform name="first">
        <draw w="1pt" h="1pt"><value><text>foo</text></value></draw>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final factory = XFAFactory({'xdp:xdp': xml});

        expect(await factory.getNumPages(), 1);

        final pages = await factory.getPages();
        final field = _searchHtmlNode(pages, 'name', 'input');

        expect(_attributes(field)['maxLength'], 123);
      });

      test('should have an aria-label property from speak', () async {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="0pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
          <field y="1pt" w="11pt" h="22pt" x="2pt">
            <assist><speak>Screen Reader</speak></assist>
            <ui>
              <textEdit multiLine="0"/>
            </ui>
            <value>
              <text maxChars="123"/>
            </value>
          </field>
        </pageArea>
      </pageSet>
      <subform name="first">
        <draw w="1pt" h="1pt"><value><text>foo</text></value></draw>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final factory = XFAFactory({'xdp:xdp': xml});

        expect(await factory.getNumPages(), 1);

        final pages = await factory.getPages();
        final field = _searchHtmlNode(pages, 'name', 'input');

        expect(_attributes(field)['aria-label'], 'Screen Reader');
      });

      test('should have an aria-label property from toolTip', () async {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="0pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
          <field y="1pt" w="11pt" h="22pt" x="2pt">
            <assist><toolTip>Screen Reader</toolTip></assist>
            <ui>
              <textEdit multiLine="0"/>
            </ui>
            <value>
              <text maxChars="123"/>
            </value>
          </field>
        </pageArea>
      </pageSet>
      <subform name="first">
        <draw w="1pt" h="1pt"><value><text>foo</text></value></draw>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final factory = XFAFactory({'xdp:xdp': xml});

        expect(await factory.getNumPages(), 1);

        final pages = await factory.getPages();
        final field = _searchHtmlNode(pages, 'name', 'input');

        expect(_attributes(field)['aria-label'], 'Screen Reader');
      });

      test('should have an input or textarea', () async {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="123pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
          <field y="1pt" w="11pt" h="22pt" x="2pt">
            <ui>
              <textEdit/>
            </ui>
          </field>
          <field y="1pt" w="11pt" h="22pt" x="2pt">
            <ui>
              <textEdit multiLine="1"/>
            </ui>
          </field>
        </pageArea>
      </pageSet>
      <subform name="first">
        <draw w="1pt" h="1pt"><value><text>foo</text></value></draw>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final factory = XFAFactory({'xdp:xdp': xml});

        expect(await factory.getNumPages(), 1);

        final pages = await factory.getPages();
        final field1 = _searchHtmlNode(pages, 'name', 'input');
        expect(field1, isNotNull);

        final field2 = _searchHtmlNode(pages, 'name', 'textarea');
        expect(field2, isNotNull);
      });
    });

    test('should have an input or textarea', () async {
      const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="123pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
          <field y="1pt" w="11pt" h="22pt" x="2pt">
            <ui>
              <textEdit multiLine="1"/>
            </ui>
          </field>
        </pageArea>
      </pageSet>
      <subform name="first">
        <field y="1pt" w="11pt" h="22pt" x="2pt" name="hello">
          <ui>
            <textEdit/>
          </ui>
          <value>
            <integer/>
          </value>
        </field>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <toto>
        <first>
          <hello>123
          </hello>
        </first>
      </toto>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
    ''';
      final factory = XFAFactory({'xdp:xdp': xml});

      expect(await factory.getNumPages(), 1);

      final pages = await factory.getPages();
      final field1 = _searchHtmlNode(pages, 'name', 'input');
      expect(field1, isNotNull);
      expect(_attributes(field1)['value'], '123');
    });

    test('should parse URLs correctly', () async {
      Future<XFAHtml?> getLink(String href) async {
        final factory = XFAFactory({'xdp:xdp': _getXml(href)});
        expect(await factory.getNumPages(), 1);
        final pages = await factory.getPages();
        return _searchHtmlNode(pages, 'name', 'a');
      }

      // A valid, and complete, URL.
      var a = await getLink('https://www.example.com/');
      expect(a!['value'], 'https://www.example.com/');
      expect(_attributes(a)['href'], 'https://www.example.com/');

      // A valid, but incomplete, URL.
      a = await getLink('www.example.com/');
      expect(a!['value'], 'www.example.com/');
      expect(_attributes(a)['href'], 'http://www.example.com/');

      // A valid email-address.
      a = await getLink('mailto:test@example.com');
      expect(a!['value'], 'mailto:test@example.com');
      expect(_attributes(a)['href'], 'mailto:test@example.com');

      // Not a valid URL.
      a = await getLink('qwerty/');
      expect(a!['value'], 'qwerty/');
      expect(_attributes(a)['href'], '');
    });

    test('should replace button with an URL by a link', () async {
      const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="123pt" w="456pt" h="789pt"/>
          <medium stock="default" short="456pt" long="789pt"/>
        </pageArea>
      </pageSet>
      <subform name="first">
        <field y="1pt" w="11pt" h="22pt" x="2pt">
          <ui>
            <button/>
          </ui>
          <event activity="click" name="event__click">
            <script contentType="application/x-javascript">
              app.launchURL("https://github.com/mozilla/pdf.js", true);
            </script>
          </event>
        </field>
        <field y="1pt" w="11pt" h="22pt" x="2pt">
          <ui>
            <button/>
          </ui>
          <event activity="click" name="event__click">
            <script contentType="application/x-javascript">
              xfa.host.gotoURL("https://github.com/allizom/pdf.js");
            </script>
          </event>
        </field>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
    ''';
      final factory = XFAFactory({'xdp:xdp': xml});

      expect(await factory.getNumPages(), 1);

      final pages = await factory.getPages();
      var a = _searchHtmlNode(pages, 'name', 'a');
      expect(_attributes(a)['href'], 'https://github.com/mozilla/pdf.js');
      expect(_attributes(a)['newWindow'], true);

      a = _searchHtmlNode(pages, 'name', 'a', false, [1]);
      expect(_attributes(a)['href'], 'https://github.com/allizom/pdf.js');
      expect(_attributes(a)['newWindow'], false);
    });

    test('should take the absolute value of the font size', () async {
      const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <pageSet>
        <pageArea>
          <contentArea x="0pt" w="456pt" h="789pt"/>
          <draw y="1pt" w="11pt" h="22pt" x="2pt">
            <value>
              <text>
                <body xmlns="http://www.w3.org/1999/xhtml">
                  <p style="foo: bar; text-indent:0.5in; line-height:11px;font-size: -14.0pt; bar:foo;tab-stop: left 0.5in;">
                    The first line of this paragraph is indented a half-inch.<br/>
                    Successive lines are not indented.<br/>
                    This is the last line of the paragraph.<br/>
                  </p>
                </body>
              </text>
            </value>
          </draw>
        </pageArea>
      </pageSet>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
    ''';
      final factory = XFAFactory({'xdp:xdp': xml});

      expect(await factory.getNumPages(), 1);

      final pages = await factory.getPages();
      final p = _searchHtmlNode(pages, 'name', 'p');
      expect(_style(p)['fontSize'], '13.86px');
    });
  });
}
