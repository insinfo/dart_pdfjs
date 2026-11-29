// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:async';
import 'dart:typed_data';

import '../shared/message_handler.dart';
import '../shared/util.dart';
import 'annotation.dart'
    show
        AnnotationFactory,
        AnnotationGlobals,
        AnnotationStorageMap,
        getNewAnnotationsMap;
import 'base_stream.dart';
import 'core_utils.dart';
import 'document.dart';
import 'metadata_parser.dart' show MetadataSerializable;
import 'editor/pdf_editor.dart';
import 'pdf_manager.dart';
import 'primitives.dart';
import 'stream.dart';
import 'struct_tree.dart';
import 'writer.dart';
import 'xref.dart';

/// A cancellable unit of work owned by a document worker.
class WorkerTask {
  WorkerTask(this.name);

  final String name;
  bool terminated = false;
  final Completer<void> _completer = Completer<void>();

  Future<void> get finished => _completer.future;
  bool get finishedSuccessfully => _completer.isCompleted && !terminated;

  void finish() {
    if (!_completer.isCompleted) _completer.complete();
  }

  void terminate() {
    terminated = true;
  }

  void ensureNotTerminated() {
    if (terminated) throw StateError('Worker task "$name" was terminated');
  }
}

typedef PdfManagerFactory = FutureOr<BasePdfManager> Function(
  Map<String, dynamic> parameters,
);

/// The per-document portion of the PDF worker protocol.
///
/// Keeping this object independent from isolates makes the complete message
/// protocol usable by browsers, isolates and deterministic unit tests alike.
class WorkerDocumentHandler {
  WorkerDocumentHandler({
    required this.docId,
    required this.handler,
    required this.pdfManager,
  });

  final String docId;
  final MessageHandler handler;
  final BasePdfManager pdfManager;
  final Set<WorkerTask> _tasks = <WorkerTask>{};
  bool _terminated = false;
  bool _registered = false;

  bool get terminated => _terminated;
  int get activeTaskCount => _tasks.length;
  Iterable<WorkerTask> get activeTasks => List.unmodifiable(_tasks);

  void ensureNotTerminated() {
    if (_terminated) throw StateError('Worker was terminated');
  }

  WorkerTask startTask(String name) {
    ensureNotTerminated();
    final task = WorkerTask(name);
    _tasks.add(task);
    return task;
  }

  void finishTask(WorkerTask task) {
    task.finish();
    _tasks.remove(task);
  }

  Future<T> runTask<T>(
      String name, FutureOr<T> Function(WorkerTask) body) async {
    final task = startTask(name);
    try {
      final result = await body(task);
      task.ensureNotTerminated();
      return result;
    } finally {
      finishTask(task);
    }
  }

  Future<Map<String, dynamic>> loadDocument({bool recoveryMode = false}) async {
    ensureNotTerminated();
    await pdfManager.ensureDoc('checkHeader');
    await pdfManager.ensureDoc('parseStartXRef');
    await pdfManager.ensureDoc('parse', [recoveryMode]);
    await pdfManager.ensureDoc('checkFirstPage', [recoveryMode]);
    await pdfManager.ensureDoc('checkLastPage', [recoveryMode]);
    final isPureXfa = await pdfManager.ensureDoc('isPureXfa') == true;
    if (isPureXfa) {
      await runTask<void>('loadXfaResources', (task) async {
        await pdfManager.ensureDoc('loadXfaResources', [handler, task]);
      });
    }
    final numPages = await pdfManager.ensureDoc('numPages');
    final fingerprints = await pdfManager.ensureDoc('fingerprints');
    return <String, dynamic>{
      'numPages': numPages,
      'fingerprints': fingerprints,
      'htmlForXfa': isPureXfa ? await pdfManager.ensureDoc('htmlForXfa') : null,
    };
  }

