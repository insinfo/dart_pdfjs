// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Field names intentionally match the PDF JavaScript API.
// ignore_for_file: non_constant_identifier_names

import 'dart:math' as math;

import '../shared/js_compat.dart';
import 'app_utils.dart';
import 'color.dart';
import 'common.dart';
import 'doc.dart';
import 'event.dart';
import 'pdf_object.dart';
import 'proxy.dart';
import 'util.dart';

// `String(value)`, keeping `undefined`.
String? _optString(Object? value) =>
    value == null ? null : jsValueToString(value);

/// Reads `list[index]` like JavaScript (`undefined` when out of range).
Object? _at(List<Object?>? list, Object? index) {
  if (list == null || index is! num || index != index.truncateToDouble()) {
    return null;
  }
  final i = index.toInt();
  return i >= 0 && i < list.length ? list[i] : null;
}

/// Writes `list[index] = value` like JavaScript (the list grows if needed).
void _setAt(List<Object?> list, int index, Object? value) {
  if (index < 0) {
    return;
  }
  while (list.length <= index) {
    list.add(null);
  }
  list[index] = value;
}

/// Converts a JavaScript argument used as an index.
int _toInt(Object? value, int defaultValue) {
  if (value == null) {
    return defaultValue;
  }
  final n = jsToNumber(value);
  return n.isFinite ? n.truncate() : defaultValue;
}

bool _isInteger(Object? value) =>
    value is num && value.isFinite && value == value.truncateToDouble();

/// A form field, as seen by the PDF JavaScript code.
///
/// The [data] map is the one sent by the host for the field (see
/// `initSandbox`), completed with the sandbox objects: `send`, `globalEval`
/// (a [ScriptingGlobalEval]), `doc` (the [WrappedObject] of the [Doc]),
/// `fieldPath`, `appObjects` (the objects of the app, by id) and `util`.
class Field extends PDFObject with ScriptableObject {
  Field(Map<String, Object?> data)
      : alignment = jsTruthy(data['alignment']) ? data['alignment'] : 'left',
        borderStyle = jsTruthy(data['borderStyle']) ? data['borderStyle'] : '',
        buttonAlignX =
            jsTruthy(data['buttonAlignX']) ? data['buttonAlignX'] : 50,
        buttonAlignY =
            jsTruthy(data['buttonAlignY']) ? data['buttonAlignY'] : 50,
        buttonFitBounds = data['buttonFitBounds'],
        buttonPosition = data['buttonPosition'],
        buttonScaleHow = data['buttonScaleHow'],
        ButtonScaleWhen = data['buttonScaleWhen'],
        calcOrderIndex = data['calcOrderIndex'],
        comb = data['comb'],
        commitOnSelChange = data['commitOnSelChange'],
        defaultStyle = data['defaultStyle'],
        defaultValue = data['defaultValue'],
        doNotScroll = data['doNotScroll'],
        doNotSpellCheck = data['doNotSpellCheck'],
        delay = data['delay'],
        display = data['display'],
        _document = data['doc']! as WrappedObject<Doc>,
        editable = data['editable'],
        exportValues = data['exportValues'],
        fileSelect = data['fileSelect'],
        hidden = data['hidden'],
        highlight = data['highlight'],
        lineWidth = data['lineWidth'],
        multiline = data['multiline'],
        multipleSelection = jsTruthy(data['multipleSelection']),
        name = data['name'] == null ? null : jsValueToString(data['name']),
        password = data['password'],
        print = data['print'],
        radiosInUnison = data['radiosInUnison'],
        readonly = data['readonly'],
        rect = data['rect'],
        required = data['required'],
        richText = data['richText'],
        richValue = data['richValue'],
        style = data['style'],
        submitName = data['submitName'],
        textFont = data['textFont'],
        textSize = data['textSize'],
        type = data['type'],
        userName = data['userName'],
        // Private
        actions = createActionsMap(actionsFromData(data['actions'])),
        _browseForFileToSubmit = jsTruthy(data['browseForFileToSubmit'])
            ? data['browseForFileToSubmit']
            : null,
        _charLimit = data['charLimit'],
        _currentValueIndices = jsTruthy(data['currentValueIndices'])
            ? data['currentValueIndices']
            : 0,
        _fieldPath = _optString(data['fieldPath']),
        _fillColor = _color(data['fillColor'], const <Object?>['T']),
        isChoice = data['items'] is List,
        _items = <Map<String, Object?>>[
          if (data['items'] case final List<Object?> items)
            for (final item in items)
              if (item is Map) Map<String, Object?>.from(item),
        ],
        hasValue = data.containsKey('value'),
        _page = jsTruthy(data['page']) ? data['page']! : 0,
        _strokeColor = _color(data['strokeColor'], const <Object?>['G', 0]),
        _textColor = _color(data['textColor'], const <Object?>['G', 0]),
        kidIds = data['kidIds'] is List
            ? <String>[
                for (final id in data['kidIds']! as List<Object?>)
                  id is String ? id : jsValueToString(id),
              ]
            : null,
        _siblings = data['siblings'] is List
            ? List.of(data['siblings']! as List)
            : null,
        _rotation =
            jsTruthy(data['rotation']) ? jsToNumber(data['rotation']) : 0,
        _datetimeFormat =
            jsTruthy(data['datetimeFormat']) ? data['datetimeFormat'] : null,
        _hasDateOrTime = jsTruthy(data['hasDatetimeHTML']),
        _util = data['util'] is Util ? data['util']! as Util : null,
        _globalEval = data['globalEval'] is ScriptingGlobalEval
            ? data['globalEval']! as ScriptingGlobalEval
            : null,
        _appObjects = data['appObjects'] is Map<String, WrappedObject<Field>>
            ? data['appObjects']! as Map<String, WrappedObject<Field>>
            : <String, WrappedObject<Field>>{},
        super(data) {
    doc = _document.wrapped;
    // Note: pdf.js also assigns `this.currentValueIndices` here, which is a
    // no-op since the setter returns early (`_isChoice` isn't set yet).

    _fieldType = getFieldType(actions);

    // The value is set depending on the field type.
    value = jsTruthy(data['value']) ? data['value'] : '';
  }

