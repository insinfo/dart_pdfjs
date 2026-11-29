// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of pdf.js `src/core/postscript/js_evaluator.js`: the pure (non-Wasm)
/// evaluator of PDF Type 4 (PostScript calculator) functions.
///
/// As upstream, the program is first converted into one expression tree per
/// output with [PSStackToTree]; the trees are then compiled into a flat
/// instruction list ("IR", a [Float64List]) which is run by a small virtual
/// machine ([PsJsCompiler.execute]) with a dense `switch` jump table. No
/// source code is generated or evaluated at runtime, which keeps the
/// implementation usable with every Dart compiler. When the program can't be
/// converted into trees (e.g. a stack depth depending on the inputs), the
/// direct stack-based interpreter [PSStackBasedInterpreter] is used instead.
///
/// The values are IEEE-754 doubles, booleans being represented as `1`/`0`,
/// and the integer operators follow the JavaScript semantics (`x | 0`
/// truncation to a signed 32-bit integer, `%` remainder, ...).
///
/// pdf.js also contains `wasm_compiler.js` (`wasm_compiler.dart`), which
/// compiles the same trees into a WebAssembly module instantiated at runtime
/// through the JavaScript `WebAssembly` API. `PDFFunctionFactory` prefers it
/// when `useWasm` is set and falls back to this evaluator on the VM or when
/// the compilation fails.
library;

import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'ast.dart';
import 'lexer.dart';

/// `(src, srcOffset, dest, destOffset) => void`, like the functions built by
/// `PDFFunctionFactory`.
typedef PostScriptJsFunction = void Function(
  List<num> src,
  int srcOffset,
  List<num> dest,
  int destOffset,
);

// Consecutive integers for a dense jump table in execute.
// 2-slot: ARG, CONST, IF, JUMP, SHIFT. 4-slot: STORE. All others: 1 slot.
abstract final class _OP {
  static const int arg = 0; // [ARG, idx]
  static const int constant = 1; // [CONST, val]
  static const int store =
      2; // [STORE, slot, min, max]  clamp(pop()) → mem[slot]
  static const int ifOp = 3; // [IF, target]  jump when top-of-stack === 0
  static const int jump = 4; // [JUMP, target]  unconditional
  static const int abs = 5;
  static const int neg = 6;
  static const int ceil = 7;
  static const int floor = 8;
  static const int round = 9; // floor(x + 0.5)
  static const int trunc = 10;
  static const int notB = 11; // boolean NOT
  static const int notN = 12; // bitwise NOT
  static const int sqrt = 13;
  static const int sin = 14; // degrees in/out
  static const int cos = 15;
  static const int ln = 16;
  static const int log10 = 17;
  static const int cvi = 18;
  static const int shift = 19; // [SHIFT, amount]  +ve = left, −ve = right
  // Binary ops: second below, first on top; result = second OP first.
  static const int add = 20;
  static const int sub = 21;
  static const int mul = 22;
  static const int div = 23; // 0 when divisor is 0
  static const int idiv = 24; // 0 when divisor is 0
  static const int mod = 25; // 0 when divisor is 0
  static const int pow = 26;
  static const int eq = 27;
  static const int ne = 28;
  static const int gt = 29;
  static const int ge = 30;
  static const int lt = 31;
  static const int le = 32;
  static const int and = 33;
  static const int or = 34;
  static const int xor = 35;
  static const int atan = 36; // atan2(second, first) → degrees [0, 360)
  static const int min = 37;
  static const int max = 38;
  // [TEE_TMP, slot]  peek top of stack → tmp[slot], leave on stack
  static const int teeTmp = 39;
  static const int loadTmp = 40; // [LOAD_TMP, slot]  push tmp[slot]
}

const double _degToRad = math.pi / 180;
const double _radToDeg = 180 / math.pi;

/// Same limit as `MAX_STACK_SIZE` in pdf.js `ast.js`.
const int _maxStackSize = 100;

/// JavaScript `ToInt32`, i.e. `value | 0`.
///
/// The results of the bitwise operators on these values are wrapped with
/// `toSigned(32)` too: compiled to JavaScript, Dart's `~`, `&`, `|` and `^`
/// produce *unsigned* 32-bit values.
int _toInt32(double value) {
  if (!value.isFinite) {
    return 0;
  }
  return value.truncate().toSigned(32);
}

