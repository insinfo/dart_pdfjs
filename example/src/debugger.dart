// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of pdf.js `web/debugger.mjs`: the developer tools of the viewer
/// (`#pdfbug=all` hash parameter), i.e. the [FontInspector], the
/// [StepperManager] (one [Stepper] per page) and the [Stats] panels managed
/// by [PDFBug].
///
/// pdf.js publishes the tools on `globalThis` when the module is loaded;
/// [PDFBug.install] registers them in [PDFBugGlobals] instead, where the
/// display layer looks them up.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:dart_pdfjs/src/core/fonts.dart' show Glyph;
import 'package:dart_pdfjs/src/core/operator_list.dart' show OperatorList;
import 'package:web/web.dart' as web;

/// The names of the operators, by id.
const Map<int, String> opMap = <int, String>{
  OPS.dependency: 'dependency',
  OPS.setLineWidth: 'setLineWidth',
  OPS.setLineCap: 'setLineCap',
  OPS.setLineJoin: 'setLineJoin',
  OPS.setMiterLimit: 'setMiterLimit',
  OPS.setDash: 'setDash',
  OPS.setRenderingIntent: 'setRenderingIntent',
  OPS.setFlatness: 'setFlatness',
  OPS.setGState: 'setGState',
  OPS.save: 'save',
  OPS.restore: 'restore',
  OPS.transform: 'transform',
  OPS.moveTo: 'moveTo',
  OPS.lineTo: 'lineTo',
  OPS.curveTo: 'curveTo',
  OPS.curveTo2: 'curveTo2',
  OPS.curveTo3: 'curveTo3',
  OPS.closePath: 'closePath',
  OPS.rectangle: 'rectangle',
  OPS.stroke: 'stroke',
  OPS.closeStroke: 'closeStroke',
  OPS.fill: 'fill',
  OPS.eoFill: 'eoFill',
  OPS.fillStroke: 'fillStroke',
  OPS.eoFillStroke: 'eoFillStroke',
  OPS.closeFillStroke: 'closeFillStroke',
  OPS.closeEOFillStroke: 'closeEOFillStroke',
  OPS.endPath: 'endPath',
  OPS.clip: 'clip',
  OPS.eoClip: 'eoClip',
  OPS.beginText: 'beginText',
  OPS.endText: 'endText',
  OPS.setCharSpacing: 'setCharSpacing',
  OPS.setWordSpacing: 'setWordSpacing',
  OPS.setHScale: 'setHScale',
  OPS.setLeading: 'setLeading',
  OPS.setFont: 'setFont',
  OPS.setTextRenderingMode: 'setTextRenderingMode',
  OPS.setTextRise: 'setTextRise',
  OPS.moveText: 'moveText',
  OPS.setLeadingMoveText: 'setLeadingMoveText',
  OPS.setTextMatrix: 'setTextMatrix',
  OPS.nextLine: 'nextLine',
  OPS.showText: 'showText',
  OPS.showSpacedText: 'showSpacedText',
  OPS.nextLineShowText: 'nextLineShowText',
  OPS.nextLineSetSpacingShowText: 'nextLineSetSpacingShowText',
  OPS.setCharWidth: 'setCharWidth',
  OPS.setCharWidthAndBounds: 'setCharWidthAndBounds',
  OPS.setStrokeColorSpace: 'setStrokeColorSpace',
  OPS.setFillColorSpace: 'setFillColorSpace',
  OPS.setStrokeColor: 'setStrokeColor',
  OPS.setStrokeColorN: 'setStrokeColorN',
  OPS.setFillColor: 'setFillColor',
  OPS.setFillColorN: 'setFillColorN',
  OPS.setStrokeGray: 'setStrokeGray',
  OPS.setFillGray: 'setFillGray',
  OPS.setStrokeRGBColor: 'setStrokeRGBColor',
  OPS.setFillRGBColor: 'setFillRGBColor',
  OPS.setStrokeCMYKColor: 'setStrokeCMYKColor',
  OPS.setFillCMYKColor: 'setFillCMYKColor',
  OPS.shadingFill: 'shadingFill',
  OPS.beginInlineImage: 'beginInlineImage',
  OPS.beginImageData: 'beginImageData',
  OPS.endInlineImage: 'endInlineImage',
  OPS.paintXObject: 'paintXObject',
  OPS.markPoint: 'markPoint',
  OPS.markPointProps: 'markPointProps',
  OPS.beginMarkedContent: 'beginMarkedContent',
  OPS.beginMarkedContentProps: 'beginMarkedContentProps',
  OPS.endMarkedContent: 'endMarkedContent',
  OPS.beginCompat: 'beginCompat',
  OPS.endCompat: 'endCompat',
  OPS.paintFormXObjectBegin: 'paintFormXObjectBegin',
  OPS.paintFormXObjectEnd: 'paintFormXObjectEnd',
  OPS.beginGroup: 'beginGroup',
  OPS.endGroup: 'endGroup',
  OPS.beginAnnotation: 'beginAnnotation',
  OPS.endAnnotation: 'endAnnotation',
  OPS.paintImageMaskXObject: 'paintImageMaskXObject',
  OPS.paintImageMaskXObjectGroup: 'paintImageMaskXObjectGroup',
  OPS.paintImageXObject: 'paintImageXObject',
  OPS.paintInlineImageXObject: 'paintInlineImageXObject',
  OPS.paintInlineImageXObjectGroup: 'paintInlineImageXObjectGroup',
  OPS.paintImageXObjectRepeat: 'paintImageXObjectRepeat',
  OPS.paintImageMaskXObjectRepeat: 'paintImageMaskXObjectRepeat',
  OPS.paintSolidColorImageMask: 'paintSolidColorImageMask',
  OPS.constructPath: 'constructPath',
  OPS.setStrokeTransparent: 'setStrokeTransparent',
  OPS.setFillTransparent: 'setFillTransparent',
  OPS.rawFillPath: 'rawFillPath',
};

