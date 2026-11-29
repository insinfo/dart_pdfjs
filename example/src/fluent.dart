// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// A compact, dependency-free port of the subset of Project Fluent's runtime
/// (`@fluent/bundle`) used by the PDF.js viewer.
///
/// The parser follows the lenient runtime parser of `FluentResource`: entries
/// are located at the start of lines, comments and junk are skipped, and
/// syntax errors only discard the entry being parsed. The resolver follows
/// `FluentBundle.formatPattern`, including select expressions with plural
/// categories, message/term references, function calls, cyclic reference
/// detection and Unicode bidi isolation of placeables.
///
/// Locale-sensitive formatting (numbers, dates and plural categories) is
/// delegated to a [FluentIntl] implementation; [BasicFluentIntl] is a small
/// pure-Dart fallback, while the browser viewer injects one backed by the
/// JavaScript `Intl` API.
library;

import 'dart:math' as math;

// ---------------------------------------------------------------------------
// AST (the runtime representation used by `@fluent/bundle`).
// ---------------------------------------------------------------------------

/// One element of a complex pattern: either a [String] text run or a
/// [FluentExpression] placeable.
typedef FluentPatternElement = Object;

/// A parsed pattern. Simple patterns are plain text; complex patterns contain
/// placeables.
sealed class FluentPattern {
  const FluentPattern();
}

final class FluentTextPattern extends FluentPattern {
  const FluentTextPattern(this.text);

  final String text;
}

final class FluentComplexPattern extends FluentPattern {
  FluentComplexPattern(this.elements);

  /// Each element is either a [String] or a [FluentExpression].
  final List<FluentPatternElement> elements;
}

/// Expressions which may appear inside a placeable.
sealed class FluentExpression {
  const FluentExpression();
}

final class FluentStringLiteral extends FluentExpression {
  const FluentStringLiteral(this.value);

  final String value;
}

final class FluentNumberLiteral extends FluentExpression {
  const FluentNumberLiteral(this.value, this.precision);

  final num value;

  /// The number of fraction digits written in the source.
  final int precision;
}

final class FluentVariableReference extends FluentExpression {
  const FluentVariableReference(this.name);

  final String name;
}

final class FluentMessageReference extends FluentExpression {
  const FluentMessageReference(this.name, this.attr);

  final String name;
  final String? attr;
}

final class FluentTermReference extends FluentExpression {
  const FluentTermReference(this.name, this.attr, this.args);

  final String name;
  final String? attr;
  final List<FluentExpression> args;
}

final class FluentFunctionReference extends FluentExpression {
  const FluentFunctionReference(this.name, this.args);

  final String name;
  final List<FluentExpression> args;
}

/// A named argument (`name: literal`) of a call expression.
final class FluentNamedArgument extends FluentExpression {
  const FluentNamedArgument(this.name, this.value);

  final String name;
  final FluentExpression value;
}

final class FluentVariant {
  const FluentVariant(this.key, this.value);

  /// Either a [FluentStringLiteral] (identifier key) or a
  /// [FluentNumberLiteral].
  final FluentExpression key;
  final FluentPattern value;
}

final class FluentSelectExpression extends FluentExpression {
  const FluentSelectExpression(this.selector, this.variants, this.star);

  final FluentExpression selector;
  final List<FluentVariant> variants;

  /// Index of the default variant.
  final int star;
}

/// A message (`id = ...`) or a term (`-id = ...`).
final class FluentMessage {
  const FluentMessage(this.id, this.value, this.attributes);

  final String id;
  final FluentPattern? value;
  final Map<String, FluentPattern> attributes;
}

// ---------------------------------------------------------------------------
// Parser (port of `@fluent/bundle/esm/resource.js`).
// ---------------------------------------------------------------------------

/// Thrown, and caught internally, for syntax errors within one entry.
final class FluentSyntaxError implements Exception {
  const FluentSyntaxError(this.message);

  final String message;

  @override
  String toString() => 'SyntaxError: $message';
}

// This regex is used to iterate through the beginnings of messages and terms.
// With the multiLine flag, the ^ matches at the beginning of every line.
final RegExp _reMessageStart =
    RegExp(r'^(-?[a-zA-Z][\w-]*) *= *', multiLine: true);

// Both Attributes and Variants are parsed in while loops. These regexes are
// used to break out of them.
final RegExp _reAttributeStart = RegExp(r'\.([a-zA-Z][\w-]*) *= *');
final RegExp _reVariantStart = RegExp(r'\*?\[');

final RegExp _reNumberLiteral = RegExp(r'(-?[0-9]+(?:\.([0-9]+))?)');
final RegExp _reIdentifier = RegExp(r'([a-zA-Z][\w-]*)');
final RegExp _reReference =
    RegExp(r'([$-])?([a-zA-Z][\w-]*)(?:\.([a-zA-Z][\w-]*))?');
final RegExp _reFunctionName = RegExp(r'^[A-Z][A-Z0-9_-]*$');

// A "run" is a sequence of text or string literal characters which don't
// require any special handling. For TextElements such special characters are:
// { (starts a placeable), and line breaks which require additional logic to
// check if the next line is indented. For StringLiterals they are: \
// (starts an escape sequence), " (ends the literal), and line breaks which
// are not allowed in StringLiterals. Note that string runs may be empty; text
// runs may not.
final RegExp _reTextRun = RegExp(r'([^{}\n\r]+)');
final RegExp _reStringRun = RegExp(r'([^\\"\n\r]*)');

