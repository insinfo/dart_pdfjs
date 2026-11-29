// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `web/alt_text_manager.js`: the (old) alt-text dialog of the
/// stamp editor.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:dart_pdfjs/pdfjs_web.dart'
    show
        AltTextData,
        AnnotationEditor,
        AnnotationEditorUIManager,
        DOMSVGFactory,
        EditorAltTextManager;
import 'package:web/web.dart' as web;

import 'event_utils.dart';
import 'overlay_manager.dart';

/// The elements of the `#altTextDialog` dialog (`appConfig.altTextDialog`).
class AltTextDialogElements {
  const AltTextDialogElements({
    required this.dialog,
    required this.optionDescription,
    required this.optionDecorative,
    required this.textarea,
    required this.cancelButton,
    required this.saveButton,
  });

  /// Builds the elements from a configuration group (see
  /// `getViewerConfiguration`), or returns `null` when one of them is
  /// missing.
  static AltTextDialogElements? fromMap(Map<String, web.Element?> map) {
    final dialog = map['dialog'];
    final optionDescription = map['optionDescription'];
    final optionDecorative = map['optionDecorative'];
    final textarea = map['textarea'];
    final cancelButton = map['cancelButton'];
    final saveButton = map['saveButton'];
    if (dialog == null ||
        optionDescription == null ||
        optionDecorative == null ||
        textarea == null ||
        cancelButton == null ||
        saveButton == null) {
      return null;
    }
    return AltTextDialogElements(
      dialog: dialog as web.HTMLDialogElement,
      optionDescription: optionDescription as web.HTMLInputElement,
      optionDecorative: optionDecorative as web.HTMLInputElement,
      textarea: textarea as web.HTMLTextAreaElement,
      cancelButton: cancelButton as web.HTMLButtonElement,
      saveButton: saveButton as web.HTMLButtonElement,
    );
  }

  final web.HTMLDialogElement dialog;
  final web.HTMLInputElement optionDescription;
  final web.HTMLInputElement optionDecorative;
  final web.HTMLTextAreaElement textarea;
  final web.HTMLButtonElement cancelButton;
  final web.HTMLButtonElement saveButton;
}

class AltTextManager implements EditorAltTextManager {
  web.AbortController? _clickAC;

  AnnotationEditor? _currentEditor;

  final web.HTMLButtonElement _cancelButton;

  final web.HTMLDialogElement _dialog;

  final EventBus _eventBus;

  bool _hasUsedPointer = false;

  final web.HTMLInputElement _optionDescription;

  final web.HTMLInputElement _optionDecorative;

  final OverlayManager _overlayManager;

  final web.HTMLButtonElement _saveButton;

  final web.HTMLTextAreaElement _textarea;

  AnnotationEditorUIManager? _uiManager;

  String? _previousAltText;

  web.AbortController? _resizeAC;

  web.SVGElement? _svgElement;

  web.SVGElement? _rectElement;

  final web.HTMLElement _container;

  Map<String, Object?>? _telemetryData;

  late final JSFunction _onClickListener =
      ((web.Event event) => _onClick(event)).toJS;

  AltTextManager(
    AltTextDialogElements elements,
    web.HTMLElement container,
    OverlayManager overlayManager,
    EventBus eventBus,
  )   : _dialog = elements.dialog,
        _optionDescription = elements.optionDescription,
        _optionDecorative = elements.optionDecorative,
        _textarea = elements.textarea,
        _cancelButton = elements.cancelButton,
        _saveButton = elements.saveButton,
        _overlayManager = overlayManager,
        _eventBus = eventBus,
        _container = container {
    final onUpdateUIState = ((web.Event _) => _updateUIState()).toJS;

    _dialog.addEventListener('close', ((web.Event _) => _close()).toJS);
    _dialog.addEventListener(
      'contextmenu',
      ((web.Event event) {
        if (event.target != _textarea) {
          event.preventDefault();
        }
      }).toJS,
    );
    _cancelButton.addEventListener(
      'click',
      ((web.Event _) => _finish()).toJS,
    );
    _saveButton.addEventListener('click', ((web.Event _) => _save()).toJS);
    _optionDescription.addEventListener('change', onUpdateUIState);
    _optionDecorative.addEventListener('change', onUpdateUIState);
    _textarea.addEventListener(
      'keydown',
      ((web.KeyboardEvent e) {
        if ((e.ctrlKey || e.metaKey) &&
            e.key == 'Enter' &&
            !_saveButton.disabled) {
          _save();
        }
      }).toJS,
    );

    unawaited(_overlayManager.register(_dialog));
  }

