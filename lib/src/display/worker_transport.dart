// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of the `WorkerTransport` class of pdf.js `display/api.js`: the
/// main-thread side of the per-document worker protocol.
library;

import 'dart:async';
import 'dart:typed_data';

import '../core/document.dart' show PageOperatorList;
import '../core/operator_list.dart';
import '../shared/message_handler.dart';
import 'binary_data_loader_stub.dart' show BinaryDataFetch;
import 'debugger_hooks.dart' show PDFBugGlobals;
// The DOM `FontLoader` in browser builds; the VM build only keeps the
// platform-neutral `FontFaceObject`.
import 'font_face_object.dart' if (dart.library.js_interop) 'font_loader.dart';
import 'obj_bin_transform_display.dart' show FontPathInfo, PatternInfo;
import 'pdf_objects.dart';
import 'pdf_worker.dart';

/// Page properties returned by the worker for `GetPage`.
class WorkerPageInfo {
  WorkerPageInfo._({
    required this.rotate,
    required this.ref,
    required this.refStr,
    required this.userUnit,
    required this.view,
  });

  factory WorkerPageInfo.fromMessage(Map<String, dynamic> data) {
    final view = data['view'];
    return WorkerPageInfo._(
      rotate: (data['rotate'] as num?)?.toInt() ?? 0,
      ref: data['ref'],
      refStr: data['refStr'] as String?,
      userUnit: (data['userUnit'] as num?)?.toDouble() ?? 1,
      view: view is List
          ? List<num>.unmodifiable(view.cast<num>())
          : const <num>[0, 0, 612, 792],
    );
  }

  final int rotate;

  /// The page reference: a core `Ref` with the fake worker, `{num, gen}`
  /// after a structured clone (as in pdf.js).
  final Object? ref;
  final String? refStr;
  final double userUnit;
  final List<num> view;
}

/// Document properties returned by the worker for `Ready`.
class WorkerDocumentInfo {
  WorkerDocumentInfo._(this.numPages, this.fingerprints, this.htmlForXfa);

  factory WorkerDocumentInfo.fromMessage(Map<String, dynamic> data) {
    final fingerprints = data['fingerprints'];
    return WorkerDocumentInfo._(
      (data['numPages'] as num).toInt(),
      fingerprints is List
          ? List<String?>.unmodifiable(fingerprints.cast<String?>())
          : const <String?>[null, null],
      data['htmlForXfa'],
    );
  }

  final int numPages;
  final List<String?> fingerprints;
  final Object? htmlForXfa;
}

class WorkerTransport {
  WorkerTransport({
    required this.messageHandler,
    required this.worker,
    required this.docId,
    this.ownsWorker = false,
    this.fetchBinaryData,
    this.pdfBug = false,
  }) {
    _setupMessageHandler();
  }

  final MessageHandler messageHandler;
  final PDFWorker worker;
  final String docId;

  /// Whether [worker] was created for this document and must be destroyed
  /// with it.
  final bool ownsWorker;

  /// Answers the worker's `FetchBinaryData` requests (built-in CMaps and
  /// standard font data), like `binaryDataFactory` in pdf.js.
  final BinaryDataFetch? fetchBinaryData;

  /// Enables the hooks of the debugging tools (the `pdfBug` API parameter):
  /// the loaded fonts are reported to [PDFBugGlobals.fontInspector].
  final bool pdfBug;

  /// Objects shared by all the pages of the document (fonts, ...).
  final PDFObjects commonObjs = PDFObjects();

  /// Attaches the embedded fonts to the document.
  final FontLoader fontLoader = FontLoader();
  final Map<int, PDFObjects> _pageObjs = {};
  final Map<String, bool> _transparency = {};

  /// Whether the page content uses blend modes (from `StartRenderPage`), so
  /// that it must be rendered on a transparent backdrop.
  bool transparencyFor(int pageIndex, Object? cacheKey) =>
      _transparency['$pageIndex:$cacheKey'] ?? false;
  bool _destroyed = false;
  Future<void>? _destroyFuture;

  bool get destroyed => _destroyed;

