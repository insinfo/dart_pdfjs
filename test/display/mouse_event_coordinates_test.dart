@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:dart_pdfjs/src/display/mouse_event_coordinates.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

@JS('PointerEvent')
extension type _PointerEventCtor._(JSObject _) implements JSObject {
  external factory _PointerEventCtor(String type, JSObject init);
}

@JS()
@anonymous
extension type _Init._(JSObject _) implements JSObject {
  external factory _Init({
    double clientX,
    double clientY,
    double screenX,
    double screenY,
  });
}

void main() {
  test('reads fractional pointer coordinates (HiDPI, trackpads)', () {
    final event = _PointerEventCtor(
      'pointerdown',
      _Init(clientX: 10.5, clientY: 20.25, screenX: 30.75, screenY: 40.125),
    ) as web.MouseEvent;
    expect(event.exactClientX, 10.5);
    expect(event.exactClientY, 20.25);
    expect(event.exactScreenX, 30.75);
    expect(event.exactScreenY, 40.125);
    // The `int` getters of package:web 1.1.1 can't represent them.
    expect(() => event.clientX, throwsA(anything));
  });

  test('keeps integral coordinates', () {
    final event = _PointerEventCtor(
      'pointerdown',
      _Init(clientX: 3, clientY: 4, screenX: 5, screenY: 6),
    ) as web.MouseEvent;
    expect(event.exactClientX, 3);
    expect(event.exactScreenY, 6);
  });
}