  /// Installs all actions understood by the display-side transport.
  void registerActions() {
    if (_registered) return;
    _registered = true;

    handler.on('Ready', (_) async {
      ensureNotTerminated();
      try {
        return await loadDocument();
      } on PasswordException {
        rethrow;
      } on AbortException {
        rethrow;
      } catch (_) {
        // As in pdf.js, a document that can't be parsed normally (e.g. a
        // broken XRef table) is loaded again in recovery mode.
        ensureNotTerminated();
        return loadDocument(recoveryMode: true);
      }
    });
    handler.on('UpdatePassword', (dynamic password) {
      ensureNotTerminated();
      // The next `Ready` request parses the document again with it.
      pdfManager.updatePassword(password as String);
      return null;
    });
    handler.on('GetPage', _getPage);
    handler.on('GetPageIndex', (dynamic data) {
      ensureNotTerminated();
      final map = _map(data);
      return pdfManager.ensureCatalog(
        'getPageIndex',
        [Ref.get(_int(map['num']), _int(map['gen']))],
      );
    });
    _catalogAction('GetDestinations', 'destinations');
    _catalogAction('GetDestination', 'getDestination', argument: 'id');
    _catalogAction('GetPageLabels', 'pageLabels');
    _catalogAction('GetPageLayout', 'pageLayout');
    _catalogAction('GetPageMode', 'pageMode');
    _catalogAction('GetViewerPreferences', 'viewerPreferences');
    _catalogAction('GetOpenAction', 'openAction');
    _catalogAction('GetAttachments', 'attachments');
    _catalogAction('GetDocJSActions', 'jsActions');
    _catalogAction('GetOutline', 'documentOutline');
    _catalogAction('GetOptionalContentConfig', 'optionalContentConfig');
    _catalogAction('GetPermissions', 'permissions');
    _catalogAction('GetMarkInfo', 'markInfo');

    handler.on('GetPageJSActions', (dynamic data) async {
      ensureNotTerminated();
      final page = await pdfManager.getPage(_pageIndex(data));
      return pdfManager.ensure(page, 'jsActions');
    });
    handler.on('GetMetadata', (_) async {
      ensureNotTerminated();
      final metadata = await pdfManager.ensureCatalog('metadata');
      return <dynamic>[
        await pdfManager.ensureDoc('documentInfo'),
        // What the structured clone of pdf.js' plain object would give.
        metadata is MetadataSerializable
            ? <String, dynamic>{
                'parsedData': metadata.parsedData,
                'rawData': metadata.rawData,
              }
            : metadata,
        await pdfManager.ensureCatalog('hasStructTree'),
      ];
    });
    handler.on('GetData', (_) async {
      ensureNotTerminated();
      final stream = await pdfManager.requestLoadedStream();
      stream.reset();
      return Uint8List.fromList(stream.getBytes());
    });
    handler.on('GetFieldObjects', (_) async {
      ensureNotTerminated();
      final fields = await pdfManager.ensureDoc('fieldObjects');
      return fields is Map ? fields['allFields'] : fields;
    });
    _documentAction('HasJSActions', 'hasJSActions');
    _documentAction('GetCalculationOrderIds', 'calculationOrderIds');
    handler.on('SaveDocument', _saveDocument);
    handler.on('ExtractPages', _extractPages);
    handler.on('GetOperatorList', _getOperatorList);
    handler.on('GetTextContent', _getTextContent);
    handler.on('GetAnnotationsByType', (dynamic data) async {
      ensureNotTerminated();
      final values = _map(data);
      final types = values['types'] is Iterable
          ? <int?>{
              for (final type in values['types'] as Iterable)
                (type as num?)?.toInt(),
            }
          : null;
      final skip = values['pageIndexesToSkip'] is Iterable
          ? <int>{
              for (final index in values['pageIndexesToSkip'] as Iterable)
                (index as num).toInt(),
            }
          : null;
      final numPages = (await pdfManager.ensureDoc('numPages') as num).toInt();
      final annotationGlobals = await pdfManager.ensureDoc('annotationGlobals');
      if (annotationGlobals is! AnnotationGlobals) {
        return null;
      }
      final pagePromises = <Future<void>>[];
      final annotationPromises = <Future<Map<String, dynamic>?>>[];
      WorkerTask? task;
      try {
        for (var i = 0; i < numPages; i++) {
          if (skip?.contains(i) ?? false) {
            continue;
          }
          final currentTask = task ??= startTask('GetAnnotationsByType');
          pagePromises.add(() async {
            final page = await pdfManager.getPage(i);
            if (page is Page) {
              await page.collectAnnotationsByType(
                handler,
                currentTask,
                types,
                annotationPromises,
                annotationGlobals,
              );
            }
          }());
        }
        await Future.wait(pagePromises);
        final annotations = await Future.wait(annotationPromises);
        return annotations.whereType<Map<String, dynamic>>().toList();
      } finally {
        if (task != null) {
          finishTask(task);
        }
      }
    });
    handler.on('GetAnnotations', (dynamic data) {
      ensureNotTerminated();
      final values = _map(data);
      final index = _pageIndex(values);
      return runTask<dynamic>('GetAnnotations: page $index', (task) async {
        final page = await pdfManager.getPage(index) as Page;
        return page.getAnnotationsData(handler, task, _int(values['intent']));
      });
    });
    handler.on('GetStructTree', (dynamic data) async {
      ensureNotTerminated();
      final page = await pdfManager.getPage(_pageIndex(data));
      return pdfManager.ensure(page, 'getStructTree');
    });
    handler.on('FontFallback', (dynamic data) {
      ensureNotTerminated();
      return pdfManager.fontFallback(_map(data)['id'], handler);
    });
    handler.on('Cleanup', (dynamic data) {
      ensureNotTerminated();
      return pdfManager.cleanup(_map(data)['manuallyTriggered'] == true);
    });
    handler.on('Terminate', (_) => terminate());
  }

