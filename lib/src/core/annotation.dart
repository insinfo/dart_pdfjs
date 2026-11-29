// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../shared/scripting_utils.dart';
import '../shared/unicode_normalization.dart';
import '../shared/util.dart';
import 'base_stream.dart';
import 'jpeg_encoder.dart';
import 'jpeg_stream.dart';
import 'bidi.dart';
import 'catalog.dart';
import 'colorspace_utils.dart';
import 'core_utils.dart';
import 'dataset_reader.dart';
import 'default_appearance.dart';
import 'evaluator.dart';
import 'file_spec.dart';
import 'fonts.dart';
import 'object_loader.dart';
import 'operator_list.dart';
import 'pdf_manager.dart';
import 'primitives.dart';
import 'stream.dart';
import 'struct_tree.dart';
import 'xfa/factory.dart';

part 'annotation_widget.dart';
part 'annotation_markup.dart';

/// The result of [Annotation.getOperatorList].
///
/// `opList` is `null` only when the operator list couldn't be built (see
/// `Page.getOperatorList`).
typedef AnnotationOperatorList = ({
  OperatorList? opList,
  bool separateForm,
  bool separateCanvas,
});

/// The annotation storage sent by the display layer: a map from annotation
/// (or editor) ids to their serialized values (`value`, `rotation`,
/// `noView`, `noPrint`, `formattedValue`, ...).
typedef AnnotationStorageMap = Map<String, dynamic>;

AnnotationOperatorList _emptyOpList({bool separateForm = false}) => (
      opList: OperatorList(),
      separateForm: separateForm,
      separateCanvas: false,
    );

/// Formats [value] like the JavaScript `String(number)` conversion used by
/// template literals upstream (e.g. `5.0` is written as `5`).
String jsNumberToString(num value) {
  if (value is int) {
    return value.toString();
  }
  if (value.isNaN) {
    return 'NaN';
  }
  if (value.isInfinite) {
    return value > 0 ? 'Infinity' : '-Infinity';
  }
  if (value == value.truncateToDouble() && value.abs() < 1e21) {
    return value.toInt().toString();
  }
  return value.toString();
}

/// `${value}` in a JavaScript template literal.
String _js(Object? value) {
  if (value is num) {
    return jsNumberToString(value);
  }
  if (value is List) {
    return value.map(_js).join(',');
  }
  return '$value';
}

/// JavaScript truthiness, used where upstream relies on it.
bool _truthy(Object? value) {
  if (value == null || value == false) {
    return false;
  }
  if (value is num) {
    return value != 0 && !value.isNaN;
  }
  if (value is String) {
    return value.isNotEmpty;
  }
  return true;
}

/// `Number.isInteger`.
bool _isInteger(Object? value) =>
    value is int ||
    (value is double && value.isFinite && value == value.truncateToDouble());

int? _toInteger(Object? value) =>
    _isInteger(value) ? (value! as num).toInt() : null;

/// `AnnotationType[subtype?.toUpperCase()]`.
int? annotationTypeFromSubtype(String? subtype) {
  return switch (subtype?.toUpperCase()) {
    'TEXT' => AnnotationType.text,
    'LINK' => AnnotationType.link,
    'FREETEXT' => AnnotationType.freetext,
    'LINE' => AnnotationType.line,
    'SQUARE' => AnnotationType.square,
    'CIRCLE' => AnnotationType.circle,
    'POLYGON' => AnnotationType.polygon,
    'POLYLINE' => AnnotationType.polyline,
    'HIGHLIGHT' => AnnotationType.highlight,
    'UNDERLINE' => AnnotationType.underline,
    'SQUIGGLY' => AnnotationType.squiggly,
    'STRIKEOUT' => AnnotationType.strikeout,
    'STAMP' => AnnotationType.stamp,
    'CARET' => AnnotationType.caret,
    'INK' => AnnotationType.ink,
    'POPUP' => AnnotationType.popup,
    'FILEATTACHMENT' => AnnotationType.fileattachment,
    'SOUND' => AnnotationType.sound,
    'MOVIE' => AnnotationType.movie,
    'WIDGET' => AnnotationType.widget,
    'SCREEN' => AnnotationType.screen,
    'PRINTERMARK' => AnnotationType.printermark,
    'TRAPNET' => AnnotationType.trapnet,
    'WATERMARK' => AnnotationType.watermark,
    'THREED' => AnnotationType.threed,
    'REDACT' => AnnotationType.redact,
    _ => null,
  };
}

/// Groups the new (editor) annotations of the [annotationStorage] by page
/// index (`getNewAnnotationsMap` in upstream `core_utils.js`).
Map<int, List<Map<String, dynamic>>>? getNewAnnotationsMap(
  AnnotationStorageMap? annotationStorage,
) {
  if (annotationStorage == null) {
    return null;
  }
  final newAnnotationsByPage = <int, List<Map<String, dynamic>>>{};
  // The concept of page in a XFA is very different, so
  // editing is just not implemented.
  for (final entry in annotationStorage.entries) {
    if (!entry.key.startsWith(annotationEditorPrefix)) {
      continue;
    }
    final value = entry.value;
    if (value is! Map) {
      continue;
    }
    final annotation =
        value is Map<String, dynamic> ? value : value.cast<String, dynamic>();
    final pageIndex = _toInteger(annotation['pageIndex']) ?? -1;
    newAnnotationsByPage
        .putIfAbsent(pageIndex, () => <Map<String, dynamic>>[])
        .add(annotation);
  }
  return newAnnotationsByPage.isNotEmpty ? newAnnotationsByPage : null;
}

/// The (serialized) storage entry of an annotation.
Map<String, dynamic>? _storageEntry(
  AnnotationStorageMap? annotationStorage,
  String? id,
) {
  final entry = annotationStorage?[id];
  if (entry is Map<String, dynamic>) {
    return entry;
  }
  if (entry is Map) {
    return entry.cast<String, dynamic>();
  }
  return null;
}

/// The document-level data shared by all the annotations of a document.
class AnnotationGlobals {
  AnnotationGlobals({
    required this.pdfManager,
    Dict? acroForm,
    this.xfaDatasets,
    this.structTreeRoot,
    this.baseUrl,
    this.attachments,
    GlobalColorSpaceCache? globalColorSpaceCache,
  })  : acroForm = acroForm ?? Dict.empty,
        globalColorSpaceCache =
            globalColorSpaceCache ?? GlobalColorSpaceCache();

  final BasePdfManager pdfManager;
  final Dict acroForm;
  final DatasetReader? xfaDatasets;
  final StructTreeRoot? structTreeRoot;
  final String? baseUrl;
  final Map<String, dynamic>? attachments;
  final GlobalColorSpaceCache globalColorSpaceCache;
}

/// The parameters of the annotation constructors (`params` upstream).
class AnnotationParams {
  AnnotationParams({
    this.xref,
    this.ref,
    required this.dict,
    this.subtype,
    this.id,
    required this.annotationGlobals,
    this.collectFields = false,
    this.orphanFields,
    this.needAppearances = false,
    this.pageIndex,
    Map<String, dynamic>? evaluatorOptions,
    this.pageRef,
  }) : evaluatorOptions =
            evaluatorOptions ?? annotationGlobals.pdfManager.evaluatorOptions;

  /// The `XRef` (or a compatible mock) of the document.
  final dynamic xref;

  /// The reference of the annotation dictionary (a [Ref]), or the dictionary
  /// itself.
  final Object? ref;
  final Dict dict;
  final String? subtype;
  final String? id;
  final AnnotationGlobals annotationGlobals;
  final bool collectFields;
  final RefSetCache? orphanFields;
  final bool needAppearances;
  final int? pageIndex;
  final Map<String, dynamic> evaluatorOptions;
  final Object? pageRef;
}

/// The image data used by [StampAnnotation] (`createImage` upstream).
class StampImage {
  StampImage({
    this.imageStream,
    this.smaskStream,
    required this.width,
    required this.height,
  });

  BaseStream? imageStream;
  BaseStream? smaskStream;

  /// A [Ref] when saving, the image stream itself when printing.
  Object? imageRef;
  final int width;
  final int height;
}

/// A bitmap sent by the stamp editor.
///
/// Upstream receives an `ImageBitmap` and draws it on an `OffscreenCanvas`;
/// the core of this port is pure Dart, hence the bitmap is given as RGBA
/// pixels (and encoded with the pure Dart `encodeJpeg`).
class StampBitmap {
  StampBitmap({required this.width, required this.height, required this.rgba});

