// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `web/genericcom.js`: the services used by the generic (non
/// Firefox) build of the viewer.
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart'
    show EditorMLManager;
import 'package:web/web.dart' as web;

import 'app_options.dart';
import 'event_utils.dart';
import 'external_services.dart';
import 'generic_signature_storage.dart';
import 'genericl10n.dart';
import 'l10n.dart';
import 'ml_manager.dart';
import 'preferences.dart';
import 'viewer_storage.dart';

/// The storage key used by the generic viewer's preferences.
const String genericPreferencesStorageKey = 'pdfjs.preferences';

/// Hook called by the application during initialization. The generic viewer
/// has nothing to set up.
void initCom(Object? app) {}

/// Preferences persisted as JSON in `localStorage`, under
/// [genericPreferencesStorageKey].
///
/// [storage] can be replaced, e.g. by a [MemoryViewerStorage] in tests.
class Preferences extends BasePreferences {
  Preferences({ViewerStorage? storage})
      : super(
          persistence: JsonPreferencePersistence(
            storage: storage,
            storageKey: genericPreferencesStorageKey,
          ),
        );
}

/// Creates the [L10n] instance for a language; see
/// [ExternalServices.l10nFactory].
typedef L10nFactory = L10n Function(String? lang);

/// The external services of the generic viewer.
class ExternalServices extends BaseExternalServices {
  /// Creates the generic external services.
  ///
  /// [scriptingFactory] is the integration point for `GenericScripting`
  /// (`example/src/generic_scripting.dart`): upstream returns
  /// `new GenericScripting(AppOptions.get("sandboxBundleSrc"))`, so the
  /// factory should typically read that option. Without a factory,
  /// [createScripting] throws an [UnsupportedError].
  ///
  /// [l10nFactory] replaces the default [GenericL10n] construction, and
  /// [signatureStorage] the backing storage of [createSignatureStorage].
  ExternalServices({
    Object Function()? scriptingFactory,
    L10nFactory? l10nFactory,
    ViewerStorage? signatureStorage,
  })  : _scriptingFactory = scriptingFactory,
        _l10nFactory = l10nFactory,
        _signatureStorage = signatureStorage;

  final Object Function()? _scriptingFactory;
  final L10nFactory? _l10nFactory;
  final ViewerStorage? _signatureStorage;

  @override
  Future<L10n> createL10n() async {
    final localeProperties = AppOptions.get('localeProperties');
    final lang = localeProperties is Map ? localeProperties['lang'] : null;
    final language = lang is String ? lang : null;
    return _l10nFactory?.call(language) ?? GenericL10n(language);
  }

  @override
  Object createScripting() {
    final factory = _scriptingFactory;
    if (factory == null) {
      throw UnsupportedError(
        'Not implemented: createScripting (no scripting factory provided)',
      );
    }
    return factory();
  }

  /// Creates a [SignatureStorage] without event notifications; prefer
  /// [createSignatureStorageFor], which matches upstream's
  /// `createSignatureStorage(eventBus, signal)`.
  @override
  SignatureStorage createSignatureStorage() =>
      createSignatureStorageFor(null, null);

  /// `createSignatureStorage(eventBus, signal)`: the storage dispatches
  /// `storedsignatureschanged` on [eventBus] when another window modifies the
  /// stored signatures, until [signal] is aborted.
  SignatureStorage createSignatureStorageFor(
    EventBus? eventBus,
    web.AbortSignal? signal,
  ) {
    return SignatureStorage(
      eventBus: eventBus,
      storage: _signatureStorage,
      storageChanges: _signatureStorage == null ? _storageKeys(signal) : null,
    );
  }

