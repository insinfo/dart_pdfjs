// Copyright 2014 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Document contract consumed by `PDFViewer` and `PDFPageView`.
///
/// Every document call of the viewer goes through [PDFViewerDocument], which
/// keeps the viewer testable with fake documents. [PdfJsViewerDocument]
/// adapts the public [pdfjs.PDFDocumentProxy]; each operation can be
/// overridden through its constructor (see the `GAP:` notes below).
library;

import 'dart:async';

import 'package:dart_pdfjs/pdfjs.dart' as pdfjs;
import 'package:dart_pdfjs/pdfjs_web.dart'
    show BaseFilterFactory, DOMFilterFactory, EditorPdfDocument;
import 'package:dart_pdfjs/src/display/optional_content_config.dart';

import 'layer_page_adapter.dart';
import 'pdf_link_service.dart';

typedef FieldObjects = Map<String, List<Map<String, dynamic>>>;

/// The document operations used by the viewer core.
///
/// It's also the document given to the `AnnotationEditorUIManager`.
abstract interface class PDFViewerDocument implements EditorPdfDocument {
  int get numPages;

  Future<pdfjs.PDFPageProxy> getPage(int pageNumber);

  @override
  pdfjs.AnnotationStorage get annotationStorage;

  /// `PDFDocumentProxy.isPureXfa`.
  bool get isPureXfa;

  /// `PDFDocumentProxy.loadingParams.disableAutoFetch`.
  bool get disableAutoFetch;

  Future<OptionalContentConfig> getOptionalContentConfig({
    String intent = 'display',
  });

  /// The permission flags, or `null` when the document isn't restricted.
  Future<List<int>?> getPermissions();

  /// The `info` dictionary returned by `PDFDocumentProxy.getMetadata`.
  Future<Map<String, Object?>> getMetadataInfo();

  Future<FieldObjects?> getFieldObjects();

  Future<bool> hasJSActions();

  /// Builds the typed layer contract for one page of this document.
  LayerPage layerPageFor(pdfjs.PDFPageProxy page);
}

typedef PermissionsLoader = Future<List<int>?> Function();
typedef OptionalContentLoader = Future<OptionalContentConfig> Function(
  String intent,
);
typedef FieldObjectsLoader = Future<FieldObjects?> Function();
typedef JSActionsLoader = Future<bool> Function();
typedef PageAnnotationsLoader = Future<List<Map<String, dynamic>>> Function(
  pdfjs.PDFPageProxy page,
  String intent,
);
typedef PageStructTreeLoader = Future<Map<String, dynamic>?> Function(
  pdfjs.PDFPageProxy page,
);
typedef PageXfaLoader = Future<Map<String, dynamic>?> Function(
  pdfjs.PDFPageProxy page,
);

/// Adapts [pdfjs.PDFDocumentProxy] to [PDFViewerDocument].
///
/// By default every operation calls the corresponding proxy method.
///
/// GAP: the Dart display API has no `loadingParams`, hence
/// [disableAutoFetch] must be given by the caller (usually from the
/// `disableAutoFetch` app option used to load the document).
///
/// GAP: `PDFDocumentProxy` has neither a `filterFactory` (upstream creates a
/// `DOMFilterFactory` per document in `getDocument`) nor
/// `getAnnotationsByType(types, pageIndexesToSkip)`: the adapter creates its
/// own [DOMFilterFactory] and collects the annotations page by page.
final class PdfJsViewerDocument implements PDFViewerDocument {
  PdfJsViewerDocument(
    this.proxy, {
    bool? isPureXfa,
    this.disableAutoFetch = false,
    OptionalContentLoader? optionalContentConfig,
    PermissionsLoader? permissions,
    FieldObjectsLoader? fieldObjects,
    JSActionsLoader? hasJSActions,
    PageAnnotationsLoader? annotations,
    PageStructTreeLoader? structTree,
    PageXfaLoader? xfa,
  })  : isPureXfa = isPureXfa ?? proxy.isPureXfa,
        _optionalContentConfig = optionalContentConfig,
        _permissions = permissions,
        _fieldObjects = fieldObjects,
        _hasJSActions = hasJSActions,
        _annotations = annotations,
        _structTree = structTree,
        _xfa = xfa;