  void _catalogAction(String action, String property, {String? argument}) {
    handler.on(action, (dynamic data) {
      ensureNotTerminated();
      final args = argument == null ? null : <dynamic>[_map(data)[argument]];
      return pdfManager.ensureCatalog(property, args);
    });
  }

  void _documentAction(String action, String property) {
    handler.on(action, (_) {
      ensureNotTerminated();
      return pdfManager.ensureDoc(property);
    });
  }

  /// The `SaveDocument` action: writes the values of the annotation storage
  /// (form fields, new/edited annotations, XFA data) in an incremental update
  /// appended to the original data and resolves with the whole new file.
  ///
  /// Unlike pdf.js, where the editor annotations are first written and the
  /// pages saved concurrently, the work is started in the same order but the
  /// futures resolve on the single Dart event loop; the produced document is
  /// the same.
  Future<Uint8List> _saveDocument(dynamic data) async {
    ensureNotTerminated();
    final values = _map(data);
    final isPureXfa = values['isPureXfa'] == true;
    final numPages = _int(values['numPages']);
    final rawStorage = values['annotationStorage'];
    final AnnotationStorageMap? annotationStorage = rawStorage is Map
        ? (rawStorage is AnnotationStorageMap
            ? rawStorage
            : rawStorage.cast<String, dynamic>())
        : null;
    final filename = values['filename'] as String?;

    final globalResults = await Future.wait<dynamic>([
      pdfManager.requestLoadedStream(),
      pdfManager.ensureCatalog('acroForm'),
      pdfManager.ensureCatalog('acroFormRef'),
      pdfManager.ensureDoc('startXRef'),
      pdfManager.ensureDoc('xref'),
      pdfManager.ensureCatalog('structTreeRoot'),
    ]);
    final changes = RefSetCache();
    final promises = <Future<dynamic>>[];

    final newAnnotationsByPage =
        !isPureXfa ? getNewAnnotationsMap(annotationStorage) : null;
    final stream = globalResults[0] as BaseStream;
    final acroForm = globalResults[1];
    final acroFormRef = globalResults[2] as Ref?;
    final startXRef = globalResults[3] as int?;
    final xref = globalResults[4] as XRef;
    final rootStructTree = globalResults[5];
    final catalogRef = xref.trailer?.getRaw('Root');

    // Upstream uses `undefined` (no struct tree update), `null` (create a new
    // struct tree) and a `StructTreeRoot` (update the existing one).
    var createStructTree = false;
    StructTreeRoot? structTreeRoot;

    try {
      if (newAnnotationsByPage != null) {
        if (rootStructTree is! StructTreeRoot) {
          if (await StructTreeRoot.canCreateStructureTree(
            catalogRef: catalogRef,
            pdfManager: pdfManager,
            newAnnotationsByPage: newAnnotationsByPage,
          )) {
            createStructTree = true;
          }
        } else if (await rootStructTree.canUpdateStructTree(
          pdfManager: pdfManager,
          newAnnotationsByPage: newAnnotationsByPage,
        )) {
          structTreeRoot = rootStructTree;
        }

        final imagePromises = AnnotationFactory.generateImages(
          [
            for (final value in annotationStorage!.values)
              if (value is Map) value.cast<String, dynamic>(),
          ],
          xref,
          pdfManager.evaluatorOptions['isOffscreenCanvasSupported'] == true,
        );
        final newAnnotationPromises =
            !createStructTree && structTreeRoot == null
                ? promises
                : <Future<dynamic>>[];
        for (final entry in newAnnotationsByPage.entries) {
          final pageIndex = entry.key;
          final annotations = entry.value;
          newAnnotationPromises.add(
            runTask<void>('Save (editor): page $pageIndex', (task) async {
              final page = await pdfManager.getPage(pageIndex) as Page;
              await page.saveNewAnnotations(
                handler,
                task,
                annotations,
                imagePromises,
                changes,
              );
            }),
          );
        }
        if (createStructTree) {
          // No structTreeRoot exists, so we need to create one.
          promises.add(
            Future.wait(newAnnotationPromises).then((_) async {
              await StructTreeRoot.createStructureTree(
                newAnnotationsByPage: newAnnotationsByPage,
                xref: xref,
                catalogRef: catalogRef,
                pdfManager: pdfManager,
                changes: changes,
              );
            }),
          );
        } else if (structTreeRoot != null) {
          final root = structTreeRoot;
          promises.add(
            Future.wait(newAnnotationPromises).then((_) async {
              await root.updateStructureTree(
                newAnnotationsByPage: newAnnotationsByPage,
                pdfManager: pdfManager,
                changes: changes,
              );
            }),
          );
        }
      }

      if (isPureXfa) {
        promises.add(
          pdfManager.ensureDoc('serializeXfaData', [annotationStorage]),
        );
      } else {
        for (var pageIndex = 0; pageIndex < numPages; pageIndex++) {
          promises.add(
            runTask<void>('Save: page $pageIndex', (task) async {
              final page = await pdfManager.getPage(pageIndex) as Page;
              await page.save(handler, task, annotationStorage, changes);
            }),
          );
        }
      }
      final refs = await Future.wait(promises);

      String? xfaData;
      if (isPureXfa) {
        xfaData = refs[0] as String?;
        if (xfaData == null) {
          return _streamBytes(stream);
        }
      } else if (changes.size == 0) {
        // No new refs so just return the initial bytes
        return _streamBytes(stream);
      }

      final needAppearances = acroFormRef != null &&
          acroForm is Dict &&
          changes.values
              .any((ref) => ref is Map && ref['needAppearances'] == true);

      final xfa = (acroForm is Dict ? acroForm.get('XFA') : null);
      Ref? xfaDatasetsRef;
      var hasXfaDatasetsEntry = false;
      if (xfa is List) {
        for (var i = 0, ii = xfa.length; i < ii; i += 2) {
          if (xfa[i] == 'datasets') {
            final ref = i + 1 < ii ? xfa[i + 1] : null;
            xfaDatasetsRef = ref is Ref ? ref : null;
            hasXfaDatasetsEntry = true;
          }
        }
        xfaDatasetsRef ??= xref.getNewTemporaryRef();
      } else if (xfa != null) {
        // TODO: Support XFA streams.
        warn('Unsupported XFA type.');
      }

      XRefInfo? newXrefInfo;
      final trailer = xref.trailer;
      if (trailer != null) {
        // Get string info from Info in order to compute fileId.
        final infoMap = <String, String>{};
        final xrefInfo = trailer.get('Info');
        if (xrefInfo is Dict) {
          for (final key in xrefInfo.getKeys()) {
            final value = xrefInfo.get(key);
            if (value is String) {
              infoMap[key] = stringToPDFString(value);
            }
          }
        }

        final encryptRef = trailer.getRaw('Encrypt');
        final infoRef = trailer.getRaw('Info');
        final fileIds = trailer.get('ID');
        newXrefInfo = XRefInfo(
          rootRef: catalogRef is Ref ? catalogRef : null,
          encryptRef:
              encryptRef is Ref || encryptRef is Dict ? encryptRef : null,
          newRef: xref.getNewTemporaryRef(),
          infoRef: infoRef is Ref ? infoRef : null,
          infoMap: infoMap,
          fileIds: fileIds is List ? fileIds : null,
          startXRef: startXRef,
          filename: filename,
        );
      }

      return await incrementalUpdate(
        originalData: _streamBytes(stream),
        // Upstream passes an empty object when there's no trailer, which
        // can't be written anyway.
        xrefInfo: newXrefInfo ?? XRefInfo(newRef: xref.getNewTemporaryRef()),
        changes: changes,
        xref: xref,
        hasXfa: xfa != null,
        xfaDatasetsRef: xfaDatasetsRef,
        hasXfaDatasetsEntry: hasXfaDatasetsEntry,
        needAppearances: needAppearances,
        acroFormRef: acroFormRef,
        acroForm: acroForm is Dict ? acroForm : null,
        xfaData: xfaData,
        // Use the same kind of XRef as the previous one.
        useXrefStream: isDict(xref.topDict, 'XRef'),
      );
    } finally {
      xref.resetNewTemporaryRef();
    }
  }

