// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:math' as math;

import '../../shared/js_compat.dart';
import 'builder.dart';
import 'html_utils.dart';
import 'namespaces.dart';
import 'text.dart';
import 'utils.dart';
import 'xfa_object.dart';

final int _xhtmlNsId = NamespaceIds.xhtml.id;

const Set<String> _validStyles = {
  'color',
  'font',
  'font-family',
  'font-size',
  'font-stretch',
  'font-style',
  'font-weight',
  'margin',
  'margin-bottom',
  'margin-left',
  'margin-right',
  'margin-top',
  'letter-spacing',
  'line-height',
  'orphans',
  'page-break-after',
  'page-break-before',
  'page-break-inside',
  'tab-interval',
  'tab-stop',
  'text-align',
  'text-decoration',
  'text-indent',
  'vertical-align',
  'widows',
  'kerning-mode',
  'xfa-font-horizontal-scale',
  'xfa-font-vertical-scale',
  'xfa-spacerun',
  'xfa-tab-stops',
};

/// A style mapping is either a replacement string or a function of the value
/// (and of the original style, upstream `(value, original) => ...`).
typedef _StyleMapper = String Function(
    String value, Map<String, double> original);

String _scale(String name, String value) {
  final n = jsParseInt(value);
  return '$name(${jsToFixed(n.isNaN ? double.nan : math.max(0, n / 100), 2)})';
}

String _measure(String value, Map<String, double> original) =>
    measureToString(getMeasurement(value));

final Map<String, Object> _styleMapping = {
  'page-break-after': 'breakAfter',
  'page-break-before': 'breakBefore',
  'page-break-inside': 'breakInside',
  'kerning-mode': (String value, Map<String, double> original) =>
      value == 'none' ? 'none' : 'normal',
  'xfa-font-horizontal-scale': (String value, Map<String, double> original) =>
      _scale('scaleX', value),
  'xfa-font-vertical-scale': (String value, Map<String, double> original) =>
      _scale('scaleY', value),
  'xfa-spacerun': '',
  'xfa-tab-stops': '',
  'font-size': (String value, Map<String, double> original) {
    // The font size must be positive.
    final size = original['fontSize'] = getMeasurement(value).abs();
    return measureToString(0.99 * size);
  },
  'letter-spacing': _measure,
  'line-height': _measure,
  'margin': _measure,
  'margin-bottom': _measure,
  'margin-left': _measure,
  'margin-right': _measure,
  'margin-top': _measure,
  'text-indent': _measure,
  'font-family': (String value, Map<String, double> original) => value,
  'vertical-align': _measure,
};

final RegExp _spacesRegExp = RegExp(r'\s+');
final RegExp _crlfRegExp = RegExp(r'[\r\n]+');
final RegExp _crlfForRichTextRegExp = RegExp(r'\r\n?');

/// Upstream `str.split(sep, 2)`.
List<String> _split2(String str, String sep) {
  final i = str.indexOf(sep);
  if (i == -1) {
    return [str];
  }
  final rest = str.substring(i + sep.length);
  final j = rest.indexOf(sep);
  return [str.substring(0, i), j == -1 ? rest : rest.substring(0, j)];
}

