// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:async' show Completer, unawaited;
import 'dart:math' as math;
import 'dart:typed_data';

import '../shared/murmurhash3.dart';
import '../shared/util.dart';
import 'base_stream.dart';
import 'bidi.dart';
import 'cmap.dart';
import 'colorspace.dart';
import 'colorspace_utils.dart';
import 'core_utils.dart';
import 'encodings.dart';
import 'evaluator_normalize_unicode.dart';
import 'evaluator_preprocessor.dart';
import 'font_renderer.dart';
import 'font_substitutions.dart';
import 'fonts.dart';
import 'fonts_utils.dart';
import 'function.dart';
import 'glyphlist.dart';
import 'image.dart';
import 'image_utils.dart'
    show
        GlobalImageCache,
        LocalGStateCache,
        LocalImageCache,
        LocalTilingPatternCache,
        RegionalImageCache;
import 'intersector.dart';
import 'metrics.dart';
import 'obj_bin_transform_core.dart';
import 'operator_list.dart';
import 'pattern.dart';
import 'primitives.dart';
import 'standard_fonts.dart';
import 'stream.dart' show Stream;
import 'to_unicode_map.dart';
import 'unicode.dart';
import 'xfa_fonts.dart';

export 'evaluator_preprocessor.dart'
    show
        EvalState,
        EvaluatorOperation,
        EvaluatorPreprocessor,
        EvaluatorState,
        OpSpec,
        StateManager;

part 'evaluator_fonts.dart';
part 'evaluator_text_content.dart';

/// The default evaluator options (`DefaultPartialEvaluatorOptions`).
///
/// Options passed to [PartialEvaluator] are merged on top of these, since a
/// Dart `Map` lookup of a missing key yields `null` rather than the JS
/// `undefined` the upstream code relies upon.
const Map<String, dynamic> defaultPartialEvaluatorOptions = <String, dynamic>{
  'maxImageSize': -1,
  'disableFontFace': false,
  'ignoreErrors': false,
  'isOffscreenCanvasSupported': false,
  'isImageDecoderSupported': false,
  'canvasMaxAreaInBytes': -1,
  'fontExtraProperties': false,
  'useSystemFonts': true,
  'useWasm': true,
  'useWorkerFetch': true,
  'cMapUrl': null,
  'cMapPacked': true,
  'iccUrl': null,
  'standardFontDataUrl': null,
  'wasmUrl': null,
  'hasGPU': false,
};

abstract class PatternType {
  static const int tiling = 1;
  static const int shading = 2;
}

// Optionally avoid sending individual, or very few, text chunks to reduce
// `postMessage` overhead with ReadableStream (see issue 13962).
//
// PLEASE NOTE: This value should *not* be too large (it's used as a lower limit
// in `enqueueChunk`), since that would cause streaming of textContent to become
// essentially useless in practice by sending all (or most) chunks at once.
// Also, a too large value would (indirectly) affect the main-thread `textLayer`
// building negatively by forcing all textContent to be handled at once, which
// could easily end up hurting *overall* performance (e.g. rendering as well).
const int textChunkBatchSize = 10;

/// Fetches binary data (built-in CMaps, standard fonts) by URL.
///
/// Upstream uses `fetch` when `useWorkerFetch` is set. The core is pure Dart,
/// so the embedding application installs the transport explicitly.
typedef EvaluatorBinaryDataFetcher = Future<Uint8List> Function(String url);

/// The id factory interface used by the evaluator (the page-local
/// `idFactory` of upstream `Page`).
abstract class LocalIdFactory implements FontSubstitutionIdFactory {
  String createObjId();

  String getPageObjId();
}

/// Used when the evaluator is created without an `idFactory` (direct API and
/// unit-test usage), mirroring the upstream page-local id factory.
class _DefaultLocalIdFactory implements LocalIdFactory {
  _DefaultLocalIdFactory(this.pageIndex);

  final int pageIndex;
  int _objCounter = 0;
  int _fontCounter = 0;

  @override
  String createObjId() => 'p${pageIndex}_${++_objCounter}';

  @override
  String getPageObjId() => 'p$pageIndex';

  @override
  String getDocId() => 'g_p$pageIndex';

  @override
  String createFontId() => 'f${++_fontCounter}';
}

// Convert PDF blend mode names to HTML5 blend mode names.
String normalizeBlendMode(dynamic value, [bool parsingArray = false]) {
  return _normalizeBlendMode(value, parsingArray) ?? 'source-over';
}

String? _normalizeBlendMode(dynamic value, bool parsingArray) {
  if (value is List) {
    // Use the first *supported* BM value in the Array (fixes issue11279.pdf).
    for (final val in value) {
      final maybeBM = _normalizeBlendMode(val, /* parsingArray = */ true);
      if (maybeBM != null) {
        return maybeBM;
      }
    }
    warn('Unsupported blend mode Array: $value');
    return 'source-over';
  }

  if (value is! Name) {
    if (parsingArray) {
      return null;
    }
    return 'source-over';
  }
  switch (value.name) {
    case 'Normal':
    case 'Compatible':
      return 'source-over';
    case 'Multiply':
      return 'multiply';
    case 'Screen':
      return 'screen';
    case 'Overlay':
      return 'overlay';
    case 'Darken':
      return 'darken';
    case 'Lighten':
      return 'lighten';
    case 'ColorDodge':
      return 'color-dodge';
    case 'ColorBurn':
      return 'color-burn';
    case 'HardLight':
      return 'hard-light';
    case 'SoftLight':
      return 'soft-light';
    case 'Difference':
      return 'difference';
    case 'Exclusion':
      return 'exclusion';
    case 'Hue':
      return 'hue';
    case 'Saturation':
      return 'saturation';
    case 'Color':
      return 'color';
    case 'Luminosity':
      return 'luminosity';
  }
  if (parsingArray) {
    return null;
  }
  warn('Unsupported blend mode: ${value.name}');
  return 'source-over';
}

/// The cached image operations (`cacheData` upstream) of an image XObject.
class ImageCacheEntry {
  ImageCacheEntry({
    this.objId,
    required this.fn,
    required this.args,
    this.optionalContent,
    this.hasMask = false,
    this.byteSize,
  });

  final String? objId;
  final int fn;
  final List<dynamic> args;
  final Map<String, dynamic>? optionalContent;
  final bool hasMask;

  /// Used by [GlobalImageCache] to account for the decoded image size.
  int? byteSize;
}

void _addCachedImageOps(OperatorList opList, ImageCacheEntry cached) {
  final objId = cached.objId;
  if (objId != null) {
    opList.addDependency(objId);
  }
  opList.addImageOps(
      cached.fn, cached.args, cached.optionalContent, cached.hasMask);

  if (cached.fn == OPS.paintImageMaskXObject && cached.args.isNotEmpty) {
    final mask = cached.args[0];
    if (mask is Map && mask['count'] is int && (mask['count'] as int) > 0) {
      mask['count'] = (mask['count'] as int) + 1;
    }
  }
}

class _TilingPatternCacheEntry {
  _TilingPatternCacheEntry({
    required this.operatorListIR,
    required this.needsIsolation,
    required this.dict,
  });

  final Map<String, dynamic> operatorListIR;
  final bool needsIsolation;
  final Dict dict;
}

// Trying to minimize Date.now() usage and check every 100 time.
class TimeSlotManager {
  static const int timeSlotDurationMs = 20;

  static const int checkTimeEvery = 100;

  TimeSlotManager() {
    reset();
  }

  late int _endTime;
  int _checked = 0;

  bool check() {
    if (++_checked < checkTimeEvery) {
      return false;
    }
    _checked = 0;
    return _endTime <= DateTime.now().millisecondsSinceEpoch;
  }

  void reset() {
    _endTime = DateTime.now().millisecondsSinceEpoch + timeSlotDurationMs;
    _checked = 0;
  }
}

/// Converts the numeric operands of a color operator, replacing non-numbers
/// by zero (upstream would produce `NaN` components).
List<num> _colorComponents(List<dynamic> args) =>
    args.map((value) => value is num ? value : 0).toList();

List<double> _toDoubles(List<dynamic> args) =>
    args.map((value) => value is num ? value.toDouble() : double.nan).toList();

/// The content-stream evaluator used by pages, annotations, Form XObjects,
/// patterns and Type3 glyphs.
///
/// The `handler` is the worker-side message handler: it receives fonts,
/// images and patterns through `send("commonobj" | "obj", ...)`, exactly as
/// upstream. When no handler is available (in-process API usage) the data of
/// images and shading patterns is placed directly in the operator list where
/// upstream would put an object id; see [hasHandler].
class PartialEvaluator {
  PartialEvaluator({
    required this.xref,
    this.handler,
    required this.pageIndex,
    LocalIdFactory? idFactory,
    RefSetCache? fontCache,
    Map<String, dynamic>? builtInCMapCache,
    Map<String, dynamic>? standardFontDataCache,
    GlobalColorSpaceCache? globalColorSpaceCache,
    GlobalImageCache? globalImageCache,
    Map<String, dynamic>? systemFontCache,
    Map<String, dynamic>? options,
  })  : idFactory = idFactory ?? _DefaultLocalIdFactory(pageIndex),
        fontCache = fontCache ?? RefSetCache(),
        builtInCMapCache = builtInCMapCache ?? <String, dynamic>{},
        standardFontDataCache = standardFontDataCache ?? <String, dynamic>{},
        globalColorSpaceCache =
            globalColorSpaceCache ?? GlobalColorSpaceCache(),
        globalImageCache = globalImageCache ?? GlobalImageCache(),
        systemFontCache = _typedSystemFontCache(systemFontCache),
        options = <String, dynamic>{
          ...defaultPartialEvaluatorOptions,
          ...?options,
        },
        _regionalImageCache = RegionalImageCache();

  PartialEvaluator._clone(PartialEvaluator source, this.options)
      : xref = source.xref,
        handler = source.handler,
        pageIndex = source.pageIndex,
        idFactory = source.idFactory,
        fontCache = source.fontCache,
        builtInCMapCache = source.builtInCMapCache,
        standardFontDataCache = source.standardFontDataCache,
        globalColorSpaceCache = source.globalColorSpaceCache,
        globalImageCache = source.globalImageCache,
        systemFontCache = source.systemFontCache,
        type3FontRefs = source.type3FontRefs,
        _regionalImageCache = source._regionalImageCache,
        _pdfFunctionFactoryCache = source._pdfFunctionFactory;

  /// The `XRef` (or a compatible mock) used to resolve references.
  final dynamic xref;

  /// The worker message handler (`send`/`sendWithPromise`), or `null`.
  final dynamic handler;
  final int pageIndex;
  final LocalIdFactory idFactory;
  final RefSetCache fontCache;
  final Map<String, dynamic> builtInCMapCache;
  final Map<String, dynamic> standardFontDataCache;
  final GlobalColorSpaceCache globalColorSpaceCache;
  final GlobalImageCache globalImageCache;
  final Map<String, FontSubstitutionInfo?> systemFontCache;
  final Map<String, dynamic> options;