  final int width;
  final int height;

  /// The pixels, 4 bytes (R, G, B, A) per pixel.
  final Uint8List rgba;
}

/// The extra parameters of `createNewAnnotation`/`createNewPrintAnnotation`.
class NewAnnotationParams {
  NewAnnotationParams({
    this.evaluator,
    this.task,
    this.baseFontRef,
    this.image,
    this.evaluatorOptions,
  });

  final PartialEvaluator? evaluator;
  final Object? task;
  final Ref? baseFontRef;
  final StampImage? image;
  final Map<String, dynamic>? evaluatorOptions;
}

class AnnotationFactory {
  static Future<AnnotationGlobals?> createGlobals(
    BasePdfManager pdfManager,
  ) async {
    try {
      final results = await Future.wait<dynamic>([
        pdfManager.ensureCatalog('acroForm'),
        pdfManager.ensureDoc('xfaDatasets'),
        pdfManager.ensureCatalog('structTreeRoot'),
        // Only necessary to prevent the `Catalog.baseUrl`-getter, used
        // with some Annotations, from throwing and thus breaking parsing:
        pdfManager.ensureCatalog('baseUrl'),
        // Only necessary to prevent the `Catalog.attachments`-getter, used
        // with "GoToE" actions, from throwing and thus breaking parsing:
        pdfManager.ensureCatalog('attachments'),
        pdfManager.ensureCatalog('globalColorSpaceCache'),
      ]);
      final acroForm = results[0];
      final xfaDatasets = results[1];
      final structTreeRoot = results[2];
      final baseUrl = results[3];
      final attachments = results[4];
      final globalColorSpaceCache = results[5];
      return AnnotationGlobals(
        pdfManager: pdfManager,
        acroForm: acroForm is Dict ? acroForm : Dict.empty,
        xfaDatasets: xfaDatasets is DatasetReader ? xfaDatasets : null,
        structTreeRoot:
            structTreeRoot is StructTreeRoot ? structTreeRoot : null,
        baseUrl: baseUrl is String ? baseUrl : null,
        attachments:
            attachments is Map ? attachments.cast<String, dynamic>() : null,
        globalColorSpaceCache: globalColorSpaceCache is GlobalColorSpaceCache
            ? globalColorSpaceCache
            : null,
      );
    } catch (reason) {
      warn('createGlobals: "$reason".');
      return null;
    }
  }

  /// Create an `Annotation` object of the correct type for the given reference
  /// to an annotation dictionary. This yields a promise that is resolved when
  /// the `Annotation` object is constructed.
  static Future<Annotation?> create(
    dynamic xref,
    Object? ref,
    AnnotationGlobals annotationGlobals,
    LocalIdFactory? idFactory, [
    bool collectFields = false,
    RefSetCache? orphanFields,
    Set<int?>? collectByType,
    Object? pageRef,
  ]) async {
    final pageIndex = collectFields
        ? await _getPageIndex(xref, ref, annotationGlobals.pdfManager)
        : null;

    final annotation = await annotationGlobals.pdfManager.ensure(
      null,
      () => _create(
        xref,
        ref,
        annotationGlobals,
        idFactory,
        collectFields,
        orphanFields,
        collectByType,
        pageIndex,
        pageRef,
      ),
    );
    return annotation is Annotation ? annotation : null;
  }

  static Annotation? _create(
    dynamic xref,
    Object? ref,
    AnnotationGlobals annotationGlobals,
    LocalIdFactory? idFactory, [
    bool collectFields = false,
    RefSetCache? orphanFields,
    Set<int?>? collectByType,
    int? pageIndex,
    Object? pageRef,
  ]) {
    final dict = ref is Ref ? xref.fetch(ref) : ref;
    if (dict is! Dict) {
      return null;
    }

    // Determine the annotation's subtype.
    final subtypeObj = dict.get('Subtype');
    final subtype = subtypeObj is Name ? subtypeObj.name : null;

    if (collectByType != null &&
        !collectByType.contains(annotationTypeFromSubtype(subtype))) {
      return null;
    }

    final acroForm = annotationGlobals.acroForm;
    final pdfManager = annotationGlobals.pdfManager;
    final id =
        ref is Ref ? ref.toString() : 'annot_${idFactory?.createObjId()}';

    // Return the right annotation object based on the subtype and field type.
    final parameters = AnnotationParams(
      xref: xref,
      ref: ref,
      dict: dict,
      subtype: subtype,
      id: id,
      annotationGlobals: annotationGlobals,
      collectFields: collectFields,
      orphanFields: orphanFields,
      needAppearances:
          !collectFields && acroForm.get('NeedAppearances') == true,
      pageIndex: pageIndex,
      evaluatorOptions: pdfManager.evaluatorOptions,
      pageRef: pageRef,
    );

    switch (subtype) {
      case 'Link':
        return LinkAnnotation(parameters);

      case 'Text':
        return TextAnnotation(parameters);

      case 'Widget':
        final fieldTypeObj = getInheritableProperty(dict: dict, key: 'FT');
        final fieldType = fieldTypeObj is Name ? fieldTypeObj.name : null;

        switch (fieldType) {
          case 'Tx':
            return TextWidgetAnnotation(parameters);
          case 'Btn':
            return ButtonWidgetAnnotation(parameters);
          case 'Ch':
            return ChoiceWidgetAnnotation(parameters);
          case 'Sig':
            return SignatureWidgetAnnotation(parameters);
        }
        warn(
          'Unimplemented widget field type "$fieldType", '
          'falling back to base field type.',
        );
        return WidgetAnnotation(parameters);

      case 'Popup':
        return PopupAnnotation(parameters);

      case 'FreeText':
        return FreeTextAnnotation(parameters);

      case 'Line':
        return LineAnnotation(parameters);

      case 'Square':
        return SquareAnnotation(parameters);

      case 'Circle':
        return CircleAnnotation(parameters);

      case 'PolyLine':
        return PolylineAnnotation(parameters);

      case 'Polygon':
        return PolygonAnnotation(parameters);

      case 'Caret':
        return CaretAnnotation(parameters);

      case 'Ink':
        return InkAnnotation(parameters);

      case 'Highlight':
        return HighlightAnnotation(parameters);

      case 'Underline':
        return UnderlineAnnotation(parameters);

      case 'Squiggly':
        return SquigglyAnnotation(parameters);

      case 'StrikeOut':
        return StrikeOutAnnotation(parameters);

      case 'Stamp':
        return StampAnnotation(parameters);

      case 'FileAttachment':
        return FileAttachmentAnnotation(parameters);

      default:
        if (!collectFields) {
          if (subtype == null) {
            warn('Annotation is missing the required /Subtype.');
          } else {
            warn(
              'Unimplemented annotation type "$subtype", '
              'falling back to base annotation.',
            );
          }
        }
        return Annotation(parameters);
    }
  }

  static Future<int> _getPageIndex(
    dynamic xref,
    Object? ref,
    BasePdfManager pdfManager,
  ) async {
    try {
      final annotDict = ref is Ref ? await xref.fetchAsync(ref) : ref;
      if (annotDict is! Dict) {
        return -1;
      }
      final pageRef = annotDict.getRaw('P');
      if (pageRef is Ref) {
        try {
          final pageIndex =
              await pdfManager.ensureCatalog('getPageIndex', [pageRef]);
          return (pageIndex as num).toInt();
        } catch (ex) {
          info('_getPageIndex -- not a valid page reference: "$ex".');
        }
      }
      if (annotDict.has('Kids')) {
        return -1; // Not an annotation reference.
      }
      // Fallback to, potentially, checking the annotations of all pages.
      // PLEASE NOTE: This could force the *entire* PDF document to load,
      //              hence it absolutely cannot be done unconditionally.
      final numPages = (await pdfManager.ensureDoc('numPages') as num).toInt();

      for (var pageIndex = 0; pageIndex < numPages; pageIndex++) {
        final page = await pdfManager.getPage(pageIndex);
        final annotations = await pdfManager.ensure(page, 'annotations');

        for (final annotRef in annotations as List) {
          if (annotRef is Ref && isRefsEqual(annotRef, ref)) {
            return pageIndex;
          }
        }
      }
    } catch (ex) {
      warn('_getPageIndex: "$ex".');
    }
    return -1;
  }

