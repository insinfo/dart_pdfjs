import 'dart:async';

import 'package:dart_pdfjs/src/display/pdf_worker.dart';
import 'package:dart_pdfjs/src/display/worker_options.dart';
import 'package:dart_pdfjs/src/shared/message_handler.dart';
import 'package:test/test.dart';

void main() {
  group('LoopbackPort', () {
    test('delivers messages asynchronously to every listener', () async {
      final port = LoopbackPort();
      final received = <Object?>[];
      port
        ..addEventListener('message', (event) => received.add(event.data))
        ..addEventListener('message', (event) => received.add('second'))
        ..addEventListener('error', (event) => received.add('ignored'));
      port.postMessage({'a': 1});
      expect(received, isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(received, [
        {'a': 1},
        'second',
      ]);
    });

    test('stops delivering after termination', () async {
      final port = LoopbackPort();
      final received = <Object?>[];
      port.addEventListener('message', (event) => received.add(event.data));
      port.postMessage(1);
      port.terminate();
      port.postMessage(2);
      await Future<void>.delayed(Duration.zero);
      expect(received, isEmpty);
    });
  });

  group('PDFWorker', () {
    tearDown(() => GlobalWorkerOptions.workerSrc = '');

    test('uses a fake worker without a worker script', () async {
      final worker = PDFWorker(name: 'test');
      await worker.promise;
      expect(worker.isFake, isTrue);
      expect(worker.port, isA<LoopbackPort>());
      final result =
          await worker.messageHandler.sendWithPromise('configure', null);
      expect(result, isNull);
      worker.destroy();
      expect(worker.destroyed, isTrue);
      expect(() => worker.messageHandler, throwsStateError);
    });

    test('falls back to a fake worker where Web Workers are missing', () async {
      GlobalWorkerOptions.workerSrc = 'pdf.worker.js';
      final worker = PDFWorker();
      await worker.promise;
      expect(worker.isFake, isTrue);
      worker.destroy();
    });

    test('reuses the worker created for a port', () async {
      final port = LoopbackPort();
      final first = PDFWorker.fromPort(port: port);
      final second = PDFWorker.fromPort(port: port);
      expect(identical(first, second), isTrue);
      await first.promise;
      expect(first.isFake, isFalse);
      expect(first.messageHandler.sourceName, 'main');
      first.destroy();
      expect(identical(PDFWorker.fromPort(port: port), first), isFalse);
    });

    test('invalidates the port of a destroyed worker', () async {
      final worker = PDFWorker(port: _NullPort())..destroy();
      await expectLater(worker.promise, completes);
      expect(() => worker.port, throwsStateError);
    });
  });
}

class _NullPort implements ComObj {
  @override
  void addEventListener(String type, Function(dynamic event) listener,
      {dynamic signal}) {}

  @override
  void postMessage(dynamic data, [List<dynamic>? transfers]) {}
}
