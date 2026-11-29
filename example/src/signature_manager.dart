// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `web/signature_manager.js`: the dialog used to create a signature
/// (typed, drawn or extracted from an image), the saved signatures shown in
/// the signature toolbar and the dialog used to edit the description of a
/// signature editor.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:dart_pdfjs/pdfjs_web.dart';
import 'package:dart_pdfjs/src/shared/js_compat.dart'
    show jsNumberToString, jsParseInt, jsRound, jsStringToNumber;
import 'package:web/web.dart' as web;

import 'generic_signature_storage.dart';
import 'overlay_manager.dart';

// Default height of the added signature in page coordinates.
const double _defaultHeightInPage = 40;

web.HTMLDialogElement? _dialogElement(Map<String, web.Element?> map, String k) {
  final element = map[k];
  return element != null && element.isA<web.HTMLDialogElement>()
      ? element as web.HTMLDialogElement
      : null;
}

web.HTMLButtonElement? _buttonElement(
  Map<String, web.Element?> map,
  String key,
) {
  final element = map[key];
  return element != null && element.isA<web.HTMLButtonElement>()
      ? element as web.HTMLButtonElement
      : null;
}

web.HTMLInputElement? _inputElement(Map<String, web.Element?> map, String k) {
  final element = map[k];
  return element != null && element.isA<web.HTMLInputElement>()
      ? element as web.HTMLInputElement
      : null;
}

web.HTMLElement? _htmlElement(Map<String, web.Element?> map, String key) {
  final element = map[key];
  return element != null && element.isA<web.HTMLElement>()
      ? element as web.HTMLElement
      : null;
}

web.SVGSVGElement? _svgElement(Map<String, web.Element?> map, String key) {
  final element = map[key];
  return element != null && element.isA<web.SVGSVGElement>()
      ? element as web.SVGSVGElement
      : null;
}

/// Whether [element] is an "input with a clear button" container: an
/// `<input>` as first child and a `<button>` as last child.
bool _isInputWithClearButton(web.HTMLElement element) {
  final first = element.firstElementChild;
  final last = element.lastElementChild;
  return first != null &&
      first.isA<web.HTMLInputElement>() &&
      last != null &&
      last.isA<web.HTMLButtonElement>();
}

/// The elements of the `#addSignatureDialog` dialog (upstream
/// `appConfig.addSignatureDialog`).
class SignatureManagerElements {
  final web.HTMLDialogElement dialog;

  /// The container of the tab panels (its `data-selected` attribute is the
  /// name of the selected tab).
  final web.HTMLElement panels;

  final web.HTMLButtonElement typeButton;

  final web.HTMLInputElement typeInput;

  final web.HTMLButtonElement drawButton;

  final web.SVGSVGElement drawSVG;

  final web.HTMLElement drawPlaceholder;

  final web.HTMLInputElement drawThickness;

  final web.HTMLButtonElement imageButton;

  final web.SVGSVGElement imageSVG;

  final web.HTMLElement imagePlaceholder;

  final web.HTMLInputElement imagePicker;

  final web.HTMLElement imagePickerLink;

  /// The description container: an `<input>` (first child) and its clear
  /// `<button>` (last child).
  final web.HTMLElement description;

  final web.HTMLButtonElement clearButton;

  final web.HTMLElement saveContainer;

  final web.HTMLInputElement saveCheckbox;

  final web.HTMLElement errorBar;

  final web.HTMLElement errorTitle;

  final web.HTMLElement errorDescription;

  final web.HTMLButtonElement errorCloseButton;

  final web.HTMLButtonElement cancelButton;

  final web.HTMLButtonElement addButton;

  const SignatureManagerElements({
    required this.dialog,
    required this.panels,
    required this.typeButton,
    required this.typeInput,
    required this.drawButton,
    required this.drawSVG,
    required this.drawPlaceholder,
    required this.drawThickness,
    required this.imageButton,
    required this.imageSVG,
    required this.imagePlaceholder,
    required this.imagePicker,
    required this.imagePickerLink,
    required this.description,
    required this.clearButton,
    required this.saveContainer,
    required this.saveCheckbox,
    required this.errorBar,
    required this.errorTitle,
    required this.errorDescription,
    required this.errorCloseButton,
    required this.cancelButton,
    required this.addButton,
  });

