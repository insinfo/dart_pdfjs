// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/tools.js`.
///
/// Naming: PDF.js uses `_`-prefixed members (e.g. `_signal`, `_eventBus`,
/// `_editorUndoBar`) as "module-private" properties shared between the editor
/// modules. Dart's `_` is library-private, so those members are public here
/// without the underscore (`signal`, `eventBus`, `editorUndoBar`, ...).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../shared/util.dart';
import '../annotation_storage.dart';
import '../display_utils.dart' show PixelsPerInch, getRGB;
import '../filter_factory.dart';
import 'annotation_editor_layer.dart';
import 'color_picker.dart';
import 'comment.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'toolbar.dart';

/// `bindEvents(obj, element, names)`: bind the methods of an object to some
/// DOM events. JavaScript looks the methods up by name; in Dart the caller
/// passes the `name → handler` map directly.
void bindEvents(
  web.EventTarget element,
  Map<String, EditorDomListener> handlers, {
  web.AbortSignal? signal,
}) {
  for (final entry in handlers.entries) {
    addDomListener(element, entry.key, entry.value, signal: signal);
  }
}

/// Class to store current pointers used by the editor to be able to handle
/// multiple pointers (e.g. two fingers, a pen, a mouse, ...).
abstract final class CurrentPointers {
  // To manage the pointer events.

  // The pointerId and pointerIds are used to keep track of
  // the pointers with a same type (e.g. two fingers).
  static double _pointerId = double.nan;

  static Set<int>? _pointerIds;

  // Track the timestamp to know if the touchmove event is used.
  static double _moveTimestamp = double.nan;

  // The pointerType is used to know if we are using a mouse, a pen or a touch.
  static String? _pointerType;

  static void initializeAndAddPointerId(int pointerId) {
    // Store pointer ids. For example, the user is using a second finger.
    (_pointerIds ??= <int>{}).add(pointerId);
  }

  static void setPointer(String pointerType, int pointerId) {
    // `||=`: NaN and 0 are falsy in JavaScript.
    if (_pointerId.isNaN || _pointerId == 0) {
      _pointerId = pointerId.toDouble();
    }
    _pointerType ??= pointerType;
  }

  static void setTimeStamp(double timeStamp) {
    _moveTimestamp = timeStamp;
  }

  static bool isSamePointerId(int pointerId) => _pointerId == pointerId;

  // Check if it's the same pointer id, otherwise remove it from the set.
  static bool isSamePointerIdOrRemove(int pointerId) {
    if (_pointerId == pointerId) {
      return true;
    }

    _pointerIds?.remove(pointerId);
    return false;
  }

  static bool isSamePointerType(String? pointerType) =>
      _pointerType == pointerType;

  static bool isInitializedAndDifferentPointerType(String? pointerType) =>
      _pointerType != null && !isSamePointerType(pointerType);

  static bool isSameTimeStamp(double timeStamp) => _moveTimestamp == timeStamp;

  static bool isUsingMultiplePointers() {
    // Check if the user is using multiple fingers
    return (_pointerIds?.length ?? 0) >= 1;
  }

  static void clearPointerType() {
    _pointerType = null;
  }

  static void clearPointerIds() {
    _pointerId = double.nan;
    _pointerIds = null;
  }

  static void clearTimeStamp() {
    _moveTimestamp = double.nan;
  }
}

/// Class to create some unique ids for the different editors.
class IdManager {
  int _id = 0;

  /// Get a unique id.
  String get id => '$annotationEditorPrefix${_id++}';

  /// Testing helper (upstream defines it only in TESTING builds).
  void reset() => _id = 0;

  /// Testing helper (upstream defines it only in TESTING builds).
  int getNextId() => _id;
}

/// An image cached by [ImageManager].
class EditorImageData {
  /// An `ImageBitmap`, or an `HTMLImageElement` for SVG images.
  JSObject? bitmap;
  final String id;
  int refCounter;
  bool isSvg;
  String? url;
  web.File? file;
  String? svgUrl;
  Future<web.Blob>? blobPromise;

  EditorImageData({
    required this.id,
    this.bitmap,
    this.refCounter = 0,
    this.isSvg = false,
  });
}

/// Class to manage the images used by the editors.
/// The main idea is to try to minimize the memory used by the images.
/// The images are cached and reused when possible
/// We use a refCounter to know when an image is not used anymore but we need to
/// be able to restore an image after a remove+undo, so we keep a file reference
/// or an url one.
class ImageManager {
  final String _baseId = getUuid();

  int _id = 0;

  // `null` values mean "we already tried to load the image but it failed".
  Map<String, EditorImageData?>? _cache;

  static Future<bool>? _isSVGFittingCanvasPromise;

  static Future<bool> get isSVGFittingCanvas {
    // By default, Firefox doesn't rescale without preserving the aspect ratio
    // when drawing an SVG image on a canvas, see https://bugzilla.mozilla.org/1547776.
    // The "workaround" is to append "svgView(preserveAspectRatio(none))" to the
    // url, but according to comment #15, it seems that it leads to unexpected
    // behavior in Safari.
    return _isSVGFittingCanvasPromise ??= () async {
      const svg =
          'data:image/svg+xml;charset=UTF-8,<svg viewBox="0 0 1 1" width="1" height="1" xmlns="http://www.w3.org/2000/svg"><rect width="1" height="1" style="fill:red;"/></svg>';
      final canvas = web.OffscreenCanvas(1, 3);
      final ctx = canvas.getContext(
        '2d',
        <String, Object?>{'willReadFrequently': true}.jsify(),
      ) as web.OffscreenCanvasRenderingContext2D;
      final image = web.HTMLImageElement();
      image.src = svg;
      await image.decode().toDart;
      ctx.drawImage(image, 0, 0, 1, 1, 0, 0, 1, 3);
      final data = ctx.getImageData(0, 0, 1, 1).data.toDart;
      return Uint32List.view(data.buffer, 0, 1)[0] == 0;
    }();
  }

  Future<EditorImageData?> _get(String key, Object rawData) async {
    final cache = _cache ??= {};
    var data = cache[key];
    if (cache.containsKey(key) && data == null) {
      // We already tried to load the image but it failed.
      return null;
    }
    if (data?.bitmap != null) {
      data!.refCounter += 1;
      return data;
    }
    try {
      final current = data ??= EditorImageData(
        id: 'image_${_baseId}_${_id++}',
      );
      web.Blob image;
      if (rawData is String) {
        current.url = rawData;
        image = await fetchBlob(rawData);
      } else if (rawData is web.File) {
        image = current.file = rawData;
      } else {
        image = rawData as web.Blob;
      }

      if (image.type == 'image/svg+xml') {
        // Unfortunately, createImageBitmap doesn't work with SVG images.
        // (see https://bugzilla.mozilla.org/1841972).
        final mustRemoveAspectRatioPromise = ImageManager.isSVGFittingCanvas;
        final fileReader = web.FileReader();
        final imageElement = web.HTMLImageElement();
        final completer = Completer<void>();
        imageElement.onload = ((web.Event _) {
          current.bitmap = imageElement;
          current.isSvg = true;
          if (!completer.isCompleted) completer.complete();
        }).toJS;
        fileReader.onload = ((web.Event _) {
          final url = current.svgUrl = (fileReader.result as JSString).toDart;
          // We need to set the preserveAspectRatio to none in order to let
          // the image fits the canvas when resizing.
          mustRemoveAspectRatioPromise.then((mustRemoveAspectRatio) {
            imageElement.src = mustRemoveAspectRatio
                ? '$url#svgView(preserveAspectRatio(none))'
                : url;
          });
        }).toJS;
        final onError = ((web.Event e) {
          if (!completer.isCompleted) {
            completer.completeError(StateError('Cannot load the SVG image.'));
          }
        }).toJS;
        imageElement.onerror = onError;
        fileReader.onerror = onError;
        fileReader.readAsDataURL(image);
        await completer.future;
      } else {
        current.bitmap = await web.window.createImageBitmap(image).toDart;
      }
      current.refCounter = 1;
    } catch (e) {
      warn('$e');
      data = null;
    }
    cache[key] = data;
    if (data != null) {
      cache[data.id] = data;
    }
    return data;
  }

  Future<EditorImageData?> getFromFile(web.File file) {
    return _get(
      '${file.lastModified}_${file.name}_${file.size}_${file.type}',
      file,
    );
  }

  Future<EditorImageData?> getFromUrl(String url) => _get(url, url);

  Future<EditorImageData?> getFromBlob(
    String id,
    Future<web.Blob> blobPromise,
  ) async {
    final blob = await blobPromise;
    return _get(id, blob);
  }

  Future<EditorImageData?> getFromId(String id) async {
    final cache = _cache ??= {};
    final data = cache[id];
    if (data == null) {
      return null;
    }
    if (data.bitmap != null) {
      data.refCounter += 1;
      return data;
    }

    if (data.file != null) {
      return getFromFile(data.file!);
    }
    final blobPromise = data.blobPromise;
    if (blobPromise != null) {
      data.blobPromise = null;
      return getFromBlob(data.id, blobPromise);
    }
    return getFromUrl(data.url!);
  }

  EditorImageData getFromCanvas(String id, web.HTMLCanvasElement canvas) {
    final cache = _cache ??= {};
    var data = cache[id];
    if (data?.bitmap != null) {
      data!.refCounter += 1;
      return data;
    }
    final offscreen = web.OffscreenCanvas(canvas.width, canvas.height);
    final ctx =
        offscreen.getContext('2d') as web.OffscreenCanvasRenderingContext2D;
    ctx.drawImage(canvas, 0, 0);
    data = EditorImageData(
      bitmap: offscreen.transferToImageBitmap(),
      id: 'image_${_baseId}_${_id++}',
      refCounter: 1,
    );
    cache[id] = data;
    cache[data.id] = data;
    return data;
  }

  String? getSvgUrl(String id) {
    final data = _cache?[id];
    if (data == null || !data.isSvg) {
      return null;
    }
    return data.svgUrl;
  }

  void deleteId(String id) {
    final cache = _cache ??= {};
    final data = cache[id];
    if (data == null) {
      return;
    }
    data.refCounter -= 1;
    if (data.refCounter != 0) {
      return;
    }
    final bitmap = data.bitmap;
    if (data.url == null && data.file == null && bitmap != null) {
      // The image has no way to be restored (ctrl+z) so we must fix that.
      if (bitmap.isA<web.ImageBitmap>()) {
        final imageBitmap = bitmap as web.ImageBitmap;
        final canvas =
            web.OffscreenCanvas(imageBitmap.width, imageBitmap.height);
        final ctx = canvas.getContext('bitmaprenderer')
            as web.ImageBitmapRenderingContext;
        ctx.transferFromImageBitmap(imageBitmap);
        data.blobPromise = canvas.convertToBlob().toDart;
      }
    }

    if (bitmap != null && bitmap.isA<web.ImageBitmap>()) {
      (bitmap as web.ImageBitmap).close();
    }
    data.bitmap = null;
  }

