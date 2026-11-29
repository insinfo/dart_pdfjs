// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Typed integration surface between the annotation editors and the viewer.
///
/// PDF.js passes viewer objects (event bus, l10n, alt-text/comment/signature
/// managers, undo bar, text accessibility manager, annotation layer, ...) to
/// the editors and relies on duck typing. In Dart those collaborators are
/// described by the interfaces below; the viewer (`example/src/`) provides the
/// implementations.
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../annotation_storage.dart';
import '../filter_factory.dart';
import 'comment.dart';
import 'editor.dart';
import 'tools.dart';

/// Listener registered on an [EditorEventBus].
typedef EditorEventListener = void Function(Object? data);

/// The subset of the viewer `EventBus` used by the editors.
///
/// The signatures match `example/src/event_utils.dart`'s `EventBus`
/// (`internalOn` is PDF.js' `_on`, `internalOff` is `_off`). Event payloads
/// are `Map<String, Object?>` instances, as in the viewer.
abstract interface class EditorEventBus {
  void internalOn(
    String eventName,
    EditorEventListener listener, {
    bool external = false,
    bool once = false,
    web.AbortSignal? signal,
  });

  void internalOff(String eventName, EditorEventListener listener);

  void dispatch(String eventName, [Object? data]);
}

/// Minimal [EditorEventBus] implementation, useful for embedders that don't
/// use the viewer event bus and for tests.
///
/// Internal listeners run before external ones, as in the viewer `EventBus`.
class SimpleEditorEventBus implements EditorEventBus {
  final Map<String, List<_Listener>> _listeners = {};

  @override
  void internalOn(
    String eventName,
    EditorEventListener listener, {
    bool external = false,
    bool once = false,
    web.AbortSignal? signal,
  }) {
    if (signal != null && signal.aborted) {
      return;
    }
    final record = _Listener(listener, external, once);
    (_listeners[eventName] ??= []).add(record);
    if (signal != null) {
      signal.addEventListener(
        'abort',
        ((web.Event _) => internalOff(eventName, listener)).toJS,
      );
    }
  }

  @override
  void internalOff(String eventName, EditorEventListener listener) {
    final listeners = _listeners[eventName];
    if (listeners == null) {
      return;
    }
    listeners.removeWhere((record) => identical(record.listener, listener));
    if (listeners.isEmpty) {
      _listeners.remove(eventName);
    }
  }

  @override
  void dispatch(String eventName, [Object? data]) {
    final listeners = _listeners[eventName];
    if (listeners == null || listeners.isEmpty) {
      return;
    }
    final external = <EditorEventListener>[];
    for (final record in List<_Listener>.of(listeners)) {
      if (record.once) {
        internalOff(eventName, record.listener);
      }
      if (record.external) {
        external.add(record.listener);
      } else {
        record.listener(data);
      }
    }
    for (final listener in external) {
      listener(data);
    }
  }
}

class _Listener {
  final EditorEventListener listener;
  final bool external;
  final bool once;

  _Listener(this.listener, this.external, this.once);
}

/// `web/l10n.js` subset used by the editors.
abstract interface class EditorL10n {
  Future<String?> get(
    String id, {
    Map<String, dynamic>? args,
    String? fallback,
  });
}

/// `web/alt_text_manager.js` / `web/new_alt_text_manager.js`.
abstract interface class EditorAltTextManager {
  void editAltText(
    AnnotationEditorUIManager uiManager,
    AnnotationEditor editor,
    bool firstTime,
  );

  void destroy();
}

/// Options forwarded to [EditorCommentManager.showDialog].
class CommentDialogOptions {
  final web.DOMRect? parentDimensions;
  final Map<String, Object?> extra;

  const CommentDialogOptions({
    this.parentDimensions,
    this.extra = const {},
  });
}

/// `web/comment_manager.js`.
abstract interface class EditorCommentManager {
  void setSidebarUiManager(AnnotationEditorUIManager uiManager);

  void showDialog(
    AnnotationEditorUIManager uiManager,
    AnnotationEditor editor,
    double posX,
    double posY,
    CommentDialogOptions options,
  );

  void updateComment(Map<String, Object?> data);

  void updatePopupColor(AnnotationEditor editor);

  void removeComments(List<String> uids);

  void toggleCommentPopup(
    AnnotationEditor? editor,
    bool? isSelected,
    bool? visibility,
  );

  /// Returns a CSS color for the comment button (or `null`).
  String? makeCommentColor(List<int> color, double? opacity);

  web.HTMLElement? get dialogElement;

  void showSidebar(List<Map<String, Object?>> allComments);

  void hideSidebar();

  void destroyPopup();

  void destroy();
}

