// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `web/genericl10n.js`, together with the parts of `@fluent/dom`
/// (`Localization`, `DOMLocalization` and the DOM overlay logic) that the
/// generic viewer relies on.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'fluent.dart';
import 'l10n.dart';

/// Loads the text of a localization resource (`locale.json` or a `.ftl`
/// file).
///
/// Returning `null` means the resource is unavailable; throwing propagates the
/// error, as `fetchData` does upstream.
typedef L10nFetcher = Future<String?> Function(Uri url);

/// Fetches [url] with the browser's `fetch` API, mirroring PDF.js'
/// `fetchData(url, "text")`.
Future<String?> fetchL10nText(Uri url) async {
  final response = await web.window.fetch(url.toString().toJS).toDart;
  if (!response.ok) {
    throw StateError(
      'Failed to fetch "$url": ${response.status} ${response.statusText}',
    );
  }
  return (await response.text().toDart).toDart;
}

/// `FeatureTest.platform`, reduced to the value returned by the Fluent
/// `PLATFORM()` function.
String _platformName() {
  final navigator = web.window.navigator;
  final platform = navigator.platform;
  final userAgent = navigator.userAgent;
  if (platform.contains('Linux')) {
    return 'linux';
  }
  if (platform.contains('Win')) {
    return 'windows';
  }
  if (platform.contains('Mac')) {
    return 'macos';
  }
  if (userAgent.contains('Android')) {
    return 'android';
  }
  return 'other';
}

/// Creates a Fluent bundle for [lang] from the `.ftl` source [text].
///
/// [platform] overrides the value returned by the `PLATFORM()` function and
/// [intl] the locale-sensitive formatters (the browser `Intl` API by
/// default).
FluentBundle createFluentBundle(
  String lang,
  String text, {
  String Function()? platform,
  FluentIntl? intl,
}) {
  final resource = FluentResource(text);
  final platformName = platform ?? _platformName;
  final bundle = FluentBundle(
    lang,
    functions: {
      'PLATFORM': (positional, named) => FluentString(platformName()),
    },
    intl: intl ?? IntlFluentIntl(),
  );
  final errors = bundle.addResource(resource);
  if (errors.isNotEmpty) {
    web.console.error('L10n errors: ${errors.join(', ')}'.toJS);
  }
  return bundle;
}

/// Configuration shared by the static bundle generators of [GenericL10n].
final class GenericL10nConfig {
  const GenericL10nConfig({
    this.fetcher = fetchL10nText,
    this.localeUrl,
    this.fallbackUrl,
    this.platform,
    this.intl,
  });

  /// Loads `locale.json` and `.ftl` resources.
  final L10nFetcher fetcher;

  /// The `locale.json` URL. When `null`, the `href` of the document's
  /// `<link type="application/l10n">` element is used, as upstream.
  final Uri? localeUrl;

  /// The built-in English strings used when no other bundle is available.
  /// Defaults to `locale/en-US/viewer.ftl` relative to the current page.
  final Uri? fallbackUrl;

  final String Function()? platform;
  final FluentIntl? intl;
}

/// The generic viewer's [L10n] implementation, backed by Fluent resources
/// fetched from the `locale` directory.
class GenericL10n extends L10n {
  GenericL10n(
    String? lang, {
    GenericL10nConfig config = const GenericL10nConfig(),
  }) : super(lang: lang) {
    final language = getLanguage();
    final Stream<FluentBundle> Function() generateBundles =
        lang == null || lang.isEmpty
            ? () => _generateBundlesFallback(language, config)
            : () => _generateBundles('en-us', language, config);
    setL10n(DOMLocalization(generateBundles));
  }

  /// Generate the bundles for Fluent.
  ///
  /// [defaultLang] is the fallback language to use for translations and
  /// [baseLang] the base language to use for translations.
  static Stream<FluentBundle> _generateBundles(
    String defaultLang,
    String baseLang,
    GenericL10nConfig config,
  ) async* {
    final (:baseURL, :paths) = await _getPaths(config);

    final langs = [baseLang];
    if (defaultLang != baseLang) {
      // Also fallback to the short-format of the base language
      // (see issue 17269).
      final shortLang = baseLang.split('-').first;

      if (shortLang != baseLang) {
        langs.add(shortLang);
      }
      langs.add(defaultLang);
    }
    // Trigger fetching of bundles in parallel, to reduce overall load time.
    final bundles = [
      for (final lang in langs)
        (lang, _Settled(createBundle(lang, baseURL, paths, config: config))),
    ];

    for (final (lang, bundlePromise) in bundles) {
      final bundle = await bundlePromise.future;
      if (bundle != null) {
        yield bundle;
      } else if (lang == 'en-us') {
        yield await _createBundleFallback(lang, config);
      }
    }
  }