// Escape sequences.
final RegExp _reStringEscape = RegExp(r'\\([\\"])');
final RegExp _reUnicodeEscape =
    RegExp(r'\\u([a-fA-F0-9]{4})|\\U([a-fA-F0-9]{6})');

// Used for trimming TextElements and indents.
final RegExp _reLeadingNewlines = RegExp(r'^\n+');
final RegExp _reTrailingSpaces = RegExp(r' +$');
// Used in makeIndent to strip spaces from blank lines and normalize CRLF to LF.
final RegExp _reBlankLines = RegExp(r' *\r?\n');
// Used in makeIndent to measure the indentation.
final RegExp _reIndent = RegExp(r'( *)$');

// Common tokens.
final RegExp _tokenBraceOpen = RegExp(r'\{\s*');
final RegExp _tokenBraceClose = RegExp(r'\s*\}');
final RegExp _tokenBracketOpen = RegExp(r'\[\s*');
final RegExp _tokenBracketClose = RegExp(r'\s*\] *');
final RegExp _tokenParenOpen = RegExp(r'\s*\(\s*');
final RegExp _tokenArrow = RegExp(r'\s*->\s*');
final RegExp _tokenColon = RegExp(r'\s*:\s*');
// Note the optional comma. As a deviation from the Fluent EBNF, the parser
// doesn't enforce commas between call arguments.
final RegExp _tokenComma = RegExp(r'\s*,?\s*');
final RegExp _tokenBlank = RegExp(r'\s+');

// Stands in for `Infinity` as the initial common indent.
const int _infiniteIndent = 0x3fffffff;

/// Fluent Resource is a structure storing parsed localization entries.
final class FluentResource {
  FluentResource(String source) : body = _FluentParser(source).parse();

  final List<FluentMessage> body;
}

/// An indentation found in a block pattern, before common-indent removal.
final class _Indent {
  _Indent(this.value, this.length);

  String value;
  final int length;
}

final class _FluentParser {
  _FluentParser(this.source);

  final String source;
  int cursor = 0;

  List<FluentMessage> parse() {
    final body = <FluentMessage>[];
    for (final next in _reMessageStart.allMatches(source)) {
      cursor = next.end;
      try {
        body.add(_parseMessage(next.group(1)!));
      } on FluentSyntaxError {
        // Don't report any Fluent syntax errors. Skip directly to the
        // beginning of the next message or term.
        continue;
      }
    }
    return body;
  }

  String? _charAt(int index) =>
      index >= 0 && index < source.length ? source[index] : null;

  // Advance the cursor by the char if it matches. May be used as a predicate
  // (was the match found?) or, if errorMessage is passed, an assertion.
  bool _consumeChar(String char, [String? errorMessage]) {
    if (_charAt(cursor) == char) {
      cursor++;
      return true;
    }
    if (errorMessage != null) {
      throw FluentSyntaxError(errorMessage);
    }
    return false;
  }

  // Advance the cursor by the token if it matches. May be used as a predicate
  // (was the match found?) or, if errorMessage is passed, an assertion.
  bool _consumeToken(RegExp re, [String? errorMessage]) {
    final result = re.matchAsPrefix(source, cursor);
    if (result != null) {
      cursor = result.end;
      return true;
    }
    if (errorMessage != null) {
      throw FluentSyntaxError(errorMessage);
    }
    return false;
  }

  bool _test(RegExp re) => re.matchAsPrefix(source, cursor) != null;

  // Execute a regex, advance the cursor, and return all capture groups.
  Match _match(RegExp re) {
    final result = re.matchAsPrefix(source, cursor);
    if (result == null) {
      throw FluentSyntaxError('Expected $re');
    }
    cursor = result.end;
    return result;
  }

  // Execute a regex, advance the cursor, and return the capture group.
  String _match1(RegExp re) => _match(re).group(1) ?? '';

  FluentMessage _parseMessage(String id) {
    final value = _parsePattern();
    final attributes = _parseAttributes();
    if (value == null && attributes.isEmpty) {
      throw const FluentSyntaxError('Expected message value or attributes');
    }
    return FluentMessage(id, value, attributes);
  }

  Map<String, FluentPattern> _parseAttributes() {
    final attrs = <String, FluentPattern>{};
    while (_test(_reAttributeStart)) {
      final name = _match1(_reAttributeStart);
      final value = _parsePattern();
      if (value == null) {
        throw const FluentSyntaxError('Expected attribute value');
      }
      attrs[name] = value;
    }
    return attrs;
  }

  FluentPattern? _parsePattern() {
    String? first;
    // First try to parse any simple text on the same line as the id.
    if (_test(_reTextRun)) {
      first = _match1(_reTextRun);
    }

    // If there's a placeable on the first line, parse a complex pattern.
    final char = _charAt(cursor);
    if (char == '{' || char == '}') {
      // Re-use the text parsed above, if possible.
      return _parsePatternElements(
        [if (first != null) first],
        _infiniteIndent,
      );
    }

    // RE_TEXT_VALUE stops at newlines. Only continue parsing the pattern if
    // what comes after the newline is indented.
    final indent = _parseIndent();
    if (indent != null) {
      if (first != null) {
        // If there's text on the first line, the blank block is part of the
        // translation content in its entirety.
        return _parsePatternElements([first, indent], indent.length);
      }
      // Otherwise, we're dealing with a block pattern, i.e. a pattern which
      // starts on a new line. Discrad the leading newlines but keep the
      // inline indent; it will be used by the dedentation logic.
      indent.value = indent.value.replaceFirst(_reLeadingNewlines, '');
      return _parsePatternElements([indent], indent.length);
    }

    if (first != null) {
      // It was just a simple inline text after all.
      return FluentTextPattern(first.replaceFirst(_reTrailingSpaces, ''));
    }

    return null;
  }

