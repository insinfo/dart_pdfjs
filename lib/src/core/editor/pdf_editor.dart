// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of pdf.js `src/core/editor/pdf_editor.js`: page extraction,
/// reordering and merging of one or more PDF documents into a brand new PDF
/// file.
///
/// The objects reachable from the kept pages are copied (with new
/// references) into an in-memory "xref" and the new file is then written
/// from scratch with [incrementalUpdate], optionally using object streams.
/// Named destinations, page labels, structure trees, AcroForms, outlines
/// and embedded files are merged and deduplicated as upstream does.
///
/// Differences with the JavaScript implementation:
/// - the asynchronous object copies are performed sequentially (upstream
///   runs them concurrently with `Promise.all`), so the numbering of the new
///   objects may differ although the produced documents are equivalent;
/// - name trees are sorted with [String.compareTo] (code unit order) since
///   Dart has no `localeCompare`; this is also the order used by the
///   binary search of [NameTree];
/// - two upstream slips are fixed: `#fixFields` iterates the field
///   references (`items()`) instead of the cache values, and the resources
///   of the already cloned appearance streams are looked up in the new
///   document instead of the source one (`#cloneFields`).
library;

import 'dart:typed_data';

import '../../shared/message_handler.dart';
import '../../shared/util.dart';
import '../annotation.dart';
import '../base_stream.dart';
import '../core_utils.dart';
import '../decrypt_stream.dart';
import '../document.dart';
import '../name_number_tree.dart';
import '../primitives.dart';
import '../stream.dart';
import '../struct_tree.dart';
import '../worker.dart';
import '../writer.dart';
import '../xref.dart';

const int _maxLeavesPerPagesNode = 16;
const int _maxInNameTreeNode = 64;

/// The pages to take from a document, see [PDFEditor.extractPages].
class PageInfo {
  const PageInfo({
    required this.document,
    this.includePages,
    this.excludePages,
    this.pageIndices,
    this.insertAfter,
  });

  /// The source document; `null` entries are ignored.
  final PDFDocument? document;

  /// Included ranges (inclusive, `[start, end]` as a `List<int>`) or indices
  /// (`int`).
  final List<Object>? includePages;

  /// Excluded ranges (inclusive, `[start, end]` as a `List<int>`) or indices
  /// (`int`).
  final List<Object>? excludePages;

  /// Position of the pages in the final document.
  final List<int>? pageIndices;

  /// 0-based index in the base sequential document after which to insert the
  /// pages. Sequential pageInfos (those without pageIndices) have their
  /// indices shifted to accommodate the insertion. Cannot be combined with
  /// pageIndices.
  final int? insertAfter;

  PageInfo _withPageIndices(List<int> indices) => PageInfo(
        document: document,
        includePages: includePages,
        excludePages: excludePages,
        pageIndices: indices,
      );
}

class _PageData {
  _PageData(this.page, this.documentData) {
    documentData.pagesMap.put(page.ref, this);
  }

  final Page page;
  final _DocumentData documentData;
  List<Object?>? annotations;
  // Named destinations which points to this page.
  Set<String>? pointingNamedDestinations;
}

class _DocumentData {
  _DocumentData(this.document);

  final PDFDocument document;
  Map<String, dynamic>? rawDestinations;
  Map<String, List<dynamic>>? destinations;
  Map<dynamic, dynamic>? pageLabels;
  final RefSetCache pagesMap = RefSetCache();
  final RefSetCache oldRefMapping = RefSetCache();
  final Map<String, String> dedupNamedDestinations = <String, String>{};
  final Set<String> usedNamedDestinations = <String>{};
  final RefSetCache postponedRefCopies = RefSetCache();
  final Set<int> usedStructParents = <int>{};
  final Map<int, int> oldStructParentMapping = <int, int>{};
  StructTreeRoot? structTreeRoot;
  Map<dynamic, dynamic>? parentTree;
  Map<dynamic, dynamic>? idTree;
  Dict? roleMap;
  Dict? classMap;
  List<dynamic>? namespaces;
  List<dynamic>? structTreeAF;
  List<dynamic>? structTreePronunciationLexicon = <dynamic>[];
  Dict? acroForm;
  String acroFormDefaultAppearance = '';
  Dict? acroFormDefaultResources;
  num acroFormQ = 0;
  bool hasSignatureAnnotations = false;
  final RefSetCache fieldToParent = RefSetCache();
  List<_OutlineItem>? outline;
  Map<dynamic, dynamic>? embeddedFiles;

  Ref? newRefFor(Object? oldRef) {
    final ref = oldRefMapping.get(oldRef);
    return ref is Ref ? ref : null;
  }
}

/// An outline item as returned by `Catalog.documentOutlineForEditor`.
class _OutlineItem {
  _OutlineItem({
    required this.title,
    required this.dest,
    required this.action,
    required this.url,
    required this.unsafeUrl,
    required this.attachment,
    required this.setOCGState,
    required this.count,
    required this.bold,
    required this.italic,
    required this.color,
    required this.rawDict,
    required this.items,
    this.documentData,
  });

  factory _OutlineItem.fromMap(Map<dynamic, dynamic> map) {
    final items = map['items'];
    final count = map['count'];
    final color = map['color'];
    final rawDict = map['rawDict'];
    return _OutlineItem(
      title: map['title']?.toString() ?? '',
      dest: map['dest'],
      action: map['action'],
      url: map['url'],
      unsafeUrl: map['unsafeUrl'],
      attachment: map['attachment'],
      setOCGState: map['setOCGState'],
      count: count is num ? count.toInt() : null,
      bold: map['bold'] == true,
      italic: map['italic'] == true,
      color: color is List ? [for (final c in color) (c as num)] : null,
      rawDict: rawDict is Dict ? rawDict : null,
      items: [
        if (items is List)
          for (final item in items)
            if (item is Map) _OutlineItem.fromMap(item),
      ],
    );
  }

  final String title;
  final Object? dest;
  final Object? action;
  final Object? url;
  final Object? unsafeUrl;
  final Object? attachment;
  final Object? setOCGState;
  final int? count;
  final bool bold;
  final bool italic;
  final List<num>? color;
  final Dict? rawDict;
  final List<_OutlineItem> items;
  final _DocumentData? documentData;
  Ref? ref;

  _OutlineItem copyWith({
    required Object? dest,
    required List<_OutlineItem> items,
    required _DocumentData documentData,
  }) =>
      _OutlineItem(
        title: title,
        dest: dest,
        action: action,
        url: url,
        unsafeUrl: unsafeUrl,
        attachment: attachment,
        setOCGState: setOCGState,
        count: count,
        bold: bold,
        italic: italic,
        color: color,
        rawDict: rawDict,
        items: items,
        documentData: documentData,
      );
}

/// A ParentTree entry whose value still refers to objects of the source
/// document: it's fixed once all the struct trees have been cloned.
class _PendingParent {
  const _PendingParent(this.oldRefMapping, this.parent);

  final RefSetCache oldRefMapping;
  final Object? parent;
}

class _NewAnnotationsParams {
  _NewAnnotationsParams({
    required this.handler,
    required this.task,
    required this.newAnnotationsByPage,
    required this.imagesPromises,
  });

  final MessageHandler? handler;
  final WorkerTask? task;
  final Map<int, List<Map<String, dynamic>>>? newAnnotationsByPage;
  final Map<String, Future<StampImage>>? imagesPromises;
}

class _FieldStackEntry {
  _FieldStackEntry({
    required this.kids,
    required this.newKids,
    required this.oldParentRef,
    required this.parent,
  });

  final List<dynamic> kids;
  final List<Object?> newKids;
  int pos = 0;
  final Ref? oldParentRef;
  Ref? parentRef;
  final Dict? parent;
}

/// A minimal xref used by the objects of the new document: it resolves the
/// references to the objects stored in [PDFEditor.xref].
class XRefWrapper {
  XRefWrapper(this.entries, this._getNewRef);

  final List<Object?> entries;
  final Ref Function() _getNewRef;

  dynamic fetch(Object? ref, [bool suppressEncryption = false]) {
    if (ref is Ref) {
      return ref.num < entries.length ? entries[ref.num] : null;
    }
    return ref;
  }

  Future<dynamic> fetchIfRefAsync(Object? ref,
          [bool suppressEncryption = false]) =>
      Future<dynamic>.value(fetch(ref));

  dynamic fetchIfRef(Object? ref, [bool suppressEncryption = false]) =>
      fetch(ref);

  Future<dynamic> fetchAsync(Object? ref, [bool suppressEncryption = false]) =>
      Future<dynamic>.value(fetch(ref));

  Ref getNewTemporaryRef() => _getNewRef();
}

/// Returns the stream holding the raw (still encoded) data of [stream], like
/// `BaseStream.prototype.getOriginalStream` in pdf.js: decoding streams are
/// unwrapped, except the decrypting ones.
BaseStream _getOriginalStream(BaseStream stream) {
  if (stream is DecryptStream) {
    return stream;
  }
  final inner = stream.stream;
  return inner == null ? stream : _getOriginalStream(inner);
}

/// Equivalent of `Stream.prototype.clone`/`DecodeStream.prototype.clone`.
Stream _cloneStream(BaseStream stream) {
  final dict = stream.dict;
  final newDict = dict is Dict ? dict.clone() : null;
  if (stream is Stream) {
    return Stream(
        stream.bytes, stream.start, stream.end - stream.start, newDict);
  }
  // Make sure it has been fully read.
  stream.reset();
  final bytes = stream.getBytes();
  return Stream(bytes, 0, bytes.length, newDict);
}

Map<String, dynamic>? _asStringMap(Object? value) => switch (value) {
      final Map<String, dynamic> map => map,
      final Map<dynamic, dynamic> map => Map<String, dynamic>.from(map),
      _ => null,
    };

class PDFEditor {
  PDFEditor({
    this.useObjectStreams = true,
    this.title = '',
    this.author = '',
  }) : objStreamRefs = useObjectStreams ? <int>{} : null {
    xrefWrapper = XRefWrapper(xref, () => newRef);
    final (newRootRef, newRootDict) = newDict;
    rootRef = newRootRef;
    rootDict = newRootDict;
    final (newInfoRef, newInfoDict) = newDict;
    infoRef = newInfoRef;
    infoDict = newInfoDict;
    final (newPagesRef, newPagesDict) = newDict;
    pagesRef = newPagesRef;
    pagesDict = newPagesDict;
  }

  // Whether the edited PDF contains only one file. This is used to determine
  // if we can handle some potential duplications.
  // For example, there are no obvious way to dedup page labels when merging
  // multiple PDF files.
  bool hasSingleFile = false;

  // Whether the edited PDF contains only one file used one or more times.
  // This is used to determine if we can preserve some information such as
  // passwords.
  bool isSingleFile = false;

  _NewAnnotationsParams? _newAnnotationsParams;

  _DocumentData? _currentDocument;

  final List<_PageData?> _oldPages = <_PageData?>[];

  /// The slots of [_oldPages] which have been reserved (`undefined` vs
  /// `null` upstream).
  final Set<int> _reservedPages = <int>{};

  /// The resolved page counts of the source documents (`numPages` is a
  /// [Future] for XFA documents).
  final Map<PDFDocument, int> _numPages = <PDFDocument, int>{};

