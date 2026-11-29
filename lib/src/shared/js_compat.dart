// Copyright 2026. Apache License 2.0.

/// JavaScript value-conversion semantics needed to port pdf.js code that
/// relies on implicit coercions (FormCalc constant folding, scripting API
/// number formatting, ...).
library;

import 'dart:convert' show jsonEncode;

// Dart's `\s` matches the same characters as JavaScript's `String.trim`.
final RegExp _whitespace = RegExp(r'^\s+|\s+$');
final RegExp _leadingWhitespace = RegExp(r'^\s+');
final RegExp _decimal = RegExp(r'^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$');
final RegExp _decimalPrefix =
    RegExp(r'^[+-]?(?:Infinity|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)');
final RegExp _radix = RegExp(r'^0([xXoObB])([0-9a-fA-F]+)$');
final RegExp _intPrefix = RegExp(r'^[+-]?\d+');
final RegExp _hexIntPrefix = RegExp(r'^([+-]?)0[xX]([0-9a-fA-F]+)');

/// Mirrors JavaScript's `Number(string)`.
double jsStringToNumber(String str) {
  final s = str.replaceAll(_whitespace, '');
  if (s.isEmpty) {
    return 0;
  }
  switch (s) {
    case 'Infinity' || '+Infinity':
      return double.infinity;
    case '-Infinity':
      return double.negativeInfinity;
  }
  final radixMatch = _radix.firstMatch(s);
  if (radixMatch != null) {
    final radix = switch (radixMatch.group(1)!.toLowerCase()) {
      'x' => 16,
      'o' => 8,
      _ => 2,
    };
    final value = BigInt.tryParse(radixMatch.group(2)!, radix: radix);
    return value?.toDouble() ?? double.nan;
  }
  if (!_decimal.hasMatch(s)) {
    return double.nan;
  }
  return double.parse(s);
}

/// Mirrors JavaScript's `ToNumber` abstract operation for the value kinds
/// that can reach ported code (`undefined` is represented by `null` only
/// where documented by the caller; here `null` converts to `0`).
double jsToNumber(Object? value) => switch (value) {
      null => 0,
      final num n => n.toDouble(),
      final String s => jsStringToNumber(s),
      final bool b => b ? 1 : 0,
      final DateTime d => d.millisecondsSinceEpoch.toDouble(),
      _ => double.nan,
    };

/// Mirrors JavaScript's `parseFloat(string)`.
double jsParseFloat(String str) {
  final s = str.replaceFirst(_leadingWhitespace, '');
  final match = _decimalPrefix.firstMatch(s);
  if (match == null) {
    return double.nan;
  }
  final prefix = match.group(0)!;
  if (prefix.endsWith('Infinity')) {
    return prefix.startsWith('-') ? double.negativeInfinity : double.infinity;
  }
  return double.parse(prefix);
}

/// Mirrors JavaScript's `parseInt(string)` without an explicit radix.
double jsParseInt(String str) {
  final s = str.replaceFirst(_leadingWhitespace, '');
  final hex = _hexIntPrefix.firstMatch(s);
  if (hex != null) {
    final value = BigInt.parse(hex.group(2)!, radix: 16).toDouble();
    return hex.group(1) == '-' ? -value : value;
  }
  final match = _intPrefix.firstMatch(s);
  if (match == null) {
    return double.nan;
  }
  return BigInt.parse(match.group(0)!).toDouble();
}

/// Mirrors JavaScript truthiness (`!!value`).
bool jsTruthy(Object? value) => switch (value) {
      null => false,
      final num n => n != 0 && !n.isNaN,
      final String s => s.isNotEmpty,
      final bool b => b,
      _ => true,
    };

/// Mirrors JavaScript's `Number.prototype.toString()` (radix 10).
///
/// Dart prints integral doubles with a trailing `.0` and `-0.0` with a sign;
/// JavaScript prints `5` and `0`.
String jsNumberToString(num value) {
  final x = value.toDouble();
  if (x.isNaN) {
    return 'NaN';
  }
  if (x.isInfinite) {
    return x > 0 ? 'Infinity' : '-Infinity';
  }
  if (x == x.truncateToDouble() && x.abs() < 1e21) {
    if (x == 0) {
      return '0';
    }
    // Like JavaScript, Dart prints the shortest round-tripping digits in
    // decimal notation below 1e21; only the `.0` suffix differs.
    final text = x.toString();
    return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
  }
  return x.toString();
}