  /// Builds the elements from the `addSignatureDialog` group of the viewer
  /// configuration; returns `null` when an element is missing (or hasn't the
  /// expected type).
  static SignatureManagerElements? fromMap(Map<String, web.Element?> map) {
    final dialog = _dialogElement(map, 'dialog');
    final panels = _htmlElement(map, 'panels');
    final typeButton = _buttonElement(map, 'typeButton');
    final typeInput = _inputElement(map, 'typeInput');
    final drawButton = _buttonElement(map, 'drawButton');
    final drawSVG = _svgElement(map, 'drawSVG');
    final drawPlaceholder = _htmlElement(map, 'drawPlaceholder');
    final drawThickness = _inputElement(map, 'drawThickness');
    final imageButton = _buttonElement(map, 'imageButton');
    final imageSVG = _svgElement(map, 'imageSVG');
    final imagePlaceholder = _htmlElement(map, 'imagePlaceholder');
    final imagePicker = _inputElement(map, 'imagePicker');
    final imagePickerLink = _htmlElement(map, 'imagePickerLink');
    final description = _htmlElement(map, 'description');
    final clearButton = _buttonElement(map, 'clearButton');
    final saveContainer = _htmlElement(map, 'saveContainer');
    final saveCheckbox = _inputElement(map, 'saveCheckbox');
    final errorBar = _htmlElement(map, 'errorBar');
    final errorTitle = _htmlElement(map, 'errorTitle');
    final errorDescription = _htmlElement(map, 'errorDescription');
    final errorCloseButton = _buttonElement(map, 'errorCloseButton');
    final cancelButton = _buttonElement(map, 'cancelButton');
    final addButton = _buttonElement(map, 'addButton');
    if (dialog == null ||
        panels == null ||
        typeButton == null ||
        typeInput == null ||
        drawButton == null ||
        drawSVG == null ||
        drawPlaceholder == null ||
        drawThickness == null ||
        imageButton == null ||
        imageSVG == null ||
        imagePlaceholder == null ||
        imagePicker == null ||
        imagePickerLink == null ||
        description == null ||
        !_isInputWithClearButton(description) ||
        clearButton == null ||
        saveContainer == null ||
        saveCheckbox == null ||
        errorBar == null ||
        errorTitle == null ||
        errorDescription == null ||
        errorCloseButton == null ||
        cancelButton == null ||
        addButton == null) {
      return null;
    }
    return SignatureManagerElements(
      dialog: dialog,
      panels: panels,
      typeButton: typeButton,
      typeInput: typeInput,
      drawButton: drawButton,
      drawSVG: drawSVG,
      drawPlaceholder: drawPlaceholder,
      drawThickness: drawThickness,
      imageButton: imageButton,
      imageSVG: imageSVG,
      imagePlaceholder: imagePlaceholder,
      imagePicker: imagePicker,
      imagePickerLink: imagePickerLink,
      description: description,
      clearButton: clearButton,
      saveContainer: saveContainer,
      saveCheckbox: saveCheckbox,
      errorBar: errorBar,
      errorTitle: errorTitle,
      errorDescription: errorDescription,
      errorCloseButton: errorCloseButton,
      cancelButton: cancelButton,
      addButton: addButton,
    );
  }
}

/// The elements of the `#editSignatureDescriptionDialog` dialog (upstream
/// `appConfig.editSignatureDialog`).
class EditSignatureElements {
  final web.HTMLDialogElement dialog;

  /// The description container: an `<input>` (first child) and its clear
  /// `<button>` (last child).
  final web.HTMLElement description;

  /// The SVG showing the signature.
  final web.SVGSVGElement editSignatureView;

  final web.HTMLButtonElement cancelButton;

  final web.HTMLButtonElement updateButton;

  const EditSignatureElements({
    required this.dialog,
    required this.description,
    required this.editSignatureView,
    required this.cancelButton,
    required this.updateButton,
  });

  /// Builds the elements from the `editSignatureDialog` group of the viewer
  /// configuration; returns `null` when an element is missing (or hasn't the
  /// expected type).
  static EditSignatureElements? fromMap(Map<String, web.Element?> map) {
    final dialog = _dialogElement(map, 'dialog');
    final description = _htmlElement(map, 'description');
    final editSignatureView = _svgElement(map, 'editSignatureView');
    final cancelButton = _buttonElement(map, 'cancelButton');
    final updateButton = _buttonElement(map, 'updateButton');
    if (dialog == null ||
        description == null ||
        !_isInputWithClearButton(description) ||
        editSignatureView == null ||
        cancelButton == null ||
        updateButton == null) {
      return null;
    }
    return EditSignatureElements(
      dialog: dialog,
      description: description,
      editSignatureView: editSignatureView,
      cancelButton: cancelButton,
      updateButton: updateButton,
    );
  }
}

/// The description of a tab: its current value and the one computed
/// automatically (upstream `{ value, default }`).
class _TabAltText {
  String value = '';

  String defaultValue = '';
}

/// The curves drawn in the draw tab (upstream
/// `{ width, height, thickness, curves }`).
class _DrawCurves {
  final double width;

  final double height;

  double thickness;

  final List<SignatureCurve> curves = [];

  _DrawCurves({
    required this.width,
    required this.height,
    required this.thickness,
  });

  SignatureLines toLines() => SignatureLines(
        curves: curves,
        thickness: thickness,
        width: width,
        height: height,
      );
}

/// Add an event [listener] (a JS function) to [target].
void _listen(
  web.EventTarget target,
  String type,
  JSFunction listener, {
  bool passive = false,
  web.AbortSignal? signal,
}) {
  final options = web.AddEventListenerOptions(passive: passive);
  if (signal != null) {
    options.signal = signal;
  }
  target.addEventListener(type, listener, options);
}

class SignatureManager implements EditorSignatureManager {
  final web.HTMLButtonElement _addButton;

  Map<String, _TabAltText>? _tabsToAltText;

  final web.HTMLButtonElement _clearButton;

  final web.HTMLButtonElement _clearDescription;

  SignatureEditor? _currentEditor;

  final web.HTMLInputElement _description;

  final web.HTMLDialogElement _dialog;

  _DrawCurves? _drawCurves;

  final web.HTMLElement _drawPlaceholder;

  web.SVGElement? _drawPath;

  String _drawPathString = '';

  List<double>? _drawPoints;

  final web.SVGSVGElement _drawSVG;

  final web.HTMLInputElement _drawThickness;

  final web.HTMLElement _errorBar;

  final web.HTMLElement _errorDescription;

  final web.HTMLElement _errorTitle;

  SignatureOutlineData? _extractedSignatureData;

  web.SVGElement? _imagePath;

  final web.HTMLInputElement _imagePicker;

  final web.HTMLElement _imagePickerLink;

  final web.HTMLElement _imagePlaceholder;

