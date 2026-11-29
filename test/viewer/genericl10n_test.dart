@TestOn('browser')
library;

import 'dart:async';

import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/fluent.dart';
import '../../example/src/genericl10n.dart';
import '../../example/src/l10n.dart';

const String _fsi = '\u2068';
const String _pdi = '\u2069';

FluentBundle _bundle(
  String source, {
  String lang = 'en-US',
  bool useIsolating = false,
  FluentIntl? intl,
}) {
  final bundle = FluentBundle(
    lang,
    useIsolating: useIsolating,
    intl: intl ?? const BasicFluentIntl(),
  );
  final errors = bundle.addResource(FluentResource(source));
  // Not `expect`: bundles may be generated outside of the test zone (e.g. in
  // a requestAnimationFrame callback of the DOM observer).
  if (errors.isNotEmpty) {
    throw StateError('Unexpected errors: $errors');
  }
  return bundle;
}

String? _format(
  FluentBundle bundle,
  String id, [
  Map<String, Object?>? args,
  List<Object>? errors,
]) {
  final value = bundle.getMessage(id)?.value;
  return value == null ? null : bundle.formatPattern(value, args, errors);
}

String? _formatAttr(FluentBundle bundle, String id, String attr) {
  final pattern = bundle.getMessage(id)?.attributes[attr];
  return pattern == null ? null : bundle.formatPattern(pattern);
}

/// An in-memory [L10nFetcher] that records the requested URLs.
final class _MemoryFetcher {
  _MemoryFetcher(this.files);

  final Map<String, String> files;
  final List<String> requested = <String>[];

  Future<String?> call(Uri url) async {
    requested.add(url.toString());
    return files[url.toString()];
  }
}