  static Map<String, Future<StampImage>>? generateImages(
    Iterable<Map<String, dynamic>> annotations,
    dynamic xref,
    bool isOffscreenCanvasSupported,
  ) {
    if (!isOffscreenCanvasSupported) {
      warn(
        'generateImages: OffscreenCanvas is not supported, cannot save or '
        'print some annotations with images.',
      );
      return null;
    }
    Map<String, Future<StampImage>>? imagePromises;
    for (final annotation in annotations) {
      final bitmapId = annotation['bitmapId'];
      final bitmap = annotation['bitmap'];
      if (bitmap is! StampBitmap) {
        continue;
      }
      imagePromises ??= <String, Future<StampImage>>{};
      imagePromises['$bitmapId'] = StampAnnotation.createImage(bitmap, xref);
    }

    return imagePromises;
  }

  static Future<Map<String, List<Map<String, dynamic>>>> saveNewAnnotations(
    PartialEvaluator evaluator,
    dynamic xref,
    Object? task,
    Iterable<Map<String, dynamic>> annotations,
    Map<String, Future<StampImage>>? imagePromises,
    RefSetCache changes,
  ) async {
    Ref? baseFontRef;
    final promises = <Future<List<Map<String, dynamic>>>>[];
    final isOffscreenCanvasSupported =
        evaluator.options['isOffscreenCanvasSupported'] == true;

    for (final annotation in annotations) {
      if (_truthy(annotation['deleted'])) {
        continue;
      }
      switch (annotation['annotationType']) {
        case AnnotationEditorType.freetext:
          if (baseFontRef == null) {
            final baseFont = Dict(xref);
            baseFont.setIfName('BaseFont', 'Helvetica');
            baseFont.setIfName('Type', 'Font');
            baseFont.setIfName('Subtype', 'Type1');
            baseFont.setIfName('Encoding', 'WinAnsiEncoding');
            baseFontRef = xref.getNewTemporaryRef() as Ref;
            changes.put(baseFontRef, <String, dynamic>{'data': baseFont});
          }
          promises.add(
            FreeTextAnnotation.createNewAnnotation(
              xref,
              annotation,
              changes,
              NewAnnotationParams(
                evaluator: evaluator,
                task: task,
                baseFontRef: baseFontRef,
              ),
            ),
          );
          break;
        case AnnotationEditorType.highlight:
          if (annotation['quadPoints'] != null) {
            promises.add(
              HighlightAnnotation.createNewAnnotation(
                xref,
                annotation,
                changes,
                NewAnnotationParams(),
              ),
            );
          } else {
            promises.add(
              InkAnnotation.createNewAnnotation(
                xref,
                annotation,
                changes,
                NewAnnotationParams(),
              ),
            );
          }
          break;
        case AnnotationEditorType.ink:
          promises.add(
            InkAnnotation.createNewAnnotation(
              xref,
              annotation,
              changes,
              NewAnnotationParams(),
            ),
          );
          break;
        case AnnotationEditorType.stamp:
          final imagePromise = imagePromises?['${annotation['bitmapId']}'];
          final image = isOffscreenCanvasSupported ? await imagePromise : null;
          if (image?.imageStream != null) {
            final imageStream = image!.imageStream!;
            final smaskStream = image.smaskStream;
            if (smaskStream != null) {
              final smaskRef = xref.getNewTemporaryRef() as Ref;
              changes.put(smaskRef, <String, dynamic>{'data': smaskStream});
              (imageStream.dict as Dict).set('SMask', smaskRef);
            }
            final imageRef = xref.getNewTemporaryRef() as Ref;
            image.imageRef = imageRef;
            changes.put(imageRef, <String, dynamic>{'data': imageStream});
            image.imageStream = image.smaskStream = null;
          }
          promises.add(
            StampAnnotation.createNewAnnotation(
              xref,
              annotation,
              changes,
              NewAnnotationParams(image: image),
            ),
          );
          break;
        case AnnotationEditorType.signature:
          promises.add(
            StampAnnotation.createNewAnnotation(
              xref,
              annotation,
              changes,
              NewAnnotationParams(),
            ),
          );
          break;
      }
    }

    return <String, List<Map<String, dynamic>>>{
      'annotations': (await Future.wait(promises)).expand((a) => a).toList(),
    };
  }

  static Future<List<Annotation>?> printNewAnnotations(
    AnnotationGlobals annotationGlobals,
    PartialEvaluator evaluator,
    Object? task,
    Iterable<Map<String, dynamic>>? annotations,
    Map<String, Future<StampImage>>? imagePromises,
  ) async {
    if (annotations == null) {
      return null;
    }

    final options = evaluator.options;
    final xref = evaluator.xref;
    final promises = <Future<MarkupAnnotation>>[];
    for (final annotation in annotations) {
      if (_truthy(annotation['deleted'])) {
        continue;
      }
      switch (annotation['annotationType']) {
        case AnnotationEditorType.freetext:
          promises.add(
            FreeTextAnnotation.createNewPrintAnnotation(
              annotationGlobals,
              xref,
              annotation,
              NewAnnotationParams(
                evaluator: evaluator,
                task: task,
                evaluatorOptions: options,
              ),
            ),
          );
          break;
        case AnnotationEditorType.highlight:
          if (annotation['quadPoints'] != null) {
            promises.add(
              HighlightAnnotation.createNewPrintAnnotation(
                annotationGlobals,
                xref,
                annotation,
                NewAnnotationParams(evaluatorOptions: options),
              ),
            );
          } else {
            promises.add(
              InkAnnotation.createNewPrintAnnotation(
                annotationGlobals,
                xref,
                annotation,
                NewAnnotationParams(evaluatorOptions: options),
              ),
            );
          }
          break;
        case AnnotationEditorType.ink:
          promises.add(
            InkAnnotation.createNewPrintAnnotation(
              annotationGlobals,
              xref,
              annotation,
              NewAnnotationParams(evaluatorOptions: options),
            ),
          );
          break;
        case AnnotationEditorType.stamp:
          final imagePromise = imagePromises?['${annotation['bitmapId']}'];
          final image = options['isOffscreenCanvasSupported'] == true
              ? await imagePromise
              : null;
          if (image?.imageStream != null) {
            final imageStream = image!.imageStream!;
            final smaskStream = image.smaskStream;
            if (smaskStream != null) {
              (imageStream.dict as Dict).set('SMask', smaskStream);
            }
            image.imageRef = JpegStream(imageStream, imageStream.length, null);
            image.imageStream = image.smaskStream = null;
          }
          promises.add(
            StampAnnotation.createNewPrintAnnotation(
              annotationGlobals,
              xref,
              annotation,
              NewAnnotationParams(image: image, evaluatorOptions: options),
            ),
          );
          break;
        case AnnotationEditorType.signature:
          promises.add(
            StampAnnotation.createNewPrintAnnotation(
              annotationGlobals,
              xref,
              annotation,
              NewAnnotationParams(evaluatorOptions: options),
            ),
          );
          break;
      }
    }

    return Future.wait(promises);
  }
}

List<num> _numbers(List<Object?> values) =>
    values.map((v) => v is num ? v : 0).toList();

/// Converts a color array (gray, RGB or CMYK) to an RGB color; an empty array
/// means transparent, which is indicated with a `null` value.
Uint8List? getRgbColor(Object? color, [Object? defaultColor = _defaultRgb]) {
  final Uint8List? fallback = identical(defaultColor, _defaultRgb)
      ? Uint8List(3)
      : defaultColor as Uint8List?;
  if (color is! List) {
    return fallback;
  }

  final rgbColor = fallback ?? Uint8List(3);
  switch (color.length) {
    case 0: // Transparent, which we indicate with a null value
      return null;

    case 1: // Convert grayscale to RGB
      ColorSpaceUtils.gray.getRgbItem(_numbers(color), 0, rgbColor, 0);
      return rgbColor;

    case 3: // Convert RGB percentages to RGB
      ColorSpaceUtils.rgb.getRgbItem(_numbers(color), 0, rgbColor, 0);
      return rgbColor;

    case 4: // Convert CMYK to RGB
      ColorSpaceUtils.cmyk.getRgbItem(_numbers(color), 0, rgbColor, 0);
      return rgbColor;

    default:
      return fallback;
  }
}

const Object _defaultRgb = Object();

List<double>? getPdfColorArray(List<int>? color, [List<double>? defaultValue]) {
  return color != null ? color.map((c) => c / 255).toList() : defaultValue;
}