  /// Objects private to the page at [pageIndex] (images, ...).
  PDFObjects pageObjs(int pageIndex) =>
      _pageObjs.putIfAbsent(pageIndex, PDFObjects.new);

  void _setupMessageHandler() {
    messageHandler.on('commonobj', (dynamic data) {
      if (_destroyed) {
        return null; // Ignore any pending requests if the worker was terminated.
      }
      final values = data as List<dynamic>;
      final id = values[0] as String;
      final type = values[1] as String;
      final exportedData = values.length > 2 ? values[2] : null;
      if (commonObjs.has(id)) {
        return null;
      }
      switch (type) {
        case 'Font':
          final fontData = exportedData is Map
              ? Map<String, dynamic>.from(exportedData)
              : <String, dynamic>{};
          if (fontData.containsKey('error')) {
            final exportedError = fontData['error'];
            print('Warning: Error during font loading: $exportedError');
            commonObjs.resolve(id, exportedError);
            break;
          }

          final inspectFont =
              pdfBug && (PDFBugGlobals.fontInspector?.enabled ?? false)
                  ? (FontFaceObject font, [String? url]) =>
                      PDFBugGlobals.fontInspector?.fontAdded(font, url)
                  : null;
          final font = FontFaceObject(fontData, inspectFont: inspectFont);

          fontLoader
              .bind(font)
              .catchError(
                (Object _) =>
                    messageHandler.sendWithPromise('FontFallback', {'id': id}),
              )
              .whenComplete(() {
            if (!font.fontExtraProperties) {
              // Immediately release the `font.data` property once the font
              // has been attached to the DOM, since it's no longer needed,
              // rather than waiting for a `PDFDocumentProxy.cleanup` call.
              // Since `font.data` could be very large, e.g. in some cases
              // multiple megabytes, this will help reduce memory usage.
              font.clearData();
            }
            if (!_destroyed && !commonObjs.has(id)) {
              commonObjs.resolve(id, font);
            }
          });
        case 'CopyLocalImage':
          final imageRef = (exportedData as Map)['imageRef'];
          for (final objs in _pageObjs.values) {
            for (final entry in objs.entries) {
              final value = entry.value;
              if (value is Map && value['ref'] == imageRef) {
                commonObjs.resolve(id, value);
                return null;
              }
            }
          }
        case 'FontPath':
          commonObjs.resolve(
            id,
            exportedData is ByteBuffer
                ? FontPathInfo(exportedData)
                : exportedData,
          );
        case 'Image':
          commonObjs.resolve(id, exportedData);
        case 'Pattern':
          // Shading patterns are compiled into a binary `PatternInfo` by the
          // worker (see `compilePatternInfo`).
          commonObjs.resolve(
            id,
            exportedData is ByteBuffer
                ? PatternInfo(exportedData).getIR()
                : exportedData,
          );
        default:
          throw StateError('Got unknown common object type $type');
      }
      return null;
    });

    messageHandler.on('obj', (dynamic data) {
      if (_destroyed) {
        return null;
      }
      final values = data as List<dynamic>;
      final id = values[0] as String;
      final pageIndex = (values[1] as num).toInt();
      final type = values[2] as String;
      final imageData = values.length > 3 ? values[3] : null;
      final objs = pageObjs(pageIndex);
      if (objs.has(id)) {
        return null;
      }
      switch (type) {
        case 'Image':
        case 'Pattern':
          objs.resolve(id, imageData);
        default:
          throw StateError('Got unknown object type $type');
      }
      return null;
    });

    messageHandler.on('FetchBinaryData', (dynamic data) async {
      if (_destroyed) {
        throw StateError('Worker was destroyed.');
      }
      final fetch = fetchBinaryData;
      if (fetch == null) {
        throw StateError(
          '`BinaryDataFactory` not initialized, see the `cMapUrl` and '
          '`standardFontDataUrl` parameters.',
        );
      }
      final values = Map<String, dynamic>.from(data as Map);
      return fetch(values['kind'] as String, values['filename'] as String);
    });

    messageHandler.on('StartRenderPage', (dynamic data) {
      if (_destroyed) return null;
      final values = Map<String, dynamic>.from(data as Map);
      _transparency['${values['pageIndex']}:${values['cacheKey']}'] =
          values['transparency'] == true;
      return null;
    });

    messageHandler.on('DocProgress', (_) => null);
    messageHandler.on('UnsupportedFeature', (_) => null);
  }

