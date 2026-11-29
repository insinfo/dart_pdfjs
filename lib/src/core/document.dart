// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:async';
import 'dart:typed_data';

import '../shared/util.dart';
import 'annotation.dart';
import 'base_stream.dart';
import 'calculate_md5.dart';
import 'catalog.dart';
import 'cleanup_helper.dart';
import 'core_utils.dart';
import 'dataset_reader.dart';
import 'decode_stream.dart';
import 'evaluator.dart';
import 'intersector.dart';
import 'object_loader.dart';
import 'operator_list.dart';
import 'parser.dart';
import 'pdf_manager.dart';
import 'primitives.dart';
import 'struct_tree.dart';
import 'stream.dart';
import 'xfa/factory.dart';
import 'xfa/fonts.dart' show XFAPdfFont;
import 'xfa/xfa_object.dart' show XFAHtml;
import 'xfa_fonts.dart';
import 'xfa_pdf_font.dart';
import 'xref.dart';

const List<num> LETTER_SIZE_MEDIABOX = [0, 0, 612, 792];

final Uint8List PDF_HEADER_SIGNATURE =
    Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 0x2d]); // %PDF-
final Uint8List STARTXREF_SIGNATURE = Uint8List.fromList(
    [0x73, 0x74, 0x61, 0x72, 0x74, 0x78, 0x72, 0x65, 0x66]); // startxref
final Uint8List ENDOBJ_SIGNATURE =
    Uint8List.fromList([0x65, 0x6e, 0x64, 0x6f, 0x62, 0x6a]); // endobj

String _bytesToHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

bool find(BaseStream stream, List<int> signature,
    [int limit = 1024, bool backwards = false]) {
  final signatureLength = signature.length;
  final scanBytes = stream.peekBytes(limit);
  final scanLength = scanBytes.length - signatureLength;

  if (scanLength <= 0) {
    return false;
  }

  if (backwards) {
    final signatureEnd = signatureLength - 1;
    var pos = scanBytes.length - 1;
    while (pos >= signatureEnd) {
      var j = 0;
      while (j < signatureLength &&
          scanBytes[pos - j] == signature[signatureEnd - j]) {
        j++;
      }
      if (j >= signatureLength) {
        stream.pos += pos - signatureEnd;
        return true;
      }
      pos--;
    }
  } else {
    var pos = 0;
    while (pos <= scanLength) {
      var j = 0;
      while (j < signatureLength && scanBytes[pos + j] == signature[j]) {
        j++;
      }
      if (j >= signatureLength) {
        stream.pos += pos;
        return true;
      }
      pos++;
    }
  }
  return false;
}

class PageLocalIdFactory implements LocalIdFactory {
  final int pageIndex;
  final Ref? ref;
  final PDFGlobalIdFactory? globalIdFactory;
  int _objCounter = 0;
  int _fontCounter = 0;

  PageLocalIdFactory(this.pageIndex, this.ref, [this.globalIdFactory]);

  @override
  String createObjId() => 'p${pageIndex}_${++_objCounter}';
  @override
  String getPageObjId() => ref != null ? 'p${ref.toString()}' : 'p$pageIndex';
  // Font ids and the document id are shared by all the pages of a document.
  @override
  String getDocId() => globalIdFactory?.getDocId() ?? 'g_p$pageIndex';
  @override
  String createFontId() =>
      globalIdFactory?.createFontId() ?? 'f${++_fontCounter}';
}

/// The operator list of a page: upstream sends [separateAnnots] with the last
/// chunk of the operator list.
class PageOperatorList extends OperatorList {
  PageOperatorList([super.intent, super.streamSink]);

  /// Whether some annotations are rendered in the annotation layer (`form`)
  /// or in their own canvas (`canvas`).
  Map<String, bool>? separateAnnots;
}

class Page {
  final BasePdfManager pdfManager;
  final int pageIndex;
  final Dict pageDict;
  final XRef xref;
  final Ref? ref;
  final dynamic fontCache;
  final dynamic builtInCMapCache;
  final dynamic standardFontDataCache;
  final dynamic globalColorSpaceCache;
  final dynamic globalImageCache;
  final dynamic systemFontCache;
  final dynamic nonBlendModesSet;
  final Map<String, dynamic> evaluatorOptions;
  final XFAFactory? xfaFactory;
  final PageLocalIdFactory _localIdFactory;

  Future<dynamic>? _resourcesPromise;

  Page({
    required this.pdfManager,
    required this.xref,
    required this.pageIndex,
    required this.pageDict,
    required this.ref,
    dynamic globalIdFactory,
    this.fontCache,
    this.builtInCMapCache,
    this.standardFontDataCache,
    this.globalColorSpaceCache,
    this.globalImageCache,
    this.systemFontCache,
    this.nonBlendModesSet,
    this.xfaFactory,
  })  : evaluatorOptions = pdfManager.evaluatorOptions,
        _localIdFactory = PageLocalIdFactory(
          pageIndex,
          ref,
          globalIdFactory is PDFGlobalIdFactory ? globalIdFactory : null,
        );

  PartialEvaluator _createPartialEvaluator(dynamic handler,
      [int? customPageIndex]) {
    return PartialEvaluator(
      xref: xref,
      handler: handler,
      pageIndex: customPageIndex ?? pageIndex,
      idFactory: _localIdFactory,
      fontCache: fontCache,
      builtInCMapCache: builtInCMapCache,
      standardFontDataCache: standardFontDataCache,
      globalColorSpaceCache: globalColorSpaceCache,
      globalImageCache: globalImageCache,
      systemFontCache: systemFontCache,
      options: evaluatorOptions,
    );
  }

  PartialEvaluator createAnnotationEvaluator(dynamic handler) {
    return _createPartialEvaluator(handler);
  }

  dynamic _getInheritableProperty(String key, [bool getArray = false]) {
    final value = getInheritableProperty(
      dict: pageDict,
      key: key,
      getArray: getArray,
      stopWhenFound: false,
    );
    if (value is! List) {
      return value;
    }
    if (value.length == 1 || value[0] is! Dict) {
      return value[0];
    }
    return Dict.merge(xref: xref, dictArray: value.cast<Dict>());
  }

  dynamic get content => pageDict.getArray('Contents');

  Dict get resources {
    final res = _getInheritableProperty('Resources');
    return shadow(this, 'resources', res is Dict ? res : Dict.empty);
  }

  List<num>? getBoundingBox(String name) {
    final xfaData = this.xfaData;
    if (xfaData != null) {
      return (xfaData['bbox'] as List<num>?)?.toList();
    }
    final raw = _getInheritableProperty(name, true);
    final box = lookupNormalRect(raw is List ? raw : null, null);
    if (box != null) {
      if (box[2] - box[0] > 0 && box[3] - box[1] > 0) {
        return box;
      }
      warn('Empty, or invalid, /$name entry.');
    }
    return null;
  }

  List<num> get mediaBox {
    return shadow(
      this,
      'mediaBox',
      getBoundingBox('MediaBox') ?? List<num>.from(LETTER_SIZE_MEDIABOX),
    );
  }

  List<num> get cropBox {
    return shadow(
      this,
      'cropBox',
      getBoundingBox('CropBox') ?? mediaBox,
    );
  }

