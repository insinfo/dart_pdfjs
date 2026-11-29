// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/stamp.js`.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../shared/util.dart';
import '../display_utils.dart'
    show OutputScale, PixelsPerInch, supportedImageMimeTypes;
import 'alt_text.dart';
import 'annotation_editor_layer.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'toolbar.dart';
import 'tools.dart';

/// The pixels of an image (upstream `{ width, height, data }`).
class StampImageData {
  final int width;
  final int height;
  final Uint8ClampedList data;

  const StampImageData({
    required this.width,
    required this.height,
    required this.data,
  });
}

/// The result of [StampEditor.copyCanvas].
class StampCanvasCopy {
  final web.HTMLCanvasElement? canvas;
  final int width;
  final int height;
  final StampImageData? imageData;

  const StampCanvasCopy({
    required this.canvas,
    required this.width,
    required this.height,
    required this.imageData,
  });
}

/// An entry of the `stamps` map of the serialization context (upstream
/// `context.stamps`): the first serialized stamp using a given bitmap.
class StampSerializationEntry {
  double? area;
  final Map<String, Object?> serialized;

  StampSerializationEntry(this.area, this.serialized);
}

/// Basic text editor in order to create a FreeTex annotation.
class StampEditor extends AnnotationEditor {
  /// An `ImageBitmap`, or an `HTMLImageElement` for SVG images.
  JSObject? _bitmap;

  String? _bitmapId;

  Future<void>? _bitmapPromise;

  String? _bitmapUrl;

  web.File? _bitmapFile;

  String _bitmapFileName = '';

  web.HTMLCanvasElement? _canvas;

  bool _missingCanvas = false;

  Timer? _resizeTimeoutId;

  bool _isSvg = false;

  bool _hasBeenAddedInUndoStack = false;

  /// [params] may contain `bitmapUrl` (String) and `bitmapFile`
  /// (`web.File`) in `params.extra`.
  StampEditor(AnnotationEditorParameters params)
      : _bitmapUrl = params.extra['bitmapUrl'] as String?,
        _bitmapFile = params.extra['bitmapFile'] as web.File?,
        super(params.copyWith(name: 'stampEditor'));

  @override
  String get editorType => StampEditorClass.instance.type;

  @override
  int get mode => StampEditorClass.instance.editorType;

  @override
  String? get defaultL10nId => 'pdfjs-editor-stamp-editor';

  /// The id of the bitmap in the image manager.
  String? get bitmapId => _bitmapId;

  /// The bitmap (an `ImageBitmap` or an `HTMLImageElement` for SVG images).
  JSObject? get bitmap => _bitmap;

  /// The canvas displaying the bitmap.
  web.HTMLCanvasElement? get canvas => _canvas;

  /// Completes when the bitmap has been loaded (upstream `#bitmapPromise`).
  Future<void>? get bitmapPromise => _bitmapPromise;

  @override
  void altTextFinish() {
    if (uiManager.useNewAltTextFlow) {
      div!.hidden = false.toJS;
    }
    super.altTextFinish();
  }

  @override
  Map<String, Object?>? get telemetryFinalData => {
        'type': 'stamp',
        'hasAltText': altTextData?.altText?.isNotEmpty ?? false,
      };

  void _getBitmapFetched(EditorImageData? data, [bool fromId = false]) {
    if (data == null) {
      remove();
      return;
    }
    _bitmap = data.bitmap;
    if (!fromId) {
      _bitmapId = data.id;
      _isSvg = data.isSvg;
    }
    final file = data.file;
    if (file != null) {
      _bitmapFileName = file.name;
    }
    _createCanvas();
  }

