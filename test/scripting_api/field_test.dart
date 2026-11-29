import 'package:dart_pdfjs/src/scripting_api/field.dart';
import 'package:dart_pdfjs/src/scripting_api/initialization.dart';
import 'package:test/test.dart';

import 'scripting_test_utils.dart';

void main() {
  late TestHost host;

  setUp(() {
    host = TestHost();
  });

  ScriptingSandbox create(Map<String, Object?> objects) =>
      host.createSandbox(<String, Object?>{
        'objects': objects,
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });

  group('Field', () {
    test('parses numeric values', () {
      final sandbox = create(<String, Object?>{
        'text': <Object?>[
          <String, Object?>{'id': '1R', 'value': ' 12,5 ', 'type': 'text'},
        ],
      });
      final field = sandbox.doc.getFieldObject('text')!.obj;
      expect(field.value, 12.5);
      // The original string is sent to the viewer.
      expect(field.getValue(), ' 12,5 ');
      expect(field.valueAsString, '12.5');
      field.value = 'abc';
      expect(field.value, 'abc');
      field.value = 7;
      expect(field.value, 7);
      expect(field.getValue(), 7);
    });

    test('has the default properties', () {
      final sandbox = create(<String, Object?>{
        'text': <Object?>[
          <String, Object?>{'id': '1R', 'value': '', 'type': 'text'},
        ],
      });
      final field = sandbox.doc.getField('text')!;
      expect(field['alignment'], 'left');
      expect(field['buttonAlignX'], 50);
      expect(field['fillColor'], <Object?>['T']);
      expect(field['textColor'], <Object?>['G', 0]);
      expect(field['page'], 0);
      expect(field['doc'], same(sandbox.document.wrapped));
      expect(field['currentValueIndices'], 0);
      expect(() => field['numItems'], throwsStateError);
      expect(() => field['page'] = 1, throwsStateError);

      field['rotation'] = -90;
      expect(field['rotation'], 270);
      expect(() => field['rotation'] = 45, throwsArgumentError);
      field['charLimit'] = 3.7;
      expect(field['charLimit'], 3);
      field['fgColor'] = <Object?>['RGB', 0, 1, 0];
      expect(field['textColor'], <Object?>['RGB', 0, 1, 0]);
      field['bgColor'] = <Object?>['bad'];
      expect(field['fillColor'], <Object?>['T']);
    });

    test('manages the items of a choice widget', () {
      final sandbox = create(<String, Object?>{
        'list': <Object?>[
          <String, Object?>{
            'id': '1R',
            'value': 'b',
            'type': 'combobox',
            'items': <Object?>[
              <String, Object?>{'displayValue': 'A', 'exportValue': 'a'},
              <String, Object?>{'displayValue': 'B', 'exportValue': 'b'},
            ],
          },
        ],
      });
      final field = sandbox.doc.getFieldObject('list')!.obj;
      expect(field.isChoice, isTrue);
      expect(field.value, 'b');
      expect(field.currentValueIndices, 1);
      expect(field.numItems, 2);
      expect(field.getItemAt(0), 'A');
      expect(field.getItemAt(0, true), 'a');
      expect(field.getItemAt(), 'B');

      field.insertItemAt('C', 'c', 0);
      expect(field.numItems, 3);
      expect(field.currentValueIndices, 2);
      expect(host.sendQueue['1R']!['insert'], <String, Object?>{
        'index': 0,
        'displayValue': 'C',
        'exportValue': 'c',
      });

      field.deleteItemAt(0);
      expect(field.currentValueIndices, 1);
      expect(host.sendQueue['1R']!['remove'], 0);

      field.value = 'a';
      expect(field.currentValueIndices, 0);

      field.setItems(<Object?>[
        <Object?>['X', 'x'],
        'Y',
      ]);
      expect(field.getItemAt(1, true), 'Y');
      expect(field.getItemAt(0, true), 'x');

      field.clearItems();
      expect(field.numItems, 0);
    });

    test('supports multiple selections', () {
      final sandbox = create(<String, Object?>{
        'list': <Object?>[
          <String, Object?>{
            'id': '1R',
            'value': <Object?>['a', 'c'],
            'type': 'listbox',
            'multipleSelection': true,
            'items': <Object?>[
              <String, Object?>{'displayValue': 'A', 'exportValue': 'a'},
              <String, Object?>{'displayValue': 'B', 'exportValue': 'b'},
              <String, Object?>{'displayValue': 'C', 'exportValue': 'c'},
            ],
          },
        ],
      });
      final field = sandbox.doc.getFieldObject('list')!.obj;
      expect(field.value, <Object?>['a', 'c']);
      expect(field.currentValueIndices, <Object?>[0, 2]);
      field.currentValueIndices = <Object?>[2, 1];
      expect(field.currentValueIndices, <Object?>[1, 2]);
      expect(field.value, <Object?>['B', 'C']);
    });

    test('runs the actions and reports the errors', () {
      final sandbox = create(<String, Object?>{
        'text': <Object?>[
          <String, Object?>{
            'id': '1R',
            'value': '',
            'type': 'text',
            'actions': <String, Object?>{
              'Keystroke': <Object?>['bad script'],
            },
          },
        ],
      });
      sandbox.dispatchEvent(<String, Object?>{
        'id': '1R',
        'name': 'Keystroke',
        'value': 'a',
        'willCommit': true,
      });
      expect(
        host.sendQueue['error']!['value'],
        startsWith('Error when executing "Keystroke" for field "1R"\n'),
      );

      // setAction adds a script to run.
      final runs = <String>[];
      host.scripts['ok'] = (scope) => runs.add('ok');
      final field = sandbox.doc.getFieldObject('text')!.obj;
      field.setAction('Keystroke', 'ok');
      sandbox.dispatchEvent(<String, Object?>{
        'id': '1R',
        'name': 'Keystroke',
        'value': 'a',
        'willCommit': true,
      });
      expect(runs, <String>['ok']);
    });

    test('dispatches the modifications of a container to its kids', () {
      final sandbox = create(<String, Object?>{
        'parent': <Object?>[
          <String, Object?>{
            'id': '1R',
            'kidIds': <Object?>['2R', '3R'],
          },
        ],
        'parent.a': <Object?>[
          <String, Object?>{'id': '2R', 'value': '', 'type': 'text'},
        ],
        'parent.b': <Object?>[
          <String, Object?>{'id': '3R', 'value': '', 'type': 'text'},
        ],
      });
      sandbox.doc.getField('parent')!['textSize'] = 12;
      expect(sandbox.doc.getField('parent.a')!['textSize'], 12);
      expect(sandbox.doc.getField('parent.b')!['textSize'], 12);
      expect(host.sendQueue['2R'], <String, Object?>{
        'id': '2R',
        'textSize': 12,
      });
      expect(sandbox.doc.getField('parent')!.call('getArray'), hasLength(2));
    });

    test('sends the siblings of a multi-widget field', () {
      final sandbox = create(<String, Object?>{
        'text': <Object?>[
          <String, Object?>{'id': '1R', 'value': '', 'type': 'text'},
          <String, Object?>{'id': '2R', 'value': '', 'type': 'text'},
        ],
      });
      final field = sandbox.doc.getField('text')!;
      field['value'] = 'x';
      expect(host.sendQueue['1R'], <String, Object?>{
        'id': '1R',
        'value': 'x',
        'siblings': <Object?>['2R'],
      });
      // Both widgets reference the same field.
      expect(sandbox.app.objects['2R'], same(sandbox.app.objects['1R']));
    });
  });

  group('RadioButtonField', () {
    ScriptingSandbox radios({String type = 'radiobutton', Object? value}) =>
        create(<String, Object?>{
          'radio': <Object?>[
            <String, Object?>{
              'id': '1R',
              'value': value,
              'defaultValue': 'b',
              'exportValues': 'a',
              'type': type,
            },
            <String, Object?>{
              'id': '2R',
              'value': value,
              'exportValues': 'b',
              'type': type,
            },
          ],
        });

    test('checks the widgets', () {
      final sandbox = radios(value: 'a');
      final field =
          sandbox.doc.getFieldObject('radio')!.obj as RadioButtonField;
      expect(field.isButton(), isTrue);
      expect(field.exportValues, <Object?>['a', 'b']);
      expect(field.value, 'a');
      expect(field.isBoxChecked(0), isTrue);
      expect(field.isDefaultChecked(1), isTrue);
      expect(field.siblings, <Object?>['2R']);

      field.value = 'b';
      expect(field.id, '2R');
      expect(field.isBoxChecked(1), isTrue);
      expect(field.siblings, <Object?>['1R']);

      field.value = 'Off';
      expect(field.value, 'a');

      field.checkThisBox(1);
      expect(field.value, 'b');
      expect(host.sendQueue['2R'], <String, Object?>{'id': '2R', 'value': 'b'});
    });

    test('uses the export value of the clicked widget', () {
      final sandbox = radios(value: 'a');
      sandbox.dispatchEvent(<String, Object?>{
        'id': '2R',
        'name': 'Action',
        'value': true,
      });
      expect(sandbox.doc.getField('radio')!['value'], 'b');
    });

    test('can be a checkbox', () {
      final sandbox = radios(type: 'checkbox', value: 'Off');
      final field = sandbox.doc.getFieldObject('radio')!.obj as CheckboxField;
      expect(field.value, 'Off');
      expect(field.isBoxChecked(0), isFalse);
      field.value = 'b';
      expect(field.isBoxChecked(1), isTrue);
      field.value = '';
      expect(field.value, 'Off');
      field.checkThisBox(0);
      expect(field.value, 'a');
      field.checkThisBox(0, false);
      expect(field.value, 'Off');
      expect(field.getExportValue(false), 'Off');
      expect(field.getExportValue(true), 'a');
    });
  });

  test('the field members are reachable by name', () {
    final sandbox = create(<String, Object?>{
      'text': <Object?>[
        <String, Object?>{'id': '1R', 'value': '', 'type': 'text'},
      ],
    });
    final field = sandbox.doc.getField('text')!;
    expect(field.call('buttonGetCaption'), '');
    field.call('buttonSetCaption', <Object?>['Hello', 1]);
    expect(field.call('buttonGetCaption', <Object?>[1]), 'Hello');
    expect(field.call('isBoxChecked', <Object?>[0]), isFalse);
    expect(field.call('getLock'), isNull);
    field.call('setFocus');
    expect(host.sendQueue['1R']!['focus'], isTrue);
  });
}