  double get userUnit {
    final obj = pageDict.get('UserUnit');
    return shadow(
      this,
      'userUnit',
      obj is num && obj > 0 ? obj.toDouble() : 1.0,
    );
  }

  List<num> get view {
    final cBox = cropBox;
    final mBox = mediaBox;

    if (!isArrayEqual(cBox, mBox)) {
      final box = Util.intersect(cBox, mBox);
      if (box != null && box[2] - box[0] > 0 && box[3] - box[1] > 0) {
        return shadow(this, 'view', box);
      }
      warn('Empty /CropBox and /MediaBox intersection.');
    }
    return shadow(this, 'view', mBox);
  }

  int get rotate {
    var r = _getInheritableProperty('Rotate');
    var rot = r is num ? r.toInt() : 0;
    if (rot % 90 != 0) {
      rot = 0;
    } else if (rot >= 360) {
      rot %= 360;
    } else if (rot < 0) {
      rot = ((rot % 360) + 360) % 360;
    }
    return shadow(this, 'rotate', rot);
  }

  void _onSubStreamError(dynamic reason, dynamic objId) {
    if (evaluatorOptions['ignoreErrors'] == true) {
      warn('getContentStream - ignoring sub-stream ($objId): "$reason".');
      return;
    }
    throw reason;
  }

  Future<BaseStream> getContentStream() async {
    // Dart objects don't support JavaScript-style dynamic property lookup
    // (`page['content']`). Access the typed getter directly so local document
    // rendering cannot silently turn a valid content stream into NullStream.
    final dynamic c = content;
    if (c is BaseStream && !c.isImageStream) {
      if (c.isAsync) {
        final bytes = await c.asyncGetBytes();
        return Stream(bytes, 0, bytes.length, c.dict);
      }
      return c;
    }
    if (c is List) {
      final streamsList = <BaseStream>[];
      for (var i = 0; i < c.length; i++) {
        final item = c[i];
        if (item is BaseStream) {
          if (item.isAsync) {
            final bytes = await item.asyncGetBytes();
            streamsList.add(Stream(bytes, 0, bytes.length, item.dict));
          } else {
            streamsList.add(item);
          }
        }
      }
      return StreamsSequenceStream(streamsList, _onSubStreamError);
    }
    return NullStream();
  }

  Map<String, dynamic>? get xfaData {
    return shadow(
      this,
      'xfaData',
      xfaFactory != null
          ? {'bbox': xfaFactory!.getBoundingBox(pageIndex)}
          : null,
    );
  }

  Future<void> loadResources(List<String> keys) async {
    // See [getContentStream]: use the typed getter rather than routing a
    // property name through BasePdfManager.ensure.
    _resourcesPromise ??= Future<dynamic>.value(resources);
    await _resourcesPromise;
    await ObjectLoader.load(resources, keys, xref);
  }

  /// Replaces the `id` of the (modified or deleted) existing annotations by
  /// their reference (`#replaceIdByRef` upstream).
  Future<void> _replaceIdByRef(
    List<Map<String, dynamic>> annotations,
    // A `RefSetCache` or a `RefSet` upstream.
    void Function(Ref ref) addDeletedAnnotation,
    RefSet? existingAnnotations,
  ) async {
    final promises = <Future<void>>[];
    for (final annotation in annotations) {
      final id = annotation['id'];
      if (id is String && id.isNotEmpty) {
        final ref = Ref.fromString(id);
        if (ref == null) {
          warn('A non-linked annotation cannot be modified: $id');
          continue;
        }
        if (annotation['deleted'] == true) {
          addDeletedAnnotation(ref);
          final popupRefStr = annotation['popupRef'];
          if (popupRefStr is String) {
            final popupRef = Ref.fromString(popupRefStr);
            if (popupRef != null) {
              addDeletedAnnotation(popupRef);
            }
          }
          continue;
        }
        final popup = annotation['popup'];
        if (popup is Map && popup['deleted'] == true) {
          final popupRefStr = annotation['popupRef'];
          final popupRef =
              popupRefStr is String ? Ref.fromString(popupRefStr) : null;
          if (popupRef != null) {
            addDeletedAnnotation(popupRef);
          }
        }
        existingAnnotations?.put(ref);
        annotation['ref'] = ref;
        promises.add(
          xref.fetchAsync(ref).then((obj) {
            if (obj is Dict) {
              annotation['oldAnnotation'] = obj.clone();
            }
          }, onError: (Object _) {
            warn('Cannot fetch `oldAnnotation` for: $ref.');
          }),
        );
        annotation.remove('id');
      }
    }
    await Future.wait(promises);
  }

  Future<void> saveNewAnnotations(
    dynamic handler,
    dynamic task,
    List<Map<String, dynamic>> annotations,
    Map<String, Future<StampImage>>? imagePromises,
    RefSetCache changes,
  ) async {
    if (xfaFactory != null) {
      throw StateError('XFA: Cannot save new annotations.');
    }
    final partialEvaluator = _createPartialEvaluator(handler);

    final deletedAnnotations = RefSetCache();
    final existingAnnotations = RefSet();
    await _replaceIdByRef(
      annotations,
      (ref) => deletedAnnotations.put(ref, ref),
      existingAnnotations,
    );

    final annotationsArray = this
        .annotations
        .where((a) => !(a is Ref && deletedAnnotations.has(a)))
        .toList();
    final newData = await AnnotationFactory.saveNewAnnotations(
      partialEvaluator,
      xref,
      task,
      annotations,
      imagePromises,
      changes,
    );

    for (final entry in newData['annotations']!) {
      final ref = entry['ref'];
      // Don't add an existing annotation ref to the annotations array.
      if (ref is Ref && !existingAnnotations.has(ref)) {
        annotationsArray.add(ref);
      }
    }

    final dict = pageDict.clone();
    dict.set('Annots', annotationsArray);
    changes.put(ref, <String, dynamic>{'data': dict});

    for (final deletedRef in deletedAnnotations.keys()) {
      changes.put(deletedRef, <String, dynamic>{'data': null});
    }
  }

  Future<List<void>> save(
    dynamic handler,
    dynamic task,
    AnnotationStorageMap? annotationStorage,
    RefSetCache changes,
  ) async {
    final partialEvaluator = _createPartialEvaluator(handler);

    // Fetch the page's annotations and save the content
    // in case of interactive form fields.
    final annotations = await parsedAnnotations;

    final promises = <Future<void>>[];
    for (final annotation in annotations) {
      promises.add(
        annotation
            .save(partialEvaluator, task, annotationStorage, changes)
            .catchError((Object reason) {
          warn(
            'save - ignoring annotation data during '
            '"${_taskName(task)}" task: "$reason".',
          );
        }),
      );
    }
    return Future.wait(promises);
  }

  static String _taskName(dynamic task) {
    try {
      return '${task?.name}';
    } on NoSuchMethodError {
      return '';
    }
  }

