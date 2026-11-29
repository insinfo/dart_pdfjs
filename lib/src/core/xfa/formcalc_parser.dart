// Copyright 2021 Mozilla Foundation
//
// Licensed under the Apache License, Version 2.0.

import '../../shared/js_compat.dart';
import 'formcalc_lexer.dart';

/// Error messages raised by the FormCalc [Parser].
///
/// The messages are identical to pdf.js. Field names that collide with Dart
/// reserved words (`for`, `if`, `var`, `while`) carry a `Decl` suffix.
abstract final class Errors {
  static const String assignment = 'Invalid token in assignment.';
  static const String block = 'Invalid token in do ... end declaration.';
  static const String elseif = 'Invalid elseif declaration.';
  static const String forDecl = 'Invalid token in for ... endfor declaration.';
  static const String foreach =
      'Invalid token in foreach ... endfor declaration.';
  static const String func = 'Invalid token in func declaration.';
  static const String ifDecl = 'Invalid token if ... endif declaration.';
  static const String index = 'Invalid token in index.';
  static const String params = 'Invalid token in parameter list.';
  static const String varDecl = 'Invalid token in var declaration.';
  static const String whileDecl =
      'Invalid token while ... endwhile declaration.';
}

/// Error thrown when FormCalc source code cannot be parsed.
class FormCalcParserError implements Exception {
  const FormCalcParserError(this.message);

  final String message;

  @override
  String toString() => 'FormCalcParserError: $message';
}

const Set<String> _builtins = {
  // Arithmetic.
  'abs',
  'avg',
  'ceil',
  'count',
  'floor',
  'max',
  'min',
  'mod',
  'round',
  'sum',
  // Date and time.
  'date',
  'date2num',
  'datefmt',
  'isodate2num',
  'isotime2num',
  'localdatefmt',
  'localtimefmt',
  'num2date',
  'num2gmtime',
  'num2time',
  'time',
  'time2num',
  'timefmt',
  // Financial.
  'apr',
  'cterm',
  'fv',
  'ipmt',
  'npv',
  'pmt',
  'ppmt',
  'pv',
  'rate',
  'term',
  // Logical.
  'choose',
  'exists',
  'hasvalue',
  'oneof',
  'within',
  // String.
  'at',
  'concat',
  'decode',
  'encode',
  'format',
  'left',
  'len',
  'lower',
  'ltrim',
  'parse',
  'replace',
  'right',
  'rtrim',
  'space',
  'str',
  'stuff',
  'substr',
  'uuid',
  'upper',
  'wordnum',
  // Url.
  'get',
  'post',
  'put',
  // Miscellaneous.
  'eval',
  'ref',
  'unitvalue',
  'unittype',
  // Undocumented.
  'acos',
  'asin',
  'atan',
  'cos',
  'deg2rad',
  'exp',
  'log',
  'pi',
  'pow',
  'rad2deg',
  'sin',
  'sqrt',
  'tan',
};

const bool _ltr = true;
const bool _rtl = false;

// JavaScript value semantics used when folding constant expressions. Operands
// are either doubles (from `toNumber`) or comparables (`String` or `null`).

/// JavaScript abstract relational comparison (`x < y`): returns `null` when
/// the result is `undefined` (a `NaN` was involved).
bool? _jsLessThan(Object? x, Object? y) {
  if (x is String && y is String) {
    return x.compareTo(y) < 0;
  }
  final a = jsToNumber(x);
  final b = jsToNumber(y);
  if (a.isNaN || b.isNaN) {
    return null;
  }
  return a < b;
}

bool _jsStrictEquals(Object? x, Object? y) {
  if (x is num && y is num) {
    return x.toDouble() == y.toDouble();
  }
  if (x is num || y is num) {
    return false;
  }
  return x == y;
}

double _flag(bool value) => value ? 1 : 0;

class _Operator {
  const _Operator({
    required this.id,
    required this.prec,
    required this.assoc,
    required this.nargs,
    this.repr,
    this.unary,
    this.binary,
  });

  final int id;
  final int prec;
  final bool assoc;
  final int nargs;
  final String? repr;
  final double Function(double x)? unary;
  final double Function(Object? x, Object? y)? binary;
}

abstract final class _Operators {
  static const dot =
      _Operator(id: 0, prec: 0, assoc: _rtl, nargs: 0, repr: '.');
  static const dotDot =
      _Operator(id: 1, prec: 0, assoc: _rtl, nargs: 0, repr: '..');
  static const dotHash =
      _Operator(id: 2, prec: 0, assoc: _rtl, nargs: 0, repr: '.#');