  final List<Ref> newPages = <Ref>[];

  /// The objects of the new document, indexed by object number.
  final List<Object?> xref = <Object?>[null];

  late final XRefWrapper xrefWrapper;

  int newRefCount = 1;

  Ref? namesRef;

  Dict? namesDict;

  String version = '1.7';

  List<(int, Dict?)>? pageLabels;

  final Map<String, List<dynamic>> namedDestinations =
      <String, List<dynamic>>{};

  final Map<int, Object?> parentTree = <int, Object?>{};

  final List<Ref> structTreeKids = <Ref>[];

  final Map<String, Object?> idTree = <String, Object?>{};

  final Dict classMap = Dict();

  final Dict roleMap = Dict();

  final Map<String, Object?> namespaces = <String, Object?>{};

  final List<Object?> structTreeAF = <Object?>[];

  final List<Object?> structTreePronunciationLexicon = <Object?>[];

  final List<Object?> fields = <Object?>[];

  String acroFormDefaultAppearance = '';

  Object? acroFormDefaultResources;

  bool acroFormNeedAppearances = false;

  int acroFormSigFlags = 0;

  List<Ref>? acroFormCalculationOrder;

  num acroFormQ = 0;

  List<_OutlineItem>? _outlineItems;

  final Map<String, Object?> embeddedFiles = <String, Object?>{};

  final bool useObjectStreams;

  final Set<int>? objStreamRefs;

  final String title;

  final String author;

  late final Ref rootRef;
  late final Dict rootDict;
  late final Ref infoRef;
  late final Dict infoDict;
  late final Ref pagesRef;
  late final Dict pagesDict;

  /// Get a new reference for an object in the PDF.
  Ref get newRef {
    final ref = Ref.get(newRefCount++, 0);
    while (xref.length <= ref.num) {
      xref.add(null);
    }
    return ref;
  }

  /// Create a new dictionary and its reference.
  (Ref, Dict) get newDict {
    final ref = newRef;
    final dict = Dict();
    xref[ref.num] = dict;
    return (ref, dict);
  }

  Dict _xrefDict(Ref ref) => xref[ref.num]! as Dict;

  /// Clone an object in the PDF.
  Future<Ref> _cloneObject(Object? obj, XRef xref) async {
    final ref = newRef;
    this.xref[ref.num] = await _collectDependencies(obj, true, xref);
    return ref;
  }

  Dict cloneDict(Dict dict) {
    final newDict = dict.clone();
    newDict.xref = xrefWrapper;
    return newDict;
  }

  /// Collect the dependencies of an object and create new references for each
  /// dependency.
  Future<Object?> _collectDependencies(
    Object? obj,
    bool mustClone,
    XRef xref,
  ) async {
    final currentDocument = _currentDocument!;
    if (obj is Ref) {
      final oldRefMapping = currentDocument.oldRefMapping;
      var newRef = oldRefMapping.get(obj);
      if (newRef is Ref) {
        return newRef;
      }
      final oldRef = obj;
      final Object? fetched = await xref.fetchAsync(oldRef);
      if (fetched is num) {
        // Simple value; no need to create a new reference.
        return fetched;
      }

      final ref = this.newRef;
      oldRefMapping.put(oldRef, ref);

      assert(
        !(fetched is Dict &&
            isName(fetched.get('Type'), 'Page') &&
            !currentDocument.pagesMap.has(oldRef)),
        'Add a deleted page to the document is not supported.',
      );

      this.xref[ref.num] = await _collectDependencies(fetched, true, xref);
      return ref;
    }
    final postponedRefCopies = currentDocument.postponedRefCopies;
    if (obj is List) {
      final array = mustClone ? List<dynamic>.of(obj) : obj;
      for (var i = 0, ii = array.length; i < ii; i++) {
        final item = array[i];
        final postponedActions =
            item is Ref ? postponedRefCopies.get(item) : null;
        if (postponedActions is List<void Function(Ref?)>) {
          // The object is a reference that needs to be copied later.
          final index = i;
          postponedActions.add((ref) => array[index] = ref);
          continue;
        }
        array[i] = await _collectDependencies(item, true, xref);
      }
      return array;
    }
    Dict? dict;
    Object? result = obj;
    if (obj is BaseStream) {
      final stream = _cloneStream(_getOriginalStream(obj));
      result = stream;
      dict = stream.dict is Dict ? stream.dict as Dict : null;
      dict?.xref = xrefWrapper;
    } else if (obj is Dict) {
      if (mustClone) {
        dict = obj.clone();
        dict.xref = xrefWrapper;
        result = dict;
      } else {
        dict = obj;
      }
    }
    if (dict != null) {
      final target = dict;
      for (final MapEntry(:key, value: rawObj)
          in target.getRawEntries().toList()) {
        final postponedActions =
            rawObj is Ref ? postponedRefCopies.get(rawObj) : null;
        if (postponedActions is List<void Function(Ref?)>) {
          // The object is a reference that needs to be copied later.
          postponedActions.add((ref) => target.set(key, ref));
          continue;
        }
        target.set(key, await _collectDependencies(rawObj, true, xref));
      }
    }

    return result;
  }

  Future<Ref?> _cloneStructTreeNode(
    Ref? parentStructRef,
    Dict node,
    XRef xref,
    RefSet removedStructElements,
    Map<String, String> dedupIDs,
    Map<String, String> dedupClasses,
    Map<String, String> dedupRoles, [
    RefSet? visited,
  ]) async {
    visited ??= RefSet();
    final currentDocument = _currentDocument!;
    final pagesMap = currentDocument.pagesMap;
    final oldRefMapping = currentDocument.oldRefMapping;
    final pg = node.getRaw('Pg');
    if (pg is Ref && !pagesMap.has(pg)) {
      return null;
    }
    Object? kids;
    final k = kids = node.getRaw('K');
    if (k is Ref) {
      // We're only interested by ref referencing nodes and not an array.
      if (visited.has(k)) {
        return null;
      }
      kids = await xref.fetchAsync(k);
      if (kids is! List) {
        kids = <dynamic>[k];
      }
    }
    final kidsList = kids is List ? kids : <dynamic>[kids];
    final newKids = <Object?>[];
    final structElemIndices = <int>[];
    for (Object? kid in kidsList) {
      final kidRef = kid is Ref ? kid : null;
      if (kidRef != null) {
        if (visited.has(kidRef)) {
          continue;
        }
        visited.put(kidRef);
        kid = await xref.fetchAsync(kidRef);
      }
      if (kid is num) {
        newKids.add(kid);
        continue;
      }
      if (kid is! Dict) {
        continue;
      }
      final pgRef = kid.getRaw('Pg');
      if (pgRef is Ref && !pagesMap.has(pgRef)) {
        continue;
      }
      final type = kid.get('Type');
      if (type == null || isName(type, 'StructElem')) {
        var setAsSpan = false;
        if (kidRef != null && removedStructElements.has(kidRef)) {
          if (!isName(kid.get('S'), 'Link')) {
            continue;
          }
          // A link annotation has been removed but we still need to keep the
          // node in order to preserve the structure tree. Mark it as a Span
          // so that it doesn't affect the semantics.
          setAsSpan = true;
        }
        final newKidRef = await _cloneStructTreeNode(
          kidRef,
          kid,
          xref,
          removedStructElements,
          dedupIDs,
          dedupClasses,
          dedupRoles,
          visited,
        );
        if (newKidRef != null) {
          structElemIndices.add(newKids.length);
          newKids.add(newKidRef);
          if (kidRef != null) {
            oldRefMapping.put(kidRef, newKidRef);
          }
          if (setAsSpan) {
            _xrefDict(newKidRef).setIfName('S', 'Span');
          }
        }
        continue;
      }
      if (isName(type, 'OBJR')) {
        if (kidRef == null) {
          continue;
        }
        final newKidRef = currentDocument.newRefFor(kidRef);
        if (newKidRef == null) {
          continue;
        }
        final newKid = _fetchNew(newKidRef);
        // Fix the missing StructParent entry in the referenced object.
        final objRef = newKid is Dict ? newKid.getRaw('Obj') : null;
        if (objRef is Ref) {
          final obj = _fetchNew(objRef);
          if (obj is Dict &&
              !obj.has('StructParent') &&
              parentStructRef != null) {
            final structParent = parentTree.length;
            parentTree[structParent] =
                _PendingParent(oldRefMapping, parentStructRef);
            obj.set('StructParent', structParent);
          }
        }
        newKids.add(newKidRef);
        continue;
      }
      if (isName(type, 'MCR')) {
        final newKid = await _collectDependencies(kidRef ?? kid, true, xref);
        newKids.add(newKid);
        continue;
      }
      if (kidRef != null) {
        final newKidRef = await _collectDependencies(kidRef, true, xref);
        newKids.add(newKidRef);
      }
    }
    if (kidsList.isNotEmpty && newKids.isEmpty) {
      return null;
    }

    final newNodeRef = newRef;
    final newNode = cloneDict(node);
    this.xref[newNodeRef.num] = newNode;
    // Don't collect for ID or C since they will be fixed later.
    newNode.delete('ID');
    newNode.delete('C');
    newNode.delete('K');
    newNode.delete('P');
    newNode.delete('S');
    await _collectDependencies(newNode, false, xref);

    // Fix the class names.
    final classNames = node.get('C');
    if (classNames is Name) {
      final newClassName = dedupClasses[classNames.name];
      if (newClassName != null) {
        newNode.set('C', Name.get(newClassName));
      } else {
        newNode.set('C', classNames);
      }
    } else if (classNames is List) {
      final newClassNames = <Name>[];
      for (final className in classNames) {
        if (className is Name) {
          final newClassName = dedupClasses[className.name];
          if (newClassName != null) {
            newClassNames.add(Name.get(newClassName));
          } else {
            newClassNames.add(className);
          }
        }
      }
      newNode.set('C', newClassNames);
    }

    // Fix the role name.
    final roleName = node.get('S');
    if (roleName is Name) {
      final newRoleName = dedupRoles[roleName.name];
      if (newRoleName != null) {
        newNode.set('S', Name.get(newRoleName));
      } else {
        newNode.set('S', roleName);
      }
    }

    // Fix the ID.
    final id = node.get('ID');
    if (id is String) {
      final stringId = stringToPDFString(id, keepEscapeSequence: false);
      final newId = dedupIDs[stringId];
      if (newId != null) {
        newNode.set('ID', stringToAsciiOrUTF16BE(newId));
      } else {
        newNode.set('ID', id);
      }
    }

    // Table headers may contain IDs that need to be deduplicated.
    final Object? attributes = newNode.get('A');
    if (attributes != null) {
      final attributesList = attributes is List ? attributes : [attributes];
      for (Object? attr in attributesList) {
        attr = xrefWrapper.fetch(attr);
        if (attr is! Dict) {
          continue;
        }
        if (isName(attr.get('O'), 'Table') && attr.has('Headers')) {
          final headers = xrefWrapper.fetch(attr.getRaw('Headers'));
          if (headers is List) {
            for (var i = 0, ii = headers.length; i < ii; i++) {
              final header = headers[i];
              if (header is! String) {
                continue;
              }
              final newId = dedupIDs[
                  stringToPDFString(header, keepEscapeSequence: false)];
              if (newId != null) {
                headers[i] = newId;
              }
            }
          }
        }
      }
    }

    for (final index in structElemIndices) {
      final structElemRef = newKids[index]! as Ref;
      final structElem = _xrefDict(structElemRef);
      structElem.set('P', newNodeRef);
    }

    if (newKids.length == 1) {
      newNode.set('K', newKids[0]);
    } else if (newKids.length > 1) {
      newNode.set('K', newKids);
    }

    return newNodeRef;
  }