/// `Math.log10`, exact for the powers of ten.
double _log10(double value) {
  final result = math.log(value) / math.ln10;
  if (result.isFinite) {
    final rounded = result.roundToDouble();
    if (rounded != result && math.pow(10, rounded) == value) {
      return rounded;
    }
  }
  return result;
}

/// The JavaScript `**` operator.
double _pow(double base, double exponent) {
  if (exponent.isInfinite && base.abs() == 1) {
    return double.nan;
  }
  return math.pow(base, exponent).toDouble();
}

/// `x << amount` / `x >> -amount` on signed 32-bit integers.
double _shift(int value, int amount) {
  if (amount > 0) {
    return (value << (amount & 31)).toSigned(32).toDouble();
  }
  if (amount < 0) {
    return (value >> (-amount & 31)).toDouble();
  }
  return value.toDouble();
}

double _clamp(double value, double min, double max) =>
    math.min(math.max(value, min), max);

class PsJsCompiler {
  PsJsCompiler(List<num> domain, List<num> range)
      : nIn = domain.length >> 1,
        nOut = range.length >> 1,
        range = [for (final value in range) value.toDouble()];

  // Safe because Dart isolates are single-threaded; grown when a program
  // needs more room (JS typed arrays silently ignore out-of-bounds writes,
  // Dart's throw).
  static Float64List _stack = Float64List(64);

  static Float64List _tmp = Float64List(64);

  final int nIn;
  final int nOut;
  final List<double> range;
  final List<double> ir = <double>[];
  // node → tmp slot index (CSE)
  final Map<PsNode, int> _tmpMap = LinkedHashMap<PsNode, int>.identity();
  int _nextTmp = 0;
  Set<PsNode> _shared = HashSet<PsNode>.identity();

  // The stack depth reached by the compiled code.
  int _sp = 0;
  int _maxSp = 0;

  /// The size of the value stack needed by the compiled program.
  int get maxStackDepth => _maxSp;

  /// The number of temporary slots needed by the compiled program.
  int get tmpCount => _nextTmp;

  void _push(int count) {
    _sp += count;
    if (_sp > _maxSp) {
      _maxSp = _sp;
    }
  }

  bool _compileNode(PsNode node) {
    if (_shared.contains(node)) {
      final cached = _tmpMap[node];
      if (cached != null) {
        ir.addAll([_OP.loadTmp.toDouble(), cached.toDouble()]);
        _push(1);
        return true;
      }
      if (!_compileNodeImpl(node)) {
        return false;
      }
      final slot = _nextTmp++;
      _tmpMap[node] = slot;
      ir.addAll([_OP.teeTmp.toDouble(), slot.toDouble()]);
      return true;
    }
    return _compileNodeImpl(node);
  }

  bool _compileNodeImpl(PsNode node) {
    switch (node) {
      case PsArgNode(:final index):
        ir.addAll([_OP.arg.toDouble(), index.toDouble()]);
        _push(1);
        return true;

      case PsConstNode(:final value):
        final double v;
        if (value is bool) {
          v = value ? 1 : 0;
        } else if (value is num) {
          v = value.toDouble();
        } else {
          return false;
        }
        ir.addAll([_OP.constant.toDouble(), v]);
        _push(1);
        return true;

      case PsUnaryNode():
        return _compileUnary(node);

      case PsBinaryNode():
        return _compileBinary(node);

      case PsTernaryNode():
        return _compileTernary(node);

      default:
        return false;
    }
  }

