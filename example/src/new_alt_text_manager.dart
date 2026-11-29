// Copyright 2024 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `web/new_alt_text_manager.js`: the new alt-text dialog (with the
/// optional ML-guessed description) and the image alt-text settings dialog.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_pdfjs/pdfjs_web.dart'
    show
        AltTextData,
        AnnotationEditor,
        AnnotationEditorUIManager,
        EditorAltTextManager,
        StampEditor,
        StampImageData,
        noContextMenu;
import 'package:web/web.dart' as web;

import 'event_utils.dart';
import 'ml_manager.dart';
import 'overlay_manager.dart';

/// The elements of the `#newAltTextDialog` dialog
/// (`appConfig.newAltTextDialog`).
class NewAltTextDialogElements {
  const NewAltTextDialogElements({
    required this.descriptionContainer,
    required this.dialog,
    required this.imagePreview,
    required this.cancelButton,
    required this.disclaimer,
    required this.notNowButton,
    required this.saveButton,
    required this.textarea,
    required this.learnMore,
    required this.errorCloseButton,
    required this.createAutomaticallyButton,
    required this.downloadModel,
    required this.downloadModelDescription,
    required this.title,
  });

  /// Builds the elements from a configuration group (see
  /// `getViewerConfiguration`), or returns `null` when one of the required
  /// elements is missing.
  static NewAltTextDialogElements? fromMap(Map<String, web.Element?> map) {
    final descriptionContainer = map['descriptionContainer'];
    final dialog = map['dialog'];
    final imagePreview = map['imagePreview'];
    final cancelButton = map['cancelButton'];
    final disclaimer = map['disclaimer'];
    final notNowButton = map['notNowButton'];
    final saveButton = map['saveButton'];
    final textarea = map['textarea'];
    final learnMore = map['learnMore'];
    final errorCloseButton = map['errorCloseButton'];
    final createAutomaticallyButton = map['createAutomaticallyButton'];
    final downloadModel = map['downloadModel'];
    final downloadModelDescription = map['downloadModelDescription'];
    final title = map['title'];
    if (descriptionContainer == null ||
        dialog == null ||
        imagePreview == null ||
        cancelButton == null ||
        disclaimer == null ||
        notNowButton == null ||
        saveButton == null ||
        textarea == null ||
        learnMore == null ||
        errorCloseButton == null ||
        createAutomaticallyButton == null ||
        downloadModel == null ||
        downloadModelDescription == null ||
        title == null) {
      return null;
    }
    return NewAltTextDialogElements(
      descriptionContainer: descriptionContainer as web.HTMLElement,
      dialog: dialog as web.HTMLDialogElement,
      imagePreview: imagePreview as web.HTMLElement,
      cancelButton: cancelButton as web.HTMLButtonElement,
      disclaimer: disclaimer as web.HTMLElement,
      notNowButton: notNowButton as web.HTMLButtonElement,
      saveButton: saveButton as web.HTMLButtonElement,
      textarea: textarea as web.HTMLTextAreaElement,
      learnMore: learnMore as web.HTMLAnchorElement,
      errorCloseButton: errorCloseButton as web.HTMLButtonElement,
      createAutomaticallyButton:
          createAutomaticallyButton as web.HTMLButtonElement,
      downloadModel: downloadModel as web.HTMLElement,
      downloadModelDescription: downloadModelDescription as web.HTMLElement,
      title: title as web.HTMLElement,
    );
  }

  final web.HTMLElement descriptionContainer;
  final web.HTMLDialogElement dialog;
  final web.HTMLElement imagePreview;
  final web.HTMLButtonElement cancelButton;
  final web.HTMLElement disclaimer;
  final web.HTMLButtonElement notNowButton;
  final web.HTMLButtonElement saveButton;
  final web.HTMLTextAreaElement textarea;
  final web.HTMLAnchorElement learnMore;
  final web.HTMLButtonElement errorCloseButton;
  final web.HTMLButtonElement createAutomaticallyButton;
  final web.HTMLElement downloadModel;
  final web.HTMLElement downloadModelDescription;
  final web.HTMLElement title;
}

