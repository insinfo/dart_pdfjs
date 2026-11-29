// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/alt_text.js`.
library;

import 'dart:async';

import 'package:web/web.dart' as web;

import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';

/// Alt text data exchanged with the alt-text dialogs and the serialization.
class AltTextData {
  final String? altText;
  final bool decorative;
  final String? guessedText;
  final String? textWithDisclaimer;
  final bool cancel;

  const AltTextData({
    this.altText,
    this.decorative = false,
    this.guessedText,
    this.textWithDisclaimer,
    this.cancel = false,
  });

  /// Build the data from a serialized editor entry (`accessibilityData`).
  factory AltTextData.fromMap(Map<Object?, Object?> map) => AltTextData(
        altText: map['altText'] as String?,
        decorative: map['decorative'] == true,
        guessedText: map['guessedText'] as String?,
        textWithDisclaimer: map['textWithDisclaimer'] as String?,
        cancel: map['cancel'] == true,
      );

  Map<String, Object?> toMap() => {
        'altText': altText,
        'decorative': decorative,
        'guessedText': guessedText,
        'textWithDisclaimer': textWithDisclaimer,
      };
}

class AltText {
  String? _altText;

  bool _altTextDecorative = false;

  web.HTMLButtonElement? _altTextButton;

  web.HTMLSpanElement? _altTextButtonLabel;

  web.HTMLSpanElement? _altTextTooltip;

  Timer? _altTextTooltipTimeout;

  bool _altTextWasFromKeyBoard = false;

  web.HTMLDivElement? _badge;

  final AnnotationEditor _editor;

  String? _guessedText;

  String? _textWithDisclaimer;

  bool _useNewAltTextFlow = false;

  static const Map<String, String> _l10nNewButton = {
    'added': 'pdfjs-editor-new-alt-text-added-button',
    'added-label': 'pdfjs-editor-new-alt-text-added-button-label',
    'missing': 'pdfjs-editor-new-alt-text-missing-button',
    'missing-label': 'pdfjs-editor-new-alt-text-missing-button-label',
    'review': 'pdfjs-editor-new-alt-text-to-review-button',
    'review-label': 'pdfjs-editor-new-alt-text-to-review-button-label',
  };

  /// Upstream `_l10n`.
  static EditorL10n? l10n;

  AltText(AnnotationEditor editor) : _editor = editor {
    _useNewAltTextFlow = editor.uiManager.useNewAltTextFlow;
  }

  static void initialize(EditorL10n? l10n) {
    AltText.l10n ??= l10n;
  }

  Future<web.HTMLButtonElement> render() async {
    final altText = _altTextButton =
        web.document.createElement('button') as web.HTMLButtonElement;
    altText.className = 'altText';
    altText.tabIndex = 0;

    final label = _altTextButtonLabel =
        web.document.createElement('span') as web.HTMLSpanElement;
    altText.append(label);

    if (_useNewAltTextFlow) {
      altText.classList.add('new');
      altText.setAttribute('data-l10n-id', _l10nNewButton['missing']!);
      label.setAttribute('data-l10n-id', _l10nNewButton['missing-label']!);
    } else {
      altText.setAttribute('data-l10n-id', 'pdfjs-editor-alt-text-button');
      label.setAttribute('data-l10n-id', 'pdfjs-editor-alt-text-button-label');
    }

    final signal = _editor.uiManager.signal;
    addDomListener(altText, 'contextmenu', noContextMenu, signal: signal);
    addDomListener(
      altText,
      'pointerdown',
      (event) => event.stopPropagation(),
      signal: signal,
    );

    void onClick(web.Event event) {
      event.preventDefault();
      _editor.uiManager.editAltText(_editor);
      if (_useNewAltTextFlow) {
        _editor.reportTelemetry({
          'action': 'pdfjs.image.alt_text.image_status_label_clicked',
          'data': {'label': _label},
        });
      }
    }

    addDomListener(altText, 'click', onClick, capture: true, signal: signal);
    addDomListener(
      altText,
      'keydown',
      (event) {
        if (event.target == altText &&
            (event as web.KeyboardEvent).key == 'Enter') {
          _altTextWasFromKeyBoard = true;
          onClick(event);
        }
      },
      signal: signal,
    );
    await _setState();

    return altText;
  }

  String get _label {
    final altText = _altText;
    if (altText != null && altText.isNotEmpty) {
      return 'added';
    }
    final guessed = guessedText;
    if (altText == null && guessed != null && guessed.isNotEmpty) {
      return 'review';
    }
    return 'missing';
  }

  void finish() {
    final button = _altTextButton;
    if (button == null) {
      return;
    }
    button.focus(web.FocusOptions(focusVisible: _altTextWasFromKeyBoard));
    _altTextWasFromKeyBoard = false;
  }

  bool isEmpty() {
    if (_useNewAltTextFlow) {
      return _altText == null;
    }
    return (_altText == null || _altText!.isEmpty) && !_altTextDecorative;
  }

  bool hasData() {
    if (_useNewAltTextFlow) {
      return _altText != null ||
          (_guessedText != null && _guessedText!.isNotEmpty);
    }
    return isEmpty();
  }

  String? get guessedText => _guessedText;