T _create<T extends web.Element>(String tag) =>
    web.document.createElement(tag) as T;

/// The properties/functions needed by [PDFBug].
abstract class PDFBugPanelTool implements PDFBugTool {
  /// The id used in the `pdfbug` hash parameter.
  String get id;

  /// The name of the button of the panel.
  String get name;

  /// The panel of the tool, created by [PDFBug.init].
  web.HTMLDivElement? panel;

  @override
  bool enabled = false;

  /// Whether the panel is the selected one.
  bool get active;
  set active(bool value);

  void init();

  void cleanup();
}

/// Lists the fonts of the document, and highlights the text using them in
/// the text layer.
class FontInspector extends PDFBugPanelTool implements PDFBugFontInspector {
  FontInspector._();

  static const String _fontAttribute = 'data-font-name';

  web.HTMLDivElement? _fonts;

  bool _active = false;

  Timer? _resetTimer;

  final JSFunction _textLayerClickListener = _textLayerClick.toJS;

  @override
  String get id => 'FontInspector';

  @override
  String get name => 'Font Inspector';

  static Iterable<web.HTMLElement> _spans([String? fontName]) {
    final selector = fontName == null
        ? 'span[$_fontAttribute]'
        : 'span[$_fontAttribute=$fontName]';
    final divs = web.document.querySelectorAll(selector);
    return <web.HTMLElement>[
      for (var i = 0; i < divs.length; i++) divs.item(i)! as web.HTMLElement,
    ];
  }

  static void _removeSelection() {
    for (final div in _spans()) {
      div.className = '';
    }
  }

  static void _resetSelection() {
    for (final div in _spans()) {
      div.className = 'debuggerHideText';
    }
  }

  static void _selectFont(String fontName, bool show) {
    for (final div in _spans(fontName)) {
      div.className = show ? 'debuggerShowText' : 'debuggerHideText';
    }
  }

  static void _textLayerClick(web.Event e) {
    final eventTarget = e.target;
    if (eventTarget == null || !eventTarget.isA<web.HTMLElement>()) {
      return;
    }
    final target = eventTarget as web.HTMLElement;
    final fontName = target.getAttribute(_fontAttribute);
    if (fontName == null ||
        fontName.isEmpty ||
        target.tagName.toUpperCase() != 'SPAN') {
      return;
    }
    final selects = web.document.getElementsByTagName('input');
    for (var i = 0; i < selects.length; i++) {
      final select = selects.item(i)! as web.HTMLInputElement;
      if (select.getAttribute(_fontAttribute) != fontName) {
        continue;
      }
      select.checked = !select.checked;
      _selectFont(fontName, select.checked);
      select.scrollIntoView();
    }
  }

  @override
  void init() {
    final panel = this.panel!;
    final tmp = _create<web.HTMLButtonElement>('button');
    tmp.addEventListener('click', ((web.Event _) => _resetSelection()).toJS);
    tmp.textContent = 'Refresh';
    panel.append(tmp);

    final fonts = _fonts = _create<web.HTMLDivElement>('div');
    panel.append(fonts);
  }

  @override
  void cleanup() {
    _fonts?.textContent = '';
  }

  @override
  bool get active => _active;

  @override
  set active(bool value) {
    _active = value;
    if (_active) {
      web.document.body
          ?.addEventListener('click', _textLayerClickListener, true.toJS);
      _resetSelection();
    } else {
      web.document.body
          ?.removeEventListener('click', _textLayerClickListener, true.toJS);
      _removeSelection();
    }
  }

  /// A property of the font, as exported by the worker.
  static Object? _fontProperty(FontFaceObject fontObj, String name) {
    final buffer = fontObj.exportedData['buffer'];
    if (buffer is Map && buffer.containsKey(name)) {
      return buffer[name];
    }
    return fontObj.exportedData[name];
  }