web.HTMLElement _div() => web.document.createElement('div') as web.HTMLElement;

Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  group('FluentResource parser', () {
    test('parses simple values, attributes, comments and junk', () {
      final bundle = _bundle('''
### Resource comment

## Group comment
# Message comment
hello = Hello, world!
trailing = Text with trailing spaces
attrs-only =
    .title = The title
    .aria-label = The label
both = Value
    .placeholder = Placeholder

this is junk
{ also junk }
after-junk = Still parsed
''');

      expect(_format(bundle, 'hello'), 'Hello, world!');
      expect(_format(bundle, 'trailing'), 'Text with trailing spaces');
      expect(bundle.getMessage('attrs-only')!.value, isNull);
      expect(_formatAttr(bundle, 'attrs-only', 'title'), 'The title');
      expect(_formatAttr(bundle, 'attrs-only', 'aria-label'), 'The label');
      expect(_format(bundle, 'both'), 'Value');
      expect(_formatAttr(bundle, 'both', 'placeholder'), 'Placeholder');
      expect(_format(bundle, 'after-junk'), 'Still parsed');
      expect(bundle.hasMessage('this'), isFalse);
    });

    test('dedents multiline values and keeps blank lines', () {
      final bundle = _bundle('''
block =
    First line
      indented line

    after blank
inline = Starts here
    and continues
''');
      expect(
        _format(bundle, 'block'),
        'First line\n  indented line\n\nafter blank',
      );
      expect(_format(bundle, 'inline'), 'Starts here\nand continues');
    });

    test('parses string literals with escapes and number literals', () {
      final bundle = _bundle(r'''
empty = { "" }
quoted = { "\"quoted\" \\ A\U01F600" }
number = { 1.50 }
open-brace = Literal { "{" } brace
''');
      expect(_format(bundle, 'empty'), '');
      expect(_format(bundle, 'quoted'), '"quoted" \\ A\u{1F600}');
      expect(_format(bundle, 'number'), '1.50');
      expect(_format(bundle, 'open-brace'), 'Literal { brace');
    });

    test('skips entries with syntax errors', () {
      final bundle = _bundle('''
broken = { \$var
good = Good
no-default =
    { \$n ->
        [one] One
    }
lowercase-fn = { number(\$n) }
''');
      expect(bundle.hasMessage('broken'), isFalse);
      expect(bundle.hasMessage('no-default'), isFalse);
      expect(bundle.hasMessage('lowercase-fn'), isFalse);
      expect(_format(bundle, 'good'), 'Good');
    });

    test('reports override attempts', () {
      final bundle = FluentBundle('en');
      expect(bundle.addResource(FluentResource('a = 1\n-t = T')), isEmpty);
      final errors = bundle.addResource(FluentResource('a = 2\n-t = U'));
      expect(errors, hasLength(2));
      expect(
        bundle.addResource(FluentResource('a = 3'), allowOverrides: true),
        isEmpty,
      );
      expect(_format(bundle, 'a'), '3');
    });
  });

  group('FluentBundle resolver', () {
    test('interpolates variables, wrapping them in isolation marks', () {
      final isolating = _bundle(r'hi = Hi { $name }!', useIsolating: true);
      expect(_format(isolating, 'hi', {'name': 'Ann'}), 'Hi ${_fsi}Ann$_pdi!');

      final single = _bundle(r'only = { $name }', useIsolating: true);
      expect(_format(single, 'only', {'name': 'Ann'}), 'Ann');

      final plain = _bundle(r'hi = Hi { $name }!');
      expect(_format(plain, 'hi', {'name': 'Ann'}), 'Hi Ann!');
      expect(_format(plain, 'hi', {'name': 3}), 'Hi 3!');
    });

    test('reports missing variables and messages', () {
      final bundle = _bundle(r'''
missing-var = A { $nope } B
missing-msg = A { nope } B
missing-attr = A { other.nope } B
other = Other
''');
      final errors = <Object>[];
      expect(_format(bundle, 'missing-var', null, errors), r'A {$nope} B');
      expect(_format(bundle, 'missing-msg', null, errors), 'A {nope} B');
      expect(
        _format(bundle, 'missing-attr', null, errors),
        'A {other.nope} B',
      );
      expect(errors, hasLength(3));
      expect(
        () => _format(bundle, 'missing-var'),
        throwsA(isA<FluentResolverError>()),
      );
    });

    test('resolves message, attribute and term references', () {
      final bundle = _bundle(r'''
-brand = Firefox
    .gender = masculine
-thing = { $count ->
    [one] thing
   *[other] things
}
brand-ref = About { -brand }
attr-ref = Gender: { -brand.gender }
term-args = Two { -thing(count: 2) }, one { -thing(count: 1) }
base = Base
    .title = Base title
msg-ref = { base } / { base.title }
cyclic = { cyclic }
''');
      expect(_format(bundle, 'brand-ref'), 'About Firefox');
      expect(_format(bundle, 'attr-ref'), 'Gender: masculine');
      expect(_format(bundle, 'term-args'), 'Two things, one thing');
      expect(_format(bundle, 'msg-ref'), 'Base / Base title');
      expect(bundle.hasMessage('-brand'), isFalse);

      final errors = <Object>[];
      expect(_format(bundle, 'cyclic', null, errors), '{???}');
      expect(errors.single.toString(), contains('Cyclic reference'));
    });

    test('selects plural variants, exact numbers and string keys', () {
      final bundle = _bundle(r'''
matches =
    { $total ->
        [0] No matches
        [one] { $current } of { $total } match
       *[other] { $current } of { $total } matches
    }
gender =
    { $gender ->
        [female] She
        [male] He
       *[other] They
    }
nested = { { "inner" } }
''');
      expect(
          _format(bundle, 'matches', {'total': 0, 'current': 0}), 'No matches');
      expect(_format(bundle, 'matches', {'total': 1, 'current': 1}),
          '1 of 1 match');
      expect(_format(bundle, 'matches', {'total': 5, 'current': 2}),
          '2 of 5 matches');
      expect(_format(bundle, 'gender', {'gender': 'female'}), 'She');
      expect(_format(bundle, 'gender', {'gender': 'x'}), 'They');
      final errors = <Object>[];
      expect(_format(bundle, 'gender', null, errors), 'They');
      expect(errors, hasLength(1));
      expect(_format(bundle, 'nested'), 'inner');
    });

    test('uses CLDR plural rules through Intl', () {
      const source = r'''
count =
    { $n ->
        [one] { $n } item
        [few] { $n } few
       *[other] { $n } items
    }
''';
      final en = _bundle(source, intl: IntlFluentIntl());
      expect(_format(en, 'count', {'n': 1}), '1 item');
      expect(_format(en, 'count', {'n': 0}), '0 items');
      final ptBR = _bundle(source, lang: 'pt-BR', intl: IntlFluentIntl());
      expect(_format(ptBR, 'count', {'n': 0}), '0 item');
      final pl = _bundle(source, lang: 'pl', intl: IntlFluentIntl());
      expect(_format(pl, 'count', {'n': 3}), '3 few');
    });

    test('NUMBER, DATETIME and custom functions', () {
      final bundle = FluentBundle(
        'en-US',
        useIsolating: false,
        functions: {
          'PLATFORM': (positional, named) => const FluentString('macos'),
        },
        intl: IntlFluentIntl(),
      )..addResource(FluentResource(r'''
size = { NUMBER($kb, maximumSignificantDigits: 3) } KB ({ $b } bytes)
fixed = { NUMBER($n, minimumFractionDigits: 2) }
date = { DATETIME($dateObj, year: "numeric", timeZoneName: "short") }
platform =
    { PLATFORM() ->
        [macos] Mac
       *[other] Other
    }
unknown = { NOPE() }
'''));
      expect(_format(bundle, 'size', {'kb': 1.23456, 'b': 1264}),
          '1.23 KB (1,264 bytes)');
      expect(_format(bundle, 'fixed', {'n': 3}), '3.00');
      final date = _format(bundle, 'date', {'dateObj': 0})!;
      expect(date, anyOf(contains('1970'), contains('1969')));
      expect(_format(bundle, 'platform'), 'Mac');
      final errors = <Object>[];
      expect(_format(bundle, 'unknown', null, errors), '{NOPE()}');
      expect(errors, hasLength(1));
    });

    test('BasicFluentIntl formats digits and plural categories', () {
      const intl = BasicFluentIntl();
      expect(
        intl.formatNumber(
            const ['en'],
            1.23456,
            {
              'maximumSignificantDigits': 3,
            }),
        '1.23',
      );
      expect(
        intl.formatNumber(const ['en'], 2, {'minimumFractionDigits': 1}),
        '2.0',
      );
      expect(intl.formatNumber(const ['en'], 0.5, const {}), '0.5');
      expect(intl.selectPlural(const ['en-us'], 1, const {}), 'one');
      expect(intl.selectPlural(const ['en-us'], 2, const {}), 'other');
      expect(intl.selectPlural(const ['pt-br'], 0, const {}), 'one');
      expect(intl.selectPlural(const ['pt-pt'], 0, const {}), 'other');
    });
  });

  group('DOMLocalization', () {
    late web.HTMLElement root;
    late DOMLocalization localization;

    Stream<FluentBundle> bundles(List<String> sources) async* {
      for (final source in sources) {
        yield _bundle(source);
      }
    }

    setUp(() {
      root = _div();
      web.document.body!.append(root);
      localization = DOMLocalization(
        () => bundles([
          r'''
greeting = Hello, { $name }!
button = Click
    .title = Button title
    .aria-label = Button label
    .onclick = alert(1)
field =
    .placeholder = Type here
    .value = Not allowed
submit =
    .value = Send
markup = Some <em title="t" onclick="x">emphasis</em> and <script>bad</script>
named = Visit <a data-l10n-name="link" href="evil">our site</a>
only-in-first = First
''',
          'only-in-second = Second\nonly-in-first = Ignored',
        ]),
      );
    });

    tearDown(() {
      root.remove();
    });

    test('formats messages with fallback through the bundle chain', () async {
      final messages = await localization.formatMessages(const [
        L10nRequest('only-in-first'),
        L10nRequest('only-in-second'),
        L10nRequest('missing'),
        L10nRequest('button'),
      ]);
      expect([for (final m in messages) m.value],
          ['First', 'Second', null, 'Click']);
      expect(
        (messages[3] as LocalizedMessage).attributes,
        {
          'title': 'Button title',
          'aria-label': 'Button label',
          'onclick': 'alert(1)',
        },
      );
      expect(await localization.formatValue('greeting', {'name': 'Bo'}),
          'Hello, Bo!');
    });

    test('translates elements, args and localizable attributes only', () async {
      final greeting = _div()
        ..setAttribute('data-l10n-id', 'greeting')
        ..setAttribute('data-l10n-args', '{"name":"Ann"}');
      final button = web.document.createElement('button')
        ..setAttribute('data-l10n-id', 'button')
        ..setAttribute('alt', 'kept');
      final input = web.document.createElement('input')
        ..setAttribute('data-l10n-id', 'field')
        ..setAttribute('title', 'stale');
      final submit = web.document.createElement('input')
        ..setAttribute('type', 'submit')
        ..setAttribute('data-l10n-id', 'submit');
      final missing = _div()
        ..setAttribute('data-l10n-id', 'missing')
        ..textContent = 'untouched';
      root
        ..append(greeting)
        ..append(button)
        ..append(input)
        ..append(submit)
        ..append(missing);

      await localization.translateFragment(root);

      expect(greeting.textContent, 'Hello, Ann!');
      expect(button.textContent, 'Click');
      expect(button.getAttribute('title'), 'Button title');
      expect(button.getAttribute('aria-label'), 'Button label');
      expect(button.hasAttribute('onclick'), isFalse);
      expect(button.getAttribute('alt'), 'kept');
      expect(input.getAttribute('placeholder'), 'Type here');
      expect(input.hasAttribute('value'), isFalse);
      // Stale localizable attributes are removed.
      expect(input.hasAttribute('title'), isFalse);
      expect(submit.getAttribute('value'), 'Send');
      expect(missing.textContent, 'untouched');
    });

    test('sanitizes markup and honours data-l10n-name', () async {
      final markup = _div()..setAttribute('data-l10n-id', 'markup');
      final named = _div()..setAttribute('data-l10n-id', 'named');
      final link = web.document.createElement('a')
        ..setAttribute('data-l10n-name', 'link')
        ..setAttribute('href', 'https://example.com/');
      named.append(link);
      root
        ..append(markup)
        ..append(named);

      await localization.translateElements([markup, named]);

      expect(markup.textContent, 'Some emphasis and bad');
      final em = markup.querySelector('em')!;
      expect(em.getAttribute('title'), 't');
      expect(em.hasAttribute('onclick'), isFalse);
      expect(markup.querySelector('script'), isNull);

      final translatedLink = named.querySelector('a')!;
      expect(named.textContent, 'Visit our site');
      expect(translatedLink.getAttribute('href'), 'https://example.com/');
    });

    test('connectRoot rejects overlapping roots', () {
      final child = _div();
      root.append(child);
      localization.connectRoot(root);
      expect(() => localization.connectRoot(child), throwsStateError);
      expect(() => localization.connectRoot(root), throwsStateError);
      expect(localization.disconnectRoot(root), isTrue);
    });

    test('observes added and modified elements while connected', () async {
      localization.connectRoot(root);
      await localization.translateRoots();

      final added = _div()
        ..setAttribute('data-l10n-id', 'greeting')
        ..setAttribute('data-l10n-args', '{"name":"Cy"}');
      root.append(added);
      await _waitFor(() => added.textContent == 'Hello, Cy!');
      expect(added.textContent, 'Hello, Cy!');

      localization.setArgs(added, {'name': 'Di'});
      await _waitFor(() => added.textContent == 'Hello, Di!');
      expect(added.textContent, 'Hello, Di!');

      final wrapper = _div();
      final nested = _div()..setAttribute('data-l10n-id', 'only-in-first');
      wrapper.append(nested);
      root.append(wrapper);
      await _waitFor(() => nested.textContent == 'First');
      expect(nested.textContent, 'First');

      expect(localization.getAttributes(added).id, 'greeting');
      expect(localization.getAttributes(added).args, {'name': 'Di'});

      // Changes made after disconnecting aren't observed anymore.
      localization.disconnectRoot(root);
      localization.setAttributes(added, 'only-in-second');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(added.textContent, 'Hello, Di!');
    });

    test('pauseObserving and resumeObserving', () async {
      localization.connectRoot(root);
      localization.pauseObserving();
      final added = _div()..setAttribute('data-l10n-id', 'only-in-first');
      root.append(added);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(added.textContent, isEmpty);

      localization.resumeObserving();
      added.setAttribute('data-l10n-id', 'only-in-second');
      await _waitFor(() => added.textContent == 'Second');
      expect(added.textContent, 'Second');
      localization.disconnectRoot(root);
    });
  });

  group('GenericL10n', () {
    const localeJson = 'https://host/locale/locale.json';
    const ptBR = 'https://host/locale/pt-BR/viewer.ftl';
    const pt = 'https://host/locale/pt/viewer.ftl';
    const enUS = 'https://host/locale/en-US/viewer.ftl';
    const fallback = 'https://host/fallback/viewer.ftl';

    GenericL10nConfig config(_MemoryFetcher fetcher) => GenericL10nConfig(
          fetcher: fetcher.call,
          localeUrl: Uri.parse(localeJson),
          fallbackUrl: Uri.parse(fallback),
          intl: const BasicFluentIntl(),
        );

    test('falls back from pt-BR to pt and en-US', () async {
      final fetcher = _MemoryFetcher({
        localeJson: '{"en-us":"en-US/viewer.ftl","pt":"pt/viewer.ftl",'
            '"pt-br":"pt-BR/viewer.ftl"}',
        ptBR: 'a = A pt-BR',
        pt: 'a = A pt\nb = B pt',
        enUS: 'a = A en\nb = B en\nc = C en { \$n }',
      });
      final l10n = GenericL10n('pt-BR', config: config(fetcher));

      expect(l10n.getLanguage(), 'pt-br');
      expect(await l10n.get('a'), 'A pt-BR');
      expect(await l10n.get('b'), 'B pt');
      expect(await l10n.get('c', args: {'n': 1}), 'C en ${_fsi}1$_pdi');
      expect(await l10n.get('missing', fallback: 'Fallback'), 'Fallback');
      expect(await l10n.getAll(['a', 'b']), ['A pt-BR', 'B pt']);
      // All bundles are requested in parallel, and only once.
      expect(fetcher.requested, [localeJson, ptBR, pt, enUS]);
    });

    test('uses the built-in English strings when nothing is listed', () async {
      final fetcher = _MemoryFetcher({
        localeJson: '{}',
        fallback: 'a = Fallback A',
      });
      final l10n = GenericL10n('de', config: config(fetcher));
      expect(await l10n.get('a'), 'Fallback A');
      expect(fetcher.requested, [localeJson, fallback]);
    });

    test('without a language, only the fallback bundle is used', () async {
      final fetcher = _MemoryFetcher({fallback: 'a = Fallback A'});
      final l10n = GenericL10n(null, config: config(fetcher));
      expect(l10n.getLanguage(), 'en-us');
      expect(await l10n.get('a'), 'Fallback A');
      expect(fetcher.requested, [fallback]);
    });

    test('an unavailable fallback yields an empty bundle', () async {
      final fetcher = _MemoryFetcher(const {});
      final l10n = GenericL10n('en-US', config: config(fetcher));
      expect(await l10n.get('a', fallback: 'Default'), 'Default');
    });

    test('createBundle resolves paths against the base URL', () async {
      final fetcher = _MemoryFetcher({ptBR: 'a = A'});
      final bundle = await GenericL10n.createBundle(
        'pt-br',
        Uri.parse('https://host/locale/'),
        const {'pt-br': 'pt-BR/viewer.ftl'},
        config: config(fetcher),
      );
      expect(bundle!.hasMessage('a'), isTrue);
      expect(
        await GenericL10n.createBundle(
          'xx',
          Uri.parse('https://host/locale/'),
          const {},
          config: config(fetcher),
        ),
        isNull,
      );
    });

    test('translates connected DOM roots', () async {
      final fetcher = _MemoryFetcher({
        localeJson: '{"en-us":"en-US/viewer.ftl"}',
        enUS: 'title = Title\n    .title = Tooltip',
      });
      final l10n = GenericL10n('en-US', config: config(fetcher));
      final root = _div();
      final child = _div()..setAttribute('data-l10n-id', 'title');
      root.append(child);
      web.document.body!.append(root);
      addTearDown(() => root.remove());

      await l10n.translate(root);
      expect(child.textContent, 'Title');
      expect(child.getAttribute('title'), 'Tooltip');

      final once = _div()..setAttribute('data-l10n-id', 'title');
      await l10n.translateOnce(once);
      expect(once.textContent, 'Title');
      await l10n.destroy();
    });

    test('loads the shipped en-US and pt-BR resources', () async {
      final l10n = GenericL10n(
        'pt-BR',
        config: GenericL10nConfig(
          localeUrl: Uri.base.resolve('../../example/locale/locale.json'),
          fallbackUrl:
              Uri.base.resolve('../../example/locale/en-US/viewer.ftl'),
        ),
      );
      expect(await l10n.get('pdfjs-find-not-found'), 'Não encontrado');
      expect(
        await l10n.get('pdfjs-find-match-count', args: {
          'current': 1,
          'total': 1,
        }),
        '${_fsi}1$_pdi de ${_fsi}1$_pdi ocorrência',
      );
      expect(
        await l10n.get('pdfjs-find-match-count', args: {
          'current': 2,
          'total': 5,
        }),
        '${_fsi}2$_pdi de ${_fsi}5$_pdi ocorrências',
      );

      final en = GenericL10n(
        'en-US',
        config: GenericL10nConfig(
          localeUrl: Uri.base.resolve('../../example/locale/locale.json'),
        ),
      );
      expect(await en.get('pdfjs-find-not-found'), 'Phrase not found');
    });

    test('parses every entry of the shipped resources', () async {
      for (final locale in ['en-US', 'pt-BR']) {
        final url = Uri.base.resolve('../../example/locale/$locale/viewer.ftl');
        final text = (await fetchL10nText(url))!;
        final ids = RegExp(r'^([a-zA-Z][\w-]*) *=', multiLine: true)
            .allMatches(text)
            .map((match) => match.group(1)!)
            .toSet();
        final bundle =
            createFluentBundle(locale, text, platform: () => 'linux');
        expect(ids, isNotEmpty);
        for (final id in ids) {
          expect(bundle.hasMessage(id), isTrue, reason: '$locale: $id');
          final message = bundle.getMessage(id)!;
          final errors = <Object>[];
          final args = <String, Object?>{
            for (final name in RegExp(r'\$([a-zA-Z][\w-]*)')
                .allMatches(text)
                .map((match) => match.group(1)!))
              name: 1,
          };
          if (message.value case final value?) {
            bundle.formatPattern(value, args, errors);
          }
          for (final pattern in message.attributes.values) {
            bundle.formatPattern(pattern, args, errors);
          }
          expect(errors, isEmpty, reason: '$locale: $id');
        }
      }

      final en = createFluentBundle(
        'en-US',
        (await fetchL10nText(
          Uri.base.resolve('../../example/locale/en-US/viewer.ftl'),
        ))!,
      );
      final sizeKb = en.getMessage('pdfjs-document-properties-size-kb')!;
      expect(
        en.formatPattern(sizeKb.value!, {'kb': 12.3456, 'b': 12642}),
        '${_fsi}12.3$_pdi KB (${_fsi}12,642$_pdi bytes)',
      );
    });
  });
}