  void _createSVGElement() {
    if (_svgElement != null) {
      return;
    }

    // We create a mask to add to the dialog backdrop: the idea is to have a
    // darken background everywhere except on the editor to clearly see the
    // picture to describe.

    final svgFactory = DOMSVGFactory();
    final svg = _svgElement = svgFactory.createElement('svg');
    svg.setAttribute('width', '0');
    svg.setAttribute('height', '0');
    final defs = svgFactory.createElement('defs');
    svg.append(defs);
    final mask = svgFactory.createElement('mask');
    defs.append(mask);
    mask.setAttribute('id', 'alttext-manager-mask');
    mask.setAttribute('maskContentUnits', 'objectBoundingBox');
    var rect = svgFactory.createElement('rect');
    mask.append(rect);
    rect.setAttribute('fill', 'white');
    rect.setAttribute('width', '1');
    rect.setAttribute('height', '1');
    rect.setAttribute('x', '0');
    rect.setAttribute('y', '0');

    rect = _rectElement = svgFactory.createElement('rect');
    mask.append(rect);
    rect.setAttribute('fill', 'black');
    _dialog.append(svg);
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
    _createSVGElement();

    _hasUsedPointer = false;

    final clickAC = _clickAC = web.AbortController();
    final clickOpts = web.AddEventListenerOptions(signal: clickAC.signal);
    for (final web.HTMLElement element in [
      _optionDescription,
      _optionDecorative,
      _textarea,
      _saveButton,
      _cancelButton,
    ]) {
      element.addEventListener('click', _onClickListener, clickOpts);
    }

    final AltTextData(:altText, :decorative) =
        editor.altTextData ?? const AltTextData();
    if (decorative == true) {
      _optionDecorative.checked = true;
      _optionDescription.checked = false;
    } else {
      _optionDecorative.checked = false;
      _optionDescription.checked = true;
    }
    final previousAltText = altText?.trim() ?? '';
    _previousAltText = _textarea.value = previousAltText;
    _updateUIState();

    _currentEditor = editor;
    _uiManager = uiManager;
    uiManager.removeEditListeners();

    final resizeAC = _resizeAC = web.AbortController();
    _eventBus.internalOn(
      'resize',
      (_) => _setPosition(),
      signal: resizeAC.signal,
    );

    try {
      await _overlayManager.open(_dialog);
      _setPosition();
    } catch (ex) {
      _close();
      rethrow;
    }
  }

