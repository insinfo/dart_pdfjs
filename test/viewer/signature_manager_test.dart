// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_pdfjs/pdfjs_web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/event_utils.dart';
import '../../example/src/generic_signature_storage.dart';
import '../../example/src/overlay_manager.dart';
import '../../example/src/signature_manager.dart';
import '../../example/src/viewer_storage.dart';
import '../display/editor/editor_test_utils.dart' show FakePdfDocument;

// A subset of example/index.html (the two signature dialogs and the
// signature toolbar).
const _html = '''
<div id="editorSignatureParamsToolbar">
  <div id="addSignatureDoorHanger">
    <button id="editorSignatureAddSignature" type="button"></button>
  </div>
</div>
<dialog class="dialog signatureDialog" id="addSignatureDialog">
  <div role="tablist" id="addSignatureOptions">
    <button id="addSignatureTypeButton" type="button" role="tab" aria-selected="true" tabindex="0"></button>
    <button id="addSignatureDrawButton" type="button" role="tab" aria-selected="false" tabindex="0"></button>
    <button id="addSignatureImageButton" type="button" role="tab" aria-selected="false" tabindex="-1"></button>
  </div>
  <div id="addSignatureActionContainer" data-selected="type">
    <div id="addSignatureTypeContainer" role="tabpanel">
      <input id="addSignatureTypeInput" type="text" tabindex="0" />
    </div>
    <div id="addSignatureDrawContainer" role="tabpanel" tabindex="-1">
      <svg id="addSignatureDraw" xmlns="http://www.w3.org/2000/svg" style="display: block; width: 400px; height: 200px"></svg>
      <span id="addSignatureDrawPlaceholder" style="display: block; width: 400px; height: 50px"></span>
      <input type="range" id="addSignatureDrawThickness" min="1" max="5" step="1" value="1" data-l10n-args='{ "thickness": 1 }' tabindex="0" />
    </div>
    <div id="addSignatureImageContainer" role="tabpanel" tabindex="-1">
      <svg id="addSignatureImage" xmlns="http://www.w3.org/2000/svg"></svg>
      <div id="addSignatureImagePlaceholder">
        <label id="addSignatureImageBrowse" for="addSignatureFilePicker" tabindex="0"><a></a></label>
        <input id="addSignatureFilePicker" type="file" />
      </div>
    </div>
    <div id="addSignatureControls">
      <span id="addSignatureDescription" class="inputWithClearButton">
        <input id="addSignatureDescInput" type="text" tabindex="0" />
        <button class="clearInputButton" type="button" tabindex="0" aria-hidden="true"></button>
      </span>
      <button id="clearSignatureButton" type="button" tabindex="0"><span></span></button>
      <div id="addSignatureSaveContainer">
        <input type="checkbox" id="addSignatureSaveCheckbox" />
      </div>
    </div>
    <div id="addSignatureError" hidden="true" class="messageBar">
      <span id="addSignatureErrorTitle" class="title" data-l10n-id="pdfjs-editor-add-signature-image-upload-error-title"></span>
      <span id="addSignatureErrorDescription" class="description" data-l10n-id="pdfjs-editor-add-signature-image-upload-error-description"></span>
      <button id="addSignatureErrorCloseButton" class="closeButton" type="button" tabindex="0"></button>
    </div>
    <button id="addSignatureCancelButton" type="button" tabindex="0"></button>
    <button id="addSignatureAddButton" type="button" disabled tabindex="0"></button>
  </div>
</dialog>
<dialog class="dialog signatureDialog" id="editSignatureDescriptionDialog">
  <span id="editSignatureDescription" class="inputWithClearButton">
    <input id="editSignatureDescInput" type="text" tabindex="0" />
    <button class="clearInputButton" type="button" tabindex="0" aria-hidden="true"></button>
  </span>
  <svg id="editSignatureView" xmlns="http://www.w3.org/2000/svg"></svg>
  <button id="editSignatureCancelButton" type="button" tabindex="0"></button>
  <button id="editSignatureUpdateButton" type="button" disabled tabindex="0"></button>
</dialog>
''';