  /// Fetches and parses the `.ftl` resource listed for [lang] in [paths],
  /// resolved against [baseURL]. Returns `null` when [lang] isn't available.
  static Future<FluentBundle?> createBundle(
    String lang,
    Uri baseURL,
    Map<String, String> paths, {
    GenericL10nConfig config = const GenericL10nConfig(),
  }) async {
    final path = paths[lang];
    if (path == null || path.isEmpty) {
      return null;
    }
    final url = baseURL.resolve(path);
    final text = await config.fetcher(url);
    if (text == null) {
      return null;
    }

    return createFluentBundle(
      lang,
      text,
      platform: config.platform,
      intl: config.intl,
    );
  }

  static Future<({Uri baseURL, Map<String, String> paths})> _getPaths(
    GenericL10nConfig config,
  ) async {
    try {
      var href = config.localeUrl;
      if (href == null) {
        final link =
            web.document.querySelector('link[type="application/l10n"]');
        if (link == null) {
          throw StateError('No application/l10n link found.');
        }
        href = Uri.parse((link as web.HTMLLinkElement).href);
      }
      final text = await config.fetcher(href);
      final decoded = text == null ? null : jsonDecode(text);
      if (decoded is! Map) {
        throw const FormatException('Invalid locale.json');
      }
      final paths = <String, String>{
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
      final hrefString = href.toString();
      final base = hrefString.substring(0, hrefString.lastIndexOf('/') + 1);

      return (baseURL: Uri.parse(base.isEmpty ? './' : base), paths: paths);
    } on Object {
      // Fall through to the empty paths below.
    }
    return (baseURL: Uri.parse('./'), paths: <String, String>{});
  }

  static Stream<FluentBundle> _generateBundlesFallback(
    String lang,
    GenericL10nConfig config,
  ) async* {
    yield await _createBundleFallback(lang, config);
  }

  static Future<FluentBundle> _createBundleFallback(
    String lang,
    GenericL10nConfig config,
  ) async {
    // Upstream fetches `../l10n/en-US/viewer.ftl` in development builds and
    // inlines `DEFAULT_FTL` in generic builds; the Dart viewer ships the
    // English strings in `locale/en-US/viewer.ftl`. An empty bundle is the
    // last resort, letting callers apply their own fallback strings.
    String? text;
    try {
      text = await config.fetcher(
        config.fallbackUrl ?? Uri.base.resolve('locale/en-US/viewer.ftl'),
      );
    } on Object catch (ex) {
      web.console.warn('Unable to load the fallback l10n bundle: $ex'.toJS);
    }

    return createFluentBundle(
      lang,
      text ?? '',
      platform: config.platform,
      intl: config.intl,
    );
  }
}

/// Holds the outcome of a future so that it can be awaited later without
/// being reported as an unhandled error in the meantime (JavaScript promises
/// don't have that problem).
final class _Settled<T> {
  _Settled(Future<T> source) {
    source.then(_completer.complete, onError: _completer.completeError);
  }

  final Completer<T> _completer = Completer<T>();

  Future<T> get future => _completer.future;
}

// ---------------------------------------------------------------------------
// Localization (port of `@fluent/dom/esm/localization.js`).
// ---------------------------------------------------------------------------

/// A formatted message, including its formatted attributes.
class LocalizedMessage extends L10nMessage {
  const LocalizedMessage(super.value, [this.attributes]);

  /// The formatted attributes, or `null` when the message has none.
  final Map<String, String>? attributes;
}

/// A cached, lazily consumed sequence of bundles (`CachedAsyncIterable`).
final class _CachedBundles {
  _CachedBundles(Stream<FluentBundle> stream)
      : _iterator = StreamIterator<FluentBundle>(stream);

  final StreamIterator<FluentBundle> _iterator;
  final List<FluentBundle> _cache = <FluentBundle>[];
  bool _done = false;
  Object? _error;
  StackTrace? _stackTrace;
  Future<void>? _pending;

