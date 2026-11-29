// Copyright 2021 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:convert';
import 'dart:core';
import 'dart:core' as core;
import 'dart:math' as math;
import 'dart:typed_data';

import '../../shared/js_compat.dart';
import '../../shared/util.dart';
import 'builder.dart';
import 'fonts.dart';
import 'html_utils.dart';
import 'layout.dart';
import 'namespaces.dart';
import 'som.dart';
import 'utils.dart';
import 'xfa_object.dart';

final int _nsId = NamespaceIds.template.id;
const String _svgNs = 'http://www.w3.org/2000/svg';

// In case of lr-tb (and rl-tb) layouts, we try:
//  - to put the container at the end of a line
//  - and if it fails we try on the next line.
// If both tries failed then it's up to the parent
// to handle the situation.
const int _maxAttemptsForLrtbLayout = 2;

// It's possible to have a bug in the layout and so as
// a consequence we could loop for ever in Template::toHTML()
// so in order to avoid that (and avoid a OOM crash) we break
// the loop after having MAX_EMPTY_PAGES empty pages.
const int _maxEmptyPages = 3;

// Default value to start with for the tabIndex property.
const int _defaultTabIndex = 5000;

final RegExp _headingPattern = RegExp(r'^H(\d+)$');

// Allowed mime types for images
const Set<String> _mimes = {
  'image/gif',
  'image/jpeg',
  'image/jpg',
  'image/pjpeg',
  'image/png',
  'image/apng',
  'image/x-png',
  'image/bmp',
  'image/x-ms-bmp',
  'image/tiff',
  'image/tif',
  'application/octet-stream',
};

const List<(List<int>, String)> _imagesHeaders = [
  ([0x42, 0x4d], 'image/bmp'),
  ([0xff, 0xd8, 0xff], 'image/jpeg'),
  ([0x49, 0x49, 0x2a, 0x00], 'image/tiff'),
  ([0x4d, 0x4d, 0x00, 0x2a], 'image/tiff'),
  ([0x47, 0x49, 0x46, 0x38, 0x39, 0x61], 'image/gif'),
  ([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], 'image/png'),
];

/// Upstream `getInteger({data, defaultValue: "", validate: x => true})`:
/// the default value isn't an integer.
Object _getIntegerOr(
  String? data,
  Object defaultValue, [
  bool Function(int x)? validate,
]) {
  const sentinel = -9007199254740991;
  final n = getInteger(
    data: data,
    defaultValue: sentinel,
    validate: validate ?? (x) => true,
  );
  return n == sentinel ? defaultValue : n;
}

/// `node.foo` for a numeric (or `""`) property: returns `null` for `""`.
double? _num(Object? value) => value is num ? value.toDouble() : null;

({double w, double h}) _getBorderDims(XFAObject? node) {
  final border = node?['border'];
  if (border is! Border) {
    return (w: 0, h: 0);
  }

  final borderExtra = border.$getExtra();
  final widths = borderExtra.widths!;
  final insets = borderExtra.insets!;
  return (
    w: widths[0] + widths[2] + insets[0] + insets[2],
    h: widths[1] + widths[3] + insets[1] + insets[3],
  );
}

bool _hasMargin(XFAObject? node) {
  final margin = node?['margin'];
  return margin is Margin &&
      (margin.topInset != 0 ||
          margin.rightInset != 0 ||
          margin.bottomInset != 0 ||
          margin.leftInset != 0);
}

void _setValue(XFAObject templateNode, Object? value) {
  var nodeValue = templateNode['value'] as Value?;
  if (nodeValue == null) {
    nodeValue = Value(XFAAttributes());
    templateNode.$appendChild(nodeValue);
    templateNode['value'] = nodeValue;
  }
  nodeValue.$setValue(value);
}

Iterable<XFAObject> _getContainedChildren(XFAObject node) sync* {
  for (final child in node.$getChildren()) {
    if (child is SubformSet) {
      yield* child.$getContainedChildren();
      continue;
    }
    yield child;
  }
}

bool _isRequired(XFAObject node) {
  final validate = node['validate'];
  return validate is Validate && validate.nullTest == 'error';
}

void _setTabIndex(XFAObject? node) {
  while (node != null) {
    final traversal = node['traversal'];
    if (traversal is! Traversal) {
      node.$tabIndex = node.$getParent()?.$tabIndex;
      return;
    }

    if (jsTruthy(node.$tabIndex)) {
      return;
    }

    Traverse? next;
    for (final child in traversal.$getChildren()) {
      if (child is Traverse && child.operation == 'next') {
        next = child;
        break;
      }
    }

    if (next == null || next.ref.isEmpty) {
      node.$tabIndex = node.$getParent()?.$tabIndex;
      return;
    }

    final root = node.$getTemplateRoot();
    node.$tabIndex = root.$tabIndex = (root.$tabIndex ?? 0) + 1;

    final ref = (root as Template).$searchNode(next.ref, node);
    if (ref == null) {
      return;
    }

    final first = ref[0];
    node = first is XFAObject ? first : null;
  }
}

void _applyAssist(XFAObject obj, XFAHtml attributes) {
  final assist = obj['assist'];
  if (assist is Assist) {
    final assistTitle = assist.$toHTMLTitle();
    if (assistTitle != null) {
      attributes['title'] = assistTitle;
    }
    final role = assist.role;
    final match = _headingPattern.firstMatch(role);
    if (match != null) {
      const ariaRole = 'heading';
      final ariaLevel = match.group(1);
      attributes['role'] = ariaRole;
      attributes['aria-level'] = ariaLevel;
    }
  }
  // XXX: We could end up in a situation where the obj has a heading role and
  // is also a table. For now prioritize the table role.
  if (obj['layout'] == 'table') {
    attributes['role'] = 'table';
  } else if (obj['layout'] == 'row') {
    attributes['role'] = 'row';
  } else {
    final parent = obj.$getParent();
    if (parent?['layout'] == 'row') {
      final parentAssist = parent!['assist'];
      attributes['role'] = parentAssist is Assist && parentAssist.role == 'TH'
          ? 'columnheader'
          : 'cell';
    }
  }
}

String? _ariaLabel(XFAObject obj) {
  final assist = obj['assist'];
  if (assist is! Assist) {
    return null;
  }
  final speak = assist.speak;
  if (speak != null && speak.$content != '') {
    return speak.$content as String?;
  }
  final toolTip = assist.toolTip;
  if (toolTip != null) {
    return toolTip.$content as String?;
  }
  // TODO: support finding the related caption element. See xfa_bug1718037.pdf
  // for an example.
  return null;
}

HTMLResult _valueToHtml(String value) {
  return HTMLResult.withSuccess(<String, Object?>{
    'name': 'div',
    'attributes': <String, Object?>{
      'class': <String>['xfaRich'],
      'style': <String, Object?>{},
    },
    'children': <Object?>[
      <String, Object?>{
        'name': 'span',
        'attributes': <String, Object?>{
          'style': <String, Object?>{},
        },
        'value': value,
      },
    ],
  });
}

void _setFirstUnsplittable(XFAObject node) {
  final root = node.$getTemplateRoot();
  if (root.$extra!.firstUnsplittable == null) {
    root.$extra!.firstUnsplittable = node;
    root.$extra!.noLayoutFailure = true;
  }
}

void _unsetFirstUnsplittable(XFAObject node) {
  final root = node.$getTemplateRoot();
  if (identical(root.$extra!.firstUnsplittable, node)) {
    root.$extra!.noLayoutFailure = false;
  }
}

/// Common interface of `breakBefore` and `breakAfter`.
abstract interface class _BreakNode implements XFAObject {
  String get targetType;
  String get target;
  int get startNew;
}

bool _handleBreak(_BreakNode node) {
  if (node.$extra != null) {
    return false;
  }

  final extra = node.$extra = XFAExtra();

  if (node.targetType == 'auto') {
    return false;
  }

  final root = node.$getTemplateRoot() as Template;
  XFAObject? target;
  if (node.target.isNotEmpty) {
    final found = root.$searchNode(node.target, node.$getParent());
    if (found == null) {
      return false;
    }
    final first = found[0];
    target = first is XFAObject ? first : null;
  }

  final currentPageArea = root.$extra!.currentPageArea as PageArea?;
  final currentContentArea = root.$extra!.currentContentArea;

  if (node.targetType == 'pageArea') {
    if (target is! PageArea) {
      target = null;
    }

    if (node.startNew != 0) {
      extra.target = target ?? currentPageArea;
      return true;
    } else if (target != null && !identical(target, currentPageArea)) {
      extra.target = target;
      return true;
    }

    return false;
  }

  if (target is! ContentArea) {
    target = null;
  }

  final pageArea = target?.$getParent() as PageArea?;

  int index;
  var nextPageArea = pageArea;
  if (node.startNew != 0) {
    // startNew === 1 so we must create a new container (pageArea or
    // contentArea).
    if (target != null) {
      final contentAreas = pageArea!.contentArea.children;
      final indexForCurrent = contentAreas.indexWhere(
        (area) => identical(area, currentContentArea),
      );
      final indexForTarget = contentAreas.indexOf(target as ContentArea);
      if (indexForCurrent != -1 && indexForCurrent < indexForTarget) {
        // The next container is after the current container so
        // we can stay on the same page.
        nextPageArea = null;
      }
      index = indexForTarget - 1;
    } else {
      index = currentPageArea!.contentArea.children.indexWhere(
        (area) => identical(area, currentContentArea),
      );
    }
  } else if (target != null && !identical(target, currentContentArea)) {
    final contentAreas = pageArea!.contentArea.children;
    index = contentAreas.indexOf(target as ContentArea) - 1;
    nextPageArea = identical(pageArea, currentPageArea) ? null : pageArea;
  } else {
    return false;
  }

  extra.target = nextPageArea;
  extra.index = index;
  return true;
}

void _handleOverflow(
  XFAObject node,
  XFAObject extraNode,
  XFAAvailableSpace? space,
) {
  final root = node.$getTemplateRoot();
  final saved = root.$extra!.noLayoutFailure;
  final savedMethod = extraNode.subformParentOverride;

  // Replace $getSubformParent to emulate that extraNode is just
  // under node.
  extraNode.subformParentOverride = () => node;

  root.$extra!.noLayoutFailure = true;
  final res = extraNode.$toHTML(space);
  node.$addHTML(res.html, res.bbox);
  root.$extra!.noLayoutFailure = saved;
  extraNode.subformParentOverride = savedMethod;
}

bool _startsWith(Uint8List buffer, List<int> header) {
  for (var i = 0; i < header.length; i++) {
    if (buffer[i] != header[i]) {
      return false;
    }
  }
  return true;
}

/// Upstream `new Date(str)`; `null` stands for an invalid date.
core.DateTime? _parseDate(String str) => core.DateTime.tryParse(str);

/// Port of `recoverJsURL` (core_utils.js).
({String url, bool newWindow})? _recoverJsURL(String str) {
  // Attempt to recover valid URLs from `JS` entries with certain
  // white-listed formats:
  //  - window.open('http://example.com')
  //  - app.launchURL('http://example.com', true)
  //  - xfa.host.gotoURL('http://example.com')
  const urlOpenMethods = ['app.launchURL', 'window.open', 'xfa.host.gotoURL'];
  final regex = RegExp(
    r'^\s*(' +
        urlOpenMethods.join('|').replaceAll('.', r'\.') +
        r''')\((?:'|")([^'"]*)(?:'|")(?:,\s*(\w+)\)|\))''',
    caseSensitive: false,
  );

  final jsUrl = regex.firstMatch(str);
  final url = jsUrl?.group(2);
  if (url != null && url.isNotEmpty) {
    return (
      url: url,
      newWindow: jsUrl!.group(1) == 'app.launchURL' && jsUrl.group(3) == 'true',
    );
  }

  return null;
}

class AppearanceFilter extends StringObject {
  AppearanceFilter(XFAAttributes attributes)
      : super(_nsId, 'appearanceFilter') {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  AppearanceFilter $createInstance() => AppearanceFilter(XFAAttributes());
}

class Arc extends XFAObject {
  Arc(XFAAttributes attributes) : super(_nsId, 'arc', hasChildren: true) {
    this['circular'] = getInteger(
        data: attributes['circular'], defaultValue: 0, validate: (x) => x == 1);
    this['hand'] =
        getStringOption(attributes['hand'], ['even', 'left', 'right']);
    this['id'] = attributes['id'] ?? '';
    this['startAngle'] = getFloat(
        data: attributes['startAngle'], defaultValue: 0, validate: (x) => true);
    this['sweepAngle'] = getFloat(
        data: attributes['sweepAngle'],
        defaultValue: 360,
        validate: (x) => true);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['edge'] = null;
    this['fill'] = null;
  }

  int get circular => prop('circular');
  String get hand => prop('hand');
  String get id => prop('id');
  double get startAngle => prop('startAngle');
  double get sweepAngle => prop('sweepAngle');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Edge? get edge => prop('edge');
  Fill? get fill => prop('fill');