  RefSet? type3FontRefs;

  final RegionalImageCache _regionalImageCache;

  /// Transport used for `useWorkerFetch` requests, see
  /// [EvaluatorBinaryDataFetcher].
  static EvaluatorBinaryDataFetcher? binaryDataFetcher;

  // The catalog keeps an untyped `systemFontCache`; keep a typed companion
  // map per document so that `getFontSubstitution` can share its results.
  static final Expando<Map<String, FontSubstitutionInfo?>> _systemFontCaches =
      Expando<Map<String, FontSubstitutionInfo?>>('systemFontCache');

  static Map<String, FontSubstitutionInfo?> _typedSystemFontCache(
    Map<String, dynamic>? cache,
  ) {
    if (cache == null) {
      return <String, FontSubstitutionInfo?>{};
    }
    if (cache is Map<String, FontSubstitutionInfo?>) {
      return cache;
    }
    return _systemFontCaches[cache] ??= <String, FontSubstitutionInfo?>{};
  }

  PDFFunctionFactory? _pdfFunctionFactoryCache;

  /// Since Functions are only cached (locally) by reference, we can share one
  /// `PDFFunctionFactory` instance within this `PartialEvaluator` instance.
  PDFFunctionFactory get _pdfFunctionFactory =>
      _pdfFunctionFactoryCache ??= PDFFunctionFactory(xref: xref);

  bool get parsingType3Font => type3FontRefs != null;

  /// Whether a worker message handler is available, see [PartialEvaluator].
  bool get hasHandler => handler != null;

  bool get _ignoreErrors => options['ignoreErrors'] == true;

  PartialEvaluator clone([Map<String, dynamic>? newOptions]) {
    return PartialEvaluator._clone(this, <String, dynamic>{
      ...options,
      ...?newOptions,
    });
  }

  void _send(String actionName, List<dynamic> data,
      [List<dynamic>? transfers]) {
    if (transfers == null) {
      handler?.send(actionName, data);
    } else {
      handler?.send(actionName, data, transfers);
    }
  }

  static void _ensureNotTerminated(dynamic task) {
    if (task != null) {
      task.ensureNotTerminated();
    }
  }

  static String _taskName(dynamic task) {
    if (task == null) {
      return '';
    }
    try {
      return '${task.name}';
    } on NoSuchMethodError {
      return '';
    }
  }

  dynamic _fetchIfRef(dynamic value) =>
      value is Ref && xref != null ? xref.fetch(value) : value;

  bool hasBlendModes(dynamic resources, RefSet nonBlendModesSet) {
    if (resources is! Dict) {
      return false;
    }
    if (resources.objId != null && nonBlendModesSet.has(resources.objId)) {
      return false;
    }

    final processed = RefSet(nonBlendModesSet);
    if (resources.objId != null) {
      processed.put(resources.objId);
    }

    final nodes = <Dict>[resources];
    while (nodes.isNotEmpty) {
      final node = nodes.removeAt(0);
      // First check the current resources for blend modes.
      final graphicStates = node.get('ExtGState');
      if (graphicStates is Dict) {
        for (var graphicState in graphicStates.getRawValues()) {
          if (graphicState is Ref) {
            if (processed.has(graphicState)) {
              continue; // The ExtGState has already been processed.
            }
            try {
              graphicState = xref.fetch(graphicState);
            } catch (ex) {
              if (ex is MissingDataException) {
                rethrow;
              }
              // Avoid parsing a corrupt ExtGState more than once.
              processed.put(graphicState);

              info('hasBlendModes - ignoring ExtGState: "$ex".');
              continue;
            }
          }
          if (graphicState is! Dict) {
            continue;
          }
          if (graphicState.objId != null) {
            processed.put(graphicState.objId);
          }

          final bm = graphicState.get('BM');
          if (bm is Name) {
            if (bm.name != 'Normal') {
              return true;
            }
            continue;
          }
          if (bm is List) {
            for (final element in bm) {
              if (element is Name && element.name != 'Normal') {
                return true;
              }
            }
          }
        }
      }
      // Descend into the XObjects to look for more resources and blend modes.
      final xObjects = node.get('XObject');
      if (xObjects is! Dict) {
        continue;
      }
      for (var xObject in xObjects.getRawValues()) {
        if (xObject is Ref) {
          if (processed.has(xObject)) {
            // The XObject has already been processed, and by avoiding a
            // redundant `xref.fetch` we can *significantly* reduce the load
            // time for badly generated PDF files (fixes issue6961.pdf).
            continue;
          }
          try {
            xObject = xref.fetch(xObject);
          } catch (ex) {
            if (ex is MissingDataException) {
              rethrow;
            }
            // Avoid parsing a corrupt XObject more than once.
            processed.put(xObject);

            info('hasBlendModes - ignoring XObject: "$ex".');
            continue;
          }
        }
        if (xObject is! BaseStream) {
          continue;
        }
        final xDict = xObject.dict;
        if (xDict == null) {
          continue;
        }
        if (xDict.objId != null) {
          processed.put(xDict.objId);
        }
        final xResources = xDict.get('Resources');
        if (xResources is! Dict) {
          continue;
        }
        // Checking objId to detect an infinite loop.
        if (xResources.objId != null && processed.has(xResources.objId)) {
          continue;
        }

        nodes.add(xResources);
        if (xResources.objId != null) {
          processed.put(xResources.objId);
        }
      }
    }

    // When no blend modes exist, there's no need re-fetch/re-parse any of the
    // processed `Ref`s again for subsequent pages. This helps reduce redundant
    // `XRef.fetch` calls for some documents (e.g. issue6961.pdf).
    for (final ref in processed) {
      nonBlendModesSet.put(ref);
    }
    return false;
  }

  Future<void> buildFormXObject(
    Dict resources,
    BaseStream xobj,
    Map<String, dynamic>? smask,
    OperatorList operatorList,
    dynamic task,
    EvalState initialState,
    LocalColorSpaceCache localColorSpaceCache,
    RefSet? seenRefs,
  ) async {
    final dict = xobj.dict!;
    final matrix = lookupMatrix(dict.getArray('Matrix'), null) as List?;
    final bbox = lookupNormalRect(dict.getArray('BBox'), null) as List?;
    Float32List? f32bbox =
        bbox == null ? null : Float32List.fromList(_toDoubles(bbox));
    if (f32bbox != null && f32bbox.any((x) => !x.isFinite)) {
      f32bbox = null;
    }

    Map<String, dynamic>? optionalContent;
    var hasOptionalContent = false;
    if (dict.has('OC')) {
      optionalContent =
          await parseMarkedContentProps(dict.get('OC'), resources);
      hasOptionalContent = true;
    }
    if (hasOptionalContent) {
      operatorList.addOp(OPS.beginMarkedContentProps, ['OC', optionalContent]);
    }

    final group = dict.get('Group');
    OperatorList newOpList;
    Map<String, dynamic>? groupOptions;

    // If it's a group, a new canvas will be created that is the size of the
    // bounding box and translated to the correct position so we don't need to
    // apply the bounding box to it.
    final f32matrix =
        matrix == null ? null : Float32List.fromList(_toDoubles(matrix));
    final args = <dynamic>[f32matrix, group == null ? f32bbox : null];
    final localResources = dict.get('Resources');

    if (group is Dict) {
      groupOptions = <String, dynamic>{
        'matrix': matrix,
        'bbox': f32bbox,
        'smask': smask,
        'isolated': false,
        'knockout': false,
        'needsIsolation': false,
      };

      final groupSubtype = group.get('S');
      ColorSpace? colorSpace;
      if (isName(groupSubtype, 'Transparency')) {
        groupOptions['isolated'] = group.get('I') == true;
        groupOptions['knockout'] = group.get('K') == true;
        if (group.has('CS')) {
          colorSpace = _parseColorSpace(
            group.getRaw('CS'),
            resources,
            localColorSpaceCache,
          );
        }
      }

      final backdrop = smask?['backdrop'];
      if (smask != null && backdrop is List) {
        colorSpace ??= ColorSpaceUtils.rgb;
        smask['backdrop'] = colorSpace.getRgbHex(_colorComponents(backdrop), 0);
      }

      newOpList = CheckedOperatorList();
    } else {
      newOpList = operatorList;
      operatorList.addOp(OPS.paintFormXObjectBegin, args);
    }

    await getOperatorList(
      stream: xobj,
      task: task,
      resources: localResources is Dict ? localResources : resources,
      operatorList: newOpList,
      initialState: initialState,
      prevRefs: seenRefs,
    );

    if (groupOptions != null) {
      groupOptions['needsIsolation'] =
          (newOpList as CheckedOperatorList).needsIsolation || smask != null;
      operatorList.addOp(OPS.beginGroup, [groupOptions]);
      operatorList.addOp(OPS.paintFormXObjectBegin, args);
      operatorList.addOpList(newOpList);
      operatorList.addOp(OPS.paintFormXObjectEnd, []);
      operatorList.addOp(OPS.endGroup, [groupOptions]);
    } else {
      operatorList.addOp(OPS.paintFormXObjectEnd, []);
    }

    if (hasOptionalContent) {
      operatorList.addOp(OPS.endMarkedContent, []);
    }
  }

  void _sendImgData(
    String objId,
    Map<String, dynamic>? imgData, [
    bool cacheGlobally = false,
  ]) {
    // Upstream transfers `imgData.bitmap || imgData.data.buffer`; the buffers
    // are copied by the worker port anyway.
    final bitmap = imgData?['bitmap'];
    final transfers = bitmap == null ? null : <dynamic>[bitmap];
    if (parsingType3Font || cacheGlobally) {
      _send('commonobj', [objId, 'Image', imgData], transfers);
      return;
    }
    _send('obj', [objId, pageIndex, 'Image', imgData], transfers);
  }

  static int _imageDataLength(Map<String, dynamic> imgData) {
    if (imgData['bitmap'] != null) {
      return (imgData['width'] as int) * (imgData['height'] as int) * 4;
    }
    final data = imgData['data'];
    return data is List ? data.length : 0;
  }

