// Copyright 2026. Apache License 2.0.

/// Non-browser fallbacks for the DOM parts of `display_utils.dart`.
library;

double devicePixelRatio() => 1;

/// `screen.availWidth * screen.availHeight`, or `null` without a screen.
num? screenAvailableArea() => null;

bool isCSSRoundSupported() => false;

void applyLayerDimensions(
  Object div,
  String width,
  String height,
  String? mainRotation,
) {}

void stopDomEvent(Object event) {}

List<double>? canvasTransform(Object ctx) => null;

bool hasGlobal(String name) => false;

String navigatorPlatform() => '';

String navigatorUserAgent() => '';

/// The computed `color` of a hidden `.comment.sidebar` span, or `null`.
String? commentForegroundColorCss() => null;