  // FontInspector specific functions.
  @override
  void fontAdded(FontFaceObject fontObj, [String? url]) {
    web.HTMLTableElement properties(Map<String, Object?> obj) {
      final moreInfo = _create<web.HTMLTableElement>('table');
      for (final MapEntry(:key, :value) in obj.entries) {
        final tr = _create<web.HTMLTableRowElement>('tr');
        final td1 = _create<web.HTMLTableCellElement>('td');
        td1.textContent = key;
        tr.append(td1);
        final td2 = _create<web.HTMLTableCellElement>('td');
        td2.textContent = '$value';
        tr.append(td2);
        moreInfo.append(tr);
      }
      return moreInfo;
    }

    // NOTE: pdf.js passes the `systemFontInfo` (which has a `css` property)
    // of the fonts loaded from the system; the Dart font loader passes the
    // font itself, whose system font info is used in that case.
    final systemFontInfo = fontObj.systemFontInfo;
    final css = systemFontInfo != null &&
        systemFontInfo['css'] != null &&
        fontObj.data == null &&
        url == null;
    final moreInfo = css
        ? properties(<String, Object?>{
            'baseFontName': systemFontInfo['baseFontName'],
          })
        : properties(<String, Object?>{
            'name': _fontProperty(fontObj, 'name'),
            'type': _fontProperty(fontObj, 'type'),
          });

    final fontName = css
        ? '${systemFontInfo['loadedName'] ?? fontObj.loadedName}'
        : fontObj.loadedName ?? '';
    final font = _create<web.HTMLDivElement>('div');
    final name = _create<web.HTMLSpanElement>('span');
    name.textContent = fontName;
    web.HTMLAnchorElement? download;
    if (!css) {
      download = _create<web.HTMLAnchorElement>('a');
      final data = fontObj.data;
      if (url != null) {
        final match = RegExp(r'''url\(['"]?([^)"']+)''').firstMatch(url);
        if (match != null) {
          download.href = match.group(1)!;
        }
      } else if (data != null) {
        download.href = web.URL.createObjectURL(
          web.Blob(
            <JSAny>[data.toJS].toJS,
            web.BlobPropertyBag(type: fontObj.mimetype ?? ''),
          ),
        );
      }
      download.textContent = 'Download';
    }

    final logIt = _create<web.HTMLAnchorElement>('a');
    logIt.href = '';
    logIt.textContent = 'Log';
    logIt.addEventListener(
      'click',
      ((web.Event event) {
        event.preventDefault();
        web.console.log(
          <String, Object?>{
            'loadedName': fontObj.loadedName,
            'name': fontObj.name,
            'mimetype': fontObj.mimetype,
            'fallbackName': fontObj.fallbackName,
            'missingFile': fontObj.missingFile,
            'isType3Font': fontObj.isType3Font,
            'systemFontInfo': fontObj.systemFontInfo,
          }.jsify(),
        );
      }).toJS,
    );
    final select = _create<web.HTMLInputElement>('input');
    select.setAttribute('type', 'checkbox');
    select.setAttribute(_fontAttribute, fontName);
    select.addEventListener(
      'click',
      ((web.Event _) => _selectFont(fontName, select.checked)).toJS,
    );
    if (download != null) {
      font.append(select);
      font.append(name);
      font.append(' '.toJS);
      font.append(download);
      font.append(' '.toJS);
      font.append(logIt);
      font.append(moreInfo);
    } else {
      font.append(select);
      font.append(name);
      font.append(' '.toJS);
      font.append(logIt);
      font.append(moreInfo);
    }
    _fonts?.append(font);
    // Somewhat of a hack, should probably add a hook for when the text layer
    // is done rendering.
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(milliseconds: 2000), () {
      if (active) {
        _resetSelection();
      }
    });
  }
}

/// Manages all the page steppers.
class StepperManager extends PDFBugPanelTool implements PDFBugStepperManager {
  StepperManager._();

  static const String _storageKey = 'pdfjsBreakPoints';

  List<Stepper> _steppers = <Stepper>[];

  web.HTMLDivElement? _stepperDiv;

  web.HTMLSelectElement? _stepperChooser;

  Map<int, List<int>> _breakPoints = <int, List<int>>{};

  @override
  String get id => 'Stepper';

  @override
  String get name => 'Stepper';

  @override
  bool active = false;

  /// The steppers created so far.
  List<Stepper> get steppers => List<Stepper>.unmodifiable(_steppers);

  @override
  void init() {
    final stepperControls = _create<web.HTMLDivElement>('div');
    final stepperChooser =
        _stepperChooser = _create<web.HTMLSelectElement>('select');
    stepperChooser.addEventListener(
      'change',
      ((web.Event _) => selectStepper(int.tryParse(stepperChooser.value) ?? 0))
          .toJS,
    );
    stepperControls.append(stepperChooser);
    final stepperDiv = _stepperDiv = _create<web.HTMLDivElement>('div');
    panel!
      ..append(stepperControls)
      ..append(stepperDiv);
    final saved = _sessionStorage?.getItem(_storageKey);
    if (saved != null && saved.isNotEmpty) {
      try {
        final decoded = jsonDecode(saved);
        if (decoded is Map) {
          _breakPoints = <int, List<int>>{
            for (final MapEntry(:key, :value) in decoded.entries)
              if (int.tryParse('$key') != null && value is List)
                int.parse('$key'): <int>[
                  for (final bp in value)
                    if (bp is num) bp.toInt(),
                ],
          };
        }
      } on FormatException {
        // Ignore the invalid saved break points.
      }
    }
  }

  static web.Storage? get _sessionStorage {
    try {
      return web.window.sessionStorage;
    } catch (_) {
      return null;
    }
  }

  @override
  void cleanup() {
    _stepperChooser?.textContent = '';
    _stepperDiv?.textContent = '';
    _steppers = <Stepper>[];
  }

