// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/signature.js`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:web/web.dart' as web;

import '../../shared/util.dart';
import 'annotation_editor_layer.dart';
import 'draw.dart';
import 'drawers/contour.dart';
import 'drawers/inkdraw.dart';
import 'drawers/signaturedraw.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'ink.dart';
import 'toolbar.dart';
import 'tools.dart';

/// The drawing options of an extracted signature (filled contours).
class SignatureOptions extends DrawingOptions {
  SignatureOptions() {
    super.updateProperties({
      'fill': AnnotationEditor.defaultLineColor,
      'stroke-width': 0,
    });
  }

  @override
  SignatureOptions clone() {
    final clone = SignatureOptions();
    clone.updateAll(this);
    return clone;
  }
}

/// The drawing options of a drawn signature (stroked lines).
class DrawnSignatureOptions extends InkDrawingOptions {
  DrawnSignatureOptions(super.viewParameters) {
    super.updateProperties({
      'stroke': AnnotationEditor.defaultLineColor,
      'stroke-width': 1,
    });
  }

  @override
  DrawnSignatureOptions clone() {
    final clone = DrawnSignatureOptions(viewParameters);
    clone.updateAll(this);
    return clone;
  }
}

/// The signature given when creating a [SignatureEditor] (upstream
/// `params.signatureData`: `{ lines, mustSmooth, areContours, description,
/// uuid, heightInPage }`), typically a saved signature chosen in the
/// signature manager.
class SignatureCreationData {
  final SignatureLines lines;

  final bool mustSmooth;

  final bool areContours;

  final String? description;

  final String? uuid;

  /// The height of the signature in the page (in page units).
  final double heightInPage;

  const SignatureCreationData({
    required this.lines,
    required this.mustSmooth,
    required this.areContours,
    this.description,
    this.uuid,
    required this.heightInPage,
  });
}

/// Basic editor in order to generate an Stamp annotation annotation containing
/// a signature drawing.
class SignatureEditor extends DrawingEditor {
  bool _isExtracted = false;

  String? _description;

  /// Upstream `#signatureData`: the creation data until the signature is
  /// added, then the [SignatureOutlineData].
  SignatureCreationData? _creationData;

  SignatureOutlineData? _signatureData;

  String? _signatureUUID;

  /// Creation parameters ([AnnotationEditorParameters.extra]): an optional
  /// `signatureData` ([SignatureCreationData]).
  SignatureEditor(AnnotationEditorParameters params)
      : super(
          AnnotationEditorParameters(
            uiManager: params.uiManager,
            parent: params.parent,
            id: params.id,
            x: params.x,
            y: params.y,
            name: 'signatureEditor',
            isCentered: params.isCentered,
            annotationElementId: params.annotationElementId,
            creationDate: params.creationDate,
            modificationDate: params.modificationDate,
            extra: {...params.extra, 'mustBeCommitted': true},
          ),
        ) {
    willKeepAspectRatio = true;
    _creationData = params.extra['signatureData'] as SignatureCreationData?;
    _description = null;
  }

  @override
  String get editorType => SignatureEditorClass.instance.type;

  @override
  int get mode => SignatureEditorClass.instance.editorType;

  @override
  DrawingEditorClass get drawingClass => SignatureEditorClass.instance;

  @override
  String? get defaultL10nId => 'pdfjs-editor-signature-editor1';

  @override
  Map<String, Object?>? get telemetryFinalData => {
        'type': 'signature',
        'hasDescription': _description != null && _description!.isNotEmpty,
      };

  @override
  bool get isResizable => true;

  /// True when the signature has been extracted (image or text) and is made
  /// of contours.
  bool get isExtracted => _isExtracted;

  @override
  void onScaleChanging() {
    if (drawId == null) {
      return;
    }
    super.onScaleChanging();
  }

  @override
  web.HTMLDivElement render() {
    final existingDiv = this.div;
    if (existingDiv != null) {
      return existingDiv;
    }

    double? baseX, baseY;
    final wasCopy = isCopy;
    if (wasCopy) {
      // No need to adjust the position when rendering in DrawingEditor.
      isCopy = false;
      baseX = x;
      baseY = y;
    }

    super.render();
    final div = this.div!;

    if (drawId == null) {
      final creationData = _creationData;
      if (creationData != null) {
        final rawDims = parent!.viewport.rawDims;
        final outline = SignatureExtractor.processDrawnLines(
          lines: creationData.lines,
          pageWidth: rawDims.pageWidth,
          pageHeight: rawDims.pageHeight,
          rotation: parent!.viewport.rotation,
          innerMargin: DrawingEditorClass.innerMargin,
          mustSmooth: creationData.mustSmooth,
          areContours: creationData.areContours,
        );
        if (outline != null) {
          addSignature(
            outline,
            creationData.heightInPage,
            creationData.description,
            creationData.uuid,
          );
        }
      } else {
        // Avoid Firefox crashing (with a local build) because the description
        // parameter is missing.
        div.setAttribute(
          'data-l10n-args',
          jsonEncode({'description': ''}),
        );
        div.hidden = true.toJS;
        uiManager.getSignature(this);
      }
    } else {
      div.setAttribute(
        'data-l10n-args',
        jsonEncode({'description': _description ?? ''}),
      );
    }

    if (wasCopy) {
      isCopy = true;
      moveAfterPaste(baseX!, baseY!);
    }

    return div;
  }

