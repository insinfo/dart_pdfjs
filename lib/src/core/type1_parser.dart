// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:typed_data';

import '../shared/util.dart';
import 'base_stream.dart';
import 'core_utils.dart';
import 'encodings.dart';
import 'stream.dart';

// Hinting is currently disabled due to unknown problems on windows
// in tracemonkey and various other pdfs with type1 fonts.
const bool hintingEnabled = false;

const Map<String, List<int>> _commandMap = {
  'hstem': [1],
  'vstem': [3],
  'vmoveto': [4],
  'rlineto': [5],
  'hlineto': [6],
  'vlineto': [7],
  'rrcurveto': [8],
  'callsubr': [10],
  'flex': [12, 35],
  'drop': [12, 18],
  'endchar': [14],
  'rmoveto': [21],
  'hmoveto': [22],
  'vhcurveto': [30],
  'hvcurveto': [31],
};

/// Mirrors JavaScript's `Number.isInteger`.
bool _isInteger(num value) =>
    value is int || (value.isFinite && value == value.truncateToDouble());

/// Mirrors JavaScript's `value | 0` (ToInt32).
int _toInt32(num value) {
  if (value is int) {
    return value.toSigned(32);
  }
  if (!value.isFinite) {
    return 0;
  }
  return value.truncate().toSigned(32);
}

/// CharStrings are encoded following the CharString Encoding sequence
/// describe in Chapter 6 of the "Adobe Type1 Font Format" specification.
/// The value in a byte indicates a command, a number, or subsequent bytes
/// that are to be interpreted in a special way.
///
/// CharString Number Encoding:
///  A CharString byte containing the values from 32 through 255 inclusive
///  indicate an integer. These values are decoded in four ranges.
///
/// 1. A CharString byte containing a value, v, between 32 and 246 inclusive,
/// indicate the integer v - 139. Thus, the integer values from -107 through
/// 107 inclusive may be encoded in single byte.
///
/// 2. A CharString byte containing a value, v, between 247 and 250 inclusive,
/// indicates an integer involving the next byte, w, according to the formula:
/// [(v - 247) x 256] + w + 108
///
/// 3. A CharString byte containing a value, v, between 251 and 254 inclusive,
/// indicates an integer involving the next byte, w, according to the formula:
/// -[(v - 251) * 256] - w - 108
///
/// 4. A CharString containing the value 255 indicates that the next 4 bytes
/// are a two complement signed integer. The first of these bytes contains the
/// highest order bits, the second byte contains the next higher order bits
/// and the fourth byte contain the lowest order bits.
///
///
/// CharString Command Encoding:
///  CharStrings commands are encoded in 1 or 2 bytes.
///
///  Single byte commands are encoded in 1 byte that contains a value between
///  0 and 31 inclusive.
///  If a command byte contains the value 12, then the value in the next byte
///  indicates a command. This "escape" mechanism allows many extra commands
///  to be encoded and this encoding technique helps to minimize the length of
///  the charStrings.
class Type1CharString {
  num width = 0;

  num lsb = 0;

  bool flexing = false;

  List<int> output = <int>[];

  List<num> stack = <num>[];

  List<num>? seac;