XFAStyle _mapStyle(String styleStr, XFAObject node, bool richText) {
  final style = <String, Object?>{};
  if (styleStr.isEmpty) {
    return style;
  }
  final original = <String, double>{};
  for (final entry in styleStr.split(';').map((s) => _split2(s, ':'))) {
    final key = entry[0];
    // Upstream: a missing value is `undefined`.
    final value = entry.length > 1 ? entry[1] : null;
    final mapping = _styleMapping[key];
    if (mapping == '') {
      continue;
    }
    Object? newValue = value;
    if (mapping != null) {
      newValue = mapping is String
          ? mapping
          : (mapping as _StyleMapper)(value ?? '', original);
    }
    if (key.endsWith('scale')) {
      style['transform'] = jsTruthy(style['transform'])
          ? '${style[key] ?? 'undefined'} $newValue'
          : newValue;
    } else {
      style[key.replaceAllMapped(
        RegExp('-([a-zA-Z])'),
        (m) => m.group(1)!.toUpperCase(),
      )] = newValue;
    }
  }

  final fontFamily = style['fontFamily'];
  if (jsTruthy(fontFamily)) {
    final fontWeight = style['fontWeight'];
    final fontStyle = style['fontStyle'];
    setFontFamily(
      XFATextFont(
        typeface: fontFamily as String,
        weight: jsTruthy(fontWeight) ? fontWeight as String : 'normal',
        posture: jsTruthy(fontStyle) ? fontStyle as String : 'normal',
        size: original['fontSize'] ?? 0,
      ),
      node,
      node.$globalData?.fontFinder,
      style,
    );
  }

  final verticalAlign = style['verticalAlign'];
  if (richText &&
      jsTruthy(verticalAlign) &&
      verticalAlign != '0px' &&
      jsTruthy(style['fontSize'])) {
    // A non-zero verticalAlign means that we've a sub/super-script and
    // consequently the font size must be decreased.
    // https://www.adobe.com/content/dam/acom/en/devnet/pdf/pdfs/PDF32000_2008.pdf#G11.2097514
    // And the two following factors to position the scripts have been
    // found here:
    // https://en.wikipedia.org/wiki/Subscript_and_superscript#Desktop_publishing
    const subSuperScriptFactor = 0.583;
    const verticalFactor = 0.333;
    final fontSize = getMeasurement(style['fontSize'] as String);
    style['fontSize'] = measureToString(fontSize * subSuperScriptFactor);
    style['verticalAlign'] = measureToString(
      jsSign(getMeasurement(verticalAlign as String)) *
          fontSize *
          verticalFactor,
    );
  }

  if (richText && jsTruthy(style['fontSize'])) {
    style['fontSize'] =
        'calc(${style['fontSize']} * var(--total-scale-factor))';
  }

  fixTextIndent(style);
  return style;
}

String _checkStyle(XhtmlObject node) {
  if (node.style.isEmpty) {
    return '';
  }

  // Remove any non-allowed keys.
  return node.style
      .split(';')
      .where((s) => s.trim().isNotEmpty)
      .map((s) => _split2(s, ':').map((t) => t.trim()).toList())
      .where((kv) {
        final key = kv[0];
        if (key == 'font-family' && kv.length > 1) {
          node.$globalData?.usedTypefaces.add(kv[1]);
        }
        return _validStyles.contains(key);
      })
      .map((kv) => kv.join(':'))
      .join(';');
}

const Set<String> _noWhites = {'body', 'html'};

class XhtmlObject extends XmlObject {
  XhtmlObject(XFAAttributes attributes, String name) : super(_xhtmlNsId, name) {
    this['style'] = attributes['style'] ?? '';
  }

  bool _richText = false;

  String get style => prop('style');

  @override
  XhtmlObject $createInstance() => XhtmlObject(XFAAttributes(), $nodeName);

  @override
  void $copyInternalsTo(XFAObject clone) {
    super.$copyInternalsTo(clone);
    if (clone is XhtmlObject) {
      clone._richText = _richText;
    }
  }

  @override
  void $clean(Builder builder) {
    super.$clean(builder);
    this['style'] = _checkStyle(this);
  }

  @override
  bool $acceptWhitespace() => !_noWhites.contains($nodeName);

  @override
  void $onText(String str, [bool richText = false]) {
    if (!richText) {
      str = str.replaceAll(_crlfRegExp, '');
      if (!style.contains('xfa-spacerun:yes')) {
        str = str.replaceAll(_spacesRegExp, ' ');
      }
    } else {
      _richText = true;
    }

    if (str.isNotEmpty) {
      $content = '${$content ?? ''}$str';
    }
  }