  // Parse a complex pattern as an array of elements.
  FluentPattern _parsePatternElements(List<Object> elements, int commonIndent) {
    while (true) {
      if (_test(_reTextRun)) {
        elements.add(_match1(_reTextRun));
        continue;
      }

      final char = _charAt(cursor);
      if (char == '{') {
        elements.add(_parsePlaceable());
        continue;
      }

      if (char == '}') {
        throw const FluentSyntaxError('Unbalanced closing brace');
      }

      final indent = _parseIndent();
      if (indent != null) {
        elements.add(indent);
        commonIndent = math.min(commonIndent, indent.length);
        continue;
      }

      break;
    }

    final lastIndex = elements.length - 1;
    final lastElement = elements[lastIndex];
    // Trim the trailing spaces in the last element if it's a TextElement.
    if (lastElement is String) {
      elements[lastIndex] = lastElement.replaceFirst(_reTrailingSpaces, '');
    }

    final baked = <FluentPatternElement>[];
    for (var element in elements) {
      if (element is _Indent) {
        // Dedent indented lines by the maximum common indent.
        final end = element.value.length - commonIndent;
        element = end <= 0 ? '' : element.value.substring(0, end);
      }
      if (element is String && element.isEmpty) {
        continue;
      }
      baked.add(element);
    }
    return FluentComplexPattern(baked);
  }

  FluentExpression _parsePlaceable() {
    _consumeToken(_tokenBraceOpen, 'Expected {');

    final selector = _parseInlineExpression();
    if (_consumeToken(_tokenBraceClose)) {
      return selector;
    }

    if (_consumeToken(_tokenArrow)) {
      final variants = _parseVariants();
      _consumeToken(_tokenBraceClose, 'Expected }');
      return FluentSelectExpression(selector, variants.$1, variants.$2);
    }

    throw const FluentSyntaxError('Unclosed placeable');
  }

  FluentExpression _parseInlineExpression() {
    if (_charAt(cursor) == '{') {
      // It's a nested placeable.
      return _parsePlaceable();
    }

    if (_test(_reReference)) {
      final match = _match(_reReference);
      final sigil = match.group(1);
      final name = match.group(2)!;
      final attr = match.group(3);

      if (sigil == r'$') {
        return FluentVariableReference(name);
      }

      if (_consumeToken(_tokenParenOpen)) {
        final args = _parseArguments();

        if (sigil == '-') {
          // A parameterized term: -term(...).
          return FluentTermReference(name, attr, args);
        }

        if (_reFunctionName.hasMatch(name)) {
          return FluentFunctionReference(name, args);
        }

        throw const FluentSyntaxError(
          'Function names must be all upper-case',
        );
      }

      if (sigil == '-') {
        // A non-parameterized term: -term.
        return FluentTermReference(name, attr, const []);
      }

      return FluentMessageReference(name, attr);
    }

    return _parseLiteral();
  }

  List<FluentExpression> _parseArguments() {
    final args = <FluentExpression>[];
    while (true) {
      switch (_charAt(cursor)) {
        case ')': // End of the argument list.
          cursor++;
          return args;
        case null: // EOF
          throw const FluentSyntaxError('Unclosed argument list');
      }

      args.add(_parseArgument());
      // Commas between arguments are treated as whitespace.
      _consumeToken(_tokenComma);
    }
  }

  FluentExpression _parseArgument() {
    final expr = _parseInlineExpression();
    if (expr is! FluentMessageReference) {
      return expr;
    }

    if (_consumeToken(_tokenColon)) {
      // The reference is the beginning of a named argument.
      return FluentNamedArgument(expr.name, _parseLiteral());
    }

    // It's a regular message reference.
    return expr;
  }

  (List<FluentVariant>, int) _parseVariants() {
    final variants = <FluentVariant>[];
    int? star;

    while (_test(_reVariantStart)) {
      if (_consumeChar('*')) {
        star = variants.length;
      }

      final key = _parseVariantKey();
      final value = _parsePattern();
      if (value == null) {
        throw const FluentSyntaxError('Expected variant value');
      }
      variants.add(FluentVariant(key, value));
    }

    if (variants.isEmpty) {
      throw const FluentSyntaxError('Expected variants');
    }

    if (star == null) {
      throw const FluentSyntaxError('Expected default variant');
    }

    return (variants, star);
  }

  FluentExpression _parseVariantKey() {
    _consumeToken(_tokenBracketOpen, 'Expected [');
    final FluentExpression key;
    if (_test(_reNumberLiteral)) {
      key = _parseNumberLiteral();
    } else {
      key = FluentStringLiteral(_match1(_reIdentifier));
    }
    _consumeToken(_tokenBracketClose, 'Expected ]');
    return key;
  }