  Object? _fetchNew(Ref ref) => ref.num < xref.length ? xref[ref.num] : null;

  bool _isInRanges(int i, List<List<int>> ranges) {
    for (final [start, end] in ranges) {
      if (i >= start && i <= end) {
        return true;
      }
    }
    return false;
  }

  static List<int> _toRange(Object page) {
    final range = page as List;
    return [(range[0] as num).toInt(), (range[1] as num).toInt()];
  }

  /// Return the document-local page indices that pass the include/exclude
  /// filters for the given pageInfo, in document order.
  List<int> _getFilteredPageIndices(PageInfo pageInfo) {
    final document = pageInfo.document;
    if (document == null) {
      return <int>[];
    }
    Set<int>? keptIndices, deletedIndices;
    List<List<int>>? keptRanges, deletedRanges;
    for (final page in pageInfo.includePages ?? const <Object>[]) {
      if (page is List) {
        (keptRanges ??= <List<int>>[]).add(_toRange(page));
      } else {
        (keptIndices ??= <int>{}).add((page as num).toInt());
      }
    }
    for (final page in pageInfo.excludePages ?? const <Object>[]) {
      if (page is List) {
        (deletedRanges ??= <List<int>>[]).add(_toRange(page));
      } else {
        (deletedIndices ??= <int>{}).add((page as num).toInt());
      }
    }
    final indices = <int>[];
    for (var i = 0, ii = _numPages[document] ?? 0; i < ii; i++) {
      if (deletedIndices?.contains(i) ?? false) {
        continue;
      }
      if (deletedRanges != null && _isInRanges(i, deletedRanges)) {
        continue;
      }
      var takePage = false;
      if (keptIndices != null) {
        takePage = keptIndices.contains(i);
      }
      if (!takePage && keptRanges != null) {
        takePage = _isInRanges(i, keptRanges);
      }
      if (!takePage && keptIndices == null && keptRanges == null) {
        takePage = true;
      }
      if (takePage) {
        indices.add(i);
      }
    }
    return indices;
  }

  /// Resolve insertAfter pageInfos by converting them (and sequential
  /// pageInfos) to explicit pageIndices, shifting indices to accommodate each
  /// insertion.
  /// insertAfter values are relative to the base sequential sequence (i.e. the
  /// concatenation of pages from pageInfos that have neither pageIndices nor
  /// insertAfter), so they are independent of each other.
  List<PageInfo> _resolveInsertAfterIndices(List<PageInfo> pageInfos) {
    // Single pass: build the base sequential sequence and collect insertAfter
    // entries, computing each pageInfo's filtered page count only once and
    // only for pageInfos that actually contribute pages.
    final sequence = <int>[]; // each element is the index into pageInfos
    final insertAfterList = <({int i, int insertAfter, int count})>[];
    for (var i = 0; i < pageInfos.length; i++) {
      final info = pageInfos[i];
      if (info.document == null || info.pageIndices != null) {
        continue;
      }
      final count = _getFilteredPageIndices(info).length;
      final insertAfter = info.insertAfter;
      if (insertAfter == null) {
        for (var j = 0; j < count; j++) {
          sequence.add(i);
        }
      } else {
        insertAfterList.add((i: i, insertAfter: insertAfter, count: count));
      }
    }

    // Sort by insertAfter value so that each value is interpreted relative to
    // the same base sequential sequence, then insert into the sequence.
    // The offset accumulates the number of pages already inserted, converting
    // base-relative positions to current-sequence positions.
    insertAfterList.sort((a, b) => a.insertAfter.compareTo(b.insertAfter));
    var offset = 0;
    for (final (:i, :insertAfter, :count) in insertAfterList) {
      // Like `Array.prototype.splice`, clamp the insertion position.
      final insertPos = (insertAfter + 1 + offset).clamp(0, sequence.length);
      sequence.insertAll(insertPos, List<int>.filled(count, i));
      offset += count;
    }

    // Map each pageInfo index to its final positions in the sequence.
    final pageIndicesArr = List<List<int>?>.filled(pageInfos.length, null);
    for (var pos = 0; pos < sequence.length; pos++) {
      final infoIdx = sequence[pos];
      (pageIndicesArr[infoIdx] ??= <int>[]).add(pos);
    }

    // Return updated pageInfos: sequential and insertAfter pageInfos now have
    // explicit pageIndices; already-indexed pageInfos are left unchanged.
    return [
      for (var i = 0; i < pageInfos.length; i++)
        if (pageInfos[i].document == null || pageInfos[i].pageIndices != null)
          pageInfos[i]
        else
          pageInfos[i]._withPageIndices(pageIndicesArr[i] ?? <int>[]),
    ];
  }

  void _reservePage(int index) {
    while (_oldPages.length <= index) {
      _oldPages.add(null);
    }
    _reservedPages.add(index);
  }

  /// Extract pages from the given documents.
  ///
  /// [annotationStorage] contains the annotations to be merged into the new
  /// document; [handler] is the message handler to use for processing the
  /// annotations and [task] the worker task to use for reporting progress
  /// and cancellation.
  Future<Uint8List> extractPages(
    List<PageInfo> pageInfos, [
    Map<String, dynamic>? annotationStorage,
    MessageHandler? handler,
    WorkerTask? task,
  ]) async {
    for (final info in pageInfos) {
      final document = info.document;
      if (document != null && !_numPages.containsKey(document)) {
        _numPages[document] = await document.numPages;
      }
    }
    if (pageInfos.any((info) => info.insertAfter != null)) {
      pageInfos = _resolveInsertAfterIndices(pageInfos);
    }
    final promises = <Future<void>>[];
    var newIndex = 0;
    isSingleFile = pageInfos.length == 1 ||
        pageInfos.every((info) => info.document == pageInfos[0].document);
    hasSingleFile = pageInfos.length == 1;
    final allDocumentData = <_DocumentData>[];

    if (annotationStorage != null) {
      _newAnnotationsParams = _NewAnnotationsParams(
        handler: handler,
        task: task,
        newAnnotationsByPage: getNewAnnotationsMap(annotationStorage),
        imagesPromises: AnnotationFactory.generateImages(
          [
            for (final value in annotationStorage.values)
              if (_asStringMap(value) case final annotation?) annotation,
          ],
          xrefWrapper,
          true,
        ),
      );
    }

    for (final pageInfo in pageInfos) {
      final document = pageInfo.document;
      if (document == null) {
        continue;
      }
      final pageIndices = pageInfo.pageIndices;
      if (pageIndices != null) {
        newIndex = -1;
      }
      final documentData = _DocumentData(document);
      allDocumentData.add(documentData);
      promises.add(_collectDocumentData(documentData));
      var pageIndex = 0;
      for (final i in _getFilteredPageIndices(pageInfo)) {
        int? newPageIndex;
        if (pageIndices != null && pageIndex < pageIndices.length) {
          newPageIndex = pageIndices[pageIndex];
        }
        pageIndex++;
        if (newPageIndex == null) {
          if (newIndex != -1) {
            newPageIndex = newIndex++;
          } else {
            // Find the first available index in the newPages array.
            // This is needed when the pageIndices option is used since the
            // pages can be added in any order.
            var firstFree = 0;
            while (_reservedPages.contains(firstFree)) {
              firstFree++;
            }
            newPageIndex = firstFree;
          }
        }
        // Reserve the slot immediately because the page fetch is async.
        final slot = newPageIndex;
        _reservePage(slot);
        promises.add(document.getPage(i).then((page) {
          _oldPages[slot] = _PageData(page, documentData);
        }));
      }
    }
    await Future.wait(promises);
    promises.clear();

    if (_oldPages.contains(null)) {
      throw StateError(
          'extractPages: the new page indices aren\'t contiguous.');
    }

    _collectValidDestinations(allDocumentData);
    _collectOutlineDestinations(allDocumentData);
    _collectPageLabels();

    for (final page in _oldPages) {
      promises.add(_postCollectPageData(page!));
    }
    await Future.wait(promises);

    _findDuplicateNamedDestinations();
    _setPostponedRefCopies(allDocumentData);

    for (var i = 0, ii = _oldPages.length; i < ii; i++) {
      newPages.add(await _makePageCopy(i));
    }

    _fixPostponedRefCopies(allDocumentData);
    await _mergeStructTrees(allDocumentData);
    await _mergeAcroForms(allDocumentData);
    _buildOutline(allDocumentData);
    await _collectEmbeddedFiles(allDocumentData);

    return writePDF();
  }

  /// Collect the document data.
  Future<void> _collectDocumentData(_DocumentData documentData) async {
    final document = documentData.document;
    final pdfManager = document.pdfManager;
    final xref = document.xref;
    final catalog = document.catalog!;
    Future<T> ensure<T>(T Function() getter) async =>
        await pdfManager.ensure(catalog, getter) as T;

    await Future.wait(<Future<void>>[
      ensure(() => catalog.destinations)
          .then((destinations) => documentData.rawDestinations = destinations),
      ensure(() => catalog.rawPageLabels)
          .then((pageLabels) => documentData.pageLabels = pageLabels),
      ensure(() => catalog.structTreeRoot).then(
          (structTreeRoot) => documentData.structTreeRoot = structTreeRoot),
      ensure(() => catalog.acroForm)
          .then((acroForm) => documentData.acroForm = acroForm),
      ensure(() => catalog.documentOutlineForEditor)
          .then((outline) => documentData.outline = outline == null
              ? null
              : [
                  for (final item in outline)
                    if (item is Map) _OutlineItem.fromMap(item),
                ]),
      ensure(() => catalog.rawEmbeddedFiles)
          .then((ef) => documentData.embeddedFiles = ef),
    ]);
    final structTreeRoot = documentData.structTreeRoot;
    if (structTreeRoot != null) {
      final rootDict = structTreeRoot.dict;
      final parentTree = rootDict.get('ParentTree');
      if (parentTree != null) {
        final numberTree = NumberTree(parentTree, xref);
        documentData.parentTree = numberTree.getAll(isRaw: true);
      }
      final idTree = rootDict.get('IDTree');
      if (idTree != null) {
        final nameTree = NameTree(idTree, xref);
        documentData.idTree = nameTree.getAll(isRaw: true);
      }
      final roleMap = rootDict.get('RoleMap');
      documentData.roleMap = roleMap is Dict ? roleMap : null;
      final classMap = rootDict.get('ClassMap');
      documentData.classMap = classMap is Dict ? classMap : null;
      Object? namespaces = rootDict.get('Namespaces');
      if (namespaces != null && namespaces is! List) {
        namespaces = <dynamic>[namespaces];
      }
      documentData.namespaces = namespaces as List<dynamic>?;
      final af = rootDict.get('AF');
      documentData.structTreeAF = af is List ? af : null;
      final lexicon = rootDict.get('PronunciationLexicon');
      documentData.structTreePronunciationLexicon =
          lexicon is List ? lexicon : null;
    }
  }

