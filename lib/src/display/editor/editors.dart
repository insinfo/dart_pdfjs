// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// The concrete annotation editors and their registration.
///
/// Upstream `AnnotationEditorLayer` imports the editors and lists them in
/// `#editorTypes`; here they're registered once with
/// [registerDefaultEditorTypes].
library;

import 'annotation_editor_layer.dart';
import 'freetext.dart';
import 'highlight.dart';
import 'ink.dart';
import 'signature.dart';
import 'stamp.dart';

export 'draw.dart' show DrawingEditor, DrawingEditorClass, DrawingOptions;
export 'freetext.dart' show FreeTextEditor, FreeTextEditorClass;
export 'highlight.dart' show HighlightEditor, HighlightEditorClass;
export 'ink.dart' show InkDrawingOptions, InkEditor, InkEditorClass;
export 'signature.dart'
    show
        DrawnSignatureOptions,
        SignatureCreationData,
        SignatureEditor,
        SignatureEditorClass,
        SignatureOptions;
export 'stamp.dart' show StampEditor, StampEditorClass;

/// Register the editor types of PDF.js in the upstream order (FreeText, Ink,
/// Stamp, Highlight, Signature).
///
/// It must be called before the first [AnnotationEditorLayer] is created; it
/// can be called several times.
void registerDefaultEditorTypes() {
  final registered = AnnotationEditorLayer.editorTypes.toSet();
  for (final editorClass in [
    FreeTextEditorClass.instance,
    InkEditorClass.instance,
    StampEditorClass.instance,
    HighlightEditorClass.instance,
    SignatureEditorClass.instance,
  ]) {
    if (!registered.contains(editorClass)) {
      AnnotationEditorLayer.registerEditorType(editorClass);
    }
  }
}
