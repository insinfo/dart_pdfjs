// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import '../shared/js_compat.dart';
import 'pdf_object.dart';

/// Mutable date components used while parsing or guessing a date.
class _DateData {
  _DateData({required this.year, this.hours = 0});

  int year;
  int month = 0;
  int day = 1;
  int hours;
  int minutes = 0;
  int seconds = 0;
  bool? am;
}

typedef _ScandAction = void Function(String value, _DateData data);
typedef _GuessAction = bool Function(int n, _DateData data);

class _ScandHandler {
  const _ScandHandler(this.pattern, this.action);

  final String pattern;
  final _ScandAction action;
}

final RegExp _printfPattern = RegExp(r'%(,[0-4])?([+ 0#]+)?(\d+)?(\.\d+)?(.)');
final RegExp _printdPattern = RegExp(
  r'(mmmm|mmm|mm|m|dddd|ddd|dd|d|yyyy|yy|HH|H|hh|h|MM|M|ss|s|tt|t|\\.)',
);
final RegExp _scandPattern = RegExp(
  r'(mmmm|mmm|mm|m|dddd|ddd|dd|d|yyyy|yy|HH|H|hh|h|MM|M|ss|s|tt|t)',
);
final RegExp _regExpSpecialChars = RegExp(r'[.*+\-?^${}()|[\]\\]');
final RegExp _guessPattern = RegExp(r'(d+)|(m+)|(y+)|(H+)|(M+)|(s+)');
final RegExp _digits = RegExp(r'\d+');
final RegExp _roundedUp = RegExp(r'^1\.0+$');

const Map<String, List<String>> _separators = {
  '0': [',', '.'],
  '1': ['', '.'],
  '2': ['.', ','],
  '3': ['', ','],
  '4': ["'", '.'],
};

bool _isLower(int c) => c >= 0x61 && c <= 0x7a;
bool _isUpper(int c) => c >= 0x41 && c <= 0x5a;
bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

/// The Acrobat `util` object: string/date formatting and parsing helpers.
class Util extends PDFObject {
  Util([super.data]) : externalCall = data['externalCall'];

  static const int millisecondsInDay = 86400000;
  static const int millisecondsInWeek = 604800000;

  static const List<String> _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  static const List<String> _days = [
    'Sunday',
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
  ];

  /// Host callback used with `crackURL`.
  final Object? externalCall;

  final Map<String, (RegExp, List<_ScandAction>)> _scandCache = {};

  Map<String, List<_GuessAction>>? _dateActionsCache;

