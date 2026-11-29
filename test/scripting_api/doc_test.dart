import 'package:dart_pdfjs/src/scripting_api/doc.dart';
import 'package:dart_pdfjs/src/scripting_api/print_params.dart';
import 'package:dart_pdfjs/src/scripting_api/proxy.dart';
import 'package:test/test.dart';

import 'scripting_test_utils.dart';

void main() {
  late TestHost host;

  setUp(() {
    host = TestHost();
  });

  Map<String, Object?> base(Object? value) => <String, Object?>{
        'id': host.getId(),
        'value': value,
        'actions': <String, Object?>{},
        'type': 'text',
      };

  // Port of the "Doc" group of test/unit/scripting_spec.js.
  group('Doc', () {
    test('should treat globalThis as the doc', () {
      final refId = host.getId();
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'field': <Object?>[
            <String, Object?>{
              'id': refId,
              'value': '',
              'actions': <String, Object?>{},
              'type': 'text',
            },
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
        'dispatchEventName': '_dispatchMe',
      });

      // this.foobar = 123456
      sandbox.global['foobar'] = 123456;
      // this.getField("field").doc.foobar
      final field = sandbox.global.callFunction('getField', <Object?>['field'])!
          as ScriptingValue;
      expect((field['doc']! as ScriptingValue)['foobar'], 123456);

      // And the other way around.
      (field['doc']! as ScriptingValue)['barfoo'] = 42;
      expect(sandbox.global['barfoo'], 42);
      expect(sandbox.document.wrapped['app'], same(sandbox.global['app']));
    });

    test('should get field using a path', () {
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'A': <Object?>[base(1)],
          'A.B': <Object?>[base(2)],
          'A.B.C': <Object?>[base(3)],
          'A.B.C.D': <Object?>[base(4)],
          'A.B.C.D.E': <Object?>[base(5)],
          'A.B.C.D.E.F': <Object?>[base(6)],
          'A.B.C.D.G': <Object?>[base(7)],
          'C': <Object?>[base(8)],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
        'dispatchEventName': '_dispatchMe',
      });
      final doc = sandbox.doc;

      expect(doc.getField('A')!['value'], 1);
      expect(doc.getField('B.C')!['value'], 3);
      // path has been cached so try again
      expect(doc.getField('B.C')!['value'], 3);
      expect(doc.getField('B.C.D#0')!['value'], 5);
      expect(doc.getField('B.C.D#1')!['value'], 7);
      expect(doc.getField('C')!['value'], 8);
      expect(
        [
          for (final x in doc.getField('A.B.C.D')!.call('getArray')! as List)
            (x as ScriptingValue)['value'],
        ],
        <Object?>[4, 5, 6, 7],
      );

      expect(doc.getField('unknown'), isNull);
      expect(doc.getField(<String, Object?>{'cName': 'C'})!['value'], 8);
      expect(() => doc.getField(1), throwsArgumentError);
    });
  });

  group('Doc properties', () {
    test('reads the document info', () {
      final sandbox = host.createSandbox(<String, Object?>{
        'docInfo': <String, Object?>{
          'Title': 'My title',
          'Author': 'Me',
          'Producer': 'pdf.js',
          'CreationDate': "D:20200102030405+01'00'",
          'ModDate': 'D:20200102030405Z',
          'filename': 'file.pdf',
          'numPages': 3,
        },
        'appInfo': appInfo,
        'objects': <String, Object?>{},
        'calculationOrder': <Object?>[],
      });
      final doc = sandbox.doc;
      expect(doc.title, 'My title');
      expect(doc.author, 'Me');
      expect(doc.documentFileName, 'file.pdf');
      expect(doc.numPages, 3);
      expect(doc.info['TITLE'], 'My title');
      expect(doc.info['authors'], <Object?>['Me']);
      expect(doc.info['trapped'], 'Unknown');
      expect(
        doc.info['creationDate'],
        DateTime.utc(2020, 1, 2, 2, 4, 5).toLocal(),
      );
      expect(doc.modDate, DateTime.utc(2020, 1, 2, 3, 4, 5).toLocal());
      expect(
        () => doc.info['title'] = 'x',
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'doc.info.title is read-only',
          ),
        ),
      );
      expect(
        () => sandbox.document.wrapped['title'] = 'x',
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'doc.title is read-only',
          ),
        ),
      );
      // The doc properties live in the global scope too.
      expect(sandbox.global['numPages'], 3);
      expect(sandbox.global['documentFileName'], 'file.pdf');
    });

    test('changes the view only on user activation', () {
      final sandbox = host.createSandbox(<String, Object?>{
        'docInfo': <String, Object?>{'numPages': 5},
        'appInfo': appInfo,
        'objects': <String, Object?>{},
        'calculationOrder': <Object?>[],
      });
      final doc = sandbox.doc;
      doc.pageNum = 2;
      expect(doc.pageNum, 0);
      expect(host.sendQueue, isEmpty);

      doc.userActivation = true;
      doc.pageNum = 2;
      expect(doc.pageNum, 2);
      expect(host.sendQueue['page-num'], <String, Object?>{
        'command': 'page-num',
        'value': 2,
      });
      expect(doc.userActivation, isFalse);

      doc.userActivation = true;
      doc.zoomType = 'FitWidth';
      expect(doc.zoomType, 'FitWidth');
      expect(host.sendQueue['zoom']!['value'], 'page-width');

      doc.userActivation = true;
      doc.zoom = 200;
      expect(host.sendQueue['zoom']!['value'], 2);

      doc.userActivation = true;
      doc.layout = 'Foo';
      expect(doc.layout, 'SinglePage');
      expect(host.sendQueue['layout']!['value'], 'SinglePage');

      doc.userActivation = true;
      doc.print(<String, Object?>{'nStart': 1.7, 'nEnd': 3});
      expect(host.sendQueue['print'], <String, Object?>{
        'command': 'print',
        'start': 1,
        'end': 3,
      });

      doc.userActivation = true;
      doc.print(true, 0, -1, false, false, false, false, true,
          PrintParams(lastPage: 4)..firstPage = 2);
      expect(host.sendQueue['print'], <String, Object?>{
        'command': 'print',
        'start': 2,
        'end': 4,
      });

      expect(doc.getPrintParams().lastPage, 4);
      expect(doc.getPrintParams(), same(doc.getPrintParams()));
    });

    test('lists the fields', () {
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'A': <Object?>[base(1)],
          'B': <Object?>[base(2)],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      final doc = sandbox.doc;
      expect(doc.numFields, 2);
      expect(doc.getNthFieldName(1), 'B');
      expect(doc.getNthFieldName(<String, Object?>{'nIndex': 0}), 'A');
      expect(doc.getNthFieldName(5), isNull);
      expect(() => doc.getNthFieldName('0'), throwsArgumentError);
    });

    test('resets the form', () {
      final sandbox = host.createSandbox(<String, Object?>{
        'objects': <String, Object?>{
          'A': <Object?>[
            <String, Object?>{...base('a'), 'defaultValue': 'x'},
          ],
          'B': <Object?>[
            <String, Object?>{...base('b'), 'defaultValue': 'y'},
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });
      final doc = sandbox.doc;
      doc.resetForm(<String, Object?>{'aFields': 'A'});
      expect(doc.getField('A')!['value'], 'x');
      expect(doc.getField('B')!['value'], 'b');
      final id = doc.getFieldObject('A')!.obj.id;
      expect(host.sendQueue[id], <String, Object?>{
        'id': id,
        'siblings': null,
        'value': 'x',
        'formattedValue': null,
        'selRange': <Object?>[0, 0],
      });

      doc.resetForm();
      expect(doc.getField('B')!['value'], 'y');
    });
  });

  group('Doc actions', () {
    test('runs the document and page actions', () {
      final runs = <String>[];
      host.scripts['willPrint'] = (scope) => runs.add('willPrint');
      host.scripts['pageOpen'] = (scope) => runs.add('pageOpen');
      host.scripts['fieldPageOpen'] = (scope) => runs.add('fieldPageOpen');
      final sandbox = host.createSandbox(<String, Object?>{
        'docInfo': <String, Object?>{
          'actions': <String, Object?>{
            'WillPrint': <Object?>['willPrint'],
          },
        },
        'objects': <String, Object?>{
          'A': <Object?>[
            <String, Object?>{
              ...base(1),
              'page': 1,
              'actions': <String, Object?>{
                'PageOpen': <Object?>['fieldPageOpen'],
              },
            },
          ],
        },
        'appInfo': appInfo,
        'calculationOrder': <Object?>[],
      });

      sandbox
          .dispatchEvent(<String, Object?>{'id': 'doc', 'name': 'WillPrint'});
      expect(runs, <String>['willPrint']);
      expect(host.sendQueue.containsKey('WillPrintFinished'), isTrue);

      sandbox.dispatchEvent(<String, Object?>{
        'id': 'page',
        'name': 'PageOpen',
        'pageNumber': 2,
        'actions': <String, Object?>{
          'PageOpen': <Object?>['pageOpen'],
        },
      });
      expect(runs, <String>['willPrint', 'pageOpen', 'fieldPageOpen']);
      expect(sandbox.doc.pageNum, 1);
      expect(host.sendQueue.containsKey('error'), isFalse);
    });

    test('reports the errors of the document actions', () {
      final sandbox = host.createSandbox(<String, Object?>{
        'docInfo': <String, Object?>{
          'actions': <String, Object?>{
            'DidSave': <Object?>['unknown script'],
          },
        },
        'appInfo': appInfo,
        'objects': <String, Object?>{},
        'calculationOrder': <Object?>[],
      });
      sandbox.dispatchEvent(<String, Object?>{'id': 'doc', 'name': 'DidSave'});
      expect(
        host.sendQueue['error']!['value'],
        startsWith('Error when executing "DidSave" for document\n'),
      );
    });

    test('has the Acrobat methods', () {
      final doc = Doc(<String, Object?>{});
      expect(doc.scriptingMembers.length, greaterThan(150));
      expect(doc.scriptingMembers['addAnnot']!.isMethod, isTrue);
      expect(
        (doc.scriptingMembers['addAnnot']!.read()! as ScriptingFunction)(
          const <Object?>[],
        ),
        isNull,
      );
      expect(doc.external, isFalse);
      expect(doc.innerAppWindowRect, <num>[0, 0, 0, 0]);
    });
  });
}
