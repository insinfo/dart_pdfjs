// Copyright 2026. Apache License 2.0.

// The normalization tables must also be loaded in production builds, where
// the assertions are disabled (they were once only loaded by an `assert`).
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('normalizes without assertions enabled', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'run',
      '--no-enable-asserts',
      'test/fixtures/normalize_unicode_main.dart',
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(
      (result.stdout as String).trim(),
      // "office", "fi", "é" (composed), "e" + U+0301 (decomposed).
      '111 102 102 105 99 101,102 105,233,101 769',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