  // We can use the id only if it belongs this manager.
  // We must take care of having the right manager because we can copy/paste
  // some images from other documents, hence it'd be a pity to use an id from an
  // other manager.
  bool isValidId(String id) => id.startsWith('image_${_baseId}_');
}

/// A couple of commands registered in the [CommandManager].
class EditorCommand {
  final void Function() cmd;
  void Function() undo;
  final void Function()? post;
  final Object? type;

  EditorCommand({
    required this.cmd,
    required this.undo,
    this.post,
    this.type,
  });
}

/// Class to handle undo/redo.
/// Commands are just saved in a buffer.
/// If we hit some memory issues we could likely use a circular buffer.
/// It has to be used as a singleton.
class CommandManager {
  List<EditorCommand>? _commands = [];

  bool _locked = false;

  final int _maxSize;

  int _position = -1;

  CommandManager([int maxSize = 128]) : _maxSize = maxSize;

  /// Add a new couple of commands to be used in case of redo/undo.
  ///
  /// [type] replaces upstream's `NaN` default with `null`; as `NaN !== NaN`,
  /// commands without a type never overwrite each other.
  void add({
    required void Function() cmd,
    required void Function() undo,
    void Function()? post,
    bool mustExec = false,
    Object? type,
    bool overwriteIfSameType = false,
    bool keepUndo = false,
  }) {
    if (mustExec) {
      cmd();
    }

    if (_locked) {
      return;
    }

    final commands = _commands!;
    final save = EditorCommand(cmd: cmd, undo: undo, post: post, type: type);
    if (_position == -1) {
      if (commands.isNotEmpty) {
        // All the commands have been undone and then a new one is added
        // hence we clear the queue.
        commands.clear();
      }
      _position = 0;
      commands.add(save);
      return;
    }

    if (overwriteIfSameType &&
        type != null &&
        commands[_position].type == type) {
      // For example when we change a color we don't want to
      // be able to undo all the steps, hence we only want to
      // keep the last undoable action in this sequence of actions.
      if (keepUndo) {
        save.undo = commands[_position].undo;
      }
      commands[_position] = save;
      return;
    }

    final next = _position + 1;
    if (next == _maxSize) {
      commands.removeAt(0);
    } else {
      _position = next;
      if (next < commands.length) {
        commands.removeRange(next, commands.length);
      }
    }

    commands.add(save);
  }

  /// Undo the last command.
  void undo() {
    if (_position == -1) {
      // Nothing to undo.
      return;
    }

    // Avoid to insert something during the undo execution.
    _locked = true;
    final command = _commands![_position];
    command.undo();
    command.post?.call();
    _locked = false;

    _position -= 1;
  }

  /// Redo the last command.
  void redo() {
    if (_position < _commands!.length - 1) {
      _position += 1;

      // Avoid to insert something during the redo execution.
      _locked = true;
      final command = _commands![_position];
      command.cmd();
      command.post?.call();
      _locked = false;
    }
  }

  /// Check if there is something to undo.
  bool hasSomethingToUndo() => _position != -1;

  /// Check if there is something to redo.
  bool hasSomethingToRedo() => _position < (_commands?.length ?? 0) - 1;

  void cleanType(Object? type) {
    if (_position == -1) {
      return;
    }
    final commands = _commands!;
    for (var i = _position; i >= 0; i--) {
      if (commands[i].type != type) {
        commands.removeRange(i + 1, _position + 1);
        _position = i;
        return;
      }
    }
    commands.clear();
    _position = -1;
  }

  void destroy() {
    _commands = null;
  }
}

/// Callback executed by the [KeyboardManager]; [self] is the object passed
/// to [KeyboardManager.exec] (`this` in upstream callbacks).
typedef KeyboardCallback<T> = void Function(T self, web.KeyboardEvent event);

/// Checker deciding whether a [KeyboardCallback] must run.
typedef KeyboardChecker<T> = bool Function(T self, web.KeyboardEvent event);

/// One entry of the [KeyboardManager] (upstream: `[keys, callback, options]`).
///
/// Upstream's `options.args` are bound in the [callback] closure.
class KeyboardShortcut<T> {
  /// A shortcut is a string like `ctrl+c` or `mac+ctrl+c` for mac OS.
  final List<String> keys;
  final KeyboardCallback<T> callback;
  final bool bubbles;
  final KeyboardChecker<T>? checker;

  const KeyboardShortcut(
    this.keys,
    this.callback, {
    this.bubbles = false,
    this.checker,
  });
}

/// Class to handle the different keyboards shortcuts we can have on mac or
/// non-mac OSes.
class KeyboardManager<T> {
  final List<String> buffer = [];
  final Map<String, KeyboardShortcut<T>> callbacks = {};
  final Set<String> allKeys = {};

  /// Create a new keyboard manager class.
  ///
  /// [isMac] defaults to [EditorFeatureTest.isMac].
  KeyboardManager(List<KeyboardShortcut<T>> shortcuts, {bool? isMac}) {
    final mac = isMac ?? EditorFeatureTest.isMac;
    for (final shortcut in shortcuts) {
      for (final key in shortcut.keys) {
        final isMacKey = key.startsWith('mac+');
        if (mac && isMacKey) {
          callbacks[key.substring(4)] = shortcut;
          allKeys.add(key.split('+').last);
        } else if (!mac && !isMacKey) {
          callbacks[key] = shortcut;
          allKeys.add(key.split('+').last);
        }
      }
    }
  }

  /// Serialize an event into a string in order to match a
  /// potential key for a callback.
  String _serialize(web.KeyboardEvent event) {
    if (event.altKey) {
      buffer.add('alt');
    }
    if (event.ctrlKey) {
      buffer.add('ctrl');
    }
    if (event.metaKey) {
      buffer.add('meta');
    }
    if (event.shiftKey) {
      buffer.add('shift');
    }
    buffer.add(event.key);
    final str = buffer.join('+');
    buffer.clear();

    return str;
  }

  /// Execute a callback, if any, for a given keyboard event.
  /// The self is used as `this` in the callback.
  void exec(T self, web.KeyboardEvent event) {
    if (!allKeys.contains(event.key)) {
      return;
    }
    final info = callbacks[_serialize(event)];
    if (info == null) {
      return;
    }
    final checker = info.checker;
    if (checker != null && !checker(self, event)) {
      return;
    }
    info.callback(self, event);

    // For example, ctrl+s in a FreeText must be handled by the viewer, hence
    // the event must bubble.
    if (!info.bubbles) {
      stopEvent(event);
    }
  }
}

class ColorManager {
  static final Map<String, List<int>> colorsMapping = {
    'CanvasText': [0, 0, 0],
    'Canvas': [255, 255, 255],
  };

  Map<String, List<int>?>? _colorsCache;

  Map<String, List<int>?> get colors {
    final cached = _colorsCache;
    if (cached != null) {
      return cached;
    }
    final colors = <String, List<int>?>{
      'CanvasText': null,
      'Canvas': null,
    };
    getColorValues(colors);
    return _colorsCache = colors;
  }

  /// In High Contrast Mode, the color on the screen is not always the
  /// real color used in the pdf.
  /// For example in some cases white can appear to be black but when saving
  /// we want to have white.
  List<int> convert(String color) {
    final rgb = getRGB(color);
    if (!web.window.matchMedia('(forced-colors: active)').matches) {
      return rgb;
    }

    for (final MapEntry(key: name, value: value) in colors.entries) {
      if (value == null) {
        continue;
      }
      var same = true;
      for (var i = 0; i < value.length; i++) {
        if (value[i] != rgb[i]) {
          same = false;
          break;
        }
      }
      if (same) {
        return colorsMapping[name]!;
      }
    }
    return rgb;
  }

  /// An input element must have its color value as a hex string
  /// and not as color name.
  /// So this function converts a name into an hex string.
  String getHexCode(String name) {
    final rgb = colors[name];
    if (rgb == null) {
      return name;
    }
    return Util.makeHexColor(rgb[0], rgb[1], rgb[2]);
  }
}

/// `viewParameters` of the UI manager.
class EditorViewParameters {
  double realScale;
  int rotation;

  EditorViewParameters({required this.realScale, required this.rotation});
}

/// Page colors used in High Contrast Mode.
class EditorPageColors {
  final String? foreground;
  final String? background;

  const EditorPageColors({this.foreground, this.background});
}

/// A box of a text selection, in normalized (non-rotated) page coordinates.
class SelectionBox {
  final double x;
  final double y;
  final double width;
  final double height;

