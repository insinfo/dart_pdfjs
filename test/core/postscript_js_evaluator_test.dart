// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Port of the "PostScript Type 4 Wasm compiler" part of pdf.js
// `test/unit/postscript_spec.js`: the Wasm compiler isn't ported, so every
// program is checked with the IR compiler of `js_evaluator.dart`, its direct
// interpreter fallback and the reference interpreter of `evaluator.dart`.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/function.dart';
import 'package:dart_pdfjs/src/core/postscript/ast.dart';
import 'package:dart_pdfjs/src/core/postscript/evaluator.dart';
import 'package:dart_pdfjs/src/core/postscript/js_evaluator.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/stream.dart';
import 'package:test/test.dart';

// Precision argument for closeTo() in trigonometric tests.
const trigonometryEps = 1e-10;

bool _compiles(String src, List<num> domain, List<num> range) =>
    PsJsCompiler(domain, range).compile(parsePostScriptFunction(src)) != null;

List<double> _run(PostScriptJsFunction fn, List<double> args, int nOut) {
  final dest = Float64List(nOut);
  fn(Float64List.fromList(args), 0, dest, 0);
  return dest.toList();
}

/// Runs the program with the three implementations, checks that they agree
/// and returns the outputs.
List<double> compileAndRun(
  String src,
  List<num> domain,
  List<num> range,
  List<double> args,
) {
  final nOut = range.length >> 1;
  final jsDest =
      _run(buildPostScriptJsFunction(src, domain, range), args, nOut);
  final interpDest = _run(
    buildPostScriptJsFunction(src, domain, range, forceInterpreter: true),
    args,
    nOut,
  );
  for (var i = 0; i < nOut; i++) {
    if (jsDest[i].isNaN) {
      expect(interpDest[i].isNaN, isTrue);
    } else {
      expect(interpDest[i], closeTo(jsDest[i], 1e-10));
    }
  }
  if (domain.isNotEmpty) {
    List<double>? reference;
    try {
      reference = buildPostScriptFunction(
        source: src,
        domain: [for (final v in domain) v.toDouble()],
        range: [for (final v in range) v.toDouble()],
      )(args);
    } on Error {
      // The reference interpreter rejects boolean results.
    }
    if (reference != null) {
      for (var i = 0; i < nOut; i++) {
        if (!reference[i].isNaN && !jsDest[i].isNaN) {
          expect(jsDest[i], closeTo(reference[i], 1e-9));
        }
      }
    }
  }
  return jsDest;
}

double compileAndRun1(
  String src,
  List<num> domain,
  List<num> range,
  List<double> args,
) =>
    compileAndRun(src, domain, range, args).single;