class NewAltTextManager implements EditorAltTextManager {
  late final JSFunction _boundCancel = ((web.Event _) => _cancel()).toJS;

  final web.HTMLButtonElement _createAutomaticallyButton;

  AnnotationEditor? _currentEditor;

  final web.HTMLButtonElement _cancelButton;

  final web.HTMLElement _descriptionContainer;

  final web.HTMLDialogElement _dialog;

  final web.HTMLElement _disclaimer;

  final web.HTMLElement _downloadModel;

  final web.HTMLElement _downloadModelDescription;

  final EventBus _eventBus;

  bool _firstTime = false;

  String? _guessedAltText;

  bool? _hasAI;

  bool? _isEditing;

  final web.HTMLElement _imagePreview;

  StampImageData? _imageData;

  bool _isAILoading = false;

  bool _wasAILoading = false;

  final web.HTMLAnchorElement _learnMore;

  final web.HTMLButtonElement _notNowButton;

  final OverlayManager _overlayManager;

  final web.HTMLTextAreaElement _textarea;

  final web.HTMLElement _title;

  AnnotationEditorUIManager? _uiManager;

  String? _previousAltText;

  NewAltTextManager(
    NewAltTextDialogElements elements,
    OverlayManager overlayManager,
    EventBus eventBus,
  )   : _cancelButton = elements.cancelButton,
        _createAutomaticallyButton = elements.createAutomaticallyButton,
        _descriptionContainer = elements.descriptionContainer,
        _dialog = elements.dialog,
        _disclaimer = elements.disclaimer,
        _notNowButton = elements.notNowButton,
        _imagePreview = elements.imagePreview,
        _textarea = elements.textarea,
        _learnMore = elements.learnMore,
        _title = elements.title,
        _downloadModel = elements.downloadModel,
        _downloadModelDescription = elements.downloadModelDescription,
        _overlayManager = overlayManager,
        _eventBus = eventBus {
    final saveButton = elements.saveButton;
    final textarea = _textarea;

    _dialog.addEventListener('close', ((web.Event _) => _close()).toJS);
    _dialog.addEventListener(
      'contextmenu',
      ((web.Event event) {
        if (event.target != _textarea) {
          event.preventDefault();
        }
      }).toJS,
    );
    _cancelButton.addEventListener('click', _boundCancel);
    _notNowButton.addEventListener('click', _boundCancel);
    saveButton.addEventListener('click', ((web.Event _) => _save()).toJS);
    elements.errorCloseButton.addEventListener(
      'click',
      ((web.Event _) {
        _toggleError(false);
      }).toJS,
    );
    _createAutomaticallyButton.addEventListener(
      'click',
      ((web.Event _) {
        unawaited(_onCreateAutomaticallyClick());
      }).toJS,
    );
    textarea.addEventListener(
      'focus',
      ((web.Event _) {
        _wasAILoading = _isAILoading;
        _toggleLoading(false);
        _toggleTitleAndDisclaimer();
      }).toJS,
    );
    textarea.addEventListener(
      'blur',
      ((web.Event _) {
        if (textarea.value.isEmpty) {
          _toggleLoading(_wasAILoading);
        }
        _toggleTitleAndDisclaimer();
      }).toJS,
    );
    textarea.addEventListener(
      'input',
      ((web.Event _) {
        _toggleTitleAndDisclaimer();
      }).toJS,
    );
    textarea.addEventListener(
      'keydown',
      ((web.KeyboardEvent e) {
        if ((e.ctrlKey || e.metaKey) &&
            e.key == 'Enter' &&
            !saveButton.disabled) {
          _save();
        }
      }).toJS,
    );

    eventBus.internalOn('enableguessalttext', (data) {
      final value = data is Map ? data['value'] == true : false;
      unawaited(_toggleGuessAltText(value, /* isInitial = */ false));
    });

    unawaited(_overlayManager.register(_dialog));

    _learnMore.addEventListener(
      'click',
      ((web.Event _) {
        _currentEditor?.reportTelemetry({
          'action': 'pdfjs.image.alt_text.info',
          'data': {'topic': 'alt_text'},
        });
      }).toJS,
    );
  }