  // Stepper specific functions.
  @override
  Stepper create(int pageIndex) {
    final pageContainer = web.document.querySelector(
      '#viewer div[data-page-number="${pageIndex + 1}"]',
    ) as web.HTMLElement?;

    final debug = _create<web.HTMLDivElement>('div');
    debug.id = 'stepper$pageIndex';
    debug.hidden = true.toJS;
    debug.className = 'stepper';
    _stepperDiv?.append(debug);
    final b = _create<web.HTMLOptionElement>('option');
    b.textContent = 'Page ${pageIndex + 1}';
    b.value = '$pageIndex';
    _stepperChooser?.append(b);
    final initBreakPoints = List<int>.of(_breakPoints[pageIndex] ?? <int>[]);
    final stepper = Stepper(
      debug,
      pageIndex,
      initBreakPoints,
      pageContainer,
      manager: this,
    );
    _steppers.add(stepper);
    if (_steppers.length == 1) {
      selectStepper(pageIndex, false);
    }
    return stepper;
  }

  void selectStepper(int pageIndex, [bool selectPanel = false]) {
    if (selectPanel) {
      PDFBug.selectPanel(this);
    }
    for (final stepper in _steppers) {
      stepper.panel.hidden = (stepper.pageIndex != pageIndex).toJS;
    }
    final options = _stepperChooser?.options;
    if (options != null) {
      for (var i = 0; i < options.length; i++) {
        final option = options.item(i)! as web.HTMLOptionElement;
        option.selected = (int.tryParse(option.value) ?? 0) == pageIndex;
      }
    }
  }

  void saveBreakPoints(int pageIndex, List<int> bps) {
    _breakPoints[pageIndex] = bps;
    _sessionStorage?.setItem(
      _storageKey,
      jsonEncode(<String, List<int>>{
        for (final MapEntry(:key, :value) in _breakPoints.entries)
          '$key': value,
      }),
    );
  }
}

/// A group of operations of the stepper: the bounding box (as fractions of
/// the page size, `null` when the operation doesn't paint anything) and the
/// dependencies of an operation.
class _OperatorsGroup {
  _OperatorsGroup({
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.dependencies,
    required this.dependents,
    required this.isRenderingOperation,
    required this.idx,
  });

  final double? minX;
  final double? minY;
  final double? maxX;
  final double? maxY;
  final List<int> dependencies;
  final List<int> dependents;
  final bool isRenderingOperation;
  final int idx;
}

// The stepper for each page's operatorList.
class Stepper implements PDFBugStepper {
  Stepper(
    this.panel,
    this.pageIndex,
    this.breakPoints,
    this.pageContainer, {
    StepperManager? manager,
  }) : _manager = manager ?? PDFBug.stepperManager;

  final web.HTMLDivElement panel;

  final int pageIndex;

  final List<int> breakPoints;

  final web.HTMLElement? pageContainer;

  final StepperManager _manager;

  int breakPoint = 0;

  @override
  int? nextBreakPoint;

  int currentIdx = -1;

  int operatorListIdx = 0;

  int indentLevel = 0;

  List<_OperatorsGroup>? _operatorsGroups;

  web.HTMLTableElement? table;

  web.HTMLStyleElement? hoverStyle;

  // Shorter way to create element and optionally set textContent.
  T _c<T extends web.HTMLElement>(String tag, [String? textContent]) {
    final d = _create<T>(tag);
    if (textContent != null && textContent.isNotEmpty) {
      d.textContent = textContent;
    }
    return d;
  }

  Object? _simplifyArgs(Object? args) {
    if (args is String) {
      const maxStringLength = 75;
      return args.length <= maxStringLength
          ? args
          : '${args.substring(0, maxStringLength)}...';
    }
    if (args is num || args is bool || args == null) {
      return args;
    }
    if (args is List) {
      // array
      const maxItems = 10;
      final simpleArgs = <Object?>[];
      int i;
      final ii = math.min(maxItems, args.length);
      for (i = 0; i < ii; i++) {
        simpleArgs.add(_simplifyArgs(args[i]));
      }
      if (i < args.length) {
        simpleArgs.add('...');
      }
      return simpleArgs;
    }
    if (args is Map) {
      return <String, Object?>{
        for (final MapEntry(:key, :value) in args.entries)
          '$key': _simplifyArgs(value),
      };
    }
    if (args is Glyph) {
      return <String, Object?>{
        'originalCharCode': args.originalCharCode,
        'fontChar': args.fontChar,
        'unicode': args.unicode,
        'width': args.width,
      };
    }
    return '$args';
  }

  String _stringify(Object? value) =>
      jsonEncode(_simplifyArgs(value), toEncodable: (object) => '$object');

