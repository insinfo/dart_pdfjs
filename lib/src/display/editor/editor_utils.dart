// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Browser helpers shared by the annotation editor modules.
///
/// `display_utils.dart` is kept free of `package:web` (it is also used by VM
/// code), so the DOM-bound helpers PDF.js' editors import from
/// `display_utils.js` / `shared/util.js` (`stopEvent`, `noContextMenu`,
/// `setLayerDimensions`, `getColorValues`, `FeatureTest.platform`,
/// `AbortSignal.any`, `fetchData(url, "blob")`) live here.
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../display_utils.dart' show PageViewport, getRGB;

/// Signature of the DOM listeners used by the editors.
typedef EditorDomListener = void Function(web.Event event);

/// Adds [listener] to [target] using the `addEventListener` options PDF.js
/// relies on (`signal`, `capture`, `passive`, `once`).
///
/// As in the browser, a listener whose [signal] is already aborted is never
/// registered, and aborting the signal later removes it.
void addDomListener(
  web.EventTarget target,
  String type,
  EditorDomListener listener, {
  web.AbortSignal? signal,
  bool capture = false,
  bool? passive,
  bool once = false,
}) {
  final options = web.AddEventListenerOptions(capture: capture, once: once);
  if (passive != null) {
    options.passive = passive;
  }
  if (signal != null) {
    options.signal = signal;
  }
  target.addEventListener(type, listener.toJS, options);
}

/// Combines two abort signals (`AbortSignal.any`).
web.AbortSignal combineSignals(web.AbortSignal a, web.AbortSignal b) =>
    web.AbortSignal.any(<web.AbortSignal>[a, b].toJS);

/// `display_utils.js`: prevent the default action of a `contextmenu` event.
void noContextMenu(web.Event e) {
  e.preventDefault();
}

/// `display_utils.js`: prevent default and stop propagation of [e].
void stopEvent(web.Event e) {
  e.preventDefault();
  e.stopPropagation();
}

/// Subset of PDF.js' `FeatureTest` used by the editors.
abstract final class EditorFeatureTest {
  static bool? _isMac;
  static bool? _isCSSRoundSupported;

  /// `FeatureTest.platform.isMac`.
  static bool get isMac =>
      _isMac ??= web.window.navigator.platform.contains('Mac');

  /// Overrides the platform detection (tests only); `null` restores it.
  static set isMacOverride(bool? value) => _isMac = value;

  /// `FeatureTest.isCSSRoundSupported`.
  static bool get isCSSRoundSupported =>
      _isCSSRoundSupported ??= web.CSS.supports('width: round(1.5px, 1px)');
}

/// `display_utils.js`: set the CSS dimensions of a layer [div].
///
/// Upstream accepts either a `PageViewport` or a plain `{ rotation }` object;
/// here the dimensions are only set when [viewport] is provided, while the
/// rotation is always taken from [rotation] (or the viewport).
void setLayerDimensions(
  web.HTMLElement div, {
  PageViewport? viewport,
  int? rotation,
  bool mustFlip = false,
  bool mustRotate = true,
}) {
  final effectiveRotation = rotation ?? viewport?.rotation ?? 0;
  if (viewport != null) {
    final dims = viewport.rawDims;
    final style = div.style;
    final useRound = EditorFeatureTest.isCSSRoundSupported;

    final w = 'var(--total-scale-factor) * ${_px(dims.pageWidth)}px',
        h = 'var(--total-scale-factor) * ${_px(dims.pageHeight)}px';
    final widthStr =
            useRound ? 'round(down, $w, var(--scale-round-x))' : 'calc($w)',
        heightStr =
            useRound ? 'round(down, $h, var(--scale-round-y))' : 'calc($h)';

    if (!mustFlip || viewport.rotation % 180 == 0) {
      style.width = widthStr;
      style.height = heightStr;
    } else {
      style.width = heightStr;
      style.height = widthStr;
    }
  }

  if (mustRotate) {
    div.setAttribute('data-main-rotation', '$effectiveRotation');
  }
}

String _px(double value) =>
    value == value.truncateToDouble() ? '${value.toInt()}' : '$value';

/// `display_utils.js`: resolve the RGB values of some CSS color names.
void getColorValues(Map<String, List<int>?> colors) {
  final span = web.document.createElement('span') as web.HTMLSpanElement;
  span.style.visibility = 'hidden';
  // NOTE: The following does *not* affect `forced-colors: active` mode.
  span.style.colorScheme = 'only light';
  web.document.body!.append(span);
  for (final name in colors.keys.toList()) {
    span.style.color = name;
    final computedColor = web.window.getComputedStyle(span).color;
    colors[name] = getRGB(computedColor);
  }
  span.remove();
}

/// `display_utils.js`: `fetchData(url, "blob")`.
Future<web.Blob> fetchBlob(String url) async {
  final response = await web.window.fetch(url.toJS).toDart;
  if (!response.ok) {
    throw StateError(
      'Unable to fetch "$url": ${response.status} ${response.statusText}',
    );
  }
  return response.blob().toDart;
}

/// Formats [value] like JavaScript's `Number.prototype.toFixed(2)`.
String toFixed2(num value) => value.toStringAsFixed(2);