  // The id intentionally matches pdf.js (it shares the value of `dotDot`).
  static const call = _Operator(id: 1, prec: 1, assoc: _ltr, nargs: 0);

  // Unary operators.
  static final minus = _Operator(
    id: 4,
    nargs: 1,
    prec: 2,
    assoc: _rtl,
    repr: '-',
    unary: (x) => -x,
  );
  static final plus = _Operator(
    id: 5,
    nargs: 1,
    prec: 2,
    assoc: _rtl,
    repr: '+',
    unary: (x) => x,
  );
  static final not = _Operator(
    id: 6,
    nargs: 1,
    prec: 2,
    assoc: _rtl,
    repr: '!',
    unary: (x) => _flag(!jsTruthy(x)),
  );

  static final mul = _Operator(
    id: 7,
    nargs: 2,
    prec: 3,
    assoc: _ltr,
    repr: '*',
    binary: (x, y) => jsToNumber(x) * jsToNumber(y),
  );
  static final div = _Operator(
    id: 8,
    nargs: 2,
    prec: 3,
    assoc: _ltr,
    repr: '/',
    binary: (x, y) => jsToNumber(x) / jsToNumber(y),
  );

  static final add = _Operator(
    id: 9,
    nargs: 2,
    prec: 4,
    assoc: _ltr,
    repr: '+',
    binary: (x, y) => jsToNumber(x) + jsToNumber(y),
  );
  static final sub = _Operator(
    id: 10,
    nargs: 2,
    prec: 4,
    assoc: _ltr,
    repr: '-',
    binary: (x, y) => jsToNumber(x) - jsToNumber(y),
  );

  static final lt = _Operator(
    id: 11,
    nargs: 2,
    prec: 5,
    assoc: _ltr,
    repr: '<',
    binary: (x, y) => _flag(_jsLessThan(x, y) ?? false),
  );
  static final le = _Operator(
    id: 12,
    nargs: 2,
    prec: 5,
    assoc: _ltr,
    repr: '<=',
    // `x <= y` is `!(y < x)` unless the comparison is undefined.
    binary: (x, y) {
      final r = _jsLessThan(y, x);
      return _flag(r != null && !r);
    },
  );
  static final gt = _Operator(
    id: 13,
    nargs: 2,
    prec: 5,
    assoc: _ltr,
    repr: '>',
    binary: (x, y) => _flag(_jsLessThan(y, x) ?? false),
  );
  static final ge = _Operator(
    id: 14,
    nargs: 2,
    prec: 5,
    assoc: _ltr,
    repr: '>=',
    binary: (x, y) {
      final r = _jsLessThan(x, y);
      return _flag(r != null && !r);
    },
  );

  static final eq = _Operator(
    id: 15,
    nargs: 2,
    prec: 6,
    assoc: _ltr,
    repr: '===',
    binary: (x, y) => _flag(_jsStrictEquals(x, y)),
  );
  static final ne = _Operator(
    id: 16,
    nargs: 2,
    prec: 6,
    assoc: _ltr,
    repr: '!==',
    binary: (x, y) => _flag(!_jsStrictEquals(x, y)),
  );

  static final and = _Operator(
    id: 17,
    nargs: 2,
    prec: 7,
    assoc: _ltr,
    repr: '&&',
    binary: (x, y) => _flag(jsTruthy(x) && jsTruthy(y)),
  );

  static final or = _Operator(
    id: 18,
    nargs: 2,
    prec: 8,
    assoc: _ltr,
    repr: '||',
    binary: (x, y) => _flag(jsTruthy(x) || jsTruthy(y)),
  );

  // Not real operators.
  static const paren = _Operator(id: 19, prec: 9, assoc: _rtl, nargs: 0);
  static const subscript = _Operator(id: 20, prec: 9, assoc: _rtl, nargs: 0);
}

const bool _operator = true;
const bool _operand = false;

/// The result of a parsing step: the first token that was not consumed (or
/// `null` when the construct consumed its terminator) and the parsed node.
typedef ParseResult = (Token?, Leaf?);