  /// The whole data of the document (`stream.bytes` in pdf.js).
  static Uint8List _streamBytes(BaseStream stream) {
    if (stream is Stream) {
      return stream.bytes;
    }
    stream.reset();
    return Uint8List.fromList(stream.getBytes());
  }

  /// The `ExtractPages` action: builds a new PDF from pages of this document
  /// and/or of other documents (given as bytes), see [PDFEditor].
  Future<Uint8List?> _extractPages(dynamic data) async {
    ensureNotTerminated();
    final values = _map(data);
    final Object? rawPageInfos = values['pageInfos'];
    if (rawPageInfos == null) {
      warn('extractPages: nothing to extract.');
      return null;
    }
    final infos = rawPageInfos is List ? rawPageInfos : <dynamic>[rawPageInfos];
    final annotationStorage = values['annotationStorage'] is Map
        ? Map<String, dynamic>.from(values['annotationStorage'] as Map)
        : null;
    var newDocumentId = 0;
    final pageInfos = <PageInfo>[];
    for (final rawPageInfo in infos) {
      final pageInfo = _map(rawPageInfo);
      final Object? source = pageInfo['document'];
      PDFDocument? document;
      if (source == null) {
        final current = pdfManager.pdfDocument;
        document = current is PDFDocument ? current : null;
      } else if (source is Uint8List || source is ByteBuffer) {
        document = await _loadExtractPagesDocument(
          source,
          docId: '${docId}_extractPages_${newDocumentId++}',
          password: pageInfo['password']?.toString(),
        );
      } else {
        warn('extractPages: invalid document.');
      }
      pageInfos.add(PageInfo(
        document: document,
        includePages: _pageList(pageInfo['includePages']),
        excludePages: _pageList(pageInfo['excludePages']),
        pageIndices: pageInfo['pageIndices'] is List
            ? [for (final i in pageInfo['pageIndices'] as List) _int(i)]
            : null,
        insertAfter: pageInfo['insertAfter'] is num
            ? _int(pageInfo['insertAfter'])
            : null,
      ));
    }
    WorkerTask? task;
    try {
      final pdfEditor = PDFEditor();
      task = startTask('ExtractPages: ${pageInfos.length} page(s)');
      return await pdfEditor.extractPages(
        pageInfos,
        annotationStorage,
        handler,
        task,
      );
    } catch (reason) {
      warn('extractPages: $reason');
      return null;
    } finally {
      if (task != null) {
        finishTask(task);
      }
    }
  }