  /// Renders the page content and, depending on the [intent], its
  /// annotations.
  ///
  /// Upstream flushes the operator list here; in this port the caller (the
  /// worker) flushes it, the annotations data that upstream sends with the
  /// last chunk is available as [PageOperatorList.separateAnnots].
  Future<OperatorList> getOperatorList({
    dynamic handler,
    dynamic sink,
    dynamic task,
    dynamic intent,
    dynamic cacheKey,
    int? customPageIndex,
    dynamic annotationStorage,
    dynamic modifiedIds,
  }) async {
    final intentFlags = (intent as num?)?.toInt() ?? 0;
    final storage = annotationStorage is Map
        ? annotationStorage.cast<String, dynamic>()
        : null;
    final modified =
        modifiedIds is Iterable ? modifiedIds.map((id) => '$id').toSet() : null;
    final contentStreamPromise = getContentStream();
    final resourcesPromise = loadResources(RESOURCES_KEYS_OPERATOR_LIST);

    final partialEvaluator =
        _createPartialEvaluator(handler, customPageIndex ?? pageIndex);

    final newAnnotsByPage =
        xfaFactory == null ? getNewAnnotationsMap(storage) : null;
    final newAnnots = newAnnotsByPage?[pageIndex];
    Future<List<Annotation>?> newAnnotationsPromise = Future.value(null);
    RefSet? deletedAnnotations;

    if (newAnnots != null) {
      final annotationGlobalsPromise =
          pdfManager.ensureDoc('annotationGlobals');
      Map<String, Future<StampImage>>? imagePromises;

      // An annotation can contain a reference to a bitmap, but this bitmap
      // is defined in another annotation. So we need to find this annotation
      // and generate the bitmap.
      final missingBitmaps = <String>{};
      for (final annotation in newAnnots) {
        final bitmapId = annotation['bitmapId'];
        if (bitmapId != null && annotation['bitmap'] == null) {
          missingBitmaps.add('$bitmapId');
        }
      }

      final isOffscreenCanvasSupported =
          evaluatorOptions['isOffscreenCanvasSupported'] == true;
      if (missingBitmaps.isNotEmpty) {
        final annotationWithBitmaps = List<Map<String, dynamic>>.of(newAnnots);
        for (final entry in storage!.entries) {
          if (!entry.key.startsWith(annotationEditorPrefix)) {
            continue;
          }
          final annotation = entry.value;
          if (annotation is Map &&
              annotation['bitmap'] != null &&
              missingBitmaps.contains('${annotation['bitmapId']}')) {
            annotationWithBitmaps.add(annotation.cast<String, dynamic>());
          }
        }
        // The array annotationWithBitmaps cannot be empty: the check above
        // makes sure to have at least one annotation containing the bitmap.
        imagePromises = AnnotationFactory.generateImages(
          annotationWithBitmaps,
          xref,
          isOffscreenCanvasSupported,
        );
      } else {
        imagePromises = AnnotationFactory.generateImages(
          newAnnots,
          xref,
          isOffscreenCanvasSupported,
        );
      }

      final deleted = deletedAnnotations = RefSet();

      newAnnotationsPromise = Future.wait<dynamic>([
        annotationGlobalsPromise,
        _replaceIdByRef(newAnnots, deleted.put, null),
      ]).then((results) {
        final annotationGlobals = results[0];
        if (annotationGlobals is! AnnotationGlobals) {
          return null;
        }

        return AnnotationFactory.printNewAnnotations(
          annotationGlobals,
          partialEvaluator,
          task,
          newAnnots,
          imagePromises,
        );
      });
    }

    final pageListPromise = Future.wait<dynamic>([
      contentStreamPromise,
      resourcesPromise,
    ]).then((results) async {
      final contentStream = results[0] as BaseStream;
      final resources = await _getMergedResources(
        contentStream.dict,
        RESOURCES_KEYS_OPERATOR_LIST,
      );
      final opList = PageOperatorList(intentFlags, sink);
      if (handler != null) {
        handler.send('StartRenderPage', <String, dynamic>{
          'transparency':
              partialEvaluator.hasBlendModes(resources, nonBlendModesSet),
          'pageIndex': pageIndex,
          'cacheKey': cacheKey,
        });
      }

      await partialEvaluator.getOperatorList(
        stream: contentStream,
        task: task,
        resources: resources,
        operatorList: opList,
      );
      return opList;
    });

    // Fetch the page's annotations and add their operator lists to the
    // page's operator list to render them.
    final pageOpList = await pageListPromise;
    var annotations = await parsedAnnotations;
    final newAnnotations = await newAnnotationsPromise;

    if (newAnnotations != null) {
      // Some annotations can already exist (if it has the refToReplace
      // property). In this case, we replace the old annotation by the new one.
      annotations = annotations
          .where((a) => !(a.ref != null && deletedAnnotations!.has(a.ref)))
          .toList();
      final remaining = List<Annotation>.of(newAnnotations);
      for (var i = 0, ii = remaining.length; i < ii; i++) {
        final newAnnotation = remaining[i];
        final refToReplace = newAnnotation.refToReplace;
        if (refToReplace != null) {
          final j = annotations.indexWhere(
            (a) => a.ref != null && isRefsEqual(a.ref, refToReplace),
          );
          if (j >= 0) {
            annotations[j] = newAnnotation;
            remaining.removeAt(i--);
            ii--;
          }
        }
      }
      annotations = <Annotation>[...annotations, ...remaining];
    }
    if (annotations.isEmpty ||
        intentFlags & RenderingIntentFlag.annotationsDisable != 0) {
      return pageOpList;
    }
    final renderForms = intentFlags & RenderingIntentFlag.annotationsForms != 0,
        isEditing = intentFlags & RenderingIntentFlag.isEditing != 0,
        intentAny = intentFlags & RenderingIntentFlag.any != 0,
        intentDisplay = intentFlags & RenderingIntentFlag.display != 0,
        intentPrint = intentFlags & RenderingIntentFlag.print != 0;

    // Collect the operator list promises for the annotations. Each promise
    // is resolved with the complete operator list for a single annotation.
    final opListPromises = <Future<AnnotationOperatorList>>[];
    for (final annotation in annotations) {
      if (intentAny ||
          (intentDisplay &&
              annotation.mustBeViewed(storage, renderForms) &&
              annotation.mustBeViewedWhenEditing(isEditing, modified)) ||
          (intentPrint && annotation.mustBePrinted(storage))) {
        opListPromises.add(
          annotation
              .getOperatorList(partialEvaluator, task, intentFlags, storage)
              .catchError((Object reason) {
            warn(
              'getOperatorList - ignoring annotation data during '
              '"${_taskName(task)}" task: "$reason".',
            );
            return (
              opList: null,
              separateForm: false,
              separateCanvas: false,
            ) as AnnotationOperatorList;
          }),
        );
      }
    }

    final opLists = await Future.wait(opListPromises);
    var form = false, canvas = false;

    for (final result in opLists) {
      final opList = result.opList;
      if (opList != null) {
        pageOpList.addOpList(opList);
      } else {
        warn('addOpList - ignoring invalid "opList" parameter.');
      }

      form = form || result.separateForm;
      canvas = canvas || result.separateCanvas;
    }
    pageOpList.separateAnnots = <String, bool>{'form': form, 'canvas': canvas};
    return pageOpList;
  }

  /// In rare cases /Resources are also found in the /Contents stream-dict,
  /// in addition to in the /Page dict, hence we need to prefer those when
  /// available (see issue18894.pdf).
  Future<Dict> _getMergedResources(
      dynamic streamDict, List<String> keys) async {
    final localResources =
        streamDict is Dict ? streamDict.get('Resources') : null;

    if (!(localResources is Dict && localResources.size > 0)) {
      return resources;
    }
    await ObjectLoader.load(localResources, keys, xref);

    return Dict.merge(
      xref: xref,
      dictArray: <dynamic>[localResources, resources],
      mergeSubDicts: true,
    );
  }