  /// Formats [args] according to the Acrobat `util.printf` [cFormat].
  ///
  /// Supported conversions are `%d`, `%f`, `%s` and `%x` with the optional
  /// `,n` separator style, `+ 0#` flags, width and precision.
  String printf(Object? cFormat, [List<Object?> args = const []]) {
    if (cFormat is! String) {
      throw ArgumentError('First argument of printf must be a string');
    }

    const plus = 1;
    const space = 2;
    const zero = 4;
    const hash = 8;
    var i = 0;
    return cFormat.replaceAllMapped(_printfPattern, (match) {
      var nDecSep = match.group(1);
      final cFlags = match.group(2);
      final nWidthStr = match.group(3);
      final nPrecisionStr = match.group(4);
      final cConvChar = match.group(5)!;

      // cConvChar must be one of d, f, s, x
      if (cConvChar != 'd' &&
          cConvChar != 'f' &&
          cConvChar != 's' &&
          cConvChar != 'x') {
        final buf = StringBuffer('%');
        for (final str in [nDecSep, cFlags, nWidthStr, nPrecisionStr]) {
          if (str != null && str.isNotEmpty) {
            buf.write(str);
          }
        }
        buf.write(cConvChar);
        return buf.toString();
      }

      if (i == args.length) {
        throw StateError('Not enough arguments in printf');
      }
      final arg = args[i++];

      if (cConvChar == 's') {
        return jsToString(arg);
      }

      var flags = 0;
      if (cFlags != null) {
        for (final flag in cFlags.split('')) {
          switch (flag) {
            case '+':
              flags |= plus;
            case ' ':
              flags |= space;
            case '0':
              flags |= zero;
            case '#':
              flags |= hash;
          }
        }
      }

      final nWidth = nWidthStr == null ? null : int.parse(nWidthStr);
      final value = jsToNumber(arg);
      var intPart = jsTrunc(value);

      if (cConvChar == 'x') {
        final absolute = intPart.abs();
        var hex = absolute.isFinite
            ? BigInt.from(absolute).toRadixString(16).toUpperCase()
            : jsNumberToString(absolute).toUpperCase();
        if (nWidth != null) {
          hex = hex.padLeft(nWidth, flags & zero != 0 ? '0' : ' ');
        }
        if (flags & hash != 0) {
          hex = '0x$hex';
        }
        return hex;
      }

      final nPrecision =
          nPrecisionStr == null ? null : int.parse(nPrecisionStr.substring(1));

      nDecSep = nDecSep != null ? nDecSep.substring(1) : '0';
      final [thousandSep, decimalSep] = _separators[nDecSep]!;

      var decPart = '';
      if (cConvChar == 'f') {
        final fraction = (value - intPart).abs();
        decPart = nPrecision != null
            ? jsToFixed(fraction, nPrecision)
            : jsNumberToString(fraction);
        if (decPart.length > 2) {
          if (_roundedUp.hasMatch(decPart)) {
            intPart += jsSign(value);
            decPart = '$decimalSep${decPart.split('.')[1]}';
          } else {
            decPart = '$decimalSep${decPart.substring(2)}';
          }
        } else {
          if (decPart == '1') {
            intPart += jsSign(value);
          }
          decPart = flags & hash != 0 ? '.' : '';
        }
      }

      var sign = '';
      if (intPart < 0) {
        sign = '-';
        intPart = -intPart;
      } else if (flags & plus != 0) {
        sign = '+';
      } else if (flags & space != 0) {
        sign = ' ';
      }

      String intString;
      if (thousandSep.isNotEmpty && intPart >= 1000) {
        final buf = <String>[];
        while (true) {
          buf.add(jsNumberToString(intPart % 1000).padLeft(3, '0'));
          intPart = jsTrunc(intPart / 1000);
          if (intPart < 1000) {
            buf.add(jsNumberToString(intPart));
            break;
          }
        }
        intString = buf.reversed.join(thousandSep);
      } else {
        intString = jsNumberToString(intPart);
      }

      var n = '$intString$decPart';
      if (nWidth != null) {
        n = n.padLeft(nWidth - sign.length, flags & zero != 0 ? '0' : ' ');
      }

      return '$sign$n';
    });
  }

  void iconStreamFromIcon() {
    /* Not implemented */
  }

  /// Formats [oDate] with an Acrobat date format, or one of the predefined
  /// formats `0`, `1` and `2`.
  String printd(Object cFormat, DateTime oDate) {
    switch (cFormat) {
      case 0:
        return printd('D:yyyymmddHHMMss', oDate);
      case 1:
        return printd('yyyy.mm.dd HH:MM:ss', oDate);
      case 2:
        return printd('m/d/yy h:MM:ss tt', oDate);
    }

    final year = oDate.year;
    final month = oDate.month - 1;
    final day = oDate.day;
    final dayOfWeek = jsDay(oDate);
    final hours = oDate.hour;
    final minutes = oDate.minute;
    final seconds = oDate.second;
    String pad2(int v) => v.toString().padLeft(2, '0');
    final hours12 = 1 + ((hours + 11) % 12);

    return (cFormat as String).replaceAllMapped(_printdPattern, (match) {
      final pattern = match.group(1)!;
      return switch (pattern) {
        'mmmm' => _months[month],
        'mmm' => _months[month].substring(0, 3),
        'mm' => pad2(month + 1),
        'm' => (month + 1).toString(),
        'dddd' => _days[dayOfWeek],
        'ddd' => _days[dayOfWeek].substring(0, 3),
        'dd' => pad2(day),
        'd' => day.toString(),
        'yyyy' => year.toString().padLeft(4, '0'),
        'yy' => pad2(year % 100),
        'HH' => pad2(hours),
        'H' => hours.toString(),
        'hh' => pad2(hours12),
        'h' => hours12.toString(),
        'MM' => pad2(minutes),
        'M' => minutes.toString(),
        'ss' => pad2(seconds),
        's' => seconds.toString(),
        'tt' => hours < 12 ? 'am' : 'pm',
        't' => hours < 12 ? 'a' : 'p',
        // Escaped characters (`\x`): pdf.js returns the char code of the
        // escaped character, which ends up stringified.
        _ => pattern.codeUnitAt(1).toString(),
      };
    });
  }

