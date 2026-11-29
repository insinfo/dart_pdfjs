// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import '../shared/js_compat.dart';
import 'app_utils.dart';
import 'doc.dart';
import 'field.dart';
import 'pdf_object.dart';
import 'proxy.dart';

// `String(value)`, keeping `undefined`.
String? _optString(Object? value) =>
    value == null ? null : jsValueToString(value);

/// The Acrobat `event` object passed to the actions.
class Event with ScriptableObject {
  /// Builds an event from the data sent by the host (`baseEvent`).
  Event([Map<String, Object?> data = const <String, Object?>{}])
      : change = _string(data['change']),
        changeEx = jsTruthy(data['changeEx']) ? data['changeEx'] : null,
        commitKey = _number(data['commitKey'], 0),
        fieldFull = jsTruthy(data['fieldFull']),
        keyDown = jsTruthy(data['keyDown']),
        modifier = jsTruthy(data['modifier']),
        name = _optString(data['name']),
        richChange =
            jsTruthy(data['richChange']) ? data['richChange'] : <Object?>[],
        richChangeEx =
            jsTruthy(data['richChangeEx']) ? data['richChangeEx'] : <Object?>[],
        richValue =
            jsTruthy(data['richValue']) ? data['richValue'] : <Object?>[],
        selEnd = _number(data['selEnd'], -1),
        selStart = _number(data['selStart'], -1),
        shift = jsTruthy(data['shift']),
        source = _scriptingValue(data['source']),
        target = _scriptingValue(data['target']),
        _value = jsTruthy(data['value']) ? data['value'] : '',
        willCommit = jsTruthy(data['willCommit']);

  static String _string(Object? value) =>
      jsTruthy(value) ? jsValueToString(value) : '';

  // `data.x ?? defaultValue`.
  static num _number(Object? value, num defaultValue) => switch (value) {
        null => defaultValue,
        final num n => n,
        _ => jsToNumber(value),
      };

  static ScriptingValue? _scriptingValue(Object? value) =>
      value is ScriptingValue ? value : null;

  String change;

  Object? changeEx;

  num commitKey;

  bool fieldFull;

  bool keyDown;

  bool modifier;

  String? name;

  bool rc = true;

  Object? richChange;

  Object? richChangeEx;

  Object? richValue;

  num selEnd;

  num selStart;

  bool shift;

  /// The (wrapped) object which triggered the event.
  ScriptingValue? source;

  /// The (wrapped) object targeted by the event.
  ScriptingValue? target;

  String targetName = '';

  String type = 'Field';

  Object? _value;

  bool _valueIsReadOnly = false;

  Object? get value => _value;

  set value(Object? value) {
    // Assignments to a non-writable property are silently ignored by the
    // (sloppy) scripts.
    if (!_valueIsReadOnly) {
      _value = value;
    }
  }

  bool willCommit;

  /// Makes [value] read-only (`Object.defineProperty(event, "value", ...)`
  /// in pdf.js), used for the `Blur` and `Focus` events.
  void freezeValue() {
    _valueIsReadOnly = true;
  }

  /// The proxy used to give the scripts access to the event.
  late final ScriptingProxy wrapped = ScriptingProxy(this);

  @override
  final Map<String, dynamic> expandos = <String, dynamic>{};

  @override
  ScriptingSend? get send => null;

  @override
  Object? get id => null;

