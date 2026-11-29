// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'pdf_object.dart';

/// The Acrobat `thermometer` (progress indicator) object.
class Thermometer extends PDFObject {
  Thermometer([super.data]);

  bool _cancelled = false;

  bool get cancelled => _cancelled;

  set cancelled(Object? _) {
    throw StateError('thermometer.cancelled is read-only');
  }

  /// Number of steps of the operation.
  num duration = 100;

  /// Text displayed with the thermometer.
  String text = '';

  /// Current step, between 0 and [duration].
  num value = 0;

  void begin() {
    /* TODO */
  }

  void end() {
    /* TODO */
  }
}