  void _getBitmapDone() {
    _bitmapPromise = null;
    uiManager.enableWaiting(false);
    if (_canvas == null) {
      return;
    }
    if (uiManager.useNewAltTextWhenAddingImage &&
        uiManager.useNewAltTextFlow &&
        _bitmap != null) {
      unawaited(
        addEditToolbar().then((_) {
          editToolbar?.hide();
          uiManager.editAltText(this, /* firstTime = */ true);
        }),
      );
      return;
    }

    if (!uiManager.useNewAltTextWhenAddingImage &&
        uiManager.useNewAltTextFlow &&
        _bitmap != null) {
      reportTelemetry({
        'action': 'pdfjs.image.image_added',
        'data': {'alt_text_modal': false, 'alt_text_type': 'empty'},
      });
      // The alt-text dialog isn't opened but we still want to guess the alt
      // text.
      unawaited(mlGuessAltText().then((_) {}, onError: (Object _) {}));
    }

    div?.focus();
  }

  /// Guess the alt text of the image thanks to the ML manager.
  Future<String?> mlGuessAltText([
    StampImageData? imageData,
    bool updateAltTextData = true,
  ]) async {
    if (hasAltTextData()) {
      return null;
    }

    final mlManager = uiManager.mlManager;
    if (mlManager == null) {
      throw StateError('No ML.');
    }
    if (!(await mlManager.isEnabledFor('altText'))) {
      throw StateError("ML isn't enabled for alt text.");
    }
    final image = imageData ??
        copyCanvas(null, null, /* createImageData = */ true).imageData!;
    final response = await mlManager.guess({
      'name': 'altText',
      'request': {
        'data': image.data,
        'width': image.width,
        'height': image.height,
        'channels': image.data.length / (image.width * image.height),
      },
    });
    if (response == null) {
      throw StateError('No response from the AI service.');
    }
    if (response['error'] != null && response['error'] != false) {
      throw StateError('Error from the AI service.');
    }
    if (response['cancel'] == true) {
      return null;
    }
    final output = response['output'];
    if (output is! String || output.isEmpty) {
      throw StateError('No valid response from the AI service.');
    }
    final altText = output;
    await setGuessedAltText(altText);
    if (updateAltTextData && !hasAltTextData()) {
      // Upstream assigns `{ alt: altText, decorative: false }`, but the
      // `AltText` data setter reads `altText` (not `alt`), so only the
      // decorative flag is set.
      altTextData = const AltTextData(decorative: false);
    }
    return altText;
  }

  void _getBitmap() {
    final imageManager = uiManager.imageManager;
    final bitmapId = _bitmapId;
    if (bitmapId != null) {
      uiManager.enableWaiting(true);
      unawaited(
        imageManager
            .getFromId(bitmapId)
            .then((data) => _getBitmapFetched(data, /* fromId = */ true))
            .whenComplete(_getBitmapDone),
      );
      return;
    }

    final bitmapUrl = _bitmapUrl;
    if (bitmapUrl != null) {
      final url = bitmapUrl;
      _bitmapUrl = null;
      uiManager.enableWaiting(true);
      _bitmapPromise = imageManager
          .getFromUrl(url)
          .then((data) => _getBitmapFetched(data))
          .whenComplete(_getBitmapDone);
      return;
    }

    final bitmapFile = _bitmapFile;
    if (bitmapFile != null) {
      final file = bitmapFile;
      _bitmapFile = null;
      uiManager.enableWaiting(true);
      _bitmapPromise = imageManager
          .getFromFile(file)
          .then((data) => _getBitmapFetched(data))
          .whenComplete(_getBitmapDone);
      return;
    }

    final input = web.document.createElement('input') as web.HTMLInputElement;
    input.type = 'file';
    input.accept = supportedImageMimeTypes.join(',');
    final signal = uiManager.signal;
    final completer = Completer<void>();
    addDomListener(
      input,
      'change',
      (_) async {
        final files = input.files;
        if (files == null || files.length == 0) {
          remove();
        } else {
          uiManager.enableWaiting(true);
          final data = await imageManager.getFromFile(files.item(0)!);
          reportTelemetry({
            'action': 'pdfjs.image.image_selected',
            'data': {'alt_text_modal': uiManager.useNewAltTextFlow},
          });
          _getBitmapFetched(data);
        }
        if (!completer.isCompleted) {
          completer.complete();
        }
      },
      signal: signal,
    );
    addDomListener(
      input,
      'cancel',
      (_) {
        remove();
        if (!completer.isCompleted) {
          completer.complete();
        }
      },
      signal: signal,
    );
    _bitmapPromise = completer.future.whenComplete(_getBitmapDone);
    input.click();
  }

