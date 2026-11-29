// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Code generation checks of `postscript/wasm_compiler.dart` (the structure of
// the generated modules, and the local count checks of the "PostScript Type 4
// Wasm compiler" part of pdf.js `test/unit/postscript_spec.js`). They run on
// every platform; the generated modules are executed by
// `postscript_wasm_compiler_browser_test.dart`.

import 'dart:io' show File;
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/postscript/ast.dart';
import 'package:dart_pdfjs/src/core/postscript/js_evaluator.dart';
import 'package:dart_pdfjs/src/core/postscript/wasm_compiler.dart';
import 'package:dart_pdfjs/src/core/wasm_binary_reader.dart';
import 'package:test/test.dart';

const _f64 = WasmValueType.f64;

Uint8List _compile(String source, List<num> domain, List<num> range) {
  final bytes = compilePostScriptToWasm(source, domain, range);
  expect(bytes, isNotNull, reason: source);
  return bytes!;
}

int _getWasmLocalCount(Uint8List bytes) {
  final info = WasmModuleInfo.parse(bytes);
  expect(info.bodies, hasLength(1));
  return info.bodies.single.localCount;
}

/// The instructions of the single function body (after the locals).
List<int> _code(Uint8List bytes) {
  final info = WasmModuleInfo.parse(bytes);
  final body = info.bodies.single;
  // Skip the local declarations: count, then (count, type) pairs.
  var offset = body.offset;
  int readU32() {
    var result = 0, shift = 0;
    while (true) {
      final byte = bytes[offset++];
      result |= (byte & 0x7f) << shift;
      if (byte & 0x80 == 0) return result;
      shift += 7;
    }
  }

  final groups = readU32();
  for (var i = 0; i < groups; i++) {
    readU32();
    offset++;
  }
  return bytes.sublist(offset, body.offset + body.size);
}

List<int> _f64Bytes(double value) {
  final data = ByteData(8)..setFloat64(0, value, Endian.little);
  return data.buffer.asUint8List();
}

void _expectModuleStructure(Uint8List bytes, int nIn) {
  // Magic + version.
  expect(bytes.sublist(0, 8), [0x00, 0x61, 0x73, 0x6d, 1, 0, 0, 0]);
  final info = WasmModuleInfo.parse(bytes);
  expect(info.version, 1);
  // Section order per spec: type, import, function, memory, export, code.
  expect(info.sectionIds, [
    WasmSectionId.type,
    WasmSectionId.import,
    WasmSectionId.function,
    WasmSectionId.memory,
    WasmSectionId.export,
    WasmSectionId.code,
  ]);

  // Type 0 is the main function: nIn f64 params, outputs written to memory.
  expect(info.types, hasLength(1 + psWasmMathImports.length));
  expect(info.types[0].params, List<int>.filled(nIn, _f64));
  expect(info.types[0].results, isEmpty);

  // The Math imports, each with its own type.
  expect(info.imports, hasLength(psWasmMathImports.length));
  for (var i = 0; i < psWasmMathImports.length; i++) {
    final import = info.imports[i];
    final expected = psWasmMathImports[i];
    expect(import.module, expected.module);
    expect(import.field, expected.field);
    expect(import.kind, WasmExternalKind.function);
    expect(import.typeIndex, i + 1);
    expect(info.importType(import)!.params, expected.params);
    expect(info.importType(import)!.results, expected.results);
  }

  expect(info.functions, [0]);
  // Min 1 page, no max.
  expect(info.memories, hasLength(1));
  expect(info.memories.single.min, 1);
  expect(info.memories.single.max, isNull);

  final fn = info.export('fn')!;
  expect(fn.kind, WasmExternalKind.function);
  expect(fn.index, psWasmMathImports.length);
  final mem = info.export('mem')!;
  expect(mem.kind, WasmExternalKind.memory);
  expect(mem.index, 0);

  expect(info.bodies, hasLength(1));
  // The body ends with the `end` opcode.
  final body = info.bodies.single;
  expect(bytes[body.offset + body.size - 1], 0x0b);
}

