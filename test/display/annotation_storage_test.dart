// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'package:test/test.dart';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/display/annotation_storage.dart';
import 'package:dart_pdfjs/src/shared/js_compat.dart';

void main() {
  group('AnnotationStorage', () {
    group('GetOrDefaultValue', () {
      test('should get and set a new value in the annotation storage', () {
        final annotationStorage = AnnotationStorage();
        var value = annotationStorage.getValue('123A', {
          'value': 'hello world',
        })['value'];
        expect(value, equals('hello world'));

        annotationStorage.setValue('123A', {
          'value': 'hello world',
        });

        // the second argument is the default value to use
        // if the key isn't in the storage
        value = annotationStorage.getValue('123A', {
          'value': 'an other string',
        })['value'];
        expect(value, equals('hello world'));
      });

      test('should get set values and default ones in the annotation storage',
          () {
        final annotationStorage = AnnotationStorage();
        annotationStorage.setValue('123A', {
          'value': 'hello world',
          'hello': 'world',
        });

        final result = annotationStorage.getValue('123A', {
          'value': 'an other string',
          'world': 'hello',
        });
        expect(
            result,
            equals({
              'value': 'hello world',
              'hello': 'world',
              'world': 'hello',
            }));
      });
    });

    group('SetValue', () {
      test('should set a new value in the annotation storage', () {
        final annotationStorage = AnnotationStorage();
        annotationStorage.setValue('123A', {'value': 'an other string'});
        final value = annotationStorage.getRawValue('123A')['value'];
        expect(value, equals('an other string'));
      });

      test('should call onSetModified() if value is changed', () {
        final annotationStorage = AnnotationStorage();
        var called = false;
        void callback() {
          called = true;
        }

        annotationStorage.onSetModified = callback;

        annotationStorage.setValue('asdf', {'value': 'original'});
        expect(called, isTrue);

        // changing value
        annotationStorage.setValue('asdf', {'value': 'modified'});
        expect(called, isTrue);

        // not changing value
        called = false;
        annotationStorage.setValue('asdf', {'value': 'modified'});
        expect(called, isFalse);
      });
    });

    group('ResetModified', () {
      test('should call onResetModified() if set', () {
        final annotationStorage = AnnotationStorage();
        var called = false;
        void callback() {
          called = true;
        }

        annotationStorage.onResetModified = callback;
        annotationStorage.setValue('asdf', {'value': 'original'});
        annotationStorage.resetModified();
        expect(called, isTrue);
        called = false;

        // not changing value
        annotationStorage.setValue('asdf', {'value': 'original'});
        annotationStorage.resetModified();
        expect(called, isFalse);

        // changing value
        annotationStorage.setValue('asdf', {'value': 'modified'});
        annotationStorage.resetModified();
        expect(called, isTrue);
      });
    });
  });

  group('Editors', () {
    test('serializes the editors with a shared context', () {
      final storage = AnnotationStorage();
      final ink1 = _FakeEditor('ink', serialized: {
        'annotationType': 15,
        'paths': {
          'lines': [
            Float32List.fromList([double.nan, double.nan, 1, 2.5]),
          ],
        },
      });
      final ink2 = _FakeEditor('ink', serialized: {'annotationType': 15});
      final types = <Object?>[];
      storage.onAnnotationEditor = types.add;
      storage
        ..setValue('editor0', ink1)
        ..setValue('editor1', ink2)
        ..setValue('field', {'value': 'hello'});
      expect(types, ['ink', 'ink']);

      final serializable = storage.serializable;
      final map = serializable['map'] as Map;
      expect(map.keys, ['editor0', 'editor1', 'field']);
      expect(map['editor0'], same(ink1.serialized));
      expect(map['field'], {'value': 'hello'});
      // The editors are serialized for saving, with the same context.
      expect(ink1.calls, [false]);
      expect(ink1.contexts.single, isA<Map<String, Object?>>());
      expect(ink1.contexts.single, same(ink2.contexts.single));
      // The NaN of the ink lines don't prevent the hashing.
      expect(serializable['hash'], isNotEmpty);
      expect(storage.serializable['hash'], serializable['hash']);

      // An editor serialized as null isn't saved.
      ink2.serialized = null;
      expect((storage.serializable['map'] as Map).keys, ['editor0', 'field']);

      storage.remove('editor0');
      expect(types.last, 'ink');
      storage.remove('editor1');
      expect(types.last, isNull);
    });

    test('getEditor/updateEditor and modifiedIds', () {
      final storage = AnnotationStorage();
      final editor = _FakeEditor(
        'freetext',
        annotationElementId: '12R',
        serialized: {'id': '12R'},
      );
      storage.setValue('pdfjs_internal_editor_0', editor);
      expect(storage.getEditor('12R'), same(editor));
      expect(storage.getEditor('13R'), isNull);
      expect(storage.updateEditor('12R', {'popup': null}), isTrue);
      expect(editor.updates, [
        {'popup': null},
      ]);
      expect(storage.updateEditor('13R', const {}), isFalse);

      expect(storage.modifiedIds['ids'], {'12R'});
      expect(storage.modifiedIds['hash'], '12R');
      storage.remove('pdfjs_internal_editor_0');
      expect(storage.getEditor('12R'), isNull);
      // modifiedIds is cached until reset.
      expect(storage.modifiedIds['ids'], {'12R'});
      storage.resetModifiedIds();
      expect(storage.modifiedIds['ids'], isEmpty);
    });

    test('editorStats', () {
      final storage = AnnotationStorage();
      expect(storage.editorStats, isNull);
      storage
        ..setValue(
          'a',
          _FakeEditor('highlight', telemetry: {
            'type': 'highlight',
            'color': 'yellow',
          }),
        )
        ..setValue(
          'b',
          _FakeEditor(
            'highlight',
            telemetry: {'type': 'highlight', 'color': 'green'},
            editedComment: true,
          ),
        )
        ..setValue(
          'c',
          _FakeEditor(
            'highlight',
            telemetry: {'type': 'highlight', 'color': 'yellow'},
            deletedComment: true,
          ),
        )
        ..setValue('d', {
          'popup': {'deleted': false},
        });
      final stats = storage.editorStats!;
      expect(stats['highlight'], {
        'counters': {
          'color': {'yellow': 2, 'green': 1},
        },
      });
      expect(stats['comments'], {'deleted': 1, 'edited': 2});
    });

    test('print storage freezes the serialized data', () {
      final storage = AnnotationStorage();
      storage.setValue('field', {
        'value': ['a', 'b'],
      });
      final printStorage = storage.print;
      storage.setValue('field', {'value': 'c'});
      expect((printStorage.serializable['map'] as Map)['field'], {
        'value': ['a', 'b'],
      });
      expect(printStorage.modifiedIds['ids'], isEmpty);
    });
  });

  group('jsJsonStringify', () {
    test('mirrors JSON.stringify', () {
      expect(jsJsonStringify(null), 'null');
      expect(jsJsonStringify(1.0), '1');
      expect(jsJsonStringify(-0.0), '0');
      expect(jsJsonStringify(0.5), '0.5');
      expect(jsJsonStringify(double.nan), 'null');
      expect(jsJsonStringify(double.infinity), 'null');
      expect(jsJsonStringify('a"b'), r'"a\"b"');
      expect(
        jsJsonStringify(Float32List.fromList([1, double.nan, 0.5])),
        '[1,null,0.5]',
      );
      expect(
        jsJsonStringify({
          'a': [true, false, null],
          'b': {'c': 2},
        }),
        '{"a":[true,false,null],"b":{"c":2}}',
      );
      expect(
        jsJsonStringify(DateTime.utc(2026, 1, 2, 3, 4, 5)),
        '"2026-01-02T03:04:05.000Z"',
      );
      expect(jsJsonStringify({1, 2}), '{}');
      expect(jsJsonStringify(_WithToJson()), '{"x":1}');
    });
  });
}