  final web.SVGSVGElement _imageSVG;

  final web.HTMLInputElement _saveCheckbox;

  final web.HTMLElement _saveContainer;

  late final Map<String, web.HTMLButtonElement> _tabButtons;

  final web.HTMLElement? _addSignatureToolbarButton;

  Future<(Map<String, Object?>, List<SignatureCompressionData?>)>?
      _loadSignaturesPromise;

  final web.HTMLInputElement _typeInput;

  String? _currentTab;

  web.AbortController? _currentTabAC;

  bool _hasDescriptionChanged = false;

  final EditorEventBus _eventBus;

  bool _isStorageFull = false;

  final EditorL10n _l10n;

  final OverlayManager _overlayManager;

  final _EditDescriptionDialog _editDescriptionDialog;

  final SignatureStorage _signatureStorage;

  AnnotationEditorUIManager? _uiManager;

  static const _l10nDescription = (
    signature: 'pdfjs-editor-add-signature-description-default-when-drawing',
    errorUploadTitle: 'pdfjs-editor-add-signature-image-upload-error-title',
    errorUploadDescription:
        'pdfjs-editor-add-signature-image-upload-error-description',
    errorNoDataTitle: 'pdfjs-editor-add-signature-image-no-data-error-title',
    errorNoDataDescription:
        'pdfjs-editor-add-signature-image-no-data-error-description',
  );

  /// [addSignatureToolbarButton] is the `#editorSignatureAddSignature`
  /// button: the saved signatures are inserted before it.
  SignatureManager(
    SignatureManagerElements elements,
    EditSignatureElements editSignatureElements,
    web.HTMLElement? addSignatureToolbarButton,
    OverlayManager overlayManager,
    EditorL10n l10n,
    SignatureStorage signatureStorage,
    EditorEventBus eventBus,
  )   : _addButton = elements.addButton,
        _clearButton = elements.clearButton,
        _clearDescription =
            elements.description.lastElementChild! as web.HTMLButtonElement,
        _description =
            elements.description.firstElementChild! as web.HTMLInputElement,
        _dialog = elements.dialog,
        _drawSVG = elements.drawSVG,
        _drawPlaceholder = elements.drawPlaceholder,
        _drawThickness = elements.drawThickness,
        _errorBar = elements.errorBar,
        _errorTitle = elements.errorTitle,
        _errorDescription = elements.errorDescription,
        _imageSVG = elements.imageSVG,
        _imagePlaceholder = elements.imagePlaceholder,
        _imagePicker = elements.imagePicker,
        _imagePickerLink = elements.imagePickerLink,
        _overlayManager = overlayManager,
        _saveCheckbox = elements.saveCheckbox,
        _saveContainer = elements.saveContainer,
        _addSignatureToolbarButton = addSignatureToolbarButton,
        _typeInput = elements.typeInput,
        _l10n = l10n,
        _signatureStorage = signatureStorage,
        _eventBus = eventBus,
        _editDescriptionDialog = _EditDescriptionDialog(
          editSignatureElements,
          overlayManager,
        ) {
    final dialog = elements.dialog;
    _listen(dialog, 'close', ((web.Event _) => _close()).toJS);
    _listen(
      dialog,
      'contextmenu',
      ((web.Event e) {
        final target = e.target;
        if (target != _typeInput && target != _description) {
          e.preventDefault();
        }
      }).toJS,
    );
    _listen(
      dialog,
      'drop',
      ((web.Event e) {
        stopEvent(e);
      }).toJS,
    );
    _listen(
      elements.cancelButton,
      'click',
      ((web.Event _) => _cancel()).toJS,
    );
    _listen(
      elements.addButton,
      'click',
      ((web.Event _) {
        unawaited(_add());
      }).toJS,
    );
    _listen(
      elements.clearButton,
      'click',
      ((web.Event _) {
        _reportTelemetry({
          'type': 'signature',
          'action': 'pdfjs.signature.clear',
          'data': {
            'type': _currentTab,
          },
        });
        _initTab(null);
      }).toJS,
      passive: true,
    );
    _listen(
      _description,
      'input',
      ((web.Event _) {
        _clearDescription.disabled = _description.value == '';
      }).toJS,
      passive: true,
    );
    _listen(
      _clearDescription,
      'click',
      ((web.Event _) {
        _description.value = '';
        _clearDescription.disabled = true;
      }).toJS,
      passive: true,
    );
    final errorBar = elements.errorBar;
    _listen(
      elements.errorCloseButton,
      'click',
      ((web.Event _) {
        errorBar.hidden = true.toJS;
      }).toJS,
      passive: true,
    );

    _initTabButtons(
      elements.typeButton,
      elements.drawButton,
      elements.imageButton,
      elements.panels,
    );
    elements.imagePicker.accept = SupportedImageMimeTypes.join(',');

    eventBus.internalOn('storedsignatureschanged', (_) {
      unawaited(_signaturesChanged());
    });

    unawaited(overlayManager.register(dialog));
  }