  Future<void> buildPaintImageXObject({
    required Dict resources,
    required BaseStream image,
    bool isInline = false,
    required OperatorList operatorList,
    String? cacheKey,
    required LocalImageCache localImageCache,
    required LocalColorSpaceCache localColorSpaceCache,
  }) async {
    final maxImageSize = options['maxImageSize'] as num? ?? -1;
    final isOffscreenCanvasSupported =
        options['isOffscreenCanvasSupported'] == true;

    final dict = image.dict!;
    final imageRef = dict.objId;
    final w = dict.get('W', 'Width');
    final h = dict.get('H', 'Height');

    if (!(w is num && w != 0) || !(h is num && h != 0)) {
      warn('Image dimensions are missing, or not numbers.');
      return;
    }
    if (maxImageSize != -1 && w * h > maxImageSize) {
      const msg = 'Image exceeded maximum allowed size and was removed.';

      if (!_ignoreErrors) {
        throw FormatError(msg);
      }
      warn(msg);
      return;
    }

    Map<String, dynamic>? optionalContent;
    if (dict.has('OC')) {
      optionalContent =
          await parseMarkedContentProps(dict.get('OC'), resources);
    }

    final imageMask = dict.get('IM', 'ImageMask') == true;
    if (imageMask) {
      // This depends on a tmpCanvas being filled with the
      // current fillStyle, such that processing the pixel
      // data can't be done here. Instead of creating a
      // complete PDFImage, only read the information needed
      // for later.
      final imgData = await PDFImage.createMask(
        image: image,
        isOffscreenCanvasSupported:
            isOffscreenCanvasSupported && !parsingType3Font,
      );

      if (imgData['isSingleOpaquePixel'] == true) {
        // Handles special case of mainly LaTeX documents which use image
        // masks to draw lines with the current fill style.
        const fn = OPS.paintSolidColorImageMask;
        final args = <dynamic>[];
        operatorList.addImageOps(fn, args, optionalContent);

        if (cacheKey != null) {
          final cacheData = ImageCacheEntry(
            fn: fn,
            args: args,
            optionalContent: optionalContent,
          );
          localImageCache.set(cacheKey, imageRef, cacheData);

          if (imageRef != null) {
            _regionalImageCache.set(/* name = */ null, imageRef, cacheData);
          }
        }
        return;
      }

      if (parsingType3Font) {
        // NOTE: Compared to other image resources we don't bother caching
        // Type3-glyph image masks, since we've not come across any cases
        // where that actually helps.
        // In Type3-glyphs image masks are "always" inline resources,
        // they're usually fairly small and aren't being re-used either.
        final compiled = compileType3Glyph(imgData);

        if (compiled != null) {
          operatorList.addImageOps(
              OPS.constructPath, compiled, optionalContent);
          return;
        }
        warn('Cannot compile Type3 glyph.');

        // If compilation failed, or was disabled, fallback to using an inline
        // image mask; this case should be extremely rare.
        operatorList.addImageOps(
          OPS.paintImageMaskXObject,
          [imgData],
          optionalContent,
        );
        return;
      }

      String? objId;
      dynamic maskData;
      if (hasHandler) {
        objId = 'mask_${idFactory.createObjId()}';
        operatorList.addDependency(objId);

        imgData['dataLen'] = _imageDataLength(imgData);
        _sendImgData(objId, imgData);
        maskData = objId;
      } else {
        // No worker channel: keep the mask bits in the operator list.
        maskData = imgData['bitmap'] ?? imgData['data'];
      }

      const fn = OPS.paintImageMaskXObject;
      final args = <dynamic>[
        <String, dynamic>{
          'data': maskData,
          'width': imgData['width'],
          'height': imgData['height'],
          'interpolate': imgData['interpolate'],
          'count': 1,
        },
      ];
      operatorList.addImageOps(fn, args, optionalContent);

      if (cacheKey != null) {
        final cacheData = ImageCacheEntry(
          objId: objId,
          fn: fn,
          args: args,
          optionalContent: optionalContent,
        );
        localImageCache.set(cacheKey, imageRef, cacheData);

        if (imageRef != null) {
          _regionalImageCache.set(/* name = */ null, imageRef, cacheData);
        }
      }
      return;
    }

    const smallImageDimensions = 200;
    final hasMask = dict.has('SMask') || dict.has('Mask');
    // Inlining small images into the queue as RGB data
    if (isInline && w + h < smallImageDimensions && !hasMask) {
      try {
        final imageObj = PDFImage(
          xref: xref,
          res: resources,
          image: image,
          isInline: isInline,
          pdfFunctionFactory: _pdfFunctionFactory,
          globalColorSpaceCache: globalColorSpaceCache,
          localColorSpaceCache: localColorSpaceCache,
        );
        // We force the use of RGBA_32BPP images here, because we can't handle
        // any other kind.
        final imgData = await imageObj.createImageData(
          forceRGBA: true,
          isOffscreenCanvasSupported: false,
        );
        operatorList.addImageOps(
          OPS.paintInlineImageXObject,
          [imgData],
          optionalContent,
        );
      } catch (reason) {
        if (reason is MissingDataException) {
          rethrow;
        }
        final msg = 'Unable to decode inline image: "$reason".';

        if (!_ignoreErrors) {
          throw FormatError(msg);
        }
        warn(msg);
      }
      return;
    }

    // If there is no imageMask, create the PDFImage and a lot
    // of image processing can be done here.
    var objId = 'img_${idFactory.createObjId()}';
    var cacheGlobally = false;
    ImageCacheEntry? globalCacheData;

    if (parsingType3Font) {
      objId = '${idFactory.getDocId()}_type3_$objId';
    } else if (cacheKey != null && imageRef != null) {
      cacheGlobally = globalImageCache.shouldCache(imageRef, pageIndex);

      if (cacheGlobally) {
        assert(!isInline, 'Cannot cache an inline image globally.');

        objId = '${idFactory.getDocId()}_$objId';
      }
    }

    const fn = OPS.paintImageXObject;
    final List<dynamic> args;

    if (!hasHandler) {
      // No worker channel: decode the image now and keep the pixels in the
      // operator list, in place of the object id.
      final imgData = await _decodeImageInline(
        resources,
        image,
        isInline,
        localColorSpaceCache,
        imageRef,
        objId,
      );
      if (imgData == null) {
        return;
      }
      args = <dynamic>[imgData, w, h];
      operatorList.addImageOps(fn, args, optionalContent, hasMask);
      if (cacheGlobally) {
        globalCacheData = ImageCacheEntry(
          fn: fn,
          args: args,
          optionalContent: optionalContent,
          hasMask: hasMask,
          byteSize: imgData['dataLen'] as int?,
        );
      }
    } else {
      // Ensure that the dependency is added before the image is decoded.
      operatorList.addDependency(objId);

      args = <dynamic>[objId, w, h];
      operatorList.addImageOps(fn, args, optionalContent, hasMask);

      if (cacheGlobally) {
        globalCacheData = ImageCacheEntry(
          objId: objId,
          fn: fn,
          args: args,
          optionalContent: optionalContent,
          hasMask: hasMask,
          byteSize: 0, // Temporary entry, to avoid `setData` returning early.
        );

        if (globalImageCache.hasDecodeFailed(imageRef!)) {
          globalImageCache.setData(imageRef, globalCacheData);

          _sendImgData(objId, /* imgData = */ null, cacheGlobally);
          return;
        }

        // For large (at least 500x500) or more complex images that we'll
        // cache globally, check if the image is still cached locally on the
        // main-thread to avoid having to re-parse the image (since that can
        // be slow).
        if (w * h > 250000 || hasMask) {
          final localLength = await handler.sendWithPromise('commonobj', [
            objId,
            'CopyLocalImage',
            <String, dynamic>{'imageRef': imageRef},
          ]);

          if (localLength is int && localLength != 0) {
            globalImageCache.setData(imageRef, globalCacheData);
            globalImageCache.addByteSize(imageRef, localLength);
            return;
          }
        }
      }

      unawaited(
        _buildAndSendImage(
          resources,
          image,
          isInline,
          localColorSpaceCache,
          imageRef,
          objId,
          cacheGlobally,
          isOffscreenCanvasSupported,
        ),
      );
    }

    if (cacheKey != null) {
      final cacheData = ImageCacheEntry(
        objId: hasHandler ? objId : null,
        fn: fn,
        args: args,
        optionalContent: optionalContent,
        hasMask: hasMask,
      );
      localImageCache.set(cacheKey, imageRef, cacheData);

      if (imageRef != null) {
        _regionalImageCache.set(/* name = */ null, imageRef, cacheData);

        if (cacheGlobally) {
          assert(
            globalCacheData != null,
            'The global cache-data must be available.',
          );
          globalImageCache.setData(imageRef, globalCacheData);
        }
      }
    }
  }

  Future<void> _buildAndSendImage(
    Dict resources,
    BaseStream image,
    bool isInline,
    LocalColorSpaceCache localColorSpaceCache,
    Object? imageRef,
    String objId,
    bool cacheGlobally,
    bool isOffscreenCanvasSupported,
  ) async {
    try {
      final imageObj = await PDFImage.buildImage(
        xref: xref,
        res: resources,
        image: image,
        isInline: isInline,
        pdfFunctionFactory: _pdfFunctionFactory,
        globalColorSpaceCache: globalColorSpaceCache,
        localColorSpaceCache: localColorSpaceCache,
      );
      final imgData = Map<String, dynamic>.from(
        await imageObj.createImageData(
          forceRGBA: false,
          isOffscreenCanvasSupported: isOffscreenCanvasSupported,
        ) as Map,
      );
      imgData['dataLen'] = _imageDataLength(imgData);
      imgData['ref'] = imageRef;

      if (cacheGlobally && imageRef != null) {
        globalImageCache.addByteSize(imageRef, imgData['dataLen'] as int);
      }
      _sendImgData(objId, imgData, cacheGlobally);
    } catch (reason) {
      warn('Unable to decode image "$objId": "$reason".');

      if (imageRef != null) {
        globalImageCache.addDecodeFailed(imageRef);
      }
      _sendImgData(objId, /* imgData = */ null, cacheGlobally);
    }
  }

  /// Decodes an image XObject to an RGBA payload for the handler-less mode.
  Future<Map<String, dynamic>?> _decodeImageInline(
    Dict resources,
    BaseStream image,
    bool isInline,
    LocalColorSpaceCache localColorSpaceCache,
    Object? imageRef,
    String objId,
  ) async {
    try {
      image.reset();
      final imageObj = await PDFImage.buildImage(
        xref: xref,
        res: resources,
        image: image,
        isInline: isInline,
        pdfFunctionFactory: _pdfFunctionFactory,
        globalColorSpaceCache: globalColorSpaceCache,
        localColorSpaceCache: localColorSpaceCache,
      );
      final imgData = Map<String, dynamic>.from(
        await imageObj.createImageData(forceRGBA: true) as Map,
      );
      imgData['dataLen'] = _imageDataLength(imgData);
      imgData['ref'] = imageRef;
      return imgData;
    } catch (reason) {
      if (reason is MissingDataException) {
        rethrow;
      }
      warn('Unable to decode image "$objId": "$reason".');

      if (imageRef != null) {
        globalImageCache.addDecodeFailed(imageRef);
      }
      return null;
    }
  }

