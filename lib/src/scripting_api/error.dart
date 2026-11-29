// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Raised when a script uses an Acrobat feature that PDF.js doesn't support.
class NotSupportedError extends Error {
  NotSupportedError(String name) : message = "$name isn't supported in PDF.js";

  final String name = 'NotSupportedError';

  final String message;

  @override
  String toString() => '$name: $message';
}