  FluentExpression _parseLiteral() {
    if (_test(_reNumberLiteral)) {
      return _parseNumberLiteral();
    }

    if (_charAt(cursor) == '"') {
      return _parseStringLiteral();
    }

    throw const FluentSyntaxError('Invalid expression');
  }

  FluentNumberLiteral _parseNumberLiteral() {
    final match = _match(_reNumberLiteral);
    final value = match.group(1)!;
    final fraction = match.group(2) ?? '';
    final precision = fraction.length;
    return FluentNumberLiteral(num.parse(value), precision);
  }

  FluentStringLiteral _parseStringLiteral() {
    _consumeChar('"', 'Expected "');
    final value = StringBuffer();
    while (true) {
      value.write(_match1(_reStringRun));

      if (_charAt(cursor) == r'\') {
        value.write(_parseEscapeSequence());
        continue;
      }

      if (_consumeChar('"')) {
        return FluentStringLiteral(value.toString());
      }

      // We've reached an EOL of EOF.
      throw const FluentSyntaxError('Unclosed string literal');
    }
  }

  // Unescape known escape sequences.
  String _parseEscapeSequence() {
    if (_test(_reStringEscape)) {
      return _match1(_reStringEscape);
    }

    if (_test(_reUnicodeEscape)) {
      final match = _match(_reUnicodeEscape);
      final codepoint = int.parse(match.group(1) ?? match.group(2)!, radix: 16);
      return codepoint <= 0xd7ff || 0xe000 <= codepoint
          // It's a Unicode scalar value.
          ? String.fromCharCode(codepoint)
          // Lonely surrogates can cause trouble when the parsing result is
          // saved using UTF-8. Use U+FFFD REPLACEMENT CHARACTER instead.
          : '\uFFFD';
    }

    throw const FluentSyntaxError('Unknown escape sequence');
  }

  // Parse blank space. Return it if it looks like indent before a pattern
  // line. Skip it othwerwise.
  _Indent? _parseIndent() {
    final start = cursor;
    _consumeToken(_tokenBlank);

    // Check the first non-blank character after the indent.
    switch (_charAt(cursor)) {
      case '.':
      case '[':
      case '*':
      case '}':
      case null: // EOF
        // A special character. End the Pattern.
        return null;
      case '{':
        // Placeables don't require indentation (in EBNF: block-placeable).
        // Continue the Pattern.
        return _makeIndent(source.substring(start, cursor));
    }

    // If the first character on the line is not one of the special
    // characters listed above, it's a regular text character. Check if
    // there's at least one space of indent before it.
    if (_charAt(cursor - 1) == ' ') {
      // It's an indented text character (in EBNF: indented-char). Continue
      // the Pattern.
      return _makeIndent(source.substring(start, cursor));
    }

    // A not-indented text character is likely the identifier of the next
    // message. End the Pattern.
    return null;
  }

  // Normalize a blank block and extract the indent details.
  _Indent _makeIndent(String blank) {
    final value = blank.replaceAll(_reBlankLines, '\n');
    final length = _reIndent.firstMatch(blank)!.group(1)!.length;
    return _Indent(value, length);
  }
}

// ---------------------------------------------------------------------------
// Runtime values (port of `@fluent/bundle/esm/types.js`).
// ---------------------------------------------------------------------------

/// The `Intl`-like services needed to format Fluent values.
abstract interface class FluentIntl {
  /// `new Intl.NumberFormat(locales, options).format(value)`.
  String formatNumber(
    List<String> locales,
    num value,
    Map<String, Object?> options,
  );

  /// `new Intl.DateTimeFormat(locales, options).format(value)`, where
  /// [value] is a number of milliseconds since the Unix epoch.
  String formatDateTime(
    List<String> locales,
    num value,
    Map<String, Object?> options,
  );

  /// `new Intl.PluralRules(locales, options).select(value)`.
  String selectPlural(
    List<String> locales,
    num value,
    Map<String, Object?> options,
  );
}

/// Base class for Fluent runtime values.
sealed class FluentValue {
  const FluentValue();

  String format(FluentScope scope);
}

/// A string value. Upstream uses plain JavaScript strings for these.
final class FluentString extends FluentValue {
  const FluentString(this.value);

  final String value;

  @override
  String format(FluentScope scope) => value;
}

/// A [FluentValue] which represents the absence of a value, typically the
/// result of a failed resolution.
final class FluentNone extends FluentValue {
  const FluentNone([this.value = '???']);

  final String value;

  /// Format this `FluentNone` to the fallback string.
  @override
  String format(FluentScope scope) => '{$value}';
}

/// A [FluentValue] representing a number.
final class FluentNumber extends FluentValue {
  const FluentNumber(this.value, [this.opts = const <String, Object?>{}]);

  final num value;

  /// Options passed to `Intl.NumberFormat`.
  final Map<String, Object?> opts;

  @override
  String format(FluentScope scope) {
    try {
      return scope.bundle.intl.formatNumber(scope.bundle.locales, value, opts);
    } on Object catch (err) {
      scope.reportError(err);
      return _numberToString(value);
    }
  }
}

/// A [FluentValue] representing a date and time, as milliseconds since the
/// Unix epoch.
final class FluentDateTime extends FluentValue {
  const FluentDateTime(this.value, [this.opts = const <String, Object?>{}]);

  final num value;

  /// Options passed to `Intl.DateTimeFormat`.
  final Map<String, Object?> opts;