/// `web/signature_manager.js`.
abstract interface class EditorSignatureManager {
  void getSignature({
    required AnnotationEditorUIManager uiManager,
    required AnnotationEditor editor,
  });

  Future<void> loadSignatures();

  Future<web.HTMLElement> renderEditButton(AnnotationEditor editor);

  void destroy();
}

/// `web/editor_undo_bar.js`.
///
/// `messageData` is either an editor type name (`"freetext"`, `"comment"`,
/// ...) or the number of deleted editors.
abstract interface class EditorUndoBarDelegate {
  void show(void Function() undoAction, Object messageData);

  void hide();

  void destroy();
}

/// `web/firefoxcom.js` `MLManager` (only stored by the UI manager; the
/// concrete stamp editor uses it).
abstract interface class EditorMLManager {
  /// Whether the ML service [name] (e.g. `"altText"`) is enabled.
  Future<bool> isEnabledFor(String name);

  /// Run the ML service: [data] is `{name, request: {data, width, height,
  /// channels}}`; the response has `output`, `error` or `cancel` entries
  /// (or is `null`).
  Future<Map<String, Object?>?> guess(Map<String, Object?> data);
}

/// An [EditableAnnotation] whose edited state can be reset
/// (`AnnotationElement.resetEdited`, used by the FreeText editor).
abstract interface class ResettableEditableAnnotation
    implements EditableAnnotation {
  void resetEdited();
}

/// An [EditableAnnotation] showing a canvas (`StampAnnotationElement`): the
/// stamp editor takes the canvas over when it's created from the annotation.
abstract interface class EditableCanvasAnnotation
    implements EditableAnnotation {
  /// The rendered canvas of the annotation, if any (upstream `data.canvas`;
  /// set it to `null` once taken).
  abstract web.HTMLCanvasElement? canvas;

  /// Upstream `data._hasNoCanvas`: set when the editor has been created
  /// before the canvas was rendered (see
  /// `AnnotationEditorUIManager.setMissingCanvas`).
  abstract bool hasNoCanvas;
}

/// `PDFDocumentProxy` subset used by the UI manager.
abstract interface class EditorPdfDocument {
  AnnotationStorage? get annotationStorage;

  BaseFilterFactory? get filterFactory;

  /// `PDFDocumentProxy.getAnnotationsByType`: annotation data objects
  /// (`id`, `popupRef`, `contentsObj`, ...) of the given types.
  Future<List<Map<String, Object?>>> getAnnotationsByType(Set<int> types);
}

/// `web/text_accessibility.js` subset used by the editor layer.
abstract interface class EditorAccessibilityManager {
  void removePointerInTextLayer(web.HTMLElement element);

  String? moveElementInDOM(
    web.HTMLElement container,
    web.HTMLElement element,
    web.HTMLElement contentElement, {
    required bool isRemovable,
  });
}

/// `web/struct_tree_layer_builder.js` subset used by the editors.
abstract interface class EditorStructTreeLayer {
  Future<Map<String, String>?> getAriaAttributes(String annotationId);
}

/// An annotation element (from the annotation layer) that can be edited.
///
/// `annotation_layer.js` exposes these through
/// `AnnotationLayer.getEditableAnnotations()`.
abstract interface class EditableAnnotation {
  /// The annotation data; `data['id']` is the annotation element id.
  Map<String, Object?> get data;

  /// The editor type able to edit this annotation
  /// (`AnnotationElement.annotationEditorType`).
  int? get annotationEditorType;

  web.HTMLElement get container;

  void show();

  void hide();

  void updateEdited({
    List<double>? rect,
    EditorCommentData? popup,
    bool deleted = false,
  });
}

/// A fake annotation element added to the annotation layer for a new editor.
abstract interface class FakeAnnotationElement {
  void updateEdited({
    List<double>? rect,
    EditorCommentData? popup,
  });

  void remove();
}

/// `annotation_layer.js` `AnnotationLayer` subset used by the editors.
abstract interface class EditorAnnotationLayer {
  Iterable<EditableAnnotation> getEditableAnnotations();

  EditableAnnotation? getEditableAnnotation(String id);

  void togglePointerEvents(bool enabled);

  void updateFakeAnnotations(List<AnnotationEditor> editors);

  FakeAnnotationElement? addFakeAnnotation(AnnotationEditor editor);
}

/// An ink annotation element (upstream `InkAnnotationElement.updateEdited`
/// also accepts the `thickness` and the `points` of the edited drawing).
abstract interface class EditableInkAnnotation implements EditableAnnotation {
  void updateEditedInk({
    List<double>? rect,
    double? thickness,
    List<List<double>>? points,
    EditorCommentData? popup,
  });
}
