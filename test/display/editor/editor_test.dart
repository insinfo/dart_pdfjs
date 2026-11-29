@TestOn('browser')
library;

import 'package:dart_pdfjs/src/display/editor/alt_text.dart';
import 'package:dart_pdfjs/src/display/editor/annotation_editor_layer.dart';
import 'package:dart_pdfjs/src/display/editor/comment.dart';
import 'package:dart_pdfjs/src/display/editor/editor.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'editor_test_utils.dart';

Matcher closeToList(List<double> expected, [double delta = 1e-6]) =>
    pairwiseCompare<double, double>(
      expected,
      (a, b) => (a - b).abs() <= delta,
      'close to',
    );

void main() {
  late EditorFixture fixture;

  setUpAll(registerTestEditor);

  setUp(() {
    fixture = EditorFixture();
    // Use a 1:1 scale to make the expected values easy to compute.
    fixture.uiManager.viewParameters.realScale = 1;
  });

  tearDown(() {
    fixture.dispose();
  });

  Future<(AnnotationEditorLayer, TestEditor)> makeEditor({
    int rotation = 0,
    double x = 0.1,
    double y = 0.2,
    double width = 0.3,
    double height = 0.4,
  }) async {
    final layer = fixture.addLayer(rotation: rotation);
    await fixture.uiManager.updateMode(AnnotationEditorType.ink);
    final editor = layer.createAndAddNewEditor(
      offsetX: 0,
      offsetY: 0,
      isCentered: false,
    )! as TestEditor;
    editor
      ..width = width
      ..height = height
      ..x = x
      ..y = y;
    return (layer, editor);
  }

  group('construction', () {
    test('uses the viewport of the parent', () async {
      final (layer, editor) = await makeEditor(rotation: 90);
      expect(editor.rotation, 90);
      expect(editor.pageRotation, 90);
      expect(editor.parentRotation, 90);
      expect(editor.pageDimensions, [612, 792]);
      expect(editor.pageTranslation, [0, 0]);
      expect(editor.parentDimensions, [612, 792]);
      expect(editor.parentScale, 1);
      expect(editor.pageIndex, layer.pageIndex);
      expect(editor.uid, editor.id);
      expect(editor.div!.getAttribute('data-editor-rotation'), '270');
      expect(editor.div!.getAttribute('role'), 'application');
    });

    test('converts the creation point into relative coordinates', () async {
      final layer = fixture.addLayer();
      await fixture.uiManager.updateMode(AnnotationEditorType.ink);
      final editor = layer.createAndAddNewEditor(
        offsetX: 306,
        offsetY: 396,
        isCentered: false,
      )!;
      expect(editor.x, closeTo(0.5, 1e-9));
      expect(editor.y, closeTo(0.5, 1e-9));
    });
  });

  group('geometry', () {
    test('getRect for every rotation', () async {
      final (_, editor) = await makeEditor();
      expect(
        editor.getRect(0, 0),
        closeToList([61.2, 316.8, 244.8, 633.6]),
      );
      // Translations are in screen units, divided by the scale.
      expect(
        editor.getRect(10, 20),
        closeToList([71.2, 296.8, 254.8, 613.6]),
      );
      expect(
        editor.getRect(0, 0, 90),
        closeToList([61.2, 633.6, 61.2 + 316.8, 633.6 + 183.6]),
      );
      expect(
        editor.getRect(0, 0, 180),
        closeToList([61.2 - 183.6, 633.6, 61.2, 633.6 + 316.8]),
      );
      expect(
        editor.getRect(0, 0, 270),
        closeToList([61.2 - 316.8, 633.6 - 183.6, 61.2, 633.6]),
      );
      expect(() => editor.getRect(0, 0, 45), throwsStateError);
    });

    test('serialization round-trips for every rotation', () async {
      for (final rotation in [0, 90, 180, 270]) {
        final (layer, editor) = await makeEditor(rotation: rotation);
        final serialized = editor.serialize()!;
        expect(serialized['annotationType'], AnnotationEditorType.ink);
        expect(serialized['rotation'], rotation);
        expect(serialized['pageIndex'], 0);
        expect(serialized['popupRef'], '');

        final restored = await layer.deserialize(serialized);
        expect(restored, isA<TestEditor>());
        restored!;
        expect(restored.rotation, rotation);
        expect(restored.x, closeTo(editor.x, 1e-9), reason: '$rotation');
        expect(restored.y, closeTo(editor.y, 1e-9), reason: '$rotation');
        expect(restored.width, closeTo(editor.width, 1e-9));
        expect(restored.height, closeTo(editor.height, 1e-9));
        layer.destroy();
      }
    });

    test('getRectInCurrentCoords', () async {
      final (_, editor) = await makeEditor();
      expect(
        editor.getRectInCurrentCoords([10, 20, 30, 60], 100),
        [10, 40, 20, 40],
      );
      editor.rotation = 90;
      expect(
        editor.getRectInCurrentCoords([10, 20, 30, 60], 100),
        [10, 80, 40, 20],
      );
      editor.rotation = 180;
      expect(
        editor.getRectInCurrentCoords([10, 20, 30, 60], 100),
        [30, 80, 20, 40],
      );
      editor.rotation = 270;
      expect(
        editor.getRectInCurrentCoords([10, 20, 30, 60], 100),
        [30, 40, 40, 20],
      );
    });

    test('screen/page translations depend on the rotation', () async {
      final (_, editor) = await makeEditor(rotation: 90);
      expect(editor.screenToPageTranslation(1, 2), [2, -1]);
      expect(editor.pageTranslationToScreen(2, -1), [1, 2]);
      fixture.uiManager.viewParameters.rotation = 90;
      expect(editor.parentRotation, 180);
      expect(editor.screenToPageTranslation(1, 2), [-1, -2]);
    });

    test('fixAndSetPosition keeps the editor in the page', () async {
      final (_, editor) = await makeEditor(width: 0.2, height: 0.1);
      editor
        ..x = -0.5
        ..y = 0.95
        ..fixAndSetPosition();
      expect(editor.x, closeTo(0, 1e-9));
      expect(editor.y, closeTo(0.9, 1e-9));
      expect(editor.div!.style.left, '0%');
      expect(editor.div!.style.top, '90%');

      editor
        ..x = 0.9
        ..y = 0.5
        ..fixAndSetPosition();
      expect(editor.x, closeTo(0.8, 1e-9));

      // Rotation 90: x in [0, 1 - h], y in [w, 1].
      editor
        ..x = 0.95
        ..y = 0
        ..fixAndSetPosition(90);
      expect(editor.x, closeTo(1 - 0.1 * 792 / 612, 1e-9));
      expect(editor.y, closeTo(0.2 * 612 / 792, 1e-9));
    });

    test('base translation compensates the border', () async {
      final (_, editor) = await makeEditor();
      AnnotationEditor.borderLineWidth = 6.12;
      expect(editor.getBaseTranslation(), closeToList([-0.01, -6.12 / 792]));
      editor.rotation = 90;
      expect(editor.getBaseTranslation(), closeToList([-0.01, 6.12 / 792]));
      editor.rotation = 180;
      expect(editor.getBaseTranslation(), closeToList([0.01, 6.12 / 792]));
      editor.rotation = 270;
      expect(editor.getBaseTranslation(), closeToList([0.01, -6.12 / 792]));
      AnnotationEditor.borderLineWidth = 0;
    });

    test('translate, translateInPage, setAt and center', () async {
      final (_, editor) = await makeEditor(width: 0.1, height: 0.1);
      editor
        ..x = 0.5
        ..y = 0.5;
      editor.translate(61.2, 79.2);
      expect(editor.x, closeTo(0.6, 1e-9));
      expect(editor.y, closeTo(0.6, 1e-9));
      expect(editor.hasBeenMoved, isFalse);

      // translateInPage is a user move: the initial rect is recorded.
      editor.translateInPage(-61.2, -79.2);
      expect(editor.x, closeTo(0.5, 1e-9));
      expect(editor.hasBeenMoved, isTrue);
      expect(editor.hasBeenResized, isFalse);

      editor.setAt(306, 396, 0, 0);
      expect(editor.x, closeTo(0.5, 1e-9));
      expect(editor.y, closeTo(0.5, 1e-9));

      editor.center();
      expect(editor.x, closeTo(0.45, 1e-9));
      expect(editor.y, closeTo(0.45, 1e-9));
    });
  });

  group('resizing', () {
    test('resizers keep the opposite corner fixed', () async {
      final (_, editor) = await makeEditor(
        x: 0.2,
        y: 0.2,
        width: 0.2,
        height: 0.2,
      );
      editor.makeResizable();
      final resizers = editor.div!.querySelectorAll('.resizer');
      expect(resizers.length, 8);

      // Dragging the bottom-right corner by +10% of the diagonal.
      editor.resizeFromResizer('bottomRight', 0.02 * 612, 0.02 * 792);
      expect(editor.x, closeTo(0.2, 1e-4));
      expect(editor.y, closeTo(0.2, 1e-4));
      expect(editor.width, closeTo(0.22, 1e-4));
      expect(editor.height, closeTo(0.22, 1e-4));
      expect(editor.hasBeenResized, isTrue);

      // Dragging the left side changes only the width; the right side stays.
      final right = editor.x + editor.width;
      editor.resizeFromResizer('middleLeft', -0.04 * 612, 0);
      expect(editor.height, closeTo(0.22, 1e-4));
      expect(editor.width, closeTo(0.26, 1e-4));
      expect(editor.x + editor.width, closeTo(right, 1e-4));

      // The top side changes only the height.
      editor.resizeFromResizer('topMiddle', 0, 0.02 * 792);
      expect(editor.height, closeTo(0.2, 1e-4));
      expect(editor.width, closeTo(0.26, 1e-4));
    });

    test('the minimum size is enforced', () async {
      final (_, editor) = await makeEditor(
        x: 0.2,
        y: 0.2,
        width: 0.2,
        height: 0.2,
      );
      editor.makeResizable();
      editor.resizeFromResizer('middleRight', -0.2 * 612, 0);
      expect(editor.width, closeTo(AnnotationEditor.minSize / 612, 1e-4));
    });

    test('aspect-ratio editors only have corner resizers', () async {
      final (_, editor) = await makeEditor();
      editor.willKeepAspectRatio = true;
      editor.makeResizable();
      expect(editor.div!.querySelectorAll('.resizer').length, 4);
    });

    test('round mimics Math.round', () {
      expect(AnnotationEditor.round(0.123456), 0.1235);
      expect(AnnotationEditor.round(-0.00004), closeTo(0, 1e-12));
      expect(AnnotationEditor.round(0.00006), 0.0001);
    });
  });

  group('state', () {
    test('show/enable/disable and edit mode', () async {
      final (_, editor) = await makeEditor();
      editor.show(false);
      expect(editor.div!.classList.contains('hidden'), isTrue);
      expect(editor.isVisible, isFalse);
      editor.show();
      expect(editor.div!.classList.contains('hidden'), isTrue);
      editor.show(true);
      expect(editor.div!.classList.contains('hidden'), isFalse);

      editor.disable();
      expect(editor.div!.tabIndex, -1);
      editor.enable();
      expect(editor.div!.tabIndex, 0);

      expect(editor.isInEditMode(), isFalse);
      expect(editor.enableEditMode(), isTrue);
      expect(editor.enableEditMode(), isFalse);
      expect(editor.isInEditMode(), isTrue);
      expect(editor.disableEditMode(), isTrue);
      expect(editor.disableEditMode(), isFalse);

      editor.isDraggable = true;
      expect(editor.div!.classList.contains('draggable'), isTrue);
      editor.setInBackground();
      expect(editor.div!.style.zIndex, '0');
      editor.setInForeground();
      expect(int.parse(editor.div!.style.zIndex), greaterThan(0));
    });

    test('isEditing makes the editor active', () async {
      final (_, editor) = await makeEditor();
      editor.isEditing = true;
      expect(fixture.uiManager.getActive(), same(editor));
      expect(fixture.uiManager.isSelected(editor), isTrue);
      editor.isEditing = false;
      expect(fixture.uiManager.getActive(), isNull);
    });

    test('remove detaches the editor', () async {
      final (layer, editor) = await makeEditor();
      final div = editor.div!;
      editor.remove();
      expect(editor.parent, isNull);
      expect(div.isConnected, isFalse);
      expect(layer.editors, isEmpty);
      expect(fixture.uiManager.getEditor(editor.id), isNull);
      expect(
        fixture.pdfDocument.annotationStorage.has(editor.id),
        isFalse,
      );
      expect(editor.needsToBeRebuilt(), isTrue);
    });

    test('alt text data and serialization', () async {
      final (_, editor) = await makeEditor();
      expect(editor.hasAltText(), isFalse);
      final altText = editor.createAltText();
      expect(identical(editor.createAltText(), altText), isTrue);
      expect(altText.isEmpty(), isTrue);
      editor.altTextData = const AltTextData(altText: 'A cat');
      expect(editor.hasAltText(), isTrue);
      expect(editor.altTextData!.altText, 'A cat');
      final serialized = editor.serializeAltText(false)!;
      expect(serialized.altText, 'A cat');
      expect(serialized.decorative, isFalse);

      final button = await altText.render();
      expect(button.classList.contains('done'), isTrue);
      expect(
        button.getAttribute('data-l10n-id'),
        'pdfjs-editor-alt-text-edit-button',
      );
      expect(button.querySelector('.tooltip')!.textContent, 'A cat');

      editor.altTextData = const AltTextData(decorative: true);
      expect(altText.isEmpty(), isFalse);
    });

    test('accessibility data from deserialization feeds the alt text',
        () async {
      final (layer, editor) = await makeEditor();
      final data = editor.serialize()!
        ..['accessibilityData'] = {'altText': 'restored', 'decorative': false};
      final restored = (await layer.deserialize(data))!;
      restored.createAltText();
      expect(restored.altTextData!.altText, 'restored');
    });

    test('telemetry is reported through the event bus', () async {
      final (_, editor) = await makeEditor();
      fixture.eventBus.events.clear();
      editor.reportTelemetry({'action': 'test'});
      final event = fixture.eventBus.named('reporttelemetry').single;
      final details = event['details'] as Map;
      expect(details['type'], 'editing');
      expect((details['data'] as Map)['type'], 'ink');

      AnnotationEditor.telemetryTimeout = const Duration(milliseconds: 10);
      editor.reportTelemetry({'action': 'later'}, true);
      editor.reportTelemetry({'action': 'later'}, true);
      expect(fixture.eventBus.named('reporttelemetry'), hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(fixture.eventBus.named('reporttelemetry'), hasLength(2));
      AnnotationEditor.telemetryTimeout = const Duration(milliseconds: 1000);
    });

    test('deleted existing annotations serialize as deleted', () async {
      final (layer, editor) = await makeEditor();
      editor.annotationElementId = '42R';
      expect(editor.uid, '42R');
      expect(editor.hasBeenModified, isTrue);
      final deleted = editor.serializeDeleted();
      expect(deleted, {
        'id': '42R',
        'deleted': true,
        'pageIndex': 0,
        'popupRef': '',
      });

      // Removing it from the layer marks the annotation as deleted.
      editor.remove();
      expect(fixture.uiManager.isDeletedAnnotationElement('42R'), isTrue);
      expect(editor.deleted, isTrue);

      // A fake editor is stored for a moved annotation.
      final other = layer.createAndAddNewEditor(
        offsetX: 0,
        offsetY: 0,
        isCentered: false,
      )!;
      other.annotationElementId = '43R';
      AnnotationEditor.deleteAnnotationElement(other);
      final fakes = fixture.pdfDocument.annotationStorage.entries
          .map((e) => e.value)
          .whereType<FakeEditor>()
          .toList();
      expect(fakes, hasLength(1));
      expect(fakes.single.serialize(), containsPair('id', '43R'));
      expect(fakes.single.serialize(), containsPair('deleted', true));
    });

    test('renderAnnotationElement prepends a content div', () async {
      final (_, editor) = await makeEditor();
      final annotation = _FakeEditable();
      final content = editor.renderAnnotationElement(annotation)!;
      expect(content.classList.contains('annotationContent'), isTrue);
      expect(content.classList.contains('ink'), isTrue);
      expect(annotation.container.firstElementChild, content);
      expect(editor.renderAnnotationElement(annotation), same(content));
      editor.resetAnnotationElement(annotation);
      expect(annotation.container.firstElementChild, isNull);

      editor.deleted = true;
      expect(editor.renderAnnotationElement(annotation), isNull);
      expect(annotation.hidden, isTrue);
    });
  });
}

class _FakeEditable implements EditableAnnotation {
  @override
  final web.HTMLElement container =
      web.document.createElement('div') as web.HTMLElement;

  bool hidden = false;

  @override
  Map<String, Object?> get data => const {'id': '1R'};

  @override
  int? get annotationEditorType => AnnotationEditorType.ink;

  @override
  void hide() => hidden = true;

  @override
  void show() => hidden = false;

  @override
  void updateEdited({
    List<double>? rect,
    EditorCommentData? popup,
    bool deleted = false,
  }) {}
}