// How it works...
//
// There is two stacks: one for operands and one for operators.
// Each time an operand is met (number, identifier, ...),
// it's pushed on operands stack.
// Unary operators such as + or - are guessed according to the last pushed
// thing:
// for example, if an operand has been push then a '-' is a subtraction
// but if an operator has been push (e.g. '*') then a '-' is the negate
// operation ('... * - ...' can't be a subtraction).
// Each time an operator is met its precedence is compared with the one of the
// operator on top of operators stack:
//  - if top has precedence on operator then top is applied to the operands
//    on their stack;
//  - else just push the operator.
// For example: 1 + 2 * 3
//  round 1: operands: [1], operators: []
//  round 2: operands: [1], operators: [+]
//  round 3: operands: [1, 2], operators: [+]
//
//  + has not the precedence on *
//  round 4: operands: [1, 2], operators: [+, *]
//  round 5: operands: [1, 2, 3], operators: [+, *]
// no more token: apply operators on operands:
//  round 6: operands: [1, 6], operators: [+]
//  round 7: operands: [7], operators: []
// Parenthesis are treated like an operator with no precedence on the real ones.
// As a consequence, any operation is done before this fake one and when
// a right parenthesis is met then we can apply operators to operands
// until the opening parenthesis is met.
//
class SimpleExprParser {
  SimpleExprParser(this.lexer);

  final Lexer lexer;
  final List<Leaf> operands = [];
  final List<_Operator> operators = [];
  bool last = _operator;

  void reset() {
    operands.clear();
    operators.clear();
    last = _operator;
  }

  (Token, Leaf?) parse([Token? token]) {
    var tok = token ?? lexer.next();

    while (true) {
      // Token ids (see formcalc_lexer.dart) are consecutive in order
      // to have switch table with no holes.
      switch (tok.id) {
        case TOKEN.and:
          if (last == _operand) {
            pushOperator(_Operators.and);
            break;
          }
          return (tok, getNode());
        case TOKEN.divide:
          if (last == _operand) {
            pushOperator(_Operators.div);
            break;
          }
          return (tok, getNode());
        case TOKEN.dot:
          if (last == _operand) {
            pushOperator(_Operators.dot);
            break;
          }
          return (tok, getNode());
        case TOKEN.dotDot:
          if (last == _operand) {
            pushOperator(_Operators.dotDot);
            break;
          }
          return (tok, getNode());
        case TOKEN.dotHash:
          if (last == _operand) {
            pushOperator(_Operators.dotHash);
            break;
          }
          return (tok, getNode());
        case TOKEN.dotStar:
          if (last == _operand) {
            pushOperator(_Operators.dot);
            pushOperand(AstEveryOccurence());
            break;
          }
          return (tok, getNode());
        case TOKEN.eq:
          if (last == _operand) {
            pushOperator(_Operators.eq);
            break;
          }
          return (tok, getNode());
        case TOKEN.ge:
          if (last == _operand) {
            pushOperator(_Operators.ge);
            break;
          }
          return (tok, getNode());
        case TOKEN.gt:
          if (last == _operand) {
            pushOperator(_Operators.gt);
            break;
          }
          return (tok, getNode());
        case TOKEN.le:
          if (last == _operand) {
            pushOperator(_Operators.le);
            break;
          }
          return (tok, getNode());
        case TOKEN.leftBracket:
          if (last == _operand) {
            flushWithOperator(_Operators.subscript);
            final operand = operands.removeLast();
            final index = SimpleExprParser.parseIndex(lexer);
            operands.add(AstSubscript(operand, index));
            last = _operand;
            break;
          }
          return (tok, getNode());
        case TOKEN.leftParen:
          if (last == _operand) {
            final lastOperand = operands.last;
            if (lastOperand is! AstIdentifier) {
              return (tok, getNode());
            }
            lastOperand.toLowerCase();
            final name = lastOperand.id;

            flushWithOperator(_Operators.call);
            final callee = operands.removeLast();
            final params = SimpleExprParser.parseParams(lexer);

            if (callee is AstIdentifier && _builtins.contains(name)) {
              operands.add(AstBuiltinCall(name, params));
            } else {
              operands.add(AstCall(callee, params));
            }

            last = _operand;
          } else {
            operators.add(_Operators.paren);
            last = _operator;
          }
          break;
        case TOKEN.lt:
          if (last == _operand) {
            pushOperator(_Operators.lt);
            break;
          }
          return (tok, getNode());
        case TOKEN.minus:
          if (last == _operator) {
            pushOperator(_Operators.minus);
          } else {
            pushOperator(_Operators.sub);
          }
          break;
        case TOKEN.ne:
          if (last == _operand) {
            pushOperator(_Operators.ne);
            break;
          }
          return (tok, getNode());
        case TOKEN.not:
          // Kept identical to pdf.js, which only accepts `not` after an
          // operand.
          if (last == _operand) {
            pushOperator(_Operators.not);
            break;
          }
          return (tok, getNode());
        case TOKEN.nullToken:
          if (last == _operator) {
            pushOperand(AstNull());
            break;
          }
          return (tok, getNode());
        case TOKEN.number:
          if (last == _operator) {
            pushOperand(AstNumber((tok.value! as num).toDouble()));
            break;
          }
          return (tok, getNode());
        case TOKEN.or:
          if (last == _operand) {
            pushOperator(_Operators.or);
            break;
          }
          return (tok, getNode());
        case TOKEN.plus:
          if (last == _operator) {
            pushOperator(_Operators.plus);
          } else {
            pushOperator(_Operators.add);
          }
          break;
        case TOKEN.rightBracket:
          if (!flushUntil(_Operators.subscript.id)) {
            return (tok, getNode());
          }
          break;
        case TOKEN.rightParen:
          if (!flushUntil(_Operators.paren.id)) {
            return (tok, getNode());
          }
          break;
        case TOKEN.string:
          if (last == _operator) {
            pushOperand(AstString(tok.value! as String));
            break;
          }
          return (tok, getNode());
        case TOKEN.thisToken:
          if (last == _operator) {
            pushOperand(AstThis());
            break;
          }
          return (tok, getNode());
        case TOKEN.times:
          if (last == _operand) {
            pushOperator(_Operators.mul);
            break;
          }
          return (tok, getNode());
        case TOKEN.identifier:
          if (last == _operator) {
            pushOperand(AstIdentifier(tok.value! as String));
            break;
          }
          return (tok, getNode());
        default:
          return (tok, getNode());
      }
      tok = lexer.next();
    }
  }