  static List<Object?> _color(Object? color, List<Object?> defaultColor) =>
      jsTruthy(color) && color is List<Object?>
          ? color
          : List<Object?>.of(defaultColor);

  Object? alignment;

  Object? borderStyle;

  Object? buttonAlignX;

  Object? buttonAlignY;

  Object? buttonFitBounds;

  Object? buttonPosition;

  Object? buttonScaleHow;

  /// Named `ButtonScaleWhen` (sic) in pdf.js.
  Object? ButtonScaleWhen;

  Object? calcOrderIndex;

  Object? comb;

  Object? commitOnSelChange;

  Object? defaultStyle;

  Object? defaultValue;

  Object? doNotScroll;

  Object? doNotSpellCheck;

  Object? delay;

  Object? display;

  /// The (wrapped) document.
  late Object? doc;

  Object? editable;

  Object? exportValues;

  Object? fileSelect;

  Object? hidden;

  Object? highlight;

  Object? lineWidth;

  Object? multiline;

  bool multipleSelection;

  String? name;

  Object? password;

  Object? print;

  Object? radiosInUnison;

  Object? readonly;

  Object? rect;

  Object? required;

  Object? richText;

  Object? richValue;

  Object? style;

  Object? submitName;

  Object? textFont;

  Object? textSize;

  Object? type;

  Object? userName;

  // Private (`_`-prefixed in pdf.js). Some of them are public in Dart because
  // the event dispatcher needs them; they're not visible to the scripts.

  /// The actions of the field (`event name -> scripts`).
  Map<String, List<String>> actions;

  final Object? _browseForFileToSubmit;

  List<Object?>? _buttonCaption;

  List<Object?>? _buttonIcon;

  Object? _charLimit;

  List<ScriptingProxy>? _children;

  Object? _currentValueIndices;

  final WrappedObject<Doc> _document;

  final String? _fieldPath;

  List<Object?> _fillColor;

  /// Whether the field is a choice widget (list box or combo box).
  final bool isChoice;

  final List<Map<String, Object?>> _items;

  /// Whether the host provided a value for this field (terminal field).
  final bool hasValue;

  final Object _page;

  List<Object?> _strokeColor;

  List<Object?> _textColor;

  /// The raw value of the field (`_value`).
  Object? rawValue;

  /// The ids of the kids when the field is a container.
  final List<String>? kidIds;

  late final int _fieldType;

  final List<Object?>? _siblings;

  num _rotation;

  final Object? _datetimeFormat;

  final bool _hasDateOrTime;

  final Util? _util;