  @override
  late final Map<String, ScriptingMember> scriptingMembers =
      <String, ScriptingMember>{
    'change': ScriptingMember.field(
      () => change,
      (v) => change = v == null ? 'null' : jsValueToString(v),
    ),
    'changeEx': ScriptingMember.field(() => changeEx, (v) => changeEx = v),
    'commitKey': ScriptingMember.field(
      () => commitKey,
      (v) => commitKey = jsToNumber(v),
    ),
    'fieldFull': ScriptingMember.field(
      () => fieldFull,
      (v) => fieldFull = jsTruthy(v),
    ),
    'keyDown':
        ScriptingMember.field(() => keyDown, (v) => keyDown = jsTruthy(v)),
    'modifier': ScriptingMember.field(
      () => modifier,
      (v) => modifier = jsTruthy(v),
    ),
    'name': ScriptingMember.field(() => name, (v) => name = _optString(v)),
    'rc': ScriptingMember.field(() => rc, (v) => rc = jsTruthy(v)),
    'richChange': ScriptingMember.field(
      () => richChange,
      (v) => richChange = v,
    ),
    'richChangeEx': ScriptingMember.field(
      () => richChangeEx,
      (v) => richChangeEx = v,
    ),
    'richValue': ScriptingMember.field(() => richValue, (v) => richValue = v),
    'selEnd':
        ScriptingMember.field(() => selEnd, (v) => selEnd = jsToNumber(v)),
    'selStart': ScriptingMember.field(
      () => selStart,
      (v) => selStart = jsToNumber(v),
    ),
    'shift': ScriptingMember.field(() => shift, (v) => shift = jsTruthy(v)),
    'source': ScriptingMember.field(
      () => source,
      (v) => source = _scriptingValue(v),
    ),
    'target': ScriptingMember.field(
      () => target,
      (v) => target = _scriptingValue(v),
    ),
    'targetName': ScriptingMember.field(
      () => targetName,
      (v) => targetName = v == null ? 'null' : jsValueToString(v),
    ),
    'type': ScriptingMember.field(
      () => type,
      (v) => type = v == null ? 'null' : jsValueToString(v),
    ),
    'value': ScriptingMember.field(() => value, (v) => value = v),
    'willCommit': ScriptingMember.field(
      () => willCommit,
      (v) => willCommit = jsTruthy(v),
    ),
  };
}

/// Dispatches the events coming from the host to the fields and runs the
/// associated actions (format, validate, calculate, ...).
class EventDispatcher {
  EventDispatcher(
    this._document,
    this._calculationOrder,
    this._objects,
    this._externalCall,
  ) {
    _document.obj.eventDispatcher = this;
  }

  final WrappedObject<Doc> _document;

  final List<String>? _calculationOrder;

  final Map<String, WrappedObject<Field>> _objects;

  final ScriptingExternalCall _externalCall;

  bool _isCalculating = false;

  /// The current event (`globalThis.event` in pdf.js).
  Event? event;

  /// Merges `event.change` into `event.value` according to the selection.
  Object mergeChange(Event event) {
    final value = event.value;
    if (value is List) {
      return value;
    }
    final str = value is String ? value : jsValueToString(value);
    final prefix =
        event.selStart >= 0 ? jsSubstring(str, 0, event.selStart) : '';
    final postfix = event.selEnd >= 0 && event.selEnd <= str.length
        ? jsSubstring(str, event.selEnd)
        : '';

    return '$prefix${event.change}$postfix';
  }

  void userActivation() {
    _document.obj.userActivation = true;
    _externalCall('setTimeout', <Object?>[
      userActivationCallbackId,
      userActivationMaxTimeValidity,
    ]);
  }

