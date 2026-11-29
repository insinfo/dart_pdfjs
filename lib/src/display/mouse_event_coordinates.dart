// Copyright 2026. Apache License 2.0.

/// Fractional coordinates of mouse and pointer events.
///
/// `package:web` 1.1.1 declares `MouseEvent.clientX/clientY/screenX/screenY`
/// as `int` (the old `long` IDL), but browsers implement the current CSSOM
/// View spec where they are `double`: Chrome reports fractional values for
/// pointer and click events on HiDPI screens and trackpads, and the implicit
/// `int` cast of those getters throws in dart2js. pdf.js reads them as plain
/// JavaScript numbers; these accessors do the same.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

extension MouseEventCoordinates on web.MouseEvent {
  double _coordinate(String name) {
    final value = (this as JSObject).getProperty<JSAny?>(name.toJS);
    return value.isA<JSNumber>() ? (value! as JSNumber).toDartDouble : 0;
  }

  /// `event.clientX` as a JavaScript number.
  double get exactClientX => _coordinate('clientX');

  /// `event.clientY` as a JavaScript number.
  double get exactClientY => _coordinate('clientY');

  /// `event.screenX` as a JavaScript number.
  double get exactScreenX => _coordinate('screenX');

  /// `event.screenY` as a JavaScript number.
  double get exactScreenY => _coordinate('screenY');
}