  final ScriptingGlobalEval? _globalEval;

  final Map<String, WrappedObject<Field>> _appObjects;

  Object? _originalValue;

  void _send(Map<String, dynamic> data) {
    send?.call(data);
  }

  @override
  List<Object?>? get siblings => _siblings;

  @override
  Iterable<ScriptingProxy> get kidProxies => <ScriptingProxy>[
        for (final id in kidIds ?? const <String>[])
          if (_appObjects[id] case final WrappedObject<Field> kid) kid.wrapped,
      ];

  Object? get currentValueIndices {
    if (!isChoice) {
      return 0;
    }
    return _currentValueIndices;
  }

  set currentValueIndices(Object? indices) {
    if (!isChoice) {
      return;
    }
    var list = indices is List<Object?> ? indices : <Object?>[indices];
    if (!list.every(
      (i) => i is num && _isInteger(i) && i >= 0 && i < numItems,
    )) {
      return;
    }

    // Like Array.prototype.sort, the indices are compared as strings.
    list.sort((a, b) => jsValueToString(a).compareTo(jsValueToString(b)));

    if (multipleSelection) {
      _currentValueIndices = list;
      rawValue = <Object?>[
        for (final i in list) _items[(i! as num).toInt()]['displayValue'],
      ];
    } else if (list.isNotEmpty) {
      // NOTE: as in pdf.js, `indices.splice(1, indices.length - 1)` returns
      // the removed indices (and leaves the first one in the given array).
      final removed = list.sublist(1);
      list.removeRange(1, list.length);
      list = removed;
      _currentValueIndices = list.isEmpty ? null : list[0];
      rawValue = list.isEmpty ? null : _items[(list[0]! as num).toInt()];
    }
    _send(<String, dynamic>{'id': id, 'indices': list});
  }

  List<Object?> get fillColor => _fillColor;

  set fillColor(Object? color) {
    if (Color.isValidColor(color)) {
      _fillColor = color! as List<Object?>;
    }
  }

  List<Object?> get bgColor => fillColor;

  set bgColor(Object? color) {
    fillColor = color;
  }

  Object? get charLimit => _charLimit;

  set charLimit(Object? limit) {
    if (limit is! num) {
      throw ArgumentError('Invalid argument value');
    }
    _charLimit = math.max(0, limit.toDouble().floorToDouble());
  }

  int get numItems {
    if (!isChoice) {
      throw StateError('Not a choice widget');
    }
    return _items.length;
  }

  set numItems(Object? _) {
    throw StateError('field.numItems is read-only');
  }

  List<Object?> get strokeColor => _strokeColor;

  set strokeColor(Object? color) {
    if (Color.isValidColor(color)) {
      _strokeColor = color! as List<Object?>;
    }
  }

  List<Object?> get borderColor => strokeColor;

  set borderColor(Object? color) {
    strokeColor = color;
  }

  Object get page => _page;

  set page(Object? _) {
    throw StateError('field.page is read-only');
  }

  num get rotation => _rotation;

  set rotation(Object? angle) {
    var a = jsToNumber(angle).floorToDouble();
    if (a.remainder(90) != 0) {
      throw ArgumentError('Invalid rotation: must be a multiple of 90');
    }
    a = a.remainder(360);
    if (a < 0) {
      a += 360;
    }
    _rotation = a;
  }

  List<Object?> get textColor => _textColor;

  set textColor(Object? color) {
    if (Color.isValidColor(color)) {
      _textColor = color! as List<Object?>;
    }
  }

  List<Object?> get fgColor => textColor;

  set fgColor(Object? color) {
    textColor = color;
  }

  Object? get value => rawValue;

  set value(Object? value) {
    if (isChoice) {
      _setChoiceValue(value);
      return;
    }

    final datetimeFormat = _datetimeFormat;
    final util = _util;
    if (_hasDateOrTime &&
        jsTruthy(value) &&
        datetimeFormat != null &&
        util != null) {
      final date = util.scand(datetimeFormat, value);
      if (date != null) {
        _originalValue = date.millisecondsSinceEpoch;
        final formatted = util.printd(datetimeFormat, date);
        rawValue = !jsStringToNumber(formatted).isNaN
            ? jsParseFloat(formatted)
            : formatted;
        return;
      }
    }

    if (value == '' ||
        value is! String ||
        // When the field type is date or time, the value must be a string.
        _fieldType >= FieldType.date) {
      _originalValue = null;
      rawValue = value;
      return;
    }

    _originalValue = value;
    final trimmed = value.trim().replaceFirst(',', '.');
    rawValue = !jsStringToNumber(trimmed).isNaN ? jsParseFloat(trimmed) : value;
  }