/// Mirrors JavaScript's `String(value)` for the value kinds handled by the
/// port.
String jsToString(Object? value) => switch (value) {
      null => 'null',
      final num n => jsNumberToString(n),
      _ => value.toString(),
    };

/// Mirrors JavaScript's `Math.trunc`.
double jsTrunc(num value) => value.toDouble().truncateToDouble();

/// Mirrors JavaScript's `Math.sign`.
double jsSign(num value) {
  final x = value.toDouble();
  if (x.isNaN || x == 0) {
    return x;
  }
  return x > 0 ? 1 : -1;
}

/// Mirrors JavaScript's `Number.prototype.toFixed(digits)`.
String jsToFixed(num value, int digits) {
  final x = value.toDouble();
  if (x.isNaN) {
    return 'NaN';
  }
  if (x.abs() >= 1e21 || x.isInfinite) {
    return jsNumberToString(x);
  }
  final fixed = x.toStringAsFixed(digits);
  // JavaScript drops the sign of values that round to zero only for -0.
  return x == 0 && fixed.startsWith('-') ? fixed.substring(1) : fixed;
}

/// Mirrors the JavaScript `Date` constructor with local-time components: years
/// between 0 and 99 are mapped to 1900-1999 and every component overflows into
/// the next one.
DateTime jsLocalDate(
  int year,
  int month, [
  int day = 1,
  int hours = 0,
  int minutes = 0,
  int seconds = 0,
]) {
  final fullYear = year >= 0 && year <= 99 ? 1900 + year : year;
  return DateTime(fullYear, month + 1, day, hours, minutes, seconds);
}

/// JavaScript's `Date.prototype.getDay()` (Sunday is 0).
int jsDay(DateTime date) => date.weekday % 7;

/// Mirrors JavaScript's `String(value)` for every value kind that can reach
/// the scripting API: arrays are joined with `,` (`null` elements become empty
/// strings, like `Array.prototype.toString`), numbers use
/// [jsNumberToString] and dates use [jsDateToString].
String jsValueToString(Object? value) => switch (value) {
      null => 'null',
      final String s => s,
      final num n => jsNumberToString(n),
      final DateTime d => jsDateToString(d),
      final List<Object?> list =>
        list.map((e) => e == null ? '' : jsValueToString(e)).join(','),
      _ => value.toString(),
    };

const List<String> _jsWeekDays = [
  'Sun',
  'Mon',
  'Tue',
  'Wed',
  'Thu',
  'Fri',
  'Sat',
];

const List<String> _jsMonths = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Mirrors JavaScript's `Date.prototype.toString()` in local time, e.g.
/// `Sun Apr 15 2007 03:14:15 GMT+0200 (CEST)`.
///
/// The time zone name between parentheses is the one reported by the
/// platform ([DateTime.timeZoneName]), which may differ from the long names
/// used by browsers.
String jsDateToString(DateTime date) {
  final d = date.toLocal();
  String pad2(int v) => v.toString().padLeft(2, '0');
  final offset = d.timeZoneOffset.inMinutes;
  final sign = offset < 0 ? '-' : '+';
  final absOffset = offset.abs();
  final year = d.year < 0
      ? '-${(-d.year).toString().padLeft(6, '0')}'
      : d.year.toString().padLeft(4, '0');
  return '${_jsWeekDays[jsDay(d)]} ${_jsMonths[d.month - 1]} '
      '${pad2(d.day)} $year ${pad2(d.hour)}:${pad2(d.minute)}:'
      '${pad2(d.second)} GMT$sign${pad2(absOffset ~/ 60)}'
      '${pad2(absOffset % 60)} (${d.timeZoneName})';
}

/// Mirrors JavaScript's `String.prototype.substring(start, end)`: indices are
/// clamped to `[0, length]`, `NaN` counts as `0` and the bounds are swapped
/// when `start > end`.
String jsSubstring(String str, num start, [num? end]) {
  int clamp(num value) {
    if (value.isNaN) {
      return 0;
    }
    if (value <= 0) {
      return 0;
    }
    if (value >= str.length) {
      return str.length;
    }
    return value.toInt();
  }

  var from = clamp(start);
  var to = end == null ? str.length : clamp(end);
  if (from > to) {
    final tmp = from;
    from = to;
    to = tmp;
  }
  return str.substring(from, to);
}