  void setUuid(String? uuid) {
    _signatureUUID = uuid;
    unawaited(addEditToolbar());
  }

  String? getUuid() => _signatureUUID;

  String? get description => _description;

  set description(String? description) {
    _description = description;
    final div = this.div;
    if (div == null) {
      return;
    }
    div.setAttribute(
      'data-l10n-args',
      jsonEncode({'description': description}),
    );
    unawaited(
      super.addEditToolbar().then((toolbar) {
        toolbar?.updateEditSignatureButton(description ?? '');
      }),
    );
  }

  /// The preview of the signature (in the signature manager).
  ({bool areContours, InkDrawOutline? outline}) getSignaturePreview() {
    final data = _signatureData!;
    final maxDim = math.max(data.width, data.height);
    final outlineData = SignatureExtractor.processDrawnLines(
      lines: SignatureLines(
        curves: [for (final points in data.newCurves) SignatureCurve(points)],
        thickness: data.thickness,
        width: data.width,
        height: data.height,
      ),
      pageWidth: maxDim,
      pageHeight: maxDim,
      rotation: 0,
      innerMargin: 0,
      mustSmooth: false,
      areContours: data.areContours,
    );
    return (areContours: data.areContours, outline: outlineData?.outline);
  }

  @override
  List<EditorToolbarButton>? get toolbarButtons {
    final signatureManager = uiManager.signatureManager;
    if (signatureManager != null) {
      return [('editSignature', signatureManager)];
    }
    return super.toolbarButtons;
  }

  /// Add the signature [data] to this editor; [heightInPage] is its height in
  /// the page.
  void addSignature(
    SignatureOutlineData data,
    double heightInPage,
    String? description,
    String? uuid,
  ) {
    final savedX = x, savedY = y;
    _signatureData = data;
    final outline = data.outline;
    _isExtracted = outline is ContourDrawOutline;
    this.description = description;
    DrawingOptions drawingOptions;
    if (_isExtracted) {
      drawingOptions = SignatureEditorClass.instance.getDefaultDrawingOptions();
    } else {
      drawingOptions =
          SignatureEditorClass.instance.defaultDrawnSignatureOptions!.clone();
      drawingOptions.updateProperties({'stroke-width': outline.thickness});
    }
    addOutlines({
      'drawOutlines': outline,
      'drawingOptions': drawingOptions,
    });
    final [_, pageHeight] = pageDimensions;
    var newHeight = heightInPage / pageHeight;
    // Ensure the signature doesn't exceed the page height.
    // If the signature is too big, we scale it down to 50% of the page height.
    newHeight = newHeight >= 1 ? 0.5 : newHeight;

    width *= newHeight / height;
    if (width >= 1) {
      newHeight *= 0.9 / width;
      width = 0.9;
    }

    height = newHeight;
    setDims();
    x = savedX;
    y = savedY;
    center();

    onResized();
    onScaleChanging();
    rotate();
    uiManager.addToAnnotationStorage(this);
    setUuid(uuid);

    reportTelemetry({
      'action': 'pdfjs.signature.inserted',
      'data': {
        'hasBeenSaved': uuid != null && uuid.isNotEmpty,
        'hasDescription': description != null && description.isNotEmpty,
      },
    });

    div?.hidden = false.toJS;
  }

  /// Extract a signature from an image.
  SignatureOutlineData? getFromImage(web.CanvasImageSource bitmap) {
    final viewport = parent!.viewport;
    final rawDims = viewport.rawDims;
    return SignatureExtractor.process(
      bitmap,
      rawDims.pageWidth,
      rawDims.pageHeight,
      viewport.rotation,
      DrawingEditorClass.innerMargin,
    );
  }

  /// Extract a signature from a text written with the font [fontInfo].
  SignatureOutlineData? getFromText(String text, SignatureFontInfo fontInfo) {
    final viewport = parent!.viewport;
    final rawDims = viewport.rawDims;
    return SignatureExtractor.extractContoursFromText(
      text,
      fontInfo,
      rawDims.pageWidth,
      rawDims.pageHeight,
      viewport.rotation,
      DrawingEditorClass.innerMargin,
    );
  }