  /// The value computed from a date/time widget, sent to the viewer when the
  /// document is opened (`_initialValue`).
  Object? get initialValue {
    final value = _hasDateOrTime ? _originalValue : null;
    return jsTruthy(value) ? value : null;
  }

  @override
  Object? getValue() => _originalValue ?? value;

  void _setChoiceValue(Object? value) {
    if (multipleSelection) {
      final values = (value is List ? value : <Object?>[value]).toSet();
      final List<Object?> indices;
      final List<Object?> selected;
      final current = _currentValueIndices;
      final raw = rawValue;
      if (current is List<Object?>) {
        indices = current..clear();
        selected = raw is List<Object?> ? (raw..clear()) : <Object?>[];
      } else {
        indices = <Object?>[];
        selected = <Object?>[];
      }
      _currentValueIndices = indices;
      rawValue = selected;
      for (var i = 0; i < _items.length; i++) {
        final exportValue = _items[i]['exportValue'];
        if (values.contains(exportValue)) {
          indices.add(i);
          selected.add(exportValue);
        }
      }
    } else {
      if (value is List) {
        value = value.isEmpty ? null : value[0];
      }
      final index = _items.indexWhere((item) => value == item['exportValue']);
      if (index != -1) {
        _currentValueIndices = index;
        rawValue = _items[index]['exportValue'];
      }
    }
  }

  String get valueAsString => jsValueToString(rawValue ?? '');

  set valueAsString(Object? _) {
    // Do nothing.
  }

  void browseForFileToSubmit() {
    final browse = _browseForFileToSubmit;
    if (browse != null) {
      // TODO: implement this function on Firefox side
      // we can use nsIFilePicker but open method is async.
      // Maybe it's possible to use a html input (type=file) too.
      if (browse is void Function()) {
        browse();
      } else if (browse is ScriptingFunction) {
        browse(const <Object?>[]);
      }
    }
  }

  Object? buttonGetCaption([int nFace = 0]) {
    final caption = _buttonCaption;
    if (caption != null) {
      return _at(caption, nFace);
    }
    return '';
  }

  Object? buttonGetIcon([int nFace = 0]) {
    final icon = _buttonIcon;
    if (icon != null) {
      return _at(icon, nFace);
    }
    return null;
  }

  void buttonImportIcon([Object? cPath, int nPave = 0]) {
    /* Not implemented */
  }

  void buttonSetCaption(Object? cCaption, [int nFace = 0]) {
    final caption = _buttonCaption ??= <Object?>['', '', ''];
    _setAt(caption, nFace, cCaption);
    // TODO: send to the annotation layer
    // Right now the button is drawn on the canvas using its appearance so
    // update the caption means redraw...
    // We should probably have an html button for this annotation.
  }

  void buttonSetIcon(Object? oIcon, [int nFace = 0]) {
    final icon = _buttonIcon ??= <Object?>[null, null, null];
    _setAt(icon, nFace, oIcon);
  }

  void checkThisBox(int nWidget, [bool bCheckIt = true]) {}

  void clearItems() {
    if (!isChoice) {
      throw StateError('Not a choice widget');
    }
    _items.clear();
    _send(<String, dynamic>{'id': id, 'clear': null});
  }

  void deleteItemAt([int? nIdx]) {
    if (!isChoice) {
      throw StateError('Not a choice widget');
    }
    if (numItems == 0) {
      return;
    }

    var index = nIdx;
    if (index == null) {
      // Current selected item.
      final current = _currentValueIndices;
      final selected = current is List<Object?>
          ? (current.isEmpty ? null : current[0])
          : current;
      index = jsTruthy(selected) ? _toInt(selected, 0) : 0;
    }

    if (index < 0 || index >= numItems) {
      index = numItems - 1;
    }

    _items.removeAt(index);
    final current = _currentValueIndices;
    if (current is List<Object?>) {
      var i = current.indexWhere((v) => v is num && v >= index!);
      if (i != -1) {
        if (current[i] == index) {
          current.removeAt(i);
        }
        for (final ii = current.length; i < ii; i++) {
          current[i] = (current[i]! as num) - 1;
        }
      }
    } else if (current == index) {
      _currentValueIndices = numItems > 0 ? 0 : -1;
    } else if (current is num && current > index) {
      _currentValueIndices = current - 1;
    }

    _send(<String, dynamic>{'id': id, 'remove': index});
  }