/// Mirrors JavaScript's `Math.round`: halves are rounded towards `+Infinity`
/// and the sign of zero is preserved.
double jsRound(num value) {
  final x = value.toDouble();
  if (x.isNaN || x.isInfinite || x == 0) {
    return x;
  }
  final floor = x.floorToDouble();
  final rounded = x - floor >= 0.5 ? floor + 1 : floor;
  // Math.round(-0.2) is -0.
  return rounded == 0 && x < 0 ? -0.0 : rounded;
}

/// Mirrors JavaScript's `Math.sumPrecise`: the exact mathematical sum of
/// [values], rounded once to the nearest double.
///
/// Uses Shewchuk's algorithm (as in Python's `math.fsum`). As in the
/// specification, the sum of an empty list (or of only `-0` values) is `-0`.
double jsSumPrecise(Iterable<num> values) {
  final list = values.map((v) => v.toDouble()).toList(growable: false);
  var allNegativeZero = true;
  var positiveInfinity = false;
  var negativeInfinity = false;
  for (final x in list) {
    if (x.isNaN) {
      return double.nan;
    }
    if (x == double.infinity) {
      positiveInfinity = true;
    } else if (x == double.negativeInfinity) {
      negativeInfinity = true;
    }
    if (!(x == 0 && x.isNegative)) {
      allNegativeZero = false;
    }
  }
  if (positiveInfinity && negativeInfinity) {
    return double.nan;
  }
  if (positiveInfinity) {
    return double.infinity;
  }
  if (negativeInfinity) {
    return double.negativeInfinity;
  }
  if (allNegativeZero) {
    return -0.0;
  }
  final sum = _fsum(list);
  if (sum != null) {
    return sum;
  }
  // An intermediate sum overflowed: sum the halves (exact for normal numbers)
  // and scale the result back.
  final halves = _fsum([for (final x in list) x / 2]);
  return halves == null ? double.nan : halves * 2;
}

/// Returns `null` when an intermediate partial overflows.
double? _fsum(List<double> values) {
  final partials = <double>[];
  for (var x in values) {
    var i = 0;
    for (var j = 0; j < partials.length; j++) {
      var y = partials[j];
      if (x.abs() < y.abs()) {
        final tmp = x;
        x = y;
        y = tmp;
      }
      final hi = x + y;
      final lo = y - (hi - x);
      if (lo != 0) {
        partials[i++] = lo;
      }
      x = hi;
    }
    if (x.isInfinite) {
      return null;
    }
    partials
      ..length = i
      ..add(x);
  }

  var n = partials.length;
  var hi = 0.0;
  if (n > 0) {
    hi = partials[--n];
    var lo = 0.0;
    while (n > 0) {
      final x = hi;
      final y = partials[--n];
      hi = x + y;
      final yr = hi - x;
      lo = y - yr;
      if (lo != 0) {
        break;
      }
    }
    // Make half-even rounding work across multiple partials.
    if (n > 0 &&
        ((lo < 0 && partials[n - 1] < 0) || (lo > 0 && partials[n - 1] > 0))) {
      final y = lo * 2;
      final x = hi + y;
      final yr = x - hi;
      if (y == yr) {
        hi = x;
      }
    }
  }
  return hi;
}

/// Mirrors V8's `Date.parse(string)`, returning the parsed instant in local
/// time or `null` when JavaScript would return `NaN`.
///
/// The ES date-time string format is tried first (date-only forms are UTC,
/// date-time forms without offset are local time); otherwise V8's legacy
/// heuristics are applied (e.g. `Sun Apr 15 2007 03:14:15`, `4/15/2007`,
/// `Apr 15, 2007 3:14 PM GMT+0200`). Note that browsers disagree on the legacy
/// formats: this follows Chrome/Node.js.
DateTime? jsDateParse(String str) {
  final parser = _V8DateParser(str);
  return parser.parse();
}

enum _TokenKind { number, symbol, whiteSpace, keyword, unknown, end }

enum _KeywordType { invalid, monthName, amPm, timeZoneName, timeSeparator }

