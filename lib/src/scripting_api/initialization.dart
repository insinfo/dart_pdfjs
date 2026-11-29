// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Creation of the scripting environment (`initSandbox` in pdf.js).
///
/// pdf.js runs the PDF JavaScript code in a QuickJS sandbox whose global
/// object holds `app`, `util`, `color`, `console`, the `AF*` functions, the
/// constants and the properties of the document. Dart has no JavaScript
/// engine: [initSandbox] builds the same object graph, exposed through
/// [ScriptingGlobalScope], and the evaluation of the scripts (field and
/// document actions, timers) is delegated to a [ScriptEvaluator] supplied by
/// the host, e.g. a binding to a JavaScript engine or an interpreter of the
/// common Acrobat-generated scripts.
///
/// Without an evaluator, every script execution fails with an
/// [UnsupportedError] which is reported to the host as an `error` message
/// (like any exception thrown by a script), while the object model (events,
/// formatting, validation and calculation order, `AForm` helpers, ...) stays
/// fully usable from Dart.
library;

import '../shared/js_compat.dart';
import 'aform.dart';
import 'app.dart';
import 'app_utils.dart';
import 'color.dart';
import 'console.dart';
import 'constants.dart';
import 'doc.dart';
import 'event.dart';
import 'field.dart';
import 'pdf_object.dart';
import 'proxy.dart';
import 'util.dart';

/// Evaluates [code] in the global [scope] of the sandbox (`this` and the
/// free variables of the script are resolved against [scope]).
typedef ScriptEvaluator = Object? Function(
  String code,
  ScriptingGlobalScope scope,
);

/// The member table of the global `color` object.
Map<String, ScriptingMember> colorScriptingMembers(Color color) =>
    <String, ScriptingMember>{
      // The color constants are final in Dart: assignments are ignored.
      'transparent': ScriptingMember.accessor(() => color.transparent),
      'black': ScriptingMember.accessor(() => color.black),
      'white': ScriptingMember.accessor(() => color.white),
      'red': ScriptingMember.accessor(() => color.red),
      'green': ScriptingMember.accessor(() => color.green),
      'blue': ScriptingMember.accessor(() => color.blue),
      'cyan': ScriptingMember.accessor(() => color.cyan),
      'magenta': ScriptingMember.accessor(() => color.magenta),
      'yellow': ScriptingMember.accessor(() => color.yellow),
      'dkGray': ScriptingMember.accessor(() => color.dkGray),
      'gray': ScriptingMember.accessor(() => color.gray),
      'ltGray': ScriptingMember.accessor(() => color.ltGray),
      'convert': ScriptingMember.method(
        (args) => color.convert(scriptingArg(args, 0), scriptingArg(args, 1)),
      ),
      'equal': ScriptingMember.method(
        (args) => color.equal(scriptingArg(args, 0), scriptingArg(args, 1)),
      ),
    };

/// The member table of the global `console` object.
Map<String, ScriptingMember> consoleScriptingMembers(Console console) =>
    <String, ScriptingMember>{
      'clear': ScriptingMember.action(console.clear),
      'hide': ScriptingMember.action(console.hide),
      'println': ScriptingMember.method((args) {
        console.println(scriptingArg(args, 0));
        return null;
      }),
      'show': ScriptingMember.action(console.show),
    };

/// The member table of the global `util` object.
Map<String, ScriptingMember> utilScriptingMembers(Util util) =>
    <String, ScriptingMember>{
      'printf': ScriptingMember.method(
        (args) => util.printf(
          scriptingArg(args, 0),
          args.length > 1 ? args.sublist(1) : const <Object?>[],
        ),
      ),
      'iconStreamFromIcon': ScriptingMember.action(util.iconStreamFromIcon),
      'printd': ScriptingMember.method((args) {
        final date = scriptingArg(args, 1);
        if (date is! DateTime) {
          throw ArgumentError('Second argument of printd must be a date');
        }
        return util.printd(scriptingArg(args, 0)!, date);
      }),
      'printx': ScriptingMember.method(
        (args) => util.printx(
          jsValueToString(scriptingArg(args, 0)),
          scriptingArg(args, 1),
        ),
      ),
      'scand': ScriptingMember.method(
        (args) => util.scand(scriptingArg(args, 0)!, scriptingArg(args, 1)),
      ),
      'spansToXML': ScriptingMember.action(util.spansToXML),
      'stringFromStream': ScriptingMember.action(util.stringFromStream),
      'xmlToSpans': ScriptingMember.action(util.xmlToSpans),
    };