  @override
  void remove() {
    final bitmapId = _bitmapId;
    if (bitmapId != null) {
      _bitmap = null;
      uiManager.imageManager.deleteId(bitmapId);
      _canvas?.remove();
      _canvas = null;
      _resizeTimeoutId?.cancel();
      _resizeTimeoutId = null;
    }
    super.remove();
  }

  @override
  void rebuild() {
    final parent = this.parent;
    if (parent == null) {
      // It's possible to have to rebuild an editor which is not on a visible
      // page.
      if (_bitmapId != null) {
        _getBitmap();
      }
      return;
    }
    super.rebuild();
    if (div == null) {
      return;
    }

    if (_bitmapId != null && _canvas == null) {
      _getBitmap();
    }

    if (!isAttachedToDOM) {
      // At some point this editor was removed and we're rebuilting it,
      // hence we must add it to its parent.
      parent.add(this);
    }
  }

  @override
  void onceAdded(bool focus) {
    isDraggable = true;
    if (focus) {
      div?.focus();
    }
  }

  @override
  bool isEmpty() => !(_bitmapPromise != null ||
      _bitmap != null ||
      _bitmapUrl != null ||
      _bitmapFile != null ||
      _bitmapId != null ||
      _missingCanvas);

  @override
  List<EditorToolbarButton>? get toolbarButtons => [
        ('altText', createAltText()),
      ];

  @override
  bool get isResizable => true;

  @override
  web.HTMLDivElement render() {
    final existing = this.div;
    if (existing != null) {
      return existing;
    }

    double baseX = 0, baseY = 0;
    if (isCopy) {
      baseX = x;
      baseY = y;
    }

    final div = super.render();
    div.hidden = true.toJS;

    createAltText();

    if (!_missingCanvas) {
      if (_bitmap != null) {
        _createCanvas();
      } else {
        _getBitmap();
      }
    }

    if (isCopy) {
      moveAfterPaste(baseX, baseY);
    }

    uiManager.addShouldRescale(this);

    return div;
  }

  @override
  void setCanvas(String annotationElementId, web.HTMLCanvasElement canvas) {
    final imageManager = uiManager.imageManager;
    final data = imageManager.getFromCanvas(annotationElementId, canvas);
    canvas.remove();
    final bitmapId = data.id;
    if (imageManager.isValidId(bitmapId)) {
      _bitmapId = bitmapId;
      final bitmap = data.bitmap;
      if (bitmap != null) {
        _bitmap = bitmap;
      }
      _missingCanvas = false;
      _createCanvas();
    }
  }

  @override
  void onResized() {
    // We used a CSS-zoom during the resizing, but now it's resized we can
    // rescale correctly the bitmap to fit the new dimensions.
    onScaleChanging();
  }

  @override
  void onScaleChanging() {
    if (parent == null) {
      return;
    }
    _resizeTimeoutId?.cancel();
    // The user's zooming the page, there is no need to redraw the bitmap at
    // each step, hence we wait a bit before redrawing it.
    const timeToWait = Duration(milliseconds: 200);
    _resizeTimeoutId = Timer(timeToWait, () {
      _resizeTimeoutId = null;
      _drawBitmap();
    });
  }