  void _initTabButtons(
    web.HTMLButtonElement typeButton,
    web.HTMLButtonElement drawButton,
    web.HTMLButtonElement imageButton,
    web.HTMLElement panels,
  ) {
    final buttons = _tabButtons = {
      'type': typeButton,
      'draw': drawButton,
      'image': imageButton,
    };
    void tabCallback(web.Event e) {
      for (final MapEntry(key: name, value: button) in buttons.entries) {
        if (button == e.target) {
          button.setAttribute('aria-selected', 'true');
          button.setAttribute('tabindex', '0');
          panels.setAttribute('data-selected', name);
          _initTab(name);
        } else {
          button.setAttribute('aria-selected', 'false');
          // Only the active tab is focusable: the others can be
          // reached by keyboard navigation (left/right arrows).
          button.setAttribute('tabindex', '-1');
        }
      }
    }

    final tabCallbackJS = tabCallback.toJS;
    final buttonsArray = buttons.values.toList();
    for (var i = 0, ii = buttonsArray.length; i < ii; i++) {
      final button = buttonsArray[i];
      _listen(button, 'click', tabCallbackJS, passive: true);
      _listen(
        button,
        'keydown',
        ((web.KeyboardEvent e) {
          final key = e.key;
          if (key != 'ArrowLeft' && key != 'ArrowRight') {
            return;
          }
          final index = i + (key == 'ArrowLeft' ? -1 : 1);
          if (index >= 0 && index < buttonsArray.length) {
            buttonsArray[index].focus();
          }
        }).toJS,
        passive: true,
      );
    }
  }

  void _resetCommon() {
    _hasDescriptionChanged = false;
    _description.value = '';
    final currentTab = _currentTab;
    if (currentTab != null) {
      _tabsToAltText?[currentTab]?.value = '';
    }
  }

  void _resetTab(String name) {
    switch (name) {
      case 'type':
        _typeInput.value = '';
      case 'draw':
        _drawCurves = null;
        _drawPoints = null;
        _drawPathString = '';
        _drawPath?.remove();
        _drawPath = null;
        _drawPlaceholder.hidden = false.toJS;
        _drawThickness.value = '1';
      case 'image':
        _imagePlaceholder.hidden = false.toJS;
        _imagePath?.remove();
        _imagePath = null;
    }
  }

  void _initTab(String? name) {
    if (name != null && _currentTab == name) {
      return;
    }
    final tabsToAltText = _tabsToAltText!;
    if (_currentTab != null) {
      tabsToAltText[_currentTab]!.value = _description.value;
    }
    if (name != null) {
      _currentTab = name;
    }

    _errorBar.hidden = true.toJS;
    final reset = name == null;
    if (reset) {
      _resetCommon();
    } else {
      _description.value = tabsToAltText[_currentTab]!.value;
    }
    _clearDescription.disabled = _description.value == '';
    _currentTabAC?.abort();
    _currentTabAC = web.AbortController();
    switch (_currentTab) {
      case 'type':
        _initTypeTab(reset);
      case 'draw':
        _initDrawTab(reset);
      case 'image':
        _initImageTab(reset);
    }
  }

  void _disableButtons(bool value) {
    if (!value || !_isStorageFull) {
      _saveCheckbox.disabled = !value;
    }
    _clearButton.disabled =
        _addButton.disabled = _description.disabled = !value;
  }

  void _initTypeTab(bool reset) {
    if (reset) {
      _resetTab('type');
    }

    _disableButtons(_typeInput.value.isNotEmpty);

    final signal = _currentTabAC!.signal;
    _listen(
      _typeInput,
      'input',
      ((web.Event _) {
        final value = _typeInput.value;
        if (!_hasDescriptionChanged) {
          _tabsToAltText!['type']!.defaultValue = _description.value = value;
          _clearDescription.disabled = value == '';
        }
        _disableButtons(value.isNotEmpty);
      }).toJS,
      passive: true,
      signal: signal,
    );
    _listen(
      _description,
      'input',
      ((web.Event _) {
        _hasDescriptionChanged = _typeInput.value != _description.value;
      }).toJS,
      passive: true,
      signal: signal,
    );
  }

