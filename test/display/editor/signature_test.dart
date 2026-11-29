// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_pdfjs/src/display/editor/annotation_editor_layer.dart';
import 'package:dart_pdfjs/src/display/editor/drawers/contour.dart';
import 'package:dart_pdfjs/src/display/editor/drawers/signaturedraw.dart';
import 'package:dart_pdfjs/src/display/editor/editor.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/display/editor/editors.dart';
import 'package:dart_pdfjs/src/display/editor/tools.dart';
import 'package:dart_pdfjs/src/shared/js_compat.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'editor_test_utils.dart';

Matcher _closeToList(List<double> expected, [double delta = 1e-2]) =>
    pairwiseCompare<double, num>(
      expected,
      (e, a) => (e - a).abs() <= delta,
      'close to',
    );

/// A drawn signature (two curves in a 200x100 box).
const _lines = SignatureLines(
  curves: [
    SignatureCurve([10, 50, 40, 20, 70, 60, 100, 30, 130, 70]),
    SignatureCurve([150, 20, 160, 80, 190, 50]),
  ],
  thickness: 2,
  width: 200,
  height: 100,
);

class _FakeSignatureManager implements EditorSignatureManager {
  final List<AnnotationEditor> requested = [];

  @override
  void getSignature({
    required AnnotationEditorUIManager uiManager,
    required AnnotationEditor editor,
  }) {
    requested.add(editor);
  }

  @override
  Future<void> loadSignatures() async {}

  @override
  Future<web.HTMLElement> renderEditButton(AnnotationEditor editor) async {
    final button =
        web.document.createElement('button') as web.HTMLButtonElement;
    button.className = 'editSignatureButton';
    return button;
  }

  @override
  void destroy() {}
}