class _DateToken {
  const _DateToken(this.kind, {this.value = 0, this.length = 0, this.type});

  final _TokenKind kind;

  /// Number value, symbol code unit or keyword value.
  final int value;
  final int length;
  final _KeywordType? type;

  bool get isNumber => kind == _TokenKind.number;
  bool get isEnd => kind == _TokenKind.end;
  bool get isWhiteSpace => kind == _TokenKind.whiteSpace;
  bool get isKeyword => kind == _TokenKind.keyword;
  bool isSymbol(String c) =>
      kind == _TokenKind.symbol && value == c.codeUnitAt(0);
  bool get isAsciiSign => isSymbol('+') || isSymbol('-');
  int get asciiSign => isSymbol('-') ? -1 : 1;
  bool isFixedLengthNumber(int n) => isNumber && length == n;
  bool get isKeywordZ =>
      isKeyword && type == _KeywordType.timeZoneName && length == 1;
}

class _V8DateParser {
  _V8DateParser(String str) : _tokens = _tokenize(str);

  static const int _none = 0x7fffffff;

  // Keyword table of V8's date parser (`KeywordTable::array`).
  static const Map<String, (_KeywordType, int)> _keywords = {
    'jan': (_KeywordType.monthName, 1),
    'feb': (_KeywordType.monthName, 2),
    'mar': (_KeywordType.monthName, 3),
    'apr': (_KeywordType.monthName, 4),
    'may': (_KeywordType.monthName, 5),
    'jun': (_KeywordType.monthName, 6),
    'jul': (_KeywordType.monthName, 7),
    'aug': (_KeywordType.monthName, 8),
    'sep': (_KeywordType.monthName, 9),
    'oct': (_KeywordType.monthName, 10),
    'nov': (_KeywordType.monthName, 11),
    'dec': (_KeywordType.monthName, 12),
    'am': (_KeywordType.amPm, 0),
    'pm': (_KeywordType.amPm, 12),
    'ut': (_KeywordType.timeZoneName, 0),
    'utc': (_KeywordType.timeZoneName, 0),
    'z': (_KeywordType.timeZoneName, 0),
    'gmt': (_KeywordType.timeZoneName, 0),
    'cdt': (_KeywordType.timeZoneName, -5),
    'cst': (_KeywordType.timeZoneName, -6),
    'edt': (_KeywordType.timeZoneName, -4),
    'est': (_KeywordType.timeZoneName, -5),
    'mdt': (_KeywordType.timeZoneName, -6),
    'mst': (_KeywordType.timeZoneName, -7),
    'pdt': (_KeywordType.timeZoneName, -7),
    'pst': (_KeywordType.timeZoneName, -8),
    't': (_KeywordType.timeSeparator, 0),
  };

  final List<_DateToken> _tokens;
  int _pos = 0;

  // DayComposer
  final List<int> _day = [];
  int _namedMonth = _none;
  bool _isIsoDate = false;

  // TimeComposer
  final List<int> _time = [];
  int _hourOffset = _none;

  // TimeZoneComposer
  int _tzSign = _none;
  int _tzHour = _none;
  int _tzMinute = _none;

  static bool _isWhiteSpace(int c) =>
      c == 0x20 ||
      (c >= 0x09 && c <= 0x0d) ||
      c == 0xa0 ||
      c == 0x1680 ||
      (c >= 0x2000 && c <= 0x200a) ||
      c == 0x2028 ||
      c == 0x2029 ||
      c == 0x202f ||
      c == 0x205f ||
      c == 0x3000 ||
      c == 0xfeff;

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