  @override
  void init(OperatorList operatorList) {
    final content = _c<web.HTMLDivElement>('div', 'c=continue, s=step');

    final showBoxesToggle = _c<web.HTMLLabelElement>(
      'label',
      'Show bounding boxes',
    );
    final showBoxesCheckbox = _c<web.HTMLInputElement>('input');
    showBoxesCheckbox.type = 'checkbox';
    showBoxesToggle.prepend(showBoxesCheckbox);
    content
      ..append(_c<web.HTMLBRElement>('br'))
      ..append(showBoxesToggle);

    final table = this.table = _c<web.HTMLTableElement>('table');
    content.append(table);
    table.cellSpacing = '0';
    final headerRow = _c<web.HTMLTableRowElement>('tr');
    table.append(headerRow);
    headerRow
      ..append(_c<web.HTMLTableCellElement>('th', 'Break'))
      ..append(_c<web.HTMLTableCellElement>('th', 'Idx'))
      ..append(_c<web.HTMLTableCellElement>('th', 'fn'))
      ..append(_c<web.HTMLTableCellElement>('th', 'args'));
    panel.append(content);
    updateOperatorList(operatorList);

    final hoverStyle = this.hoverStyle = _c<web.HTMLStyleElement>('style');
    content.prepend(hoverStyle);
    table.addEventListener('mouseover', _handleStepHover.toJS);
    table.addEventListener(
      'mouseleave',
      ((web.Event e) {
        hoverStyle.innerText = '';
      }).toJS,
    );

    showBoxesCheckbox.addEventListener(
      'change',
      ((web.Event _) {
        pageContainer?.classList
            .toggle('showDebugBoxes', showBoxesCheckbox.checked);
      }).toJS,
    );
  }

  @override
  void updateOperatorList(OperatorList operatorList) {
    void cboxOnClick(web.HTMLInputElement cbox) {
      final x = int.parse(cbox.getAttribute('data-idx')!);
      if (cbox.checked) {
        breakPoints.add(x);
      } else {
        breakPoints.remove(x);
      }
      _manager.saveBreakPoints(pageIndex, breakPoints);
    }

    const maxOperatorsCount = 15000;
    if (operatorListIdx > maxOperatorsCount) {
      return;
    }

    final chunk = web.document.createDocumentFragment();
    final fnArray = operatorList.fnArray;
    final operatorsToDisplay = math.min(maxOperatorsCount, fnArray.length);
    for (var i = operatorListIdx; i < operatorsToDisplay; i++) {
      final line = _c<web.HTMLTableRowElement>('tr');
      line.className = 'line';
      line.setAttribute('data-idx', '$i');
      chunk.append(line);
      final checked = breakPoints.contains(i);
      final rawArgs = operatorList.argsArray[i];
      final args = rawArgs is List ? rawArgs : const <Object?>[];

      final breakCell = _c<web.HTMLTableCellElement>('td');
      final cbox = _c<web.HTMLInputElement>('input');
      cbox.type = 'checkbox';
      cbox.className = 'points';
      cbox.checked = checked;
      cbox.setAttribute('data-idx', '$i');
      cbox.addEventListener('click', ((web.Event _) => cboxOnClick(cbox)).toJS);

      breakCell.append(cbox);
      line
        ..append(breakCell)
        ..append(_c<web.HTMLTableCellElement>('td', '$i'));
      final fn = opMap[fnArray[i]];
      final Object decArgs = args;
      // The cell of the decoded arguments (`decArgs` is an `HTMLElement` in
      // pdf.js).
      web.HTMLTableCellElement? decCell;
      if (fn == 'showText') {
        final glyphs = args.isNotEmpty && args[0] is List
            ? args[0] as List
            : const <Object?>[];
        final charCodeRow = _c<web.HTMLTableRowElement>('tr');
        final fontCharRow = _c<web.HTMLTableRowElement>('tr');
        final unicodeRow = _c<web.HTMLTableRowElement>('tr');
        for (final glyph in glyphs) {
          if (glyph is Glyph) {
            charCodeRow.append(
              _c<web.HTMLTableCellElement>('td', '${glyph.originalCharCode}'),
            );
            fontCharRow
                .append(_c<web.HTMLTableCellElement>('td', glyph.fontChar));
            unicodeRow
                .append(_c<web.HTMLTableCellElement>('td', glyph.unicode));
          } else {
            // null or number
            final advanceEl = _c<web.HTMLTableCellElement>(
              'td',
              glyph == null ? null : '$glyph',
            );
            advanceEl.classList.add('advance');
            charCodeRow.append(advanceEl);
            fontCharRow.append(_c<web.HTMLTableCellElement>('td'));
            unicodeRow.append(_c<web.HTMLTableCellElement>('td'));
          }
        }
        final cell = _c<web.HTMLTableCellElement>('td');
        final table = _c<web.HTMLTableElement>('table');
        table.classList.add('showText');
        cell.append(table);
        table
          ..append(charCodeRow)
          ..append(fontCharRow)
          ..append(unicodeRow);
        decCell = cell;
      } else if (fn == 'constructPath') {
        final op = args.isNotEmpty ? args[0] : null;
        final data =
            args.length > 1 && args[1] is List ? args[1] as List : null;
        final path = data != null && data.isNotEmpty ? data[0] : null;
        final minMax = args.length > 2 ? args[2] : null;
        final cell = _c<web.HTMLTableCellElement>('td');
        cell
          ..append(_stringify(path).toJS)
          ..append(_c<web.HTMLBRElement>('br'))
          ..append('minMax: ${_stringify(minMax)}'.toJS)
          ..append(_c<web.HTMLBRElement>('br'))
          ..append('→ ${op is num ? opMap[op.toInt()] : op}'.toJS);
        decCell = cell;
      } else if (fn == 'restore' && indentLevel > 0) {
        indentLevel--;
      }
      line.append(
        _c<web.HTMLTableCellElement>('td', '${' ' * (indentLevel * 2)}$fn'),
      );
      if (fn == 'save') {
        indentLevel++;
      }

      if (decCell != null) {
        line.append(decCell);
      } else {
        line.append(_c<web.HTMLTableCellElement>('td', _stringify(decArgs)));
      }
    }
    if (operatorsToDisplay < fnArray.length) {
      final lastCell = _c<web.HTMLTableCellElement>('td', '...');
      lastCell.colSpan = 4;
      chunk.append(lastCell);
    }
    operatorListIdx = fnArray.length;
    table?.append(chunk);
  }