  Future<void> handleSMask(
    Dict smask,
    Dict resources,
    OperatorList operatorList,
    dynamic task,
    StateManager<EvalState> stateManager,
    LocalColorSpaceCache localColorSpaceCache,
    RefSet? seenRefs,
  ) {
    final smaskContent = smask.get('G');
    if (smaskContent is! BaseStream || smaskContent.dict == null) {
      throw FormatError('Invalid SMask group (/G) entry.');
    }
    final subtype = smask.get('S');
    final smaskOptions = <String, dynamic>{
      'subtype': subtype is Name ? subtype.name : null,
      'backdrop': smask.get('BC'),
    };

    // The SMask might have a alpha/luminosity value transfer function --
    // we will build a map of integer values in range 0..255 to be fast.
    final transferObj = smask.get('TR');
    if (isPDFFunction(transferObj)) {
      final transferFn = _pdfFunctionFactory.create(transferObj);
      final transferMap = Uint8List(256);
      final tmp = Float32List(1);
      for (var i = 0; i < 256; i++) {
        tmp[0] = i / 255;
        transferFn(tmp, 0, tmp, 0);
        transferMap[i] = (tmp[0] * 255).toInt();
      }
      smaskOptions['transferMap'] = transferMap;
    }

    return buildFormXObject(
      resources,
      smaskContent,
      smaskOptions,
      operatorList,
      task,
      stateManager.state.clone(newPath: true),
      localColorSpaceCache,
      seenRefs,
    );
  }

  List<Uint8List?>? handleTransferFunction(dynamic tr) {
    List<dynamic> transferArray;
    if (tr is List) {
      transferArray = tr;
      if (tr.length > 1 && tr.every((map) => map == tr[0])) {
        // All entries in the array are the same, so we can just use one of
        // them.
        transferArray = [tr[0]];
      }
    } else if (isPDFFunction(tr)) {
      transferArray = [tr];
    } else {
      return null; // Not a valid transfer function entry.
    }

    final transferMaps = <Uint8List?>[];
    var numFns = 0, numEffectfulFns = 0;
    for (final entry in transferArray) {
      final transferObj = _fetchIfRef(entry);
      numFns++;

      if (isName(transferObj, 'Identity')) {
        transferMaps.add(null);
        continue;
      } else if (!isPDFFunction(transferObj)) {
        return null; // Not a valid transfer function object.
      }

      final transferFn = _pdfFunctionFactory.create(transferObj);
      final transferMap = Uint8List(256), tmp = Float32List(1);
      for (var j = 0; j < 256; j++) {
        tmp[0] = j / 255;
        transferFn(tmp, 0, tmp, 0);
        transferMap[j] = (tmp[0] * 255).toInt();
      }
      transferMaps.add(transferMap);
      numEffectfulFns++;
    }

    if (!(numFns == 1 || numFns == 4)) {
      return null; // Only 1 or 4 functions are supported, by the specification.
    }
    if (numEffectfulFns == 0) {
      return null; // Only /Identity transfer functions found, which are no-ops.
    }
    return transferMaps;
  }

  Future<void> handleTilingType(
    int fn,
    String? color,
    Dict resources,
    BaseStream pattern,
    Dict patternDict,
    OperatorList operatorList,
    dynamic task,
    LocalTilingPatternCache localTilingPatternCache,
  ) async {
    // Create an IR of the pattern code.
    final tilingOpList = CheckedOperatorList();
    // Merge the available resources, to prevent issues when the patternDict
    // is missing some /Resources entries (fixes issue6541.pdf).
    final patternResources = Dict.merge(
      xref: xref,
      dictArray: [patternDict.get('Resources'), resources],
    );

    try {
      await getOperatorList(
        stream: pattern,
        task: task,
        resources: patternResources,
        operatorList: tilingOpList,
      );
      final operatorListIR = tilingOpList.getIR();
      final needsIsolation = tilingOpList.needsIsolation;
      final tilingPatternIR = getTilingPatternIR(
        operatorListIR,
        patternDict,
        color,
        needsIsolation,
      );
      // Add the dependencies to the parent operator list so they are
      // resolved before the sub operator list is executed synchronously.
      operatorList.addDependencies(tilingOpList.dependencies);
      operatorList.addOp(fn, tilingPatternIR);

      if (patternDict.objId != null) {
        localTilingPatternCache.set(
          /* name = */ null,
          patternDict.objId,
          _TilingPatternCacheEntry(
            operatorListIR: operatorListIR,
            needsIsolation: needsIsolation,
            dict: patternDict,
          ),
        );
      }
    } catch (reason) {
      if (reason is AbortException) {
        return;
      }
      if (_ignoreErrors) {
        warn('handleTilingType - ignoring pattern: "$reason".');
        return;
      }
      rethrow;
    }
  }

  Future<String> handleSetFont(
    Dict resources,
    List<dynamic>? fontArgs,
    dynamic fontRef,
    OperatorList operatorList,
    dynamic task,
    EvalState state, [
    Dict? fallbackFontDict,
    Map<String, dynamic>? cssFontInfo,
  ]) async {
    final fontName = fontArgs != null && fontArgs.isNotEmpty
        ? (fontArgs[0] is Name ? (fontArgs[0] as Name).name : null)
        : null;

    final translated = await loadFont(
      fontName,
      fontRef,
      resources,
      task,
      fallbackFontDict,
      cssFontInfo,
    );

    final font = translated.font;
    if (font is Font && font.isType3Font) {
      // Add the dependencies to the parent operatorList so they are
      // resolved before Type3 operatorLists are executed synchronously.
      operatorList.addDependencies(translated.type3Dependencies!);
    }

    state.font = translated.font;
    translated.send(handler);
    return translated.loadedName;
  }

  List<Glyph> handleText(String chars, EvalState state) {
    final font = state.font;
    if (font is! Font) {
      return const <Glyph>[];
    }
    final glyphs = font.charsToGlyphs(chars);

    if (font.data != null) {
      final isAddToPathSet =
          (state.textRenderingMode & TextRenderingMode.addToPathFlag) != 0;
      if (isAddToPathSet ||
          state.fillColorSpace.name == 'Pattern' ||
          state.strokeColorSpace.name == 'Pattern' ||
          font.disableFontFace) {
        PartialEvaluator.buildFontPaths(font, glyphs, handler, options);
      }
    }
    return glyphs;
  }

  void ensureStateFont(EvaluatorState state) {
    final font = state is EvalState
        ? state.font
        : (state is TextState ? state.font : null);
    if (font != null) {
      return;
    }
    final reason = FormatError(
      'Missing setFont (Tf) operator before text rendering operator.',
    );

    if (_ignoreErrors) {
      warn('ensureStateFont: "$reason".');
      return;
    }
    throw reason;
  }

  Future<void> setGState({
    required Dict resources,
    required Dict gState,
    required OperatorList operatorList,
    required String cacheKey,
    dynamic task,
    required StateManager<EvalState> stateManager,
    required LocalGStateCache localGStateCache,
    required LocalColorSpaceCache localColorSpaceCache,
    RefSet? seenRefs,
  }) async {
    final gStateRef = gState.objId;
    var isSimpleGState = true;
    // This array holds the converted/processed state data.
    final gStateObj = <List<dynamic>>[];
    // The asynchronous entries are processed sequentially, after all the
    // synchronous ones (the upstream promise chain).
    final pending = <Future<void> Function()>[];
    for (final entry in gState) {
      final key = entry[0] as String;
      final value = entry[1];
      switch (key) {
        case 'Type':
          break;
        case 'LW':
          if (value is! num) {
            warn('Invalid LW (line width): $value');
            break;
          }
          gStateObj.add([key, value.abs()]);
          break;
        case 'LC':
        case 'LJ':
        case 'ML':
        case 'D':
        case 'RI':
        case 'FL':
        case 'CA':
        case 'ca':
          gStateObj.add([key, value]);
          break;
        case 'Font':
          isSimpleGState = false;

          pending.add(() async {
            final fontValue = value as List;
            final loadedName = await handleSetFont(
              resources,
              null,
              fontValue[0],
              operatorList,
              task,
              stateManager.state,
            );
            operatorList.addDependency(loadedName);
            gStateObj.add([
              key,
              [loadedName, fontValue[1]],
            ]);
          });
          break;
        case 'BM':
          gStateObj.add([key, normalizeBlendMode(value)]);
          break;
        case 'SMask':
          if (isName(value, 'None')) {
            gStateObj.add([key, false]);
            break;
          }
          if (value is Dict) {
            isSimpleGState = false;

            pending.add(
              () => handleSMask(
                value,
                resources,
                operatorList,
                task,
                stateManager,
                localColorSpaceCache,
                seenRefs,
              ),
            );
            gStateObj.add([key, true]);
          } else {
            warn('Unsupported SMask type');
          }
          break;
        case 'TR':
          final transferMaps = handleTransferFunction(value);
          gStateObj.add([key, transferMaps]);
          break;
        // Only generate info log messages for the following since
        // they are unlikely to have a big impact on the rendering.
        case 'OP':
        case 'op':
        case 'OPM':
        case 'BG':
        case 'BG2':
        case 'UCR':
        case 'UCR2':
        case 'TR2':
        case 'HT':
        case 'SM':
        case 'SA':
        case 'AIS':
        case 'TK':
          // TODO implement these operators.
          info('graphic state operator $key');
          break;
        default:
          info('Unknown graphic state operator $key');
          break;
      }
    }
    for (final job in pending) {
      await job();
    }

    if (gStateObj.isNotEmpty) {
      operatorList.addOp(OPS.setGState, [gStateObj]);
    }

    if (isSimpleGState) {
      localGStateCache.set(cacheKey, gStateRef, gStateObj);
    }
  }

