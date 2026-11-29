// Copyright 2024 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_pdfjs/pdfjs_web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/event_utils.dart';
import '../../example/src/ml_manager.dart';
import '../../example/src/new_alt_text_manager.dart';
import '../../example/src/overlay_manager.dart';
import '../display/editor/editor_test_utils.dart' show FakePdfDocument;

// The dialogs of `web/viewer.html`.
const String _dialogsHtml = '''
<dialog class="dialog newAltText" id="newAltTextDialog" tabindex="0">
  <div id="newAltTextContainer" class="mainContainer">
    <div class="title">
      <span id="newAltTextTitle" data-l10n-id="pdfjs-editor-new-alt-text-dialog-edit-label" role="sectionhead" tabindex="0"></span>
    </div>
    <div id="mainContent">
      <div id="descriptionAndSettings">
        <div id="descriptionInstruction">
          <div id="newAltTextDescriptionContainer">
            <div class="altTextSpinner" role="status" aria-live="polite"></div>
            <textarea id="newAltTextDescriptionTextarea" tabindex="0"></textarea>
          </div>
          <span id="newAltTextDescription" role="note"></span>
          <div id="newAltTextDisclaimer" role="note">
            <div>
              <a href="https://support.mozilla.org/en-US/kb/pdf-alt-text" id="newAltTextLearnMore" tabindex="0"></a>
            </div>
          </div>
        </div>
        <div id="newAltTextCreateAutomatically" class="toggler">
          <button id="newAltTextCreateAutomaticallyButton" class="toggle-button" type="button" aria-pressed="true" tabindex="0"></button>
        </div>
        <div id="newAltTextDownloadModel" class="hidden">
          <span id="newAltTextDownloadModelDescription" aria-valuemin="0" data-l10n-args='{ "totalSize": 0, "downloadedSize": 0 }'></span>
        </div>
      </div>
      <div id="newAltTextImagePreview"></div>
    </div>
    <div id="newAltTextError" class="messageBar">
      <button id="newAltTextCloseButton" class="closeButton" type="button" tabindex="0"></button>
    </div>
    <div id="newAltTextButtons" class="dialogButtonsGroup">
      <button id="newAltTextCancel" type="button" class="secondaryButton hidden" tabindex="0"></button>
      <button id="newAltTextNotNow" type="button" class="secondaryButton" tabindex="0"></button>
      <button id="newAltTextSave" type="button" class="primaryButton" tabindex="0"></button>
    </div>
  </div>
</dialog>
<dialog class="dialog" id="altTextSettingsDialog">
  <div id="altTextSettingsContainer" class="mainContainer">
    <button id="createModelButton" type="button" class="toggle-button" aria-pressed="true" tabindex="0"></button>
    <a href="https://support.mozilla.org/en-US/kb/pdf-alt-text" id="altTextSettingsLearnMore" tabindex="0"></a>
    <button id="showAltTextDialogButton" type="button" class="toggle-button" aria-pressed="true" tabindex="0"></button>
    <button id="altTextSettingsCloseButton" type="button" class="primaryButton" tabindex="0"></button>
  </div>
</dialog>
''';

String _makePngUrl({int width = 40, int height = 20}) {
  final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
    ..width = width
    ..height = height;
  final ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
  ctx.fillStyle = 'red'.toJS;
  ctx.fillRect(0, 0, width, height);
  return canvas.toDataURL('image/png');
}

Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 300 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: 'condition not met in time');
}

Map<String, web.Element?> _newAltTextGroup(web.Element root) {
  web.Element? e(String id) => root.querySelector('#$id');
  return {
    'dialog': e('newAltTextDialog'),
    'title': e('newAltTextTitle'),
    'descriptionContainer': e('newAltTextDescriptionContainer'),
    'textarea': e('newAltTextDescriptionTextarea'),
    'disclaimer': e('newAltTextDisclaimer'),
    'learnMore': e('newAltTextLearnMore'),
    'imagePreview': e('newAltTextImagePreview'),
    'createAutomatically': e('newAltTextCreateAutomatically'),
    'createAutomaticallyButton': e('newAltTextCreateAutomaticallyButton'),
    'downloadModel': e('newAltTextDownloadModel'),
    'downloadModelDescription': e('newAltTextDownloadModelDescription'),
    'error': e('newAltTextError'),
    'errorCloseButton': e('newAltTextCloseButton'),
    'cancelButton': e('newAltTextCancel'),
    'notNowButton': e('newAltTextNotNow'),
    'saveButton': e('newAltTextSave'),
  };
}