  Future<void> _onCreateAutomaticallyClick() async {
    final checked =
        _createAutomaticallyButton.getAttribute('aria-pressed') != 'true';
    _currentEditor?.reportTelemetry({
      'action': 'pdfjs.image.alt_text.ai_generation_check',
      'data': {'status': checked},
    });

    final uiManager = _uiManager;
    final mlManager = viewerMLManagerOf(uiManager?.mlManager);
    if (uiManager != null && mlManager != null) {
      final isAltTextEnabled = await mlManager.isEnabledFor('altText');
      _createAutomaticallyButton.disabled = true;
      if (checked && !isAltTextEnabled) {
        _textarea.value = '';
        _setProgress();
        uiManager.setPreference('enableGuessAltText', true);
        await mlManager.downloadModel('altText');
        _setPref('enableAltTextModelDownload', true);
      } else if (!checked && isAltTextEnabled) {
        uiManager.setPreference('enableGuessAltText', false);
        await mlManager.deleteModel('altText');
        _setPref('enableAltTextModelDownload', false);
      }
      _createAutomaticallyButton.disabled = false;
      await mlManager.toggleService('altText', checked);
    }
    await _toggleGuessAltText(checked, /* isInitial = */ false);
  }

  void _setPref(String name, Object? value) {
    _eventBus.dispatch('setpreference', <String, Object?>{
      'source': this,
      'name': name,
      'value': value,
    });
  }

  void _toggleLoading(bool value) {
    if (_uiManager == null || _isAILoading == value) {
      return;
    }
    _isAILoading = value;
    _descriptionContainer.classList.toggle('loading', value);
  }

  void _toggleError(bool value) {
    if (_uiManager == null) {
      return;
    }
    _dialog.classList.toggle('error', value);
  }

  Future<void> _toggleGuessAltText(bool value, bool isInitial) async {
    final uiManager = _uiManager;
    if (uiManager == null) {
      return;
    }
    _dialog.classList.toggle('aiDisabled', !value);
    _createAutomaticallyButton.setAttribute('aria-pressed', '$value');

    if (value) {
      final altTextLearnMoreUrl =
          viewerMLManagerOf(uiManager.mlManager)?.altTextLearnMoreUrl;
      if (altTextLearnMoreUrl != null && altTextLearnMoreUrl.isNotEmpty) {
        _learnMore.href = altTextLearnMoreUrl;
      }
      unawaited(_mlGuessAltText(isInitial));
    } else {
      _toggleLoading(false);
      _isAILoading = false;
      _toggleTitleAndDisclaimer();
    }
  }

  void _toggleNotNow() {
    _notNowButton.classList.toggle('hidden', !_firstTime);
    _cancelButton.classList.toggle('hidden', _firstTime);
  }

  void _toggleAI(bool value) {
    if (_uiManager == null || _hasAI == value) {
      return;
    }
    _hasAI = value;
    _dialog.classList.toggle('noAi', !value);
    _toggleTitleAndDisclaimer();
  }

  void _toggleTitleAndDisclaimer() {
    // Disclaimer is visible when the AI is loading or the user didn't change
    // the guessed alt text.
    final guessedAltText = _guessedAltText;
    final visible = _isAILoading ||
        (guessedAltText != null &&
            guessedAltText.isNotEmpty &&
            guessedAltText == _textarea.value);
    _disclaimer.hidden = (!visible).toJS;

    // The title changes depending if the text area is empty or not.
    final isEditing = _isAILoading || _textarea.value.isNotEmpty;
    if (_isEditing == isEditing) {
      return;
    }
    _isEditing = isEditing;
    _title.setAttribute(
      'data-l10n-id',
      isEditing
          ? 'pdfjs-editor-new-alt-text-dialog-edit-label'
          : 'pdfjs-editor-new-alt-text-dialog-add-label',
    );
  }