  static List<Leaf> parseParams(Lexer lexer) {
    final parser = SimpleExprParser(lexer);
    final params = <Leaf>[];
    while (true) {
      final (tok, param) = parser.parse();
      if (param != null) {
        params.add(param);
      }
      if (tok.id == TOKEN.rightParen) {
        return params;
      } else if (tok.id != TOKEN.comma) {
        throw const FormCalcParserError(Errors.params);
      }
      parser.reset();
    }
  }

  static Leaf parseIndex(Lexer lexer) {
    var tok = lexer.next();
    if (tok.id == TOKEN.times) {
      tok = lexer.next();
      if (tok.id != TOKEN.rightBracket) {
        throw const FormCalcParserError(Errors.index);
      }
      return AstEveryOccurence();
    }
    final (token, expr) = SimpleExprParser(lexer).parse(tok);
    if (token.id != TOKEN.rightBracket || expr == null) {
      throw const FormCalcParserError(Errors.index);
    }
    return expr;
  }

  void pushOperator(_Operator op) {
    flushWithOperator(op);
    operators.add(op);
    last = _operator;
  }

  void pushOperand(Leaf op) {
    operands.add(op);
    last = _operand;
  }

  void operate(_Operator op) {
    if (op.nargs == 1) {
      final arg = operands.removeLast();
      operands.add(AstUnaryOperator.getOperatorOrValue(op, arg));
    } else {
      final arg2 = operands.removeLast();
      final arg1 = operands.removeLast();
      operands.add(AstBinaryOperator.getOperatorOrValue(op, arg1, arg2));
    }
  }

  void flushWithOperator(_Operator op) {
    while (operators.isNotEmpty) {
      final top = operators.last;
      if (top.id >= 0 && SimpleExprParser._checkPrecedence(top, op)) {
        operators.removeLast();
        operate(top);
        continue;
      }
      return;
    }
  }

  void flush() {
    while (operators.isNotEmpty) {
      operate(operators.removeLast());
    }
  }

  bool flushUntil(int id) {
    while (operators.isNotEmpty) {
      final op = operators.removeLast();
      if (op.id == id) {
        return true;
      }
      operate(op);
    }
    return false;
  }

  Leaf? getNode() {
    flush();
    return operands.isEmpty ? null : operands.removeLast();
  }

  static bool _checkPrecedence(_Operator left, _Operator right) =>
      left.prec < right.prec || (left.prec == right.prec && left.assoc == _ltr);
}

