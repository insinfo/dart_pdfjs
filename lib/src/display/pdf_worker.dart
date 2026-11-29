// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `PDFWorker` and `LoopbackPort` from pdf.js `display/api.js`.
library;

import 'dart:async';
import 'dart:typed_data';

import '../core/worker.dart';
import '../shared/message_handler.dart';
import 'pdf_worker_port_stub.dart'
    if (dart.library.js_interop) 'pdf_worker_port_web.dart' as platform;
import 'worker_options.dart';

class _LoopbackEvent {
  _LoopbackEvent(this.data);

  final dynamic data;
}

/// An in-process [ComObj]: every posted message is delivered, in a microtask,
/// to all the listeners of the same port.
///
/// pdf.js uses it for the "fake worker" that runs the worker code on the main
/// thread. Unlike pdf.js the messages are not structured-cloned, so the core
/// and display sides share the (immutable after posting) Dart values.
class LoopbackPort implements ComObj {
  final List<Function(dynamic event)> _listeners = [];
  bool _terminated = false;

  @override
  void addEventListener(
    String type,
    Function(dynamic event) listener, {
    dynamic signal,
  }) {
    if (type == 'message' && !_terminated) {
      _listeners.add(listener);
    }
  }

  void removeEventListener(String type, Function(dynamic event) listener) {
    _listeners.remove(listener);
  }

  @override
  void postMessage(dynamic data, [List<dynamic>? transfers]) {
    if (_terminated) return;
    final event = _LoopbackEvent(data);
    scheduleMicrotask(() {
      if (_terminated) return;
      for (final listener in List.of(_listeners)) {
        listener(event);
      }
    });
  }

  void terminate() {
    _terminated = true;
    _listeners.clear();
  }
}

/// PDF.js web worker abstraction that controls the instantiation of PDF
/// documents. Message handlers are used to pass information from the main
/// thread to the worker thread and vice versa. If the creation of a web worker
/// is not possible, a "fake" worker will be used instead.
///
/// The worker script is [GlobalWorkerOptions.workerSrc]: a Dart program that
/// calls `runPdfWorker()` (see `package:dart_pdfjs/pdf_worker.dart`) compiled
/// to JavaScript. When it is empty, on non-web platforms, or when the script
/// can't be loaded, the worker code runs on the main thread.
class PDFWorker {
  PDFWorker({this.name, ComObj? port}) {
    if (port != null) {
      _initializeFromPort(port);
    } else {
      _initialize();
    }
  }

  /// Returns the (cached) worker that uses [port], like
  /// `PDFWorker.fromPort` in pdf.js.
  factory PDFWorker.fromPort({required ComObj port, String? name}) {
    final cached = _workerPorts[port];
    if (cached != null) {
      return cached;
    }
    final worker = PDFWorker(name: name, port: port);
    _workerPorts[port] = worker;
    return worker;
  }

  static final Map<ComObj, PDFWorker> _workerPorts = {};
  static int _fakeWorkerId = 0;

  final String? name;
  final Completer<void> _ready = Completer<void>();
  bool _destroyed = false;
  bool _isFake = false;
  ComObj? _port;
  MessageHandler? _messageHandler;
  MessageHandler? _fakeWorkerHandler;
  platform.WebWorkerHandle? _webWorker;

  /// Resolved once the worker is ready to receive documents.
  Future<void> get promise => _ready.future;

  /// The port used to talk to the worker.
  ComObj get port => _port ?? (throw StateError('PDFWorker is not ready.'));

  /// The main-thread side of the worker protocol.
  MessageHandler get messageHandler =>
      _messageHandler ?? (throw StateError('PDFWorker is not ready.'));

  /// Whether the worker code runs on the main thread.
  bool get isFake => _isFake;

  bool get destroyed => _destroyed;

  void _initializeFromPort(ComObj port) {
    _port = port;
    _messageHandler = MessageHandler('main', 'worker', port)
      ..on('ready', (_) {
        // Ignoring "ready" event -- MessageHandler should already be
        // initialized and ready to accept messages.
      });
    _ready.complete();
  }

  void _initialize() {
    final src = GlobalWorkerOptions.workerSrc;
    if (src.isNotEmpty && platform.supportsWebWorkers) {
      try {
        _startWebWorker(src);
        return;
      } catch (error) {
        print('Warning: The worker has been disabled ($error).');
      }
    }
    // Either workers are not supported or have thrown an exception.
    // Thus, we fall back to a faked worker.
    _setupFakeWorker();
  }

  void _startWebWorker(String src) {
    platform.WebWorkerHandle? worker;
    MessageHandler? handler;

    void terminateEarly() {
      handler?.destroy();
      worker?.terminate();
      if (_destroyed) {
        if (!_ready.isCompleted) {
          _ready.completeError(StateError('Worker was destroyed'));
        }
      } else if (!_ready.isCompleted) {
        // Fall back to the fake worker.
        _setupFakeWorker();
      }
    }

    worker = platform.createWebWorker(src, onError: (error) {
      if (!_ready.isCompleted) {
        print('Warning: Setting up fake worker ($error).');
        terminateEarly();
      } else {
        // Uncaught errors inside the worker never reach the message protocol.
        print('Warning: Uncaught error in the PDF worker: $error');
      }
    });
    final port = worker.port;
    handler = MessageHandler('main', 'worker', port);

    handler.on('test', (dynamic data) {
      if (_ready.isCompleted) return;
      if (_destroyed || data != true) {
        terminateEarly();
        return;
      }
      _messageHandler = handler;
      _port = port;
      _webWorker = worker;
      _ready.complete();
    });

    void sendTest() {
      final testObj = Uint8List(1);
      try {
        handler!.send('test', testObj);
      } catch (error) {
        print('Warning: Cannot use postMessage transfers ($error).');
        terminateEarly();
      }
    }

    handler.on('ready', (_) {
      if (_destroyed) {
        terminateEarly();
        return;
      }
      if (!_ready.isCompleted) {
        sendTest();
      }
    });

    // It might take time for the worker to initialize. We will try to send
    // the "test" message immediately, and once the "ready" message arrives.
    // The worker shall process only the first received "test" message.
    sendTest();
  }

  void _setupFakeWorker() {
    _isFake = true;
    if (_destroyed) {
      if (!_ready.isCompleted) {
        _ready.completeError(StateError('Worker was destroyed'));
      }
      return;
    }
    final id = 'fake${_fakeWorkerId++}';
    // If the main thread is our worker, set up the handling of messages
    // locally.
    final port = LoopbackPort();
    final workerHandler = MessageHandler('${id}_worker', id, port);
    WorkerMessageHandler.setup(workerHandler);
    _fakeWorkerHandler = workerHandler;
    _port = port;
    _messageHandler = MessageHandler(id, '${id}_worker', port);
    if (!_ready.isCompleted) {
      _ready.complete();
    }
  }

  /// Destroys the worker instance.
  void destroy() {
    if (_destroyed) return;
    _destroyed = true;
    _webWorker?.terminate();
    _webWorker = null;
    final port = _port;
    if (port is LoopbackPort) {
      port.terminate();
    }
    _workerPorts.remove(port);
    _fakeWorkerHandler?.destroy();
    _fakeWorkerHandler = null;
    _messageHandler?.destroy();
    _messageHandler = null;
    _port = null;
    if (!_ready.isCompleted) {
      _ready.completeError(StateError('Worker was destroyed'));
    }
  }
}