  Future<void> _mlGuessAltText(bool isInitial) async {
    if (_isAILoading) {
      // We're still loading the previous guess.
      return;
    }

    if (_textarea.value.isNotEmpty) {
      // The user has already set an alt text.
      return;
    }

    if (isInitial && _previousAltText != null) {
      // The user has already set an alt text (empty or not).
      return;
    }

    final currentEditor = _currentEditor;
    if (currentEditor == null) {
      return;
    }
    final guessedAltText = _guessedAltText = currentEditor.guessedAltText;
    if (_previousAltText == null &&
        guessedAltText != null &&
        guessedAltText.isNotEmpty) {
      // We have a guessed alt text and the user didn't change it.
      _addAltText(guessedAltText);
      return;
    }

    _toggleLoading(true);
    _toggleTitleAndDisclaimer();

    var hasError = false;
    try {
      // When calling #mlGuessAltText we don't wait for it, so we must take care
      // that the alt text dialog can have been closed before the response is.

      if (currentEditor is! StampEditor) {
        // Upstream would fail calling `mlGuessAltText` on such an editor.
        throw StateError('The editor cannot guess an alt text.');
      }
      final altText = await currentEditor.mlGuessAltText(
        _imageData,
        /* updateAltTextData = */ false,
      );
      if (altText != null && altText.isNotEmpty) {
        _guessedAltText = altText;
        _wasAILoading = _isAILoading;
        if (_isAILoading) {
          _addAltText(altText);
        }
      }
    } catch (e) {
      web.console.error('$e'.toJS);
      hasError = true;
    }

    _toggleLoading(false);
    _toggleTitleAndDisclaimer();

    if (hasError && _uiManager != null) {
      _toggleError(true);
    }
  }

  void _addAltText(String altText) {
    if (_uiManager == null || _textarea.value.isNotEmpty) {
      return;
    }
    _textarea.value = altText;
    _toggleTitleAndDisclaimer();
  }

  void _setProgress() {
    // Show the download model progress.
    _downloadModel.classList.toggle('hidden', false);

    late final EventBusListener callback;
    callback = (Object? data) {
      final detail = data is Map ? data['detail'] : null;
      if (detail is! Map) {
        return;
      }
      final finished = detail['finished'] == true;
      final total = (detail['total'] as num?) ?? 0;
      var totalLoaded = (detail['totalLoaded'] as num?) ?? 0;
      const oneMegaBytes = 1e6;
      // totalLoaded can be greater than total if the download is compressed.
      // So we cheat to avoid any confusion.
      if (0.99 * total < totalLoaded) {
        totalLoaded = 0.99 * total;
      }

      // Update the progress.
      final totalSize = (total / oneMegaBytes).round();
      _downloadModelDescription.ariaValueMax = '$totalSize';
      final downloadedSize = (totalLoaded / oneMegaBytes).round();
      _downloadModelDescription.ariaValueNow = '$downloadedSize';
      _downloadModelDescription.setAttribute(
        'data-l10n-args',
        jsonEncode({'totalSize': totalSize, 'downloadedSize': downloadedSize}),
      );
      if (!finished) {
        return;
      }

      // We're done, remove the listener and hide the download model progress.
      _eventBus.internalOff('loadaiengineprogress', callback);
      _downloadModel.classList.toggle('hidden', true);

      _toggleAI(true);
      final mlManager = viewerMLManagerOf(_uiManager?.mlManager);
      if (_uiManager == null || mlManager == null) {
        return;
      }

      // The model has been downloaded, we can now enable the AI service.
      unawaited(Future.sync(() => mlManager.toggleService('altText', true)));
      unawaited(
        mlManager.isEnabledFor('altText').then(
              (enabled) => _toggleGuessAltText(
                enabled,
                /* isInitial = */ true,
              ),
            ),
      );
    };
    _eventBus.internalOn('loadaiengineprogress', callback);
  }

