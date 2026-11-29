// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Shared fixtures for the annotation editor browser tests: a minimal
/// concrete editor plugged in through the editor type registry.
library;

import 'package:dart_pdfjs/src/display/annotation_storage.dart';
import 'package:dart_pdfjs/src/display/display_utils.dart';
import 'package:dart_pdfjs/src/display/draw_layer.dart';
import 'package:dart_pdfjs/src/display/editor/annotation_editor_layer.dart';
import 'package:dart_pdfjs/src/display/editor/editor.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/display/editor/tools.dart';
import 'package:dart_pdfjs/src/display/filter_factory.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:web/web.dart' as web;

/// A minimal concrete editor, following the pattern of the upstream ones.
class TestEditor extends AnnotationEditor {
  TestEditor(AnnotationEditorParameters params)
      : label = params.extra['label'] as String? ?? '',
        super(params.copyWith(name: 'testEditor'));

  String label;

  bool empty = false;

  bool resizable = true;

  final List<MapEntry<int, Object?>> receivedParams = [];

  @override
  String get editorType => TestEditorClass.instance.type;

  @override
  int get mode => TestEditorClass.instance.editorType;

  @override
  bool isEmpty() => empty;

  @override
  bool get isResizable => resizable;

  @override
  List<MapEntry<int, Object?>> get propertiesToUpdate => [
        MapEntry(AnnotationEditorParamsType.inkColor, color),
      ];

  @override
  void updateParams(int type, Object? value) {
    receivedParams.add(MapEntry(type, value));
  }

  @override
  web.HTMLDivElement render() {
    final div = super.render();
    if (width == 0) {
      width = 0.1;
      height = 0.1;
    }
    setDims();
    return div;
  }

  @override
  void rebuild() {
    final parent = this.parent;
    if (parent == null) {
      return;
    }
    super.rebuild();
    if (div == null) {
      return;
    }
    if (!isAttachedToDOM) {
      // At this point the editor was removed and we need to add it back.
      parent.add(this);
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
    final serialized = super.serialize(
      isForCopying: isForCopying,
      context: context,
    )!;
    serialized['label'] = label;
    return serialized;
  }
}

/// The class-level behaviour of [TestEditor] (registered as an ink editor).
class TestEditorClass extends AnnotationEditorClass {
  TestEditorClass._();

  static final TestEditorClass instance = TestEditorClass._();

  final List<MapEntry<int, Object?>> defaultParams = [];

  @override
  String get type => 'ink';

  @override
  int get editorType => AnnotationEditorType.ink;

  @override
  AnnotationEditor create(AnnotationEditorParameters params) =>
      TestEditor(params);

  @override
  List<MapEntry<int, Object?>> get defaultPropertiesToUpdate => const [
        MapEntry(AnnotationEditorParamsType.inkThickness, 1),
      ];

  @override
  void updateDefaultParams(int type, Object? value) {
    defaultParams.add(MapEntry(type, value));
  }

  @override
  Future<AnnotationEditor?> deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) async {
    final editor = await super.deserialize(data, parent, uiManager);
    if (editor is TestEditor) {
      editor.label = data['label'] as String? ?? '';
    }
    return editor;
  }
}

class FakePdfDocument implements EditorPdfDocument {
  @override
  final AnnotationStorage annotationStorage = AnnotationStorage();

  @override
  BaseFilterFactory? get filterFactory => null;

  @override
  Future<List<Map<String, Object?>>> getAnnotationsByType(
    Set<int> types,
  ) async =>
      const [];
}

/// Records the events dispatched on a [SimpleEditorEventBus].
class RecordingEventBus extends SimpleEditorEventBus {
  final List<(String, Object?)> events = [];

  @override
  void dispatch(String eventName, [Object? data]) {
    events.add((eventName, data));
    super.dispatch(eventName, data);
  }

  Iterable<Map<Object?, Object?>> named(String name) => events
      .where((e) => e.$1 == name)
      .map((e) => e.$2)
      .whereType<Map<Object?, Object?>>();
}

/// A UI manager, its DOM and one layer per page.
class EditorFixture {
  final web.HTMLDivElement container;
  final web.HTMLDivElement viewer;
  final RecordingEventBus eventBus;
  final FakePdfDocument pdfDocument;
  final AnnotationEditorUIManager uiManager;
  final List<AnnotationEditorLayer> layers = [];

  EditorFixture._(
    this.container,
    this.viewer,
    this.eventBus,
    this.pdfDocument,
    this.uiManager,
  );

  factory EditorFixture({
    String? highlightColors,
    EditorPageColors? pageColors,
    EditorUndoBarDelegate? editorUndoBar,
    EditorSignatureManager? signatureManager,
  }) {
    final container = web.document.createElement('div') as web.HTMLDivElement;
    container.tabIndex = 0;
    final viewer = web.document.createElement('div') as web.HTMLDivElement;
    container.append(viewer);
    web.document.body!.append(container);
    final eventBus = RecordingEventBus();
    final pdfDocument = FakePdfDocument();
    final uiManager = AnnotationEditorUIManager(
      container: container,
      viewer: viewer,
      eventBus: eventBus,
      pdfDocument: pdfDocument,
      highlightColors: highlightColors,
      pageColors: pageColors,
      editorUndoBar: editorUndoBar,
      signatureManager: signatureManager,
    );
    return EditorFixture._(container, viewer, eventBus, pdfDocument, uiManager);
  }

  /// Add a layer; with [withDrawLayer], a [DrawLayer] is attached to a
  /// canvas wrapper (as in the viewer) for the drawing editors.
  AnnotationEditorLayer addLayer({
    int pageIndex = 0,
    int rotation = 0,
    bool withDrawLayer = false,
  }) {
    DrawLayer? drawLayer;
    if (withDrawLayer) {
      final canvasWrapper =
          web.document.createElement('div') as web.HTMLDivElement;
      canvasWrapper.className = 'canvasWrapper';
      viewer.append(canvasWrapper);
      drawLayer = DrawLayer()..setParent(canvasWrapper);
    }
    final div = web.document.createElement('div') as web.HTMLDivElement;
    div.className = 'annotationEditorLayer';
    div.style
      ..position = 'relative'
      ..width = '816px'
      ..height = '1056px';
    viewer.append(div);
    final layer = AnnotationEditorLayer(
      uiManager: uiManager,
      pageIndex: pageIndex,
      div: div,
      drawLayer: drawLayer,
      viewport: PageViewport(
        viewBox: const [0, 0, 612, 792],
        scale: 1,
        rotation: rotation,
        dontFlip: true,
      ),
    );
    layers.add(layer);
    return layer;
  }

  void dispose() {
    uiManager.destroy();
    container.remove();
  }
}

/// Register [TestEditorClass] (once per test file).
void registerTestEditor() {
  AnnotationEditorLayer.resetEditorTypes();
  AnnotationEditorLayer.registerEditorType(TestEditorClass.instance);
}