/// Base class of every FormCalc AST node.
abstract class Leaf {
  /// Returns a JSON-like representation of the node (used for debugging and
  /// by the tests).
  Object? dump();

  bool isSomPredicate() => false;

  bool isDotExpression() => false;

  bool isConstant() => false;

  double toNumber() => 0;

  Object? toComparable() => null;
}

class AstCall extends Leaf {
  AstCall(this.callee, this.params);

  final Leaf callee;
  final List<Leaf> params;

  @override
  Object? dump() => {
        'callee': callee.dump(),
        'params': [for (final x in params) x.dump()],
      };
}

class AstBuiltinCall extends Leaf {
  AstBuiltinCall(this.id, this.params);

  final String id;
  final List<Leaf> params;

  @override
  Object? dump() => {
        'builtin': id,
        'params': [for (final x in params) x.dump()],
      };
}

class AstSubscript extends Leaf {
  AstSubscript(this.operand, this.index);

  final Leaf operand;
  final Leaf index;

  @override
  Object? dump() => {
        'operand': operand.dump(),
        'index': index.dump(),
      };
}

class AstBinaryOperator extends Leaf {
  AstBinaryOperator(this.id, this.left, this.right, this.repr);

  final int id;
  final Leaf left;
  final Leaf right;
  final String? repr;

  @override
  Object? dump() => {
        'operator': repr,
        'left': left.dump(),
        'right': right.dump(),
      };

  @override
  bool isDotExpression() =>
      _Operators.dot.id <= id && id <= _Operators.dotHash.id;

  @override
  bool isSomPredicate() =>
      isDotExpression() ||
      (_Operators.lt.id <= id &&
          id <= _Operators.or.id &&
          ((left.isDotExpression() && right.isConstant()) ||
              (left.isConstant() && right.isDotExpression()) ||
              (left.isDotExpression() && right.isDotExpression())));

  static Leaf getOperatorOrValue(_Operator operator, Leaf left, Leaf right) {
    if (!left.isConstant() || !right.isConstant()) {
      return AstBinaryOperator(operator.id, left, right, operator.repr);
    }

    if (_Operators.lt.id <= operator.id &&
        operator.id <= _Operators.ne.id &&
        left is! AstNumber &&
        right is! AstNumber) {
      return AstNumber(
        operator.binary!(left.toComparable(), right.toComparable()),
      );
    }

    return AstNumber(operator.binary!(left.toNumber(), right.toNumber()));
  }
}

class AstUnaryOperator extends Leaf {
  AstUnaryOperator(this.id, this.arg, this.repr);

  final int id;
  final Leaf arg;
  final String? repr;

  @override
  Object? dump() => {
        'operator': repr,
        'arg': arg.dump(),
      };

  static Leaf getOperatorOrValue(_Operator operator, Leaf arg) {
    if (!arg.isConstant()) {
      return AstUnaryOperator(operator.id, arg, operator.repr);
    }

    return AstNumber(operator.unary!(arg.toNumber()));
  }
}

class AstNumber extends Leaf {
  AstNumber(this.number);

  final double number;

  @override
  Object? dump() => number;

  @override
  bool isConstant() => true;

  @override
  double toNumber() => number;
}

class AstString extends Leaf {
  AstString(this.str);

  final String str;

  @override
  Object? dump() => str;

  @override
  bool isConstant() => true;

  @override
  double toNumber() => !jsStringToNumber(str).isNaN ? jsParseFloat(str) : 0;

  @override
  Object? toComparable() => str;
}

class AstThis extends Leaf {
  @override
  Object? dump() => {'special': 'this'};
}

class AstIdentifier extends Leaf {
  AstIdentifier(this.id);

  String id;

  @override
  Object? dump() => {'id': id};

  void toLowerCase() {
    id = id.toLowerCase();
  }
}

class AstNull extends Leaf {
  @override
  Object? dump() => {'special': null};

  @override
  bool isConstant() => true;

  @override
  Object? toComparable() => null;
}

/// The `*` occurrence selector (`a.*` or `a[*]`).
///
/// In pdf.js this class does not extend `Leaf`; here it does so that it can be
/// stored with the other operands. It is never constant, so it can't take part
/// in constant folding.
class AstEveryOccurence extends Leaf {
  @override
  Object? dump() => {'special': '*'};
}

class VarDecl extends Leaf {
  VarDecl(this.id, this.expr);

  final String id;
  final Leaf? expr;

  @override
  Object? dump() => {
        'var': id,
        'expr': expr?.dump(),
      };
}