Float32List? getQuadPoints(Dict dict, List<num>? rect) {
  // The region is described as a number of quadrilaterals.
  // Each quadrilateral must consist of eight coordinates.
  final quadPoints = dict.getArray('QuadPoints');
  if (!isNumberArray(quadPoints, null) ||
      (quadPoints as List).isEmpty ||
      quadPoints.length % 8 > 0) {
    return null;
  }

  final newQuadPoints = Float32List(quadPoints.length);
  for (var i = 0, ii = quadPoints.length; i < ii; i += 8) {
    // Each series of eight numbers represents the coordinates for one
    // quadrilateral in the order [x1, y1, x2, y2, x3, y3, x4, y4].
    // Convert this to an array of objects with x and y coordinates.
    final x1 = quadPoints[i] as num, y1 = quadPoints[i + 1] as num;
    final x2 = quadPoints[i + 2] as num, y2 = quadPoints[i + 3] as num;
    final x3 = quadPoints[i + 4] as num, y3 = quadPoints[i + 5] as num;
    final x4 = quadPoints[i + 6] as num, y4 = quadPoints[i + 7] as num;
    final minX = math.min(math.min(x1, x2), math.min(x3, x4));
    final maxX = math.max(math.max(x1, x2), math.max(x3, x4));
    final minY = math.min(math.min(y1, y2), math.min(y3, y4));
    final maxY = math.max(math.max(y1, y2), math.max(y3, y4));
    // The quadpoints should be ignored if any coordinate in the array
    // lies outside the region specified by the rectangle. The rectangle
    // can be `null` for markup annotations since their rectangle may be
    // incorrect (fixes bug 1538111).
    if (rect != null &&
        (minX < rect[0] ||
            maxX > rect[2] ||
            minY < rect[1] ||
            maxY > rect[3])) {
      return null;
    }
    // The PDF specification states in section 12.5.6.10 (figure 64) that the
    // order of the quadpoints should be bottom left, bottom right, top right
    // and top left. However, in practice PDF files use a different order,
    // namely bottom left, bottom right, top left and top right (this is also
    // mentioned on https://github.com/highkite/pdfAnnotate#QuadPoints), so
    // this is the actual order we should work with. However, the situation is
    // even worse since Adobe's own applications and other applications violate
    // the specification and create annotations with other orders, namely top
    // left, top right, bottom left and bottom right or even top left,
    // top right, bottom right and bottom left. To avoid inconsistency and
    // broken rendering, we normalize all lists to put the quadpoints in the
    // same standard order (see https://stackoverflow.com/a/10729881).
    newQuadPoints.setAll(i, <double>[
      minX.toDouble(),
      maxY.toDouble(),
      maxX.toDouble(),
      maxY.toDouble(),
      minX.toDouble(),
      minY.toDouble(),
      maxX.toDouble(),
      minY.toDouble(),
    ]);
  }
  return newQuadPoints;
}

List<double> getTransformMatrix(
  List<num> rect,
  List<num> bbox,
  List<num> matrix,
) {
  // 12.5.5: Algorithm: Appearance streams
  final minMax = Float32List.fromList(f32BboxInit);
  Util.axialAlignedBoundingBox(
    bbox.map((v) => v.toDouble()).toList(),
    matrix.map((v) => v.toDouble()).toList(),
    minMax,
  );
  final minX = minMax[0], minY = minMax[1], maxX = minMax[2], maxY = minMax[3];
  if (minX == maxX || minY == maxY) {
    // From real-life file, bbox was [0, 0, 0, 0]. In this case,
    // just apply the transform for rect
    return <double>[1, 0, 0, 1, rect[0].toDouble(), rect[1].toDouble()];
  }

  final xRatio = (rect[2] - rect[0]) / (maxX - minX);
  final yRatio = (rect[3] - rect[1]) / (maxY - minY);
  return <double>[
    xRatio,
    0,
    0,
    yRatio,
    rect[0] - minX * xRatio,
    rect[1] - minY * yRatio,
  ];
}

class Annotation {
  Annotation(AnnotationParams params) {
    final annotationGlobals = params.annotationGlobals;
    final dict = params.dict;
    final orphanFields = params.orphanFields;
    final xref = params.xref;
    final subtype = params.subtype;

    final parentRef = params.ref != null ? orphanFields?.get(params.ref) : null;
    if (parentRef != null) {
      dict.set('Parent', parentRef);
    }

    setTitle(dict.get('T'));
    setContents(dict.get('Contents'));
    setModificationDate(dict.get('M'));
    setFlags(dict.get('F'));
    setRectangle(dict.getArray('Rect'));
    setColor(dict.getArray('C'));
    setBorderStyle(dict);
    setAppearance(dict);
    setOptionalContent(dict);

    final mk = dict.get('MK');
    setBorderAndBackgroundColors(mk);
    setRotation(mk, dict);
    ref = params.ref is Ref ? params.ref as Ref : null;

    if (appearance != null) {
      _streams.add(appearance!);
    }

    // The annotation cannot be changed (neither its position/visibility nor its
    // contents), hence we can just display its appearance and don't generate
    // a HTML element for it.
    final isLocked = flags & AnnotationFlag.locked != 0;
    final isContentLocked = flags & AnnotationFlag.lockedContents != 0;

    // Expose public properties using a data object.
    data.addAll(<String, dynamic>{
      'annotationType': annotationTypeFromSubtype(subtype),
      'annotationFlags': flags,
      'borderStyle': borderStyle.serializable,
      'color': color,
      'backgroundColor': backgroundColor,
      'borderColor': borderColor,
      'rotation': rotation,
      'contentsObj': _contents,
      'hasAppearance': appearance != null,
      'id': params.id,
      'modificationDate': modificationDate,
      'rect': rectangle,
      'subtype': subtype,
      'hasOwnCanvas': false,
      'noRotate': flags & AnnotationFlag.noRotate != 0,
      'noHTML': isLocked && isContentLocked,
      'isEditable': false,
      'structParent': -1,
    });

    final structTreeRoot = annotationGlobals.structTreeRoot;
    if (structTreeRoot != null) {
      final structParentObj = dict.get('StructParent');
      final structParent =
          _isInteger(structParentObj) && (structParentObj as num) >= 0
              ? structParentObj.toInt()
              : -1;
      data['structParent'] = structParent;

      structTreeRoot.addAnnotationIdToPage(params.pageRef, structParent);
    }

    if (params.collectFields) {
      // Fields can act as container for other fields and have
      // some actions even if no Annotation inherit from them.
      // Those fields can be referenced by CO (calculation order).
      final kids = dict.get('Kids');
      if (kids is List) {
        final kidIds = <String>[];
        for (final kid in kids) {
          if (kid is Ref) {
            kidIds.add(kid.toString());
          }
        }
        if (kidIds.isNotEmpty) {
          data['kidIds'] = kidIds;
        }
      }

      data['actions'] = collectActions(xref, dict, annotationActionEventType);
      data['fieldName'] = _constructFieldName(dict);
      data['pageIndex'] = params.pageIndex;
    }

    final it = dict.get('IT');
    if (it is Name) {
      data['it'] = it.name;
    }

    _isOffscreenCanvasSupported =
        params.evaluatorOptions['isOffscreenCanvasSupported'] == true;
    _fallbackFontDict = null;
    _needAppearances = false;
  }

  /// The public properties of the annotation, sent to the display layer.
  final Map<String, dynamic> data = <String, dynamic>{};

  int flags = 0;
  List<double> rectangle = <double>[0, 0, 0, 0];
  Uint8List? color;
  Uint8List? borderColor;
  Uint8List? backgroundColor;
  int rotation = 0;
  List<String> lineEndings = const <String>['None', 'None'];
  late AnnotationBorderStyle borderStyle;
  BaseStream? appearance;
  Dict? oc;
  String? modificationDate;
  Ref? ref;

  /// The reference of the annotation which is replaced by this (new)
  /// annotation, see `printNewAnnotations`.
  Ref? refToReplace;

  Map<String, String> _title = const <String, String>{'str': '', 'dir': 'ltr'};
  Map<String, String> _contents = const <String, String>{
    'str': '',
    'dir': 'ltr',
  };

  /// The parsed title (`_title` upstream).
  Map<String, String> get titleObj => _title;

  /// The parsed contents (`_contents` upstream).
  Map<String, String> get contentsObj => _contents;