  void buildPath(int fn, List<dynamic> args, EvalState state) {
    final minMax = state.pathMinMax;
    final pathBuffer = state.pathBuffer;
    final a = _toDoubles(args);
    switch (fn) {
      case OPS.rectangle:
        final x = state.currentPointX = a[0];
        final y = state.currentPointY = a[1];
        final width = a[2];
        final height = a[3];
        final xw = x + width;
        final yh = y + height;
        if (width == 0 || height == 0) {
          pathBuffer.addAll([
            DrawOPS.moveTo.toDouble(),
            x,
            y,
            DrawOPS.lineTo.toDouble(),
            xw,
            yh,
            DrawOPS.closePath.toDouble(),
          ]);
        } else {
          pathBuffer.addAll([
            DrawOPS.moveTo.toDouble(),
            x,
            y,
            DrawOPS.lineTo.toDouble(),
            xw,
            y,
            DrawOPS.lineTo.toDouble(),
            xw,
            yh,
            DrawOPS.lineTo.toDouble(),
            x,
            yh,
            DrawOPS.closePath.toDouble(),
          ]);
        }
        Util.rectBoundingBox(x, y, xw, yh, minMax);
        break;
      case OPS.moveTo:
        final x = state.currentPointX = a[0];
        final y = state.currentPointY = a[1];
        pathBuffer.addAll([DrawOPS.moveTo.toDouble(), x, y]);
        Util.pointBoundingBox(x, y, minMax);
        break;
      case OPS.lineTo:
        final x = state.currentPointX = a[0];
        final y = state.currentPointY = a[1];
        pathBuffer.addAll([DrawOPS.lineTo.toDouble(), x, y]);
        Util.pointBoundingBox(x, y, minMax);
        break;
      case OPS.curveTo:
        final startX = state.currentPointX;
        final startY = state.currentPointY;
        final x1 = a[0], y1 = a[1], x2 = a[2], y2 = a[3], x = a[4], y = a[5];
        state.currentPointX = x;
        state.currentPointY = y;
        pathBuffer.addAll([DrawOPS.curveTo.toDouble(), x1, y1, x2, y2, x, y]);
        Util.bezierBoundingBox(startX, startY, x1, y1, x2, y2, x, y, minMax);
        break;
      case OPS.curveTo2:
        final startX = state.currentPointX;
        final startY = state.currentPointY;
        final x1 = a[0], y1 = a[1], x = a[2], y = a[3];
        state.currentPointX = x;
        state.currentPointY = y;
        pathBuffer
            .addAll([DrawOPS.curveTo.toDouble(), startX, startY, x1, y1, x, y]);
        Util.bezierBoundingBox(
            startX, startY, startX, startY, x1, y1, x, y, minMax);
        break;
      case OPS.curveTo3:
        final startX = state.currentPointX;
        final startY = state.currentPointY;
        final x1 = a[0], y1 = a[1], x = a[2], y = a[3];
        state.currentPointX = x;
        state.currentPointY = y;
        pathBuffer.addAll([DrawOPS.curveTo.toDouble(), x1, y1, x, y, x, y]);
        Util.bezierBoundingBox(startX, startY, x1, y1, x, y, x, y, minMax);
        break;
      case OPS.closePath:
        pathBuffer.add(DrawOPS.closePath.toDouble());
        break;
    }
  }

  /// `_getColorSpace` and `_handleColorSpace` combined: the Dart
  /// [ColorSpaceUtils.parse] is synchronous.
  ColorSpace? _parseColorSpace(
    dynamic cs,
    Dict? resources,
    LocalColorSpaceCache localColorSpaceCache,
  ) {
    try {
      return ColorSpaceUtils.parse(
        cs: cs,
        xref: xref,
        resources: resources,
        pdfFunctionFactory: _pdfFunctionFactory,
        globalColorSpaceCache: globalColorSpaceCache,
        localColorSpaceCache: localColorSpaceCache,
        asyncIfNotCached: true,
      );
    } catch (ex) {
      if (ex is AbortException) {
        return null;
      }
      if (_ignoreErrors && ex is! MissingDataException) {
        warn('_handleColorSpace - ignoring ColorSpace: "$ex".');
        return null;
      }
      rethrow;
    }
  }

  /// Returns the id of the shading pattern, `null` when it was ignored.
  ///
  /// Without a [handler] the pattern IR itself is returned, and used by the
  /// caller in place of the object id.
  Object? parseShading({
    required dynamic shading,
    required Dict resources,
    required LocalColorSpaceCache localColorSpaceCache,
    required Map<Object, Object?> localShadingPatternCache,
  }) {
    // Shadings and patterns may be referenced by the same name but the
    // resource dictionary could be different so we can't use the name for the
    // cache key.
    if (localShadingPatternCache.containsKey(shading)) {
      final id = localShadingPatternCache[shading];
      if (id != null) {
        return id;
      }
    }
    List<dynamic> patternIR;

    try {
      final shadingFill = Pattern.parseShading(
        shading,
        xref,
        resources,
        _pdfFunctionFactory,
        globalColorSpaceCache,
        localColorSpaceCache,
      );
      patternIR = shadingFill.getIR() as List<dynamic>;
    } catch (reason) {
      if (reason is AbortException) {
        return null;
      }
      if (_ignoreErrors && reason is! MissingDataException) {
        warn('parseShading - ignoring shading: "$reason".');

        localShadingPatternCache[shading as Object] = null;
        return null;
      }
      rethrow;
    }

    if (!hasHandler) {
      localShadingPatternCache[shading as Object] = patternIR;
      return patternIR;
    }

    var id = 'pattern_${idFactory.createObjId()}';
    if (parsingType3Font) {
      id = '${idFactory.getDocId()}_type3_$id';
    }
    localShadingPatternCache[shading as Object] = id;

    if (parsingType3Font) {
      final buffer = compilePatternInfo(patternIR);
      _send('commonobj', [id, 'Pattern', buffer]);
    } else {
      _send('obj', [id, pageIndex, 'Pattern', patternIR]);
    }
    return id;
  }

  Future<void> handleColorN(
    OperatorList operatorList,
    int fn,
    List<dynamic> args,
    ColorSpace cs,
    Dict patterns,
    Dict resources,
    dynamic task,
    LocalColorSpaceCache localColorSpaceCache,
    LocalTilingPatternCache localTilingPatternCache,
    Map<Object, Object?> localShadingPatternCache,
  ) async {
    // compile tiling patterns
    final patternName = args.isNotEmpty ? args.removeLast() : null;
    // SCN/scn applies patterns along with normal colors
    if (patternName is Name) {
      final rawPattern = patterns.getRaw(patternName.name);
      final base = cs is PatternCS ? cs.base : null;

      final localTilingPattern = rawPattern is Ref
          ? localTilingPatternCache.getByRef(rawPattern)
          : null;
      if (localTilingPattern is _TilingPatternCacheEntry) {
        try {
          final color =
              base != null ? base.getRgbHex(_colorComponents(args), 0) : null;
          final tilingPatternIR = getTilingPatternIR(
            localTilingPattern.operatorListIR,
            localTilingPattern.dict,
            color,
            localTilingPattern.needsIsolation,
          );
          operatorList.addOp(fn, tilingPatternIR);
          return;
        } catch (_) {
          // Handle any errors during normal TilingPattern parsing.
        }
      }

      final pattern = _fetchIfRef(rawPattern);
      if (pattern != null) {
        final dict = pattern is BaseStream ? pattern.dict! : pattern as Dict;
        final typeNum = dict.get('PatternType');

        if (typeNum == PatternType.tiling && pattern is BaseStream) {
          final color =
              base != null ? base.getRgbHex(_colorComponents(args), 0) : null;
          return handleTilingType(
            fn,
            color,
            resources,
            pattern,
            dict,
            operatorList,
            task,
            localTilingPatternCache,
          );
        } else if (typeNum == PatternType.shading) {
          final shading = dict.get('Shading');
          final objId = parseShading(
            shading: shading,
            resources: resources,
            localColorSpaceCache: localColorSpaceCache,
            localShadingPatternCache: localShadingPatternCache,
          );
          if (objId != null) {
            final matrix = lookupMatrix(dict.getArray('Matrix'), null);
            operatorList.addOp(fn, ['Shading', objId, matrix]);
          }
          return;
        }
        throw FormatError('Unknown PatternType: $typeNum');
      }
    }
    throw FormatError('Unknown PatternName: $patternName');
  }

  void _parseVisibilityExpression(
    List<dynamic> array,
    int nestingCounter,
    List<dynamic> currentResult,
  ) {
    const maxNesting = 10;
    if (++nestingCounter > maxNesting) {
      warn('Visibility expression is too deeply nested');
      return;
    }
    final length = array.length;
    final operator = length > 0 ? _fetchIfRef(array[0]) : null;
    if (length < 2 || operator is! Name) {
      warn('Invalid visibility expression');
      return;
    }
    switch (operator.name) {
      case 'And':
      case 'Or':
      case 'Not':
        currentResult.add(operator.name);
        break;
      default:
        warn('Invalid operator ${operator.name} in visibility expression');
        return;
    }
    for (var i = 1; i < length; i++) {
      final raw = array[i];
      final object = _fetchIfRef(raw);
      if (object is List) {
        final nestedResult = <dynamic>[];
        currentResult.add(nestedResult);
        // Recursively parse a subarray.
        _parseVisibilityExpression(object, nestingCounter, nestedResult);
      } else if (raw is Ref) {
        // Reference to an OCG dictionary.
        currentResult.add(raw.toString());
      }
    }
  }

  Future<Map<String, dynamic>?> parseMarkedContentProps(
    dynamic contentProperties,
    Dict resources,
  ) async {
    dynamic optionalContent;
    if (contentProperties is Name) {
      final properties = resources.get('Properties');
      optionalContent =
          properties is Dict ? properties.get(contentProperties.name) : null;
    } else if (contentProperties is Dict) {
      optionalContent = contentProperties;
    } else {
      throw FormatError('Optional content properties malformed.');
    }
    if (optionalContent is! Dict) {
      // Upstream would fail on the `undefined` dictionary.
      throw FormatError('Optional content properties malformed.');
    }

    final type = optionalContent.get('Type');
    final optionalContentType = type is Name ? type.name : null;
    if (optionalContentType == 'OCG') {
      return <String, dynamic>{
        'type': optionalContentType,
        'id': optionalContent.objId?.toString(),
      };
    } else if (optionalContentType == 'OCMD') {
      final expression = optionalContent.get('VE');
      if (expression is List) {
        final result = <dynamic>[];
        _parseVisibilityExpression(expression, 0, result);
        if (result.isNotEmpty) {
          return <String, dynamic>{
            'type': 'OCMD',
            'expression': result,
          };
        }
      }

      final optionalContentGroups = optionalContent.get('OCGs');
      if (optionalContentGroups is List || optionalContentGroups is Dict) {
        final groupIds = <String?>[];
        if (optionalContentGroups is List) {
          for (final ocg in optionalContentGroups) {
            groupIds.add(ocg.toString());
          }
        } else {
          // Dictionary, just use the obj id.
          groupIds.add((optionalContentGroups as Dict).objId?.toString());
        }

        final policy = optionalContent.get('P');
        return <String, dynamic>{
          'type': optionalContentType,
          'ids': groupIds,
          'policy': policy is Name ? policy.name : null,
          'expression': null,
        };
      } else if (optionalContentGroups is Ref) {
        return <String, dynamic>{
          'type': optionalContentType,
          'id': optionalContentGroups.toString(),
        };
      }
    }
    return null;
  }

