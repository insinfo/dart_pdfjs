// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import '../shared/js_compat.dart';
import 'app_utils.dart' as app_utils;
import 'color.dart';
import 'doc.dart';
import 'event.dart';
import 'field.dart';
import 'fullscreen.dart';
import 'pdf_object.dart';
import 'proxy.dart';
import 'thermometer.dart';

/// The opaque object returned by [App.setTimeOut] and [App.setInterval].
///
/// As in pdf.js, the timer is cleared when this object is garbage collected:
/// it must be kept by the script.
final class ScriptingTimeout {
  ScriptingTimeout._();
}

typedef _TimeoutId = ({int callbackId, bool interval});

/// The member table of `app.fs`.
Map<String, ScriptingMember> fullScreenScriptingMembers(FullScreen fs) =>
    <String, ScriptingMember>{
      'backgroundColor': ScriptingMember.accessor(
        () => fs.backgroundColor,
        (v) => fs.backgroundColor = v,
      ),
      'clickAdvances': ScriptingMember.accessor(
        () => fs.clickAdvances,
        (v) => fs.clickAdvances = v,
      ),
      'cursor': ScriptingMember.accessor(() => fs.cursor, (v) => fs.cursor = v),
      'defaultTransition': ScriptingMember.accessor(
        () => fs.defaultTransition,
        (v) => fs.defaultTransition = v,
      ),
      'escapeExits': ScriptingMember.accessor(
        () => fs.escapeExits,
        (v) => fs.escapeExits = v,
      ),
      'isFullScreen': ScriptingMember.accessor(
        () => fs.isFullScreen,
        (v) => fs.isFullScreen = v,
      ),
      'loop': ScriptingMember.accessor(() => fs.loop, (v) => fs.loop = v),
      'timeDelay': ScriptingMember.accessor(
        () => fs.timeDelay,
        (v) => fs.timeDelay = v,
      ),
      'transitions': ScriptingMember.accessor(
        () => fs.transitions,
        (v) => fs.transitions = v,
      ),
      'usePageTiming': ScriptingMember.accessor(
        () => fs.usePageTiming,
        (v) => fs.usePageTiming = v,
      ),
      'useTimer': ScriptingMember.accessor(
        () => fs.useTimer,
        (v) => fs.useTimer = v,
      ),
    };

/// The member table of `app.thermometer`.
Map<String, ScriptingMember> thermometerScriptingMembers(
  Thermometer thermometer,
) =>
    <String, ScriptingMember>{
      'cancelled': ScriptingMember.accessor(
        () => thermometer.cancelled,
        (v) => thermometer.cancelled = v,
      ),
      'duration': ScriptingMember.accessor(
        () => thermometer.duration,
        (v) => thermometer.duration = jsToNumber(v),
      ),
      'text': ScriptingMember.accessor(
        () => thermometer.text,
        (v) => thermometer.text = v == null ? 'null' : jsValueToString(v),
      ),
      'value': ScriptingMember.accessor(
        () => thermometer.value,
        (v) => thermometer.value = jsToNumber(v),
      ),
      'begin': ScriptingMember.action(thermometer.begin),
      'end': ScriptingMember.action(thermometer.end),
    };

/// The Acrobat `app` object.
///
/// [data] contains the `appInfo` sent by the host (`language`, `platform`)
/// and the sandbox objects: `send`, `globalEval`, `externalCall` (a
/// [ScriptingExternalCall]), `_document` (the [WrappedObject] of the [Doc]),
/// `calculationOrder` (the ids of the fields to calculate) and
/// `proxyHandler`.
class App extends PDFObject with ScriptableObject {
  App(Map<String, Object?> data)
      : _language = _getLanguage(data['language']),
        _platform = _getPlatform(data['platform']),
        _document = data['_document']! as WrappedObject<Doc>,
        _proxyHandler = data['proxyHandler'] is ProxyHandler
            ? data['proxyHandler']! as ProxyHandler
            : ProxyHandler.standard,
        _globalEval = data['globalEval'] is ScriptingGlobalEval
            ? data['globalEval']! as ScriptingGlobalEval
            : null,
        _externalCall = data['externalCall'] is ScriptingExternalCall
            ? data['externalCall']! as ScriptingExternalCall
            : _noExternalCall,
        super(data) {
    final calculationOrder = data['calculationOrder'];
    eventDispatcher = EventDispatcher(
      _document,
      calculationOrder is List
          ? <String>[
              for (final id in calculationOrder)
                id is String ? id : jsValueToString(id),
            ]
          : null,
      objects,
      _externalCall,
    );
  }