  void _createCanvas() {
    final div = this.div!;
    var width = _bitmapWidth(_bitmap!).toDouble();
    var height = _bitmapHeight(_bitmap!).toDouble();
    final [pageWidth, pageHeight] = pageDimensions;
    const maxRatio = 0.75;
    if (this.width != 0) {
      width = this.width * pageWidth;
      height = this.height * pageHeight;
    } else if (width > maxRatio * pageWidth || height > maxRatio * pageHeight) {
      // If the image is too big compared to the page dimensions
      // (more than MAX_RATIO) then we scale it down.
      final factor = math.min(
        (maxRatio * pageWidth) / width,
        (maxRatio * pageHeight) / height,
      );
      width *= factor;
      height *= factor;
    }

    uiManager.enableWaiting(false);
    final canvas =
        _canvas = web.document.createElement('canvas') as web.HTMLCanvasElement;
    canvas.setAttribute('role', 'img');
    addContainer(canvas);

    this.width = width / pageWidth;
    this.height = height / pageHeight;
    setDims();

    if (initialOptions['isCentered'] == true) {
      center();
    } else {
      fixAndSetPosition();
    }
    initialOptions.clear();

    if (!uiManager.useNewAltTextWhenAddingImage ||
        !uiManager.useNewAltTextFlow ||
        annotationElementId != null) {
      div.hidden = false.toJS;
    }
    _drawBitmap();
    if (!_hasBeenAddedInUndoStack) {
      parent!.addUndoableEditor(this);
      _hasBeenAddedInUndoStack = true;
    }

    // There are multiple ways to add an image to the page, so here we just
    // count the number of times an image is added to the page whatever the way
    // is.
    reportTelemetry({'action': 'inserted_image'});
    if (_bitmapFileName.isNotEmpty) {
      div.setAttribute('aria-description', _bitmapFileName);
    }
    if (annotationElementId == null) {
      uiManager.a11yAlert('pdfjs-editor-stamp-added-alert');
    }
  }

  /// Copy the bitmap in a canvas (for the preview of the alt-text dialog)
  /// and/or extract its pixels (for the ML alt-text guessing).
  StampCanvasCopy copyCanvas(
    int? maxDataDimension,
    int? maxPreviewDimension, [
    bool createImageData = false,
  ]) {
    // TODO: get this value from Firefox
    //   (https://bugzilla.mozilla.org/show_bug.cgi?id=1908184)
    // It's the maximum dimension that the AI can handle.
    final maxData = (maxDataDimension == null || maxDataDimension == 0)
        ? 224
        : maxDataDimension;

    final bitmapWidth = _bitmapWidth(_bitmap!);
    final bitmapHeight = _bitmapHeight(_bitmap!);
    final outputScale = _outputScale();

    var bitmap = _bitmap!;
    var width = bitmapWidth, height = bitmapHeight;
    web.HTMLCanvasElement? canvas;

    if (maxPreviewDimension != null && maxPreviewDimension != 0) {
      if (bitmapWidth > maxPreviewDimension ||
          bitmapHeight > maxPreviewDimension) {
        final ratio = math.min(
          maxPreviewDimension / bitmapWidth,
          maxPreviewDimension / bitmapHeight,
        );
        width = (bitmapWidth * ratio).floor();
        height = (bitmapHeight * ratio).floor();
      }

      canvas = web.document.createElement('canvas') as web.HTMLCanvasElement;
      final scaledWidth = canvas.width = (width * outputScale.sx).ceil();
      final scaledHeight = canvas.height = (height * outputScale.sy).ceil();

      if (!_isSvg) {
        bitmap = _scaleBitmap(scaledWidth, scaledHeight);
      }

      final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;
      ctx.filter = uiManager.hcmFilter;

      // Add a checkerboard pattern as a background in case the image has some
      // transparency.
      var white = 'white', black = '#cfcfd8';
      if (uiManager.hcmFilter != 'none') {
        black = 'black';
      } else if (_isDarkMode) {
        white = '#8f8f9d';
        black = '#42414d';
      }
      const boxDim = 15;
      final boxDimWidth = boxDim * outputScale.sx;
      final boxDimHeight = boxDim * outputScale.sy;
      final pattern = web.OffscreenCanvas(
        (boxDimWidth * 2).toInt(),
        (boxDimHeight * 2).toInt(),
      );
      final patternCtx =
          pattern.getContext('2d') as web.OffscreenCanvasRenderingContext2D;
      patternCtx.fillStyle = white.toJS;
      patternCtx.fillRect(0, 0, boxDimWidth * 2, boxDimHeight * 2);
      patternCtx.fillStyle = black.toJS;
      patternCtx.fillRect(0, 0, boxDimWidth, boxDimHeight);
      patternCtx.fillRect(boxDimWidth, boxDimHeight, boxDimWidth, boxDimHeight);
      ctx.fillStyle = ctx.createPattern(pattern, 'repeat')!;
      ctx.fillRect(0, 0, scaledWidth, scaledHeight);
      ctx.drawImage(
        bitmap,
        0,
        0,
        _bitmapWidth(bitmap),
        _bitmapHeight(bitmap),
        0,
        0,
        scaledWidth,
        scaledHeight,
      );
    }

    StampImageData? imageData;
    if (createImageData) {
      int dataWidth = _bitmapWidth(bitmap), dataHeight = _bitmapHeight(bitmap);
      if (!(outputScale.symmetric &&
          _bitmapWidth(bitmap) < maxData &&
          _bitmapHeight(bitmap) < maxData)) {
        bitmap = _bitmap!;
        // Upstream leaves the data dimensions undefined when the bitmap is
        // small enough; the bitmap dimensions are used in that case.
        dataWidth = bitmapWidth;
        dataHeight = bitmapHeight;
        if (bitmapWidth > maxData || bitmapHeight > maxData) {
          final ratio = math.min(
            maxData / bitmapWidth,
            maxData / bitmapHeight,
          );
          dataWidth = (bitmapWidth * ratio).floor();
          dataHeight = (bitmapHeight * ratio).floor();

          if (!_isSvg) {
            bitmap = _scaleBitmap(dataWidth, dataHeight);
          }
        }
      }

      final offscreen = web.OffscreenCanvas(dataWidth, dataHeight);
      final offscreenCtx = offscreen.getContext(
        '2d',
        <String, Object?>{'willReadFrequently': true}.jsify(),
      ) as web.OffscreenCanvasRenderingContext2D;
      offscreenCtx.drawImage(
        bitmap,
        0,
        0,
        _bitmapWidth(bitmap),
        _bitmapHeight(bitmap),
        0,
        0,
        dataWidth,
        dataHeight,
      );
      imageData = StampImageData(
        width: dataWidth,
        height: dataHeight,
        data:
            offscreenCtx.getImageData(0, 0, dataWidth, dataHeight).data.toDart,
      );
    }

    return StampCanvasCopy(
      canvas: canvas,
      width: width,
      height: height,
      imageData: imageData,
    );
  }