Map<String, web.Element?> _settingsGroup(web.Element root) {
  web.Element? e(String id) => root.querySelector('#$id');
  return {
    'dialog': e('altTextSettingsDialog'),
    'createModelButton': e('createModelButton'),
    'learnMore': e('altTextSettingsLearnMore'),
    'showAltTextDialogButton': e('showAltTextDialogButton'),
    'altTextSettingsCloseButton': e('altTextSettingsCloseButton'),
    'closeButton': e('altTextSettingsCloseButton'),
  };
}

/// A configurable [ViewerMLManager] recording its calls.
class _TestMLManager implements ViewerMLManager {
  _TestMLManager({
    this.enableAltTextModelDownload = true,
    this.altTextLearnMoreUrl,
  });

  bool enableGuessAltText = true;

  @override
  bool enableAltTextModelDownload;

  @override
  String? altTextLearnMoreUrl;

  @override
  bool hasProgress = false;

  /// The response of [guess]; by default, upstream's fake answer.
  Future<Map<String, Object?>?> Function() response =
      () async => {'output': 'Fake alt text.'};

  final List<String> calls = [];

  int guesses = 0;

  @override
  bool get isAvailable => true;

  @override
  void setEventBus(EventBus eventBus, [web.AbortSignal? abortSignal]) {}

  @override
  bool isReady(String name) => enableAltTextModelDownload;

  @override
  Future<bool> isEnabledFor(String name) async => enableGuessAltText;

  @override
  Future<void> loadModel(String name) async {
    calls.add('loadModel');
  }

  @override
  Future<Object?> downloadModel(String name) async {
    calls.add('downloadModel');
    enableAltTextModelDownload = true;
    return true;
  }

  @override
  Future<Object?> deleteModel(String name) async {
    calls.add('deleteModel');
    enableAltTextModelDownload = false;
    return null;
  }

  @override
  void toggleService(String name, bool enabled) {
    calls.add('toggleService($enabled)');
    enableGuessAltText = enabled;
  }

  @override
  Future<Map<String, Object?>?> guess(Map<String, Object?> data) {
    guesses++;
    return response();
  }
}

class _Fixture {
  _Fixture({
    EditorMLManager? mlManager,
    bool enableNewAltTextWhenAddingImage = false,
  }) {
    host.innerHTML = _dialogsHtml.toJS;
    web.document.body!.append(host);
    container.tabIndex = 0;
    container.append(viewer);
    web.document.body!.append(container);
    eventBus.on('reporttelemetry', (data) {
      final details = (data! as Map)['details']! as Map;
      telemetry.add(Map<Object?, Object?>.of(details['data']! as Map));
    });
    eventBus.on('setpreference', (data) {
      final map = data! as Map;
      preferences.add((map['name']! as String, map['value']));
    });
    elements = NewAltTextDialogElements.fromMap(_newAltTextGroup(host))!;
    manager = NewAltTextManager(elements, overlayManager, eventBus);
    dialog.addEventListener(
      'close',
      ((web.Event _) {
        _closeCount++;
      }).toJS,
    );
    uiManager = AnnotationEditorUIManager(
      container: container,
      viewer: viewer,
      eventBus: eventBus,
      pdfDocument: FakePdfDocument(),
      altTextManager: manager,
      enableUpdatedAddImage: true,
      enableNewAltTextWhenAddingImage: enableNewAltTextWhenAddingImage,
      mlManager: mlManager,
    );
    uiManager.viewParameters.realScale = 1;
    final div = web.document.createElement('div') as web.HTMLDivElement
      ..className = 'annotationEditorLayer';
    div.style
      ..position = 'relative'
      ..width = '612px'
      ..height = '792px';
    viewer.append(div);
    layer = AnnotationEditorLayer(
      uiManager: uiManager,
      pageIndex: 0,
      div: div,
      viewport: PageViewport(
        viewBox: const [0, 0, 612, 792],
        scale: 1,
        rotation: 0,
        dontFlip: true,
      ),
    );
  }