  static List<_DateToken> _tokenize(String str) {
    final tokens = <_DateToken>[];
    var i = 0;
    final n = str.length;
    while (i < n) {
      final c = str.codeUnitAt(i);
      final start = i;
      if (_isDigit(c)) {
        var value = 0;
        var digits = 0;
        while (i < n && _isDigit(str.codeUnitAt(i))) {
          // Read up to 9 significant digits, like V8.
          if (digits < 9) {
            value = value * 10 + str.codeUnitAt(i) - 0x30;
          }
          digits++;
          i++;
        }
        tokens.add(
          _DateToken(_TokenKind.number, value: value, length: i - start),
        );
      } else if (c == 0x3a ||
          c == 0x2d ||
          c == 0x2b ||
          c == 0x2e ||
          c == 0x29) {
        // ':', '-', '+', '.' and ')'.
        i++;
        tokens.add(_DateToken(_TokenKind.symbol, value: c));
      } else if (c >= 0x41 && !_isWhiteSpace(c)) {
        final buffer = StringBuffer();
        while (i < n) {
          final ch = str.codeUnitAt(i);
          if (ch < 0x41 || _isWhiteSpace(ch)) {
            break;
          }
          if (buffer.length < 3) {
            buffer.writeCharCode(ch);
          }
          i++;
        }
        final length = i - start;
        final prefix = buffer.toString().toLowerCase();
        var entry = _keywords[prefix];
        // A word longer than the keyword is only allowed for month names.
        if (entry != null && length > 3 && entry.$1 != _KeywordType.monthName) {
          entry = null;
        }
        tokens.add(
          _DateToken(
            _TokenKind.keyword,
            value: entry?.$2 ?? 0,
            length: length,
            type: entry?.$1 ?? _KeywordType.invalid,
          ),
        );
      } else if (_isWhiteSpace(c)) {
        while (i < n && _isWhiteSpace(str.codeUnitAt(i))) {
          i++;
        }
        tokens.add(_DateToken(_TokenKind.whiteSpace, length: i - start));
      } else if (c == 0x28) {
        // Skip parentheses.
        var balance = 0;
        do {
          final ch = str.codeUnitAt(i);
          if (ch == 0x29) {
            balance--;
          } else if (ch == 0x28) {
            balance++;
          }
          i++;
        } while (balance > 0 && i < n);
        tokens.add(const _DateToken(_TokenKind.unknown));
      } else {
        i++;
        tokens.add(const _DateToken(_TokenKind.unknown));
      }
    }
    tokens.add(const _DateToken(_TokenKind.end));
    return tokens;
  }

  _DateToken _peek() => _tokens[_pos];

  _DateToken _next() {
    final token = _tokens[_pos];
    if (!token.isEnd) {
      _pos++;
    }
    return token;
  }

  bool _skipSymbol(String c) {
    if (_peek().isSymbol(c)) {
      _pos++;
      return true;
    }
    return false;
  }

  static bool _between(int x, int lo, int hi) => x >= lo && x <= hi;
  static bool _isMonth(int x) => _between(x, 1, 12);
  static bool _isDay(int x) => _between(x, 1, 31);
  static bool _isHour(int x) => _between(x, 0, 23);
  static bool _isMinute(int x) => _between(x, 0, 59);
  static bool _isSecond(int x) => _between(x, 0, 59);
  static bool _isHour12(int x) => _between(x, 0, 12);
  static bool _isMillisecond(int x) => _between(x, 0, 999);

  bool _dayAdd(int n) {
    if (_day.length < 3) {
      _day.add(n);
      return true;
    }
    return false;
  }

  bool _timeAdd(int n) {
    if (_time.length < 4) {
      _time.add(n);
      return true;
    }
    return false;
  }

  bool _timeAddFinal(int n) {
    if (!_timeAdd(n)) {
      return false;
    }
    while (_time.length < 4) {
      _time.add(0);
    }
    return true;
  }

  bool _timeIsExpecting(int n) =>
      (_time.length == 1 && _isMinute(n)) ||
      (_time.length == 2 && _isSecond(n)) ||
      (_time.length == 3 && _isMillisecond(n));

  void _tzSet(int offsetInHours) {
    _tzSign = offsetInHours < 0 ? -1 : 1;
    _tzHour = offsetInHours.abs();
    _tzMinute = 0;
  }

  bool get _tzIsExpecting => _tzHour != _none && _tzMinute == _none;

  bool get _tzIsUTC => _tzHour == 0 && _tzMinute == 0;

  static int _readMilliseconds(_DateToken token) {
    var number = token.value;
    var length = token.length;
    if (length < 3) {
      // Less than three digits. Multiply to put most significant digit in
      // hundreds position.
      if (length == 1) {
        number *= 100;
      } else if (length == 2) {
        number *= 10;
      }
    } else if (length > 3) {
      if (length > 9) {
        length = 9;
      }
      // More than three digits. Divide by 10^(length - 3) to get three most
      // significant digits.
      var factor = 1;
      do {
        factor *= 10;
        length--;
      } while (length > 3);
      number ~/= factor;
    }
    return number;
  }

