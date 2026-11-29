// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/toolbar.js`.
library;

import 'package:web/web.dart' as web;

import 'alt_text.dart';
import 'color_picker.dart';
import 'comment.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'tools.dart';

/// One entry of `AnnotationEditor.toolbarButtons`: the button name
/// (`colorPicker`, `altText`, `editSignature`, `comment`, `delete`) and the
/// associated tool ([EditorColorPicker], [AltText], [EditorSignatureManager],
/// [Comment] or `null`).
typedef EditorToolbarButton = (String name, Object? tool);

class EditorToolbar {
  web.HTMLDivElement? _toolbar;

  EditorColorPicker? _colorPicker;

  final AnnotationEditor _editor;

  web.HTMLDivElement? _buttons;

  AltText? _altText;

  Comment? _comment;

  web.HTMLDivElement? _commentButtonDivider;

  web.HTMLElement? _signatureDescriptionButton;

  static const Map<String, String> _l10nRemove = {
    'freetext': 'pdfjs-editor-remove-freetext-button',
    'highlight': 'pdfjs-editor-remove-highlight-button',
    'ink': 'pdfjs-editor-remove-ink-button',
    'stamp': 'pdfjs-editor-remove-stamp-button',
    'signature': 'pdfjs-editor-remove-signature-button',
  };

  EditorToolbar(AnnotationEditor editor) : _editor = editor;

  web.HTMLDivElement render() {
    final editToolbar =
        _toolbar = web.document.createElement('div') as web.HTMLDivElement;
    editToolbar.classList
      ..add('editToolbar')
      ..add('hidden');
    editToolbar.setAttribute('role', 'toolbar');

    final signal = _editor.uiManager.signal;
    if (signal != null && !signal.aborted) {
      addDomListener(editToolbar, 'contextmenu', noContextMenu, signal: signal);
      addDomListener(editToolbar, 'pointerdown', _pointerDown, signal: signal);
    }

    final buttons =
        _buttons = web.document.createElement('div') as web.HTMLDivElement;
    buttons.className = 'buttons';
    editToolbar.append(buttons);

    final position = _editor.toolbarPosition;
    if (position != null) {
      final style = editToolbar.style;
      final x =
          _editor.uiManager.direction == 'ltr' ? 1 - position[0] : position[0];
      style.insetInlineEnd = '${100 * x}%';
      style.top =
          'calc(${100 * position[1]}% + var(--editor-toolbar-vert-offset))';
    }

    return editToolbar;
  }

  web.HTMLDivElement? get div => _toolbar;

  static void _pointerDown(web.Event e) {
    e.stopPropagation();
  }

  void _focusIn(web.Event e) {
    _editor.focusEventsAllowed = false;
    stopEvent(e);
  }

  void _focusOut(web.Event e) {
    _editor.focusEventsAllowed = true;
    stopEvent(e);
  }

  bool _addListenersToElement(web.Element element) {
    // If we're clicking on a button with the keyboard or with
    // the mouse, we don't want to trigger any focus events on
    // the editor.
    final signal = _editor.uiManager.signal;
    if (signal == null || signal.aborted) {
      return false;
    }
    addDomListener(element, 'focusin', _focusIn, capture: true, signal: signal);
    addDomListener(
      element,
      'focusout',
      _focusOut,
      capture: true,
      signal: signal,
    );
    addDomListener(element, 'contextmenu', noContextMenu, signal: signal);
    return true;
  }

  void hide() {
    _toolbar?.classList.add('hidden');
    _colorPicker?.hideDropdown();
  }

  void show() {
    _toolbar?.classList.remove('hidden');
    _altText?.shown();
    _comment?.shown();
  }

  void addDeleteButton() {
    final editorType = _editor.editorType;
    final uiManager = _editor.uiManager;

    final button =
        web.document.createElement('button') as web.HTMLButtonElement;
    button.classList
      ..add('basic')
      ..add('deleteButton');
    button.tabIndex = 0;
    final l10nId = _l10nRemove[editorType];
    if (l10nId != null) {
      button.setAttribute('data-l10n-id', l10nId);
    }
    if (_addListenersToElement(button)) {
      addDomListener(
        button,
        'click',
        (_) {
          uiManager.delete();
        },
        signal: uiManager.signal,
      );
    }
    _buttons!.append(button);
  }

  web.HTMLDivElement get _divider {
    final divider = web.document.createElement('div') as web.HTMLDivElement;
    divider.className = 'divider';
    return divider;
  }

  Future<void> addAltText(AltText altText) async {
    final button = await altText.render();
    _addListenersToElement(button);
    _buttons!
      ..append(button)
      ..append(_divider);
    _altText = altText;
  }

  void addComment(Comment comment, [web.Element? beforeElement]) {
    if (_comment != null) {
      return;
    }
    final button = comment.renderForToolbar();
    if (button == null) {
      return;
    }
    _addListenersToElement(button);
    final divider = _commentButtonDivider = _divider;
    final buttons = _buttons!;
    if (beforeElement == null) {
      buttons
        ..append(button)
        ..append(divider);
    } else {
      buttons.insertBefore(button, beforeElement);
      buttons.insertBefore(divider, beforeElement);
    }
    _comment = comment;
    comment.toolbar = this;
  }