  Future<FluentBundle?> elementAt(int index) async {
    while (_cache.length <= index && !_done) {
      await (_pending ??= _advance());
    }
    if (index < _cache.length) {
      return _cache[index];
    }
    final error = _error;
    if (error != null) {
      Error.throwWithStackTrace(error, _stackTrace ?? StackTrace.current);
    }
    return null;
  }

  Future<void> _advance() async {
    try {
      if (await _iterator.moveNext()) {
        _cache.add(_iterator.current);
      } else {
        _done = true;
      }
    } on Object catch (error, stackTrace) {
      _done = true;
      _error = error;
      _stackTrace = stackTrace;
    } finally {
      _pending = null;
    }
  }
}

/// The `Localization` class is a central high-level API for vanilla
/// JavaScript use of Fluent. It combines language negotiation, FluentBundle
/// and I/O to provide a scriptable API to format translations.
class Localization {
  /// [generateBundles] is a function that returns a generator over
  /// FluentBundles; it is consumed lazily and its results are cached.
  Localization(Stream<FluentBundle> Function() generateBundles)
      : _bundles = _CachedBundles(generateBundles());

  final _CachedBundles _bundles;

  /// Format translations and handle fallback if needed.
  ///
  /// Format translations for [keys] from `FluentBundle` instances on this
  /// `Localization`. In case of errors, fetch the next context in the
  /// fallback chain. Missing translations are `null`.
  Future<List<LocalizedMessage?>> formatWithFallback(
    List<L10nRequest> keys,
  ) async {
    final translations = List<LocalizedMessage?>.filled(keys.length, null);
    var hasAtLeastOneBundle = false;

    for (var i = 0;; i++) {
      final bundle = await _bundles.elementAt(i);
      if (bundle == null) {
        break;
      }
      hasAtLeastOneBundle = true;
      final missingIds = _keysFromBundle(bundle, keys, translations);

      if (missingIds.isEmpty) {
        break;
      }

      final locale = bundle.locales.first;
      final ids = missingIds.join(', ');
      web.console.warn('[fluent] Missing translations in $locale: $ids'.toJS);
    }

    if (!hasAtLeastOneBundle) {
      web.console.warn(
        '[fluent] Request for keys failed because no resource bundles got '
                'generated.\n keys: ${[for (final key in keys) key.id]}.'
            .toJS,
      );
    }

    return translations;
  }

  /// Retrieve translations corresponding to the passed keys.
  ///
  /// A generalized version of [formatValue]. Keys must be `{id, args}`
  /// objects. Missing messages resolve to `L10nMessage(null)`.
  Future<List<L10nMessage>> formatMessages(List<L10nRequest> keys) async {
    final translations = await formatWithFallback(keys);
    return [
      for (final translation in translations)
        translation ?? const LocalizedMessage(null),
    ];
  }

  /// Retrieve translations corresponding to the passed keys.
  Future<List<String?>> formatValues(List<L10nRequest> keys) async {
    final translations = await formatWithFallback(keys);
    return [for (final translation in translations) translation?.value];
  }

  /// Retrieve the translation corresponding to the [id] identifier.
  ///
  /// If passed, [args] is a simple hash object with a list of variables that
  /// will be interpolated in the value of the translation.
  Future<String?> formatValue(String id, [Map<String, dynamic>? args]) async {
    final values = await formatValues([L10nRequest(id, args: args)]);
    return values.first;
  }

  // Format all public values of a message into a {value, attributes} object.
  static LocalizedMessage _messageFromBundle(
    FluentBundle bundle,
    List<Object> errors,
    FluentMessage message,
    Map<String, Object?>? args,
  ) {
    final value = message.value;
    final formattedValue =
        value == null ? null : bundle.formatPattern(value, args, errors);

    Map<String, String>? attributes;
    if (message.attributes.isNotEmpty) {
      attributes = <String, String>{
        for (final entry in message.attributes.entries)
          entry.key: bundle.formatPattern(entry.value, args, errors),
      };
    }

    return LocalizedMessage(formattedValue, attributes);
  }