  Future<Map<String, dynamic>> extractTextContent({
    dynamic handler,
    dynamic task,
    dynamic normalizeWhitespace = false,
    dynamic includeMarkedContent = false,
    Intersector? intersector,
  }) async {
    final stream = await getContentStream();
    await loadResources(RESOURCES_KEYS_TEXT_CONTENT);

    final partialEvaluator = _createPartialEvaluator(handler);
    return partialEvaluator.getTextContent(
      stream: stream,
      task: task,
      resources: resources,
      includeMarkedContent: includeMarkedContent == true,
      viewBox: view,
      intersector: intersector,
    );
  }

  /// The annotations data of the page, for the given rendering [intent].
  Future<List<Map<String, dynamic>>> getAnnotationsData(
    dynamic handler,
    dynamic task,
    int intent,
  ) async {
    final annotations = await parsedAnnotations;
    if (annotations.isEmpty) {
      return <Map<String, dynamic>>[];
    }

    final annotationsData = <Map<String, dynamic>>[];
    final textContentPromises = <Future<void>>[];
    PartialEvaluator? partialEvaluator;

    final intentAny = intent & RenderingIntentFlag.any != 0,
        intentDisplay = intent & RenderingIntentFlag.display != 0,
        intentPrint = intent & RenderingIntentFlag.print != 0;

    final highlightedAnnotations = <Annotation>[];

    for (final annotation in annotations) {
      // Get the annotation even if it's hidden because
      // JS can change its display.
      final isVisible = intentAny || (intentDisplay && annotation.viewable);
      if (isVisible || (intentPrint && annotation.printable)) {
        annotationsData.add(annotation.data);
      }

      if (annotation.hasTextContent && isVisible) {
        partialEvaluator ??= _createPartialEvaluator(handler);

        textContentPromises.add(
          annotation.extractTextContent(partialEvaluator, task, <num>[
            double.negativeInfinity,
            double.negativeInfinity,
            double.infinity,
            double.infinity,
          ]).catchError((Object reason) {
            warn(
              'getAnnotationsData - ignoring textContent during '
              '"${_taskName(task)}" task: "$reason".',
            );
          }),
        );
      } else if (annotation.overlaysTextContent && isVisible) {
        highlightedAnnotations.add(annotation);
      }
    }

    if (highlightedAnnotations.isNotEmpty) {
      final intersector = Intersector(highlightedAnnotations);
      textContentPromises.add(
        extractTextContent(
          handler: handler,
          task: task,
          includeMarkedContent: false,
          intersector: intersector,
        ).then((_) {
          intersector.setText();
        }),
      );
    }

    await Future.wait(textContentPromises);
    return annotationsData;
  }

  /// The (raw) /Annots entry of the page.
  List<dynamic> get annotations {
    final annots = _getInheritableProperty('Annots');
    return shadow(this, 'annotations', annots is List ? annots : <dynamic>[]);
  }

  Future<List<Annotation>>? _parsedAnnotationsPromise;

  /// The parsed annotations of the page (`_parsedAnnotations` upstream).
  /// The structure tree of the page (`StructTreePage.serializable`), or
  /// `null` when the document has none.
  Future<Map<String, dynamic>?> getStructTree() async {
    final structTreeRoot =
        await pdfManager.ensureCatalog('structTreeRoot') as StructTreeRoot?;
    if (structTreeRoot == null) {
      return null;
    }
    // Ensure that the structTree will contain the page's annotations.
    await parsedAnnotations;

    try {
      final structTree = parseStructTree(structTreeRoot);
      return structTree.serializable;
    } catch (ex) {
      if (ex is MissingDataException) rethrow;
      warn('getStructTree: "$ex".');
      return null;
    }
  }

  StructTreePage parseStructTree(StructTreeRoot structTreeRoot) {
    final tree = StructTreePage(structTreeRoot, pageDict);
    tree.parse(ref);
    return tree;
  }

  Future<List<Annotation>> get parsedAnnotations =>
      _parsedAnnotationsPromise ??= _parseAnnotations();

  Future<List<Annotation>> _parseAnnotations() async {
    final annots = await pdfManager.ensure(this, 'annotations') as List;
    if (annots.isEmpty) {
      return <Annotation>[];
    }

    final results = await Future.wait<dynamic>([
      pdfManager.ensureDoc('annotationGlobals'),
      pdfManager.ensureDoc('fieldObjects'),
    ]);
    final annotationGlobals = results[0];
    final fieldObjects = results[1];
    if (annotationGlobals is! AnnotationGlobals) {
      return <Annotation>[];
    }

    final orphanFields = fieldObjects is Map
        ? fieldObjects['orphanFields'] as RefSetCache?
        : null;
    final annotationPromises = <Future<Annotation?>>[];
    for (final annotationRef in annots) {
      annotationPromises.add(
        AnnotationFactory.create(
          xref,
          annotationRef,
          annotationGlobals,
          _localIdFactory,
          /* collectFields */ false,
          orphanFields,
          /* collectByType */ null,
          ref,
        ).catchError((Object reason) {
          warn('_parsedAnnotations: "$reason".');
          return null;
        }),
      );
    }

    final sortedAnnotations = <Annotation>[];
    List<Annotation>? popupAnnotations, widgetAnnotations;
    // Ensure that PopupAnnotations are handled last, since they depend on
    // their parent Annotation in the display layer; fixes issue 11362.
    for (final annotation in await Future.wait(annotationPromises)) {
      if (annotation == null) {
        continue;
      }
      if (annotation is WidgetAnnotation) {
        (widgetAnnotations ??= <Annotation>[]).add(annotation);
        continue;
      }
      if (annotation is PopupAnnotation) {
        (popupAnnotations ??= <Annotation>[]).add(annotation);
        continue;
      }
      sortedAnnotations.add(annotation);
    }
    if (widgetAnnotations != null) {
      sortedAnnotations.addAll(widgetAnnotations);
    }
    if (popupAnnotations != null) {
      sortedAnnotations.addAll(popupAnnotations);
    }

    return sortedAnnotations;
  }

  Map<String, List<String>>? get jsActions {
    final actions = collectActions(xref, pageDict, pageActionEventType);
    return shadow(this, 'jsActions', actions);
  }