  final List<BaseStream> _streams = <BaseStream>[];
  bool _isOffscreenCanvasSupported = false;
  Dict? _fallbackFontDict;
  bool _needAppearances = false;

  String _defaultAppearance = '';
  DefaultAppearanceResult? _defaultAppearanceData;

  bool _hasFlag(int flags, int flag) => flags & flag != 0;

  int? _buildFlags(bool? noView, bool? noPrint) {
    var flags = this.flags;
    if (noView == null) {
      if (noPrint == null) {
        return null;
      }
      if (noPrint) {
        return flags & ~AnnotationFlag.print;
      }
      return (flags & ~AnnotationFlag.hidden) | AnnotationFlag.print;
    }

    if (noView) {
      flags |= AnnotationFlag.print;
      if (noPrint == true) {
        // display === 1.
        return (flags & ~AnnotationFlag.noView) | AnnotationFlag.hidden;
      }
      // display === 3.
      return (flags & ~AnnotationFlag.hidden) | AnnotationFlag.noView;
    }

    flags &= ~(AnnotationFlag.hidden | AnnotationFlag.noView);
    if (noPrint == true) {
      // display === 2.
      return flags & ~AnnotationFlag.print;
    }

    // display === 0.
    return flags | AnnotationFlag.print;
  }

  bool _isViewable(int flags) {
    return !_hasFlag(flags, AnnotationFlag.invisible) &&
        !_hasFlag(flags, AnnotationFlag.noView);
  }

  bool _isPrintable(int flags) {
    // In Acrobat, hidden flag cancels the print one
    // (see annotation_hidden_print.pdf).
    return _hasFlag(flags, AnnotationFlag.print) &&
        !_hasFlag(flags, AnnotationFlag.hidden) &&
        !_hasFlag(flags, AnnotationFlag.invisible);
  }

  /// Check if the annotation must be displayed by taking into account
  /// the value found in the annotationStorage which may have been set
  /// through JS.
  ///
  /// [renderForms] is true when widgets are rendered thanks to the annotation
  /// layer.
  bool mustBeViewed(AnnotationStorageMap? annotationStorage, bool renderForms) {
    final noView = _storageEntry(annotationStorage, data['id'])?['noView'];
    if (noView is bool) {
      return !noView;
    }
    return viewable && !_hasFlag(flags, AnnotationFlag.hidden);
  }

  /// Check if the annotation must be printed by taking into account
  /// the value found in the annotationStorage which may have been set
  /// through JS.
  bool mustBePrinted(AnnotationStorageMap? annotationStorage) {
    final noPrint = _storageEntry(annotationStorage, data['id'])?['noPrint'];
    if (noPrint is bool) {
      return !noPrint;
    }
    return printable;
  }

  bool mustBeViewedWhenEditing(bool isEditing, [Set<String>? modifiedIds]) {
    return isEditing
        ? data['isEditable'] != true
        : !(modifiedIds?.contains(data['id']) ?? false);
  }

  bool get viewable {
    if (data.containsKey('quadPoints') && data['quadPoints'] == null) {
      return false;
    }
    if (flags == 0) {
      return true;
    }
    return _isViewable(flags);
  }

  bool get printable {
    if (data.containsKey('quadPoints') && data['quadPoints'] == null) {
      return false;
    }
    if (flags == 0) {
      return false;
    }
    return _isPrintable(flags);
  }

  Map<String, String> _parseStringHelper(Object? data) {
    final str = data is String ? stringToPDFString(data) : '';
    final dir = str.isNotEmpty && bidi(str).dir == 'rtl' ? 'rtl' : 'ltr';

    return <String, String>{'str': str, 'dir': dir};
  }

  void setDefaultAppearance(AnnotationParams params) {
    final dict = params.dict;
    final annotationGlobals = params.annotationGlobals;

    var defaultAppearance = getInheritableProperty(dict: dict, key: 'DA');
    if (!_truthy(defaultAppearance)) {
      defaultAppearance = annotationGlobals.acroForm.get('DA');
    }
    _defaultAppearance = defaultAppearance is String ? defaultAppearance : '';
    _setDefaultAppearanceData(parseDefaultAppearance(_defaultAppearance));
  }

  /// The parsed default appearance (`data.defaultAppearanceData` upstream).
  DefaultAppearanceResult? get defaultAppearanceData => _defaultAppearanceData;

  void _setDefaultAppearanceData(DefaultAppearanceResult value) {
    _defaultAppearanceData = value;
    _syncDefaultAppearanceData();
  }

  /// Updates the serializable copy of the default appearance data in [data].
  void _syncDefaultAppearanceData() {
    final value = _defaultAppearanceData;
    data['defaultAppearanceData'] = value == null
        ? null
        : <String, dynamic>{
            'fontSize': value.fontSize,
            'fontName': value.fontName,
            'fontColor': value.fontColor,
          };
  }

  /// Set the title.
  ///
  /// [title] is the title of the annotation, used e.g. with
  /// PopupAnnotations.
  void setTitle(Object? title) {
    _title = _parseStringHelper(title);
  }

  /// Set the contents.
  ///
  /// [contents] is the text to display for the annotation or, if the type of
  /// annotation does not display text, a description of the annotation's
  /// contents.
  void setContents(Object? contents) {
    _contents = _parseStringHelper(contents);
  }

  /// Set the modification date.
  ///
  /// [modificationDate] is the PDF date string that indicates when the
  /// annotation was last modified.
  void setModificationDate(Object? modificationDate) {
    this.modificationDate =
        modificationDate is String ? modificationDate : null;
  }

  /// Set the flags.
  ///
  /// [flags] is an unsigned 32-bit integer specifying annotation
  /// characteristics, see `shared/util.dart`.
  void setFlags(Object? flags) {
    final value = _toInteger(flags);
    this.flags = value != null && value > 0 ? value : 0;
    if (this.flags & AnnotationFlag.invisible != 0 &&
        runtimeType != Annotation) {
      // From the pdf spec v1.7, section 12.5.3 (Annotation Flags):
      //   If set, do not display the annotation if it does not belong to one of
      //   the standard annotation types and no annotation handler is available.
      //
      // So we can remove the flag in case we have a known annotation type.
      this.flags ^= AnnotationFlag.invisible;
    }
  }

  /// Check if a provided flag is set.
  bool hasFlag(int flag) => _hasFlag(flags, flag);

  /// Set the rectangle.
  ///
  /// [rectangle] is the rectangle array with exactly four entries.
  void setRectangle(Object? rectangle) {
    final rect = lookupNormalRect(rectangle, null);
    rectangle = rect is List<double> ? rect : <double>[0, 0, 0, 0];
    this.rectangle = rectangle as List<double>;
  }

  /// Set the color and take care of color space conversion.
  /// The default value is black, in RGB color space.
  ///
  /// [color] is the color array containing either 0 (transparent),
  /// 1 (grayscale), 3 (RGB) or 4 (CMYK) elements.
  void setColor(Object? color) {
    this.color = getRgbColor(color);
  }

  /// Set the line endings; should only be used with specific annotation types.
  void setLineEndings(Object? lineEndings) {
    this.lineEndings = <String>['None', 'None']; // The default values.

    if (lineEndings is List && lineEndings.length == 2) {
      for (var i = 0; i < 2; i++) {
        final obj = lineEndings[i];

        if (obj is Name) {
          switch (obj.name) {
            case 'None':
              continue;
            case 'Square':
            case 'Circle':
            case 'Diamond':
            case 'OpenArrow':
            case 'ClosedArrow':
            case 'Butt':
            case 'ROpenArrow':
            case 'RClosedArrow':
            case 'Slash':
              this.lineEndings[i] = obj.name;
              continue;
          }
        }
        warn('Ignoring invalid lineEnding: $obj');
      }
    }
  }

  void setRotation(Object? mk, Dict dict) {
    rotation = 0;
    var angle = mk is Dict ? mk.get('R') : dict.get('Rotate');
    if (!_truthy(angle)) {
      angle = 0;
    }
    final intAngle = _toInteger(angle);
    if (intAngle != null && intAngle != 0) {
      var value = intAngle.remainder(360);
      if (value < 0) {
        value += 360;
      }
      if (value % 90 == 0) {
        rotation = value;
      }
    }
  }