  Object? getItemAt([int nIdx = -1, bool bExportValue = false]) {
    if (!isChoice) {
      throw StateError('Not a choice widget');
    }
    var index = nIdx;
    if (index < 0 || index >= numItems) {
      index = numItems - 1;
    }
    final item = _items[index];
    return bExportValue ? item['exportValue'] : item['displayValue'];
  }

  /// Gets the array of terminal child fields (that is, fields that can have
  /// a value for this Field object, the parent field).
  List<ScriptingProxy> getArray() {
    final ids = kidIds;
    if (ids != null) {
      final array = <ScriptingProxy>[];
      void fillArrayWithKids(List<String> kidIds) {
        for (final id in kidIds) {
          final obj = _appObjects[id];
          if (obj == null) {
            continue;
          }
          if (obj.obj.hasValue) {
            array.add(obj.wrapped);
          }
          final kids = obj.obj.kidIds;
          if (kids != null) {
            fillArrayWithKids(kids);
          }
        }
      }

      fillArrayWithKids(ids);
      return array;
    }

    return _children ??=
        _document.obj.getTerminalChildren(_fieldPath ?? 'undefined');
  }

  Object? getLock() => null;

  bool isBoxChecked(int nWidget) => false;

  bool isDefaultChecked(int nWidget) => false;

  void insertItemAt(Object? cName, [Object? cExport, int nIdx = 0]) {
    if (!isChoice) {
      throw StateError('Not a choice widget');
    }
    if (!jsTruthy(cName)) {
      return;
    }

    var index = nIdx;
    if (index < 0 || index > numItems) {
      index = numItems;
    }

    if (_items.any((item) => item['displayValue'] == cName)) {
      return;
    }

    final data = <String, Object?>{
      'displayValue': cName,
      'exportValue': cExport ?? cName,
    };
    _items.insert(index, data);
    final current = _currentValueIndices;
    if (current is List<Object?>) {
      var i = current.indexWhere((v) => v is num && v >= index);
      if (i != -1) {
        for (final ii = current.length; i < ii; i++) {
          current[i] = (current[i]! as num) + 1;
        }
      }
    } else if (current is num && current >= index) {
      _currentValueIndices = current + 1;
    }

    _send(<String, dynamic>{
      'id': id,
      'insert': <String, Object?>{'index': index, ...data},
    });
  }

  /// Adds [cScript] to the actions run for [cTrigger].
  ///
  /// Deviation: pdf.js uses the `Map` of actions as a plain object here (so
  /// the added scripts are never run); the actions map is updated instead.
  void setAction(Object? cTrigger, Object? cScript) {
    if (cTrigger is! String || cScript is! String) {
      return;
    }
    actions.putIfAbsent(cTrigger, () => <String>[]).add(cScript);
  }

  void setFocus() {
    _send(<String, dynamic>{'id': id, 'focus': true});
  }

  void setItems(List<Object?> oArray) {
    if (!isChoice) {
      throw StateError('Not a choice widget');
    }
    String str(Object? value) => value == null ? '' : jsValueToString(value);
    _items.clear();
    for (final element in oArray) {
      String displayValue, exportValue;
      if (element is List<Object?>) {
        displayValue = str(element.isEmpty ? null : element[0]);
        exportValue = str(element.length < 2 ? null : element[1]);
      } else {
        displayValue = exportValue = str(element);
      }
      _items.add(<String, Object?>{
        'displayValue': displayValue,
        'exportValue': exportValue,
      });
    }
    _currentValueIndices = 0;

    _send(<String, dynamic>{
      'id': id,
      'items': List<Map<String, Object?>>.of(_items),
    });
  }

  void setLock() {}

  void signatureGetModifications() {}

  void signatureGetSeedValue() {}

  void signatureInfo() {}

  void signatureSetSeedValue() {}

  void signatureSign() {}

  void signatureValidate() {}

  /// Whether the field is a radio button or a checkbox (`_isButton`).
  bool isButton() => false;

  /// Resets the field to its default value (`_reset`).
  void reset() {
    value = defaultValue;
  }