  /// Post process the collected page data.
  Future<void> _postCollectPageData(_PageData pageData) async {
    final page = pageData.page;
    final xref = page.xref;
    final annotations = page.annotations;
    final documentData = pageData.documentData;
    final pagesMap = documentData.pagesMap;
    final destinations = documentData.destinations;
    final usedNamedDestinations = documentData.usedNamedDestinations;
    final fieldToParent = documentData.fieldToParent;

    final newAnnotations = List<Object?>.filled(annotations.length, null);
    var hasSignatureAnnotations = documentData.hasSignatureAnnotations;

    // Filter out annotations that are linking to deleted pages.
    for (var newAnnotationIndex = 0;
        newAnnotationIndex < annotations.length;
        newAnnotationIndex++) {
      final Object? annotationRef = annotations[newAnnotationIndex];
      final Object? annotationDict = await xref.fetchIfRefAsync(annotationRef);
      if (annotationDict is! Dict) {
        continue;
      }
      if (!isName(annotationDict.get('Subtype'), 'Link')) {
        if (isName(annotationDict.get('Subtype'), 'Widget')) {
          hasSignatureAnnotations = hasSignatureAnnotations ||
              isName(annotationDict.get('FT'), 'Sig');
          final parentRef = annotationDict.get('Parent');
          // We remove the parent to avoid visiting it when cloning the
          // annotation.
          // It'll be fixed later in #mergeAcroForms when merging the
          // AcroForms.
          annotationDict.delete('Parent');
          fieldToParent.put(annotationRef, parentRef);
        }

        newAnnotations[newAnnotationIndex] = annotationRef;
        continue;
      }
      final action = annotationDict.get('A');
      final Object? dest =
          action is Dict ? action.get('D') : annotationDict.get('Dest');
      if (dest == null /* not a destination */ ||
          (dest is List &&
              (dest.isEmpty || dest[0] is! Ref || pagesMap.has(dest[0])))) {
        // Keep the annotation as is: it isn't linking to a deleted page.
        newAnnotations[newAnnotationIndex] = annotationRef;
      } else if (dest is String) {
        final destString = stringToPDFString(dest, keepEscapeSequence: true);
        if (destinations?.containsKey(destString) ?? false) {
          // Keep the annotation as is: the named destination is valid.
          // Valid named destinations have been collected previously (see
          // #collectValidDestinations).
          newAnnotations[newAnnotationIndex] = annotationRef;
          usedNamedDestinations.add(destString);
        }
      }
    }

    final kept = newAnnotations.where((annot) => annot != null).toList();
    pageData.annotations = kept.isNotEmpty ? kept : null;
    documentData.hasSignatureAnnotations =
        documentData.hasSignatureAnnotations || hasSignatureAnnotations;
  }

  /// Some references cannot be copied right away since they correspond to
  /// some pages that haven't been processed yet. Postpone the copy of those
  /// references.
  void _setPostponedRefCopies(List<_DocumentData> allDocumentData) {
    for (final documentData in allDocumentData) {
      for (final oldPageRef in documentData.pagesMap.keys().toList()) {
        documentData.postponedRefCopies
            .put(oldPageRef, <void Function(Ref?)>[]);
      }
    }
  }

  /// Fix all postponed reference copies.
  void _fixPostponedRefCopies(List<_DocumentData> allDocumentData) {
    for (final documentData in allDocumentData) {
      for (final [oldRef, actions]
          in documentData.postponedRefCopies.items().toList()) {
        final newRef = documentData.newRefFor(oldRef);
        for (final action in actions as List<void Function(Ref?)>) {
          action(newRef);
        }
      }
      documentData.postponedRefCopies.clear();
    }
  }

  void _visitObject(
    Object? obj,
    void Function(Dict dict) callback, [
    RefSet? visited,
  ]) {
    visited ??= RefSet();
    if (obj is Ref) {
      if (!visited.has(obj)) {
        visited.put(obj);
        _visitObject(_fetchNew(obj), callback, visited);
      }
      return;
    }
    if (obj is List) {
      for (final item in obj) {
        _visitObject(item, callback, visited);
      }
      return;
    }
    Dict? dict;
    if (obj is BaseStream) {
      final streamDict = obj.dict;
      dict = streamDict is Dict ? streamDict : null;
    } else if (obj is Dict) {
      dict = obj;
    }
    if (dict != null) {
      callback(dict);
      for (final value in dict.getRawValues().toList()) {
        _visitObject(value, callback, visited);
      }
    }
  }

  Future<void> _mergeStructTrees(List<_DocumentData> allDocumentData) async {
    var newStructParentId = 0;
    final newParentTree = parentTree;
    for (var i = 0, ii = newPages.length; i < ii; i++) {
      final documentData = _oldPages[i]!.documentData;
      final docParentTree = documentData.parentTree;
      final oldRefMapping = documentData.oldRefMapping;
      final oldStructParentMapping = documentData.oldStructParentMapping;
      final usedStructParents = documentData.usedStructParents;
      final xref = documentData.document.xref;
      if (docParentTree == null) {
        continue;
      }
      final pageRef = newPages[i];
      final pageDict = _xrefDict(pageRef);
      final visited = RefSet();
      visited.put(pageRef);

      // Visit the new page in order to collect used StructParent entries.
      _visitObject(pageDict, (dict) {
        final Object? structParent =
            dict.get('StructParent') ?? dict.get('StructParents');
        if (structParent is! num) {
          return;
        }
        final structParentKey = structParent.toInt();
        usedStructParents.add(structParentKey);
        Object? parent = docParentTree[structParentKey];
        final parentRef = parent is Ref ? parent : null;
        if (parentRef != null) {
          final Object? array = xref.fetch(parentRef);
          if (array is List) {
            parent = array;
          }
        }
        if (parent is List && parent.every((ref) => ref == null)) {
          parent = null;
        }
        if (parent == null) {
          if (dict.has('StructParent')) {
            dict.delete('StructParent');
          } else {
            dict.delete('StructParents');
          }
          return;
        }
        var newStructParent = oldStructParentMapping[structParentKey];
        if (newStructParent == null) {
          newStructParent = newStructParentId++;
          oldStructParentMapping[structParentKey] = newStructParent;
          newParentTree[newStructParent] =
              _PendingParent(oldRefMapping, parent);
        }
        if (dict.has('StructParent')) {
          dict.set('StructParent', newStructParent);
        } else {
          dict.set('StructParents', newStructParent);
        }
      }, visited);
    }

    final newIdTree = idTree;
    final newClassMap = classMap;
    final newRoleMap = roleMap;
    final newNamespaces = namespaces;
    final newStructTreeAF = structTreeAF;
    final newStructTreePronunciationLexicon = structTreePronunciationLexicon;
    // Clone the struct tree nodes for each document.
    for (final documentData in allDocumentData) {
      final xref = documentData.document.xref;
      final docParentTree = documentData.parentTree;
      final usedStructParents = documentData.usedStructParents;
      final structTreeRoot = documentData.structTreeRoot;
      final docIdTree = documentData.idTree;
      final docClassMap = documentData.classMap;
      final docRoleMap = documentData.roleMap;
      final docNamespaces = documentData.namespaces;
      final docStructTreeAF = documentData.structTreeAF;
      final docStructTreePronunciationLexicon =
          documentData.structTreePronunciationLexicon;

      if (structTreeRoot == null) {
        continue;
      }

      _currentDocument = documentData;
      // Get all the removed StructElem
      final removedStructElements = RefSet();
      for (final MapEntry(:key, :value)
          in (docParentTree ?? const <dynamic, dynamic>{}).entries) {
        if (!usedStructParents.contains(key) && value is Ref) {
          removedStructElements.put(value);
        }
      }

      // Deduplicate IDs in the ID tree.
      // We keep the old node references since they will be cloned later when
      // cloning the struct tree.
      final dedupIDs = <String, String>{};
      for (final MapEntry(:key, value: nodeRef)
          in (docIdTree ?? const <dynamic, dynamic>{}).entries) {
        final id = key.toString();
        var newIdKey = id;
        if (newIdTree.containsKey(id)) {
          for (var i = 1;; i++) {
            final newId = '${id}_$i';
            if (!newIdTree.containsKey(newId)) {
              dedupIDs[id] = newId;
              newIdKey = newId;
              break;
            }
          }
        }
        newIdTree[newIdKey] = nodeRef;
      }

      final dedupClasses = <String, String>{};
      if (docClassMap != null && docClassMap.size > 0) {
        // Deduplicate ClassMap entries.
        for (final entry in docClassMap.toList()) {
          var className = entry[0] as String;
          final classDict = await _collectDependencies(entry[1], true, xref);
          if (newClassMap.has(className)) {
            for (var i = 1;; i++) {
              final newClassName = '${className}_$i';
              if (!newClassMap.has(newClassName)) {
                dedupClasses[className] = newClassName;
                className = newClassName;
                break;
              }
            }
          }
          newClassMap.set(className, classDict);
        }
      }

      final dedupRoles = <String, String>{};
      if (docRoleMap != null && docRoleMap.size > 0) {
        // Deduplicate RoleMap entries.
        for (final entry in docRoleMap.toList()) {
          final roleName = entry[0] as String;
          final Object? mappedName = entry[1];
          final Object? newMappedName = newRoleMap.get(roleName);
          if (newMappedName == null) {
            newRoleMap.set(roleName, mappedName);
            continue;
          }
          if (newMappedName == mappedName) {
            continue;
          }
          for (var i = 1;; i++) {
            final newRoleName = '${roleName}_$i';
            if (!newRoleMap.has(newRoleName)) {
              dedupRoles[roleName] = newRoleName;
              newRoleMap.set(newRoleName, mappedName);
              break;
            }
          }
        }
      }

      if (docNamespaces != null && docNamespaces.isNotEmpty) {
        for (final namespaceRef in docNamespaces) {
          final Object? namespace = await xref.fetchIfRefAsync(namespaceRef);
          if (namespace is! Dict) {
            continue;
          }
          final Object? ns = namespace.get('NS');
          if (ns is! String || newNamespaces.containsKey(ns)) {
            continue;
          }
          final nsString = stringToPDFString(ns, keepEscapeSequence: false);
          final newNamespace =
              await _collectDependencies(namespace, true, xref);
          newNamespaces[nsString] = newNamespace;
        }
      }

      if (docStructTreeAF != null) {
        for (final afRef in docStructTreeAF) {
          newStructTreeAF.add(await _collectDependencies(afRef, true, xref));
        }
      }

      if (docStructTreePronunciationLexicon != null) {
        for (final lexiconRef in docStructTreePronunciationLexicon) {
          newStructTreePronunciationLexicon
              .add(await _collectDependencies(lexiconRef, true, xref));
        }
      }

      // Get the kids.
      final Object? rootKids = structTreeRoot.dict.get('K');
      if (rootKids == null) {
        continue;
      }
      final kids = rootKids is List ? rootKids : <dynamic>[rootKids];
      for (Object? kid in kids) {
        final kidRef = kid is Ref ? kid : null;
        if (kidRef != null && removedStructElements.has(kidRef)) {
          continue;
        }
        kid = await xref.fetchIfRefAsync(kid);
        if (kid is! Dict) {
          continue;
        }
        final newKidRef = await _cloneStructTreeNode(
          kidRef,
          kid,
          xref,
          removedStructElements,
          dedupIDs,
          dedupClasses,
          dedupRoles,
        );
        if (newKidRef != null) {
          structTreeKids.add(newKidRef);
        }
      }

      // Fix the ID tree.
      for (final MapEntry(:key, value: nodeRef)
          in (docIdTree ?? const <dynamic, dynamic>{}).entries) {
        final id = key.toString();
        final newNodeRef =
            nodeRef is Ref ? documentData.newRefFor(nodeRef) : null;
        final newId = dedupIDs[id] ?? id;
        if (newNodeRef != null) {
          newIdTree[newId] = newNodeRef;
        } else {
          newIdTree.remove(newId);
        }
      }
    }

    for (final MapEntry(:key, :value) in newParentTree.entries.toList()) {
      if (value is! _PendingParent) {
        continue;
      }
      final _PendingParent(:oldRefMapping, :parent) = value;
      if (parent == null) {
        newParentTree.remove(key);
        continue;
      }
      // Some nodes haven't been visited while cloning the struct trees so
      // their ref don't belong to the oldRefMapping. Remove those nodes.
      if (parent is! List) {
        final newParent = oldRefMapping.get(parent);
        if (newParent == null) {
          newParentTree.remove(key);
        } else {
          newParentTree[key] = newParent;
        }
        continue;
      }
      final newParents = [
        for (final ref in parent)
          (ref is Ref ? oldRefMapping.get(ref) as Ref? : null),
      ];
      if (newParents.isEmpty || newParents.every((ref) => ref == null)) {
        newParentTree.remove(key);
        continue;
      }
      newParentTree[key] = newParents;
    }

    _currentDocument = null;
  }

