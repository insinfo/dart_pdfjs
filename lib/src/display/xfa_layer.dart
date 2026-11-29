// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/xfa_layer.js`: renders the XFA HTML tree produced by
/// the worker (see `PDFPageProxy.getXfa`) into the DOM.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import '../shared/js_compat.dart';
import 'annotation_storage.dart';
import 'display_utils.dart';
import 'xfa_text.dart';

/// The part of the viewer's `PDFLinkService` used by the XFA layer.
abstract interface class XfaLayerLinkService {
  /// Adds the `href`, `title`, `target` and `rel` attributes to [link].
  void addLinkAttributes(
    web.HTMLAnchorElement link,
    String url, {
    bool newWindow = false,
  });
}

/// Parameters of [XfaLayer.render] and [XfaLayer.update].
class XfaLayerParameters {
  const XfaLayerParameters({
    this.viewport,
    required this.div,
    required this.xfaHtml,
    this.annotationStorage,
    this.linkService,
    this.intent = 'display',
  });

  final PageViewport? viewport;
  final web.HTMLDivElement div;

  /// The XFA HTML tree (`{name, attributes, children, value}`).
  final Map<String, Object?> xfaHtml;
  final AnnotationStorage? annotationStorage;
  final XfaLayerLinkService? linkService;

  /// `display` (default), `print` or `richText`.
  final String intent;
}

/// The result of [XfaLayer.render].
class XfaLayerRenderResult {
  const XfaLayerRenderResult(this.textDivs);

  /// Text nodes used for the text highlighter.
  final List<web.Text> textDivs;
}

class XfaLayer {
  XfaLayer._();

  /// Binds the form element [html] to the [storage] entry [id].
  ///
  /// [element] is the XFA HTML node [html] was created from.
  static void setupStorage(
    web.Element html,
    String id,
    Map<Object?, Object?> element,
    AnnotationStorage storage, [
    String? intent,
  ]) {
    final stored = storage.getValue(id, <String, Object?>{'value': null});
    final Object? storedValue = stored is Map ? stored['value'] : null;
    final attributes = _map(element['attributes']) ?? const {};
    switch (element['name']) {
      case 'textarea':
        if (storedValue != null) {
          html.textContent = jsToString(storedValue);
        }
        if (intent == 'print') {
          break;
        }
        html.addEventListener(
          'input',
          (web.Event event) {
            storage.setValue(id, <String, Object?>{
              'value': (event.target! as web.HTMLTextAreaElement).value,
            });
          }.toJS,
        );
      case 'input':
        if (attributes['type'] == 'radio' || attributes['type'] == 'checkbox') {
          if (storedValue == attributes['xfaOn']) {
            html.setAttribute('checked', 'true');
          } else if (storedValue == attributes['xfaOff']) {
            // The checked attribute may have been set when opening the file,
            // unset through the UI and we're here because of printing.
            html.removeAttribute('checked');
          }
          if (intent == 'print') {
            break;
          }
          html.addEventListener(
            'change',
            (web.Event event) {
              final target = event.target! as web.HTMLInputElement;
              storage.setValue(id, <String, Object?>{
                'value': target.checked
                    ? target.getAttribute('xfaOn')
                    : target.getAttribute('xfaOff'),
              });
            }.toJS,
          );
        } else {
          if (storedValue != null) {
            html.setAttribute('value', jsToString(storedValue));
          }
          if (intent == 'print') {
            break;
          }
          html.addEventListener(
            'input',
            (web.Event event) {
              storage.setValue(id, <String, Object?>{
                'value': (event.target! as web.HTMLInputElement).value,
              });
            }.toJS,
          );
        }
      case 'select':
        if (storedValue != null) {
          html.setAttribute('value', jsToString(storedValue));
          for (final option in _children(element)) {
            final optionAttributes = _map(_map(option)?['attributes']);
            if (optionAttributes == null) {
              continue;
            }
            if (optionAttributes['value'] == storedValue) {
              optionAttributes['selected'] = true;
            } else if (optionAttributes.containsKey('selected')) {
              optionAttributes.remove('selected');
            }
          }
        }
        html.addEventListener(
          'input',
          (web.Event event) {
            final options = (event.target! as web.HTMLSelectElement).options;
            final value = options.selectedIndex == -1
                ? ''
                : (options.item(options.selectedIndex)!
                        as web.HTMLOptionElement)
                    .value;
            storage.setValue(id, <String, Object?>{'value': value});
          }.toJS,
        );
    }
  }