  /// `DateParser::ParseES5DateTime`: returns the first token it could not
  /// handle, `null` when the string is invalid.
  _DateToken? _parseES5DateTime() {
    // Parse mandatory date: [('-'|'+')yy]yyyy[':'MM[':'DD]]
    if (_peek().isAsciiSign) {
      // Keep the sign token, so invalid dates can be detected as such.
      final signToken = _next();
      if (!_peek().isFixedLengthNumber(6)) {
        return signToken;
      }
      final sign = signToken.asciiSign;
      final year = _next().value;
      if (sign < 0 && year == 0) {
        return signToken;
      }
      _dayAdd(sign * year);
    } else if (_peek().isFixedLengthNumber(4)) {
      _dayAdd(_next().value);
    } else {
      return _next();
    }
    if (_skipSymbol('-')) {
      if (!_peek().isFixedLengthNumber(2) || !_isMonth(_peek().value)) {
        return _next();
      }
      _dayAdd(_next().value);
      if (_skipSymbol('-')) {
        if (!_peek().isFixedLengthNumber(2) || !_isDay(_peek().value)) {
          return _next();
        }
        _dayAdd(_next().value);
      }
    }
    // Check for optional time: 'T'HH':'mm[':'ss['.'sss]]Z
    final separator = _peek();
    if (!(separator.isKeyword &&
        separator.type == _KeywordType.timeSeparator)) {
      if (!separator.isEnd) {
        return _next();
      }
    } else {
      // ES5 Date Time String time part is present.
      _next();
      if (!_peek().isFixedLengthNumber(2) || !_between(_peek().value, 0, 24)) {
        return null;
      }
      // Allow 24:00[:00[.000]], but no other time starting with 24.
      final hourIs24 = _peek().value == 24;
      _timeAdd(_next().value);
      if (!_skipSymbol(':')) {
        return null;
      }
      if (!_peek().isFixedLengthNumber(2) ||
          !_isMinute(_peek().value) ||
          (hourIs24 && _peek().value > 0)) {
        return null;
      }
      _timeAdd(_next().value);
      if (_skipSymbol(':')) {
        if (!_peek().isFixedLengthNumber(2) ||
            !_isSecond(_peek().value) ||
            (hourIs24 && _peek().value > 0)) {
          return null;
        }
        _timeAdd(_next().value);
        if (_skipSymbol('.')) {
          if (!_peek().isNumber || (hourIs24 && _peek().value > 0)) {
            return null;
          }
          // Allow more or less than the mandated three digits.
          _timeAdd(_readMilliseconds(_next()));
        }
      }
      // Check for optional timezone designation: 'Z' | ('+'|'-')hh':'mm
      if (_peek().isKeywordZ) {
        _next();
        _tzSet(0);
      } else if (_peek().isAsciiSign) {
        _tzSign = _next().asciiSign;
        if (_peek().isFixedLengthNumber(4)) {
          // hhmm extension syntax.
          final hourMin = _next().value;
          final hour = hourMin ~/ 100;
          final min = hourMin % 100;
          if (!_isHour(hour) || !_isMinute(min)) {
            return null;
          }
          _tzHour = hour;
          _tzMinute = min;
        } else {
          if (!_peek().isFixedLengthNumber(2) || !_isHour(_peek().value)) {
            return null;
          }
          _tzHour = _next().value;
          if (!_skipSymbol(':')) {
            return null;
          }
          if (!_peek().isFixedLengthNumber(2) || !_isMinute(_peek().value)) {
            return null;
          }
          _tzMinute = _next().value;
        }
      }
      if (!_peek().isEnd) {
        return null;
      }
    }
    // Successfully parsed ES5 Date Time String.
    // "When the time zone offset is absent, date-only forms are interpreted
    //  as a UTC time and date-time forms are interpreted as a local time."
    if (_tzSign == _none && _time.isEmpty) {
      _tzSet(0);
    }
    _isIsoDate = true;
    return const _DateToken(_TokenKind.end);
  }

