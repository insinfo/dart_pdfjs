// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:math' as math;

import '../../shared/js_compat.dart';
import '../../shared/util.dart';
import 'fonts.dart';
import 'text.dart';
import 'utils.dart';
import 'xfa_object.dart';
import 'xhtml.dart';

String measureToString(Object? m) {
  if (m is String || m is! num) {
    return '0px';
  }

  return m == m.truncateToDouble() && m.isFinite
      ? '${jsNumberToString(m)}px'
      : '${jsToFixed(m, 2)}px';
}

/// Generic (and JS-like) read of a numeric property: `""` and missing values
/// give `null`.
double? _numProp(XFAObject node, String name) {
  final value = node[name];
  return value is num ? value.toDouble() : null;
}

String? _stringProp(XFAObject? node, String name) {
  final value = node?[name];
  return value is String ? value : null;
}

/// `Math.sumPrecise`.
double _sum(Iterable<double> values) {
  var sum = 0.0;
  var compensation = 0.0;
  for (final value in values) {
    final y = value - compensation;
    final t = sum + y;
    compensation = (t - sum) - y;
    sum = t;
  }
  return sum;
}

List<double> _slice(List<double> list, int start, [int? end]) {
  final length = list.length;
  final s = math.min(math.max(start, 0), length);
  final e = math.min(math.max(end ?? length, s), length);
  return list.sublist(s, e);
}

typedef _Converter = void Function(XFAObject node, XFAStyle style);

final Map<String, _Converter> _converters = {
  'anchorType': (node, style) {
    final parent = node.$getSubformParent();
    final layout = _stringProp(parent, 'layout');
    if (parent == null ||
        (layout != null && layout.isNotEmpty && layout != 'position')) {
      // anchorType is only used in a positioned layout.
      return;
    }

    if (!style.containsKey('transform')) {
      style['transform'] = '';
    }
    final transform = switch (node['anchorType']) {
      'bottomCenter' => 'translate(-50%, -100%)',
      'bottomLeft' => 'translate(0,-100%)',
      'bottomRight' => 'translate(-100%,-100%)',
      'middleCenter' => 'translate(-50%,-50%)',
      'middleLeft' => 'translate(0,-50%)',
      'middleRight' => 'translate(-100%,-50%)',
      'topCenter' => 'translate(-50%,0)',
      'topRight' => 'translate(-100%,0)',
      _ => null,
    };
    if (transform != null) {
      style['transform'] = '${style['transform']}$transform';
    }
  },
  'dimensions': (node, style) {
    final parent = node.$getSubformParent()!;
    var width = node['w'];
    final height = node['h'];
    if (_stringProp(parent, 'layout')?.contains('row') ?? false) {
      final extra = parent.$extra!;
      final colSpan = node['colSpan'] as int;
      final columnWidths = extra.columnWidths!;
      double w;
      if (colSpan == -1) {
        w = _sum(_slice(columnWidths, extra.currentColumn));
        extra.currentColumn = 0;
      } else {
        w = _sum(
          _slice(
            columnWidths,
            extra.currentColumn,
            extra.currentColumn + colSpan,
          ),
        );
        extra.currentColumn =
            (extra.currentColumn + colSpan) % columnWidths.length;
      }

      if (!w.isNaN) {
        width = node['w'] = w;
      }
    }

    style['width'] = width != '' ? measureToString(width) : 'auto';

    style['height'] = height != '' ? measureToString(height) : 'auto';
  },
  'position': (node, style) {
    final parent = node.$getSubformParent();
    final layout = _stringProp(parent, 'layout');
    if (layout != null && layout.isNotEmpty && layout != 'position') {
      // IRL, we've some x/y in tb layout.
      // Specs say x/y is only used in positioned layout.
      return;
    }

    style['position'] = 'absolute';
    style['left'] = measureToString(node['x']);
    style['top'] = measureToString(node['y']);
  },
  'rotate': (node, style) {
    final rotate = node['rotate'];
    if (jsTruthy(rotate)) {
      if (!style.containsKey('transform')) {
        style['transform'] = '';
      }
      style['transform'] =
          '${style['transform']}rotate(-${jsToString(rotate)}deg)';
      style['transformOrigin'] = 'top left';
    }
  },
  'presence': (node, style) {
    switch (node['presence']) {
      case 'invisible':
        style['visibility'] = 'hidden';
      case 'hidden':
      case 'inactive':
        style['display'] = 'none';
    }
  },
  'hAlign': (node, style) {
    if (node.$nodeName == 'para') {
      switch (node['hAlign']) {
        case 'justifyAll':
          style['textAlign'] = 'justify-all';
        case 'radix':
          // TODO: implement this correctly !
          style['textAlign'] = 'left';
        default:
          style['textAlign'] = node['hAlign'];
      }
    } else {
      switch (node['hAlign']) {
        case 'left':
          style['alignSelf'] = 'start';
        case 'center':
          style['alignSelf'] = 'center';
        case 'right':
          style['alignSelf'] = 'end';
      }
    }
  },
  'margin': (node, style) {
    final margin = node['margin'];
    if (margin is XFAObject) {
      style['margin'] = (margin.$toStyle() as XFAStyle)['margin'];
    }
  },
};

