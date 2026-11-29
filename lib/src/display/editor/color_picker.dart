// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/color_picker.js`.
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../../shared/util.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'tools.dart';

/// Common interface of [ColorPicker] and [BasicColorPicker], as used by the
/// editor toolbar.
abstract interface class EditorColorPicker {
  web.HTMLElement renderButton();

  void hideDropdown();

  void destroy();
}

/// ColorPicker class provides a color picker for the annotation editor.
/// It displays a dropdown with some predefined colors and allows the user
/// to select a color for the annotation.
class ColorPicker implements EditorColorPicker {
  web.HTMLButtonElement? _button;

  web.HTMLSpanElement? _buttonSwatch;

  late final String _defaultColor;

  web.HTMLDivElement? _dropdown;

  bool _dropdownWasFromKeyboard = false;

  bool _isMainColorPicker = false;

  AnnotationEditor? _editor;

  late final EditorEventBus _eventBus;

  web.AbortController? _openDropdownAC;

  late final AnnotationEditorUIManager _uiManager;

  static const Map<String, String> _l10nColor = {
    'blue': 'pdfjs-editor-colorpicker-blue',
    'green': 'pdfjs-editor-colorpicker-green',
    'pink': 'pdfjs-editor-colorpicker-pink',
    'red': 'pdfjs-editor-colorpicker-red',
    'yellow': 'pdfjs-editor-colorpicker-yellow',
  };

  static KeyboardManager<ColorPicker>? _keyboardManagerInstance;

  static KeyboardManager<ColorPicker> get keyboardManager =>
      _keyboardManagerInstance ??= KeyboardManager<ColorPicker>([
        KeyboardShortcut(
          ['Escape', 'mac+Escape'],
          (self, _) => self.hideDropdownFromKeyboard(),
        ),
        KeyboardShortcut(
          [' ', 'mac+ '],
          (self, e) => self.colorSelectFromKeyboard(e),
        ),
        KeyboardShortcut(
          ['ArrowDown', 'ArrowRight', 'mac+ArrowDown', 'mac+ArrowRight'],
          (self, e) => self.moveToNext(e),
        ),
        KeyboardShortcut(
          ['ArrowUp', 'ArrowLeft', 'mac+ArrowUp', 'mac+ArrowLeft'],
          (self, e) => self.moveToPrevious(e),
        ),
        KeyboardShortcut(
          ['Home', 'mac+Home'],
          (self, e) => self.moveToBeginning(e),
        ),
        KeyboardShortcut(
          ['End', 'mac+End'],
          (self, e) => self.moveToEnd(e),
        ),
      ]);

  /// Drop the cached keyboard manager (tests only).
  static void resetKeyboardManager() => _keyboardManagerInstance = null;

  ColorPicker(
      {AnnotationEditor? editor, AnnotationEditorUIManager? uiManager}) {
    if (editor != null) {
      _isMainColorPicker = false;
      _editor = editor;
    } else {
      _isMainColorPicker = true;
    }
    _uiManager = editor?.uiManager ?? uiManager!;
    _eventBus = _uiManager.eventBus;
    final editorColor = editor?.color;
    _defaultColor = (editorColor != null && editorColor.isNotEmpty)
        ? editorColor.toUpperCase()
        : (_uiManager.highlightColors?.values.firstOrNull ?? '#FFFF98');
  }

  @override
  web.HTMLButtonElement renderButton() {
    final button =
        _button = web.document.createElement('button') as web.HTMLButtonElement;
    button.className = 'colorPicker';
    button.tabIndex = 0;
    button.setAttribute('data-l10n-id', 'pdfjs-editor-colorpicker-button');
    button.ariaHasPopup = 'true';
    final editor = _editor;
    if (editor != null) {
      button.setAttribute('aria-controls', '${editor.id}_colorpicker_dropdown');
    }
    final signal = _uiManager.signal;
    addDomListener(button, 'click', _openDropdown, signal: signal);
    addDomListener(button, 'keydown', _keyDown, signal: signal);
    final swatch = _buttonSwatch =
        web.document.createElement('span') as web.HTMLSpanElement;
    swatch.className = 'swatch';
    swatch.ariaHidden = 'true';
    swatch.style.backgroundColor = _defaultColor;
    button.append(swatch);
    return button;
  }