  @override
  void setOperatorBBoxes(
    BBoxReader bboxes,
    Map<int, DependencyDebugMetadata> metadata,
  ) {
    final pageContainer = this.pageContainer;
    if (pageContainer == null) {
      return;
    }
    var boxesContainer =
        pageContainer.querySelector('.pdfBugGroupsLayer') as web.HTMLElement?;
    if (boxesContainer == null) {
      boxesContainer = _c<web.HTMLDivElement>('div');
      boxesContainer.classList.add('pdfBugGroupsLayer');
      pageContainer.append(boxesContainer);

      boxesContainer
        ..addEventListener('click', _handleDebugBoxClick.toJS)
        ..addEventListener('mouseover', _handleDebugBoxHover.toJS);
    }
    boxesContainer.innerHTML = ''.toJS;

    final dependents = <int, Set<int>>{};
    for (final MapEntry(key: dependentIdx, value: own) in metadata.entries) {
      for (final dependencyIdx in own.dependencies) {
        dependents.putIfAbsent(dependencyIdx, () => <int>{}).add(dependentIdx);
      }
    }

    final groups = List<_OperatorsGroup>.generate(bboxes.length, (i) {
      double? minX;
      double? minY;
      double? maxX;
      double? maxY;
      if (!bboxes.isEmpty(i)) {
        minX = bboxes.minX(i);
        minY = bboxes.minY(i);
        maxX = bboxes.maxX(i);
        maxY = bboxes.maxY(i);
      }

      return _OperatorsGroup(
        minX: minX,
        minY: minY,
        maxX: maxX,
        maxY: maxY,
        dependencies: (metadata[i]?.dependencies.toList() ?? <int>[])..sort(),
        dependents: (dependents[i]?.toList() ?? <int>[])..sort(),
        isRenderingOperation: metadata[i]?.isRenderingOperation ?? false,
        idx: i,
      );
    });
    _operatorsGroups = groups;

    final operatorsGroupsByZindex = List<_OperatorsGroup>.of(groups)
      ..sort((a, b) {
        if (a.minX == null) {
          return b.minX == null ? 0 : 1;
        }
        if (b.minX == null) {
          return -1;
        }

        final diffs = <double>[
          a.minY! - b.minY!,
          a.minX! - b.minX!,
          b.maxY! - a.maxY!,
          b.maxX! - a.maxX!,
        ];
        for (final diff in diffs) {
          if (diff.abs() > 0.01) {
            return diff.sign.toInt();
          }
        }
        for (final diff in diffs) {
          if (diff.abs() > 0.0001) {
            return diff.sign.toInt();
          }
        }
        return 0;
      });

    for (final group in operatorsGroupsByZindex) {
      if (group.minX != null) {
        final el = _c<web.HTMLDivElement>('div');
        el.style
          ..left = '${group.minX! * 100}%'
          ..top = '${group.minY! * 100}%'
          ..width = '${(group.maxX! - group.minX!) * 100}%'
          ..height = '${(group.maxY! - group.minY!) * 100}%';
        el.setAttribute('data-idx', '${group.idx}');
        boxesContainer.append(el);
      }
    }
  }

  static int? _dataIdx(JSObject? target) {
    if (target == null || !target.isA<web.Element>()) {
      return null;
    }
    final idx = (target as web.Element).getAttribute('data-idx');
    return idx == null ? null : int.tryParse(idx);
  }

  void _handleStepHover(web.Event e) {
    final target = e.target;
    if (target == null || !target.isA<web.Element>()) {
      return;
    }
    final tr = (target as web.Element).closest('tr');
    final index = _dataIdx(tr);
    if (index == null) {
      return;
    }
    _highlightStepsGroup(index);
  }

  void _handleDebugBoxHover(web.Event e) {
    final idx = _dataIdx(e.target);
    if (idx == null) {
      return;
    }
    _highlightStepsGroup(idx);
  }

  void _handleDebugBoxClick(web.Event e) {
    final idx = _dataIdx(e.target);
    if (idx == null) {
      return;
    }

    final row = table?.childNodes.item(idx);
    if (row != null && row.isA<web.Element>()) {
      (row as web.Element).scrollIntoView();
    }
  }