  /// Collect named destinations that are still valid (i.e. pointing to kept
  /// pages).
  void _collectValidDestinations(List<_DocumentData> allDocumentData) {
    // TODO: Handle OpenAction as well.
    for (final documentData in allDocumentData) {
      final destinations = documentData.rawDestinations;
      if (destinations == null) {
        continue;
      }
      final pagesMap = documentData.pagesMap;
      final newDestinations =
          documentData.destinations = <String, List<dynamic>>{};
      for (final MapEntry(:key, value: dest) in destinations.entries) {
        if (dest is! List || dest.isEmpty) {
          continue;
        }
        final pageRef = dest[0];
        final pageData = pageRef is Ref ? pagesMap.get(pageRef) : null;
        if (pageData is! _PageData) {
          continue;
        }
        (pageData.pointingNamedDestinations ??= <String>{}).add(key);
        newDestinations[key] = dest;
      }
    }
  }

  /// Find and rename duplicate named destinations.
  void _findDuplicateNamedDestinations() {
    String getUniqueDestinationName(String name) {
      if (!namedDestinations.containsKey(name)) {
        return name;
      }
      for (var i = 1;; i++) {
        final dedupedName = '${name}_$i';
        if (!namedDestinations.containsKey(dedupedName)) {
          return dedupedName;
        }
      }
    }

    for (var i = 0, ii = _oldPages.length; i < ii; i++) {
      final page = _oldPages[i]!;
      final destinations = page.documentData.destinations;
      final dedupNamedDestinations = page.documentData.dedupNamedDestinations;
      final usedNamedDestinations = page.documentData.usedNamedDestinations;
      var pointingNamedDestinations = page.pointingNamedDestinations;

      if (pointingNamedDestinations == null || destinations == null) {
        // No named destinations pointing to this page.
        continue;
      }
      // Keep only the named destinations that are still used.
      page.pointingNamedDestinations = pointingNamedDestinations =
          pointingNamedDestinations
              .where(usedNamedDestinations.contains)
              .toSet();

      for (final pointingDest in pointingNamedDestinations) {
        if (!usedNamedDestinations.contains(pointingDest)) {
          // If the named destination isn't used, we can keep it as is.
          continue;
        }
        final dest = List<dynamic>.of(destinations[pointingDest]!);
        if (!namedDestinations.containsKey(pointingDest)) {
          // If the named destination hasn't been used yet, we can keep it
          // as is.
          namedDestinations[pointingDest] = dest;
          continue;
        }
        // Create a new unique named destination.
        final newName = getUniqueDestinationName('${pointingDest}_p${i + 1}');
        dedupNamedDestinations[pointingDest] = newName;
        namedDestinations[newName] = dest;
      }
    }
  }

  /// Fix named destinations in the annotations.
  void _fixNamedDestinations(
    List<dynamic> annotations,
    Map<String, String> dedupNamedDestinations,
  ) {
    if (dedupNamedDestinations.isEmpty) {
      return;
    }
    void fixDestination(Dict dict, String key, Object? dest) {
      if (dest is String) {
        dict.set(
          key,
          dedupNamedDestinations[
                  stringToPDFString(dest, keepEscapeSequence: true)] ??
              dest,
        );
      }
    }

    for (final annotRef in annotations) {
      final Object? annotDict =
          annotRef is Ref ? _fetchNew(annotRef) : annotRef;
      if (annotDict is! Dict || !isName(annotDict.get('Subtype'), 'Link')) {
        continue;
      }
      final action = annotDict.get('A');
      if (action is Dict && action.has('D')) {
        final dest = action.get('D');
        fixDestination(action, 'D', dest);
        continue;
      }
      final dest = annotDict.get('Dest');
      fixDestination(annotDict, 'Dest', dest);
    }
  }

  /// Collect named destinations referenced in the outlines so they are kept
  /// when filtering duplicate named destinations.
  void _collectOutlineDestinations(List<_DocumentData> allDocumentData) {
    void collect(
      List<_OutlineItem> items,
      Map<String, List<dynamic>>? destinations,
      Set<String> usedNamedDestinations,
    ) {
      for (final item in items) {
        final dest = item.dest;
        if (dest is String && (destinations?.containsKey(dest) ?? false)) {
          usedNamedDestinations.add(dest);
        }
        if (item.items.isNotEmpty) {
          collect(item.items, destinations, usedNamedDestinations);
        }
      }
    }

    for (final documentData in allDocumentData) {
      final outline = documentData.outline;
      if (outline != null && outline.isNotEmpty) {
        collect(outline, documentData.destinations,
            documentData.usedNamedDestinations);
      }
    }
  }

  /// Check whether an outline item has a valid destination in the output
  /// doc.
  bool _isValidOutlineDest(_OutlineItem item, _DocumentData documentData) {
    final dest = item.dest;
    // External links (including relative URLs that can't be made absolute),
    // named actions, attachments and OCG state changes are always kept.
    if (_isTruthy(item.action) ||
        _isTruthy(item.url) ||
        _isTruthy(item.unsafeUrl) ||
        _isTruthy(item.attachment) ||
        _isTruthy(item.setOCGState)) {
      return true;
    }
    if (!_isTruthy(dest)) {
      return false;
    }
    if (dest is String) {
      final name = documentData.dedupNamedDestinations[dest] ?? dest;
      return namedDestinations.containsKey(name);
    }
    if (dest is List && dest.isNotEmpty && dest[0] is Ref) {
      return documentData.newRefFor(dest[0]) != null;
    }
    return false;
  }

  static bool _isTruthy(Object? value) =>
      value != null && value != false && value != '' && value != 0;

  /// Recursively filter outline items, removing those with no valid
  /// destination and no remaining children.
  List<_OutlineItem> _filterOutlineItems(
    List<_OutlineItem> items,
    _DocumentData documentData,
  ) {
    final result = <_OutlineItem>[];
    for (final item in items) {
      final filteredChildren = _filterOutlineItems(item.items, documentData);
      final hasValidOwnDest = _isValidOutlineDest(item, documentData);
      if (hasValidOwnDest || filteredChildren.isNotEmpty) {
        result.add(item.copyWith(
          // When the item's own destination is invalid (but it has surviving
          // children), clear the destination so the output item is a plain
          // container rather than a broken link.
          dest: hasValidOwnDest ? item.dest : null,
          items: filteredChildren,
          documentData: documentData,
        ));
      }
    }
    return result;
  }

  /// Filter outline trees and collect the result into [_outlineItems].
  /// Must be called after page copies are made (oldRefMapping is populated).
  void _buildOutline(List<_DocumentData> allDocumentData) {
    final outlineItems = <_OutlineItem>[];
    for (final documentData in allDocumentData) {
      final outline = documentData.outline;
      if (outline == null || outline.isEmpty) {
        continue;
      }
      outlineItems.addAll(_filterOutlineItems(outline, documentData));
    }
    _outlineItems = outlineItems.isNotEmpty ? outlineItems : null;
  }

  /// Write the destination or action of an outline item into the given dict.
  Future<void> _setOutlineItemDest(Dict itemDict, _OutlineItem item) async {
    final dest = item.dest;
    final documentData = item.documentData!;
    if (_isTruthy(dest)) {
      if (dest is String) {
        final name = documentData.dedupNamedDestinations[dest] ?? dest;
        itemDict.set('Dest', stringToAsciiOrUTF16BE(name));
      } else if (dest is List) {
        final newDest = List<dynamic>.of(dest);
        if (newDest.isNotEmpty && newDest[0] is Ref) {
          newDest[0] = documentData.newRefFor(newDest[0]) ?? newDest[0];
        }
        itemDict.set('Dest', newDest);
      }
      return;
    }
    // For all other action types (URI, GoToR, Named, SetOCGState, ...) clone
    // the raw action dict from the original document.
    final actionDict = item.rawDict?.get('A');
    if (actionDict is Dict) {
      _currentDocument = documentData;
      final actionRef =
          await _cloneObject(actionDict, documentData.document.xref);
      _currentDocument = null;
      itemDict.set('A', actionRef);
    }
  }

  /// Build and write the document outline (bookmarks) into the output PDF.
  Future<void> _makeOutline() async {
    final outlineItems = _outlineItems;
    if (outlineItems == null || outlineItems.isEmpty) {
      return;
    }

    final (outlineRootRef, outlineRootDict) = newDict;
    outlineRootDict.setIfName('Type', 'Outlines');

    // First pass: allocate a new Ref for every item in the tree.
    void assignRefs(List<_OutlineItem> items) {
      for (final item in items) {
        item.ref = newDict.$1;
        if (item.items.isNotEmpty) {
          assignRefs(item.items);
        }
      }
    }

    assignRefs(outlineItems);

    // Second pass: fill each Dict and return the total visible item count.
    Future<int> fillItems(List<_OutlineItem> items, Ref parentRef) async {
      var totalCount = 0;
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        final dict = _xrefDict(item.ref!);

        dict.set('Title', stringToAsciiOrUTF16BE(item.title));
        dict.set('Parent', parentRef);
        if (i > 0) {
          dict.set('Prev', items[i - 1].ref);
        }
        if (i < items.length - 1) {
          dict.set('Next', items[i + 1].ref);
        }

        final count = item.count;
        if (item.items.isNotEmpty) {
          dict.set('First', item.items[0].ref);
          dict.set('Last', item.items.last.ref);
          final childCount = await fillItems(item.items, item.ref!);
          if (count != null) {
            // Preserve the original expanded/collapsed state while updating
            // the number of visible descendants after filtering.
            dict.set('Count', count < 0 ? -childCount : childCount);
          }
          // A closed item (count < 0) hides its descendants, so it only
          // contributes 1 to the parent's visible-item tally.
          totalCount += count != null && count < 0 ? 1 : childCount + 1;
        } else {
          totalCount += 1;
        }

        await _setOutlineItemDest(dict, item);

        final flags = (item.bold ? 2 : 0) | (item.italic ? 1 : 0);
        if (flags != 0) {
          dict.set('F', flags);
        }
        final color = item.color;
        if (color != null &&
            color.length >= 3 &&
            (color[0] != 0 || color[1] != 0 || color[2] != 0)) {
          dict.set('C', [color[0] / 255, color[1] / 255, color[2] / 255]);
        }
      }
      return totalCount;
    }