  bool _compileUnary(PsUnaryNode node) {
    final op = node.operator;
    final operand = node.argument;
    final valueType = _valueType(node);

    // cvr is a no-op — values are already f64.
    if (op == TOKEN.cvr) {
      return _compileNode(operand);
    }

    if (!_compileNode(operand)) {
      return false;
    }

    final int code;
    switch (op) {
      case TOKEN.abs:
        code = _OP.abs;
      case TOKEN.neg:
        code = _OP.neg;
      case TOKEN.ceiling:
        code = _OP.ceil;
      case TOKEN.floor:
        code = _OP.floor;
      case TOKEN.round:
        code = _OP.round;
      case TOKEN.truncate:
        code = _OP.trunc;
      case TOKEN.sqrt:
        code = _OP.sqrt;
      case TOKEN.sin:
        code = _OP.sin;
      case TOKEN.cos:
        code = _OP.cos;
      case TOKEN.ln:
        code = _OP.ln;
      case TOKEN.log:
        code = _OP.log10;
      case TOKEN.cvi:
        code = _OP.cvi;
      case TOKEN.not:
        if (valueType == PSValueType.boolean) {
          code = _OP.notB;
        } else if (valueType == PSValueType.number) {
          code = _OP.notN;
        } else {
          return false;
        }
      default:
        return false;
    }
    ir.add(code.toDouble());
    return true;
  }

  bool _compileBinary(PsBinaryNode node) {
    final op = node.operator;
    // In the Dart AST `left` is the operand below on the stack (`second`
    // upstream) and `right` the one on top (`first` upstream).
    final first = node.right;
    final second = node.left;

    // bitshift requires a constant shift amount.
    if (op == TOKEN.bitshift) {
      if (first is! PsConstNode) {
        return false;
      }
      final amount = first.value;
      if (amount is! num ||
          !amount.isFinite ||
          amount != amount.truncateToDouble()) {
        return false;
      }
      if (!_compileNode(second)) {
        return false;
      }
      ir.addAll([_OP.shift.toDouble(), amount.toDouble()]);
      return true;
    }

    if (!_compileNode(second)) {
      return false;
    }
    if (!_compileNode(first)) {
      return false;
    }

    final int code;
    switch (op) {
      case TOKEN.add:
        code = _OP.add;
      case TOKEN.sub:
        code = _OP.sub;
      case TOKEN.mul:
        code = _OP.mul;
      case TOKEN.div:
        code = _OP.div;
      case TOKEN.idiv:
        code = _OP.idiv;
      case TOKEN.mod:
        code = _OP.mod;
      case TOKEN.exp:
        code = _OP.pow;
      case TOKEN.eq:
        code = _OP.eq;
      case TOKEN.ne:
        code = _OP.ne;
      case TOKEN.gt:
        code = _OP.gt;
      case TOKEN.ge:
        code = _OP.ge;
      case TOKEN.lt:
        code = _OP.lt;
      case TOKEN.le:
        code = _OP.le;
      case TOKEN.and:
        code = _OP.and;
      case TOKEN.or:
        code = _OP.or;
      case TOKEN.xor:
        code = _OP.xor;
      case TOKEN.atan:
        code = _OP.atan;
      case TOKEN.min:
        code = _OP.min;
      case TOKEN.max:
        code = _OP.max;
      default:
        return false;
    }
    ir.add(code.toDouble());
    _sp--;
    return true;
  }

  bool _compileTernary(PsTernaryNode node) {
    if (!_compileNode(node.condition)) {
      return false;
    }

    ir.addAll([_OP.ifOp.toDouble(), 0]);
    _sp--;
    final ifPatch = ir.length - 1;
    final spBefore = _sp;

    // The shared values computed in a branch aren't available when the
    // other branch is taken, nor after the ternary: forget them (upstream
    // keeps them, reading uninitialized temporaries in such cases).
    final known = Set<PsNode>.identity()..addAll(_tmpMap.keys);
    void forgetBranchValues() =>
        _tmpMap.removeWhere((node, _) => !known.contains(node));

    if (!_compileNode(node.whenTrue)) {
      return false;
    }
    forgetBranchValues();

    ir.addAll([_OP.jump.toDouble(), 0]);
    final jumpPatch = ir.length - 1;

    ir[ifPatch] = ir.length.toDouble(); // IF jumps here on false
    _sp = spBefore;
    if (!_compileNode(node.whenFalse)) {
      return false;
    }
    forgetBranchValues();

    ir[jumpPatch] = ir.length.toDouble(); // JUMP lands here
    return true;
  }

