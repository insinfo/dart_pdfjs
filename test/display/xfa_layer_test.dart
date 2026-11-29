// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:dart_pdfjs/src/core/xfa/factory.dart';
import 'package:dart_pdfjs/src/display/annotation_storage.dart';
import 'package:dart_pdfjs/src/display/display_utils.dart';
import 'package:dart_pdfjs/src/display/xfa_layer.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

class _LinkService implements XfaLayerLinkService {
  final List<(String, bool)> links = [];

  @override
  void addLinkAttributes(
    web.HTMLAnchorElement link,
    String url, {
    bool newWindow = false,
  }) {
    links.add((url, newWindow));
    link.href = url;
    link.target = newWindow ? '_blank' : '';
  }
}

const _xdp = '''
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
                  <a href="https://github.com/mozilla/pdf.js">pdf.js</a>
                </body>
              </exData>
            </value>
          </draw>
        </pageArea>
      </pageSet>
      <subform name="form" w="456pt" h="789pt" layout="tb">
        <draw name="title" w="200pt" h="20pt">
          <value><text>Hello XFA</text></value>
        </draw>
        <field name="surname" w="200pt" h="20pt">
          <ui><textEdit multiLine="0"/></ui>
        </field>
        <field name="comment" w="200pt" h="40pt">
          <ui><textEdit multiLine="1"/></ui>
        </field>
        <field name="agree" w="20pt" h="20pt">
          <ui><checkButton/></ui>
          <items><text>yes</text><text>no</text></items>
        </field>
        <field name="color" w="100pt" h="20pt">
          <ui><choiceList/></ui>
          <items><text>red</text><text>green</text><text>blue</text></items>
        </field>
        <field name="locked" w="100pt" h="20pt" access="nonInteractive">
          <ui><textEdit/></ui>
        </field>
      </subform>
    </subform>
  </template>
  <xfa:datasets xmlns:xfa="http://www.xfa.org/schema/xfa-data/1.0/">
    <xfa:data>
      <root><form><surname>Doe</surname><agree>no</agree></form></root>
    </xfa:data>
  </xfa:datasets>
</xdp:xdp>
''';

Future<Map<String, Object?>> _firstPage() async {
  final factory = XFAFactory({'xdp:xdp': _xdp});
  expect(factory.isValid(), isTrue);
  expect(await factory.getNumPages(), 1);
  final pages = (await factory.getPages())!;
  return (pages['children']! as List<Object?>)[0]! as Map<String, Object?>;
}

web.HTMLDivElement _div() {
  final div = web.document.createElement('div') as web.HTMLDivElement;
  web.document.body!.append(div);
  addTearDown(() => div.remove());
  return div;
}

T _query<T extends web.Element>(web.Element root, String selector) {
  final element = root.querySelector(selector);
  expect(element, isNotNull, reason: selector);
  return element! as T;
}

void _dispatch(web.Element element, String type) {
  element.dispatchEvent(web.Event(type));
}