  bool convert(
    Uint8List encoded,
    List<Uint8List?> subrs,
    bool seacAnalysisEnabled,
  ) {
    final count = encoded.length;
    var error = false;
    num wx, sbx;
    num subrNumber;

    // Reading past the end of the data yields `undefined` in JavaScript, which
    // becomes `NaN`/0 in the arithmetic below; mirror that with 0.
    int byteAt(int index) => index < count ? encoded[index] : 0;

    for (var i = 0; i < count; i++) {
      var value = encoded[i];
      if (value < 32) {
        if (value == 12) {
          value = ++i < count ? (12 << 8) + encoded[i] : -1;
        }
        switch (value) {
          case 1: // hstem
            if (!hintingEnabled) {
              stack = <num>[];
              break;
            }
            error = executeCommand(2, _commandMap['hstem']!);
            break;
          case 3: // vstem
            if (!hintingEnabled) {
              stack = <num>[];
              break;
            }
            error = executeCommand(2, _commandMap['vstem']!);
            break;
          case 4: // vmoveto
            if (flexing) {
              if (stack.isEmpty) {
                error = true;
                break;
              }
              // Add the dx for flex and but also swap the values so they are
              // the right order.
              final dy = stack.removeLast();
              stack
                ..add(0)
                ..add(dy);
              break;
            }
            error = executeCommand(1, _commandMap['vmoveto']!);
            break;
          case 5: // rlineto
            error = executeCommand(2, _commandMap['rlineto']!);
            break;
          case 6: // hlineto
            error = executeCommand(1, _commandMap['hlineto']!);
            break;
          case 7: // vlineto
            error = executeCommand(1, _commandMap['vlineto']!);
            break;
          case 8: // rrcurveto
            error = executeCommand(6, _commandMap['rrcurveto']!);
            break;
          case 9: // closepath
            // closepath is a Type1 command that does not take argument and is
            // useless in Type2 and it can simply be ignored.
            stack = <num>[];
            break;
          case 10: // callsubr
            if (stack.isEmpty) {
              error = true;
              break;
            }
            subrNumber = stack.removeLast();
            final subr = _isInteger(subrNumber) &&
                    subrNumber >= 0 &&
                    subrNumber < subrs.length
                ? subrs[subrNumber.toInt()]
                : null;
            if (subr == null) {
              error = true;
              break;
            }
            error = convert(subr, subrs, seacAnalysisEnabled);
            break;
          case 11: // return
            return error;
          case 13: // hsbw
            if (stack.length < 2) {
              error = true;
              break;
            }
            // To convert to type2 we have to move the width value to the
            // first part of the charstring and then use hmoveto with lsb.
            wx = stack.removeLast();
            sbx = stack.removeLast();
            lsb = sbx;
            width = wx;
            stack
              ..add(wx)
              ..add(sbx);
            error = executeCommand(2, _commandMap['hmoveto']!);
            break;
          case 14: // endchar
            output.add(_commandMap['endchar']![0]);
            break;
          case 21: // rmoveto
            if (flexing) {
              break;
            }
            error = executeCommand(2, _commandMap['rmoveto']!);
            break;
          case 22: // hmoveto
            if (flexing) {
              // Add the dy for flex.
              stack.add(0);
              break;
            }
            error = executeCommand(1, _commandMap['hmoveto']!);
            break;
          case 30: // vhcurveto
            error = executeCommand(4, _commandMap['vhcurveto']!);
            break;
          case 31: // hvcurveto
            error = executeCommand(4, _commandMap['hvcurveto']!);
            break;
          case const ((12 << 8) + 0): // dotsection
            // dotsection is a Type1 command to specify some hinting feature
            // for dots that do not take a parameter and it can safely be
            // ignored for Type2.
            stack = <num>[];
            break;
          case const ((12 << 8) + 1): // vstem3
            if (!hintingEnabled) {
              stack = <num>[];
              break;
            }
            // [vh]stem3 are Type1 only and Type2 supports [vh]stem with
            // multiple parameters, so instead of returning [vh]stem3 take a
            // shortcut and return [vhstem] instead.
            error = executeCommand(2, _commandMap['vstem']!);
            break;
          case const ((12 << 8) + 2): // hstem3
            if (!hintingEnabled) {
              stack = <num>[];
              break;
            }
            // See vstem3.
            error = executeCommand(2, _commandMap['hstem']!);
            break;
          case const ((12 << 8) + 6): // seac
            // seac is like type 2's special endchar but it doesn't use the
            // first argument asb, so remove it.
            if (seacAnalysisEnabled) {
              final asb =
                  stack.length >= 5 ? stack[stack.length - 5] : double.nan;
              final start = stack.length >= 4 ? stack.length - 4 : 0;
              final spliced = stack.sublist(start);
              stack.removeRange(start, stack.length);
              while (spliced.length < 4) {
                spliced.add(double.nan);
              }
              spliced[0] += lsb - asb;
              seac = spliced;
              error = executeCommand(0, _commandMap['endchar']!);
            } else {
              error = executeCommand(4, _commandMap['endchar']!);
            }
            break;
          case const ((12 << 8) + 7): // sbw
            if (stack.length < 4) {
              error = true;
              break;
            }
            // To convert to type2 we have to move the width value to the
            // first part of the charstring and then use rmoveto with
            // (dx, dy). The height argument will not be used for vmtx and
            // vhea tables reconstruction -- ignoring it.
            stack.removeLast(); // wy
            wx = stack.removeLast();
            final sby = stack.removeLast();
            sbx = stack.removeLast();
            lsb = sbx;
            width = wx;
            stack
              ..add(wx)
              ..add(sbx)
              ..add(sby);
            error = executeCommand(3, _commandMap['rmoveto']!);
            break;
          case const ((12 << 8) + 12): // div
            if (stack.length < 2) {
              error = true;
              break;
            }
            final num2 = stack.removeLast();
            final num1 = stack.removeLast();
            stack.add(num1 / num2);
            break;
          case const ((12 << 8) + 16): // callothersubr
            if (stack.length < 2) {
              error = true;
              break;
            }
            subrNumber = stack.removeLast();
            final numArgs = stack.removeLast();
            if (subrNumber == 0 && numArgs == 3) {
              final start = stack.length >= 17 ? stack.length - 17 : 0;
              final flexArgs = stack.sublist(start);
              stack.removeRange(start, stack.length);
              while (flexArgs.length < 17) {
                flexArgs.add(double.nan);
              }
              stack.addAll(<num>[
                flexArgs[2] + flexArgs[0], // bcp1x + rpx
                flexArgs[3] + flexArgs[1], // bcp1y + rpy
                flexArgs[4], // bcp2x
                flexArgs[5], // bcp2y
                flexArgs[6], // p2x
                flexArgs[7], // p2y
                flexArgs[8], // bcp3x
                flexArgs[9], // bcp3y
                flexArgs[10], // bcp4x
                flexArgs[11], // bcp4y
                flexArgs[12], // p3x
                flexArgs[13], // p3y
                flexArgs[14], // flexDepth
                // 15 = finalx unused by flex
                // 16 = finaly unused by flex
              ]);
              error = executeCommand(13, _commandMap['flex']!, true);
              flexing = false;
              stack
                ..add(flexArgs[15])
                ..add(flexArgs[16]);
            } else if (subrNumber == 1 && numArgs == 0) {
              flexing = true;
            }
            break;
          case const ((12 << 8) + 17): // pop
            // Ignore this since it is only used with othersubr.
            break;
          case const ((12 << 8) + 33): // setcurrentpoint
            // Ignore for now.
            stack = <num>[];
            break;
          default:
            warn('Unknown type 1 charstring command of "$value"');
            break;
        }
        if (error) {
          break;
        }
        continue;
      } else if (value <= 246) {
        value -= 139;
      } else if (value <= 250) {
        value = (value - 247) * 256 + byteAt(++i) + 108;
      } else if (value <= 254) {
        value = -((value - 251) * 256) - byteAt(++i) - 108;
      } else {
        value = (((byteAt(++i) & 0xff) << 24) |
                ((byteAt(++i) & 0xff) << 16) |
                ((byteAt(++i) & 0xff) << 8) |
                ((byteAt(++i) & 0xff) << 0))
            .toSigned(32);
      }
      stack.add(value);
    }
    return error;
  }