  JSObject _scaleBitmap(int width, int height) {
    final bitmapWidth = _bitmapWidth(_bitmap!);
    final bitmapHeight = _bitmapHeight(_bitmap!);

    var newWidth = bitmapWidth;
    var newHeight = bitmapHeight;
    var bitmap = _bitmap!;
    while (newWidth > 2 * width || newHeight > 2 * height) {
      final prevWidth = newWidth;
      final prevHeight = newHeight;

      if (newWidth > 2 * width) {
        newWidth = (newWidth / 2).ceil();
      }
      if (newHeight > 2 * height) {
        newHeight = (newHeight / 2).ceil();
      }

      final offscreen = web.OffscreenCanvas(newWidth, newHeight);
      final ctx =
          offscreen.getContext('2d') as web.OffscreenCanvasRenderingContext2D;
      ctx.drawImage(
        bitmap,
        0,
        0,
        prevWidth,
        prevHeight,
        0,
        0,
        newWidth,
        newHeight,
      );
      bitmap = offscreen.transferToImageBitmap();
    }

    return bitmap;
  }

  void _drawBitmap() {
    final [parentWidth, parentHeight] = parentDimensions;
    final outputScale = _outputScale();
    final scaledWidth = (width * parentWidth * outputScale.sx).ceil();
    final scaledHeight = (height * parentHeight * outputScale.sy).ceil();
    final canvas = _canvas;

    if (canvas == null ||
        (canvas.width == scaledWidth && canvas.height == scaledHeight)) {
      return;
    }

    canvas.width = scaledWidth;
    canvas.height = scaledHeight;

    final bitmap = _isSvg ? _bitmap! : _scaleBitmap(scaledWidth, scaledHeight);

    final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    ctx.filter = uiManager.hcmFilter;
    ctx.drawImage(
      bitmap,
      0,
      0,
      _bitmapWidth(bitmap),
      _bitmapHeight(bitmap),
      0,
      0,
      scaledWidth,
      scaledHeight,
    );
  }