class Assignment extends Leaf {
  Assignment(this.id, this.expr);

  final String id;
  final Leaf? expr;

  @override
  Object? dump() => {
        'assignment': id,
        'expr': expr?.dump(),
      };
}

class FuncDecl extends Leaf {
  FuncDecl(this.id, this.params, this.body);

  final String id;
  final List<String> params;
  final ExprList body;

  @override
  Object? dump() => {
        'func': id,
        'params': params,
        'body': body.dump(),
      };
}

class IfDecl extends Leaf {
  IfDecl(this.condition, this.then, this.elseif, this.elseClause);

  final Leaf? condition;
  final ExprList then;
  final List<ElseIfDecl>? elseif;
  final ExprList? elseClause;

  @override
  Object? dump() => {
        'decl': 'if',
        'condition': condition?.dump(),
        'then': then.dump(),
        'elseif': elseif == null ? null : [for (final x in elseif!) x.dump()],
        'else': elseClause?.dump(),
      };
}

class ElseIfDecl extends Leaf {
  ElseIfDecl(this.condition, this.then);

  final Leaf? condition;
  final ExprList then;

  @override
  Object? dump() => {
        'decl': 'elseif',
        'condition': condition?.dump(),
        'then': then.dump(),
      };
}

class WhileDecl extends Leaf {
  WhileDecl(this.condition, this.body);

  final Leaf? condition;
  final ExprList body;

  @override
  Object? dump() => {
        'decl': 'while',
        'condition': condition?.dump(),
        'body': body.dump(),
      };
}

class ForDecl extends Leaf {
  ForDecl(this.assignment, this.upto, this.end, this.step, this.body);

  final Leaf assignment;
  final bool upto;
  final Leaf? end;
  final Leaf? step;
  final ExprList body;

  @override
  Object? dump() => {
        'decl': 'for',
        'assignment': assignment.dump(),
        'type': upto ? 'upto' : 'downto',
        'end': end?.dump(),
        'step': step?.dump(),
        'body': body.dump(),
      };
}

class ForeachDecl extends Leaf {
  ForeachDecl(this.id, this.params, this.body);

  final String id;
  final List<Leaf> params;
  final ExprList body;

  @override
  Object? dump() => {
        'decl': 'foreach',
        'id': id,
        'params': [for (final x in params) x.dump()],
        'body': body.dump(),
      };
}

class BlockDecl extends Leaf {
  BlockDecl(this.body);

  final ExprList body;

  @override
  Object? dump() => {
        'decl': 'block',
        'body': body.dump(),
      };
}

class ExprList extends Leaf {
  ExprList(this.expressions);

  final List<Leaf> expressions;

  @override
  List<Object?> dump() => [for (final x in expressions) x.dump()];
}

class BreakDecl extends Leaf {
  @override
  Object? dump() => {'special': 'break'};
}

class ContinueDecl extends Leaf {
  @override
  Object? dump() => {'special': 'continue'};
}

/// Parser for XFA FormCalc scripts.
class Parser {
  Parser(String code) : lexer = Lexer(code);

  final Lexer lexer;

  ExprList parse() {
    final (tok, decls) = parseExprList();
    if (tok == null || tok.id != TOKEN.eof) {
      throw const FormCalcParserError('Invalid token in Form code');
    }
    return decls;
  }

  (Token?, ExprList) parseExprList() {
    final expressions = <Leaf>[];
    Token? tok;
    while (true) {
      final (next, expr) = parseExpr(tok);
      tok = next;
      if (expr == null) {
        return (tok, ExprList(expressions));
      }
      expressions.add(expr);
    }
  }

  ParseResult parseExpr(Token? tok) {
    tok ??= lexer.next();
    switch (tok.id) {
      case TOKEN.identifier:
        return parseAssigmentOrExpr(tok);
      case TOKEN.breakToken:
        return (null, BreakDecl());
      case TOKEN.continueToken:
        return (null, ContinueDecl());
      case TOKEN.doToken:
        return parseBlock();
      case TOKEN.forToken:
        return parseFor();
      case TOKEN.foreach:
        return parseForeach();
      case TOKEN.func:
        return parseFuncDecl();
      case TOKEN.ifToken:
        return parseIf();
      case TOKEN.varToken:
        return parseVarDecl();
      case TOKEN.whileToken:
        return parseWhile();
      default:
        return parseSimpleExpr(tok);
    }
  }