  static Object? _noExternalCall(String name, List<Object?> args) => null;

  Map<String, Map<String, int>>? _constants;
  Object? _focusRect = true;
  ScriptingProxy? _fs;
  final String _language;
  Object? _openInPlace = false;
  final String _platform;
  Object? _runtimeHighlight = false;
  List<Object?> _runtimeHighlightColor = <Object?>['T'];
  ScriptingProxy? _thermometer;
  Object? _toolbar = false;

  final WrappedObject<Doc> _document;
  final ProxyHandler _proxyHandler;

  /// The fields of the document, by widget id (`_objects`).
  final Map<String, WrappedObject<Field>> objects =
      <String, WrappedObject<Field>>{};

  /// `_eventDispatcher`.
  late final EventDispatcher eventDispatcher;

  final Expando<_TimeoutId> _timeoutIds = Expando<_TimeoutId>();
  // About setTimeOut/setInterval return values (specs):
  //   The return value of this method must be held in a
  //   JavaScript variable.
  //   Otherwise, the timeout object is subject to garbage-collection,
  //   which would cause the clock to stop.
  late final Finalizer<_TimeoutId> _timeoutIdsRegistry =
      Finalizer<_TimeoutId>(_cleanTimeout);

  final Map<int, String> _timeoutCallbackIds = <int, String>{};
  int _timeoutCallbackId = app_utils.userActivationCallbackId + 1;
  final ScriptingGlobalEval? _globalEval;
  final ScriptingExternalCall _externalCall;

  void _send(Map<String, dynamic> data) {
    send?.call(data);
  }

  /// Dispatches an event coming from the host (`_dispatchEvent`).
  void dispatchEvent(Map<String, Object?> pdfEvent) {
    eventDispatcher.dispatch(pdfEvent);
  }

  int _registerTimeoutCallback(String cExpr) {
    final id = _timeoutCallbackId++;
    _timeoutCallbackIds[id] = cExpr;
    return id;
  }

  void _unregisterTimeoutCallback(int id) {
    _timeoutCallbackIds.remove(id);
  }

  /// Runs the callback of a timer which fired on the host side
  /// (`_evalCallback`).
  void evalCallback(int callbackId, bool interval) {
    final documentObj = _document.obj;
    if (callbackId == app_utils.userActivationCallbackId) {
      // Special callback id for userActivation stuff.
      documentObj.userActivation = false;
      return;
    }
    final expr = _timeoutCallbackIds[callbackId];
    if (!interval) {
      _unregisterTimeoutCallback(callbackId);
    }

    if (expr != null) {
      final saveUserActivation = documentObj.userActivation;
      // A setTimeout/setInterval callback is executed so it can't be a user
      // choice.
      documentObj.userActivation = false;
      final globalEval = _globalEval;
      if (globalEval == null) {
        throw UnsupportedError('No script evaluator');
      }
      globalEval(expr);
      documentObj.userActivation = saveUserActivation;
    }
  }

  ScriptingTimeout _registerTimeout(int callbackId, bool interval) {
    final timeout = ScriptingTimeout._();
    final id = (callbackId: callbackId, interval: interval);
    _timeoutIds[timeout] = id;
    _timeoutIdsRegistry.attach(timeout, id, detach: timeout);
    return timeout;
  }

  void _unregisterTimeout(Object? timeout) {
    if (timeout is! ScriptingTimeout) {
      return;
    }
    _timeoutIdsRegistry.detach(timeout);

    final data = _timeoutIds[timeout];
    if (data == null) {
      return;
    }

    _timeoutIds[timeout] = null;
    _cleanTimeout(data);
  }

  void _cleanTimeout(_TimeoutId id) {
    _unregisterTimeoutCallback(id.callbackId);

    if (id.interval) {
      _externalCall('clearInterval', <Object?>[id.callbackId]);
    } else {
      _externalCall('clearTimeout', <Object?>[id.callbackId]);
    }
  }

  static String _getPlatform(Object? platform) {
    if (platform is String) {
      final lower = platform.toLowerCase();
      if (lower.contains('win')) {
        return 'WIN';
      } else if (lower.contains('mac')) {
        return 'MAC';
      }
    }
    return 'UNIX';
  }

