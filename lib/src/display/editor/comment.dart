// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/comment.js`.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'toolbar.dart';

/// The data of a comment (upstream returns plain objects).
///
/// [richText] is the rich text structure coming from the PDF (opaque here).
/// [color] and [opacity] are only set by `AnnotationEditor.comment`.
class EditorCommentData {
  final String? text;
  final Object? richText;
  final DateTime? date;
  final bool deleted;
  final List<int>? color;
  final double? opacity;

  const EditorCommentData({
    this.text,
    this.richText,
    this.date,
    this.deleted = false,
    this.color,
    this.opacity,
  });

  @override
  String toString() =>
      'EditorCommentData(text: $text, deleted: $deleted, date: $date)';
}

class Comment {
  web.HTMLButtonElement? _commentStandaloneButton;

  web.HTMLButtonElement? _commentToolbarButton;

  bool _commentWasFromKeyBoard = false;

  AnnotationEditor? _editor;

  String? _initialText;

  Object? _richText;

  String? _text;

  DateTime? _date;

  bool _deleted = false;

  List<double>? _popupPosition;

  /// Set by [EditorToolbar.addComment].
  EditorToolbar? toolbar;

  Comment(AnnotationEditor editor) : _editor = editor;

  AnnotationEditor get _ed => _editor!;

  web.HTMLButtonElement? renderForToolbar() {
    final button = _commentToolbarButton =
        web.document.createElement('button') as web.HTMLButtonElement;
    button.className = 'comment';
    return _render(button, false);
  }

  web.HTMLButtonElement? renderForStandalone() {
    final button = _commentStandaloneButton =
        web.document.createElement('button') as web.HTMLButtonElement;
    button.className = 'annotationCommentButton';

    final position = _ed.commentButtonPosition;
    if (position != null) {
      final style = button.style;
      final x =
          _ed.uiManager.direction == 'ltr' ? 1 - position[0] : position[0];
      style.insetInlineEnd = 'calc(${100 * x}% - var(--comment-button-dim))';
      style.top = 'calc(${100 * position[1]}% - var(--comment-button-dim))';
      final color = _ed.commentButtonColor;
      if (color != null) {
        style.backgroundColor = color;
      }
    }

    return _render(button, true);
  }

  void focusButton() {
    Timer(Duration.zero, () {
      (_commentStandaloneButton ?? _commentToolbarButton)?.focus();
    });
  }

  void onUpdatedColor() {
    final button = _commentStandaloneButton;
    if (button == null) {
      return;
    }
    final color = _ed.commentButtonColor;
    if (color != null) {
      button.style.backgroundColor = color;
    }
    _ed.uiManager.updatePopupColor(_ed);
  }

  double get commentButtonWidth =>
      (_commentStandaloneButton?.getBoundingClientRect().width ?? 0) /
      _ed.parent!.boundingClientRect.width;

  List<double>? get commentPopupPositionInLayer {
    final popupPosition = _popupPosition;
    if (popupPosition != null) {
      return popupPosition;
    }
    final button = _commentStandaloneButton;
    if (button == null) {
      return null;
    }
    final rect = button.getBoundingClientRect();
    final parentRect = _ed.parent!.boundingClientRect;
    return [
      (rect.x - parentRect.x) / parentRect.width,
      (rect.y + rect.height - parentRect.y) / parentRect.height,
    ];
  }

  set commentPopupPositionInLayer(List<double>? pos) {
    _popupPosition = pos;
  }

  bool hasDefaultPopupPosition() => _popupPosition == null;

  void removeStandaloneCommentButton() {
    _commentStandaloneButton?.remove();
    _commentStandaloneButton = null;
  }

  void removeToolbarCommentButton() {
    _commentToolbarButton?.remove();
    _commentToolbarButton = null;
  }

  void setCommentButtonStates(
      {required bool selected, required bool hasPopup}) {
    final button = _commentStandaloneButton;
    if (button == null) {
      return;
    }
    button.classList.toggle('selected', selected);
    button.ariaExpanded = '$hasPopup';
  }