  /// With [toUrl], returns a data (or SVG) url, otherwise an `ImageBitmap`.
  Object _serializeBitmap(bool toUrl) {
    final bitmap = _bitmap!;
    if (toUrl) {
      if (_isSvg) {
        final url = uiManager.imageManager.getSvgUrl(_bitmapId!);
        if (url != null) {
          return url;
        }
      }
      // We convert to a data url because it's sync and the url can live in the
      // clipboard.
      final canvas =
          web.document.createElement('canvas') as web.HTMLCanvasElement;
      canvas.width = _bitmapWidth(bitmap);
      canvas.height = _bitmapHeight(bitmap);
      final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;
      ctx.drawImage(bitmap, 0, 0);

      return canvas.toDataURL();
    }

    if (_isSvg) {
      final [pageWidth, pageHeight] = pageDimensions;
      // Multiply by PixelsPerInch.PDF_TO_CSS_UNITS in order to increase the
      // image resolution when rasterizing it.
      final width =
          _jsRound(this.width * pageWidth * PixelsPerInch.PDF_TO_CSS_UNITS);
      final height =
          _jsRound(this.height * pageHeight * PixelsPerInch.PDF_TO_CSS_UNITS);
      final offscreen = web.OffscreenCanvas(width, height);
      final ctx =
          offscreen.getContext('2d') as web.OffscreenCanvasRenderingContext2D;
      ctx.drawImage(
        bitmap,
        0,
        0,
        _bitmapWidth(bitmap),
        _bitmapHeight(bitmap),
        0,
        0,
        width,
        height,
      );
      return offscreen.transferToImageBitmap();
    }

    return web.window.structuredClone(bitmap)! as web.ImageBitmap;
  }

  @override
  Map<String, Object?>? serialize({
    bool isForCopying = false,
    Object? context,
  }) {
    if (isEmpty()) {
      return null;
    }

    if (deleted) {
      return serializeDeleted();
    }

    final serialized = super.serialize(
      isForCopying: isForCopying,
      context: context,
    )!
      ..addAll({
        'bitmapId': _bitmapId,
        'isSvg': _isSvg,
      });
    addComment(serialized);

    if (isForCopying) {
      // We don't know what's the final destination (this pdf or another one)
      // of this annotation and the clipboard doesn't support ImageBitmaps,
      // hence we serialize the bitmap to a data url.
      serialized['bitmapUrl'] = _serializeBitmap(/* toUrl = */ true);
      serialized['accessibilityData'] = serializeAltText(true)?.toMap();
      serialized['isCopy'] = true;
      return serialized;
    }

    final altTextData = serializeAltText(false);
    final decorative = altTextData?.decorative ?? false;
    final altText = altTextData?.altText;
    if (!decorative && altText != null && altText.isNotEmpty) {
      serialized['accessibilityData'] = <String, Object?>{
        'type': 'Figure',
        'alt': altText,
      };
    }
    if (annotationElementId != null) {
      final (:isSame, :isSameAltText) = _hasElementChanged(serialized);
      if (isSame) {
        // Nothing has been changed.
        return null;
      }
      if (isSameAltText) {
        serialized.remove('accessibilityData');
      } else {
        final accessibilityData =
            serialized['accessibilityData'] as Map<String, Object?>?;
        accessibilityData?['structParent'] = initialData?['structParent'] ?? -1;
      }
      serialized['id'] = annotationElementId;
      serialized.remove('bitmapId');
      return serialized;
    }

    if (context is! Map<String, Object?>) {
      return serialized;
    }

    final stamps = (context['stamps'] ??= <String?, StampSerializationEntry>{})
        as Map<String?, StampSerializationEntry>;
    final rect = (serialized['rect']! as List).cast<num>();
    final area =
        _isSvg ? ((rect[2] - rect[0]) * (rect[3] - rect[1])).toDouble() : null;
    final prevData = stamps[_bitmapId];
    if (prevData == null) {
      // We don't want to have multiple copies of the same bitmap in the
      // annotationMap, hence we only add the bitmap the first time we meet it.
      stamps[_bitmapId] = StampSerializationEntry(area, serialized);
      serialized['bitmap'] = _serializeBitmap(/* toUrl = */ false);
    } else if (_isSvg) {
      // If we have multiple copies of the same svg but with different sizes,
      // then we want to keep the biggest one.
      if (area! > (prevData.area ?? double.negativeInfinity)) {
        prevData.area = area;
        (prevData.serialized['bitmap'] as web.ImageBitmap?)?.close();
        prevData.serialized['bitmap'] = _serializeBitmap(/* toUrl = */ false);
      }
    }
    return serialized;
  }