  web.HTMLDivElement renderMainDropdown() {
    final dropdown = _dropdown = _getDropdownRoot();
    dropdown.ariaOrientation = 'horizontal';
    dropdown.setAttribute('aria-labelledby', 'highlightColorPickerLabel');

    return dropdown;
  }

  web.HTMLDivElement _getDropdownRoot() {
    final div = web.document.createElement('div') as web.HTMLDivElement;
    final signal = _uiManager.signal;
    addDomListener(div, 'contextmenu', noContextMenu, signal: signal);
    div.className = 'dropdown';
    div.role = 'listbox';
    div.ariaMultiSelectable = 'false';
    div.ariaOrientation = 'vertical';
    div.setAttribute('data-l10n-id', 'pdfjs-editor-colorpicker-dropdown');
    final editor = _editor;
    if (editor != null) {
      div.id = '${editor.id}_colorpicker_dropdown';
    }
    final colors = _uiManager.highlightColors ?? const <String, String>{};
    for (final MapEntry(key: name, value: color) in colors.entries) {
      final button =
          web.document.createElement('button') as web.HTMLButtonElement;
      button.tabIndex = 0;
      button.role = 'option';
      button.setAttribute('data-color', color);
      button.title = name;
      final l10nId = _l10nColor[name];
      if (l10nId != null) {
        button.setAttribute('data-l10n-id', l10nId);
      }
      final swatch = web.document.createElement('span') as web.HTMLSpanElement;
      button.append(swatch);
      swatch.className = 'swatch';
      swatch.style.backgroundColor = color;
      button.ariaSelected = '${color == _defaultColor}';
      addDomListener(
        button,
        'click',
        (event) => _colorSelect(color, event),
        signal: signal,
      );
      div.append(button);
    }

    addDomListener(div, 'keydown', _keyDown, signal: signal);

    return div;
  }

  void _colorSelect(String color, web.Event event) {
    event.stopPropagation();
    _eventBus.dispatch('switchannotationeditorparams', {
      'source': this,
      'type': AnnotationEditorParamsType.highlightColor,
      'value': color,
    });
    updateColor(color);
  }

  /// Upstream `_colorSelectFromKeyboard`.
  void colorSelectFromKeyboard(web.Event event) {
    if (event.target == _button) {
      _openDropdown(event);
      return;
    }
    final target = event.target as web.Element?;
    final color = target?.getAttribute('data-color');
    if (color == null || color.isEmpty) {
      return;
    }
    _colorSelect(color, event);
  }

  /// Upstream `_moveToNext`.
  void moveToNext(web.Event event) {
    if (!_isDropdownVisible) {
      _openDropdown(event);
      return;
    }
    if (event.target == _button) {
      (_dropdown!.firstElementChild as web.HTMLElement?)?.focus();
      return;
    }
    final next = (event.target as web.Node?)?.nextSibling;
    if (next != null && next.isA<web.HTMLElement>()) {
      (next as web.HTMLElement).focus();
    }
  }

  /// Upstream `_moveToPrevious`.
  void moveToPrevious(web.Event event) {
    if (event.target == _dropdown?.firstElementChild ||
        event.target == _button) {
      if (_isDropdownVisible) {
        hideDropdownFromKeyboard();
      }
      return;
    }
    if (!_isDropdownVisible) {
      _openDropdown(event);
    }
    final previous = (event.target as web.Node?)?.previousSibling;
    if (previous != null && previous.isA<web.HTMLElement>()) {
      (previous as web.HTMLElement).focus();
    }
  }

  /// Upstream `_moveToBeginning`.
  void moveToBeginning(web.Event event) {
    if (!_isDropdownVisible) {
      _openDropdown(event);
      return;
    }
    (_dropdown!.firstElementChild as web.HTMLElement?)?.focus();
  }

  /// Upstream `_moveToEnd`.
  void moveToEnd(web.Event event) {
    if (!_isDropdownVisible) {
      _openDropdown(event);
      return;
    }
    (_dropdown!.lastElementChild as web.HTMLElement?)?.focus();
  }