  void _initDrawTab(bool reset) {
    if (reset) {
      _resetTab('draw');
    }

    _disableButtons(_drawPath != null);

    final signal = _currentTabAC!.signal;
    // Upstream uses `NaN` for "no current pointer".
    int? currentPointerId;
    late final JSFunction drawCallbackJS;
    void drawCallback(web.PointerEvent e) {
      final pointerId = e.pointerId;
      if (currentPointerId != null && currentPointerId != pointerId) {
        return;
      }
      currentPointerId = pointerId;
      e.preventDefault();
      _drawSVG.setPointerCapture(pointerId);

      final rect = _drawSVG.getBoundingClientRect();
      final drawWidth = rect.width, drawHeight = rect.height;
      final offsetX = jsRound(e.offsetX);
      final offsetY = jsRound(e.offsetY);
      if (e.target == _drawPlaceholder) {
        _drawPlaceholder.hidden = true.toJS;
      }
      if (_drawCurves == null) {
        _drawCurves = _DrawCurves(
          width: drawWidth,
          height: drawHeight,
          thickness: jsParseInt(_drawThickness.value),
        );
        _disableButtons(true);

        final svgFactory = DOMSVGFactory();
        final path = _drawPath = svgFactory.createElement('path');
        path.setAttribute('stroke-width', _drawThickness.value);
        _drawSVG.append(path);
        _listen(_drawSVG, 'pointerdown', drawCallbackJS, signal: signal);
        _drawPlaceholder.removeEventListener('pointerdown', drawCallbackJS);
        if (_description.value == '') {
          unawaited(
            _l10n.get(_l10nDescription.signature).then((description) {
              _tabsToAltText?['draw']?.defaultValue = description ?? '';
              if (_description.value.isEmpty) {
                _description.value = description ?? '';
              }
              _clearDescription.disabled = _description.value == '';
            }),
          );
        }
      }

      final drawPoints = _drawPoints = [offsetX, offsetY];
      _drawCurves!.curves.add(SignatureCurve(drawPoints));
      _drawPathString +=
          'M ${jsNumberToString(offsetX)} ${jsNumberToString(offsetY)}';
      _drawPath!.setAttribute('d', _drawPathString);

      final finishDrawAC = web.AbortController();
      final drawSignal =
          web.AbortSignal.any([signal, finishDrawAC.signal].toJS);
      _listen(_drawSVG, 'contextmenu', noContextMenu.toJS, signal: drawSignal);
      _listen(
        _drawSVG,
        'pointermove',
        ((web.PointerEvent evt) {
          evt.preventDefault();
          final x = jsRound(evt.offsetX);
          final y = jsRound(evt.offsetY);
          final drawPoints = _drawPoints!;
          final n = drawPoints.length;
          if (x < 0 ||
              y < 0 ||
              x > drawWidth ||
              y > drawHeight ||
              (x == drawPoints[n - 2] && y == drawPoints[n - 1])) {
            return;
          }
          if (n >= 4) {
            final x1 = drawPoints[n - 4], y1 = drawPoints[n - 3];
            final x2 = drawPoints[n - 2], y2 = drawPoints[n - 1];
            final s = jsNumberToString;
            _drawPathString += 'C${s((x1 + 5 * x2) / 6)} '
                '${s((y1 + 5 * y2) / 6)} ${s((5 * x2 + x) / 6)} '
                '${s((5 * y2 + y) / 6)} ${s((x2 + x) / 2)} '
                '${s((y2 + y) / 2)}';
          } else {
            _drawPathString += 'L${jsNumberToString(x)} ${jsNumberToString(y)}';
          }
          drawPoints.addAll([x, y]);
          _drawPath!.setAttribute('d', _drawPathString);
        }).toJS,
        signal: drawSignal,
      );
      _listen(
        _drawSVG,
        'pointerup',
        ((web.PointerEvent evt) {
          final pId = evt.pointerId;
          if (currentPointerId != null && currentPointerId != pId) {
            return;
          }
          currentPointerId = null;
          evt.preventDefault();
          _drawSVG.releasePointerCapture(pId);
          finishDrawAC.abort();
          final drawPoints = _drawPoints!;
          if (drawPoints.length == 2) {
            _drawPathString += 'L${jsNumberToString(drawPoints[0])} '
                '${jsNumberToString(drawPoints[1])}';
            _drawPath!.setAttribute('d', _drawPathString);
          }
        }).toJS,
        signal: drawSignal,
      );
    }

    drawCallbackJS = drawCallback.toJS;
    if (_drawCurves != null) {
      _listen(_drawSVG, 'pointerdown', drawCallbackJS, signal: signal);
    } else {
      _listen(
        _drawPlaceholder,
        'pointerdown',
        drawCallbackJS,
        signal: signal,
      );
    }
    _listen(
      _drawThickness,
      'input',
      ((web.Event _) {
        final thickness = _drawThickness.value;
        _drawThickness.setAttribute(
          'data-l10n-args',
          jsonEncode({'thickness': thickness}),
        );
        final drawCurves = _drawCurves;
        if (drawCurves == null) {
          return;
        }
        _drawPath!.setAttribute('stroke-width', thickness);
        drawCurves.thickness = jsStringToNumber(thickness);
      }).toJS,
      signal: signal,
    );
  }

  void _showError(String type) {
    final (title, description) = switch (type) {
      'NoData' => (
          _l10nDescription.errorNoDataTitle,
          _l10nDescription.errorNoDataDescription,
        ),
      _ => (
          _l10nDescription.errorUploadTitle,
          _l10nDescription.errorUploadDescription,
        ),
    };
    _errorTitle.setAttribute('data-l10n-id', title);
    _errorDescription.setAttribute('data-l10n-id', description);
    _errorBar.hidden = false.toJS;
  }

  void _initImageTab(bool reset) {
    if (reset) {
      _resetTab('image');
    }

    _disableButtons(_imagePath != null);

    final signal = _currentTabAC!.signal;
    _listen(
      _imagePickerLink,
      'keydown',
      ((web.KeyboardEvent e) {
        final key = e.key;
        if (key == 'Enter' || key == ' ') {
          stopEvent(e);
          _imagePicker.click();
        }
      }).toJS,
      signal: signal,
    );
    _listen(
      _imagePicker,
      'click',
      ((web.Event _) {
        _dialog.classList.toggle('waiting', true);
      }).toJS,
      passive: true,
      signal: signal,
    );
    _listen(
      _imagePicker,
      'change',
      ((web.Event _) {
        final files = _imagePicker.files;
        final file = files != null && files.length > 0 ? files.item(0) : null;
        if (file == null || !SupportedImageMimeTypes.contains(file.type)) {
          _showError('Upload');
          _dialog.classList.toggle('waiting', false);
          return;
        }
        unawaited(_extractSignature(file));
      }).toJS,
      passive: true,
      signal: signal,
    );
    _listen(
      _imagePicker,
      'cancel',
      ((web.Event _) {
        _dialog.classList.toggle('waiting', false);
      }).toJS,
      passive: true,
      signal: signal,
    );
    _listen(
      _imagePlaceholder,
      'dragover',
      ((web.DragEvent e) {
        final dataTransfer = e.dataTransfer;
        if (dataTransfer == null) {
          return;
        }
        final items = dataTransfer.items;
        for (var i = 0, ii = items.length; i < ii; i++) {
          if (!SupportedImageMimeTypes.contains(items[i].type)) {
            continue;
          }
          dataTransfer.dropEffect =
              dataTransfer.effectAllowed == 'copy' ? 'copy' : 'move';
          stopEvent(e);
          return;
        }
        dataTransfer.dropEffect = 'none';
      }).toJS,
      signal: signal,
    );
    _listen(
      _imagePlaceholder,
      'drop',
      ((web.DragEvent e) {
        final files = e.dataTransfer?.files;
        if (files == null || files.length == 0) {
          return;
        }
        for (var i = 0, ii = files.length; i < ii; i++) {
          final file = files.item(i);
          if (file != null && SupportedImageMimeTypes.contains(file.type)) {
            unawaited(_extractSignature(file));
            break;
          }
        }
        stopEvent(e);
        _dialog.classList.toggle('waiting', true);
      }).toJS,
      signal: signal,
    );
  }

