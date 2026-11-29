// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:convert';

import 'pdf_object.dart';

/// The Acrobat `console` object, forwarding output to the host.
class Console extends PDFObject {
  Console([super.data]);

  void clear() {
    send?.call(<String, dynamic>{'id': 'clear'});
  }

  void hide() {
    /* Not implemented */
  }

  void println(Object? msg) {
    final String text;
    if (msg is String) {
      text = msg;
    } else {
      String encoded;
      try {
        encoded = jsonEncode(msg);
      } catch (_) {
        final fallback = msg.toString();
        encoded = fallback.isEmpty ? '[Unserializable object]' : fallback;
      }
      text = encoded;
    }
    send?.call(<String, dynamic>{
      'command': 'println',
      'value': 'PDF.js Console:: $text',
    });
  }

  void show() {
    /* Not implemented */
  }
}