void setMinMaxDimensions(XFAObject node, XFAStyle style) {
  final parent = node.$getSubformParent();
  if (parent?['layout'] == 'position') {
    final minW = _numProp(node, 'minW') ?? 0;
    final maxW = _numProp(node, 'maxW') ?? 0;
    final minH = _numProp(node, 'minH') ?? 0;
    final maxH = _numProp(node, 'maxH') ?? 0;
    if (minW > 0) {
      style['minWidth'] = measureToString(minW);
    }
    if (maxW > 0) {
      style['maxWidth'] = measureToString(maxW);
    }
    if (minH > 0) {
      style['minHeight'] = measureToString(minH);
    }
    if (maxH > 0) {
      style['maxHeight'] = measureToString(maxH);
    }
  }
}

XFATextMeasureResult _layoutText(
  Object text,
  XFAObject? xfaFont,
  XFAParaMargin? margin,
  double? lineHeight,
  FontFinder? fontFinder,
  double width,
) {
  final measure = TextMeasure(xfaFont, margin, lineHeight, fontFinder);
  if (text is String) {
    measure.addString(text);
  } else {
    (text as XhtmlObject).$pushGlyphs(measure);
  }

  return measure.compute(width);
}

typedef XFALayoutNodeResult = ({double? w, double? h, bool isBroken});

XFALayoutNodeResult layoutNode(
  XFAObject node,
  XFAAvailableSpace availableSpace,
) {
  double? height;
  double? width;
  var isBroken = false;

  final value = node['value'];
  if ((!jsTruthy(node['w']) || !jsTruthy(node['h'])) && value is XFAObject) {
    var marginH = 0.0;
    var marginV = 0.0;
    final nodeMargin = node['margin'];
    if (nodeMargin is XFAObject) {
      marginH = _numProp(nodeMargin, 'leftInset')! +
          _numProp(nodeMargin, 'rightInset')!;
      marginV = _numProp(nodeMargin, 'topInset')! +
          _numProp(nodeMargin, 'bottomInset')!;
    }

    double? lineHeight;
    XFAParaMargin? margin;
    final para = node['para'];
    if (para is XFAObject) {
      lineHeight = _numProp(para, 'lineHeight');
      margin = XFAParaMargin(
        top: _numProp(para, 'spaceAbove') ?? 0,
        bottom: _numProp(para, 'spaceBelow') ?? 0,
        left: _numProp(para, 'marginLeft') ?? 0,
        right: _numProp(para, 'marginRight') ?? 0,
      );
    }

    var font = node['font'] as XFAObject?;
    if (font == null) {
      final root = node.$getTemplateRoot();
      var parent = node.$getParent();
      while (parent != null && !identical(parent, root)) {
        final parentFont = parent['font'];
        if (parentFont is XFAObject) {
          font = parentFont;
          break;
        }
        parent = parent.$getParent();
      }
    }

    final maxWidth = (_numProp(node, 'w') ?? availableSpace.width) - marginH;
    final fontFinder = node.$globalData!.fontFinder;
    final exData = value['exData'];
    if (exData is XFAObject &&
        jsTruthy(exData.$content) &&
        exData['contentType'] == 'text/html') {
      final res = _layoutText(
        exData.$content!,
        font,
        margin,
        lineHeight,
        fontFinder,
        maxWidth,
      );
      width = res.width;
      height = res.height;
      isBroken = res.isBroken;
    } else {
      final text = value.$text();
      if (text.isNotEmpty) {
        final res = _layoutText(
          text,
          font,
          margin,
          lineHeight,
          fontFinder,
          maxWidth,
        );
        width = res.width;
        height = res.height;
        isBroken = res.isBroken;
      }
    }

    if (width != null && !jsTruthy(node['w'])) {
      width += marginH;
    }

    if (height != null && !jsTruthy(node['h'])) {
      height += marginV;
    }
  }
  return (w: width, h: height, isBroken: isBroken);
}