void main() {
  group('XfaLayer.render', () {
    test('renders an XFA page', () async {
      final page = await _firstPage();
      final div = _div();
      final linkService = _LinkService();
      final viewport = PageViewport(
        viewBox: const [0, 0, 456, 789],
        scale: 1,
        rotation: 0,
        dontFlip: true,
      );

      final result = XfaLayer.render(
        XfaLayerParameters(
          viewport: viewport,
          div: div,
          xfaHtml: page,
          annotationStorage: AnnotationStorage(),
          linkService: linkService,
        ),
      );

      expect(div.getAttribute('class'), 'xfaLayer xfaFont');
      expect(div.style.transform, 'matrix(1, 0, 0, 1, 0, 0)');

      final pageDiv = div.firstElementChild! as web.HTMLElement;
      expect(pageDiv.localName, 'div');
      expect(pageDiv.style.width, '456px');
      expect(pageDiv.style.height, '789px');

      // Text nodes for the text highlighter.
      final texts = [for (final node in result.textDivs) node.data];
      expect(texts, contains('Hello XFA'));
      expect(texts, contains('pdf.js'));

      // The XHTML link is given to the link service.
      final link = _query<web.HTMLAnchorElement>(div, 'a');
      expect(linkService.links, [('https://github.com/mozilla/pdf.js', false)]);
      expect(link.href, 'https://github.com/mozilla/pdf.js');
      expect(link.hasAttribute('newWindow'), isFalse);

      // Classes and ids.
      final input = _query<web.HTMLInputElement>(div, 'input[type="text"]');
      expect(input.getAttribute('class'), contains('xfaTextfield'));
      // The XFA ids are moved to `data-element-id`.
      expect(div.querySelector('[data-element-id]'), isNotNull);
      expect(div.querySelector('[id]'), isNull);
      expect(input.hasAttribute('dataId'), isFalse);
      expect(input.hasAttribute('style'), isTrue);

      // The values of the datasets.
      expect(input.getAttribute('value'), 'Doe');

      // Non interactive fields are read only.
      final inputs = div.querySelectorAll('.xfaNonInteractive input');
      expect(inputs.length, 1);
      expect(
        (inputs.item(0)! as web.Element).getAttribute('readonly'),
        'true',
      );
    });

    test('binds the form elements to the annotation storage', () async {
      final page = await _firstPage();
      final div = _div();
      final storage = AnnotationStorage();

      // Find the data ids.
      String dataId(String name, [String? type]) {
        String? search(Object? node) {
          if (node is! Map<String, Object?>) {
            return null;
          }
          final attributes = node['attributes'] as Map<String, Object?>?;
          if (node['name'] == name &&
              attributes?['dataId'] != null &&
              (type == null || attributes!['type'] == type)) {
            return attributes!['dataId']! as String;
          }
          for (final child in (node['children'] as List?) ?? const []) {
            final found = search(child);
            if (found != null) {
              return found;
            }
          }
          return null;
        }

        return search(page)!;
      }

      final textareaId = dataId('textarea');
      final inputId = dataId('input', 'text');
      final checkboxId = dataId('input', 'checkbox');
      final selectId = dataId('select');
      storage.setValue(textareaId, {'value': 'A comment'});

      XfaLayer.render(
        XfaLayerParameters(
          div: div,
          xfaHtml: page,
          annotationStorage: storage,
          linkService: _LinkService(),
        ),
      );

      final textarea = _query<web.HTMLTextAreaElement>(div, 'textarea');
      expect(textarea.textContent, 'A comment');
      textarea.value = 'Another comment';
      _dispatch(textarea, 'input');
      expect(storage.getValue(textareaId, null), {'value': 'Another comment'});

      final input = _query<web.HTMLInputElement>(div, 'input[type="text"]');
      expect(input.getAttribute('value'), 'Doe');
      input.value = 'Smith';
      _dispatch(input, 'input');
      expect(storage.getValue(inputId, null), {'value': 'Smith'});

      final checkbox = _query<web.HTMLInputElement>(
        div,
        'input[type="checkbox"]',
      );
      expect(checkbox.getAttribute('xfaOn'), 'yes');
      expect(checkbox.getAttribute('xfaOff'), 'no');
      expect(checkbox.checked, isFalse);
      checkbox.checked = true;
      _dispatch(checkbox, 'change');
      expect(storage.getValue(checkboxId, null), {'value': 'yes'});

      final select = _query<web.HTMLSelectElement>(div, 'select');
      // The empty option (no value selected) and the items.
      expect(select.options.length, 4);
      select.selectedIndex = 3;
      _dispatch(select, 'input');
      expect(storage.getValue(selectId, null), {'value': 'blue'});
    });
  });

  group('XfaLayer.setAttributes / setupStorage', () {
    test('handles checkboxes, radios and selects', () {
      final div = _div();
      final storage = AnnotationStorage()
        ..setValue('cb', {'value': 'on'})
        ..setValue('radio', {'value': 'off'})
        ..setValue('select', {'value': 'b'});
      final tree = <String, Object?>{
        'name': 'div',
        'attributes': <String, Object?>{'class': <String>[]},
        'children': <Object?>[
          <String, Object?>{
            'name': 'input',
            'attributes': <String, Object?>{
              'type': 'checkbox',
              'dataId': 'cb',
              'xfaOn': 'on',
              'xfaOff': 'off',
              'class': ['xfaCheckbox'],
            },
          },
          <String, Object?>{
            'name': 'input',
            'attributes': <String, Object?>{
              'type': 'radio',
              'name': 'group',
              'dataId': 'radio',
              'xfaOn': 'on',
              'xfaOff': 'off',
              'checked': true,
            },
          },
          <String, Object?>{
            'name': 'select',
            'attributes': <String, Object?>{'dataId': 'select'},
            'children': <Object?>[
              <String, Object?>{
                'name': 'option',
                'attributes': <String, Object?>{
                  'value': 'a',
                  'selected': true,
                },
                'value': 'A',
              },
              <String, Object?>{
                'name': 'option',
                'attributes': <String, Object?>{'value': 'b'},
                'value': 'B',
              },
            ],
          },
          null,
          <String, Object?>{'name': '#text', 'value': 'Some text'},
          <String, Object?>{
            'name': 'svg',
            'attributes': <String, Object?>{
              'xmlns': 'http://www.w3.org/2000/svg',
              'style': <String, Object?>{'overflow': 'visible'},
            },
            'children': <Object?>[
              <String, Object?>{
                'name': 'line',
                'attributes': <String, Object?>{
                  'xmlns': 'http://www.w3.org/2000/svg',
                  'x1': 0,
                  'y1': 0,
                  'x2': '100%',
                  'y2': 0,
                },
              },
            ],
          },
        ],
      };

      final result = XfaLayer.render(
        XfaLayerParameters(
          div: div,
          xfaHtml: tree,
          annotationStorage: storage,
          intent: 'print',
        ),
      );
      expect([for (final node in result.textDivs) node.data], ['Some text']);
      // The empty class list isn't set.
      expect((div.firstElementChild!).hasAttribute('class'), isFalse);

      final checkbox = _query<web.HTMLInputElement>(div, '[type="checkbox"]');
      expect(checkbox.getAttribute('checked'), 'true');
      expect(checkbox.getAttribute('class'), 'xfaCheckbox');

      final radio = _query<web.HTMLInputElement>(div, '[type="radio"]');
      // Avoid to have a radio group when printing with the same as one
      // already displayed.
      expect(radio.getAttribute('name'), 'group-print');
      expect(radio.hasAttribute('checked'), isFalse);

      final select = _query<web.HTMLSelectElement>(div, 'select');
      expect(select.getAttribute('value'), 'b');
      final options = div.querySelectorAll('option');
      expect((options.item(0)! as web.Element).hasAttribute('selected'), false);
      expect(
          (options.item(1)! as web.Element).getAttribute('selected'), 'true');
      expect(select.value, 'b');
      // Option values aren't text divs.
      expect(options.item(0)!.textContent, 'A');

      final svg = _query<web.Element>(div, 'svg');
      expect(svg.namespaceURI, 'http://www.w3.org/2000/svg');
      expect((svg as web.SVGElement).style.overflow, 'visible');
      final line = _query<web.Element>(svg, 'line');
      expect(line.namespaceURI, 'http://www.w3.org/2000/svg');
      expect(line.getAttribute('x2'), '100%');
      expect(line.getAttribute('y1'), '0');

      // NOTE: as upstream, `setAttributes` doesn't give the intent to
      // `setupStorage`, hence the listeners are added even when printing.
      checkbox.checked = false;
      _dispatch(checkbox, 'change');
      expect(storage.getValue('cb', null), {'value': 'off'});

      select.selectedIndex = 0;
      _dispatch(select, 'input');
      expect(storage.getValue('select', null), {'value': 'a'});
    });

    test('updates the storage of checkboxes', () {
      final div = _div();
      final storage = AnnotationStorage();
      XfaLayer.render(
        XfaLayerParameters(
          div: div,
          xfaHtml: <String, Object?>{
            'name': 'div',
            'children': <Object?>[
              <String, Object?>{
                'name': 'input',
                'attributes': <String, Object?>{
                  'type': 'checkbox',
                  'dataId': 'cb',
                  'xfaOn': '1',
                  'xfaOff': '0',
                },
              },
            ],
          },
          annotationStorage: storage,
        ),
      );
      final checkbox = _query<web.HTMLInputElement>(div, 'input');
      checkbox.checked = true;
      _dispatch(checkbox, 'change');
      expect(storage.getValue('cb', null), {'value': '1'});
      checkbox.checked = false;
      _dispatch(checkbox, 'change');
      expect(storage.getValue('cb', null), {'value': '0'});
    });

    test('renders rich text', () {
      final rich = XFAFactory.getRichTextAsHtml(
        '<body xmlns="http://www.w3.org/1999/xhtml">'
        '<p>Hello <b>world</b></p></body>',
      )!;
      final div = _div();
      final result = XfaLayer.render(
        XfaLayerParameters(div: div, xfaHtml: rich.html, intent: 'richText'),
      );
      // No default classes for rich text.
      expect(div.hasAttribute('class'), isFalse);
      expect(div.textContent, 'Hello world');
      expect(div.querySelector('b'), isNotNull);
      expect(_query<web.Element>(div, 'div').getAttribute('dir'), 'auto');
      expect(result.textDivs, isNotEmpty);
    });

    test('renders a lonely text node (issue 17215)', () {
      final div = _div();
      final result = XfaLayer.render(
        XfaLayerParameters(
          div: div,
          xfaHtml: <String, Object?>{
            'name': 'p',
            'value': 'Lonely',
            'children': <Object?>[],
          },
        ),
      );
      expect(div.firstElementChild!.textContent, 'Lonely');
      expect([for (final node in result.textDivs) node.data], ['Lonely']);
    });
  });

  test('XfaLayer.update', () {
    final div = _div()..hidden = true.toJS;
    XfaLayer.update(
      XfaLayerParameters(
        viewport: PageViewport(
          viewBox: const [0, 0, 100, 100],
          scale: 2,
          rotation: 0,
          dontFlip: true,
        ),
        div: div,
        xfaHtml: const <String, Object?>{},
      ),
    );
    expect(div.style.transform, 'matrix(2, 0, 0, 2, 0, 0)');
    expect(div.hasAttribute('hidden'), isFalse);
  });
}