  final pdfjs.PDFDocumentProxy proxy;

  @override
  final bool isPureXfa;

  @override
  final bool disableAutoFetch;

  final OptionalContentLoader? _optionalContentConfig;
  final PermissionsLoader? _permissions;
  final FieldObjectsLoader? _fieldObjects;
  final JSActionsLoader? _hasJSActions;
  final PageAnnotationsLoader? _annotations;
  final PageStructTreeLoader? _structTree;
  final PageXfaLoader? _xfa;

  @override
  int get numPages => proxy.numPages;

  @override
  late final BaseFilterFactory filterFactory =
      DOMFilterFactory(docId: 'd${pdfjs.getUuid()}');

  @override
  Future<List<Map<String, Object?>>> getAnnotationsByType(
    Set<int> types,
  ) async {
    final result = <Map<String, Object?>>[];
    for (var pageNumber = 1; pageNumber <= numPages; pageNumber++) {
      final page = await getPage(pageNumber);
      final annotations = await layerPageFor(page).getAnnotations();
      for (final annotation in annotations) {
        if (types.contains(annotation['annotationType'])) {
          result.add(
              <String, Object?>{...annotation, 'pageIndex': pageNumber - 1});
        }
      }
    }
    return result;
  }

  @override
  Future<pdfjs.PDFPageProxy> getPage(int pageNumber) =>
      proxy.getPage(pageNumber);

  @override
  pdfjs.AnnotationStorage get annotationStorage => proxy.annotationStorage;

  @override
  Future<OptionalContentConfig> getOptionalContentConfig({
    String intent = 'display',
  }) async {
    final loader = _optionalContentConfig;
    return loader != null
        ? loader(intent)
        : proxy.getOptionalContentConfig(intent: intent);
  }

  @override
  Future<List<int>?> getPermissions() =>
      _permissions?.call() ?? proxy.getPermissions();

  @override
  Future<Map<String, Object?>> getMetadataInfo() async =>
      Map<String, Object?>.of((await proxy.getMetadata()).info);

  @override
  Future<FieldObjects?> getFieldObjects() async {
    final loader = _fieldObjects;
    if (loader != null) return loader();
    return fieldObjectsFromApi(await proxy.getFieldObjects());
  }

  @override
  Future<bool> hasJSActions() => _hasJSActions?.call() ?? proxy.hasJSActions();

  @override
  LayerPage layerPageFor(pdfjs.PDFPageProxy page) {
    final annotations = _annotations, structTree = _structTree, xfa = _xfa;
    return PDFPageLayerAdapter(
      page: page,
      annotations: annotations == null
          ? (intent) => page.getAnnotations(intent: intent)
          : (intent) => annotations(page, intent),
      structTree:
          structTree == null ? page.getStructTree : () => structTree(page),
      xfa: xfa == null ? page.getXfa : () => xfa(page),
    );
  }
}

/// Converts the `getFieldObjects` result to the typed [FieldObjects].
FieldObjects? fieldObjectsFromApi(Map<String, dynamic>? data) {
  if (data == null) return null;
  return <String, List<Map<String, dynamic>>>{
    for (final entry in data.entries)
      if (entry.value is List)
        entry.key: <Map<String, dynamic>>[
          for (final field in entry.value as List)
            if (field is Map) Map<String, dynamic>.from(field),
        ],
  };
}

/// Exposes an [OptionalContentConfig] through the link-service contract.
final class ViewerOptionalContentConfig implements PDFOptionalContentConfig {
  ViewerOptionalContentConfig(this.config);

  final OptionalContentConfig config;

  @override
  void setOCGState(Map<String, dynamic> action) {
    final state = action['state'];
    config.setOCGState(
      state: state is List ? state : const <dynamic>[],
      preserveRB: action['preserveRB'] != false,
    );
  }
}