  /// The keys reported by the window's `storage` events, until [signal] is
  /// aborted.
  static Stream<String?> _storageKeys(web.AbortSignal? signal) {
    StreamSubscription<web.StorageEvent>? subscription;
    late final StreamController<String?> controller;
    controller = StreamController<String?>(
      onListen: () {
        if (signal?.aborted ?? false) {
          unawaited(controller.close());
          return;
        }
        subscription = web.EventStreamProviders.storageEvent
            .forTarget(web.window)
            .listen((event) => controller.add(event.key));
      },
      onCancel: () => subscription?.cancel(),
    );
    signal?.addEventListener(
      'abort',
      (web.Event _) {
        unawaited(subscription?.cancel());
        subscription = null;
        unawaited(controller.close());
      }.toJS,
    );
    return controller.stream;
  }
}

/// The ML features (alt-text guessing) aren't available in the generic
/// viewer.
class MLManager implements EditorMLManager {
  MLManager();

  /// Returns a fake manager, used for development and testing.
  static FakeMLManager getFakeMLManager({
    required bool enableGuessAltText,
    required bool enableAltTextModelDownload,
  }) =>
      FakeMLManager(
        enableGuessAltText: enableGuessAltText,
        enableAltTextModelDownload: enableAltTextModelDownload,
      );

  Future<bool> isEnabledFor(String name) async => false;

  Future<Object?> deleteModel(String service) async => null;

  bool isReady(String name) => false;

  /// Upstream returns `undefined`; [data] has the `{request: {data}}` shape.
  Future<Map<String, Object?>?> guess(Map<String, Object?> data) async => null;

  void toggleService(String name, bool enabled) {}
}

/// A fake [MLManager] which simulates the model download (with progress
/// events) and alt-text guessing.
class FakeMLManager implements MLManager, ViewerMLManager {
  FakeMLManager({
    required this.enableGuessAltText,
    required this.enableAltTextModelDownload,
    this.progressInterval = const Duration(milliseconds: 900),
    this.guessDelay = const Duration(seconds: 3),
  });

  EventBus? eventBus;

  @override
  bool get isAvailable => true;

  @override
  String? get altTextLearnMoreUrl => null;

  @override
  bool hasProgress = false;

  bool enableGuessAltText;

  @override
  bool enableAltTextModelDownload;

  /// The interval between two simulated download progress events.
  final Duration progressInterval;

  /// The simulated duration of [guess].
  final Duration guessDelay;

  @override
  void setEventBus(EventBus eventBus, [web.AbortSignal? abortSignal]) {
    this.eventBus = eventBus;
  }

  @override
  Future<bool> isEnabledFor(String name) async => enableGuessAltText;

  @override
  Future<Object?> deleteModel(String name) async {
    enableAltTextModelDownload = false;
    return null;
  }

  @override
  Future<void> loadModel(String name) async {}

  @override
  Future<bool> downloadModel(String name) {
    // Simulate downloading the model but with progress.
    // The progress can be seen in the new alt-text dialog.
    hasProgress = true;

    final completer = Completer<bool>();
    const total = 1e8;
    const end = 1.5 * total;
    const increment = 5e6;
    var loaded = 0.0;
    Timer.periodic(progressInterval, (timer) {
      loaded += increment;
      if (loaded <= end) {
        eventBus?.dispatch('loadaiengineprogress', <String, Object?>{
          'source': this,
          'detail': <String, Object?>{
            'total': total,
            'totalLoaded': loaded,
            'finished': loaded + increment >= end,
          },
        });
        return;
      }
      timer.cancel();
      hasProgress = false;
      enableAltTextModelDownload = true;
      completer.complete(true);
    });
    return completer.future;
  }

  @override
  bool isReady(String name) => enableAltTextModelDownload;

  @override
  Future<Map<String, Object?>?> guess(Map<String, Object?> data) async {
    final request = data['request'];
    final requestData = request is Map ? request['data'] : null;
    await Future<void>.delayed(guessDelay);
    return requestData != null
        ? <String, Object?>{'output': 'Fake alt text.'}
        : <String, Object?>{'error': true};
  }

  @override
  void toggleService(String name, bool enabled) {
    enableGuessAltText = enabled;
  }
}