  // This function is an inner function for `Localization.formatWithFallback`.
  //
  // It takes a `FluentBundle`, list of l10n-ids and a method to be used for
  // key resolution (either `valueFromBundle` or `messageFromBundle`) and
  // optionally a value returned from `keysFromBundle` executed against
  // another `FluentBundle`.
  //
  // The idea here is that if the previous `FluentBundle` did not resolve all
  // keys, we're calling this function with the next context to resolve the
  // remaining ones.
  //
  // It returns the set of l10n-ids which are missing in this bundle.
  static Set<String> _keysFromBundle(
    FluentBundle bundle,
    List<L10nRequest> keys,
    List<LocalizedMessage?> translations,
  ) {
    final messageErrors = <Object>[];
    final missingIds = <String>{};

    for (var i = 0; i < keys.length; i++) {
      if (translations[i] != null) {
        continue;
      }
      final key = keys[i];
      final message = bundle.getMessage(key.id);
      if (message != null) {
        messageErrors.clear();
        translations[i] =
            _messageFromBundle(bundle, messageErrors, message, key.args);
        if (messageErrors.isNotEmpty) {
          final locale = bundle.locales.first;
          final errors = messageErrors.join(', ');
          web.console.warn(
            '[fluent][resolver] errors in $locale/${key.id}: $errors.'.toJS,
          );
        }
      } else {
        missingIds.add(key.id);
      }
    }

    return missingIds;
  }
}

// ---------------------------------------------------------------------------
// DOMLocalization (port of `@fluent/dom/esm/dom_localization.js`).
// ---------------------------------------------------------------------------

const String _l10nIdAttrName = 'data-l10n-id';
const String _l10nArgsAttrName = 'data-l10n-args';

const String _l10nElementQuery = '[$_l10nIdAttrName]';

/// The `DOMLocalization` class is responsible for fetching resources and
/// formatting translations. It implements the fallback strategy in case of
/// errors encountered during the formatting of translations and methods for
/// observing DOM trees with a `MutationObserver`.
class DOMLocalization extends Localization implements LocalizationBackend {
  DOMLocalization(super.generateBundles);

  // A Set of DOM trees observed by the `MutationObserver`.
  final List<web.Element> _roots = <web.Element>[];
  int? _pendingrAF;
  final List<web.Element> _pendingElements = <web.Element>[];
  web.Window? _windowElement;
  web.MutationObserver? _mutationObserver;

  static final web.MutationObserverInit _observerConfig =
      web.MutationObserverInit(
    attributes: true,
    characterData: false,
    childList: true,
    subtree: true,
    attributeFilter: <JSString>[
      _l10nIdAttrName.toJS,
      _l10nArgsAttrName.toJS,
    ].toJS,
  );

  /// The DOM trees currently connected.
  List<web.Element> get roots => List<web.Element>.unmodifiable(_roots);

  /// Set the `data-l10n-id` and `data-l10n-args` attributes on DOM elements.
  ///
  /// `FluentDOM` makes use of mutation observers to detect changes to
  /// `data-l10n-*` attributes and translate elements asynchronously.
  /// `setAttributes` is a convenience method which allows to translate DOM
  /// elements declaratively.
  void setAttributes(web.Element element, String id, [Object? args]) {
    element.setAttribute(_l10nIdAttrName, id);
    if (args != null) {
      element.setAttribute(_l10nArgsAttrName, jsonEncode(args));
    } else {
      element.removeAttribute(_l10nArgsAttrName);
    }
  }

  /// Get the `data-l10n-*` attributes from DOM elements.
  L10nRequest getAttributes(web.Element element) => _getKeysForElement(element);

  /// Sets the `data-l10n-args` attributes on DOM elements.
  void setArgs(web.Element element, Object? args) {
    if (args != null) {
      element.setAttribute(_l10nArgsAttrName, jsonEncode(args));
    } else {
      element.removeAttribute(_l10nArgsAttrName);
    }
  }

  /// Add [newRoot] to the list of roots managed by this `DOMLocalization`.
  ///
  /// Additionally, if this `DOMLocalization` has an observer, start
  /// observing [newRoot] in order to translate mutations in it.
  @override
  void connectRoot(Object newRoot) {
    final root = _asElement(newRoot);
    // Make sure we don't add a root that is already in the set or is
    // contained inside an existing root.
    for (final existing in _roots) {
      if (identical(existing, root) ||
          existing.contains(root) ||
          root.contains(existing)) {
        throw StateError('Cannot add a root that overlaps with existing root.');
      }
    }

    final window = web.window;
    if (_windowElement == null) {
      _windowElement = window;
      _mutationObserver = web.MutationObserver(
        (JSArray<web.MutationRecord> mutations, web.MutationObserver _) {
          _translateMutations(mutations.toDart);
        }.toJS,
      );
    }

    _roots.add(root);
    _mutationObserver!.observe(root, _observerConfig);
  }