  /// Dispatches an event sent by the host.
  ///
  /// [baseEvent] contains at least the `id` of the target (a field id,
  /// `doc`, `page` or `app`) and the `name` of the event.
  void dispatch(Map<String, Object?> baseEvent) {
    final rawId = baseEvent['id'];
    final id = rawId is String ? rawId : jsValueToString(rawId);
    final source = _objects[id];
    if (source == null) {
      Event? event;
      if (id == 'doc' || id == 'page') {
        event = this.event = Event(baseEvent);
        event.source = event.target = _document.wrapped;
        event.name = _optString(baseEvent['name']);
      }
      if (id == 'doc') {
        final eventName = event!.name;
        if (eventName == 'Open') {
          // The user has decided to open this pdf, hence we enable
          // userActivation.
          userActivation();
          // Initialize named actions before calling formatAll to avoid any
          // errors in the case where a formatter is using one of those named
          // actions (see #15818).
          _document.obj.initActions();
          // Before running the Open event, we run the format callbacks but
          // without changing the value of the fields.
          // Acrobat does the same thing.
          formatAll();
        }
        if (!const <String?>[
          'DidPrint',
          'DidSave',
          'WillPrint',
          'WillSave',
        ].contains(eventName)) {
          userActivation();
        }
        _document.obj.dispatchDocEvent(event.name);
      } else if (id == 'page') {
        userActivation();
        _document.obj.dispatchPageEvent(
          event!.name,
          actionsFromData(baseEvent['actions']),
          jsToNumber(baseEvent['pageNumber']),
        );
      } else if (id == 'app' && baseEvent['name'] == 'ResetForm') {
        userActivation();
        final ids = baseEvent['ids'];
        if (ids is List) {
          for (final fieldId in ids) {
            final obj = _objects[
                fieldId is String ? fieldId : jsValueToString(fieldId)];
            obj?.obj.reset();
          }
        }
      }
      return;
    }

    final name = _optString(baseEvent['name']);
    final event = this.event = Event(baseEvent);
    ({
      Object? value,
      Object? changeEx,
      String change,
      num selStart,
      num selEnd,
    })? savedChange;

    userActivation();

    final sourceField = source.obj;
    if (sourceField is RadioButtonField) {
      sourceField.id = id;
      event.value = sourceField.getExportValue(event.value);
      if (name == 'Action') {
        sourceField.rawValue = event.value;
      }
    }

    switch (name) {
      case 'Keystroke':
        savedChange = (
          value: event.value,
          changeEx: event.changeEx,
          change: event.change,
          selStart: event.selStart,
          selEnd: event.selEnd,
        );
      case 'Blur':
      case 'Focus':
        event.freezeValue();
      case 'Validate':
        runValidation(source, event);
        return;
      case 'Action':
        runActions(source, source, event, name);
        runCalculate(source, event);
        return;
    }

    runActions(source, source, event, name);

    if (name != 'Keystroke') {
      return;
    }
    final saved = savedChange!;

    if (event.rc) {
      if (event.willCommit) {
        runValidation(source, event);
      } else {
        if (sourceField.isChoice) {
          sourceField.value = saved.changeEx;
          sourceField.send?.call(<String, dynamic>{
            'id': sourceField.id,
            'siblings': sourceField.siblings,
            'value': sourceField.value,
          });
          return;
        }

        final value = mergeChange(event);
        sourceField.value = value;
        num selStart, selEnd;
        if (event.selStart != saved.selStart || event.selEnd != saved.selEnd) {
          // Selection has been changed by the script so apply the changes.
          selStart = event.selStart;
          selEnd = event.selEnd;
        } else {
          selEnd = selStart = saved.selStart + event.change.length;
        }
        sourceField.send?.call(<String, dynamic>{
          'id': sourceField.id,
          'siblings': sourceField.siblings,
          'value': value,
          'selRange': <num>[selStart, selEnd],
        });
      }
    } else if (!event.willCommit) {
      sourceField.send?.call(<String, dynamic>{
        'id': sourceField.id,
        'siblings': sourceField.siblings,
        'value': saved.value,
        'selRange': <num>[saved.selStart, saved.selEnd],
      });
    } else {
      // Entry is not valid (rc == false) and it's a commit
      // so just clear the field.
      sourceField.send?.call(<String, dynamic>{
        'id': sourceField.id,
        'siblings': sourceField.siblings,
        'value': '',
        'formattedValue': null,
        'selRange': const <num>[0, 0],
      });
    }
  }

  /// Runs the format actions, if any, of all the fields.
  void formatAll() {
    final event = this.event = Event();
    for (final source in _objects.values) {
      event.value = source.obj.getValue();
      runActions(source, source, event, 'Format');
    }
  }

