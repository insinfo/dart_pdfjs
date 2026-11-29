// Copyright 2026. Apache License 2.0.

/// Public API for loading PDF documents and reading their content.
///
/// This library is platform-neutral: it also runs on the Dart VM (using the
/// in-thread "fake worker"). Browser rendering layers (annotation, text, XFA
/// and editor layers) are exported by `package:dart_pdfjs/pdfjs_web.dart`.
///
/// The exported names follow the public API of pdf.js (`src/pdf.js`).
library;

export 'src/display/annotation_storage.dart'
    show AnnotationStorage, PrintAnnotationStorage;
export 'src/display/api.dart';
export 'src/display/canvas_bbox_reader.dart'
    show BBoxReader, DependencyDebugMetadata;
export 'src/display/debugger_hooks.dart'
    show
        PDFBugFontInspector,
        PDFBugGlobals,
        PDFBugStats,
        PDFBugStepper,
        PDFBugStepperManager,
        PDFBugTool;
export 'src/display/display_utils.dart'
    show
        CSSConstants,
        FeatureTest,
        OutputScale,
        PDFDateString,
        PageViewport,
        PixelsPerInch,
        RenderingCancelledException,
        StatTimer,
        SupportedImageMimeTypes,
        applyOpacity,
        findContrastColor,
        getFilenameFromUrl,
        getPdfFilenameFromUrl,
        getRGB,
        getXfaPageViewport,
        isDataScheme,
        isPdfFile,
        setLayerDimensions,
        stopEvent,
        updateUrlHash;
export 'src/display/font_face_object.dart' show FontFaceObject;
export 'src/display/metadata.dart' show Metadata;
export 'src/display/optional_content_config.dart' show OptionalContentConfig;
export 'src/display/transport_stream.dart'
    show PDFDataRangeTransport, PDFDataTransportStream;
export 'src/shared/math_clamp.dart' show mathClamp;
export 'src/shared/unicode_normalization.dart'
    show
        NormalizationForm,
        normalizeUnicodeString,
        toNFC,
        toNFD,
        toNFKC,
        toNFKD,
        unicodeNormalizationVersion;
export 'src/shared/util.dart'
    show
        AbortException,
        AnnotationEditorParamsType,
        AnnotationEditorType,
        AnnotationMode,
        AnnotationType,
        ImageKind,
        InvalidPDFException,
        OPS,
        PasswordException,
        PasswordResponses,
        PermissionFlag,
        ResponseException,
        UnknownErrorException,
        Util,
        VerbosityLevel,
        createValidAbsoluteUrl,
        getUuid;
export 'src/version.dart';