  /// The type of the value computed by [node], like the `valueType` set by
  /// pdf.js' `PSStackToTree` (the Dart tree types `and`/`or`/`xor` as
  /// numbers even when both operands are booleans).
  static int _valueType(PsNode node) {
    switch (node) {
      case PsArgNode():
        return PSValueType.number;
      case PsConstNode(:final value):
        return value is bool ? PSValueType.boolean : PSValueType.number;
      case PsUnaryNode(:final operator, :final argument):
        return operator == TOKEN.not
            ? _valueType(argument)
            : PSValueType.number;
      case PsBinaryNode(:final operator, :final left, :final right):
        switch (operator) {
          case TOKEN.eq:
          case TOKEN.ne:
          case TOKEN.gt:
          case TOKEN.ge:
          case TOKEN.lt:
          case TOKEN.le:
            return PSValueType.boolean;
          case TOKEN.and:
          case TOKEN.or:
          case TOKEN.xor:
            final leftType = _valueType(left);
            return leftType == _valueType(right)
                ? leftType
                : PSValueType.unknown;
        }
        return PSValueType.number;
      case PsTernaryNode(:final whenTrue, :final whenFalse):
        final trueType = _valueType(whenTrue);
        return trueType == _valueType(whenFalse)
            ? trueType
            : PSValueType.unknown;
      default:
        return PSValueType.unknown;
    }
  }

  // Set the shared nodes: the non-atomic nodes referenced more than once.
  // arg/const are excluded — they are cheap to re-emit inline.
  static Set<PsNode> _markShared(List<PsNode> outputs) {
    final refCount = LinkedHashMap<PsNode, int>.identity();
    void visit(PsNode node) {
      if (node is PsArgNode || node is PsConstNode) {
        return;
      }
      final prev = refCount[node] ?? 0;
      refCount[node] = prev + 1;
      if (prev > 0) {
        return;
      }
      switch (node) {
        case PsUnaryNode(:final argument):
          visit(argument);
        case PsBinaryNode(:final left, :final right):
          visit(right);
          visit(left);
        case PsTernaryNode(:final condition, :final whenTrue, :final whenFalse):
          visit(condition);
          visit(whenTrue);
          visit(whenFalse);
        default:
          break;
      }
    }

    for (final output in outputs) {
      visit(output);
    }
    return HashSet<PsNode>.identity()
      ..addAll([
        for (final MapEntry(:key, :value) in refCount.entries)
          if (value > 1) key,
      ]);
  }

  Float64List? compile(PsProgram program) {
    if (nIn > _maxStackSize) {
      return null;
    }
    final outputs = PSStackToTree(nIn).convert(program);
    if (outputs == null || outputs.length < nOut) {
      return null;
    }
    _shared = _markShared(outputs);

    for (var i = 0; i < nOut; i++) {
      if (!_compileNode(outputs[i])) {
        return null;
      }
      final min = range[i * 2];
      final max = range[i * 2 + 1];
      ir.addAll([_OP.store.toDouble(), i.toDouble(), min, max]);
      _sp--;
    }

    if (_stack.length < _maxSp) {
      _stack = Float64List(_maxSp);
    }
    if (_tmp.length < _nextTmp) {
      _tmp = Float64List(_nextTmp);
    }
    return Float64List.fromList(ir);
  }