void main() {
  group('PostScript Type 4 Wasm compiler (code generation)', () {
    test('generates the exact module of `{ add }`', () {
      final bytes = _compile('{ add }', [0, 1, 0, 1], [0, 2]);
      _expectModuleStructure(bytes, 2);

      final code = <int>[
        0x41, 0x00, // i32.const 0 (memory offset of output 0)
        0x20, 0x00, // local.get 0 (second operand)
        0x20, 0x01, // local.get 1 (first operand)
        0xa0, // f64.add
        0x44, ..._f64Bytes(2), // f64.const max
        0xa4, // f64.min
        0x44, ..._f64Bytes(0), // f64.const min
        0xa5, // f64.max
        0x39, 0x03, 0x00, // f64.store align=3 offset=0
        0x0b, // end
      ];
      final body = [0x00, ...code]; // no locals
      final expectedCodeSection = [
        0x0a,
        body.length + 2,
        0x01, // one function
        body.length,
        ...body,
      ];
      expect(
        bytes.sublist(bytes.length - expectedCodeSection.length),
        expectedCodeSection,
      );

      // Type section: (f64, f64) -> () followed by the import types.
      final typeSection = [
        0x07,
        0x60, 0x02, _f64, _f64, 0x00, // main
        0x60, 0x01, _f64, 0x01, _f64, // sin
        0x60, 0x01, _f64, 0x01, _f64, // cos
        0x60, 0x02, _f64, _f64, 0x01, _f64, // atan2
        0x60, 0x01, _f64, 0x01, _f64, // log
        0x60, 0x01, _f64, 0x01, _f64, // log10
        0x60, 0x02, _f64, _f64, 0x01, _f64, // pow
      ];
      expect(bytes.sublist(8, 10), [0x01, typeSection.length]);
      expect(bytes.sublist(10, 10 + typeSection.length), typeSection);
    });

    test('generates valid module structures', () {
      const programs = <(String, List<num>, List<num>)>[
        ('{ add }', [0, 1, 0, 1], [0, 2]),
        ('{ 0.5 mul }', [0, 1], [0, 1]),
        ('{ sin }', [-360, 360], [-1, 1]),
        ('{ atan }', [-10, 10, -10, 10], [0, 360]),
        ('{ dup 0.5 gt { 2 mul } { 0.5 mul } ifelse }', [0, 1], [0, 2]),
        ('{ dup 0.3 gt exch 0.7 lt and not }', [0, 1], [0, 1]),
        ('{ true }', [], [0, 1]),
        ('{ add add add add }', [0, 1, 0, 1, 0, 1, 0, 1, 0, 1], [0, 5]),
        ('{ dup dup dup dup }', [0, 1], [0, 1, 0, 1, 0, 1, 0, 1, 0, 1]),
      ];
      for (final (source, domain, range) in programs) {
        _expectModuleStructure(
          _compile(source, domain, range),
          domain.length >> 1,
        );
      }
    });

    test('emits the PostScript-specific instruction sequences', () {
      // round → floor(x + 0.5) (not f64.nearest).
      expect(
        _code(_compile('{ round }', [-2, 2], [-2, 2])),
        containsAllInOrder([
          0x20, 0x00, 0x44, ..._f64Bytes(0.5), 0xa0, 0x9c, //
        ]),
      );
      // Integer not → i32.trunc_f64_s, i32.const -1, i32.xor.
      expect(
        _code(_compile('{ not }', [-256, 256], [-256, 256])),
        containsAllInOrder([0x20, 0x00, 0xaa, 0x41, 0x7f, 0x73, 0xb7]),
      );
      // Boolean not of a comparison → i32.eqz on the comparison result.
      expect(
        _code(_compile('{ 0.5 gt not }', [0, 1], [0, 1])),
        containsAllInOrder([0x64, 0x45, 0xb7]),
      );
      // sin → call import 0, cos → call import 1, atan → call import 2,
      // ln → import 3, log → import 4, exp → import 5.
      expect(_code(_compile('{ sin }', [0, 1], [0, 1])),
          containsAllInOrder([0x10, 0x00]));
      expect(_code(_compile('{ cos }', [0, 1], [0, 1])),
          containsAllInOrder([0x10, 0x01]));
      expect(_code(_compile('{ atan }', [0, 1, 0, 1], [0, 360])),
          containsAllInOrder([0x10, 0x02]));
      expect(_code(_compile('{ ln }', [1, 2], [0, 1])),
          containsAllInOrder([0x10, 0x03]));
      expect(_code(_compile('{ log }', [1, 2], [0, 1])),
          containsAllInOrder([0x10, 0x04]));
      expect(_code(_compile('{ exp }', [0, 2, 0, 2], [0, 4])),
          containsAllInOrder([0x10, 0x05]));
      // Ternaries are value-returning if/else blocks.
      expect(
        _code(_compile('{ 0.5 gt { 1 } { 0 } ifelse }', [0, 1], [0, 1])),
        containsAllInOrder([0x64, 0x04, _f64, 0x05, 0x0b]),
      );
    });

    test('a constant zero divisor drops the dividend (x 0 mod)', () {
      final code = _code(_compile('{ 0 mod }', [0, 10], [0, 10]));
      expect(
        code,
        containsAllInOrder([0x20, 0x00, 0x1a, 0x44, ..._f64Bytes(0)]),
      );
    });

    test('encodes large shift amounts as multi-byte LEB128', () {
      expect(
        _code(_compile('{ 128 bitshift }', [-1000, 1000], [-1000, 1000])),
        containsAllInOrder([0xaa, 0x41, 0x80, 0x01, 0x74, 0xb7]),
      );
      expect(
        _code(_compile('{ -2 bitshift }', [-256, 256], [-256, 256])),
        containsAllInOrder([0xaa, 0x41, 0x02, 0x75, 0xb7]),
      );
    });

    test('long function bodies use multi-byte LEB128 sizes', () {
      const src = '{ 1 add 1 add 1 add 1 add 1 add 1 add 1 add 1 add 1 add '
          '1 add 1 add 1 add 1 add }';
      final bytes = _compile(src, [0, 1], [0, 14]);
      final info = WasmModuleInfo.parse(bytes);
      expect(info.bodies.single.size, greaterThan(127));
      _expectModuleStructure(bytes, 1);
    });

    test('stores the outputs at consecutive f64 slots', () {
      // From the 9th output on, the offset (64, 72, ...) needs the signed
      // LEB128 encoding of `i32.const`.
      final range = [
        for (var i = 0; i < 10; i++) ...[0, 1]
      ];
      final code = _code(_compile(
        '{ dup dup dup dup dup dup dup dup dup }',
        [0, 1],
        range,
      ));
      expect(code, containsAllInOrder([0x41, 0x38, 0x20, 0x00]));
      expect(code, containsAllInOrder([0x41, 0xc0, 0x00, 0x20, 0x00]));
      expect(code, containsAllInOrder([0x41, 0xc8, 0x00, 0x20, 0x00]));
    });

    test('CSE: shared subexpression compiled once, one local', () {
      // { 3 add dup mul } → (x+3)^2. The "x+3" node is shared (dup), so CSE
      // caches it in one local that is released and reused for later
      // operands.
      final bytes = _compile('{ 3 add dup mul }', [0, 10], [0, 169]);
      expect(_getWasmLocalCount(bytes), 1);
      // local.tee 1 then local.get 1.
      expect(
        _code(bytes),
        containsAllInOrder([0xa0, 0x22, 0x01, 0x20, 0x01, 0xa2]),
      );
    });

    test(
        'reuses temporary locals across sequential shared-subexpression '
        'codegen', () {
      final bytes = _compile(
        '{ dup 1 add dup mul exch 2 add dup mul add }',
        [0, 10],
        [0, 1000],
      );
      expect(_getWasmLocalCount(bytes), 1);
    });

    test('reuses temporary locals across sequential mod codegen', () {
      final bytes = _compile(
        '{ 3 mod exch 5 mod add }',
        [0, 10, 0, 10],
        [0, 100],
      );
      expect(_getWasmLocalCount(bytes), 1);
    });

    test('reuses temporary locals across sequential atan codegen', () {
      final bytes = _compile(
        '{ atan 3 1 roll atan }',
        [0, 10, 0, 10, 0, 10, 0, 10],
        [0, 360, 0, 360],
      );
      expect(_getWasmLocalCount(bytes), 1);
    });

    test('shared values computed in a branch are recomputed after it', () {
      // `x 1 add` is first computed in the `then` branch of the first
      // output, then needed by the second output: its local isn't set when
      // the `else` branch is taken, so it is computed again (twice the
      // f64.add of `1 add`).
      final code = _code(_compile(
        '{ exch 1 add exch 5 gt { dup 2 mul } { 0 } ifelse exch }',
        [0, 10, 0, 10],
        [0, 100, 0, 100],
      ));
      final adds = [
        for (var i = 0; i + 9 < code.length; i++)
          if (code[i] == 0x44 &&
              _f64Bytes(1).indexed.every((e) => code[i + 1 + e.$1] == e.$2) &&
              code[i + 9] == 0xa0)
            i,
      ];
      expect(adds, hasLength(2));
    });

    test('returns null for unsupported programs', () {
      // roll with non-literal arguments.
      expect(compilePostScriptToWasm('{ roll }', [0, 1, 0, 1], [0, 1, 0, 1]),
          isNull);
      // bitshift with a computed shift amount.
      expect(
        compilePostScriptToWasm('{ bitshift }', [0, 8, 0, 8], [0, 256]),
        isNull,
      );
      // Not enough outputs.
      expect(compilePostScriptToWasm('{ pop }', [0, 1], [0, 1]), isNull);
      // `not` of a value that is boolean or numeric depending on the input.
      expect(
        compilePostScriptToWasm(
          '{ 0.5 gt { true } { 1 } ifelse not }',
          [0, 1],
          [0, 1],
        ),
        isNull,
      );
    });

    test('compiles exactly the programs the IR compiler compiles', () {
      const programs = <(String, List<num>, List<num>)>[
        ('{ add }', [0, 1, 0, 1], [0, 2]),
        ('{ roll }', [0, 1, 0, 1], [0, 1, 0, 1]),
        ('{ 2 1 roll }', [0, 1, 0, 1], [0, 1, 0, 1]),
        (
          '{ dup 0 le { pop 0.2 0.8 0 } if 0 gt { 0.3 0.7 } if }',
          [-1, 1],
          [0, 1, 0, 1]
        ),
        ('{ 1 index add }', [0, 1, 0, 1], [0, 1, 0, 2]),
        ('{ dup 1 gt { pop 1 } if }', [0, 2], [0, 2]),
      ];
      for (final (source, domain, range) in programs) {
        final ir = PsJsCompiler(domain, range)
            .compile(parsePostScriptFunction(source));
        expect(
          compilePostScriptToWasm(source, domain, range) != null,
          ir != null,
          reason: source,
        );
      }
    });

    test('cannot be instantiated outside the browsers', () {
      expect(isPostScriptWasmSupported, isFalse);
      expect(
        buildPostScriptWasmFunction('{ add }', [0, 1, 0, 1], [0, 2]),
        isNull,
      );
    }, testOn: 'vm');
  });

  group('jbig2.wasm', () {
    test('imports only the functions of the Dart Emscripten runtime', () {
      final bytes = File('test/assets/wasm/jbig2.wasm').readAsBytesSync();
      final info = WasmModuleInfo.parse(bytes);
      expect(info.version, 1);
      expect(
        {
          for (final import in info.imports)
            '${import.module}.${import.field}': '${info.importType(import)}',
        },
        {
          'a.a': '(i32) -> ()', // _proc_exit
          'a.b': '() -> ()', // __emscripten_runtime_keepalive_clear
          'a.c': '(i32, f64) -> (i32)', // __setitimer_js
          'a.d': '(i32) -> (i32)', // _emscripten_resize_heap
          'a.e': '() -> ()', // __abort_js
          'a.f': '(i32, i32, i32) -> ()', // _setLineData
          'a.g': '(i32) -> ()', // _createImageData
          'a.h': '(i32, i32, i32, i32) -> ()', // _setImageData
        },
      );
      // The exports used by the runtime (see `assignWasmExports`).
      final imported = info.imports
          .where((import) => import.kind == WasmExternalKind.function)
          .length;
      String exportType(String name) {
        final export = info.export(name)!;
        expect(export.kind, WasmExternalKind.function);
        return '${info.types[info.functions[export.index - imported]]}';
      }

      expect(info.export('i')!.kind, WasmExternalKind.memory);
      expect(exportType('j'), '() -> ()'); // __wasm_call_ctors
      expect(exportType('k'), '(i32) -> (i32)'); // malloc
      expect(exportType('l'), '(i32) -> ()'); // free
      expect(exportType('m'), '(i32, i32, i32, i32, i32, i32) -> ()');
      expect(
        exportType('n'),
        '(i32, i32, i32, i32, i32, i32, i32, i32, i32, i32) -> ()',
      );
      expect(exportType('o'), '(i32, f64) -> ()'); // _emscripten_timeout
    }, testOn: 'vm');

    test('rejects invalid modules', () {
      expect(
        () => WasmModuleInfo.parse(Uint8List.fromList([1, 2, 3, 4, 5, 6, 7])),
        throwsA(isA<WasmFormatError>()),
      );
      expect(
        () => WasmModuleInfo.parse(
            Uint8List.fromList([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0, 1, 5, 0])),
        throwsA(isA<WasmFormatError>()),
      );
    });
  });
}