  /// Loads one of the documents given to `ExtractPages`; returns `null` when
  /// it can't be used.
  Future<PDFDocument?> _loadExtractPagesDocument(
    Object source, {
    required String docId,
    String? password,
  }) async {
    final manager = LocalPdfManager(
      source: source,
      docId: docId,
      handler: handler,
      password: password,
      evaluatorOptions: Map<String, dynamic>.of(pdfManager.evaluatorOptions),
    );
    final document = PDFDocument(manager, manager.stream);
    manager.pdfDocument = document;
    var recoveryMode = false;
    var isValid = true;
    while (true) {
      try {
        await manager.requestLoadedStream();
        await manager.ensureDoc('checkHeader');
        await manager.ensureDoc('parseStartXRef');
        await manager.ensureDoc('parse', [recoveryMode]);
        break;
      } catch (e) {
        if (e is XRefParseException) {
          if (recoveryMode == false) {
            recoveryMode = true;
            continue;
          } else {
            isValid = false;
            warn('extractPages: XRefParseException.');
          }
        } else if (e is PasswordException) {
          final task = startTask('PasswordException: response ${e.code}');
          try {
            final response = await handler.sendWithPromise(
              'PasswordRequest',
              <String, dynamic>{
                'name': e.name,
                'message': e.message,
                'code': e.code,
              },
            );
            manager.updatePassword(_map(response)['password'].toString());
          } catch (_) {
            isValid = false;
            warn('extractPages: invalid password.');
          } finally {
            finishTask(task);
          }
        } else {
          isValid = false;
          warn('extractPages: invalid document.');
        }
        if (!isValid) {
          break;
        }
      }
    }
    // Upstream keeps going with the (invalid) document here; skip it instead
    // since its pages can't be read.
    if (!isValid) {
      return null;
    }
    final isPureXfa = await manager.ensureDoc('isPureXfa');
    if (isPureXfa == true) {
      warn('extractPages does not support pure XFA documents.');
      return null;
    }
    return document;
  }