  void _highlightStepsGroup(int index) {
    final operatorsGroups = _operatorsGroups;
    final hoverStyle = this.hoverStyle;
    if (operatorsGroups == null ||
        hoverStyle == null ||
        index < 0 ||
        index >= operatorsGroups.length) {
      return;
    }
    final group = operatorsGroups[index];

    const renderingColor = 'rgba(0, 0, 0, 0.1)';
    const dependencyColor = 'rgba(0, 255, 255, 0.1)';
    const dependentColor = 'rgba(255, 0, 0, 0.1)';

    String solid(String color) => 'background-color: $color';
    // Used for operations that have an empty bounding box
    String striped(String color) => '''
      background-image: repeating-linear-gradient(
        -45deg,
        white,
        white 10px,
        $color 10px,
        $color 20px
      )
    ''';

    String select(int idx) => '#${panel.id} tr[data-idx="$idx"]';
    String selectN(Iterable<int> idxs) =>
        idxs.isEmpty ? 'q:not(q)' : idxs.map(select).join(', ');

    bool isEmpty(int idx) =>
        idx < 0 ||
        idx >= operatorsGroups.length ||
        operatorsGroups[idx].minX == null;

    final selfColor =
        group.isRenderingOperation ? renderingColor : dependentColor;

    final css = StringBuffer('''${select(index)} {
      ${group.minX == null ? striped(selfColor) : solid(selfColor)}
    }''');
    if (group.dependencies.isNotEmpty) {
      css.write('''
        ${selectN(group.dependencies.where((idx) => !isEmpty(idx)))} {
          ${solid(dependencyColor)}
        }
        ${selectN(group.dependencies.where(isEmpty))} {
          ${striped(dependencyColor)}
        }''');
    }
    if (group.dependents.isNotEmpty) {
      css.write('''
        ${selectN(group.dependents.where((idx) => !isEmpty(idx)))} {
          ${solid(dependentColor)}
        }
        ${selectN(group.dependents.where(isEmpty))} {
          ${striped(dependentColor)}
        }''');
    }

    css.write('''
      #viewer [data-page-number="${pageIndex + 1}"] .pdfBugGroupsLayer [data-idx="$index"] {
        background-color: var(--hover-background-color);
        outline-style: var(--hover-outline-style);
      }
    ''');
    hoverStyle.innerText = css.toString();
  }

  @override
  int? getNextBreakPoint() {
    breakPoints.sort();
    for (final breakPoint in breakPoints) {
      if (breakPoint > currentIdx) {
        return breakPoint;
      }
    }
    return null;
  }

  @override
  void breakIt(int idx, void Function() callback) {
    _manager.selectStepper(pageIndex, true);
    currentIdx = idx;

    late final JSFunction listener;
    listener = ((web.KeyboardEvent evt) {
      switch (evt.keyCode) {
        case 83: // step
          web.document.removeEventListener('keydown', listener);
          nextBreakPoint = currentIdx + 1;
          goTo(-1);
          callback();
        case 67: // continue
          web.document.removeEventListener('keydown', listener);
          nextBreakPoint = getNextBreakPoint();
          goTo(-1);
          callback();
      }
    }).toJS;
    web.document.addEventListener('keydown', listener);
    goTo(idx);
  }

  @override
  bool shouldSkip(int idx) => false;

  void goTo(int idx) {
    final allRows = panel.getElementsByClassName('line');
    for (var i = 0; i < allRows.length; i++) {
      final row = allRows.item(i)! as web.HTMLElement;
      if ((int.tryParse(row.getAttribute('data-idx') ?? '') ?? 0) == idx) {
        row.style.backgroundColor = 'rgb(251,250,207)';
        row.scrollIntoView();
      } else {
        row.style.removeProperty('background-color');
      }
    }
  }
}

class _PageStats {
  _PageStats(this.pageNumber, this.div);

  final int pageNumber;
  final web.HTMLDivElement div;
}

/// Shows the rendering times of the pages.
class Stats extends PDFBugPanelTool implements PDFBugStats {
  Stats._();

  List<_PageStats> _stats = <_PageStats>[];

  @override
  String get id => 'Stats';

  @override
  String get name => 'Stats';

  @override
  bool active = false;

  static void _clear(web.Node? node) {
    node?.textContent = ''; // Remove any `node` contents from the DOM.
  }

  @override
  void init() {}

  // Stats specific functions.
  @override
  void add(int pageNumber, StatTimer? stat) {
    if (stat == null) {
      return;
    }
    final statsIndex = _stats.indexWhere((s) => s.pageNumber == pageNumber);
    if (statsIndex != -1) {
      _stats[statsIndex].div.remove();
      _stats.removeAt(statsIndex);
    }
    final wrapper = _create<web.HTMLDivElement>('div');
    wrapper.className = 'stats';
    final title = _create<web.HTMLDivElement>('div');
    title.className = 'title';
    title.textContent = 'Page: $pageNumber';
    final statsDiv = _create<web.HTMLDivElement>('div');
    statsDiv.textContent = stat.toString();
    wrapper
      ..append(title)
      ..append(statsDiv);
    _stats
      ..add(_PageStats(pageNumber, wrapper))
      ..sort((a, b) => a.pageNumber - b.pageNumber);
    _clear(panel);
    for (final entry in _stats) {
      panel?.append(entry.div);
    }
  }

  @override
  void cleanup() {
    _stats = <_PageStats>[];
    _clear(panel);
  }
}

// Manages all the debugging tools.
abstract final class PDFBug {
  static final List<web.HTMLButtonElement> _buttons = <web.HTMLButtonElement>[];

  static int? _activePanel;

  static FontInspector _fontInspector = FontInspector._();

  static StepperManager _stepperManager = StepperManager._();

  static Stats _stats = Stats._();

  /// The font inspector tool.
  static FontInspector get fontInspector => _fontInspector;