  @override
  String format(FluentScope scope) {
    try {
      return scope.bundle.intl
          .formatDateTime(scope.bundle.locales, value, opts);
    } on Object catch (err) {
      scope.reportError(err);
      return DateTime.fromMillisecondsSinceEpoch(value.toInt(), isUtc: true)
          .toIso8601String();
    }
  }
}

String _numberToString(num value) {
  if (value is double && value == value.truncateToDouble() && value.isFinite) {
    return value.toInt().toString();
  }
  return value.toString();
}

// ---------------------------------------------------------------------------
// Built-in functions (port of `@fluent/bundle/esm/builtins.js`).
// ---------------------------------------------------------------------------

/// A Fluent function: `FN(positional..., name: value...)`.
typedef FluentFunction = FluentValue Function(
  List<FluentValue> positional,
  Map<String, FluentValue> named,
);

Map<String, Object?> _values(
  Map<String, FluentValue> opts,
  List<String> allowed,
) {
  final unwrapped = <String, Object?>{};
  for (final entry in opts.entries) {
    if (allowed.contains(entry.key)) {
      unwrapped[entry.key] = switch (entry.value) {
        FluentString(:final value) => value,
        FluentNumber(:final value) => value,
        FluentDateTime(:final value) => value,
        FluentNone(:final value) => value,
      };
    }
  }
  return unwrapped;
}

const List<String> _numberAllowed = [
  'unitDisplay',
  'currencyDisplay',
  'useGrouping',
  'minimumIntegerDigits',
  'minimumFractionDigits',
  'maximumFractionDigits',
  'minimumSignificantDigits',
  'maximumSignificantDigits',
];

/// The implementation of the `NUMBER()` builtin available to translations.
FluentValue fluentNumberFunction(
  List<FluentValue> args,
  Map<String, FluentValue> opts,
) {
  final arg = args.isEmpty ? const FluentNone() : args[0];

  if (arg is FluentNone) {
    return FluentNone('NUMBER(${arg.value})');
  }

  if (arg is FluentNumber) {
    return FluentNumber(arg.value, {
      ...arg.opts,
      ..._values(opts, _numberAllowed),
    });
  }

  if (arg is FluentDateTime) {
    return FluentNumber(arg.value, _values(opts, _numberAllowed));
  }

  throw ArgumentError('Invalid argument to NUMBER');
}

const List<String> _dateTimeAllowed = [
  'dateStyle',
  'timeStyle',
  'fractionalSecondDigits',
  'dayPeriod',
  'hour12',
  'weekday',
  'era',
  'year',
  'month',
  'day',
  'hour',
  'minute',
  'second',
  'timeZoneName',
];

/// The implementation of the `DATETIME()` builtin available to translations.
FluentValue fluentDateTimeFunction(
  List<FluentValue> args,
  Map<String, FluentValue> opts,
) {
  final arg = args.isEmpty ? const FluentNone() : args[0];

  if (arg is FluentNone) {
    return FluentNone('DATETIME(${arg.value})');
  }

  if (arg is FluentDateTime) {
    return FluentDateTime(arg.value, {
      ...arg.opts,
      ..._values(opts, _dateTimeAllowed),
    });
  }

  if (arg is FluentNumber) {
    return FluentDateTime(arg.value, _values(opts, _dateTimeAllowed));
  }

  throw ArgumentError('Invalid argument to DATETIME');
}

// ---------------------------------------------------------------------------
// Resolver (port of `@fluent/bundle/esm/resolver.js` and `scope.js`).
// ---------------------------------------------------------------------------

// The maximum number of placeables which can be expanded in a single call to
// `formatPattern`. The limit protects against the Billion Laughs and Quadratic
// Blowup attacks. See https://msdn.microsoft.com/en-us/magazine/ee335713.aspx.
const int _maxPlaceables = 100;

// Unicode bidi isolation characters.
const String _fsi = '\u2068';
const String _pdi = '\u2069';

/// Errors reported while resolving a pattern.
final class FluentResolverError extends Error {
  FluentResolverError(this.kind, this.message);

  /// The JavaScript error class name: `ReferenceError`, `TypeError` or
  /// `RangeError`.
  final String kind;
  final String message;

  @override
  String toString() => '$kind: $message';
}

/// The state of one `formatPattern` call.
final class FluentScope {
  FluentScope(this.bundle, this.errors, this.args);

  final FluentBundle bundle;

  /// Collected errors, or `null` when errors should be thrown.
  final List<Object>? errors;

  /// The variables passed by the caller.
  final Map<String, Object?>? args;

  /// The Set of patterns already encountered during this resolution. Used to
  /// detect and prevent cyclic resolutions.
  final Set<Object> dirty = Set<Object>.identity();

  /// A dict of parameters passed to a TermReference.
  Map<String, FluentValue>? params;

  /// The running count of placeables resolved so far. Used to detect the
  /// Billion Laughs and Quadratic Blowup attacks.
  int placeables = 0;

  void reportError(Object error) {
    final errors = this.errors;
    if (errors == null) {
      throw error;
    }
    errors.add(error);
  }
}