  /// Remove [root] from the list of roots managed by this `DOMLocalization`.
  ///
  /// Additionally, if this `DOMLocalization` has an observer, stop observing
  /// [root]. Returns `true` if the root was the last one managed.
  @override
  bool disconnectRoot(Object root) {
    final element = _asElement(root);
    _roots.removeWhere((r) => identical(r, element));
    // Pause while roots are modified.
    pauseObserving();

    if (_roots.isEmpty) {
      _mutationObserver = null;
      final pendingrAF = _pendingrAF;
      if (_windowElement != null && pendingrAF != null) {
        _windowElement!.cancelAnimationFrame(pendingrAF);
      }
      _windowElement = null;
      _pendingrAF = null;
      _pendingElements.clear();
      return true;
    }

    // Resume observing all other roots.
    resumeObserving();
    return false;
  }

  /// Translate all roots associated with this `DOMLocalization`.
  @override
  Future<void> translateRoots() async {
    final roots = List<web.Element>.of(_roots);
    await Future.wait([for (final root in roots) translateFragment(root)]);
  }

  /// Pauses the `MutationObserver`.
  @override
  void pauseObserving() {
    final observer = _mutationObserver;
    if (observer == null) {
      return;
    }

    _translateMutations(observer.takeRecords().toDart);
    observer.disconnect();
  }

  /// Resumes the `MutationObserver`.
  @override
  void resumeObserving() {
    final observer = _mutationObserver;
    if (observer == null) {
      return;
    }

    for (final root in _roots) {
      observer.observe(root, _observerConfig);
    }
  }

  /// Translate mutations detected by the `MutationObserver`.
  void _translateMutations(List<web.MutationRecord> mutations) {
    for (final mutation in mutations) {
      switch (mutation.type) {
        case 'attributes':
          final target = mutation.target as web.Element;
          if (target.hasAttribute(_l10nIdAttrName)) {
            _addPending(target);
          }
        case 'childList':
          final addedNodes = mutation.addedNodes;
          for (var i = 0; i < addedNodes.length; i++) {
            final addedNode = addedNodes.item(i)!;
            if (addedNode.nodeType == web.Node.ELEMENT_NODE) {
              final element = addedNode as web.Element;
              if (element.childElementCount > 0) {
                for (final translatable in _getTranslatables(element)) {
                  _addPending(translatable);
                }
              } else if (element.hasAttribute(_l10nIdAttrName)) {
                _addPending(element);
              }
            }
          }
      }
    }

    // This fragment allows us to coalesce all pending translations into a
    // single requestAnimationFrame.
    if (_pendingElements.isNotEmpty) {
      final window = _windowElement;
      if (_pendingrAF == null && window != null) {
        _pendingrAF = window.requestAnimationFrame(
          (JSNumber _) {
            final elements = List<web.Element>.of(_pendingElements);
            _pendingElements.clear();
            _pendingrAF = null;
            unawaited(translateElements(elements));
          }.toJS,
        );
      }
    }
  }

  void _addPending(web.Element element) {
    if (!_pendingElements.any((e) => identical(e, element))) {
      _pendingElements.add(element);
    }
  }

  /// Translate a DOM element or fragment asynchronously using this
  /// `DOMLocalization` object.
  ///
  /// Manually trigger the translation (or re-translation) of a DOM fragment.
  /// Use the `data-l10n-id` and `data-l10n-args` attributes to mark up the
  /// DOM with information about which translations to use.
  Future<void> translateFragment(web.Element frag) {
    return translateElements(_getTranslatables(frag));
  }

  /// Translate a list of DOM elements asynchronously using this
  /// `DOMLocalization` object.
  ///
  /// Manually trigger the translation (or re-translation) of a list of
  /// elements. Use the `data-l10n-id` and `data-l10n-args` attributes to
  /// mark up the DOM with information about which translations to use.
  @override
  Future<void> translateElements(List<Object> elements) async {
    if (elements.isEmpty) {
      return;
    }

    final domElements = [for (final element in elements) _asElement(element)];
    final keys = [
      for (final element in domElements) _getKeysForElement(element)
    ];
    final translations = await formatWithFallback(keys);
    _applyTranslations(domElements, translations);
  }