  /// Set the color for background and border if any.
  /// The default values are transparent.
  ///
  /// [mk] is the MK dictionary.
  void setBorderAndBackgroundColors(Object? mk) {
    if (mk is Dict) {
      borderColor = getRgbColor(mk.getArray('BC'), null);
      backgroundColor = getRgbColor(mk.getArray('BG'), null);
    } else {
      borderColor = backgroundColor = null;
    }
  }

  /// Set the border style (as AnnotationBorderStyle object).
  ///
  /// [borderStyle] is the border style dictionary.
  void setBorderStyle(Object? borderStyle) {
    this.borderStyle = AnnotationBorderStyle();
    if (borderStyle is! Dict) {
      return;
    }
    if (borderStyle.has('BS')) {
      final dict = borderStyle.get('BS');

      if (dict is Dict) {
        final dictType = dict.get('Type');

        if (!_truthy(dictType) || isName(dictType, 'Border')) {
          this.borderStyle.setWidth(dict.get('W'), rectangle);
          this.borderStyle.setStyle(dict.get('S'));
          this.borderStyle.setDashArray(dict.getArray('D'));
        }
      }
    } else if (borderStyle.has('Border')) {
      final array = borderStyle.getArray('Border');
      if (array is List) {
        if (array.length >= 3) {
          this.borderStyle.setHorizontalCornerRadius(array[0]);
          this.borderStyle.setVerticalCornerRadius(array[1]);
          this.borderStyle.setWidth(array[2], rectangle);

          if (array.length == 4) {
            // Dash array available
            this.borderStyle.setDashArray(array[3], /* forceStyle = */ true);
          }
        } else if (array.isEmpty) {
          this.borderStyle.setWidth(0);
        }
      }
    } else {
      // There are no border entries in the dictionary. According to the
      // specification, we should draw a solid border of width 1 in that
      // case, but Adobe Reader did not implement that part of the
      // specification and instead draws no border at all, so we do the same.
      // See also https://github.com/mozilla/pdf.js/issues/6179.
      this.borderStyle.setWidth(0);
    }
  }

  /// Set the (normal) appearance.
  ///
  /// [dict] is the annotation's data dictionary.
  void setAppearance(Dict dict) {
    appearance = null;

    final appearanceStates = dict.get('AP');
    if (appearanceStates is! Dict) {
      return;
    }

    // In case the normal appearance is a stream, then it is used directly.
    final normalAppearanceState = appearanceStates.get('N');
    if (normalAppearanceState is BaseStream) {
      appearance = normalAppearanceState;
      return;
    }
    if (normalAppearanceState is! Dict) {
      return;
    }

    // In case the normal appearance is a dictionary, the `AS` entry provides
    // the key of the stream in this dictionary.
    final as = dict.get('AS');
    if (as is! Name || !normalAppearanceState.has(as.name)) {
      return;
    }
    final appearanceStream = normalAppearanceState.get(as.name);
    if (appearanceStream is BaseStream) {
      appearance = appearanceStream;
    }
  }

  void setOptionalContent(Dict dict) {
    oc = null;

    final oc_ = dict.get('OC');
    if (oc_ is Name) {
      warn('setOptionalContent: Support for /Name-entry is not implemented.');
    } else if (oc_ is Dict) {
      oc = oc_;
    }
  }

  Future<Dict?> loadResources(List<String> keys, BaseStream appearance) async {
    final resources = await (appearance.dict as Dict?)?.getAsync('Resources');
    if (resources is Dict) {
      await ObjectLoader.load(resources, keys, resources.xref);
      return resources;
    }
    return null;
  }

  Future<AnnotationOperatorList> getOperatorList(
    PartialEvaluator evaluator,
    Object? task,
    int intent,
    AnnotationStorageMap? annotationStorage,
  ) async {
    final hasOwnCanvas = data['hasOwnCanvas'] == true;
    final id = data['id'];
    final rect = (data['rect'] as List).cast<num>();
    var appearance = this.appearance;
    final isUsingOwnCanvas =
        hasOwnCanvas && intent & RenderingIntentFlag.display != 0;
    if (isUsingOwnCanvas && (width == 0 || height == 0)) {
      // Empty annotation, don't draw anything.
      data['hasOwnCanvas'] = false;
      return _emptyOpList();
    }
    if (appearance == null) {
      if (!isUsingOwnCanvas) {
        return _emptyOpList();
      }
      appearance = StringStream('');
      appearance.dict = Dict();
    }

    final appearanceDict = appearance.dict as Dict;
    final resources =
        await loadResources(RESOURCES_KEYS_OPERATOR_LIST, appearance);
    final bbox = (lookupRect(appearanceDict.getArray('BBox'), null) as List?)
            ?.cast<num>() ??
        const <num>[0, 0, 1, 1];
    final matrix =
        (lookupMatrix(appearanceDict.getArray('Matrix'), null) as List?)
                ?.cast<num>() ??
            IDENTITY_MATRIX;
    final transform = getTransformMatrix(rect, bbox, matrix);

    final opList = OperatorList();

    Map<String, dynamic>? optionalContent;
    final oc = this.oc;
    if (oc != null) {
      optionalContent = await evaluator.parseMarkedContentProps(
        oc,
        /* resources = */ Dict.empty,
      );
      opList
          .addOp(OPS.beginMarkedContentProps, <dynamic>['OC', optionalContent]);
    }

    opList.addOp(OPS.beginAnnotation, <dynamic>[
      id,
      rect,
      transform,
      matrix,
      isUsingOwnCanvas,
    ]);

    await evaluator.getOperatorList(
      stream: appearance,
      task: task,
      resources: resources,
      operatorList: opList,
      fallbackFontDict: _fallbackFontDict,
    );
    opList.addOp(OPS.endAnnotation, <dynamic>[]);

    if (oc != null) {
      opList.addOp(OPS.endMarkedContent, <dynamic>[]);
    }
    reset();
    return (
      opList: opList,
      separateForm: false,
      separateCanvas: isUsingOwnCanvas,
    );
  }

  Future<void> save(
    PartialEvaluator evaluator,
    Object? task,
    AnnotationStorageMap? annotationStorage,
    RefSetCache changes,
  ) async {}

  bool get overlaysTextContent => false;

  bool get hasTextContent => false;

  Future<void> extractTextContent(
    PartialEvaluator evaluator,
    Object? task,
    List<num> viewBox,
  ) async {
    final appearance = this.appearance;
    if (appearance == null) {
      return;
    }

    final resources =
        await loadResources(RESOURCES_KEYS_TEXT_CONTENT, appearance);

    final text = <String>[];
    final buffer = <String>[];
    List<num>? firstPosition;

    // Upstream collects the items through a sink; without a sink the
    // evaluator returns all the items at once.
    final content = await evaluator.getTextContent(
      stream: appearance,
      task: task,
      resources: resources,
      includeMarkedContent: true,
      keepWhiteSpace: true,
      viewBox: viewBox,
    );
    for (final item in content['items'] as List) {
      final str = item['str'];
      if (str is! String) {
        continue;
      }
      final transform = (item['transform'] as List).cast<num>();
      firstPosition ??= transform.sublist(transform.length - 2);
      buffer.add(str);
      if (item['hasEOL'] == true) {
        text.add(buffer.join('').trimRight());
        buffer.clear();
      }
    }
    reset();

    if (buffer.isNotEmpty) {
      text.add(buffer.join('').trimRight());
    }

    if (text.length > 1 || (text.isNotEmpty && text[0].isNotEmpty)) {
      final appearanceDict = appearance.dict as Dict;
      final bbox = (lookupRect(appearanceDict.getArray('BBox'), null) as List?)
          ?.cast<num>();
      final matrix =
          (lookupMatrix(appearanceDict.getArray('Matrix'), null) as List?)
              ?.cast<num>();

      data['textPosition'] = _transformPoint(firstPosition!, bbox, matrix);
      data['textContent'] = text;
    }
  }

  List<num> _transformPoint(
    List<num> coords,
    List<num>? bbox,
    List<num>? matrix,
  ) {
    final rect = (data['rect'] as List).cast<num>();
    bbox ??= const <num>[0, 0, 1, 1];
    matrix ??= const <num>[1, 0, 0, 1, 0, 0];
    final transform = getTransformMatrix(rect, bbox, matrix);
    transform[4] -= rect[0];
    transform[5] -= rect[1];
    final p = List<num>.of(coords);
    Util.applyTransform(p, transform);
    Util.applyTransform(p, matrix);
    return p;
  }