  void $pushGlyphs(TextMeasure measure, [bool mustPop = true]) {
    final xfaFont = XFATextFont();
    final margin = XFAParaMargin.unset();
    double? lineHeight;
    for (final entry in style.split(';').map((s) => _split2(s, ':'))) {
      final key = entry[0];
      final value = entry.length > 1 ? entry[1] : null;
      switch (key) {
        case 'font-family':
          xfaFont.typeface = stripQuotes(value!);
        case 'font-size':
          xfaFont.size = getMeasurement(value);
        case 'font-weight':
          xfaFont.weight = value;
        case 'font-style':
          xfaFont.posture = value;
        case 'letter-spacing':
          xfaFont.letterSpacing = getMeasurement(value);
        case 'margin':
          final values =
              value!.split(RegExp(r' \t')).map(getMeasurement).toList();
          switch (values.length) {
            case 1:
              margin.top =
                  margin.bottom = margin.left = margin.right = values[0];
            case 2:
              margin.top = margin.bottom = values[0];
              margin.left = margin.right = values[1];
            case 3:
              margin.top = values[0];
              margin.bottom = values[2];
              margin.left = margin.right = values[1];
            case 4:
              margin.top = values[0];
              margin.left = values[1];
              margin.bottom = values[2];
              margin.right = values[3];
          }
        case 'margin-top':
          margin.top = getMeasurement(value);
        case 'margin-bottom':
          margin.bottom = getMeasurement(value);
        case 'margin-left':
          margin.left = getMeasurement(value);
        case 'margin-right':
          margin.right = getMeasurement(value);
        case 'line-height':
          lineHeight = getMeasurement(value);
      }
    }

    measure.pushData(xfaFont, margin, lineHeight);

    final content = $content;
    if (jsTruthy(content)) {
      measure.addString(content as String);
    } else {
      for (final child in $getChildren()) {
        if (child.$nodeName == '#text') {
          measure.addString(child.$content as String?);
          continue;
        }
        if (child is XhtmlObject) {
          child.$pushGlyphs(measure);
        }
      }
    }

    if (mustPop) {
      measure.popFont();
    }
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final children = <Object?>[];
    $extra = XFAExtra()..children = children;

    $childrenToHTML();

    final content = $content;
    if (children.isEmpty && !jsTruthy(content)) {
      return HTMLResult.empty;
    }

    String? value;
    if (_richText) {
      value = jsTruthy(content)
          ? (content as String).replaceAll(_crlfForRichTextRegExp, '\n')
          : null;
    } else {
      value = jsTruthy(content) ? content as String : null;
    }

    return HTMLResult.withSuccess(<String, Object?>{
      'name': $nodeName,
      'attributes': <String, Object?>{
        'href': this['href'],
        'style': _mapStyle(style, this, _richText),
      },
      'children': children,
      'value': value,
    });
  }
}

class A extends XhtmlObject {
  A(XFAAttributes attributes) : super(attributes, 'a') {
    this['href'] = fixURL(attributes['href']) ?? '';
  }

  String get href => prop('href');

  @override
  A $createInstance() => A(XFAAttributes());
}

class B extends XhtmlObject {
  B(XFAAttributes attributes) : super(attributes, 'b');

  @override
  B $createInstance() => B(XFAAttributes());

  @override
  void $pushGlyphs(TextMeasure measure, [bool mustPop = true]) {
    measure.pushFont(XFATextFont(weight: 'bold'));
    super.$pushGlyphs(measure);
    measure.popFont();
  }
}

class Body extends XhtmlObject {
  Body(XFAAttributes attributes) : super(attributes, 'body');

  @override
  Body $createInstance() => Body(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final res = super.$toHTML(availableSpace);
    final html = res.html;
    if (html is! XFAHtml) {
      return HTMLResult.empty;
    }
    html['name'] = 'div';
    (html['attributes'] as XFAHtml)['class'] = <String>['xfaRich'];
    return res;
  }
}

class Br extends XhtmlObject {
  Br(XFAAttributes attributes) : super(attributes, 'br');

  @override
  Br $createInstance() => Br(XFAAttributes());

  @override
  String $text() => '\n';