  static String _getLanguage(Object? language) {
    final parts = (language is String ? language : '')
        .toLowerCase()
        .split(RegExp('[-_]'));
    final main = parts[0];
    final sub = parts.length > 1 ? parts[1] : null;
    switch (main) {
      case 'zh':
        return sub == 'cn' || sub == 'sg' ? 'CHS' : 'CHT';
      case 'da':
        return 'DAN';
      case 'de':
        return 'DEU';
      case 'es':
        return 'ESP';
      case 'fr':
        return 'FRA';
      case 'it':
        return 'ITA';
      case 'ko':
        return 'KOR';
      case 'ja':
        return 'JPN';
      case 'nl':
        return 'NLD';
      case 'no':
        return 'NOR';
      case 'pt':
        return sub == 'br' ? 'PTB' : 'ENU';
      case 'fi':
        return 'SUO';
      // Kept as in pdf.js: never matches since the language is lowercased.
      case 'SV':
        return 'SVE';
      default:
        return 'ENU';
    }
  }

  List<ScriptingProxy> get activeDocs => <ScriptingProxy>[_document.wrapped];

  set activeDocs(Object? _) => throw StateError('app.activeDocs is read-only');

  bool get calculate => _document.obj.calculate;

  set calculate(Object? calculate) => _document.obj.calculate = calculate;

  Map<String, Map<String, int>> get constants =>
      _constants ??= const <String, Map<String, int>>{
        'align': <String, int>{
          'left': 0,
          'center': 1,
          'right': 2,
          'top': 3,
          'bottom': 4,
        },
      };

  set constants(Object? _) => throw StateError('app.constants is read-only');

  Object? get focusRect => _focusRect;

  set focusRect(Object? val) {
    /* TODO or not */
    _focusRect = val;
  }

  double get formsVersion => app_utils.formsVersion;

  set formsVersion(Object? _) =>
      throw StateError('app.formsVersion is read-only');

  List<Object?> get fromPDFConverters => <Object?>[];

  set fromPDFConverters(Object? _) =>
      throw StateError('app.fromPDFConverters is read-only');

  ScriptingProxy get fs => _fs ??= _wrap(
        FullScreen(<String, dynamic>{'send': send}),
        fullScreenScriptingMembers,
      );

  set fs(Object? _) => throw StateError('app.fs is read-only');

  String get language => _language;

  set language(Object? _) => throw StateError('app.language is read-only');

  Object? get media => null;

  set media(Object? _) => throw StateError('app.media is read-only');

  List<Object?> get monitors => <Object?>[];

  set monitors(Object? _) => throw StateError('app.monitors is read-only');

  int get numPlugins => 0;

  set numPlugins(Object? _) => throw StateError('app.numPlugins is read-only');

  Object? get openInPlace => _openInPlace;

  set openInPlace(Object? val) {
    _openInPlace = val;
    /* TODO */
  }

  String get platform => _platform;

  set platform(Object? _) => throw StateError('app.platform is read-only');

  List<Object?> get plugins => <Object?>[];

  set plugins(Object? _) => throw StateError('app.plugins is read-only');

  List<Object?> get printColorProfiles => <Object?>[];

  set printColorProfiles(Object? _) =>
      throw StateError('app.printColorProfiles is read-only');

  List<Object?> get printerNames => <Object?>[];

  set printerNames(Object? _) =>
      throw StateError('app.printerNames is read-only');

  Object? get runtimeHighlight => _runtimeHighlight;

  set runtimeHighlight(Object? val) {
    _runtimeHighlight = val;
    /* TODO */
  }

  List<Object?> get runtimeHighlightColor => _runtimeHighlightColor;

  set runtimeHighlightColor(Object? val) {
    if (Color.isValidColor(val)) {
      _runtimeHighlightColor = val! as List<Object?>;
      /* TODO */
    }
  }

  ScriptingProxy get thermometer => _thermometer ??= _wrap(
        Thermometer(<String, dynamic>{'send': send}),
        thermometerScriptingMembers,
      );

  ScriptingProxy _wrap<T extends PDFObject>(
    T object,
    Map<String, ScriptingMember> Function(T object) members,
  ) =>
      ScriptingProxy(ScriptableAdapter(object, members(object)), _proxyHandler);

  set thermometer(Object? _) =>
      throw StateError('app.thermometer is read-only');