  static void execute(
    Float64List ir,
    List<num> src,
    int srcOffset,
    List<num> dest,
    int destOffset,
  ) {
    var ip = 0, sp = 0;
    final n = ir.length;
    final stack = _stack;
    final tmp = _tmp;

    while (ip < n) {
      switch (ir[ip++].toInt()) {
        case _OP.arg:
          stack[sp++] = src[srcOffset + ir[ip++].toInt()].toDouble();
        case _OP.constant:
          stack[sp++] = ir[ip++];
        case _OP.store:
          final slot = ir[ip++].toInt();
          final min = ir[ip++];
          final max = ir[ip++];
          dest[destOffset + slot] = _clamp(stack[--sp], min, max);
        case _OP.ifOp:
          final tgt = ir[ip++].toInt();
          if (stack[--sp] == 0) {
            ip = tgt;
          }
        case _OP.jump:
          ip = ir[ip].toInt();
        case _OP.abs:
          stack[sp - 1] = stack[sp - 1].abs();
        case _OP.neg:
          stack[sp - 1] = -stack[sp - 1];
        case _OP.ceil:
          stack[sp - 1] = stack[sp - 1].ceilToDouble();
        case _OP.floor:
          stack[sp - 1] = stack[sp - 1].floorToDouble();
        case _OP.round:
          stack[sp - 1] = (stack[sp - 1] + 0.5).floorToDouble();
        case _OP.trunc:
          stack[sp - 1] = stack[sp - 1].truncateToDouble();
        case _OP.notB:
          stack[sp - 1] = stack[sp - 1] != 0 ? 0 : 1;
        case _OP.notN:
          stack[sp - 1] = (~_toInt32(stack[sp - 1])).toSigned(32).toDouble();
        case _OP.sqrt:
          stack[sp - 1] = math.sqrt(stack[sp - 1]);
        case _OP.sin:
          stack[sp - 1] = math.sin(stack[sp - 1].remainder(360) * _degToRad);
        case _OP.cos:
          stack[sp - 1] = math.cos(stack[sp - 1].remainder(360) * _degToRad);
        case _OP.ln:
          stack[sp - 1] = math.log(stack[sp - 1]);
        case _OP.log10:
          stack[sp - 1] = _log10(stack[sp - 1]);
        case _OP.cvi:
          stack[sp - 1] = _toInt32(stack[sp - 1]).toDouble();
        case _OP.shift:
          final amt = ir[ip++].toInt();
          stack[sp - 1] = _shift(_toInt32(stack[sp - 1]), amt);
        case _OP.add:
          final b = stack[--sp];
          stack[sp - 1] += b;
        case _OP.sub:
          final b = stack[--sp];
          stack[sp - 1] -= b;
        case _OP.mul:
          final b = stack[--sp];
          stack[sp - 1] *= b;
        case _OP.div:
          final b = stack[--sp];
          stack[sp - 1] = b != 0 ? stack[sp - 1] / b : 0;
        case _OP.idiv:
          final b = stack[--sp];
          stack[sp - 1] = b != 0 ? (stack[sp - 1] / b).truncateToDouble() : 0;
        case _OP.mod:
          final b = stack[--sp];
          stack[sp - 1] = b != 0 ? stack[sp - 1].remainder(b) : 0;
        case _OP.pow:
          final b = stack[--sp];
          stack[sp - 1] = _pow(stack[sp - 1], b);
        case _OP.eq:
          final b = stack[--sp];
          stack[sp - 1] = stack[sp - 1] == b ? 1 : 0;
        case _OP.ne:
          final b = stack[--sp];
          stack[sp - 1] = stack[sp - 1] != b ? 1 : 0;
        case _OP.gt:
          final b = stack[--sp];
          stack[sp - 1] = stack[sp - 1] > b ? 1 : 0;
        case _OP.ge:
          final b = stack[--sp];
          stack[sp - 1] = stack[sp - 1] >= b ? 1 : 0;
        case _OP.lt:
          final b = stack[--sp];
          stack[sp - 1] = stack[sp - 1] < b ? 1 : 0;
        case _OP.le:
          final b = stack[--sp];
          stack[sp - 1] = stack[sp - 1] <= b ? 1 : 0;
        case _OP.and:
          final b = _toInt32(stack[--sp]);
          stack[sp - 1] = (_toInt32(stack[sp - 1]) & b).toSigned(32).toDouble();
        case _OP.or:
          final b = _toInt32(stack[--sp]);
          stack[sp - 1] = (_toInt32(stack[sp - 1]) | b).toSigned(32).toDouble();
        case _OP.xor:
          final b = _toInt32(stack[--sp]);
          stack[sp - 1] = (_toInt32(stack[sp - 1]) ^ b).toSigned(32).toDouble();
        case _OP.atan:
          final b = stack[--sp];
          final deg = math.atan2(stack[sp - 1], b) * _radToDeg;
          stack[sp - 1] = deg < 0 ? deg + 360 : deg;
        case _OP.min:
          final b = stack[--sp];
          stack[sp - 1] = math.min(stack[sp - 1], b);
        case _OP.max:
          final b = stack[--sp];
          stack[sp - 1] = math.max(stack[sp - 1], b);
        case _OP.teeTmp:
          tmp[ir[ip++].toInt()] = stack[sp - 1];
        case _OP.loadTmp:
          stack[sp++] = tmp[ir[ip++].toInt()];
      }
    }
  }
}

