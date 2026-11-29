// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/ink.js`.
library;

import 'package:web/web.dart' as web;

import '../../shared/util.dart';
import 'annotation_editor_layer.dart';
import 'color_picker.dart';
import 'draw.dart';
import 'drawers/inkdraw.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'toolbar.dart';
import 'tools.dart';

/// The drawing options of an ink editor (SVG stroke properties).
class InkDrawingOptions extends DrawingOptions {
  /// Upstream `_viewParameters`.
  final EditorViewParameters viewParameters;

  InkDrawingOptions(this.viewParameters) {
    super.updateProperties({
      'fill': 'none',
      'stroke': AnnotationEditor.defaultLineColor,
      'stroke-opacity': 1,
      'stroke-width': 1,
      'stroke-linecap': 'round',
      'stroke-linejoin': 'round',
      'stroke-miterlimit': 10,
    });
  }

  @override
  void updateSVGProperty(String name, [Object? value]) {
    if (name == 'stroke-width') {
      value ??= this['stroke-width'];
      if (value is num) {
        value = value * viewParameters.realScale;
      }
    }
    super.updateSVGProperty(name, value);
  }

  @override
  InkDrawingOptions clone() {
    final clone = InkDrawingOptions(viewParameters);
    clone.updateAll(this);
    return clone;
  }
}

List<double> _toDoubles(Object? value) => value is List
    ? [for (final v in value) v is num ? v.toDouble() : double.nan]
    : const [];

/// Basic draw editor in order to generate an Ink annotation.
class InkEditor extends DrawingEditor {
  InkEditor(AnnotationEditorParameters params)
      : super(params.copyWith(name: 'inkEditor')) {
    willKeepAspectRatio = true;
  }

  @override
  String get editorType => InkEditorClass.instance.type;

  @override
  int get mode => InkEditorClass.instance.editorType;

  @override
  DrawingEditorClass get drawingClass => InkEditorClass.instance;

  @override
  String? get defaultL10nId => 'pdfjs-editor-ink-editor';

  @override
  List<EditorToolbarButton>? get toolbarButtons {
    colorPicker ??= BasicColorPicker(this);
    return [('colorPicker', colorPicker)];
  }

  @override
  int? get colorType => AnnotationEditorParamsType.inkColor;

  @override
  String? get color => _options?['stroke'] as String?;

  @override
  double? get opacity => (_options?['stroke-opacity'] as num?)?.toDouble();

  DrawingOptions? get _options => maybeDrawingOptions;

  @override
  void onScaleChanging() {
    final parent = this.parent;
    if (parent == null) {
      return;
    }
    super.onScaleChanging();
    final options = drawingOptions;
    options.updateSVGProperty('stroke-width');
    final id = drawId;
    if (id != null) {
      parent.drawLayer?.updateProperties(
        id,
        options.toSVGProperties().toMap(),
      );
    }
  }

  @override
  void createDrawingOptions(Map<String, Object?> data) {
    final color = [for (final c in _toDoubles(data['color'])) c.toInt()];
    drawingOptions = InkEditorClass.instance.getDefaultDrawingOptions({
      'stroke': Util.makeHexColor(color[0], color[1], color[2]),
      'stroke-width': data['thickness'],
      'stroke-opacity': data['opacity'],
    });
  }

  @override
  Map<String, Object?>? serialize({
    bool isForCopying = false,
    Object? context,
  }) {
    if (isEmpty()) {
      return null;
    }

    if (deleted) {
      return serializeDeleted();
    }

    final InkDrawSerialized(:lines, :points) = serializeDraw(isForCopying);
    final options = drawingOptions;
    final stroke = options['stroke'] as String;
    final serialized = super.serialize(
      isForCopying: isForCopying,
      context: context,
    )!
      ..addAll({
        'color': AnnotationEditor.colorManager.convert(stroke),
        'opacity': options['stroke-opacity'],
        'thickness': options['stroke-width'],
        'paths': <String, Object?>{'lines': lines, 'points': points},
      });
    addComment(serialized);

    if (isForCopying) {
      serialized['isCopy'] = true;
      return serialized;
    }

    if (annotationElementId != null && !_hasElementChanged(serialized)) {
      return null;
    }

    serialized['id'] = annotationElementId;
    return serialized;
  }

  bool _hasElementChanged(Map<String, Object?> serialized) {
    final initialData = this.initialData ?? const {};
    final color = _toDoubles(initialData['color']);
    final serializedColor = serialized['color'] as List<int>;
    var colorChanged = false;
    for (var i = 0; i < serializedColor.length; i++) {
      if (i >= color.length || serializedColor[i] != color[i]) {
        colorChanged = true;
        break;
      }
    }
    return hasEditedComment ||
        hasBeenMoved ||
        hasBeenResized ||
        colorChanged ||
        serialized['thickness'] != initialData['thickness'] ||
        serialized['opacity'] != initialData['opacity'] ||
        serialized['pageIndex'] != initialData['pageIndex'];
  }

