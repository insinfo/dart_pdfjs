@TestOn('browser')
library;

import 'dart:convert';

import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/app_options.dart';
import '../../example/src/event_utils.dart';
import '../../example/src/generic_signature_storage.dart';
import '../../example/src/genericcom.dart';
import '../../example/src/genericl10n.dart';
import '../../example/src/l10n.dart';
import '../../example/src/viewer_storage.dart';

void main() {
  setUp(AppOptions.reset);

  group('Preferences', () {
    test('reads and writes JSON under pdfjs.preferences', () async {
      final storage = MemoryViewerStorage({
        genericPreferencesStorageKey: jsonEncode({'disableRange': true}),
      });
      final preferences = Preferences(storage: storage);
      await preferences.initializedPromise;
      expect(AppOptions.get('disableRange'), isTrue);

      await preferences.set('disableStream', true);
      final stored = jsonDecode(storage.values['pdfjs.preferences']!) as Map;
      expect(stored['disableStream'], isTrue);
      expect(stored['disableRange'], isTrue);

      await preferences.reset();
      final reset = jsonDecode(storage.values['pdfjs.preferences']!) as Map;
      expect(reset['disableRange'], isFalse);
    });

    test('missing stored preferences keep the defaults', () async {
      final preferences = Preferences(storage: MemoryViewerStorage());
      await preferences.initializedPromise;
      expect(await preferences.get('disableRange'), isFalse);
    });

    test('defaults to localStorage', () async {
      web.window.localStorage.setItem(
        'pdfjs.preferences',
        jsonEncode({'disableAutoFetch': true}),
      );
      addTearDown(
          () => web.window.localStorage.removeItem('pdfjs.preferences'));
      final preferences = Preferences();
      await preferences.initializedPromise;
      expect(AppOptions.get('disableAutoFetch'), isTrue);
    });
  });

  group('ExternalServices', () {
    test('createL10n uses the localeProperties language', () async {
      AppOptions.set('localeProperties', <String, String>{'lang': 'pt-BR'});
      final l10n = await ExternalServices().createL10n();
      expect(l10n, isA<GenericL10n>());
      expect(l10n.getLanguage(), 'pt-br');
    });

    test('createL10n accepts a custom factory', () async {
      AppOptions.set('localeProperties', <String, String>{'lang': 'de'});
      String? requested;
      final services = ExternalServices(
        l10nFactory: (lang) {
          requested = lang;
          return L10n(lang: lang);
        },
      );
      final l10n = await services.createL10n();
      expect(requested, 'de');
      expect(l10n.getLanguage(), 'de');
    });

    test('createScripting requires a factory', () {
      expect(
          () => ExternalServices().createScripting(), throwsUnsupportedError);
      final scripting = Object();
      expect(
        ExternalServices(scriptingFactory: () => scripting).createScripting(),
        same(scripting),
      );
    });

    test('createSignatureStorage returns a SignatureStorage', () async {
      final storage = MemoryViewerStorage();
      final services = ExternalServices(signatureStorage: storage);
      final signatures = services.createSignatureStorageFor(EventBus(), null);
      expect(signatures, isA<SignatureStorage>());
      expect(await signatures.create({'name': 'A'}), isNotNull);
      expect(storage.values.containsKey(signatureStorageKey), isTrue);
      expect(services.createSignatureStorage(), isA<SignatureStorage>());
    });

    test('notification hooks are no-ops', () {
      final services = ExternalServices();
      services
        ..updateFindControlState(const {})
        ..updateFindMatchesCount(const {})
        ..initPassiveLoading()
        ..reportTelemetry(const {})
        ..dispatchGlobalEvent(const {});
      initCom(Object());
    });
  });

  group('MLManager', () {
    test('is disabled', () async {
      final manager = MLManager();
      expect(await manager.isEnabledFor('altText'), isFalse);
      expect(await manager.deleteModel('altText'), isNull);
      expect(manager.isReady('altText'), isFalse);
      expect(await manager.guess(const {}), isNull);
      manager.toggleService('altText', true);
    });

    test('getFakeMLManager creates a FakeMLManager', () async {
      final fake = MLManager.getFakeMLManager(
        enableGuessAltText: true,
        enableAltTextModelDownload: false,
      );
      expect(await fake.isEnabledFor('altText'), isTrue);
      expect(fake.isReady('altText'), isFalse);
      fake.toggleService('altText', false);
      expect(await fake.isEnabledFor('altText'), isFalse);
    });
  });

  group('FakeMLManager', () {
    test('simulates a model download with progress events', () async {
      final eventBus = EventBus();
      final fake = FakeMLManager(
        enableGuessAltText: true,
        enableAltTextModelDownload: false,
        progressInterval: const Duration(milliseconds: 1),
      )..setEventBus(eventBus);
      final events = <Map<String, Object?>>[];
      eventBus.on('loadaiengineprogress', (data) {
        final map = data! as Map<String, Object?>;
        expect(map['source'], same(fake));
        events.add(map['detail']! as Map<String, Object?>);
      });

      final download = fake.downloadModel('altText');
      expect(fake.hasProgress, isTrue);
      expect(await download, isTrue);

      expect(fake.hasProgress, isFalse);
      expect(fake.isReady('altText'), isTrue);
      expect(events, hasLength(30));
      expect(events.first, {
        'total': 1e8,
        'totalLoaded': 5e6,
        'finished': false,
      });
      expect(events.last['totalLoaded'], 1.5e8);
      expect(events.last['finished'], isTrue);
      // As upstream, the last two events are flagged as finished.
      expect(events.where((e) => e['finished'] == true), hasLength(2));

      await fake.deleteModel('altText');
      expect(fake.isReady('altText'), isFalse);
    });

    test('guesses fake alt text', () async {
      final fake = FakeMLManager(
        enableGuessAltText: true,
        enableAltTextModelDownload: true,
        guessDelay: Duration.zero,
      );
      expect(
        await fake.guess({
          'request': {'data': 'image'},
        }),
        {'output': 'Fake alt text.'},
      );
      expect(
        await fake.guess({
          'request': {'data': null},
        }),
        {'error': true},
      );
      await fake.loadModel('altText');
    });
  });
}