const _addSignatureIds = {
  'dialog': 'addSignatureDialog',
  'panels': 'addSignatureActionContainer',
  'typeButton': 'addSignatureTypeButton',
  'typeInput': 'addSignatureTypeInput',
  'drawButton': 'addSignatureDrawButton',
  'drawSVG': 'addSignatureDraw',
  'drawPlaceholder': 'addSignatureDrawPlaceholder',
  'drawThickness': 'addSignatureDrawThickness',
  'imageButton': 'addSignatureImageButton',
  'imageSVG': 'addSignatureImage',
  'imagePlaceholder': 'addSignatureImagePlaceholder',
  'imagePicker': 'addSignatureFilePicker',
  'imagePickerLink': 'addSignatureImageBrowse',
  'description': 'addSignatureDescription',
  'clearButton': 'clearSignatureButton',
  'saveContainer': 'addSignatureSaveContainer',
  'saveCheckbox': 'addSignatureSaveCheckbox',
  'errorBar': 'addSignatureError',
  'errorTitle': 'addSignatureErrorTitle',
  'errorDescription': 'addSignatureErrorDescription',
  'errorCloseButton': 'addSignatureErrorCloseButton',
  'cancelButton': 'addSignatureCancelButton',
  'addButton': 'addSignatureAddButton',
};

const _editSignatureIds = {
  'dialog': 'editSignatureDescriptionDialog',
  'description': 'editSignatureDescription',
  'editSignatureView': 'editSignatureView',
  'cancelButton': 'editSignatureCancelButton',
  'updateButton': 'editSignatureUpdateButton',
};

Map<String, web.Element?> _group(Map<String, String> ids) => {
      for (final MapEntry(key: name, value: id) in ids.entries)
        name: web.document.getElementById(id),
    };

class _FakeL10n implements EditorL10n {
  @override
  Future<String?> get(
    String id, {
    Map<String, dynamic>? args,
    String? fallback,
  }) async =>
      id == 'pdfjs-editor-add-signature-description-default-when-drawing'
          ? 'Signature'
          : id;
}

class _UuidSequence {
  int _next = 0;

  String next() => 'uuid-${_next++}';
}

T _byId<T extends JSObject>(String id) => web.document.getElementById(id)! as T;

web.HTMLInputElement get _typeInput => _byId('addSignatureTypeInput');

web.HTMLInputElement get _descInput => _byId('addSignatureDescInput');

web.HTMLButtonElement get _clearDescButton =>
    _byId<web.HTMLElement>('addSignatureDescription').lastElementChild!
        as web.HTMLButtonElement;

web.HTMLButtonElement get _addButton => _byId('addSignatureAddButton');

web.HTMLInputElement get _saveCheckbox => _byId('addSignatureSaveCheckbox');

web.HTMLDialogElement get _dialog => _byId('addSignatureDialog');

web.HTMLDialogElement get _editDialog =>
    _byId('editSignatureDescriptionDialog');

web.HTMLElement get _toolbarAddButton => _byId('editorSignatureAddSignature');

void _type(web.HTMLInputElement input, String text) {
  input.value = text;
  input.dispatchEvent(web.Event('input'));
}