  /// Formats [cSource] according to the Acrobat `util.printx` mask [cFormat].
  String printx(String cFormat, Object? cSource) {
    // case
    final source = cSource == null ? '' : jsToString(cSource);
    String identity(String x) => x;
    String upper(String x) => x.toUpperCase();
    String lower(String x) => x.toLowerCase();
    final buf = StringBuffer();
    var i = 0;
    final ii = source.length;
    String Function(String) currCase = identity;
    var escaped = false;

    for (final rune in cFormat.runes) {
      final command = String.fromCharCode(rune);
      if (escaped) {
        buf.write(command);
        escaped = false;
        continue;
      }
      if (i >= ii) {
        break;
      }
      switch (command) {
        case '?':
          buf.write(currCase(source[i++]));
        case 'X':
          while (i < ii) {
            final c = source.codeUnitAt(i);
            final char = source[i++];
            if (_isLower(c) || _isUpper(c) || _isDigit(c)) {
              buf.write(currCase(char));
              break;
            }
          }
        case 'A':
          while (i < ii) {
            final c = source.codeUnitAt(i);
            final char = source[i++];
            if (_isLower(c) || _isUpper(c)) {
              buf.write(currCase(char));
              break;
            }
          }
        case '9':
          while (i < ii) {
            final c = source.codeUnitAt(i);
            final char = source[i++];
            if (_isDigit(c)) {
              buf.write(char);
              break;
            }
          }
        case '*':
          while (i < ii) {
            buf.write(currCase(source[i++]));
          }
        case r'\':
          escaped = true;
        case '>':
          currCase = upper;
        case '<':
          currCase = lower;
        case '=':
          currCase = identity;
        default:
          buf.write(command);
      }
    }

    return buf.toString();
  }

  DateTime? _tryToGuessDate(String cFormat, String cDate) {
    // We use the format to know the order of day, month, year, ...
    final cache = _dateActionsCache ??= {};
    var actions = cache[cFormat];
    if (actions == null) {
      actions = cache[cFormat] = <_GuessAction>[];
      for (final match in _guessPattern.allMatches(cFormat)) {
        if (match.group(1) != null) {
          actions.add((n, data) {
            if (n >= 1 && n <= 31) {
              data.day = n;
              return true;
            }
            return false;
          });
        } else if (match.group(2) != null) {
          actions.add((n, data) {
            if (n >= 1 && n <= 12) {
              data.month = n - 1;
              return true;
            }
            return false;
          });
        } else if (match.group(3) != null) {
          actions.add((n, data) {
            if (n < 50) {
              n += 2000;
            } else if (n < 100) {
              n += 1900;
            }
            data.year = n;
            return true;
          });
        } else if (match.group(4) != null) {
          actions.add((n, data) {
            if (n >= 0 && n <= 23) {
              data.hours = n;
              return true;
            }
            return false;
          });
        } else if (match.group(5) != null) {
          actions.add((n, data) {
            if (n >= 0 && n <= 59) {
              data.minutes = n;
              return true;
            }
            return false;
          });
        } else if (match.group(6) != null) {
          actions.add((n, data) {
            if (n >= 0 && n <= 59) {
              data.seconds = n;
              return true;
            }
            return false;
          });
        }
      }
    }

    var i = 0;
    final data = _DateData(year: DateTime.now().year, hours: 12);
    for (final match in _digits.allMatches(cDate)) {
      if (i < actions.length) {
        if (!actions[i++](int.parse(match.group(0)!), data)) {
          return null;
        }
      } else {
        break;
      }
    }

    if (i == 0) {
      return null;
    }

    return jsLocalDate(
      data.year,
      data.month,
      data.day,
      data.hours,
      data.minutes,
      data.seconds,
    );
  }

  /// Parses [cDate] according to an Acrobat date format, or one of the
  /// predefined formats `0`, `1` and `2`.
  ///
  /// When the string doesn't match the format exactly, the date is guessed
  /// from the order of the components in the format. Returns `null` when no
  /// date can be built (JavaScript returns `null` or an invalid date).
  DateTime? scand(Object cFormat, Object? cDate) => scandInternal(
        cFormat,
        cDate,
      );