  @override
  web.HTMLElement? renderAnnotationElement(EditableAnnotation annotation) {
    if (deleted) {
      annotation.hide();
      return null;
    }
    final InkDrawSerialized(:points, :rect) = serializeDraw(false);
    final thickness = (drawingOptions['stroke-width'] as num?)?.toDouble();
    if (annotation is EditableInkAnnotation) {
      annotation.updateEditedInk(
        rect: rect,
        thickness: thickness,
        points: points,
        popup: comment,
      );
    } else {
      annotation.updateEdited(rect: rect, popup: comment);
    }

    return null;
  }
}

/// The class-level behaviour of [InkEditor].
class InkEditorClass extends DrawingEditorClass {
  InkEditorClass._();

  static final InkEditorClass instance = InkEditorClass._();

  @override
  String get type => 'ink';

  @override
  int get editorType => AnnotationEditorType.ink;

  @override
  AnnotationEditor create(AnnotationEditorParameters params) =>
      InkEditor(params);

  @override
  void initialize(EditorL10n? l10n, AnnotationEditorUIManager uiManager) {
    super.initialize(l10n, uiManager);
    defaultDrawingOptions = InkDrawingOptions(uiManager.viewParameters);
  }

  @override
  DrawingOptions getDefaultDrawingOptions([Map<String, Object?>? options]) {
    final clone = defaultDrawingOptions!.clone();
    clone.updateProperties(options);
    return clone;
  }

  @override
  bool get supportMultipleDrawings => true;

  @override
  late final Map<int, String> typesMap = {
    AnnotationEditorParamsType.inkThickness: 'stroke-width',
    AnnotationEditorParamsType.inkColor: 'stroke',
    AnnotationEditorParamsType.inkOpacity: 'stroke-opacity',
  };

  @override
  InkDrawOutliner createDrawerInstance(
    double x,
    double y,
    double parentWidth,
    double parentHeight,
    int rotation,
  ) =>
      InkDrawOutliner(
        x,
        y,
        parentWidth,
        parentHeight,
        rotation,
        (defaultDrawingOptions!['stroke-width'] as num).toDouble(),
      );

  @override
  InkDrawOutline deserializeDraw(
    double pageX,
    double pageY,
    double pageWidth,
    double pageHeight,
    double innerMargin,
    Map<String, Object?> data,
  ) =>
      InkDrawOutline.deserialize(
        pageX,
        pageY,
        pageWidth,
        pageHeight,
        innerMargin,
        data,
      );

  @override
  Future<AnnotationEditor?> deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) =>
      _deserialize(data, parent, uiManager, null);

  Future<AnnotationEditor?> _deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
    Map<String, Object?>? initialData,
  ) async {
    final editor = await super.deserialize(data, parent, uiManager);
    if (editor == null) {
      return null;
    }
    editor.initialData = initialData;
    final comment = data['comment'];
    if (comment is String && comment.isNotEmpty) {
      editor.setCommentData(
        comment: comment,
        popupRef: data['popupRef'],
        richText: data['richText'],
      );
    }

    return editor;
  }

  @override
  Future<AnnotationEditor?> deserializeAnnotationElement(
    EditableAnnotation annotation,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) async {
    final annotationData = annotation.data;
    final borderStyle = annotationData['borderStyle'];
    final contentsObj = annotationData['contentsObj'];
    final contents = contentsObj is Map ? contentsObj['str'] as String? : null;
    final id = annotationData['id'] as String?;
    final inkLists = annotationData['inkLists'];
    final data = <String, Object?>{
      'annotationType': AnnotationEditorType.ink,
      'color': [for (final c in _toDoubles(annotationData['color'])) c.toInt()],
      'thickness': borderStyle is Map ? borderStyle['rawWidth'] : null,
      'opacity': annotationData['opacity'],
      'paths': <String, Object?>{
        'points': inkLists is List
            ? [for (final points in inkLists) _toDoubles(points)]
            : const <List<double>>[],
      },
      'boxes': null,
      'pageIndex': parent.pageIndex,
      'rect': _toDoubles(annotationData['rect']),
      'rotation': annotationData['rotation'],
      'annotationElementId': id,
      'id': id,
      'deleted': false,
      'popupRef': annotationData['popupRef'],
      'richText': annotationData['richText'],
      'comment': (contents == null || contents.isEmpty) ? null : contents,
      'creationDate': annotationData['creationDate'],
      'modificationDate': annotationData['modificationDate'],
    };
    return _deserialize(data, parent, uiManager, data);
  }
}