Future<void> _pump([int times = 5]) async {
  for (var i = 0; i < times; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Completes on the next `close` event of [dialog].
Future<void> _closed(web.HTMLDialogElement dialog) {
  final completer = Completer<void>();
  dialog.addEventListener(
    'close',
    ((web.Event _) => completer.complete()).toJS,
    web.AddEventListenerOptions(once: true),
  );
  return completer.future;
}

/// Wait until [condition] is true (or fail after a while).
Future<void> _waitFor(bool Function() condition, [String? reason]) async {
  for (var i = 0; i < 200; i++) {
    if (condition()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Timeout: ${reason ?? 'condition not met'}');
}

/// The saved signature buttons in the toolbar.
List<web.Element> _savedButtons() {
  final result = <web.Element>[];
  final list = _toolbarAddButton.parentElement!.querySelectorAll(
    '.toolbarAddSignatureButtonContainer',
  );
  for (var i = 0; i < list.length; i++) {
    result.add(list.item(i)! as web.Element);
  }
  return result;
}

void main() {
  late web.HTMLDivElement host;
  late web.HTMLDivElement container;
  late web.HTMLDivElement viewer;
  late EventBus eventBus;
  late MemoryViewerStorage viewerStorage;
  late SignatureStorage storage;
  late OverlayManager overlayManager;
  late SignatureManager manager;
  late AnnotationEditorUIManager uiManager;
  late AnnotationEditorLayer layer;
  late List<Map<Object?, Object?>> telemetry;

  setUpAll(() {
    AnnotationEditorLayer.resetEditorTypes();
    registerDefaultEditorTypes();
  });

  /// The last `pdfjs.signature.created` telemetry.
  Map<Object?, Object?> created() => telemetry.lastWhere(
        (data) => data['action'] == 'pdfjs.signature.created',
      );

  SignatureManager createManager() => SignatureManager(
        SignatureManagerElements.fromMap(_group(_addSignatureIds))!,
        EditSignatureElements.fromMap(_group(_editSignatureIds))!,
        _toolbarAddButton,
        overlayManager,
        _FakeL10n(),
        storage,
        eventBus,
      );

  setUp(() async {
    AnnotationEditorLayer.initialized = false;
    host = web.document.createElement('div') as web.HTMLDivElement
      ..innerHTML = _html.toJS;
    web.document.body!.append(host);

    eventBus = EventBus();
    telemetry = [];
    eventBus.on('reporttelemetry', (data) {
      final details = (data! as Map)['details'] as Map;
      telemetry.add(details['data'] as Map);
    });
    viewerStorage = MemoryViewerStorage();
    storage = SignatureStorage(
      eventBus: eventBus,
      storage: viewerStorage,
      uuidFactory: _UuidSequence().next,
    );
    overlayManager = OverlayManager();
    manager = createManager();

    container = web.document.createElement('div') as web.HTMLDivElement
      ..tabIndex = 0;
    viewer = web.document.createElement('div') as web.HTMLDivElement;
    container.append(viewer);
    web.document.body!.append(container);
    uiManager = AnnotationEditorUIManager(
      container: container,
      viewer: viewer,
      eventBus: eventBus,
      pdfDocument: FakePdfDocument(),
      signatureManager: manager,
    );
    uiManager.viewParameters.realScale = 1;

    final canvasWrapper = web.document.createElement('div')
        as web.HTMLDivElement
      ..className = 'canvasWrapper';
    viewer.append(canvasWrapper);
    final drawLayer = DrawLayer()..setParent(canvasWrapper);
    final div = web.document.createElement('div') as web.HTMLDivElement
      ..className = 'annotationEditorLayer';
    div.style
      ..position = 'relative'
      ..width = '816px'
      ..height = '1056px';
    viewer.append(div);
    layer = AnnotationEditorLayer(
      uiManager: uiManager,
      pageIndex: 0,
      div: div,
      drawLayer: drawLayer,
      viewport: PageViewport(
        viewBox: const [0, 0, 612, 792],
        scale: 1,
        rotation: 0,
        dontFlip: true,
      ),
    );
    await uiManager.updateMode(AnnotationEditorType.signature);
  });

  Future<void> closeDialogs() async {
    for (final dialog in [_dialog, _editDialog]) {
      if (dialog.open) {
        final closed = _closed(dialog);
        await overlayManager.closeIfActive(dialog);
        await closed;
      }
    }
  }

  tearDown(() async {
    await closeDialogs();
    uiManager.destroy();
    await overlayManager.dispose();
    await storage.dispose();
    container.remove();
    host.remove();
  });

  /// Create a signature editor without data: it asks the manager for a
  /// signature, which opens the dialog.
  Future<SignatureEditor> openDialog() async {
    final editor = layer.createAndAddNewEditor(
      offsetX: 100,
      offsetY: 100,
      isCentered: false,
    )! as SignatureEditor;
    await _waitFor(() => _dialog.open, 'the dialog is open');
    return editor;
  }

  Future<void> clickAndWaitClose(web.HTMLElement button) async {
    final closed = _closed(_dialog);
    button.click();
    await closed.timeout(const Duration(seconds: 5));
    await _pump();
  }

  /// Add a typed signature (and save it when [save] is true).
  Future<SignatureEditor> addTypedSignature(
    String text, {
    bool save = true,
  }) async {
    final editor = await openDialog();
    _type(_typeInput, text);
    _saveCheckbox.checked = save;
    await clickAndWaitClose(_addButton);
    return editor;
  }

  group('elements', () {
    test('fromMap returns the typed elements', () {
      final elements =
          SignatureManagerElements.fromMap(_group(_addSignatureIds))!;
      expect(elements.dialog.id, 'addSignatureDialog');
      expect(elements.drawSVG.id, 'addSignatureDraw');
      expect(elements.description.id, 'addSignatureDescription');
      final edit = EditSignatureElements.fromMap(_group(_editSignatureIds))!;
      expect(edit.editSignatureView.id, 'editSignatureView');
      expect(edit.updateButton.id, 'editSignatureUpdateButton');
    });

    test('fromMap returns null when an element is missing', () {
      expect(
        SignatureManagerElements.fromMap(
          _group(_addSignatureIds)..['addButton'] = null,
        ),
        isNull,
      );
      // The wrong element type.
      expect(
        SignatureManagerElements.fromMap(
          _group(_addSignatureIds)..['dialog'] = _addButton,
        ),
        isNull,
      );
      expect(
        EditSignatureElements.fromMap(
          _group(_editSignatureIds)..remove('editSignatureView'),
        ),
        isNull,
      );
    });

    test('the image picker accepts the supported image types', () {
      expect(
        _byId<web.HTMLInputElement>('addSignatureFilePicker').accept,
        SupportedImageMimeTypes.join(','),
      );
    });
  });

  test('cancelling the dialog removes the editor', () async {
    final editor = await openDialog();
    // An invisible editor is created.
    expect(editor.div!.hidden?.dartify(), isTrue);
    expect(editor.isAttachedToDOM, isTrue);

    await clickAndWaitClose(_byId('addSignatureCancelButton'));
    expect(editor.isAttachedToDOM, isFalse);
    expect(layer.div!.querySelector('.signatureEditor'), isNull);
  });

  test('the basic and common elements are working as expected', () async {
    await openDialog();
    final typeButton = _byId<web.HTMLButtonElement>('addSignatureTypeButton');
    expect(typeButton.getAttribute('aria-selected'), 'true');
    expect(_saveCheckbox.disabled, isTrue);
    expect(_descInput.value, '');
    expect(_addButton.disabled, isTrue);
    expect(_descInput.disabled, isTrue);

    _type(_typeInput, 'PDF.js');
    expect(_addButton.disabled, isFalse);
    expect(_descInput.disabled, isFalse);
    // The save checkbox should be enabled now.
    expect(_saveCheckbox.disabled, isFalse);
    expect(_saveCheckbox.checked, isTrue);
    // The description has been filled in automatically.
    expect(_descInput.value, 'PDF.js');
    expect(_clearDescButton.disabled, isFalse);

    // Clear the description.
    _clearDescButton.click();
    expect(_descInput.value, '');
    expect(_clearDescButton.disabled, isTrue);

    // Clear the text for the signature.
    _byId<web.HTMLButtonElement>('clearSignatureButton').click();
    expect(_typeInput.value, '');
    // The save checkbox should be disabled now.
    expect(_saveCheckbox.disabled, isTrue);
    expect(_addButton.disabled, isTrue);
    expect(telemetry.last, {
      'type': 'signature',
      'action': 'pdfjs.signature.clear',
      'data': {'type': 'type'},
    });

    _type(_typeInput, 'PDF.js');
    expect(_descInput.value, 'PDF.js');

    // Clearing the signature type should clear the description.
    _byId<web.HTMLButtonElement>('clearSignatureButton').click();
    expect(_typeInput.value, '');
    expect(_descInput.value, '');

    // Change the description: it mustn't be changed when typing.
    _type(_typeInput, 'PDF.js');
    _clearDescButton.click();
    _type(_descInput, 'Hello World');
    _type(_typeInput, 'Hello');
    expect(_descInput.value, 'Hello World');
  });

  test('the tabs can be switched and keep their description', () async {
    await openDialog();
    final panels = _byId<web.HTMLElement>('addSignatureActionContainer');
    final typeButton = _byId<web.HTMLButtonElement>('addSignatureTypeButton');
    final drawButton = _byId<web.HTMLButtonElement>('addSignatureDrawButton');
    final imageButton = _byId<web.HTMLButtonElement>('addSignatureImageButton');

    _type(_typeInput, 'PDF.js');
    expect(_descInput.value, 'PDF.js');

    drawButton.click();
    expect(panels.getAttribute('data-selected'), 'draw');
    expect(drawButton.getAttribute('aria-selected'), 'true');
    expect(drawButton.getAttribute('tabindex'), '0');
    expect(typeButton.getAttribute('aria-selected'), 'false');
    expect(typeButton.getAttribute('tabindex'), '-1');
    // Nothing has been drawn.
    expect(_descInput.value, '');
    expect(_addButton.disabled, isTrue);

    imageButton.click();
    expect(panels.getAttribute('data-selected'), 'image');
    expect(imageButton.getAttribute('aria-selected'), 'true');
    expect(_addButton.disabled, isTrue);

    typeButton.click();
    expect(panels.getAttribute('data-selected'), 'type');
    // The typed text and its description are still there.
    expect(_typeInput.value, 'PDF.js');
    expect(_descInput.value, 'PDF.js');
    expect(_addButton.disabled, isFalse);

    // Keyboard navigation between the tabs.
    typeButton.dispatchEvent(
      web.KeyboardEvent('keydown', web.KeyboardEventInit(key: 'ArrowRight')),
    );
    expect(web.document.activeElement, drawButton);
    drawButton.dispatchEvent(
      web.KeyboardEvent('keydown', web.KeyboardEventInit(key: 'ArrowLeft')),
    );
    expect(web.document.activeElement, typeButton);
    // No tab before the first one.
    typeButton.dispatchEvent(
      web.KeyboardEvent('keydown', web.KeyboardEventInit(key: 'ArrowLeft')),
    );
    expect(web.document.activeElement, typeButton);
  });

  test('a typed signature is added and saved', () async {
    final editor = await addTypedSignature('PDF.js');
    expect(_dialog.open, isFalse);
    expect(editor.isAttachedToDOM, isTrue);
    expect(editor.drawId, isNotNull);
    expect(editor.isExtracted, isTrue);
    expect(editor.description, 'PDF.js');
    expect(editor.getUuid(), 'uuid-0');
    expect(editor.div!.hidden?.dartify(), isFalse);

    // The signature is stored...
    final stored = await storage.getAll();
    expect(stored.keys, ['uuid-0']);
    final entry = stored['uuid-0'] as Map;
    expect(entry['description'], 'PDF.js');
    expect(entry['signatureData'], isA<String>());
    final decompressed = await SignatureExtractor.decompressSignature(
      entry['signatureData'] as String,
    );
    expect(decompressed!.areContours, isTrue);
    expect(decompressed.outlines, isNotEmpty);
    expect(
        jsonDecode(viewerStorage.values[signatureStorageKey]!), hasLength(1));

    // ... and added in the toolbar, before the "add signature" button.
    final saved = _savedButtons();
    expect(saved, hasLength(1));
    expect(_toolbarAddButton.previousElementSibling, saved.single);
    final button = saved.single.querySelector('.toolbarAddSignatureButton')!;
    expect(
      button.getAttribute('data-l10n-id'),
      'pdfjs-editor-add-saved-signature-button',
    );
    expect(
      jsonDecode(button.getAttribute('data-l10n-args')!),
      {'description': 'PDF.js'},
    );
    expect(button.querySelector('span')!.textContent, 'PDF.js');
    expect(button.querySelector('svg path.contours'), isNotNull);

    expect(created(), {
      'type': 'signature',
      'action': 'pdfjs.signature.created',
      'data': {
        'type': 'type',
        'saved': true,
        'savedCount': 1,
        'descriptionChanged': false,
      },
    });
  });

  test('a signature is not saved when the checkbox is unchecked', () async {
    final editor = await addTypedSignature('PDF.js', save: false);
    expect(editor.drawId, isNotNull);
    expect(editor.getUuid(), isNull);
    expect(await storage.size(), 0);
    expect(_savedButtons(), isEmpty);
    expect(
      (created()['data']! as Map)['saved'],
      isFalse,
    );
  });

  test('the save checkbox is disabled if the storage is full', () async {
    for (var i = 0; i < SignatureStorage.maximumSignatures; i++) {
      await storage.create({'description': 'sig $i', 'signatureData': ''});
    }
    await openDialog();
    final saveContainer = _byId<web.HTMLElement>('addSignatureSaveContainer');
    expect(saveContainer.classList.contains('fullStorage'), isTrue);
    expect(_saveCheckbox.checked, isFalse);
    _type(_typeInput, 'PDF.js');
    expect(_saveCheckbox.disabled, isTrue);
    expect(_addButton.disabled, isFalse);
  });

  test('a signature can be drawn', () async {
    await openDialog();
    _byId<web.HTMLButtonElement>('addSignatureDrawButton').click();
    expect(_descInput.value, '');
    expect(_addButton.disabled, isTrue);

    final placeholder = _byId<web.HTMLElement>('addSignatureDrawPlaceholder');
    final svg = _byId<web.Element>('addSignatureDraw');
    final rect = svg.getBoundingClientRect();
    web.PointerEventInit init(double fx, double fy) => web.PointerEventInit(
          pointerId: 1,
          bubbles: true,
          cancelable: true,
          clientX: (rect.left + fx * rect.width).round(),
          clientY: (rect.top + fy * rect.height).round(),
        );
    placeholder.dispatchEvent(web.PointerEvent('pointerdown', init(0.1, 0.1)));
    expect((placeholder.hidden as JSBoolean).toDart, isTrue);
    svg.dispatchEvent(web.PointerEvent('pointermove', init(0.2, 0.2)));
    svg.dispatchEvent(web.PointerEvent('pointermove', init(0.3, 0.25)));
    svg.dispatchEvent(web.PointerEvent('pointermove', init(0.4, 0.3)));
    svg.dispatchEvent(web.PointerEvent('pointerup', init(0.4, 0.3)));

    final path = svg.querySelector('path')!;
    expect(path.getAttribute('stroke-width'), '1');
    expect(path.getAttribute('d'), startsWith('M '));
    expect(path.getAttribute('d'), contains('C'));
    expect(_addButton.disabled, isFalse);
    expect(_saveCheckbox.disabled, isFalse);
    expect(_saveCheckbox.checked, isTrue);

    // The description has been filled in automatically.
    await _waitFor(() => _descInput.value.isNotEmpty);
    expect(_descInput.value, 'Signature');

    // Change the thickness.
    final thickness = _byId<web.HTMLInputElement>('addSignatureDrawThickness');
    _type(thickness, '3');
    expect(path.getAttribute('stroke-width'), '3');
    expect(jsonDecode(thickness.getAttribute('data-l10n-args')!), {
      'thickness': '3',
    });

    final editor = layer.div!.querySelector('.signatureEditor');
    expect(editor, isNotNull);
    await clickAndWaitClose(_addButton);
    expect(await storage.size(), 1);
    expect(_savedButtons(), hasLength(1));
    expect(
      _savedButtons().single.querySelector('svg path.contours'),
      isNull,
    );
    expect((created()['data']! as Map)['type'], 'draw');

    // The draw tab has been reset.
    expect(svg.querySelector('path'), isNull);
    expect(thickness.value, '1');
    expect((placeholder.hidden as JSBoolean).toDart, isFalse);
  });

  test('the error bar is shown for an invalid file and removed', () async {
    await openDialog();
    _byId<web.HTMLButtonElement>('addSignatureImageButton').click();
    final errorBar = _byId<web.HTMLElement>('addSignatureError');
    expect((errorBar.hidden as JSBoolean).toDart, isTrue);

    // No file has been selected.
    _byId<web.HTMLInputElement>('addSignatureFilePicker')
        .dispatchEvent(web.Event('change'));
    expect((errorBar.hidden as JSBoolean).toDart, isFalse);
    expect(
      _byId<web.Element>('addSignatureErrorTitle').getAttribute('data-l10n-id'),
      'pdfjs-editor-add-signature-image-upload-error-title',
    );
    expect(_dialog.classList.contains('waiting'), isFalse);
    _byId<web.HTMLButtonElement>('addSignatureErrorCloseButton').click();
    expect((errorBar.hidden as JSBoolean).toDart, isTrue);

    _byId<web.HTMLInputElement>('addSignatureFilePicker')
        .dispatchEvent(web.Event('change'));
    expect((errorBar.hidden as JSBoolean).toDart, isFalse);
    // Switching the tab hides the error.
    _byId<web.HTMLButtonElement>('addSignatureTypeButton').click();
    expect((errorBar.hidden as JSBoolean).toDart, isTrue);
  });

  /// A PNG file: a black stroke on a white background, or a [monochrome]
  /// red image.
  Future<web.File> pngFile({bool monochrome = false}) async {
    final canvas = web.OffscreenCanvas(200, 100);
    final ctx =
        canvas.getContext('2d')! as web.OffscreenCanvasRenderingContext2D;
    ctx.fillStyle = (monochrome ? 'red' : 'white').toJS;
    ctx.fillRect(0, 0, 200, 100);
    if (!monochrome) {
      ctx.strokeStyle = 'black'.toJS;
      ctx.lineWidth = 6;
      ctx.beginPath();
      ctx.moveTo(20, 80);
      ctx.bezierCurveTo(60, 0, 120, 100, 180, 20);
      ctx.stroke();
    }
    final blob = await canvas
        .convertToBlob(web.ImageEncodeOptions(type: 'image/png'))
        .toDart;
    return web.File(
      [blob].toJS,
      monochrome ? 'red.png' : 'signature.png',
      web.FilePropertyBag(type: 'image/png'),
    );
  }

  void dropFile(web.File file) {
    final dataTransfer = web.DataTransfer();
    dataTransfer.items.add(file);
    _byId<web.HTMLElement>('addSignatureImagePlaceholder').dispatchEvent(
      web.DragEvent(
        'drop',
        web.DragEventInit(
          dataTransfer: dataTransfer,
          bubbles: true,
          cancelable: true,
        ),
      ),
    );
  }

  test('a signature can be extracted from an image', () async {
    final editor = await openDialog();
    _byId<web.HTMLButtonElement>('addSignatureImageButton').click();
    expect(_addButton.disabled, isTrue);

    dropFile(await pngFile());
    expect(_dialog.classList.contains('waiting'), isTrue);
    await _waitFor(() => !_addButton.disabled, 'the image is processed');
    expect(_dialog.classList.contains('waiting'), isFalse);
    final placeholder = _byId<web.HTMLElement>('addSignatureImagePlaceholder');
    expect((placeholder.hidden as JSBoolean).toDart, isTrue);
    final svg = _byId<web.Element>('addSignatureImage');
    expect(svg.getAttribute('preserveAspectRatio'), 'xMidYMid meet');
    expect(svg.getAttribute('viewBox'), isNotNull);
    expect(svg.querySelector('path')!.getAttribute('d'), isNotEmpty);
    // The description is the file name.
    expect(_descInput.value, 'signature.png');

    await clickAndWaitClose(_addButton);
    expect(editor.drawId, isNotNull);
    expect(editor.isExtracted, isTrue);
    expect(editor.description, 'signature.png');
    expect((created()['data']! as Map)['type'], 'image');
    // The image tab has been reset.
    expect(svg.querySelector('path'), isNull);
    expect((placeholder.hidden as JSBoolean).toDart, isFalse);
  });

  test('an error is displayed with a monochrome image', () async {
    await openDialog();
    _byId<web.HTMLButtonElement>('addSignatureImageButton').click();
    dropFile(await pngFile(monochrome: true));
    final errorBar = _byId<web.HTMLElement>('addSignatureError');
    await _waitFor(
      () => !(errorBar.hidden as JSBoolean).toDart,
      'the error is shown',
    );
    expect(
      _byId<web.Element>('addSignatureErrorTitle').getAttribute('data-l10n-id'),
      'pdfjs-editor-add-signature-image-no-data-error-title',
    );
    expect(
      _byId<web.Element>('addSignatureErrorDescription')
          .getAttribute('data-l10n-id'),
      'pdfjs-editor-add-signature-image-no-data-error-description',
    );
    expect(_dialog.classList.contains('waiting'), isFalse);
    expect(_addButton.disabled, isTrue);
    _byId<web.HTMLButtonElement>('addSignatureErrorCloseButton').click();
    expect((errorBar.hidden as JSBoolean).toDart, isTrue);
  });

  test('the saved signatures are loaded in the toolbar', () async {
    await addTypedSignature('First');
    await addTypedSignature('Second');
    expect(_savedButtons(), hasLength(2));

    // A new manager (e.g. a new viewer) loads them from the storage.
    for (final button in _savedButtons()) {
      button.remove();
    }
    await manager.loadSignatures();
    // The first call only starts loading.
    expect(_savedButtons(), isEmpty);
    await manager.loadSignatures(true);
    final saved = _savedButtons();
    expect(saved, hasLength(2));
    expect(
      [for (final s in saved) s.querySelector('span')!.textContent],
      ['First', 'Second'],
    );
    // Nothing is loaded again when the signatures are already there.
    await manager.loadSignatures();
    expect(_savedButtons(), hasLength(2));
  });

  test('a saved signature button creates a new signature editor', () async {
    await addTypedSignature('PDF.js');
    final params = <Map<Object?, Object?>>[];
    eventBus.on('switchannotationeditorparams', (data) {
      params.add(data! as Map);
    });
    final before = layer.div!.querySelectorAll('.signatureEditor').length;
    (_savedButtons().single.querySelector('.toolbarAddSignatureButton')!
            as web.HTMLElement)
        .click();
    expect(params, hasLength(1));
    expect(params.single['type'], AnnotationEditorParamsType.create);
    final value = params.single['value']! as Map;
    final data = value['signatureData']! as SignatureCreationData;
    expect(data.description, 'PDF.js');
    expect(data.uuid, 'uuid-0');
    expect(data.areContours, isTrue);
    expect(data.mustSmooth, isFalse);
    expect(data.heightInPage, 40);
    // The UI manager created the editor.
    expect(
      layer.div!.querySelectorAll('.signatureEditor').length,
      before + 1,
    );
  });

  test('a saved signature can be deleted', () async {
    await addTypedSignature('PDF.js');
    final saved = _savedButtons().single;
    final deleteButton =
        saved.querySelector('.deleteButton')! as web.HTMLButtonElement;
    expect(
      deleteButton.getAttribute('data-l10n-id'),
      'pdfjs-editor-delete-signature-button1',
    );
    deleteButton.click();
    await _waitFor(() => _savedButtons().isEmpty, 'the button is removed');
    expect(await storage.size(), 0);
    await _pump();
    expect(telemetry.last, {
      'type': 'signature',
      'action': 'pdfjs.signature.delete_saved',
      'data': {'savedCount': 0},
    });
  });

  test('the toolbar is reloaded when the stored signatures change', () async {
    await addTypedSignature('PDF.js');
    await addTypedSignature('Other', save: false);
    expect(_savedButtons(), hasLength(1));
    // Another window removed the signature: the storage notifies the change.
    await storage.delete('uuid-0');
    eventBus.dispatch('storedsignatureschanged', {'source': storage});
    await _waitFor(() => _savedButtons().isEmpty, 'the toolbar is emptied');
    expect(
        _toolbarAddButton.parentElement!.firstElementChild, _toolbarAddButton);
  });

  test('the description of a signature can be edited', () async {
    final editor = await addTypedSignature('Hello World');
    final editButton = await manager.renderEditButton(editor);
    expect(editButton.classList.contains('altText'), isTrue);
    expect(editButton.classList.contains('editDescription'), isTrue);
    expect(editButton.title, 'Hello World');
    expect(
      editButton.querySelector('span')!.getAttribute('data-l10n-id'),
      'pdfjs-editor-add-signature-edit-button-label',
    );
    host.append(editButton);

    editButton.click();
    await _waitFor(() => _editDialog.open, 'the edit dialog is open');
    final updateButton =
        _byId<web.HTMLButtonElement>('editSignatureUpdateButton');
    final view = _byId<web.Element>('editSignatureView');
    final input = _byId<web.HTMLInputElement>('editSignatureDescInput');
    final clear = _byId<web.HTMLElement>('editSignatureDescription')
        .lastElementChild! as web.HTMLButtonElement;
    expect(updateButton.disabled, isTrue);
    expect(view.getAttribute('aria-label'), 'Hello World');
    expect(view.querySelector('path.contours'), isNotNull);
    expect(input.value, 'Hello World');

    clear.click();
    expect(input.value, '');
    expect(updateButton.disabled, isFalse);
    _type(input, 'Hello PDF.js World');
    expect(updateButton.disabled, isFalse);

    final closed = _closed(_editDialog);
    updateButton.click();
    await closed;
    await _pump();
    expect(editor.description, 'Hello PDF.js World');
    expect(
      jsonDecode(editor.div!.getAttribute('data-l10n-args')!),
      {'description': 'Hello PDF.js World'},
    );
    // The preview has been removed.
    expect(view.firstElementChild, isNull);
  });

  test('cancelling the edit description dialog keeps the description',
      () async {
    final editor = await addTypedSignature('Hello');
    final editButton = await manager.renderEditButton(editor);
    host.append(editButton);
    editButton.click();
    await _waitFor(() => _editDialog.open, 'the edit dialog is open');
    _type(_byId('editSignatureDescInput'), 'Changed');
    final closed = _closed(_editDialog);
    _byId<web.HTMLButtonElement>('editSignatureCancelButton').click();
    await closed;
    await _pump();
    expect(editor.description, 'Hello');
    expect(_byId<web.Element>('editSignatureView').firstElementChild, isNull);
  });

  test('destroy closes the dialog', () async {
    final editor = await openDialog();
    final closed = _closed(_dialog);
    manager.destroy();
    await closed;
    await _pump();
    expect(_dialog.open, isFalse);
    expect(editor.isAttachedToDOM, isFalse);
  });
}