  /// Sets the attributes of the XFA HTML node [element] on [html].
  static void setAttributes({
    required web.Element html,
    required Map<Object?, Object?> element,
    AnnotationStorage? storage,
    String? intent,
    XfaLayerLinkService? linkService,
  }) {
    final attributes = _map(element['attributes'])!;
    final isHTMLAnchorElement = html.isA<web.HTMLAnchorElement>();

    if (attributes['type'] == 'radio') {
      // Avoid to have a radio group when printing with the same as one
      // already displayed.
      attributes['name'] = '${jsToString(attributes['name'])}-$intent';
    }
    for (final MapEntry(:key, :value) in attributes.entries) {
      if (value == null) {
        continue;
      }

      switch (key) {
        case 'class':
          if (value is List && value.isNotEmpty) {
            html.setAttribute('class', value.join(' '));
          } else if (value is String && value.isNotEmpty) {
            html.setAttribute('class', value);
          }
        case 'dataId':
          // We don't need to add dataId in the html object but it can
          // be useful to know its value when writing printing tests:
          // in this case, don't skip dataId to have its value.
          break;
        case 'id':
          html.setAttribute('data-element-id', jsToString(value));
        case 'style':
          if (value is Map) {
            _assignStyle(html, value);
          }
        case 'textContent':
          html.textContent = jsToString(value);
        default:
          if (!isHTMLAnchorElement || (key != 'href' && key != 'newWindow')) {
            html.setAttribute(key.toString(), _attributeValue(value));
          }
      }
    }

    if (isHTMLAnchorElement) {
      linkService?.addLinkAttributes(
        html as web.HTMLAnchorElement,
        attributes['href']?.toString() ?? '',
        newWindow: attributes['newWindow'] == true,
      );
    }

    // Set the value after the others to be sure to overwrite any other values.
    final dataId = attributes['dataId'];
    if (storage != null && jsTruthy(dataId)) {
      // NOTE: upstream doesn't give the intent to `setupStorage`.
      setupStorage(html, jsToString(dataId), element, storage);
    }
  }