  /// Waits for the worker to parse the document.
  Future<WorkerDocumentInfo> ready() async {
    final data = await messageHandler.sendWithPromise('Ready', null);
    return WorkerDocumentInfo.fromMessage(Map<String, dynamic>.from(data));
  }

  Future<WorkerPageInfo> getPage(int pageIndex) async {
    final data = await messageHandler.sendWithPromise(
      'GetPage',
      <String, dynamic>{'pageIndex': pageIndex},
    );
    return WorkerPageInfo.fromMessage(Map<String, dynamic>.from(data));
  }

  /// Returns `[info, metadata, hasStructTree]` as sent by `GetMetadata`.
  Future<List<dynamic>> getMetadata() async {
    final data = await messageHandler.sendWithPromise('GetMetadata', null);
    return List<dynamic>.from(data as List);
  }

  /// Streams the operator list of a page and assembles it.
  Future<OperatorList> getOperatorList(
    int pageIndex, {
    int intent = 0,
    Object? cacheKey,
    Object? annotationStorage,
    Object? modifiedIds,
  }) async {
    // `PageOperatorList` carries `separateAnnots` (annotations rendered in the
    // annotation layer or in their own canvas), like pdf.js' intent state.
    final operatorList = PageOperatorList(intent);
    final stream = messageHandler.sendWithStream(
      'GetOperatorList',
      <String, dynamic>{
        'pageIndex': pageIndex,
        'intent': intent,
        'cacheKey': cacheKey,
        'annotationStorage': annotationStorage,
        'modifiedIds': modifiedIds,
      },
      null,
    );
    await for (final chunk in stream) {
      final data = chunk as Map;
      final separateAnnots = data['separateAnnots'];
      if (separateAnnots is Map) {
        operatorList.separateAnnots = Map<String, bool>.from(separateAnnots);
      }
      final fnArray = data['fnArray'] as List;
      final argsArray = data['argsArray'] as List;
      for (var i = 0; i < fnArray.length; i++) {
        operatorList.fnArray.add((fnArray[i] as num).toInt());
        operatorList.argsArray.add(argsArray[i]);
      }
      // Keep reading until the worker closes the stream, as pdf.js does:
      // cancelling the subscription after `lastChunk` would wait for a
      // cancellation acknowledgement that a closed sink never sends.
    }
    return operatorList;
  }

  /// The annotations data of a page (see `Page.getAnnotationsData` in the
  /// core), for the rendering [intent] (a `RenderingIntentFlag` value).
  Future<List<Map<String, dynamic>>> getAnnotations(
    int pageIndex,
    int intent,
  ) async {
    final data = await messageHandler.sendWithPromise(
      'GetAnnotations',
      <String, dynamic>{'pageIndex': pageIndex, 'intent': intent},
    );
    return <Map<String, dynamic>>[
      for (final annotation in data as List)
        Map<String, dynamic>.from(annotation as Map),
    ];
  }

  static const int _textContentChunkSize = 100;

  /// Streams the text content of a page and merges its chunks.
  Future<Map<String, dynamic>> getTextContent(
    int pageIndex, {
    bool includeMarkedContent = false,
    bool disableNormalization = false,
    bool normalizeWhitespace = false,
  }) async {
    final items = <dynamic>[];
    final styles = <String, dynamic>{};
    String? lang;
    final stream = messageHandler.sendWithStream(
      'GetTextContent',
      <String, dynamic>{
        'pageIndex': pageIndex,
        'includeMarkedContent': includeMarkedContent,
        'disableNormalization': disableNormalization,
        'normalizeWhitespace': normalizeWhitespace,
      },
      // `TEXT_CONTENT_CHUNK_SIZE` of pdf.js: the worker may enqueue up to 100
      // text items before waiting for the next pull (the size of a chunk is
      // the number of its items).
      <String, dynamic>{'highWaterMark': _textContentChunkSize},
    );
    await for (final chunk in stream) {
      final value = Map<String, dynamic>.from(chunk as Map);
      lang ??= value['lang'] as String?;
      if (value['styles'] is Map) {
        styles.addAll(Map<String, dynamic>.from(value['styles'] as Map));
      }
      items.addAll(value['items'] as List? ?? const []);
    }
    return <String, dynamic>{
      'items': items,
      'styles': styles,
      'lang': lang,
    };
  }