class _WithToJson {
  Map<String, Object?> toJson() => {'x': 1};
}

class _FakeEditor implements AnnotationStorageEditor {
  _FakeEditor(
    this.editorType, {
    this.annotationElementId,
    this.serialized,
    this.telemetry,
    this.editedComment = false,
    this.deletedComment = false,
  });

  @override
  final String editorType;

  @override
  final String? annotationElementId;

  Map<String, Object?>? serialized;

  final Map<String, Object?>? telemetry;

  final bool editedComment;

  final bool deletedComment;

  final List<bool> calls = [];

  final List<Object?> contexts = [];

  final List<Map<String, Object?>> updates = [];

  @override
  Map<String, Object?>? serialize({
    bool isForCopying = false,
    Object? context,
  }) {
    calls.add(isForCopying);
    contexts.add(context);
    return serialized;
  }

  @override
  bool get hasEditedComment => editedComment;

  @override
  bool get hasDeletedComment => deletedComment;

  @override
  Map<String, Object?>? get telemetryFinalData => telemetry;

  @override
  Map<String, Object?>? computeTelemetryFinalData(
    Map<String, Map<Object?, int>> data,
  ) =>
      {'counters': data};

  @override
  void updateFromAnnotationLayer(Map<String, Object?> data) {
    updates.add(data);
  }
}
