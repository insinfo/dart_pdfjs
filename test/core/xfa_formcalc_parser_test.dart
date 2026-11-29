import 'package:dart_pdfjs/src/core/xfa/formcalc_parser.dart';
import 'package:test/test.dart';

Matcher _throwsParserError(String message) => throwsA(
      isA<FormCalcParserError>().having((e) => e.message, 'message', message),
    );

Object? _first(String code) => Parser(code).parse().dump()[0];

void main() {
  group('FormCalc parser', () {
    test('parses basic arithmetic expression', () {
      expect(_first('1 + 2 * 3'), 7);
    });

    test('parses basic arithmetic expression with the same operator', () {
      expect(_first('1 + a + 3'), {
        'operator': '+',
        'left': {
          'operator': '+',
          'left': 1,
          'right': {'id': 'a'},
        },
        'right': 3,
      });
    });

    test('parses expressions with unary operators', () {
      final parser = Parser('''
  s = +x + 1
  t = -+u * 2
  t = +-u * 2
  u = -foo()
      ''');
      expect(parser.parse().dump(), [
        {
          'assignment': 's',
          'expr': {
            'operator': '+',
            'left': {
              'operator': '+',
              'arg': {'id': 'x'},
            },
            'right': 1,
          },
        },
        {
          'assignment': 't',
          'expr': {
            'operator': '*',
            'left': {
              'operator': '-',
              'arg': {
                'operator': '+',
                'arg': {'id': 'u'},
              },
            },
            'right': 2,
          },
        },
        {
          'assignment': 't',
          'expr': {
            'operator': '*',
            'left': {
              'operator': '+',
              'arg': {
                'operator': '-',
                'arg': {'id': 'u'},
              },
            },
            'right': 2,
          },
        },
        {
          'assignment': 'u',
          'expr': {
            'operator': '-',
            'arg': {
              'callee': {'id': 'foo'},
              'params': <Object?>[],
            },
          },
        },
      ]);
    });

    test('parses basic expression with a string', () {
      expect(_first('(5 - "abc") * 3'), 15);
    });

    test('parses basic expression with calls', () {
      expect(_first('foo(2, 3, a & b) or c * d + 1.234 / e'), {
        'operator': '||',
        'left': {
          'callee': {'id': 'foo'},
          'params': [
            2,
            3,
            {
              'operator': '&&',
              'left': {'id': 'a'},
              'right': {'id': 'b'},
            },
          ],
        },
        'right': {
          'operator': '+',
          'left': {
            'operator': '*',
            'left': {'id': 'c'},
            'right': {'id': 'd'},
          },
          'right': {
            'operator': '/',
            'left': 1.234,
            'right': {'id': 'e'},
          },
        },
      });
    });

    test('recognizes builtin calls case-insensitively', () {
      expect(_first('Sum(1, a)'), {
        'builtin': 'sum',
        'params': [
          1,
          {'id': 'a'},
        ],
      });
    });

    test('parses basic expression with a subscript', () {
      var dump = _first('こんにちは世界[-0]')! as Map;
      expect(dump, {
        'operand': {'id': 'こんにちは世界'},
        'index': 0,
      });
      expect((dump['index'] as double).isNegative, isTrue);

      dump = _first('こんにちは世界[+0]')! as Map;
      expect(dump, {
        'operand': {'id': 'こんにちは世界'},
        'index': 0,
      });
      expect((dump['index'] as double).isNegative, isFalse);

      expect(_first('こんにちは世界[*]'), {
        'operand': {'id': 'こんにちは世界'},
        'index': {'special': '*'},
      });
    });

    test('parses basic expression with dots', () {
      final exprList = Parser('a.b.c.#d..e.f..g.*').parse();
      expect(exprList.expressions[0].isDotExpression(), isTrue);
      expect(exprList.dump()[0], {
        'operator': '.',
        'left': {'id': 'a'},
        'right': {
          'operator': '.',
          'left': {'id': 'b'},
          'right': {
            'operator': '.#',
            'left': {'id': 'c'},
            'right': {
              'operator': '..',
              'left': {'id': 'd'},
              'right': {
                'operator': '.',
                'left': {'id': 'e'},
                'right': {
                  'operator': '..',
                  'left': {'id': 'f'},
                  'right': {
                    'operator': '.',
                    'left': {'id': 'g'},
                    'right': {'special': '*'},
                  },
                },
              },
            },
          },
        },
      });
    });

    test('parses var declaration with error', () {
      expect(() => Parser('var 123 = a').parse(),
          _throwsParserError(Errors.varDecl));
      expect(() => Parser('var "123" = a').parse(),
          _throwsParserError(Errors.varDecl));
      expect(() => Parser('var for var a').parse(),
          _throwsParserError(Errors.varDecl));
    });

    test('parses var declaration without initializer', () {
      expect(Parser('var x').parse().dump(), [
        {'var': 'x', 'expr': null},
      ]);
    });

    test('parses for declaration with a step', () {
      final parser = Parser('''
var s = 0
for var i = 1 upto 10 + x step 1 do
  s = s + i * 2
endfor''');
      expect(parser.parse().dump(), [
        {'var': 's', 'expr': 0},
        {
          'decl': 'for',
          'assignment': {'var': 'i', 'expr': 1},
          'type': 'upto',
          'end': {
            'operator': '+',
            'left': 10,
            'right': {'id': 'x'},
          },
          'step': 1,
          'body': [
            {
              'assignment': 's',
              'expr': {
                'operator': '+',
                'left': {'id': 's'},
                'right': {
                  'operator': '*',
                  'left': {'id': 'i'},
                  'right': 2,
                },
              },
            },
          ],
        },
      ]);
    });

    test('parses for declaration without a step', () {
      final parser = Parser('''
for i = 1 + 2 downto 10 do
  s = foo()
endfor''');
      expect(parser.parse().dump(), [
        {
          'decl': 'for',
          'assignment': {'assignment': 'i', 'expr': 3},
          'type': 'downto',
          'end': 10,
          'step': null,
          'body': [
            {
              'assignment': 's',
              'expr': {
                'callee': {'id': 'foo'},
                'params': <Object?>[],
              },
            },
          ],
        },
      ]);
    });

    test('parses for declaration with error', () {
      expect(() => Parser('for 123 = i upto 1 do a = 1 endfor').parse(),
          _throwsParserError(Errors.assignment));
      expect(() => Parser('for var 123 = i upto 1 do a = 1 endfor').parse(),
          _throwsParserError(Errors.assignment));
      expect(() => Parser('for var i = 123 upt 1 do a = 1 endfor').parse(),
          _throwsParserError(Errors.forDecl));
      expect(() => Parser('for var i = 123 var 1 do a = 1 endfor').parse(),
          _throwsParserError(Errors.forDecl));
      expect(
        () => Parser(
          'for var i = 123 upto 1 step for var j = 1 do endfor do a = 1 endfor',
        ).parse(),
        _throwsParserError(Errors.forDecl),
      );
      expect(() => Parser('for var i = 123 downto 1 do a = 1 endfunc').parse(),
          _throwsParserError(Errors.forDecl));
      expect(() => Parser('for var i = 123 downto 1 do a = 1').parse(),
          _throwsParserError(Errors.forDecl));
    });

    test('parses foreach declaration', () {
      final parser = Parser('''
foreach i in (a, b, c, d) do
  s = foo()[i]
endfor''');
      expect(parser.parse().dump(), [
        {
          'decl': 'foreach',
          'id': 'i',
          'params': [
            {'id': 'a'},
            {'id': 'b'},
            {'id': 'c'},
            {'id': 'd'},
          ],
          'body': [
            {
              'assignment': 's',
              'expr': {
                'operand': {
                  'callee': {'id': 'foo'},
                  'params': <Object?>[],
                },
                'index': {'id': 'i'},
              },
            },
          ],
        },
      ]);
    });

    test('parses foreach declaration with error', () {
      expect(() => Parser('foreach 123 in (1, 2, 3) do a = 1 endfor').parse(),
          _throwsParserError(Errors.foreach));
      expect(() => Parser('foreach foo in 1, 2, 3) do a = 1 endfor').parse(),
          _throwsParserError(Errors.foreach));
      expect(() => Parser('foreach foo in (1, 2, 3 do a = 1 endfor').parse(),
          _throwsParserError(Errors.params));
      expect(() => Parser('foreach foo in (1, 2 3) do a = 1 endfor').parse(),
          _throwsParserError(Errors.params));
      expect(() => Parser('foreach foo in (1, 2, 3) od a = 1 endfor').parse(),
          _throwsParserError(Errors.foreach));
      expect(
        () => Parser('foreach foo in (1, 2, 3) do a = 1 endforeach').parse(),
        _throwsParserError(Errors.foreach),
      );
      expect(() => Parser('foreach foo in (1, 2, 3) do a = 1  123').parse(),
          _throwsParserError(Errors.foreach));
    });

    test('parses while declaration', () {
      final parser = Parser('''
while (1) do
  if (0) then
    break
  else
    continue
  endif
endwhile
      ''');
      expect(parser.parse().dump(), [
        {
          'decl': 'while',
          'condition': 1,
          'body': [
            {
              'decl': 'if',
              'condition': 0,
              'then': [
                {'special': 'break'},
              ],
              'elseif': null,
              'else': [
                {'special': 'continue'},
              ],
            },
          ],
        },
      ]);
    });

    test('parses while declaration with error', () {
      expect(() => Parser('while a == 1 do a = 2 endwhile').parse(),
          _throwsParserError(Errors.whileDecl));
      expect(() => Parser('while (a == 1 do a = 2 endwhile').parse(),
          _throwsParserError(Errors.whileDecl));
      expect(() => Parser('while (a == 1) var a = 2 endwhile').parse(),
          _throwsParserError(Errors.whileDecl));
      expect(() => Parser('while (a == 1) do var a = 2 end').parse(),
          _throwsParserError(Errors.whileDecl));
    });

    test('parses do declaration', () {
      final parser = Parser('''
do
  x = 1
; a comment in the middle of the block
  y = 2
end
    ''');
      expect(parser.parse().dump(), [
        {
          'decl': 'block',
          'body': [
            {'assignment': 'x', 'expr': 1},
            {'assignment': 'y', 'expr': 2},
          ],
        },
      ]);
    });

    test('parses do declaration with error', () {
      final parser = Parser('''
do
  x = 1
  y = 2
endfunc
      ''');
      expect(parser.parse, _throwsParserError(Errors.block));
    });

    test('parses func declaration', () {
      final parser = Parser('''
func こんにちは世界123(a, b) do
  a + b
endfunc
      ''');
      expect(parser.parse().dump(), [
        {
          'func': 'こんにちは世界123',
          'params': ['a', 'b'],
          'body': [
            {
              'operator': '+',
              'left': {'id': 'a'},
              'right': {'id': 'b'},
            },
          ],
        },
      ]);
    });

    test('parses func declaration with error', () {
      expect(() => Parser('func 123(a, b) do a = 1 endfunc').parse(),
          _throwsParserError(Errors.func));
      expect(() => Parser('func foo(a, b) for a = 1 endfunc').parse(),
          _throwsParserError(Errors.func));
      expect(() => Parser('func foo(a, b) do a = 1 endfun').parse(),
          _throwsParserError(Errors.func));
      expect(() => Parser('func foo(a, b, c do a = 1 endfunc').parse(),
          _throwsParserError(Errors.func));
      expect(() => Parser('func foo(a, b, 123) do a = 1 endfunc').parse(),
          _throwsParserError(Errors.func));
    });

    test('parses if declaration', () {
      final parser = Parser('''
  if (a & b) then
    var s = 1
  endif

  if (a or b) then
    var s = 1
  else
    var x = 2
  endif

  if (0) then
    s = 1
  elseif (1) then
    s = 2
  elseif (2) then
    s = 3
  elseif (3) then
    s = 4
  else
    s = 5
  endif

// a comment

  if (0) then
    s = 1
  elseif (1) then
    s = 2
  endif
      ''');
      Map<String, Object?> elseIf(int condition, int value) => {
            'decl': 'elseif',
            'condition': condition,
            'then': [
              {'assignment': 's', 'expr': value},
            ],
          };
      expect(parser.parse().dump(), [
        {
          'decl': 'if',
          'condition': {
            'operator': '&&',
            'left': {'id': 'a'},
            'right': {'id': 'b'},
          },
          'then': [
            {'var': 's', 'expr': 1},
          ],
          'elseif': null,
          'else': null,
        },
        {
          'decl': 'if',
          'condition': {
            'operator': '||',
            'left': {'id': 'a'},
            'right': {'id': 'b'},
          },
          'then': [
            {'var': 's', 'expr': 1},
          ],
          'elseif': null,
          'else': [
            {'var': 'x', 'expr': 2},
          ],
        },
        {
          'decl': 'if',
          'condition': 0,
          'then': [
            {'assignment': 's', 'expr': 1},
          ],
          'elseif': [elseIf(1, 2), elseIf(2, 3), elseIf(3, 4)],
          'else': [
            {'assignment': 's', 'expr': 5},
          ],
        },
        {
          'decl': 'if',
          'condition': 0,
          'then': [
            {'assignment': 's', 'expr': 1},
          ],
          'elseif': [elseIf(1, 2)],
          'else': null,
        },
      ]);
    });

    test('parses if declaration with error', () {
      expect(() => Parser('if foo == 1 then a = 1 endif').parse(),
          _throwsParserError(Errors.ifDecl));
      expect(() => Parser('if (foo == 1 then a = 1 endif').parse(),
          _throwsParserError(Errors.ifDecl));
      expect(
        () => Parser(
          'if (foo == 1) then a = 1 elseiff (foo == 2) then a = 2 endif',
        ).parse(),
        _throwsParserError(Errors.ifDecl),
      );
      expect(
        () => Parser(
          'if (foo == 1) then a = 1 elseif (foo == 2) then a = 2 end',
        ).parse(),
        _throwsParserError(Errors.ifDecl),
      );
    });

    test('parses som predicate', () {
      final expr =
          Parser('a.b <= 3').parse().expressions[0] as AstBinaryOperator;
      expect(expr.isSomPredicate(), isTrue);
      expect(expr.left.isSomPredicate(), isTrue);
    });

    test('rejects trailing tokens', () {
      expect(() => Parser('a = 1 )').parse(),
          _throwsParserError('Invalid token in Form code'));
    });
  });

  group('FormCalc constant folding', () {
    test('coerces strings like JavaScript Number/parseFloat', () {
      expect(_first('" 12 " * 2'), 24);
      expect(_first('"1e2" + 1'), 101);
      // Number("0x10") is 16 but parseFloat("0x10") is 0.
      expect(_first('"0x10" + 1'), 1);
      // Number("") is 0, so parseFloat("") (NaN) is used.
      expect((_first('"" + 1')! as double).isNaN, isTrue);
      expect(_first('"Infinity" * 1'), double.infinity);
    });

    test('compares strings and null without numeric conversion', () {
      expect(_first('"abc" < "abd"'), 1);
      expect(_first('"b" <= "a"'), 0);
      expect(_first('"10" < "9"'), 1);
      expect(_first('null == null'), 1);
      expect(_first('"a" == null'), 0);
      expect(_first('"a" <> null'), 1);
      // null converts to 0 and "a" to NaN: every relation is false.
      expect(_first('"a" >= null'), 0);
      expect(_first('null <= null'), 1);
    });

    test('compares numbers numerically', () {
      expect(_first('"10" < 9'), 0);
      expect(_first('nan <= 1'), 0);
      expect(_first('nan == nan'), 0);
      expect(_first('2 ge 2'), 1);
    });

    test('folds logical operators with JavaScript truthiness', () {
      expect(_first('1 & 0'), 0);
      expect(_first('0 | 2'), 1);
      expect(_first('nan or 0'), 0);
    });
  });
}