  Future<void> collectAnnotationsByType(
    dynamic handler,
    dynamic task,
    Set<int?>? types,
    List<Future<Map<String, dynamic>?>> promises,
    AnnotationGlobals annotationGlobals,
  ) async {
    final pageIndex = this.pageIndex;

    if (_parsedAnnotationsPromise != null) {
      final cachedAnnotations = await parsedAnnotations;
      for (final annotation in cachedAnnotations) {
        final data = annotation.data;
        if (types == null || types.contains(data['annotationType'])) {
          data['pageIndex'] = pageIndex;
          promises.add(Future.value(data));
        }
      }
      return;
    }

    final annots = await pdfManager.ensure(this, 'annotations') as List;
    PartialEvaluator? partialEvaluator;

    for (final annotationRef in annots) {
      promises.add(
        AnnotationFactory.create(
          xref,
          annotationRef,
          annotationGlobals,
          _localIdFactory,
          /* collectFields */ false,
          /* orphanFields */ null,
          /* collectByType */ types,
          ref,
        ).then((annotation) async {
          if (annotation == null) {
            return null;
          }
          annotation.data['pageIndex'] = pageIndex;
          if (annotation.hasTextContent && annotation.viewable) {
            partialEvaluator ??= _createPartialEvaluator(handler);

            await annotation.extractTextContent(partialEvaluator!, task, <num>[
              double.negativeInfinity,
              double.negativeInfinity,
              double.infinity,
              double.infinity,
            ]);
          }
          return annotation.data;
        }).catchError((Object reason) {
          warn('collectAnnotationsByType: "$reason".');
          return null;
        }),
      );
    }
  }

  void cleanup() {
    _resourcesPromise = null;
  }
}

class PDFGlobalIdFactory {
  final String docId;
  int _fontCounter = 0;

  PDFGlobalIdFactory(this.docId);

  String getDocId() => 'g_$docId';
  String createFontId() => 'f${++_fontCounter}';
}

class PDFDocument {
  final BasePdfManager pdfManager;
  final BaseStream stream;
  late final XRef xref;
  late final PDFGlobalIdFactory _globalIdFactory;
  Catalog? catalog;

  final Map<int, Future<Page>> _pagePromises = {};
  String? _version;

  PDFDocument(this.pdfManager, this.stream) {
    if (stream.length <= 0) {
      throw InvalidPDFException(
          'The PDF file is empty, i.e. its size is zero bytes.');
    }
    xref = XRef(stream, pdfManager);
    _globalIdFactory = PDFGlobalIdFactory(pdfManager.docId ?? 'default');
  }

  void parse([bool recoveryMode = false]) {
    xref.parse(recoveryMode);
    catalog = Catalog(pdfManager, xref);
  }

  Map<String, dynamic>? get linearization {
    Map<String, dynamic>? lin;
    try {
      lin = Linearization.create(stream);
    } catch (err) {
      if (err is MissingDataException) {
        rethrow;
      }
      info(err.toString());
    }
    return shadow(this, 'linearization', lin);
  }

  int get startXRef {
    var startX = 0;
    if (linearization != null) {
      stream.reset();
      if (find(stream, ENDOBJ_SIGNATURE)) {
        stream.skip(6);
        var ch = stream.peekByte();
        while (isWhiteSpace(ch)) {
          stream.pos++;
          ch = stream.peekByte();
        }
        startX = stream.pos - (stream is Stream ? (stream as Stream).start : 0);
      }
    } else {
      const step = 1024;
      final startXRefLength = STARTXREF_SIGNATURE.length;
      var found = false;
      var pos = stream.end;

      while (!found && pos > 0) {
        pos -= step - startXRefLength;
        if (pos < 0) {
          pos = 0;
        }
        stream.pos = pos;
        found = find(stream, STARTXREF_SIGNATURE, step, true);
      }

      if (found) {
        stream.skip(9);
        int ch;
        do {
          ch = stream.getByte();
        } while (isWhiteSpace(ch));
        var str = '';
        while (ch >= 0x20 && ch <= 0x39) {
          str += String.fromCharCode(ch);
          ch = stream.getByte();
        }
        startX = int.tryParse(str) ?? 0;
      }
    }
    return shadow(this, 'startXRef', startX);
  }

  void checkHeader() {
    stream.reset();
    if (!find(stream, PDF_HEADER_SIGNATURE)) {
      return;
    }
    stream.moveStart();
    stream.skip(PDF_HEADER_SIGNATURE.length);

    var ver = '';
    int ch;
    while ((ch = stream.getByte()) > 0x20 && ver.length < 7) {
      ver += String.fromCharCode(ch);
    }

    if (PDF_VERSION_REGEXP.hasMatch(ver)) {
      _version = ver;
    } else {
      warn('Invalid PDF header version: $ver');
    }
  }

  void parseStartXRef() {
    xref.setStartXRef(startXRef);
  }

  /// The number of pages: a [Future] for XFA documents (as upstream, where
  /// the page count is a Promise since it requires the XFA layout).
  FutureOr<int> get numPages {
    var num = 0;
    if (catalog?.hasActualNumPages == true) {
      num = catalog!.numPages;
    } else if (xfaFactory != null) {
      // num is a Future.
      return xfaFactory!.getNumPages();
    } else if (linearization != null && linearization!['numPages'] != null) {
      num = linearization!['numPages'] as int;
    } else if (catalog != null) {
      num = catalog!.numPages;
    }
    return shadow(this, 'numPages', num);
  }

  String? get version => catalog?.version ?? _version;

  Map<String, bool> get formInfo {
    final info = {
      'hasFields': false,
      'hasAcroForm': false,
      'hasXfa': false,
      'hasSignatures': false,
    };
    final acro = catalog?.acroForm;
    if (acro == null) {
      return shadow(this, 'formInfo', info);
    }

    try {
      final fields = acro.get('Fields');
      final hasFields = fields is List && fields.isNotEmpty;
      info['hasFields'] = hasFields;

      final xfa = acro.get('XFA');
      info['hasXfa'] = (xfa is List && xfa.isNotEmpty) ||
          (xfa is BaseStream && !xfa.isEmpty);

      // The document contains AcroForm data if the `Fields` entry is a
      // non-empty array and it doesn't consist of only document signatures.
      // This second check is required for files that don't actually contain
      // AcroForm data (only XFA data), but that use the `Fields` entry to
      // store (invisible) document signatures. This can be detected using
      // the first bit of the `SigFlags` integer (see Table 219 in the
      // specification).
      final sigFlags = acro.get('SigFlags');
      final hasSignatures = sigFlags is num && ((sigFlags.toInt() & 1) != 0);
      final hasOnlyDocumentSignatures =
          hasSignatures && _hasOnlyDocumentSignatures(fields);
      info['hasSignatures'] = hasSignatures;
      info['hasAcroForm'] = hasFields && !hasOnlyDocumentSignatures;
    } catch (ex) {
      if (ex is MissingDataException) {
        rethrow;
      }
      warn('Cannot fetch form information: "$ex".');
    }
    return shadow(this, 'formInfo', info);
  }

  bool _hasOnlyDocumentSignatures(Object? fields, [int recursionDepth = 0]) {
    const RECURSION_LIMIT = 10;

    if (fields is! List) {
      return false;
    }
    return fields.every((field) {
      field = xref.fetchIfRef(field);
      if (field is! Dict) {
        return false;
      }
      if (field.has('Kids')) {
        if (++recursionDepth > RECURSION_LIMIT) {
          warn('_hasOnlyDocumentSignatures: maximum recursion depth reached');
          return false;
        }
        return _hasOnlyDocumentSignatures(field.get('Kids'), recursionDepth);
      }
      final isSignature = isName(field.get('FT'), 'Sig');
      final rectangle = field.get('Rect');
      final isInvisible =
          rectangle is List && rectangle.every((value) => value == 0);
      return isSignature && isInvisible;
    });
  }

  // ---------------------------------------------------------------------
  // XFA.