  final web.HTMLDivElement host =
      web.document.createElement('div') as web.HTMLDivElement;
  final web.HTMLDivElement container =
      web.document.createElement('div') as web.HTMLDivElement;
  final web.HTMLDivElement viewer =
      web.document.createElement('div') as web.HTMLDivElement;
  final EventBus eventBus = EventBus();
  final OverlayManager overlayManager = OverlayManager();
  final List<Map<Object?, Object?>> telemetry = [];
  final List<(String, Object?)> preferences = [];
  late final NewAltTextDialogElements elements;
  late final NewAltTextManager manager;
  late final AnnotationEditorUIManager uiManager;
  late final AnnotationEditorLayer layer;

  int _closeCount = 0;

  int _seenCloses = 0;

  web.HTMLDialogElement get dialog => elements.dialog;

  web.HTMLTextAreaElement get textarea => elements.textarea;

  String? get titleId => elements.title.getAttribute('data-l10n-id');

  bool get disclaimerHidden =>
      (elements.disclaimer.hidden as JSBoolean?)?.toDart ?? false;

  bool get isLoading =>
      elements.descriptionContainer.classList.contains('loading');

  Future<StampEditor> addStamp() async {
    await uiManager.updateMode(AnnotationEditorType.stamp);
    final editor = layer.createAndAddNewEditor(
      offsetX: 100,
      offsetY: 100,
      isCentered: false,
      data: {'bitmapUrl': _makePngUrl()},
    )! as StampEditor;
    await editor.bitmapPromise;
    return editor;
  }

  /// Opens the dialog for a new stamp (not the first time).
  Future<StampEditor> openForNewStamp() async {
    final editor = await addStamp();
    await manager.editAltText(uiManager, editor, false);
    expect(dialog.open, isTrue);
    return editor;
  }

  /// Waits for the next `close` event of the dialog (handled by the manager,
  /// whose listener has been registered first).
  Future<void> waitForClosed() async {
    await _waitFor(() => _closeCount > _seenCloses);
    _seenCloses = _closeCount;
    expect(dialog.open, isFalse);
  }

  void type(String text) {
    textarea.value = text;
    textarea.dispatchEvent(web.Event('input'));
  }

  Iterable<Map<Object?, Object?>> telemetryFor(String action) =>
      telemetry.where((data) => data['action'] == action);

  void dispose() {
    if (dialog.open) {
      dialog.close();
    }
    uiManager.destroy();
    host.remove();
    container.remove();
  }
}