  DateTime? parse() {
    final firstUnhandled = _parseES5DateTime();
    if (firstUnhandled == null) {
      return null;
    }
    var hasReadNumber = _day.isNotEmpty;
    // If there's anything left, continue with the legacy parser.
    for (var token = firstUnhandled; !token.isEnd; token = _next()) {
      if (token.isNumber) {
        hasReadNumber = true;
        final n = token.value;
        if (_skipSymbol(':')) {
          if (_skipSymbol(':')) {
            // n + "::"
            if (_time.isNotEmpty) {
              return null;
            }
            _timeAdd(n);
            _timeAdd(0);
          } else {
            // n + ":"
            if (!_timeAdd(n)) {
              return null;
            }
            if (_peek().isSymbol('.')) {
              _next();
            }
          }
        } else if (_skipSymbol('.') && _timeIsExpecting(n)) {
          _timeAdd(n);
          if (!_peek().isNumber) {
            return null;
          }
          final ms = _readMilliseconds(_next());
          if (ms < 0) {
            return null;
          }
          _timeAddFinal(ms);
        } else if (_tzIsExpecting && _isMinute(n)) {
          _tzMinute = n;
        } else if (_timeIsExpecting(n)) {
          _timeAddFinal(n);
          // Require end, white space, "Z", "+" or "-" immediately after
          // finalizing time.
          final peek = _peek();
          if (!peek.isEnd &&
              !peek.isWhiteSpace &&
              !peek.isKeywordZ &&
              !peek.isAsciiSign) {
            return null;
          }
        } else {
          if (!_dayAdd(n)) {
            return null;
          }
          _skipSymbol('-');
        }
      } else if (token.isKeyword) {
        if (token.type == _KeywordType.amPm && _time.isNotEmpty) {
          _hourOffset = token.value;
        } else if (token.type == _KeywordType.monthName) {
          _namedMonth = token.value;
          _skipSymbol('-');
        } else if (token.type == _KeywordType.timeZoneName && hasReadNumber) {
          _tzSet(token.value);
        } else {
          // Garbage words are illegal if a number has been read.
          if (hasReadNumber) {
            return null;
          }
          // The first number has to be separated from garbage words by
          // whitespace or other separators.
          if (_peek().isNumber) {
            return null;
          }
        }
      } else if (token.isAsciiSign && (_tzIsUTC || _time.isNotEmpty)) {
        // Parse UTC offset (only after UTC or time).
        _tzSign = token.asciiSign;
        // The following number may be empty.
        var n = 0;
        var length = 0;
        if (_peek().isNumber) {
          final number = _next();
          length = number.length;
          n = number.value;
        }
        hasReadNumber = true;

        if (_peek().isSymbol(':')) {
          _tzHour = n;
          _tzMinute = _none;
        } else if (length == 2 || length == 1) {
          // Handle time zones like GMT-8
          _tzHour = n;
          _tzMinute = 0;
        } else if (length == 4 || length == 3) {
          // Handle time zones like GMT-0800
          _tzHour = n ~/ 100;
          _tzMinute = n % 100;
        } else {
          // No need to accept time zones like GMT-12345
          return null;
        }
      } else if ((token.isAsciiSign || token.isSymbol(')')) && hasReadNumber) {
        // Extra sign or ')' is illegal if a number has been read.
        return null;
      } else {
        // Ignore other characters and whitespace.
      }
    }
    return _write();
  }