  Object? get toolbar => _toolbar;

  set toolbar(Object? val) {
    _toolbar = val;
    /* TODO */
  }

  Object? get toolbarHorizontal => toolbar;

  set toolbarHorizontal(Object? value) {
    /* has been deprecated and it's now equivalent to toolbar */
    toolbar = value;
  }

  Object? get toolbarVertical => toolbar;

  set toolbarVertical(Object? value) {
    /* has been deprecated and it's now equivalent to toolbar */
    toolbar = value;
  }

  String get viewerType => app_utils.viewerType;

  set viewerType(Object? _) => throw StateError('app.viewerType is read-only');

  String get viewerVariation => app_utils.viewerVariation;

  set viewerVariation(Object? _) =>
      throw StateError('app.viewerVariation is read-only');

  double get viewerVersion => app_utils.viewerVersion;

  set viewerVersion(Object? _) =>
      throw StateError('app.viewerVersion is read-only');

  /// Displays [cMsg] (or `cMsg.cMsg`) through the host; returns 1 for an
  /// alert, 4 (yes) or 3 (no) for a confirmation and 0 when nothing is
  /// displayed (no user activation or empty message).
  int alert([
    Object? cMsg,
    Object? nIcon = 0,
    Object? nType = 0,
    Object? cTitle = 'PDF.js',
    Object? oDoc,
    Object? oCheckbox,
  ]) {
    if (!_document.obj.userActivation) {
      return 0;
    }
    _document.obj.userActivation = false;

    if (jsTruthy(cMsg) && jsIsObject(cMsg)) {
      nType = jsGetProperty(cMsg, 'nType');
      cMsg = jsGetProperty(cMsg, 'cMsg');
    }
    final msg = jsTruthy(cMsg) ? jsValueToString(cMsg) : '';
    if (msg.isEmpty) {
      return 0;
    }
    final type =
        nType is! num || nType.isNaN || nType < 0 || nType > 3 ? 0 : nType;
    if (type >= 2) {
      return jsTruthy(_externalCall('confirm', <Object?>[msg])) ? 4 : 3;
    }

    _externalCall('alert', <Object?>[msg]);
    return 1;
  }

  void clearInterval(Object? oInterval) {
    _unregisterTimeout(oInterval);
  }

  void clearTimeOut(Object? oTime) {
    _unregisterTimeout(oTime);
  }

  void execMenuItem(Object? item) {
    if (!_document.obj.userActivation) {
      return;
    }
    _document.obj.userActivation = false;

    switch (item) {
      case 'SaveAs':
        if (_document.obj.disableSaving) {
          return;
        }
        _send(<String, dynamic>{'command': item});
      case 'FirstPage':
      case 'LastPage':
      case 'NextPage':
      case 'PrevPage':
      case 'ZoomViewIn':
      case 'ZoomViewOut':
        _send(<String, dynamic>{'command': item});
      case 'FitPage':
        _send(<String, dynamic>{'command': 'zoom', 'value': 'page-fit'});
      case 'Print':
        if (_document.obj.disablePrinting) {
          return;
        }
        _send(<String, dynamic>{'command': 'print'});
    }
  }

  Object? response([
    Object? cQuestion,
    Object? cTitle = '',
    Object? cDefault = '',
    Object? bPassword = '',
    Object? cLabel = '',
  ]) {
    if (!_document.obj.userActivation) {
      return null;
    }
    _document.obj.userActivation = false;

    if (jsTruthy(cQuestion) && jsIsObject(cQuestion)) {
      cDefault = jsGetProperty(cQuestion, 'cDefault');
      cQuestion = jsGetProperty(cQuestion, 'cQuestion');
    }
    final question = jsTruthy(cQuestion) ? jsValueToString(cQuestion) : '';
    final defaultValue = jsTruthy(cDefault) ? jsValueToString(cDefault) : '';
    return _externalCall('prompt', <Object?>[question, defaultValue]);
  }

  ScriptingTimeout setInterval(Object? cExpr, [Object? nMilliseconds = 0]) {
    if (jsTruthy(cExpr) && jsIsObject(cExpr)) {
      final ms = jsGetProperty(cExpr, 'nMilliseconds');
      nMilliseconds = jsTruthy(ms) ? ms : 0;
      cExpr = jsGetProperty(cExpr, 'cExpr');
    }

    if (cExpr is! String) {
      throw ArgumentError('First argument of app.setInterval must be a string');
    }
    if (nMilliseconds is! num) {
      throw ArgumentError(
        'Second argument of app.setInterval must be a number',
      );
    }
    final callbackId = _registerTimeoutCallback(cExpr);
    _externalCall('setInterval', <Object?>[callbackId, nMilliseconds]);
    return _registerTimeout(callbackId, true);
  }