FluentValue _resolveExpression(FluentScope scope, FluentExpression expr) {
  return switch (expr) {
    FluentStringLiteral(:final value) => FluentString(value),
    FluentNumberLiteral(:final value, :final precision) =>
      FluentNumber(value, {'minimumFractionDigits': precision}),
    FluentVariableReference() => _resolveVariableReference(scope, expr),
    FluentMessageReference() => _resolveMessageReference(scope, expr),
    FluentTermReference() => _resolveTermReference(scope, expr),
    FluentFunctionReference() => _resolveFunctionReference(scope, expr),
    FluentSelectExpression() => _resolveSelectExpression(scope, expr),
    FluentNamedArgument() => const FluentNone(),
  };
}

// Resolve a reference to a variable.
FluentValue _resolveVariableReference(
  FluentScope scope,
  FluentVariableReference expr,
) {
  final name = expr.name;
  Object? arg;
  final params = scope.params;
  final args = scope.args;
  if (params != null) {
    // We're inside a TermReference. It's OK to reference undefined parameters.
    if (params.containsKey(name)) {
      arg = params[name];
    } else {
      return FluentNone('\$$name');
    }
  } else if (args != null && args.containsKey(name)) {
    // We're in the top-level Pattern or inside a MessageReference. Missing
    // variables references produce ReferenceErrors.
    arg = args[name];
  } else {
    scope.reportError(
      FluentResolverError('ReferenceError', 'Unknown variable: \$$name'),
    );
    return FluentNone('\$$name');
  }

  // Return early if the argument already is an instance of FluentType.
  if (arg is FluentValue) {
    return arg;
  }

  // Convert the argument to a Fluent type.
  switch (arg) {
    case String():
      return FluentString(arg);
    case num():
      return FluentNumber(arg);
    case DateTime():
      return FluentDateTime(arg.millisecondsSinceEpoch);
    default:
      scope.reportError(
        FluentResolverError(
          'TypeError',
          'Variable type not supported: \$$name, ${arg.runtimeType}',
        ),
      );
      return FluentNone('\$$name');
  }
}

// Resolve a reference to another message.
FluentValue _resolveMessageReference(
  FluentScope scope,
  FluentMessageReference expr,
) {
  final name = expr.name;
  final attr = expr.attr;
  final message = scope.bundle._messages[name];
  if (message == null) {
    scope.reportError(
      FluentResolverError('ReferenceError', 'Unknown message: $name'),
    );
    return FluentNone(name);
  }

  if (attr != null) {
    final attribute = message.attributes[attr];
    if (attribute != null) {
      return _resolvePattern(scope, attribute);
    }
    scope.reportError(
      FluentResolverError('ReferenceError', 'Unknown attribute: $attr'),
    );
    return FluentNone('$name.$attr');
  }

  final value = message.value;
  if (value != null) {
    return _resolvePattern(scope, value);
  }

  scope.reportError(FluentResolverError('ReferenceError', 'No value: $name'));
  return FluentNone(name);
}

// Resolve a call to a Term with key-value arguments.
FluentValue _resolveTermReference(
  FluentScope scope,
  FluentTermReference expr,
) {
  final id = '-${expr.name}';
  final attr = expr.attr;
  final term = scope.bundle._terms[id];
  if (term == null) {
    scope.reportError(
      FluentResolverError('ReferenceError', 'Unknown term: $id'),
    );
    return FluentNone(id);
  }

  if (attr != null) {
    final attribute = term.attributes[attr];
    if (attribute != null) {
      // Every TermReference has its own variables.
      scope.params = _getArguments(scope, expr.args).$2;
      final resolved = _resolvePattern(scope, attribute);
      scope.params = null;
      return resolved;
    }
    scope.reportError(
      FluentResolverError('ReferenceError', 'Unknown attribute: $attr'),
    );
    return FluentNone('$id.$attr');
  }

  final value = term.value;
  if (value == null) {
    return FluentNone(id);
  }
  scope.params = _getArguments(scope, expr.args).$2;
  final resolved = _resolvePattern(scope, value);
  scope.params = null;
  return resolved;
}

// Resolve a call to a Function with positional and key-value arguments.
FluentValue _resolveFunctionReference(
  FluentScope scope,
  FluentFunctionReference expr,
) {
  final name = expr.name;
  // Some functions are built-in. Others may be provided by the runtime via
  // the `FluentBundle` constructor.
  final func = scope.bundle._functions[name];
  if (func == null) {
    scope.reportError(
      FluentResolverError('ReferenceError', 'Unknown function: $name()'),
    );
    return FluentNone('$name()');
  }

  try {
    final resolved = _getArguments(scope, expr.args);
    return func(resolved.$1, resolved.$2);
  } on Object catch (err) {
    scope.reportError(err);
    return FluentNone('$name()');
  }
}

// Resolve a select expression to the member object.
FluentValue _resolveSelectExpression(
  FluentScope scope,
  FluentSelectExpression expr,
) {
  final sel = _resolveExpression(scope, expr.selector);
  if (sel is FluentNone) {
    return _getDefault(scope, expr.variants, expr.star);
  }

  // Match the selector against keys of each variant, in order.
  for (final variant in expr.variants) {
    final key = _resolveExpression(scope, variant.key);
    if (_match(scope, sel, key)) {
      return _resolvePattern(scope, variant.value);
    }
  }

  return _getDefault(scope, expr.variants, expr.star);
}