/// Direct stack-based interpreter for a parsed [PsProgram].
/// Used when [PSStackToTree] fails to optimize the AST.
///
/// As with the JavaScript typed array used upstream, reading outside of the
/// stack yields `NaN` and writing outside of it is ignored.
abstract final class PSStackBasedInterpreter {
  // Safe: Dart isolates are single-threaded.
  static final Float64List _stack = Float64List(100);

  static int _sp = 0;

  static double _get(int index) =>
      index >= 0 && index < _stack.length ? _stack[index] : double.nan;

  static void _set(int index, double value) {
    if (index >= 0 && index < _stack.length) {
      _stack[index] = value;
    }
  }

  static void _push(double v) {
    if (_sp < _stack.length) {
      _set(_sp++, v);
    }
  }

  static double _pop() => _get(--_sp);

  static double get _top => _get(_sp - 1);

  static set _top(double value) => _set(_sp - 1, value);

  static void _execOp(int op) {
    switch (op) {
      case TOKEN.trueToken:
        _push(1);
      case TOKEN.falseToken:
        _push(0);
      case TOKEN.abs:
        _top = _top.abs();
      case TOKEN.neg:
        _top = -_top;
      case TOKEN.ceiling:
        _top = _top.ceilToDouble();
      case TOKEN.floor:
        _top = _top.floorToDouble();
      case TOKEN.round:
        _top = (_top + 0.5).floorToDouble();
      case TOKEN.truncate:
        _top = _top.truncateToDouble();
      case TOKEN.sqrt:
        _top = math.sqrt(_top);
      case TOKEN.sin:
        _top = math.sin(_top.remainder(360) * _degToRad);
      case TOKEN.cos:
        _top = math.cos(_top.remainder(360) * _degToRad);
      case TOKEN.ln:
        _top = math.log(_top);
      case TOKEN.log:
        _top = _log10(_top);
      case TOKEN.cvi:
        _top = _toInt32(_top).toDouble();
      case TOKEN.cvr:
        break; // values are already f64
      case TOKEN.not:
        final v = _top;
        _top =
            v == 0 || v == 1 ? 1 - v : (~_toInt32(v)).toSigned(32).toDouble();
      case TOKEN.add:
        final b = _pop();
        _top = _top + b;
      case TOKEN.sub:
        final b = _pop();
        _top = _top - b;
      case TOKEN.mul:
        final b = _pop();
        _top = _top * b;
      case TOKEN.div:
        final b = _pop();
        _top = b != 0 ? _top / b : 0;
      case TOKEN.idiv:
        final b = _pop();
        _top = b != 0 ? (_top / b).truncateToDouble() : 0;
      case TOKEN.mod:
        final b = _pop();
        _top = b != 0 ? _top.remainder(b) : 0;
      case TOKEN.exp:
        final b = _pop();
        _top = _pow(_top, b);
      case TOKEN.atan:
        // Stack: [..., dy, dx] — dx on top.
        final dx = _pop();
        final deg = math.atan2(_top, dx) * _radToDeg;
        _top = deg < 0 ? deg + 360 : deg;
      case TOKEN.eq:
        final b = _pop();
        _top = _top == b ? 1 : 0;
      case TOKEN.ne:
        final b = _pop();
        _top = _top != b ? 1 : 0;
      case TOKEN.gt:
        final b = _pop();
        _top = _top > b ? 1 : 0;
      case TOKEN.ge:
        final b = _pop();
        _top = _top >= b ? 1 : 0;
      case TOKEN.lt:
        final b = _pop();
        _top = _top < b ? 1 : 0;
      case TOKEN.le:
        final b = _pop();
        _top = _top <= b ? 1 : 0;
      case TOKEN.and:
        final b = _toInt32(_pop());
        _top = (_toInt32(_top) & b).toSigned(32).toDouble();
      case TOKEN.or:
        final b = _toInt32(_pop());
        _top = (_toInt32(_top) | b).toSigned(32).toDouble();
      case TOKEN.xor:
        final b = _toInt32(_pop());
        _top = (_toInt32(_top) ^ b).toSigned(32).toDouble();
      case TOKEN.bitshift:
        final amt = _toInt32(_pop());
        final v = _toInt32(_top);
        _top = _shift(v, amt);
      case TOKEN.min:
        final b = _pop();
        _top = math.min(_top, b);
      case TOKEN.max:
        final b = _pop();
        _top = math.max(_top, b);
      case TOKEN.dup:
        _push(_top);
      case TOKEN.exch:
        final a = _pop();
        final b = _pop();
        _push(a);
        _push(b);
      case TOKEN.pop:
        _sp--;
      case TOKEN.copy:
        final n = _truncToInt(_pop());
        final base = _sp - n;
        for (var k = 0; k < n; k++) {
          _push(_get(base + k));
        }
      case TOKEN.index:
        final i = _truncToInt(_pop());
        _push(_get(_sp - 1 - i));
      case TOKEN.roll:
        // Rotate top n elements by j positions toward the top.
        final j = _truncToInt(_pop());
        final n = _truncToInt(_pop());
        if (n > 1 && j != 0) {
          final mod = ((j % n) + n) % n;
          if (mod != 0) {
            final base = _sp - n;
            final sub = [for (var k = base; k < _sp; k++) _get(k)];
            for (var k = 0; k < n; k++) {
              _set(base + k, sub[(k - mod + n) % n]);
            }
          }
        }
    }
  }