List<double>? computeBbox(
  XFAObject node,
  XFAHtml html,
  XFAAvailableSpace? availableSpace,
) {
  List<double> bbox;
  final x = _numProp(node, 'x')!;
  final y = _numProp(node, 'y')!;
  if (node['w'] != '' && node['h'] != '') {
    bbox = [x, y, _numProp(node, 'w')!, _numProp(node, 'h')!];
  } else {
    if (availableSpace == null) {
      return null;
    }
    final style = (html['attributes'] as XFAHtml)['style'] as XFAStyle;
    var width = _numProp(node, 'w');
    if (width == null) {
      if (node['maxW'] == 0) {
        final parent = node.$getSubformParent()!;
        width = parent['layout'] == 'position' && parent['w'] != ''
            ? 0
            : _numProp(node, 'minW');
      } else {
        width = math.min(_numProp(node, 'maxW')!, availableSpace.width);
      }
      style['width'] = measureToString(width);
    }

    var height = _numProp(node, 'h');
    if (height == null) {
      if (node['maxH'] == 0) {
        final parent = node.$getSubformParent()!;
        height = parent['layout'] == 'position' && parent['h'] != ''
            ? 0
            : _numProp(node, 'minH');
      } else {
        height = math.min(_numProp(node, 'maxH')!, availableSpace.height);
      }
      style['height'] = measureToString(height);
    }

    bbox = [x, y, width ?? double.nan, height ?? double.nan];
  }
  return bbox;
}

void fixDimensions(XFAObject node) {
  final parent = node.$getSubformParent()!;
  final parentLayout = _stringProp(parent, 'layout');
  if (parentLayout?.contains('row') ?? false) {
    final extra = parent.$extra!;
    final colSpan = node['colSpan'] as int;
    final columnWidths = extra.columnWidths!;
    double width;
    if (colSpan == -1) {
      width = _sum(_slice(columnWidths, extra.currentColumn));
    } else {
      width = _sum(
        _slice(
          columnWidths,
          extra.currentColumn,
          extra.currentColumn + colSpan,
        ),
      );
    }
    if (!width.isNaN) {
      node['w'] = width;
    }
  }

  if (parentLayout != null &&
      parentLayout.isNotEmpty &&
      parentLayout != 'position') {
    // Useless in this context.
    node['x'] = node['y'] = 0.0;
  }

  if (node['layout'] == 'table') {
    final columnWidths = node['columnWidths'];
    if (node['w'] == '' && columnWidths is List<double>) {
      node['w'] = _sum(columnWidths);
    }
  }
}

String layoutClass(XFAObject node) {
  switch (node['layout']) {
    case 'position':
      return 'xfaPosition';
    case 'lr-tb':
      return 'xfaLrTb';
    case 'rl-row':
      return 'xfaRlRow';
    case 'rl-tb':
      return 'xfaRlTb';
    case 'row':
      return 'xfaRow';
    case 'table':
      return 'xfaTable';
    case 'tb':
      return 'xfaTb';
    default:
      return 'xfaPosition';
  }
}