  ParseResult parseAssigmentOrExpr(Token tok) {
    final savedTok = tok;

    tok = lexer.next();
    if (tok.id == TOKEN.assign) {
      final (tok1, expr) = parseSimpleExpr();
      return (tok1, Assignment(savedTok.value! as String, expr));
    }

    final parser = SimpleExprParser(lexer);
    parser.pushOperand(AstIdentifier(savedTok.value! as String));

    return parser.parse(tok);
  }

  ParseResult parseBlock() {
    final (tok1, body) = parseExprList();

    final tok = tok1 ?? lexer.next();
    if (tok.id != TOKEN.end) {
      throw const FormCalcParserError(Errors.block);
    }

    return (null, BlockDecl(body));
  }

  ParseResult parseVarDecl() {
    // 'var' Identifier ('=' SimpleExpression)?
    var tok = lexer.next();
    if (tok.id != TOKEN.identifier) {
      throw const FormCalcParserError(Errors.varDecl);
    }

    final identifier = tok.value! as String;

    tok = lexer.next();
    if (tok.id != TOKEN.assign) {
      return (tok, VarDecl(identifier, null));
    }

    final (tok1, expr) = parseSimpleExpr();
    return (tok1, VarDecl(identifier, expr));
  }

  ParseResult parseFuncDecl() {
    // 'func' Identifier ParameterList 'do' ExpressionList 'endfunc'.
    var tok = lexer.next();
    if (tok.id != TOKEN.identifier) {
      throw const FormCalcParserError(Errors.func);
    }

    final identifier = tok.value! as String;
    final params = parseParamList();

    tok = lexer.next();
    if (tok.id != TOKEN.doToken) {
      throw const FormCalcParserError(Errors.func);
    }

    final (tok1, body) = parseExprList();

    tok = tok1 ?? lexer.next();
    if (tok.id != TOKEN.endfunc) {
      throw const FormCalcParserError(Errors.func);
    }

    return (null, FuncDecl(identifier, params, body));
  }

  List<String> parseParamList() {
    // '(' Identifier * ')'.
    final params = <String>[];

    var tok = lexer.next();
    if (tok.id != TOKEN.leftParen) {
      throw const FormCalcParserError(Errors.func);
    }

    tok = lexer.next();
    if (tok.id == TOKEN.rightParen) {
      return params;
    }

    while (true) {
      if (tok.id != TOKEN.identifier) {
        throw const FormCalcParserError(Errors.func);
      }
      params.add(tok.value! as String);
      tok = lexer.next();
      if (tok.id == TOKEN.rightParen) {
        return params;
      }
      if (tok.id != TOKEN.comma) {
        throw const FormCalcParserError(Errors.func);
      }
      tok = lexer.next();
    }
  }

  (Token, Leaf?) parseSimpleExpr([Token? tok]) =>
      SimpleExprParser(lexer).parse(tok);

  ParseResult parseIf() {
    // 'if' '(' SimpleExpression ')' then ExpressionList
    // ('elseif' '(' SimpleExpression ')' then ExpressionList )*
    // ('else' ExpressionList)?
    // 'endif'.
    final elseIfClause = <ElseIfDecl>[];
    var tok = lexer.next();
    if (tok.id != TOKEN.leftParen) {
      throw const FormCalcParserError(Errors.ifDecl);
    }

    final (tok1, condition) = parseSimpleExpr();

    tok = tok1;
    if (tok.id != TOKEN.rightParen) {
      throw const FormCalcParserError(Errors.ifDecl);
    }

    tok = lexer.next();
    if (tok.id != TOKEN.then) {
      throw const FormCalcParserError(Errors.ifDecl);
    }

    final (tok2, thenClause) = parseExprList();
    tok = tok2 ?? lexer.next();

    while (tok.id == TOKEN.elseif) {
      tok = lexer.next();
      if (tok.id != TOKEN.leftParen) {
        throw const FormCalcParserError(Errors.elseif);
      }

      final (tok3, elseIfCondition) = parseSimpleExpr();

      tok = tok3;
      if (tok.id != TOKEN.rightParen) {
        throw const FormCalcParserError(Errors.elseif);
      }

      tok = lexer.next();
      if (tok.id != TOKEN.then) {
        throw const FormCalcParserError(Errors.elseif);
      }

      final (tok4, elseIfThenClause) = parseExprList();
      elseIfClause.add(ElseIfDecl(elseIfCondition, elseIfThenClause));

      tok = tok4 ?? lexer.next();
    }

    final elseIfs = elseIfClause.isEmpty ? null : elseIfClause;

    if (tok.id == TOKEN.endif) {
      return (null, IfDecl(condition, thenClause, elseIfs, null));
    }

    if (tok.id != TOKEN.elseToken) {
      throw const FormCalcParserError(Errors.ifDecl);
    }

    final (tok5, elseClause) = parseExprList();

    tok = tok5 ?? lexer.next();
    if (tok.id != TOKEN.endif) {
      throw const FormCalcParserError(Errors.ifDecl);
    }

    return (null, IfDecl(condition, thenClause, elseIfs, elseClause));
  }