  ({bool isSame, bool isSameAltText}) _hasElementChanged(
    Map<String, Object?> serialized,
  ) {
    final initialData = this.initialData ?? const <String, Object?>{};
    final pageIndex = initialData['pageIndex'];
    final initialAccessibility = initialData['accessibilityData'];
    final altText = initialAccessibility is Map
        ? initialAccessibility['altText'] as String? ?? ''
        : '';

    final isSamePageIndex = serialized['pageIndex'] == pageIndex;
    final accessibilityData = serialized['accessibilityData'];
    final serializedAlt =
        accessibilityData is Map ? accessibilityData['alt'] as String? : null;
    final isSameAltText = (serializedAlt ?? '') == altText;

    return (
      isSame: !hasEditedComment &&
          !hasBeenMoved &&
          !hasBeenResized &&
          isSamePageIndex &&
          isSameAltText,
      isSameAltText: isSameAltText,
    );
  }

  @override
  web.HTMLElement? renderAnnotationElement(EditableAnnotation annotation) {
    if (deleted) {
      annotation.hide();
      return null;
    }
    annotation.updateEdited(rect: getPDFRect(), popup: comment);

    return null;
  }

  static int _bitmapWidth(JSObject bitmap) => bitmap.isA<web.ImageBitmap>()
      ? (bitmap as web.ImageBitmap).width
      : (bitmap as web.HTMLImageElement).width;

  static int _bitmapHeight(JSObject bitmap) => bitmap.isA<web.ImageBitmap>()
      ? (bitmap as web.ImageBitmap).height
      : (bitmap as web.HTMLImageElement).height;

  static OutputScale _outputScale() {
    final ratio = web.window.devicePixelRatio;
    return OutputScale(sx: ratio, sy: ratio);
  }

  /// `ColorScheme.isDarkMode`.
  static bool get _isDarkMode =>
      web.window.matchMedia('(prefers-color-scheme: dark)').matches;

  // `Math.round` rounds half-way cases towards +∞.
  static int _jsRound(double x) => (x + 0.5).floor();
}

/// The class-level behaviour of [StampEditor].
class StampEditorClass extends AnnotationEditorClass {
  StampEditorClass._();

  static final StampEditorClass instance = StampEditorClass._();

  @override
  String get type => 'stamp';

  @override
  int get editorType => AnnotationEditorType.stamp;

  @override
  AnnotationEditor create(AnnotationEditorParameters params) =>
      StampEditor(params);

  @override
  bool isHandlingMimeForPasting(String mime) =>
      supportedImageMimeTypes.contains(mime);

  @override
  void paste(web.DataTransferItem item, AnnotationEditorLayer parent) {
    unawaited(
      parent.pasteEditor(
        AnnotationEditorType.stamp,
        {'bitmapFile': item.getAsFile()},
      ),
    );
  }

  /// Upstream `static computeTelemetryFinalData(data)`: [data] maps each
  /// telemetry key to the number of occurrences of each value.
  @override
  Map<String, Object?> computeTelemetryFinalData(
    Map<String, Map<Object?, int>> data,
  ) {
    final hasAltTextStats = data['hasAltText'] ?? const <Object?, int>{};
    return {
      'hasAltText': hasAltTextStats[true] ?? 0,
      'hasNoAltText': hasAltTextStats[false] ?? 0,
    };
  }