  Future<void> getOperatorList({
    required BaseStream stream,
    dynamic task,
    Dict? resources,
    required OperatorList operatorList,
    EvalState? initialState,
    Dict? fallbackFontDict,
    RefSet? prevRefs,
  }) async {
    if (stream.isAsync) {
      final bytes = await stream.asyncGetBytes();
      stream = Stream(bytes, 0, bytes.length, stream.dict);
    }

    final objId = stream.dict?.objId;
    final seenRefs = RefSet(prevRefs);

    if (objId != null) {
      if (prevRefs != null && prevRefs.has(objId)) {
        throw FormatError(
          'getOperatorList - ignoring circular reference: $objId',
        );
      }
      seenRefs.put(objId);
    }
    // Ensure that `resources`/`initialState` is correctly initialized,
    // even if the provided parameter is e.g. `null`.
    final res = resources ?? Dict.empty;
    initialState ??= EvalState();

    final localImageCache = LocalImageCache();
    final localColorSpaceCache = LocalColorSpaceCache();
    final localGStateCache = LocalGStateCache();
    final localTilingPatternCache = LocalTilingPatternCache();
    final localShadingPatternCache = Map<Object, Object?>.identity();
    // The Dart parser hands out the same stream object for identical inline
    // images (upstream keys them by `cacheKey`).
    final inlineImageCacheKeys = Map<BaseStream, String>.identity();

    final xobjsValue = res.get('XObject');
    final xobjs = xobjsValue is Dict ? xobjsValue : Dict.empty;
    final patternsValue = res.get('Pattern');
    final patterns = patternsValue is Dict ? patternsValue : Dict.empty;
    final stateManager = StateManager<EvalState>(initialState);
    final preprocessor = EvaluatorPreprocessor(stream, xref, stateManager);
    final timeSlotManager = TimeSlotManager();

    void closePendingRestoreOPS() {
      for (var i = 0, ii = preprocessor.savedStatesDepth; i < ii; i++) {
        operatorList.addOp(OPS.restore, []);
      }
    }

    // Upstream re-enters `promiseBody` after every asynchronous operation.
    void resume() {
      _ensureNotTerminated(task);
      timeSlotManager.reset();
    }

    try {
      resume();

      final operation = EvaluatorOperation();
      while (true) {
        if (timeSlotManager.check()) {
          await Future<void>.delayed(Duration.zero);
          resume();
        }
        // The arguments parsed by read() are used beyond this loop, so we
        // cannot reuse the same array on each iteration.
        operation.args = <dynamic>[];
        if (!preprocessor.read(operation)) {
          break;
        }
        List<dynamic>? args = operation.args;
        var fn = operation.fn;

        switch (fn) {
          case OPS.paintXObject:
            // eagerly compile XForm objects
            final isValidName = args.isNotEmpty && args[0] is Name;
            final name = isValidName ? (args[0] as Name).name : '';

            if (isValidName) {
              final localImage = localImageCache.getByName(name);
              if (localImage is ImageCacheEntry) {
                _addCachedImageOps(operatorList, localImage);
                continue;
              }
            }

            try {
              if (!isValidName) {
                throw FormatError('XObject must be referred to by name.');
              }

              var xobj = xobjs.getRaw(name);
              var handled = false;
              if (xobj is Ref) {
                final cachedImage = localImageCache.getByRef(xobj) ??
                    _regionalImageCache.getByRef(xobj) ??
                    globalImageCache.getData(xobj, pageIndex);
                if (cachedImage is ImageCacheEntry) {
                  _addCachedImageOps(operatorList, cachedImage);
                  handled = true;
                } else {
                  xobj = xref.fetch(xobj);
                }
              }

              if (!handled) {
                if (xobj is! BaseStream || xobj.dict == null) {
                  throw FormatError('XObject should be a stream');
                }

                final type = xobj.dict!.get('Subtype');
                if (type is! Name) {
                  throw FormatError('XObject should have a Name subtype');
                }

                if (type.name == 'Form') {
                  stateManager.save();
                  await buildFormXObject(
                    res,
                    xobj,
                    null,
                    operatorList,
                    task,
                    stateManager.state.clone(newPath: true),
                    localColorSpaceCache,
                    seenRefs,
                  );
                  stateManager.restore();
                } else if (type.name == 'Image') {
                  await buildPaintImageXObject(
                    resources: res,
                    image: xobj,
                    operatorList: operatorList,
                    cacheKey: name,
                    localImageCache: localImageCache,
                    localColorSpaceCache: localColorSpaceCache,
                  );
                } else if (type.name == 'PS') {
                  // PostScript XObjects are unused when viewing documents.
                  // See section 4.7.1 of Adobe's PDF reference.
                  info('Ignored XObject subtype PS');
                } else {
                  throw FormatError('Unhandled XObject subtype ${type.name}');
                }
              }
            } catch (reason) {
              if (reason is AbortException) {
                // Ignored, as upstream.
              } else if (_ignoreErrors && reason is! MissingDataException) {
                warn('getOperatorList - ignoring XObject: "$reason".');
              } else {
                rethrow;
              }
            }
            resume();
            continue;
          case OPS.setFont:
            final fontSize = args.length > 1 ? args[1] : null;
            // eagerly collect all fonts
            final loadedName = await handleSetFont(
              res,
              args,
              null,
              operatorList,
              task,
              stateManager.state,
              fallbackFontDict,
            );
            operatorList.addDependency(loadedName);
            operatorList.addOp(OPS.setFont, [loadedName, fontSize]);
            resume();
            continue;
          case OPS.endInlineImage:
            if (args.isEmpty || args[0] is! BaseStream) {
              continue;
            }
            final inlineImage = args[0] as BaseStream;
            final cacheKey = inlineImageCacheKeys[inlineImage];
            if (cacheKey != null) {
              final localImage = localImageCache.getByName(cacheKey);
              if (localImage is ImageCacheEntry) {
                _addCachedImageOps(operatorList, localImage);
                continue;
              }
            }
            final newCacheKey = cacheKey ??
                (inlineImageCacheKeys[inlineImage] =
                    'inline_${inlineImageCacheKeys.length}');
            await buildPaintImageXObject(
              resources: res,
              image: inlineImage,
              isInline: true,
              operatorList: operatorList,
              cacheKey: newCacheKey,
              localImageCache: localImageCache,
              localColorSpaceCache: localColorSpaceCache,
            );
            resume();
            continue;
          case OPS.showText:
            if (stateManager.state.font == null) {
              ensureStateFont(stateManager.state);
              continue;
            }
            args[0] = handleText(_textOperand(args[0]), stateManager.state);
            break;
          case OPS.showSpacedText:
            if (stateManager.state.font == null) {
              ensureStateFont(stateManager.state);
              continue;
            }
            final combinedGlyphs = <dynamic>[];
            final state = stateManager.state;
            final items = args.isNotEmpty && args[0] is List
                ? args[0] as List
                : const <dynamic>[];
            for (final arrItem in items) {
              if (arrItem is String) {
                combinedGlyphs.addAll(handleText(arrItem, state));
              } else if (arrItem is num) {
                combinedGlyphs.add(arrItem);
              }
            }
            args = [combinedGlyphs];
            fn = OPS.showText;
            break;
          case OPS.nextLineShowText:
            if (stateManager.state.font == null) {
              ensureStateFont(stateManager.state);
              continue;
            }
            operatorList.addOp(OPS.nextLine);
            args[0] = handleText(_textOperand(args[0]), stateManager.state);
            fn = OPS.showText;
            break;
          case OPS.nextLineSetSpacingShowText:
            if (stateManager.state.font == null) {
              ensureStateFont(stateManager.state);
              continue;
            }
            operatorList.addOp(OPS.nextLine);
            operatorList.addOp(OPS.setWordSpacing, [args.removeAt(0)]);
            operatorList.addOp(OPS.setCharSpacing, [args.removeAt(0)]);
            args[0] = handleText(_textOperand(args[0]), stateManager.state);
            fn = OPS.showText;
            break;
          case OPS.setTextRenderingMode:
            final mode = args.isNotEmpty ? args[0] : null;
            stateManager.state.textRenderingMode =
                mode is num ? mode.toInt() : TextRenderingMode.fill;
            break;

          case OPS.setFillColorSpace:
            stateManager.state.fillColorSpace = _parseColorSpace(
                  args.isNotEmpty ? args[0] : null,
                  res,
                  localColorSpaceCache,
                ) ??
                ColorSpaceUtils.gray;
            continue;
          case OPS.setStrokeColorSpace:
            stateManager.state.strokeColorSpace = _parseColorSpace(
                  args.isNotEmpty ? args[0] : null,
                  res,
                  localColorSpaceCache,
                ) ??
                ColorSpaceUtils.gray;
            continue;
          case OPS.setFillColor:
            final cs = stateManager.state.fillColorSpace;
            args = [cs.getRgbHex(_colorComponents(args), 0)];
            fn = OPS.setFillRGBColor;
            break;
          case OPS.setStrokeColor:
            final cs = stateManager.state.strokeColorSpace;
            args = [cs.getRgbHex(_colorComponents(args), 0)];
            fn = OPS.setStrokeRGBColor;
            break;
          case OPS.setFillGray:
            stateManager.state.fillColorSpace = ColorSpaceUtils.gray;
            args = [ColorSpaceUtils.gray.getRgbHex(_colorComponents(args), 0)];
            fn = OPS.setFillRGBColor;
            break;
          case OPS.setStrokeGray:
            stateManager.state.strokeColorSpace = ColorSpaceUtils.gray;
            args = [ColorSpaceUtils.gray.getRgbHex(_colorComponents(args), 0)];
            fn = OPS.setStrokeRGBColor;
            break;
          case OPS.setFillCMYKColor:
            stateManager.state.fillColorSpace = ColorSpaceUtils.cmyk;
            args = [ColorSpaceUtils.cmyk.getRgbHex(_colorComponents(args), 0)];
            fn = OPS.setFillRGBColor;
            break;
          case OPS.setStrokeCMYKColor:
            stateManager.state.strokeColorSpace = ColorSpaceUtils.cmyk;
            args = [ColorSpaceUtils.cmyk.getRgbHex(_colorComponents(args), 0)];
            fn = OPS.setStrokeRGBColor;
            break;
          case OPS.setFillRGBColor:
            stateManager.state.fillColorSpace = ColorSpaceUtils.rgb;
            args = [ColorSpaceUtils.rgb.getRgbHex(_colorComponents(args), 0)];
            break;
          case OPS.setStrokeRGBColor:
            stateManager.state.strokeColorSpace = ColorSpaceUtils.rgb;
            args = [ColorSpaceUtils.rgb.getRgbHex(_colorComponents(args), 0)];
            break;
          case OPS.setFillColorN:
            final cs = stateManager.state.patternFillColorSpace;
            if (cs == null) {
              if (isNumberArray(args, null)) {
                args = [
                  ColorSpaceUtils.gray.getRgbHex(_colorComponents(args), 0),
                ];
                fn = OPS.setFillRGBColor;
                break;
              }
              args = [];
              fn = OPS.setFillTransparent;
              break;
            }
            if (cs.name == 'Pattern') {
              await handleColorN(
                operatorList,
                OPS.setFillColorN,
                args,
                cs,
                patterns,
                res,
                task,
                localColorSpaceCache,
                localTilingPatternCache,
                localShadingPatternCache,
              );
              resume();
              continue;
            }
            args = [cs.getRgbHex(_colorComponents(args), 0)];
            fn = OPS.setFillRGBColor;
            break;
          case OPS.setStrokeColorN:
            final cs = stateManager.state.patternStrokeColorSpace;
            if (cs == null) {
              if (isNumberArray(args, null)) {
                args = [
                  ColorSpaceUtils.gray.getRgbHex(_colorComponents(args), 0),
                ];
                fn = OPS.setStrokeRGBColor;
                break;
              }
              args = [];
              fn = OPS.setStrokeTransparent;
              break;
            }
            if (cs.name == 'Pattern') {
              await handleColorN(
                operatorList,
                OPS.setStrokeColorN,
                args,
                cs,
                patterns,
                res,
                task,
                localColorSpaceCache,
                localTilingPatternCache,
                localShadingPatternCache,
              );
              resume();
              continue;
            }
            args = [cs.getRgbHex(_colorComponents(args), 0)];
            fn = OPS.setStrokeRGBColor;
            break;

          case OPS.shadingFill:
            dynamic shading;
            try {
              final shadingRes = res.get('Shading');
              if (shadingRes is! Dict) {
                throw FormatError('No shading resource found');
              }

              final shadingName =
                  args.isNotEmpty && args[0] is Name ? args[0] as Name : null;
              shading =
                  shadingName == null ? null : shadingRes.get(shadingName.name);
              if (shading == null) {
                throw FormatError('No shading object found');
              }
            } catch (reason) {
              if (reason is AbortException) {
                continue;
              }
              if (_ignoreErrors && reason is! MissingDataException) {
                warn('getOperatorList - ignoring Shading: "$reason".');
                continue;
              }
              rethrow;
            }
            final patternId = parseShading(
              shading: shading,
              resources: res,
              localColorSpaceCache: localColorSpaceCache,
              localShadingPatternCache: localShadingPatternCache,
            );
            if (patternId == null) {
              continue;
            }
            args = [patternId];
            fn = OPS.shadingFill;
            break;
          case OPS.setGState:
            final isValidName = args.isNotEmpty && args[0] is Name;
            final name = isValidName ? (args[0] as Name).name : '';

            if (isValidName) {
              final localGStateObj = localGStateCache.getByName(name);
              if (localGStateObj is List) {
                if (localGStateObj.isNotEmpty) {
                  operatorList.addOp(OPS.setGState, [localGStateObj]);
                }
                continue;
              }
            }

            try {
              if (!isValidName) {
                throw FormatError('GState must be referred to by name.');
              }

              final extGState = res.get('ExtGState');
              if (extGState is! Dict) {
                throw FormatError('ExtGState should be a dictionary.');
              }

              final gState = extGState.get(name);
              // TODO: Attempt to lookup cached GStates by reference as well,
              //       if and only if there are PDF documents where doing so
              //       would significantly improve performance.
              if (gState is! Dict) {
                throw FormatError('GState should be a dictionary.');
              }

              await setGState(
                resources: res,
                gState: gState,
                operatorList: operatorList,
                cacheKey: name,
                task: task,
                stateManager: stateManager,
                localGStateCache: localGStateCache,
                localColorSpaceCache: localColorSpaceCache,
                seenRefs: seenRefs,
              );
            } catch (reason) {
              if (reason is AbortException) {
                // Ignored, as upstream.
              } else if (_ignoreErrors && reason is! MissingDataException) {
                warn('getOperatorList - ignoring ExtGState: "$reason".');
              } else {
                rethrow;
              }
            }
            resume();
            continue;
          case OPS.setLineWidth:
            // The thickness should be a non-negative number, as per spec.
            // When the value is negative, Acrobat and Poppler take the absolute
            // value while PDFium takes the max of 0 and the value.
            final thickness = args.isNotEmpty ? args[0] : null;
            if (thickness is! num) {
              warn('Invalid setLineWidth: $thickness');
              continue;
            }
            args[0] = thickness.abs();
            break;
          case OPS.setDash:
            final dashPhase = args.length > 1 ? args[1] : null;
            if (dashPhase is! num) {
              warn('Invalid setDash: $dashPhase');
              continue;
            }
            final dashArray = args[0];
            if (dashArray is! List) {
              warn('Invalid setDash: $dashArray');
              continue;
            }
            if (dashArray.any((x) => x is! num)) {
              args[0] = dashArray.whereType<num>().toList();
            }
            break;
          case OPS.moveTo:
          case OPS.lineTo:
          case OPS.curveTo:
          case OPS.curveTo2:
          case OPS.curveTo3:
          case OPS.closePath:
          case OPS.rectangle:
            buildPath(fn, args, stateManager.state);
            continue;
          case OPS.stroke:
          case OPS.closeStroke:
          case OPS.fill:
          case OPS.eoFill:
          case OPS.fillStroke:
          case OPS.eoFillStroke:
          case OPS.closeFillStroke:
          case OPS.closeEOFillStroke:
          case OPS.endPath:
            final state = stateManager.state;
            final pathBuffer = state.pathBuffer;
            final pathMinMax = state.pathMinMax;
            if (fn == OPS.closeStroke ||
                fn == OPS.closeFillStroke ||
                fn == OPS.closeEOFillStroke) {
              pathBuffer.add(DrawOPS.closePath.toDouble());
            }
            if (pathBuffer.isEmpty) {
              operatorList.addOp(OPS.constructPath, [
                fn,
                [null],
                null,
              ]);
            } else {
              operatorList.addOp(OPS.constructPath, [
                fn,
                [Float32List.fromList(pathBuffer)],
                Float32List.fromList(pathMinMax),
              ]);
              pathBuffer.clear();
              pathMinMax.setAll(0, f32BboxInit);
            }
            continue;
          case OPS.setTextMatrix:
            operatorList.addOp(fn, [Float32List.fromList(_toDoubles(args))]);
            continue;
          case OPS.markPoint:
          case OPS.markPointProps:
          case OPS.beginCompat:
          case OPS.endCompat:
            // Ignore operators where the corresponding handlers are known to
            // be no-op in CanvasGraphics (display/canvas.js). This prevents
            // serialization errors and is also a bit more efficient.
            // We could also try to serialize all objects in a general way,
            // e.g. as done in https://github.com/mozilla/pdf.js/pull/6266,
            // but doing so is meaningless without knowing the semantics.
            continue;
          case OPS.beginMarkedContentProps:
            if (args.isEmpty || args[0] is! Name) {
              warn(
                'Expected name for beginMarkedContentProps '
                'arg0=${args.isEmpty ? null : args[0]}',
              );
              operatorList.addOp(OPS.beginMarkedContentProps, ['OC', null]);
              continue;
            }
            if ((args[0] as Name).name == 'OC') {
              try {
                final data = await parseMarkedContentProps(
                  args.length > 1 ? args[1] : null,
                  res,
                );
                operatorList.addOp(OPS.beginMarkedContentProps, ['OC', data]);
              } catch (reason) {
                if (reason is AbortException) {
                  // Ignored, as upstream.
                } else if (_ignoreErrors && reason is! MissingDataException) {
                  warn(
                    'getOperatorList - ignoring beginMarkedContentProps: '
                    '"$reason".',
                  );
                  operatorList.addOp(
                    OPS.beginMarkedContentProps,
                    ['OC', null],
                  );
                } else {
                  rethrow;
                }
              }
              resume();
              continue;
            }
            // Other marked content types aren't supported yet.
            final props = args.length > 1 ? args[1] : null;
            args = [
              (args[0] as Name).name,
              props is Dict ? props.get('MCID') : null,
            ];

            break;
          case OPS.beginMarkedContent:
          case OPS.endMarkedContent:
          default:
            // Note: Ignore the operator if it has `Dict` arguments, since
            // those are non-serializable, otherwise postMessage will throw
            // "An object could not be cloned.".
            if (args.any((arg) => arg is Dict)) {
              warn('getOperatorList - ignoring operator: $fn');
              continue;
            }
        }
        operatorList.addOp(fn, args);
      }
      // Some PDFs don't close all restores inside object/form.
      // Closing those for them.
      closePendingRestoreOPS();
    } catch (reason) {
      if (reason is AbortException) {
        return;
      }
      if (_ignoreErrors && reason is! MissingDataException) {
        warn(
          'getOperatorList - ignoring errors during "${_taskName(task)}" '
          'task: "$reason".',
        );

        closePendingRestoreOPS();
        return;
      }
      rethrow;
    }
  }