  /// The XFA packets of the `/AcroForm /XFA` entry, keyed by packet name,
  /// or `null` when there is no XFA data.
  Map<String, BaseStream?>? get _xfaStreams {
    final acroForm = catalog?.acroForm;
    if (acroForm == null) {
      return null;
    }

    final xfa = acroForm.get('XFA');
    final entries = <String, BaseStream?>{
      for (final e in const [
        'xdp:xdp',
        'template',
        'datasets',
        'config',
        'connectionSet',
        'localeSet',
        'stylesheet',
        '/xdp:xdp',
      ])
        e: null,
    };
    if (xfa is BaseStream && !xfa.isEmpty) {
      entries['xdp:xdp'] = xfa;
      return entries;
    }

    if (xfa is! List || xfa.isEmpty) {
      return null;
    }

    for (var i = 0, ii = xfa.length; i < ii; i += 2) {
      String name;
      if (i == 0) {
        name = 'xdp:xdp';
      } else if (i == ii - 2) {
        name = '/xdp:xdp';
      } else {
        final entry = xfa[i];
        if (entry is! String) {
          continue;
        }
        name = entry;
      }

      if (!entries.containsKey(name) || i + 1 >= ii) {
        continue;
      }
      final data = xref.fetchIfRef(xfa[i + 1]);
      if (data is! BaseStream || data.isEmpty) {
        continue;
      }
      entries[name] = data;
    }
    return entries;
  }

  DatasetReader? get xfaDatasets {
    final streams = _xfaStreams;
    if (streams == null) {
      return shadow(this, 'xfaDatasets', null);
    }
    for (final key in const ['datasets', 'xdp:xdp']) {
      final stream = streams[key];
      if (stream == null) {
        continue;
      }
      try {
        stream.reset();
        final str = stringToUTF8String(stream.getString());
        final data = {key: str};
        return shadow(this, 'xfaDatasets', DatasetReader(data));
      } catch (_) {
        warn('XFA - Invalid utf-8 string.');
        break;
      }
    }
    return shadow(this, 'xfaDatasets', null);
  }

  /// The XML content of the XFA packets, keyed by packet name.
  Map<String, String>? get xfaData {
    final streams = _xfaStreams;
    if (streams == null) {
      return null;
    }
    final data = <String, String>{};
    for (final MapEntry(:key, value: stream) in streams.entries) {
      if (stream == null) {
        continue;
      }
      try {
        stream.reset();
        data[key] = stringToUTF8String(stream.getString());
      } catch (_) {
        warn('XFA - Invalid utf-8 string.');
        return null;
      }
    }
    return data;
  }

  // NOTE: `shadow` doesn't cache in the Dart port, hence the explicit cache
  // (the factory holds the state of the XFA form).
  bool _hasXfaFactory = false;
  XFAFactory? _xfaFactory;

  XFAFactory? get xfaFactory {
    if (_hasXfaFactory) {
      return _xfaFactory;
    }
    final cat = catalog;
    if (cat == null) {
      return null; // The document isn't parsed yet.
    }
    Map<String, String>? data;
    if (pdfManager.enableXfa &&
        cat.needsRendering &&
        formInfo['hasXfa'] == true &&
        formInfo['hasAcroForm'] != true) {
      data = xfaData;
    }
    _xfaFactory = data != null ? XFAFactory(data) : null;
    _hasXfaFactory = true;
    return _xfaFactory;
  }

  bool get isPureXfa => xfaFactory?.isValid() ?? false;

  Future<XFAHtml?> get htmlForXfa async => xfaFactory?.getPages();

  Future<void> _loadXfaImages() async {
    final xfaImages = await pdfManager.ensureCatalog('xfaImages');
    if (xfaImages is! Map<String, Uint8List>) {
      return;
    }
    xfaFactory!.setImages(xfaImages);
  }

  Future<void> _loadXfaFonts(dynamic handler, dynamic task) async {
    final acroForm = await pdfManager.ensureCatalog('acroForm');
    if (acroForm is! Dict) {
      return;
    }
    final resources = await acroForm.getAsync('DR');
    if (resources is! Dict) {
      return;
    }
    await ObjectLoader.load(resources, ['Font'], xref);

    final fontRes = resources.get('Font');
    if (fontRes is! Dict) {
      return;
    }

    final options = <String, dynamic>{
      ...pdfManager.evaluatorOptions,
      'useSystemFonts': false,
    };
    final cat = catalog!;

    final partialEvaluator = PartialEvaluator(
      xref: xref,
      handler: handler,
      pageIndex: -1,
      idFactory: PageLocalIdFactory(-1, null, _globalIdFactory),
      fontCache: cat.fontCache,
      builtInCMapCache: cat.builtInCMapCache,
      standardFontDataCache: cat.standardFontDataCache,
      options: options,
    );
    final operatorList = OperatorList();
    final pdfFonts = <XFAPdfFont>[];
    final initialState = _XfaFontsState(pdfFonts);

    Future<void> parseFont(
      String fontName,
      Dict? fallbackFontDict,
      Map<String, dynamic> cssFontInfo,
    ) =>
        partialEvaluator
            .handleSetFont(
          resources,
          [Name.get(fontName), 1],
          /* fontRef = */ null,
          operatorList,
          task,
          initialState,
          fallbackFontDict,
          cssFontInfo,
        )
            .then<void>((_) {}, onError: (Object reason) {
          warn('loadXfaFonts: "$reason".');
        });

    final promises = <Future<void>>[];
    for (final entry in fontRes) {
      final fontName = entry[0] as String;
      final font = entry[1];
      if (font is! Dict) {
        continue;
      }
      final descriptor = font.get('FontDescriptor');
      if (descriptor is! Dict) {
        continue;
      }
      var fontFamily = descriptor.get('FontFamily');
      if (fontFamily is! String) {
        continue;
      }
      // For example, "Wingdings 3" is not a valid font name in the css specs.
      fontFamily = fontFamily.replaceAllMapped(
        RegExp(r'[ ]+(\d)'),
        (m) => m[1]!,
      );
      var fontWeight = descriptor.get('FontWeight');
      if (fontWeight is double && fontWeight == fontWeight.truncate()) {
        fontWeight = fontWeight.toInt();
      }

      // Angle is expressed in degrees counterclockwise in PDF
      // when it's clockwise in CSS
      // (see https://drafts.csswg.org/css-fonts-4/#valdef-font-style-oblique-angle)
      final angle = descriptor.get('ItalicAngle');
      final italicAngle = angle is num ? -angle : null;
      final cssFontInfo = <String, dynamic>{
        'fontFamily': fontFamily,
        'fontWeight': fontWeight,
        'italicAngle': italicAngle,
      };

      if (!validateCSSFont(cssFontInfo)) {
        continue;
      }
      promises.add(
        parseFont(fontName, /* fallbackFontDict = */ null, cssFontInfo),
      );
    }

    await Future.wait(promises);
    final missingFonts = xfaFactory!.setFonts(pdfFonts);

    if (missingFonts == null) {
      return;
    }

    partialEvaluator.options['ignoreErrors'] = true;
    promises.clear();
    pdfFonts.clear();

    final reallyMissingFonts = <String>{};
    for (final missing in missingFonts) {
      if (getXfaFontName('$missing-Regular') == null) {
        // No substitution available: we'll fallback on Myriad.
        reallyMissingFonts.add(missing);
      }
    }

    if (reallyMissingFonts.isNotEmpty) {
      missingFonts.add('PdfJS-Fallback');
    }

    for (final missing in missingFonts) {
      if (reallyMissingFonts.contains(missing)) {
        continue;
      }
      for (final (name: styleName, :fontWeight, :italicAngle) in const [
        (name: 'Regular', fontWeight: 400, italicAngle: 0),
        (name: 'Bold', fontWeight: 700, italicAngle: 0),
        (name: 'Italic', fontWeight: 400, italicAngle: 12),
        (name: 'BoldItalic', fontWeight: 700, italicAngle: 12),
      ]) {
        final name = '$missing-$styleName';

        promises.add(
          parseFont(name, getXfaFontDict(name), <String, dynamic>{
            'fontFamily': missing,
            'fontWeight': fontWeight,
            'italicAngle': italicAngle,
          }),
        );
      }
    }

    await Future.wait(promises);
    xfaFactory!.appendFonts(pdfFonts, reallyMissingFonts);
  }