  @override
  Future<void> editAltText(
    AnnotationEditorUIManager uiManager,
    AnnotationEditor? editor, [
    bool firstTime = false,
  ]) async {
    if (_currentEditor != null || editor == null) {
      return;
    }

    if (firstTime && editor.hasAltTextData()) {
      editor.altTextFinish();
      return;
    }

    _firstTime = firstTime;
    final mlManager = viewerMLManagerOf(uiManager.mlManager);
    final hasAI = mlManager != null;
    _toggleTitleAndDisclaimer();

    if (mlManager != null && !mlManager.isReady('altText')) {
      if (mlManager.hasProgress) {
        _setProgress();
      } else {
        _createAutomaticallyButton.setAttribute('aria-pressed', 'false');
      }
    } else {
      _downloadModel.classList.toggle('hidden', true);
    }

    final isAltTextEnabledPromise = mlManager?.isEnabledFor('altText');

    _currentEditor = editor;
    _uiManager = uiManager;
    uiManager.removeEditListeners();

    _previousAltText = editor.altTextData?.altText;
    _textarea.value = _previousAltText ?? '';

    // TODO: get this value from Firefox
    //   (https://bugzilla.mozilla.org/show_bug.cgi?id=1908184)
    const aiMaxImageDimension = 224;
    const maxPreviewDimension = 180;

    // The max dimension of the preview in the dialog is 180px, so we keep 224px
    // and rescale it thanks to css.

    // Only the stamp editors have an image to describe: the preview is
    // skipped for the other editors.
    web.HTMLCanvasElement? canvas;
    var width = 0, height = 0;
    if (mlManager != null) {
      if (editor is StampEditor) {
        final copy = editor.copyCanvas(
          aiMaxImageDimension,
          maxPreviewDimension,
          /* createImageData = */ true,
        );
        canvas = copy.canvas;
        width = copy.width;
        height = copy.height;
        _imageData = copy.imageData;
      }
      if (hasAI) {
        unawaited(
          _toggleGuessAltText(
            await isAltTextEnabledPromise!,
            /* isInitial = */ true,
          ),
        );
      }
    } else if (editor is StampEditor) {
      final copy = editor.copyCanvas(
        aiMaxImageDimension,
        maxPreviewDimension,
        /* createImageData = */ false,
      );
      canvas = copy.canvas;
      width = copy.width;
      height = copy.height;
    }

    if (canvas != null) {
      canvas.setAttribute('role', 'presentation');
      final style = canvas.style;
      style.width = '${width}px';
      style.height = '${height}px';
      _imagePreview.append(canvas);
    }

    _toggleNotNow();
    _toggleAI(hasAI);
    _toggleError(false);

    try {
      await _overlayManager.open(_dialog);
    } catch (ex) {
      _close();
      rethrow;
    }
  }

  void _cancel() {
    final currentEditor = _currentEditor;
    if (currentEditor == null) {
      return;
    }
    currentEditor.altTextData = const AltTextData(cancel: true);
    final altText = _textarea.value.trim();
    currentEditor.reportTelemetry({
      'action': 'pdfjs.image.alt_text.dismiss',
      'data': {
        'alt_text_type': altText.isNotEmpty ? 'present' : 'empty',
        'flow': _firstTime ? 'image_add' : 'alt_text_edit',
      },
    });
    currentEditor.reportTelemetry({
      'action': 'pdfjs.image.image_added',
      'data': {'alt_text_modal': true, 'alt_text_type': 'skipped'},
    });
    _finish();
  }

  void _finish() {
    unawaited(_overlayManager.closeIfActive(_dialog));
  }

  void _close() {
    final canvas = _imagePreview.firstElementChild;
    if (canvas != null) {
      canvas.remove();
      if (canvas.isA<web.HTMLCanvasElement>()) {
        final htmlCanvas = canvas as web.HTMLCanvasElement;
        htmlCanvas.width = htmlCanvas.height = 0;
      }
    }
    _imageData = null;

    _toggleLoading(false);

    _uiManager?.addEditListeners();
    final currentEditor = _currentEditor;
    if (currentEditor != null) {
      currentEditor.altTextFinish();
      _uiManager?.setSelected(currentEditor);
    }
    _currentEditor = null;
    _uiManager = null;
  }