void main() {
  group('PostScript Type 4 JS compiler', () {
    // Arithmetic.

    test('compiles add', () {
      final r = compileAndRun1('{ add }', [0, 1, 0, 1], [0, 2], [0.3, 0.7]);
      expect(r, closeTo(1.0, 1e-9));
      expect(_compiles('{ add }', [0, 1, 0, 1], [0, 2]), isTrue);
    });

    test('compiles sub', () {
      final r = compileAndRun1('{ sub }', [0, 1, 0, 1], [0, 1], [0.8, 0.3]);
      expect(r, closeTo(0.5, 1e-9));
    });

    test('compiles mul', () {
      expect(compileAndRun1('{ 0.5 mul }', [0, 1], [0, 1], [0.4]),
          closeTo(0.2, 1e-9));
    });

    test('compiles div', () {
      expect(compileAndRun1('{ div }', [0, 10, 0, 10], [0, 10], [6, 3]),
          closeTo(2, 1e-9));
    });

    test('div by zero returns 0', () {
      expect(compileAndRun1('{ div }', [0, 10, 0, 10], [0, 10], [5, 0]), 0);
    });

    test('compiles idiv', () {
      expect(compileAndRun1('{ idiv }', [0, 10, 1, 10], [0, 10], [7, 2]),
          closeTo(3, 1e-9));
    });

    test('idiv by zero returns 0', () {
      expect(compileAndRun1('{ idiv }', [0, 10, 0, 10], [0, 10], [5, 0]), 0);
    });

    test('compiles mod', () {
      expect(compileAndRun1('{ mod }', [0, 10, 1, 10], [0, 10], [7, 3]),
          closeTo(1, 1e-9));
    });

    test('mod by zero returns 0', () {
      expect(compileAndRun1('{ mod }', [0, 10, 0, 10], [0, 10], [5, 0]), 0);
    });

    test('compiles mod with constant divisor', () {
      expect(
          compileAndRun1('{ 3 mod }', [0, 10], [0, 3], [7]), closeTo(1, 1e-9));
    });

    test('compiles integer xor (bitwise)', () {
      expect(compileAndRun1('{ 5 xor }', [-128, 127], [-128, 127], [3]),
          closeTo(6, 1e-9));
    });

    test('compiles neg', () {
      expect(compileAndRun1('{ neg }', [-1, 1], [-1, 1], [-0.5]),
          closeTo(0.5, 1e-9));
    });

    test('compiles neg and abs', () {
      expect(compileAndRun1('{ neg abs }', [-1, 1], [0, 1], [-0.8]),
          closeTo(0.8, 1e-9));
    });

    test('compiles cvi (truncate to integer)', () {
      expect(compileAndRun1('{ 1.7 add cvi }', [0, 2], [0, 4], [0.5]),
          closeTo(2, 1e-9));
    });

    test('compiles cvr (identity on reals)', () {
      expect(
          compileAndRun1('{ cvr }', [0, 1], [0, 1], [0.7]), closeTo(0.7, 1e-9));
    });

    // Math.

    test('compiles sqrt', () {
      expect(
          compileAndRun1('{ sqrt }', [0, 100], [0, 10], [9]), closeTo(3, 1e-9));
    });

    test('compiles floor', () {
      expect(compileAndRun1('{ floor }', [-2, 2], [-2, 2], [1.7]),
          closeTo(1, 1e-9));
    });

    test('compiles ceiling', () {
      expect(compileAndRun1('{ ceiling }', [-2, 2], [-2, 2], [1.2]),
          closeTo(2, 1e-9));
    });

    test('compiles round', () {
      expect(compileAndRun1('{ round }', [-2, 2], [-2, 2], [1.5]),
          closeTo(2, 1e-9));
    });

    test('round uses round-half-up (0.5 rounds to 1, -0.5 rounds to 0)', () {
      expect(compileAndRun1('{ round }', [-2, 2], [-2, 2], [0.5]), 1);
      expect(compileAndRun1('{ round }', [-2, 2], [-2, 2], [-0.5]), 0);
    });

    test('compiles truncate', () {
      expect(compileAndRun1('{ truncate }', [-2, 2], [-2, 2], [-1.9]),
          closeTo(-1, 1e-9));
    });

    test('compiles ln', () {
      expect(compileAndRun1('{ ln }', [0.001, 10], [-10, 10], [math.e]),
          closeTo(1, 1e-9));
    });

    test('compiles log (base 10)', () {
      expect(compileAndRun1('{ log }', [0.001, 1000], [-3, 3], [100]), 2);
      expect(compileAndRun1('{ log }', [0.001, 1000], [-3, 3], [1000]), 3);
    });

    test('compiles exp (base ^ exponent)', () {
      expect(compileAndRun1('{ exp }', [0, 10, 0, 10], [0, 2000], [2, 10]),
          closeTo(1024, 1e-6));
    });

    test('compiles x ^ -1', () {
      expect(compileAndRun1('{ -1 exp }', [0.1, 10], [0.1, 10], [2]),
          closeTo(0.5, 1e-9));
    });

    test('compiles x ^ 3', () {
      expect(compileAndRun1('{ 3 exp }', [0, 10], [0, 1000], [2]),
          closeTo(8, 1e-9));
    });

    test('compiles x ^ 4', () {
      expect(compileAndRun1('{ 4 exp }', [0, 10], [0, 10000], [2]),
          closeTo(16, 1e-9));
    });

    // Trigonometry (degrees).

    test('compiles sin (degrees)', () {
      expect(compileAndRun1('{ sin }', [-360, 360], [-1, 1], [90]),
          closeTo(1, trigonometryEps));
    });

    test('compiles cos (degrees)', () {
      expect(compileAndRun1('{ cos }', [-360, 360], [-1, 1], [0]),
          closeTo(1, trigonometryEps));
    });

    test('sin(360) = 0 — boundary normalizes mod 360', () {
      expect(compileAndRun1('{ sin }', [0, 360], [-1, 1], [360]), 0);
    });

    test('cos(360) = 1 — boundary normalizes mod 360', () {
      expect(compileAndRun1('{ cos }', [0, 360], [-1, 1], [360]), 1);
    });

    test('compiles atan (degrees, result in [0,360))', () {
      expect(compileAndRun1('{ atan }', [-10, 10, -10, 10], [0, 360], [1, 1]),
          closeTo(45, 1e-6));
    });

    test('atan normalizes negative angles to [0,360)', () {
      expect(compileAndRun1('{ atan }', [-10, 10, -10, 10], [0, 360], [-1, 1]),
          closeTo(315, 1e-6));
    });

    // Stack operators.

    test('compiles dup', () {
      expect(compileAndRun1('{ dup mul }', [0, 1], [0, 1], [0.5]),
          closeTo(0.25, 1e-9));
    });

    test('compiles exch', () {
      expect(compileAndRun1('{ exch div }', [0, 10, 0, 10], [0, 10], [1, 2]),
          closeTo(2, 1e-9));
    });

    test('compiles pop', () {
      expect(compileAndRun1('{ pop }', [0, 1, 0, 1], [0, 1], [0.3, 0.7]),
          closeTo(0.3, 1e-9));
    });

    test('compiles copy', () {
      expect(compileAndRun1('{ 1 copy add }', [0, 1], [0, 2], [0.4]),
          closeTo(0.8, 1e-9));
    });

    test('compiles index', () {
      final r = compileAndRun(
          '{ 1 index add }', [0, 1, 0, 1], [0, 1, 0, 2], [0.3, 0.7]);
      expect(r[0], closeTo(0.3, 1e-9));
      expect(r[1], closeTo(1.0, 1e-9));
    });

    test('compiles roll', () {
      final r =
          compileAndRun('{ 2 1 roll }', [0, 1, 0, 1], [0, 1, 0, 1], [0.3, 0.7]);
      expect(r[0], closeTo(0.7, 1e-9));
      expect(r[1], closeTo(0.3, 1e-9));
    });

    test('compiles roll with more than two values', () {
      final r = compileAndRun('{ 3 1 roll }', [0, 1, 0, 1, 0, 1],
          [0, 1, 0, 1, 0, 1], [0.1, 0.2, 0.3]);
      expect(r[0], closeTo(0.3, 1e-9));
      expect(r[1], closeTo(0.1, 1e-9));
      expect(r[2], closeTo(0.2, 1e-9));
    });

    // Multiple inputs / outputs.

    test('compiles 3-output function', () {
      final r = compileAndRun('{ dup dup }', [0, 1], [0, 1, 0, 1, 0, 1], [0.5]);
      expect(r, [0.5, 0.5, 0.5]);
    });

    test('compiles 4-output function', () {
      final r = compileAndRun(
          '{ dup dup dup }', [0, 1], [0, 1, 0, 1, 0, 1, 0, 1], [0.5]);
      expect(r, [0.5, 0.5, 0.5, 0.5]);
    });

    test('compiles 5-output function', () {
      final r = compileAndRun(
          '{ dup dup dup dup }', [0, 1], [0, 1, 0, 1, 0, 1, 0, 1, 0, 1], [0.5]);
      expect(r, [0.5, 0.5, 0.5, 0.5, 0.5]);
    });

    test('compiles 3-input function', () {
      expect(
          compileAndRun1(
              '{ add add }', [0, 1, 0, 1, 0, 1], [0, 3], [0.3, 0.3, 0.4]),
          closeTo(1.0, 1e-9));
    });

    test('compiles 4-input function', () {
      expect(
          compileAndRun1('{ add add add }', [0, 1, 0, 1, 0, 1, 0, 1], [0, 4],
              [0.25, 0.25, 0.25, 0.25]),
          closeTo(1.0, 1e-9));
    });

    test('compiles 5-input function', () {
      expect(
          compileAndRun1('{ add add add add }', [0, 1, 0, 1, 0, 1, 0, 1, 0, 1],
              [0, 5], [0.2, 0.2, 0.2, 0.2, 0.2]),
          closeTo(1.0, 1e-9));
    });

    // Comparison / boolean.

    test('compiles eq', () {
      expect(compileAndRun1('{ eq }', [0, 1, 0, 1], [0, 1], [0.5, 0.5]), 1);
    });

    test('compiles ne (not-equal)', () {
      expect(compileAndRun1('{ 0.5 ne }', [0, 1], [0, 1], [0.3]), 1);
    });

    test('compiles lt (less-than)', () {
      expect(compileAndRun1('{ 0.5 lt }', [0, 1], [0, 1], [0.3]), 1);
    });

    test('compiles ge (greater-or-equal)', () {
      expect(compileAndRun1('{ 0.5 ge }', [0, 1], [0, 1], [0.7]), 1);
    });

    test('compiles gt', () {
      expect(compileAndRun1('{ gt }', [0, 1, 0, 1], [0, 1], [0.8, 0.3]), 1);
    });

    test('compiles le', () {
      expect(compileAndRun1('{ le }', [0, 1, 0, 1], [0, 1], [0.3, 0.8]), 1);
    });

    test('compiles true and false literals', () {
      expect(compileAndRun1('{ true }', [], [0, 1], []), 1);
      expect(compileAndRun1('{ false }', [], [0, 1], []), 0);
    });

    // Conditionals.

    test('compiles ifelse — true branch taken', () {
      expect(
          compileAndRun1('{ dup 0.5 gt { 2 mul } { 0.5 mul } ifelse }', [0, 1],
              [0, 2], [0.8]),
          closeTo(1.6, 1e-9));
    });

    test('compiles ifelse — false branch taken', () {
      expect(
          compileAndRun1('{ dup 0.5 gt { 2 mul } { 0.5 mul } ifelse }', [0, 1],
              [0, 2], [0.2]),
          closeTo(0.1, 1e-9));
    });

    test('compiles if — condition true', () {
      expect(compileAndRun1('{ dup 1 gt { pop 1 } if }', [0, 2], [0, 2], [1.5]),
          closeTo(1, 1e-9));
    });

    test('compiles if — condition false', () {
      expect(compileAndRun1('{ dup 1 gt { pop 1 } if }', [0, 2], [0, 2], [0.5]),
          closeTo(0.5, 1e-9));
    });

    test('compiles stack-growing if — early-exit guard, guard fires', () {
      final r = compileAndRun(
          '{ dup 0 le { pop 0.2 0.8 0 } if  0 gt { 0.3 0.7 } if }',
          [-1, 1],
          [0, 1, 0, 1],
          [-0.5]);
      expect(r[0], closeTo(0.2, 1e-9));
      expect(r[1], closeTo(0.8, 1e-9));
    });

    test('compiles stack-growing if — early-exit guard, guard does not fire',
        () {
      final r = compileAndRun(
          '{ dup 0 le { pop 0.2 0.8 0 } if  0 gt { 0.3 0.7 } if }',
          [-1, 1],
          [0, 1, 0, 1],
          [0.5]);
      expect(r[0], closeTo(0.3, 1e-9));
      expect(r[1], closeTo(0.7, 1e-9));
    });

    // Range clamping.

    test('clamps output to declared range', () {
      expect(compileAndRun1('{ add }', [0, 1, 0, 1], [0, 0.5], [0.4, 0.4]),
          closeTo(0.5, 1e-9));
      expect(compileAndRun1('{ sub }', [0, 1, 0, 1], [0, 0.5], [0.1, 0.4]), 0);
    });

    // Bitwise.

    test('compiles bitshift left (literal shift)', () {
      expect(compileAndRun1('{ 3 bitshift }', [0, 256], [0, 256], [1]), 8);
    });

    test('compiles bitshift right (negative literal shift)', () {
      expect(
          compileAndRun1('{ -2 bitshift }', [-256, 256], [-256, 256], [8]), 2);
    });

    test('large shift amounts use the shift modulo 32', () {
      final fn = buildPostScriptJsFunction(
          '{ 128 bitshift }', [-1000, 1000], [-1000, 1000]);
      expect(_run(fn, [1], 1), [1]);
    });

    test('compiles long function body', () {
      const src = '{ 1 add 1 add 1 add 1 add 1 add 1 add 1 add 1 add 1 add '
          '1 add 1 add 1 add 1 add }';
      expect(compileAndRun1(src, [0, 1], [0, 14], [0]), closeTo(13, 1e-9));
    });

    // Unsupported programs for the compiler.

    test('does not compile programs with roll (non-literal args)', () {
      expect(_compiles('{ roll }', [0, 1, 0, 1], [0, 1, 0, 1]), isFalse);
      // The interpreter is used instead.
      final fn =
          buildPostScriptJsFunction('{ roll }', [0, 1, 0, 1], [0, 1, 0, 1]);
      expect(_run(fn, [0.3, 0.7], 2), [0, 0]);
    });

    test('does not compile programs with a variable stack depth', () {
      expect(
          _compiles('{ dup 0 le { pop 0.2 0.8 0 } if  0 gt { 0.3 0.7 } if }',
              [-1, 1], [0, 1, 0, 1]),
          isFalse);
    });

    // not — boolean vs integer.

    test('compiles boolean not (logical NOT)', () {
      expect(compileAndRun1('{ dup eq not }', [0, 1], [0, 1], [0.5]), 0);
    });

    test('compiles integer not (bitwise NOT)', () {
      expect(compileAndRun1('{ not }', [-256, 256], [-256, 256], [5]), -6);
    });

    // Ternary conditions.

    test('ifelse with comparison condition', () {
      const src = '{ 0.5 gt { 1 } { 0 } ifelse }';
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.7]), 1);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.3]), 0);
    });

    test('ifelse with boolean-and condition', () {
      const src = '{ dup 0.3 gt exch 0.7 lt and { 1 } { 0 } ifelse }';
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.5]), 1);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.2]), 0);
    });

    test('ifelse with not(boolean-and) condition', () {
      const src = '{ dup 0.3 gt exch 0.7 lt and not { 1 } { 0 } ifelse }';
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.5]), 0);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.2]), 1);
    });

    test('boolean-and of two comparisons as standalone output', () {
      const src = '{ dup 0.3 gt exch 0.7 lt and }';
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.5]), 1);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.2]), 0);
    });

    test('boolean-or of two comparisons as standalone output', () {
      const src = '{ dup 0.3 lt exch 0.7 gt or }';
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.2]), 1);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.5]), 0);
    });

    test('not(boolean-and) as standalone output', () {
      const src = '{ dup 0.3 gt exch 0.7 lt and not }';
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.5]), 0);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.2]), 1);
    });

    test('nested ifelse with comparison conditions', () {
      const src = '{ dup 0.3 lt { pop 0 } '
          '{ dup 0.7 gt { pop 1 } { pop 0.5 } ifelse } ifelse }';
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.1]), 0);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.9]), 1);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.5]), 0.5);
    });

    test('ifelse with boolean-or condition', () {
      const src = '{ dup 0.3 lt exch 0.7 gt or { 1 } { 0 } ifelse }';
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.2]), 1);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.5]), 0);
    });

    test('ifelse with boolean-xor condition', () {
      const src = '{ dup 0.5 lt exch 0.3 gt xor { 1 } { 0 } ifelse }';
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.4]), 0);
      expect(compileAndRun1(src, [0, 1], [0, 1], [0.2]), 1);
    });

    test('ifelse with numeric condition', () {
      final js =
          buildPostScriptJsFunction('{ { 1 } { 0 } ifelse }', [0, 1], [0, 1]);
      expect(_run(js, [0.7], 1), [1]);
      expect(_run(js, [0], 1), [0]);
    });

    // Shared subexpressions (CSE).

    test('shared non-trivial operand (x+2)^2 via dup', () {
      expect(compileAndRun1('{ 2 add dup mul }', [0, 10], [0, 100], [3]),
          closeTo(25, 1e-9));
    });

    test('shared subexpression is compiled once', () {
      final compiler = PsJsCompiler([0, 10], [0, 169]);
      final ir = compiler.compile(parsePostScriptFunction('{ 3 add dup mul }'));
      expect(ir, isNotNull);
      expect(compiler.tmpCount, 1);
      expect(compileAndRun1('{ 3 add dup mul }', [0, 10], [0, 169], [2]),
          closeTo(25, 1e-9));
    });

    test('several shared subexpressions', () {
      const src = '{ dup 1 add dup mul exch 2 add dup mul add }';
      expect(
          compileAndRun1(src, [0, 10], [0, 1000], [3]), closeTo(16 + 25, 1e-9));
    });

    test('compiles atan with roll', () {
      final r = compileAndRun('{ atan 3 1 roll atan }',
          [0, 10, 0, 10, 0, 10, 0, 10], [0, 360, 0, 360], [1, 1, 0, 1]);
      expect(r[0], closeTo(0, 1e-9));
      expect(r[1], closeTo(45, 1e-9));
    });

    test('compiles x^0.25', () {
      expect(compileAndRun1('{ 0.25 exp }', [0, 16], [0, 2], [16]),
          closeTo(2, 1e-9));
    });

    test('compiles neg(a − b)', () {
      expect(compileAndRun1('{ 3 sub neg }', [0, 10], [0, 10], [1]),
          closeTo(2, 1e-9));
    });

    test('compiles clamping patterns', () {
      expect(
          compileAndRun1(
              '{ dup 0.8 lt { pop 0.8 } { } ifelse '
              'dup 0.5 gt { pop 0.5 } { } ifelse }',
              [0, 1],
              [0, 1],
              [0.3]),
          closeTo(0.5, 1e-9));
      const upper = '{ dup 1 gt { pop 1 } { } ifelse }';
      expect(compileAndRun1(upper, [0, 2], [0, 2], [2]), 1);
      expect(compileAndRun1(upper, [0, 2], [0, 2], [0.5]), 0.5);
      const lower = '{ dup 0 lt { pop 0 } { } ifelse }';
      expect(compileAndRun1(lower, [-1, 1], [0, 1], [-0.5]), 0);
      expect(compileAndRun1(lower, [-1, 1], [0, 1], [0.5]), 0.5);
    });

    test('NaN results are propagated', () {
      final r = compileAndRun('{ sqrt }', [-1, 1], [0, 1], [-1]);
      expect(r.single.isNaN, isTrue);
    });

    test('uses the offsets of the source and destination buffers', () {
      final fn =
          buildPostScriptJsFunction('{ exch sub }', [0, 10, 0, 10], [-10, 10]);
      final src = Float64List.fromList([9, 9, 2, 7]);
      final dest = Float64List.fromList([-1, -1, -1]);
      fn(src, 2, dest, 1);
      expect(dest, [-1, 5, -1]);
    });
  });

  group('PostScript Type 4 JS compiler vs interpreters', () {
    // Programs supported by the IR compiler, run with many inputs.
    const programs = <(String, int, int)>[
      ('{ 2 mul 1 add }', 1, 1),
      ('{ dup mul exch dup mul add sqrt }', 2, 1),
      ('{ exch 2 copy add 3 1 roll sub mul }', 2, 1),
      ('{ dup 0.5 gt { 1 exch sub } if 2 mul }', 1, 1),
      ('{ dup dup mul exch 3 mul 1 index add }', 1, 2),
      ('{ 360 mul sin abs }', 1, 1),
      ('{ 360 mul cos 1 add 2 div }', 1, 1),
      ('{ atan 360 div }', 2, 1),
      ('{ 1 index 1 index lt { pop } { exch pop } ifelse }', 2, 1),
      ('{ 10 mul cvi 3 mod 3 div }', 1, 1),
      ('{ 10 mul floor 10 div exch 10 mul ceiling 10 div }', 2, 2),
      ('{ 0.3 sub dup abs exch 0 lt { neg } if }', 1, 1),
      ('{ 1 add ln exch 1 add log add }', 2, 1),
      ('{ 2.2 exp }', 1, 1),
      ('{ 100 mul round 100 div }', 1, 1),
      ('{ 100 mul truncate 7 idiv }', 1, 1),
      ('{ 255 mul cvi 4 bitshift 255 and 255 div }', 1, 1),
      ('{ 255 mul cvi exch 255 mul cvi xor 255 div }', 2, 1),
      ('{ dup 0.25 le exch 0.75 ge or { 1 } { 0 } ifelse }', 1, 1),
      ('{ dup 0.5 lt { 0.2 0.4 } { 0.6 0.8 } ifelse 3 -1 roll mul }', 1, 2),
      ('{ 0 0 0 4 -1 roll }', 1, 4),
    ];

    for (final (src, nIn, nOut) in programs) {
      test(src, () {
        final domain = [
          for (var i = 0; i < nIn; i++) ...[0, 1]
        ];
        final range = [
          for (var i = 0; i < nOut; i++) ...[-10, 10]
        ];
        expect(_compiles(src, domain, range), isTrue);
        final random = math.Random(src.hashCode);
        for (var k = 0; k < 200; k++) {
          final args = [
            for (var i = 0; i < nIn; i++) k < 5 ? k / 4 : random.nextDouble(),
          ];
          compileAndRun(src, domain, range, args);
        }
      });
    }
  });

  group('PDFFunction Type 4', () {
    test('uses the JS evaluator', () {
      final factory = PDFFunctionFactory(xref: null);
      final dict = Dict(null)
        ..set('FunctionType', 4)
        ..set('Domain', [0, 1])
        ..set('Range', [0, 1, 0, 1, 0, 1]);
      final stream = StringStream('{ dup 0.5 mul exch 1 exch sub 0.25 }')
        ..dict = dict;
      final fn = PDFFunction.parse(factory, stream);
      final dest = Float32List(3);
      fn([0.5], 0, dest, 0);
      expect(dest[0], closeTo(0.25, 1e-6));
      expect(dest[1], closeTo(0.5, 1e-6));
      expect(dest[2], closeTo(0.25, 1e-6));
    });
  });
}