  Future<void> _extractSignature(web.File file) async {
    JSObject? bitmap;
    try {
      final data = await _uiManager?.imageManager.getFromFile(file);
      bitmap = data?.bitmap;
    } catch (e) {
      web.console.error('SignatureManager._extractSignature. $e'.toJS);
    }
    if (bitmap == null) {
      _showError('Upload');
      _dialog.classList.toggle('waiting', false);
      return;
    }

    // The image manager gives an `ImageBitmap` (or an `HTMLImageElement` for
    // SVG images): both are drawable on a canvas.
    final lineData = _extractedSignatureData =
        _currentEditor?.getFromImage(bitmap as web.ImageBitmap);
    if (lineData == null) {
      _showError('NoData');
      _dialog.classList.toggle('waiting', false);
      return;
    }
    final outline = lineData.outline;

    _imagePlaceholder.hidden = true.toJS;
    _disableButtons(true);

    final svgFactory = DOMSVGFactory();
    final path = _imagePath = svgFactory.createElement('path');
    _imageSVG.setAttribute('viewBox', outline.viewBox);
    _imageSVG.setAttribute('preserveAspectRatio', 'xMidYMid meet');
    _imageSVG.append(path);
    path.setAttribute('d', outline.toSVGPath());
    _tabsToAltText?['image']?.defaultValue = file.name;
    if (_description.value == '') {
      _description.value = file.name;
      _clearDescription.disabled = _description.value == '';
    }

    _dialog.classList.toggle('waiting', false);
  }

  SignatureOutlineData? _getOutlineForType() {
    final style = web.window.getComputedStyle(_typeInput);
    return _currentEditor?.getFromText(
      _typeInput.value,
      SignatureFontInfo(
        fontFamily: style.fontFamily,
        fontStyle: style.fontStyle,
        fontWeight: style.fontWeight,
      ),
    );
  }

  SignatureOutlineData? _getOutlineForDraw() {
    final drawCurves = _drawCurves;
    if (drawCurves == null) {
      return null;
    }
    return _currentEditor?.getDrawnSignature(drawCurves.toLines());
  }

  void _reportTelemetry(Map<String, Object?> data) {
    _eventBus.dispatch('reporttelemetry', {
      'source': this,
      'details': {
        'type': 'editing',
        'data': data,
      },
    });
  }

  void _addToolbarButton(
    SignatureLines lines,
    bool areContours,
    String uuid,
    String description,
  ) {
    final addSignatureToolbarButton = _addSignatureToolbarButton;
    if (addSignatureToolbarButton == null) {
      return;
    }
    final maxDim = math.max(lines.width, lines.height);
    final outlineData = SignatureExtractor.processDrawnLines(
      lines: lines,
      pageWidth: maxDim,
      pageHeight: maxDim,
      rotation: 0,
      innerMargin: 0,
      mustSmooth: false,
      areContours: areContours,
    );
    if (outlineData == null) {
      return;
    }

    final outline = outlineData.outline;
    final svgFactory = DOMSVGFactory();

    final div = web.document.createElement('div') as web.HTMLDivElement;
    final button =
        web.document.createElement('button') as web.HTMLButtonElement;

    _listen(
      button,
      'click',
      ((web.Event _) {
        _eventBus.dispatch('switchannotationeditorparams', {
          'source': this,
          'type': AnnotationEditorParamsType.create,
          'value': {
            'signatureData': SignatureCreationData(
              lines: lines,
              mustSmooth: false,
              areContours: areContours,
              description: description,
              uuid: uuid,
              heightInPage: _defaultHeightInPage,
            ),
          },
        });
      }).toJS,
    );
    div.append(button);
    div.classList.add('toolbarAddSignatureButtonContainer');

    final svg = svgFactory.create(1, 1, skipDimensions: true);
    button.append(svg);

    final span = web.document.createElement('span') as web.HTMLSpanElement;
    span.ariaHidden = 'true';
    button.append(span);

    button.classList.add('toolbarAddSignatureButton');
    button.type = 'button';
    span.textContent = description;
    button.setAttribute(
      'data-l10n-id',
      'pdfjs-editor-add-saved-signature-button',
    );
    button.setAttribute(
      'data-l10n-args',
      jsonEncode({'description': description}),
    );
    button.tabIndex = 0;

    final path = svgFactory.createElement('path');
    svg.append(path);
    svg.setAttribute('viewBox', outline.viewBox);
    svg.setAttribute('preserveAspectRatio', 'xMidYMid meet');
    if (areContours) {
      path.classList.add('contours');
    }
    path.setAttribute('d', outline.toSVGPath());

    final deleteButton =
        web.document.createElement('button') as web.HTMLButtonElement;
    div.append(deleteButton);
    deleteButton.classList
      ..add('toolbarButton')
      ..add('deleteButton');
    deleteButton.setAttribute(
      'data-l10n-id',
      'pdfjs-editor-delete-signature-button1',
    );
    deleteButton.type = 'button';
    deleteButton.tabIndex = 0;
    _listen(
      deleteButton,
      'click',
      ((web.Event _) {
        unawaited(() async {
          if (await _signatureStorage.delete(uuid)) {
            div.remove();
            _reportTelemetry({
              'type': 'signature',
              'action': 'pdfjs.signature.delete_saved',
              'data': {
                'savedCount': await _signatureStorage.size(),
              },
            });
          }
        }());
      }).toJS,
    );
    final deleteSpan = web.document.createElement('span');
    deleteButton.append(deleteSpan);
    deleteSpan.setAttribute(
      'data-l10n-id',
      'pdfjs-editor-delete-signature-button-label1',
    );

    addSignatureToolbarButton.before(div);
  }