  @override
  Future<AnnotationEditor?> deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) =>
      _deserialize(data, parent, uiManager);

  Future<AnnotationEditor?> _deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager, {
    Map<String, Object?>? initialData,
    bool missingCanvas = false,
    JSObject? bitmap,
  }) async {
    final editor = await super.deserialize(data, parent, uiManager);
    if (editor is! StampEditor) {
      return editor;
    }
    final rect = [
      for (final v in (data['rect'] as List? ?? const [0, 0, 0, 0]))
        (v as num).toDouble(),
    ];
    final bitmapUrl = data['bitmapUrl'] as String?;
    final bitmapId = data['bitmapId'] as String?;
    final accessibilityData = data['accessibilityData'];
    final imageManager = uiManager.imageManager;
    if (missingCanvas) {
      uiManager.addMissingCanvas(data['id']! as String, editor);
      editor._missingCanvas = true;
    } else if (bitmapId != null && imageManager.isValidId(bitmapId)) {
      editor._bitmapId = bitmapId;
      if (bitmap != null) {
        editor._bitmap = bitmap;
      }
    } else {
      editor._bitmapUrl = bitmapUrl;
    }
    editor._isSvg = data['isSvg'] == true;

    final [parentWidth, parentHeight] = editor.pageDimensions;
    editor.width = (rect[2] - rect[0]) / parentWidth;
    editor.height = (rect[3] - rect[1]) / parentHeight;

    if (accessibilityData is Map) {
      editor.altTextData = AltTextData.fromMap(accessibilityData);
    }
    editor.initialData = initialData;
    final comment = data['comment'] as String?;
    if (comment != null && comment.isNotEmpty) {
      editor.setCommentData(
        comment: comment,
        popupRef: data['popupRef'],
        richText: data['richText'],
      );
    }
    // No need to be add in the undo stack if the editor is created from an
    // existing one.
    editor._hasBeenAddedInUndoStack = initialData != null;

    return editor;
  }

  /// Upstream `data instanceof StampAnnotationElement` branch of
  /// `deserialize`.
  @override
  Future<AnnotationEditor?> deserializeAnnotationElement(
    EditableAnnotation annotation,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) async {
    final annotationData = annotation.data;
    final id = annotationData['id'] as String?;
    var missingCanvas = false;
    String? bitmapId;
    JSObject? bitmap;
    final canvas =
        annotation is EditableCanvasAnnotation ? annotation.canvas : null;
    if (canvas != null) {
      (annotation as EditableCanvasAnnotation).canvas = null;
      final data =
          uiManager.imageManager.getFromCanvas(annotation.container.id, canvas);
      bitmapId = data.id;
      bitmap = data.bitmap;
      canvas.remove();
    } else {
      missingCanvas = true;
      if (annotation is EditableCanvasAnnotation) {
        annotation.hasNoCanvas = true;
      }
    }

    // When switching to edit mode, we wait for the structure tree to be
    // ready (see pdf_viewer.js), so it's fine to use getAriaAttributesSync.
    final ariaAttributes =
        await parent.structTree?.getAriaAttributes('$annotationPrefix$id');
    final altText = ariaAttributes?['aria-label'] ?? '';

    final contentsObj = annotationData['contentsObj'];
    final contents = contentsObj is Map ? contentsObj['str'] as String? : null;
    final data = <String, Object?>{
      'annotationType': AnnotationEditorType.stamp,
      'bitmapId': bitmapId,
      'pageIndex': parent.pageIndex,
      'rect': [
        for (final v in (annotationData['rect'] as List? ?? const []))
          (v as num).toDouble(),
      ],
      'rotation': annotationData['rotation'],
      'annotationElementId': id,
      'id': id,
      'deleted': false,
      'accessibilityData': <String, Object?>{
        'decorative': false,
        'altText': altText,
      },
      'isSvg': false,
      'structParent': annotationData['structParent'],
      'popupRef': annotationData['popupRef'],
      'richText': annotationData['richText'],
      'comment': (contents == null || contents.isEmpty) ? null : contents,
      'creationDate': annotationData['creationDate'],
      'modificationDate': annotationData['modificationDate'],
    };
    return _deserialize(
      data,
      parent,
      uiManager,
      initialData: data,
      missingCanvas: missingCanvas,
      bitmap: bitmap,
    );
  }
}
