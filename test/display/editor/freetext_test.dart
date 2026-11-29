// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:convert';

import 'package:dart_pdfjs/src/display/editor/annotation_editor_layer.dart';
import 'package:dart_pdfjs/src/display/editor/comment.dart';
import 'package:dart_pdfjs/src/display/editor/editor.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/display/editor/freetext.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'editor_test_utils.dart';

void main() {
  late EditorFixture fixture;

  setUpAll(() {
    // A subset of the viewer CSS (`web/annotation_editor_layer_builder.css`)
    // so that the editors have their real dimensions.
    final style = web.document.createElement('style');
    style.textContent = '''
      :root { --total-scale-factor: 1; }
      .annotationEditorLayer .freeTextEditor {
        position: absolute;
        width: auto;
        height: auto;
      }
      .annotationEditorLayer .freeTextEditor .internal {
        white-space: nowrap;
        line-height: 1.35;
      }
    ''';
    web.document.head!.append(style);
    AnnotationEditorLayer.resetEditorTypes();
    AnnotationEditorLayer.registerEditorType(FreeTextEditorClass.instance);
  });

  setUp(() {
    FreeTextEditor.defaultColor = null;
    FreeTextEditor.defaultFontSize = 10;
    fixture = EditorFixture();
    fixture.uiManager.viewParameters.realScale = 1;
  });

  tearDown(() {
    fixture.dispose();
  });

  Future<(AnnotationEditorLayer, FreeTextEditor)> makeEditor({
    int rotation = 0,
    double offsetX = 100,
    double offsetY = 200,
    Map<String, Object?> data = const {},
  }) async {
    final layer = fixture.addLayer(rotation: rotation);
    await fixture.uiManager.updateMode(AnnotationEditorType.freetext);
    final editor = layer.createAndAddNewEditor(
      offsetX: offsetX,
      offsetY: offsetY,
      isCentered: false,
      data: data,
    )! as FreeTextEditor;
    return (layer, editor);
  }

  void typeText(FreeTextEditor editor, String text) {
    final editorDiv = editor.editorDiv!;
    editorDiv.textContent = '';
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      if (i == 0) {
        editorDiv.append(web.document.createTextNode(lines[i]));
        continue;
      }
      final div = web.document.createElement('div');
      div.append(
        lines[i].isEmpty
            ? web.document.createElement('br')
            : web.document.createTextNode(lines[i]),
      );
      editorDiv.append(div);
    }
  }

  String renderedText(FreeTextEditor editor) {
    final children = editor.editorDiv!.children;
    return [
      for (var i = 0; i < children.length; i++)
        children.item(i)!.textContent ?? '',
    ].join('\n');
  }

  group('creation', () {
    test('renders the editor in edit mode', () async {
      final (layer, editor) = await makeEditor();
      final div = editor.div!;
      expect(div.className, contains('freeTextEditor'));
      expect(layer.div!.contains(div), isTrue);
      expect(editor.editorType, 'freetext');
      expect(editor.mode, AnnotationEditorType.freetext);
      expect(editor.isInEditMode(), isTrue);
      expect(editor.isEmpty(), isTrue);
      expect(editor.canChangeContent, isTrue);
      expect(editor.canAddComment, isFalse);

      final editorDiv = editor.editorDiv!;
      expect(editorDiv.className, 'internal');
      expect(editorDiv.id, '${editor.id}-editor');
      expect(editorDiv.contentEditable, 'true');
      expect(editorDiv.getAttribute('role'), 'textbox');
      expect(editorDiv.getAttribute('aria-multiline'), 'true');
      expect(editorDiv.style.fontSize, contains('10px'));
      expect(editor.overlayDiv!.classList.contains('enabled'), isFalse);
      expect(editor.contentDiv, same(editorDiv));
      expect(editor.color, AnnotationEditor.defaultLineColor);
    });

    test('uses the creation and default parameters', () async {
      FreeTextEditorClass.instance
        ..updateDefaultParams(AnnotationEditorParamsType.freetextSize, 25)
        ..updateDefaultParams(
          AnnotationEditorParamsType.freetextColor,
          '#ff0000',
        );
      expect(FreeTextEditorClass.instance.defaultPropertiesToUpdate, [
        isA<MapEntry<int, Object?>>()
            .having(
                (e) => e.key, 'key', AnnotationEditorParamsType.freetextSize)
            .having((e) => e.value, 'value', 25),
        isA<MapEntry<int, Object?>>()
            .having(
              (e) => e.key,
              'key',
              AnnotationEditorParamsType.freetextColor,
            )
            .having((e) => e.value, 'value', '#ff0000'),
      ]);
      var (_, editor) = await makeEditor();
      expect(editor.fontSize, 25);
      expect(editor.color, '#ff0000');

      (_, editor) = await makeEditor(
        data: const {'fontSize': 12, 'color': '#00ff00'},
      );
      expect(editor.fontSize, 12);
      expect(editor.color, '#00ff00');
      expect(editor.propertiesToUpdate.map((e) => e.value), [12, '#00ff00']);
    });

    test('the initial translation puts the baseline at the click', () async {
      final (_, editor) = await makeEditor();
      expect(editor.getInitialTranslation(), [
        -FreeTextEditor.internalPadding,
        -(FreeTextEditor.internalPadding + 10),
      ]);
    });
  });

  group('editing', () {
    test('commits the text and leaves the edit mode', () async {
      final (layer, editor) = await makeEditor();
      typeText(editor, 'Hello\nWorld');
      expect(editor.isEmpty(), isFalse);
      editor.commit();

      expect(editor.isInEditMode(), isFalse);
      expect(editor.content, 'Hello\nWorld');
      expect(editor.editorDiv!.contentEditable, 'false');
      expect(editor.overlayDiv!.classList.contains('enabled'), isTrue);
      expect(editor.isDraggable, isTrue);
      expect(
        editor.div!.getAttribute('aria-activedescendant'),
        '${editor.id}-editor',
      );
      expect(editor.width, greaterThan(0));
      expect(editor.height, greaterThan(0));
      expect(
        fixture.pdfDocument.annotationStorage.getRawValue(editor.id),
        same(editor),
      );
      expect(layer.div!.classList.contains('freetextEditing'), isTrue);
    });

    test('trailing white spaces are removed', () async {
      final (_, editor) = await makeEditor();
      typeText(editor, 'Hello   ');
      editor.commit();
      expect(editor.content, 'Hello');
    });

    test('an empty editor is removed on commitOrRemove', () async {
      final (_, editor) = await makeEditor();
      editor.commitOrRemove();
      expect(editor.parent, isNull);
      expect(editor.serialize(), isNull);
    });

    test('undo/redo the text changes', () async {
      final (_, editor) = await makeEditor();
      typeText(editor, 'First');
      editor.commit();
      expect(editor.content, 'First');

      editor.enterInEditMode();
      expect(editor.isInEditMode(), isTrue);
      typeText(editor, 'Second');
      editor.commit();
      expect(editor.content, 'Second');

      fixture.uiManager.undo();
      expect(editor.content, 'First');
      expect(renderedText(editor), 'First');

      fixture.uiManager.redo();
      expect(editor.content, 'Second');
      expect(renderedText(editor), 'Second');
    });

    test('Escape commits the text', () async {
      final (_, editor) = await makeEditor();
      typeText(editor, 'Escaped');
      final event = web.KeyboardEvent(
        'keydown',
        web.KeyboardEventInit(key: 'Escape', bubbles: true, cancelable: true),
      );
      editor.editorDiv!.dispatchEvent(event);
      expect(event.defaultPrevented, isTrue);
      expect(editor.isInEditMode(), isFalse);
      expect(editor.content, 'Escaped');
    });

    test('Enter on the div enters in edit mode', () async {
      final (_, editor) = await makeEditor();
      typeText(editor, 'Text');
      editor.commit();
      final event = web.KeyboardEvent(
        'keydown',
        web.KeyboardEventInit(key: 'Enter', cancelable: true),
      );
      editor.div!.dispatchEvent(event);
      expect(editor.isInEditMode(), isTrue);
      expect(event.defaultPrevented, isTrue);
    });
  });

  group('parameters', () {
    test('font size updates are undoable', () async {
      final (_, editor) = await makeEditor();
      typeText(editor, 'Size');
      editor.commit();
      final y = editor.y;

      editor.updateParams(AnnotationEditorParamsType.freetextSize, 20);
      expect(editor.fontSize, 20);
      expect(editor.editorDiv!.style.fontSize, contains('20px'));
      // The editor is moved up in order to keep the baseline.
      expect(editor.y, lessThan(y));

      fixture.uiManager.undo();
      expect(editor.fontSize, 10);
      expect(editor.editorDiv!.style.fontSize, contains('10px'));
      expect(editor.y, closeTo(y, 1e-6));

      fixture.uiManager.redo();
      expect(editor.fontSize, 20);
    });

    test('color updates are undoable', () async {
      final (_, editor) = await makeEditor();
      typeText(editor, 'Color');
      editor.commit();
      final initialColor = editor.color;

      editor.updateParams(AnnotationEditorParamsType.freetextColor, '#ff0000');
      expect(editor.color, '#ff0000');
      expect(editor.editorDiv!.style.color, 'rgb(255, 0, 0)');
      expect(editor.serialize()!['color'], [255, 0, 0]);

      fixture.uiManager.undo();
      expect(editor.color, initialColor);

      fixture.uiManager.redo();
      expect(editor.color, '#ff0000');
    });

    test('consecutive updates of the same type are merged', () async {
      final (_, editor) = await makeEditor();
      typeText(editor, 'Merge');
      editor.commit();
      editor.updateParams(AnnotationEditorParamsType.freetextSize, 15);
      editor.updateParams(AnnotationEditorParamsType.freetextSize, 30);
      expect(editor.fontSize, 30);
      fixture.uiManager.undo();
      expect(editor.fontSize, 10);
    });

    test('has a color picker in its toolbar', () async {
      final (_, editor) = await makeEditor();
      final buttons = editor.toolbarButtons!;
      expect(buttons, hasLength(1));
      expect(buttons.single.$1, 'colorPicker');
      expect(editor.colorType, AnnotationEditorParamsType.freetextColor);
    });
  });

  group('serialization', () {
    test('serializes the editor', () async {
      final (_, editor) = await makeEditor();
      typeText(editor, 'Hello World');
      editor.commit();
      final serialized = editor.serialize()!;
      expect(serialized['annotationType'], AnnotationEditorType.freetext);
      expect(serialized['value'], 'Hello World');
      expect(serialized['fontSize'], 10);
      expect(serialized['color'], [0, 0, 0]);
      expect(serialized['pageIndex'], 0);
      expect(serialized['rotation'], 0);
      expect(serialized['id'], isNull);
      expect(serialized.containsKey('isCopy'), isFalse);
      final rect = (serialized['rect']! as List).cast<double>();
      expect(rect[2], greaterThan(rect[0]));
      expect(rect[3], greaterThan(rect[1]));

      final copy = editor.serialize(isForCopying: true)!;
      expect(copy['isCopy'], isTrue);
      expect(copy.containsKey('id'), isFalse);
    });

    test('round-trips (copy) in every rotation', () async {
      for (final rotation in [0, 90, 180, 270]) {
        final (layer, editor) = await makeEditor(rotation: rotation);
        typeText(editor, 'Rotated\n\ntext $rotation');
        editor.commit();
        editor.updateParams(AnnotationEditorParamsType.freetextSize, 14);
        editor.updateParams(
          AnnotationEditorParamsType.freetextColor,
          '#123456',
        );
        final serialized = editor.serialize(isForCopying: true)!;
        expect(serialized['rotation'], rotation);

        final restored =
            (await layer.deserialize(serialized))! as FreeTextEditor;
        expect(restored.rotation, rotation);
        expect(restored.fontSize, 14);
        expect(restored.color, '#123456');
        // The spaces are stored as non-breaking spaces in the editor.
        expect(restored.content, 'Rotated\n\ntext\u00a0$rotation');
        expect(restored.width, closeTo(editor.width, 1e-9));
        expect(restored.height, closeTo(editor.height, 1e-9));

        layer.add(restored);
        expect(renderedText(restored), 'Rotated\n\ntext\u00a0$rotation');
        expect(restored.isDraggable, isTrue);
        expect(restored.editorDiv!.contentEditable, 'false');

        final reserialized = restored.serialize()!;
        expect(reserialized['value'], serialized['value']);
        expect(reserialized['fontSize'], 14);
        expect(reserialized['color'], [0x12, 0x34, 0x56]);
        final rect = (serialized['rect']! as List).cast<double>();
        final newRect = (reserialized['rect']! as List).cast<double>();
        expect(newRect[2] - newRect[0], closeTo(rect[2] - rect[0], 1e-6));
        expect(newRect[3] - newRect[1], closeTo(rect[3] - rect[1], 1e-6));
        layer.destroy();
      }
    });

    test('copy/paste through the UI manager', () async {
      final (_, editor) = await makeEditor();
      typeText(editor, 'Copied');
      editor.commit();
      final ui = fixture.uiManager;
      ui.setSelected(editor);
      final data = ui.serializeSelectedEditorsForCopy()!;
      final decoded = (jsonDecode(data) as List).single as Map;
      expect(decoded['value'], 'Copied');
      expect(decoded['isCopy'], isTrue);

      await ui.pasteSerializedEditors(data);
      final editors = ui.getEditors(0).toList();
      expect(editors, hasLength(2));
      final pasted = editors.firstWhere((e) => e != editor) as FreeTextEditor;
      expect(pasted.content, 'Copied');
      expect(pasted.isDraggable, isTrue);
      // The pasted editor is moved next to the copied one.
      expect(pasted.x, isNot(closeTo(editor.x, 1e-9)));

      ui.undo();
      expect(ui.getEditors(0), [editor]);
    });
  });

  group('existing annotations', () {
    _FakeFreeText annotation({List<String>? textContent}) => _FakeFreeText({
          'id': '12R',
          'annotationType': 3,
          'rect': [100.0, 600.0, 200.0, 650.0],
          'rotation': 0,
          'defaultAppearanceData': {
            'fontSize': 12,
            'fontColor': [255, 0, 0],
          },
          'textContent': textContent ?? ['Hello', 'World'],
          'textPosition': [102.0, 640.0],
          'popupRef': '',
          'contentsObj': {'str': ''},
          'richText': null,
          'creationDate': null,
          'modificationDate': null,
        });

    test('builds an editor from a FreeText annotation', () async {
      final layer = fixture.addLayer();
      await fixture.uiManager.updateMode(AnnotationEditorType.freetext);
      final element = annotation();
      final editor = (await layer.deserializeAnnotationElement(element))!
          as FreeTextEditor;
      expect(editor.annotationElementId, '12R');
      expect(editor.fontSize, 12);
      expect(editor.color, '#ff0000');
      expect(editor.content, 'Hello\nWorld');
      expect(editor.initialData!['value'], 'Hello\nWorld');
      expect(editor.initialData!['position'], [102.0, 640.0]);
      expect(editor.width, closeTo(100 / 612, 1e-9));
      expect(editor.height, closeTo(50 / 792, 1e-9));

      layer.add(editor);
      expect(renderedText(editor), 'Hello\nWorld');

      // Nothing has changed: nothing to save.
      expect(editor.serialize(), isNull);

      editor.updateParams(AnnotationEditorParamsType.freetextSize, 20);
      final serialized = editor.serialize()!;
      expect(serialized['id'], '12R');
      expect(serialized['fontSize'], 20);
    });

    test('empty annotations are ignored', () async {
      final layer = fixture.addLayer();
      final editor =
          await FreeTextEditorClass.instance.deserializeAnnotationElement(
        annotation(textContent: const []),
        layer,
        fixture.uiManager,
      );
      expect(editor, isNull);
    });

    test('renders and resets the annotation element', () async {
      final layer = fixture.addLayer();
      await fixture.uiManager.updateMode(AnnotationEditorType.freetext);
      final element = annotation();
      final editor = (await layer.deserializeAnnotationElement(element))!
          as FreeTextEditor;
      final content = editor.renderAnnotationElement(element)!;
      expect(content.classList.contains('annotationContent'), isTrue);
      expect(content.classList.contains('freetext'), isTrue);
      expect(content.children.length, 2);
      expect(content.style.color, 'rgb(255, 0, 0)');
      expect(element.editedPopup?.text, 'Hello\nWorld');
      expect(element.editedRect, isNotNull);

      editor.resetAnnotationElement(element);
      expect(element.container.firstElementChild, isNull);
      expect(element.resetCount, 1);
    });
  });
}

class _FakeFreeText implements ResettableEditableAnnotation {
  _FakeFreeText(this.data);

  @override
  final Map<String, Object?> data;

  @override
  final web.HTMLElement container =
      web.document.createElement('div') as web.HTMLElement;

  List<double>? editedRect;

  EditorCommentData? editedPopup;

  int resetCount = 0;

  bool hidden = false;

  @override
  int? get annotationEditorType => AnnotationEditorType.freetext;

  @override
  void hide() => hidden = true;

  @override
  void show() => hidden = false;

  @override
  void updateEdited({
    List<double>? rect,
    EditorCommentData? popup,
    bool deleted = false,
  }) {
    editedRect = rect;
    editedPopup = popup;
  }

  @override
  void resetEdited() => resetCount++;
}
