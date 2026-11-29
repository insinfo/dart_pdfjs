// Copyright 2026. Apache License 2.0.

/// Name-based property access used by `BasePdfManager.ensure`.
///
/// pdf.js resolves `pdfManager.ensure(obj, "prop", args)` with a plain
/// JavaScript property lookup (`obj[prop]`), calling it when it is a function.
/// Dart has no such reflection, so the properties used by the worker protocol
/// are mapped explicitly here.
///
/// Members whose upstream implementation depends on modules that aren't
/// ported yet (form scripting, ...) return the value pdf.js
/// produces when the feature is absent from the document. Unknown names throw
/// instead of silently resolving to `null`.
library;

import 'catalog.dart';
import 'document.dart';
import 'primitives.dart';
import 'xref.dart';

/// Sentinel returned when [resolveCoreProperty] doesn't know [obj]'s type.
const Object unknownCoreObject = _UnknownCoreObject();

class _UnknownCoreObject {
  const _UnknownCoreObject();
}

Object? _arg(List<dynamic>? args, int index, [Object? fallback]) =>
    args != null && args.length > index ? args[index] : fallback;

bool _flag(List<dynamic>? args) => _arg(args, 0, false) == true;

/// Resolves [property] on a core object. Returns [unknownCoreObject] when
/// [obj] isn't one of the supported core types.
Object? resolveCoreProperty(
  Object? obj,
  String property,
  List<dynamic>? args,
) {
  return switch (obj) {
    final PDFDocument document => _document(document, property, args),
    final Page page => _page(page, property, args),
    final Catalog catalog => _catalog(catalog, property, args),
    final XRef xref => _xref(xref, property, args),
    _ => unknownCoreObject,
  };
}

Never _unknown(Object obj, String property) => throw UnsupportedError(
      'PDFManager.ensure: unknown property "$property" on '
      '${obj.runtimeType}.',
    );

Object? _document(PDFDocument document, String property, List<dynamic>? args) {
  switch (property) {
    case 'checkHeader':
      document.checkHeader();
      return null;
    case 'parseStartXRef':
      document.parseStartXRef();
      return null;
    case 'parse':
      document.parse(_flag(args));
      return null;
    case 'checkFirstPage':
      return document.checkFirstPage(_flag(args));
    case 'checkLastPage':
      return document.checkLastPage(_flag(args));
    case 'numPages':
      return document.numPages;
    case 'fingerprints':
      return document.fingerprints;
    case 'documentInfo':
      return document.documentInfo;
    case 'formInfo':
      return document.formInfo;
    case 'linearization':
      return document.linearization;
    case 'startXRef':
      return document.startXRef;
    case 'version':
      return document.version;
    case 'xref':
      return document.xref;
    case 'catalog':
      return document.catalog;
    case 'getPage':
      return document.getPage((_arg(args, 0)! as num).toInt());
    case 'cleanup':
      return document.cleanup(_flag(args));
    case 'isPureXfa':
      return document.isPureXfa;
    case 'htmlForXfa':
      return document.htmlForXfa;
    case 'loadXfaResources':
      return document.loadXfaResources(_arg(args, 0), _arg(args, 1));
    case 'xfaFactory':
      return document.xfaFactory;
    case 'xfaData':
      return document.xfaData;
    case 'xfaDatasets':
      return document.xfaDatasets;
    case 'serializeXfaData':
      final storage = _arg(args, 0);
      return document.serializeXfaData(
        storage is Map
            ? storage.cast<String, Object?>()
            : const <String, Object?>{},
      );
    case 'fieldObjects':
      return document.fieldObjects;
    case 'calculationOrderIds':
      return document.calculationOrderIds;
    case 'hasJSActions':
      return document.hasJSActions;
    case '_parseHasJSActions':
      return document.parseHasJSActions();
    case 'annotationGlobals':
      return document.annotationGlobals;
  }
  _unknown(document, property);
}

Object? _page(Page page, String property, List<dynamic>? args) {
  switch (property) {
    case 'rotate':
      return page.rotate;
    case 'ref':
      return page.ref;
    case 'userUnit':
      return page.userUnit;
    case 'view':
      return page.view;
    case 'mediaBox':
      return page.mediaBox;
    case 'cropBox':
      return page.cropBox;
    case 'resources':
      return page.resources;
    case 'content':
      return page.content;
    case 'xfaData':
      return page.xfaData;
    case 'getStructTree':
      return page.getStructTree();
    case 'jsActions':
      return page.jsActions;
    case 'annotations':
      return page.annotations;
    case '_parsedAnnotations':
      return page.parsedAnnotations;
  }
  _unknown(page, property);
}

Object? _catalog(Catalog catalog, String property, List<dynamic>? args) {
  switch (property) {
    case 'version':
      return catalog.version;
    case 'lang':
      return catalog.lang;
    case 'needsRendering':
      return catalog.needsRendering;
    case 'collection':
      return catalog.collection;
    case 'acroForm':
      return catalog.acroForm;
    case 'acroFormRef':
      return catalog.acroFormRef;
    case 'cloneDict':
      return catalog.cloneDict();
    case 'xfaImages':
      return catalog.xfaImages;
    case 'metadata':
      return catalog.metadata;
    case 'markInfo':
      return catalog.markInfo;
    case 'hasStructTree':
      return catalog.hasStructTree;
    case 'structTreeRoot':
      return catalog.structTreeRoot;
    case 'numPages':
      return catalog.numPages;
    case 'documentOutline':
      return catalog.documentOutline;
    case 'destinations':
      return catalog.destinations;
    case 'getDestination':
      return catalog.getDestination(_arg(args, 0)! as String);
    case 'pageLabels':
      return catalog.pageLabels;
    case 'pageLayout':
      return catalog.pageLayout;
    case 'pageMode':
      return catalog.pageMode;
    case 'viewerPreferences':
      return catalog.viewerPreferences;
    case 'openAction':
      return catalog.openAction;
    case 'jsActions':
      return catalog.jsActions;
    case 'baseUrl':
      return catalog.baseUrl;
    case 'attachments':
      return catalog.attachments;
    // Not ported yet; pdf.js returns null when the entries are absent.
    case 'permissions':
      return catalog.permissions;
    case 'optionalContentConfig':
      return catalog.optionalContentConfig;
    case 'getPageIndex':
      final ref = _arg(args, 0);
      if (ref is! Ref) {
        throw ArgumentError.value(ref, 'pageRef', 'must be a Ref');
      }
      return catalog.getPageIndex(ref);
    case 'globalColorSpaceCache':
      return catalog.globalColorSpaceCache;
  }
  _unknown(catalog, property);
}

Object? _xref(XRef xref, String property, List<dynamic>? args) {
  switch (property) {
    case 'trailer':
      return xref.trailer;
  }
  _unknown(xref, property);
}