  /// The stepper tool.
  static StepperManager get stepperManager => _stepperManager;

  /// The stats tool.
  static Stats get stats => _stats;

  static List<PDFBugPanelTool> tools = <PDFBugPanelTool>[
    _fontInspector,
    _stepperManager,
    _stats,
  ];

  /// The URL of the debugger's style sheet (`debugger.css`, next to
  /// `debugger.mjs` in pdf.js).
  static String cssUrl = 'debugger.css';

  /// Registers the tools where the display layer looks them up: pdf.js sets
  /// `globalThis.FontInspector`, `globalThis.StepperManager` and
  /// `globalThis.Stats` when the module is loaded.
  static void install() {
    PDFBugGlobals.fontInspector = _fontInspector;
    PDFBugGlobals.stepperManager = _stepperManager;
    PDFBugGlobals.stats = _stats;
  }

  /// Unregisters the tools and recreates them, discarding their state (not
  /// in pdf.js, whose module is only loaded once; used by the tests).
  static void reset() {
    if (identical(PDFBugGlobals.fontInspector, _fontInspector)) {
      PDFBugGlobals.fontInspector = null;
    }
    if (identical(PDFBugGlobals.stepperManager, _stepperManager)) {
      PDFBugGlobals.stepperManager = null;
    }
    if (identical(PDFBugGlobals.stats, _stats)) {
      PDFBugGlobals.stats = null;
    }
    _fontInspector.active = false;
    _fontInspector = FontInspector._();
    _stepperManager = StepperManager._();
    _stats = Stats._();
    tools = <PDFBugPanelTool>[_fontInspector, _stepperManager, _stats];
    _buttons.clear();
    _activePanel = null;
  }

  static void enable(List<String> ids) {
    final all = ids.length == 1 && ids[0] == 'all';
    final tools = PDFBug.tools;
    for (final tool in tools) {
      if (all || ids.contains(tool.id)) {
        tool.enabled = true;
      }
    }
    if (!all) {
      // Sort the tools by the order they are enabled.
      int index(PDFBugPanelTool tool) {
        final i = ids.indexOf(tool.id);
        return i < 0 ? tools.length : i;
      }

      mergeSortTools(tools, (a, b) => index(a) - index(b));
    }
  }

  /// A stable sort, like `Array.prototype.sort`.
  static void mergeSortTools(
    List<PDFBugPanelTool> tools,
    int Function(PDFBugPanelTool a, PDFBugPanelTool b) compare,
  ) {
    final indexed = <(int, PDFBugPanelTool)>[
      for (var i = 0; i < tools.length; i++) (i, tools[i]),
    ]..sort((a, b) {
        final result = compare(a.$2, b.$2);
        return result != 0 ? result : a.$1 - b.$1;
      });
    for (var i = 0; i < tools.length; i++) {
      tools[i] = indexed[i].$2;
    }
  }

  static void init(web.HTMLElement container, List<String> ids) {
    loadCSS();
    enable(ids);
    /*
     * Basic Layout:
     * PDFBug
     *  Controls
     *  Panels
     *    Panel
     *    Panel
     *    ...
     */
    final ui = _create<web.HTMLDivElement>('div');
    ui.id = 'PDFBug';

    final controls = _create<web.HTMLDivElement>('div');
    controls.setAttribute('class', 'controls');
    ui.append(controls);

    final panels = _create<web.HTMLDivElement>('div');
    panels.setAttribute('class', 'panels');
    ui.append(panels);

    container.append(ui);
    container.style.right = 'var(--panel-width)';

    // Initialize all the debugging tools.
    for (final tool in tools) {
      final panel = _create<web.HTMLDivElement>('div');
      final panelButton = _create<web.HTMLButtonElement>('button');
      panelButton.textContent = tool.name;
      panelButton.addEventListener(
        'click',
        ((web.Event event) {
          event.preventDefault();
          selectPanel(tool);
        }).toJS,
      );
      controls.append(panelButton);
      panels.append(panel);
      tool.panel = panel;
      if (tool.enabled) {
        tool.init();
      } else {
        panel.textContent =
            '${tool.name} is disabled. To enable add "${tool.id}" to '
            'the pdfBug parameter and refresh (separate multiple by commas).';
      }
      _buttons.add(panelButton);
    }
    selectPanel(0);
  }

  static void loadCSS() {
    final link = _create<web.HTMLLinkElement>('link');
    link.rel = 'stylesheet';
    link.href = cssUrl;

    web.document.head!.append(link);
  }

  static void cleanup() {
    for (final tool in tools) {
      if (tool.enabled) {
        tool.cleanup();
      }
    }
  }

  /// Selects the panel of [index], a tool or its index in [tools].
  static void selectPanel(Object index) {
    final int panelIndex;
    if (index is int) {
      panelIndex = index;
    } else {
      panelIndex = tools.indexOf(index as PDFBugPanelTool);
    }
    if (panelIndex == _activePanel) {
      return;
    }
    _activePanel = panelIndex;
    for (var j = 0; j < tools.length; j++) {
      final tool = tools[j];
      final isActive = j == panelIndex;
      if (j < _buttons.length) {
        _buttons[j].classList.toggle('active', isActive);
      }
      tool.active = isActive;
      tool.panel?.hidden = (!isActive).toJS;
    }
  }
}