  Future<void> _signaturesChanged() async {
    final addSignatureToolbarButton = _addSignatureToolbarButton;
    final parent = addSignatureToolbarButton?.parentElement;
    if (parent != null) {
      while (parent.firstElementChild != addSignatureToolbarButton) {
        parent.firstElementChild!.remove();
      }
    }
    _loadSignaturesPromise = null;
    await loadSignatures(/* reload = */ true);
  }

  @override
  void getSignature({
    required AnnotationEditorUIManager uiManager,
    required AnnotationEditor editor,
  }) {
    unawaited(open(uiManager: uiManager, editor: editor));
  }

  static Future<SignatureCompressionData?> _decompress(Object? signature) {
    final signatureData = signature is Map ? signature['signatureData'] : null;
    return SignatureExtractor.decompressSignature(
      signatureData is String ? signatureData : '',
    );
  }

  /// Load the saved signatures and add them in the toolbar.
  ///
  /// The first call of `loadSignatures()` only starts loading the signatures;
  /// with [reload], the toolbar is (re)filled.
  @override
  Future<void> loadSignatures([bool reload = false]) async {
    final addSignatureToolbarButton = _addSignatureToolbarButton;
    if (addSignatureToolbarButton == null ||
        (!reload && addSignatureToolbarButton.previousElementSibling != null)) {
      return;
    }

    if (_loadSignaturesPromise == null) {
      // The first call of loadSignatures() starts loading the signatures.
      // The second one will wait until the signatures are loaded in the DOM.
      _loadSignaturesPromise = _signatureStorage.getAll().then(
            (Map<String, Object?> signatures) async => (
              signatures,
              await Future.wait([
                for (final signature in signatures.values)
                  _decompress(signature),
              ]),
            ),
          );
      if (!reload) {
        return;
      }
    }
    final (signatures, signaturesData) = await _loadSignaturesPromise!;
    _loadSignaturesPromise = null;

    var i = 0;
    for (final MapEntry(key: uuid, value: signature) in signatures.entries) {
      // The cached signatures map may have grown since the data were
      // decompressed (upstream gets `undefined` here).
      final data = i < signaturesData.length ? signaturesData[i] : null;
      i++;
      if (data == null) {
        continue;
      }
      final description = signature is Map ? signature['description'] : null;
      _addToolbarButton(
        SignatureLines(
          curves: [for (final points in data.outlines) SignatureCurve(points)],
          thickness: data.thickness,
          width: data.width,
          height: data.height,
        ),
        data.areContours,
        uuid,
        description is String ? description : '',
      );
    }
  }

  @override
  Future<web.HTMLElement> renderEditButton(AnnotationEditor editor) async {
    final button =
        web.document.createElement('button') as web.HTMLButtonElement;
    button.classList
      ..add('altText')
      ..add('editDescription');
    button.tabIndex = 0;
    final description = editor is SignatureEditor ? editor.description : null;
    if (description != null && description.isNotEmpty) {
      button.title = description;
    }
    final span = web.document.createElement('span');
    button.append(span);
    span.setAttribute(
      'data-l10n-id',
      'pdfjs-editor-add-signature-edit-button-label',
    );
    _listen(
      button,
      'click',
      ((web.Event _) {
        if (editor is SignatureEditor) {
          unawaited(_editDescriptionDialog.open(editor));
        }
      }).toJS,
      passive: true,
    );
    return button;
  }

  /// Open the dialog to create a signature for [editor] (a
  /// [SignatureEditor]).
  Future<void> open({
    required AnnotationEditorUIManager uiManager,
    required AnnotationEditor editor,
  }) async {
    _tabsToAltText ??= {
      for (final name in _tabButtons.keys) name: _TabAltText(),
    };
    _uiManager = uiManager;
    _currentEditor = editor as SignatureEditor;
    uiManager.removeEditListeners();

    final isStorageFull = _isStorageFull = await _signatureStorage.isFull();
    _saveContainer.classList.toggle('fullStorage', isStorageFull);
    _saveCheckbox.checked = !isStorageFull;

    await _overlayManager.open(_dialog);

    final tabType = _tabButtons['type']!;
    tabType.focus();
    tabType.click();
  }

  void _cancel() {
    _finish();
  }

  void _finish() {
    unawaited(_overlayManager.closeIfActive(_dialog));
  }

  void _close() {
    final currentEditor = _currentEditor;
    if (currentEditor != null && currentEditor.drawId == null) {
      currentEditor.remove();
    }
    _uiManager?.addEditListeners();
    _currentTabAC?.abort();
    _currentTabAC = null;
    _uiManager = null;
    _currentEditor = null;

    _resetCommon();
    for (final name in _tabButtons.keys) {
      _resetTab(name);
    }
    _disableButtons(false);
    _currentTab = null;
    _tabsToAltText = null;
  }

