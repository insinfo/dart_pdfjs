// Copyright 2026. Apache License 2.0.

/// Browser implementations of the DOM parts of `display_utils.dart`.
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

double devicePixelRatio() {
  final ratio = web.window.devicePixelRatio;
  return ratio > 0 ? ratio.toDouble() : 1;
}

num? screenAvailableArea() {
  final screen = web.window.screen;
  return screen.availWidth * screen.availHeight;
}

bool? _cssRoundSupported;

bool isCSSRoundSupported() =>
    _cssRoundSupported ??= web.CSS.supports('width: round(1.5px, 1px)');

void applyLayerDimensions(
  Object div,
  String width,
  String height,
  String? mainRotation,
) {
  final element = div as web.HTMLElement;
  element.style
    ..width = width
    ..height = height;
  if (mainRotation != null) {
    element.setAttribute('data-main-rotation', mainRotation);
  }
}

void stopDomEvent(Object event) {
  (event as web.Event)
    ..preventDefault()
    ..stopPropagation();
}

List<double>? canvasTransform(Object ctx) {
  if (!(ctx as JSObject).isA<web.CanvasRenderingContext2D>()) {
    return null;
  }
  final m = (ctx as web.CanvasRenderingContext2D).getTransform();
  return [m.a, m.b, m.c, m.d, m.e, m.f];
}

bool hasGlobal(String name) => globalContext.has(name);

String navigatorPlatform() => web.window.navigator.platform;

String navigatorUserAgent() => web.window.navigator.userAgent;

String? commentForegroundColorCss() {
  final element = web.document.createElement('span') as web.HTMLSpanElement;
  element.classList
    ..add('comment')
    ..add('sidebar');
  final style = element.style;
  style
    ..width = '0'
    ..height = '0'
    ..display = 'none'
    ..color = 'var(--comment-fg-color)';
  web.document.body?.append(element);
  final color = web.window.getComputedStyle(element).color;
  element.remove();
  return color;
}