  /// Runs the actions associated to the name of [event] (`_runActions`).
  ///
  /// Returns `false` when the field has no action for this event.
  bool runActions(Event event) {
    final eventName = event.name;
    final actions = this.actions[eventName];
    if (actions == null) {
      return false;
    }

    // An index loop: a script may add actions with setAction.
    for (var i = 0; i < actions.length; i++) {
      try {
        final globalEval = _globalEval;
        if (globalEval == null) {
          throw UnsupportedError('No script evaluator');
        }
        // Action evaluation must happen in the global scope
        globalEval(actions[i]);
      } catch (error, stackTrace) {
        final serializedError = <String, dynamic>{
          ...serializeError(error, stackTrace),
        };
        serializedError['value'] = 'Error when executing "$eventName" for '
            'field "${jsValueToString(id)}"\n${serializedError['value']}';
        _send(serializedError);
      }
    }

    return true;
  }

  @override
  late final Map<String, ScriptingMember> scriptingMembers =
      _buildScriptingMembers();

  Map<String, ScriptingMember> _buildScriptingMembers() {
    ScriptingMember field(
      Object? Function() getter,
      void Function(Object? value) setter,
    ) =>
        ScriptingMember.field(getter, setter);
    Object? arg(List<Object?> args, int i) => scriptingArg(args, i);

    return <String, ScriptingMember>{
      // Data properties.
      'alignment': field(() => alignment, (v) => alignment = v),
      'borderStyle': field(() => borderStyle, (v) => borderStyle = v),
      'buttonAlignX': field(() => buttonAlignX, (v) => buttonAlignX = v),
      'buttonAlignY': field(() => buttonAlignY, (v) => buttonAlignY = v),
      'buttonFitBounds':
          field(() => buttonFitBounds, (v) => buttonFitBounds = v),
      'buttonPosition': field(() => buttonPosition, (v) => buttonPosition = v),
      'buttonScaleHow': field(() => buttonScaleHow, (v) => buttonScaleHow = v),
      'ButtonScaleWhen':
          field(() => ButtonScaleWhen, (v) => ButtonScaleWhen = v),
      'calcOrderIndex': field(() => calcOrderIndex, (v) => calcOrderIndex = v),
      'comb': field(() => comb, (v) => comb = v),
      'commitOnSelChange':
          field(() => commitOnSelChange, (v) => commitOnSelChange = v),
      'defaultStyle': field(() => defaultStyle, (v) => defaultStyle = v),
      'defaultValue': field(() => defaultValue, (v) => defaultValue = v),
      'doNotScroll': field(() => doNotScroll, (v) => doNotScroll = v),
      'doNotSpellCheck':
          field(() => doNotSpellCheck, (v) => doNotSpellCheck = v),
      'delay': field(() => delay, (v) => delay = v),
      'display': field(() => display, (v) => display = v),
      'doc': field(() => doc, (v) => doc = v),
      'editable': field(() => editable, (v) => editable = v),
      'exportValues': field(() => exportValues, (v) => exportValues = v),
      'fileSelect': field(() => fileSelect, (v) => fileSelect = v),
      'hidden': field(() => hidden, (v) => hidden = v),
      'highlight': field(() => highlight, (v) => highlight = v),
      'lineWidth': field(() => lineWidth, (v) => lineWidth = v),
      'multiline': field(() => multiline, (v) => multiline = v),
      'multipleSelection': field(
        () => multipleSelection,
        (v) => multipleSelection = jsTruthy(v),
      ),
      'name': field(
        () => name,
        (v) => name = v == null ? null : jsValueToString(v),
      ),
      'password': field(() => password, (v) => password = v),
      'print': field(() => print, (v) => print = v),
      'radiosInUnison': field(() => radiosInUnison, (v) => radiosInUnison = v),
      'readonly': field(() => readonly, (v) => readonly = v),
      'rect': field(() => rect, (v) => rect = v),
      'required': field(() => required, (v) => required = v),
      'richText': field(() => richText, (v) => richText = v),
      'richValue': field(() => richValue, (v) => richValue = v),
      'style': field(() => style, (v) => style = v),
      'submitName': field(() => submitName, (v) => submitName = v),
      'textFont': field(() => textFont, (v) => textFont = v),
      'textSize': field(() => textSize, (v) => textSize = v),
      'type': field(() => type, (v) => type = v),
      'userName': field(() => userName, (v) => userName = v),
      // Accessors.
      'currentValueIndices': ScriptingMember.accessor(
        () => currentValueIndices,
        (v) => currentValueIndices = v,
      ),
      'fillColor': ScriptingMember.accessor(
        () => fillColor,
        (v) => fillColor = v,
      ),
      'bgColor': ScriptingMember.accessor(() => bgColor, (v) => bgColor = v),
      'charLimit': ScriptingMember.accessor(
        () => charLimit,
        (v) => charLimit = v,
      ),
      'numItems': ScriptingMember.accessor(() => numItems, (v) => numItems = v),
      'strokeColor': ScriptingMember.accessor(
        () => strokeColor,
        (v) => strokeColor = v,
      ),
      'borderColor': ScriptingMember.accessor(
        () => borderColor,
        (v) => borderColor = v,
      ),
      'page': ScriptingMember.accessor(() => page, (v) => page = v),
      'rotation': ScriptingMember.accessor(() => rotation, (v) => rotation = v),
      'textColor': ScriptingMember.accessor(
        () => textColor,
        (v) => textColor = v,
      ),
      'fgColor': ScriptingMember.accessor(() => fgColor, (v) => fgColor = v),
      'value': ScriptingMember.accessor(() => value, (v) => value = v),
      'valueAsString': ScriptingMember.accessor(
        () => valueAsString,
        (v) => valueAsString = v,
      ),
      // Methods.
      'browseForFileToSubmit': ScriptingMember.action(browseForFileToSubmit),
      'buttonGetCaption': ScriptingMember.method(
        (args) => buttonGetCaption(_toInt(arg(args, 0), 0)),
      ),
      'buttonGetIcon': ScriptingMember.method(
        (args) => buttonGetIcon(_toInt(arg(args, 0), 0)),
      ),
      'buttonImportIcon': ScriptingMember.method((args) {
        buttonImportIcon(arg(args, 0), _toInt(arg(args, 1), 0));
        return null;
      }),
      'buttonSetCaption': ScriptingMember.method((args) {
        buttonSetCaption(arg(args, 0), _toInt(arg(args, 1), 0));
        return null;
      }),
      'buttonSetIcon': ScriptingMember.method((args) {
        buttonSetIcon(arg(args, 0), _toInt(arg(args, 1), 0));
        return null;
      }),
      'checkThisBox': ScriptingMember.method((args) {
        final bCheckIt = arg(args, 1);
        checkThisBox(
          _toInt(arg(args, 0), -1),
          bCheckIt == null || jsTruthy(bCheckIt),
        );
        return null;
      }),
      'clearItems': ScriptingMember.action(clearItems),
      'deleteItemAt': ScriptingMember.method((args) {
        final nIdx = arg(args, 0);
        deleteItemAt(nIdx == null ? null : _toInt(nIdx, 0));
        return null;
      }),
      'getItemAt': ScriptingMember.method(
        (args) => getItemAt(
          _toInt(arg(args, 0), -1),
          jsTruthy(arg(args, 1)),
        ),
      ),
      'getArray': ScriptingMember.method((_) => getArray()),
      'getLock': ScriptingMember.method((_) => getLock()),
      'isBoxChecked': ScriptingMember.method(
        (args) => isBoxChecked(_toInt(arg(args, 0), -1)),
      ),
      'isDefaultChecked': ScriptingMember.method(
        (args) => isDefaultChecked(_toInt(arg(args, 0), -1)),
      ),
      'insertItemAt': ScriptingMember.method((args) {
        insertItemAt(arg(args, 0), arg(args, 1), _toInt(arg(args, 2), 0));
        return null;
      }),
      'setAction': ScriptingMember.method((args) {
        setAction(arg(args, 0), arg(args, 1));
        return null;
      }),
      'setFocus': ScriptingMember.action(setFocus),
      'setItems': ScriptingMember.method((args) {
        final oArray = arg(args, 0);
        setItems(oArray is List<Object?> ? oArray : const <Object?>[]);
        return null;
      }),
      'setLock': ScriptingMember.action(setLock),
      'signatureGetModifications':
          ScriptingMember.action(signatureGetModifications),
      'signatureGetSeedValue': ScriptingMember.action(signatureGetSeedValue),
      'signatureInfo': ScriptingMember.action(signatureInfo),
      'signatureSetSeedValue': ScriptingMember.action(signatureSetSeedValue),
      'signatureSign': ScriptingMember.action(signatureSign),
      'signatureValidate': ScriptingMember.action(signatureValidate),
    };
  }
}