  bool executeCommand(
    int howManyArgs,
    List<int> command, [
    bool keepStack = false,
  ]) {
    final stackLength = stack.length;
    if (howManyArgs > stackLength) {
      return true;
    }
    final start = stackLength - howManyArgs;
    for (var i = start; i < stackLength; i++) {
      final value = stack[i];
      if (_isInteger(value)) {
        final intValue = value.toInt();
        output.addAll([28, (intValue >> 8) & 0xff, intValue & 0xff]);
      } else {
        // fixed point
        final fixed = _toInt32(65536 * value);
        output.addAll([
          255,
          (fixed >> 24) & 0xff,
          (fixed >> 16) & 0xff,
          (fixed >> 8) & 0xff,
          fixed & 0xff,
        ]);
      }
    }
    output.addAll(command);
    if (keepStack) {
      stack.removeRange(start, start + howManyArgs);
    } else {
      stack.length = 0;
    }
    return false;
  }
}

// Decrypt a Sequence of Ciphertext Bytes to Produce the Original Sequence
// of Plaintext Bytes. The function takes a key as a parameter which can be
// for decrypting the eexec block or for decoding charStrings.
const int eexecEncryptKey = 55665;
const int charStrsEncryptKey = 4330;

bool isHexDigit(int code) {
  return (code >= 48 && code <= 57) || // '0'-'9'
      (code >= 65 && code <= 70) || // 'A'-'F'
      (code >= 97 && code <= 102); // 'a'-'f'
}