  static final RegExp _wordSeparators =
      RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  Set<String> _extractWords(String text) => text
      .toLowerCase()
      .split(_wordSeparators)
      .where((x) => x.isNotEmpty)
      .toSet();

  void _save() {
    final currentEditor = _currentEditor;
    if (currentEditor == null) {
      return;
    }
    final altText = _textarea.value.trim();
    currentEditor.altTextData = AltTextData(
      altText: altText,
      decorative: false,
    );
    // Upstream also runs `editor.altTextData.guessedAltText = guessedAltText`,
    // which only sets a property on the temporary object returned by the
    // getter (a no-op), so it isn't ported.

    final guessedAltText = _guessedAltText;
    if (guessedAltText != null &&
        guessedAltText.isNotEmpty &&
        guessedAltText != altText) {
      final guessedWords = _extractWords(guessedAltText);
      final words = _extractWords(altText);
      currentEditor.reportTelemetry({
        'action': 'pdfjs.image.alt_text.user_edit',
        'data': {
          'total_words': guessedWords.length,
          'words_removed': guessedWords.difference(words).length,
          'words_added': words.difference(guessedWords).length,
        },
      });
    }
    currentEditor.reportTelemetry({
      'action': 'pdfjs.image.image_added',
      'data': {
        'alt_text_modal': true,
        'alt_text_type': altText.isNotEmpty ? 'present' : 'empty',
      },
    });

    currentEditor.reportTelemetry({
      'action': 'pdfjs.image.alt_text.save',
      'data': {
        'alt_text_type': altText.isNotEmpty ? 'present' : 'empty',
        'flow': _firstTime ? 'image_add' : 'alt_text_edit',
      },
    });

    _finish();
  }

  @override
  void destroy() {
    _uiManager = null; // Avoid re-adding the edit listeners.
    _finish();
  }
}

/// The elements of the `#altTextSettingsDialog` dialog
/// (`appConfig.altTextSettingsDialog`).
class ImageAltTextSettingsElements {
  const ImageAltTextSettingsElements({
    required this.dialog,
    required this.createModelButton,
    required this.learnMore,
    required this.closeButton,
    required this.showAltTextDialogButton,
  });

  /// Builds the elements from a configuration group (see
  /// `getViewerConfiguration`), or returns `null` when one of them is
  /// missing.
  static ImageAltTextSettingsElements? fromMap(Map<String, web.Element?> map) {
    final dialog = map['dialog'];
    final createModelButton = map['createModelButton'];
    final learnMore = map['learnMore'];
    final closeButton = map['closeButton'];
    final showAltTextDialogButton = map['showAltTextDialogButton'];
    if (dialog == null ||
        createModelButton == null ||
        learnMore == null ||
        closeButton == null ||
        showAltTextDialogButton == null) {
      return null;
    }
    return ImageAltTextSettingsElements(
      dialog: dialog as web.HTMLDialogElement,
      createModelButton: createModelButton as web.HTMLButtonElement,
      learnMore: learnMore as web.HTMLAnchorElement,
      closeButton: closeButton as web.HTMLButtonElement,
      showAltTextDialogButton: showAltTextDialogButton as web.HTMLButtonElement,
    );
  }

  final web.HTMLDialogElement dialog;
  final web.HTMLButtonElement createModelButton;
  final web.HTMLAnchorElement learnMore;
  final web.HTMLButtonElement closeButton;
  final web.HTMLButtonElement showAltTextDialogButton;
}

class ImageAltTextSettings {
  final web.HTMLButtonElement _createModelButton;

  final web.HTMLDialogElement _dialog;

  final EventBus _eventBus;

  final ViewerMLManager _mlManager;

  final OverlayManager _overlayManager;

  final web.HTMLButtonElement _showAltTextDialogButton;