  /// Applies translations onto elements.
  void _applyTranslations(
    List<web.Element> elements,
    List<LocalizedMessage?> translations,
  ) {
    pauseObserving();

    for (var i = 0; i < elements.length; i++) {
      final translation = translations[i];
      if (translation != null) {
        translateElement(elements[i], translation);
      }
    }

    resumeObserving();
  }

  /// Collects all translatable child elements of the element.
  List<web.Element> _getTranslatables(web.Element element) {
    final nodeList = element.querySelectorAll(_l10nElementQuery);
    final nodes = <web.Element>[
      for (var i = 0; i < nodeList.length; i++)
        nodeList.item(i)! as web.Element,
    ];

    if (element.hasAttribute(_l10nIdAttrName)) {
      nodes.add(element);
    }
    return nodes;
  }

  /// Get the `data-l10n-*` attributes from DOM elements as a two-element
  /// array.
  static L10nRequest _getKeysForElement(web.Element element) {
    final id = element.getAttribute(_l10nIdAttrName) ?? '';
    final rawArgs = element.getAttribute(_l10nArgsAttrName);
    Map<String, dynamic>? args;
    if (rawArgs != null && rawArgs.isNotEmpty) {
      final decoded = jsonDecode(rawArgs);
      if (decoded is Map) {
        args = <String, dynamic>{
          for (final entry in decoded.entries)
            if (entry.key is String) entry.key as String: entry.value,
        };
      }
    }
    return L10nRequest(id, args: args);
  }