  web.HTMLButtonElement? _render(
    web.HTMLButtonElement comment,
    bool isStandalone,
  ) {
    final uiManager = _ed.uiManager;
    if (!uiManager.hasCommentManager()) {
      return null;
    }

    comment.tabIndex = 0;
    comment.ariaHasPopup = 'dialog';

    if (isStandalone) {
      comment.setAttribute('aria-controls', 'commentPopup');
      comment.setAttribute('data-l10n-id', 'pdfjs-show-comment-button');
    } else {
      final dialog = uiManager.getCommentDialogElement();
      (comment as JSObject)['ariaControlsElements'] =
          <web.HTMLElement?>[dialog].toJS;
      comment.setAttribute('data-l10n-id', 'pdfjs-editor-add-comment-button');
    }

    final signal = uiManager.signal;
    if (signal == null || signal.aborted) {
      return comment;
    }

    addDomListener(comment, 'contextmenu', noContextMenu, signal: signal);
    if (isStandalone) {
      addDomListener(
        comment,
        'focusin',
        (e) {
          _ed.focusEventsAllowed = false;
          stopEvent(e);
        },
        capture: true,
        signal: signal,
      );
      addDomListener(
        comment,
        'focusout',
        (e) {
          _ed.focusEventsAllowed = true;
          stopEvent(e);
        },
        capture: true,
        signal: signal,
      );
    }
    addDomListener(
      comment,
      'pointerdown',
      (event) => event.stopPropagation(),
      signal: signal,
    );

    void onClick(web.Event event) {
      event.preventDefault();
      if (comment == _commentToolbarButton) {
        edit();
      } else {
        _ed.toggleComment(/* isSelected = */ true);
      }
    }

    addDomListener(comment, 'click', onClick, capture: true, signal: signal);
    addDomListener(
      comment,
      'keydown',
      (event) {
        if (event.target == comment &&
            (event as web.KeyboardEvent).key == 'Enter') {
          _commentWasFromKeyBoard = true;
          onClick(event);
        }
      },
      signal: signal,
    );

    addDomListener(
      comment,
      'pointerenter',
      (_) {
        _ed.toggleComment(/* isSelected = */ false, /* visibility = */ true);
      },
      signal: signal,
    );
    addDomListener(
      comment,
      'pointerleave',
      (_) {
        _ed.toggleComment(/* isSelected = */ false, /* visibility = */ false);
      },
      signal: signal,
    );

    return comment;
  }

  void edit([Map<String, Object?> options = const {}]) {
    final position = commentPopupPositionInLayer;
    double posX, posY;
    if (position != null) {
      posX = position[0];
      posY = position[1];
    } else {
      // The position is in the editor coordinates.
      final buttonPosition = _ed.commentButtonPosition ?? const [0.0, 0.0];
      posX = _ed.x + buttonPosition[0] * _ed.width;
      posY = _ed.y + buttonPosition[1] * _ed.height;
    }
    final parentDimensions = _ed.parent!.boundingClientRect;
    _ed.uiManager.editComment(
      _ed,
      parentDimensions.x + posX * parentDimensions.width,
      parentDimensions.y + posY * parentDimensions.height,
      CommentDialogOptions(
        parentDimensions: parentDimensions,
        extra: options,
      ),
    );
  }

  void finish() {
    final button = _commentToolbarButton;
    if (button == null) {
      return;
    }
    button.focus(web.FocusOptions(focusVisible: _commentWasFromKeyBoard));
    _commentWasFromKeyBoard = false;
  }

  bool isDeleted() => _deleted || _text == '';

  bool isEmpty() => _text == null;

  bool hasBeenEdited() => isDeleted() || _text != _initialText;

  EditorCommentData serialize() => data;

  EditorCommentData get data => EditorCommentData(
        text: _text,
        richText: _richText,
        date: _date,
        deleted: isDeleted(),
      );

  /// Set the comment data (upstream `set data(text)`; renamed because the
  /// getter returns an [EditorCommentData]).
  void setData(String? text) {
    if (text != _text) {
      _richText = null;
    }
    if (text == null) {
      _text = '';
      _deleted = true;
      return;
    }
    _text = text;
    _date = DateTime.now();
    _deleted = false;
  }

  /// Restore the comment data (used for undo).
  void restoreData(EditorCommentData data) {
    _text = data.text;
    _richText = data.richText;
    _date = data.date;
    _deleted = false;
  }

  void setInitialText(String? text, [Object? richText]) {
    _initialText = text;
    setData(text);
    _date = null;
    _richText = richText;
  }

  void shown() {}

  void destroy() {
    _commentToolbarButton?.remove();
    _commentToolbarButton = null;
    _commentStandaloneButton?.remove();
    _commentStandaloneButton = null;
    _text = '';
    _richText = null;
    _date = null;
    _editor = null;
    _commentWasFromKeyBoard = false;
    _deleted = false;
  }
}