/// A group of radio buttons, seen as a single field.
class RadioButtonField extends Field {
  RadioButtonField(
    List<Map<String, Object?>> otherButtons,
    Map<String, Object?> data,
  ) : super(data) {
    final exportValues = <Object?>[this.exportValues];
    this.exportValues = exportValues;
    _radioIds.add(id);
    _radioActions.add(actions);

    for (final radioData in otherButtons) {
      exportValues.add(radioData['exportValues']);
      _radioIds.add(radioData['id']);
      _radioActions.add(
        createActionsMap(actionsFromData(radioData['actions'])),
      );
      if (rawValue == radioData['exportValues']) {
        id = radioData['id'];
      }
    }

    _hasBeenInitialized = true;
    rawValue = jsTruthy(data['value']) ? data['value'] : '';
  }

  final List<Object?> _radioIds = <Object?>[];

  final List<Map<String, List<String>>> _radioActions =
      <Map<String, List<String>>>[];

  bool _hasBeenInitialized = false;

  List<Object?> get _exportValueList => exportValues is List<Object?>
      ? exportValues! as List<Object?>
      : const <Object?>[];

  @override
  List<Object?>? get siblings =>
      _radioIds.where((radioId) => radioId != id).toList();

  @override
  set value(Object? value) {
    if (!_hasBeenInitialized) {
      return;
    }

    if (value == null) {
      rawValue = '';
    }
    final i = _exportValueList.indexOf(value);
    if (0 <= i && i < _radioIds.length) {
      id = _radioIds[i];
      rawValue = value;
    } else if (value == 'Off' && _radioIds.length == 2) {
      final nextI = (1 + _radioIds.indexOf(id)) % 2;
      id = _radioIds[nextI];
      rawValue = _at(_exportValueList, nextI);
    }
  }

