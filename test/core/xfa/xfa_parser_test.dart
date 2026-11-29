// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'package:dart_pdfjs/src/core/xfa/bind.dart';
import 'package:dart_pdfjs/src/core/xfa/parser.dart';
import 'package:dart_pdfjs/src/core/xfa/som.dart';
import 'package:dart_pdfjs/src/core/xfa/xfa_object.dart';
import 'package:test/test.dart';

XFAObject _parse(String xml) => XFAParser().parse(xml)!;

/// `obj.a.b.c` on a dumped object.
Object? _get(Object? obj, List<Object> path) {
  var current = obj;
  for (final key in path) {
    if (current is Map) {
      current = current[key];
    } else if (current is List && key is int) {
      current = current[key];
    } else {
      return null;
    }
  }
  return current;
}

XFAObject _child(XFAObject node, String name) => node[name]! as XFAObject;

String _text(List<XFANode>? nodes, [int index = 0]) => nodes![index].$text();

void main() {
  group('XFAParser', () {
    group('Parse XFA', () {
      test('should parse a xfa document and create an object to represent it',
          () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/" uuid="1234" invalid="foo">
  <config xmlns="http://www.xfa.org/schema/xci/3.1/">
    <present>
      <pdf name="hello">
        <adobeExtensionLevel>
          7
        </adobeExtensionLevel>
      </pdf>
      <invalid><a>foobar</a></invalid>
    </present>
    <acrobat>
      <submitUrl>http://a.b.c</submitUrl>
      <acrobat7>
        <dynamicRender>
          forbidden
        </dynamicRender>
      </acrobat7>
      <autoSave>enabled</autoSave>
      <submitUrl>
                 http://d.e.f
      </submitUrl>
      <submitUrl>http://g.h.i</submitUrl>
      <validate>foobar</validate>
    </acrobat>
  </config>
  <template baseProfile="full" xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <extras>
      <float>1.23</float>
      <boolean>1</boolean>
      <integer>314</integer>
      <float>2.71</float>
    </extras>
    <subform>
      <proto>
        <area x="hello" y="-3.14in" relevant="-foo +bar" />
        <color value="111, 222, 123" />
        <color value="111, abc, 123" />
        <medium imagingBBox="1,2in,3.4cm,5.67px" />
        <medium imagingBBox="1,2in,-3cm,4px" />
      </proto>
    </subform>
  </template>
</xdp:xdp>
      ''';
        const attributes = {
          'id': '',
          'name': '',
          'use': '',
          'usehref': '',
        };
        const mediumAttributes = {
          'id': '',
          'long': 0,
          'orientation': 'portrait',
          'short': 0,
          'stock': '',
          'trayIn': 'auto',
          'trayOut': 'auto',
          'use': '',
          'usehref': '',
        };
        const colorAttributes = {
          'cSpace': 'SRGB',
          'id': '',
          'use': '',
          'usehref': '',
        };
        final root = _parse(xml);
        final expected = {
          'uuid': '1234',
          'timeStamp': '',
          'template': {
            'baseProfile': 'full',
            'extras': {
              ...attributes,
              'float': [
                {...attributes, r'$content': 1.23},
                {...attributes, r'$content': 2.71},
              ],
              'boolean': {...attributes, r'$content': 1},
              'integer': {...attributes, r'$content': 314},
            },
            'subform': {
              'access': 'open',
              'allowMacro': 0,
              'anchorType': 'topLeft',
              'colSpan': 1,
              'columnWidths': [0],
              'h': '',
              'hAlign': 'left',
              'id': '',
              'layout': 'position',
              'locale': '',
              'maxH': 0,
              'maxW': 0,
              'mergeMode': 'consumeData',
              'minH': 0,
              'minW': 0,
              'name': '',
              'presence': 'visible',
              'relevant': <Object>[],
              'restoreState': 'manual',
              'scope': 'name',
              'use': '',
              'usehref': '',
              'w': '',
              'x': 0,
              'y': 0,
              'proto': {
                'area': {
                  ...attributes,
                  'colSpan': 1,
                  'x': 0,
                  'y': closeTo(-226.08, 1e-10),
                  'relevant': [
                    (excluded: true, viewname: 'foo'),
                    (excluded: false, viewname: 'bar'),
                  ],
                },
                'color': [
                  {
                    ...colorAttributes,
                    'value': (r: 111, g: 222, b: 123),
                  },
                  {
                    ...colorAttributes,
                    'value': (r: 111, g: 0, b: 123),
                  },
                ],
                'medium': [
                  {
                    ...mediumAttributes,
                    'imagingBBox': (
                      x: 1,
                      y: 144,
                      width: 96.3779527559055,
                      height: 5.67,
                    ),
                  },
                  {
                    ...mediumAttributes,
                    'imagingBBox': (
                      x: -1,
                      y: -1,
                      width: -1,
                      height: -1,
                    ),
                  },
                ],
              },
            },
          },
          'config': {
            'acrobat': {
              'acrobat7': {
                'dynamicRender': {
                  r'$content': 'forbidden',
                },
              },
              'autoSave': {
                r'$content': 'enabled',
              },
              'validate': {
                r'$content': 'preSubmit',
              },
              'submitUrl': [
                {
                  r'$content': 'http://a.b.c',
                },
                {
                  r'$content': 'http://d.e.f',
                },
                {
                  r'$content': 'http://g.h.i',
                },
              ],
            },
            'present': {
              'pdf': {
                'name': 'hello',
                'adobeExtensionLevel': {
                  r'$content': 7,
                },
              },
            },
          },
        };
        expect(root.$dump(), equals(expected));
      });

      test('should parse a xfa document and check namespaces', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <config xmlns:foo="http:/www.foo.com" xmlns="http://www.xfa.org/schema/xci/3.1/">
    <present xmlns="http://www.mozilla.org">
      <pdf name="hello">
        <adobeExtensionLevel>
          7
        </adobeExtensionLevel>
      </pdf>
    </present>
    <acrobat>
      <foo:submitUrl>http://a.b.c</foo:submitUrl>
      <submitUrl>http://c.b.a</submitUrl>
    </acrobat>
  </config>
  <template baseProfile="full" xmlns="http://www.allizom.org">
    <extras>
      <float>1.23</float>
    </extras>
  </template>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final expected = {
          'uuid': '',
          'timeStamp': '',
          'config': {
            'acrobat': {
              'submitUrl': {r'$content': 'http://c.b.a'},
            },
          },
        };
        expect(root.$dump(), equals(expected));
      });

      test('should parse a xfa document and parse CDATA when needed', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform>
      <field>
        <extras>
          <exData contentType="text/html" name="foo">
            <![CDATA[<body xmlns="http://www.w3.org/1999/xhtml">
              <span>hello</span></body>]]>
          </exData>
        </extra>
      </field>
    </subform>
  </template>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final exdata = searchNode(root, root, 'foo')![0] as XFAObject;
        final body = (exdata.$dump()[r'$content']! as XFAObject).$dump();
        final expected = {
          r'$name': 'body',
          'attributes': <String, Object?>{},
          'children': [
            {
              r'$content': 'hello',
              r'$name': 'span',
              'attributes': <String, Object?>{},
              'children': <Object>[],
            },
          ],
        };

        expect(body, equals(expected));
      });

      void checkPrototypedFonts(Map<String, Object?> root) {
        var font = _get(root, ['template', 'subform', 'field', 0, 'font']);
        expect(_get(font, ['typeface']), 'Foo');
        expect(_get(font, ['overline']), 0);
        expect(_get(font, ['size']), 123);
        expect(_get(font, ['weight']), 'bold');
        expect(_get(font, ['posture']), 'italic');
        expect(
          _get(font, ['fill', 'color', 'value']),
          (r: 1, g: 2, b: 3),
        );
        expect(_get(font, ['extras']), isNull);

        font = _get(root, ['template', 'subform', 'field', 1, 'font']);
        expect(_get(font, ['typeface']), 'Foo');
        expect(_get(font, ['overline']), 0);
        expect(_get(font, ['size']), 456);
        expect(_get(font, ['weight']), 'bold');
        expect(_get(font, ['posture']), 'normal');
        expect(
          _get(font, ['fill', 'color', 'value']),
          (r: 4, g: 5, b: 6),
        );
        expect(_get(font, ['extras', 'id']), 'id2');
      }

      test('should parse a xfa document and apply some prototypes', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform>
      <proto>
        <font id="id1" typeface="Foo" size="123pt" weight="bold" posture="italic">
          <fill>
            <color value="1,2,3"/>
          </fill>
        </font>
      </proto>
      <field>
        <font use="#id1"/>
      </field>
      <field>
        <font use="#id1" size="456pt" weight="bold" posture="normal">
          <fill>
            <color value="4,5,6"/>
          </fill>
          <extras id="id2"/>
        </font>
      </field>
    </subform>
  </template>
</xdp:xdp>
      ''';
        checkPrototypedFonts(_parse(xml).$dump());
      });

      test(
          'should parse a xfa document and apply some prototypes through '
          'usehref', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform>
      <proto>
        <draw name="foo">
          <font typeface="Foo" size="123pt" weight="bold" posture="italic">
            <fill>
              <color value="1,2,3"/>
            </fill>
          </font>
        </draw>
      </proto>
      <field>
        <font usehref=".#som($template.#subform.foo.#font)"/>
      </field>
      <field>
        <font usehref=".#som($template.#subform.foo.#font)" size="456pt" weight="bold" posture="normal">
          <fill>
            <color value="4,5,6"/>
          </fill>
          <extras id="id2"/>
        </font>
      </field>
    </subform>
  </template>
</xdp:xdp>
      ''';
        checkPrototypedFonts(_parse(xml).$dump());
      });

      test('should parse a xfa document with xhtml', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <extras>
      <text>
        <body xmlns="http://www.w3.org/1999/xhtml">
          <p style="foo: bar; text-indent:0.5in; line-height:11px;bar:foo;tab-stop: left 0.5in">
            The first line of this paragraph is indented a half-inch.<br/>
            Successive lines are not indented.<br/>
            This is the last line of the paragraph.<br/>
          </p>
        </body>
      </text>
    </extras>
  </template>
</xdp:xdp>
      ''';
        final root = _parse(xml).$dump();
        final text = _get(root, ['template', 'extras', 'text', r'$content'])!
            as XFAObject;
        final p = text.$getChildren()[0];
        expect(
          p['style'],
          'text-indent:0.5in;line-height:11px;tab-stop:left 0.5in',
        );
        expect(
          p.$text(),
          [
            ' The first line of this paragraph is indented a half-inch.\n',
            ' Successive lines are not indented.\n',
            ' This is the last line of the paragraph.\n ',
          ].join(''),
        );
      });

      test('should parse a xfa document and apply some prototypes with cycle',
          () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform>
      <proto>
        <subform id="id1">
          <subform use="#id1"/>
        </subform>
      </proto>
    </subform>
    <subform use="#id1"/>
  </template>
</xdp:xdp>
      ''';
        final root = _parse(xml).$dump();
        final subform = _get(root, ['template', 'subform', 1]);

        expect(_get(subform, ['id']), 'id1');
        expect(_get(subform, ['subform', 'id']), 'id1');
      });

      test('should parse a xfa document and apply some nested prototypes', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform>
      <proto>
        <color id="RED" value="7, 8, 9"/>
        <font id="HELV" typeface="helvetica" size="31pt" weight="normal" posture="italic"> </font>
        <font id="HELV-RED" use="#HELV">
          <fill>
            <color use="#RED"/>
          </fill>
        </font>
      </proto>
      <field>
        <font use="#HELV-RED"/>
      </field>
    </subform>
  </template>
</xdp:xdp>
      ''';
        final root = _parse(xml).$dump();
        final font = _get(root, ['template', 'subform', 'field', 'font']);

        expect(_get(font, ['typeface']), 'helvetica');
        expect(_get(font, ['overline']), 0);
        expect(_get(font, ['size']), 31);
        expect(_get(font, ['weight']), 'normal');
        expect(_get(font, ['posture']), 'italic');
        expect(
          _get(font, ['fill', 'color', 'value']),
          (r: 7, g: 8, b: 9),
        );
      });

      test('should parse a xfa document and apply a prototype with content',
          () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform>
      <proto>
        <text id="TEXT">default TEXT</text>
      </proto>
      <field>
        <value>
          <text use="#TEXT"></text>
        </value>
      </field>
      <field>
        <value>
          <text use="#TEXT">Overriding text</text>
        </value>
      </field>
    </subform>
  </template>
</xdp:xdp>
      ''';
        final root = _parse(xml).$dump();
        var field = _get(root, ['template', 'subform', 'field', 0]);
        expect(_get(field, ['value', 'text', r'$content']), 'default TEXT');

        field = _get(root, ['template', 'subform', 'field', 1]);
        expect(_get(field, ['value', 'text', r'$content']), 'Overriding text');
      });
    });

    group('Search in XFA', () {
      test('should search some nodes in a template object', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
    <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
      <subform name="Receipt" id="l">
        <subform id="m">
          <field name="Description" id="a">  </field>
          <field name="Units" id="b">  </field>
          <field name="Unit_Price" id="c">  </field>
          <field name="Total_Price" id="d">  </field>
        </subform>
        <subform id="n">
          <field name="Description" id="e">  </field>
          <field name="Units" id="f">  </field>
          <field name="Unit_Price" id="g">  </field>
          <field name="Total_Price" id="h">  </field>
        </subform>
        <subform name="foo" id="o">
          <field name="Description" id="p">  </field>
          <field name="Units" id="q">  </field>
          <field name="Unit_Price" id="r">  </field>
          <field name="Total_Price" id="s">  </field>
        </subform>
        <field name="Sub_Total" id="i">  </field>
        <field name="Tax" id="j">  </field>
        <field name="Total_Price" id="k">  </field>
      </subform>
    </template>
</xdp:xdp>
        ''';
        final root = _parse(xml);

        var found = root.$getChildrenByName('subform', true);
        expect(found.map((x) => (x as XFAObject)['id']), ['l', 'm', 'n', 'o']);

        found = root.$getChildrenByName('Total_Price', true);
        expect(found.map((x) => (x as XFAObject)['id']), ['d', 'h', 's', 'k']);

        found = _child(root, 'template').$getChildrenByName('Receipt', false);
        final receipt = found[0] as XFAObject;

        found = receipt.$getChildrenByName('Total_Price', false);
        expect(found.map((x) => (x as XFAObject)['id']), ['d', 'h', 'k']);

        expect(receipt.$getChildrenByClass('name'), 'Receipt');
        final subforms =
            receipt.$getChildrenByClass('subform')! as XFAObjectArray;
        expect(subforms.children.map((x) => x['id']), ['m', 'n', 'o']);
      });

      test('should search some nodes in a template object using SOM', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
    <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
      <subform name="Receipt" id="l">
        <subform id="m">
          <field name="Description" id="a">  </field>
          <field name="Units" id="b">  </field>
          <field name="Unit_Price" id="c">  </field>
          <field name="Total_Price" id="d">  </field>
        </subform>
        <subform id="n">
          <field name="Description" id="e">  </field>
          <field name="Units" id="f">  </field>
          <field name="Unit_Price" id="g">  </field>
          <field name="Total_Price" id="h">  </field>
        </subform>
        <subform name="foo" id="o">
          <field name="Description" id="p">  </field>
          <field name="Units" id="q">  </field>
          <field name="Unit_Price" id="r">  </field>
          <field name="Total_Price" id="s">  </field>
        </subform>
        <field name="Sub_Total" id="i">  </field>
        <field name="Tax" id="j">  </field>
        <field name="Total_Price" id="k">  </field>
      </subform>
    </template>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        expect(
            _text(searchNode(root, null, r'$template..Description.id')), 'a');
        expect(
            _text(searchNode(root, null, r'$template..Description.id')), 'a');
        expect(
          _text(searchNode(root, null, r'$template..Description[0].id')),
          'a',
        );
        expect(
          _text(searchNode(root, null, r'$template..Description[1].id')),
          'e',
        );
        expect(
          _text(searchNode(root, null, r'$template..Description[2].id')),
          'p',
        );
        expect(_text(searchNode(root, null, r'$template.Receipt.id')), 'l');
        expect(
          _text(
            searchNode(root, null, r'$template.Receipt.Description[1].id'),
          ),
          'e',
        );
        expect(
          searchNode(root, null, r'$template.Receipt.Description[2]'),
          isNull,
        );
        expect(
          _text(
            searchNode(root, null, r'$template.Receipt.foo.Description.id'),
          ),
          'p',
        );
        expect(
          _text(searchNode(root, null, r'$template.#subform.Sub_Total.id')),
          'i',
        );
        expect(
          _text(searchNode(root, null, r'$template.#subform.Units.id')),
          'b',
        );
        expect(
          _text(
            searchNode(root, null, r'$template.#subform.Units.parent.id'),
          ),
          'm',
        );
      });

      test('should search some nodes in a datasets object', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <Receipt>
        <Page>1</Page>
        <Detail PartNo="GS001">
          <Description>Giant Slingshot</Description>
          <Units>1</Units>
          <Unit_Price>250.00</Unit_Price>
          <Total_Price>250.00</Total_Price>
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
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final data = _child(_child(root, 'datasets'), 'data');

        var found = data.$getChildrenByName('Description', true);
        expect(found.map((x) => x.$text()), [
          'Giant Slingshot',
          'Road Runner Bait, large bag',
        ]);

        found = data.$getChildrenByName('Total_Price', true);
        expect(found.map((x) => x.$text()), ['250.00', '60.00', '334.80']);
      });

      test('should search some nodes using SOM from a non-root node', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <Receipt>
        <Page>1</Page>
        <Detail PartNo="GS001">
          <Description>Giant Slingshot</Description>
          <Units>1</Units>
          <Unit_Price>250.00</Unit_Price>
          <Total_Price>250.00</Total_Price>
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
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final receipt =
            _child(_child(root, 'datasets'), 'data').$getChildren('Receipt')[0];
        expect(
          searchNode(root, receipt, 'Detail[*].Total_Price')!
              .map((x) => x.$text()),
          ['250.00', '60.00'],
        );

        final units = searchNode(root, receipt, 'Detail[1].Units')![0];
        expect(units.$text(), '5');

        final found = searchNode(root, units as XFAObject, 'Total_Price')![0];
        expect(found.$text(), '60.00');

        expect(searchNode(root, units, 'Total_Pric'), isNull);
      });

      test('should search some nodes in a datasets object using SOM', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <Receipt Detail="Acme">
        <Detail>foo</Detail>
        <Detail>bar</Detail>
     </Receipt>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        expect(_text(searchNode(root, null, r'$data.Receipt.Detail')), 'Acme');
        expect(
          _text(searchNode(root, null, r'$data.Receipt.Detail[0]')),
          'Acme',
        );
        expect(
          _text(searchNode(root, null, r'$data.Receipt.Detail[1]')),
          'foo',
        );
        expect(
          _text(searchNode(root, null, r'$data.Receipt.Detail[2]')),
          'bar',
        );
      });
    });

    group('Bind data into form', () {
      String? contentOf(XFAObject form, String expr) =>
          searchNode(form, form, expr)![0].$content as String?;

      List<String> textsOf(XFAObject form, String expr) =>
          searchNode(form, form, expr)!.map((x) => x.$text()).toList();

      test('should make a basic binding', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="A">
      <subform name="B">
        <field name="C">
        </field>
        <field name="D">
        </field>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <A>
        <C>xyz</C>
      </A>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();

        expect(contentOf(form, 'A.B.C.value.text'), 'xyz');
      });

      test('should make a basic binding and create a non-existing node', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="A" mergeMode="matchTemplate">
      <subform name="B">
        <field name="C">
        </field>
        <field name="D">
          <value>
            <text>foobar</text>
          </value>
        </field>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <A>
      </A>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final binder = Binder(root);
        final form = binder.bind();
        final data = binder.getData();

        expect(contentOf(form, 'A.B.D.value.text'), 'foobar');

        final expected = {
          r'$name': 'A',
          'attributes': <String, Object?>{},
          'children': [
            {
              r'$name': 'B',
              'attributes': <String, Object?>{},
              'children': [
                {
                  r'$name': 'C',
                  'attributes': <String, Object?>{},
                  'children': <Object>[],
                },
                {
                  r'$name': 'D',
                  'attributes': <String, Object?>{},
                  'children': <Object>[],
                },
              ],
            },
          ],
        };

        expect(
          (searchNode(data, data, 'A')![0] as XFAObject).$dump(),
          equals(expected),
        );
      });

      test(
          'should make a basic binding and create a non-existing node with '
          'namespaceId equal to -1', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="A">
      <subform name="B">
        <field name="C">
        </field>
        <field name="D">
          <value>
            <text>foobar</text>
          </value>
        </field>
      </subform>
    </subform>
  </template>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final binder = Binder(root);
        final form = binder.bind();
        final data = binder.getData();

        expect(contentOf(form, 'A.B.D.value.text'), 'foobar');

        // Created nodes mustn't belong to xfa:datasets namespace.
        final expected = {
          r'$name': 'A',
          r'$ns': -1,
          'attributes': <String, Object?>{},
          'children': [
            {
              r'$name': 'B',
              r'$ns': -1,
              'attributes': <String, Object?>{},
              'children': [
                {
                  r'$name': 'C',
                  r'$ns': -1,
                  'attributes': <String, Object?>{},
                  'children': <Object>[],
                },
                {
                  r'$name': 'D',
                  r'$ns': -1,
                  'attributes': <String, Object?>{},
                  'children': <Object>[],
                },
              ],
            },
          ],
        };

        expect(
          (searchNode(data, data, 'A')![0] as XFAObject).$dump(true),
          equals(expected),
        );
      });

      test('should make another basic binding', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="registration">
      <field name="first"> </field>
      <field name="last">  </field>
      <field name="apt">  </field>
      <field name="street">  </field>
      <field name="city">  </field>
      <field name="country">  </field>
      <field name="postalcode"/>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <registration>
        <first>Jack</first>
        <last>Spratt</last>
        <apt/>
        <street>99 Candlestick Lane</street>
        <city>London</city>
        <country>UK</country>
        <postalcode>SW1</postalcode>
      </registration>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();

        expect(contentOf(form, 'registration.first..text'), 'Jack');
        expect(contentOf(form, 'registration.last..text'), 'Spratt');
        // Upstream: `$dump().$content` is undefined for an empty content.
        expect(contentOf(form, 'registration.apt..text'), isEmpty);
        expect(
          contentOf(form, 'registration.street..text'),
          '99 Candlestick Lane',
        );
        expect(contentOf(form, 'registration.city..text'), 'London');
        expect(contentOf(form, 'registration.country..text'), 'UK');
        expect(contentOf(form, 'registration.postalcode..text'), 'SW1');
      });

      test('should make basic binding with extra subform', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="registration">
      <field name="first"> </field>
      <field name="last">  </field>
      <subform name="address">
        <field name="apt">  </field>
        <field name="street">  </field>
        <field name="city">  </field>
        <field name="country">  </field>
        <field name="postalcode">  </field>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <registration>
        <first>Jack</first>
        <last>Spratt</last>
        <apt/>
        <street>99 Candlestick Lane</street>
        <city>London</city>
        <country>UK</country>
        <postalcode>SW1</postalcode>
      </registration>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();

        expect(contentOf(form, 'registration..first..text'), 'Jack');
        expect(contentOf(form, 'registration..last..text'), 'Spratt');
        expect(contentOf(form, 'registration..apt..text'), isEmpty);
        expect(
          contentOf(form, 'registration..street..text'),
          '99 Candlestick Lane',
        );
        expect(contentOf(form, 'registration..city..text'), 'London');
        expect(contentOf(form, 'registration..country..text'), 'UK');
        expect(contentOf(form, 'registration..postalcode..text'), 'SW1');
      });

      test('should make basic binding with extra subform (consumeData)', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="registration" mergeMode="consumeData">
      <subform name="address">
        <field name="first"/>
        <field name="last"/>
        <field name="apt"/>
        <field name="street"/>
        <field name="city"/>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <registration>
        <first>Jack</first>
        <last>Spratt</last>
        <address>
          <apt>7</apt>
          <street>99 Candlestick Lane</street>
          <city>London</city>
        </address>
      </registration>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();

        expect(contentOf(form, 'registration..first..text'), 'Jack');
        expect(contentOf(form, 'registration..last..text'), 'Spratt');
        expect(contentOf(form, 'registration..apt..text'), '7');
        expect(
          contentOf(form, 'registration..street..text'),
          '99 Candlestick Lane',
        );
        expect(contentOf(form, 'registration..city..text'), 'London');
      });

      test('should make basic binding with same names in different parts', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="application" mergeMode="consumeData">
      <subform name="sponsor">
        <field name="lastname">  </field>
        <!-- sponsor's last name -->
      </subform>
      <field name="lastname">  </field>
      <!-- applicant's last name -->
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <application>
        <lastname>Abott</lastname>
        <sponsor>
          <lastname>Costello</lastname>
        </sponsor>
      </application>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();

        expect(
          contentOf(form, 'application.sponsor.lastname..text'),
          'Costello',
        );
        expect(contentOf(form, 'application.lastname..text'), 'Abott');
      });

      test('should make binding and create nodes in data', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <subform name="A">
        <field name="a"/>
        <field name="b"/>
        <subform name="B">
          <field name="c"/>
          <field name="d"/>
          <subform name="C">
            <field name="e"/>
            <field name="f"/>
          </subform>
        </subform>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <root>
        <A>
          <b>1</b>
        </A>
      </root>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final binder = Binder(root);
        final form = binder.bind();
        final data = binder.getData();

        String nameOf(String expr) =>
            (searchNode(data, data, expr)![0] as XFAObject).$dump()[r'$name']!
                as String;

        expect(contentOf(form, 'root..b..text'), '1');
        expect(nameOf('root.A.a'), 'a');
        expect(nameOf('root.A.B.c'), 'c');
        expect(nameOf('root.A.B.d'), 'd');
        expect(nameOf('root.A.B.C.e'), 'e');
        expect(nameOf('root.A.B.C.f'), 'f');
      });

      test('should make binding and set properties', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="Id">
      <field name="LastName">
        <setProperty ref="$data.Main.Style.NameFont" target="font.typeface"/>
        <setProperty ref="$data.Main.Style.NameSize" target="font.size"/>
        <setProperty ref="$data.Main.Help.LastName" target="assist.toolTip"/>
        <font></font>
        <assist>
          <toolTip>
          </toolTip>
        </assist>
      </field>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <Id>
        <LastName>foo</LastName>
      </Id>
      <Main>
        <Style>
          <NameFont>myfont</NameFont>
          <NameSize>123.4pt</NameSize>
        </Style>
        <Help>
          <LastName>Give the name!</LastName>
        </Help>
      </Main>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();

        expect(contentOf(form, 'Id.LastName..text'), 'foo');
        expect(textsOf(form, 'Id.LastName.font.typeface')[0], 'myfont');
        // Upstream `$text()` returns the raw (numeric) attribute value.
        expect(textsOf(form, 'Id.LastName.font.size')[0], '123.4');
        expect(contentOf(form, 'Id.LastName.assist.toolTip'), 'Give the name!');
      });

      test('should make binding and bind items', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="main">
      <field name="CardName">
        <bindItems ref="$data.main.ccs.cc[*]" labelRef="uiname" valueRef="token"/>
        <ui>
          <choiceList/>
        </ui>
      </field>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <main>
        <ccs>
          <cc uiname="Visa" token="VISA"/>
          <cc uiname="Mastercard" token="MC"/>
          <cc uiname="American Express" token="AMEX"/>
        </ccs>
        <CardName>MC</CardName>
      </main>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();
        expect(textsOf(form, 'subform.CardName.items[*].text[*]'), [
          'Visa',
          'Mastercard',
          'American Express',
          'VISA',
          'MC',
          'AMEX',
        ]);
      });

      test('should make binding and bind items with a ref', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="main">
      <field name="CardName">
        <bind match="dataRef" ref="$data.main.value"/>
        <bindItems ref="$data.main.ccs.cc[*]" labelRef="uiname" valueRef="token"/>
        <ui>
          <choiceList/>
        </ui>
      </field>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <main>
        <value>VISA</value>
        <ccs>
          <cc uiname="Visa" token="VISA"/>
          <cc uiname="Mastercard" token="MC"/>
          <cc uiname="American Express" token="AMEX"/>
        </ccs>
        <CardName>MC</CardName>
      </main>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();
        expect(textsOf(form, 'subform.CardName.value.text'), ['VISA']);
        expect(textsOf(form, 'subform.CardName.items[*].text[*]'), [
          'Visa',
          'Mastercard',
          'American Express',
          'VISA',
          'MC',
          'AMEX',
        ]);
      });

      test('should make binding with occurrences in consumeData mode', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="consumeData">
      <subform name="section" id="section1">
        <occur min="0" max="-1"/>
        <bind match="dataRef" ref="$.section[*]"/>
        <field name="line-item"/>
      </subform>
      <subform name="section" id="section2">
        <occur min="0" max="-1"/>
        <bind match="dataRef" ref="$.section[*]"/>
        <field name="line-item"/>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <root>
        <section>
          <line-item>item1</line-item>
        </section>
        <section>
          <line-item>item2</line-item>
        </section>
      </root>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();

        expect(
          textsOf(form, 'root.section[*].id'),
          ['section1', 'section1'],
        );

        expect(
          textsOf(form, 'root.section[*].line-item..text'),
          ['item1', 'item2'],
        );
      });

      test('should make binding with occurrences in matchTemplate mode', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <subform name="section" id="section1">
        <occur min="0" max="-1"/>
        <bind match="dataRef" ref="$.section[*]"/>
        <field name="line-item"/>
      </subform>
      <subform name="section" id="section2">
        <occur min="0" max="-1"/>
        <bind match="dataRef" ref="$.section[*]"/>
        <field name="line-item"/>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <root>
        <section>
          <line-item>item1</line-item>
        </section>
        <section>
          <line-item>item2</line-item>
        </section>
      </root>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();

        expect(
          textsOf(form, 'root.section[*].id'),
          ['section1', 'section1', 'section2', 'section2'],
        );

        expect(
          textsOf(form, 'root.section[*].line-item..text'),
          ['item1', 'item2', 'item1', 'item2'],
        );
      });

      test('should make binding and create nodes in data with some bind tag',
          () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="root" mergeMode="matchTemplate">
      <subform name="A">
        <occur max="-1"/>
        <bind ref="$.root.foo[*]" match="dataRef"/>
      </subform>
      <subform name="B">
        <occur max="2"/>
        <bind ref="$.root.bar[2]" match="dataRef"/>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <root>
      </root>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final binder = Binder(root);
        binder.bind();
        final data = binder.getData();

        Map<String, Object?> leaf(String name) => {
              r'$name': name,
              'children': <Object>[],
              'attributes': <String, Object?>{},
            };
        final expected = {
          r'$name': 'root',
          'children': [
            {
              r'$name': 'root',
              'children': [leaf('foo'), leaf('bar'), leaf('bar'), leaf('bar')],
              'attributes': <String, Object?>{},
            },
          ],
          'attributes': <String, Object?>{},
        };

        expect(
          (searchNode(data, data, 'root')![0] as XFAObject).$dump(),
          equals(expected),
        );
      });

      test('should make a binding with a bindItems', () {
        const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="A" mergeMode="matchTemplate">
      <subform name="B">
        <field name="C">
          <ui>
            <choicelist/>
          </ui>
          <bindItems ref="xfa.datasets.foo.bar[*]" labelRef="$" valueRef="oof"/>
        </field>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <foo>
      <bar oof="a">1</bar>
      <bar oof="b">2</bar>
      <bar oof="c">3</bar>
      <bar oof="d">4</bar>
      <bar oof="e">5</bar>
    </foo>
    <xfa:data>
      <A><B></B></A>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
      ''';
        final root = _parse(xml);
        final form = Binder(root).bind();

        expect(
          searchNode(form, form, 'A.B.C.items[0].text[*]')!
              .map((x) => (x as XFAObject).$dump()[r'$content']),
          ['1', '2', '3', '4', '5'],
        );
        expect(
          searchNode(form, form, 'A.B.C.items[1].text[*]')!
              .map((x) => (x as XFAObject).$dump()[r'$content']),
          ['a', 'b', 'c', 'd', 'e'],
        );
      });
    });

    test('should make a binding with a element in an area', () {
      const xml = r'''
<?xml version="1.0"?>
<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">
  <template xmlns="http://www.xfa.org/schema/xfa-template/3.3">
    <subform name="A" mergeMode="matchTemplate">
      <area>
        <field name="B"/>
      </area>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <A><B>foobar</B></A>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
    ''';
      final root = _parse(xml);
      final form = Binder(root).bind();

      expect(searchNode(form, form, 'A..B..text')![0].$content, 'foobar');
    });
  });
}