  void runValidation(WrappedObject<Field> source, Event event) {
    final didValidateRun = runActions(source, source, event, 'Validate');
    if (event.rc) {
      source.obj.value = event.value;

      runCalculate(source, event);

      final savedValue = event.value = source.obj.getValue();
      String? formattedValue;

      if (runActions(source, source, event, 'Format')) {
        formattedValue = _formatted(event.value);
      }

      source.obj.send?.call(<String, dynamic>{
        'id': source.obj.id,
        'siblings': source.obj.siblings,
        'value': savedValue,
        'formattedValue': formattedValue,
      });
      event.value = savedValue;
    } else if (didValidateRun) {
      // The value is not valid.
      source.obj.send?.call(<String, dynamic>{
        'id': source.obj.id,
        'siblings': source.obj.siblings,
        'value': '',
        'formattedValue': null,
        'selRange': const <num>[0, 0],
        'focus': true, // Stay in the field.
      });
    }
  }

  // `event.value?.toString?.()`.
  static String? _formatted(Object? value) =>
      value == null ? null : jsValueToString(value);

  bool runActions(
    WrappedObject<Field>? source,
    WrappedObject<Field> target,
    Event event,
    String? eventName,
  ) {
    event.source = source?.wrapped;
    event.target = target.wrapped;
    event.name = eventName;
    event.targetName = target.obj.name ?? 'undefined';
    event.rc = true;

    return target.obj.runActions(event);
  }

  void calculateNow() {
    // This function can be called by a JS script (doc.calculateNow()).
    // If !this._calculationOrder then there is nothing to calculate.
    // _isCalculating is here to prevent infinite recursion with calculateNow.
    // If !this._document.obj.calculate then the script doesn't want to have
    // a calculate.

    final calculationOrder = _calculationOrder;
    if (calculationOrder == null ||
        _isCalculating ||
        !_document.obj.calculate) {
      return;
    }
    _isCalculating = true;
    final first = calculationOrder.isEmpty ? null : calculationOrder[0];
    final source = _objects[first];
    final event = this.event = Event();

    runCalculate(source, event);

    _isCalculating = false;
  }

  void runCalculate(WrappedObject<Field>? source, Event event) {
    // _document.obj.calculate is equivalent to doc.calculate and can be
    // changed by a script to allow a future calculate or not.
    // This function is either called by calculateNow or when an action
    // is triggered (in this case we cannot be currently calculating).
    // So there are no need to check for _isCalculating because it has
    // been already done in calculateNow.
    final calculationOrder = _calculationOrder;
    if (calculationOrder == null || !_document.obj.calculate) {
      return;
    }

    for (final targetId in calculationOrder) {
      final target = _objects[targetId];
      if (target == null) {
        continue;
      }

      if (!_document.obj.calculate) {
        // An action could have changed calculate value.
        break;
      }

      event.value = null;
      var savedValue = target.obj.getValue();
      runActions(source, target, event, 'Calculate');

      if (!event.rc) {
        continue;
      }

      if (event.value != null) {
        // A new value has been calculated so set it.
        target.obj.value = event.value;
      } else {
        event.value = target.obj.getValue();
      }

      runActions(target, target, event, 'Validate');
      if (!event.rc) {
        if (target.obj.getValue() != savedValue) {
          target.wrapped.setProperty('value', savedValue);
        }
        continue;
      }

      if (event.value == null) {
        event.value = target.obj.getValue();
      }

      savedValue = target.obj.getValue();
      String? formattedValue;
      if (runActions(target, target, event, 'Format')) {
        formattedValue = _formatted(event.value);
      }

      target.obj.send?.call(<String, dynamic>{
        'id': target.obj.id,
        'siblings': target.obj.siblings,
        'value': savedValue,
        'formattedValue': formattedValue,
      });
    }
  }
}