  static web.Element _asElement(Object element) => element as web.Element;
}

// ---------------------------------------------------------------------------
// Overlay (port of `@fluent/dom/esm/overlay.js`, HTML namespace only).
// ---------------------------------------------------------------------------

const String _xhtmlNamespace = 'http://www.w3.org/1999/xhtml';

// The list of elements that are allowed to be inserted into localizations.
const Set<String> _allowedElements = {
  'em', 'strong', 'small', 's', 'cite', 'q', 'dfn', 'abbr', 'data', //
  'time', 'code', 'var', 'samp', 'kbd', 'sub', 'sup', 'i', 'b', 'u',
  'mark', 'bdi', 'bdo', 'span', 'br', 'wbr',
};

const List<String> _globalLocalizableAttributes = [
  'title',
  'aria-description',
  'aria-label',
  'aria-valuetext',
];

const Map<String, List<String>> _localizableAttributes = {
  'a': ['download'],
  'area': ['download', 'alt'],
  // value is special-cased in isAttrNameLocalizable
  'input': ['alt', 'placeholder'],
  'menuitem': ['label'],
  'menu': ['label'],
  'optgroup': ['label'],
  'option': ['label'],
  'track': ['label'],
  'img': ['alt'],
  'textarea': ['placeholder'],
  'th': ['abbr'],
};

final RegExp _reOverlay = RegExp(r'<|&#?\w+;');

/// Translate an element.
///
/// Translate the element's text content and attributes. Some HTML markup is
/// allowed in the translation. The element's children with the
/// `data-l10n-name` attribute will be treated as arguments to the
/// translation. If the translation defines the same children, their
/// attributes and text contents will be used for translating the matching
/// source child.
void translateElement(web.Element element, LocalizedMessage translation) {
  final value = translation.value;

  if (value != null) {
    if (!_reOverlay.hasMatch(value)) {
      // If the translation doesn't contain any markup skip the overlay logic.
      element.textContent = value;
    } else {
      // Else parse the translation's HTML using an inert template element,
      // sanitize it and replace the element's content.
      final templateElement =
          web.document.createElementNS(_xhtmlNamespace, 'template')
              as web.HTMLTemplateElement;
      templateElement.innerHTML = value.toJS;
      _overlayChildNodes(templateElement.content, element);
    }
  }

  // Even if the translation doesn't define any localizable attributes, run
  // overlayAttributes to remove any localizable attributes set by previous
  // translations.
  _overlayAttributes(translation.attributes ?? const {}, element);
}

// Replace child nodes of an element with child nodes of a fragment, keeping
// only safe, text-level elements and the named source children.
void _overlayChildNodes(
    web.DocumentFragment fromFragment, web.Element toElement) {
  final childNodes = fromFragment.childNodes;
  for (var i = 0; i < childNodes.length; i++) {
    final childNode = childNodes.item(i)!;
    if (childNode.nodeType == web.Node.TEXT_NODE) {
      // Keep the translated text node.
      continue;
    }

    if (childNode.nodeType != web.Node.ELEMENT_NODE) {
      fromFragment.replaceChild(
          _createTextNodeFromTextContent(childNode), childNode);
      continue;
    }
    final childElement = childNode as web.Element;

    if (childElement.hasAttribute('data-l10n-name')) {
      final sanitized = _getNodeForNamedElement(toElement, childElement);
      fromFragment.replaceChild(sanitized, childElement);
      continue;
    }

    if (_isElementAllowed(childElement)) {
      final sanitized = _createSanitizedElement(childElement);
      fromFragment.replaceChild(sanitized, childElement);
      continue;
    }

    web.console.warn(
      'An element of forbidden type "${childElement.localName}" was found in '
              'the translation. Only safe text-level elements and elements '
              'with data-l10n-name are allowed.'
          .toJS,
    );

    // If all else fails, replace the element with its text content.
    fromFragment.replaceChild(
      _createTextNodeFromTextContent(childElement),
      childElement,
    );
  }

  toElement.textContent = '';
  toElement.appendChild(fromFragment);
}

bool _hasAttribute(Map<String, String> attributes, String name) =>
    attributes.containsKey(name);

// Transplant localizable attributes from an element or a translation onto
// another element.
void _overlayAttributes(
    Map<String, String> fromAttributes, web.Element toElement) {
  final explicitlyAllowed = toElement.hasAttribute('data-l10n-attrs')
      ? [
          for (final name
              in toElement.getAttribute('data-l10n-attrs')!.split(','))
            name.trim(),
        ]
      : null;

  // Remove existing localizable attributes if they will not be used in the
  // new translation.
  final existing = toElement.attributes;
  final toRemove = <String>[];
  for (var i = 0; i < existing.length; i++) {
    final name = existing.item(i)!.name;
    if (_isAttrNameLocalizable(name, toElement, explicitlyAllowed) &&
        !_hasAttribute(fromAttributes, name)) {
      toRemove.add(name);
    }
  }
  for (final name in toRemove) {
    toElement.removeAttribute(name);
  }

  // Fluent DOM doesn't care about attribute order: overlay the translated
  // localizable attributes.
  for (final MapEntry(key: name, :value) in fromAttributes.entries) {
    if (_isAttrNameLocalizable(name, toElement, explicitlyAllowed) &&
        toElement.getAttribute(name) != value) {
      toElement.setAttribute(name, value);
    }
  }
}

Map<String, String> _elementAttributes(web.Element element) {
  final attributes = element.attributes;
  return <String, String>{
    for (var i = 0; i < attributes.length; i++)
      attributes.item(i)!.name: attributes.item(i)!.value,
  };
}

// Sanitize `translatedChild` by using `sourceElement`'s matching
// `data-l10n-name` child as a template.
web.Node _getNodeForNamedElement(
  web.Element sourceElement,
  web.Element translatedChild,
) {
  final childName = translatedChild.getAttribute('data-l10n-name')!;
  final candidates = sourceElement.querySelectorAll('[data-l10n-name]');
  web.Element? sourceChild;
  for (var i = 0; i < candidates.length; i++) {
    final candidate = candidates.item(i)! as web.Element;
    if (candidate.getAttribute('data-l10n-name') == childName) {
      sourceChild = candidate;
      break;
    }
  }

  if (sourceChild == null) {
    web.console.warn(
      'An element named "$childName" wasn\'t found in the source.'.toJS,
    );
    return _createTextNodeFromTextContent(translatedChild);
  }

  if (sourceChild.localName != translatedChild.localName) {
    web.console.warn(
      'An element named "$childName" was found in the translation but its '
              'type ${translatedChild.localName} didn\'t match the element '
              'found in the source (${sourceChild.localName}).'
          .toJS,
    );
    return _createTextNodeFromTextContent(translatedChild);
  }

  // Remove it from sourceElement so that the translation cannot use it
  // twice.
  sourceChild.parentNode?.removeChild(sourceChild);
  // We don't need a deep clone because the child is a leaf.
  final clone = sourceChild.cloneNode(false) as web.Element;
  return _shallowPopulateUsing(translatedChild, clone);
}

// Sanitize an allowed element by copying it into a clean element of the
// same type.
web.Element _createSanitizedElement(web.Element element) {
  final clone = web.document.createElement(element.localName);
  return _shallowPopulateUsing(element, clone);
}

// Convert an element to a text node with the same text content.
web.Node _createTextNodeFromTextContent(web.Node element) =>
    web.document.createTextNode(element.textContent ?? '');

// Check if element is allowed in the translation.
bool _isElementAllowed(web.Element element) =>
    (element.namespaceURI ?? _xhtmlNamespace) == _xhtmlNamespace &&
    _allowedElements.contains(element.localName);

// Check if attribute is allowed for the given element.
//
// This method is used by the sanitizer when the translation markup contains
// DOM attributes, or when the translation has traits which map to DOM
// attributes. `explicitlyAllowed` can be passed as a list of attributes
// explicitly allowed on this element.
bool _isAttrNameLocalizable(
  String name,
  web.Element element, [
  List<String>? explicitlyAllowed,
]) {
  if (explicitlyAllowed != null && explicitlyAllowed.contains(name)) {
    return true;
  }

  final ns = element.namespaceURI ?? _xhtmlNamespace;
  if (ns != _xhtmlNamespace) {
    return false;
  }
  final attrName = name.toLowerCase();
  final elemName = element.localName.toLowerCase();

  // Is it a globally safe attribute?
  if (_globalLocalizableAttributes.contains(attrName)) {
    return true;
  }

  // Is it allowed on this element?
  if (_localizableAttributes[elemName]?.contains(attrName) ?? false) {
    return true;
  }

  // Special case for value on HTML inputs with type button, reset, submit
  if (elemName == 'input' && attrName == 'value') {
    final type = (element.getAttribute('type') ?? '').toLowerCase();
    if (type == 'submit' || type == 'button' || type == 'reset') {
      return true;
    }
  }

  return false;
}

// Helper to set textContent and localizable attributes on an element.
web.Element _shallowPopulateUsing(
    web.Element fromElement, web.Element toElement) {
  toElement.textContent = fromElement.textContent;
  _overlayAttributes(_elementAttributes(fromElement), toElement);
  return toElement;
}

// ---------------------------------------------------------------------------
// Intl-backed formatting.
// ---------------------------------------------------------------------------

@JS('Intl.NumberFormat')
extension type _JSNumberFormat._(JSObject _) implements JSObject {
  external factory _JSNumberFormat(JSArray<JSString> locales, JSAny? options);