// Helper: match a variant key to the given selector.
bool _match(FluentScope scope, FluentValue selector, FluentValue key) {
  if (key is FluentString && selector is FluentString) {
    // Both are strings.
    return key.value == selector.value;
  }

  // XXX Consider comparing options too, e.g. minimumFractionDigits.
  if (key is FluentNumber &&
      selector is FluentNumber &&
      key.value == selector.value) {
    return true;
  }

  if (selector is FluentNumber && key is FluentString) {
    try {
      final category = scope.bundle.intl
          .selectPlural(scope.bundle.locales, selector.value, selector.opts);
      if (key.value == category) {
        return true;
      }
    } on Object catch (err) {
      scope.reportError(err);
    }
  }

  return false;
}

// Helper: resolve the default variant from a list of variants.
FluentValue _getDefault(
  FluentScope scope,
  List<FluentVariant> variants,
  int star,
) {
  if (star >= 0 && star < variants.length) {
    return _resolvePattern(scope, variants[star].value);
  }

  scope.reportError(FluentResolverError('RangeError', 'No default'));
  return const FluentNone();
}

// Helper: resolve arguments to a call expression.
(List<FluentValue>, Map<String, FluentValue>) _getArguments(
  FluentScope scope,
  List<FluentExpression> args,
) {
  final positional = <FluentValue>[];
  final named = <String, FluentValue>{};

  for (final arg in args) {
    if (arg is FluentNamedArgument) {
      named[arg.name] = _resolveExpression(scope, arg.value);
    } else {
      positional.add(_resolveExpression(scope, arg));
    }
  }

  return (positional, named);
}

// Resolve a pattern (a complex string with placeables).
FluentValue _resolveComplexPattern(
  FluentScope scope,
  FluentComplexPattern ptn,
) {
  if (scope.dirty.contains(ptn)) {
    scope.reportError(FluentResolverError('RangeError', 'Cyclic reference'));
    return const FluentNone();
  }

  // Tag the pattern as dirty for the purpose of the current resolution.
  scope.dirty.add(ptn);
  final result = StringBuffer();

  // Wrap interpolations with Directional Isolate Formatting characters
  // only when the pattern has more than one element.
  final useIsolating = scope.bundle.useIsolating && ptn.elements.length > 1;

  for (final elem in ptn.elements) {
    if (elem is String) {
      result.write(scope.bundle.transform(elem));
      continue;
    }

    scope.placeables++;
    if (scope.placeables > _maxPlaceables) {
      scope.dirty.remove(ptn);
      // This is a fatal error which causes the resolver to instantly bail out
      // on this pattern. The length check protects against excessive memory
      // usage, and the placeable count check protects against excessive
      // computation time.
      throw FluentResolverError(
        'RangeError',
        'Too many placeables expanded: ${scope.placeables}, '
            'max allowed is $_maxPlaceables',
      );
    }

    if (useIsolating) {
      result.write(_fsi);
    }

    result.write(
        _resolveExpression(scope, elem as FluentExpression).format(scope));

    if (useIsolating) {
      result.write(_pdi);
    }
  }

  scope.dirty.remove(ptn);
  return FluentString(result.toString());
}

// Resolve a simple or a complex Pattern to a FluentString (which is really
// the string primitive).
FluentValue _resolvePattern(FluentScope scope, FluentPattern value) {
  return switch (value) {
    // Resolve a simple pattern.
    FluentTextPattern(:final text) =>
      FluentString(scope.bundle.transform(text)),
    FluentComplexPattern() => _resolveComplexPattern(scope, value),
  };
}

// ---------------------------------------------------------------------------
// FluentBundle (port of `@fluent/bundle/esm/bundle.js`).
// ---------------------------------------------------------------------------

/// Message bundles are single-language stores of translation resources. They
/// are responsible for formatting message values and attributes to strings.
final class FluentBundle {
  /// Create an instance of `FluentBundle`.
  ///
  /// [locales] is used to instantiate the locale-sensitive formatters of
  /// [intl]. [functions] are additional functions available to translations
  /// as builtins (`NUMBER` and `DATETIME` are always provided, but may be
  /// overridden). [useIsolating] wraps placeables in Unicode FSI/PDI marks;
  /// [transform] is applied to every text element.
  FluentBundle(
    Object locales, {
    Map<String, FluentFunction> functions = const {},
    this.useIsolating = true,
    String Function(String text)? transform,
    FluentIntl? intl,
  })  : locales = locales is List<String>
            ? List<String>.unmodifiable(locales)
            : List<String>.unmodifiable([locales.toString()]),
        transform = transform ?? _identity,
        intl = intl ?? const BasicFluentIntl(),
        _functions = <String, FluentFunction>{
          'NUMBER': fluentNumberFunction,
          'DATETIME': fluentDateTimeFunction,
          ...functions,
        };

  final List<String> locales;
  final bool useIsolating;
  final String Function(String text) transform;
  final FluentIntl intl;

  final Map<String, FluentMessage> _terms = <String, FluentMessage>{};
  final Map<String, FluentMessage> _messages = <String, FluentMessage>{};
  final Map<String, FluentFunction> _functions;

  static String _identity(String text) => text;

  /// Check if a message is present in the bundle.
  bool hasMessage(String id) => _messages.containsKey(id);

  /// Return a raw unformatted message object from the bundle.
  ///
  /// Raw messages are `{value, attributes}` shapes containing translation
  /// units called `Patterns`. `Patterns` are implementation-specific; they
  /// should be treated as black boxes and formatted with
  /// [formatPattern].
  FluentMessage? getMessage(String id) => _messages[id];