  /// Build a signature from the drawn [curves].
  SignatureOutlineData? getDrawnSignature(SignatureLines curves) {
    final viewport = parent!.viewport;
    final rawDims = viewport.rawDims;
    return SignatureExtractor.processDrawnLines(
      lines: curves,
      pageWidth: rawDims.pageWidth,
      pageHeight: rawDims.pageHeight,
      rotation: viewport.rotation,
      innerMargin: DrawingEditorClass.innerMargin,
      mustSmooth: false,
      areContours: false,
    );
  }

  @override
  void createDrawingOptions(Map<String, Object?> data) {
    if (data['areContours'] == true) {
      drawingOptions = SignatureEditorClass.instance.getDefaultDrawingOptions();
    } else {
      drawingOptions =
          SignatureEditorClass.instance.defaultDrawnSignatureOptions!.clone();
      drawingOptions.updateProperties({'stroke-width': data['thickness']});
    }
  }

  @override
  Map<String, Object?>? serialize({
    bool isForCopying = false,
    Object? context,
  }) {
    if (isEmpty()) {
      return null;
    }

    final InkDrawSerialized(:lines, :points) = serializeDraw(isForCopying);
    final thickness = drawingOptions['stroke-width'];
    final serialized = super.serialize(
      isForCopying: isForCopying,
      context: context,
    )!
      ..addAll({
        'isSignature': true,
        'areContours': _isExtracted,
        'color': [0, 0, 0],
        'thickness': _isExtracted ? 0 : thickness,
      });
    addComment(serialized);
    if (isForCopying) {
      serialized['paths'] = <String, Object?>{
        'lines': lines,
        'points': points,
      };
      serialized['uuid'] = _signatureUUID;
      serialized['isCopy'] = true;
    } else {
      serialized['lines'] = lines;
    }
    final description = _description;
    if (description != null && description.isNotEmpty) {
      serialized['accessibilityData'] = <String, Object?>{
        'type': 'Figure',
        'alt': description,
      };
    }
    return serialized;
  }
}

/// The class-level behaviour of [SignatureEditor].
class SignatureEditorClass extends DrawingEditorClass {
  SignatureEditorClass._();

  static final SignatureEditorClass instance = SignatureEditorClass._();

  /// Upstream `static _defaultDrawnSignatureOptions`.
  DrawnSignatureOptions? defaultDrawnSignatureOptions;

  @override
  String get type => 'signature';

  @override
  int get editorType => AnnotationEditorType.signature;

  @override
  AnnotationEditor create(AnnotationEditorParameters params) =>
      SignatureEditor(params);

  @override
  void initialize(EditorL10n? l10n, AnnotationEditorUIManager uiManager) {
    super.initialize(l10n, uiManager);

    defaultDrawingOptions = SignatureOptions();
    defaultDrawnSignatureOptions = DrawnSignatureOptions(
      uiManager.viewParameters,
    );
  }

  @override
  DrawingOptions getDefaultDrawingOptions([Map<String, Object?>? options]) {
    final clone = defaultDrawingOptions!.clone();
    clone.updateProperties(options);
    return clone;
  }

  @override
  bool get supportMultipleDrawings => false;

  @override
  final Map<int, String> typesMap = const {};

  @override
  bool get isDrawer => false;

  @override
  Map<String, Object?>? computeTelemetryFinalData(
    Map<String, Map<Object?, int>> data,
  ) {
    final hasDescriptionStats = data['hasDescription'] ?? const {};
    return {
      'hasAltText': hasDescriptionStats[true] ?? 0,
      'hasNoAltText': hasDescriptionStats[false] ?? 0,
    };
  }

  @override
  InkDrawOutline deserializeDraw(
    double pageX,
    double pageY,
    double pageWidth,
    double pageHeight,
    double innerMargin,
    Map<String, Object?> data,
  ) {
    if (data['areContours'] == true) {
      return ContourDrawOutline.deserialize(
        pageX,
        pageY,
        pageWidth,
        pageHeight,
        innerMargin,
        data,
      );
    }

    return InkDrawOutline.deserialize(
      pageX,
      pageY,
      pageWidth,
      pageHeight,
      innerMargin,
      data,
    );
  }

  @override
  Future<AnnotationEditor?> deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) async {
    final editor = await super.deserialize(data, parent, uiManager);
    if (editor is! SignatureEditor) {
      return editor;
    }
    editor._isExtracted = data['areContours'] == true;
    final accessibilityData = data['accessibilityData'];
    final alt = accessibilityData is Map ? accessibilityData['alt'] : null;
    editor.description = alt is String ? alt : '';
    editor._signatureUUID = data['uuid'] as String?;
    return editor;
  }
}
