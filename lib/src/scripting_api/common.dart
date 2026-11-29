// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Kind of value formatted by a field's `Format` action.
abstract final class FieldType {
  static const int none = 0;
  static const int number = 1;
  static const int percent = 2;
  static const int date = 3;
  static const int time = 4;
}

/// Builds the action map of a field (`event name -> list of scripts`).
Map<String, List<String>> createActionsMap(
  Map<String, List<String>>? actions,
) =>
    actions == null ? <String, List<String>>{} : Map.of(actions);

/// Infers the [FieldType] from the first `Format` script of [actions].
int getFieldType(Map<String, List<String>> actions) {
  final formats = actions['Format'];
  if (formats == null || formats.isEmpty) {
    return FieldType.none;
  }

  final format = formats[0].trim();
  if (format.startsWith('AFNumber_')) {
    return FieldType.number;
  }
  if (format.startsWith('AFPercent_')) {
    return FieldType.percent;
  }
  if (format.startsWith('AFDate_')) {
    return FieldType.date;
  }
  if (format.startsWith('AFTime_')) {
    return FieldType.time;
  }
  return FieldType.none;
}