ScriptingPlainObject _plainObject(Map<String, Object?> properties) =>
    ScriptingPlainObject(Map<String, Object?>.of(properties));

/// The global object of the sandbox (`globalThis`).
///
/// It contains:
///  - `event`, the current event (wrapped);
///  - the writable global variables ([variables]): `global`, `app`, `color`,
///    `console`, `util`, the constant objects (`border`, `cursor`, ...),
///    `ADBE`, the `AF*` functions, `ColorConvert`, `ColorEqual` and the
///    variables created by the scripts. As `doc === this` in a script, they
///    are also the expandos of the document;
///  - the read-only constants (`IDS_GREATER_THAN`, `RE_NUMBER_ENTRY_DOT_SEP`,
///    ...);
///  - the public properties and methods of the document (`numFields`,
///    `getField`, ...).
class ScriptingGlobalScope with ScriptingValue {
  ScriptingGlobalScope._(
    this.doc,
    this._dispatcher,
    this.variables,
    this.constants,
  );

  /// The document, whose members live in the global scope too.
  final Doc doc;

  final EventDispatcher _dispatcher;

  /// The writable global variables.
  final Map<String, dynamic> variables;

  /// The read-only global constants.
  final Map<String, Object?> constants;

  /// The current event.
  Event? get event => _dispatcher.event;

  ScriptingMember? _docMember(String name) =>
      name.startsWith('_') ? null : doc.scriptingMembers[name];

  @override
  Object? getProperty(String name) {
    if (name == 'event') {
      return _dispatcher.event?.wrapped;
    }
    if (constants.containsKey(name)) {
      return constants[name];
    }
    if (variables.containsKey(name)) {
      return variables[name];
    }
    return _docMember(name)?.read();
  }

  /// Sets a global variable. As in sloppy JavaScript code, the assignments
  /// to the constants and to the methods of the document are ignored (the
  /// result is `false`), the accessors of the document are called.
  @override
  bool setProperty(String name, Object? value) {
    if (name == 'event') {
      if (value == null) {
        _dispatcher.event = null;
      } else if (value is ScriptingProxy && value.target is Event) {
        _dispatcher.event = value.target as Event;
      } else {
        // Deviation: only an event can be the current event.
        return false;
      }
      return true;
    }
    if (constants.containsKey(name)) {
      return false;
    }
    final member = _docMember(name);
    if (member != null) {
      if (member.isMethod) {
        return false;
      }
      member.write(value);
      return true;
    }
    variables[name] = value;
    return true;
  }

  @override
  bool hasProperty(String name) =>
      name == 'event' ||
      constants.containsKey(name) ||
      variables.containsKey(name) ||
      _docMember(name) != null;

  @override
  bool deleteProperty(String name) {
    if (variables.containsKey(name)) {
      variables.remove(name);
      return true;
    }
    return !hasProperty(name);
  }

  @override
  List<String> ownKeys() => <String>[
        'event',
        ...variables.keys,
        ...constants.keys,
        ...doc.scriptingMembers.keys,
      ];

  /// Calls the global function [name] with [args].
  Object? callFunction(String name, [List<Object?> args = const <Object?>[]]) {
    final function = getProperty(name);
    if (function is! ScriptingFunction) {
      throw ArgumentError('$name is not a function');
    }
    return function(args);
  }
}

/// The scripting environment created by [initSandbox].
class ScriptingSandbox {
  ScriptingSandbox._({
    required this.document,
    required this.app,
    required this.util,
    required this.color,
    required this.console,
    required this.aform,
    required this.global,
    required this.proxyHandler,
    required ScriptingSend send,
  }) : _send = send;

  /// The document and its proxy.
  final WrappedObject<Doc> document;

  Doc get doc => document.obj;

  final App app;

  final Util util;

  final Color color;

  final Console console;

  final AForm aform;