/// Upstream `toStyle(node, ...names)`.
XFAStyle toStyle(XFAObject node, List<String> names) {
  final style = <String, Object?>{};
  for (final name in names) {
    final value = node[name];
    if (value == null && node.hasOwn(name)) {
      continue;
    }
    final converter = _converters[name];
    if (converter != null) {
      converter(node, style);
      continue;
    }

    if (value is XFAObject) {
      final newStyle = value.$toStyle();
      if (newStyle is Map<String, Object?>) {
        style.addAll(newStyle);
      } else {
        warn('(DEBUG) - XFA - style for $name not implemented yet');
      }
    }
  }
  return style;
}

XFAHtml createWrapper(XFAObject node, XFAHtml html) {
  final attributes = html['attributes'] as XFAHtml;
  final style = attributes['style'] as XFAStyle;

  final wrapperStyle = <String, Object?>{};
  final wrapperChildren = <Object?>[];
  final wrapper = <String, Object?>{
    'name': 'div',
    'attributes': <String, Object?>{
      'class': <String>['xfaWrapper'],
      'style': wrapperStyle,
    },
    'children': wrapperChildren,
  };

  (attributes['class'] as List<String>).add('xfaWrapped');

  final border = node['border'];
  if (border is XFAObject) {
    final extra = border.$extra!;
    final widths = extra.widths!;
    final insets = extra.insets!;
    String? width, height;
    var top = insets[0];
    var left = insets[3];
    final insetsH = insets[0] + insets[2];
    final insetsW = insets[1] + insets[3];
    switch (border['hand']) {
      case 'even':
        top -= widths[0] / 2;
        left -= widths[3] / 2;
        width =
            'calc(100% + ${jsNumberToString((widths[1] + widths[3]) / 2 - insetsW)}px)';
        height =
            'calc(100% + ${jsNumberToString((widths[0] + widths[2]) / 2 - insetsH)}px)';
      case 'left':
        top -= widths[0];
        left -= widths[3];
        width =
            'calc(100% + ${jsNumberToString(widths[1] + widths[3] - insetsW)}px)';
        height =
            'calc(100% + ${jsNumberToString(widths[0] + widths[2] - insetsH)}px)';
      case 'right':
        width = insetsW != 0
            ? 'calc(100% - ${jsNumberToString(insetsW)}px)'
            : '100%';
        height = insetsH != 0
            ? 'calc(100% - ${jsNumberToString(insetsH)}px)'
            : '100%';
    }
    final classNames = <String>['xfaBorder'];
    if (isPrintOnly(border)) {
      classNames.add('xfaPrintOnly');
    }

    final borderStyle = <String, Object?>{
      'top': '${jsNumberToString(top)}px',
      'left': '${jsNumberToString(left)}px',
      'width': width,
      'height': height,
    };
    final borderHtml = <String, Object?>{
      'name': 'div',
      'attributes': <String, Object?>{
        'class': classNames,
        'style': borderStyle,
      },
      'children': <Object?>[],
    };

    for (final key in [
      'border',
      'borderWidth',
      'borderColor',
      'borderRadius',
      'borderStyle',
    ]) {
      if (style.containsKey(key)) {
        borderStyle[key] = style[key];
        style.remove(key);
      }
    }
    wrapperChildren.addAll([borderHtml, html]);
  } else {
    wrapperChildren.add(html);
  }

  for (final key in [
    'background',
    'backgroundClip',
    'top',
    'left',
    'width',
    'height',
    'minWidth',
    'minHeight',
    'maxWidth',
    'maxHeight',
    'transform',
    'transformOrigin',
    'visibility',
  ]) {
    if (style.containsKey(key)) {
      wrapperStyle[key] = style[key];
      style.remove(key);
    }
  }

  wrapperStyle['position'] =
      style['position'] == 'absolute' ? 'absolute' : 'relative';
  style.remove('position');

  if (jsTruthy(style['alignSelf'])) {
    wrapperStyle['alignSelf'] = style['alignSelf'];
    style.remove('alignSelf');
  }

  return wrapper;
}