  static List<Object>? _pageList(Object? value) {
    if (value is! List) {
      return null;
    }
    return [
      for (final page in value)
        if (page is List) [for (final i in page) _int(i)] else _int(page),
    ];
  }

  Future<Map<String, dynamic>> _getPage(dynamic data) async {
    ensureNotTerminated();
    final page = await pdfManager.getPage(_pageIndex(data));
    final rotate = await pdfManager.ensure(page, 'rotate');
    final ref = await pdfManager.ensure(page, 'ref');
    return <String, dynamic>{
      'rotate': rotate,
      'ref': ref,
      'refStr': ref?.toString(),
      'userUnit': await pdfManager.ensure(page, 'userUnit'),
      'view': await pdfManager.ensure(page, 'view'),
    };
  }

  Future<dynamic> _getOperatorList(dynamic data, [dynamic sink]) {
    final values = _map(data);
    final index = _pageIndex(values);
    return runTask<dynamic>('GetOperatorList: page $index', (task) async {
      final page = await pdfManager.getPage(index);
      if (page is Page) {
        final list = await page.getOperatorList(
          handler: handler,
          sink: sink,
          task: task,
          intent: values['intent'],
          cacheKey: values['cacheKey'],
          annotationStorage: values['annotationStorage'],
          modifiedIds: values['modifiedIds'],
        );
        if (sink != null) {
          // As in pdf.js, the last chunk is flushed once the whole page has
          // been evaluated and the stream is then closed.
          list.flush(
              true, list is PageOperatorList ? list.separateAnnots : null);
          sink.close();
        }
        return <String, dynamic>{
          'length': list.length,
          'lastChunk': true,
          'separateAnnots': null,
        };
      }
      return pdfManager.ensure(page, 'getOperatorList', [
        handler,
        sink,
        task,
        values,
      ]);
    });
  }

  Future<dynamic> _getTextContent(dynamic data, [dynamic sink]) {
    final values = _map(data);
    final index = _pageIndex(values);
    return runTask<dynamic>('GetTextContent: page $index', (task) async {
      final page = await pdfManager.getPage(index);
      dynamic content;
      if (page is Page) {
        content = await page.extractTextContent(
          handler: handler,
          task: task,
          normalizeWhitespace: values['normalizeWhitespace'] == true,
          includeMarkedContent: values['includeMarkedContent'] == true,
        );
      } else {
        content = await pdfManager.ensure(page, 'extractTextContent', [
          handler,
          task,
          values,
        ]);
      }
      if (sink != null && content is Map && content['items'] is Iterable) {
        sink.enqueue(content);
        sink.close();
        return null;
      }
      return content;
    });
  }

  Future<void> terminate([dynamic reason]) async {
    if (_terminated) return;
    _terminated = true;
    final tasks = List<WorkerTask>.from(_tasks);
    for (final task in tasks) {
      task.terminate();
    }
    pdfManager.terminate(reason ?? AbortException('Worker was terminated.'));
    if (tasks.isNotEmpty) {
      await Future.wait(tasks.map((task) => task.finished));
    }
    _tasks.clear();
    handler.destroy();
  }
}