  /// The global object (`globalThis`).
  final ScriptingGlobalScope global;

  final ProxyHandler proxyHandler;

  final ScriptingSend _send;

  /// The function returned by `initSandbox` in pdf.js: calls the sandbox
  /// function [name] (`dispatchEvent` or `timeoutCb`) and reports the errors
  /// to the host.
  void call(String name, Object? args) {
    try {
      final data = args is Map
          ? args.cast<String, Object?>()
          : const <String, Object?>{};
      switch (name) {
        case 'dispatchEvent':
          app.dispatchEvent(data);
        case 'timeoutCb':
          app.evalCallback(
            jsToNumber(data['callbackId']).toInt(),
            jsTruthy(data['interval']),
          );
        default:
          throw ArgumentError('functions[$name] is not a function');
      }
    } catch (error, stackTrace) {
      _send(<String, dynamic>{...serializeError(error, stackTrace)});
    }
  }

  /// Dispatches an event coming from the host (`dispatchEvent`).
  void dispatchEvent(Map<String, Object?> event) {
    call('dispatchEvent', event);
  }

  /// Runs the callback of a timer which fired on the host side
  /// (`timeoutCb`).
  void timeoutCallback(int callbackId, bool interval) {
    call('timeoutCb', <String, Object?>{
      'callbackId': callbackId,
      'interval': interval,
    });
  }
}

Map<String, Object?> _asMap(Object? value) =>
    value is Map ? value.cast<String, Object?>() : const <String, Object?>{};