  ImageAltTextSettings(
    ImageAltTextSettingsElements elements,
    OverlayManager overlayManager,
    EventBus eventBus,
    ViewerMLManager mlManager,
  )   : _dialog = elements.dialog,
        _createModelButton = elements.createModelButton,
        _showAltTextDialogButton = elements.showAltTextDialogButton,
        _overlayManager = overlayManager,
        _eventBus = eventBus,
        _mlManager = mlManager {
    final learnMore = elements.learnMore;
    final altTextLearnMoreUrl = mlManager.altTextLearnMoreUrl;
    if (altTextLearnMoreUrl != null && altTextLearnMoreUrl.isNotEmpty) {
      learnMore.href = altTextLearnMoreUrl;
    }

    _dialog.addEventListener('contextmenu', noContextMenu.toJS);

    _createModelButton.addEventListener(
      'click',
      ((web.Event e) {
        unawaited(() async {
          final checked = _togglePref('enableGuessAltText', e);
          await (checked ? _download(true) : _delete(true));
          await mlManager.toggleService('altText', checked);
          _reportTelemetry({
            'type': 'stamp',
            'action': 'pdfjs.image.alt_text.settings_ai_generation_check',
            'data': {'status': checked},
          });
        }());
      }).toJS,
    );

    _showAltTextDialogButton.addEventListener(
      'click',
      ((web.Event e) {
        final checked = _togglePref('enableNewAltTextWhenAddingImage', e);
        _reportTelemetry({
          'type': 'stamp',
          'action': 'pdfjs.image.alt_text.settings_edit_alt_text_check',
          'data': {'status': checked},
        });
      }).toJS,
    );

    elements.closeButton.addEventListener(
      'click',
      ((web.Event _) => _finish()).toJS,
    );

    learnMore.addEventListener(
      'click',
      ((web.Event _) {
        _reportTelemetry({
          'type': 'stamp',
          'action': 'pdfjs.image.alt_text.info',
          'data': {'topic': 'ai_generation'},
        });
      }).toJS,
    );

    eventBus.internalOn('enablealttextmodeldownload', (data) {
      final value = data is Map && data['value'] == true;
      if (value) {
        unawaited(_download(false));
      } else {
        unawaited(_delete(false));
      }
    });

    unawaited(_overlayManager.register(_dialog));
  }

  void _reportTelemetry(Map<String, Object?> data) {
    _eventBus.dispatch('reporttelemetry', <String, Object?>{
      'source': this,
      'details': <String, Object?>{
        'type': 'editing',
        'data': data,
      },
    });
  }

  Future<void> _download([bool isFromUI = false]) async {
    if (isFromUI) {
      await _mlManager.downloadModel('altText');

      _setPref('enableGuessAltText', true);
      unawaited(Future.sync(() => _mlManager.toggleService('altText', true)));
      _setPref('enableAltTextModelDownload', true);
    }
  }

  Future<void> _delete([bool isFromUI = false]) async {
    if (isFromUI) {
      await _mlManager.deleteModel('altText');
      _setPref('enableGuessAltText', false);
      _setPref('enableAltTextModelDownload', false);
    }

    _createModelButton.setAttribute('aria-pressed', 'false');
  }

  Future<void> open({
    required bool enableGuessAltText,
    required bool enableNewAltTextWhenAddingImage,
  }) async {
    final enableAltTextModelDownload = _mlManager.enableAltTextModelDownload;
    _createModelButton.setAttribute(
      'aria-pressed',
      '${enableAltTextModelDownload && enableGuessAltText}',
    );
    _showAltTextDialogButton.setAttribute(
      'aria-pressed',
      '$enableNewAltTextWhenAddingImage',
    );

    await _overlayManager.open(_dialog);
    _reportTelemetry({
      'type': 'stamp',
      'action': 'pdfjs.image.alt_text.settings_displayed',
    });
  }

  bool _togglePref(String name, web.Event event) {
    final target = event.target! as web.Element;
    final checked = target.getAttribute('aria-pressed') != 'true';
    _setPref(name, checked);
    target.setAttribute('aria-pressed', '$checked');
    return checked;
  }

  void _setPref(String name, Object? value) {
    _eventBus.dispatch('setpreference', <String, Object?>{
      'source': this,
      'name': name,
      'value': value,
    });
  }

  void _finish() {
    unawaited(_overlayManager.closeIfActive(_dialog));
  }
}