/// Entry point shared by browser workers and local/in-process transports.
class WorkerMessageHandler {
  static final Map<String, WorkerDocumentHandler> _documents = {};

  static Map<String, WorkerDocumentHandler> get documents =>
      Map.unmodifiable(_documents);

  /// Installs the worker protocol on [port] and announces it to the main
  /// thread, like `WorkerMessageHandler.initializeFromPort` in pdf.js.
  static MessageHandler initializeFromPort(
    ComObj port, {
    PdfManagerFactory? managerFactory,
  }) {
    final handler = MessageHandler('worker', 'main', port);
    setup(handler, managerFactory: managerFactory);
    handler.send('ready', null);
    return handler;
  }

  static void setup(
    MessageHandler handler, {
    PdfManagerFactory? managerFactory,
  }) {
    var testProcessed = false;
    handler.on('test', (dynamic data) {
      if (testProcessed) return null;
      testProcessed = true;
      final supported = data is Uint8List || data is ByteBuffer;
      handler.send('test', supported);
      return supported;
    });
    handler.on('configure', (_) => null);
    handler.on('GetDocRequest', (dynamic data) async {
      final params = Map<String, dynamic>.from(_map(data));
      final doc = await createDocumentHandler(
        params,
        port: handler.comObj,
        managerFactory: managerFactory,
      );
      return doc.handler.sourceName;
    });
    handler.on('GetWorkerCoverage', (_) => const <String, dynamic>{});
  }

  static Future<WorkerDocumentHandler> createDocumentHandler(
    Map<String, dynamic> docParams, {
    ComObj? port,
    MessageHandler? handler,
    PdfManagerFactory? managerFactory,
  }) async {
    final docId = docParams['docId']?.toString() ?? 'document';
    final messageHandler = handler ??
        MessageHandler('${docId}_worker', docId,
            port ?? (throw ArgumentError.notNull('port')));
    final manager = managerFactory != null
        ? await managerFactory(docParams)
        : await getPdfManager(docParams, handler: messageHandler);
    final document = WorkerDocumentHandler(
      docId: docId,
      handler: messageHandler,
      pdfManager: manager,
    );
    document.registerActions();
    _documents[docId] = document;
    return document;
  }

  static Future<BasePdfManager> getPdfManager(
    Map<String, dynamic> data, {
    dynamic handler,
  }) async {
    final source = data['source'] is Map
        ? Map<String, dynamic>.from(data['source'] as Map)
        : data;
    final bytes = source['data'];
    final common = source['evaluatorOptions'] is Map
        ? Map<String, dynamic>.from(source['evaluatorOptions'] as Map)
        : <String, dynamic>{};
    if (bytes != null) {
      final manager = LocalPdfManager(
        source: bytes,
        docBaseUrl: source['docBaseUrl']?.toString(),
        docId: source['docId']?.toString() ?? data['docId']?.toString(),
        enableXfa: source['enableXfa'] == true,
        evaluatorOptions: common,
        handler: handler,
        password: source['password']?.toString(),
      );
      // As in pdf.js, the manager owns the document parsed from its stream.
      manager.pdfDocument ??= PDFDocument(manager, manager.stream);
      return manager;
    }
    if (source['url'] == null) throw ArgumentError('No PDF source provided');
    return NetworkPdfManager(
      source: source['url'],
      length: _int(source['length']),
      rangeChunkSize: _int(source['rangeChunkSize'], 65536),
      disableAutoFetch: source['disableAutoFetch'] == true,
      docBaseUrl: source['docBaseUrl']?.toString(),
      docId: source['docId']?.toString() ?? data['docId']?.toString(),
      enableXfa: source['enableXfa'] == true,
      evaluatorOptions: common,
      handler: handler,
      password: source['password']?.toString(),
    );
  }
}

Map<String, dynamic> _map(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : const <String, dynamic>{};

int _int(dynamic value, [int fallback = 0]) =>
    value is num ? value.toInt() : fallback;

int _pageIndex(dynamic data) => _int(_map(data)['pageIndex']);