  DateTime? _write() {
    // DayComposer::Write
    if (_day.isEmpty) {
      return null;
    }
    // Day and month defaults to 1.
    while (_day.length < 3) {
      _day.add(1);
    }
    var year = 0; // Default year is 0 (=> 2000) for KJS compatibility.
    int month;
    int day;
    if (_namedMonth == _none) {
      if (_isIsoDate || !_isDay(_day[0])) {
        // YMD
        year = _day[0];
        month = _day[1];
        day = _day[2];
      } else {
        // MD(Y)
        month = _day[0];
        day = _day[1];
        year = _day[2];
      }
    } else {
      month = _namedMonth;
      if (!_isDay(_day[0])) {
        // YMD, MYD, or YDM
        year = _day[0];
        day = _day[1];
      } else {
        // DMY, MDY, or DYM
        day = _day[0];
        year = _day[1];
      }
    }
    if (!_isIsoDate) {
      if (_between(year, 0, 49)) {
        year += 2000;
      } else if (_between(year, 50, 99)) {
        year += 1900;
      }
    }
    if (!_isMonth(month) || !_isDay(day)) {
      return null;
    }

    // TimeComposer::Write
    while (_time.length < 4) {
      _time.add(0);
    }
    var hour = _time[0];
    final minute = _time[1];
    final second = _time[2];
    final millisecond = _time[3];
    if (_hourOffset != _none) {
      if (!_isHour12(hour)) {
        return null;
      }
      hour %= 12;
      hour += _hourOffset;
    }
    if (!_isHour(hour) ||
        !_isMinute(minute) ||
        !_isSecond(second) ||
        !_isMillisecond(millisecond)) {
      // A 24th hour is allowed if minutes, seconds, and milliseconds are 0
      if (hour != 24 || minute != 0 || second != 0 || millisecond != 0) {
        return null;
      }
    }

    // TimeZoneComposer::Write
    try {
      if (_tzSign != _none) {
        final tzHour = _tzHour == _none ? 0 : _tzHour;
        final tzMinute = _tzMinute == _none ? 0 : _tzMinute;
        final offset = _tzSign * (tzHour * 60 + tzMinute);
        final utc = DateTime.utc(
          year,
          month,
          day,
          hour,
          minute - offset,
          second,
          millisecond,
        );
        return utc.toLocal();
      }
      return DateTime(year, month, day, hour, minute, second, millisecond);
    } on ArgumentError {
      // Out of the representable range (JavaScript returns NaN too).
      return null;
    }
  }
}

/// Mirrors the conversion done when a number is stored into a JavaScript
/// `Uint8ClampedArray` (`ToUint8Clamp`): `NaN` becomes 0, values saturate to
/// 0..255 and ties round to the nearest even integer.
int jsToUint8Clamped(num value) {
  final x = value.toDouble();
  if (x.isNaN || x <= 0) {
    return 0;
  }
  if (x >= 255) {
    return 255;
  }
  final f = x.floorToDouble();
  if (f + 0.5 < x) {
    return f.toInt() + 1;
  }
  if (x < f + 0.5) {
    return f.toInt();
  }
  final i = f.toInt();
  return i.isEven ? i : i + 1;
}

/// [jsToUint8Clamped] as an extension.
extension JsUint8Clamped on num {
  int toUint8Clamped() => jsToUint8Clamped(this);
}

/// Mirrors JavaScript's `JSON.stringify(value)` for the value kinds handled by
/// the port: numbers are formatted like JavaScript ([jsNumberToString]),
/// `NaN`/`±Infinity` become `null`, typed arrays and lists become arrays,
/// maps become objects, a [DateTime] becomes its ISO string (like
/// `Date.prototype.toJSON`), an object with a `toJson()` method is replaced by
/// its result, and any other object (a `Set`, a JS object, ...) becomes `{}`.
String jsJsonStringify(Object? value) {
  final buffer = StringBuffer();
  _writeJsJson(buffer, value);
  return buffer.toString();
}

void _writeJsJson(StringBuffer buffer, Object? value) {
  switch (value) {
    case null:
      buffer.write('null');
    case final bool b:
      buffer.write(b ? 'true' : 'false');
    case final num n:
      buffer.write(n.isFinite ? jsNumberToString(n) : 'null');
    case final String s:
      buffer.write(jsonEncode(s));
    case final DateTime d:
      buffer.write(jsonEncode(d.toUtc().toIso8601String()));
    case final List<Object?> list:
      buffer.write('[');
      for (var i = 0; i < list.length; i++) {
        if (i > 0) {
          buffer.write(',');
        }
        _writeJsJson(buffer, list[i]);
      }
      buffer.write(']');
    case final Map<Object?, Object?> map:
      buffer.write('{');
      var first = true;
      for (final MapEntry(:key, value: v) in map.entries) {
        if (!first) {
          buffer.write(',');
        }
        first = false;
        buffer
          ..write(jsonEncode('$key'))
          ..write(':');
        _writeJsJson(buffer, v);
      }
      buffer.write('}');
    default:
      Object? json;
      var hasJson = false;
      try {
        // Duck typing, like `JSON.stringify` calling `toJSON`.
        json = (value as dynamic).toJson();
        hasJson = true;
      } catch (_) {
        hasJson = false;
      }
      if (hasJson) {
        _writeJsJson(buffer, json);
      } else {
        buffer.write('{}');
      }
  }
}