  Future<void> _add() async {
    final type = _currentTab;
    final data = switch (type) {
      'type' => _getOutlineForType(),
      'draw' => _getOutlineForDraw(),
      'image' => _extractedSignatureData,
      _ => null,
    };
    final currentEditor = _currentEditor;
    if (data == null || currentEditor == null) {
      // Upstream throws here (the add button is disabled when there's nothing
      // to add): the dialog stays open.
      web.console.warn('SignatureManager.add: no signature data.'.toJS);
      return;
    }
    String? uuid;
    final description = _description.value;
    if (_saveCheckbox.checked) {
      final SignatureOutlineData(
        :newCurves,
        :areContours,
        :thickness,
        :width,
        :height,
      ) = data;
      final signatureData = await SignatureExtractor.compressSignature(
        SignatureCompressionData(
          outlines: newCurves,
          areContours: areContours,
          thickness: thickness,
          width: width,
          height: height,
        ),
      );
      uuid = await _signatureStorage.create(<String, Object?>{
        'description': description,
        'signatureData': signatureData,
      });
      if (uuid != null) {
        _addToolbarButton(
          SignatureLines(
            curves: [for (final points in newCurves) SignatureCurve(points)],
            thickness: thickness,
            width: width,
            height: height,
          ),
          areContours,
          uuid,
          description,
        );
      } else {
        web.console.warn(
          'SignatureManager.add: cannot save the signature.'.toJS,
        );
      }
    }

    final altText = _tabsToAltText?[type];
    _reportTelemetry({
      'type': 'signature',
      'action': 'pdfjs.signature.created',
      'data': {
        'type': type,
        'saved': uuid != null,
        'savedCount': await _signatureStorage.size(),
        'descriptionChanged': description != altText?.defaultValue,
      },
    });

    currentEditor.addSignature(
      data,
      _defaultHeightInPage,
      _description.value,
      uuid,
    );

    _finish();
  }

  @override
  void destroy() {
    _uiManager = null;
    _finish();
  }
}

class _EditDescriptionDialog {
  SignatureEditor? _currentEditor;

  String? _previousDescription;

  final web.HTMLInputElement _description;

  final web.HTMLDialogElement _dialog;

  final OverlayManager _overlayManager;

  final web.SVGSVGElement _signatureSVG;

  AnnotationEditorUIManager? _uiManager;

  _EditDescriptionDialog(
    EditSignatureElements elements,
    OverlayManager overlayManager,
  )   : _description =
            elements.description.firstElementChild! as web.HTMLInputElement,
        _signatureSVG = elements.editSignatureView,
        _dialog = elements.dialog,
        _overlayManager = overlayManager {
    final descriptionInput = _description;
    final dialog = elements.dialog;
    final updateButton = elements.updateButton;
    final editSignatureView = elements.editSignatureView;

    _listen(dialog, 'close', ((web.Event _) => _close()).toJS);
    _listen(
      dialog,
      'contextmenu',
      ((web.Event e) {
        if (e.target != _description) {
          e.preventDefault();
        }
      }).toJS,
    );
    _listen(
      elements.cancelButton,
      'click',
      ((web.Event _) => _cancel()).toJS,
    );
    _listen(
      updateButton,
      'click',
      ((web.Event _) => _update()).toJS,
    );

    final clearDescription =
        elements.description.lastElementChild! as web.HTMLButtonElement;
    _listen(
      clearDescription,
      'click',
      ((web.Event _) {
        descriptionInput.value = '';
        clearDescription.disabled = true;
        updateButton.disabled = _previousDescription == '';
      }).toJS,
    );
    _listen(
      descriptionInput,
      'input',
      ((web.Event _) {
        final value = descriptionInput.value;
        clearDescription.disabled = value == '';
        updateButton.disabled = value == _previousDescription;
        editSignatureView.setAttribute('aria-label', value);
      }).toJS,
      passive: true,
    );

    unawaited(overlayManager.register(dialog));
  }

  Future<void> open(SignatureEditor editor) async {
    final uiManager = _uiManager = editor.uiManager;
    _currentEditor = editor;
    _previousDescription = editor.description;
    _description.value = editor.description ?? '';
    _description.dispatchEvent(web.Event('input'));
    uiManager.removeEditListeners();
    final (:areContours, :outline) = editor.getSignaturePreview();
    if (outline != null) {
      final svgFactory = DOMSVGFactory();
      final path = svgFactory.createElement('path');
      _signatureSVG.append(path);
      _signatureSVG.setAttribute('viewBox', outline.viewBox);
      path.setAttribute('d', outline.toSVGPath());
      if (areContours) {
        path.classList.add('contours');
      }
    }

    await _overlayManager.open(_dialog);
  }

  void _update() {
    // The description has been changed because the button isn't disabled.
    _currentEditor?.reportTelemetry({
      'action': 'pdfjs.signature.edit_description',
      'data': {
        'hasBeenChanged': true,
      },
    });
    _currentEditor?.description = _description.value;
    _finish();
  }

  void _cancel() {
    _currentEditor?.reportTelemetry({
      'action': 'pdfjs.signature.edit_description',
      'data': {
        'hasBeenChanged': false,
      },
    });
    _finish();
  }

  void _finish() {
    unawaited(_overlayManager.closeIfActive(_dialog));
  }

  void _close() {
    _uiManager?.addEditListeners();
    _uiManager = null;
    _currentEditor = null;
    _signatureSVG.firstElementChild?.remove();
  }
}