  static String _textOperand(dynamic value) => value is String ? value : '';

  Future<Map<String, dynamic>> getTextContent({
    required BaseStream stream,
    dynamic task,
    Dict? resources,
    StateManager<TextState>? stateManager,
    bool includeMarkedContent = false,
    dynamic sink,
    Set<String>? seenStyles,
    List<num>? viewBox,
    String? lang,
    MarkedContentData? markedContentData,
    bool disableNormalization = false,
    bool keepWhiteSpace = false,
    RefSet? prevRefs,
    Intersector? intersector,
  }) async {
    if (stream.isAsync) {
      final bytes = await stream.asyncGetBytes();
      stream = Stream(bytes, 0, bytes.length, stream.dict);
    }

    final objId = stream.dict?.objId;
    final seenRefs = RefSet(prevRefs);

    if (objId != null) {
      if (prevRefs != null && prevRefs.has(objId)) {
        throw FormatError(
          'getTextContent - ignoring circular reference: $objId',
        );
      }
      seenRefs.put(objId);
    }

    final builder = _TextContentBuilder(
      evaluator: this,
      stream: stream,
      task: task,
      // Ensure that `resources`/`stateManager` is correctly initialized,
      // even if the provided parameter is e.g. `null`.
      resources: resources ?? Dict.empty,
      stateManager: stateManager ?? StateManager<TextState>(TextState()),
      includeMarkedContent: includeMarkedContent,
      sink: sink,
      seenStyles: seenStyles ?? <String>{},
      viewBox: viewBox ??
          const <num>[
            double.negativeInfinity,
            double.negativeInfinity,
            double.infinity,
            double.infinity,
          ],
      lang: lang,
      markedContentData: includeMarkedContent
          ? (markedContentData ?? MarkedContentData())
          : markedContentData,
      disableNormalization: disableNormalization,
      keepWhiteSpace: keepWhiteSpace,
      seenRefs: seenRefs,
      intersector: intersector,
    );
    return builder.run();
  }

  static final Expando<CompiledFont> _fontRenderers =
      Expando<CompiledFont>('fontRenderer');

  static CompiledFont _fontRenderer(Font font) =>
      _fontRenderers[font] ??= FontRendererFactory.create(font, true);

