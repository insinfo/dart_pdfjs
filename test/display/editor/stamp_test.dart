// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_pdfjs/src/display/display_utils.dart';
import 'package:dart_pdfjs/src/display/editor/alt_text.dart';
import 'package:dart_pdfjs/src/display/editor/annotation_editor_layer.dart';
import 'package:dart_pdfjs/src/display/editor/comment.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/display/editor/stamp.dart';
import 'package:dart_pdfjs/src/display/editor/tools.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'editor_test_utils.dart';

/// A small red PNG (as a data url) generated through a canvas.
String makePngUrl({int width = 40, int height = 20, String color = 'red'}) {
  final canvas = makeCanvas(width: width, height: height, color: color);
  return canvas.toDataURL('image/png');
}

web.HTMLCanvasElement makeCanvas({
  int width = 40,
  int height = 20,
  String color = 'red',
}) {
  final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement;
  canvas.width = width;
  canvas.height = height;
  final ctx = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
  ctx.fillStyle = color.toJS;
  ctx.fillRect(0, 0, width, height);
  return canvas;
}

Future<void> waitFor(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: 'condition not met in time');
}

void main() {
  late EditorFixture fixture;

  setUpAll(() {
    AnnotationEditorLayer.resetEditorTypes();
    AnnotationEditorLayer.registerEditorType(StampEditorClass.instance);
  });

  setUp(() {
    fixture = EditorFixture();
    fixture.uiManager.viewParameters.realScale = 1;
  });

  tearDown(() {
    fixture.dispose();
  });

  Future<(AnnotationEditorLayer, StampEditor)> makeStamp({
    int rotation = 0,
    String? url,
    AnnotationEditorLayer? layer,
  }) async {
    final editorLayer = layer ?? fixture.addLayer(rotation: rotation);
    await fixture.uiManager.updateMode(AnnotationEditorType.stamp);
    final editor = editorLayer.createAndAddNewEditor(
      offsetX: 100,
      offsetY: 100,
      isCentered: false,
      data: {'bitmapUrl': url ?? makePngUrl()},
    )! as StampEditor;
    await editor.bitmapPromise;
    return (editorLayer, editor);
  }

  group('creation', () {
    test('loads the bitmap from an url and draws it', () async {
      final (layer, editor) = await makeStamp();
      expect(editor.editorType, 'stamp');
      expect(editor.mode, AnnotationEditorType.stamp);
      expect(editor.div!.className, contains('stampEditor'));
      expect(editor.div!.getAttribute('data-l10n-id'),
          'pdfjs-editor-stamp-editor');
      expect(editor.bitmapId, startsWith('image_'));
      expect(editor.bitmap, isNotNull);
      expect(editor.isEmpty(), isFalse);
      expect(editor.isResizable, isTrue);
      expect(editor.isDraggable, isTrue);
      expect(editor.div!.hidden, isNot(true.toJS));

      final canvas = editor.canvas!;
      expect(canvas.getAttribute('role'), 'img');
      expect(editor.div!.contains(canvas), isTrue);
      expect(canvas.width, 40);
      expect(canvas.height, 20);

      // The dimensions are the ones of the image (in page units).
      expect(editor.width, closeTo(40 / 612, 1e-9));
      expect(editor.height, closeTo(20 / 792, 1e-9));
      expect(layer.div!.contains(editor.div), isTrue);
      expect(
        fixture.eventBus.named('reporttelemetry').any(
              (e) =>
                  (e['details']! as Map)['data'] is Map &&
                  ((e['details']! as Map)['data'] as Map)['action'] ==
                      'inserted_image',
            ),
        isTrue,
      );
    });

    test('big images are scaled down', () async {
      final (_, editor) = await makeStamp(url: makePngUrl(width: 1000));
      expect(editor.width, closeTo(0.75, 1e-9));
      expect(editor.height, closeTo(20 * (0.75 * 612 / 1000) / 792, 1e-9));
    });

    test('a failing url removes the editor', () async {
      final layer = fixture.addLayer();
      await fixture.uiManager.updateMode(AnnotationEditorType.stamp);
      final editor = layer.createAndAddNewEditor(
        offsetX: 0,
        offsetY: 0,
        isCentered: false,
        data: const {'bitmapUrl': 'data:image/png;base64,AAAA'},
      )! as StampEditor;
      await editor.bitmapPromise;
      expect(editor.parent, isNull);
      expect(layer.isEmpty, isTrue);
    });

    test('the addition is undoable', () async {
      final (layer, editor) = await makeStamp();
      fixture.uiManager.undo();
      expect(layer.isEmpty, isTrue);
      expect(editor.canvas, isNull);

      fixture.uiManager.redo();
      await waitFor(() => editor.canvas != null);
      expect(layer.editors, [editor]);
      expect(editor.isAttachedToDOM, isTrue);
    });

    test('handles the image mime types for pasting', () {
      final stamp = StampEditorClass.instance;
      expect(stamp.isHandlingMimeForPasting('image/png'), isTrue);
      expect(stamp.isHandlingMimeForPasting('image/svg+xml'), isTrue);
      expect(stamp.isHandlingMimeForPasting('text/plain'), isFalse);
      expect(stamp.canCreateNewEmptyEditor(), isTrue);
    });

    test('has an alt text button', () async {
      final (_, editor) = await makeStamp();
      final buttons = editor.toolbarButtons!;
      expect(buttons.single.$1, 'altText');
      expect(buttons.single.$2, isA<AltText>());
    });
  });

  group('serialization', () {
    test('serializes the bitmap once per context', () async {
      final url = makePngUrl();
      final (layer, a) = await makeStamp(url: url);
      final (_, b) = await makeStamp(url: url, layer: layer);
      expect(b.bitmapId, a.bitmapId);

      final serialized = a.serialize()!;
      expect(serialized['annotationType'], AnnotationEditorType.stamp);
      expect(serialized['bitmapId'], a.bitmapId);
      expect(serialized['isSvg'], isFalse);
      expect(serialized.containsKey('bitmap'), isFalse);
      expect(serialized.containsKey('accessibilityData'), isFalse);

      final context = <String, Object?>{};
      final first = a.serialize(context: context)!;
      final second = b.serialize(context: context)!;
      final bitmap = first['bitmap'];
      expect(bitmap, isNotNull);
      expect((bitmap! as JSObject).isA<web.ImageBitmap>(), isTrue);
      expect((bitmap as web.ImageBitmap).width, 40);
      expect(second.containsKey('bitmap'), isFalse);
      expect(context['stamps'], isA<Map<String?, StampSerializationEntry>>());
    });

    test('serializes the alt text', () async {
      final (_, editor) = await makeStamp();
      editor.altTextData = const AltTextData(altText: 'A red box');
      expect(editor.serialize()!['accessibilityData'], {
        'type': 'Figure',
        'alt': 'A red box',
      });
      expect(editor.telemetryFinalData, {'type': 'stamp', 'hasAltText': true});

      editor.altTextData =
          const AltTextData(altText: 'A red box', decorative: true);
      expect(editor.serialize()!.containsKey('accessibilityData'), isFalse);

      final copy = editor.serialize(isForCopying: true)!;
      expect(copy['isCopy'], isTrue);
      expect((copy['bitmapUrl']! as String), startsWith('data:image/png'));
      expect((copy['accessibilityData']! as Map)['altText'], 'A red box');
      expect((copy['accessibilityData']! as Map)['decorative'], isTrue);
    });

    test('computes the telemetry final data', () {
      expect(
        StampEditorClass.instance.computeTelemetryFinalData({
          'hasAltText': {true: 2, false: 3},
        }),
        {'hasAltText': 2, 'hasNoAltText': 3},
      );
    });

    test('round-trips in every rotation', () async {
      for (final rotation in [0, 90, 180, 270]) {
        final (layer, editor) = await makeStamp(rotation: rotation);
        final serialized = editor.serialize()!;
        expect(serialized['rotation'], rotation);

        final restored = (await layer.deserialize(serialized))! as StampEditor;
        expect(restored.rotation, rotation);
        expect(restored.bitmapId, editor.bitmapId);
        expect(restored.x, closeTo(editor.x, 1e-9));
        expect(restored.y, closeTo(editor.y, 1e-9));
        final rect = (serialized['rect']! as List).cast<double>();
        // As upstream, the dimensions are taken from the rect without taking
        // the rotation into account.
        expect(restored.width, closeTo((rect[2] - rect[0]) / 612, 1e-9));
        expect(restored.height, closeTo((rect[3] - rect[1]) / 792, 1e-9));

        layer.add(restored);
        await waitFor(() => restored.canvas != null);
        if (rotation % 180 == 0) {
          final reserialized = restored.serialize()!;
          final newRect = (reserialized['rect']! as List).cast<double>();
          for (var i = 0; i < 4; i++) {
            expect(newRect[i], closeTo(rect[i], 1e-6), reason: '$rotation');
          }
        }
        layer.destroy();
      }
    });

    test('copy/paste through the UI manager', () async {
      final (_, editor) = await makeStamp();
      final ui = fixture.uiManager;
      ui.setSelected(editor);
      final data = ui.serializeSelectedEditorsForCopy()!;
      final decoded = (jsonDecode(data) as List).single as Map;
      expect(decoded['isCopy'], isTrue);
      expect(decoded['bitmapId'], editor.bitmapId);

      await ui.pasteSerializedEditors(data);
      final editors = ui.getEditors(0).toList();
      expect(editors, hasLength(2));
      final pasted = editors.firstWhere((e) => e != editor) as StampEditor;
      await waitFor(() => pasted.canvas != null);
      expect(pasted.bitmapId, editor.bitmapId);
      expect(pasted.width, closeTo(editor.width, 1e-9));

      ui.undo();
      expect(ui.getEditors(0), [editor]);
    });

    test('a bitmap from another manager is reloaded from its url', () async {
      final (layer, editor) = await makeStamp();
      final copy = editor.serialize(isForCopying: true)!;
      copy['bitmapId'] = 'image_foreign_0';
      final restored = (await layer.deserialize(copy))! as StampEditor;
      expect(restored.bitmapId, isNull);
      layer.add(restored);
      await restored.bitmapPromise;
      await waitFor(() => restored.canvas != null);
      expect(restored.bitmapId, startsWith('image_'));
      expect(restored.bitmapId, isNot('image_foreign_0'));
    });
  });

  group('existing annotations', () {
    _FakeStamp annotation({web.HTMLCanvasElement? canvas}) => _FakeStamp(
          {
            'id': '25R',
            'annotationType': 13,
            'rect': [100.0, 500.0, 180.0, 540.0],
            'rotation': 0,
            'structParent': 3,
            'popupRef': '',
            'contentsObj': {'str': ''},
          },
          canvas,
        );

    test('builds an editor from a Stamp annotation canvas', () async {
      final layer = fixture.addLayer();
      await fixture.uiManager.updateMode(AnnotationEditorType.stamp);
      final canvas = makeCanvas(width: 80, height: 40);
      final element = annotation(canvas: canvas);
      element.container.append(canvas);
      final editor =
          (await layer.deserializeAnnotationElement(element))! as StampEditor;
      expect(element.canvas, isNull);
      expect(canvas.isConnected, isFalse);
      expect(editor.annotationElementId, '25R');
      expect(editor.bitmapId, startsWith('image_'));
      expect(editor.width, closeTo(80 / 612, 1e-9));
      expect(editor.height, closeTo(40 / 792, 1e-9));
      expect(editor.initialData!['structParent'], 3);

      layer.add(editor);
      expect(editor.canvas, isNotNull);
      // Created from an existing annotation: not in the undo stack.
      fixture.uiManager.undo();
      expect(layer.editors, [editor]);

      // Nothing has changed.
      expect(editor.serialize(), isNull);

      editor.altTextData = const AltTextData(altText: 'New alt text');
      final serialized = editor.serialize()!;
      expect(serialized['id'], '25R');
      expect(serialized.containsKey('bitmapId'), isFalse);
      expect(serialized['accessibilityData'], {
        'type': 'Figure',
        'alt': 'New alt text',
        'structParent': 3,
      });

      editor.updateEdited(element);
      expect(element.editedRect, isNotNull);
      editor.deleted = true;
      expect(editor.renderAnnotationElement(element), isNull);
      expect(element.hidden, isTrue);
    });

    test('waits for the missing canvas', () async {
      final layer = fixture.addLayer();
      await fixture.uiManager.updateMode(AnnotationEditorType.stamp);
      final element = annotation();
      final editor =
          (await layer.deserializeAnnotationElement(element))! as StampEditor;
      expect(element.hasNoCanvas, isTrue);
      expect(editor.isEmpty(), isFalse);
      layer.add(editor);
      expect(editor.canvas, isNull);

      final canvas = makeCanvas(width: 80, height: 40);
      fixture.uiManager.setMissingCanvas('25R', 'annotation_25R', canvas);
      expect(editor.canvas, isNotNull);
      expect(editor.bitmapId, startsWith('image_'));
    });
  });

  group('alt text guessing', () {
    test('does nothing in the old alt text flow', () async {
      final (_, editor) = await makeStamp();
      // In the old flow, `hasAltTextData` is true when there's no alt text.
      expect(await editor.mlGuessAltText(), isNull);
    });

    test('guesses the alt text with the ML manager', () async {
      final mlManager = _FakeMLManager();
      final container = web.document.createElement('div') as web.HTMLDivElement;
      final viewer = web.document.createElement('div') as web.HTMLDivElement;
      container.append(viewer);
      web.document.body!.append(container);
      final uiManager = AnnotationEditorUIManager(
        container: container,
        viewer: viewer,
        eventBus: RecordingEventBus(),
        pdfDocument: FakePdfDocument(),
        enableUpdatedAddImage: true,
        mlManager: mlManager,
      );
      addTearDown(() {
        uiManager.destroy();
        container.remove();
      });
      uiManager.viewParameters.realScale = 1;
      final div = web.document.createElement('div') as web.HTMLDivElement;
      div.className = 'annotationEditorLayer';
      viewer.append(div);
      final layer = AnnotationEditorLayer(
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
      await uiManager.updateMode(AnnotationEditorType.stamp);
      final editor = layer.createAndAddNewEditor(
        offsetX: 0,
        offsetY: 0,
        isCentered: false,
        data: {'bitmapUrl': makePngUrl()},
      )! as StampEditor;
      await editor.bitmapPromise;

      // The alt text is guessed when the image is added.
      await waitFor(() => editor.guessedAltText != null);
      expect(editor.guessedAltText, 'A red rectangle');
      final request = mlManager.requests.single['request']! as Map;
      expect(request['width'], 40);
      expect(request['height'], 20);
      expect(request['channels'], 4);

      final copy = editor.copyCanvas(10, 20, true);
      expect(copy.canvas, isNotNull);
      expect(copy.width, 20);
      expect(copy.height, 10);
      expect(copy.imageData!.width, 10);
      expect(copy.imageData!.height, 5);
      expect(copy.imageData!.data.length, 10 * 5 * 4);
    });
  });
}

extension on StampEditor {
  void updateEdited(EditableAnnotation annotation) =>
      renderAnnotationElement(annotation);
}

class _FakeMLManager implements EditorMLManager {
  final List<Map<String, Object?>> requests = [];

  @override
  Future<bool> isEnabledFor(String name) async => name == 'altText';

  @override
  Future<Map<String, Object?>?> guess(Map<String, Object?> data) async {
    requests.add(data);
    return {'output': 'A red rectangle'};
  }
}

class _FakeStamp implements EditableCanvasAnnotation {
  _FakeStamp(this.data, this.canvas) {
    container.id = 'annotation_${data['id']}';
  }

  @override
  final Map<String, Object?> data;

  @override
  web.HTMLCanvasElement? canvas;

  @override
  bool hasNoCanvas = false;

  @override
  final web.HTMLElement container =
      web.document.createElement('div') as web.HTMLElement;

  List<double>? editedRect;

  bool hidden = false;

  @override
  int? get annotationEditorType => AnnotationEditorType.stamp;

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
  }
}
