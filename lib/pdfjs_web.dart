// Copyright 2026. Apache License 2.0.

/// Browser-only part of the public API: the DOM layers drawn over a rendered
/// page (annotations, text, XFA forms, drawings) and the annotation editor.
library;

export 'pdfjs.dart';
export 'src/display/annotation_layer.dart';
export 'src/display/draw_layer.dart' show DrawLayer;
export 'src/display/editor/alt_text.dart' show AltTextData;
export 'src/display/editor/annotation_editor_layer.dart'
    show AnnotationEditorLayer;
export 'src/display/editor/color_picker.dart' show ColorPicker;
export 'src/display/editor/comment.dart' show EditorCommentData;
export 'src/display/editor/drawers/signaturedraw.dart'
    show
        SignatureCompressionData,
        SignatureCurve,
        SignatureExtractor,
        SignatureFontInfo,
        SignatureLines,
        SignatureOutlineData;
export 'src/display/editor/editor.dart'
    show AnnotationEditor, AnnotationEditorClass, AnnotationEditorParameters;
export 'src/display/editor/editor_delegates.dart';
export 'src/display/editor/editor_utils.dart' show noContextMenu;
export 'src/display/editor/editors.dart';
export 'src/display/editor/stamp.dart' show StampCanvasCopy, StampImageData;
export 'src/display/editor/tools.dart'
    show AnnotationEditorUIManager, EditorPageColors;
export 'src/display/filter_factory.dart'
    show BaseFilterFactory, DOMFilterFactory;
export 'src/display/svg_factory.dart' show DOMSVGFactory;
export 'src/display/text_layer.dart' show TextLayer;
export 'src/display/text_layer_images.dart' show TextLayerImages;
export 'src/display/touch_manager.dart' show TouchManager;
export 'src/display/xfa_layer.dart';