Uint8List decrypt(Uint8List data, int key, int discardNumber) {
  if (discardNumber >= data.length) {
    return Uint8List(0);
  }
  const c1 = 52845, c2 = 22719;
  var r = key;
  for (var i = 0; i < discardNumber; i++) {
    r = ((data[i] + r) * c1 + c2) & ((1 << 16) - 1);
  }
  final discard = discardNumber < 0 ? 0 : discardNumber;
  final count = data.length - discard;
  final decrypted = Uint8List(count);
  for (var i = discard, j = 0; j < count; i++, j++) {
    final value = data[i];
    decrypted[j] = value ^ (r >> 8);
    r = ((value + r) * c1 + c2) & ((1 << 16) - 1);
  }
  return decrypted;
}

Uint8List decryptAscii(Uint8List data, int key, int discardNumber) {
  const c1 = 52845, c2 = 22719;
  var r = key;
  final count = data.length, maybeLength = count >>> 1;
  final decrypted = Uint8List(maybeLength);
  var j = 0;
  for (var i = 0; i < count; i++) {
    final digit1 = data[i];
    if (!isHexDigit(digit1)) {
      continue;
    }
    i++;
    var digit2 = 0;
    while (i < count && !isHexDigit((digit2 = data[i]))) {
      i++;
    }
    if (i < count) {
      final value = int.parse(
        String.fromCharCodes([digit1, digit2]),
        radix: 16,
      );
      decrypted[j++] = value ^ (r >> 8);
      r = ((value + r) * c1 + c2) & ((1 << 16) - 1);
    }
  }
  if (discardNumber >= j) {
    return Uint8List(0);
  }
  return decrypted.sublist(discardNumber, j);
}

bool isSpecial(int c) {
  return c == /* '/' = */ 0x2f ||
      c == /* '[' = */ 0x5b ||
      c == /* ']' = */ 0x5d ||
      c == /* '{' = */ 0x7b ||
      c == /* '}' = */ 0x7d ||
      c == /* '(' = */ 0x28 ||
      c == /* ')' = */ 0x29;
}

final RegExp _jsIntRegExp = RegExp(r'^\s*([+-]?\d+)');
final RegExp _jsFloatRegExp = RegExp(
  r'^\s*([+-]?(?:Infinity|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?))',
);

/// Mirrors JavaScript's `parseFloat`, returning `NaN` for invalid input.
double _parseFloat(String? token) {
  final match = _jsFloatRegExp.firstMatch(token ?? '0');
  if (match == null) {
    return double.nan;
  }
  final str = match.group(1)!;
  if (str.endsWith('Infinity')) {
    return str.startsWith('-') ? double.negativeInfinity : double.infinity;
  }
  return double.parse(str);
}

/// Mirrors JavaScript's `parseInt(token, 10) | 0`.
int _parseInt(String? token) {
  final match = _jsIntRegExp.firstMatch(token ?? '0');
  if (match == null) {
    return 0;
  }
  final value = BigInt.parse(match.group(1)!);
  return value.toSigned(32).toInt();
}