  ParseResult parseWhile() {
    // 'while' '(' SimpleExpression ')' 'do' ExprList 'endwhile'
    var tok = lexer.next();
    if (tok.id != TOKEN.leftParen) {
      throw const FormCalcParserError(Errors.whileDecl);
    }

    final (tok1, condition) = parseSimpleExpr();

    tok = tok1;
    if (tok.id != TOKEN.rightParen) {
      throw const FormCalcParserError(Errors.whileDecl);
    }

    tok = lexer.next();
    if (tok.id != TOKEN.doToken) {
      throw const FormCalcParserError(Errors.whileDecl);
    }

    final (tok2, whileClause) = parseExprList();

    tok = tok2 ?? lexer.next();
    if (tok.id != TOKEN.endwhile) {
      throw const FormCalcParserError(Errors.whileDecl);
    }

    return (null, WhileDecl(condition, whileClause));
  }

  (Token, Leaf) parseAssignment() {
    var tok = lexer.next();
    var hasVar = false;
    if (tok.id == TOKEN.varToken) {
      hasVar = true;
      tok = lexer.next();
    }

    if (tok.id != TOKEN.identifier) {
      throw const FormCalcParserError(Errors.assignment);
    }

    final identifier = tok.value! as String;

    tok = lexer.next();
    if (tok.id != TOKEN.assign) {
      throw const FormCalcParserError(Errors.assignment);
    }

    final (tok1, expr) = parseSimpleExpr();
    if (hasVar) {
      return (tok1, VarDecl(identifier, expr));
    }
    return (tok1, Assignment(identifier, expr));
  }

  ParseResult parseFor() {
    // 'for' Assignment ('upto'|'downto') Expr ('step' Expr)? 'do'
    // ExprList 'endfor'
    Token tok;
    Leaf? step;
    var upto = false;
    final (tok1, assignment) = parseAssignment();

    tok = tok1;
    if (tok.id == TOKEN.upto) {
      upto = true;
    } else if (tok.id != TOKEN.downto) {
      throw const FormCalcParserError(Errors.forDecl);
    }

    final (tok2, end) = parseSimpleExpr();

    tok = tok2;
    if (tok.id == TOKEN.step) {
      (tok, step) = parseSimpleExpr();
    }

    if (tok.id != TOKEN.doToken) {
      throw const FormCalcParserError(Errors.forDecl);
    }

    final (tok3, body) = parseExprList();

    tok = tok3 ?? lexer.next();
    if (tok.id != TOKEN.endfor) {
      throw const FormCalcParserError(Errors.forDecl);
    }

    return (null, ForDecl(assignment, upto, end, step, body));
  }

  ParseResult parseForeach() {
    // 'for' Identifier 'in' '(' ArgumentList ')' 'do'
    // ExprList 'endfor'
    var tok = lexer.next();
    if (tok.id != TOKEN.identifier) {
      throw const FormCalcParserError(Errors.foreach);
    }

    final identifier = tok.value! as String;

    tok = lexer.next();
    if (tok.id != TOKEN.inToken) {
      throw const FormCalcParserError(Errors.foreach);
    }

    tok = lexer.next();
    if (tok.id != TOKEN.leftParen) {
      throw const FormCalcParserError(Errors.foreach);
    }

    final params = SimpleExprParser.parseParams(lexer);

    tok = lexer.next();
    if (tok.id != TOKEN.doToken) {
      throw const FormCalcParserError(Errors.foreach);
    }

    final (tok1, body) = parseExprList();

    tok = tok1 ?? lexer.next();
    if (tok.id != TOKEN.endfor) {
      throw const FormCalcParserError(Errors.foreach);
    }

    return (null, ForeachDecl(identifier, params, body));
  }
}