  Future<void> loadXfaResources(dynamic handler, dynamic task) {
    return Future.wait([
      _loadXfaFonts(handler, task).catchError((Object _) {
        // Ignore errors, to allow the document to load.
      }),
      _loadXfaImages(),
    ]);
  }

  /// [annotationStorage] maps the data node uids to the storage entries.
  String? serializeXfaData(Map<String, Object?> annotationStorage) {
    return xfaFactory?.serializeData(annotationStorage);
  }

  Map<String, dynamic> get documentInfo {
    final cat = catalog!;
    final fInfo = formInfo;
    final docInfo = <String, dynamic>{
      'PDFFormatVersion': version,
      'Language': cat.lang,
      'EncryptFilterName': xref.encrypt?.filterName,
      'IsLinearized': linearization != null,
      'IsAcroFormPresent': fInfo['hasAcroForm'],
      'IsXFAPresent': fInfo['hasXfa'],
      'IsCollectionPresent': cat.collection != null,
      'IsSignaturesPresent': fInfo['hasSignatures'],
    };

    Dict? infoDict;
    try {
      final trailerInfo = xref.trailer?.get('Info');
      if (trailerInfo is Dict) {
        infoDict = trailerInfo;
      }
    } catch (err) {
      if (err is MissingDataException) {
        rethrow;
      }
      info('The document information dictionary is invalid.');
    }

    if (infoDict != null) {
      for (final entry in infoDict.getRawEntries()) {
        final key = entry.key;
        final value = entry.value;
        switch (key) {
          case 'Title':
          case 'Author':
          case 'Subject':
          case 'Keywords':
          case 'Creator':
          case 'Producer':
          case 'CreationDate':
          case 'ModDate':
            if (value is String) {
              docInfo[key] = stringToPDFString(value);
            }
            break;
          case 'Trapped':
            if (value is Name) {
              docInfo[key] = value.name;
            }
            break;
          default:
            if (value is String || value is num || value is bool) {
              docInfo.putIfAbsent('Custom', () => <String, dynamic>{})[key] =
                  value is String ? stringToPDFString(value) : value;
            } else if (value is Name) {
              docInfo.putIfAbsent('Custom', () => <String, dynamic>{})[key] =
                  value.name;
            }
            break;
        }
      }
    }
    return shadow(this, 'documentInfo', docInfo);
  }

  List<String?> get fingerprints {
    const fingerprintFirstBytes = 1024;
    final id = xref.trailer?.get('ID');
    String? hashOriginal;
    String? hashModified;

    if (id is List &&
        id.isNotEmpty &&
        id[0] is String &&
        (id[0] as String).length == 16) {
      hashOriginal = _bytesToHex(stringToBytes(id[0] as String));
      if (id.length > 1 && id[1] is String && (id[1] as String).length == 16) {
        hashModified = _bytesToHex(stringToBytes(id[1] as String));
      }
    } else {
      final firstBytes = stream.getByteRange(0, fingerprintFirstBytes);
      final md5 = calculateMD5(firstBytes, 0, firstBytes.length);
      hashOriginal = _bytesToHex(md5);
    }
    return shadow(this, 'fingerprints', [hashOriginal, hashModified]);
  }

  Future<Page> getPage(int pageIndex) {
    final cached = _pagePromises[pageIndex];
    if (cached != null) {
      return cached;
    }

    final xfaFactory = this.xfaFactory;
    final Future<List<dynamic>> pageDictPromise = xfaFactory != null
        ? Future<List<dynamic>>.value(<dynamic>[Dict.empty, null])
        : catalog!.getPageDict(pageIndex);
    final promise = pageDictPromise.then((pair) {
      final pageDict = pair[0] as Dict;
      final ref = pair[1] as Ref?;
      return Page(
        pdfManager: pdfManager,
        xref: xref,
        pageIndex: pageIndex,
        pageDict: pageDict,
        ref: ref,
        globalIdFactory: _globalIdFactory,
        fontCache: catalog!.fontCache,
        builtInCMapCache: catalog!.builtInCMapCache,
        standardFontDataCache: catalog!.standardFontDataCache,
        globalColorSpaceCache: catalog!.globalColorSpaceCache,
        globalImageCache: catalog!.globalImageCache,
        systemFontCache: catalog!.systemFontCache,
        nonBlendModesSet: catalog!.nonBlendModesSet,
        xfaFactory: xfaFactory,
      );
    });

    _pagePromises[pageIndex] = promise;
    return promise;
  }

  Future<void> checkFirstPage([bool recoveryMode = false]) async {
    if (recoveryMode) return;
    try {
      await getPage(0);
    } on XRefEntryException {
      _pagePromises.remove(0);
      await cleanup();
      throw XRefParseException();
    }
  }

  Future<void> checkLastPage([bool recoveryMode = false]) async {
    final cat = catalog!;
    cat.setActualNumPages();
    if (xfaFactory != null) {
      return; // The Page count is always calculated for XFA-documents.
    }
    var nPages = await numPages;
    if (nPages <= 1) return;

    try {
      await getPage(nPages - 1);
    } catch (reason) {
      _pagePromises.remove(nPages - 1);
      await cleanup();
      if (reason is XRefEntryException && !recoveryMode) {
        throw XRefParseException();
      }
      warn('checkLastPage - invalid /Pages tree /Count: $nPages.');
      try {
        final pagesTree = await cat.getAllPageDicts(recoveryMode);
        for (final entry in pagesTree.entries) {
          final pIdx = entry.key;
          final pPair = entry.value;
          final pDict = pPair[0] as Dict;
          final pRef = pPair[1] as Ref?;
          _pagePromises[pIdx] = Future.value(Page(
            pdfManager: pdfManager,
            xref: xref,
            pageIndex: pIdx,
            pageDict: pDict,
            ref: pRef,
            globalIdFactory: _globalIdFactory,
            fontCache: cat.fontCache,
            builtInCMapCache: cat.builtInCMapCache,
            standardFontDataCache: cat.standardFontDataCache,
            globalColorSpaceCache: cat.globalColorSpaceCache,
            globalImageCache: cat.globalImageCache,
            systemFontCache: cat.systemFontCache,
            nonBlendModesSet: cat.nonBlendModesSet,
          ));
        }
        cat.setActualNumPages(pagesTree.length);
      } catch (reasonAll) {
        if (reasonAll is XRefEntryException && !recoveryMode) {
          throw XRefParseException();
        }
        cat.setActualNumPages(1);
      }
    }
  }