  ScriptingTimeout setTimeOut(Object? cExpr, [Object? nMilliseconds = 0]) {
    if (jsTruthy(cExpr) && jsIsObject(cExpr)) {
      final ms = jsGetProperty(cExpr, 'nMilliseconds');
      nMilliseconds = jsTruthy(ms) ? ms : 0;
      cExpr = jsGetProperty(cExpr, 'cExpr');
    }

    if (cExpr is! String) {
      throw ArgumentError('First argument of app.setTimeOut must be a string');
    }
    if (nMilliseconds is! num) {
      throw ArgumentError('Second argument of app.setTimeOut must be a number');
    }
    final callbackId = _registerTimeoutCallback(cExpr);
    _externalCall('setTimeout', <Object?>[callbackId, nMilliseconds]);
    return _registerTimeout(callbackId, false);
  }

  void addMenuItem() {
    /* Not implemented */
  }

  void addSubMenu() {
    /* Not implemented */
  }

  void addToolButton() {
    /* Not implemented */
  }

  void beep() {
    /* Not implemented */
  }

  void beginPriv() {
    /* Not implemented */
  }

  void browseForDoc() {
    /* Not implemented */
  }

  void endPriv() {
    /* Not implemented */
  }

  void execDialog() {
    /* Not implemented */
  }

  void getNthPlugInName() {
    /* Not implemented */
  }

  void getPath() {
    /* Not implemented */
  }

  void goBack() {
    /* TODO */
  }

  void goForward() {
    /* TODO */
  }

  void hideMenuItem() {
    /* Not implemented */
  }

  void hideToolbarButton() {
    /* Not implemented */
  }

  void launchURL() {
    /* Unsafe */
  }

  void listMenuItems() {
    /* Not implemented */
  }

  void listToolbarButtons() {
    /* Not implemented */
  }

  void loadPolicyFile() {
    /* Not implemented */
  }

  void mailGetAddrs() {
    /* Not implemented */
  }

  void mailMsg() {
    /* TODO or not ? */
  }

  void newDoc() {
    /* Not implemented */
  }

  void newCollection() {
    /* Not implemented */
  }

  void newFDF() {
    /* Not implemented */
  }

  void openDoc() {
    /* Not implemented */
  }

  void openFDF() {
    /* Not implemented */
  }

  void popUpMenu() {
    /* Not implemented */
  }

  void popUpMenuEx() {
    /* Not implemented */
  }

  void removeToolButton() {
    /* Not implemented */
  }

  void trustedFunction() {
    /* Not implemented */
  }

  void trustPropagatorFunction() {
    /* Not implemented */
  }

  @override
  late final Map<String, ScriptingMember> scriptingMembers =
      _buildScriptingMembers();