void main() {
  setUpAll(registerDefaultEditorTypes);

  group('NewAltTextManager', () {
    late _Fixture fixture;

    tearDown(() {
      fixture.dispose();
    });

    test('fromMap requires the dialog elements', () {
      fixture = _Fixture();
      final group = _newAltTextGroup(fixture.host);
      expect(NewAltTextDialogElements.fromMap(group), isNotNull);
      for (final key in group.keys) {
        final incomplete = Map<String, web.Element?>.of(group)..[key] = null;
        final optional = key == 'createAutomatically' || key == 'error';
        expect(
          NewAltTextDialogElements.fromMap(incomplete),
          optional ? isNotNull : isNull,
          reason: key,
        );
      }
    });

    test('without ML, only the description is shown', () async {
      fixture = _Fixture();
      final editor = await fixture.openForNewStamp();

      expect(fixture.dialog.classList.contains('noAi'), isTrue);
      expect(fixture.overlayManager.active, fixture.dialog);
      expect(
        fixture.elements.downloadModel.classList.contains('hidden'),
        isTrue,
      );
      expect(fixture.textarea.value, '');
      expect(fixture.disclaimerHidden, isTrue);
      expect(
        fixture.titleId,
        'pdfjs-editor-new-alt-text-dialog-add-label',
      );
      // Not the first time: "Cancel" instead of "Not now".
      expect(
        fixture.elements.cancelButton.classList.contains('hidden'),
        isFalse,
      );
      expect(
        fixture.elements.notNowButton.classList.contains('hidden'),
        isTrue,
      );

      // The image preview.
      final canvas = fixture.elements.imagePreview.firstElementChild;
      expect(canvas, isNotNull);
      expect(canvas!.getAttribute('role'), 'presentation');
      final style = (canvas as web.HTMLElement).style;
      expect(style.width, '40px');
      expect(style.height, '20px');

      // Edit the description: the title changes.
      fixture.type('Hello World');
      expect(
        fixture.titleId,
        'pdfjs-editor-new-alt-text-dialog-edit-label',
      );
      fixture.type('');
      expect(
        fixture.titleId,
        'pdfjs-editor-new-alt-text-dialog-add-label',
      );
      fixture.type('Hello World');

      fixture.elements.saveButton.click();
      await fixture.waitForClosed();
      expect(editor.altTextData?.altText, 'Hello World');
      expect(editor.altTextData?.decorative, isFalse);
      expect(fixture.elements.imagePreview.firstElementChild, isNull);
      expect(editor.isSelected, isTrue);
      expect(
        fixture.telemetryFor('pdfjs.image.alt_text.save').single['data'],
        {'alt_text_type': 'present', 'flow': 'alt_text_edit'},
      );
      expect(
        fixture.telemetryFor('pdfjs.image.image_added').last['data'],
        {'alt_text_modal': true, 'alt_text_type': 'present'},
      );
      expect(fixture.telemetryFor('pdfjs.image.alt_text.user_edit'), isEmpty);

      // Reopen: the description is there.
      await fixture.manager.editAltText(fixture.uiManager, editor, false);
      expect(fixture.textarea.value, 'Hello World');
      expect(
        fixture.titleId,
        'pdfjs-editor-new-alt-text-dialog-edit-label',
      );
      fixture.type('Changed');
      fixture.elements.cancelButton.click();
      await fixture.waitForClosed();
      expect(editor.altTextData?.altText, 'Hello World');
    });

    test('a disabled ML manager is handled as no ML', () async {
      fixture = _Fixture(
        mlManager: const DisabledMLManager(),
        enableNewAltTextWhenAddingImage: true,
      );
      // The dialog is opened when the image is added.
      final editor = await fixture.addStamp();
      await _waitFor(() => fixture.dialog.open);

      expect(fixture.dialog.classList.contains('noAi'), isTrue);
      expect(fixture.isLoading, isFalse);
      expect(fixture.disclaimerHidden, isTrue);
      expect(fixture.elements.imagePreview.firstElementChild, isNotNull);
      // First time: "Not now" instead of "Cancel".
      expect(
        fixture.elements.notNowButton.classList.contains('hidden'),
        isFalse,
      );
      expect(
        fixture.elements.cancelButton.classList.contains('hidden'),
        isTrue,
      );

      fixture.elements.notNowButton.click();
      await fixture.waitForClosed();
      expect(editor.altTextData?.altText, isNull);
      expect(editor.isSelected, isTrue);
      expect(
        fixture.telemetryFor('pdfjs.image.alt_text.dismiss').single['data'],
        {'alt_text_type': 'empty', 'flow': 'image_add'},
      );
      expect(
        fixture.telemetryFor('pdfjs.image.image_added').last['data'],
        {'alt_text_modal': true, 'alt_text_type': 'skipped'},
      );
    });

    test('the context menu is only allowed in the textarea', () {
      fixture = _Fixture();
      web.MouseEvent contextMenu() => web.MouseEvent(
            'contextmenu',
            web.MouseEventInit(bubbles: true, cancelable: true),
          );
      expect(
        fixture.elements.saveButton.dispatchEvent(contextMenu()),
        isFalse,
      );
      expect(fixture.textarea.dispatchEvent(contextMenu()), isTrue);
    });

    test('the alt text is guessed when the image is added', () async {
      final mlManager = _TestMLManager();
      final response = Completer<Map<String, Object?>?>();
      mlManager.response = () => response.future;
      fixture = _Fixture(
        mlManager: mlManager,
        enableNewAltTextWhenAddingImage: true,
      );

      await fixture.addStamp();
      await _waitFor(() => fixture.dialog.open);
      await _waitFor(() => fixture.isLoading);

      // The spinner and the disclaimer are visible.
      expect(fixture.dialog.classList.contains('noAi'), isFalse);
      expect(fixture.dialog.classList.contains('aiDisabled'), isFalse);
      expect(
        fixture.elements.createAutomaticallyButton.getAttribute('aria-pressed'),
        'true',
      );
      expect(fixture.disclaimerHidden, isFalse);
      expect(
        fixture.titleId,
        'pdfjs-editor-new-alt-text-dialog-edit-label',
      );

      response.complete({'output': 'Fake alt text.'});
      await _waitFor(() => fixture.textarea.value == 'Fake alt text.');
      expect(fixture.isLoading, isFalse);
      expect(fixture.disclaimerHidden, isFalse);
      expect(
        fixture.titleId,
        'pdfjs-editor-new-alt-text-dialog-edit-label',
      );

      // Clear the input: the title is "Add..." and there's no disclaimer.
      fixture.type('');
      expect(
        fixture.titleId,
        'pdfjs-editor-new-alt-text-dialog-add-label',
      );
      expect(fixture.disclaimerHidden, isTrue);

      // Save the empty text.
      fixture.elements.saveButton.click();
      await fixture.waitForClosed();
      expect(
        fixture.telemetryFor('pdfjs.image.alt_text.user_edit').single['data'],
        {'total_words': 3, 'words_removed': 3, 'words_added': 0},
      );
      expect(
        fixture.telemetryFor('pdfjs.image.alt_text.save').single['data'],
        {'alt_text_type': 'empty', 'flow': 'image_add'},
      );
    });

    test('the guessed alt text is reused and the edit is reported', () async {
      final mlManager = _TestMLManager();
      fixture = _Fixture(mlManager: mlManager);
      // Without the dialog, the alt text is guessed when the image is added.
      final editor = await fixture.addStamp();
      await _waitFor(() => editor.guessedAltText == 'Fake alt text.');
      final guesses = mlManager.guesses;

      await fixture.manager.editAltText(fixture.uiManager, editor, false);
      expect(fixture.textarea.value, 'Fake alt text.');
      expect(mlManager.guesses, guesses);
      expect(fixture.disclaimerHidden, isFalse);

      fixture.type('Fake text alt foo.');
      expect(fixture.disclaimerHidden, isTrue);
      fixture.elements.saveButton.click();
      await fixture.waitForClosed();
      expect(editor.altTextData?.altText, 'Fake text alt foo.');
      expect(
        fixture.telemetryFor('pdfjs.image.alt_text.user_edit').single['data'],
        {'total_words': 3, 'words_removed': 0, 'words_added': 1},
      );
    });

    test('focusing the textarea stops the guessing', () async {
      final mlManager = _TestMLManager();
      final response = Completer<Map<String, Object?>?>();
      mlManager.response = () => response.future;
      fixture = _Fixture(
        mlManager: mlManager,
        enableNewAltTextWhenAddingImage: true,
      );
      await fixture.addStamp();
      await _waitFor(() => fixture.dialog.open && fixture.isLoading);

      fixture.textarea.dispatchEvent(web.Event('focus'));
      expect(fixture.isLoading, isFalse);
      expect(
        fixture.titleId,
        'pdfjs-editor-new-alt-text-dialog-add-label',
      );
      expect(fixture.disclaimerHidden, isTrue);

      // The late answer isn't put in the textarea.
      response.complete({'output': 'Fake alt text.'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fixture.textarea.value, '');

      fixture.elements.notNowButton.click();
      await fixture.waitForClosed();
    });

    test('an ML failure shows the error bar', () async {
      final mlManager = _TestMLManager();
      mlManager.response = () async => {'error': true};
      fixture = _Fixture(
        mlManager: mlManager,
        enableNewAltTextWhenAddingImage: true,
      );
      await fixture.addStamp();
      await _waitFor(() => fixture.dialog.classList.contains('error'));
      expect(fixture.isLoading, isFalse);

      fixture.elements.errorCloseButton.click();
      expect(fixture.dialog.classList.contains('error'), isFalse);
    });

    test('the "create automatically" toggle (de)activates the AI', () async {
      final mlManager = _TestMLManager();
      fixture = _Fixture(mlManager: mlManager);
      final editor = await fixture.addStamp();
      await _waitFor(() => editor.guessedAltText != null);
      await fixture.manager.editAltText(fixture.uiManager, editor, false);
      fixture.type('');
      final button = fixture.elements.createAutomaticallyButton;

      // Uncheck: the model is deleted.
      button.click();
      await _waitFor(() => mlManager.calls.contains('toggleService(false)'));
      await _waitFor(() => fixture.dialog.classList.contains('aiDisabled'));
      expect(mlManager.calls, ['deleteModel', 'toggleService(false)']);
      expect(button.getAttribute('aria-pressed'), 'false');
      expect(button.disabled, isFalse);
      expect(fixture.preferences, [
        ('enableGuessAltText', false),
        ('enableAltTextModelDownload', false),
      ]);
      expect(
        fixture
            .telemetryFor('pdfjs.image.alt_text.ai_generation_check')
            .single['data'],
        {'status': false},
      );

      // Check: the model is downloaded (with the progress bar).
      mlManager.calls.clear();
      fixture.preferences.clear();
      button.click();
      await _waitFor(() => mlManager.calls.contains('toggleService(true)'));
      await _waitFor(
        () => !fixture.dialog.classList.contains('aiDisabled'),
      );
      expect(mlManager.calls, ['downloadModel', 'toggleService(true)']);
      expect(button.getAttribute('aria-pressed'), 'true');
      expect(
        fixture.elements.downloadModel.classList.contains('hidden'),
        isFalse,
      );
      expect(fixture.preferences, [
        ('enableGuessAltText', true),
        ('enableAltTextModelDownload', true),
      ]);
    });

    test('the model download progress is displayed', () async {
      final mlManager = _TestMLManager(enableAltTextModelDownload: false)
        ..hasProgress = true;
      fixture = _Fixture(mlManager: mlManager);
      final editor = await fixture.addStamp();
      await fixture.manager.editAltText(fixture.uiManager, editor, false);
      final description = fixture.elements.downloadModelDescription;
      expect(
        fixture.elements.downloadModel.classList.contains('hidden'),
        isFalse,
      );

      fixture.eventBus.dispatch('loadaiengineprogress', {
        'source': mlManager,
        'detail': {'total': 1e8, 'totalLoaded': 5e7, 'finished': false},
      });
      expect(description.ariaValueMax, '100');
      expect(description.ariaValueNow, '50');
      expect(
        jsonDecode(description.getAttribute('data-l10n-args')!),
        {'totalSize': 100, 'downloadedSize': 50},
      );

      // totalLoaded can be greater than total (compressed download).
      fixture.eventBus.dispatch('loadaiengineprogress', {
        'source': mlManager,
        'detail': {'total': 1e8, 'totalLoaded': 1.5e8, 'finished': true},
      });
      expect(description.ariaValueNow, '99');
      expect(
        fixture.elements.downloadModel.classList.contains('hidden'),
        isTrue,
      );
      expect(mlManager.calls, contains('toggleService(true)'));

      // The listener has been removed.
      fixture.eventBus.dispatch('loadaiengineprogress', {
        'source': mlManager,
        'detail': {'total': 2e8, 'totalLoaded': 1e8, 'finished': false},
      });
      expect(description.ariaValueMax, '100');
    });

    test('the "enableguessalttext" event toggles the AI', () async {
      fixture = _Fixture(mlManager: _TestMLManager());
      final editor = await fixture.addStamp();
      await _waitFor(() => editor.guessedAltText != null);
      await fixture.manager.editAltText(fixture.uiManager, editor, false);

      fixture.eventBus.dispatch('enableguessalttext', {'value': false});
      expect(fixture.dialog.classList.contains('aiDisabled'), isTrue);
      expect(
        fixture.elements.createAutomaticallyButton.getAttribute('aria-pressed'),
        'false',
      );
      fixture.eventBus.dispatch('enableguessalttext', {'value': true});
      expect(fixture.dialog.classList.contains('aiDisabled'), isFalse);
    });

    test('destroy closes the dialog', () async {
      fixture = _Fixture();
      final editor = await fixture.openForNewStamp();
      fixture.manager.destroy();
      await fixture.waitForClosed();
      expect(fixture.overlayManager.active, isNull);
      expect(fixture.elements.imagePreview.firstElementChild, isNull);
      expect(editor.isAttachedToDOM, isTrue);
    });
  });

  group('ImageAltTextSettings', () {
    late _Fixture fixture;
    late _TestMLManager mlManager;
    late ImageAltTextSettingsElements elements;
    late ImageAltTextSettings settings;

    setUp(() {
      fixture = _Fixture();
      mlManager = _TestMLManager(
        altTextLearnMoreUrl: 'https://example.com/alt-text',
      );
      elements = ImageAltTextSettingsElements.fromMap(
        _settingsGroup(fixture.host),
      )!;
      settings = ImageAltTextSettings(
        elements,
        fixture.overlayManager,
        fixture.eventBus,
        mlManager,
      );
    });

    tearDown(() {
      if (elements.dialog.open) {
        elements.dialog.close();
      }
      fixture.dispose();
    });

    test('fromMap requires the dialog elements', () {
      final group = _settingsGroup(fixture.host);
      for (final key in [
        'dialog',
        'createModelButton',
        'learnMore',
        'showAltTextDialogButton',
        'closeButton',
      ]) {
        final incomplete = Map<String, web.Element?>.of(group)..[key] = null;
        expect(
          ImageAltTextSettingsElements.fromMap(incomplete),
          isNull,
          reason: key,
        );
      }
    });

    test('opens with the current preferences', () async {
      expect(elements.learnMore.href, 'https://example.com/alt-text');

      mlManager.enableAltTextModelDownload = false;
      await settings.open(
        enableGuessAltText: true,
        enableNewAltTextWhenAddingImage: false,
      );
      expect(elements.dialog.open, isTrue);
      expect(elements.createModelButton.getAttribute('aria-pressed'), 'false');
      expect(
        elements.showAltTextDialogButton.getAttribute('aria-pressed'),
        'false',
      );
      expect(
        fixture.telemetryFor('pdfjs.image.alt_text.settings_displayed'),
        hasLength(1),
      );

      elements.closeButton.click();
      await _waitFor(() => !elements.dialog.open);
      expect(fixture.overlayManager.active, isNull);

      mlManager.enableAltTextModelDownload = true;
      await settings.open(
        enableGuessAltText: true,
        enableNewAltTextWhenAddingImage: true,
      );
      expect(elements.createModelButton.getAttribute('aria-pressed'), 'true');
      expect(
        elements.showAltTextDialogButton.getAttribute('aria-pressed'),
        'true',
      );
    });

    test('the model toggle deletes and downloads the model', () async {
      await settings.open(
        enableGuessAltText: true,
        enableNewAltTextWhenAddingImage: true,
      );
      final button = elements.createModelButton;

      button.click();
      await _waitFor(() => mlManager.calls.contains('toggleService(false)'));
      expect(button.getAttribute('aria-pressed'), 'false');
      expect(mlManager.calls, ['deleteModel', 'toggleService(false)']);
      expect(fixture.preferences, [
        ('enableGuessAltText', false),
        ('enableGuessAltText', false),
        ('enableAltTextModelDownload', false),
      ]);
      await _waitFor(
        () => fixture
            .telemetryFor('pdfjs.image.alt_text.settings_ai_generation_check')
            .isNotEmpty,
      );
      expect(
        fixture
            .telemetryFor('pdfjs.image.alt_text.settings_ai_generation_check')
            .single,
        {
          'type': 'stamp',
          'action': 'pdfjs.image.alt_text.settings_ai_generation_check',
          'data': {'status': false},
        },
      );

      mlManager.calls.clear();
      fixture.preferences.clear();
      button.click();
      await _waitFor(() => mlManager.calls.length == 3);
      expect(button.getAttribute('aria-pressed'), 'true');
      expect(mlManager.calls, [
        'downloadModel',
        'toggleService(true)',
        'toggleService(true)',
      ]);
      expect(fixture.preferences, [
        ('enableGuessAltText', true),
        ('enableGuessAltText', true),
        ('enableAltTextModelDownload', true),
      ]);
    });

    test('the dialog toggle sets the preference', () async {
      await settings.open(
        enableGuessAltText: true,
        enableNewAltTextWhenAddingImage: true,
      );
      elements.showAltTextDialogButton.click();
      expect(
        elements.showAltTextDialogButton.getAttribute('aria-pressed'),
        'false',
      );
      expect(fixture.preferences, [
        ('enableNewAltTextWhenAddingImage', false),
      ]);
      expect(
        fixture
            .telemetryFor('pdfjs.image.alt_text.settings_edit_alt_text_check')
            .single['data'],
        {'status': false},
      );
    });

    test('a model deletion from elsewhere unchecks the toggle', () async {
      await settings.open(
        enableGuessAltText: true,
        enableNewAltTextWhenAddingImage: true,
      );
      expect(elements.createModelButton.getAttribute('aria-pressed'), 'true');
      fixture.eventBus.dispatch('enablealttextmodeldownload', {
        'value': false,
      });
      await _waitFor(
        () =>
            elements.createModelButton.getAttribute('aria-pressed') == 'false',
      );
      // Not from the UI: nothing is deleted.
      expect(mlManager.calls, isEmpty);
    });

    test('the context menu is disabled', () {
      final event = web.MouseEvent(
        'contextmenu',
        web.MouseEventInit(bubbles: true, cancelable: true),
      );
      expect(elements.createModelButton.dispatchEvent(event), isFalse);
    });
  });
}