  Future<void> cleanup([bool manuallyTriggered = false]) async {
    _pagePromises.clear();
    if (catalog != null) {
      await catalog!.cleanup(manuallyTriggered: manuallyTriggered);
    } else {
      clearGlobalCaches();
    }
  }

  Future<void> _collectFieldObjects(
    String name,
    Ref? parentRef,
    Object? fieldRef,
    Map<String, List<Future<Map<String, dynamic>?>>> promises,
    AnnotationGlobals annotationGlobals,
    RefSet visitedRefs,
    RefSetCache orphanFields,
  ) async {
    if (fieldRef is! Ref || visitedRefs.has(fieldRef)) {
      return;
    }
    visitedRefs.put(fieldRef);
    final field = await xref.fetchAsync(fieldRef);
    if (field is! Dict) {
      return;
    }
    final subtypeObj = await field.getAsync('Subtype');
    final subtype = subtypeObj is Name ? subtypeObj.name : null;
    // Skip unrelated annotation types (see issue 19281).
    switch (subtype) {
      case 'Link':
        return;
    }
    if (field.has('T')) {
      final partName = _pdfString(await field.getAsync('T'));
      name = name.isEmpty ? partName : '$name.$partName';
    } else {
      Object? obj = field;
      while (true) {
        obj = (obj as Dict).getRaw('Parent') ?? parentRef;
        if (obj is Ref) {
          if (visitedRefs.has(obj)) {
            break;
          }
          obj = await xref.fetchAsync(obj);
        }
        if (obj is! Dict) {
          break;
        }
        if (obj.has('T')) {
          final partName = _pdfString(await obj.getAsync('T'));
          name = name.isEmpty ? partName : '$name.$partName';
          break;
        }
      }
    }

    if (parentRef != null &&
        !field.has('Parent') &&
        isName(field.get('Subtype'), 'Widget')) {
      // We've a parent from the Fields array, but the field hasn't.
      orphanFields.put(fieldRef, parentRef);
    }

    promises.putIfAbsent(name, () => <Future<Map<String, dynamic>?>>[]).add(
          AnnotationFactory.create(
            xref,
            fieldRef,
            annotationGlobals,
            /* idFactory = */ null,
            /* collectFields */ true,
            orphanFields,
            /* collectByType */ null,
            /* pageRef */ null,
          )
              .then((annotation) => annotation?.getFieldObject())
              .catchError((Object reason) {
            warn('#collectFieldObjects: "$reason".');
            return null;
          }),
        );

    if (!field.has('Kids')) {
      return;
    }
    final kids = await field.getAsync('Kids');
    if (kids is List) {
      for (final kid in kids) {
        await _collectFieldObjects(
          name,
          fieldRef,
          kid,
          promises,
          annotationGlobals,
          visitedRefs,
          orphanFields,
        );
      }
    }
  }

  static String _pdfString(Object? value) =>
      value is String ? stringToPDFString(value) : '${value ?? ''}';

  Future<Map<String, dynamic>?>? _fieldObjects;

  /// The form fields of the document: `allFields` maps the fully qualified
  /// field names to their field objects (see `Annotation.getFieldObject`),
  /// `orphanFields` is a `RefSetCache` of the widgets whose parent is only
  /// known from the /Fields array.
  Future<Map<String, dynamic>?> get fieldObjects =>
      _fieldObjects ??= _parseFieldObjects();

  Future<Map<String, dynamic>?> _parseFieldObjects() async {
    final formInfo = await pdfManager.ensureDoc('formInfo');
    if (formInfo is! Map || formInfo['hasFields'] != true) {
      return null;
    }
    final annotationGlobals = await this.annotationGlobals;
    if (annotationGlobals == null) {
      return null;
    }
    final acroForm = annotationGlobals.acroForm;

    final visitedRefs = RefSet();
    final allFields = <String, List<Map<String, dynamic>>>{};
    final fieldPromises = <String, List<Future<Map<String, dynamic>?>>>{};
    final orphanFields = RefSetCache();
    final fields = acroForm.get('Fields');
    for (final fieldRef in fields is List ? fields : const <dynamic>[]) {
      await _collectFieldObjects(
        '',
        null,
        fieldRef,
        fieldPromises,
        annotationGlobals,
        visitedRefs,
        orphanFields,
      );
    }

    final allPromises = <Future<void>>[];
    for (final entry in fieldPromises.entries) {
      allPromises.add(
        Future.wait(entry.value).then((fields) {
          final nonNullFields =
              fields.whereType<Map<String, dynamic>>().toList();
          if (nonNullFields.isNotEmpty) {
            allFields[entry.key] = nonNullFields;
          }
        }),
      );
    }
    await Future.wait(allPromises);

    return <String, dynamic>{
      'allFields': allFields.isNotEmpty ? allFields : null,
      'orphanFields': orphanFields,
    };
  }

  Future<bool>? _hasJSActions;

  Future<bool> get hasJSActions => _hasJSActions ??=
      pdfManager.ensureDoc('_parseHasJSActions').then((value) => value == true);

  Future<bool> parseHasJSActions() async {
    final results = await Future.wait<dynamic>([
      pdfManager.ensureCatalog('jsActions'),
      pdfManager.ensureDoc('fieldObjects'),
    ]);
    final catalogJsActions = results[0];
    final fieldObjects = results[1];

    if (catalogJsActions != null) {
      return true;
    }
    final allFields = fieldObjects is Map ? fieldObjects['allFields'] : null;
    if (allFields is Map) {
      return allFields.values.any(
        (fieldObject) =>
            (fieldObject as List).any((object) => object['actions'] != null),
      );
    }
    return false;
  }

  List<String>? get calculationOrderIds {
    final calculationOrder = catalog?.acroForm?.get('CO');
    if (calculationOrder is! List || calculationOrder.isEmpty) {
      return shadow(this, 'calculationOrderIds', null);
    }

    final ids = <String>[];
    for (final id in calculationOrder) {
      if (id is Ref) {
        ids.add(id.toString());
      }
    }
    return shadow(this, 'calculationOrderIds', ids.isNotEmpty ? ids : null);
  }

  Future<AnnotationGlobals?>? _annotationGlobals;

  Future<AnnotationGlobals?> get annotationGlobals =>
      _annotationGlobals ??= AnnotationFactory.createGlobals(pdfManager);
}

/// The evaluator state used by `PDFDocument.loadXfaResources`: as upstream
/// (an object whose `font` setter pushes the loaded fonts and whose `clone`
/// returns itself), it collects the fonts set by `handleSetFont`.
class _XfaFontsState extends EvalState {
  _XfaFontsState(this._pdfFonts);

  final List<XFAPdfFont> _pdfFonts;
  Object? _font;

  @override
  Object? get font => _font;

  @override
  set font(Object? font) {
    _font = font;
    final pdfFont = XfaPdfFont.fromFont(font);
    if (pdfFont != null) {
      _pdfFonts.add(pdfFont);
    }
  }

  @override
  EvalState clone({bool newPath = false}) => this;
}