  Map<String, ScriptingMember> _buildScriptingMembers() {
    ScriptingMember accessor(
      Object? Function() getter,
      void Function(Object? value) setter,
    ) =>
        ScriptingMember.accessor(getter, setter);
    Object? arg(List<Object?> args, int i) => scriptingArg(args, i);

    return <String, ScriptingMember>{
      'activeDocs': accessor(() => activeDocs, (v) => activeDocs = v),
      'calculate': accessor(() => calculate, (v) => calculate = v),
      'constants': accessor(() => constants, (v) => constants = v),
      'focusRect': accessor(() => focusRect, (v) => focusRect = v),
      'formsVersion': accessor(() => formsVersion, (v) => formsVersion = v),
      'fromPDFConverters':
          accessor(() => fromPDFConverters, (v) => fromPDFConverters = v),
      'fs': accessor(() => fs, (v) => fs = v),
      'language': accessor(() => language, (v) => language = v),
      'media': accessor(() => media, (v) => media = v),
      'monitors': accessor(() => monitors, (v) => monitors = v),
      'numPlugins': accessor(() => numPlugins, (v) => numPlugins = v),
      'openInPlace': accessor(() => openInPlace, (v) => openInPlace = v),
      'platform': accessor(() => platform, (v) => platform = v),
      'plugins': accessor(() => plugins, (v) => plugins = v),
      'printColorProfiles':
          accessor(() => printColorProfiles, (v) => printColorProfiles = v),
      'printerNames': accessor(() => printerNames, (v) => printerNames = v),
      'runtimeHighlight':
          accessor(() => runtimeHighlight, (v) => runtimeHighlight = v),
      'runtimeHighlightColor': accessor(
        () => runtimeHighlightColor,
        (v) => runtimeHighlightColor = v,
      ),
      'thermometer': accessor(() => thermometer, (v) => thermometer = v),
      'toolbar': accessor(() => toolbar, (v) => toolbar = v),
      'toolbarHorizontal':
          accessor(() => toolbarHorizontal, (v) => toolbarHorizontal = v),
      'toolbarVertical':
          accessor(() => toolbarVertical, (v) => toolbarVertical = v),
      'viewerType': accessor(() => viewerType, (v) => viewerType = v),
      'viewerVariation':
          accessor(() => viewerVariation, (v) => viewerVariation = v),
      'viewerVersion': accessor(() => viewerVersion, (v) => viewerVersion = v),
      'alert': ScriptingMember.method(
        (args) => alert(
          arg(args, 0),
          arg(args, 1) ?? 0,
          arg(args, 2) ?? 0,
          arg(args, 3) ?? 'PDF.js',
          arg(args, 4),
          arg(args, 5),
        ),
      ),
      'clearInterval': ScriptingMember.method((args) {
        clearInterval(arg(args, 0));
        return null;
      }),
      'clearTimeOut': ScriptingMember.method((args) {
        clearTimeOut(arg(args, 0));
        return null;
      }),
      'execMenuItem': ScriptingMember.method((args) {
        execMenuItem(arg(args, 0));
        return null;
      }),
      'response': ScriptingMember.method(
        (args) => response(
          arg(args, 0),
          arg(args, 1) ?? '',
          arg(args, 2) ?? '',
          arg(args, 3) ?? '',
          arg(args, 4) ?? '',
        ),
      ),
      'setInterval': ScriptingMember.method(
        (args) => setInterval(arg(args, 0), arg(args, 1) ?? 0),
      ),
      'setTimeOut': ScriptingMember.method(
        (args) => setTimeOut(arg(args, 0), arg(args, 1) ?? 0),
      ),
      'addMenuItem': ScriptingMember.action(addMenuItem),
      'addSubMenu': ScriptingMember.action(addSubMenu),
      'addToolButton': ScriptingMember.action(addToolButton),
      'beep': ScriptingMember.action(beep),
      'beginPriv': ScriptingMember.action(beginPriv),
      'browseForDoc': ScriptingMember.action(browseForDoc),
      'endPriv': ScriptingMember.action(endPriv),
      'execDialog': ScriptingMember.action(execDialog),
      'getNthPlugInName': ScriptingMember.action(getNthPlugInName),
      'getPath': ScriptingMember.action(getPath),
      'goBack': ScriptingMember.action(goBack),
      'goForward': ScriptingMember.action(goForward),
      'hideMenuItem': ScriptingMember.action(hideMenuItem),
      'hideToolbarButton': ScriptingMember.action(hideToolbarButton),
      'launchURL': ScriptingMember.action(launchURL),
      'listMenuItems': ScriptingMember.action(listMenuItems),
      'listToolbarButtons': ScriptingMember.action(listToolbarButtons),
      'loadPolicyFile': ScriptingMember.action(loadPolicyFile),
      'mailGetAddrs': ScriptingMember.action(mailGetAddrs),
      'mailMsg': ScriptingMember.action(mailMsg),
      'newDoc': ScriptingMember.action(newDoc),
      'newCollection': ScriptingMember.action(newCollection),
      'newFDF': ScriptingMember.action(newFDF),
      'openDoc': ScriptingMember.action(openDoc),
      'openFDF': ScriptingMember.action(openFDF),
      'popUpMenu': ScriptingMember.action(popUpMenu),
      'popUpMenuEx': ScriptingMember.action(popUpMenuEx),
      'removeToolButton': ScriptingMember.action(removeToolButton),
      'trustedFunction': ScriptingMember.action(trustedFunction),
      'trustPropagatorFunction':
          ScriptingMember.action(trustPropagatorFunction),
    };
  }
}