  /// Implementation of [scand]; in [strict] mode no guess is attempted.
  ///
  /// Corresponds to `Util._scand` in pdf.js, used by `AForm`.
  DateTime? scandInternal(Object cFormat, Object? cDate,
      {bool strict = false}) {
    if (cDate is! String) {
      return switch (cDate) {
        final DateTime date => date,
        final num ms when ms.isFinite =>
          DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
        _ => null,
      };
    }

    if (cDate.isEmpty) {
      return DateTime.now();
    }

    switch (cFormat) {
      case 0:
        return scand('D:yyyymmddHHMMss', cDate);
      case 1:
        return scand('yyyy.mm.dd HH:MM:ss', cDate);
      case 2:
        return scand('m/d/yy h:MM:ss tt', cDate);
    }

    final format = cFormat as String;
    final (re, actions) = _scandCache.putIfAbsent(format, () {
      final handlers = _scandHandlers();
      // escape the string
      final escapedFormat = format.replaceAllMapped(
        _regExpSpecialChars,
        (m) => '\\${m.group(0)}',
      );
      final actions = <_ScandAction>[];

      final source = escapedFormat.replaceAllMapped(_scandPattern, (m) {
        final handler = handlers[m.group(1)!]!;
        actions.add(handler.action);
        return handler.pattern;
      });

      return (RegExp('^$source\$'), actions);
    });

    final matches = re.firstMatch(cDate);
    if (matches == null || matches.groupCount != actions.length) {
      return strict ? null : _tryToGuessDate(format, cDate);
    }

    final data = _DateData(
      year: 2000, // 2000 because it's 00 in yy format.
    );
    for (var i = 0; i < actions.length; i++) {
      actions[i](matches.group(i + 1)!, data);
    }
    if (data.am != null) {
      data.hours = (data.hours % 12) + (data.am! ? 0 : 12);
    }

    return jsLocalDate(
      data.year,
      data.month,
      data.day,
      data.hours,
      data.minutes,
      data.seconds,
    );
  }

  static Map<String, _ScandHandler> _scandHandlers() {
    const months = _months;
    const days = _days;
    void setMonth(String value, _DateData data) =>
        data.month = int.parse(value) - 1;
    void setDay(String value, _DateData data) => data.day = int.parse(value);
    void setHours(String value, _DateData data) =>
        data.hours = int.parse(value);
    void setMinutes(String value, _DateData data) =>
        data.minutes = int.parse(value);
    void setSeconds(String value, _DateData data) =>
        data.seconds = int.parse(value);

    return {
      'mmmm': _ScandHandler(
        '(${months.join('|')})',
        (value, data) => data.month = months.indexOf(value),
      ),
      'mmm': _ScandHandler(
        '(${months.map((month) => month.substring(0, 3)).join('|')})',
        (value, data) => data.month =
            months.indexWhere((month) => month.substring(0, 3) == value),
      ),
      'mm': _ScandHandler(r'(\d{2})', setMonth),
      'm': _ScandHandler(r'(\d{1,2})', setMonth),
      // As in pdf.js, week day names set the day of the month to the index of
      // the week day.
      'dddd': _ScandHandler(
        '(${days.join('|')})',
        (value, data) => data.day = days.indexOf(value),
      ),
      'ddd': _ScandHandler(
        '(${days.map((day) => day.substring(0, 3)).join('|')})',
        (value, data) =>
            data.day = days.indexWhere((day) => day.substring(0, 3) == value),
      ),
      'dd': _ScandHandler(r'(\d{2})', setDay),
      'd': _ScandHandler(r'(\d{1,2})', setDay),
      'yyyy': _ScandHandler(
        r'(\d{4})',
        (value, data) => data.year = int.parse(value),
      ),
      'yy': _ScandHandler(
        r'(\d{2})',
        (value, data) => data.year = 2000 + int.parse(value),
      ),
      'HH': _ScandHandler(r'(\d{2})', setHours),
      'H': _ScandHandler(r'(\d{1,2})', setHours),
      'hh': _ScandHandler(r'(\d{2})', setHours),
      'h': _ScandHandler(r'(\d{1,2})', setHours),
      'MM': _ScandHandler(r'(\d{2})', setMinutes),
      'M': _ScandHandler(r'(\d{1,2})', setMinutes),
      'ss': _ScandHandler(r'(\d{2})', setSeconds),
      's': _ScandHandler(r'(\d{1,2})', setSeconds),
      'tt': _ScandHandler('([aApP][mM])', (value, data) {
        final char = value[0];
        data.am = char == 'a' || char == 'A';
      }),
      't': _ScandHandler('([aApP])', (value, data) {
        data.am = value == 'a' || value == 'A';
      }),
    };
  }

  void spansToXML() {
    /* Not implemented */
  }

  void stringFromStream() {
    /* Not implemented */
  }

  void xmlToSpans() {
    /* Not implemented */
  }
}