    final totalCount = await fillItems(outlineItems, outlineRootRef);
    outlineRootDict.set('First', outlineItems[0].ref);
    outlineRootDict.set('Last', outlineItems.last.ref);
    outlineRootDict.set('Count', totalCount);

    rootDict.set('Outlines', outlineRootRef);
  }

  Future<void> _mergeAcroForms(List<_DocumentData> allDocumentData) async {
    _setAcroFormDefaultBasicValues(allDocumentData);
    _setAcroFormDefaultAppearance(allDocumentData);
    _setAcroFormQ(allDocumentData);
    await _setAcroFormDefaultResources(allDocumentData);
    final newFields = fields;
    for (final documentData in allDocumentData) {
      Object? docFields = documentData.acroForm?.get('Fields');
      if (docFields == null && documentData.fieldToParent.size > 0) {
        docFields = _fixFields(
          documentData.fieldToParent,
          documentData.document.xref,
        );
      }
      if (docFields is List && docFields.isNotEmpty) {
        _currentDocument = documentData;
        await _cloneFields(newFields, docFields);
        _currentDocument = null;
      }
    }
    _setAcroFormCalculationOrder(allDocumentData);
  }

  void _setAcroFormQ(List<_DocumentData> allDocumentData) {
    num firstQ = 0;
    _DocumentData? firstDocData;
    for (final documentData in allDocumentData) {
      final q = documentData.acroForm?.get('Q');
      if (q is! num || q == 0) {
        continue;
      }
      if (firstDocData != null && firstDocData.acroFormQ > 0) {
        documentData.acroFormQ = q;
        continue;
      }
      if (firstQ == 0) {
        firstQ = q;
        firstDocData = documentData;
        continue;
      }
      if (q == firstQ) {
        continue;
      }
      if (firstDocData!.acroFormQ == 0) {
        firstDocData.acroFormQ = firstQ;
      }
      documentData.acroFormQ = q;
      firstQ = 0;
    }

    if (firstQ > 0) {
      acroFormQ = firstQ;
    }
  }

  void _setAcroFormDefaultBasicValues(List<_DocumentData> allDocumentData) {
    var sigFlags = 0;
    var needAppearances = false;
    for (final documentData in allDocumentData) {
      final acroForm = documentData.acroForm;
      if (acroForm == null) {
        continue;
      }
      final sf = acroForm.get('SigFlags');
      if (sf is num && documentData.hasSignatureAnnotations) {
        sigFlags |= sf.toInt();
      }
      if (acroForm.get('NeedAppearances') == true) {
        needAppearances = true;
      }
    }
    acroFormSigFlags = sigFlags;
    acroFormNeedAppearances = needAppearances;
  }

  void _setAcroFormCalculationOrder(List<_DocumentData> allDocumentData) {
    final calculationOrder = <Ref>[];
    for (final documentData in allDocumentData) {
      final co = documentData.acroForm?.get('CO');
      if (co is! List) {
        continue;
      }
      for (final coRef in co) {
        final newCoRef = coRef is Ref ? documentData.newRefFor(coRef) : null;
        if (newCoRef != null) {
          calculationOrder.add(newCoRef);
        }
      }
    }
    acroFormCalculationOrder =
        calculationOrder.isNotEmpty ? calculationOrder : null;
  }

  void _setAcroFormDefaultAppearance(List<_DocumentData> allDocumentData) {
    // If all the DAs are the same we just use it in the AcroForm. Otherwise,
    // we set the DA for each documentData and use for any annotations that
    // don't have their own DA.
    String? firstDA;
    _DocumentData? firstDocData;
    for (final documentData in allDocumentData) {
      final da = documentData.acroForm?.get('DA');
      if (da is! String || da.isEmpty) {
        continue;
      }
      if (firstDocData != null &&
          firstDocData.acroFormDefaultAppearance.isNotEmpty) {
        documentData.acroFormDefaultAppearance = da;
        continue;
      }
      if (firstDA == null) {
        firstDA = da;
        firstDocData = documentData;
        continue;
      }
      if (da == firstDA) {
        continue;
      }
      if (firstDocData!.acroFormDefaultAppearance.isEmpty) {
        firstDocData.acroFormDefaultAppearance = firstDA;
      }
      documentData.acroFormDefaultAppearance = da;
      firstDA = null;
    }

    if (firstDA != null) {
      acroFormDefaultAppearance = firstDA;
    }
  }

  Future<void> _setAcroFormDefaultResources(
    List<_DocumentData> allDocumentData,
  ) async {
    Dict? firstDR;
    Object? firstDRRef;
    _DocumentData? firstDocData;
    for (final documentData in allDocumentData) {
      final dr = documentData.acroForm?.get('DR');
      if (dr is! Dict) {
        continue;
      }
      if (firstDocData?.acroFormDefaultResources != null) {
        documentData.acroFormDefaultResources = dr;
        continue;
      }
      if (firstDR == null) {
        firstDR = dr;
        firstDRRef = documentData.acroForm!.getRaw('DR');
        firstDocData = documentData;
        continue;
      }
      if (deepCompare(firstDR, dr)) {
        continue;
      }
      firstDocData!.acroFormDefaultResources ??= firstDR;
      documentData.acroFormDefaultResources = dr;
      firstDR = null;
      firstDRRef = null;
    }

    if (firstDR != null) {
      _currentDocument = firstDocData;
      acroFormDefaultResources = await _collectDependencies(
        firstDRRef,
        true,
        firstDocData!.document.xref,
      );
      _currentDocument = null;
    }
  }

  /// If the document has some fields but no Fields entry in the AcroForm, we
  /// need to fix that by creating a Fields entry with the oldest parent field
  /// for each field.
  List<Object?> _fixFields(RefSetCache fieldToParent, XRef xref) {
    final newFields = <Object?>[];
    final processed = RefSet();
    // Upstream iterates the cache itself (i.e. its values); the field
    // references are the keys, hence `items()`.
    for (final [fieldRef, parentRef] in fieldToParent.items().toList()) {
      if (parentRef == null) {
        newFields.add(fieldRef);
        continue;
      }
      Object? parent = parentRef;
      Object? lastNonNullParent = parentRef;
      while (true) {
        final Object? parentDict = xref.fetchIfRef(parent);
        parent = parentDict is Dict ? parentDict.getRaw('Parent') : null;
        if (parent == null) {
          break;
        }
        lastNonNullParent = parent;
      }
      if (lastNonNullParent is Ref && !processed.has(lastNonNullParent)) {
        newFields.add(lastNonNullParent);
        processed.put(lastNonNullParent);
      }
    }
    return newFields;
  }

  Future<void> _cloneFields(
    List<Object?> newFields,
    List<dynamic> docFields,
  ) async {
    final processed = RefSet();
    final stack = <_FieldStackEntry>[
      _FieldStackEntry(
        kids: docFields,
        newKids: newFields,
        oldParentRef: null,
        parent: null,
      ),
    ];
    final currentDocument = _currentDocument!;
    final xref = currentDocument.document.xref;
    final oldRefMapping = currentDocument.oldRefMapping;
    final fieldToParent = currentDocument.fieldToParent;
    final docDefaultAppearance = currentDocument.acroFormDefaultAppearance;
    final docDefaultResources = currentDocument.acroFormDefaultResources;
    final docQ = currentDocument.acroFormQ;
    final daToFix = <Dict>[];
    final drToFix = <Dict>[];

    while (stack.isNotEmpty) {
      final data = stack.last;
      final kids = data.kids;
      final newKids = data.newKids;
      final parent = data.parent;
      if (data.pos == kids.length) {
        stack.removeLast();
        if (newKids.isEmpty || parent == null) {
          continue;
        }

        final parentDict = cloneDict(parent);
        _setNew(data.parentRef!, parentDict);
        parentDict.delete('Parent');
        parentDict.delete('Kids');
        await _collectDependencies(parentDict, false, xref);
        parentDict.set('Kids', newKids);

        if (stack.isNotEmpty) {
          final lastData = stack.last;
          if (lastData.parentRef == null && lastData.oldParentRef != null) {
            final parentRef = lastData.parentRef = newRef;
            parentDict.set('Parent', parentRef);
            oldRefMapping.put(lastData.oldParentRef, parentRef);
          }
          lastData.newKids.add(data.parentRef);
        }
        continue;
      }
      final Object? oldKidRef = kids[data.pos++];
      if (oldKidRef is! Ref || processed.has(oldKidRef)) {
        continue;
      }
      processed.put(oldKidRef);
      final Object? kid = xref.fetchIfRef(oldKidRef);
      if (kid is! Dict) {
        continue;
      }
      if (kid.has('Kids')) {
        final kidsArray = kid.get('Kids');
        if (kidsArray is! List) {
          continue;
        }
        stack.add(_FieldStackEntry(
          kids: kidsArray,
          newKids: <Object?>[],
          oldParentRef: oldKidRef,
          parent: kid,
        ));

        continue;
      }

      if (!fieldToParent.has(oldKidRef)) {
        continue;
      }
      final newKidRef = currentDocument.newRefFor(oldKidRef);
      if (newKidRef == null) {
        continue;
      }
      newKids.add(newKidRef);
      if (data.parentRef == null && data.oldParentRef != null) {
        data.parentRef = newRef;
        oldRefMapping.put(data.oldParentRef, data.parentRef);
      }
      final newKid = _xrefDict(newKidRef);
      if (data.parentRef != null) {
        newKid.set('Parent', data.parentRef);
      }
      if (docDefaultAppearance.isNotEmpty &&
          isName(newKid.get('FT'), 'Tx') &&
          !newKid.has('DA')) {
        // Fix the DA later since we need to have all the fields tree.
        daToFix.add(newKid);
      }
      if (docDefaultResources != null &&
          !newKid.has('Kids') &&
          newKid.get('AP') is Dict) {
        // Fix the DR later since we need to have all the fields tree.
        drToFix.add(newKid);
      }
      if (docQ != 0 && !newKid.has('Q')) {
        newKid.set('Q', docQ);
      }
    }

    for (final field in daToFix) {
      final da = getInheritableProperty(dict: field, key: 'DA');
      if (da == null) {
        // No DA in a parent field, we can set the default one.
        field.set('DA', docDefaultAppearance);
      }
    }
    final resourcesValuesCache = <Object, Future<Ref>>{};
    for (final field in drToFix) {
      final ap = field.get('AP') as Dict;
      for (final entry in ap.toList()) {
        final Object? value = entry[1];
        if (value is! BaseStream) {
          continue;
        }
        final valueDict = value.dict as Dict;
        Object? resources = valueDict.getRaw('Resources');
        if (resources == null) {
          final newResourcesRef = await resourcesValuesCache.putIfAbsent(
            docDefaultResources!,
            () => _cloneObject(docDefaultResources, xref),
          );
          valueDict.set('Resources', newResourcesRef);
          continue;
        }

        // The appearance stream has already been cloned, hence its resources
        // belong to the new document.
        resources = xrefWrapper.fetchIfRef(resources);
        if (resources is! Dict) {
          continue;
        }
        for (final MapEntry(key: resKey, value: resValue)
            in docDefaultResources!.getRawEntries().toList()) {
          if (!resources.has(resKey)) {
            Object? newResValue = resValue;
            if (resValue is Ref) {
              newResValue = await _collectDependencies(resValue, true, xref);
            } else if (resValue is Dict ||
                resValue is BaseStream ||
                resValue is List) {
              newResValue = await resourcesValuesCache.putIfAbsent(
                resValue as Object,
                () => _cloneObject(resValue, xref),
              );
            }
            resources.set(resKey, newResValue);
          }
        }
      }
    }
  }

  void _setNew(Ref ref, Object? value) {
    while (xref.length <= ref.num) {
      xref.add(null);
    }
    xref[ref.num] = value;
  }

  void _collectPageLabels() {
    // We can only preserve page labels when editing a single PDF file.
    // This is consistent with behavior in Adobe Acrobat.
    if (!hasSingleFile) {
      return;
    }
    final documentData = _oldPages[0]!.documentData;
    final document = documentData.document;
    final docPageLabels = documentData.pageLabels;
    if (docPageLabels == null) {
      return;
    }
    final numPages = _numPages[document] ?? 0;
    final oldPageLabels = <Dict?>[];
    final oldPageIndices = {for (final page in _oldPages) page!.page.pageIndex};
    Dict? currentLabel;
    var stFirstIndex = -1;
    for (var i = 0; i < numPages; i++) {
      final newLabel = docPageLabels[i];
      if (newLabel is Dict) {
        currentLabel = newLabel;
        stFirstIndex = currentLabel.has('St') ? i : -1;
      }
      if (!oldPageIndices.contains(i)) {
        continue;
      }
      if (stFirstIndex != -1 && currentLabel != null) {
        final st = currentLabel.get('St');
        currentLabel = cloneDict(currentLabel);
        if (st is num) {
          currentLabel.set('St', st + (i - stFirstIndex));
        }
        stFirstIndex = -1;
      }
      oldPageLabels.add(currentLabel);
    }
    if (oldPageLabels.isEmpty) {
      return;
    }
    currentLabel = oldPageLabels[0];
    final newPageLabels = pageLabels = <(int, Dict?)>[(0, currentLabel)];
    for (var i = 0, ii = oldPageLabels.length; i < ii; i++) {
      final label = oldPageLabels[i];
      if (identical(label, currentLabel)) {
        continue;
      }
      currentLabel = label;
      newPageLabels.add((i, label));
    }
  }

  /// Create a copy of a page.
  ///
  /// Returns the page reference in the new PDF document.
  Future<Ref> _makePageCopy(int pageIndex) async {
    final pageData = _oldPages[pageIndex]!;
    final page = pageData.page;
    final documentData = pageData.documentData;
    final annotations = pageData.annotations;
    final pointingNamedDestinations = pageData.pointingNamedDestinations;
    _currentDocument = documentData;
    final dedupNamedDestinations = documentData.dedupNamedDestinations;
    final oldRefMapping = documentData.oldRefMapping;
    final xref = page.xref;
    final rotate = page.rotate;
    final mediaBox = page.mediaBox;
    final resources = page.resources;
    final oldPageRef = page.ref;
    final pageRef = newRef;
    final pageDict = cloneDict(page.pageDict);
    this.xref[pageRef.num] = pageDict;
    oldRefMapping.put(oldPageRef, pageRef);

    if (pointingNamedDestinations != null) {
      for (final pointingDest in pointingNamedDestinations) {
        final name = dedupNamedDestinations[pointingDest] ?? pointingDest;
        final dest = namedDestinations[name];
        if (dest != null) {
          dest[0] = pageRef;
        }
      }
    }

    // No need to keep these entries as we'll set them again later.
    for (final key in const [
      'Rotate',
      'MediaBox',
      'CropBox',
      'BleedBox',
      'TrimBox',
      'ArtBox',
      'Resources',
      'Annots',
      'Parent',
      'UserUnit',
    ]) {
      pageDict.delete(key);
    }

    final lastRef = newRefCount;
    await _collectDependencies(pageDict, false, xref);

    pageDict.set('Rotate', rotate);
    pageDict.set('MediaBox', mediaBox);
    for (final boxName in const ['CropBox', 'BleedBox', 'TrimBox', 'ArtBox']) {
      final box = page.getBoundingBox(boxName);
      if (box != null) {
        var differs = false;
        for (var index = 0; index < box.length; index++) {
          if (index >= mediaBox.length || box[index] != mediaBox[index]) {
            differs = true;
            break;
          }
        }
        if (differs) {
          // These boxes are optional and their default value is the MediaBox.
          pageDict.set(boxName, box);
        }
      }
    }
    final userUnit = page.userUnit;
    if (userUnit != 1) {
      pageDict.set('UserUnit', userUnit);
    }
    pageDict.setIfDict(
      'Resources',
      await _collectDependencies(resources, true, xref),
    );

    List<Object?>? newAnnots;

    if (annotations != null) {
      final newAnnotations =
          await _collectDependencies(annotations, true, xref);
      if (newAnnotations is List) {
        _fixNamedDestinations(newAnnotations, dedupNamedDestinations);
        if (newAnnotations.isNotEmpty) {
          newAnnots = List<Object?>.of(newAnnotations);
        }
      }
    }

    final newAnnotationsParams = _newAnnotationsParams;
    final pageNewAnnotations =
        newAnnotationsParams?.newAnnotationsByPage?[pageIndex];
    if (newAnnotationsParams != null && pageNewAnnotations != null) {
      final changes = RefSetCache();
      final newData = await AnnotationFactory.saveNewAnnotations(
        page.createAnnotationEvaluator(newAnnotationsParams.handler),
        xrefWrapper,
        newAnnotationsParams.task,
        pageNewAnnotations,
        newAnnotationsParams.imagesPromises,
        changes,
      );
      for (final [ref, change] in changes.items().toList()) {
        if (ref is Ref) {
          _setNew(ref, change is Map ? change['data'] : change);
        }
      }
      newAnnots ??= <Object?>[];
      for (final annotation in newData['annotations'] ?? const []) {
        final ref = annotation['ref'];
        if (ref is Ref) {
          newAnnots.add(ref);
        }
      }
    }

    pageDict.setIfArray('Annots', newAnnots);

    final objStreamRefs = this.objStreamRefs;
    if (useObjectStreams && objStreamRefs != null) {
      final newLastRef = newRefCount;
      final pageObjectRefs = <Ref>[];
      for (var i = lastRef; i < newLastRef; i++) {
        final obj = this.xref[i];
        if (obj is BaseStream) {
          continue;
        }
        pageObjectRefs.add(Ref.get(i, 0));
      }
      for (var i = 0; i < pageObjectRefs.length; i += 0xffff) {
        final objStreamRef = newRef;
        objStreamRefs.add(objStreamRef.num);
        this.xref[objStreamRef.num] = pageObjectRefs.sublist(
          i,
          i + 0xffff > pageObjectRefs.length
              ? pageObjectRefs.length
              : i + 0xffff,
        );
      }
    }

    _currentDocument = null;

    return pageRef;
  }

  /// Create the page tree structure.
  void _makePageTree() {
    final pages = newPages;
    rootDict.set('Pages', pagesRef);
    pagesDict.setIfName('Type', 'Pages');
    pagesDict.set('Count', pages.length);

    final maxLeaves =
        _maxLeavesPerPagesNode <= 1 ? pages.length : _maxLeavesPerPagesNode;
    final stack = <({Dict dict, List<Ref> kids, Ref parentRef})>[
      (dict: pagesDict, kids: pages, parentRef: pagesRef),
    ];

    while (stack.isNotEmpty) {
      final (:dict, :kids, :parentRef) = stack.removeLast();
      if (kids.length <= maxLeaves) {
        dict.set('Kids', kids);
        for (final ref in kids) {
          _xrefDict(ref).set('Parent', parentRef);
        }
        continue;
      }
      final chunkSize = (kids.length / maxLeaves).ceil() > maxLeaves
          ? (kids.length / maxLeaves).ceil()
          : maxLeaves;
      final kidsChunks = <List<Ref>>[];
      for (var i = 0; i < kids.length; i += chunkSize) {
        kidsChunks.add(kids.sublist(
          i,
          i + chunkSize > kids.length ? kids.length : i + chunkSize,
        ));
      }
      final kidsRefs = <Ref>[];
      dict.set('Kids', kidsRefs);
      for (final chunk in kidsChunks) {
        final (kidRef, kidDict) = newDict;
        kidsRefs.add(kidRef);
        kidDict.setIfName('Type', 'Pages');
        kidDict.set('Parent', parentRef);
        kidDict.set('Count', chunk.length);
        stack.add((dict: kidDict, kids: chunk, parentRef: kidRef));
      }
    }
  }

  /// Create a name or number tree from the given entries.
  Ref _makeNameNumTree(List<(Object, Object?)> map, bool areNames) {
    final allEntries = map
      ..sort(areNames
          ? (a, b) => (a.$1 as String).compareTo(b.$1 as String)
          : (a, b) => (a.$1 as num).compareTo(b.$1 as num));
    final maxLeaves =
        _maxInNameTreeNode <= 1 ? allEntries.length : _maxInNameTreeNode;
    final (treeRef, treeDict) = newDict;
    final stack = <({Dict dict, List<(Object, Object?)> entries, bool isRoot})>[
      (dict: treeDict, entries: allEntries, isRoot: true),
    ];
    final valueType = areNames ? 'Names' : 'Nums';

    while (stack.isNotEmpty) {
      final (:dict, :entries, :isRoot) = stack.removeLast();
      if (entries.length <= maxLeaves) {
        if (!isRoot) {
          dict.set('Limits', [entries[0].$1, entries.last.$1]);
        }
        dict.set(valueType, [
          for (final (key, value) in entries) ...[key, value],
        ]);
        continue;
      }
      final entriesChunks = <List<(Object, Object?)>>[];
      final ceil = (entries.length / maxLeaves).ceil();
      final chunkSize = ceil > maxLeaves ? ceil : maxLeaves;
      for (var i = 0; i < entries.length; i += chunkSize) {
        entriesChunks.add(entries.sublist(
          i,
          i + chunkSize > entries.length ? entries.length : i + chunkSize,
        ));
      }
      final entriesRefs = <Ref>[];
      dict.set('Kids', entriesRefs);
      for (final chunk in entriesChunks) {
        final (entriesRef, entriesDict) = newDict;
        entriesRefs.add(entriesRef);
        entriesDict.set('Limits', [chunk[0].$1, chunk.last.$1]);
        stack.add((dict: entriesDict, entries: chunk, isRoot: false));
      }
    }
    return treeRef;
  }

  /// Create the page labels tree if it exists.
  void _makePageLabelsTree() {
    final pageLabels = this.pageLabels;
    if (pageLabels == null || pageLabels.isEmpty) {
      return;
    }
    final pageLabelsRef = _makeNameNumTree(
      [for (final (index, label) in pageLabels) (index, label)],
      /* areNames = */ false,
    );
    rootDict.set('PageLabels', pageLabelsRef);
  }

  /// Collect and clone EmbeddedFiles from all source documents.
  Future<void> _collectEmbeddedFiles(
    List<_DocumentData> allDocumentData,
  ) async {
    for (final documentData in allDocumentData) {
      final docEmbeddedFiles = documentData.embeddedFiles;
      final xref = documentData.document.xref;
      if (docEmbeddedFiles == null || docEmbeddedFiles.isEmpty) {
        continue;
      }
      _currentDocument = documentData;
      for (final MapEntry(:key, value: valueRef) in docEmbeddedFiles.entries) {
        var name = key.toString();
        if (embeddedFiles.containsKey(name)) {
          final displayName = stringToPDFString(name, keepEscapeSequence: true);
          for (var i = 1;; i++) {
            final deduped = '${displayName}_$i';
            if (!embeddedFiles.containsKey(deduped)) {
              name = deduped;
              break;
            }
          }
        }
        embeddedFiles[name] = await _collectDependencies(valueRef, true, xref);
      }
      _currentDocument = null;
    }
  }

  Dict _getNamesDict() {
    var namesDict = this.namesDict;
    if (namesDict == null) {
      final (ref, dict) = newDict;
      namesRef = ref;
      this.namesDict = namesDict = dict;
      rootDict.set('Names', ref);
    }
    return namesDict;
  }

  void _makeEmbeddedFilesTree() {
    if (embeddedFiles.isEmpty) {
      return;
    }
    final namesDict = _getNamesDict();
    namesDict.set(
      'EmbeddedFiles',
      _makeNameNumTree(
        [
          for (final MapEntry(:key, :value) in embeddedFiles.entries)
            (key, value)
        ],
        /* areNames = */ true,
      ),
    );
  }

  void _makeDestinationsTree() {
    if (namedDestinations.isEmpty) {
      return;
    }
    final namesDict = _getNamesDict();
    namesDict.set(
      'Dests',
      _makeNameNumTree(
        [
          for (final MapEntry(:key, :value) in namedDestinations.entries)
            (key, value),
        ],
        /* areNames = */ true,
      ),
    );
  }

  void _makeStructTree() {
    if (structTreeKids.isEmpty) {
      return;
    }
    final structTreeRef = newRef;
    final structTree = Dict();
    xref[structTreeRef.num] = structTree;
    structTree.setIfName('Type', 'StructTreeRoot');
    structTree.setIfArray('K', structTreeKids);
    for (final kidRef in structTreeKids) {
      final kid = _xrefDict(kidRef);
      final type = kid.get('Type');
      if (type == null || isName(type, 'StructElem')) {
        kid.set('P', structTreeRef);
      }
    }
    if (parentTree.isNotEmpty) {
      final parentTreeRef = _makeNameNumTree(
        [for (final MapEntry(:key, :value) in parentTree.entries) (key, value)],
        /* areNames = */ false,
      );
      final parentTreeDict = _xrefDict(parentTreeRef);
      parentTreeDict.setIfName('Type', 'ParentTree');
      structTree.set('ParentTree', parentTreeRef);
      structTree.set('ParentTreeNextKey', parentTree.length);
    }
    if (idTree.isNotEmpty) {
      final idTreeRef = _makeNameNumTree(
        [for (final MapEntry(:key, :value) in idTree.entries) (key, value)],
        /* areNames = */ true,
      );
      final idTreeDict = _xrefDict(idTreeRef);
      idTreeDict.setIfName('Type', 'IDTree');
      structTree.set('IDTree', idTreeRef);
    }
    if (classMap.size > 0) {
      final classMapRef = newRef;
      xref[classMapRef.num] = classMap;
      structTree.set('ClassMap', classMapRef);
    }
    if (roleMap.size > 0) {
      final roleMapRef = newRef;
      xref[roleMapRef.num] = roleMap;
      structTree.set('RoleMap', roleMapRef);
    }
    if (namespaces.isNotEmpty) {
      final namespacesRef = newRef;
      xref[namespacesRef.num] = namespaces.values.toList();
      structTree.set('Namespaces', namespacesRef);
    }
    if (structTreeAF.isNotEmpty) {
      final structTreeAFRef = newRef;
      xref[structTreeAFRef.num] = structTreeAF;
      structTree.set('AF', structTreeAFRef);
    }
    if (structTreePronunciationLexicon.isNotEmpty) {
      final structTreePronunciationLexiconRef = newRef;
      xref[structTreePronunciationLexiconRef.num] =
          structTreePronunciationLexicon;
      structTree.set('PronunciationLexicon', structTreePronunciationLexiconRef);
    }
    rootDict.set('StructTreeRoot', structTreeRef);
  }

  void _makeAcroForm() {
    if (fields.isEmpty) {
      return;
    }
    final acroFormRef = newRef;
    final acroForm = Dict();
    xref[acroFormRef.num] = acroForm;
    rootDict.set('AcroForm', acroFormRef);
    acroForm.set('Fields', fields);
    if (acroFormNeedAppearances) {
      acroForm.set('NeedAppearances', true);
    }
    if (acroFormSigFlags > 0) {
      acroForm.set('SigFlags', acroFormSigFlags);
    }
    acroForm.setIfArray('CO', acroFormCalculationOrder);
    acroForm.setIfDict('DR', acroFormDefaultResources);
    if (acroFormDefaultAppearance.isNotEmpty) {
      acroForm.set('DA', acroFormDefaultAppearance);
    }
    if (acroFormQ > 0) {
      acroForm.set('Q', acroFormQ);
    }
    // We don't merge XFA stuff because it'd require to parse, extract and
    // merge all the data, which is a lot of work for a deprecated feature
    // (i.e. XFA).
  }

  /// Create the root dictionary.
  Future<void> _makeRoot() async {
    rootDict.setIfName('Type', 'Catalog');
    rootDict.setIfName('Version', version);
    _makeAcroForm();
    _makePageTree();
    _makePageLabelsTree();
    _makeEmbeddedFilesTree();
    _makeDestinationsTree();
    _makeStructTree();
    await _makeOutline();
  }

  /// Create the info dictionary.
  Map<String, String> _makeInfo() {
    final infoMap = <String, String>{};
    if (isSingleFile) {
      final trailer = _oldPages[0]!.documentData.document.xref.trailer;
      final oldInfoDict = trailer?.get('Info');
      if (oldInfoDict is Dict) {
        for (final [key, value] in oldInfoDict) {
          if (value is String) {
            infoMap[key as String] = stringToPDFString(value);
          }
        }
      }
    }
    infoMap.remove('ModDate');
    infoMap['CreationDate'] = getModificationDate();
    infoMap['Creator'] = 'PDF.js';
    infoMap['Producer'] = 'Firefox';

    if (author.isNotEmpty) {
      infoMap['Author'] = author;
    }
    if (title.isNotEmpty) {
      infoMap['Title'] = title;
    }
    for (final MapEntry(:key, :value) in infoMap.entries) {
      infoDict.set(key, stringToAsciiOrUTF16BE(value));
    }
    return infoMap;
  }

  /// Create the encryption dictionary if required.
  ///
  /// Returns the encrypt reference, the cipher transform factory and the file
  /// identifiers.
  Future<(Ref?, Object?, List<dynamic>?)> _makeEncrypt() async {
    if (!isSingleFile) {
      return (null, null, null);
    }
    final documentData = _oldPages[0]!.documentData;
    final docXref = documentData.document.xref;
    final trailer = docXref.trailer;
    if (trailer == null || !trailer.has('Encrypt')) {
      return (null, null, null);
    }
    final encryptDict = trailer.get('Encrypt');
    if (encryptDict is! Dict) {
      return (null, null, null);
    }
    _currentDocument = documentData;
    final trailerXref = trailer.xref;
    final ids = trailer.get('ID');
    final result = (
      await _cloneObject(
          encryptDict, trailerXref is XRef ? trailerXref : docXref),
      docXref.encrypt as Object?,
      ids is List ? ids : null,
    );
    _currentDocument = null;
    return result;
  }

  /// Create the changes required to write the new PDF document.
  Future<(RefSetCache, Ref)> _createChanges() async {
    final changes = RefSetCache();
    changes.put(Ref.get(0, 0xffff), <String, dynamic>{'data': null});
    for (var i = 1, ii = xref.length; i < ii; i++) {
      if (objStreamRefs?.contains(i) ?? false) {
        await _createObjectStream(
            Ref.get(i, 0), (xref[i]! as List).cast<Ref>(), changes);
      } else {
        changes.put(Ref.get(i, 0), <String, dynamic>{'data': xref[i]});
      }
    }

    return (changes, newRef);
  }

  /// Create an object stream containing the given objects.
  Future<void> _createObjectStream(
    Ref objStreamRef,
    List<Ref> objRefs,
    RefSetCache changes,
  ) async {
    final streamBuffer = <String>[''];
    final objOffsets = <String>[];
    var offset = 0;
    final buffer = <String>[];
    for (var i = 0, ii = objRefs.length; i < ii; i++) {
      final objRef = objRefs[i];
      changes.put(objRef, <String, dynamic>{
        'data': null,
        'objStreamRef': objStreamRef,
        'index': i,
      });
      objOffsets.add('${objRef.num} $offset');
      final data = xref[objRef.num];
      await writeValue(data, buffer, /* transform = */ null);
      final obj = buffer.join();
      buffer.clear();
      streamBuffer.add(obj);
      offset += obj.length + 1;
    }
    streamBuffer[0] = objOffsets.join('\n');
    final objStream = StringStream(streamBuffer.join('\n'));
    final objStreamDict = objStream.dict = Dict();
    objStreamDict.setIfName('Type', 'ObjStm');
    objStreamDict.set('N', objRefs.length);
    objStreamDict.set('First', streamBuffer[0].length + 1);

    changes.put(objStreamRef, <String, dynamic>{'data': objStream});
  }

  /// Write the new PDF document to a [Uint8List].
  Future<Uint8List> writePDF() async {
    await _makeRoot();
    final infoMap = _makeInfo();
    final (encryptRef, encrypt, fileIds) = await _makeEncrypt();
    final (changes, xrefTableRef) = await _createChanges();

    // Create the PDF header in order to help sniffers.
    // PDF version must be in the range 1.0 to 1.7 inclusive.
    // We add a binary comment line to ensure that the file is treated
    // as a binary file by applications that open it.
    final header = stringToBytes('%PDF-$version\n%\xfa\xde\xfa\xce');

    return incrementalUpdate(
      originalData: header,
      changes: changes,
      xrefInfo: XRefInfo(
        startXRef: null,
        rootRef: rootRef,
        infoRef: infoRef,
        encryptRef: encryptRef,
        newRef: xrefTableRef,
        fileIds: fileIds ?? <dynamic>[null, null],
        infoMap: infoMap,
      ),
      useXrefStream: useObjectStreams,
      xref: <String, dynamic>{
        'encrypt': encrypt,
        'encryptRef': encryptRef,
      },
    );
  }
}
