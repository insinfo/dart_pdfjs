// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'constants.dart';
import 'pdf_object.dart';

/// The Acrobat `app.fs` (full screen) object.
///
/// As in pdf.js, the properties are readable but writes are ignored, except
/// for [transitions] which is read-only.
class FullScreen extends PDFObject {
  FullScreen([super.data]);

  static const List<String> _transitions = [
    'Replace',
    'WipeRight',
    'WipeLeft',
    'WipeDown',
    'WipeUp',
    'SplitHorizontalIn',
    'SplitHorizontalOut',
    'SplitVerticalIn',
    'SplitVerticalOut',
    'BlindsHorizontal',
    'BlindsVertical',
    'BoxIn',
    'BoxOut',
    'GlitterRight',
    'GlitterDown',
    'GlitterRightDown',
    'Dissolve',
    'Random',
  ];

  final List<Object?> _backgroundColor = <Object?>[];

  List<Object?> get backgroundColor => _backgroundColor;

  set backgroundColor(Object? _) {
    /* TODO or not */
  }

  bool get clickAdvances => true;

  set clickAdvances(Object? _) {
    /* TODO or not */
  }

  int get cursor => Cursor.hidden;

  set cursor(Object? _) {
    /* TODO or not */
  }

  String get defaultTransition => '';

  set defaultTransition(Object? _) {
    /* TODO or not */
  }

  bool get escapeExits => true;

  set escapeExits(Object? _) {
    /* TODO or not */
  }

  bool get isFullScreen => true;

  set isFullScreen(Object? _) {
    /* TODO or not */
  }

  bool get loop => false;

  set loop(Object? _) {
    /* TODO or not */
  }

  int get timeDelay => 3600;

  set timeDelay(Object? _) {
    /* TODO or not */
  }

  /// Transition names found in the Acrobat JavaScript reference:
  /// https://www.adobe.com/content/dam/acom/en/devnet/acrobat/pdfs/5186AcroJS.pdf#page=198
  List<String> get transitions => List.of(_transitions);

  set transitions(Object? _) {
    throw StateError('fullscreen.transitions is read-only');
  }

  bool get usePageTiming => false;

  set usePageTiming(Object? _) {
    /* TODO or not */
  }

  bool get useTimer => false;

  set useTimer(Object? _) {
    /* TODO or not */
  }
}