  void addColorPicker(EditorColorPicker colorPicker) {
    if (_colorPicker != null) {
      return;
    }
    _colorPicker = colorPicker;
    final button = colorPicker.renderButton();
    _addListenersToElement(button);
    _buttons!
      ..append(button)
      ..append(_divider);
  }

  Future<void> addEditSignatureButton(
    EditorSignatureManager signatureManager,
  ) async {
    final button = _signatureDescriptionButton =
        await signatureManager.renderEditButton(_editor);
    _addListenersToElement(button);
    _buttons!
      ..append(button)
      ..append(_divider);
  }

  void removeButton(String name) {
    switch (name) {
      case 'comment':
        _comment?.removeToolbarCommentButton();
        _comment = null;
        _commentButtonDivider?.remove();
        _commentButtonDivider = null;
    }
  }

  Future<void> addButton(String name, [Object? tool]) async {
    switch (name) {
      case 'colorPicker':
        if (tool is EditorColorPicker) {
          addColorPicker(tool);
        }
      case 'altText':
        if (tool is AltText) {
          await addAltText(tool);
        }
      case 'editSignature':
        if (tool is EditorSignatureManager) {
          await addEditSignatureButton(tool);
        }
      case 'delete':
        addDeleteButton();
      case 'comment':
        if (tool is Comment) {
          addComment(tool);
        }
    }
  }

  Future<void> addButtonBefore(
    String name,
    Object? tool,
    String beforeSelector,
  ) async {
    if (tool == null && name == 'comment') {
      return;
    }
    final beforeElement = _buttons?.querySelector(beforeSelector);
    if (beforeElement == null) {
      return;
    }
    if (name == 'comment' && tool is Comment) {
      addComment(tool, beforeElement);
    }
  }

  void updateEditSignatureButton(String description) {
    _signatureDescriptionButton?.title = description;
  }

  void remove() {
    _toolbar?.remove();
    _colorPicker?.destroy();
    _colorPicker = null;
  }
}

class FloatingToolbar {
  web.HTMLDivElement? _buttons;

  web.HTMLDivElement? _toolbar;

  final AnnotationEditorUIManager _uiManager;

  FloatingToolbar(AnnotationEditorUIManager uiManager) : _uiManager = uiManager;

  web.HTMLDivElement _render() {
    final editToolbar =
        _toolbar = web.document.createElement('div') as web.HTMLDivElement;
    editToolbar.className = 'editToolbar';
    editToolbar.setAttribute('role', 'toolbar');

    final signal = _uiManager.signal;
    if (signal != null && !signal.aborted) {
      addDomListener(editToolbar, 'contextmenu', noContextMenu, signal: signal);
    }

    final buttons =
        _buttons = web.document.createElement('div') as web.HTMLDivElement;
    buttons.className = 'buttons';
    editToolbar.append(buttons);

    if (_uiManager.hasCommentManager()) {
      _makeButton(
        'commentButton',
        'pdfjs-comment-floating-button',
        'pdfjs-comment-floating-button-label',
        () {
          _uiManager.commentSelection('floating_button');
        },
      );
    }

    _makeButton(
      'highlightButton',
      'pdfjs-highlight-floating-button1',
      'pdfjs-highlight-floating-button-label',
      () {
        _uiManager.highlightSelection('floating_button');
      },
    );

    return editToolbar;
  }

  /// Visible for testing: position of the toolbar for the given [boxes].
  static List<double> getLastPoint(List<SelectionBox> boxes, bool isLTR) {
    var lastY = 0.0;
    var lastX = 0.0;
    for (final box in boxes) {
      final y = box.y + box.height;
      if (y < lastY) {
        continue;
      }
      final x = box.x + (isLTR ? box.width : 0);
      if (y > lastY) {
        lastX = x;
        lastY = y;
        continue;
      }
      if (isLTR) {
        if (x > lastX) {
          lastX = x;
        }
      } else if (x < lastX) {
        lastX = x;
      }
    }
    return [isLTR ? 1 - lastX : lastX, lastY];
  }

  void show(web.Element parent, List<SelectionBox> boxes, bool isLTR) {
    final point = getLastPoint(boxes, isLTR);
    final toolbar = _toolbar ??= _render();
    parent.append(toolbar);
    final style = toolbar.style;
    style.insetInlineEnd = '${100 * point[0]}%';
    style.top = 'calc(${100 * point[1]}% + var(--editor-toolbar-vert-offset))';
  }

  void hide() {
    _toolbar?.remove();
  }

  void _makeButton(
    String buttonClass,
    String l10nId,
    String labelL10nId,
    void Function() clickHandler,
  ) {
    final button =
        web.document.createElement('button') as web.HTMLButtonElement;
    button.classList
      ..add('basic')
      ..add(buttonClass);
    button.tabIndex = 0;
    button.setAttribute('data-l10n-id', l10nId);
    final span = web.document.createElement('span') as web.HTMLSpanElement;
    button.append(span);
    span.className = 'visuallyHidden';
    span.setAttribute('data-l10n-id', labelL10nId);
    final signal = _uiManager.signal;
    if (signal != null && !signal.aborted) {
      addDomListener(button, 'contextmenu', noContextMenu, signal: signal);
      addDomListener(button, 'click', (_) => clickHandler(), signal: signal);
    }
    _buttons!.append(button);
  }
}