/// Builds the scripting environment of a document (`initSandbox`).
///
/// [data] is the object sent by the viewer: `docInfo`, `appInfo`, `objects`
/// (the field widgets by field name) and `calculationOrder`. [externalCall]
/// gives access to the host functions (`send`, `alert`, `confirm`,
/// `prompt`, `setTimeout`, ...). [evaluator] runs the scripts, see the
/// library documentation.
ScriptingSandbox initSandbox({
  required Map<String, Object?> data,
  required ScriptingExternalCall externalCall,
  ScriptEvaluator? evaluator,
}) {
  late final ScriptingGlobalScope global;
  Object? globalEval(String code) {
    if (evaluator == null) {
      throw UnsupportedError(
        'No script evaluator: JavaScript evaluation requires an engine',
      );
    }
    return evaluator(code, global);
  }

  void send(Map<String, dynamic> data) {
    externalCall('send', <Object?>[data]);
  }

  final proxyHandler = ProxyHandler();
  final doc = Doc(<String, Object?>{
    'send': send,
    'globalEval': globalEval,
    ..._asMap(data['docInfo']),
  });
  final document = WrappedObject<Doc>(doc, proxyHandler);
  final app = App(<String, Object?>{
    'send': send,
    'globalEval': globalEval,
    'externalCall': externalCall,
    '_document': document,
    'calculationOrder': data['calculationOrder'],
    'proxyHandler': proxyHandler,
    ..._asMap(data['appInfo']),
  });

  final util = Util(<String, dynamic>{'externalCall': externalCall});
  final appObjects = app.objects;
  String key(Object? id) => id is String ? id : jsValueToString(id);

  final objects = data['objects'];
  if (objects is Map) {
    for (final MapEntry(key: name, value: objs) in objects.entries) {
      final widgets = <Map<String, Object?>>[
        if (objs is List)
          for (final widget in objs) _asMap(widget),
      ];
      final annotations = <Map<String, Object?>>[];
      Map<String, Object?>? container;

      for (final obj in widgets) {
        if (obj['type'] != '') {
          annotations.add(Map<String, Object?>.of(obj));
        } else {
          container = Map<String, Object?>.of(obj);
        }
      }

      var obj = container;
      if (annotations.isNotEmpty) {
        obj = annotations[0];
        obj['send'] = send;
      }
      if (obj == null) {
        continue;
      }

      final fieldPath = key(name);
      obj['globalEval'] = globalEval;
      obj['doc'] = document;
      obj['fieldPath'] = fieldPath;
      obj['appObjects'] = appObjects;
      obj['util'] = util;

      final otherFields =
          annotations.isEmpty ? annotations : annotations.sublist(1);

      Field field;
      switch (obj['type']) {
        case 'radiobutton':
          field = RadioButtonField(otherFields, obj);
        case 'checkbox':
          field = CheckboxField(otherFields, obj);
        default:
          if (otherFields.isNotEmpty) {
            obj['siblings'] = <Object?>[for (final x in otherFields) x['id']];
          }
          field = Field(obj);
      }

      final object = WrappedObject<Field>(field, proxyHandler);
      doc.registerField(fieldPath, object);
      for (final widget in widgets) {
        appObjects[key(widget['id'])] = object;
      }
      if (container != null) {
        appObjects[key(container['id'])] = object;
      }
    }
  }

  final color = Color();
  final console = Console(<String, dynamic>{'send': send});

  // AF... functions
  final aform = AForm(doc, app, util, color);

  final variables = doc.expandos
    ..addAll(<String, Object?>{
      'global': ScriptingPlainObject(),
      'app': ScriptingProxy(app, proxyHandler),
      'color': ScriptingProxy(
        ScriptableAdapter(color, colorScriptingMembers(color)),
        proxyHandler,
      ),
      'console': ScriptingProxy(
        ScriptableAdapter(console, consoleScriptingMembers(console)),
        proxyHandler,
      ),
      'util': ScriptingProxy(
        ScriptableAdapter(util, utilScriptingMembers(util)),
        proxyHandler,
      ),
      'border': _plainObject(<String, Object?>{
        's': Border.s,
        'd': Border.d,
        'b': Border.b,
        'i': Border.i,
        'u': Border.u,
      }),
      'cursor': _plainObject(<String, Object?>{
        'visible': Cursor.visible,
        'hidden': Cursor.hidden,
        'delay': Cursor.delay,
      }),
      'display': _plainObject(<String, Object?>{
        'visible': Display.visible,
        'hidden': Display.hidden,
        'noPrint': Display.noPrint,
        'noView': Display.noView,
      }),
      'font': _plainObject(<String, Object?>{
        'Times': Font.Times,
        'TimesB': Font.TimesB,
        'TimesI': Font.TimesI,
        'TimesBI': Font.TimesBI,
        'Helv': Font.Helv,
        'HelvB': Font.HelvB,
        'HelvI': Font.HelvI,
        'HelvBI': Font.HelvBI,
        'Cour': Font.Cour,
        'CourB': Font.CourB,
        'CourI': Font.CourI,
        'CourBI': Font.CourBI,
        'Symbol': Font.Symbol,
        'ZapfD': Font.ZapfD,
        'KaGo': Font.KaGo,
        'KaMi': Font.KaMi,
      }),
      'highlight': _plainObject(<String, Object?>{
        'n': Highlight.n,
        'i': Highlight.i,
        'p': Highlight.p,
        'o': Highlight.o,
      }),
      'position': _plainObject(<String, Object?>{
        'textOnly': Position.textOnly,
        'iconOnly': Position.iconOnly,
        'iconTextV': Position.iconTextV,
        'textIconV': Position.textIconV,
        'iconTextH': Position.iconTextH,
        'textIconH': Position.textIconH,
        'overlay': Position.overlay,
      }),
      'scaleHow': _plainObject(<String, Object?>{
        'proportional': ScaleHow.proportional,
        'anamorphic': ScaleHow.anamorphic,
      }),
      'scaleWhen': _plainObject(<String, Object?>{
        'always': ScaleWhen.always,
        'never': ScaleWhen.never,
        'tooBig': ScaleWhen.tooBig,
        'tooSmall': ScaleWhen.tooSmall,
      }),
      'style': _plainObject(<String, Object?>{
        'ch': Style.ch,
        'cr': Style.cr,
        'di': Style.di,
        'ci': Style.ci,
        'st': Style.st,
        'sq': Style.sq,
      }),
      'trans': _plainObject(<String, Object?>{
        'blindsH': Trans.blindsH,
        'blindsV': Trans.blindsV,
        'boxI': Trans.boxI,
        'boxO': Trans.boxO,
        'dissolve': Trans.dissolve,
        'glitterD': Trans.glitterD,
        'glitterR': Trans.glitterR,
        'glitterRD': Trans.glitterRD,
        'random': Trans.random,
        'replace': Trans.replace,
        'splitHI': Trans.splitHI,
        'splitHO': Trans.splitHO,
        'splitVI': Trans.splitVI,
        'splitVO': Trans.splitVO,
        'wipeD': Trans.wipeD,
        'wipeL': Trans.wipeL,
        'wipeR': Trans.wipeR,
        'wipeU': Trans.wipeU,
      }),
      'zoomtype': _plainObject(<String, Object?>{
        'none': ZoomType.none,
        'fitP': ZoomType.fitP,
        'fitW': ZoomType.fitW,
        'fitH': ZoomType.fitH,
        'fitV': ZoomType.fitV,
        'pref': ZoomType.pref,
        'refW': ZoomType.refW,
      }),
      // Avoid to have a popup asking to update Acrobat.
      'ADBE': _plainObject(<String, Object?>{
        'Reader_Value_Asked': true,
        'Viewer_Value_Asked': true,
      }),
      ...aform.scriptingFunctions,
      // Color functions
      'ColorConvert': (List<Object?> args) =>
          color.convert(scriptingArg(args, 0), scriptingArg(args, 1)),
      'ColorEqual': (List<Object?> args) =>
          color.equal(scriptingArg(args, 0), scriptingArg(args, 1)),
    });

  // Add global constants such as IDS_GREATER_THAN or RE_NUMBER_ENTRY_DOT_SEP
  const constants = <String, Object?>{
    'IDS_GREATER_THAN': GlobalConstants.IDS_GREATER_THAN,
    'IDS_GT_AND_LT': GlobalConstants.IDS_GT_AND_LT,
    'IDS_LESS_THAN': GlobalConstants.IDS_LESS_THAN,
    'IDS_INVALID_MONTH': GlobalConstants.IDS_INVALID_MONTH,
    'IDS_INVALID_DATE': GlobalConstants.IDS_INVALID_DATE,
    'IDS_INVALID_DATE2': GlobalConstants.IDS_INVALID_DATE2,
    'IDS_INVALID_VALUE': GlobalConstants.IDS_INVALID_VALUE,
    'IDS_AM': GlobalConstants.IDS_AM,
    'IDS_PM': GlobalConstants.IDS_PM,
    'IDS_MONTH_INFO': GlobalConstants.IDS_MONTH_INFO,
    'IDS_STARTUP_CONSOLE_MSG': GlobalConstants.IDS_STARTUP_CONSOLE_MSG,
    'RE_NUMBER_ENTRY_DOT_SEP': GlobalConstants.RE_NUMBER_ENTRY_DOT_SEP,
    'RE_NUMBER_COMMIT_DOT_SEP': GlobalConstants.RE_NUMBER_COMMIT_DOT_SEP,
    'RE_NUMBER_ENTRY_COMMA_SEP': GlobalConstants.RE_NUMBER_ENTRY_COMMA_SEP,
    'RE_NUMBER_COMMIT_COMMA_SEP': GlobalConstants.RE_NUMBER_COMMIT_COMMA_SEP,
    'RE_ZIP_ENTRY': GlobalConstants.RE_ZIP_ENTRY,
    'RE_ZIP_COMMIT': GlobalConstants.RE_ZIP_COMMIT,
    'RE_ZIP4_ENTRY': GlobalConstants.RE_ZIP4_ENTRY,
    'RE_ZIP4_COMMIT': GlobalConstants.RE_ZIP4_COMMIT,
    'RE_PHONE_ENTRY': GlobalConstants.RE_PHONE_ENTRY,
    'RE_PHONE_COMMIT': GlobalConstants.RE_PHONE_COMMIT,
    'RE_SSN_ENTRY': GlobalConstants.RE_SSN_ENTRY,
    'RE_SSN_COMMIT': GlobalConstants.RE_SSN_COMMIT,
  };

  // The doc properties must live in the global scope too
  global = ScriptingGlobalScope._(
    doc,
    app.eventDispatcher,
    variables,
    constants,
  );
  doc.attachGlobalScope(global);

  return ScriptingSandbox._(
    document: document,
    app: app,
    util: util,
    color: color,
    console: console,
    aform: aform,
    global: global,
    proxyHandler: proxyHandler,
    send: send,
  );
}
