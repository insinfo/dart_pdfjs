// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Port of test/unit/evaluator_spec.js.

import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/base_stream.dart';
import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/evaluator.dart';
import 'package:dart_pdfjs/src/core/operator_list.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/stream.dart';
import 'package:dart_pdfjs/src/core/worker.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

import '../test_utils.dart';

class HandlerMock {
  final List<Map<String, dynamic>> inputs = <Map<String, dynamic>>[];

  void send(String name, dynamic data) {
    inputs.add(<String, dynamic>{'name': name, 'data': data});
  }
}

LocalIdFactory createIdFactory(int pageIndex) {
  return PageLocalIdFactory(pageIndex, null, PDFGlobalIdFactory('d0'));
}

Future<OperatorList> runOperatorListCheck(
  PartialEvaluator evaluator,
  BaseStream stream,
  Dict resources,
) async {
  final operatorList = OperatorList();
  final task = WorkerTask('OperatorListCheck');
  await evaluator.getOperatorList(
    stream: stream,
    task: task,
    resources: resources,
    operatorList: operatorList,
  );
  return operatorList;
}

/// `null` upstream, an empty list in Dart.
final Matcher noArgs = anyOf(isNull, isEmpty);

void main() {
  late PartialEvaluator partialEvaluator;

  setUpAll(() {
    partialEvaluator = PartialEvaluator(
      xref: XRefMock(),
      handler: HandlerMock(),
      pageIndex: 0,
      idFactory: createIdFactory(/* pageIndex = */ 0),
    );
  });

  group('splitCombinedOperations', () {
    test('should reject unknown operations', () async {
      final stream = StringStream('fTT');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.fnArray.length, 1);
      expect(result.fnArray[0], OPS.constructPath);
      expect(result.argsArray[0], <dynamic>[
        OPS.fill,
        <dynamic>[null],
        null,
      ]);
    });

    test('should handle one operation', () async {
      final stream = StringStream('Q');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.fnArray.length, 1);
      expect(result.fnArray[0], OPS.restore);
    });

    test('should handle two glued operations', () async {
      final imgDict = Dict();
      imgDict.set('Subtype', Name.get('Image'));
      imgDict.set('Width', 1);
      imgDict.set('Height', 1);

      final imgStream = Stream(Uint8List.fromList(<int>[0]));
      imgStream.dict = imgDict;

      final xObject = Dict();
      xObject.set('Res1', imgStream);

      final resources = Dict();
      resources.set('XObject', xObject);

      final stream = StringStream('/Res1 DoQ');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, resources);
      expect(result.fnArray.length, 3);
      expect(result.fnArray[0], OPS.dependency);
      expect(result.fnArray[1], OPS.paintImageXObject);
      expect(result.fnArray[2], OPS.restore);
      expect(result.argsArray.length, 3);
      expect(result.argsArray[0], <dynamic>['img_p0_1']);
      expect(result.argsArray[1], <dynamic>['img_p0_1', 1, 1]);
      expect(result.argsArray[2], noArgs);
    });

    test('should handle three glued operations', () async {
      final stream = StringStream('fff');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.fnArray.length, 3);
      expect(result.fnArray, <int>[
        OPS.constructPath,
        OPS.constructPath,
        OPS.constructPath,
      ]);
      expect(result.argsArray[0][0], OPS.fill);
      expect(result.argsArray[1][0], OPS.fill);
      expect(result.argsArray[2][0], OPS.fill);
    });

    test('should handle three glued operations #2', () async {
      final resources = Dict();
      resources.set('Res1', Dict());
      final stream = StringStream('B*Bf*');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, resources);
      expect(result.fnArray, <int>[
        OPS.constructPath,
        OPS.constructPath,
        OPS.constructPath,
      ]);
      expect(result.argsArray[0][0], OPS.eoFillStroke);
      expect(result.argsArray[1][0], OPS.fillStroke);
      expect(result.argsArray[2][0], OPS.eoFill);
    });

    test('should handle glued operations and operands', () async {
      final stream = StringStream('f5 Ts');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.fnArray.length, 2);
      expect(result.fnArray[0], OPS.constructPath);
      expect(result.fnArray[1], OPS.setTextRise);
      expect(result.argsArray.length, 2);
      expect(result.argsArray[1].length, 1);
      expect(result.argsArray[1][0], 5);
    });

    test('should handle glued operations and literals', () async {
      final stream = StringStream('trueifalserinulln');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.fnArray.length, 3);
      expect(result.fnArray[0], OPS.setFlatness);
      expect(result.fnArray[1], OPS.setRenderingIntent);
      expect(result.fnArray[2], OPS.constructPath);
      expect(result.argsArray.length, 3);
      expect(result.argsArray[0].length, 1);
      expect(result.argsArray[0][0], true);
      expect(result.argsArray[1].length, 1);
      expect(result.argsArray[1][0], false);
      expect(result.argsArray[2], <dynamic>[
        OPS.endPath,
        <dynamic>[null],
        null,
      ]);
    });
  });

  group('validateNumberOfArgs', () {
    test('should execute if correct number of arguments', () async {
      final stream = StringStream('5 1 d0');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.argsArray[0][0], 5);
      expect(result.argsArray[0][1], 1);
      expect(result.fnArray[0], OPS.setCharWidth);
    });

    test('should execute if too many arguments', () async {
      final stream = StringStream('5 1 4 d0');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.argsArray[0][0], 1);
      expect(result.argsArray[0][1], 4);
      expect(result.fnArray[0], OPS.setCharWidth);
    });

    test('should execute if nested commands', () async {
      final gState = Dict();
      gState.set('LW', 2);
      gState.set('CA', 0.5);

      final extGState = Dict();
      extGState.set('GS2', gState);

      final resources = Dict();
      resources.set('ExtGState', extGState);

      final stream = StringStream('/F2 /GS2 gs 5.711 Tf');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, resources);
      expect(result.fnArray.length, 3);
      expect(result.fnArray[0], OPS.setGState);
      expect(result.fnArray[1], OPS.dependency);
      expect(result.fnArray[2], OPS.setFont);
      expect(result.argsArray.length, 3);
      expect(result.argsArray[0], <dynamic>[
        <dynamic>[
          <dynamic>['LW', 2],
          <dynamic>['CA', 0.5],
        ],
      ]);
      expect(result.argsArray[1], <dynamic>['g_font_error']);
      expect(result.argsArray[2], <dynamic>['g_font_error', 5.711]);
    });

    test('should skip if too few arguments', () async {
      final stream = StringStream('5 d0');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.argsArray, isEmpty);
      expect(result.fnArray, isEmpty);
    });

    test(
        'should error if (many) path operators have too few arguments '
        '(bug 1443140)', () async {
      const numInvalidOps = 25;

      // Non-path operators, should be ignored.
      final invalidMoveText = '10 Td\n' * numInvalidOps;
      final moveTextStream = StringStream(invalidMoveText);
      final result =
          await runOperatorListCheck(partialEvaluator, moveTextStream, Dict());
      expect(result.argsArray, isEmpty);
      expect(result.fnArray, isEmpty);

      // Path operators, should throw error.
      final invalidLineTo = '20 l\n' * numInvalidOps;
      final lineToStream = StringStream(invalidLineTo);

      try {
        await runOperatorListCheck(partialEvaluator, lineToStream, Dict());

        // Shouldn't get here.
        fail('Expected a FormatError.');
      } on FormatError catch (reason) {
        expect(
          reason.message,
          'Invalid command l: expected 2 args, but received 1 args.',
        );
      }
    });

    test('should close opened saves', () async {
      final stream = StringStream('qq');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.fnArray.length, 4);
      expect(result.fnArray[0], OPS.save);
      expect(result.fnArray[1], OPS.save);
      expect(result.fnArray[2], OPS.restore);
      expect(result.fnArray[3], OPS.restore);
    });

    test('should error on paintXObject if name is missing', () async {
      final stream = StringStream('/ Do');

      try {
        await runOperatorListCheck(partialEvaluator, stream, Dict());

        // Shouldn't get here.
        fail('Expected a FormatError.');
      } on FormatError catch (reason) {
        expect(reason.message, 'XObject should be a stream');
      }
    });

    test('should skip paintXObject if subtype is PS', () async {
      final xobjStreamDict = Dict();
      xobjStreamDict.set('Subtype', Name.get('PS'));
      final xobjStream = Stream(Uint8List(0), 0, 0, xobjStreamDict);

      final xobjs = Dict();
      xobjs.set('Res1', xobjStream);

      final resources = Dict();
      resources.set('XObject', xobjs);

      final stream = StringStream('/Res1 Do');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, resources);
      expect(result.argsArray, isEmpty);
      expect(result.fnArray, isEmpty);
    });

    test('should handle invalid dash stuff', () async {
      final stream = StringStream('[ none ] 0 d');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, Dict());
      expect(result.argsArray[0][0], isEmpty);
      expect(result.argsArray[0][1], 0);
      expect(result.fnArray[0], OPS.setDash);
    });
  });

  group('thread control', () {
    test('should abort operator list parsing', () async {
      final stream = StringStream('qqQQ');
      final result = OperatorList();
      final task = WorkerTask('OperatorListAbort');
      task.terminate();

      try {
        await partialEvaluator.getOperatorList(
          stream: stream,
          task: task,
          resources: Dict(),
          operatorList: result,
        );

        // Shouldn't get here.
        fail('Expected the parsing to be aborted.');
      } on StateError {
        expect(result.fnArray.length, 0);
      }
    });

    test('should abort text content parsing', () async {
      final stream = StringStream('qqQQ');
      final task = WorkerTask('TextContentAbort');
      task.terminate();

      await expectLater(
        partialEvaluator.getTextContent(
          stream: stream,
          task: task,
          resources: Dict(),
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('operator list', () {
    test('should get correct total length after flushing', () {
      final operatorList = OperatorList(0, _StreamSinkMock());
      operatorList.addOp(OPS.save, null);
      operatorList.addOp(OPS.restore, null);

      expect(operatorList.totalLength, 2);
      expect(operatorList.length, 2);

      operatorList.flush();

      expect(operatorList.totalLength, 2);
      expect(operatorList.length, 0);
    });
  });

  group('graphics-state operators', () {
    test(
        'should convert negative line width to absolute value in the '
        'graphic state', () async {
      final gState = Dict();
      gState.set('LW', -5);
      final extGState = Dict();
      extGState.set('GSneg', gState);

      final resources = Dict();
      resources.set('ExtGState', extGState);

      final stream = StringStream('/GSneg gs');
      final result =
          await runOperatorListCheck(partialEvaluator, stream, resources);

      expect(result.fnArray, <int>[OPS.setGState]);

      final stateEntries = result.argsArray[0][0] as List<dynamic>;
      final lwEntries =
          stateEntries.where((entry) => (entry as List)[0] == 'LW').toList();
      expect(lwEntries, isNotEmpty);
      expect((lwEntries.first as List)[1], 5);
    });
  });
}

class _StreamSinkMock {
  void enqueue(dynamic chunk) {}
}