/// A charstring, converted to the Type2 format, as extracted from the
/// `CharStrings` dictionary of a Type1 font program.
class Type1CharStringObject {
  Type1CharStringObject({
    required this.glyphName,
    required this.charstring,
    required this.width,
    required this.lsb,
    required this.seac,
  });

  final String glyphName;
  final List<int> charstring;
  final num width;
  final num lsb;
  final List<num>? seac;
}

/// The result of [Type1Parser.extractFontProgram].
class Type1FontProgram {
  Type1FontProgram(this.privateData)
      : properties = <String, dynamic>{'privateData': privateData};

  /// Sparse list of subroutines, i.e. it may contain `null` entries.
  List<Uint8List?> subrs = <Uint8List?>[];

  final List<Type1CharStringObject> charstrings = <Type1CharStringObject>[];

  /// The font properties extracted from the font program, i.e. only the
  /// `privateData` entry.
  final Map<String, dynamic> properties;

  final Map<String, Object> privateData;
}

/// Type1Parser encapsulate the needed code for parsing a Type1 font program.
/// Some of its logic depends on the Type2 charstrings structure.
/// NOTE: This doesn't really parse the font since that would require
///       evaluation of PostScript, but it is possible in most cases to extract
///       what we need without a full parse.
class Type1Parser {
  Type1Parser(BaseStream stream, bool encrypted, bool seacAnalysisEnabled)
      : seacAnalysisEnabled = seacAnalysisEnabled {
    if (encrypted) {
      final data = stream.getBytes();
      int at(int i) => i < data.length ? data[i] : -1;
      final isBinary = !((isHexDigit(at(0)) || isWhiteSpace(at(0))) &&
          isHexDigit(at(1)) &&
          isHexDigit(at(2)) &&
          isHexDigit(at(3)) &&
          isHexDigit(at(4)) &&
          isHexDigit(at(5)) &&
          isHexDigit(at(6)) &&
          isHexDigit(at(7)));
      stream = Stream(
        isBinary
            ? decrypt(data, eexecEncryptKey, 4)
            : decryptAscii(data, eexecEncryptKey, 4),
      );
    }
    this.stream = stream;
    nextChar();
  }

  final bool seacAnalysisEnabled;

  late final BaseStream stream;

  int currentChar = -1;

  List<double> readNumberArray() {
    getToken(); // read '[' or '{' (arrays can start with either)
    final array = <double>[];
    while (true) {
      final token = getToken();
      if (token == null || token == ']' || token == '}') {
        break;
      }
      array.add(_parseFloat(token.isEmpty ? '0' : token));
    }
    return array;
  }

  double readNumber() {
    final token = getToken();
    return _parseFloat(token == null || token.isEmpty ? '0' : token);
  }

  int readInt() {
    // Use '| 0' to prevent setting a double into length such as the double
    // does not flow into the loop variable.
    final token = getToken();
    return _parseInt(token == null || token.isEmpty ? '0' : token);
  }

  int readBoolean() {
    final token = getToken();
    // Use 1 and 0 since that's what type2 charstrings use.
    return token == 'true' ? 1 : 0;
  }

  int nextChar() {
    return currentChar = stream.getByte();
  }

  int prevChar() {
    stream.skip(-2);
    return currentChar = stream.getByte();
  }

  String? getToken() {
    // Eat whitespace and comments.
    var comment = false;
    var ch = currentChar;
    while (true) {
      if (ch == -1) {
        return null;
      }

      if (comment) {
        if (ch == 0x0a || ch == 0x0d) {
          comment = false;
        }
      } else if (ch == /* '%' = */ 0x25) {
        comment = true;
      } else if (!isWhiteSpace(ch)) {
        break;
      }
      ch = nextChar();
    }
    if (isSpecial(ch)) {
      nextChar();
      return String.fromCharCode(ch);
    }
    final token = StringBuffer();
    do {
      token.writeCharCode(ch);
      ch = nextChar();
    } while (ch >= 0 && !isWhiteSpace(ch) && !isSpecial(ch));
    return token.toString();
  }