void main() {
  late EditorFixture fixture;
  late _FakeSignatureManager signatureManager;

  setUpAll(() {
    AnnotationEditorLayer.resetEditorTypes();
    registerDefaultEditorTypes();
  });

  setUp(() {
    AnnotationEditorLayer.initialized = false;
    signatureManager = _FakeSignatureManager();
    fixture = EditorFixture(signatureManager: signatureManager);
    fixture.uiManager.viewParameters.realScale = 1;
  });

  tearDown(() {
    fixture.dispose();
  });

  Future<AnnotationEditorLayer> signatureLayer({int rotation = 0}) async {
    final layer = fixture.addLayer(rotation: rotation, withDrawLayer: true);
    await fixture.uiManager.updateMode(AnnotationEditorType.signature);
    return layer;
  }

  SignatureEditor addSignature(
    AnnotationEditorLayer layer, {
    String? description = 'My signature',
    String? uuid = 'uuid-1',
  }) =>
      layer.createAndAddNewEditor(
        offsetX: 100,
        offsetY: 100,
        isCentered: false,
        data: {
          'signatureData': SignatureCreationData(
            lines: _lines,
            mustSmooth: false,
            areContours: false,
            description: description,
            uuid: uuid,
            heightInPage: 40,
          ),
        },
      )! as SignatureEditor;

  test('the editor types are registered in the upstream order', () {
    expect(
      [for (final t in AnnotationEditorLayer.editorTypes) t.type],
      ['freetext', 'ink', 'stamp', 'highlight', 'signature'],
    );
    // Registering again doesn't change anything.
    registerDefaultEditorTypes();
    expect(AnnotationEditorLayer.editorTypes, hasLength(5));
    expect(SignatureEditorClass.instance.isDrawer, isFalse);
  });

  test('a signature without data is requested from the manager', () async {
    final layer = await signatureLayer();
    final editor = layer.createAndAddNewEditor(
      offsetX: 100,
      offsetY: 100,
      isCentered: false,
    )! as SignatureEditor;
    expect(signatureManager.requested, [editor]);
    expect(editor.div!.hidden?.dartify(), isTrue);
    expect(editor.drawId, isNull);
    expect(
      editor.div!.getAttribute('data-l10n-args'),
      jsonEncode({'description': ''}),
    );
  });

  test('a drawn signature is added', () async {
    final layer = await signatureLayer();
    final editor = addSignature(layer);
    expect(editor.editorType, 'signature');
    expect(editor.div!.className, contains('signatureEditor'));
    expect(editor.drawId, isNotNull);
    expect(editor.isExtracted, isFalse);
    expect(editor.description, 'My signature');
    expect(editor.getUuid(), 'uuid-1');
    expect(editor.div!.hidden?.dartify(), isFalse);
    expect(
      editor.div!.getAttribute('data-l10n-args'),
      jsonEncode({'description': 'My signature'}),
    );
    // 40pt high in a 792pt page.
    expect(editor.height, closeTo(40 / 792, 1e-6));
    // It's committed and selected.
    expect(editor.isSelected, isTrue);

    final svg = fixture.viewer.querySelector('.canvasWrapper svg.draw')!;
    expect(svg.getAttribute('stroke-width'), isNotNull);
    expect(svg.querySelector('path')!.getAttribute('d'), startsWith('M'));

    final storage = fixture.pdfDocument.annotationStorage;
    expect(storage.getRawValue(editor.id), same(editor));
    final serialized = editor.serialize()!;
    expect(serialized['annotationType'], AnnotationEditorType.signature);
    expect(serialized['isSignature'], isTrue);
    expect(serialized['areContours'], isFalse);
    expect(serialized['color'], [0, 0, 0]);
    expect(serialized['lines'], hasLength(2));
    expect(serialized.containsKey('paths'), isFalse);
    expect(serialized['accessibilityData'], {
      'type': 'Figure',
      'alt': 'My signature',
    });

    // The telemetry.
    expect(storage.editorStats!['signature'], {
      'hasAltText': 1,
      'hasNoAltText': 0,
    });

    // The storage hash handles the NaN of the lines.
    expect(storage.serializable['hash'], isNotEmpty);
  });

  test('the edit signature button is in the toolbar', () async {
    final layer = await signatureLayer();
    final editor = addSignature(layer);
    expect(editor.toolbarButtons!.single.$1, 'editSignature');
    final toolbar = await editor.addEditToolbar();
    expect(toolbar, isNotNull);
    await Future<void>.delayed(Duration.zero);
    expect(editor.div!.querySelector('.editSignatureButton'), isNotNull);
  });

  for (final rotation in [0, 90, 180, 270]) {
    test('the copy round-trips in rotation $rotation', () async {
      final layer = await signatureLayer(rotation: rotation);
      final editor = addSignature(layer);
      final copy = editor.serialize(isForCopying: true)!;
      expect(copy['isCopy'], isTrue);
      expect(copy['uuid'], 'uuid-1');
      expect(copy['rotation'], rotation);
      final paths = copy['paths']! as Map;
      expect(paths['lines'], hasLength(2));

      final json = Map<String, Object?>.from(
        jsonDecode(jsJsonStringify(copy)) as Map,
      )..['isCopy'] = false;
      final again = (await layer.deserialize(json))! as SignatureEditor;
      layer.add(again);
      expect(again.description, 'My signature');
      expect(again.getUuid(), 'uuid-1');
      expect(again.isExtracted, isFalse);
      final copyAgain = again.serialize(isForCopying: true)!;
      final p0 = (paths['points'] as List)[0] as List<double>;
      final p1 = ((copyAgain['paths']! as Map)['points'] as List)[0] as List;
      expect(p1, _closeToList(p0, 0.05));
      expect(
        (copyAgain['rect']! as List).cast<num>(),
        _closeToList((copy['rect']! as List<double>), 0.05),
      );
    });
  }

  test('an extracted signature is made of contours', () async {
    final layer = await signatureLayer();
    final editor = layer.createAndAddNewEditor(
      offsetX: 100,
      offsetY: 100,
      isCentered: false,
      data: {
        'signatureData': SignatureCreationData(
          lines: const SignatureLines(
            curves: [
              SignatureCurve([10, 10, 90, 10, 90, 90, 10, 90]),
            ],
            width: 100,
            height: 100,
          ),
          mustSmooth: false,
          areContours: true,
          heightInPage: 50,
        ),
      },
    )! as SignatureEditor;
    expect(editor.isExtracted, isTrue);
    expect(editor.drawOutlines, isA<ContourDrawOutline>());
    final svg = fixture.viewer.querySelector('.canvasWrapper svg.draw')!;
    expect(svg.getAttribute('fill'), AnnotationEditor.defaultLineColor);
    final serialized = editor.serialize()!;
    expect(serialized['areContours'], isTrue);
    expect(serialized['thickness'], 0);
    expect(serialized.containsKey('accessibilityData'), isFalse);
    expect(
      fixture.pdfDocument.annotationStorage.editorStats!['signature'],
      {'hasAltText': 0, 'hasNoAltText': 1},
    );
    final preview = editor.getSignaturePreview();
    expect(preview.areContours, isTrue);
    expect(preview.outline, isA<ContourDrawOutline>());
  });

  test('deleting and undoing restores the signature', () async {
    final layer = await signatureLayer();
    final editor = addSignature(layer);
    fixture.uiManager.setSelected(editor);
    fixture.uiManager.delete();
    expect(layer.editors, isEmpty);
    expect(fixture.viewer.querySelector('.canvasWrapper svg.draw'), isNull);
    fixture.uiManager.undo();
    expect(layer.editors, contains(editor));
    expect(fixture.viewer.querySelector('.canvasWrapper svg.draw'), isNotNull);
  });

  test('a drawn signature is built from curves', () async {
    final layer = await signatureLayer();
    final editor = addSignature(layer);
    final data = editor.getDrawnSignature(_lines)!;
    expect(data.areContours, isFalse);
    expect(data.outline.thickness, greaterThan(0));
  });
}