  external String format(JSNumber value);
}

@JS('Intl.DateTimeFormat')
extension type _JSDateTimeFormat._(JSObject _) implements JSObject {
  external factory _JSDateTimeFormat(
    JSArray<JSString> locales,
    JSAny? options,
  );

  external String format(JSNumber value);
}

@JS('Intl.PluralRules')
extension type _JSPluralRules._(JSObject _) implements JSObject {
  external factory _JSPluralRules(JSArray<JSString> locales, JSAny? options);

  external String select(JSNumber value);
}

/// [FluentIntl] implemented with the browser's JavaScript `Intl` API, as used
/// by `@fluent/bundle`. Formatter instances are memoized per locale list and
/// options, like `Scope.memoizeIntlObject`.
final class IntlFluentIntl implements FluentIntl {
  IntlFluentIntl();

  final Map<String, _JSNumberFormat> _numberFormats = {};
  final Map<String, _JSDateTimeFormat> _dateTimeFormats = {};
  final Map<String, _JSPluralRules> _pluralRules = {};

  static String _key(List<String> locales, Map<String, Object?> options) =>
      jsonEncode([locales, options]);

  static JSArray<JSString> _locales(List<String> locales) =>
      [for (final locale in locales) locale.toJS].toJS;

  @override
  String formatNumber(
    List<String> locales,
    num value,
    Map<String, Object?> options,
  ) {
    final format = _numberFormats.putIfAbsent(
      _key(locales, options),
      () => _JSNumberFormat(_locales(locales), options.jsify()),
    );
    return format.format(value.toJS);
  }

  @override
  String formatDateTime(
    List<String> locales,
    num value,
    Map<String, Object?> options,
  ) {
    final format = _dateTimeFormats.putIfAbsent(
      _key(locales, options),
      () => _JSDateTimeFormat(_locales(locales), options.jsify()),
    );
    return format.format(value.toJS);
  }

  @override
  String selectPlural(
    List<String> locales,
    num value,
    Map<String, Object?> options,
  ) {
    final rules = _pluralRules.putIfAbsent(
      _key(locales, options),
      () => _JSPluralRules(_locales(locales), options.jsify()),
    );
    return rules.select(value.toJS);
  }
}