  @override
  void $pushGlyphs(TextMeasure measure, [bool mustPop = true]) {
    measure.addString('\n');
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'br',
    });
  }
}

class Html extends XhtmlObject {
  Html(XFAAttributes attributes) : super(attributes, 'html');

  @override
  Html $createInstance() => Html(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final children = <Object?>[];
    $extra = XFAExtra()..children = children;

    $childrenToHTML();

    if (children.isEmpty) {
      final content = $content;
      return HTMLResult.withSuccess(<String, Object?>{
        'name': 'div',
        'attributes': <String, Object?>{
          'class': <String>['xfaRich'],
          'style': <String, Object?>{},
        },
        'value': jsTruthy(content) ? content : '',
      });
    }

    if (children.length == 1) {
      final child = children[0];
      if (child is XFAHtml) {
        final attributes = child['attributes'];
        if (attributes is XFAHtml &&
            ((attributes['class'] as List<String>?)?.contains('xfaRich') ??
                false)) {
          return HTMLResult.withSuccess(child);
        }
      }
    }

    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'div',
      'attributes': <String, Object?>{
        'class': <String>['xfaRich'],
        'style': <String, Object?>{},
      },
      'children': children,
    });
  }
}

class I extends XhtmlObject {
  I(XFAAttributes attributes) : super(attributes, 'i');

  @override
  I $createInstance() => I(XFAAttributes());

  @override
  void $pushGlyphs(TextMeasure measure, [bool mustPop = true]) {
    measure.pushFont(XFATextFont(posture: 'italic'));
    super.$pushGlyphs(measure);
    measure.popFont();
  }
}

class Li extends XhtmlObject {
  Li(XFAAttributes attributes) : super(attributes, 'li');

  @override
  Li $createInstance() => Li(XFAAttributes());
}

class Ol extends XhtmlObject {
  Ol(XFAAttributes attributes) : super(attributes, 'ol');

  @override
  Ol $createInstance() => Ol(XFAAttributes());
}

class P extends XhtmlObject {
  P(XFAAttributes attributes) : super(attributes, 'p');

  @override
  P $createInstance() => P(XFAAttributes());

  @override
  void $pushGlyphs(TextMeasure measure, [bool mustPop = true]) {
    super.$pushGlyphs(measure, false);
    measure.addString('\n');
    measure.addPara();
    measure.popFont();
  }

  @override
  String $text() {
    final siblings = $getParent()?.$getChildren();
    if (siblings != null &&
        siblings.isNotEmpty &&
        identical(siblings.last, this)) {
      return super.$text();
    }
    return '${super.$text()}\n';
  }
}

class Span extends XhtmlObject {
  Span(XFAAttributes attributes) : super(attributes, 'span');

  @override
  Span $createInstance() => Span(XFAAttributes());
}

class Sub extends XhtmlObject {
  Sub(XFAAttributes attributes) : super(attributes, 'sub');

  @override
  Sub $createInstance() => Sub(XFAAttributes());
}

class Sup extends XhtmlObject {
  Sup(XFAAttributes attributes) : super(attributes, 'sup');

  @override
  Sup $createInstance() => Sup(XFAAttributes());
}

class Ul extends XhtmlObject {
  Ul(XFAAttributes attributes) : super(attributes, 'ul');

  @override
  Ul $createInstance() => Ul(XFAAttributes());
}

class XhtmlNamespace extends XFABuilderTableNamespace {
  const XhtmlNamespace();

  static final Map<String, XFAObjectBuilder> _builders = {
    'a': A.new,
    'b': B.new,
    'body': Body.new,
    'br': Br.new,
    'html': Html.new,
    'i': I.new,
    'li': Li.new,
    'ol': Ol.new,
    'p': P.new,
    'span': Span.new,
    'sub': Sub.new,
    'sup': Sup.new,
    'ul': Ul.new,
  };

  @override
  Map<String, XFAObjectBuilder> get builders => _builders;

  /// Upstream `XhtmlNamespace.body(attributes)`.
  static Body body(XFAAttributes attributes) => Body(attributes);
}