void fixTextIndent(XFAStyle styles) {
  final indent = getMeasurement(styles['textIndent'] as String?, '0px');
  if (indent >= 0) {
    return;
  }

  // If indent is negative then it's a hanging indent.
  final align = styles['textAlign'] == 'right' ? 'right' : 'left';
  final name = 'padding${align == 'left' ? 'Left' : 'Right'}';
  final padding = getMeasurement(styles[name] as String?, '0px');
  styles[name] = '${jsNumberToString(padding - indent)}px';
}

void setAccess(XFAObject node, List<String> classNames) {
  switch (node['access']) {
    case 'nonInteractive':
      classNames.add('xfaNonInteractive');
    case 'readOnly':
      classNames.add('xfaReadOnly');
    case 'protected':
      classNames.add('xfaDisabled');
  }
}

bool isPrintOnly(XFAObject node) {
  final relevant = node['relevant'] as List<XFARelevant>;
  return relevant.isNotEmpty &&
      !relevant[0].excluded &&
      relevant[0].viewname == 'print';
}

XFAObject? _getCurrentPara(XFAObject node) {
  final stack = node.$getTemplateRoot().$extra!.paraStack;
  return stack.isNotEmpty ? stack.last : null;
}

void setPara(XFAObject node, XFAStyle? nodeStyle, XFAHtml value) {
  final valueAttributes = value['attributes'] as XFAHtml?;
  final valueClass = valueAttributes?['class'];
  if (valueClass is List<String> && valueClass.contains('xfaRich')) {
    if (nodeStyle != null) {
      if (node['h'] == '') {
        nodeStyle['height'] = 'auto';
      }
      if (node['w'] == '') {
        nodeStyle['width'] = 'auto';
      }
    }

    final para = _getCurrentPara(node);
    if (para != null) {
      // By definition exData are external data so para
      // has no effect on it.
      final valueStyle = valueAttributes!['style'] as XFAStyle;
      valueStyle['display'] = 'flex';
      valueStyle['flexDirection'] = 'column';
      switch (para['vAlign']) {
        case 'top':
          valueStyle['justifyContent'] = 'start';
        case 'bottom':
          valueStyle['justifyContent'] = 'end';
        case 'middle':
          valueStyle['justifyContent'] = 'center';
      }

      final paraStyle = para.$toStyle() as XFAStyle;
      for (final MapEntry(:key, value: val) in paraStyle.entries) {
        if (!valueStyle.containsKey(key)) {
          valueStyle[key] = val;
        }
      }
    }
  }
}

void setFontFamily(
  XFAFontDescription xfaFont,
  XFAObject node,
  FontFinder? fontFinder,
  XFAStyle style,
) {
  if (fontFinder == null) {
    // The font cannot be found in the pdf so use the default one.
    style.remove('fontFamily');
    return;
  }

  final name = stripQuotes(xfaFont.typeface ?? '');
  style['fontFamily'] = '"$name"';

  final typeface = fontFinder.find(name);
  if (typeface != null) {
    final fontFamily = typeface.regular?.cssFontInfo.fontFamily;
    if (fontFamily != null && fontFamily != name) {
      style['fontFamily'] = '"$fontFamily"';
    }

    final para = _getCurrentPara(node);
    if (para != null && para['lineHeight'] != '') {
      return;
    }

    if (jsTruthy(style['lineHeight'])) {
      // Already something so don't overwrite.
      return;
    }

    final pdfFont = selectFont(xfaFont, typeface);
    if (pdfFont != null) {
      final lineHeight = pdfFont.lineHeight;
      style['lineHeight'] =
          lineHeight == null ? double.nan : math.max(1.2, lineHeight);
    }
  }
}

/// Upstream `new URL(...).href`: an URL with an authority and no path gets a
/// trailing slash.
String _href(Uri url) {
  if (url.hasAuthority && url.path.isEmpty) {
    return url.replace(path: '/').toString();
  }
  return url.toString();
}

String? fixURL(String? str) {
  final absoluteUrl = createValidAbsoluteUrl(str, null, true, true);
  return absoluteUrl != null ? _href(absoluteUrl) : null;
}