  static void buildFontPaths(
    Font font,
    Iterable<Glyph> glyphs,
    dynamic handler,
    Map<String, dynamic> evaluatorOptions,
  ) {
    void buildPath(String fontChar) {
      final glyphName = '${font.loadedName}_path_$fontChar';
      try {
        final renderer = _fontRenderer(font);
        if (renderer.hasBuiltPath(fontChar)) {
          return;
        }
        final buffer = compileFontPathInfo(renderer.getPathJs(fontChar));
        handler?.send('commonobj', [glyphName, 'FontPath', buffer]);
      } catch (reason) {
        if (evaluatorOptions['ignoreErrors'] == true) {
          warn('buildFontPaths - ignoring $glyphName glyph: "$reason".');
          return;
        }
        rethrow;
      }
    }

    for (final glyph in glyphs) {
      buildPath(glyph.fontChar);

      // If the glyph has an accent we need to build a path for its
      // fontChar too, otherwise CanvasGraphics_paintChar will fail.
      final accent = glyph.accent;
      final accentChar = accent is Map ? accent['fontChar'] : null;
      if (accentChar is String && accentChar.isNotEmpty) {
        buildPath(accentChar);
      }
    }
  }

  static Dict? _fallbackFontDict;

  static Dict get fallbackFontDict {
    if (_fallbackFontDict != null) {
      return _fallbackFontDict!;
    }
    final dict = Dict();
    dict.set('BaseFont', Name.get('Helvetica'));
    dict.set('Type', Name.get('FallbackType'));
    dict.set('Subtype', Name.get('FallbackType'));
    dict.set('Encoding', Name.get('WinAnsiEncoding'));

    return _fallbackFontDict = dict;
  }
}

class TranslatedFont {
  TranslatedFont({
    required this.loadedName,
    required this.font,
    required this.dict,
  }) : type3Dependencies = font is Font && font.isType3Font ? <String>{} : null;

  final String loadedName;

  /// A `Font`, or an `ErrorFont` when the font could not be loaded.
  final Object font;
  final Dict? dict;
  final Set<String>? type3Dependencies;

  bool _sent = false;

  Future<void>? _type3Loaded;

  List<double>? _bbox;

  // `Font.isCharBBox` upstream; kept here since `Font` does not declare it.
  static final Expando<bool> _isCharBBox = Expando<bool>('isCharBBox');

  static bool isCharBBox(Object font) => _isCharBBox[font] ?? false;

  Font? get pdfFont => font is Font ? font as Font : null;

  void send(dynamic handler) {
    if (_sent) {
      return;
    }
    _sent = true;

    final font = this.font;
    final fontData =
        font is Font ? font.exportData() : (font as ErrorFont).exportData();
    handler?.send('commonobj', [loadedName, 'Font', fontData]);
    // future path: switch to a SharedArrayBuffer
    // const sab = new SharedArrayBuffer(data.byteLength);
    // const view = new Uint8Array(sab);
    // view.set(new Uint8Array(data));
    // handler.send("commonobj", [this.loadedName, "Font", sab]);
  }

  void fallback(dynamic handler, Map<String, dynamic> evaluatorOptions) {
    final font = pdfFont;
    if (font == null || font.data == null) {
      return;
    }
    // When font loading failed, fall back to the built-in font renderer.
    font.disableFontFace = true;
    // An arbitrary number of text rendering operators could have been
    // encountered between the point in time when the 'Font' message was sent
    // to the main-thread, and the point in time when the 'FontFallback'
    // message was received on the worker-thread.
    // To ensure that all 'FontPath's are available on the main-thread, when
    // font loading failed, attempt to resend *all* previously parsed glyphs.
    PartialEvaluator.buildFontPaths(
      font,
      /* glyphs = */ font.glyphCacheValues,
      handler,
      evaluatorOptions,
    );
  }

  Future<void> loadType3Data(
    PartialEvaluator evaluator,
    Dict resources,
    dynamic task,
  ) {
    return _type3Loaded ??= _loadType3Data(evaluator, resources, task);
  }

  Future<void> _loadType3Data(
    PartialEvaluator evaluator,
    Dict resources,
    dynamic task,
  ) async {
    final font = pdfFont!;
    final type3Dependencies = this.type3Dependencies!;
    assert(font.isType3Font, 'Must be a Type3 font.');

    // When parsing Type3 glyphs, always ignore them if there are errors.
    // Compared to the parsing of e.g. an entire page, it doesn't really
    // make sense to only be able to render a Type3 glyph partially.
    final type3Evaluator = evaluator.clone({'ignoreErrors': false});
    // Prevent circular references in Type3 fonts.
    final type3FontRefs = RefSet(evaluator.type3FontRefs);
    final dictObjId = dict?.objId;
    if (dictObjId != null && !type3FontRefs.has(dictObjId)) {
      type3FontRefs.put(dictObjId);
    }
    type3Evaluator.type3FontRefs = type3FontRefs;

    final charProcsValue = dict?.get('CharProcs');
    final charProcs = charProcsValue is Dict ? charProcsValue : Dict.empty;
    final fontResourcesValue = dict?.get('Resources');
    final fontResources =
        fontResourcesValue is Dict ? fontResourcesValue : resources;
    final charProcOperatorList = <String, Map<String, dynamic>>{};

    final bbox = _toDoubles(font.bbox is List ? font.bbox as List : const []);
    final x0 = bbox.isNotEmpty ? bbox[0] : 0.0,
        y0 = bbox.length > 1 ? bbox[1] : 0.0,
        x1 = bbox.length > 2 ? bbox[2] : 0.0,
        y1 = bbox.length > 3 ? bbox[3] : 0.0;
    final width = x1 - x0, height = y1 - y0;
    final fontBBoxSize = math.sqrt(width * width + height * height);

    for (final key in charProcs.getKeys()) {
      try {
        final glyphStream = charProcs.get(key);
        if (glyphStream is! BaseStream) {
          throw FormatError('Type3 glyph "$key" is not a stream.');
        }
        final operatorList = OperatorList();
        await type3Evaluator.getOperatorList(
          stream: glyphStream,
          task: task,
          resources: fontResources,
          operatorList: operatorList,
        );
        // According to the PDF specification, section "9.6.5 Type 3 Fonts"
        // and "Table 113":
        //  "A glyph description that begins with the d1 operator should
        //   not execute any operators that set the colour (or other
        //   colour-related parameters) in the graphics state;
        //   any use of such operators shall be ignored."
        if (operatorList.fnArray.isNotEmpty) {
          switch (operatorList.fnArray[0]) {
            case OPS.setCharWidthAndBounds:
              _removeType3ColorOperators(operatorList, fontBBoxSize);
              break;
            case OPS.setCharWidth:
              if (fontBBoxSize == 0 || fontBBoxSize.isNaN) {
                _guessType3FontBBox(operatorList);
              }
              break;
          }
        }
        charProcOperatorList[key] = operatorList.getIR();

        type3Dependencies.addAll(operatorList.dependencies);
      } catch (reason) {
        if (reason is MissingDataException) {
          rethrow;
        }
        warn('Type3 font resource "$key" is not available.');
        final dummyOperatorList = OperatorList();
        charProcOperatorList[key] = dummyOperatorList.getIR();
      }
    }
    font.charProcOperatorList = charProcOperatorList;
    final newBBox = _bbox;
    if (newBBox != null) {
      _isCharBBox[font] = true;
      font.bbox = newBBox;
    }
  }

  void _removeType3ColorOperators(
    OperatorList operatorList, [
    double fontBBoxSize = double.nan,
  ]) {
    assert(
      operatorList.fnArray[0] == OPS.setCharWidthAndBounds,
      'Type3 glyph shall start with the d1 operator.',
    );
    final d1Args = operatorList.argsArray[0] as List;
    final charBBox = Util.normalizeRect(_toDoubles(d1Args.sublist(2)));
    final width = charBBox[2] - charBBox[0], height = charBBox[3] - charBBox[1];
    final charBBoxSize = math.sqrt(width * width + height * height);

    if (width == 0 || height == 0) {
      // Skip the d1 operator when its bounds are bogus (fixes issue14953.pdf).
      operatorList.fnArray.removeAt(0);
      operatorList.argsArray.removeAt(0);
    } else if (fontBBoxSize == 0 ||
        (charBBoxSize / fontBBoxSize).round() >= 10) {
      // Override the fontBBox when it's undefined/empty, or when it's at least
      // (approximately) one order of magnitude smaller than the charBBox
      // (fixes issue14999_reduced.pdf).
      final bbox = _bbox ??= List<double>.from(bboxInit);
      Util.rectBoundingBox(
          charBBox[0], charBBox[1], charBBox[2], charBBox[3], bbox);
    }

    var i = 0, ii = operatorList.length;
    while (i < ii) {
      switch (operatorList.fnArray[i]) {
        case OPS.setCharWidthAndBounds:
          break; // Handled above.
        case OPS.setStrokeColorSpace:
        case OPS.setFillColorSpace:
        case OPS.setStrokeColor:
        case OPS.setStrokeColorN:
        case OPS.setFillColor:
        case OPS.setFillColorN:
        case OPS.setStrokeGray:
        case OPS.setFillGray:
        case OPS.setStrokeRGBColor:
        case OPS.setFillRGBColor:
        case OPS.setStrokeCMYKColor:
        case OPS.setFillCMYKColor:
        case OPS.shadingFill:
        case OPS.setRenderingIntent:
          operatorList.fnArray.removeAt(i);
          operatorList.argsArray.removeAt(i);
          ii--;
          continue;

        case OPS.setGState:
          final gStateObj = (operatorList.argsArray[i] as List)[0] as List;
          var j = 0, jj = gStateObj.length;
          while (j < jj) {
            final gStateKey = (gStateObj[j] as List)[0];
            switch (gStateKey) {
              case 'TR':
              case 'TR2':
              case 'HT':
              case 'BG':
              case 'BG2':
              case 'UCR':
              case 'UCR2':
                gStateObj.removeAt(j);
                jj--;
                continue;
            }
            j++;
          }
          break;
      }
      i++;
    }
  }

  void _guessType3FontBBox(OperatorList operatorList) {
    assert(
      operatorList.fnArray[0] == OPS.setCharWidth,
      'Type3 glyph shall start with the d0 operator.',
    );

    var i = 1;
    final ii = operatorList.length;
    while (i < ii) {
      switch (operatorList.fnArray[i]) {
        case OPS.constructPath:
          final minMax = (operatorList.argsArray[i] as List)[2];
          if (minMax is List) {
            // Override the fontBBox when it's undefined/empty (fixes
            // 19624.pdf).
            final bbox = _bbox ??= List<double>.from(bboxInit);
            final m = _toDoubles(minMax);
            Util.rectBoundingBox(m[0], m[1], m[2], m[3], bbox);
          }
          break;
      }
      i++;
    }
  }
}