  Future<void> setGuessedText(String guessedText) async {
    if (_altText != null) {
      // The user provided their own alt text, so we don't want to overwrite it.
      return;
    }
    _guessedText = guessedText;
    _textWithDisclaimer = await AltText.l10n?.get(
      'pdfjs-editor-new-alt-text-generated-alt-text-with-disclaimer',
      args: {'generatedAltText': guessedText},
    );
    unawaited(_setState());
  }

  void toggleAltTextBadge([bool visibility = false]) {
    if (!_useNewAltTextFlow || (_altText != null && _altText!.isNotEmpty)) {
      _badge?.remove();
      _badge = null;
      return;
    }
    var badge = _badge;
    if (badge == null) {
      badge = _badge = web.document.createElement('div') as web.HTMLDivElement;
      badge.className = 'noAltTextBadge';
      _editor.div!.append(badge);
    }
    badge.classList.toggle('hidden', !visibility);
  }

  AltTextData serialize(bool isForCopying) {
    var altText = _altText;
    if (!isForCopying && _guessedText == altText) {
      altText = _textWithDisclaimer;
    }
    return AltTextData(
      altText: altText,
      decorative: _altTextDecorative,
      guessedText: _guessedText,
      textWithDisclaimer: _textWithDisclaimer,
    );
  }

  AltTextData get data =>
      AltTextData(altText: _altText, decorative: _altTextDecorative);

  /// Set the alt text data.
  set data(AltTextData value) {
    final guessedText = value.guessedText;
    if (guessedText != null && guessedText.isNotEmpty) {
      _guessedText = guessedText;
      _textWithDisclaimer = value.textWithDisclaimer;
    }
    // pdf.js compares with the given (possibly `undefined`) values: when the
    // editor has no alt text yet, `null === undefined` is false and the
    // button state is still refreshed.
    if (_altText != null &&
        _altText == value.altText &&
        _altTextDecorative == value.decorative) {
      return;
    }
    if (!value.cancel) {
      _altText = value.altText;
      _altTextDecorative = value.decorative;
    }
    unawaited(_setState());
  }

  void toggle([bool enabled = false]) {
    final button = _altTextButton;
    if (button == null) {
      return;
    }
    if (!enabled && _altTextTooltipTimeout != null) {
      _altTextTooltipTimeout!.cancel();
      _altTextTooltipTimeout = null;
    }
    button.disabled = !enabled;
  }

  void shown() {
    _editor.reportTelemetry({
      'action': 'pdfjs.image.alt_text.image_status_label_displayed',
      'data': {'label': _label},
    });
  }

  void destroy() {
    _altTextButton?.remove();
    _altTextButton = null;
    _altTextButtonLabel = null;
    _altTextTooltip = null;
    _badge?.remove();
    _badge = null;
  }

  Future<void> _setState() async {
    final button = _altTextButton;
    if (button == null) {
      return;
    }
    final hasAltText = _altText != null && _altText!.isNotEmpty;

    if (_useNewAltTextFlow) {
      button.classList.toggle('done', hasAltText);
      button.setAttribute('data-l10n-id', _l10nNewButton[_label]!);

      _altTextButtonLabel?.setAttribute(
        'data-l10n-id',
        _l10nNewButton['$_label-label']!,
      );
      if (!hasAltText) {
        _altTextTooltip?.remove();
        return;
      }
    } else {
      if (!hasAltText && !_altTextDecorative) {
        button.classList.remove('done');
        _altTextTooltip?.remove();
        return;
      }
      button.classList.add('done');
      button.setAttribute('data-l10n-id', 'pdfjs-editor-alt-text-edit-button');
    }

    var tooltip = _altTextTooltip;
    if (tooltip == null) {
      _altTextTooltip =
          tooltip = web.document.createElement('span') as web.HTMLSpanElement;
      tooltip.className = 'tooltip';
      tooltip.setAttribute('role', 'tooltip');
      tooltip.id = 'alt-text-tooltip-${_editor.id}';

      const delayToShowTooltip = Duration(milliseconds: 100);
      final signal = _editor.uiManager.signal;
      if (signal != null) {
        addDomListener(
          signal,
          'abort',
          (_) {
            _altTextTooltipTimeout?.cancel();
            _altTextTooltipTimeout = null;
          },
          once: true,
        );
      }
      addDomListener(
        button,
        'mouseenter',
        (_) {
          _altTextTooltipTimeout = Timer(delayToShowTooltip, () {
            _altTextTooltipTimeout = null;
            _altTextTooltip?.classList.add('show');
            _editor.reportTelemetry({'action': 'alt_text_tooltip'});
          });
        },
        signal: signal,
      );
      addDomListener(
        button,
        'mouseleave',
        (_) {
          _altTextTooltipTimeout?.cancel();
          _altTextTooltipTimeout = null;
          _altTextTooltip?.classList.remove('show');
        },
        signal: signal,
      );
    }
    if (_altTextDecorative) {
      tooltip.setAttribute(
        'data-l10n-id',
        'pdfjs-editor-alt-text-decorative-tooltip',
      );
    } else {
      tooltip.removeAttribute('data-l10n-id');
      tooltip.textContent = _altText;
    }

    if (tooltip.parentNode == null) {
      button.append(tooltip);
    }

    final element = _editor.getElementForAltText();
    element?.setAttribute('aria-describedby', tooltip.id);
  }
}