  const SelectionBox({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  @override
  String toString() => 'SelectionBox($x, $y, $width, $height)';
}

class _DragInfo {
  final double savedX;
  final double savedY;
  final int savedPageIndex;
  double newX = 0;
  double newY = 0;
  int newPageIndex = -1;

  _DragInfo(this.savedX, this.savedY, this.savedPageIndex);
}

/// A pdf has several pages and each of them when it will rendered
/// will have an AnnotationEditorLayer which will contain the some
/// new Annotations associated to an editor in order to modify them.
///
/// This class is used to manage all the different layers, editors and
/// some action like copy/paste, undo/redo, ...
class AnnotationEditorUIManager {
  web.AbortController? _abortController = web.AbortController();

  AnnotationEditor? _activeEditor;

  List<Map<String, Object?>>? _allEditableAnnotations;

  final Map<String, AnnotationEditor> _allEditors = {};

  final Map<int, AnnotationEditorLayer> _allLayers = {};

  Map<int, AnnotationEditorLayer>? _savedAllLayers;

  EditorAltTextManager? _altTextManager;

  AnnotationStorage? _annotationStorage;

  Map<String, String>? _changedExistingAnnotations;

  final CommandManager _commandManager = CommandManager();

  EditorCommentManager? _commentManager;

  web.AbortController? _copyPasteAC;

  AnnotationEditorLayer? _currentDrawingSession;

  int _currentPageIndex = 0;

  final Set<String> _deletedAnnotationsElementIds = {};

  Map<AnnotationEditor, _DragInfo>? _draggingEditors;

  List<AnnotationEditorClass>? _editorTypes;

  final Set<AnnotationEditor> _editorsToRescale = {};

  /// Upstream `_editorUndoBar`.
  EditorUndoBarDelegate? editorUndoBar;

  bool _enableHighlightFloatingButton = false;

  bool _enableUpdatedAddImage = false;

  bool _enableNewAltTextWhenAddingImage = false;

  BaseFilterFactory? _filterFactory;

  Timer? _focusMainContainerTimeoutId;

  web.AbortController? _focusManagerAC;

  String? _highlightColors;

  bool _highlightWhenShiftUp = false;

  FloatingToolbar? _floatingToolbar;

  final IdManager _idManager = IdManager();

  bool _isEnabled = false;

  bool _isPointerDown = false;

  bool _isWaiting = false;

  web.AbortController? _keyboardManagerAC;

  (AnnotationEditor, web.HTMLElement)? _lastActiveElement;

  ColorPicker? _mainHighlightColorPicker;

  Map<String, AnnotationEditor>? _missingCanvases;

  EditorMLManager? _mlManager;

  int _mode = AnnotationEditorType.none;

  // Dart sets keep the insertion order, as JavaScript ones.
  final Set<AnnotationEditor> _selectedEditors = {};

  web.Node? _selectedTextNode;

  EditorSignatureManager? _signatureManager;

  EditorPageColors? _pageColors;

  Map<int, bool>? _showAllStates;

  EditorPdfDocument? _pdfDocument;

  final Map<String, bool> _previousStates = {
    'isEditing': false,
    'isEmpty': true,
    'hasSomethingToUndo': false,
    'hasSomethingToRedo': false,
    'hasSelectedEditor': false,
    'hasSelectedText': false,
  };

  final List<double> _translation = [0, 0];

  Timer? _translationTimeoutId;

  final web.HTMLElement _container;

  final web.HTMLElement _viewer;

  final web.HTMLElement? _viewerAlert;

  Completer<void>? _updateModeCapability;

  /// Upstream `_signal`.
  web.AbortSignal? signal;

  /// Upstream `_eventBus`.
  final EditorEventBus eventBus;

  late final EditorViewParameters viewParameters;

  bool isShiftKeyDown = false;

  /// Upstream `_supportsPinchToZoom`.
  late final bool supportsPinchToZoom;

  static const double translateSmall = 1; // page units.

  static const double translateBig = 10; // page units.

  static KeyboardManager<AnnotationEditorUIManager>? _keyboardManagerInstance;

  static KeyboardManager<AnnotationEditorUIManager> get keyboardManager =>
      _keyboardManagerInstance ??= _createKeyboardManager();

  /// Drop the cached keyboard manager, e.g. after overriding
  /// [EditorFeatureTest.isMacOverride] in tests.
  static void resetKeyboardManager() => _keyboardManagerInstance = null;

  static KeyboardManager<AnnotationEditorUIManager> _createKeyboardManager() {
    // If the focused element is an input, we don't want to handle the arrow.
    // For example, sliders can be controlled with the arrow keys.
    bool arrowChecker(AnnotationEditorUIManager self, web.KeyboardEvent _) {
      final activeElement = web.document.activeElement;
      return self._container.contains(activeElement) &&
          activeElement?.tagName != 'BUTTON' &&
          self.hasSomethingToControl();
    }

    bool textInputChecker(AnnotationEditorUIManager _, web.KeyboardEvent e) {
      final el = e.target;
      if (el != null && el.isA<web.HTMLInputElement>()) {
        final type = (el as web.HTMLInputElement).type;
        return type != 'text' && type != 'number';
      }
      return true;
    }

    const small = translateSmall;
    const big = translateBig;

    KeyboardCallback<AnnotationEditorUIManager> translate(double x, double y) =>
        (self, _) => self.translateSelectedEditors(x, y);

    return KeyboardManager<AnnotationEditorUIManager>([
      KeyboardShortcut(
        ['ctrl+a', 'mac+meta+a'],
        (self, _) => self.selectAll(),
        checker: textInputChecker,
      ),
      KeyboardShortcut(
        ['ctrl+z', 'mac+meta+z'],
        (self, _) => self.undo(),
        checker: textInputChecker,
      ),
      KeyboardShortcut(
        // On mac, depending of the OS version, the event.key is either "z" or
        // "Z" when the user presses "meta+shift+z".
        [
          'ctrl+y',
          'ctrl+shift+z',
          'mac+meta+shift+z',
          'ctrl+shift+Z',
          'mac+meta+shift+Z',
        ],
        (self, _) => self.redo(),
        checker: textInputChecker,
      ),
      KeyboardShortcut(
        [
          'Backspace',
          'alt+Backspace',
          'ctrl+Backspace',
          'shift+Backspace',
          'mac+Backspace',
          'mac+alt+Backspace',
          'mac+ctrl+Backspace',
          'Delete',
          'ctrl+Delete',
          'shift+Delete',
          'mac+Delete',
        ],
        (self, _) => self.delete(),
        checker: textInputChecker,
      ),
      KeyboardShortcut(
        ['Enter', 'mac+Enter'],
        (self, _) => self.addNewEditorFromKeyboard(),
        // Those shortcuts can be used in the toolbar for some other actions
        // like zooming, hence we need to check if the container has the
        // focus.
        checker: (self, e) {
          final el = e.target;
          return !(el != null && el.isA<web.HTMLButtonElement>()) &&
              self._container.contains(el as web.Node?) &&
              !self.isEnterHandled;
        },
      ),
      KeyboardShortcut(
        [' ', 'mac+ '],
        (self, _) => self.addNewEditorFromKeyboard(),
        // Those shortcuts can be used in the toolbar for some other actions
        // like zooming, hence we need to check if the container has the
        // focus.
        checker: (self, e) {
          final el = e.target;
          return !(el != null && el.isA<web.HTMLButtonElement>()) &&
              self._container.contains(web.document.activeElement);
        },
      ),
      KeyboardShortcut(
        ['Escape', 'mac+Escape'],
        (self, _) => self.unselectAll(),
      ),
      KeyboardShortcut(
        ['ArrowLeft', 'mac+ArrowLeft'],
        translate(-small, 0),
        checker: arrowChecker,
      ),
      KeyboardShortcut(
        ['ctrl+ArrowLeft', 'mac+shift+ArrowLeft'],
        translate(-big, 0),
        checker: arrowChecker,
      ),
      KeyboardShortcut(
        ['ArrowRight', 'mac+ArrowRight'],
        translate(small, 0),
        checker: arrowChecker,
      ),
      KeyboardShortcut(
        ['ctrl+ArrowRight', 'mac+shift+ArrowRight'],
        translate(big, 0),
        checker: arrowChecker,
      ),
      KeyboardShortcut(
        ['ArrowUp', 'mac+ArrowUp'],
        translate(0, -small),
        checker: arrowChecker,
      ),
      KeyboardShortcut(
        ['ctrl+ArrowUp', 'mac+shift+ArrowUp'],
        translate(0, -big),
        checker: arrowChecker,
      ),
      KeyboardShortcut(
        ['ArrowDown', 'mac+ArrowDown'],
        translate(0, small),
        checker: arrowChecker,
      ),
      KeyboardShortcut(
        ['ctrl+ArrowDown', 'mac+shift+ArrowDown'],
        translate(0, big),
        checker: arrowChecker,
      ),
    ]);
  }

  AnnotationEditorUIManager({
    required web.HTMLElement container,
    required web.HTMLElement viewer,
    web.HTMLElement? viewerAlert,
    EditorAltTextManager? altTextManager,
    EditorCommentManager? commentManager,
    EditorSignatureManager? signatureManager,
    required this.eventBus,
    EditorPdfDocument? pdfDocument,
    EditorPageColors? pageColors,
    String? highlightColors,
    bool enableHighlightFloatingButton = false,
    bool enableUpdatedAddImage = false,
    bool enableNewAltTextWhenAddingImage = false,
    EditorMLManager? mlManager,
    EditorUndoBarDelegate? editorUndoBar,
    bool? supportsPinchToZoom,
  })  : _container = container,
        _viewer = viewer,
        _viewerAlert = viewerAlert {
    final signal = this.signal = _abortController!.signal;
    _altTextManager = altTextManager;
    _commentManager = commentManager;
    _signatureManager = signatureManager;
    _pdfDocument = pdfDocument;
    eventBus.internalOn(
      'editingaction',
      (data) => onEditingAction(_eventString(data, 'name')),
      signal: signal,
    );
    eventBus.internalOn(
      'pagechanging',
      (data) => onPageChanging(_eventNum(data, 'pageNumber')!.toInt()),
      signal: signal,
    );
    eventBus.internalOn(
      'scalechanging',
      (data) => onScaleChanging(_eventNum(data, 'scale')!.toDouble()),
      signal: signal,
    );
    eventBus.internalOn(
      'rotationchanging',
      (data) => onRotationChanging(_eventNum(data, 'pagesRotation')!.toInt()),
      signal: signal,
    );
    eventBus.internalOn(
      'setpreference',
      (data) => onSetPreference(
        _eventString(data, 'name'),
        data is Map ? data['value'] : null,
      ),
      signal: signal,
    );
    eventBus.internalOn(
      'switchannotationeditorparams',
      (data) => updateParams(
        _eventNum(data, 'type')!.toInt(),
        data is Map ? data['value'] : null,
      ),
      signal: signal,
    );
    addDomListener(
      web.window,
      'pointerdown',
      (_) {
        _isPointerDown = true;
      },
      capture: true,
      signal: signal,
    );
    addDomListener(
      web.window,
      'pointerup',
      (_) {
        _isPointerDown = false;
      },
      capture: true,
      signal: signal,
    );
    addDomListener(
      web.window,
      'beforeunload',
      _beforeUnload,
      capture: true,
      signal: signal,
    );
    _addSelectionListener();
    _addDragAndDropListeners();
    _addKeyboardManager();
    _annotationStorage = pdfDocument?.annotationStorage;
    _filterFactory = pdfDocument?.filterFactory;
    _pageColors = pageColors;
    _highlightColors = highlightColors;
    _enableHighlightFloatingButton = enableHighlightFloatingButton;
    _enableUpdatedAddImage = enableUpdatedAddImage;
    _enableNewAltTextWhenAddingImage = enableNewAltTextWhenAddingImage;
    _mlManager = mlManager;
    viewParameters = EditorViewParameters(
      realScale: PixelsPerInch.PDF_TO_CSS_UNITS,
      rotation: 0,
    );
    isShiftKeyDown = false;
    this.editorUndoBar = editorUndoBar;
    this.supportsPinchToZoom = supportsPinchToZoom != false;
    commentManager?.setSidebarUiManager(this);
  }

  static String _eventString(Object? data, String key) =>
      data is Map ? (data[key] as String? ?? '') : '';

  static num? _eventNum(Object? data, String key) =>
      data is Map ? data[key] as num? : null;

  /// Testing helper (upstream defines it only in TESTING builds).
  void reset() {
    selectAll();
    delete();
    _idManager.reset();
  }

  /// Testing helper (upstream defines it only in TESTING builds).
  int getNextEditorId() => _idManager.getNextId();

  void destroy() {
    final capability = _updateModeCapability;
    if (capability != null && !capability.isCompleted) {
      capability.complete();
    }
    _updateModeCapability = null;

    _abortController?.abort();
    _abortController = null;
    signal = null;

    for (final layer in _allLayers.values.toList()) {
      layer.destroy();
    }
    _allLayers.clear();
    _allEditors.clear();
    _editorsToRescale.clear();
    _missingCanvases?.clear();
    _activeEditor = null;
    _selectedEditors.clear();
    _commandManager.destroy();
    _altTextManager?.destroy();
    _commentManager?.destroy();
    _signatureManager?.destroy();
    _floatingToolbar?.hide();
    _floatingToolbar = null;
    _mainHighlightColorPicker?.destroy();
    _mainHighlightColorPicker = null;
    _allEditableAnnotations = null;
    _focusMainContainerTimeoutId?.cancel();
    _focusMainContainerTimeoutId = null;
    _translationTimeoutId?.cancel();
    _translationTimeoutId = null;
    editorUndoBar?.destroy();
    _pdfDocument = null;
  }

  /// `AbortSignal.any([this._signal, ac.signal])`.
  web.AbortSignal combinedSignal(web.AbortController ac) {
    final main = signal;
    return main == null ? ac.signal : combineSignals(main, ac.signal);
  }

  EditorMLManager? get mlManager => _mlManager;

  bool get useNewAltTextFlow => _enableUpdatedAddImage;

  bool get useNewAltTextWhenAddingImage => _enableNewAltTextWhenAddingImage;

  late final String hcmFilter = _pageColors != null
      ? (_filterFactory?.addHCMFilter(
            _pageColors!.foreground,
            _pageColors!.background,
          ) ??
          'none')
      : 'none';

  late final String direction =
      web.window.getComputedStyle(_container).direction;

  late final Map<String, String>? _parsedHighlightColors = () {
    final colors = _highlightColors;
    if (colors == null || colors.isEmpty) {
      return null;
    }
    final map = <String, String>{};
    for (final pair in colors.split(',')) {
      final parts = pair.split('=').map((x) => x.trim()).toList();
      if (parts.length < 2) {
        continue;
      }
      map[parts[0]] = parts[1].toUpperCase();
    }
    return map;
  }();

  late final Map<String, String>? highlightColors = () {
    final parsed = _parsedHighlightColors;
    if (parsed == null) {
      return null;
    }
    final map = <String, String>{};
    final hasHCM = _pageColors != null;
    for (final MapEntry(key: name, value: color) in parsed.entries) {
      final isNameForHCM = name.endsWith('_HCM');
      if (hasHCM && isNameForHCM) {
        map[name.replaceFirst('_HCM', '')] = color;
        continue;
      }
      if (!hasHCM && !isNameForHCM) {
        map[name] = color;
      }
    }
    return map;
  }();

  late final Map<String, String>? highlightColorNames = highlightColors == null
      ? null
      : {
          for (final MapEntry(key: name, value: color)
              in highlightColors!.entries)
            color: name,
        };

  String getNonHCMColor(String color) {
    final parsed = _parsedHighlightColors;
    if (parsed == null) {
      return color;
    }
    final colorName = highlightColorNames?[color];
    return parsed[colorName] ?? color;
  }

  String getNonHCMColorName(String color) =>
      highlightColorNames?[color] ?? color;

  /// Set the current drawing session.
  void setCurrentDrawingSession(AnnotationEditorLayer? layer) {
    if (layer != null) {
      unselectAll();
      disableUserSelect(true);
    } else {
      disableUserSelect(false);
    }
    _currentDrawingSession = layer;
  }

  void setMainHighlightColorPicker(ColorPicker? colorPicker) {
    _mainHighlightColorPicker = colorPicker;
  }

  void editAltText(AnnotationEditor editor, [bool firstTime = false]) {
    _altTextManager?.editAltText(this, editor, firstTime);
  }

  bool hasCommentManager() => _commentManager != null;

  void editComment(
    AnnotationEditor editor,
    double posX,
    double posY,
    CommentDialogOptions options,
  ) {
    _commentManager?.showDialog(this, editor, posX, posY, options);
  }

  void selectComment(int pageIndex, String uid) {
    final layer = _allLayers[pageIndex];
    final editor = layer?.getEditorByUID(uid);
    editor?.toggleComment(/* isSelected */ true, /* visibility */ true);
  }

  void updateComment(AnnotationEditor editor) {
    _commentManager?.updateComment(editor.getData());
  }

  void updatePopupColor(AnnotationEditor editor) {
    _commentManager?.updatePopupColor(editor);
  }

  void removeComment(AnnotationEditor editor) {
    _commentManager?.removeComments([editor.uid]);
  }

  /// Delete a comment from an editor with undo support.
  /// [savedData] is the comment data to save for undo.
  void deleteComment(AnnotationEditor editor, EditorCommentData savedData) {
    void undo() {
      editor.restoreComment(savedData);
    }

    void cmd() {
      editorUndoBar?.show(undo, 'comment');
      toggleComment(/* editor = */ null);
      editor.setComment(null);
    }

    addCommands(cmd: cmd, undo: undo, mustExec: true);
  }

  void toggleComment(
    AnnotationEditor? editor, [
    bool? isSelected,
    bool? visibility,
  ]) {
    _commentManager?.toggleCommentPopup(editor, isSelected, visibility);
  }

  String? makeCommentColor(List<int>? color, double? opacity) {
    if (color == null) {
      return null;
    }
    return _commentManager?.makeCommentColor(color, opacity);
  }

  web.HTMLElement? getCommentDialogElement() => _commentManager?.dialogElement;

  Future<void> waitForEditorsRendered(int pageNumber) async {
    if (_allLayers.containsKey(pageNumber - 1)) {
      return;
    }
    final completer = Completer<void>();
    late final EditorEventListener onEditorsRendered;
    onEditorsRendered = (Object? evt) {
      if (_eventNum(evt, 'pageNumber') == pageNumber) {
        eventBus.internalOff('editorsrendered', onEditorsRendered);
        completer.complete();
      }
    };
    eventBus.internalOn('editorsrendered', onEditorsRendered, external: true);
    await completer.future;
  }

  void getSignature(AnnotationEditor editor) {
    _signatureManager?.getSignature(uiManager: this, editor: editor);
  }

  EditorSignatureManager? get signatureManager => _signatureManager;

  void switchToMode(int mode, void Function() callback) {
    // Switching to a mode can be asynchronous.
    eventBus.internalOn(
      'annotationeditormodechanged',
      (_) => callback(),
      external: true,
      once: true,
      signal: signal,
    );
    eventBus.dispatch('showannotationeditorui', {
      'source': this,
      'mode': mode,
    });
  }

  void setPreference(String name, Object? value) {
    eventBus.dispatch('setpreference', {
      'source': this,
      'name': name,
      'value': value,
    });
  }

  void onSetPreference(String name, Object? value) {
    switch (name) {
      case 'enableNewAltTextWhenAddingImage':
        _enableNewAltTextWhenAddingImage = value == true;
    }
  }

  void onPageChanging(int pageNumber) {
    _currentPageIndex = pageNumber - 1;
  }

  void deletePage(int id) {
    for (final editor in getEditors(id).toList()) {
      editor.remove();
    }
    _allLayers.remove(id);
    if (_currentPageIndex == id) {
      _currentPageIndex = 0;
    }
  }

  void focusMainContainer() {
    _container.focus();
  }

  AnnotationEditorLayer? findParent(double x, double y) {
    for (final layer in _allLayers.values) {
      final rect = layer.div!.getBoundingClientRect();
      final layerX = rect.x, layerY = rect.y;
      if (x >= layerX &&
          x <= layerX + rect.width &&
          y >= layerY &&
          y <= layerY + rect.height) {
        return layer;
      }
    }
    return null;
  }

  void disableUserSelect([bool value = false]) {
    _viewer.classList.toggle('noUserSelect', value);
  }

  void addShouldRescale(AnnotationEditor editor) {
    _editorsToRescale.add(editor);
  }

  void removeShouldRescale(AnnotationEditor editor) {
    _editorsToRescale.remove(editor);
  }

  void onScaleChanging(double scale) {
    commitOrRemove();
    viewParameters.realScale = scale * PixelsPerInch.PDF_TO_CSS_UNITS;
    for (final editor in _editorsToRescale.toList()) {
      editor.onScaleChanging();
    }
    _currentDrawingSession?.onScaleChanging();
  }

  void onRotationChanging(int pagesRotation) {
    commitOrRemove();
    viewParameters.rotation = pagesRotation;
  }

  web.Element? _getAnchorElementForSelection(web.Selection selection) {
    final anchorNode = selection.anchorNode;
    if (anchorNode == null) {
      return null;
    }
    return anchorNode.nodeType == web.Node.TEXT_NODE
        ? anchorNode.parentElement
        : anchorNode as web.Element;
  }

  AnnotationEditorLayer? _getLayerForTextLayer(web.Element? textLayer) {
    final layer = currentLayer;
    if (layer != null && layer.hasTextLayer(textLayer)) {
      return layer;
    }
    for (final layer in _allLayers.values) {
      if (layer.hasTextLayer(textLayer)) {
        return layer;
      }
    }
    return null;
  }

  void highlightSelection([
    String methodOfCreation = '',
    bool comment = false,
  ]) {
    final selection = web.document.getSelection();
    if (selection == null || selection.isCollapsed) {
      return;
    }
    final anchorNode = selection.anchorNode;
    final anchorOffset = selection.anchorOffset;
    final focusNode = selection.focusNode;
    final focusOffset = selection.focusOffset;
    final text = _selectionText(selection);
    final anchorElement = _getAnchorElementForSelection(selection);
    final textLayer = anchorElement?.closest('.textLayer');
    final boxes = getSelectionBoxes(textLayer);
    if (boxes == null) {
      return;
    }
    selection.empty();

    final layer = _getLayerForTextLayer(textLayer);
    final isNoneMode = _mode == AnnotationEditorType.none;
    void callback() {
      final editor = layer?.createAndAddNewEditor(
        offsetX: 0,
        offsetY: 0,
        isCentered: false,
        data: {
          'methodOfCreation': methodOfCreation,
          'boxes': boxes,
          'anchorNode': anchorNode,
          'anchorOffset': anchorOffset,
          'focusNode': focusNode,
          'focusOffset': focusOffset,
          'text': text,
        },
      );
      if (isNoneMode) {
        showAllEditors('highlight', true, /* updateButton = */ true);
      }
      if (comment) {
        editor?.editComment();
      }
    }

    if (isNoneMode) {
      switchToMode(AnnotationEditorType.highlight, callback);
      return;
    }
    callback();
  }

  static String _selectionText(web.Selection selection) =>
      (selection as JSObject).callMethod<JSString>('toString'.toJS).toDart;

  void commentSelection([String methodOfCreation = '']) {
    highlightSelection(methodOfCreation, /* comment */ true);
  }

  void _beforeUnload(web.Event e) {
    commitOrRemove();
    currentLayer?.endDrawingSession(/* isAborted = */ false);
  }

  void _displayFloatingToolbar() {
    final selection = web.document.getSelection();
    if (selection == null || selection.isCollapsed) {
      return;
    }
    final anchorElement = _getAnchorElementForSelection(selection);
    final textLayer = anchorElement?.closest('.textLayer');
    final boxes = getSelectionBoxes(textLayer);
    if (boxes == null) {
      return;
    }
    (_floatingToolbar ??= FloatingToolbar(this))
        .show(textLayer!, boxes, direction == 'ltr');
  }

  /// Some annotations may have been modified in the annotation layer
  /// (e.g. comments added or modified).
  /// So this function retrieves the data from the storage and removes
  /// them from the storage in order to be able to save them later.
  Object? getAndRemoveDataFromAnnotationStorage(String annotationId) {
    final storage = _annotationStorage;
    if (storage == null) {
      return null;
    }
    final key = '$annotationEditorPrefix$annotationId';
    final Object? storedValue = storage.getRawValue(key);
    if (storedValue != null) {
      storage.remove(key);
    }
    return storedValue;
  }

  /// Add an editor in the annotation storage.
  void addToAnnotationStorage(AnnotationEditor editor) {
    final storage = _annotationStorage;
    if (!editor.isEmpty() && storage != null && !storage.has(editor.id)) {
      storage.setValue(editor.id, editor);
    }
  }

  void a11yAlert(String messageId, [Map<String, Object?>? args]) {
    final viewerAlert = _viewerAlert;
    if (viewerAlert == null) {
      return;
    }
    viewerAlert.setAttribute('data-l10n-id', messageId);
    if (args != null) {
      viewerAlert.setAttribute('data-l10n-args', jsonEncode(args));
    } else {
      viewerAlert.removeAttribute('data-l10n-args');
    }
  }

  void _selectionChange(web.Event _) {
    final selection = web.document.getSelection();
    if (selection == null || selection.isCollapsed) {
      if (_selectedTextNode != null) {
        _floatingToolbar?.hide();
        _selectedTextNode = null;
        _dispatchUpdateStates({'hasSelectedText': false});
      }
      return;
    }
    final anchorNode = selection.anchorNode;
    if (anchorNode == _selectedTextNode) {
      return;
    }

    final anchorElement = _getAnchorElementForSelection(selection);
    final textLayer = anchorElement?.closest('.textLayer');
    if (textLayer == null) {
      if (_selectedTextNode != null) {
        _floatingToolbar?.hide();
        _selectedTextNode = null;
        _dispatchUpdateStates({'hasSelectedText': false});
      }
      return;
    }

    _floatingToolbar?.hide();
    _selectedTextNode = anchorNode;
    _dispatchUpdateStates({'hasSelectedText': true});

    if (_mode != AnnotationEditorType.highlight &&
        _mode != AnnotationEditorType.none) {
      return;
    }

    if (_mode == AnnotationEditorType.highlight) {
      showAllEditors('highlight', true, /* updateButton = */ true);
    }

    _highlightWhenShiftUp = isShiftKeyDown;
    if (!isShiftKeyDown) {
      final activeLayer = _mode == AnnotationEditorType.highlight
          ? _getLayerForTextLayer(textLayer)
          : null;
      activeLayer?.toggleDrawing();

      if (_isPointerDown) {
        final ac = web.AbortController();
        final signal = combinedSignal(ac);

        void pointerup(web.Event e) {
          if (e.type == 'pointerup' && (e as web.PointerEvent).button != 0) {
            // Do nothing on right click.
            return;
          }
          ac.abort();
          activeLayer?.toggleDrawing(true);
          if (e.type == 'pointerup') {
            _onSelectEnd('main_toolbar');
          }
        }

        addDomListener(web.window, 'pointerup', pointerup, signal: signal);
        addDomListener(web.window, 'blur', pointerup, signal: signal);
      } else {
        // Here neither the shift key nor the pointer is down and we've
        // something in the selection: we can be in the case where the user is
        // using a screen reader (see bug 1976597).
        activeLayer?.toggleDrawing(true);
        _onSelectEnd('main_toolbar');
      }
    }
  }

  void _onSelectEnd([String methodOfCreation = '']) {
    if (_mode == AnnotationEditorType.highlight) {
      highlightSelection(methodOfCreation);
    } else if (_enableHighlightFloatingButton) {
      _displayFloatingToolbar();
    }
  }

  void _addSelectionListener() {
    addDomListener(
      web.document,
      'selectionchange',
      _selectionChange,
      signal: signal,
    );
  }

  void _addFocusManager() {
    if (_focusManagerAC != null) {
      return;
    }
    final ac = _focusManagerAC = web.AbortController();
    final signal = combinedSignal(ac);

    addDomListener(web.window, 'focus', (_) => focus(), signal: signal);
    addDomListener(web.window, 'blur', (_) => blur(), signal: signal);
  }

  void _removeFocusManager() {
    _focusManagerAC?.abort();
    _focusManagerAC = null;
  }

  void blur() {
    isShiftKeyDown = false;
    if (_highlightWhenShiftUp) {
      _highlightWhenShiftUp = false;
      _onSelectEnd('main_toolbar');
    }
    if (!hasSelection) {
      return;
    }
    // When several editors are selected and the window loses focus, we want to
    // keep the last active element in order to be able to focus it again when
    // the window gets the focus back but we don't want to trigger any focus
    // callbacks else only one editor will be selected.
    final activeElement = web.document.activeElement;
    for (final editor in _selectedEditors) {
      if (activeElement != null &&
          (editor.div?.contains(activeElement) ?? false)) {
        _lastActiveElement = (editor, activeElement as web.HTMLElement);
        editor.focusEventsAllowed = false;
        break;
      }
    }
  }

  void focus() {
    final last = _lastActiveElement;
    if (last == null) {
      return;
    }
    final (lastEditor, lastActiveElement) = last;
    _lastActiveElement = null;
    addDomListener(
      lastActiveElement,
      'focusin',
      (_) {
        lastEditor.focusEventsAllowed = true;
      },
      once: true,
      signal: signal,
    );
    lastActiveElement.focus();
  }

  void _addKeyboardManager() {
    if (_keyboardManagerAC != null) {
      return;
    }
    final ac = _keyboardManagerAC = web.AbortController();
    final signal = combinedSignal(ac);

    // The keyboard events are caught at the container level in order to be able
    // to execute some callbacks even if the current page doesn't have focus.
    addDomListener(
      web.window,
      'keydown',
      (e) => keydown(e as web.KeyboardEvent),
      signal: signal,
    );
    addDomListener(
      web.window,
      'keyup',
      (e) => keyup(e as web.KeyboardEvent),
      signal: signal,
    );
  }

  void _removeKeyboardManager() {
    _keyboardManagerAC?.abort();
    _keyboardManagerAC = null;
  }

  void _addCopyPasteListeners() {
    if (_copyPasteAC != null) {
      return;
    }
    final ac = _copyPasteAC = web.AbortController();
    final signal = combinedSignal(ac);

    addDomListener(
      web.document,
      'copy',
      (e) => copy(e as web.ClipboardEvent),
      signal: signal,
    );
    addDomListener(
      web.document,
      'cut',
      (e) => cut(e as web.ClipboardEvent),
      signal: signal,
    );
    addDomListener(
      web.document,
      'paste',
      (e) => paste(e as web.ClipboardEvent),
      signal: signal,
    );
  }

  void _removeCopyPasteListeners() {
    _copyPasteAC?.abort();
    _copyPasteAC = null;
  }

  void _addDragAndDropListeners() {
    addDomListener(
      web.document,
      'dragover',
      (e) => dragOver(e as web.DragEvent),
      signal: signal,
    );
    addDomListener(
      web.document,
      'drop',
      (e) => drop(e as web.DragEvent),
      signal: signal,
    );
  }

  void addEditListeners() {
    _addKeyboardManager();
    setEditingState(true);
  }

  void removeEditListeners() {
    _removeKeyboardManager();
    setEditingState(false);
  }

  static List<web.DataTransferItem> _items(web.DataTransfer? dataTransfer) {
    final items = dataTransfer?.items;
    if (items == null) {
      return const [];
    }
    return [for (var i = 0; i < items.length; i++) items[i]];
  }

  void dragOver(web.DragEvent event) {
    for (final item in _items(event.dataTransfer)) {
      for (final editorType
          in _editorTypes ?? const <AnnotationEditorClass>[]) {
        if (editorType.isHandlingMimeForPasting(item.type)) {
          event.dataTransfer!.dropEffect = 'copy';
          event.preventDefault();
          return;
        }
      }
    }
  }

  /// Drop callback.
  void drop(web.DragEvent event) {
    for (final item in _items(event.dataTransfer)) {
      for (final editorType
          in _editorTypes ?? const <AnnotationEditorClass>[]) {
        if (editorType.isHandlingMimeForPasting(item.type)) {
          editorType.paste(item, currentLayer!);
          event.preventDefault();
          return;
        }
      }
    }
  }

  /// Serialize the selected editors for the clipboard (the payload of the
  /// `application/pdfjs` clipboard entry), or `null` if there's nothing to
  /// copy.
  String? serializeSelectedEditorsForCopy() {
    final editors = <Map<String, Object?>>[];
    for (final editor in _selectedEditors) {
      final serialized = editor.serialize(isForCopying: true);
      if (serialized != null) {
        editors.add(serialized);
      }
    }
    if (editors.isEmpty) {
      return null;
    }
    return jsonEncode(_withoutNonFinite(editors),
        toEncodable: _toJsonEncodable);
  }

  /// Like `JSON.stringify`, `NaN` and `±Infinity` (e.g. the missing control
  /// points of the ink lines) are serialized as `null`.
  static Object? _withoutNonFinite(Object? value) {
    if (value is double && !value.isFinite) {
      return null;
    }
    if (value is List) {
      if (value is List<double> && value.every((v) => v.isFinite)) {
        return value;
      }
      return [for (final v in value) _withoutNonFinite(v)];
    }
    if (value is Map) {
      return {
        for (final MapEntry(:key, value: v) in value.entries)
          key: _withoutNonFinite(v),
      };
    }
    return value;
  }

  static Object? _toJsonEncodable(Object? value) {
    if (value is DateTime) {
      return value.toIso8601String();
    }
    if (value is Set) {
      return value.toList();
    }
    if (value is EditorJsonEncodable) {
      return value.toJson();
    }
    throw UnsupportedError('Cannot serialize ${value.runtimeType}');
  }

  /// Copy callback.
  void copy(web.ClipboardEvent event) {
    event.preventDefault();

    // An editor is being edited so just commit it.
    _activeEditor?.commitOrRemove();

    if (!hasSelection) {
      return;
    }

    final data = serializeSelectedEditorsForCopy();
    if (data == null) {
      return;
    }

    event.clipboardData?.setData('application/pdfjs', data);
  }

  /// Cut callback.
  void cut(web.ClipboardEvent event) {
    copy(event);
    delete();
  }

  /// Paste callback.
  Future<void> paste(web.ClipboardEvent event) async {
    event.preventDefault();
    final clipboardData = event.clipboardData;
    for (final item in _items(clipboardData)) {
      for (final editorType
          in _editorTypes ?? const <AnnotationEditorClass>[]) {
        if (editorType.isHandlingMimeForPasting(item.type)) {
          editorType.paste(item, currentLayer!);
          return;
        }
      }
    }

    final data = clipboardData?.getData('application/pdfjs') ?? '';
    if (data.isEmpty) {
      return;
    }
    await pasteSerializedEditors(data);
  }

  /// Paste some editors serialized by [serializeSelectedEditorsForCopy]
  /// (second half of upstream's `paste`).
  Future<void> pasteSerializedEditors(String rawData) async {
    Object? data;
    try {
      data = jsonDecode(rawData);
    } catch (ex) {
      warn('paste: "$ex".');
      return;
    }

    if (data is! List) {
      return;
    }

    unselectAll();
    final layer = currentLayer;
    if (layer == null) {
      return;
    }

    try {
      final newEditors = <AnnotationEditor>[];
      for (final editor in data) {
        if (editor is! Map) {
          return;
        }
        final deserializedEditor =
            await layer.deserialize(Map<String, Object?>.from(editor));
        if (deserializedEditor == null) {
          return;
        }
        newEditors.add(deserializedEditor);
      }

      void cmd() {
        for (final editor in newEditors) {
          _addEditorToLayer(editor);
        }
        _selectEditors(newEditors);
      }

      void undo() {
        for (final editor in newEditors) {
          editor.remove();
        }
      }

      addCommands(cmd: cmd, undo: undo, mustExec: true);
    } catch (ex) {
      warn('paste: "$ex".');
    }
  }

  /// Keydown callback.
  void keydown(web.KeyboardEvent event) {
    if (!isShiftKeyDown && event.key == 'Shift') {
      isShiftKeyDown = true;
    }
    if (_mode != AnnotationEditorType.none && !isEditorHandlingKeyboard) {
      AnnotationEditorUIManager.keyboardManager.exec(this, event);
    }
  }

  /// Keyup callback.
  void keyup(web.KeyboardEvent event) {
    if (isShiftKeyDown && event.key == 'Shift') {
      isShiftKeyDown = false;
      if (_highlightWhenShiftUp) {
        _highlightWhenShiftUp = false;
        _onSelectEnd('main_toolbar');
      }
    }
  }

  /// Execute an action for a given name.
  /// For example, the user can click on the "Undo" entry in the context menu
  /// and it'll trigger the undo action.
  void onEditingAction(String name) {
    switch (name) {
      case 'undo':
        undo();
      case 'redo':
        redo();
      case 'delete':
        delete();
      case 'selectAll':
        selectAll();
      case 'highlightSelection':
        highlightSelection('context_menu');
      case 'commentSelection':
        commentSelection('context_menu');
    }
  }

  void updatePageIndex(int oldPageIndex, int newPageIndex) {
    for (final editor in getEditors(oldPageIndex).toList()) {
      editor.pageIndex = newPageIndex;
    }
    final layer = _savedAllLayers?[oldPageIndex];
    if (layer != null) {
      layer.pageIndex = newPageIndex;
      _allLayers[newPageIndex] = layer;
      if (_isEnabled) {
        layer.enable();
      } else {
        layer.disable();
      }
    }
  }

  void startUpdatePages() {
    _savedAllLayers = Map.of(_allLayers);
    _allLayers.clear();
  }

  void endUpdatePages() {
    _savedAllLayers = null;
  }

  void clonePage(int pageIndex, int newPageIndex) {
    for (final editor in getEditors(pageIndex).toList()) {
      final serialized = editor.serialize(
        isForCopying: editor.mode != AnnotationEditorType.highlight,
      );
      if (serialized == null) {
        continue;
      }
      serialized['pageIndex'] = newPageIndex;
      final id = serialized['id'] = getId();
      serialized['isClone'] = true;
      serialized.remove('popupRef');
      _annotationStorage?.setValue(id, serialized);
    }
  }

  Future<void> findClonesForPage(AnnotationEditorLayer layer) async {
    final storage = _annotationStorage;
    if (storage == null) {
      return;
    }
    final futures = <Future<void>>[];
    final pageIndex = layer.pageIndex;
    // Only the serialized clones created by `clonePage` are handled: they're
    // the only entries having an `isClone` flag in the storage.
    for (final MapEntry(key: id, value: value) in storage.entries.toList()) {
      if (value is Map &&
          value['pageIndex'] == pageIndex &&
          value['isClone'] == true) {
        storage.remove(id);
        futures.add(
          layer
              .deserialize(Map<String, Object?>.from(value))
              .then((deserializedEditor) {
            if (deserializedEditor != null) {
              deserializedEditor.isClone = true;
              layer.addOrRebuild(deserializedEditor);
            }
          }),
        );
      }
    }
    await Future.wait(futures);
  }

  /// Update the different possible states of this manager, e.g. is there
  /// something to undo, redo, ...
  void _dispatchUpdateStates(Map<String, bool> details) {
    final hasChanged = details.entries.any(
      (entry) => _previousStates[entry.key] != entry.value,
    );

    if (hasChanged) {
      _previousStates.addAll(details);
      eventBus.dispatch('editingstateschanged', {
        'source': this,
        'details': Map<String, bool>.of(_previousStates),
      });
      // We could listen on our own event but it sounds like a bit weird and
      // it's a way to simpler to handle that stuff here instead of having to
      // add something in every place where an editor can be unselected.
      if (_mode == AnnotationEditorType.highlight &&
          details['hasSelectedEditor'] == false) {
        _dispatchUpdateUI([
          const MapEntry(AnnotationEditorParamsType.highlightFree, true),
        ]);
      }
    }
  }

  /// The last dispatched editing states (`isEditing`, `isEmpty`,
  /// `hasSomethingToUndo`, `hasSomethingToRedo`, `hasSelectedEditor`,
  /// `hasSelectedText`).
  Map<String, bool> get editingStates => Map.unmodifiable(_previousStates);

  void _dispatchUpdateUI(List<MapEntry<int, Object?>> details) {
    eventBus.dispatch('annotationeditorparamschanged', {
      'source': this,
      'details': details,
    });
  }

  /// Set the editing state.
  /// It can be useful to temporarily disable it when the user is editing a
  /// FreeText annotation.
  void setEditingState(bool isEditing) {
    if (isEditing) {
      _addFocusManager();
      _addCopyPasteListeners();
      _dispatchUpdateStates({
        'isEditing': _mode != AnnotationEditorType.none,
        'isEmpty': _isEmpty(),
        'hasSomethingToUndo': _commandManager.hasSomethingToUndo(),
        'hasSomethingToRedo': _commandManager.hasSomethingToRedo(),
        'hasSelectedEditor': false,
      });
    } else {
      _removeFocusManager();
      _removeCopyPasteListeners();
      _dispatchUpdateStates({'isEditing': false});
      disableUserSelect(false);
    }
  }

  void registerEditorTypes(List<AnnotationEditorClass> types) {
    if (_editorTypes != null) {
      return;
    }
    _editorTypes = types;
    for (final editorType in types) {
      _dispatchUpdateUI(editorType.defaultPropertiesToUpdate);
    }
  }

  /// Get an id.
  String getId() => _idManager.id;

  AnnotationEditorLayer? get currentLayer => _allLayers[_currentPageIndex];

  AnnotationEditorLayer? getLayer(int pageIndex) => _allLayers[pageIndex];

  int get currentPageIndex => _currentPageIndex;

  /// Add a new layer for a page which will contains the editors.
  void addLayer(AnnotationEditorLayer layer) {
    _allLayers[layer.pageIndex] = layer;
    if (_isEnabled) {
      layer.enable();
    } else {
      layer.disable();
    }
  }

  /// Remove a layer.
  void removeLayer(AnnotationEditorLayer layer) {
    _allLayers.remove(layer.pageIndex);
  }

  /// Change the editor mode (None, FreeText, Ink, ...)
  ///
  /// [isFromUser] is true if the mode change is due to a user action.
  /// [isFromKeyboard] is true if the mode change is due to a keyboard action.
  /// [mustEnterInEditMode] is true if the editor must enter in edit mode.
  /// [editComment] is true if the mode change is due to a comment edit.
  Future<void> updateMode(
    int mode, {
    String? editId,
    bool isFromUser = false,
    bool isFromKeyboard = false,
    bool mustEnterInEditMode = false,
    bool editComment = false,
  }) async {
    if (_mode == mode) {
      return;
    }

    final pending = _updateModeCapability;
    if (pending != null) {
      await pending.future;
      if (_updateModeCapability == null) {
        // This ui manager has been destroyed.
        return;
      }
    }

    final capability = _updateModeCapability = Completer<void>();
    void resolve() {
      if (!capability.isCompleted) {
        capability.complete();
      }
    }

    _currentDrawingSession?.commitOrRemove();

    if (_mode == AnnotationEditorType.popup) {
      _commentManager?.hideSidebar();
    }
    _commentManager?.destroyPopup();

    _mode = mode;
    if (mode == AnnotationEditorType.none) {
      setEditingState(false);
      _disableAll();
      for (final editor in _allEditors.values.toList()) {
        editor.hideStandaloneCommentButton();
      }

      editorUndoBar?.hide();
      toggleComment(/* editor = */ null);

      resolve();
      return;
    }

    for (final editor in _allEditors.values.toList()) {
      editor.addStandaloneCommentButton();
    }

    if (mode == AnnotationEditorType.signature) {
      await _signatureManager?.loadSignatures();
    }

    if (isFromUser) {
      // reinitialize the pointer type when the mode is changed by the user
      CurrentPointers.clearPointerType();
    }

    setEditingState(true);
    await _enableAll();
    unselectAll();
    for (final layer in _allLayers.values.toList()) {
      layer.updateMode(mode);
    }

    if (mode == AnnotationEditorType.popup) {
      _allEditableAnnotations ??= await _pdfDocument?.getAnnotationsByType({
        for (final editorClass in _editorTypes ?? <AnnotationEditorClass>[])
          editorClass.editorType,
      });
      final elementIds = <String>{};
      final allComments = <Map<String, Object?>>[];
      for (final editor in _allEditors.values) {
        final annotationElementId = editor.annotationElementId;
        if (annotationElementId != null) {
          elementIds.add(annotationElementId);
        }
        if (editor.hasComment && !editor.deleted) {
          allComments.add(editor.getData());
        }
      }
      for (final annotation
          in _allEditableAnnotations ?? const <Map<String, Object?>>[]) {
        final id = annotation['id'];
        final popupRef = annotation['popupRef'];
        final contentsObj = annotation['contentsObj'];
        final str = contentsObj is Map ? contentsObj['str'] : null;
        if (popupRef != null &&
            popupRef != '' &&
            str is String &&
            str.isNotEmpty &&
            !elementIds.contains(id) &&
            !_deletedAnnotationsElementIds.contains(id)) {
          // The annotation exists in the PDF and has a comment but there
          // is no editor for it (anymore).
          allComments.add(annotation);
        }
      }
      _commentManager?.showSidebar(allComments);
    }

    if (editId == null) {
      if (isFromKeyboard) {
        addNewEditorFromKeyboard();
      }

      resolve();
      return;
    }

    for (final editor in _allEditors.values.toList()) {
      if (editor.uid == editId) {
        setSelected(editor);
        if (editComment) {
          editor.editComment();
        } else if (mustEnterInEditMode) {
          editor.enterInEditMode();
        } else {
          editor.focus();
        }
      } else {
        editor.unselect();
      }
    }

    resolve();
  }

  void addNewEditorFromKeyboard() {
    final layer = currentLayer;
    if (layer != null && layer.canCreateNewEmptyEditor()) {
      layer.addNewEditor();
    }
  }

  /// Update the toolbar if it's required to reflect the tool currently used.
  void updateToolbar({required int mode, String? editId}) {
    if (mode == _mode) {
      return;
    }
    eventBus.dispatch('switchannotationeditormode', {
      'source': this,
      'mode': mode,
      if (editId != null) 'editId': editId,
    });
  }

  /// Update a parameter in the current editor or globally.
  void updateParams(int type, Object? value) {
    final editorTypes = _editorTypes;
    if (editorTypes == null) {
      return;
    }

    switch (type) {
      case AnnotationEditorParamsType.create:
        currentLayer?.addNewEditor(
          value is Map ? Map<String, Object?>.from(value) : const {},
        );
        return;
      case AnnotationEditorParamsType.highlightShowAll:
        eventBus.dispatch('reporttelemetry', {
          'source': this,
          'details': {
            'type': 'editing',
            'data': {
              'type': 'highlight',
              'action': 'toggle_visibility',
            },
          },
        });
        (_showAllStates ??= {})[type] = value == true;
        showAllEditors('highlight', value == true);
    }

    if (hasSelection) {
      for (final editor in _selectedEditors.toList()) {
        editor.updateParams(type, value);
      }
    } else {
      for (final editorType in editorTypes) {
        editorType.updateDefaultParams(type, value);
      }
    }
  }

  void showAllEditors(String type, bool visible, [bool updateButton = false]) {
    for (final editor in _allEditors.values) {
      if (editor.editorType == type) {
        editor.show(visible);
      }
    }
    final state =
        _showAllStates?[AnnotationEditorParamsType.highlightShowAll] ?? true;
    if (state != visible) {
      _dispatchUpdateUI([
        MapEntry(AnnotationEditorParamsType.highlightShowAll, visible),
      ]);
    }
  }

  void enableWaiting([bool mustWait = false]) {
    if (_isWaiting == mustWait) {
      return;
    }
    _isWaiting = mustWait;
    for (final layer in _allLayers.values) {
      if (mustWait) {
        layer.disableClick();
      } else {
        layer.enableClick();
      }
      layer.div?.classList.toggle('waiting', mustWait);
    }
  }

  /// Enable all the layers.
  Future<void> _enableAll() async {
    if (!_isEnabled) {
      _isEnabled = true;
      final futures = <Future<void>>[];
      for (final layer in _allLayers.values.toList()) {
        futures.add(layer.enable());
      }
      await Future.wait(futures);
      for (final editor in _allEditors.values.toList()) {
        editor.enable();
      }
    }
  }

  /// Disable all the layers.
  void _disableAll() {
    unselectAll();
    if (_isEnabled) {
      _isEnabled = false;
      for (final layer in _allLayers.values.toList()) {
        layer.disable();
      }
      for (final editor in _allEditors.values.toList()) {
        editor.disable();
      }
    }
  }

  /// Get all the editors belonging to a given page.
  Iterable<AnnotationEditor> getEditors(int pageIndex) sync* {
    for (final editor in _allEditors.values) {
      if (editor.pageIndex == pageIndex) {
        yield editor;
      }
    }
  }

  /// Get an editor with the given id.
  AnnotationEditor? getEditor(String id) => _allEditors[id];

  /// Add a new editor.
  void addEditor(AnnotationEditor editor) {
    _allEditors[editor.id] = editor;
  }

  /// Remove an editor.
  void removeEditor(AnnotationEditor editor) {
    final activeElement = web.document.activeElement;
    if (activeElement != null &&
        (editor.div?.contains(activeElement) ?? false)) {
      _focusMainContainerTimeoutId?.cancel();
      _focusMainContainerTimeoutId = Timer(Duration.zero, () {
        // When the div is removed from DOM the focus can move on the
        // document.body, so we need to move it back to the main container.
        focusMainContainer();
        _focusMainContainerTimeoutId = null;
      });
    }
    _allEditors.remove(editor.id);
    final annotationElementId = editor.annotationElementId;
    if (annotationElementId != null) {
      _missingCanvases?.remove(annotationElementId);
    }
    unselect(editor);
    if (annotationElementId == null ||
        !_deletedAnnotationsElementIds.contains(annotationElementId)) {
      _annotationStorage?.remove(editor.id);
    }
  }

  /// The annotation element with the given id has been deleted.
  void addDeletedAnnotationElement(AnnotationEditor editor) {
    _deletedAnnotationsElementIds.add(editor.annotationElementId!);
    addChangedExistingAnnotation(editor);
    editor.deleted = true;
  }

  /// Check if the annotation element with the given id has been deleted.
  bool isDeletedAnnotationElement(String? annotationElementId) =>
      _deletedAnnotationsElementIds.contains(annotationElementId);

  /// The annotation element with the given id have been restored.
  void removeDeletedAnnotationElement(AnnotationEditor editor) {
    _deletedAnnotationsElementIds.remove(editor.annotationElementId);
    removeChangedExistingAnnotation(editor);
    editor.deleted = false;
  }

  /// Add an editor to the layer it belongs to or add it to the global map.
  void _addEditorToLayer(AnnotationEditor editor) {
    final layer = _allLayers[editor.pageIndex];
    if (layer != null) {
      layer.addOrRebuild(editor);
    } else {
      addEditor(editor);
      addToAnnotationStorage(editor);
    }
  }

  /// Set the given editor as the active one.
  void setActiveEditor(AnnotationEditor? editor) {
    if (_activeEditor == editor) {
      return;
    }

    _activeEditor = editor;
    if (editor != null) {
      _dispatchUpdateUI(editor.propertiesToUpdate);
    }
  }

  AnnotationEditor? get _lastSelectedEditor =>
      _selectedEditors.isEmpty ? null : _selectedEditors.last;

  /// Update the UI of the active editor.
  void updateUI(AnnotationEditor editor) {
    if (_lastSelectedEditor == editor) {
      _dispatchUpdateUI(editor.propertiesToUpdate);
    }
  }

  void updateUIForDefaultProperties(AnnotationEditorClass editorType) {
    _dispatchUpdateUI(editorType.defaultPropertiesToUpdate);
  }

  /// Add or remove an editor the current selection.
  void toggleSelected(AnnotationEditor editor) {
    if (_selectedEditors.contains(editor)) {
      _selectedEditors.remove(editor);
      editor.unselect();
      _dispatchUpdateStates({'hasSelectedEditor': hasSelection});
      return;
    }
    _selectedEditors.add(editor);
    editor.select();
    _dispatchUpdateUI(editor.propertiesToUpdate);
    _dispatchUpdateStates({'hasSelectedEditor': true});
  }

  /// Set the last selected editor.
  void setSelected(AnnotationEditor editor) {
    updateToolbar(mode: editor.mode, editId: editor.uid);

    _currentDrawingSession?.commitOrRemove();
    for (final ed in _selectedEditors.toList()) {
      if (ed != editor) {
        ed.unselect();
      }
    }
    _commentManager?.destroyPopup();
    _selectedEditors.clear();

    _selectedEditors.add(editor);
    editor.select();
    _dispatchUpdateUI(editor.propertiesToUpdate);
    _dispatchUpdateStates({'hasSelectedEditor': true});
  }

  /// Check if the editor is selected.
  bool isSelected(AnnotationEditor editor) => _selectedEditors.contains(editor);

  AnnotationEditor? get firstSelectedEditor =>
      _selectedEditors.isEmpty ? null : _selectedEditors.first;

  /// The selected editors, in selection order.
  Iterable<AnnotationEditor> get selectedEditors => _selectedEditors;

  /// Unselect an editor.
  void unselect(AnnotationEditor editor) {
    editor.unselect();
    _selectedEditors.remove(editor);
    _dispatchUpdateStates({'hasSelectedEditor': hasSelection});
  }

  bool get hasSelection => _selectedEditors.isNotEmpty;

  bool get isEnterHandled =>
      _selectedEditors.length == 1 && firstSelectedEditor!.isEnterHandled;

  /// Undo the last command.
  void undo() {
    _commandManager.undo();
    _dispatchUpdateStates({
      'hasSomethingToUndo': _commandManager.hasSomethingToUndo(),
      'hasSomethingToRedo': true,
      'isEmpty': _isEmpty(),
    });
    editorUndoBar?.hide();
  }

  /// Redo the last undoed command.
  void redo() {
    _commandManager.redo();
    _dispatchUpdateStates({
      'hasSomethingToUndo': true,
      'hasSomethingToRedo': _commandManager.hasSomethingToRedo(),
      'isEmpty': _isEmpty(),
    });
  }

  /// Add a command to execute (cmd) and another one to undo it.
  void addCommands({
    required void Function() cmd,
    required void Function() undo,
    void Function()? post,
    bool mustExec = false,
    Object? type,
    bool overwriteIfSameType = false,
    bool keepUndo = false,
  }) {
    _commandManager.add(
      cmd: cmd,
      undo: undo,
      post: post,
      mustExec: mustExec,
      type: type,
      overwriteIfSameType: overwriteIfSameType,
      keepUndo: keepUndo,
    );
    _dispatchUpdateStates({
      'hasSomethingToUndo': true,
      'hasSomethingToRedo': false,
      'isEmpty': _isEmpty(),
    });
  }

  void cleanUndoStack(Object? type) {
    _commandManager.cleanType(type);
  }

  bool _isEmpty() {
    if (_allEditors.isEmpty) {
      return true;
    }

    if (_allEditors.length == 1) {
      return _allEditors.values.first.isEmpty();
    }

    return false;
  }

  /// Delete the current editor or all.
  void delete() {
    commitOrRemove();
    final drawingEditor =
        currentLayer?.endDrawingSession(/* isAborted = */ true);
    if (!hasSelection && drawingEditor == null) {
      return;
    }

    final editors =
        drawingEditor != null ? [drawingEditor] : _selectedEditors.toList();
    late final void Function() undo;
    void cmd() {
      editorUndoBar?.show(
        undo,
        editors.length == 1 ? editors[0].editorType : editors.length,
      );
      for (final editor in editors) {
        editor.remove();
      }
    }

    undo = () {
      for (final editor in editors) {
        _addEditorToLayer(editor);
      }
    };

    addCommands(cmd: cmd, undo: undo, mustExec: true);
  }

  void commitOrRemove() {
    // An editor is being edited so just commit it.
    _activeEditor?.commitOrRemove();
  }

  bool hasSomethingToControl() => _activeEditor != null || hasSelection;

  /// Select the editors.
  void _selectEditors(Iterable<AnnotationEditor> editors) {
    for (final editor in _selectedEditors) {
      editor.unselect();
    }
    _selectedEditors.clear();
    for (final editor in editors) {
      if (editor.isEmpty()) {
        continue;
      }
      _selectedEditors.add(editor);
      editor.select();
    }
    _dispatchUpdateStates({'hasSelectedEditor': hasSelection});
  }

  /// Select all the editors.
  void selectAll() {
    for (final editor in _selectedEditors.toList()) {
      editor.commit();
    }
    _selectEditors(_allEditors.values.toList());
  }

  /// Unselect all the selected editors.
  void unselectAll() {
    final activeEditor = _activeEditor;
    if (activeEditor != null) {
      // An editor is being edited so just commit it.
      activeEditor.commitOrRemove();
      if (_mode != AnnotationEditorType.none) {
        // If the mode is NONE, we want to really unselect the editor, hence we
        // mustn't return here.
        return;
      }
    }

    if (_currentDrawingSession?.commitOrRemove() ?? false) {
      return;
    }

    _commentManager?.destroyPopup();

    if (!hasSelection) {
      return;
    }
    for (final editor in _selectedEditors.toList()) {
      editor.unselect();
    }
    _selectedEditors.clear();
    _dispatchUpdateStates({'hasSelectedEditor': false});
  }

  /// We don't want to have an undo/redo for each translation so we wait a bit
  /// before adding the command to the command manager.
  static const Duration translationTimeToWait = Duration(milliseconds: 1000);

  void translateSelectedEditors(double x, double y, [bool noCommit = false]) {
    if (!noCommit) {
      commitOrRemove();
    }
    if (!hasSelection) {
      return;
    }

    _translation[0] += x;
    _translation[1] += y;
    final totalX = _translation[0], totalY = _translation[1];
    final editors = _selectedEditors.toList();

    _translationTimeoutId?.cancel();

    _translationTimeoutId = Timer(translationTimeToWait, () {
      _translationTimeoutId = null;
      _translation[0] = _translation[1] = 0;

      addCommands(
        cmd: () {
          for (final editor in editors) {
            if (_allEditors.containsKey(editor.id)) {
              editor.translateInPage(totalX, totalY);
              editor.translationDone();
            }
          }
        },
        undo: () {
          for (final editor in editors) {
            if (_allEditors.containsKey(editor.id)) {
              editor.translateInPage(-totalX, -totalY);
              editor.translationDone();
            }
          }
        },
        mustExec: false,
      );
    });

    for (final editor in editors) {
      editor.translateInPage(x, y);
      editor.translationDone();
    }
  }

  /// Set up the drag session for moving the selected editors.
  void setUpDragSession() {
    // Note: don't use any references to the editor's parent which can be null
    // if the editor belongs to a destroyed page.
    if (!hasSelection) {
      return;
    }
    // Avoid to have spurious text selection in the text layer when dragging.
    disableUserSelect(true);
    final dragging = _draggingEditors = {};
    for (final editor in _selectedEditors) {
      dragging[editor] = _DragInfo(editor.x, editor.y, editor.pageIndex);
    }
  }

  /// Ends the drag session.
  /// Returns true if at least one editor has been moved.
  bool endDragSession() {
    final map = _draggingEditors;
    if (map == null) {
      return false;
    }
    disableUserSelect(false);
    _draggingEditors = null;
    var mustBeAddedInUndoStack = false;

    for (final MapEntry(key: editor, value: value) in map.entries) {
      final x = editor.x, y = editor.y, pageIndex = editor.pageIndex;
      value.newX = x;
      value.newY = y;
      value.newPageIndex = pageIndex;
      mustBeAddedInUndoStack = mustBeAddedInUndoStack ||
          x != value.savedX ||
          y != value.savedY ||
          pageIndex != value.savedPageIndex;
    }

    if (!mustBeAddedInUndoStack) {
      return false;
    }

    void move(AnnotationEditor editor, double x, double y, int pageIndex) {
      if (_allEditors.containsKey(editor.id)) {
        // The editor can be undone/redone on a page which is not visible (and
        // which potentially has no annotation editor layer), hence we need to
        // use the pageIndex instead of the parent.
        final parent = _allLayers[pageIndex];
        if (parent != null) {
          editor.setParentAndPosition(parent, x, y);
        } else {
          editor.pageIndex = pageIndex;
          editor.x = x;
          editor.y = y;
        }
      }
    }

    addCommands(
      cmd: () {
        for (final MapEntry(key: editor, value: info) in map.entries) {
          move(editor, info.newX, info.newY, info.newPageIndex);
        }
      },
      undo: () {
        for (final MapEntry(key: editor, value: info) in map.entries) {
          move(editor, info.savedX, info.savedY, info.savedPageIndex);
        }
      },
      mustExec: true,
    );

    return true;
  }

  /// Drag the set of selected editors.
  void dragSelectedEditors(double tx, double ty) {
    final dragging = _draggingEditors;
    if (dragging == null) {
      return;
    }
    for (final editor in dragging.keys.toList()) {
      editor.drag(tx, ty);
    }
  }

  /// Rebuild the editor (usually on undo/redo actions) on a potentially
  /// non-rendered page.
  void rebuild(AnnotationEditor editor) {
    final editorParent = editor.parent;
    if (editorParent == null) {
      final parent = getLayer(editor.pageIndex);
      if (parent != null) {
        parent.changeParent(editor);
        parent.addOrRebuild(editor);
      } else {
        addEditor(editor);
        addToAnnotationStorage(editor);
        editor.rebuild();
      }
    } else {
      editorParent.addOrRebuild(editor);
    }
  }

  bool get isEditorHandlingKeyboard =>
      (getActive()?.shouldGetKeyboardEvents() ?? false) ||
      (_selectedEditors.length == 1 &&
          firstSelectedEditor!.shouldGetKeyboardEvents());

  /// Is the current editor the one passed as argument?
  bool isActive(AnnotationEditor editor) => _activeEditor == editor;

  /// Get the current active editor.
  AnnotationEditor? getActive() => _activeEditor;

  /// Get the current editor mode.
  int getMode() => _mode;

  bool isEditingMode() => _mode != AnnotationEditorType.none;

  late final ImageManager imageManager = ImageManager();

  List<SelectionBox>? getSelectionBoxes(web.Element? textLayer) {
    if (textLayer == null) {
      return null;
    }
    final selection = web.document.getSelection();
    if (selection == null) {
      return null;
    }
    for (var i = 0, ii = selection.rangeCount; i < ii; i++) {
      if (!textLayer
          .contains(selection.getRangeAt(i).commonAncestorContainer)) {
        return null;
      }
    }

    final layerRect = textLayer.getBoundingClientRect();
    final layerX = layerRect.x,
        layerY = layerRect.y,
        parentWidth = layerRect.width,
        parentHeight = layerRect.height;

    // We must rotate the boxes because we want to have them in the non-rotated
    // page coordinates.
    final SelectionBox Function(double x, double y, double w, double h) rotator;
    switch (textLayer.getAttribute('data-main-rotation')) {
      case '90':
        rotator = (x, y, w, h) => SelectionBox(
              x: (y - layerY) / parentHeight,
              y: 1 - (x + w - layerX) / parentWidth,
              width: h / parentHeight,
              height: w / parentWidth,
            );
      case '180':
        rotator = (x, y, w, h) => SelectionBox(
              x: 1 - (x + w - layerX) / parentWidth,
              y: 1 - (y + h - layerY) / parentHeight,
              width: w / parentWidth,
              height: h / parentHeight,
            );
      case '270':
        rotator = (x, y, w, h) => SelectionBox(
              x: 1 - (y + h - layerY) / parentHeight,
              y: (x - layerX) / parentWidth,
              width: h / parentHeight,
              height: w / parentWidth,
            );
      default:
        rotator = (x, y, w, h) => SelectionBox(
              x: (x - layerX) / parentWidth,
              y: (y - layerY) / parentHeight,
              width: w / parentWidth,
              height: h / parentHeight,
            );
    }

    final boxes = <SelectionBox>[];
    for (var i = 0, ii = selection.rangeCount; i < ii; i++) {
      final range = selection.getRangeAt(i);
      if (range.collapsed) {
        continue;
      }
      final rects = range.getClientRects();
      for (var j = 0; j < rects.length; j++) {
        final rect = rects.item(j)!;
        if (rect.width == 0 || rect.height == 0) {
          continue;
        }
        boxes.add(rotator(rect.x, rect.y, rect.width, rect.height));
      }
    }
    return boxes.isEmpty ? null : boxes;
  }

  void addChangedExistingAnnotation(AnnotationEditor editor) {
    (_changedExistingAnnotations ??= {})[editor.annotationElementId!] =
        editor.id;
  }

  void removeChangedExistingAnnotation(AnnotationEditor editor) {
    _changedExistingAnnotations?.remove(editor.annotationElementId);
  }

  void renderAnnotationElement(EditableAnnotation annotation) {
    final editorId = _changedExistingAnnotations?[annotation.data['id']];
    if (editorId == null) {
      return;
    }
    final Object? editor = _annotationStorage?.getRawValue(editorId);
    if (editor is! AnnotationEditor) {
      return;
    }
    if (_mode == AnnotationEditorType.none && !editor.hasBeenModified) {
      return;
    }
    editor.renderAnnotationElement(annotation);
  }

  void setMissingCanvas(
    String annotationId,
    String annotationElementId,
    web.HTMLCanvasElement canvas,
  ) {
    final editor = _missingCanvases?[annotationId];
    if (editor == null) {
      return;
    }
    editor.setCanvas(annotationElementId, canvas);
    _missingCanvases!.remove(annotationId);
  }

  void addMissingCanvas(String annotationId, AnnotationEditor editor) {
    (_missingCanvases ??= {})[annotationId] = editor;
  }
}

/// Implemented by values which can be put in a serialized editor and copied
/// through the clipboard (JSON).
abstract interface class EditorJsonEncodable {
  Object? toJson();
}