  /// Get field data for usage in JS sandbox.
  ///
  /// Field object is defined here:
  /// https://www.adobe.com/content/dam/acom/en/devnet/acrobat/pdfs/js_api_reference.pdf#page=16
  Map<String, dynamic>? getFieldObject() {
    if (data['kidIds'] != null) {
      return <String, dynamic>{
        'id': data['id'],
        'actions': data['actions'],
        'name': data['fieldName'],
        'strokeColor': data['borderColor'],
        'fillColor': data['backgroundColor'],
        'type': '',
        'kidIds': data['kidIds'],
        'page': data['pageIndex'],
        'rotation': rotation,
      };
    }
    return null;
  }

  /// Reset the annotation.
  ///
  /// This involves resetting the various streams that are either cached on the
  /// annotation instance or created during its construction.
  void reset() {
    assert(
      appearance == null || _streams.contains(appearance),
      'The appearance stream should always be reset.',
    );

    for (final stream in _streams) {
      stream.reset();
    }
  }

  /// Construct the (fully qualified) field name from the (partial) field
  /// names of the field and its ancestors.
  ///
  /// [dict] is the complete widget annotation dictionary.
  String _constructFieldName(Dict dict) {
    // Both the `Parent` and `T` fields are optional. While at least one of
    // them should be provided, bad PDF generators may fail to do so.
    if (!dict.has('T') && !dict.has('Parent')) {
      warn('Unknown field name, falling back to empty field name.');
      return '';
    }

    // If no parent exists, the partial and fully qualified names are equal.
    if (!dict.has('Parent')) {
      return _pdfString(dict.get('T'));
    }

    // Form the fully qualified field name by appending the partial name to
    // the parent's fully qualified name, separated by a period.
    final fieldName = <String>[];
    if (dict.has('T')) {
      fieldName.insert(0, _pdfString(dict.get('T')));
    }

    Object? loopDict = dict;
    final visited = RefSet();
    if (dict.objId != null) {
      visited.put(dict.objId);
    }
    while (loopDict is Dict && loopDict.has('Parent')) {
      loopDict = loopDict.get('Parent');
      if (loopDict is! Dict ||
          (loopDict.objId != null && visited.has(loopDict.objId))) {
        // Even though it is not allowed according to the PDF specification,
        // bad PDF generators may provide a `Parent` entry that is not a
        // dictionary, but `null` for example (issue 8143).
        //
        // If parent has been already visited, it means that we're
        // in an infinite loop.
        break;
      }
      if (loopDict.objId != null) {
        visited.put(loopDict.objId);
      }

      if (loopDict.has('T')) {
        fieldName.insert(0, _pdfString(loopDict.get('T')));
      }
    }
    return fieldName.join('.');
  }

  num get width => (data['rect'] as List)[2] - (data['rect'] as List)[0];

  num get height => (data['rect'] as List)[3] - (data['rect'] as List)[1];
}

/// `stringToPDFString` applied to a value which should be a string.
String _pdfString(Object? value) =>
    value is String ? stringToPDFString(value) : '${value ?? ''}';

/// Contains all data regarding an annotation's border style.
class AnnotationBorderStyle {
  num width = 1;

  num rawWidth = 1;

  int style = AnnotationBorderStyleType.solid;

  List<Object?> dashArray = <Object?>[3];

  int horizontalCornerRadius = 0;

  int verticalCornerRadius = 0;

  /// The structured-clone of this object, as sent to the display layer.
  Map<String, dynamic> get serializable => <String, dynamic>{
        'width': width,
        'rawWidth': rawWidth,
        'style': style,
        'dashArray': dashArray,
        'horizontalCornerRadius': horizontalCornerRadius,
        'verticalCornerRadius': verticalCornerRadius,
      };

  /// Set the width.
  ///
  /// [rect] is the annotation `Rect` entry.
  void setWidth(Object? width, [List<num> rect = const <num>[0, 0, 0, 0]]) {
    assert(
        isNumberArray(rect, 4), 'A valid `rect` parameter must be provided.');

    // Some corrupt PDF generators may provide the width as a `Name`,
    // rather than as a number (fixes issue 10385).
    if (width is Name) {
      this.width = 0; // This is consistent with the behaviour in Adobe Reader.
      return;
    }
    if (width is num) {
      num value = width;
      if (value > 0) {
        rawWidth = value;
        final maxWidth = (rect[2] - rect[0]) / 2;
        final maxHeight = (rect[3] - rect[1]) / 2;

        // Ignore large `width`s, since they lead to the Annotation overflowing
        // the size set by the `Rect` entry thus causing the `annotationLayer`
        // to render it over the surrounding document (fixes bug1552113.pdf).
        if (maxWidth > 0 &&
            maxHeight > 0 &&
            (value > maxWidth || value > maxHeight)) {
          warn('AnnotationBorderStyle.setWidth - ignoring width: $value');
          value = 1;
        }
      }
      this.width = value;
    }
  }

  /// Set the style.
  ///
  /// [style] is the annotation style, see `shared/util.dart`.
  void setStyle(Object? style) {
    if (style is! Name) {
      return;
    }
    switch (style.name) {
      case 'S':
        this.style = AnnotationBorderStyleType.solid;
        break;

      case 'D':
        this.style = AnnotationBorderStyleType.dashed;
        break;

      case 'B':
        this.style = AnnotationBorderStyleType.beveled;
        break;

      case 'I':
        this.style = AnnotationBorderStyleType.inset;
        break;

      case 'U':
        this.style = AnnotationBorderStyleType.underline;
        break;

      default:
        break;
    }
  }

  /// Set the dash array.
  ///
  /// [dashArray] is the dash array with at least one element.
  void setDashArray(Object? dashArray, [bool forceStyle = false]) {
    // We validate the dash array, but we do not use it because CSS does not
    // allow us to change spacing of dashes. For more information, visit
    // http://www.w3.org/TR/css3-background/#the-border-style.
    if (dashArray is List) {
      // The PDF specification states that elements in the dash array, if
      // present, must be non-negative numbers and must not all equal zero.
      var isValid = true;
      var allZeros = true;
      for (final element in dashArray) {
        final validNumber = element is num && element >= 0;
        if (!validNumber) {
          isValid = false;
          break;
        } else if (element > 0) {
          allZeros = false;
        }
      }
      if (dashArray.isEmpty || (isValid && !allZeros)) {
        this.dashArray = dashArray.cast<Object?>();

        if (forceStyle) {
          // Even though we cannot use the dash array in the display layer,
          // at least ensure that we use the correct border-style.
          setStyle(Name.get('D'));
        }
      } else {
        width = 0; // Adobe behavior when the array is invalid.
      }
    } else if (_truthy(dashArray)) {
      width = 0; // Adobe behavior when the array is invalid.
    }
  }

  /// Set the horizontal corner radius (from a Border dictionary).
  void setHorizontalCornerRadius(Object? radius) {
    final value = _toInteger(radius);
    if (value != null) {
      horizontalCornerRadius = value;
    }
  }

  /// Set the vertical corner radius (from a Border dictionary).
  void setVerticalCornerRadius(Object? radius) {
    final value = _toInteger(radius);
    if (value != null) {
      verticalCornerRadius = value;
    }
  }
}

/// The "static" members of a markup annotation type which can be created by
/// the annotation editors (upstream relies on static inheritance and
/// `new this.prototype.constructor(...)`).
class _NewAnnotationType {
  const _NewAnnotationType({
    required this.createNewDict,
    required this.createNewAppearanceStream,
    required this.create,
  });

  final Dict Function(
    Map<String, dynamic> annotation,
    dynamic xref, {
    Ref? apRef,
    BaseStream? ap,
  }) createNewDict;

  final Future<BaseStream?> Function(
    Map<String, dynamic> annotation,
    dynamic xref,
    NewAnnotationParams params,
  ) createNewAppearanceStream;

  final MarkupAnnotation Function(AnnotationParams params) create;
}

/// `getModificationDate(date)` with the (serialized) date of an editor.
String _modificationDate(Object? date) {
  if (date is DateTime) {
    return getModificationDate(date);
  }
  if (date is num) {
    return getModificationDate(
      DateTime.fromMillisecondsSinceEpoch(date.toInt(), isUtc: true),
    );
  }
  if (date is String) {
    final parsed = DateTime.tryParse(date);
    if (parsed != null) {
      return getModificationDate(parsed);
    }
  }
  return getModificationDate();
}