  Uint8List readCharStrings(Uint8List bytes, num lenIV) {
    if (lenIV == -1) {
      // This isn't in the spec, but Adobe's tx program handles -1
      // as plain text.
      return bytes;
    }
    if (!lenIV.isFinite) {
      return Uint8List(0);
    }
    return decrypt(bytes, charStrsEncryptKey, lenIV.ceil());
  }

  /// Returns an object containing a Subrs array and a CharStrings
  /// array extracted from and eexec encrypted block of data
  Type1FontProgram extractFontProgram(Map<String, dynamic> properties) {
    final stream = this.stream;

    final subrs = <Uint8List?>[];
    final charstrings = <({String? glyph, Uint8List encoded})>[];
    final privateData = <String, Object>{'lenIV': 4};
    final program = Type1FontProgram(privateData);
    String? token;
    int length;
    Uint8List data;
    num lenIV;
    while ((token = getToken()) != null) {
      if (token != '/') {
        continue;
      }
      token = getToken();
      switch (token) {
        case 'CharStrings':
          // The number immediately following CharStrings must be greater or
          // equal to the number of CharStrings.
          getToken();
          getToken(); // read in 'dict'
          getToken(); // read in 'dup'
          getToken(); // read in 'begin'
          while (true) {
            token = getToken();
            if (token == null || token == 'end') {
              break;
            }

            if (token != '/') {
              continue;
            }
            final glyph = getToken();
            length = readInt();
            getToken(); // read in 'RD' or '-|'
            data = length > 0 ? stream.getBytes(length) : Uint8List(0);
            lenIV = privateData['lenIV']! as num;
            final encoded = readCharStrings(data, lenIV);
            nextChar();
            token = getToken(); // read in 'ND' or '|-'
            if (token == 'noaccess') {
              getToken(); // read in 'def'
            } else if (token == '/') {
              // The expected 'ND' or '|-' token is missing, avoid swallowing
              // the start of the next glyph (fixes issue14462_reduced.pdf).
              prevChar();
            }
            charstrings.add((glyph: glyph, encoded: encoded));
          }
          break;
        case 'Subrs':
          readInt(); // num
          getToken(); // read in 'array'
          while (getToken() == 'dup') {
            final index = readInt();
            length = readInt();
            getToken(); // read in 'RD' or '-|'
            data = length > 0 ? stream.getBytes(length) : Uint8List(0);
            lenIV = privateData['lenIV']! as num;
            final encoded = readCharStrings(data, lenIV);
            nextChar();
            token = getToken(); // read in 'NP' or '|'
            if (token == 'noaccess') {
              getToken(); // read in 'put'
            }
            if (index >= 0) {
              while (subrs.length <= index) {
                subrs.add(null);
              }
              subrs[index] = encoded;
            }
          }
          break;
        case 'BlueValues':
        case 'OtherBlues':
        case 'FamilyBlues':
        case 'FamilyOtherBlues':
          final blueArray = readNumberArray();
          // *Blue* values may contain invalid data: disables reading of
          // those values when hinting is disabled.
          if (blueArray.isNotEmpty &&
              blueArray.length % 2 == 0 &&
              hintingEnabled) {
            privateData[token!] = blueArray;
          }
          break;
        case 'StemSnapH':
        case 'StemSnapV':
          privateData[token!] = readNumberArray();
          break;
        case 'StdHW':
        case 'StdVW':
          final array = readNumberArray();
          if (array.isNotEmpty) {
            privateData[token!] = array[0];
          } else {
            // `readNumberArray()[0]` is `undefined` in JavaScript.
            privateData.remove(token);
          }
          break;
        case 'BlueShift':
        case 'lenIV':
        case 'BlueFuzz':
        case 'BlueScale':
        case 'LanguageGroup':
          privateData[token!] = readNumber();
          break;
        case 'ExpansionFactor':
          // Firefox doesn't render correctly a font with a null factor on
          // Windows (see issue 15289), hence we just reset it to its default
          // value (0.06).
          final value = readNumber();
          privateData[token!] = value == 0 || value.isNaN ? 0.06 : value;
          break;
        case 'ForceBold':
          privateData[token!] = readBoolean();
          break;
      }
    }

    for (final (:encoded, :glyph) in charstrings) {
      final charString = Type1CharString();
      final error = charString.convert(encoded, subrs, seacAnalysisEnabled);
      var output = charString.output;
      if (error) {
        // It seems when FreeType encounters an error while evaluating a glyph
        // that it completely ignores the glyph so we'll mimic that behaviour
        // here and put an endchar to make the validator happy.
        output = <int>[14];
      }
      final charStringObject = Type1CharStringObject(
        glyphName: glyph ?? 'null',
        charstring: output,
        width: charString.width,
        lsb: charString.lsb,
        seac: charString.seac,
      );
      if (glyph == '.notdef') {
        // Make sure .notdef is at index zero (issue #11477).
        program.charstrings.insert(0, charStringObject);
      } else {
        program.charstrings.add(charStringObject);
      }

      // Attempt to replace missing widths, from the font dictionary /Widths
      // entry, with ones from the font data (fixes issue11150_reduced.pdf).
      final builtInEncoding = properties['builtInEncoding'];
      if (builtInEncoding is List) {
        final index = builtInEncoding.indexOf(glyph);
        final widths = properties['widths'];
        final firstChar = properties['firstChar'];
        final lastChar = properties['lastChar'];
        if (index > -1 &&
            widths is Map &&
            widths[index] == null &&
            firstChar is num &&
            lastChar is num &&
            index >= firstChar &&
            index <= lastChar) {
          widths[index] = charString.width;
        }
      }
    }

    program.subrs = subrs;
    return program;
  }