  /// Add a translation resource to the bundle.
  ///
  /// Returns the errors, e.g. attempts to override existing entries without
  /// [allowOverrides].
  List<Object> addResource(
    FluentResource res, {
    bool allowOverrides = false,
  }) {
    final errors = <Object>[];
    for (final entry in res.body) {
      if (entry.id.startsWith('-')) {
        // Identifiers starting with a dash (-) define terms. Terms are private
        // and cannot be retrieved from FluentBundle.
        if (!allowOverrides && _terms.containsKey(entry.id)) {
          errors.add(
            StateError('Attempt to override an existing term: "${entry.id}"'),
          );
          continue;
        }
        _terms[entry.id] = entry;
      } else {
        if (!allowOverrides && _messages.containsKey(entry.id)) {
          errors.add(
            StateError(
              'Attempt to override an existing message: "${entry.id}"',
            ),
          );
          continue;
        }
        _messages[entry.id] = entry;
      }
    }
    return errors;
  }

  /// Format a `Pattern` to a string.
  ///
  /// Format a raw `Pattern` into a string. [args] will be used to resolve
  /// references to variables passed as arguments to the translation.
  ///
  /// In case of errors [formatPattern] will try to salvage as much of the
  /// translation as possible and will still return a string. For performance
  /// reasons, the encountered errors are not returned but instead are
  /// appended to the [errors] list passed as the third argument. If [errors]
  /// is omitted, the first encountered error will be thrown.
  String formatPattern(
    FluentPattern pattern, [
    Map<String, Object?>? args,
    List<Object>? errors,
  ]) {
    // Resolve a simple pattern without creating a scope. No error handling is
    // required; by definition simple patterns don't have placeables.
    if (pattern is FluentTextPattern) {
      return transform(pattern.text);
    }

    // Resolve a complex pattern.
    final scope = FluentScope(this, errors, args);
    try {
      final value = _resolveComplexPattern(
        scope,
        pattern as FluentComplexPattern,
      );
      return value.format(scope);
    } on Object catch (err) {
      if (scope.errors != null) {
        scope.errors!.add(err);
        return const FluentNone().format(scope);
      }
      rethrow;
    }
  }
}

// ---------------------------------------------------------------------------
// Pure-Dart Intl fallback.
// ---------------------------------------------------------------------------

/// A minimal, locale-light implementation of [FluentIntl].
///
/// It honours the digit options used by the viewer (`minimumFractionDigits`,
/// `maximumFractionDigits`, `maximumSignificantDigits`), formats dates as
/// `YYYY-MM-DD, HH:MM:SS` in local time, and implements the CLDR cardinal
/// plural rules of English-like languages (`one` for an integer 1, with a few
/// common exceptions such as French and Brazilian Portuguese, where 0 and 1
/// are `one`). Exact numeric variant keys are matched independently of this.
final class BasicFluentIntl implements FluentIntl {
  const BasicFluentIntl();

  static const Set<String> _zeroAndOneAreOne = {'fr', 'pt', 'hy', 'kab'};
  static const Set<String> _noPlurals = {
    'ja',
    'ko',
    'zh',
    'th',
    'vi',
    'id',
    'ms',
  };

  static int? _intOption(Map<String, Object?> options, String name) {
    final value = options[name];
    return value is num ? value.toInt() : null;
  }

  @override
  String formatNumber(
    List<String> locales,
    num value,
    Map<String, Object?> options,
  ) {
    final maxSignificant = _intOption(options, 'maximumSignificantDigits');
    final minFraction = _intOption(options, 'minimumFractionDigits') ?? 0;
    final maxFraction = _intOption(options, 'maximumFractionDigits') ??
        math.max(minFraction, 3);

    String text;
    if (maxSignificant != null && value != 0) {
      text = _numberToString(
        num.parse(value.toStringAsPrecision(maxSignificant.clamp(1, 21))),
      );
    } else {
      text = value.toStringAsFixed(maxFraction.clamp(0, 20));
      if (text.contains('.')) {
        // Strip optional trailing zeros down to minimumFractionDigits.
        final dot = text.indexOf('.');
        var end = text.length;
        while (end > dot + 1 + minFraction && text[end - 1] == '0') {
          end--;
        }
        if (end == dot + 1) {
          end = dot;
        }
        text = text.substring(0, end);
      }
    }
    return text;
  }

  @override
  String formatDateTime(
    List<String> locales,
    num value,
    Map<String, Object?> options,
  ) {
    final date = DateTime.fromMillisecondsSinceEpoch(value.toInt());
    String two(int n) => n.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)}, '
        '${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
  }

  @override
  String selectPlural(
    List<String> locales,
    num value,
    Map<String, Object?> options,
  ) {
    final locale = locales.isEmpty ? 'en' : locales.first.toLowerCase();
    final language = locale.split('-').first;
    if (_noPlurals.contains(language)) {
      return 'other';
    }
    final visibleFractionDigits =
        _intOption(options, 'minimumFractionDigits') ?? 0;
    final isInteger = value == value.truncate() && visibleFractionDigits == 0;
    if (_zeroAndOneAreOne.contains(language) && locale != 'pt-pt') {
      return value.abs() < 2 && value.truncate().abs() <= 1 ? 'one' : 'other';
    }
    return isInteger && value == 1 ? 'one' : 'other';
  }
}