  @override
  Arc $createInstance() => Arc(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final edge = this.edge ?? Edge(XFAAttributes());
    final edgeStyle = edge.$toStyle();
    final style = <String, Object?>{};
    final fill = this.fill;
    if (fill?.presence == 'visible') {
      style.addAll(fill!.$toStyle());
    } else {
      style['fill'] = 'transparent';
    }
    style['strokeWidth'] = measureToString(
      edge.presence == 'visible' ? edge.thickness : 0,
    );
    style['stroke'] = edgeStyle['color'];
    XFAHtml arc;
    final attributes = <String, Object?>{
      'xmlns': _svgNs,
      'style': <String, Object?>{
        'width': '100%',
        'height': '100%',
        'overflow': 'visible',
      },
    };

    if (sweepAngle == 360) {
      arc = <String, Object?>{
        'name': 'ellipse',
        'attributes': <String, Object?>{
          'xmlns': _svgNs,
          'cx': '50%',
          'cy': '50%',
          'rx': '50%',
          'ry': '50%',
          'style': style,
        },
      };
    } else {
      final startAngle = (this.startAngle * math.pi) / 180;
      final sweepAngle = (this.sweepAngle * math.pi) / 180;
      final largeArc = this.sweepAngle > 180 ? 1 : 0;
      final x1 = 50 * (1 + math.cos(startAngle));
      final y1 = 50 * (1 - math.sin(startAngle));
      final x2 = 50 * (1 + math.cos(startAngle + sweepAngle));
      final y2 = 50 * (1 - math.sin(startAngle + sweepAngle));

      arc = <String, Object?>{
        'name': 'path',
        'attributes': <String, Object?>{
          'xmlns': _svgNs,
          'd': 'M ${jsNumberToString(x1)} ${jsNumberToString(y1)} '
              'A 50 50 0 $largeArc 0 '
              '${jsNumberToString(x2)} ${jsNumberToString(y2)}',
          'vectorEffect': 'non-scaling-stroke',
          'style': style,
        },
      };

      attributes.addAll(<String, Object?>{
        'viewBox': '0 0 100 100',
        'preserveAspectRatio': 'none',
      });
    }

    final svg = <String, Object?>{
      'name': 'svg',
      'children': <Object?>[arc],
      'attributes': attributes,
    };

    final parent = $getParent()!.$getParent();
    if (_hasMargin(parent)) {
      return HTMLResult.withSuccess(<String, Object?>{
        'name': 'div',
        'attributes': <String, Object?>{
          'style': <String, Object?>{
            'display': 'inline',
            'width': '100%',
            'height': '100%',
          },
        },
        'children': <Object?>[svg],
      });
    }

    (attributes['style'] as XFAStyle)['position'] = 'absolute';
    return HTMLResult.withSuccess(svg);
  }
}

class Area extends XFAObject {
  Area(XFAAttributes attributes) : super(_nsId, 'area', hasChildren: true) {
    this['colSpan'] = getInteger(
        data: attributes['colSpan'],
        defaultValue: 1,
        validate: (n) => n >= 1 || n == -1);
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['relevant'] = getRelevant(attributes['relevant']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['x'] = getMeasurement(attributes['x'], '0pt');
    this['y'] = getMeasurement(attributes['y'], '0pt');
    this['desc'] = null;
    this['extras'] = null;
    this['area'] = XFAObjectArray<Area>();
    this['draw'] = XFAObjectArray<Draw>();
    this['exObject'] = XFAObjectArray<ExObject>();
    this['exclGroup'] = XFAObjectArray<ExclGroup>();
    this['field'] = XFAObjectArray<Field>();
    this['subform'] = XFAObjectArray<Subform>();
    this['subformSet'] = XFAObjectArray<SubformSet>();
  }

  int get colSpan => prop('colSpan');
  String get id => prop('id');
  String get name => prop('name');
  List<XFARelevant> get relevant => prop('relevant');
  String get use => prop('use');
  String get usehref => prop('usehref');
  double get x => prop('x');
  double get y => prop('y');
  Desc? get desc => prop('desc');
  Extras? get extras => prop('extras');
  XFAObjectArray<Area> get area => prop('area');
  XFAObjectArray<Draw> get draw => prop('draw');
  XFAObjectArray<ExObject> get exObject => prop('exObject');
  XFAObjectArray<ExclGroup> get exclGroup => prop('exclGroup');
  XFAObjectArray<Field> get field => prop('field');
  XFAObjectArray<Subform> get subform => prop('subform');
  XFAObjectArray<SubformSet> get subformSet => prop('subformSet');

  @override
  Area $createInstance() => Area(XFAAttributes());

  @override
  Iterable<XFAObject> $getContainedChildren() sync* {
    // This function is overriden in order to fake that subforms under
    // this set are in fact under parent subform.
    yield* _getContainedChildren(this);
  }

  @override
  bool $isTransparent() => true;

  @override
  bool $isBindable() => true;

  @override
  void $addHTML(Object? html, List<double>? bbox) {
    final [x, y, w, h] = bbox!;
    final extra = $extra!;
    extra.width = math.max(extra.width, x + w);
    extra.height = math.max(extra.height, y + h);

    extra.children.add(html);
  }

  @override
  XFAAvailableSpace? $getAvailableSpace() => $extra!.availableSpace;

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: incomplete.
    final style = toStyle(this, ['position']);
    final attributes = <String, Object?>{
      'style': style,
      'id': $uid,
      'class': <String>['xfaArea'],
    };

    if (isPrintOnly(this)) {
      (attributes['class'] as List<String>).add('xfaPrintOnly');
    }

    if (name.isNotEmpty) {
      attributes['xfaName'] = name;
    }

    final children = <Object?>[];
    $extra = XFAExtra()
      ..children = children
      ..width = 0
      ..height = 0
      ..availableSpace = availableSpace;

    final result = $childrenToHTML(
      filter: {
        'area',
        'draw',
        'field',
        'exclGroup',
        'subform',
        'subformSet',
      },
      include: true,
    );

    if (!result.success) {
      if (result.isBreak()) {
        return result;
      }
      // Nothing to propose for the element which doesn't fit the
      // available space.
      $extra = null;
      return HTMLResult.failure;
    }

    style['width'] = measureToString($extra!.width);
    style['height'] = measureToString($extra!.height);

    final html = <String, Object?>{
      'name': 'div',
      'attributes': attributes,
      'children': children,
    };

    final bbox = [x, y, $extra!.width, $extra!.height];
    $extra = null;

    return HTMLResult.withSuccess(html, bbox);
  }
}

class Assist extends XFAObject {
  Assist(XFAAttributes attributes) : super(_nsId, 'assist', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['role'] = attributes['role'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['speak'] = null;
    this['toolTip'] = null;
  }

  String get id => prop('id');
  String get role => prop('role');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Speak? get speak => prop('speak');
  ToolTip? get toolTip => prop('toolTip');

  @override
  Assist $createInstance() => Assist(XFAAttributes());

  /// Upstream `Assist[$toHTML]()` which returns the tooltip (a string) and
  /// not a [HTMLResult].
  String? $toHTMLTitle() {
    final content = toolTip?.$content;
    return jsTruthy(content) ? content as String : null;
  }
}

class Barcode extends XFAObject {
  Barcode(XFAAttributes attributes)
      : super(_nsId, 'barcode', hasChildren: true) {
    this['charEncoding'] = getKeyword(
      data: attributes['charEncoding']?.toLowerCase() ?? '',
      defaultValue: '',
      validate: (k) =>
          [
            'utf-8',
            'big-five',
            'fontspecific',
            'gbk',
            'gb-18030',
            'gb-2312',
            'ksc-5601',
            'none',
            'shift-jis',
            'ucs-2',
            'utf-16',
          ].contains(k) ||
          RegExp(r'iso-8859-\d{2}').hasMatch(k),
    );
    this['checksum'] = getStringOption(attributes['checksum'], [
      'none',
      '1mod10',
      '1mod10_1mod11',
      '2mod10',
      'auto',
    ]);
    this['dataColumnCount'] = getInteger(
        data: attributes['dataColumnCount'],
        defaultValue: -1,
        validate: (x) => x >= 0);
    this['dataLength'] = getInteger(
        data: attributes['dataLength'],
        defaultValue: -1,
        validate: (x) => x >= 0);
    this['dataPrep'] = getStringOption(attributes['dataPrep'], [
      'none',
      'flateCompress',
    ]);
    this['dataRowCount'] = getInteger(
        data: attributes['dataRowCount'],
        defaultValue: -1,
        validate: (x) => x >= 0);
    this['endChar'] = attributes['endChar'] ?? '';
    this['errorCorrectionLevel'] = getInteger(
        data: attributes['errorCorrectionLevel'],
        defaultValue: -1,
        validate: (x) => x >= 0 && x <= 8);
    this['id'] = attributes['id'] ?? '';
    this['moduleHeight'] = getMeasurement(attributes['moduleHeight'], '5mm');
    this['moduleWidth'] = getMeasurement(attributes['moduleWidth'], '0.25mm');
    this['printCheckDigit'] = getInteger(
        data: attributes['printCheckDigit'],
        defaultValue: 0,
        validate: (x) => x == 1);
    this['rowColumnRatio'] = getRatio(attributes['rowColumnRatio']);
    this['startChar'] = attributes['startChar'] ?? '';
    this['textLocation'] = getStringOption(attributes['textLocation'], [
      'below',
      'above',
      'aboveEmbedded',
      'belowEmbedded',
      'none',
    ]);
    this['truncate'] = getInteger(
        data: attributes['truncate'], defaultValue: 0, validate: (x) => x == 1);
    this['type'] = getStringOption(
      attributes['type']?.toLowerCase() ?? '',
      [
        'aztec',
        'codabar',
        'code2of5industrial',
        'code2of5interleaved',
        'code2of5matrix',
        'code2of5standard',
        'code3of9',
        'code3of9extended',
        'code11',
        'code49',
        'code93',
        'code128',
        'code128a',
        'code128b',
        'code128c',
        'code128sscc',
        'datamatrix',
        'ean8',
        'ean8add2',
        'ean8add5',
        'ean13',
        'ean13add2',
        'ean13add5',
        'ean13pwcd',
        'fim',
        'logmars',
        'maxicode',
        'msi',
        'pdf417',
        'pdf417macro',
        'plessey',
        'postauscust2',
        'postauscust3',
        'postausreplypaid',
        'postausstandard',
        'postukrm4scc',
        'postusdpbc',
        'postusimb',
        'postusstandard',
        'postus5zip',
        'qrcode',
        'rfid',
        'rss14',
        'rss14expanded',
        'rss14limited',
        'rss14stacked',
        'rss14stackedomni',
        'rss14truncated',
        'telepen',
        'ucc128',
        'ucc128random',
        'ucc128sscc',
        'upca',
        'upcaadd2',
        'upcaadd5',
        'upcapwcd',
        'upce',
        'upceadd2',
        'upceadd5',
        'upcean2',
        'upcean5',
        'upsmaxicode',
      ],
    );
    this['upsMode'] = getStringOption(attributes['upsMode'], [
      'usCarrier',
      'internationalCarrier',
      'secureSymbol',
      'standardSymbol',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['wideNarrowRatio'] = getRatio(attributes['wideNarrowRatio']);
    this['encrypt'] = null;
    this['extras'] = null;
  }

  String get charEncoding => prop('charEncoding');
  String get checksum => prop('checksum');
  int get dataColumnCount => prop('dataColumnCount');
  int get dataLength => prop('dataLength');
  String get dataPrep => prop('dataPrep');
  int get dataRowCount => prop('dataRowCount');
  String get endChar => prop('endChar');
  int get errorCorrectionLevel => prop('errorCorrectionLevel');
  String get id => prop('id');
  double get moduleHeight => prop('moduleHeight');
  double get moduleWidth => prop('moduleWidth');
  int get printCheckDigit => prop('printCheckDigit');
  XFARatio get rowColumnRatio => prop('rowColumnRatio');
  String get startChar => prop('startChar');
  String get textLocation => prop('textLocation');
  int get truncate => prop('truncate');
  String get type => prop('type');
  String get upsMode => prop('upsMode');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFARatio get wideNarrowRatio => prop('wideNarrowRatio');
  Encrypt? get encrypt => prop('encrypt');
  Extras? get extras => prop('extras');

  @override
  Barcode $createInstance() => Barcode(XFAAttributes());
}

class Bind extends XFAObject {
  Bind(XFAAttributes attributes) : super(_nsId, 'bind', hasChildren: true) {
    this['match'] = getStringOption(attributes['match'], [
      'once',
      'dataRef',
      'global',
      'none',
    ]);
    this['ref'] = attributes['ref'] ?? '';
    this['picture'] = null;
  }

  String get match => prop('match');
  String get ref => prop('ref');
  Picture? get picture => prop('picture');

  @override
  Bind $createInstance() => Bind(XFAAttributes());
}

class BindItems extends XFAObject {
  BindItems(XFAAttributes attributes) : super(_nsId, 'bindItems') {
    this['connection'] = attributes['connection'] ?? '';
    this['labelRef'] = attributes['labelRef'] ?? '';
    this['ref'] = attributes['ref'] ?? '';
    this['valueRef'] = attributes['valueRef'] ?? '';
  }

  String get connection => prop('connection');
  String get labelRef => prop('labelRef');
  String get ref => prop('ref');
  String get valueRef => prop('valueRef');

  @override
  BindItems $createInstance() => BindItems(XFAAttributes());
}

class Bookend extends XFAObject {
  Bookend(XFAAttributes attributes) : super(_nsId, 'bookend') {
    this['id'] = attributes['id'] ?? '';
    this['leader'] = attributes['leader'] ?? '';
    this['trailer'] = attributes['trailer'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get leader => prop('leader');
  String get trailer => prop('trailer');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Bookend $createInstance() => Bookend(XFAAttributes());
}

class BooleanElement extends Option01 {
  BooleanElement(XFAAttributes attributes) : super(_nsId, 'boolean') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  BooleanElement $createInstance() => BooleanElement(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    return _valueToHtml($content == 1 ? '1' : '0');
  }
}

class Border extends XFAObject {
  Border(XFAAttributes attributes) : super(_nsId, 'border', hasChildren: true) {
    this['break'] = getStringOption(attributes['break'], ['close', 'open']);
    this['hand'] =
        getStringOption(attributes['hand'], ['even', 'left', 'right']);
    this['id'] = attributes['id'] ?? '';
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['relevant'] = getRelevant(attributes['relevant']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['corner'] = XFAObjectArray<Corner>(4);
    this['edge'] = XFAObjectArray<Edge>(4);
    this['extras'] = null;
    this['fill'] = null;
    this['margin'] = null;
  }

  String get break_ => prop('break');
  String get hand => prop('hand');
  String get id => prop('id');
  String get presence => prop('presence');
  List<XFARelevant> get relevant => prop('relevant');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<Corner> get corner => prop('corner');
  XFAObjectArray<Edge> get edge => prop('edge');
  Extras? get extras => prop('extras');
  Fill? get fill => prop('fill');
  Margin? get margin => prop('margin');

  @override
  Border $createInstance() => Border(XFAAttributes());

  XFAExtra $getExtra() {
    var extra = $extra;
    if (extra == null) {
      final edges = List<Edge>.of(edge.children);
      if (edges.length < 4) {
        final defaultEdge =
            edges.isNotEmpty ? edges.last : Edge(XFAAttributes());
        for (var i = edges.length; i < 4; i++) {
          edges.add(defaultEdge);
        }
      }

      final widths = edges.map((edge) => edge.thickness).toList();
      final insets = <double>[0, 0, 0, 0];
      final margin = this.margin;
      if (margin != null) {
        insets[0] = margin.topInset;
        insets[1] = margin.rightInset;
        insets[2] = margin.bottomInset;
        insets[3] = margin.leftInset;
      }
      extra = $extra = XFAExtra()
        ..widths = widths
        ..insets = insets
        ..edges = edges;
    }
    return extra;
  }

  @override
  XFAStyle $toStyle([Object? arg]) {
    // TODO: incomplete (hand).
    final edges = $getExtra().edges!.cast<Edge>();
    final edgeStyles = edges.map((node) {
      final style = node.$toStyle();
      if (!jsTruthy(style['color'])) {
        style['color'] = '#000000';
      }
      return style;
    }).toList();

    final style = <String, Object?>{};
    final margin = this.margin;
    if (margin != null) {
      style.addAll(margin.$toStyle());
    }

    final fill = this.fill;
    if (fill?.presence == 'visible') {
      style.addAll(fill!.$toStyle());
    }

    if (corner.children.any((node) => node.radius != 0)) {
      final cornerStyles =
          corner.children.map((node) => node.$toStyle()).toList();
      if (cornerStyles.length == 2 || cornerStyles.length == 3) {
        final last = cornerStyles.last;
        for (var i = cornerStyles.length; i < 4; i++) {
          cornerStyles.add(last);
        }
      }

      style['borderRadius'] = cornerStyles.map((s) => s['radius']).join(' ');
    }

    switch (presence) {
      case 'invisible':
      case 'hidden':
        style['borderStyle'] = '';
      case 'inactive':
        style['borderStyle'] = 'none';
      default:
        style['borderStyle'] = edgeStyles.map((s) => s['style']).join(' ');
    }

    style['borderWidth'] = edgeStyles.map((s) => s['width']).join(' ');
    style['borderColor'] = edgeStyles.map((s) => s['color']).join(' ');

    return style;
  }
}

class Break extends XFAObject {
  Break(XFAAttributes attributes) : super(_nsId, 'break', hasChildren: true) {
    this['after'] = getStringOption(attributes['after'], [
      'auto',
      'contentArea',
      'pageArea',
      'pageEven',
      'pageOdd',
    ]);
    this['afterTarget'] = attributes['afterTarget'] ?? '';
    this['before'] = getStringOption(attributes['before'], [
      'auto',
      'contentArea',
      'pageArea',
      'pageEven',
      'pageOdd',
    ]);
    this['beforeTarget'] = attributes['beforeTarget'] ?? '';
    this['bookendLeader'] = attributes['bookendLeader'] ?? '';
    this['bookendTrailer'] = attributes['bookendTrailer'] ?? '';
    this['id'] = attributes['id'] ?? '';
    this['overflowLeader'] = attributes['overflowLeader'] ?? '';
    this['overflowTarget'] = attributes['overflowTarget'] ?? '';
    this['overflowTrailer'] = attributes['overflowTrailer'] ?? '';
    this['startNew'] = getInteger(
        data: attributes['startNew'], defaultValue: 0, validate: (x) => x == 1);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
  }

  String get after => prop('after');
  String get afterTarget => prop('afterTarget');
  String get before => prop('before');
  String get beforeTarget => prop('beforeTarget');
  String get bookendLeader => prop('bookendLeader');
  String get bookendTrailer => prop('bookendTrailer');
  String get id => prop('id');
  String get overflowLeader => prop('overflowLeader');
  String get overflowTarget => prop('overflowTarget');
  String get overflowTrailer => prop('overflowTrailer');
  int get startNew => prop('startNew');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');

  @override
  Break $createInstance() => Break(XFAAttributes());
}

class BreakAfter extends XFAObject implements _BreakNode {
  BreakAfter(XFAAttributes attributes)
      : super(_nsId, 'breakAfter', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['leader'] = attributes['leader'] ?? '';
    this['startNew'] = getInteger(
        data: attributes['startNew'], defaultValue: 0, validate: (x) => x == 1);
    this['target'] = attributes['target'] ?? '';
    this['targetType'] = getStringOption(attributes['targetType'], [
      'auto',
      'contentArea',
      'pageArea',
    ]);
    this['trailer'] = attributes['trailer'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['script'] = null;
  }

  String get id => prop('id');
  String get leader => prop('leader');
  @override
  int get startNew => prop('startNew');
  @override
  String get target => prop('target');
  @override
  String get targetType => prop('targetType');
  String get trailer => prop('trailer');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Script? get script => prop('script');

  @override
  BreakAfter $createInstance() => BreakAfter(XFAAttributes());
}

class BreakBefore extends XFAObject implements _BreakNode {
  BreakBefore(XFAAttributes attributes)
      : super(_nsId, 'breakBefore', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['leader'] = attributes['leader'] ?? '';
    this['startNew'] = getInteger(
        data: attributes['startNew'], defaultValue: 0, validate: (x) => x == 1);
    this['target'] = attributes['target'] ?? '';
    this['targetType'] = getStringOption(attributes['targetType'], [
      'auto',
      'contentArea',
      'pageArea',
    ]);
    this['trailer'] = attributes['trailer'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['script'] = null;
  }

  String get id => prop('id');
  String get leader => prop('leader');
  @override
  int get startNew => prop('startNew');
  @override
  String get target => prop('target');
  @override
  String get targetType => prop('targetType');
  String get trailer => prop('trailer');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Script? get script => prop('script');

  @override
  BreakBefore $createInstance() => BreakBefore(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    $extra = XFAExtra();
    return HTMLResult.failure;
  }
}

class Button extends XFAObject {
  Button(XFAAttributes attributes) : super(_nsId, 'button', hasChildren: true) {
    this['highlight'] = getStringOption(attributes['highlight'], [
      'inverted',
      'none',
      'outline',
      'push',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
  }

  String get highlight => prop('highlight');
  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');

  @override
  Button $createInstance() => Button(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: highlight.

    final parent = $getParent()!;
    final grandpa = parent.$getParent()!;
    final htmlButton = <String, Object?>{
      'name': 'button',
      'attributes': <String, Object?>{
        'id': $uid,
        'class': <String>['xfaButton'],
        'style': <String, Object?>{},
      },
      'children': <Object?>[],
    };

    final events = grandpa['event'];
    for (final event in events is XFAObjectArray<Event>
        ? events.children
        : const <Event>[]) {
      // if (true) break;
      final script = event.script;
      if (event.activity != 'click' || script == null) {
        continue;
      }
      final jsURL = _recoverJsURL(script.$content as String);
      if (jsURL == null) {
        continue;
      }
      final href = fixURL(jsURL.url);
      if (href == null) {
        continue;
      }

      // we've an url so generate a <a>
      (htmlButton['children'] as List<Object?>).add(<String, Object?>{
        'name': 'a',
        'attributes': <String, Object?>{
          'id': 'link${$uid}',
          'href': href,
          'newWindow': jsURL.newWindow,
          'class': <String>['xfaLink'],
          'style': <String, Object?>{},
        },
        'children': <Object?>[],
      });
    }

    return HTMLResult.withSuccess(htmlButton);
  }
}

class Calculate extends XFAObject {
  Calculate(XFAAttributes attributes)
      : super(_nsId, 'calculate', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['override'] = getStringOption(attributes['override'], [
      'disabled',
      'error',
      'ignore',
      'warning',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['message'] = null;
    this['script'] = null;
  }

  String get id => prop('id');
  String get override_ => prop('override');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  Message? get message => prop('message');
  Script? get script => prop('script');

  @override
  Calculate $createInstance() => Calculate(XFAAttributes());
}

class Caption extends XFAObject {
  Caption(XFAAttributes attributes)
      : super(_nsId, 'caption', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['placement'] = getStringOption(attributes['placement'], [
      'left',
      'bottom',
      'inline',
      'right',
      'top',
    ]);
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['reserve'] = getMeasurement(attributes['reserve']).ceilToDouble();
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['font'] = null;
    this['margin'] = null;
    this['para'] = null;
    this['value'] = null;
  }

  String get id => prop('id');
  String get placement => prop('placement');
  String get presence => prop('presence');
  double get reserve => prop('reserve');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  Font? get font => prop('font');
  Margin? get margin => prop('margin');
  Para? get para => prop('para');
  Value? get value => prop('value');

  @override
  Caption $createInstance() => Caption(XFAAttributes());

  @override
  void $setValue(Object? value) {
    _setValue(this, value);
  }

  XFAExtra $getExtra(XFAAvailableSpace availableSpace) {
    var extra = $extra;
    if (extra == null) {
      var (:width, :height) = availableSpace;
      switch (placement) {
        case 'left':
        case 'right':
        case 'inline':
          width = reserve <= 0 ? width : reserve;
        case 'top':
        case 'bottom':
          height = reserve <= 0 ? height : reserve;
      }

      final res = layoutNode(this, (width: width, height: height));
      extra = $extra = XFAExtra()
        ..w = res.w
        ..h = res.h
        ..isBroken = res.isBroken;
    }
    return extra;
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: incomplete.
    final value = this.value;
    if (value == null) {
      return HTMLResult.empty;
    }

    $pushPara();
    final html = value.$toHTML(availableSpace).html;

    if (html == null) {
      $popPara();
      return HTMLResult.empty;
    }

    final savedReserve = reserve;
    if (reserve <= 0) {
      final extra = $getExtra(availableSpace!);
      switch (placement) {
        case 'left':
        case 'right':
        case 'inline':
          // Upstream can set a `null` reserve here.
          this['reserve'] = extra.w ?? double.nan;
        case 'top':
        case 'bottom':
          this['reserve'] = extra.h ?? double.nan;
      }
    }

    final children = <Object?>[];
    if (html is String) {
      children.add(<String, Object?>{
        'name': '#text',
        'value': html,
      });
    } else {
      children.add(html);
    }

    final style = toStyle(this, ['font', 'margin', 'visibility']);
    switch (placement) {
      case 'left':
      case 'right':
        if (reserve > 0) {
          style['width'] = measureToString(reserve);
        }
      case 'top':
      case 'bottom':
        if (reserve > 0) {
          style['height'] = measureToString(reserve);
        }
    }

    if (html is XFAHtml) {
      setPara(this, null, html);
    }
    $popPara();

    this['reserve'] = savedReserve;

    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'div',
      'attributes': <String, Object?>{
        'style': style,
        'class': <String>['xfaCaption'],
      },
      'children': children,
    });
  }
}

class Certificate extends StringObject {
  Certificate(XFAAttributes attributes) : super(_nsId, 'certificate') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Certificate $createInstance() => Certificate(XFAAttributes());
}

class Certificates extends XFAObject {
  Certificates(XFAAttributes attributes)
      : super(_nsId, 'certificates', hasChildren: true) {
    this['credentialServerPolicy'] = getStringOption(
        attributes['credentialServerPolicy'], ['optional', 'required']);
    this['id'] = attributes['id'] ?? '';
    this['url'] = attributes['url'] ?? '';
    this['urlPolicy'] = attributes['urlPolicy'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['encryption'] = null;
    this['issuers'] = null;
    this['keyUsage'] = null;
    this['oids'] = null;
    this['signing'] = null;
    this['subjectDNs'] = null;
  }

  String get credentialServerPolicy => prop('credentialServerPolicy');
  String get id => prop('id');
  String get url => prop('url');
  String get urlPolicy => prop('urlPolicy');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Encryption? get encryption => prop('encryption');
  Issuers? get issuers => prop('issuers');
  KeyUsage? get keyUsage => prop('keyUsage');
  Oids? get oids => prop('oids');
  Signing? get signing => prop('signing');
  SubjectDNs? get subjectDNs => prop('subjectDNs');

  @override
  Certificates $createInstance() => Certificates(XFAAttributes());
}

class CheckButton extends XFAObject {
  CheckButton(XFAAttributes attributes)
      : super(_nsId, 'checkButton', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['mark'] = getStringOption(attributes['mark'], [
      'default',
      'check',
      'circle',
      'cross',
      'diamond',
      'square',
      'star',
    ]);
    this['shape'] = getStringOption(attributes['shape'], ['square', 'round']);
    this['size'] = getMeasurement(attributes['size'], '10pt');
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['border'] = null;
    this['extras'] = null;
    this['margin'] = null;
  }

  String get id => prop('id');
  String get mark => prop('mark');
  String get shape => prop('shape');
  double get size => prop('size');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Border? get border => prop('border');
  Extras? get extras => prop('extras');
  Margin? get margin => prop('margin');

  @override
  CheckButton $createInstance() => CheckButton(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: border, shape and mark.

    final style = toStyle(this, ['margin']);
    final size = measureToString(this.size);

    style['width'] = style['height'] = size;

    String type;
    String className;
    String? groupId;
    final field = $getParent()!.$getParent()! as Field;
    final itemsHtml = field.items.children.isNotEmpty
        ? field.items.children[0].$toHTML().html
        : null;
    final items =
        itemsHtml is List && itemsHtml.isNotEmpty ? itemsHtml : const [];
    final exportedValue = (
      on: jsToString(items.isNotEmpty ? items[0] : 'on'),
      off: jsToString(items.length > 1 ? items[1] : 'off'),
    );

    final text = field.value?.$text() ?? '';
    final value = text.isNotEmpty ? text : 'off';
    final checked = value == exportedValue.on ? true : null;
    final container = field.$getSubformParent();
    final fieldId = field.$uid;
    String dataId;

    if (container is ExclGroup) {
      groupId = container.$uid;
      type = 'radio';
      className = 'xfaRadio';
      dataId = container.$data?.$uid ?? container.$uid;
    } else {
      type = 'checkbox';
      className = 'xfaCheckbox';
      dataId = field.$data?.$uid ?? field.$uid;
    }

    final inputAttributes = <String, Object?>{
      'class': <String>[className],
      'style': style,
      'fieldId': fieldId,
      'dataId': dataId,
      'type': type,
      'checked': checked,
      'xfaOn': exportedValue.on,
      'xfaOff': exportedValue.off,
      'aria-label': _ariaLabel(field),
      'aria-required': false,
    };
    final input = <String, Object?>{
      'name': 'input',
      'attributes': inputAttributes,
    };

    if (groupId != null) {
      inputAttributes['name'] = groupId;
    }

    if (_isRequired(field)) {
      inputAttributes['aria-required'] = true;
      inputAttributes['required'] = true;
    }

    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'label',
      'attributes': <String, Object?>{
        'class': <String>['xfaLabel'],
      },
      'children': <Object?>[input],
    });
  }
}

class ChoiceList extends XFAObject {
  ChoiceList(XFAAttributes attributes)
      : super(_nsId, 'choiceList', hasChildren: true) {
    this['commitOn'] =
        getStringOption(attributes['commitOn'], ['select', 'exit']);
    this['id'] = attributes['id'] ?? '';
    this['open'] = getStringOption(attributes['open'], [
      'userControl',
      'always',
      'multiSelect',
      'onEntry',
    ]);
    this['textEntry'] = getInteger(
        data: attributes['textEntry'],
        defaultValue: 0,
        validate: (x) => x == 1);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['border'] = null;
    this['extras'] = null;
    this['margin'] = null;
  }

  String get commitOn => prop('commitOn');
  String get id => prop('id');
  String get open => prop('open');
  int get textEntry => prop('textEntry');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Border? get border => prop('border');
  Extras? get extras => prop('extras');
  Margin? get margin => prop('margin');

  @override
  ChoiceList $createInstance() => ChoiceList(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: incomplete.
    final style = toStyle(this, ['border', 'margin']);
    final ui = $getParent()!;
    final field = ui.$getParent()! as Field;
    final fontSize = field.font?.size;
    final optionStyle = <String, Object?>{
      'fontSize':
          'calc(${jsNumberToString(jsTruthy(fontSize) ? fontSize! : 10)}px'
              ' * var(--total-scale-factor))',
    };
    final children = <Object?>[];

    if (field.items.children.isNotEmpty) {
      final items = field.items;
      var displayedIndex = 0;
      var saveIndex = 0;
      if (items.children.length == 2) {
        displayedIndex = items.children[0].save;
        saveIndex = 1 - displayedIndex;
      }
      final displayed =
          items.children[displayedIndex].$toHTML().html as List<String>;
      final values = items.children[saveIndex].$toHTML().html as List<String>;

      var selected = false;
      final text = field.value?.$text() ?? '';
      for (var i = 0, ii = displayed.length; i < ii; i++) {
        final value = i < values.length ? values[i] : null;
        final optionAttributes = <String, Object?>{
          'value': value != null && value.isNotEmpty ? value : displayed[i],
          'style': optionStyle,
        };
        final option = <String, Object?>{
          'name': 'option',
          'attributes': optionAttributes,
          'value': displayed[i],
        };
        if (value == text) {
          optionAttributes['selected'] = selected = true;
        }
        children.add(option);
      }

      if (!selected) {
        children.insert(0, <String, Object?>{
          'name': 'option',
          'attributes': <String, Object?>{
            'hidden': true,
            'selected': true,
          },
          'value': ' ',
        });
      }
    }

    final selectAttributes = <String, Object?>{
      'class': <String>['xfaSelect'],
      'fieldId': field.$uid,
      'dataId': field.$data?.$uid ?? field.$uid,
      'style': style,
      'aria-label': _ariaLabel(field),
      'aria-required': false,
    };

    if (_isRequired(field)) {
      selectAttributes['aria-required'] = true;
      selectAttributes['required'] = true;
    }

    if (open == 'multiSelect') {
      selectAttributes['multiple'] = true;
    }

    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'label',
      'attributes': <String, Object?>{
        'class': <String>['xfaLabel'],
      },
      'children': <Object?>[
        <String, Object?>{
          'name': 'select',
          'children': children,
          'attributes': selectAttributes,
        },
      ],
    });
  }
}

class Color extends XFAObject {
  Color(XFAAttributes attributes) : super(_nsId, 'color', hasChildren: true) {
    this['cSpace'] = getStringOption(attributes['cSpace'], ['SRGB']);
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['value'] =
        attributes.isSet('value') ? getColor(attributes['value']) : '';
    this['extras'] = null;
  }

  String get cSpace => prop('cSpace');
  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Object get value => prop('value');
  Extras? get extras => prop('extras');

  @override
  Color $createInstance() => Color(XFAAttributes());

  @override
  bool $hasSettableValue() => false;

  @override
  String? $toStyle([Object? arg]) {
    final value = this.value;
    return value is XFAColor
        ? Util.makeHexColor(value.r, value.g, value.b)
        : null;
  }
}

class Comb extends XFAObject {
  Comb(XFAAttributes attributes) : super(_nsId, 'comb') {
    this['id'] = attributes['id'] ?? '';
    this['numberOfCells'] = getInteger(
        data: attributes['numberOfCells'],
        defaultValue: 0,
        validate: (x) => x >= 0);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  int get numberOfCells => prop('numberOfCells');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Comb $createInstance() => Comb(XFAAttributes());
}

class Connect extends XFAObject {
  Connect(XFAAttributes attributes)
      : super(_nsId, 'connect', hasChildren: true) {
    this['connection'] = attributes['connection'] ?? '';
    this['id'] = attributes['id'] ?? '';
    this['ref'] = attributes['ref'] ?? '';
    this['usage'] = getStringOption(attributes['usage'], [
      'exportAndImport',
      'exportOnly',
      'importOnly',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['picture'] = null;
  }

  String get connection => prop('connection');
  String get id => prop('id');
  String get ref => prop('ref');
  String get usage => prop('usage');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Picture? get picture => prop('picture');

  @override
  Connect $createInstance() => Connect(XFAAttributes());
}

class ContentArea extends XFAObject {
  ContentArea(XFAAttributes attributes)
      : super(_nsId, 'contentArea', hasChildren: true) {
    this['h'] = getMeasurement(attributes['h']);
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['relevant'] = getRelevant(attributes['relevant']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['w'] = getMeasurement(attributes['w']);
    this['x'] = getMeasurement(attributes['x'], '0pt');
    this['y'] = getMeasurement(attributes['y'], '0pt');
    this['desc'] = null;
    this['extras'] = null;
  }

  double get h => prop('h');
  String get id => prop('id');
  String get name => prop('name');
  List<XFARelevant> get relevant => prop('relevant');
  String get use => prop('use');
  String get usehref => prop('usehref');
  double get w => prop('w');
  double get x => prop('x');
  double get y => prop('y');
  Desc? get desc => prop('desc');
  Extras? get extras => prop('extras');

  @override
  ContentArea $createInstance() => ContentArea(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: incomplete.
    final left = measureToString(x);
    final top = measureToString(y);

    final style = <String, Object?>{
      'left': left,
      'top': top,
      'width': measureToString(w),
      'height': measureToString(h),
    };

    final classNames = <String>['xfaContentarea'];

    if (isPrintOnly(this)) {
      classNames.add('xfaPrintOnly');
    }

    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'div',
      'children': <Object?>[],
      'attributes': <String, Object?>{
        'style': style,
        'class': classNames,
        'id': $uid,
      },
    });
  }
}

class Corner extends XFAObject {
  Corner(XFAAttributes attributes) : super(_nsId, 'corner', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['inverted'] = getInteger(
        data: attributes['inverted'], defaultValue: 0, validate: (x) => x == 1);
    this['join'] = getStringOption(attributes['join'], ['square', 'round']);
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['radius'] = getMeasurement(attributes['radius']);
    this['stroke'] = getStringOption(attributes['stroke'], [
      'solid',
      'dashDot',
      'dashDotDot',
      'dashed',
      'dotted',
      'embossed',
      'etched',
      'lowered',
      'raised',
    ]);
    this['thickness'] = getMeasurement(attributes['thickness'], '0.5pt');
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['color'] = null;
    this['extras'] = null;
  }

  String get id => prop('id');
  int get inverted => prop('inverted');
  String get join => prop('join');
  String get presence => prop('presence');
  double get radius => prop('radius');
  String get stroke => prop('stroke');
  double get thickness => prop('thickness');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Color? get color => prop('color');
  Extras? get extras => prop('extras');

  @override
  Corner $createInstance() => Corner(XFAAttributes());

  @override
  XFAStyle $toStyle([Object? arg]) {
    // In using CSS it's only possible to handle radius
    // (at least with basic css).
    // Is there a real use (interest ?) of all these properties ?
    // Maybe it's possible to implement them using svg and border-image...
    // TODO: implement all the missing properties.
    final style = toStyle(this, ['visibility']);
    style['radius'] = measureToString(join == 'square' ? 0 : radius);
    return style;
  }
}

class DateElement extends ContentObject {
  DateElement(XFAAttributes attributes) : super(_nsId, 'date') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  DateElement $createInstance() => DateElement(XFAAttributes());

  @override
  void $finalize() {
    final date = ($content as String).trim();
    $content = date.isNotEmpty ? _parseDate(date) : null;
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    return _valueToHtml($content != null ? $content.toString() : '');
  }
}

class DateTime extends ContentObject {
  DateTime(XFAAttributes attributes) : super(_nsId, 'dateTime') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  DateTime $createInstance() => DateTime(XFAAttributes());

  @override
  void $finalize() {
    final date = ($content as String).trim();
    $content = date.isNotEmpty ? _parseDate(date) : null;
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    return _valueToHtml($content != null ? $content.toString() : '');
  }
}

class DateTimeEdit extends XFAObject {
  DateTimeEdit(XFAAttributes attributes)
      : super(_nsId, 'dateTimeEdit', hasChildren: true) {
    this['hScrollPolicy'] = getStringOption(attributes['hScrollPolicy'], [
      'auto',
      'off',
      'on',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['picker'] = getStringOption(attributes['picker'], ['host', 'none']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['border'] = null;
    this['comb'] = null;
    this['extras'] = null;
    this['margin'] = null;
  }

  String get hScrollPolicy => prop('hScrollPolicy');
  String get id => prop('id');
  String get picker => prop('picker');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Border? get border => prop('border');
  Comb? get comb => prop('comb');
  Extras? get extras => prop('extras');
  Margin? get margin => prop('margin');

  @override
  DateTimeEdit $createInstance() => DateTimeEdit(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: incomplete.
    // When the picker is host we should use type=date for the input
    // but we need to put the buttons outside the text-field.
    final style = toStyle(this, ['border', 'font', 'margin']);
    final field = $getParent()!.$getParent()!;
    final attributes = <String, Object?>{
      'type': 'text',
      'fieldId': field.$uid,
      'dataId': field.$data?.$uid ?? field.$uid,
      'class': <String>['xfaTextfield'],
      'style': style,
      'aria-label': _ariaLabel(field),
      'aria-required': false,
    };
    final html = <String, Object?>{
      'name': 'input',
      'attributes': attributes,
    };

    if (_isRequired(field)) {
      attributes['aria-required'] = true;
      attributes['required'] = true;
    }

    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'label',
      'attributes': <String, Object?>{
        'class': <String>['xfaLabel'],
      },
      'children': <Object?>[html],
    });
  }
}

class Decimal extends ContentObject {
  Decimal(XFAAttributes attributes) : super(_nsId, 'decimal') {
    this['fracDigits'] = getInteger(
        data: attributes['fracDigits'], defaultValue: 2, validate: (x) => true);
    this['id'] = attributes['id'] ?? '';
    this['leadDigits'] = getInteger(
        data: attributes['leadDigits'],
        defaultValue: -1,
        validate: (x) => true);
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  int get fracDigits => prop('fracDigits');
  String get id => prop('id');
  int get leadDigits => prop('leadDigits');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Decimal $createInstance() => Decimal(XFAAttributes());

  @override
  void $finalize() {
    final number = jsParseFloat(($content as String).trim());
    $content = number.isNaN ? null : number;
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final content = $content;
    return _valueToHtml(content != null ? jsToString(content) : '');
  }
}

class DefaultUi extends XFAObject {
  DefaultUi(XFAAttributes attributes)
      : super(_nsId, 'defaultUi', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');

  @override
  DefaultUi $createInstance() => DefaultUi(XFAAttributes());
}

class Desc extends XFAObject {
  Desc(XFAAttributes attributes) : super(_nsId, 'desc', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['boolean'] = XFAObjectArray<BooleanElement>();
    this['date'] = XFAObjectArray<DateElement>();
    this['dateTime'] = XFAObjectArray<DateTime>();
    this['decimal'] = XFAObjectArray<Decimal>();
    this['exData'] = XFAObjectArray<ExData>();
    this['float'] = XFAObjectArray<Float>();
    this['image'] = XFAObjectArray<Image>();
    this['integer'] = XFAObjectArray<Integer>();
    this['text'] = XFAObjectArray<Text>();
    this['time'] = XFAObjectArray<Time>();
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<BooleanElement> get boolean => prop('boolean');
  XFAObjectArray<DateElement> get date => prop('date');
  XFAObjectArray<DateTime> get dateTime => prop('dateTime');
  XFAObjectArray<Decimal> get decimal => prop('decimal');
  XFAObjectArray<ExData> get exData => prop('exData');
  XFAObjectArray<Float> get float => prop('float');
  XFAObjectArray<Image> get image => prop('image');
  XFAObjectArray<Integer> get integer => prop('integer');
  XFAObjectArray<Text> get text => prop('text');
  XFAObjectArray<Time> get time => prop('time');

  @override
  Desc $createInstance() => Desc(XFAAttributes());
}

class DigestMethod extends OptionObject {
  DigestMethod(XFAAttributes attributes)
      : super(_nsId, 'digestMethod', [
          '',
          'SHA1',
          'SHA256',
          'SHA512',
          'RIPEMD160',
        ]) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  DigestMethod $createInstance() => DigestMethod(XFAAttributes());
}

class DigestMethods extends XFAObject {
  DigestMethods(XFAAttributes attributes)
      : super(_nsId, 'digestMethods', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['digestMethod'] = XFAObjectArray<DigestMethod>();
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<DigestMethod> get digestMethod => prop('digestMethod');

  @override
  DigestMethods $createInstance() => DigestMethods(XFAAttributes());
}

class Draw extends XFAObject {
  Draw(XFAAttributes attributes) : super(_nsId, 'draw', hasChildren: true) {
    this['anchorType'] = getStringOption(attributes['anchorType'], [
      'topLeft',
      'bottomCenter',
      'bottomLeft',
      'bottomRight',
      'middleCenter',
      'middleLeft',
      'middleRight',
      'topCenter',
      'topRight',
    ]);
    this['colSpan'] = getInteger(
        data: attributes['colSpan'],
        defaultValue: 1,
        validate: (n) => n >= 1 || n == -1);
    this['h'] = attributes.isSet('h') ? getMeasurement(attributes['h']) : '';
    this['hAlign'] = getStringOption(attributes['hAlign'], [
      'left',
      'center',
      'justify',
      'justifyAll',
      'radix',
      'right',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['locale'] = attributes['locale'] ?? '';
    this['maxH'] = getMeasurement(attributes['maxH'], '0pt');
    this['maxW'] = getMeasurement(attributes['maxW'], '0pt');
    this['minH'] = getMeasurement(attributes['minH'], '0pt');
    this['minW'] = getMeasurement(attributes['minW'], '0pt');
    this['name'] = attributes['name'] ?? '';
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['relevant'] = getRelevant(attributes['relevant']);
    this['rotate'] = getInteger(
        data: attributes['rotate'],
        defaultValue: 0,
        validate: (x) => x % 90 == 0);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['w'] = attributes.isSet('w') ? getMeasurement(attributes['w']) : '';
    this['x'] = getMeasurement(attributes['x'], '0pt');
    this['y'] = getMeasurement(attributes['y'], '0pt');
    this['assist'] = null;
    this['border'] = null;
    this['caption'] = null;
    this['desc'] = null;
    this['extras'] = null;
    this['font'] = null;
    this['keep'] = null;
    this['margin'] = null;
    this['para'] = null;
    this['traversal'] = null;
    this['ui'] = null;
    this['value'] = null;
    this['setProperty'] = XFAObjectArray<SetProperty>();
  }

  String get anchorType => prop('anchorType');
  int get colSpan => prop('colSpan');
  Object get h => prop('h');
  String get hAlign => prop('hAlign');
  String get id => prop('id');
  String get locale => prop('locale');
  double get maxH => prop('maxH');
  double get maxW => prop('maxW');
  double get minH => prop('minH');
  double get minW => prop('minW');
  String get name => prop('name');
  String get presence => prop('presence');
  List<XFARelevant> get relevant => prop('relevant');
  int get rotate => prop('rotate');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Object get w => prop('w');
  double get x => prop('x');
  double get y => prop('y');
  Assist? get assist => prop('assist');
  Border? get border => prop('border');
  Caption? get caption => prop('caption');
  Desc? get desc => prop('desc');
  Extras? get extras => prop('extras');
  Font? get font => prop('font');
  Keep? get keep => prop('keep');
  Margin? get margin => prop('margin');
  Para? get para => prop('para');
  Traversal? get traversal => prop('traversal');
  Ui? get ui => prop('ui');
  Value? get value => prop('value');
  XFAObjectArray<SetProperty> get setProperty => prop('setProperty');

  @override
  Draw $createInstance() => Draw(XFAAttributes());

  @override
  void $setValue(Object? value) {
    _setValue(this, value);
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    _setTabIndex(this);

    if (presence == 'hidden' || presence == 'inactive') {
      return HTMLResult.empty;
    }

    fixDimensions(this);
    $pushPara();

    // If at least one dimension is missing and we've a text
    // then we can guess it in laying out the text.
    final savedW = this.w;
    final savedH = this.h;
    final (:w, :h, :isBroken) = layoutNode(this, availableSpace!);
    if (jsTruthy(w) && this.w == '') {
      // If the parent layout is lr-tb with a w=100 and we already have a child
      // which takes 90 on the current line.
      // If we have a text with a length (in px) equal to 100 then it'll be
      // splitted into almost 10 chunks: so it won't be nice.
      // So if we've potentially more width to provide in some parent containers
      // let's increase it to give a chance to have a better rendering.
      if (isBroken && $getSubformParent()!.$isThereMoreWidth()) {
        $popPara();
        return HTMLResult.failure;
      }

      this['w'] = w;
    }
    if (jsTruthy(h) && this.h == '') {
      this['h'] = h;
    }

    _setFirstUnsplittable(this);
    if (!checkDimensions(this, availableSpace)) {
      this['w'] = savedW;
      this['h'] = savedH;
      $popPara();
      return HTMLResult.failure;
    }
    _unsetFirstUnsplittable(this);

    final style = toStyle(this, [
      'font',
      'hAlign',
      'dimensions',
      'position',
      'presence',
      'rotate',
      'anchorType',
      'border',
      'margin',
    ]);

    setMinMaxDimensions(this, style);

    if (jsTruthy(style['margin'])) {
      style['padding'] = style['margin'];
      style.remove('margin');
    }

    final classNames = <String>['xfaDraw'];
    if (font != null) {
      classNames.add('xfaFont');
    }
    if (isPrintOnly(this)) {
      classNames.add('xfaPrintOnly');
    }

    final attributes = <String, Object?>{
      'style': style,
      'id': $uid,
      'class': classNames,
    };

    if (name.isNotEmpty) {
      attributes['xfaName'] = name;
    }

    final html = <String, Object?>{
      'name': 'div',
      'attributes': attributes,
      'children': <Object?>[],
    };

    _applyAssist(this, attributes);

    final bbox = computeBbox(this, html, availableSpace);

    final value = this.value?.$toHTML(availableSpace).html;
    if (value == null) {
      this['w'] = savedW;
      this['h'] = savedH;
      $popPara();
      return HTMLResult.withSuccess(createWrapper(this, html), bbox);
    }

    (html['children'] as List<Object?>).add(value);
    if (value is XFAHtml) {
      setPara(this, style, value);
    }

    this['w'] = savedW;
    this['h'] = savedH;

    $popPara();
    return HTMLResult.withSuccess(createWrapper(this, html), bbox);
  }
}

class Edge extends XFAObject {
  Edge(XFAAttributes attributes) : super(_nsId, 'edge', hasChildren: true) {
    this['cap'] =
        getStringOption(attributes['cap'], ['square', 'butt', 'round']);
    this['id'] = attributes['id'] ?? '';
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['stroke'] = getStringOption(attributes['stroke'], [
      'solid',
      'dashDot',
      'dashDotDot',
      'dashed',
      'dotted',
      'embossed',
      'etched',
      'lowered',
      'raised',
    ]);
    this['thickness'] = getMeasurement(attributes['thickness'], '0.5pt');
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['color'] = null;
    this['extras'] = null;
  }

  String get cap => prop('cap');
  String get id => prop('id');
  String get presence => prop('presence');
  String get stroke => prop('stroke');
  double get thickness => prop('thickness');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Color? get color => prop('color');
  Extras? get extras => prop('extras');

  @override
  Edge $createInstance() => Edge(XFAAttributes());

  @override
  XFAStyle $toStyle([Object? arg]) {
    // TODO: dashDot & dashDotDot.
    final style = toStyle(this, ['visibility']);
    style.addAll(<String, Object?>{
      'linecap': cap,
      'width': measureToString(thickness),
      'color': color != null ? color!.$toStyle() : '#000000',
      'style': '',
    });

    if (presence != 'visible') {
      style['style'] = 'none';
    } else {
      switch (stroke) {
        case 'solid':
          style['style'] = 'solid';
        case 'dashDot':
          style['style'] = 'dashed';
        case 'dashDotDot':
          style['style'] = 'dashed';
        case 'dashed':
          style['style'] = 'dashed';
        case 'dotted':
          style['style'] = 'dotted';
        case 'embossed':
          style['style'] = 'ridge';
        case 'etched':
          style['style'] = 'groove';
        case 'lowered':
          style['style'] = 'inset';
        case 'raised':
          style['style'] = 'outset';
      }
    }
    return style;
  }
}

class Encoding extends OptionObject {
  Encoding(XFAAttributes attributes)
      : super(_nsId, 'encoding', [
          'adbe.x509.rsa_sha1',
          'adbe.pkcs7.detached',
          'adbe.pkcs7.sha1',
        ]) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Encoding $createInstance() => Encoding(XFAAttributes());
}

class Encodings extends XFAObject {
  Encodings(XFAAttributes attributes)
      : super(_nsId, 'encodings', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['encoding'] = XFAObjectArray<Encoding>();
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<Encoding> get encoding => prop('encoding');

  @override
  Encodings $createInstance() => Encodings(XFAAttributes());
}

class Encrypt extends XFAObject {
  Encrypt(XFAAttributes attributes)
      : super(_nsId, 'encrypt', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['certificate'] = null;
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Certificate? get certificate => prop('certificate');

  @override
  Encrypt $createInstance() => Encrypt(XFAAttributes());
}

class EncryptData extends XFAObject {
  EncryptData(XFAAttributes attributes)
      : super(_nsId, 'encryptData', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['operation'] = getStringOption(attributes['operation'], [
      'encrypt',
      'decrypt',
    ]);
    this['target'] = attributes['target'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['filter'] = null;
    this['manifest'] = null;
  }

  String get id => prop('id');
  String get operation => prop('operation');
  String get target => prop('target');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Filter? get filter => prop('filter');
  Manifest? get manifest => prop('manifest');

  @override
  EncryptData $createInstance() => EncryptData(XFAAttributes());
}

class Encryption extends XFAObject {
  Encryption(XFAAttributes attributes)
      : super(_nsId, 'encryption', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['certificate'] = XFAObjectArray<Certificate>();
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<Certificate> get certificate => prop('certificate');

  @override
  Encryption $createInstance() => Encryption(XFAAttributes());
}

class EncryptionMethod extends OptionObject {
  EncryptionMethod(XFAAttributes attributes)
      : super(_nsId, 'encryptionMethod', [
          '',
          'AES256-CBC',
          'TRIPLEDES-CBC',
          'AES128-CBC',
          'AES192-CBC',
        ]) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  EncryptionMethod $createInstance() => EncryptionMethod(XFAAttributes());
}

class EncryptionMethods extends XFAObject {
  EncryptionMethods(XFAAttributes attributes)
      : super(_nsId, 'encryptionMethods', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['encryptionMethod'] = XFAObjectArray<EncryptionMethod>();
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<EncryptionMethod> get encryptionMethod =>
      prop('encryptionMethod');

  @override
  EncryptionMethods $createInstance() => EncryptionMethods(XFAAttributes());
}

class Event extends XFAObject {
  Event(XFAAttributes attributes) : super(_nsId, 'event', hasChildren: true) {
    this['activity'] = getStringOption(attributes['activity'], [
      'click',
      'change',
      'docClose',
      'docReady',
      'enter',
      'exit',
      'full',
      'indexChange',
      'initialize',
      'mouseDown',
      'mouseEnter',
      'mouseExit',
      'mouseUp',
      'postExecute',
      'postOpen',
      'postPrint',
      'postSave',
      'postSign',
      'postSubmit',
      'preExecute',
      'preOpen',
      'prePrint',
      'preSave',
      'preSign',
      'preSubmit',
      'ready',
      'validationState',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['listen'] = getStringOption(attributes['listen'], [
      'refOnly',
      'refAndDescendents',
    ]);
    this['name'] = attributes['name'] ?? '';
    this['ref'] = attributes['ref'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    // One-of properties
    this['encryptData'] = null;
    this['execute'] = null;
    this['script'] = null;
    this['signData'] = null;
    this['submit'] = null;
  }

  String get activity => prop('activity');
  String get id => prop('id');
  String get listen => prop('listen');
  String get name => prop('name');
  String get ref => prop('ref');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  EncryptData? get encryptData => prop('encryptData');
  Execute? get execute => prop('execute');
  Script? get script => prop('script');
  SignData? get signData => prop('signData');
  Submit? get submit => prop('submit');

  @override
  Event $createInstance() => Event(XFAAttributes());
}

class ExData extends ContentObject {
  ExData(XFAAttributes attributes) : super(_nsId, 'exData') {
    this['contentType'] = attributes['contentType'] ?? '';
    this['href'] = attributes['href'] ?? '';
    this['id'] = attributes['id'] ?? '';
    this['maxLength'] = getInteger(
        data: attributes['maxLength'],
        defaultValue: -1,
        validate: (x) => x >= -1);
    this['name'] = attributes['name'] ?? '';
    this['rid'] = attributes['rid'] ?? '';
    this['transferEncoding'] = getStringOption(attributes['transferEncoding'], [
      'none',
      'base64',
      'package',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get contentType => prop('contentType');
  String get href => prop('href');
  String get id => prop('id');
  int get maxLength => prop('maxLength');
  String get name => prop('name');
  String get rid => prop('rid');
  String get transferEncoding => prop('transferEncoding');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  ExData $createInstance() => ExData(XFAAttributes());

  @override
  bool $isCDATAXml() => contentType == 'text/html';

  @override
  bool $onChild(XFAObject child) {
    if (contentType == 'text/html' &&
        child.$namespaceId == NamespaceIds.xhtml.id) {
      $content = child;
      return true;
    }

    if (contentType == 'text/xml') {
      $content = child;
      return true;
    }

    return false;
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final content = $content;
    if (contentType != 'text/html' || content is! XFAObject) {
      // TODO: fix other cases.
      return HTMLResult.empty;
    }

    return content.$toHTML(availableSpace);
  }
}

class ExObject extends XFAObject {
  ExObject(XFAAttributes attributes)
      : super(_nsId, 'exObject', hasChildren: true) {
    this['archive'] = attributes['archive'] ?? '';
    this['classId'] = attributes['classId'] ?? '';
    this['codeBase'] = attributes['codeBase'] ?? '';
    this['codeType'] = attributes['codeType'] ?? '';
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['boolean'] = XFAObjectArray<BooleanElement>();
    this['date'] = XFAObjectArray<DateElement>();
    this['dateTime'] = XFAObjectArray<DateTime>();
    this['decimal'] = XFAObjectArray<Decimal>();
    this['exData'] = XFAObjectArray<ExData>();
    this['exObject'] = XFAObjectArray<ExObject>();
    this['float'] = XFAObjectArray<Float>();
    this['image'] = XFAObjectArray<Image>();
    this['integer'] = XFAObjectArray<Integer>();
    this['text'] = XFAObjectArray<Text>();
    this['time'] = XFAObjectArray<Time>();
  }

  String get archive => prop('archive');
  String get classId => prop('classId');
  String get codeBase => prop('codeBase');
  String get codeType => prop('codeType');
  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  XFAObjectArray<BooleanElement> get boolean => prop('boolean');
  XFAObjectArray<DateElement> get date => prop('date');
  XFAObjectArray<DateTime> get dateTime => prop('dateTime');
  XFAObjectArray<Decimal> get decimal => prop('decimal');
  XFAObjectArray<ExData> get exData => prop('exData');
  XFAObjectArray<ExObject> get exObject => prop('exObject');
  XFAObjectArray<Float> get float => prop('float');
  XFAObjectArray<Image> get image => prop('image');
  XFAObjectArray<Integer> get integer => prop('integer');
  XFAObjectArray<Text> get text => prop('text');
  XFAObjectArray<Time> get time => prop('time');

  @override
  ExObject $createInstance() => ExObject(XFAAttributes());
}

class ExclGroup extends XFAObject {
  ExclGroup(XFAAttributes attributes)
      : super(_nsId, 'exclGroup', hasChildren: true) {
    this['access'] = getStringOption(attributes['access'], [
      'open',
      'nonInteractive',
      'protected',
      'readOnly',
    ]);
    this['accessKey'] = attributes['accessKey'] ?? '';
    this['anchorType'] = getStringOption(attributes['anchorType'], [
      'topLeft',
      'bottomCenter',
      'bottomLeft',
      'bottomRight',
      'middleCenter',
      'middleLeft',
      'middleRight',
      'topCenter',
      'topRight',
    ]);
    this['colSpan'] = getInteger(
        data: attributes['colSpan'],
        defaultValue: 1,
        validate: (n) => n >= 1 || n == -1);
    this['h'] = attributes.isSet('h') ? getMeasurement(attributes['h']) : '';
    this['hAlign'] = getStringOption(attributes['hAlign'], [
      'left',
      'center',
      'justify',
      'justifyAll',
      'radix',
      'right',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['layout'] = getStringOption(attributes['layout'], [
      'position',
      'lr-tb',
      'rl-row',
      'rl-tb',
      'row',
      'table',
      'tb',
    ]);
    this['maxH'] = getMeasurement(attributes['maxH'], '0pt');
    this['maxW'] = getMeasurement(attributes['maxW'], '0pt');
    this['minH'] = getMeasurement(attributes['minH'], '0pt');
    this['minW'] = getMeasurement(attributes['minW'], '0pt');
    this['name'] = attributes['name'] ?? '';
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['relevant'] = getRelevant(attributes['relevant']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['w'] = attributes.isSet('w') ? getMeasurement(attributes['w']) : '';
    this['x'] = getMeasurement(attributes['x'], '0pt');
    this['y'] = getMeasurement(attributes['y'], '0pt');
    this['assist'] = null;
    this['bind'] = null;
    this['border'] = null;
    this['calculate'] = null;
    this['caption'] = null;
    this['desc'] = null;
    this['extras'] = null;
    this['margin'] = null;
    this['para'] = null;
    this['traversal'] = null;
    this['validate'] = null;
    this['connect'] = XFAObjectArray<Connect>();
    this['event'] = XFAObjectArray<Event>();
    this['field'] = XFAObjectArray<Field>();
    this['setProperty'] = XFAObjectArray<SetProperty>();
  }

  String get access => prop('access');
  String get accessKey => prop('accessKey');
  String get anchorType => prop('anchorType');
  int get colSpan => prop('colSpan');
  Object get h => prop('h');
  String get hAlign => prop('hAlign');
  String get id => prop('id');
  String get layout => prop('layout');
  double get maxH => prop('maxH');
  double get maxW => prop('maxW');
  double get minH => prop('minH');
  double get minW => prop('minW');
  String get name => prop('name');
  String get presence => prop('presence');
  List<XFARelevant> get relevant => prop('relevant');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Object get w => prop('w');
  double get x => prop('x');
  double get y => prop('y');
  Assist? get assist => prop('assist');
  Bind? get bind => prop('bind');
  Border? get border => prop('border');
  Calculate? get calculate => prop('calculate');
  Caption? get caption => prop('caption');
  Desc? get desc => prop('desc');
  Extras? get extras => prop('extras');
  Margin? get margin => prop('margin');
  Para? get para => prop('para');
  Traversal? get traversal => prop('traversal');
  Validate? get validate => prop('validate');
  XFAObjectArray<Connect> get connect => prop('connect');
  XFAObjectArray<Event> get event => prop('event');
  XFAObjectArray<Field> get field => prop('field');
  XFAObjectArray<SetProperty> get setProperty => prop('setProperty');

  @override
  ExclGroup $createInstance() => ExclGroup(XFAAttributes());

  @override
  bool $isBindable() => true;

  @override
  bool $hasSettableValue() => true;

  @override
  void $setValue(Object? value) {
    for (final field in this.field.children) {
      var nodeValue = field.value;
      if (nodeValue == null) {
        nodeValue = Value(XFAAttributes());
        field.$appendChild(nodeValue);
        field['value'] = nodeValue;
      }

      nodeValue.$setValue(value);
    }
  }

  @override
  bool $isThereMoreWidth() {
    return (layout.endsWith('-tb') &&
            $extra!.attempt == 0 &&
            $extra!.numberInLine > 0) ||
        $getParent()!.$isThereMoreWidth();
  }

  @override
  bool $isSplittable() {
    // We cannot cache the result here because the contentArea
    // can change.
    final parent = $getSubformParent()!;
    if (!parent.$isSplittable()) {
      return false;
    }

    final extra = $extra!;
    final cached = extra.isSplittable;
    if (cached != null) {
      return cached;
    }

    if (layout == 'position' || layout.contains('row')) {
      extra.isSplittable = false;
      return false;
    }

    final parentLayout = parent['layout'];
    if (parentLayout is String &&
        parentLayout.endsWith('-tb') &&
        parent.$extra!.numberInLine != 0) {
      // See comment in Subform::[$isSplittable] for an explanation.
      return false;
    }

    extra.isSplittable = true;
    return true;
  }

  @override
  XFAHtml? $flushHTML() => flushHTML(this);

  @override
  void $addHTML(Object? html, List<double>? bbox) {
    addHTML(this, html, bbox!);
  }

  @override
  XFAAvailableSpace? $getAvailableSpace() => getAvailableSpace(this);

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    _setTabIndex(this);
    if (presence == 'hidden' ||
        presence == 'inactive' ||
        this.h == 0 ||
        this.w == 0) {
      return HTMLResult.empty;
    }

    fixDimensions(this);

    final children = <Object?>[];
    final attributes = <String, Object?>{
      'id': $uid,
      'class': <String>[],
    };

    setAccess(this, attributes['class'] as List<String>);

    final extra = $extra ??= XFAExtra();

    extra
      ..children = children
      ..attributes = attributes
      ..attempt = 0
      ..line = null
      ..numberInLine = 0
      ..availableSpace = (
        width: math.min(_num(this.w) ?? double.infinity, availableSpace!.width),
        height:
            math.min(_num(this.h) ?? double.infinity, availableSpace.height),
      )
      ..width = 0
      ..height = 0
      ..prevHeight = 0
      ..currentWidth = 0;

    final isSplittable = $isSplittable();
    if (!isSplittable) {
      _setFirstUnsplittable(this);
    }

    if (!checkDimensions(this, availableSpace)) {
      return HTMLResult.failure;
    }
    final filter = {'field'};

    if (layout.contains('row')) {
      final columnWidths = $getSubformParent()!['columnWidths'];
      if (columnWidths is List<double> && columnWidths.isNotEmpty) {
        extra.columnWidths = columnWidths;
        extra.currentColumn = 0;
      }
    }

    final style = toStyle(this, [
      'anchorType',
      'dimensions',
      'position',
      'presence',
      'border',
      'margin',
      'hAlign',
    ]);
    final classNames = <String>['xfaExclgroup'];
    final cl = layoutClass(this);
    if (cl.isNotEmpty) {
      classNames.add(cl);
    }

    if (isPrintOnly(this)) {
      classNames.add('xfaPrintOnly');
    }

    attributes['style'] = style;
    attributes['class'] = classNames;

    if (name.isNotEmpty) {
      attributes['xfaName'] = name;
    }

    $pushPara();
    final isLrTb = layout == 'lr-tb' || layout == 'rl-tb';
    final maxRun = isLrTb ? _maxAttemptsForLrtbLayout : 1;
    for (; extra.attempt < maxRun; extra.attempt++) {
      if (isLrTb && extra.attempt == _maxAttemptsForLrtbLayout - 1) {
        // If the layout is lr-tb then having attempt equals to
        // MAX_ATTEMPTS_FOR_LRTB_LAYOUT-1 means that we're trying to layout
        // on the next line so this on is empty.
        extra.numberInLine = 0;
      }
      final result = $childrenToHTML(filter: filter, include: true);
      if (result.success) {
        break;
      }
      if (result.isBreak()) {
        $popPara();
        return result;
      }
      if (isLrTb &&
          extra.attempt == 0 &&
          extra.numberInLine == 0 &&
          !$getTemplateRoot().$extra!.noLayoutFailure) {
        // See comment in Subform::[$toHTML].
        extra.attempt = maxRun;
        break;
      }
    }

    $popPara();

    if (!isSplittable) {
      _unsetFirstUnsplittable(this);
    }

    if (extra.attempt == maxRun) {
      if (!isSplittable) {
        $extra = null;
      }
      return HTMLResult.failure;
    }

    var marginH = 0.0;
    var marginV = 0.0;
    final margin = this.margin;
    if (margin != null) {
      marginH = margin.leftInset + margin.rightInset;
      marginV = margin.topInset + margin.bottomInset;
    }

    final width = math.max(extra.width + marginH, _num(this.w) ?? 0);
    final height = math.max(extra.height + marginV, _num(this.h) ?? 0);
    final bbox = [x, y, width, height];

    if (this.w == '') {
      style['width'] = measureToString(width);
    }
    if (this.h == '') {
      style['height'] = measureToString(height);
    }

    final html = <String, Object?>{
      'name': 'div',
      'attributes': attributes,
      'children': children,
    };

    _applyAssist(this, attributes);

    $extra = null;

    return HTMLResult.withSuccess(createWrapper(this, html), bbox);
  }
}

class Execute extends XFAObject {
  Execute(XFAAttributes attributes) : super(_nsId, 'execute') {
    this['connection'] = attributes['connection'] ?? '';
    this['executeType'] = getStringOption(attributes['executeType'], [
      'import',
      'remerge',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['runAt'] = getStringOption(attributes['runAt'], [
      'client',
      'both',
      'server',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get connection => prop('connection');
  String get executeType => prop('executeType');
  String get id => prop('id');
  String get runAt => prop('runAt');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Execute $createInstance() => Execute(XFAAttributes());
}

class Extras extends XFAObject {
  Extras(XFAAttributes attributes) : super(_nsId, 'extras', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['boolean'] = XFAObjectArray<BooleanElement>();
    this['date'] = XFAObjectArray<DateElement>();
    this['dateTime'] = XFAObjectArray<DateTime>();
    this['decimal'] = XFAObjectArray<Decimal>();
    this['exData'] = XFAObjectArray<ExData>();
    this['extras'] = XFAObjectArray<Extras>();
    this['float'] = XFAObjectArray<Float>();
    this['image'] = XFAObjectArray<Image>();
    this['integer'] = XFAObjectArray<Integer>();
    this['text'] = XFAObjectArray<Text>();
    this['time'] = XFAObjectArray<Time>();
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<BooleanElement> get boolean => prop('boolean');
  XFAObjectArray<DateElement> get date => prop('date');
  XFAObjectArray<DateTime> get dateTime => prop('dateTime');
  XFAObjectArray<Decimal> get decimal => prop('decimal');
  XFAObjectArray<ExData> get exData => prop('exData');
  XFAObjectArray<Extras> get extras => prop('extras');
  XFAObjectArray<Float> get float => prop('float');
  XFAObjectArray<Image> get image => prop('image');
  XFAObjectArray<Integer> get integer => prop('integer');
  XFAObjectArray<Text> get text => prop('text');
  XFAObjectArray<Time> get time => prop('time');

  @override
  Extras $createInstance() => Extras(XFAAttributes());

  // (Spec) The XFA template grammar defines the extras and desc elements,
  // which can be used to add human-readable or machine-readable
  // data to a template.
}

class Field extends XFAObject {
  Field(XFAAttributes attributes) : super(_nsId, 'field', hasChildren: true) {
    this['access'] = getStringOption(attributes['access'], [
      'open',
      'nonInteractive',
      'protected',
      'readOnly',
    ]);
    this['accessKey'] = attributes['accessKey'] ?? '';
    this['anchorType'] = getStringOption(attributes['anchorType'], [
      'topLeft',
      'bottomCenter',
      'bottomLeft',
      'bottomRight',
      'middleCenter',
      'middleLeft',
      'middleRight',
      'topCenter',
      'topRight',
    ]);
    this['colSpan'] = getInteger(
        data: attributes['colSpan'],
        defaultValue: 1,
        validate: (n) => n >= 1 || n == -1);
    this['h'] = attributes.isSet('h') ? getMeasurement(attributes['h']) : '';
    this['hAlign'] = getStringOption(attributes['hAlign'], [
      'left',
      'center',
      'justify',
      'justifyAll',
      'radix',
      'right',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['locale'] = attributes['locale'] ?? '';
    this['maxH'] = getMeasurement(attributes['maxH'], '0pt');
    this['maxW'] = getMeasurement(attributes['maxW'], '0pt');
    this['minH'] = getMeasurement(attributes['minH'], '0pt');
    this['minW'] = getMeasurement(attributes['minW'], '0pt');
    this['name'] = attributes['name'] ?? '';
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['relevant'] = getRelevant(attributes['relevant']);
    this['rotate'] = getInteger(
        data: attributes['rotate'],
        defaultValue: 0,
        validate: (x) => x % 90 == 0);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['w'] = attributes.isSet('w') ? getMeasurement(attributes['w']) : '';
    this['x'] = getMeasurement(attributes['x'], '0pt');
    this['y'] = getMeasurement(attributes['y'], '0pt');
    this['assist'] = null;
    this['bind'] = null;
    this['border'] = null;
    this['calculate'] = null;
    this['caption'] = null;
    this['desc'] = null;
    this['extras'] = null;
    this['font'] = null;
    this['format'] = null;
    // For a choice list, one list is used to have display entries
    // and the other for the exported values
    this['items'] = XFAObjectArray<Items>(2);
    this['keep'] = null;
    this['margin'] = null;
    this['para'] = null;
    this['traversal'] = null;
    this['ui'] = null;
    this['validate'] = null;
    this['value'] = null;
    this['bindItems'] = XFAObjectArray<BindItems>();
    this['connect'] = XFAObjectArray<Connect>();
    this['event'] = XFAObjectArray<Event>();
    this['setProperty'] = XFAObjectArray<SetProperty>();
  }

  String get access => prop('access');
  String get accessKey => prop('accessKey');
  String get anchorType => prop('anchorType');
  int get colSpan => prop('colSpan');
  Object get h => prop('h');
  String get hAlign => prop('hAlign');
  String get id => prop('id');
  String get locale => prop('locale');
  double get maxH => prop('maxH');
  double get maxW => prop('maxW');
  double get minH => prop('minH');
  double get minW => prop('minW');
  String get name => prop('name');
  String get presence => prop('presence');
  List<XFARelevant> get relevant => prop('relevant');
  int get rotate => prop('rotate');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Object get w => prop('w');
  double get x => prop('x');
  double get y => prop('y');
  Assist? get assist => prop('assist');
  Bind? get bind => prop('bind');
  Border? get border => prop('border');
  Calculate? get calculate => prop('calculate');
  Caption? get caption => prop('caption');
  Desc? get desc => prop('desc');
  Extras? get extras => prop('extras');
  Font? get font => prop('font');
  Format? get format => prop('format');
  XFAObjectArray<Items> get items => prop('items');
  Keep? get keep => prop('keep');
  Margin? get margin => prop('margin');
  Para? get para => prop('para');
  Traversal? get traversal => prop('traversal');
  Ui? get ui => prop('ui');
  Validate? get validate => prop('validate');
  Value? get value => prop('value');
  XFAObjectArray<BindItems> get bindItems => prop('bindItems');
  XFAObjectArray<Connect> get connect => prop('connect');
  XFAObjectArray<Event> get event => prop('event');
  XFAObjectArray<SetProperty> get setProperty => prop('setProperty');

  @override
  Field $createInstance() => Field(XFAAttributes());

  @override
  bool $isBindable() => true;

  @override
  void $setValue(Object? value) {
    _setValue(this, value);
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    _setTabIndex(this);

    if (this.ui == null) {
      // It's allowed to not have an ui, specs say:
      //   If the UI element contains no children or is not present,
      //   the application chooses a default user interface for the
      //   container, based on the type of the container's content.

      final newUi = Ui(XFAAttributes());
      this['ui'] = newUi;
      newUi.$globalData = $globalData;
      $appendChild(newUi);
      XFAObject? node;

      // The items element can have 2 element max and
      // according to the items specs it's likely a good
      // way to guess the correct ui type.
      switch (items.children.length) {
        case 0:
          node = TextEdit(XFAAttributes());
          newUi['textEdit'] = node;
        case 1:
          node = CheckButton(XFAAttributes());
          newUi['checkButton'] = node;
        case 2:
          node = ChoiceList(XFAAttributes());
          newUi['choiceList'] = node;
      }
      if (node != null) {
        newUi.$appendChild(node);
      }
    }

    final ui = this.ui;
    if (ui == null ||
        presence == 'hidden' ||
        presence == 'inactive' ||
        this.h == 0 ||
        this.w == 0) {
      return HTMLResult.empty;
    }

    final captionNode = this.caption;
    if (captionNode != null) {
      // Maybe we already tried to layout this field with
      // another availableSpace, so to avoid to use the cached
      // value just delete it.
      captionNode.$extra = null;
    }

    $pushPara();

    final caption = captionNode?.$toHTML(availableSpace).html as XFAHtml?;
    final savedW = this.w;
    final savedH = this.h;
    var marginH = 0.0;
    var marginV = 0.0;
    final margin = this.margin;
    if (margin != null) {
      marginH = margin.leftInset + margin.rightInset;
      marginV = margin.topInset + margin.bottomInset;
    }

    ({double w, double h})? borderDims;
    if (this.w == '' || this.h == '') {
      double? width;
      double? height;

      var uiW = 0.0;
      var uiH = 0.0;
      final checkButton = ui.checkButton;
      if (checkButton != null) {
        uiW = uiH = checkButton.size;
      } else {
        final (:w, :h, isBroken: _) = layoutNode(this, availableSpace!);
        if (w != null) {
          uiW = w;
          uiH = h ?? 0;
        } else {
          uiH = getMetrics(font, true).lineNoGap;
        }
      }

      borderDims = _getBorderDims(ui.$getExtra());
      uiW += borderDims.w;
      uiH += borderDims.h;

      if (captionNode != null) {
        final XFAExtra(:w, :h, :isBroken) =
            captionNode.$getExtra(availableSpace!);
        // See comment in Draw::[$toHTML] to have an explanation
        // about this line.
        if (isBroken && $getSubformParent()!.$isThereMoreWidth()) {
          $popPara();
          return HTMLResult.failure;
        }

        width = w;
        height = h;

        switch (captionNode.placement) {
          case 'left':
          case 'right':
          case 'inline':
            width = (width ?? 0) + uiW;
          case 'top':
          case 'bottom':
            height = (height ?? 0) + uiH;
        }
      } else {
        width = uiW;
        height = uiH;
      }

      if (jsTruthy(width) && this.w == '') {
        width = width! + marginH;
        this['w'] = math.min(
          maxW <= 0 ? double.infinity : maxW,
          minW + 1 < width ? width : minW,
        );
      }

      if (jsTruthy(height) && this.h == '') {
        height = height! + marginV;
        this['h'] = math.min(
          maxH <= 0 ? double.infinity : maxH,
          minH + 1 < height ? height : minH,
        );
      }
    }

    $popPara();

    fixDimensions(this);

    _setFirstUnsplittable(this);
    if (!checkDimensions(this, availableSpace!)) {
      this['w'] = savedW;
      this['h'] = savedH;
      $popPara();
      return HTMLResult.failure;
    }
    _unsetFirstUnsplittable(this);

    final style = toStyle(this, [
      'font',
      'dimensions',
      'position',
      'rotate',
      'anchorType',
      'presence',
      'margin',
      'hAlign',
    ]);

    setMinMaxDimensions(this, style);

    final classNames = <String>['xfaField'];
    // If no font, font properties are inherited.
    if (font != null) {
      classNames.add('xfaFont');
    }

    if (isPrintOnly(this)) {
      classNames.add('xfaPrintOnly');
    }

    final attributes = <String, Object?>{
      'style': style,
      'id': $uid,
      'class': classNames,
    };

    if (jsTruthy(style['margin'])) {
      style['padding'] = style['margin'];
      style.remove('margin');
    }

    setAccess(this, classNames);

    if (name.isNotEmpty) {
      attributes['xfaName'] = name;
    }

    final children = <Object?>[];
    final html = <String, Object?>{
      'name': 'div',
      'attributes': attributes,
      'children': children,
    };

    _applyAssist(this, attributes);

    final borderStyle = border?.$toStyle();
    final bbox = computeBbox(this, html, availableSpace);
    final uiHtml = ui.$toHTML().html as XFAHtml?;
    if (uiHtml == null) {
      if (borderStyle != null) {
        style.addAll(borderStyle);
      }
      return HTMLResult.withSuccess(createWrapper(this, html), bbox);
    }

    final uiAttributes = uiHtml['attributes'] as XFAHtml;
    final uiChildren = uiHtml['children'] as List<Object?>?;
    final firstChild = uiChildren != null && uiChildren.isNotEmpty
        ? uiChildren[0] as XFAHtml?
        : null;
    if (jsTruthy($tabIndex)) {
      if (firstChild != null) {
        (firstChild['attributes'] as XFAHtml)['tabindex'] = $tabIndex;
      } else {
        uiAttributes['tabindex'] = $tabIndex;
      }
    }

    final uiStyle = (uiAttributes['style'] ??= <String, Object?>{}) as XFAStyle;

    XFAHtml? aElement;

    if (ui.button != null) {
      if (uiChildren!.length == 1) {
        aElement = uiChildren.removeAt(0) as XFAHtml?;
      }
      if (borderStyle != null) {
        uiStyle.addAll(borderStyle);
      }
    } else if (borderStyle != null) {
      style.addAll(borderStyle);
    }

    children.add(uiHtml);

    final fieldValue = this.value;
    if (fieldValue != null) {
      if (ui.imageEdit != null) {
        uiChildren!.add(fieldValue.$toHTML().html);
      } else if (ui.button == null) {
        var value = '';
        final exData = fieldValue.exData;
        final text = fieldValue.text;
        if (exData != null) {
          value = exData.$text();
        } else if (text != null) {
          value = text.$getExtra();
        } else {
          final htmlValue = fieldValue.$toHTML().html;
          if (htmlValue is XFAHtml) {
            value = jsToString(
              ((htmlValue['children'] as List<Object?>)[0] as XFAHtml)['value'],
            );
          }
        }
        final inputAttributes =
            (uiChildren![0] as XFAHtml)['attributes'] as XFAHtml;
        if (ui.textEdit != null && jsTruthy(text?.maxChars)) {
          inputAttributes['maxLength'] = text!.maxChars;
        }

        if (value.isNotEmpty) {
          if (ui.numericEdit != null) {
            final number = jsParseFloat(value);
            value = number.isNaN ? '' : jsNumberToString(number);
          }

          if ((uiChildren[0] as XFAHtml)['name'] == 'textarea') {
            inputAttributes['textContent'] = value;
          } else {
            inputAttributes['value'] = value;
          }
        }
      }
    }

    if (ui.imageEdit == null &&
        uiChildren != null &&
        uiChildren.isNotEmpty &&
        uiChildren[0] != null &&
        jsTruthy(this.h)) {
      borderDims ??= _getBorderDims(ui.$getExtra());

      final inputStyle = ((uiChildren[0] as XFAHtml)['attributes']
          as XFAHtml)['style'] as XFAStyle;
      var captionHeight = 0.0;
      if (captionNode != null &&
          ['top', 'bottom'].contains(captionNode.placement)) {
        captionHeight = captionNode.reserve;
        if (captionHeight <= 0) {
          captionHeight = captionNode.$getExtra(availableSpace).h ?? 0;
        }
        final inputHeight =
            (this.h as num) - captionHeight - marginV - borderDims.h;
        inputStyle['height'] = measureToString(inputHeight);
      } else {
        inputStyle['height'] = '100%';
      }
    }

    if (aElement != null) {
      uiChildren!.add(aElement);
    }

    if (caption == null) {
      final uiClass = uiAttributes['class'];
      if (uiClass is List<String>) {
        // Even if no caption this class will help to center the ui.
        uiClass.add('xfaLeft');
      }
      this['w'] = savedW;
      this['h'] = savedH;

      return HTMLResult.withSuccess(createWrapper(this, html), bbox);
    }

    if (ui.button != null) {
      if (jsTruthy(style['padding'])) {
        style.remove('padding');
      }
      if (caption['name'] == 'div') {
        caption['name'] = 'span';
      }
      uiChildren!.add(caption);
      return HTMLResult.withSuccess(html, bbox);
    } else if (ui.checkButton != null) {
      ((caption['attributes'] as XFAHtml)['class'] as List<String>)[0] =
          'xfaCaptionForCheckButton';
    }

    final uiClass = (uiAttributes['class'] ??= <String>[]) as List<String>;

    uiChildren!.insert(0, caption);

    switch (captionNode!.placement) {
      case 'left':
        uiClass.add('xfaLeft');
      case 'right':
        uiClass.add('xfaRight');
      case 'top':
        uiClass.add('xfaTop');
      case 'bottom':
        uiClass.add('xfaBottom');
      case 'inline':
        // TODO;
        uiClass.add('xfaLeft');
    }

    this['w'] = savedW;
    this['h'] = savedH;
    return HTMLResult.withSuccess(createWrapper(this, html), bbox);
  }
}

class Fill extends XFAObject {
  Fill(XFAAttributes attributes) : super(_nsId, 'fill', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['color'] = null;
    this['extras'] = null;
    // One-of properties or none
    this['linear'] = null;
    this['pattern'] = null;
    this['radial'] = null;
    this['solid'] = null;
    this['stipple'] = null;
  }

  String get id => prop('id');
  String get presence => prop('presence');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Color? get color => prop('color');
  Extras? get extras => prop('extras');
  Linear? get linear => prop('linear');
  Pattern? get pattern => prop('pattern');
  Radial? get radial => prop('radial');
  Solid? get solid => prop('solid');
  Stipple? get stipple => prop('stipple');

  @override
  Fill $createInstance() => Fill(XFAAttributes());

  @override
  XFAStyle $toStyle([Object? arg]) {
    final parent = $getParent();
    final grandpa = parent?.$getParent();
    final ggrandpa = grandpa?.$getParent();
    final style = <String, Object?>{};

    // Use for color, i.e. #...
    var propName = 'color';

    // Use for non-color, i.e. gradient, radial-gradient...
    var altPropName = propName;

    if (parent is Border) {
      propName = 'background-color';
      altPropName = 'background';
      if (ggrandpa is Ui) {
        // The default fill color is white.
        style['backgroundColor'] = 'white';
      }
    }
    if (parent is Rectangle || parent is Arc) {
      propName = altPropName = 'fill';
      style['fill'] = 'white';
    }

    for (final name in ownPropertyNames) {
      if (name == 'extras' || name == 'color') {
        continue;
      }
      final obj = this[name];
      if (obj is! XFAObject) {
        continue;
      }

      final color = obj.$toStyle(this.color);
      if (color is String && color.isNotEmpty) {
        style[color.startsWith('#') ? propName : altPropName] = color;
      }
      return style;
    }

    if (jsTruthy(this.color?.value)) {
      final color = this.color!.$toStyle()!;
      style[color.startsWith('#') ? propName : altPropName] = color;
    }

    return style;
  }
}

class Filter extends XFAObject {
  Filter(XFAAttributes attributes) : super(_nsId, 'filter', hasChildren: true) {
    this['addRevocationInfo'] =
        getStringOption(attributes['addRevocationInfo'], [
      '',
      'required',
      'optional',
      'none',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['version'] = getInteger(
        data: null /* upstream: this.version */,
        defaultValue: 5,
        validate: (x) => x >= 1 && x <= 5);
    this['appearanceFilter'] = null;
    this['certificates'] = null;
    this['digestMethods'] = null;
    this['encodings'] = null;
    this['encryptionMethods'] = null;
    this['handler'] = null;
    this['lockDocument'] = null;
    this['mdp'] = null;
    this['reasons'] = null;
    this['timeStamp'] = null;
  }

  String get addRevocationInfo => prop('addRevocationInfo');
  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');
  int get version => prop('version');
  AppearanceFilter? get appearanceFilter => prop('appearanceFilter');
  Certificates? get certificates => prop('certificates');
  DigestMethods? get digestMethods => prop('digestMethods');
  Encodings? get encodings => prop('encodings');
  EncryptionMethods? get encryptionMethods => prop('encryptionMethods');
  Handler? get handler => prop('handler');
  LockDocument? get lockDocument => prop('lockDocument');
  Mdp? get mdp => prop('mdp');
  Reasons? get reasons => prop('reasons');
  TimeStamp? get timeStamp => prop('timeStamp');

  @override
  Filter $createInstance() => Filter(XFAAttributes());
}

class Float extends ContentObject {
  Float(XFAAttributes attributes) : super(_nsId, 'float') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Float $createInstance() => Float(XFAAttributes());

  @override
  void $finalize() {
    final number = jsParseFloat(($content as String).trim());
    $content = number.isNaN ? null : number;
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final content = $content;
    return _valueToHtml(content != null ? jsToString(content) : '');
  }
}

class Font extends XFAObject implements XFAFontDescription {
  Font(XFAAttributes attributes) : super(_nsId, 'font', hasChildren: true) {
    this['baselineShift'] = getMeasurement(attributes['baselineShift']);
    this['fontHorizontalScale'] = getFloat(
        data: attributes['fontHorizontalScale'],
        defaultValue: 100,
        validate: (x) => x >= 0);
    this['fontVerticalScale'] = getFloat(
        data: attributes['fontVerticalScale'],
        defaultValue: 100,
        validate: (x) => x >= 0);
    this['id'] = attributes['id'] ?? '';
    this['kerningMode'] = getStringOption(attributes['kerningMode'], [
      'none',
      'pair',
    ]);
    this['letterSpacing'] = getMeasurement(attributes['letterSpacing'], '0');
    this['lineThrough'] = getInteger(
        data: attributes['lineThrough'],
        defaultValue: 0,
        validate: (x) => x == 1 || x == 2);
    this['lineThroughPeriod'] =
        getStringOption(attributes['lineThroughPeriod'], [
      'all',
      'word',
    ]);
    this['overline'] = getInteger(
        data: attributes['overline'],
        defaultValue: 0,
        validate: (x) => x == 1 || x == 2);
    this['overlinePeriod'] = getStringOption(attributes['overlinePeriod'], [
      'all',
      'word',
    ]);
    this['posture'] =
        getStringOption(attributes['posture'], ['normal', 'italic']);
    this['size'] = getMeasurement(attributes['size'], '10pt');
    this['typeface'] = attributes.or('typeface', 'Courier');
    this['underline'] = getInteger(
        data: attributes['underline'],
        defaultValue: 0,
        validate: (x) => x == 1 || x == 2);
    this['underlinePeriod'] = getStringOption(attributes['underlinePeriod'], [
      'all',
      'word',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['weight'] = getStringOption(attributes['weight'], ['normal', 'bold']);
    this['extras'] = null;
    this['fill'] = null;
  }

  double get baselineShift => prop('baselineShift');
  double get fontHorizontalScale => prop('fontHorizontalScale');
  double get fontVerticalScale => prop('fontVerticalScale');
  String get id => prop('id');
  String get kerningMode => prop('kerningMode');
  double get letterSpacing => prop('letterSpacing');
  int get lineThrough => prop('lineThrough');
  String get lineThroughPeriod => prop('lineThroughPeriod');
  int get overline => prop('overline');
  String get overlinePeriod => prop('overlinePeriod');
  @override
  String get posture => prop('posture');
  @override
  double get size => prop('size');
  @override
  String get typeface => prop('typeface');
  int get underline => prop('underline');
  String get underlinePeriod => prop('underlinePeriod');
  String get use => prop('use');
  String get usehref => prop('usehref');
  @override
  String get weight => prop('weight');
  Extras? get extras => prop('extras');
  Fill? get fill => prop('fill');

  @override
  Font $createInstance() => Font(XFAAttributes());

  @override
  void $clean(Builder builder) {
    super.$clean(builder);
    $globalData!.usedTypefaces.add(typeface);
  }

  @override
  XFAStyle $toStyle([Object? arg]) {
    final style = toStyle(this, ['fill']);
    final color = style['color'];
    if (color is String && color.isNotEmpty) {
      if (color == '#000000') {
        // Default font color.
        style.remove('color');
      } else if (!color.startsWith('#')) {
        // We've a gradient which is not possible for a font color
        // so use a workaround.
        style['background'] = color;
        style['backgroundClip'] = 'text';
        style['color'] = 'transparent';
      }
    }

    if (baselineShift != 0) {
      style['verticalAlign'] = measureToString(baselineShift);
    }

    // TODO: fontHorizontalScale
    // TODO: fontVerticalScale

    style['fontKerning'] = kerningMode == 'none' ? 'none' : 'normal';
    style['letterSpacing'] = measureToString(letterSpacing);

    if (lineThrough != 0) {
      style['textDecoration'] = 'line-through';
      if (lineThrough == 2) {
        style['textDecorationStyle'] = 'double';
      }
    }

    // TODO: lineThroughPeriod

    if (overline != 0) {
      style['textDecoration'] = 'overline';
      if (overline == 2) {
        style['textDecorationStyle'] = 'double';
      }
    }

    // TODO: overlinePeriod

    style['fontStyle'] = posture;
    style['fontSize'] = measureToString(0.99 * size);

    setFontFamily(this, this, $globalData!.fontFinder, style);

    if (underline != 0) {
      style['textDecoration'] = 'underline';
      if (underline == 2) {
        style['textDecorationStyle'] = 'double';
      }
    }

    // TODO: underlinePeriod

    style['fontWeight'] = weight;

    return style;
  }
}

class Format extends XFAObject {
  Format(XFAAttributes attributes) : super(_nsId, 'format', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['picture'] = null;
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  Picture? get picture => prop('picture');

  @override
  Format $createInstance() => Format(XFAAttributes());
}

class Handler extends StringObject {
  Handler(XFAAttributes attributes) : super(_nsId, 'handler') {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Handler $createInstance() => Handler(XFAAttributes());
}

class Hyphenation extends XFAObject {
  Hyphenation(XFAAttributes attributes) : super(_nsId, 'hyphenation') {
    this['excludeAllCaps'] = getInteger(
        data: attributes['excludeAllCaps'],
        defaultValue: 0,
        validate: (x) => x == 1);
    this['excludeInitialCap'] = getInteger(
        data: attributes['excludeInitialCap'],
        defaultValue: 0,
        validate: (x) => x == 1);
    this['hyphenate'] = getInteger(
        data: attributes['hyphenate'],
        defaultValue: 0,
        validate: (x) => x == 1);
    this['id'] = attributes['id'] ?? '';
    this['pushCharacterCount'] = getInteger(
        data: attributes['pushCharacterCount'],
        defaultValue: 3,
        validate: (x) => x >= 0);
    this['remainCharacterCount'] = getInteger(
        data: attributes['remainCharacterCount'],
        defaultValue: 3,
        validate: (x) => x >= 0);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['wordCharacterCount'] = getInteger(
        data: attributes['wordCharacterCount'],
        defaultValue: 7,
        validate: (x) => x >= 0);
  }

  int get excludeAllCaps => prop('excludeAllCaps');
  int get excludeInitialCap => prop('excludeInitialCap');
  int get hyphenate => prop('hyphenate');
  String get id => prop('id');
  int get pushCharacterCount => prop('pushCharacterCount');
  int get remainCharacterCount => prop('remainCharacterCount');
  String get use => prop('use');
  String get usehref => prop('usehref');
  int get wordCharacterCount => prop('wordCharacterCount');

  @override
  Hyphenation $createInstance() => Hyphenation(XFAAttributes());
}

class Image extends StringObject {
  Image(XFAAttributes attributes) : super(_nsId, 'image') {
    this['aspect'] = getStringOption(attributes['aspect'], [
      'fit',
      'actual',
      'height',
      'none',
      'width',
    ]);
    this['contentType'] = attributes['contentType'] ?? '';
    this['href'] = attributes['href'] ?? '';
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['transferEncoding'] = getStringOption(attributes['transferEncoding'], [
      'base64',
      'none',
      'package',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get aspect => prop('aspect');
  String get contentType => prop('contentType');
  String get href => prop('href');
  String get id => prop('id');
  String get name => prop('name');
  String get transferEncoding => prop('transferEncoding');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Image $createInstance() => Image(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    if (contentType.isNotEmpty && !_mimes.contains(contentType.toLowerCase())) {
      return HTMLResult.empty;
    }

    var buffer = $globalData?.images?[href];
    if (buffer == null && (href.isNotEmpty || !jsTruthy($content))) {
      // In general, we don't get remote data and use what we have
      // in the pdf itself, so no picture for non null href.
      return HTMLResult.empty;
    }

    if (buffer == null && transferEncoding == 'base64') {
      try {
        buffer = base64Decode(
          ($content as String).replaceAll(RegExp(r'\s+'), ''),
        );
      } on FormatException {
        buffer = null;
      }
    }

    if (buffer == null) {
      return HTMLResult.empty;
    }

    if (contentType.isEmpty) {
      for (final (header, type) in _imagesHeaders) {
        if (buffer.length > header.length && _startsWith(buffer, header)) {
          this['contentType'] = type;
          break;
        }
      }
      if (contentType.isEmpty) {
        return HTMLResult.empty;
      }
    }

    // TODO: Firefox doesn't support natively tiff (and tif) format.
    // Upstream creates a blob URL (`URL.createObjectURL`), which isn't
    // available in the (DOM-free) core: a data URL is used instead.
    final src = 'data:$contentType;base64,${base64Encode(buffer)}';
    XFAStyle? style;
    switch (aspect) {
      case 'fit':
      case 'actual':
        // TODO: check what to do with actual.
        // Normally we should return {auto, auto} for it but
        // it implies some wrong rendering (see xfa_bug1716816.pdf).
        break;
      case 'height':
        style = <String, Object?>{
          'height': '100%',
          'objectFit': 'fill',
        };
      case 'none':
        style = <String, Object?>{
          'width': '100%',
          'height': '100%',
          'objectFit': 'fill',
        };
      case 'width':
        style = <String, Object?>{
          'width': '100%',
          'objectFit': 'fill',
        };
    }
    final parent = $getParent();
    final grandpa = parent?.$getParent();
    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'img',
      'attributes': <String, Object?>{
        'class': <String>['xfaImage'],
        'style': style,
        'src': src,
        'alt': grandpa != null ? _ariaLabel(grandpa) : null,
      },
    });
  }
}

class ImageEdit extends XFAObject {
  ImageEdit(XFAAttributes attributes)
      : super(_nsId, 'imageEdit', hasChildren: true) {
    this['data'] = getStringOption(attributes['data'], ['link', 'embed']);
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['border'] = null;
    this['extras'] = null;
    this['margin'] = null;
  }

  String get data => prop('data');
  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Border? get border => prop('border');
  Extras? get extras => prop('extras');
  Margin? get margin => prop('margin');

  @override
  ImageEdit $createInstance() => ImageEdit(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    if (data == 'embed') {
      return HTMLResult.withSuccess(<String, Object?>{
        'name': 'div',
        'children': <Object?>[],
        'attributes': <String, Object?>{},
      });
    }

    return HTMLResult.empty;
  }
}

class Integer extends ContentObject {
  Integer(XFAAttributes attributes) : super(_nsId, 'integer') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Integer $createInstance() => Integer(XFAAttributes());

  @override
  void $finalize() {
    final number = jsParseInt(($content as String).trim());
    $content = number.isNaN ? null : number.toInt();
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final content = $content;
    return _valueToHtml(content != null ? jsToString(content) : '');
  }
}

class Issuers extends XFAObject {
  Issuers(XFAAttributes attributes)
      : super(_nsId, 'issuers', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['certificate'] = XFAObjectArray<Certificate>();
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<Certificate> get certificate => prop('certificate');

  @override
  Issuers $createInstance() => Issuers(XFAAttributes());
}

class Items extends XFAObject {
  Items(XFAAttributes attributes) : super(_nsId, 'items', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['ref'] = attributes['ref'] ?? '';
    this['save'] = getInteger(
        data: attributes['save'], defaultValue: 0, validate: (x) => x == 1);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['boolean'] = XFAObjectArray<BooleanElement>();
    this['date'] = XFAObjectArray<DateElement>();
    this['dateTime'] = XFAObjectArray<DateTime>();
    this['decimal'] = XFAObjectArray<Decimal>();
    this['exData'] = XFAObjectArray<ExData>();
    this['float'] = XFAObjectArray<Float>();
    this['image'] = XFAObjectArray<Image>();
    this['integer'] = XFAObjectArray<Integer>();
    this['text'] = XFAObjectArray<Text>();
    this['time'] = XFAObjectArray<Time>();
  }

  String get id => prop('id');
  String get name => prop('name');
  String get presence => prop('presence');
  String get ref => prop('ref');
  int get save => prop('save');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<BooleanElement> get boolean => prop('boolean');
  XFAObjectArray<DateElement> get date => prop('date');
  XFAObjectArray<DateTime> get dateTime => prop('dateTime');
  XFAObjectArray<Decimal> get decimal => prop('decimal');
  XFAObjectArray<ExData> get exData => prop('exData');
  XFAObjectArray<Float> get float => prop('float');
  XFAObjectArray<Image> get image => prop('image');
  XFAObjectArray<Integer> get integer => prop('integer');
  XFAObjectArray<Text> get text => prop('text');
  XFAObjectArray<Time> get time => prop('time');

  @override
  Items $createInstance() => Items(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final output = <String>[];
    for (final child in $getChildren()) {
      output.add(child.$text());
    }
    return HTMLResult.withSuccess(output);
  }
}

class Keep extends XFAObject {
  Keep(XFAAttributes attributes) : super(_nsId, 'keep', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    const options = ['none', 'contentArea', 'pageArea'];
    this['intact'] = getStringOption(attributes['intact'], options);
    this['next'] = getStringOption(attributes['next'], options);
    this['previous'] = getStringOption(attributes['previous'], options);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
  }

  String get id => prop('id');
  String get intact => prop('intact');
  String get next => prop('next');
  String get previous => prop('previous');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');

  @override
  Keep $createInstance() => Keep(XFAAttributes());
}

class KeyUsage extends XFAObject {
  KeyUsage(XFAAttributes attributes) : super(_nsId, 'keyUsage') {
    const options = ['', 'yes', 'no'];
    this['crlSign'] = getStringOption(attributes['crlSign'], options);
    this['dataEncipherment'] =
        getStringOption(attributes['dataEncipherment'], options);
    this['decipherOnly'] = getStringOption(attributes['decipherOnly'], options);
    this['digitalSignature'] =
        getStringOption(attributes['digitalSignature'], options);
    this['encipherOnly'] = getStringOption(attributes['encipherOnly'], options);
    this['id'] = attributes['id'] ?? '';
    this['keyAgreement'] = getStringOption(attributes['keyAgreement'], options);
    this['keyCertSign'] = getStringOption(attributes['keyCertSign'], options);
    this['keyEncipherment'] =
        getStringOption(attributes['keyEncipherment'], options);
    this['nonRepudiation'] =
        getStringOption(attributes['nonRepudiation'], options);
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get crlSign => prop('crlSign');
  String get dataEncipherment => prop('dataEncipherment');
  String get decipherOnly => prop('decipherOnly');
  String get digitalSignature => prop('digitalSignature');
  String get encipherOnly => prop('encipherOnly');
  String get id => prop('id');
  String get keyAgreement => prop('keyAgreement');
  String get keyCertSign => prop('keyCertSign');
  String get keyEncipherment => prop('keyEncipherment');
  String get nonRepudiation => prop('nonRepudiation');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  KeyUsage $createInstance() => KeyUsage(XFAAttributes());
}

class Line extends XFAObject {
  Line(XFAAttributes attributes) : super(_nsId, 'line', hasChildren: true) {
    this['hand'] =
        getStringOption(attributes['hand'], ['even', 'left', 'right']);
    this['id'] = attributes['id'] ?? '';
    this['slope'] = getStringOption(attributes['slope'], ['\\', '/']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['edge'] = null;
  }

  String get hand => prop('hand');
  String get id => prop('id');
  String get slope => prop('slope');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Edge? get edge => prop('edge');

  @override
  Line $createInstance() => Line(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final parent = $getParent()!.$getParent()!;
    final edge = this.edge ?? Edge(XFAAttributes());
    final edgeStyle = edge.$toStyle();
    final style = <String, Object?>{};
    final thickness = edge.presence == 'visible' ? edge.thickness : 0.0;
    style['strokeWidth'] = measureToString(thickness);
    style['stroke'] = edgeStyle['color'];
    Object x1, y1, x2, y2;
    Object? width = '100%';
    Object? height = '100%';

    // Upstream compares a possibly empty ("") dimension with a number:
    // `"" <= thickness` is true when the thickness is positive.
    bool lowerOrEqual(Object? dim) =>
        (dim is num ? dim.toDouble() : (dim == '' ? 0.0 : double.nan)) <=
        thickness;

    if (lowerOrEqual(parent['w'])) {
      (x1, y1, x2, y2) = ('50%', 0, '50%', '100%');
      width = style['strokeWidth'];
    } else if (lowerOrEqual(parent['h'])) {
      (x1, y1, x2, y2) = (0, '50%', '100%', '50%');
      height = style['strokeWidth'];
    } else if (slope == r'\') {
      (x1, y1, x2, y2) = (0, 0, '100%', '100%');
    } else {
      (x1, y1, x2, y2) = (0, '100%', '100%', 0);
    }

    final line = <String, Object?>{
      'name': 'line',
      'attributes': <String, Object?>{
        'xmlns': _svgNs,
        'x1': x1,
        'y1': y1,
        'x2': x2,
        'y2': y2,
        'style': style,
      },
    };

    final svgStyle = <String, Object?>{
      'overflow': 'visible',
    };
    final svg = <String, Object?>{
      'name': 'svg',
      'children': <Object?>[line],
      'attributes': <String, Object?>{
        'xmlns': _svgNs,
        'width': width,
        'height': height,
        'style': svgStyle,
      },
    };

    if (_hasMargin(parent)) {
      return HTMLResult.withSuccess(<String, Object?>{
        'name': 'div',
        'attributes': <String, Object?>{
          'style': <String, Object?>{
            'display': 'inline',
            'width': '100%',
            'height': '100%',
          },
        },
        'children': <Object?>[svg],
      });
    }

    svgStyle['position'] = 'absolute';
    return HTMLResult.withSuccess(svg);
  }
}

class Linear extends XFAObject {
  Linear(XFAAttributes attributes) : super(_nsId, 'linear', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] = getStringOption(attributes['type'], [
      'toRight',
      'toBottom',
      'toLeft',
      'toTop',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['color'] = null;
    this['extras'] = null;
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Color? get color => prop('color');
  Extras? get extras => prop('extras');

  @override
  Linear $createInstance() => Linear(XFAAttributes());

  @override
  String $toStyle([Object? startColor]) {
    final start = startColor is Color ? startColor.$toStyle() : '#FFFFFF';
    final transf = type
        .replaceFirstMapped(RegExp('([RBLT])'), (m) => ' ${m.group(1)}')
        .toLowerCase();
    final endColor = color != null ? color!.$toStyle() : '#000000';
    return 'linear-gradient($transf, $start, $endColor)';
  }
}

class LockDocument extends ContentObject {
  LockDocument(XFAAttributes attributes) : super(_nsId, 'lockDocument') {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  LockDocument $createInstance() => LockDocument(XFAAttributes());

  @override
  void $finalize() {
    $content = getStringOption($content as String?, ['auto', '0', '1']);
  }
}

class Manifest extends XFAObject {
  Manifest(XFAAttributes attributes)
      : super(_nsId, 'manifest', hasChildren: true) {
    this['action'] = getStringOption(attributes['action'], [
      'include',
      'all',
      'exclude',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['ref'] = XFAObjectArray<RefElement>();
  }

  String get action => prop('action');
  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  XFAObjectArray<RefElement> get ref => prop('ref');

  @override
  Manifest $createInstance() => Manifest(XFAAttributes());
}

class Margin extends XFAObject {
  Margin(XFAAttributes attributes) : super(_nsId, 'margin', hasChildren: true) {
    this['bottomInset'] = getMeasurement(attributes['bottomInset'], '0');
    this['id'] = attributes['id'] ?? '';
    this['leftInset'] = getMeasurement(attributes['leftInset'], '0');
    this['rightInset'] = getMeasurement(attributes['rightInset'], '0');
    this['topInset'] = getMeasurement(attributes['topInset'], '0');
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
  }

  double get bottomInset => prop('bottomInset');
  String get id => prop('id');
  double get leftInset => prop('leftInset');
  double get rightInset => prop('rightInset');
  double get topInset => prop('topInset');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');

  @override
  Margin $createInstance() => Margin(XFAAttributes());

  @override
  XFAStyle $toStyle([Object? arg]) {
    return <String, Object?>{
      'margin': '${measureToString(topInset)} '
          '${measureToString(rightInset)} '
          '${measureToString(bottomInset)} '
          '${measureToString(leftInset)}',
    };
  }
}

class Mdp extends XFAObject {
  Mdp(XFAAttributes attributes) : super(_nsId, 'mdp') {
    this['id'] = attributes['id'] ?? '';
    this['permissions'] = getInteger(
        data: attributes['permissions'],
        defaultValue: 2,
        validate: (x) => x == 1 || x == 3);
    this['signatureType'] = getStringOption(attributes['signatureType'], [
      'filler',
      'author',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  int get permissions => prop('permissions');
  String get signatureType => prop('signatureType');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Mdp $createInstance() => Mdp(XFAAttributes());
}

class Medium extends XFAObject {
  Medium(XFAAttributes attributes) : super(_nsId, 'medium') {
    this['id'] = attributes['id'] ?? '';
    this['imagingBBox'] = getBBox(attributes['imagingBBox']);
    this['long'] = getMeasurement(attributes['long']);
    this['orientation'] = getStringOption(attributes['orientation'], [
      'portrait',
      'landscape',
    ]);
    this['short'] = getMeasurement(attributes['short']);
    this['stock'] = attributes['stock'] ?? '';
    this['trayIn'] = getStringOption(attributes['trayIn'], [
      'auto',
      'delegate',
      'pageFront',
    ]);
    this['trayOut'] =
        getStringOption(attributes['trayOut'], ['auto', 'delegate']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  XFABBox get imagingBBox => prop('imagingBBox');
  double get long => prop('long');
  String get orientation => prop('orientation');
  double get short => prop('short');
  String get stock => prop('stock');
  String get trayIn => prop('trayIn');
  String get trayOut => prop('trayOut');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Medium $createInstance() => Medium(XFAAttributes());
}

class Message extends XFAObject {
  Message(XFAAttributes attributes)
      : super(_nsId, 'message', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['text'] = XFAObjectArray<Text>();
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<Text> get text => prop('text');

  @override
  Message $createInstance() => Message(XFAAttributes());
}

class NumericEdit extends XFAObject {
  NumericEdit(XFAAttributes attributes)
      : super(_nsId, 'numericEdit', hasChildren: true) {
    this['hScrollPolicy'] = getStringOption(attributes['hScrollPolicy'], [
      'auto',
      'off',
      'on',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['border'] = null;
    this['comb'] = null;
    this['extras'] = null;
    this['margin'] = null;
  }

  String get hScrollPolicy => prop('hScrollPolicy');
  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Border? get border => prop('border');
  Comb? get comb => prop('comb');
  Extras? get extras => prop('extras');
  Margin? get margin => prop('margin');

  @override
  NumericEdit $createInstance() => NumericEdit(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: incomplete.
    final style = toStyle(this, ['border', 'font', 'margin']);
    final field = $getParent()!.$getParent()!;
    final attributes = <String, Object?>{
      'type': 'text',
      'fieldId': field.$uid,
      'dataId': field.$data?.$uid ?? field.$uid,
      'class': <String>['xfaTextfield'],
      'style': style,
      'aria-label': _ariaLabel(field),
      'aria-required': false,
    };
    final html = <String, Object?>{
      'name': 'input',
      'attributes': attributes,
    };

    if (_isRequired(field)) {
      attributes['aria-required'] = true;
      attributes['required'] = true;
    }

    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'label',
      'attributes': <String, Object?>{
        'class': <String>['xfaLabel'],
      },
      'children': <Object?>[html],
    });
  }
}

class Occur extends XFAObject {
  Occur(XFAAttributes attributes) : super(_nsId, 'occur', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['initial'] = attributes['initial'] != ''
        ? _getIntegerOr(attributes['initial'], '')
        : '';
    this['max'] = attributes['max'] != ''
        ? getInteger(
            data: attributes['max'],
            defaultValue: -1,
            validate: (x) => true,
          )
        : '';
    this['min'] = attributes['min'] != ''
        ? getInteger(
            data: attributes['min'],
            defaultValue: 1,
            validate: (x) => true,
          )
        : '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
  }

  String get id => prop('id');
  int get initial => prop('initial');
  int get max => prop('max');
  int get min => prop('min');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');

  @override
  Occur $createInstance() => Occur(XFAAttributes());

  @override
  void $clean(Builder builder) {
    // Upstream overrides `$clean` without calling the parent method.
    final parent = $getParent();
    final originalMin = this['min'];

    if (this['min'] == '') {
      this['min'] = parent is PageArea || parent is PageSet ? 0 : 1;
    }
    if (this['max'] == '') {
      if (originalMin == '') {
        this['max'] = parent is PageArea || parent is PageSet ? -1 : 1;
      } else {
        this['max'] = this['min'];
      }
    }

    if (this['max'] != -1 && (this['max'] as int) < (this['min'] as int)) {
      this['max'] = this['min'];
    }

    if (this['initial'] == '') {
      this['initial'] = parent is Template ? 1 : this['min'];
    }
  }
}

class Oid extends StringObject {
  Oid(XFAAttributes attributes) : super(_nsId, 'oid') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Oid $createInstance() => Oid(XFAAttributes());
}

class Oids extends XFAObject {
  Oids(XFAAttributes attributes) : super(_nsId, 'oids', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['oid'] = XFAObjectArray<Oid>();
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<Oid> get oid => prop('oid');

  @override
  Oids $createInstance() => Oids(XFAAttributes());
}

class Overflow extends XFAObject {
  Overflow(XFAAttributes attributes) : super(_nsId, 'overflow') {
    this['id'] = attributes['id'] ?? '';
    this['leader'] = attributes['leader'] ?? '';
    this['target'] = attributes['target'] ?? '';
    this['trailer'] = attributes['trailer'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get leader => prop('leader');
  String get target => prop('target');
  String get trailer => prop('trailer');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Overflow $createInstance() => Overflow(XFAAttributes());

  XFAExtra $getExtra() {
    var extra = $extra;
    if (extra == null) {
      final parent = $getParent();
      final root = $getTemplateRoot() as Template;
      final target = root.$searchNode(this.target, parent);
      final leader = root.$searchNode(this.leader, parent);
      final trailer = root.$searchNode(this.trailer, parent);
      XFAObject? first(List<XFANode?>? nodes) {
        final node = nodes?[0];
        return node is XFAObject ? node : null;
      }

      extra = $extra = XFAExtra()
        ..target = first(target)
        ..leader = first(leader)
        ..trailer = first(trailer)
        ..addLeader = false
        ..addTrailer = false;
    }
    return extra;
  }
}

class PageArea extends XFAObject {
  PageArea(XFAAttributes attributes)
      : super(_nsId, 'pageArea', hasChildren: true) {
    this['blankOrNotBlank'] = getStringOption(attributes['blankOrNotBlank'], [
      'any',
      'blank',
      'notBlank',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['initialNumber'] = getInteger(
        data: attributes['initialNumber'],
        defaultValue: 1,
        validate: (x) => true);
    this['name'] = attributes['name'] ?? '';
    this['numbered'] = getInteger(
        data: attributes['numbered'], defaultValue: 1, validate: (x) => true);
    this['oddOrEven'] = getStringOption(attributes['oddOrEven'], [
      'any',
      'even',
      'odd',
    ]);
    this['pagePosition'] = getStringOption(attributes['pagePosition'], [
      'any',
      'first',
      'last',
      'only',
      'rest',
    ]);
    this['relevant'] = getRelevant(attributes['relevant']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['desc'] = null;
    this['extras'] = null;
    this['medium'] = null;
    this['occur'] = null;
    this['area'] = XFAObjectArray<Area>();
    this['contentArea'] = XFAObjectArray<ContentArea>();
    this['draw'] = XFAObjectArray<Draw>();
    this['exclGroup'] = XFAObjectArray<ExclGroup>();
    this['field'] = XFAObjectArray<Field>();
    this['subform'] = XFAObjectArray<Subform>();
  }

  String get blankOrNotBlank => prop('blankOrNotBlank');
  String get id => prop('id');
  int get initialNumber => prop('initialNumber');
  String get name => prop('name');
  int get numbered => prop('numbered');
  String get oddOrEven => prop('oddOrEven');
  String get pagePosition => prop('pagePosition');
  List<XFARelevant> get relevant => prop('relevant');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Desc? get desc => prop('desc');
  Extras? get extras => prop('extras');
  Medium? get medium => prop('medium');
  Occur? get occur => prop('occur');
  XFAObjectArray<Area> get area => prop('area');
  XFAObjectArray<ContentArea> get contentArea => prop('contentArea');
  XFAObjectArray<Draw> get draw => prop('draw');
  XFAObjectArray<ExclGroup> get exclGroup => prop('exclGroup');
  XFAObjectArray<Field> get field => prop('field');
  XFAObjectArray<Subform> get subform => prop('subform');

  @override
  PageArea $createInstance() => PageArea(XFAAttributes());

  bool $isUsable() {
    final extra = $extra;
    if (extra == null) {
      $extra = XFAExtra()..numberOfUse = 0;
      return true;
    }
    final occur = this.occur;
    return occur == null || occur.max == -1 || extra.numberOfUse < occur.max;
  }

  void $cleanPage() {
    $extra = null;
  }

  PageArea? $getNextPage() {
    $extra ??= XFAExtra()..numberOfUse = 0;

    final parent = $getParent()! as PageSet;
    if (parent.relation == 'orderedOccurrence') {
      if ($isUsable()) {
        $extra!.numberOfUse += 1;
        return this;
      }
    }

    return parent.$getNextPage();
  }

  @override
  XFAAvailableSpace? $getAvailableSpace() {
    return $extra!.space ?? (width: 0, height: 0);
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: incomplete.
    final extra = $extra ??= XFAExtra()..numberOfUse = 1;

    final children = <Object?>[];
    extra.children = children;

    final style = <String, Object?>{};
    final medium = this.medium;
    if (medium != null && medium.short != 0 && medium.long != 0) {
      style['width'] = measureToString(medium.short);
      style['height'] = measureToString(medium.long);
      extra.space = (width: medium.short, height: medium.long);
      if (medium.orientation == 'landscape') {
        final x = style['width'];
        style['width'] = style['height'];
        style['height'] = x;
        extra.space = (width: medium.long, height: medium.short);
      }
    } else {
      warn('XFA - No medium specified in pageArea: please file a bug.');
    }

    $childrenToHTML(
      filter: {'area', 'draw', 'field', 'subform'},
      include: true,
    );

    // contentarea must be the last container to be sure it is
    // on top of the others.
    $childrenToHTML(
      filter: {'contentArea'},
      include: true,
    );

    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'div',
      'children': children,
      'attributes': <String, Object?>{
        'class': <String>['xfaPage'],
        'id': $uid,
        'style': style,
        'xfaName': name,
      },
    });
  }
}

class PageSet extends XFAObject {
  PageSet(XFAAttributes attributes)
      : super(_nsId, 'pageSet', hasChildren: true) {
    this['duplexImposition'] = getStringOption(attributes['duplexImposition'], [
      'longEdge',
      'shortEdge',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['relation'] = getStringOption(attributes['relation'], [
      'orderedOccurrence',
      'duplexPaginated',
      'simplexPaginated',
    ]);
    this['relevant'] = getRelevant(attributes['relevant']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['occur'] = null;
    this['pageArea'] = XFAObjectArray<PageArea>();
    this['pageSet'] = XFAObjectArray<PageSet>();
  }

  String get duplexImposition => prop('duplexImposition');
  String get id => prop('id');
  String get name => prop('name');
  String get relation => prop('relation');
  List<XFARelevant> get relevant => prop('relevant');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  Occur? get occur => prop('occur');
  XFAObjectArray<PageArea> get pageArea => prop('pageArea');
  XFAObjectArray<PageSet> get pageSet => prop('pageSet');

  @override
  PageSet $createInstance() => PageSet(XFAAttributes());

  void $cleanPage() {
    for (final page in pageArea.children) {
      page.$cleanPage();
    }
    for (final page in pageSet.children) {
      page.$cleanPage();
    }
  }

  bool $isUsable() {
    final occur = this.occur;
    return occur == null || occur.max == -1 || $extra!.numberOfUse < occur.max;
  }

  PageArea? $getNextPage() {
    final extra = $extra ??= XFAExtra()
      ..numberOfUse = 1
      ..pageIndex = -1
      ..pageSetIndex = -1;

    if (relation == 'orderedOccurrence') {
      if (extra.pageIndex + 1 < pageArea.children.length) {
        extra.pageIndex += 1;
        final pageArea = this.pageArea.children[extra.pageIndex];
        return pageArea.$getNextPage();
      }

      if (extra.pageSetIndex + 1 < pageSet.children.length) {
        extra.pageSetIndex += 1;
        return pageSet.children[extra.pageSetIndex].$getNextPage();
      }

      if ($isUsable()) {
        extra.numberOfUse += 1;
        extra.pageIndex = -1;
        extra.pageSetIndex = -1;
        return $getNextPage();
      }

      final parent = $getParent();
      if (parent is PageSet) {
        return parent.$getNextPage();
      }

      $cleanPage();
      return $getNextPage();
    }
    final pageNumber = $getTemplateRoot().$extra!.pageNumber;
    final parity = pageNumber % 2 == 0 ? 'even' : 'odd';
    final position = pageNumber == 0 ? 'first' : 'rest';

    final pages = pageArea.children;
    var page = pages
        .where((p) => p.oddOrEven == parity && p.pagePosition == position)
        .firstOrNull;
    if (page != null) {
      return page;
    }

    page = pages
        .where((p) => p.oddOrEven == 'any' && p.pagePosition == position)
        .firstOrNull;
    if (page != null) {
      return page;
    }

    page = pages
        .where((p) => p.oddOrEven == 'any' && p.pagePosition == 'any')
        .firstOrNull;
    if (page != null) {
      return page;
    }

    return pages.firstOrNull;
  }
}

class Para extends XFAObject {
  Para(XFAAttributes attributes) : super(_nsId, 'para', hasChildren: true) {
    this['hAlign'] = getStringOption(attributes['hAlign'], [
      'left',
      'center',
      'justify',
      'justifyAll',
      'radix',
      'right',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['lineHeight'] = attributes.isSet('lineHeight')
        ? getMeasurement(attributes['lineHeight'], '0pt')
        : '';
    this['marginLeft'] = attributes.isSet('marginLeft')
        ? getMeasurement(attributes['marginLeft'], '0pt')
        : '';
    this['marginRight'] = attributes.isSet('marginRight')
        ? getMeasurement(attributes['marginRight'], '0pt')
        : '';
    this['orphans'] = getInteger(
        data: attributes['orphans'], defaultValue: 0, validate: (x) => x >= 0);
    this['preserve'] = attributes['preserve'] ?? '';
    this['radixOffset'] = attributes.isSet('radixOffset')
        ? getMeasurement(attributes['radixOffset'], '0pt')
        : '';
    this['spaceAbove'] = attributes.isSet('spaceAbove')
        ? getMeasurement(attributes['spaceAbove'], '0pt')
        : '';
    this['spaceBelow'] = attributes.isSet('spaceBelow')
        ? getMeasurement(attributes['spaceBelow'], '0pt')
        : '';
    // Upstream calls `getMeasurement(this.tabDefault)` (undefined here).
    this['tabDefault'] =
        attributes.isSet('tabDefault') ? getMeasurement(null) : '';
    var tabStopIndex = 0;
    this['tabStops'] = (attributes['tabStops'] ?? '')
        .trim()
        .split(RegExp(r'\s+'))
        .map<Object>((x) => tabStopIndex++ % 2 == 1 ? getMeasurement(x) : x)
        .toList();
    this['textIndent'] = attributes.isSet('textIndent')
        ? getMeasurement(attributes['textIndent'], '0pt')
        : '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['vAlign'] = getStringOption(attributes['vAlign'], [
      'top',
      'bottom',
      'middle',
    ]);
    this['widows'] = getInteger(
        data: attributes['widows'], defaultValue: 0, validate: (x) => x >= 0);
    this['hyphenation'] = null;
  }

  String get hAlign => prop('hAlign');
  String get id => prop('id');
  Object get lineHeight => prop('lineHeight');
  Object get marginLeft => prop('marginLeft');
  Object get marginRight => prop('marginRight');
  int get orphans => prop('orphans');
  String get preserve => prop('preserve');
  Object get radixOffset => prop('radixOffset');
  Object get spaceAbove => prop('spaceAbove');
  Object get spaceBelow => prop('spaceBelow');
  Object get tabDefault => prop('tabDefault');
  List<Object> get tabStops => prop('tabStops');
  Object get textIndent => prop('textIndent');
  String get use => prop('use');
  String get usehref => prop('usehref');
  String get vAlign => prop('vAlign');
  int get widows => prop('widows');
  Hyphenation? get hyphenation => prop('hyphenation');

  @override
  Para $createInstance() => Para(XFAAttributes());

  @override
  XFAStyle $toStyle([Object? arg]) {
    final style = toStyle(this, ['hAlign']);
    if (marginLeft != '') {
      style['paddingLeft'] = measureToString(marginLeft);
    }
    if (marginRight != '') {
      style['paddingRight'] = measureToString(marginRight);
    }
    if (spaceAbove != '') {
      style['paddingTop'] = measureToString(spaceAbove);
    }
    if (spaceBelow != '') {
      style['paddingBottom'] = measureToString(spaceBelow);
    }
    if (textIndent != '') {
      style['textIndent'] = measureToString(textIndent);
      fixTextIndent(style);
    }

    final lineHeight = this.lineHeight;
    if (lineHeight is num && lineHeight > 0) {
      style['lineHeight'] = measureToString(lineHeight);
    }

    if (tabDefault != '') {
      style['tabSize'] = measureToString(tabDefault);
    }

    if (tabStops.isNotEmpty) {
      // TODO
    }

    // Upstream reads `this.hyphenatation` (sic) which is always undefined.
    final hyphenatation = this['hyphenatation'];
    if (hyphenatation is XFAObject) {
      final hyphenationStyle = hyphenatation.$toStyle();
      if (hyphenationStyle is XFAStyle) {
        style.addAll(hyphenationStyle);
      }
    }

    return style;
  }
}

class PasswordEdit extends XFAObject {
  PasswordEdit(XFAAttributes attributes)
      : super(_nsId, 'passwordEdit', hasChildren: true) {
    this['hScrollPolicy'] = getStringOption(attributes['hScrollPolicy'], [
      'auto',
      'off',
      'on',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['passwordChar'] = attributes.or('passwordChar', '*');
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['border'] = null;
    this['extras'] = null;
    this['margin'] = null;
  }

  String get hScrollPolicy => prop('hScrollPolicy');
  String get id => prop('id');
  String get passwordChar => prop('passwordChar');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Border? get border => prop('border');
  Extras? get extras => prop('extras');
  Margin? get margin => prop('margin');

  @override
  PasswordEdit $createInstance() => PasswordEdit(XFAAttributes());
}

class Pattern extends XFAObject {
  Pattern(XFAAttributes attributes)
      : super(_nsId, 'pattern', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] = getStringOption(attributes['type'], [
      'crossHatch',
      'crossDiagonal',
      'diagonalLeft',
      'diagonalRight',
      'horizontal',
      'vertical',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['color'] = null;
    this['extras'] = null;
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Color? get color => prop('color');
  Extras? get extras => prop('extras');

  @override
  Pattern $createInstance() => Pattern(XFAAttributes());

  @override
  String $toStyle([Object? startColor]) {
    final start = startColor is Color ? startColor.$toStyle() : '#FFFFFF';
    final endColor = color != null ? color!.$toStyle() : '#000000';
    const width = 5;
    const cmd = 'repeating-linear-gradient';
    final colors = '$start,$start ${width}px,$endColor ${width}px,$endColor '
        '${2 * width}px';
    switch (type) {
      case 'crossHatch':
        return '$cmd(to top,$colors) $cmd(to right,$colors)';
      case 'crossDiagonal':
        return '$cmd(45deg,$colors) $cmd(-45deg,$colors)';
      case 'diagonalLeft':
        return '$cmd(45deg,$colors)';
      case 'diagonalRight':
        return '$cmd(-45deg,$colors)';
      case 'horizontal':
        return '$cmd(to top,$colors)';
      case 'vertical':
        return '$cmd(to right,$colors)';
    }

    return '';
  }
}

class Picture extends StringObject {
  Picture(XFAAttributes attributes) : super(_nsId, 'picture') {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Picture $createInstance() => Picture(XFAAttributes());
}

class Proto extends XFAObject {
  Proto(XFAAttributes attributes) : super(_nsId, 'proto', hasChildren: true) {
    this['appearanceFilter'] = XFAObjectArray<AppearanceFilter>();
    this['arc'] = XFAObjectArray<Arc>();
    this['area'] = XFAObjectArray<Area>();
    this['assist'] = XFAObjectArray<Assist>();
    this['barcode'] = XFAObjectArray<Barcode>();
    this['bindItems'] = XFAObjectArray<BindItems>();
    this['bookend'] = XFAObjectArray<Bookend>();
    this['boolean'] = XFAObjectArray<BooleanElement>();
    this['border'] = XFAObjectArray<Border>();
    this['break'] = XFAObjectArray<Break>();
    this['breakAfter'] = XFAObjectArray<BreakAfter>();
    this['breakBefore'] = XFAObjectArray<BreakBefore>();
    this['button'] = XFAObjectArray<Button>();
    this['calculate'] = XFAObjectArray<Calculate>();
    this['caption'] = XFAObjectArray<Caption>();
    this['certificate'] = XFAObjectArray<Certificate>();
    this['certificates'] = XFAObjectArray<Certificates>();
    this['checkButton'] = XFAObjectArray<CheckButton>();
    this['choiceList'] = XFAObjectArray<ChoiceList>();
    this['color'] = XFAObjectArray<Color>();
    this['comb'] = XFAObjectArray<Comb>();
    this['connect'] = XFAObjectArray<Connect>();
    this['contentArea'] = XFAObjectArray<ContentArea>();
    this['corner'] = XFAObjectArray<Corner>();
    this['date'] = XFAObjectArray<DateElement>();
    this['dateTime'] = XFAObjectArray<DateTime>();
    this['dateTimeEdit'] = XFAObjectArray<DateTimeEdit>();
    this['decimal'] = XFAObjectArray<Decimal>();
    this['defaultUi'] = XFAObjectArray<DefaultUi>();
    this['desc'] = XFAObjectArray<Desc>();
    this['digestMethod'] = XFAObjectArray<DigestMethod>();
    this['digestMethods'] = XFAObjectArray<DigestMethods>();
    this['draw'] = XFAObjectArray<Draw>();
    this['edge'] = XFAObjectArray<Edge>();
    this['encoding'] = XFAObjectArray<Encoding>();
    this['encodings'] = XFAObjectArray<Encodings>();
    this['encrypt'] = XFAObjectArray<Encrypt>();
    this['encryptData'] = XFAObjectArray<EncryptData>();
    this['encryption'] = XFAObjectArray<Encryption>();
    this['encryptionMethod'] = XFAObjectArray<EncryptionMethod>();
    this['encryptionMethods'] = XFAObjectArray<EncryptionMethods>();
    this['event'] = XFAObjectArray<Event>();
    this['exData'] = XFAObjectArray<ExData>();
    this['exObject'] = XFAObjectArray<ExObject>();
    this['exclGroup'] = XFAObjectArray<ExclGroup>();
    this['execute'] = XFAObjectArray<Execute>();
    this['extras'] = XFAObjectArray<Extras>();
    this['field'] = XFAObjectArray<Field>();
    this['fill'] = XFAObjectArray<Fill>();
    this['filter'] = XFAObjectArray<Filter>();
    this['float'] = XFAObjectArray<Float>();
    this['font'] = XFAObjectArray<Font>();
    this['format'] = XFAObjectArray<Format>();
    this['handler'] = XFAObjectArray<Handler>();
    this['hyphenation'] = XFAObjectArray<Hyphenation>();
    this['image'] = XFAObjectArray<Image>();
    this['imageEdit'] = XFAObjectArray<ImageEdit>();
    this['integer'] = XFAObjectArray<Integer>();
    this['issuers'] = XFAObjectArray<Issuers>();
    this['items'] = XFAObjectArray<Items>();
    this['keep'] = XFAObjectArray<Keep>();
    this['keyUsage'] = XFAObjectArray<KeyUsage>();
    this['line'] = XFAObjectArray<Line>();
    this['linear'] = XFAObjectArray<Linear>();
    this['lockDocument'] = XFAObjectArray<LockDocument>();
    this['manifest'] = XFAObjectArray<Manifest>();
    this['margin'] = XFAObjectArray<Margin>();
    this['mdp'] = XFAObjectArray<Mdp>();
    this['medium'] = XFAObjectArray<Medium>();
    this['message'] = XFAObjectArray<Message>();
    this['numericEdit'] = XFAObjectArray<NumericEdit>();
    this['occur'] = XFAObjectArray<Occur>();
    this['oid'] = XFAObjectArray<Oid>();
    this['oids'] = XFAObjectArray<Oids>();
    this['overflow'] = XFAObjectArray<Overflow>();
    this['pageArea'] = XFAObjectArray<PageArea>();
    this['pageSet'] = XFAObjectArray<PageSet>();
    this['para'] = XFAObjectArray<Para>();
    this['passwordEdit'] = XFAObjectArray<PasswordEdit>();
    this['pattern'] = XFAObjectArray<Pattern>();
    this['picture'] = XFAObjectArray<Picture>();
    this['radial'] = XFAObjectArray<Radial>();
    this['reason'] = XFAObjectArray<Reason>();
    this['reasons'] = XFAObjectArray<Reasons>();
    this['rectangle'] = XFAObjectArray<Rectangle>();
    this['ref'] = XFAObjectArray<RefElement>();
    this['script'] = XFAObjectArray<Script>();
    this['setProperty'] = XFAObjectArray<SetProperty>();
    this['signData'] = XFAObjectArray<SignData>();
    this['signature'] = XFAObjectArray<Signature>();
    this['signing'] = XFAObjectArray<Signing>();
    this['solid'] = XFAObjectArray<Solid>();
    this['speak'] = XFAObjectArray<Speak>();
    this['stipple'] = XFAObjectArray<Stipple>();
    this['subform'] = XFAObjectArray<Subform>();
    this['subformSet'] = XFAObjectArray<SubformSet>();
    this['subjectDN'] = XFAObjectArray<SubjectDN>();
    this['subjectDNs'] = XFAObjectArray<SubjectDNs>();
    this['submit'] = XFAObjectArray<Submit>();
    this['text'] = XFAObjectArray<Text>();
    this['textEdit'] = XFAObjectArray<TextEdit>();
    this['time'] = XFAObjectArray<Time>();
    this['timeStamp'] = XFAObjectArray<TimeStamp>();
    this['toolTip'] = XFAObjectArray<ToolTip>();
    this['traversal'] = XFAObjectArray<Traversal>();
    this['traverse'] = XFAObjectArray<Traverse>();
    this['ui'] = XFAObjectArray<Ui>();
    this['validate'] = XFAObjectArray<Validate>();
    this['value'] = XFAObjectArray<Value>();
    this['variables'] = XFAObjectArray<Variables>();
  }

  XFAObjectArray<AppearanceFilter> get appearanceFilter =>
      prop('appearanceFilter');
  XFAObjectArray<Arc> get arc => prop('arc');
  XFAObjectArray<Area> get area => prop('area');
  XFAObjectArray<Assist> get assist => prop('assist');
  XFAObjectArray<Barcode> get barcode => prop('barcode');
  XFAObjectArray<BindItems> get bindItems => prop('bindItems');
  XFAObjectArray<Bookend> get bookend => prop('bookend');
  XFAObjectArray<BooleanElement> get boolean => prop('boolean');
  XFAObjectArray<Border> get border => prop('border');
  XFAObjectArray<Break> get break_ => prop('break');
  XFAObjectArray<BreakAfter> get breakAfter => prop('breakAfter');
  XFAObjectArray<BreakBefore> get breakBefore => prop('breakBefore');
  XFAObjectArray<Button> get button => prop('button');
  XFAObjectArray<Calculate> get calculate => prop('calculate');
  XFAObjectArray<Caption> get caption => prop('caption');
  XFAObjectArray<Certificate> get certificate => prop('certificate');
  XFAObjectArray<Certificates> get certificates => prop('certificates');
  XFAObjectArray<CheckButton> get checkButton => prop('checkButton');
  XFAObjectArray<ChoiceList> get choiceList => prop('choiceList');
  XFAObjectArray<Color> get color => prop('color');
  XFAObjectArray<Comb> get comb => prop('comb');
  XFAObjectArray<Connect> get connect => prop('connect');
  XFAObjectArray<ContentArea> get contentArea => prop('contentArea');
  XFAObjectArray<Corner> get corner => prop('corner');
  XFAObjectArray<DateElement> get date => prop('date');
  XFAObjectArray<DateTime> get dateTime => prop('dateTime');
  XFAObjectArray<DateTimeEdit> get dateTimeEdit => prop('dateTimeEdit');
  XFAObjectArray<Decimal> get decimal => prop('decimal');
  XFAObjectArray<DefaultUi> get defaultUi => prop('defaultUi');
  XFAObjectArray<Desc> get desc => prop('desc');
  XFAObjectArray<DigestMethod> get digestMethod => prop('digestMethod');
  XFAObjectArray<DigestMethods> get digestMethods => prop('digestMethods');
  XFAObjectArray<Draw> get draw => prop('draw');
  XFAObjectArray<Edge> get edge => prop('edge');
  XFAObjectArray<Encoding> get encoding => prop('encoding');
  XFAObjectArray<Encodings> get encodings => prop('encodings');
  XFAObjectArray<Encrypt> get encrypt => prop('encrypt');
  XFAObjectArray<EncryptData> get encryptData => prop('encryptData');
  XFAObjectArray<Encryption> get encryption => prop('encryption');
  XFAObjectArray<EncryptionMethod> get encryptionMethod =>
      prop('encryptionMethod');
  XFAObjectArray<EncryptionMethods> get encryptionMethods =>
      prop('encryptionMethods');
  XFAObjectArray<Event> get event => prop('event');
  XFAObjectArray<ExData> get exData => prop('exData');
  XFAObjectArray<ExObject> get exObject => prop('exObject');
  XFAObjectArray<ExclGroup> get exclGroup => prop('exclGroup');
  XFAObjectArray<Execute> get execute => prop('execute');
  XFAObjectArray<Extras> get extras => prop('extras');
  XFAObjectArray<Field> get field => prop('field');
  XFAObjectArray<Fill> get fill => prop('fill');
  XFAObjectArray<Filter> get filter => prop('filter');
  XFAObjectArray<Float> get float => prop('float');
  XFAObjectArray<Font> get font => prop('font');
  XFAObjectArray<Format> get format => prop('format');
  XFAObjectArray<Handler> get handler => prop('handler');
  XFAObjectArray<Hyphenation> get hyphenation => prop('hyphenation');
  XFAObjectArray<Image> get image => prop('image');
  XFAObjectArray<ImageEdit> get imageEdit => prop('imageEdit');
  XFAObjectArray<Integer> get integer => prop('integer');
  XFAObjectArray<Issuers> get issuers => prop('issuers');
  XFAObjectArray<Items> get items => prop('items');
  XFAObjectArray<Keep> get keep => prop('keep');
  XFAObjectArray<KeyUsage> get keyUsage => prop('keyUsage');
  XFAObjectArray<Line> get line => prop('line');
  XFAObjectArray<Linear> get linear => prop('linear');
  XFAObjectArray<LockDocument> get lockDocument => prop('lockDocument');
  XFAObjectArray<Manifest> get manifest => prop('manifest');
  XFAObjectArray<Margin> get margin => prop('margin');
  XFAObjectArray<Mdp> get mdp => prop('mdp');
  XFAObjectArray<Medium> get medium => prop('medium');
  XFAObjectArray<Message> get message => prop('message');
  XFAObjectArray<NumericEdit> get numericEdit => prop('numericEdit');
  XFAObjectArray<Occur> get occur => prop('occur');
  XFAObjectArray<Oid> get oid => prop('oid');
  XFAObjectArray<Oids> get oids => prop('oids');
  XFAObjectArray<Overflow> get overflow => prop('overflow');
  XFAObjectArray<PageArea> get pageArea => prop('pageArea');
  XFAObjectArray<PageSet> get pageSet => prop('pageSet');
  XFAObjectArray<Para> get para => prop('para');
  XFAObjectArray<PasswordEdit> get passwordEdit => prop('passwordEdit');
  XFAObjectArray<Pattern> get pattern => prop('pattern');
  XFAObjectArray<Picture> get picture => prop('picture');
  XFAObjectArray<Radial> get radial => prop('radial');
  XFAObjectArray<Reason> get reason => prop('reason');
  XFAObjectArray<Reasons> get reasons => prop('reasons');
  XFAObjectArray<Rectangle> get rectangle => prop('rectangle');
  XFAObjectArray<RefElement> get ref => prop('ref');
  XFAObjectArray<Script> get script => prop('script');
  XFAObjectArray<SetProperty> get setProperty => prop('setProperty');
  XFAObjectArray<SignData> get signData => prop('signData');
  XFAObjectArray<Signature> get signature => prop('signature');
  XFAObjectArray<Signing> get signing => prop('signing');
  XFAObjectArray<Solid> get solid => prop('solid');
  XFAObjectArray<Speak> get speak => prop('speak');
  XFAObjectArray<Stipple> get stipple => prop('stipple');
  XFAObjectArray<Subform> get subform => prop('subform');
  XFAObjectArray<SubformSet> get subformSet => prop('subformSet');
  XFAObjectArray<SubjectDN> get subjectDN => prop('subjectDN');
  XFAObjectArray<SubjectDNs> get subjectDNs => prop('subjectDNs');
  XFAObjectArray<Submit> get submit => prop('submit');
  XFAObjectArray<Text> get text => prop('text');
  XFAObjectArray<TextEdit> get textEdit => prop('textEdit');
  XFAObjectArray<Time> get time => prop('time');
  XFAObjectArray<TimeStamp> get timeStamp => prop('timeStamp');
  XFAObjectArray<ToolTip> get toolTip => prop('toolTip');
  XFAObjectArray<Traversal> get traversal => prop('traversal');
  XFAObjectArray<Traverse> get traverse => prop('traverse');
  XFAObjectArray<Ui> get ui => prop('ui');
  XFAObjectArray<Validate> get validate => prop('validate');
  XFAObjectArray<Value> get value => prop('value');
  XFAObjectArray<Variables> get variables => prop('variables');

  @override
  Proto $createInstance() => Proto(XFAAttributes());
}

class Radial extends XFAObject {
  Radial(XFAAttributes attributes) : super(_nsId, 'radial', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] = getStringOption(attributes['type'], ['toEdge', 'toCenter']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['color'] = null;
    this['extras'] = null;
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Color? get color => prop('color');
  Extras? get extras => prop('extras');

  @override
  Radial $createInstance() => Radial(XFAAttributes());

  @override
  String $toStyle([Object? startColor]) {
    final start = startColor is Color ? startColor.$toStyle() : '#FFFFFF';
    final endColor = color != null ? color!.$toStyle() : '#000000';
    final colors = type == 'toEdge' ? '$start,$endColor' : '$endColor,$start';
    return 'radial-gradient(circle at center, $colors)';
  }
}

class Reason extends StringObject {
  Reason(XFAAttributes attributes) : super(_nsId, 'reason') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Reason $createInstance() => Reason(XFAAttributes());
}

class Reasons extends XFAObject {
  Reasons(XFAAttributes attributes)
      : super(_nsId, 'reasons', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['reason'] = XFAObjectArray<Reason>();
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<Reason> get reason => prop('reason');

  @override
  Reasons $createInstance() => Reasons(XFAAttributes());
}

class Rectangle extends XFAObject {
  Rectangle(XFAAttributes attributes)
      : super(_nsId, 'rectangle', hasChildren: true) {
    this['hand'] =
        getStringOption(attributes['hand'], ['even', 'left', 'right']);
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['corner'] = XFAObjectArray<Corner>(4);
    this['edge'] = XFAObjectArray<Edge>(4);
    this['fill'] = null;
  }

  String get hand => prop('hand');
  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<Corner> get corner => prop('corner');
  XFAObjectArray<Edge> get edge => prop('edge');
  Fill? get fill => prop('fill');

  @override
  Rectangle $createInstance() => Rectangle(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final edge = this.edge.children.isNotEmpty
        ? this.edge.children[0]
        : Edge(XFAAttributes());
    final edgeStyle = edge.$toStyle();
    final style = <String, Object?>{};
    final fill = this.fill;
    if (fill?.presence == 'visible') {
      style.addAll(fill!.$toStyle());
    } else {
      style['fill'] = 'transparent';
    }
    style['strokeWidth'] = measureToString(
      edge.presence == 'visible' ? edge.thickness : 0,
    );
    style['stroke'] = edgeStyle['color'];

    final corner = this.corner.children.isNotEmpty
        ? this.corner.children[0]
        : Corner(XFAAttributes());
    final cornerStyle = corner.$toStyle();

    final rect = <String, Object?>{
      'name': 'rect',
      'attributes': <String, Object?>{
        'xmlns': _svgNs,
        'width': '100%',
        'height': '100%',
        'x': 0,
        'y': 0,
        'rx': cornerStyle['radius'],
        'ry': cornerStyle['radius'],
        'style': style,
      },
    };

    final svgStyle = <String, Object?>{
      'overflow': 'visible',
    };
    final svg = <String, Object?>{
      'name': 'svg',
      'children': <Object?>[rect],
      'attributes': <String, Object?>{
        'xmlns': _svgNs,
        'style': svgStyle,
        'width': '100%',
        'height': '100%',
      },
    };

    final parent = $getParent()!.$getParent();
    if (_hasMargin(parent)) {
      return HTMLResult.withSuccess(<String, Object?>{
        'name': 'div',
        'attributes': <String, Object?>{
          'style': <String, Object?>{
            'display': 'inline',
            'width': '100%',
            'height': '100%',
          },
        },
        'children': <Object?>[svg],
      });
    }

    svgStyle['position'] = 'absolute';
    return HTMLResult.withSuccess(svg);
  }
}

class RefElement extends StringObject {
  RefElement(XFAAttributes attributes) : super(_nsId, 'ref') {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  RefElement $createInstance() => RefElement(XFAAttributes());
}

class Script extends StringObject {
  Script(XFAAttributes attributes) : super(_nsId, 'script') {
    this['binding'] = attributes['binding'] ?? '';
    this['contentType'] = attributes['contentType'] ?? '';
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['runAt'] = getStringOption(attributes['runAt'], [
      'client',
      'both',
      'server',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get binding => prop('binding');
  String get contentType => prop('contentType');
  String get id => prop('id');
  String get name => prop('name');
  String get runAt => prop('runAt');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Script $createInstance() => Script(XFAAttributes());
}

class SetProperty extends XFAObject {
  SetProperty(XFAAttributes attributes) : super(_nsId, 'setProperty') {
    this['connection'] = attributes['connection'] ?? '';
    this['ref'] = attributes['ref'] ?? '';
    this['target'] = attributes['target'] ?? '';
  }

  String get connection => prop('connection');
  String get ref => prop('ref');
  String get target => prop('target');

  @override
  SetProperty $createInstance() => SetProperty(XFAAttributes());
}

class SignData extends XFAObject {
  SignData(XFAAttributes attributes)
      : super(_nsId, 'signData', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['operation'] = getStringOption(attributes['operation'], [
      'sign',
      'clear',
      'verify',
    ]);
    this['ref'] = attributes['ref'] ?? '';
    this['target'] = attributes['target'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['filter'] = null;
    this['manifest'] = null;
  }

  String get id => prop('id');
  String get operation => prop('operation');
  String get ref => prop('ref');
  String get target => prop('target');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Filter? get filter => prop('filter');
  Manifest? get manifest => prop('manifest');

  @override
  SignData $createInstance() => SignData(XFAAttributes());
}

class Signature extends XFAObject {
  Signature(XFAAttributes attributes)
      : super(_nsId, 'signature', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] = getStringOption(attributes['type'], ['PDF1.3', 'PDF1.6']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['border'] = null;
    this['extras'] = null;
    this['filter'] = null;
    this['manifest'] = null;
    this['margin'] = null;
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Border? get border => prop('border');
  Extras? get extras => prop('extras');
  Filter? get filter => prop('filter');
  Manifest? get manifest => prop('manifest');
  Margin? get margin => prop('margin');

  @override
  Signature $createInstance() => Signature(XFAAttributes());
}

class Signing extends XFAObject {
  Signing(XFAAttributes attributes)
      : super(_nsId, 'signing', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['certificate'] = XFAObjectArray<Certificate>();
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<Certificate> get certificate => prop('certificate');

  @override
  Signing $createInstance() => Signing(XFAAttributes());
}

class Solid extends XFAObject {
  Solid(XFAAttributes attributes) : super(_nsId, 'solid', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');

  @override
  Solid $createInstance() => Solid(XFAAttributes());

  @override
  String? $toStyle([Object? startColor]) {
    return startColor is Color ? startColor.$toStyle() : '#FFFFFF';
  }
}

class Speak extends StringObject {
  Speak(XFAAttributes attributes) : super(_nsId, 'speak') {
    this['disable'] = getInteger(
        data: attributes['disable'], defaultValue: 0, validate: (x) => x == 1);
    this['id'] = attributes['id'] ?? '';
    this['priority'] = getStringOption(attributes['priority'], [
      'custom',
      'caption',
      'name',
      'toolTip',
    ]);
    this['rid'] = attributes['rid'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  int get disable => prop('disable');
  String get id => prop('id');
  String get priority => prop('priority');
  String get rid => prop('rid');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Speak $createInstance() => Speak(XFAAttributes());
}

class Stipple extends XFAObject {
  Stipple(XFAAttributes attributes)
      : super(_nsId, 'stipple', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['rate'] = getInteger(
        data: attributes['rate'],
        defaultValue: 50,
        validate: (x) => x >= 0 && x <= 100);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['color'] = null;
    this['extras'] = null;
  }

  String get id => prop('id');
  int get rate => prop('rate');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Color? get color => prop('color');
  Extras? get extras => prop('extras');

  @override
  Stipple $createInstance() => Stipple(XFAAttributes());

  @override
  String $toStyle([Object? bgColor]) {
    final alpha = rate / 100;
    // Upstream reads `bgColor.value` and `this.value` (the latter doesn't
    // exist on stipple, `this.color.value` is used here).
    final bg = bgColor is Color && bgColor.value is XFAColor
        ? bgColor.value as XFAColor
        : (r: 0, g: 0, b: 0);
    final value = color?.value;
    final fg = value is XFAColor ? value : (r: 0, g: 0, b: 0);
    return Util.makeHexColor(
      (bg.r * (1 - alpha) + fg.r * alpha).round(),
      (bg.g * (1 - alpha) + fg.g * alpha).round(),
      (bg.b * (1 - alpha) + fg.b * alpha).round(),
    );
  }
}

class Subform extends XFAObject {
  Subform(XFAAttributes attributes)
      : super(_nsId, 'subform', hasChildren: true) {
    this['access'] = getStringOption(attributes['access'], [
      'open',
      'nonInteractive',
      'protected',
      'readOnly',
    ]);
    this['allowMacro'] = getInteger(
        data: attributes['allowMacro'],
        defaultValue: 0,
        validate: (x) => x == 1);
    this['anchorType'] = getStringOption(attributes['anchorType'], [
      'topLeft',
      'bottomCenter',
      'bottomLeft',
      'bottomRight',
      'middleCenter',
      'middleLeft',
      'middleRight',
      'topCenter',
      'topRight',
    ]);
    this['colSpan'] = getInteger(
        data: attributes['colSpan'],
        defaultValue: 1,
        validate: (n) => n >= 1 || n == -1);
    this['columnWidths'] = (attributes['columnWidths'] ?? '')
        .trim()
        .split(RegExp(r'\s+'))
        .map((x) => x == '-1' ? -1.0 : getMeasurement(x))
        .toList();
    this['h'] = attributes.isSet('h') ? getMeasurement(attributes['h']) : '';
    this['hAlign'] = getStringOption(attributes['hAlign'], [
      'left',
      'center',
      'justify',
      'justifyAll',
      'radix',
      'right',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['layout'] = getStringOption(attributes['layout'], [
      'position',
      'lr-tb',
      'rl-row',
      'rl-tb',
      'row',
      'table',
      'tb',
    ]);
    this['locale'] = attributes['locale'] ?? '';
    this['maxH'] = getMeasurement(attributes['maxH'], '0pt');
    this['maxW'] = getMeasurement(attributes['maxW'], '0pt');
    this['mergeMode'] = getStringOption(attributes['mergeMode'], [
      'consumeData',
      'matchTemplate',
    ]);
    this['minH'] = getMeasurement(attributes['minH'], '0pt');
    this['minW'] = getMeasurement(attributes['minW'], '0pt');
    this['name'] = attributes['name'] ?? '';
    this['presence'] = getStringOption(attributes['presence'], [
      'visible',
      'hidden',
      'inactive',
      'invisible',
    ]);
    this['relevant'] = getRelevant(attributes['relevant']);
    this['restoreState'] = getStringOption(attributes['restoreState'], [
      'manual',
      'auto',
    ]);
    this['scope'] = getStringOption(attributes['scope'], ['name', 'none']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['w'] = attributes.isSet('w') ? getMeasurement(attributes['w']) : '';
    this['x'] = getMeasurement(attributes['x'], '0pt');
    this['y'] = getMeasurement(attributes['y'], '0pt');
    this['assist'] = null;
    this['bind'] = null;
    this['bookend'] = null;
    this['border'] = null;
    this['break'] = null;
    this['calculate'] = null;
    this['desc'] = null;
    this['extras'] = null;
    this['keep'] = null;
    this['margin'] = null;
    this['occur'] = null;
    this['overflow'] = null;
    this['pageSet'] = null;
    this['para'] = null;
    this['traversal'] = null;
    this['validate'] = null;
    this['variables'] = null;
    this['area'] = XFAObjectArray<Area>();
    this['breakAfter'] = XFAObjectArray<BreakAfter>();
    this['breakBefore'] = XFAObjectArray<BreakBefore>();
    this['connect'] = XFAObjectArray<Connect>();
    this['draw'] = XFAObjectArray<Draw>();
    this['event'] = XFAObjectArray<Event>();
    this['exObject'] = XFAObjectArray<ExObject>();
    this['exclGroup'] = XFAObjectArray<ExclGroup>();
    this['field'] = XFAObjectArray<Field>();
    this['proto'] = XFAObjectArray<Proto>();
    this['setProperty'] = XFAObjectArray<SetProperty>();
    this['subform'] = XFAObjectArray<Subform>();
    this['subformSet'] = XFAObjectArray<SubformSet>();
  }

  String get access => prop('access');
  int get allowMacro => prop('allowMacro');
  String get anchorType => prop('anchorType');
  int get colSpan => prop('colSpan');
  List<double> get columnWidths => prop('columnWidths');
  Object get h => prop('h');
  String get hAlign => prop('hAlign');
  String get id => prop('id');
  String get layout => prop('layout');
  String get locale => prop('locale');
  double get maxH => prop('maxH');
  double get maxW => prop('maxW');
  String get mergeMode => prop('mergeMode');
  double get minH => prop('minH');
  double get minW => prop('minW');
  String get name => prop('name');
  String get presence => prop('presence');
  List<XFARelevant> get relevant => prop('relevant');
  String get restoreState => prop('restoreState');
  String get scope => prop('scope');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Object get w => prop('w');
  double get x => prop('x');
  double get y => prop('y');
  Assist? get assist => prop('assist');
  Bind? get bind => prop('bind');
  Bookend? get bookend => prop('bookend');
  Border? get border => prop('border');
  Break? get break_ => prop('break');
  Calculate? get calculate => prop('calculate');
  Desc? get desc => prop('desc');
  Extras? get extras => prop('extras');
  Keep? get keep => prop('keep');
  Margin? get margin => prop('margin');
  Occur? get occur => prop('occur');
  Overflow? get overflow => prop('overflow');
  PageSet? get pageSet => prop('pageSet');
  Para? get para => prop('para');
  Traversal? get traversal => prop('traversal');
  Validate? get validate => prop('validate');
  Variables? get variables => prop('variables');
  XFAObjectArray<Area> get area => prop('area');
  XFAObjectArray<BreakAfter> get breakAfter => prop('breakAfter');
  XFAObjectArray<BreakBefore> get breakBefore => prop('breakBefore');
  XFAObjectArray<Connect> get connect => prop('connect');
  XFAObjectArray<Draw> get draw => prop('draw');
  XFAObjectArray<Event> get event => prop('event');
  XFAObjectArray<ExObject> get exObject => prop('exObject');
  XFAObjectArray<ExclGroup> get exclGroup => prop('exclGroup');
  XFAObjectArray<Field> get field => prop('field');
  XFAObjectArray<Proto> get proto => prop('proto');
  XFAObjectArray<SetProperty> get setProperty => prop('setProperty');
  XFAObjectArray<Subform> get subform => prop('subform');
  XFAObjectArray<SubformSet> get subformSet => prop('subformSet');

  @override
  Subform $createInstance() => Subform(XFAAttributes());

  @override
  XFAObject? $getSubformParent() {
    final override = subformParentOverride;
    if (override != null) {
      return override();
    }
    final parent = $getParent();
    if (parent is SubformSet) {
      return parent.$getSubformParent();
    }
    return parent;
  }

  @override
  bool $isBindable() => true;

  @override
  bool $isThereMoreWidth() {
    return (layout.endsWith('-tb') &&
            $extra!.attempt == 0 &&
            $extra!.numberInLine > 0) ||
        $getParent()!.$isThereMoreWidth();
  }

  @override
  Iterable<XFAObject> $getContainedChildren() sync* {
    // This function is overriden in order to fake that subforms under
    // this set are in fact under parent subform.
    yield* _getContainedChildren(this);
  }

  @override
  XFAHtml? $flushHTML() => flushHTML(this);

  @override
  void $addHTML(Object? html, List<double>? bbox) {
    addHTML(this, html, bbox!);
  }

  @override
  XFAAvailableSpace? $getAvailableSpace() => getAvailableSpace(this);

  @override
  bool $isSplittable() {
    // We cannot cache the result here because the contentArea
    // can change.
    final parent = $getSubformParent()!;
    if (!parent.$isSplittable()) {
      return false;
    }

    final extra = $extra!;
    final cached = extra.isSplittable;
    if (cached != null) {
      return cached;
    }

    if (layout == 'position' || layout.contains('row')) {
      extra.isSplittable = false;
      return false;
    }

    final keep = this.keep;
    if (keep != null && keep.intact != 'none') {
      extra.isSplittable = false;
      return false;
    }

    final parentLayout = parent['layout'];
    if (parentLayout is String &&
        parentLayout.endsWith('-tb') &&
        parent.$extra!.numberInLine != 0) {
      // If parent can fit in w=100 and there's already an element which takes
      // 90 then we've 10 for this element. Suppose this element has a tb layout
      // and 5 elements have a width of 7 and the 6th has a width of 20:
      // then this element (and all its content) must move on the next line.
      // If this element is splittable then the first 5 children will stay
      // at the end of the line: we don't want that.
      return false;
    }

    extra.isSplittable = true;

    return true;
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    _setTabIndex(this);

    final brk = break_;
    if (brk != null) {
      // break element is deprecated so plug it on one of its replacement
      // breakBefore or breakAfter.
      if (brk.after != 'auto' || brk.afterTarget != '') {
        final node = BreakAfter(
          XFAAttributes({
            'targetType': brk.after,
            'target': brk.afterTarget,
            'startNew': brk.startNew.toString(),
          }),
        );
        node.$globalData = $globalData;
        $appendChild(node);
        breakAfter.push(node);
      }

      if (brk.before != 'auto' || brk.beforeTarget != '') {
        final node = BreakBefore(
          XFAAttributes({
            'targetType': brk.before,
            'target': brk.beforeTarget,
            'startNew': brk.startNew.toString(),
          }),
        );
        node.$globalData = $globalData;
        $appendChild(node);
        breakBefore.push(node);
      }

      if (brk.overflowTarget != '') {
        final node = Overflow(
          XFAAttributes({
            'target': brk.overflowTarget,
            'leader': brk.overflowLeader,
            'trailer': brk.overflowTrailer,
          }),
        );
        node.$globalData = $globalData;
        $appendChild(node);
        // Upstream calls `this.overflow.push(node)` but `overflow` is a
        // single node property here.
        final previous = this.overflow;
        if (previous != null) {
          $removeChild(previous);
        }
        this['overflow'] = node;
      }

      $removeChild(brk);
      this['break'] = null;
    }

    if (presence == 'hidden' || presence == 'inactive') {
      return HTMLResult.empty;
    }

    if (breakBefore.children.length > 1 || breakAfter.children.length > 1) {
      // Specs are always talking about the breakBefore element
      // and it doesn't really make sense to have several ones.
      warn(
        'XFA - Several breakBefore or breakAfter in subforms: please file a '
        'bug.',
      );
    }

    if (breakBefore.children.isNotEmpty) {
      final breakBefore = this.breakBefore.children[0];
      if (_handleBreak(breakBefore)) {
        return HTMLResult.fromBreakNode(breakBefore);
      }
    }

    if ($extra?.afterBreakAfter != null) {
      return HTMLResult.empty;
    }

    // TODO: incomplete.
    fixDimensions(this);
    final children = <Object?>[];
    final attributes = <String, Object?>{
      'id': $uid,
      'class': <String>[],
    };

    setAccess(this, attributes['class'] as List<String>);

    final extra = $extra ??= XFAExtra();

    extra
      ..children = children
      ..line = null
      ..attributes = attributes
      ..attempt = 0
      ..numberInLine = 0
      ..availableSpace = (
        width: math.min(_num(w) ?? double.infinity, availableSpace!.width),
        height: math.min(_num(h) ?? double.infinity, availableSpace.height),
      )
      ..width = 0
      ..height = 0
      ..prevHeight = 0
      ..currentWidth = 0;

    final root = $getTemplateRoot();
    final savedNoLayoutFailure = root.$extra!.noLayoutFailure;

    final isSplittable = $isSplittable();
    if (!isSplittable) {
      _setFirstUnsplittable(this);
    }

    if (!checkDimensions(this, availableSpace)) {
      return HTMLResult.failure;
    }

    final filter = {
      'area',
      'draw',
      'exclGroup',
      'field',
      'subform',
      'subformSet',
    };

    if (layout.contains('row')) {
      final columnWidths = $getSubformParent()!['columnWidths'];
      if (columnWidths is List<double> && columnWidths.isNotEmpty) {
        extra.columnWidths = columnWidths;
        extra.currentColumn = 0;
      }
    }

    final style = toStyle(this, [
      'anchorType',
      'dimensions',
      'position',
      'presence',
      'border',
      'margin',
      'hAlign',
    ]);
    final classNames = <String>['xfaSubform'];
    final cl = layoutClass(this);
    if (cl.isNotEmpty) {
      classNames.add(cl);
    }

    attributes['style'] = style;
    attributes['class'] = classNames;

    if (name.isNotEmpty) {
      attributes['xfaName'] = name;
    }

    final overflow = this.overflow;
    if (overflow != null) {
      final overflowExtra = overflow.$getExtra();
      if (overflowExtra.addLeader) {
        overflowExtra.addLeader = false;
        _handleOverflow(this, overflowExtra.leader!, availableSpace);
      }
    }

    $pushPara();
    final isLrTb = layout == 'lr-tb' || layout == 'rl-tb';
    final maxRun = isLrTb ? _maxAttemptsForLrtbLayout : 1;
    for (; extra.attempt < maxRun; extra.attempt++) {
      if (isLrTb && extra.attempt == _maxAttemptsForLrtbLayout - 1) {
        // If the layout is lr-tb then having attempt equals to
        // MAX_ATTEMPTS_FOR_LRTB_LAYOUT-1 means that we're trying to layout
        // on the next line so this on is empty.
        extra.numberInLine = 0;
      }
      final result = $childrenToHTML(filter: filter, include: true);
      if (result.success) {
        break;
      }
      if (result.isBreak()) {
        $popPara();
        return result;
      }
      if (isLrTb &&
          extra.attempt == 0 &&
          extra.numberInLine == 0 &&
          !root.$extra!.noLayoutFailure) {
        // We're failing to put the first element on the line so no
        // need to test on the next line.
        // The goal is not only to avoid some useless checks but to avoid
        // bugs too: if a descendant managed to put a node and failed
        // on the next one, going to the next step here will imply to
        // visit the descendant again, clear [$extra].children and restart
        // on the failing node, consequently the first node just disappears
        // because it has never been flushed.
        extra.attempt = maxRun;
        break;
      }
    }

    $popPara();
    if (!isSplittable) {
      _unsetFirstUnsplittable(this);
    }
    root.$extra!.noLayoutFailure = savedNoLayoutFailure;

    if (extra.attempt == maxRun) {
      if (overflow != null) {
        $getTemplateRoot().$extra!.overflowNode = overflow;
      }

      if (!isSplittable) {
        // Since a new try will happen in a new container with maybe
        // new dimensions, we invalidate already layed out components.
        $extra = null;
      }
      return HTMLResult.failure;
    }

    if (overflow != null) {
      final overflowExtra = overflow.$getExtra();
      if (overflowExtra.addTrailer) {
        overflowExtra.addTrailer = false;
        _handleOverflow(this, overflowExtra.trailer!, availableSpace);
      }
    }

    var marginH = 0.0;
    var marginV = 0.0;
    final margin = this.margin;
    if (margin != null) {
      marginH = margin.leftInset + margin.rightInset;
      marginV = margin.topInset + margin.bottomInset;
    }

    final width = math.max(extra.width + marginH, _num(w) ?? 0);
    final height = math.max(extra.height + marginV, _num(h) ?? 0);
    final bbox = [x, y, width, height];

    if (w == '') {
      style['width'] = measureToString(width);
    }
    if (h == '') {
      style['height'] = measureToString(height);
    }

    if ((style['width'] == '0px' || style['height'] == '0px') &&
        children.isEmpty) {
      return HTMLResult.empty;
    }

    final html = <String, Object?>{
      'name': 'div',
      'attributes': attributes,
      'children': children,
    };

    _applyAssist(this, attributes);

    final result = HTMLResult.withSuccess(createWrapper(this, html), bbox);

    if (breakAfter.children.isNotEmpty) {
      final breakAfter = this.breakAfter.children[0];
      if (_handleBreak(breakAfter)) {
        extra.afterBreakAfter = result;
        return HTMLResult.fromBreakNode(breakAfter);
      }
    }

    $extra = null;

    return result;
  }
}

class SubformSet extends XFAObject {
  SubformSet(XFAAttributes attributes)
      : super(_nsId, 'subformSet', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['relation'] = getStringOption(attributes['relation'], [
      'ordered',
      'choice',
      'unordered',
    ]);
    this['relevant'] = getRelevant(attributes['relevant']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['bookend'] = null;
    this['break'] = null;
    this['desc'] = null;
    this['extras'] = null;
    this['occur'] = null;
    this['overflow'] = null;
    this['breakAfter'] = XFAObjectArray<BreakAfter>();
    this['breakBefore'] = XFAObjectArray<BreakBefore>();
    this['subform'] = XFAObjectArray<Subform>();
    this['subformSet'] = XFAObjectArray<SubformSet>();
    // TODO: need to handle break stuff and relation.
  }

  String get id => prop('id');
  String get name => prop('name');
  String get relation => prop('relation');
  List<XFARelevant> get relevant => prop('relevant');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Bookend? get bookend => prop('bookend');
  Break? get break_ => prop('break');
  Desc? get desc => prop('desc');
  Extras? get extras => prop('extras');
  Occur? get occur => prop('occur');
  Overflow? get overflow => prop('overflow');
  XFAObjectArray<BreakAfter> get breakAfter => prop('breakAfter');
  XFAObjectArray<BreakBefore> get breakBefore => prop('breakBefore');
  XFAObjectArray<Subform> get subform => prop('subform');
  XFAObjectArray<SubformSet> get subformSet => prop('subformSet');

  @override
  SubformSet $createInstance() => SubformSet(XFAAttributes());

  @override
  Iterable<XFAObject> $getContainedChildren() sync* {
    // This function is overriden in order to fake that subforms under
    // this set are in fact under parent subform.
    yield* _getContainedChildren(this);
  }

  @override
  XFAObject? $getSubformParent() {
    final override = subformParentOverride;
    if (override != null) {
      return override();
    }
    var parent = $getParent();
    while (parent != null && parent is! Subform) {
      parent = parent.$getParent();
    }
    return parent;
  }

  @override
  bool $isBindable() => true;
}

class SubjectDN extends ContentObject {
  SubjectDN(XFAAttributes attributes) : super(_nsId, 'subjectDN') {
    this['delimiter'] = attributes.or('delimiter', ',');
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get delimiter => prop('delimiter');
  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  SubjectDN $createInstance() => SubjectDN(XFAAttributes());

  @override
  void $finalize() {
    $content = Map<String, String?>.fromEntries(
      ($content as String).split(delimiter).map((kv) {
        final i = kv.indexOf('=');
        if (i == -1) {
          return MapEntry(kv.trim(), null);
        }
        final rest = kv.substring(i + 1);
        final j = rest.indexOf('=');
        return MapEntry(
          kv.substring(0, i).trim(),
          j == -1 ? rest : rest.substring(0, j),
        );
      }),
    );
  }
}

class SubjectDNs extends XFAObject {
  SubjectDNs(XFAAttributes attributes)
      : super(_nsId, 'subjectDNs', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['subjectDN'] = XFAObjectArray<SubjectDN>();
  }

  String get id => prop('id');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<SubjectDN> get subjectDN => prop('subjectDN');

  @override
  SubjectDNs $createInstance() => SubjectDNs(XFAAttributes());
}

class Submit extends XFAObject {
  Submit(XFAAttributes attributes) : super(_nsId, 'submit', hasChildren: true) {
    this['embedPDF'] = getInteger(
        data: attributes['embedPDF'], defaultValue: 0, validate: (x) => x == 1);
    this['format'] = getStringOption(attributes['format'], [
      'xdp',
      'formdata',
      'pdf',
      'urlencoded',
      'xfd',
      'xml',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['target'] = attributes['target'] ?? '';
    this['textEncoding'] = getKeyword(
      data: attributes['textEncoding']?.toLowerCase() ?? '',
      defaultValue: '',
      validate: (k) =>
          [
            'utf-8',
            'big-five',
            'fontspecific',
            'gbk',
            'gb-18030',
            'gb-2312',
            'ksc-5601',
            'none',
            'shift-jis',
            'ucs-2',
            'utf-16',
          ].contains(k) ||
          RegExp(r'iso-8859-\d{2}').hasMatch(k),
    );
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['xdpContent'] = attributes['xdpContent'] ?? '';
    this['encrypt'] = null;
    this['encryptData'] = XFAObjectArray<EncryptData>();
    this['signData'] = XFAObjectArray<SignData>();
  }

  int get embedPDF => prop('embedPDF');
  String get format => prop('format');
  String get id => prop('id');
  String get target => prop('target');
  String get textEncoding => prop('textEncoding');
  String get use => prop('use');
  String get usehref => prop('usehref');
  String get xdpContent => prop('xdpContent');
  Encrypt? get encrypt => prop('encrypt');
  XFAObjectArray<EncryptData> get encryptData => prop('encryptData');
  XFAObjectArray<SignData> get signData => prop('signData');

  @override
  Submit $createInstance() => Submit(XFAAttributes());
}

class Template extends XFAObject {
  Template(XFAAttributes attributes)
      : super(_nsId, 'template', hasChildren: true) {
    this['baseProfile'] = getStringOption(attributes['baseProfile'], [
      'full',
      'interactiveForms',
    ]);
    this['extras'] = null;
    // Spec is unclear:
    //  A container element that describes a single subform capable of
    //  enclosing other containers.
    // Can we have more than one subform ?
    this['subform'] = XFAObjectArray<Subform>();
  }

  String get baseProfile => prop('baseProfile');
  Extras? get extras => prop('extras');
  XFAObjectArray<Subform> get subform => prop('subform');

  @override
  Template $createInstance() => Template(XFAAttributes());

  @override
  void $finalize() {
    if (subform.children.isEmpty) {
      warn('XFA - No subforms in template node.');
    }
    if (subform.children.length >= 2) {
      warn('XFA - Several subforms in template node: please file a bug.');
    }
    $tabIndex = _defaultTabIndex;
  }

  @override
  bool $isSplittable() => true;

  List<XFANode?>? $searchNode(String expr, XFAObject? container) {
    if (expr.startsWith('#')) {
      // This is an id.
      return [$ids?.get(expr.substring(1))];
    }
    return searchNode(this, container, expr);
  }

  /// This function is a generator because the conversion into
  /// pages is done asynchronously and we want to save the state
  /// of the function where we were in the previous iteration.
  ///
  /// Upstream returns the pages from the generator (`return mainHtml`):
  /// here `null` is yielded after each page and the pages are the last
  /// yielded value.
  Iterable<XFAHtml?> $toPages() sync* {
    if (subform.children.isEmpty) {
      yield <String, Object?>{
        'name': 'div',
        'children': <Object?>[],
      };
      return;
    }
    final extra = $extra = XFAExtra()
      ..overflowNode = null
      ..firstUnsplittable = null
      ..currentContentArea = null
      ..currentPageArea = null
      ..noLayoutFailure = false
      ..pageNumber = 1
      ..paraStack = <XFAObject?>[];

    final root = subform.children[0];
    root.pageSet!.$cleanPage();

    final pageAreas = root.pageSet!.pageArea.children;
    final mainChildren = <Object?>[];
    final mainHtml = <String, Object?>{
      'name': 'div',
      'children': mainChildren,
    };

    PageArea? pageArea;
    XFAObject? breakBefore;
    String? breakBeforeTarget;
    if (root.breakBefore.children.isNotEmpty) {
      final node = root.breakBefore.children[0];
      breakBefore = node;
      breakBeforeTarget = node.target;
    } else if (root.subform.children.isNotEmpty &&
        root.subform.children[0].breakBefore.children.isNotEmpty) {
      final node = root.subform.children[0].breakBefore.children[0];
      breakBefore = node;
      breakBeforeTarget = node.target;
    } else if (root.break_?.beforeTarget.isNotEmpty ?? false) {
      breakBefore = root.break_;
      breakBeforeTarget = root.break_!.beforeTarget;
    } else if (root.subform.children.isNotEmpty &&
        (root.subform.children[0].break_?.beforeTarget.isNotEmpty ?? false)) {
      final node = root.subform.children[0].break_!;
      breakBefore = node;
      breakBeforeTarget = node.beforeTarget;
    }

    if (breakBefore != null) {
      // Upstream checks whether the *list* returned by `$searchNode` is a
      // PageArea, which is never the case.
      final Object? target = $searchNode(
        breakBeforeTarget!,
        breakBefore.$getParent(),
      );
      if (target is PageArea) {
        pageArea = target;
        // Consume breakBefore.
        breakBefore.$extra = XFAExtra();
      }
    }

    pageArea ??= pageAreas[0];

    pageArea.$extra = XFAExtra()..numberOfUse = 1;

    final pageAreaParent = pageArea.$getParent()! as PageSet;
    pageAreaParent.$extra = XFAExtra()
      ..numberOfUse = 1
      ..pageIndex = pageAreaParent.pageArea.children.indexOf(pageArea)
      ..pageSetIndex = 0;

    PageArea? targetPageArea;
    XFAObject? leader;
    XFAObject? trailer;
    var hasSomething = true;
    var hasSomethingCounter = 0;
    var startIndex = 0;

    XFAObject? firstNode(List<XFANode?>? nodes) {
      final node = nodes?[0];
      return node is XFAObject ? node : null;
    }

    while (true) {
      if (!hasSomething) {
        mainChildren.removeLast();
        // Nothing has been added in the previous page
        if (++hasSomethingCounter == _maxEmptyPages) {
          warn('XFA - Something goes wrong: please file a bug.');
          yield mainHtml;
          return;
        }
      } else {
        hasSomethingCounter = 0;
      }

      targetPageArea = null;
      extra.currentPageArea = pageArea;
      final page = pageArea!.$toHTML().html as XFAHtml;
      mainChildren.add(page);
      final pageChildren = page['children'] as List<Object?>;

      if (leader != null) {
        extra.noLayoutFailure = true;
        pageChildren.add(leader.$toHTML(pageArea.$extra!.space).html);
        leader = null;
      }

      if (trailer != null) {
        extra.noLayoutFailure = true;
        pageChildren.add(trailer.$toHTML(pageArea.$extra!.space).html);
        trailer = null;
      }

      final contentAreas = pageArea.contentArea.children;
      final htmlContentAreas = pageChildren
          .whereType<XFAHtml>()
          .where(
            (node) =>
                ((node['attributes'] as XFAHtml?)?['class'] as List<String>?)
                    ?.contains('xfaContentarea') ??
                false,
          )
          .toList();

      hasSomething = false;
      extra.firstUnsplittable = null;
      extra.noLayoutFailure = false;

      void flush(int index) {
        final html = root.$flushHTML();
        if (html != null) {
          hasSomething = hasSomething ||
              ((html['children'] as List<Object?>?)?.isNotEmpty ?? false);
          (htmlContentAreas[index]['children'] as List<Object?>).add(html);
        }
      }

      // `i` is a double because upstream sets it to `Infinity` to stop.
      for (double i = startIndex.toDouble(),
              ii = contentAreas.length.toDouble();
          i < ii;
          i++) {
        final index = i.toInt();
        final contentArea = extra.currentContentArea = contentAreas[index];
        final XFAAvailableSpace space =
            (width: contentArea.w, height: contentArea.h);
        startIndex = 0;

        if (leader != null) {
          (htmlContentAreas[index]['children'] as List<Object?>)
              .add(leader.$toHTML(space).html);
          leader = null;
        }

        if (trailer != null) {
          (htmlContentAreas[index]['children'] as List<Object?>)
              .add(trailer.$toHTML(space).html);
          trailer = null;
        }

        final html = root.$toHTML(space);
        if (html.success) {
          final result = html.html;
          if (result != null) {
            hasSomething = hasSomething ||
                (((result as XFAHtml)['children'] as List<Object?>?)
                        ?.isNotEmpty ??
                    false);
            (htmlContentAreas[index]['children'] as List<Object?>).add(result);
          } else if (!hasSomething && mainChildren.length > 1) {
            mainChildren.removeLast();
          }
          yield mainHtml;
          return;
        }

        if (html.isBreak()) {
          final node = html.breakNode! as _BreakNode;
          flush(index);

          if (node.targetType == 'auto') {
            continue;
          }

          final nodeLeader = node['leader'] as String? ?? '';
          if (nodeLeader.isNotEmpty) {
            leader = firstNode($searchNode(nodeLeader, node.$getParent()));
          }

          final nodeTrailer = node['trailer'] as String? ?? '';
          if (nodeTrailer.isNotEmpty) {
            trailer = firstNode($searchNode(nodeTrailer, node.$getParent()));
          }

          if (node.targetType == 'pageArea') {
            targetPageArea = node.$extra!.target as PageArea?;
            i = double.infinity;
          } else if (node.$extra!.target == null) {
            // We stay on the same page.
            i = node.$extra!.index.toDouble();
          } else {
            targetPageArea = node.$extra!.target as PageArea?;
            startIndex = node.$extra!.index + 1;
            i = double.infinity;
          }

          continue;
        }

        final overflowNode = extra.overflowNode;
        if (overflowNode != null) {
          extra.overflowNode = null;

          final overflowExtra = (overflowNode as Overflow).$getExtra();
          final target = overflowExtra.target;
          overflowExtra.addLeader = overflowExtra.leader != null;
          overflowExtra.addTrailer = overflowExtra.trailer != null;

          flush(index);

          final currentIndex = index;

          i = double.infinity;
          if (target is PageArea) {
            // We must stop the contentAreas filling and go to the next page.
            targetPageArea = target;
          } else if (target is ContentArea) {
            final targetIndex = contentAreas.indexOf(target);
            if (targetIndex != -1) {
              if (targetIndex > currentIndex) {
                // In the next loop iteration `i` will be incremented, note the
                // `continue` just below, hence we need to subtract one here.
                i = targetIndex - 1.0;
              } else {
                // The targetted contentArea has already been filled
                // so create a new page.
                startIndex = targetIndex;
              }
            } else {
              final parentPageArea = target.$getParent()! as PageArea;
              targetPageArea = parentPageArea;
              startIndex = parentPageArea.contentArea.children.indexOf(target);
            }
          }
          continue;
        }

        flush(index);
      }

      extra.pageNumber += 1;
      if (targetPageArea != null) {
        if (targetPageArea.$isUsable()) {
          targetPageArea.$extra!.numberOfUse += 1;
        } else {
          targetPageArea = null;
        }
      }
      pageArea = targetPageArea ?? pageArea.$getNextPage();
      yield null;
    }
  }
}

class Text extends ContentObject {
  Text(XFAAttributes attributes) : super(_nsId, 'text') {
    this['id'] = attributes['id'] ?? '';
    this['maxChars'] = getInteger(
        data: attributes['maxChars'], defaultValue: 0, validate: (x) => x >= 0);
    this['name'] = attributes['name'] ?? '';
    this['rid'] = attributes['rid'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  int get maxChars => prop('maxChars');
  String get name => prop('name');
  String get rid => prop('rid');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Text $createInstance() => Text(XFAAttributes());

  @override
  bool $acceptWhitespace() => true;

  @override
  bool $onChild(XFAObject child) {
    if (child.$namespaceId == NamespaceIds.xhtml.id) {
      $content = child;
      return true;
    }
    warn('XFA - Invalid content in Text: ${child.$nodeName}.');
    return false;
  }

  @override
  void $onText(String str, [bool richText = false]) {
    if ($content is XFAObject) {
      return;
    }
    super.$onText(str);
  }

  @override
  void $finalize() {
    final content = $content;
    if (content is String) {
      $content = content.replaceAll('\r\n', '\n');
    }
  }

  String $getExtra() {
    final content = $content;
    if (content is String) {
      return content
          .split(RegExp('[  \n]'))
          .where((line) => line.isNotEmpty)
          .join('\n');
    }
    return (content as XFAObject).$text();
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    final content = $content;
    if (content is String) {
      //   is a line separator.
      //   is a paragraph separator.
      final html = _valueToHtml(content).html as XFAHtml;

      if (content.contains(' ')) {
        // We've plain text containing a paragraph separator
        // so convert it into a set of <p>.
        html['name'] = 'div';
        final children = html['children'] = <Object?>[];
        content
            .split(' ')
            .map(
              (para) =>
                  // Convert a paragraph into a set of <span> (for lines)
                  // separated by <br>.
                  para.split(RegExp('[ \n]')).expand(
                        (line) => <Object?>[
                          <String, Object?>{
                            'name': 'span',
                            'value': line,
                          },
                          <String, Object?>{
                            'name': 'br',
                          },
                        ],
                      ),
            )
            .forEach((lines) {
          children.add(<String, Object?>{
            'name': 'p',
            'children': lines.toList(),
          });
        });
      } else if (RegExp('[ \n]').hasMatch(content)) {
        html['name'] = 'div';
        final children = html['children'] = <Object?>[];
        // Convert plain text into a set of <span> (for lines)
        // separated by <br>.
        for (final line in content.split(RegExp('[ \n]'))) {
          children.addAll(<Object?>[
            <String, Object?>{
              'name': 'span',
              'value': line,
            },
            <String, Object?>{
              'name': 'br',
            },
          ]);
        }
      }

      return HTMLResult.withSuccess(html);
    }

    return (content as XFAObject).$toHTML(availableSpace);
  }
}

class TextEdit extends XFAObject {
  TextEdit(XFAAttributes attributes)
      : super(_nsId, 'textEdit', hasChildren: true) {
    this['allowRichText'] = getInteger(
        data: attributes['allowRichText'],
        defaultValue: 0,
        validate: (x) => x == 1);
    this['hScrollPolicy'] = getStringOption(attributes['hScrollPolicy'], [
      'auto',
      'off',
      'on',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['multiLine'] = getIntegerOr(
        data: attributes['multiLine'],
        defaultValue: '',
        validate: (x) => x == 0 || x == 1);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['vScrollPolicy'] = getStringOption(attributes['vScrollPolicy'], [
      'auto',
      'off',
      'on',
    ]);
    this['border'] = null;
    this['comb'] = null;
    this['extras'] = null;
    this['margin'] = null;
  }

  int get allowRichText => prop('allowRichText');
  String get hScrollPolicy => prop('hScrollPolicy');
  String get id => prop('id');
  Object? get multiLine => prop('multiLine');
  String get use => prop('use');
  String get usehref => prop('usehref');
  String get vScrollPolicy => prop('vScrollPolicy');
  Border? get border => prop('border');
  Comb? get comb => prop('comb');
  Extras? get extras => prop('extras');
  Margin? get margin => prop('margin');

  @override
  TextEdit $createInstance() => TextEdit(XFAAttributes());

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: incomplete.
    final style = toStyle(this, ['border', 'font', 'margin']);
    XFAHtml html;
    final field = $getParent()!.$getParent()!;
    if (this['multiLine'] == '') {
      this['multiLine'] = field is Draw ? 1 : 0;
    }
    final XFAHtml attributes;
    if (this['multiLine'] == 1) {
      attributes = <String, Object?>{
        'dataId': field.$data?.$uid ?? field.$uid,
        'fieldId': field.$uid,
        'class': <String>['xfaTextfield'],
        'style': style,
        'aria-label': _ariaLabel(field),
        'aria-required': false,
      };
      html = <String, Object?>{
        'name': 'textarea',
        'attributes': attributes,
      };
    } else {
      attributes = <String, Object?>{
        'type': 'text',
        'dataId': field.$data?.$uid ?? field.$uid,
        'fieldId': field.$uid,
        'class': <String>['xfaTextfield'],
        'style': style,
        'aria-label': _ariaLabel(field),
        'aria-required': false,
      };
      html = <String, Object?>{
        'name': 'input',
        'attributes': attributes,
      };
    }

    if (_isRequired(field)) {
      attributes['aria-required'] = true;
      attributes['required'] = true;
    }

    return HTMLResult.withSuccess(<String, Object?>{
      'name': 'label',
      'attributes': <String, Object?>{
        'class': <String>['xfaLabel'],
      },
      'children': <Object?>[html],
    });
  }
}

class Time extends StringObject {
  Time(XFAAttributes attributes) : super(_nsId, 'time') {
    this['id'] = attributes['id'] ?? '';
    this['name'] = attributes['name'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get name => prop('name');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  Time $createInstance() => Time(XFAAttributes());

  @override
  void $finalize() {
    // TODO: need to handle the string as a time and not as a date.
    final date = ($content as String).trim();
    $content = date.isNotEmpty ? _parseDate(date) : null;
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    return _valueToHtml($content != null ? $content.toString() : '');
  }
}

class TimeStamp extends XFAObject {
  TimeStamp(XFAAttributes attributes) : super(_nsId, 'timeStamp') {
    this['id'] = attributes['id'] ?? '';
    this['server'] = attributes['server'] ?? '';
    this['type'] =
        getStringOption(attributes['type'], ['optional', 'required']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get server => prop('server');
  String get type => prop('type');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  TimeStamp $createInstance() => TimeStamp(XFAAttributes());
}

class ToolTip extends StringObject {
  ToolTip(XFAAttributes attributes) : super(_nsId, 'toolTip') {
    this['id'] = attributes['id'] ?? '';
    this['rid'] = attributes['rid'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
  }

  String get id => prop('id');
  String get rid => prop('rid');
  String get use => prop('use');
  String get usehref => prop('usehref');

  @override
  ToolTip $createInstance() => ToolTip(XFAAttributes());
}

class Traversal extends XFAObject {
  Traversal(XFAAttributes attributes)
      : super(_nsId, 'traversal', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['traverse'] = XFAObjectArray<Traverse>();
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  XFAObjectArray<Traverse> get traverse => prop('traverse');

  @override
  Traversal $createInstance() => Traversal(XFAAttributes());
}

class Traverse extends XFAObject {
  Traverse(XFAAttributes attributes)
      : super(_nsId, 'traverse', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['operation'] = getStringOption(attributes['operation'], [
      'next',
      'back',
      'down',
      'first',
      'left',
      'right',
      'up',
    ]);
    this['ref'] = attributes['ref'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['script'] = null;
  }

  String get id => prop('id');
  String get operation => prop('operation');
  String get ref => prop('ref');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  Script? get script => prop('script');

  @override
  Traverse $createInstance() => Traverse(XFAAttributes());

  /// SOM expression: see page 94
  String get name => operation;

  @override
  bool $isTransparent() => false;
}

class Ui extends XFAObject {
  Ui(XFAAttributes attributes) : super(_nsId, 'ui', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['picture'] = null;
    // One-of properties
    this['barcode'] = null;
    this['button'] = null;
    this['checkButton'] = null;
    this['choiceList'] = null;
    this['dateTimeEdit'] = null;
    this['defaultUi'] = null;
    this['imageEdit'] = null;
    this['numericEdit'] = null;
    this['passwordEdit'] = null;
    this['signature'] = null;
    this['textEdit'] = null;
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  Picture? get picture => prop('picture');
  Barcode? get barcode => prop('barcode');
  Button? get button => prop('button');
  CheckButton? get checkButton => prop('checkButton');
  ChoiceList? get choiceList => prop('choiceList');
  DateTimeEdit? get dateTimeEdit => prop('dateTimeEdit');
  DefaultUi? get defaultUi => prop('defaultUi');
  ImageEdit? get imageEdit => prop('imageEdit');
  NumericEdit? get numericEdit => prop('numericEdit');
  PasswordEdit? get passwordEdit => prop('passwordEdit');
  Signature? get signature => prop('signature');
  TextEdit? get textEdit => prop('textEdit');

  @override
  Ui $createInstance() => Ui(XFAAttributes());

  bool _extraComputed = false;
  XFAObject? _uiExtra;

  /// Upstream stores the result in `this[$extra]`.
  XFAObject? $getExtra() {
    if (!_extraComputed) {
      _extraComputed = true;
      for (final name in ownPropertyNames) {
        if (name == 'extras' || name == 'picture') {
          continue;
        }
        final obj = this[name];
        if (obj is! XFAObject) {
          continue;
        }

        return _uiExtra = obj;
      }
      _uiExtra = null;
    }
    return _uiExtra;
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    // TODO: picture.
    final obj = $getExtra();
    if (obj != null) {
      return obj.$toHTML(availableSpace);
    }
    return HTMLResult.empty;
  }
}

class Validate extends XFAObject {
  Validate(XFAAttributes attributes)
      : super(_nsId, 'validate', hasChildren: true) {
    this['formatTest'] = getStringOption(attributes['formatTest'], [
      'warning',
      'disabled',
      'error',
    ]);
    this['id'] = attributes['id'] ?? '';
    this['nullTest'] = getStringOption(attributes['nullTest'], [
      'disabled',
      'error',
      'warning',
    ]);
    this['scriptTest'] = getStringOption(attributes['scriptTest'], [
      'error',
      'disabled',
      'warning',
    ]);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['extras'] = null;
    this['message'] = null;
    this['picture'] = null;
    this['script'] = null;
  }

  String get formatTest => prop('formatTest');
  String get id => prop('id');
  String get nullTest => prop('nullTest');
  String get scriptTest => prop('scriptTest');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Extras? get extras => prop('extras');
  Message? get message => prop('message');
  Picture? get picture => prop('picture');
  Script? get script => prop('script');

  @override
  Validate $createInstance() => Validate(XFAAttributes());
}

class Value extends XFAObject {
  Value(XFAAttributes attributes) : super(_nsId, 'value', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['override'] = getInteger(
        data: attributes['override'], defaultValue: 0, validate: (x) => x == 1);
    this['relevant'] = getRelevant(attributes['relevant']);
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    // One-of properties
    this['arc'] = null;
    this['boolean'] = null;
    this['date'] = null;
    this['dateTime'] = null;
    this['decimal'] = null;
    this['exData'] = null;
    this['float'] = null;
    this['image'] = null;
    this['integer'] = null;
    this['line'] = null;
    this['rectangle'] = null;
    this['text'] = null;
    this['time'] = null;
  }

  String get id => prop('id');
  int get override_ => prop('override');
  List<XFARelevant> get relevant => prop('relevant');
  String get use => prop('use');
  String get usehref => prop('usehref');
  Arc? get arc => prop('arc');
  BooleanElement? get boolean => prop('boolean');
  DateElement? get date => prop('date');
  DateTime? get dateTime => prop('dateTime');
  Decimal? get decimal => prop('decimal');
  ExData? get exData => prop('exData');
  Float? get float => prop('float');
  Image? get image => prop('image');
  Integer? get integer => prop('integer');
  Line? get line => prop('line');
  Rectangle? get rectangle => prop('rectangle');
  Text? get text => prop('text');
  Time? get time => prop('time');

  @override
  Value $createInstance() => Value(XFAAttributes());

  @override
  void $setValue(Object? value) {
    if (value is! XFAObject) {
      return;
    }
    final parent = $getParent();
    if (parent is Field) {
      if (parent.ui?.imageEdit != null) {
        var image = this.image;
        if (image == null) {
          image = Image(XFAAttributes());
          this['image'] = image;
          $appendChild(image);
        }
        image.$content = value.$content;
        return;
      }
    }

    final valueName = value.$nodeName;
    final current = this[valueName];
    if (current is XFAObject) {
      current.$content = value.$content;
      return;
    }

    // Reset all the properties.
    for (final name in List<String>.of(ownPropertyNames)) {
      final obj = this[name];
      if (obj is XFAObject) {
        this[name] = null;
        $removeChild(obj);
      }
    }

    this[value.$nodeName] = value;
    $appendChild(value);
  }

  @override
  String $text() {
    final exData = this.exData;
    if (exData != null) {
      final content = exData.$content;
      if (content is String) {
        return content.trim();
      }
      return (content as XFAObject).$text().trim();
    }
    for (final name in ownPropertyNames) {
      if (name == 'image') {
        continue;
      }
      final obj = this[name];
      if (obj is XFAObject) {
        final content = obj.$content;
        return (jsTruthy(content) ? jsToString(content) : '').trim();
      }
    }
    // Upstream returns null.
    return '';
  }

  @override
  HTMLResult $toHTML([XFAAvailableSpace? availableSpace]) {
    for (final name in ownPropertyNames) {
      final obj = this[name];
      if (obj is! XFAObject) {
        continue;
      }

      return obj.$toHTML(availableSpace);
    }

    return HTMLResult.empty;
  }
}

class Variables extends XFAObject {
  Variables(XFAAttributes attributes)
      : super(_nsId, 'variables', hasChildren: true) {
    this['id'] = attributes['id'] ?? '';
    this['use'] = attributes['use'] ?? '';
    this['usehref'] = attributes['usehref'] ?? '';
    this['boolean'] = XFAObjectArray<BooleanElement>();
    this['date'] = XFAObjectArray<DateElement>();
    this['dateTime'] = XFAObjectArray<DateTime>();
    this['decimal'] = XFAObjectArray<Decimal>();
    this['exData'] = XFAObjectArray<ExData>();
    this['float'] = XFAObjectArray<Float>();
    this['image'] = XFAObjectArray<Image>();
    this['integer'] = XFAObjectArray<Integer>();
    this['manifest'] = XFAObjectArray<Manifest>();
    this['script'] = XFAObjectArray<Script>();
    this['text'] = XFAObjectArray<Text>();
    this['time'] = XFAObjectArray<Time>();
  }

  String get id => prop('id');
  String get use => prop('use');
  String get usehref => prop('usehref');
  XFAObjectArray<BooleanElement> get boolean => prop('boolean');
  XFAObjectArray<DateElement> get date => prop('date');
  XFAObjectArray<DateTime> get dateTime => prop('dateTime');
  XFAObjectArray<Decimal> get decimal => prop('decimal');
  XFAObjectArray<ExData> get exData => prop('exData');
  XFAObjectArray<Float> get float => prop('float');
  XFAObjectArray<Image> get image => prop('image');
  XFAObjectArray<Integer> get integer => prop('integer');
  XFAObjectArray<Manifest> get manifest => prop('manifest');
  XFAObjectArray<Script> get script => prop('script');
  XFAObjectArray<Text> get text => prop('text');
  XFAObjectArray<Time> get time => prop('time');

  @override
  Variables $createInstance() => Variables(XFAAttributes());

  @override
  bool $isTransparent() => true;
}

class TemplateNamespace extends XFABuilderTableNamespace {
  const TemplateNamespace();

  static final Map<String, XFAObjectBuilder> _builders = {
    'appearanceFilter': AppearanceFilter.new,
    'arc': Arc.new,
    'area': Area.new,
    'assist': Assist.new,
    'barcode': Barcode.new,
    'bind': Bind.new,
    'bindItems': BindItems.new,
    'bookend': Bookend.new,
    'boolean': BooleanElement.new,
    'border': Border.new,
    'break': Break.new,
    'breakAfter': BreakAfter.new,
    'breakBefore': BreakBefore.new,
    'button': Button.new,
    'calculate': Calculate.new,
    'caption': Caption.new,
    'certificate': Certificate.new,
    'certificates': Certificates.new,
    'checkButton': CheckButton.new,
    'choiceList': ChoiceList.new,
    'color': Color.new,
    'comb': Comb.new,
    'connect': Connect.new,
    'contentArea': ContentArea.new,
    'corner': Corner.new,
    'date': DateElement.new,
    'dateTime': DateTime.new,
    'dateTimeEdit': DateTimeEdit.new,
    'decimal': Decimal.new,
    'defaultUi': DefaultUi.new,
    'desc': Desc.new,
    'digestMethod': DigestMethod.new,
    'digestMethods': DigestMethods.new,
    'draw': Draw.new,
    'edge': Edge.new,
    'encoding': Encoding.new,
    'encodings': Encodings.new,
    'encrypt': Encrypt.new,
    'encryptData': EncryptData.new,
    'encryption': Encryption.new,
    'encryptionMethod': EncryptionMethod.new,
    'encryptionMethods': EncryptionMethods.new,
    'event': Event.new,
    'exData': ExData.new,
    'exObject': ExObject.new,
    'exclGroup': ExclGroup.new,
    'execute': Execute.new,
    'extras': Extras.new,
    'field': Field.new,
    'fill': Fill.new,
    'filter': Filter.new,
    'float': Float.new,
    'font': Font.new,
    'format': Format.new,
    'handler': Handler.new,
    'hyphenation': Hyphenation.new,
    'image': Image.new,
    'imageEdit': ImageEdit.new,
    'integer': Integer.new,
    'issuers': Issuers.new,
    'items': Items.new,
    'keep': Keep.new,
    'keyUsage': KeyUsage.new,
    'line': Line.new,
    'linear': Linear.new,
    'lockDocument': LockDocument.new,
    'manifest': Manifest.new,
    'margin': Margin.new,
    'mdp': Mdp.new,
    'medium': Medium.new,
    'message': Message.new,
    'numericEdit': NumericEdit.new,
    'occur': Occur.new,
    'oid': Oid.new,
    'oids': Oids.new,
    'overflow': Overflow.new,
    'pageArea': PageArea.new,
    'pageSet': PageSet.new,
    'para': Para.new,
    'passwordEdit': PasswordEdit.new,
    'pattern': Pattern.new,
    'picture': Picture.new,
    'proto': Proto.new,
    'radial': Radial.new,
    'reason': Reason.new,
    'reasons': Reasons.new,
    'rectangle': Rectangle.new,
    'ref': RefElement.new,
    'script': Script.new,
    'setProperty': SetProperty.new,
    'signData': SignData.new,
    'signature': Signature.new,
    'signing': Signing.new,
    'solid': Solid.new,
    'speak': Speak.new,
    'stipple': Stipple.new,
    'subform': Subform.new,
    'subformSet': SubformSet.new,
    'subjectDN': SubjectDN.new,
    'subjectDNs': SubjectDNs.new,
    'submit': Submit.new,
    'template': Template.new,
    'text': Text.new,
    'textEdit': TextEdit.new,
    'time': Time.new,
    'timeStamp': TimeStamp.new,
    'toolTip': ToolTip.new,
    'traversal': Traversal.new,
    'traverse': Traverse.new,
    'ui': Ui.new,
    'validate': Validate.new,
    'value': Value.new,
    'variables': Variables.new,
  };

  @override
  Map<String, XFAObjectBuilder> get builders => _builders;

  @override
  XFAObject? $buildXFAObject(String name, XFAAttributes attributes) {
    final builder = _builders[name];
    if (builder != null) {
      final node = builder(attributes);
      node.$setSetAttributes(attributes);
      return node;
    }
    return null;
  }
}