  /// `Math.trunc` for the stack operators' counts (`NaN` counts as `0`).
  static int _truncToInt(double value) {
    if (value.isNaN) {
      return 0;
    }
    if (value.isInfinite) {
      return value > 0 ? _stack.length : -_stack.length;
    }
    return value.truncate();
  }

  static void _execBlock(List<PsNode> instructions) {
    for (final instr in instructions) {
      switch (instr) {
        case PsNumber(:final value):
          _push(value);
        case PsOperator(:final operator):
          _execOp(operator);
        case PsIf(:final body):
          if (_pop() != 0) {
            _execBlock(body.children);
          }
        case PsIfElse(:final thenBody, :final elseBody):
          if (_pop() != 0) {
            _execBlock(thenBody.children);
          } else {
            _execBlock(elseBody.children);
          }
        default:
          break;
      }
    }
  }

  /// [domain] and [range] are flat `[min0, max0, …]` arrays.
  static PostScriptJsFunction build(
    PsProgram program,
    List<num> domain,
    List<num> range,
  ) {
    final nIn = domain.length >> 1;
    final nOut = range.length >> 1;
    final instructions = program.children;
    final ranges = [for (final value in range) value.toDouble()];
    return (src, srcOffset, dest, destOffset) {
      _sp = 0;
      for (var i = 0; i < nIn; i++) {
        _push(src[srcOffset + i].toDouble());
      }
      _execBlock(instructions);
      // Outputs: first at bottom, last at top.
      final base = _sp - nOut;
      for (var i = 0; i < nOut; i++) {
        final v = base + i >= 0 ? _get(base + i) : 0.0;
        // Upstream calls `MathClamp(range[i * 2 + 1], range[i * 2], v)`,
        // with the arguments in the wrong order (the lower bound is then
        // never applied); clamp the value as the compiled code does.
        dest[destOffset + i] = _clamp(v, ranges[i * 2], ranges[i * 2 + 1]);
      }
    };
  }
}

/// Tries [PSStackToTree]-optimized IR first; falls back to direct
/// interpreter.
///
/// [domain] and [range] are flat `[min0, max0, …]` arrays.
PostScriptJsFunction buildPostScriptJsFunction(
  String source,
  List<num> domain,
  List<num> range, {
  bool forceInterpreter = false,
}) {
  final program = parsePostScriptFunction(source);
  final ir =
      forceInterpreter ? null : PsJsCompiler(domain, range).compile(program);
  if (ir != null) {
    return (src, srcOffset, dest, destOffset) {
      PsJsCompiler.execute(ir, src, srcOffset, dest, destOffset);
    };
  }
  // Fall back to direct interpreter.
  return PSStackBasedInterpreter.build(program, domain, range);
}