  @override
  void checkThisBox(int nWidget, [bool bCheckIt = true]) {
    if (nWidget < 0 || nWidget >= _radioIds.length || !bCheckIt) {
      return;
    }

    id = _radioIds[nWidget];
    rawValue = _at(_exportValueList, nWidget);
    _send(<String, dynamic>{'id': id, 'value': rawValue});
  }

  @override
  bool isBoxChecked(int nWidget) =>
      nWidget >= 0 && nWidget < _radioIds.length && id == _radioIds[nWidget];

  @override
  bool isDefaultChecked(int nWidget) =>
      nWidget >= 0 &&
      nWidget < _exportValueList.length &&
      defaultValue == _exportValueList[nWidget];

  /// The export value of the checked widget (`_getExportValue`).
  Object? getExportValue(Object? state) {
    final i = _radioIds.indexOf(id);
    return _at(_exportValueList, i);
  }

  @override
  bool runActions(Event event) {
    final i = _radioIds.indexOf(id);
    // Deviation: pdf.js throws when the id isn't one of a widget.
    if (i >= 0) {
      actions = _radioActions[i];
    }
    return super.runActions(event);
  }

  @override
  bool isButton() => true;
}

/// A group of checkboxes, seen as a single field.
class CheckboxField extends RadioButtonField {
  CheckboxField(super.otherButtons, super.data);

  @override
  set value(Object? value) {
    if (!jsTruthy(value) || value == 'Off') {
      rawValue = 'Off';
    } else {
      super.value = value;
    }
  }

  @override
  Object? getExportValue(Object? state) =>
      jsTruthy(state) ? super.getExportValue(state) : 'Off';

  @override
  bool isBoxChecked(int nWidget) {
    if (rawValue == 'Off') {
      return false;
    }
    return super.isBoxChecked(nWidget);
  }

  @override
  bool isDefaultChecked(int nWidget) {
    if (defaultValue == 'Off') {
      return rawValue == 'Off';
    }
    return super.isDefaultChecked(nWidget);
  }

  @override
  void checkThisBox(int nWidget, [bool bCheckIt = true]) {
    if (nWidget < 0 || nWidget >= _radioIds.length) {
      return;
    }
    id = _radioIds[nWidget];
    rawValue = bCheckIt ? _at(_exportValueList, nWidget) : 'Off';
    _send(<String, dynamic>{'id': id, 'value': rawValue});
  }
}