  /// The raw data of the document (`GetData` message).
  Future<Uint8List> getData() async {
    final data = await messageHandler.sendWithPromise('GetData', null);
    return _toBytes(data) ?? Uint8List(0);
  }

  /// Asks the worker to save the document with the serialized annotation
  /// storage [annotationStorage] (`SaveDocument` message) and resolves with
  /// the full data of the saved document.
  ///
  /// pdf.js structured-clones the message; since the in-process transport
  /// shares the Dart values, the (mutable) storage maps are copied here so
  /// that the worker can't alter the display-side storage.
  Future<Uint8List> saveDocument({
    required bool isPureXfa,
    required int numPages,
    Object? annotationStorage,
    String? filename,
  }) async {
    final data = await messageHandler.sendWithPromise(
      'SaveDocument',
      <String, dynamic>{
        'isPureXfa': isPureXfa,
        'numPages': numPages,
        'annotationStorage': _cloneMessageValue(annotationStorage),
        'filename': filename,
      },
    );
    return _toBytes(data) ?? Uint8List(0);
  }

  static Uint8List? _toBytes(Object? data) => switch (data) {
        final Uint8List bytes => bytes,
        final ByteBuffer buffer => Uint8List.view(buffer),
        final List<dynamic> list => Uint8List.fromList(list.cast<int>()),
        _ => null,
      };

  /// Deep copies the maps and lists of a message value, like the structured
  /// clone of `postMessage` (other values are shared).
  static Object? _cloneMessageValue(Object? value) => switch (value) {
        final Map<dynamic, dynamic> map => <String, dynamic>{
            for (final entry in map.entries)
              '${entry.key}': _cloneMessageValue(entry.value),
          },
        final TypedData data => data,
        // A list of plain values keeps its element type (e.g. `List<double>`).
        final List<dynamic> list
            when !list.any((item) => item is Map || item is List) =>
          list.toList(),
        final List<dynamic> list => <dynamic>[
            for (final item in list) _cloneMessageValue(item),
          ],
        _ => value,
      };

  /// Asks the worker to build a new PDF from the pages described by
  /// [pageInfos] (`ExtractPages` message); resolves with `null` on failure.
  Future<Uint8List?> extractPages(
    List<Map<String, dynamic>> pageInfos, {
    Object? annotationStorage,
  }) async {
    final params = <String, dynamic>{'pageInfos': pageInfos};
    if (annotationStorage != null) {
      params['annotationStorage'] = annotationStorage;
    }
    final data = await messageHandler.sendWithPromise('ExtractPages', params);
    return switch (data) {
      final Uint8List bytes => bytes,
      final ByteBuffer buffer => Uint8List.view(buffer),
      final List<dynamic> list => Uint8List.fromList(list.cast<int>()),
      _ => null,
    };
  }

  Future<void> startCleanup({bool keepLoadedFonts = false}) async {
    await messageHandler.sendWithPromise('Cleanup', null);
    if (_destroyed) {
      return; // No need to manually clean-up when destruction has started.
    }
    for (final objs in _pageObjs.values) {
      objs.clear();
    }
    _pageObjs.clear();
    if (!keepLoadedFonts) {
      commonObjs.clear();
      fontLoader.clear();
    }
  }

  Future<void> destroy() {
    return _destroyFuture ??= _destroy();
  }

  Future<void> _destroy() async {
    _destroyed = true;
    try {
      await messageHandler.sendWithPromise('Terminate', null);
    } catch (_) {
      // The worker may already be gone.
    }
    commonObjs.clear();
    fontLoader.clear();
    for (final objs in _pageObjs.values) {
      objs.clear();
    }
    _pageObjs.clear();
    messageHandler.destroy();
    if (ownsWorker) {
      worker.destroy();
    }
  }
}