  void _keyDown(web.Event event) {
    ColorPicker.keyboardManager.exec(this, event as web.KeyboardEvent);
  }

  void _openDropdown(web.Event event) {
    if (_isDropdownVisible) {
      hideDropdown();
      return;
    }
    _dropdownWasFromKeyboard =
        event.isA<web.UIEvent>() && (event as web.UIEvent).detail == 0;

    if (_openDropdownAC == null) {
      final ac = _openDropdownAC = web.AbortController();

      addDomListener(
        web.window,
        'pointerdown',
        _pointerDown,
        signal: _uiManager.combinedSignal(ac),
      );
    }
    _button!.ariaExpanded = 'true';
    final dropdown = _dropdown;
    if (dropdown != null) {
      dropdown.classList.remove('hidden');
      return;
    }
    final root = _dropdown = _getDropdownRoot();
    _button!.append(root);
  }

  void _pointerDown(web.Event event) {
    if (_dropdown?.contains(event.target as web.Node?) ?? false) {
      return;
    }
    hideDropdown();
  }

  @override
  void hideDropdown() {
    _dropdown?.classList.add('hidden');
    _button?.ariaExpanded = 'false';
    _openDropdownAC?.abort();
    _openDropdownAC = null;
  }

  bool get _isDropdownVisible {
    final dropdown = _dropdown;
    return dropdown != null && !dropdown.classList.contains('hidden');
  }

  /// Upstream `_hideDropdownFromKeyboard`.
  void hideDropdownFromKeyboard() {
    if (_isMainColorPicker) {
      return;
    }
    if (!_isDropdownVisible) {
      // The user pressed Escape with no dropdown visible, so we must
      // unselect it.
      _editor?.unselect();
      return;
    }
    hideDropdown();
    _button!.focus(
      web.FocusOptions(
        preventScroll: true,
        focusVisible: _dropdownWasFromKeyboard,
      ),
    );
  }

  void updateColor(String color) {
    _buttonSwatch?.style.backgroundColor = color;
    final dropdown = _dropdown;
    if (dropdown == null) {
      return;
    }

    final i = (_uiManager.highlightColors?.values ?? const <String>[]).iterator;
    final children = dropdown.children;
    for (var index = 0; index < children.length; index++) {
      final child = children.item(index) as web.HTMLElement;
      final value = i.moveNext() ? i.current : null;
      child.ariaSelected = '${value == color.toUpperCase()}';
    }
  }

  @override
  void destroy() {
    _button?.remove();
    _button = null;
    _buttonSwatch = null;
    _dropdown?.remove();
    _dropdown = null;
  }
}

/// BasicColorPicker class provides a simple color picker.
/// It displays an input element (with type="color") that allows the user
/// to select a color for the annotation.
class BasicColorPicker implements EditorColorPicker {
  web.HTMLInputElement? _input;

  final AnnotationEditor _editor;

  final AnnotationEditorUIManager _uiManager;

  static const Map<String, String> _l10nColor = {
    'freetext': 'pdfjs-editor-color-picker-free-text-input',
    'ink': 'pdfjs-editor-color-picker-ink-input',
  };

  BasicColorPicker(AnnotationEditor editor)
      : _editor = editor,
        _uiManager = editor.uiManager;

  @override
  web.HTMLInputElement renderButton() {
    final existing = _input;
    if (existing != null) {
      return existing;
    }
    final editorType = _editor.editorType;
    final colorType = _editor.colorType;
    final color = _editor.color;
    final input =
        _input = web.document.createElement('input') as web.HTMLInputElement;
    input.type = 'color';
    input.value = (color == null || color.isEmpty) ? '#000000' : color;
    input.className = 'basicColorPicker';
    input.tabIndex = 0;
    final l10nId = _l10nColor[editorType];
    if (l10nId != null) {
      input.setAttribute('data-l10n-id', l10nId);
    }
    addDomListener(
      input,
      'input',
      (_) {
        if (colorType != null) {
          _uiManager.updateParams(colorType, input.value);
        }
      },
      signal: _uiManager.signal,
    );
    return input;
  }

  void update(String value) {
    _input?.value = value;
  }

  @override
  void destroy() {
    _input?.remove();
    _input = null;
  }

  @override
  void hideDropdown() {}
}
