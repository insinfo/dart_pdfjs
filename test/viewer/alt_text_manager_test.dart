// Copyright 2023 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:dart_pdfjs/pdfjs_web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/alt_text_manager.dart';
import '../../example/src/event_utils.dart';
import '../../example/src/overlay_manager.dart';
import '../display/editor/editor_test_utils.dart' show FakePdfDocument;

const String _dialogHtml = '''
<dialog class="dialog altText" id="altTextDialog">
  <div id="altTextContainer" class="mainContainer">
    <input type="radio" id="descriptionButton" name="altTextOption" checked />
    <textarea id="descriptionTextarea"></textarea>
    <input type="radio" id="decorativeButton" name="altTextOption" />
    <button id="altTextCancel" type="button">Cancel</button>
    <button id="altTextSave" type="button">Save</button>
  </div>
</dialog>
''';

String _makePngUrl({int width = 40, int height = 20}) {
  final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement
    ..width = width
    ..height = height;
  final ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
  ctx.fillStyle = 'red'.toJS;
  ctx.fillRect(0, 0, width, height);
  return canvas.toDataURL('image/png');
}

Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: 'condition not met in time');
}

Map<String, web.Element?> _group(web.Element root) => {
      'dialog': root.querySelector('#altTextDialog'),
      'optionDescription': root.querySelector('#descriptionButton'),
      'optionDecorative': root.querySelector('#decorativeButton'),
      'textarea': root.querySelector('#descriptionTextarea'),
      'cancelButton': root.querySelector('#altTextCancel'),
      'saveButton': root.querySelector('#altTextSave'),
    };

class _Fixture {
  _Fixture() {
    host.innerHTML = _dialogHtml.toJS;
    web.document.body!.append(host);
    container.tabIndex = 0;
    container.append(viewer);
    web.document.body!.append(container);
    eventBus.on('reporttelemetry', (data) {
      final details = (data! as Map)['details']! as Map;
      telemetry.add(Map<Object?, Object?>.of(details['data']! as Map));
    });
    elements = AltTextDialogElements.fromMap(_group(host))!;
    manager = AltTextManager(elements, container, overlayManager, eventBus);
    dialog.addEventListener(
      'close',
      ((web.Event _) {
        _closeCount++;
      }).toJS,
    );
    uiManager = AnnotationEditorUIManager(
      container: container,
      viewer: viewer,
      eventBus: eventBus,
      pdfDocument: FakePdfDocument(),
      altTextManager: manager,
    );
    uiManager.viewParameters.realScale = 1;
    final div = web.document.createElement('div') as web.HTMLDivElement
      ..className = 'annotationEditorLayer';
    div.style
      ..position = 'relative'
      ..width = '612px'
      ..height = '792px';
    viewer.append(div);
    layer = AnnotationEditorLayer(
      uiManager: uiManager,
      pageIndex: 0,
      div: div,
      viewport: PageViewport(
        viewBox: const [0, 0, 612, 792],
        scale: 1,
        rotation: 0,
        dontFlip: true,
      ),
    );
  }

  final web.HTMLDivElement host =
      web.document.createElement('div') as web.HTMLDivElement;
  final web.HTMLDivElement container =
      web.document.createElement('div') as web.HTMLDivElement;
  final web.HTMLDivElement viewer =
      web.document.createElement('div') as web.HTMLDivElement;
  final EventBus eventBus = EventBus();
  final OverlayManager overlayManager = OverlayManager();
  final List<Map<Object?, Object?>> telemetry = [];
  late final AltTextDialogElements elements;
  late final AltTextManager manager;
  late final AnnotationEditorUIManager uiManager;
  late final AnnotationEditorLayer layer;

  web.HTMLDialogElement get dialog => elements.dialog;

  Future<StampEditor> addStamp() async {
    await uiManager.updateMode(AnnotationEditorType.stamp);
    final editor = layer.createAndAddNewEditor(
      offsetX: 100,
      offsetY: 100,
      isCentered: false,
      data: {'bitmapUrl': _makePngUrl()},
    )! as StampEditor;
    await editor.bitmapPromise;
    return editor;
  }

  int _closeCount = 0;

  int _seenCloses = 0;

  /// Waits for the next `close` event of the dialog (handled by the manager,
  /// whose listener has been registered first).
  Future<void> waitForClosed() async {
    await _waitFor(() => _closeCount > _seenCloses);
    _seenCloses = _closeCount;
    expect(dialog.open, isFalse);
  }