  /// Render the XFA layer.
  static XfaLayerRenderResult render(XfaLayerParameters parameters) {
    final storage = parameters.annotationStorage;
    final linkService = parameters.linkService;
    final root = parameters.xfaHtml;
    final intent = parameters.intent;
    final rootHtml = web.document.createElement(root['name']! as String);
    if (root['attributes'] != null) {
      setAttributes(
        html: rootHtml,
        element: root,
        intent: intent,
        linkService: linkService,
      );
    }

    final isNotForRichText = intent != 'richText';
    final rootDiv = parameters.div;
    rootDiv.append(rootHtml);

    final viewport = parameters.viewport;
    if (viewport != null) {
      rootDiv.style.transform = _matrix(viewport);
    }

    // Set defaults.
    if (isNotForRichText) {
      rootDiv.setAttribute('class', 'xfaLayer xfaFont');
    }

    // Text nodes used for the text highlighter.
    final textDivs = <web.Text>[];

    // In the rich text context, it's possible to just have a text node without
    // a root element, so we handle this case here (see issue 17215).
    final rootChildren = _children(root);
    if (rootChildren.isEmpty) {
      final value = root['value'];
      if (jsTruthy(value)) {
        final node = web.document.createTextNode(jsToString(value));
        rootHtml.append(node);
        if (isNotForRichText &&
            XfaText.shouldBuildText(root['name']! as String)) {
          textDivs.add(node);
        }
      }
      return XfaLayerRenderResult(textDivs);
    }

    final stack = <_StackEntry>[_StackEntry(rootChildren, rootHtml)];

    while (stack.isNotEmpty) {
      final top = stack.last;
      if (top.index + 1 == top.children.length) {
        stack.removeLast();
        continue;
      }

      final child = _map(top.children[++top.index]);
      if (child == null) {
        continue;
      }
      final html = top.html;

      final name = child['name']! as String;
      if (name == '#text') {
        final node = web.document.createTextNode(jsToString(child['value']));
        textDivs.add(node);
        html.append(node);
        continue;
      }

      final childAttributes = _map(child['attributes']);
      final xmlns = childAttributes?['xmlns'];
      final childHtml = jsTruthy(xmlns)
          ? web.document.createElementNS(jsToString(xmlns), name)
          : web.document.createElement(name);

      html.append(childHtml);
      if (childAttributes != null) {
        setAttributes(
          html: childHtml,
          element: child,
          storage: storage,
          intent: intent,
          linkService: linkService,
        );
      }

      final children = _children(child);
      if (children.isNotEmpty) {
        stack.add(_StackEntry(children, childHtml));
      } else if (jsTruthy(child['value'])) {
        final node = web.document.createTextNode(jsToString(child['value']));
        if (isNotForRichText && XfaText.shouldBuildText(name)) {
          textDivs.add(node);
        }
        childHtml.append(node);
      }
    }

    // TODO: re-enable that stuff once we've JS implementation.
    // See https://bugzilla.mozilla.org/show_bug.cgi?id=1719465.
    //
    // for (const el of rootDiv.querySelectorAll(
    // ".xfaDisabled input, .xfaDisabled textarea"
    // )) {
    // el.setAttribute("disabled", true);
    // }
    // for (const el of rootDiv.querySelectorAll(
    // ".xfaReadOnly input, .xfaReadOnly textarea"
    // )) {
    // el.setAttribute("readOnly", true);
    // }

    final nonInteractive = rootDiv.querySelectorAll(
      '.xfaNonInteractive input, .xfaNonInteractive textarea',
    );
    for (var i = 0; i < nonInteractive.length; i++) {
      (nonInteractive.item(i)! as web.Element).setAttribute('readOnly', 'true');
    }

    return XfaLayerRenderResult(textDivs);
  }

  /// Update the XFA layer.
  static void update(XfaLayerParameters parameters) {
    parameters.div.style.transform = _matrix(parameters.viewport!);
    parameters.div.hidden = false.toJS;
  }

  static String _matrix(PageViewport viewport) =>
      'matrix(${viewport.transform.map(jsNumberToString).join(',')})';

  /// `Object.assign(html.style, value)`: the keys are CSSOM (camelCase)
  /// property names.
  static void _assignStyle(web.Element html, Map<Object?, Object?> style) {
    final declaration = (html as JSObject)['style']! as JSObject;
    for (final MapEntry(:key, :value) in style.entries) {
      declaration[key.toString()] = jsToString(value).toJS;
    }
  }

  /// `html.setAttribute(key, value)` converts [value] with `String(value)`.
  static String _attributeValue(Object value) => switch (value) {
        final List<Object?> list => list.map(_attributeElement).join(','),
        _ => jsToString(value),
      };

  static String _attributeElement(Object? value) =>
      value == null ? '' : _attributeValue(value);

  // NOTE: the trees are `Map<String, Object?>` (or, after a structured clone,
  // `Map<Object?, Object?>`); both are `Map<Object?, Object?>`.
  static Map<Object?, Object?>? _map(Object? value) =>
      value is Map<Object?, Object?> ? value : null;

  static List<Object?> _children(Map<Object?, Object?> node) {
    final children = node['children'];
    return children is List<Object?> ? children : const <Object?>[];
  }
}

class _StackEntry {
  _StackEntry(this.children, this.html);

  final List<Object?> children;
  final web.Element html;
  int index = -1;
}