  void _setPosition() {
    final currentEditor = _currentEditor;
    if (currentEditor == null) {
      return;
    }
    final dialog = _dialog;
    final style = dialog.style;
    final containerRect = _container.getBoundingClientRect();
    final containerX = containerRect.x,
        containerY = containerRect.y,
        containerW = containerRect.width,
        containerH = containerRect.height;
    final windowW = web.window.innerWidth, windowH = web.window.innerHeight;
    final dialogRect = dialog.getBoundingClientRect();
    final dialogW = dialogRect.width, dialogH = dialogRect.height;
    final editorRect = currentEditor.getClientDimensions();
    final x = editorRect.x,
        y = editorRect.y,
        width = editorRect.width,
        height = editorRect.height;
    const margin = 10;
    final isLTR = _uiManager?.direction == 'ltr';

    final xs = math.max(x, containerX);
    final xe = math.min(x + width, containerX + containerW);
    final ys = math.max(y, containerY);
    final ye = math.min(y + height, containerY + containerH);
    final rectElement = _rectElement!;
    rectElement.setAttribute('width', _jsNumber((xe - xs) / windowW));
    rectElement.setAttribute('height', _jsNumber((ye - ys) / windowH));
    rectElement.setAttribute('x', _jsNumber(xs / windowW));
    rectElement.setAttribute('y', _jsNumber(ys / windowH));

    double? left;
    double? top = math.max(y, 0.0);
    top += math.min(windowH - (top + dialogH), 0.0);

    if (isLTR) {
      // Prefer to position the dialog "after" (so on the right) the editor.
      if (x + width + margin + dialogW < windowW) {
        left = x + width + margin;
      } else if (x > dialogW + margin) {
        left = x - dialogW - margin;
      }
    } else if (x > dialogW + margin) {
      left = x - dialogW - margin;
    } else if (x + width + margin + dialogW < windowW) {
      left = x + width + margin;
    }

    if (left == null) {
      top = null;
      var newLeft = math.max(x, 0.0);
      newLeft += math.min(windowW - (newLeft + dialogW), 0.0);
      left = newLeft;
      if (y > dialogH + margin) {
        top = y - dialogH - margin;
      } else if (y + height + margin + dialogH < windowH) {
        top = y + height + margin;
      }
    }

    if (top != null) {
      dialog.classList.add('positioned');
      if (isLTR) {
        style.left = '${_jsNumber(left)}px';
      } else {
        style.right = '${_jsNumber(windowW - left - dialogW)}px';
      }
      style.top = '${_jsNumber(top)}px';
    } else {
      dialog.classList.remove('positioned');
      style.left = '';
      style.top = '';
    }
  }

  void _finish() {
    unawaited(_overlayManager.closeIfActive(_dialog));
  }

  void _close() {
    final currentEditor = _currentEditor;
    if (currentEditor == null) {
      // Dart-specific guard: upstream would throw on `null`.
      return;
    }
    currentEditor.reportTelemetry(
      _telemetryData ??
          {
            'action': 'alt_text_cancel',
            'alt_text_keyboard': !_hasUsedPointer,
          },
    );
    _telemetryData = null;

    _removeOnClickListeners();
    _uiManager?.addEditListeners();
    _resizeAC?.abort();
    _resizeAC = null;
    currentEditor.altTextFinish();
    _currentEditor = null;
    _uiManager = null;
  }

  void _updateUIState() {
    _textarea.disabled = _optionDecorative.checked;
  }

  void _save() {
    final currentEditor = _currentEditor;
    if (currentEditor == null) {
      return;
    }
    final altText = _textarea.value.trim();
    final decorative = _optionDecorative.checked;
    currentEditor.altTextData = AltTextData(
      altText: altText,
      decorative: decorative,
    );
    final previousAltText = _previousAltText;
    _telemetryData = {
      'action': 'alt_text_save',
      'alt_text_description': altText.isNotEmpty,
      'alt_text_edit': previousAltText != null &&
          previousAltText.isNotEmpty &&
          previousAltText != altText,
      'alt_text_decorative': decorative,
      'alt_text_keyboard': !_hasUsedPointer,
    };
    _finish();
  }

  void _onClick(web.Event evt) {
    if ((evt as web.UIEvent).detail == 0) {
      return; // The keyboard was used.
    }
    _hasUsedPointer = true;
    _removeOnClickListeners();
  }

  void _removeOnClickListeners() {
    _clickAC?.abort();
    _clickAC = null;
  }

  @override
  void destroy() {
    _uiManager = null; // Avoid re-adding the edit listeners.
    _finish();
    _svgElement?.remove();
    _svgElement = _rectElement = null;
  }
}

/// Formats [value] as JavaScript would in a template literal (no trailing
/// `.0` for integral values).
String _jsNumber(num value) {
  if (value.isFinite && value == value.truncateToDouble()) {
    return value.toInt().toString();
  }
  return value.toString();
}
