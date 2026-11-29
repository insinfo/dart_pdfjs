// Copyright 2024 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// The machine-learning manager used by the viewer alt-text dialogs.
///
/// Upstream relies on duck typing: the Firefox build uses `MLManager` from
/// `web/firefoxcom.js` (backed by the Firefox ML engine), the generic build
/// has no manager at all (`mlManager` is `null`), except the testing fake
/// `MLManager.getFakeMLManager` of `web/genericcom.js`. [ViewerMLManager]
/// gathers the members that `NewAltTextManager`, `ImageAltTextSettings`,
/// `PDFViewer` and the application use, and [DisabledMLManager] is the
/// generic-viewer implementation, which reports everything as disabled.
library;

import 'dart:async';

import 'package:dart_pdfjs/pdfjs_web.dart' show EditorMLManager;
import 'package:web/web.dart' as web;

import 'event_utils.dart';

/// The ML manager members used by the viewer (`web/firefoxcom.js`
/// `MLManager`).
abstract interface class ViewerMLManager implements EditorMLManager {
  /// Dart-specific: whether some ML service can be provided at all.
  ///
  /// Upstream checks `!!mlManager` (the generic viewer has no manager); a
  /// manager returning `false` here is handled as a missing one, so that
  /// the viewer UI (e.g. the "Create alt text automatically" toggle) behaves
  /// as in the generic viewer.
  bool get isAvailable;

  /// The `altTextLearnMoreUrl` is used to provide a link to the user to learn
  /// more about the "alt text" feature.
  /// The link is used in the Alt Text dialog or in the Image Settings.
  String? get altTextLearnMoreUrl;

  /// Whether the alt-text model can be (or has been) downloaded.
  bool get enableAltTextModelDownload;

  /// Whether a model download is in progress (the progress is dispatched
  /// with the `loadaiengineprogress` event).
  bool get hasProgress;

  void setEventBus(EventBus eventBus, [web.AbortSignal? abortSignal]);

  /// Whether the service [name] (e.g. `"altText"`) is ready to be used.
  bool isReady(String name);

  @override
  Future<bool> isEnabledFor(String name);

  /// Load the model of the service [name] (if it has been downloaded).
  Future<void> loadModel(String name);

  /// Download the model of the service [name].
  Future<Object?> downloadModel(String name);

  /// Delete the model of the service [name].
  Future<Object?> deleteModel(String name);

  /// Enable or disable the service [name].
  FutureOr<void> toggleService(String name, bool enabled);

  @override
  Future<Map<String, Object?>?> guess(Map<String, Object?> data);
}

/// The generic viewer has no ML models: every service is disabled.
class DisabledMLManager implements ViewerMLManager {
  const DisabledMLManager();

  @override
  bool get isAvailable => false;

  @override
  String? get altTextLearnMoreUrl => null;

  @override
  bool get enableAltTextModelDownload => false;

  @override
  bool get hasProgress => false;

  @override
  void setEventBus(EventBus eventBus, [web.AbortSignal? abortSignal]) {}

  @override
  bool isReady(String name) => false;

  @override
  Future<bool> isEnabledFor(String name) async => false;

  @override
  Future<void> loadModel(String name) async {}

  @override
  Future<Object?> downloadModel(String name) async => null;

  @override
  Future<Object?> deleteModel(String name) async => null;

  @override
  void toggleService(String name, bool enabled) {}

  @override
  Future<Map<String, Object?>?> guess(Map<String, Object?> data) async => null;
}

/// Returns the viewer ML manager corresponding to the UI manager's
/// [mlManager], or `null` when no ML service is available (upstream
/// `mlManager` being `null`).
///
/// A plain [EditorMLManager] (not a [ViewerMLManager]) is wrapped: it only
/// provides [EditorMLManager.isEnabledFor] and [EditorMLManager.guess], the
/// other members report nothing ready/downloadable.
ViewerMLManager? viewerMLManagerOf(EditorMLManager? mlManager) {
  if (mlManager == null) {
    return null;
  }
  if (mlManager is ViewerMLManager) {
    return mlManager.isAvailable ? mlManager : null;
  }
  return _EditorMLManagerAdapter(mlManager);
}

class _EditorMLManagerAdapter implements ViewerMLManager {
  _EditorMLManagerAdapter(this._mlManager);

  final EditorMLManager _mlManager;

  @override
  bool get isAvailable => true;

  @override
  String? get altTextLearnMoreUrl => null;

  @override
  bool get enableAltTextModelDownload => false;

  @override
  bool get hasProgress => false;

  @override
  void setEventBus(EventBus eventBus, [web.AbortSignal? abortSignal]) {}

  @override
  bool isReady(String name) => false;

  @override
  Future<bool> isEnabledFor(String name) => _mlManager.isEnabledFor(name);

  @override
  Future<void> loadModel(String name) async {}

  @override
  Future<Object?> downloadModel(String name) async => null;

  @override
  Future<Object?> deleteModel(String name) async => null;

  @override
  void toggleService(String name, bool enabled) {}

  @override
  Future<Map<String, Object?>?> guess(Map<String, Object?> data) =>
      _mlManager.guess(data);
}
