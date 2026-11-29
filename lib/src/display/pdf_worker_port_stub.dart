// Copyright 2026. Apache License 2.0.

/// Platforms without Web Workers: [PDFWorker] always uses a fake worker.
library;

import '../shared/message_handler.dart';

/// Whether dedicated Web Workers can be created on this platform.
const bool supportsWebWorkers = false;

/// Placeholder for the web implementation; never instantiated.
abstract class WebWorkerHandle {
  ComObj get port;

  void terminate();
}

WebWorkerHandle createWebWorker(
  String src, {
  void Function(Object error)? onError,
}) =>
    throw UnsupportedError('Web Workers are not available on this platform.');

ComObj workerGlobalScopePort() =>
    throw UnsupportedError('Not running inside a Web Worker.');

bool get isWorkerGlobalScope => false;
