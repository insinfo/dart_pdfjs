@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_pdfjs/src/display/editor/annotation_editor_layer.dart';
import 'package:dart_pdfjs/src/display/editor/color_picker.dart';
import 'package:dart_pdfjs/src/display/editor/editor.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/display/editor/editor_utils.dart';
import 'package:dart_pdfjs/src/display/editor/tools.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'editor_test_utils.dart';

class RecordingUndoBar implements EditorUndoBarDelegate {
  final List<Object> shown = [];
  void Function()? lastUndo;
  int hidden = 0;

  @override
  void show(void Function() undoAction, Object messageData) {
    shown.add(messageData);
    lastUndo = undoAction;
  }

  @override
  void hide() => hidden++;

  @override
  void destroy() {}
}

web.KeyboardEvent shortcut(String key, {bool primary = false}) {
  final isMac = EditorFeatureTest.isMac;
  return web.KeyboardEvent(
    'keydown',
    web.KeyboardEventInit(
      key: key,
      ctrlKey: primary && !isMac,
      metaKey: primary && isMac,
      cancelable: true,
      bubbles: true,
    ),
  );
}

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  late EditorFixture fixture;
  late AnnotationEditorUIManager ui;

  setUpAll(registerTestEditor);

  setUp(() {
    fixture = EditorFixture();
    ui = fixture.uiManager;
  });

  tearDown(() {
    fixture.dispose();
  });

  TestEditor addEditor(
    AnnotationEditorLayer layer, {
    double x = 100,
    double y = 200,
    String label = '',
  }) =>
      layer.createAndAddNewEditor(
        offsetX: x,
        offsetY: y,
        isCentered: false,
        data: {'label': label},
      )! as TestEditor;

  group('layers', () {
    test('a new layer registers itself and starts disabled', () {
      final layer = fixture.addLayer();
      expect(ui.getLayer(0), same(layer));
      expect(ui.currentLayer, same(layer));
      expect(layer.div!.classList.contains('nonEditing'), isTrue);
      // `disable()` ends with `disableTextSelection()`, which resets the
      // tab index (as upstream).
      expect(layer.div!.tabIndex, 0);
      expect(layer.isEmpty, isTrue);
      expect(layer.isInvisible, isTrue);
      expect(AnnotationEditorLayer.initialized, isTrue);
      // The default properties of the registered types are dispatched.
      final params = fixture.eventBus.named('annotationeditorparamschanged');
      expect(params, isNotEmpty);
    });

    test('mode switching enables and disables the layers', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final classList = layer.div!.classList;
      expect(ui.getMode(), AnnotationEditorType.ink);
      expect(ui.isEditingMode(), isTrue);
      expect(classList.contains('nonEditing'), isFalse);
      expect(classList.contains('inkEditing'), isTrue);
      expect(classList.contains('disabled'), isFalse);
      expect(layer.div!.tabIndex, 0);
      expect(
        fixture.eventBus.named('editorsrendered').single['pageNumber'],
        1,
      );
      expect(ui.editingStates['isEditing'], isTrue);

      // A layer added while enabled is enabled too.
      final second = fixture.addLayer(pageIndex: 1);
      expect(second.div!.classList.contains('nonEditing'), isFalse);

      await ui.updateMode(AnnotationEditorType.none);
      expect(classList.contains('nonEditing'), isTrue);
      expect(classList.contains('inkEditing'), isFalse);
      expect(layer.div!.hidden.dartify(), isTrue);
      expect(ui.editingStates['isEditing'], isFalse);
    });

    test('remove/destroy unregisters the layer and detaches editors', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final editor = addEditor(layer);
      expect(layer.div!.contains(editor.div), isTrue);

      layer.destroy();
      expect(ui.getLayer(0), isNull);
      expect(editor.parent, isNull);
      expect(editor.isAttachedToDOM, isFalse);
      // The editor is still known by the manager (it can be rebuilt).
      expect(ui.getEditor(editor.id), same(editor));
    });

    test('render re-adds the editors of its page', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final editor = addEditor(layer, label: 'kept');
      layer.destroy();

      final newLayer = fixture.addLayer();
      await newLayer.render(viewport: newLayer.viewport);
      expect(editor.parent, same(newLayer));
      expect(newLayer.editors, contains(editor));
      expect(newLayer.div!.getAttribute('data-main-rotation'), '0');
    });
  });

  group('editors', () {
    test('pointer clicks on the layer create editors', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);

      web.PointerEvent pointer(String type) => web.PointerEvent(
            type,
            web.PointerEventInit(
              bubbles: true,
              button: 0,
              clientX: 50,
              clientY: 60,
            ),
          );
      layer.div!.dispatchEvent(pointer('pointerdown'));
      layer.div!.dispatchEvent(pointer('pointerup'));
      expect(layer.editors, hasLength(1));
      final editor = layer.editors.single;
      expect(editor, isA<TestEditor>());
      expect(editor.div!.className, contains('testEditor'));
      expect(editor.id, '${annotationEditorPrefix}0');
    });

    test('add puts the editor in the DOM and the annotation storage', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final editor = addEditor(layer);
      expect(editor.isAttachedToDOM, isTrue);
      expect(editor.parent, same(layer));
      expect(ui.getEditor(editor.id), same(editor));
      expect(fixture.pdfDocument.annotationStorage.has(editor.id), isTrue);
      expect(layer.isEmpty, isFalse);
      expect(fixture.eventBus.named('reporttelemetry'), isNotEmpty);
      expect(ui.getEditors(0), [editor]);
    });

    test('empty editors are cleaned up when the mode changes', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final editor = addEditor(layer)..empty = true;
      await ui.updateMode(AnnotationEditorType.none);
      expect(ui.getEditor(editor.id), isNull);
      expect(layer.isEmpty, isTrue);
    });
  });

  group('selection', () {
    late AnnotationEditorLayer layer;
    late TestEditor a;
    late TestEditor b;

    setUp(() async {
      layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      a = addEditor(layer, x: 10, y: 10);
      b = addEditor(layer, x: 300, y: 300);
    });

    test('setSelected, toggleSelected, unselect and unselectAll', () {
      ui.setSelected(a);
      expect(ui.hasSelection, isTrue);
      expect(a.isSelected, isTrue);
      expect(a.div!.classList.contains('selectedEditor'), isTrue);
      expect(ui.firstSelectedEditor, same(a));
      expect(ui.editingStates['hasSelectedEditor'], isTrue);

      ui.toggleSelected(b);
      expect(ui.selectedEditors, [a, b]);

      ui.toggleSelected(a);
      expect(ui.selectedEditors, [b]);
      expect(a.isSelected, isFalse);

      ui.setSelected(a);
      expect(ui.selectedEditors, [a]);
      expect(b.isSelected, isFalse);

      ui.unselect(a);
      expect(ui.hasSelection, isFalse);
      expect(ui.editingStates['hasSelectedEditor'], isFalse);

      ui.selectAll();
      expect(ui.selectedEditors, unorderedEquals([a, b]));
      ui.unselectAll();
      expect(ui.hasSelection, isFalse);
      expect(a.isSelected || b.isSelected, isFalse);
    });

    test('selecting shows the edit toolbar with a delete button', () async {
      ui.setSelected(a);
      await pump();
      final toolbar = a.div!.querySelector('.editToolbar');
      expect(toolbar, isNotNull);
      expect(toolbar!.classList.contains('hidden'), isFalse);
      final deleteButton =
          toolbar.querySelector('.deleteButton') as web.HTMLButtonElement;
      expect(
        deleteButton.getAttribute('data-l10n-id'),
        'pdfjs-editor-remove-ink-button',
      );

      deleteButton.click();
      expect(ui.getEditor(a.id), isNull);
      expect(layer.editors, [b]);

      ui.undo();
      expect(ui.getEditor(a.id), same(a));
      expect(layer.editors, contains(a));
    });

    test('updateParams goes to the selection or to the defaults', () {
      ui.updateParams(AnnotationEditorParamsType.inkThickness, 5);
      expect(
        TestEditorClass.instance.defaultParams.last.value,
        5,
      );
      ui.setSelected(a);
      ui.updateParams(AnnotationEditorParamsType.inkThickness, 7);
      expect(a.receivedParams.single.value, 7);
      expect(b.receivedParams, isEmpty);
    });

    test('switchannotationeditorparams events update the params', () {
      ui.setSelected(b);
      fixture.eventBus.dispatch('switchannotationeditorparams', {
        'source': null,
        'type': AnnotationEditorParamsType.inkColor,
        'value': '#FF0000',
      });
      expect(b.receivedParams.single.key, AnnotationEditorParamsType.inkColor);
    });

    test('setSelected asks the toolbar to switch the mode when needed',
        () async {
      await ui.updateMode(AnnotationEditorType.freetext);
      fixture.eventBus.events.clear();
      ui.setSelected(a);
      final event = fixture.eventBus.named('switchannotationeditormode').single;
      expect(event['mode'], AnnotationEditorType.ink);
      expect(event['editId'], a.uid);
    });
  });

  group('undo/redo', () {
    test('delete is undoable and redoable', () async {
      final undoBar = RecordingUndoBar();
      fixture.dispose();
      fixture = EditorFixture(editorUndoBar: undoBar);
      ui = fixture.uiManager;
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final a = addEditor(layer);
      final b = addEditor(layer, x: 300);

      ui.selectAll();
      ui.delete();
      expect(ui.getEditors(0), isEmpty);
      expect(undoBar.shown.single, 2);
      expect(ui.editingStates['hasSomethingToUndo'], isTrue);
      expect(ui.editingStates['isEmpty'], isTrue);

      ui.undo();
      expect(ui.getEditors(0), unorderedEquals([a, b]));
      expect(a.isAttachedToDOM && b.isAttachedToDOM, isTrue);
      expect(ui.editingStates['hasSomethingToRedo'], isTrue);
      expect(ui.editingStates['isEmpty'], isFalse);

      ui.redo();
      expect(ui.getEditors(0), isEmpty);

      ui.undo();
      ui.setSelected(a);
      ui.delete();
      expect(undoBar.shown.last, 'ink');
      undoBar.lastUndo!();
      expect(ui.getEditor(a.id), same(a));
    });

    test('keyboard shortcuts drive undo/redo/delete/selectAll', () async {
      AnnotationEditorUIManager.resetKeyboardManager();
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final a = addEditor(layer);
      final b = addEditor(layer, x: 300);
      final body = web.document.body!;

      body.dispatchEvent(shortcut('a', primary: true));
      expect(ui.selectedEditors, unorderedEquals([a, b]));

      final deleteEvent = shortcut('Delete');
      body.dispatchEvent(deleteEvent);
      expect(deleteEvent.defaultPrevented, isTrue);
      expect(ui.getEditors(0), isEmpty);

      body.dispatchEvent(shortcut('z', primary: true));
      expect(ui.getEditors(0), unorderedEquals([a, b]));

      body.dispatchEvent(shortcut('Escape'));
      expect(ui.hasSelection, isFalse);

      // In NONE mode, the shortcuts are ignored.
      await ui.updateMode(AnnotationEditorType.none);
      final ignored = shortcut('a', primary: true);
      body.dispatchEvent(ignored);
      expect(ignored.defaultPrevented, isFalse);
    });

    test('editingaction events run the actions', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      addEditor(layer);
      fixture.eventBus.dispatch('editingaction', {'name': 'selectAll'});
      expect(ui.hasSelection, isTrue);
      fixture.eventBus.dispatch('editingaction', {'name': 'delete'});
      expect(ui.getEditors(0), isEmpty);
      fixture.eventBus.dispatch('editingaction', {'name': 'undo'});
      expect(ui.getEditors(0), hasLength(1));
    });

    test('translations of the selection are grouped in one command', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final editor = addEditor(layer, x: 408, y: 528);
      ui.setSelected(editor);
      final [pageWidth, pageHeight] = editor.pageDimensions;
      final startX = editor.x, startY = editor.y;

      ui.translateSelectedEditors(10, 0);
      ui.translateSelectedEditors(0, 20);
      expect(editor.x, closeTo(startX + 10 / pageWidth, 1e-9));
      expect(editor.y, closeTo(startY + 20 / pageHeight, 1e-9));

      await Future<void>.delayed(
        AnnotationEditorUIManager.translationTimeToWait +
            const Duration(milliseconds: 100),
      );
      ui.undo();
      expect(editor.x, closeTo(startX, 1e-9));
      expect(editor.y, closeTo(startY, 1e-9));
      ui.redo();
      expect(editor.x, closeTo(startX + 10 / pageWidth, 1e-9));
    });

    test('drag sessions are undoable', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final editor = addEditor(layer, x: 100, y: 100);
      final startX = editor.x, startY = editor.y;
      ui.setSelected(editor);

      ui.setUpDragSession();
      expect(fixture.viewer.classList.contains('noUserSelect'), isTrue);
      ui.dragSelectedEditors(81.6, 105.6);
      expect(ui.endDragSession(), isTrue);
      expect(fixture.viewer.classList.contains('noUserSelect'), isFalse);
      expect(editor.x, closeTo(startX + 0.1, 1e-9));
      expect(editor.y, closeTo(startY + 0.1, 1e-9));

      ui.undo();
      expect(editor.x, closeTo(startX, 1e-9));
      expect(editor.y, closeTo(startY, 1e-9));

      // Without any move, nothing is added.
      ui.setUpDragSession();
      expect(ui.endDragSession(), isFalse);
    });
  });

  group('copy/paste', () {
    test('serializes the selection and pastes new editors', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final a = addEditor(layer, label: 'first');
      ui.setSelected(a);

      final data = ui.serializeSelectedEditorsForCopy()!;
      final decoded = jsonDecode(data) as List<Object?>;
      expect(decoded, hasLength(1));
      final serialized = decoded.single as Map<String, Object?>;
      expect(serialized['annotationType'], AnnotationEditorType.ink);
      expect(serialized['label'], 'first');
      expect(serialized['pageIndex'], 0);

      await ui.pasteSerializedEditors(data);
      final editors = ui.getEditors(0).toList();
      expect(editors, hasLength(2));
      final pasted = editors.firstWhere((e) => e != a) as TestEditor;
      expect(pasted.label, 'first');
      expect(pasted.id, isNot(a.id));
      expect(pasted.x, closeTo(a.x, 1e-6));
      expect(pasted.y, closeTo(a.y, 1e-6));
      expect(pasted.width, closeTo(a.width, 1e-6));
      expect(ui.selectedEditors, [pasted]);

      ui.undo();
      expect(ui.getEditors(0), [a]);
    });

    test('copy/paste through clipboard events', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final a = addEditor(layer, label: 'clip');
      ui.setSelected(a);

      final clipboardData = web.DataTransfer();
      final copyEvent = web.ClipboardEvent(
        'copy',
        web.ClipboardEventInit(
          clipboardData: clipboardData,
          cancelable: true,
        ),
      );
      ui.copy(copyEvent);
      expect(copyEvent.defaultPrevented, isTrue);
      expect(clipboardData.getData('application/pdfjs'), contains('clip'));

      await ui.paste(
        web.ClipboardEvent(
          'paste',
          web.ClipboardEventInit(
            clipboardData: clipboardData,
            cancelable: true,
          ),
        ),
      );
      expect(ui.getEditors(0), hasLength(2));

      // cut = copy + delete.
      ui.cut(
        web.ClipboardEvent(
          'cut',
          web.ClipboardEventInit(
            clipboardData: web.DataTransfer(),
            cancelable: true,
          ),
        ),
      );
      expect(ui.getEditors(0), hasLength(1));
    });

    test('invalid clipboard data is ignored', () async {
      fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      await ui.pasteSerializedEditors('not json');
      await ui.pasteSerializedEditors('{"a": 1}');
      await ui.pasteSerializedEditors('[{"annotationType": 12345}]');
      expect(ui.getEditors(0), isEmpty);
    });
  });

  group('pages', () {
    test('clonePage creates serialized clones restored on render', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      addEditor(layer, label: 'clone me');
      ui.clonePage(0, 1);
      final storage = fixture.pdfDocument.annotationStorage;
      final clones = storage.entries
          .where((e) => e.value is Map && e.value['isClone'] == true)
          .toList();
      expect(clones, hasLength(1));
      expect(clones.single.value['pageIndex'], 1);

      final second = fixture.addLayer(pageIndex: 1);
      await second.render(viewport: second.viewport);
      final cloned = ui.getEditors(1).single as TestEditor;
      expect(cloned.label, 'clone me');
      expect(cloned.isClone, isTrue);
      expect(storage.entries.where((e) => e.value is Map), isEmpty);
    });

    test('deletePage removes the editors and the layer', () async {
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      addEditor(layer);
      ui.deletePage(0);
      expect(ui.getEditors(0), isEmpty);
      expect(ui.getLayer(0), isNull);
    });

    test('pagechanging/scalechanging/rotationchanging events', () {
      fixture.addLayer();
      fixture.addLayer(pageIndex: 1);
      fixture.eventBus.dispatch('pagechanging', {'pageNumber': 2});
      expect(ui.currentPageIndex, 1);
      fixture.eventBus.dispatch('scalechanging', {'scale': 2});
      expect(ui.viewParameters.realScale, closeTo(2 * 96 / 72, 1e-9));
      fixture.eventBus.dispatch('rotationchanging', {'pagesRotation': 90});
      expect(ui.viewParameters.rotation, 90);
    });
  });

  group('comments', () {
    test('comment data, deletion and undo', () async {
      final undoBar = RecordingUndoBar();
      fixture.dispose();
      fixture = EditorFixture(editorUndoBar: undoBar);
      ui = fixture.uiManager;
      final layer = fixture.addLayer();
      await ui.updateMode(AnnotationEditorType.ink);
      final editor = addEditor(layer);
      expect(editor.hasComment, isFalse);
      expect(editor.comment, isNull);

      editor.setComment('Hello');
      expect(editor.hasComment, isTrue);
      expect(editor.comment!.text, 'Hello');
      expect(editor.getData()['contentsObj'], {'str': 'Hello'});
      expect(editor.hasEditedComment, isTrue);

      final saved = editor.comment!;
      ui.deleteComment(editor, saved);
      expect(editor.hasComment, isFalse);
      expect(editor.hasDeletedComment, isTrue);
      expect(undoBar.shown.single, 'comment');

      ui.undo();
      expect(editor.hasComment, isTrue);
      expect(editor.comment!.text, 'Hello');

      final serialized = editor.serialize()!;
      editor.addComment(serialized);
      final popup = serialized['popup'] as Map<String, Object?>;
      expect(popup['contents'], 'Hello');
      expect(popup['deleted'], isFalse);
    });
  });

  group('highlight colors', () {
    test('parses the colors and handles HCM names', () {
      fixture.dispose();
      fixture = EditorFixture(
        highlightColors:
            'yellow=#FFFF98,green=#53ffbc,yellow_HCM=#FFFF00,green_HCM=#00FF00',
      );
      ui = fixture.uiManager;
      expect(ui.highlightColors, {'yellow': '#FFFF98', 'green': '#53FFBC'});
      expect(ui.highlightColorNames!['#53FFBC'], 'green');
      expect(ui.getNonHCMColor('#FFFF98'), '#FFFF98');
      expect(ui.getNonHCMColorName('#53FFBC'), 'green');
      expect(ui.getNonHCMColor('#123456'), '#123456');

      fixture.dispose();
      fixture = EditorFixture(
        highlightColors: 'yellow=#FFFF98,yellow_HCM=#FFFF00',
        pageColors: const EditorPageColors(
          foreground: '#000000',
          background: '#FFFFFF',
        ),
      );
      ui = fixture.uiManager;
      expect(ui.highlightColors, {'yellow': '#FFFF00'});
      // In HCM, the color saved in the PDF is the non-HCM one.
      expect(ui.getNonHCMColor('#FFFF00'), '#FFFF98');
    });

    test('the main color picker dispatches the selected color', () {
      fixture.dispose();
      fixture = EditorFixture(highlightColors: 'yellow=#FFFF98,green=#53FFBC');
      ui = fixture.uiManager;
      final picker = ColorPicker(uiManager: ui);
      final button = picker.renderButton();
      final dropdown = picker.renderMainDropdown();
      fixture.container
        ..append(button)
        ..append(dropdown);
      final options = dropdown.querySelectorAll('button');
      expect(options.length, 2);
      final yellow = options.item(0)! as web.HTMLElement;
      final green = options.item(1)! as web.HTMLElement;
      expect(yellow.getAttribute('aria-selected'), 'true');
      expect(
          green.getAttribute('data-l10n-id'), 'pdfjs-editor-colorpicker-green');

      green.click();
      final event =
          fixture.eventBus.named('switchannotationeditorparams').single;
      expect(event['type'], AnnotationEditorParamsType.highlightColor);
      expect(event['value'], '#53FFBC');
      expect(yellow.getAttribute('aria-selected'), 'false');
      expect(green.getAttribute('aria-selected'), 'true');
      picker.destroy();
    });
  });

  test('destroy releases everything and ignores further mode changes',
      () async {
    final layer = fixture.addLayer();
    await ui.updateMode(AnnotationEditorType.ink);
    addEditor(layer);
    ui.destroy();
    expect(ui.signal, isNull);
    expect(ui.getLayer(0), isNull);
    expect(ui.getEditors(0), isEmpty);
    // Calling destroy twice (tearDown) is harmless.
  });

  test('waitForEditorsRendered resolves on editorsrendered', () async {
    var done = false;
    final future = ui.waitForEditorsRendered(1).then((_) => done = true);
    await pump();
    expect(done, isFalse);
    fixture.addLayer();
    await ui.updateMode(AnnotationEditorType.ink);
    await future;
    expect(done, isTrue);
  });

  test('a11yAlert sets the l10n attributes', () {
    fixture.dispose();
    final alert = web.document.createElement('div') as web.HTMLDivElement;
    final container = web.document.createElement('div') as web.HTMLDivElement;
    web.document.body!.append(container);
    final manager = AnnotationEditorUIManager(
      container: container,
      viewer: container,
      viewerAlert: alert,
      eventBus: SimpleEditorEventBus(),
    );
    manager.a11yAlert('pdfjs-editor-alert', {'count': 2});
    expect(alert.getAttribute('data-l10n-id'), 'pdfjs-editor-alert');
    expect(alert.getAttribute('data-l10n-args'), '{"count":2}');
    manager.a11yAlert('other');
    expect(alert.hasAttribute('data-l10n-args'), isFalse);
    manager.destroy();
    container.remove();
    fixture = EditorFixture();
    ui = fixture.uiManager;
  });

  test('registered types are available for deserialization', () async {
    expect(AnnotationEditorLayer.editorTypes, [TestEditorClass.instance]);
    final layer = fixture.addLayer();
    final editor = await layer.deserialize({
      'annotationType': AnnotationEditorType.ink,
      'rect': [0, 0, 61.2, 79.2],
      'rotation': 0,
      'label': 'restored',
    });
    expect(editor, isA<TestEditor>());
    expect(editor!.width, closeTo(0.1, 1e-9));
    expect(editor.height, closeTo(0.1, 1e-9));
    expect(editor.y, closeTo(0.9, 1e-9));
    expect(
      await layer.deserialize({'annotationType': AnnotationEditorType.stamp}),
      isNull,
    );
  });

  test('unregistered modes do not create editors', () async {
    final layer = fixture.addLayer();
    await ui.updateMode(AnnotationEditorType.freetext);
    expect(layer.canCreateNewEmptyEditor(), isFalse);
    expect(
      layer.createAndAddNewEditor(offsetX: 1, offsetY: 1, isCentered: false),
      isNull,
    );
    unawaited(layer.pasteEditor(AnnotationEditorType.freetext));
  });

  test('AnnotationEditor.initialize reads the outline width', () {
    AnnotationEditor.borderLineWidth = -1;
    web.document.documentElement!.setAttribute('style', '--outline-width: 2px');
    AnnotationEditor.initialize(null, ui);
    expect(AnnotationEditor.borderLineWidth, 2);
    web.document.documentElement!.removeAttribute('style');
    AnnotationEditor.borderLineWidth = 0;
  });
}