class MarkupAnnotation extends Annotation {
  MarkupAnnotation(AnnotationParams params) : super(params) {
    final dict = params.dict;

    if (dict.has('IRT')) {
      final rawIRT = dict.getRaw('IRT');
      data['inReplyTo'] = rawIRT is Ref ? rawIRT.toString() : null;

      final rt = dict.get('RT');
      data['replyType'] = rt is Name ? rt.name : AnnotationReplyType.reply;
    }
    Object? popupRef;

    if (data['replyType'] == AnnotationReplyType.group) {
      // Subordinate annotations in a group should inherit
      // the group attributes from the primary annotation.
      final parent = dict.get('IRT') as Dict;

      setTitle(parent.get('T'));
      data['titleObj'] = _title;

      setContents(parent.get('Contents'));
      data['contentsObj'] = _contents;

      if (!parent.has('CreationDate')) {
        data['creationDate'] = null;
      } else {
        setCreationDate(parent.get('CreationDate'));
        data['creationDate'] = creationDate;
      }

      if (!parent.has('M')) {
        data['modificationDate'] = null;
      } else {
        setModificationDate(parent.get('M'));
        data['modificationDate'] = modificationDate;
      }

      popupRef = parent.getRaw('Popup');

      if (!parent.has('C')) {
        // Fall back to the default background color.
        data['color'] = null;
      } else {
        setColor(parent.getArray('C'));
        data['color'] = color;
      }
    } else {
      data['titleObj'] = _title;

      setCreationDate(dict.get('CreationDate'));
      data['creationDate'] = creationDate;

      popupRef = dict.getRaw('Popup');

      if (!dict.has('C')) {
        // Fall back to the default background color.
        data['color'] = null;
      }
    }

    data['popupRef'] = popupRef is Ref ? popupRef.toString() : null;

    if (dict.has('RC')) {
      data['richText'] = _richText(dict.get('RC'));
    }
  }

  String? creationDate;

  /// Set the creation date.
  ///
  /// [creationDate] is the PDF date string that indicates when the annotation
  /// was originally created.
  void setCreationDate(Object? creationDate) {
    this.creationDate = creationDate is String ? creationDate : null;
  }

  void _setDefaultAppearance({
    required dynamic xref,
    String? extra,
    List<num>? strokeColor,
    List<num>? fillColor,
    String? blendMode,
    Object? strokeAlpha,
    Object? fillAlpha,
    required List<num> Function(List<String> buffer, Float32List points)
        pointsCallback,
  }) {
    final bbox = List<double>.of(bboxInit);
    data['rect'] = bbox;

    final buffer = <String>['q'];
    if (extra != null && extra.isNotEmpty) {
      buffer.add(extra);
    }
    if (strokeColor != null) {
      buffer.add(
        '${_js(strokeColor[0])} ${_js(strokeColor[1])} ${_js(strokeColor[2])} RG',
      );
    }
    if (fillColor != null) {
      buffer.add(
        '${_js(fillColor[0])} ${_js(fillColor[1])} ${_js(fillColor[2])} rg',
      );
    }

    // If there are no quadpoints, the rectangle should be used instead.
    // Convert the rectangle definition to a points array similar to how the
    // quadpoints are defined.
    final pointsArray = (data['quadPoints'] as Float32List?) ??
        Float32List.fromList(<double>[
          rectangle[0],
          rectangle[3],
          rectangle[2],
          rectangle[3],
          rectangle[0],
          rectangle[1],
          rectangle[2],
          rectangle[1],
        ]);

    for (var i = 0, ii = pointsArray.length; i < ii; i += 8) {
      final points = pointsCallback(
          buffer, Float32List.sublistView(pointsArray, i, i + 8));
      Util.rectBoundingBox(points[0], points[1], points[2], points[3], bbox);
    }
    buffer.add('Q');

    final formDict = Dict(xref);
    final appearanceStreamDict = Dict(xref);
    appearanceStreamDict.setIfName('Subtype', 'Form');

    final appearanceStream = StringStream(buffer.join(' '));
    appearanceStream.dict = appearanceStreamDict;
    formDict.set('Fm0', appearanceStream);

    final gsDict = Dict(xref);
    if (blendMode != null) {
      gsDict.setIfName('BM', blendMode);
    }
    gsDict.setIfNumber('CA', strokeAlpha);
    gsDict.setIfNumber('ca', fillAlpha);

    final stateDict = Dict(xref);
    stateDict.set('GS0', gsDict);

    final resources = Dict(xref);
    resources.set('ExtGState', stateDict);
    resources.set('XObject', formDict);

    final appearanceDict = Dict(xref);
    appearanceDict.set('Resources', resources);
    appearanceDict.set('BBox', bbox);

    final appearance = StringStream('/GS0 gs /Fm0 Do');
    appearance.dict = appearanceDict;
    this.appearance = appearance;

    // This method is only called if there is no appearance for the annotation,
    // so `this.appearance` is not pushed yet in the `Annotation` constructor.
    _streams
      ..add(appearance)
      ..add(appearanceStream);
  }

  static Future<List<Map<String, dynamic>>> _createNewAnnotation(
    _NewAnnotationType type,
    dynamic xref,
    Map<String, dynamic> annotation,
    RefSetCache changes,
    NewAnnotationParams params,
  ) async {
    final annotationRef = (annotation['ref'] as Ref?) ??
        (annotation['ref'] = xref.getNewTemporaryRef() as Ref);

    final ap = await type.createNewAppearanceStream(annotation, xref, params);
    Dict annotationDict;

    if (ap != null) {
      final apRef = xref.getNewTemporaryRef() as Ref;
      annotationDict = type.createNewDict(annotation, xref, apRef: apRef);
      changes.put(apRef, <String, dynamic>{'data': ap});
    } else {
      annotationDict = type.createNewDict(annotation, xref);
    }
    final parentTreeId = annotation['parentTreeId'];
    if (_isInteger(parentTreeId)) {
      annotationDict.set('StructParent', (parentTreeId as num).toInt());
    }

    changes.put(annotationRef, <String, dynamic>{'data': annotationDict});

    final retRef = <String, dynamic>{'ref': annotationRef};
    final popup = annotation['popup'];
    if (popup is Map) {
      final popupMap =
          popup is Map<String, dynamic> ? popup : popup.cast<String, dynamic>();
      if (_truthy(popupMap['deleted'])) {
        annotationDict.delete('Popup');
        annotationDict.delete('Contents');
        annotationDict.delete('RC');
        return <Map<String, dynamic>>[retRef];
      }
      final popupRef = (popupMap['ref'] as Ref?) ??
          (popupMap['ref'] = xref.getNewTemporaryRef() as Ref);
      popupMap['parent'] = annotationRef;
      final popupDict = PopupAnnotation.createNewDict(popupMap, xref);
      changes.put(popupRef, <String, dynamic>{'data': popupDict});
      annotationDict.setIfDefined(
        'Contents',
        stringToAsciiOrUTF16BE(popupMap['contents'] as String?),
      );
      annotationDict.set('Popup', popupRef);

      return <Map<String, dynamic>>[
        retRef,
        <String, dynamic>{'ref': popupRef},
      ];
    }

    return <Map<String, dynamic>>[retRef];
  }

  static Future<MarkupAnnotation> _createNewPrintAnnotation(
    _NewAnnotationType type,
    AnnotationGlobals annotationGlobals,
    dynamic xref,
    Map<String, dynamic> annotation,
    NewAnnotationParams params,
  ) async {
    final ap = await type.createNewAppearanceStream(annotation, xref, params);
    final annotationDict = type.createNewDict(annotation, xref, ap: ap);

    final newAnnotation = type.create(
      AnnotationParams(
        dict: annotationDict,
        xref: xref,
        annotationGlobals: annotationGlobals,
        evaluatorOptions: params.evaluatorOptions,
      ),
    );

    final ref = annotation['ref'];
    if (ref is Ref) {
      newAnnotation.ref = newAnnotation.refToReplace = ref;
    }

    return newAnnotation;
  }
}

/// `XFAFactory.getRichTextAsHtml(rc)`, in its serializable form.
Map<String, dynamic>? _richText(Object? rc) {
  final richText = XFAFactory.getRichTextAsHtml(rc);
  if (richText == null) {
    return null;
  }
  return <String, dynamic>{'html': richText.html, 'str': richText.str};
}