  void extractFontHeader(Map<String, dynamic> properties) {
    String? token;
    while ((token = getToken()) != null) {
      if (token != '/') {
        continue;
      }
      token = getToken();
      switch (token) {
        case 'FontMatrix':
          final matrix = readNumberArray();
          properties['fontMatrix'] = matrix;
          break;
        case 'Encoding':
          final encodingArg = getToken();
          List<String?>? encoding;
          if (encodingArg == null || !RegExp(r'^\d+$').hasMatch(encodingArg)) {
            // encoding name is specified
            encoding = encodingArg == null ? null : getEncoding(encodingArg);
          } else {
            encoding = <String?>[];
            final size = _parseInt(encodingArg);
            getToken(); // read in 'array'

            for (var j = 0; j < size; j++) {
              token = getToken();
              // skipping till first dup or def (e.g. ignoring for statement)
              while (token != 'dup' && token != 'def') {
                token = getToken();
                if (token == null) {
                  return; // invalid header
                }
              }
              if (token == 'def') {
                break; // read all array data
              }
              final index = readInt();
              getToken(); // read in '/'
              final glyph = getToken();
              if (index >= 0) {
                while (encoding.length <= index) {
                  encoding.add(null);
                }
                encoding[index] = glyph;
              }
              getToken(); // read the in 'put'
            }
          }
          properties['builtInEncoding'] = encoding;
          break;
        case 'FontBBox':
          final fontBBox = readNumberArray();
          // adjusting ascent/descent
          final bbox1 = fontBBox.length > 1 ? fontBBox[1] : double.nan;
          final bbox3 = fontBBox.length > 3 ? fontBBox[3] : double.nan;
          properties['ascent'] = _jsMax(bbox3, bbox1);
          properties['descent'] = _jsMin(bbox1, bbox3);
          properties['ascentScaled'] = true;
          break;
      }
    }
  }
}

double _jsMax(double a, double b) =>
    a.isNaN || b.isNaN ? double.nan : (a > b ? a : b);

double _jsMin(double a, double b) =>
    a.isNaN || b.isNaN ? double.nan : (a < b ? a : b);
