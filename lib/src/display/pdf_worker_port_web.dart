// Copyright 2026. Apache License 2.0.

/// Web Worker ports used by [PDFWorker] in browser builds.
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../shared/message_handler.dart';
import '../shared/worker_codec.dart';

/// Whether dedicated Web Workers can be created on this platform.
const bool supportsWebWorkers = true;

class _MessageEvent {
  _MessageEvent(this.data);

  final dynamic data;
}

/// A [ComObj] over a JavaScript object that exchanges messages through
/// `postMessage` and `message` events: a `Worker` on the main thread or the
/// `DedicatedWorkerGlobalScope` inside the worker.
///
/// Messages are converted with the worker codec at the boundary, so the
/// [MessageHandler]s on both sides keep working with Dart values.
class JSMessagePortComObj implements ComObj {
  JSMessagePortComObj(this._target, this._post);

  final web.EventTarget _target;
  final void Function(JSAny? message, JSArray<JSAny>? transfer) _post;
  final List<(String, JSFunction)> _listeners = [];
  bool _closed = false;

  @override
  void addEventListener(
    String type,
    Function(dynamic event) listener, {
    dynamic signal,
  }) {
    if (_closed) return;
    final jsListener = ((web.Event event) {
      if (_closed) return;
      final data = type == 'message'
          ? decodeWorkerMessage((event as web.MessageEvent).data)
          : null;
      listener(_MessageEvent(data));
    }).toJS;
    _target.addEventListener(type, jsListener);
    _listeners.add((type, jsListener));
  }

  @override
  void postMessage(dynamic data, [List<dynamic>? transfers]) {
    if (_closed) return;
    // Only the decoded images (`ImageBitmap`, `VideoFrame`) of the transfer
    // list are transferred: buffers are copied, which keeps the Dart views on
    // the sending side usable.
    _post(encodeWorkerMessage(data), workerMessageTransfers(transfers));
  }

  /// Removes every listener installed through this port.
  void close() {
    if (_closed) return;
    _closed = true;
    for (final (type, listener) in _listeners) {
      _target.removeEventListener(type, listener);
    }
    _listeners.clear();
  }
}

/// A dedicated Web Worker running the Dart PDF worker script.
class WebWorkerHandle {
  WebWorkerHandle(String src, {void Function(Object error)? onError})
      : _worker = web.Worker(src.toJS) {
    port = JSMessagePortComObj(_worker, (message, transfer) {
      if (transfer == null) {
        _worker.postMessage(message);
      } else {
        _worker.postMessage(message, transfer);
      }
    });
    _errorListener = ((web.Event event) {
      final message = event.isA<web.ErrorEvent>()
          ? (event as web.ErrorEvent).message
          : 'Unable to load the PDF worker "$src".';
      onError?.call(StateError(message));
    }).toJS;
    _worker.addEventListener('error', _errorListener);
  }

  final web.Worker _worker;
  late final JSMessagePortComObj port;
  late final JSFunction _errorListener;

  void terminate() {
    _worker.removeEventListener('error', _errorListener);
    port.close();
    _worker.terminate();
  }
}

/// Creates a dedicated worker for [src].
WebWorkerHandle createWebWorker(
  String src, {
  void Function(Object error)? onError,
}) =>
    WebWorkerHandle(src, onError: onError);

/// Returns the port of the worker global scope this code runs in.
JSMessagePortComObj workerGlobalScopePort() {
  final scope = globalContext as web.DedicatedWorkerGlobalScope;
  return JSMessagePortComObj(scope, (message, transfer) {
    if (transfer == null) {
      scope.postMessage(message);
    } else {
      scope.postMessage(message, transfer);
    }
  });
}

/// Whether this code runs inside a dedicated worker.
bool get isWorkerGlobalScope =>
    globalContext.isA<web.DedicatedWorkerGlobalScope>();