  Iterable<Map<Object?, Object?>> telemetryFor(String action) =>
      telemetry.where((data) => data['action'] == action);

  void dispose() {
    if (dialog.open) {
      dialog.close();
    }
    uiManager.destroy();
    host.remove();
    container.remove();
  }
}

void main() {
  late _Fixture fixture;

  setUpAll(registerDefaultEditorTypes);

  setUp(() {
    fixture = _Fixture();
  });

  tearDown(() {
    fixture.dispose();
  });

  test('fromMap requires all the dialog elements', () {
    final group = _group(fixture.host);
    expect(AltTextDialogElements.fromMap(group), isNotNull);
    for (final key in group.keys) {
      final incomplete = Map<String, web.Element?>.of(group)..[key] = null;
      expect(AltTextDialogElements.fromMap(incomplete), isNull, reason: key);
    }
  });

  test('opens the dialog for an editor with the description option', () async {
    final editor = await fixture.addStamp();
    await fixture.manager.editAltText(fixture.uiManager, editor);

    expect(fixture.dialog.open, isTrue);
    expect(fixture.overlayManager.active, fixture.dialog);
    expect(fixture.elements.optionDescription.checked, isTrue);
    expect(fixture.elements.optionDecorative.checked, isFalse);
    expect(fixture.elements.textarea.value, '');
    expect(fixture.elements.textarea.disabled, isFalse);

    // The backdrop mask is added once.
    final mask = fixture.dialog.querySelector('mask#alttext-manager-mask');
    expect(mask, isNotNull);
    expect(mask!.querySelectorAll('rect').length, 2);
    expect(fixture.dialog.querySelectorAll('svg').length, 1);

    // A second editor can't be edited while the dialog is open.
    final other = await fixture.addStamp();
    await fixture.manager.editAltText(fixture.uiManager, other);
    expect(fixture.overlayManager.active, fixture.dialog);
  });

  test('saving sets the alt text data of the editor', () async {
    final editor = await fixture.addStamp();
    await fixture.manager.editAltText(fixture.uiManager, editor);
    fixture.elements.textarea.value = '  Hello World  ';
    fixture.elements.saveButton.click();
    await fixture.waitForClosed();

    expect(editor.altTextData?.altText, 'Hello World');
    expect(editor.altTextData?.decorative, isFalse);
    expect(fixture.overlayManager.active, isNull);
    final button = editor.div!.querySelector('button.altText');
    expect(button?.classList.contains('done'), isTrue);

    final save = fixture.telemetryFor('alt_text_save').single;
    expect(save['alt_text_description'], isTrue);
    expect(save['alt_text_edit'], isFalse);
    expect(save['alt_text_decorative'], isFalse);
    expect(fixture.telemetryFor('alt_text_cancel'), isEmpty);

    // Reopen: the previous alt text is shown and changing it is an edit.
    await fixture.manager.editAltText(fixture.uiManager, editor);
    expect(fixture.elements.textarea.value, 'Hello World');
    fixture.elements.textarea.value = 'a' * 512;
    fixture.elements.saveButton.click();
    await fixture.waitForClosed();
    expect(editor.altTextData?.altText, 'a' * 512);
    expect(fixture.telemetryFor('alt_text_save').last['alt_text_edit'], isTrue);
  });

  test('cancel leaves the alt text unchanged', () async {
    final editor = await fixture.addStamp();
    editor.altTextData = const AltTextData(altText: 'Hello World');
    await fixture.manager.editAltText(fixture.uiManager, editor);
    fixture.elements.textarea.value = 'Hello PDF.js';
    fixture.elements.cancelButton.click();
    await fixture.waitForClosed();

    expect(editor.altTextData?.altText, 'Hello World');
    final cancel = fixture.telemetryFor('alt_text_cancel').single;
    expect(cancel['alt_text_keyboard'], isTrue);
  });

  test('toggles between decorative and description', () async {
    final editor = await fixture.addStamp();
    editor.altTextData = const AltTextData(altText: 'Hello World');
    await fixture.manager.editAltText(fixture.uiManager, editor);

    fixture.elements.optionDecorative.checked = true;
    fixture.elements.optionDecorative.dispatchEvent(web.Event('change'));
    expect(fixture.elements.textarea.disabled, isTrue);
    fixture.elements.saveButton.click();
    await fixture.waitForClosed();
    expect(editor.altTextData?.decorative, isTrue);
    expect(editor.altTextData?.altText, 'Hello World');

    // The decorative option is restored when reopening the dialog.
    await fixture.manager.editAltText(fixture.uiManager, editor);
    expect(fixture.elements.optionDecorative.checked, isTrue);
    expect(fixture.elements.optionDescription.checked, isFalse);
    expect(fixture.elements.textarea.disabled, isTrue);

    fixture.elements.optionDescription.checked = true;
    fixture.elements.optionDescription.dispatchEvent(web.Event('change'));
    expect(fixture.elements.textarea.disabled, isFalse);
    fixture.elements.saveButton.click();
    await fixture.waitForClosed();
    expect(editor.altTextData?.decorative, isFalse);
    expect(editor.altTextData?.altText, 'Hello World');

    // Removing the alt text removes the "done" state of the button.
    await fixture.manager.editAltText(fixture.uiManager, editor);
    fixture.elements.textarea.value = '';
    fixture.elements.saveButton.click();
    await fixture.waitForClosed();
    expect(editor.altTextData?.altText, '');
    final button = editor.div!.querySelector('button.altText');
    expect(button?.classList.contains('done'), isFalse);
  });

  test('Ctrl+Enter in the textarea saves', () async {
    final editor = await fixture.addStamp();
    await fixture.manager.editAltText(fixture.uiManager, editor);
    fixture.elements.textarea.value = 'From the keyboard';
    fixture.elements.textarea.dispatchEvent(
      web.KeyboardEvent(
        'keydown',
        web.KeyboardEventInit(key: 'Enter', ctrlKey: true),
      ),
    );
    await fixture.waitForClosed();
    expect(editor.altTextData?.altText, 'From the keyboard');
    expect(
      fixture.telemetryFor('alt_text_save').single['alt_text_keyboard'],
      isTrue,
    );
  });

  test('a pointer click is reported in the telemetry', () async {
    final editor = await fixture.addStamp();
    await fixture.manager.editAltText(fixture.uiManager, editor);
    fixture.elements.textarea.dispatchEvent(
      web.MouseEvent('click', web.MouseEventInit(detail: 1)),
    );
    fixture.elements.textarea.value = 'With the mouse';
    fixture.elements.saveButton.click();
    await fixture.waitForClosed();
    expect(
      fixture.telemetryFor('alt_text_save').single['alt_text_keyboard'],
      isFalse,
    );
  });

  test('the context menu is only allowed in the textarea', () async {
    web.MouseEvent contextMenu() => web.MouseEvent(
        'contextmenu', web.MouseEventInit(bubbles: true, cancelable: true));
    expect(fixture.elements.saveButton.dispatchEvent(contextMenu()), isFalse);
    final event = contextMenu();
    fixture.elements.textarea.dispatchEvent(event);
    expect(event.defaultPrevented, isFalse);
  });

  test('positions the dialog next to the editor on resize', () async {
    final editor = await fixture.addStamp();
    await fixture.manager.editAltText(fixture.uiManager, editor);
    final rect =
        fixture.dialog.querySelectorAll('rect').item(1)! as web.Element;
    expect(rect.getAttribute('width'), isNotNull);
    expect(rect.getAttribute('x'), isNotNull);

    final editorRect = editor.getClientDimensions();
    final windowW = web.window.innerWidth;
    expect(
      double.parse(rect.getAttribute('x')!),
      closeTo(editorRect.x / windowW, 1e-6),
    );

    // Make some room on the right of the editor: the dialog goes there.
    fixture.dialog.style
      ..width = '100px'
      ..height = '50px'
      ..left = '';
    fixture.eventBus.dispatch('resize', {'source': null});
    expect(fixture.dialog.classList.contains('positioned'), isTrue);
    expect(
      double.parse(fixture.dialog.style.left.replaceAll('px', '')),
      // The style value is rounded by the browser.
      closeTo(editorRect.x + editorRect.width + 10, 1e-3),
    );
    expect(fixture.dialog.style.top, endsWith('px'));

    // After closing, resizing doesn't move the dialog anymore.
    fixture.elements.cancelButton.click();
    await fixture.waitForClosed();
    fixture.dialog.style.left = '';
    fixture.eventBus.dispatch('resize', {'source': null});
    expect(fixture.dialog.style.left, '');
  });

  test('destroy closes the dialog and removes the mask', () async {
    final editor = await fixture.addStamp();
    await fixture.manager.editAltText(fixture.uiManager, editor);
    fixture.manager.destroy();
    await fixture.waitForClosed();
    expect(fixture.overlayManager.active, isNull);
    expect(fixture.dialog.querySelector('svg'), isNull);
    expect(fixture.telemetryFor('alt_text_cancel'), hasLength(1));
  });
}
