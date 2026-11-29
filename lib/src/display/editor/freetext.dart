// Copyright 2022 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of `src/display/editor/freetext.js`.
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../../shared/util.dart';
import 'annotation_editor_layer.dart';
import 'color_picker.dart';
import 'comment.dart';
import 'editor.dart';
import 'editor_delegates.dart';
import 'editor_utils.dart';
import 'toolbar.dart';
import 'tools.dart';

final RegExp _eolPattern = RegExp(r'\r\n?|\n');

/// Basic text editor in order to create a FreeTex annotation.
class FreeTextEditor extends AnnotationEditor {
  String _content = '';

  late final String _editorDivId = '$id-editor';

  web.AbortController? _editModeAC;

  double _fontSize;

  /// Upstream `_colorPicker`.
  BasicColorPicker? colorPicker;

  /// The div containing the text (upstream `editorDiv`).
  web.HTMLDivElement? editorDiv;

  /// The overlay used to drag the editor when it isn't edited.
  web.HTMLDivElement? overlayDiv;

  /// Upstream `static _freeTextDefaultContent`.
  static String freeTextDefaultContent = '';

  /// Upstream `static _internalPadding` (read from the
  /// `--freetext-padding` CSS variable).
  static double internalPadding = 0;

  /// Upstream `static _defaultColor`.
  static String? defaultColor;

  /// Upstream `static _defaultFontSize`.
  static double defaultFontSize = 10;

  static KeyboardManager<FreeTextEditor>? _keyboardManagerInstance;

  /// Upstream `static get _keyboardManager`.
  static KeyboardManager<FreeTextEditor> get keyboardManager =>
      _keyboardManagerInstance ??= _createKeyboardManager();

  static KeyboardManager<FreeTextEditor> _createKeyboardManager() {
    bool arrowChecker(FreeTextEditor self, web.KeyboardEvent _) =>
        self.isEmpty();

    KeyboardCallback<FreeTextEditor> translate(double x, double y) =>
        (self, _) => self.translateEmpty(x, y);

    const small = AnnotationEditorUIManager.translateSmall;
    const big = AnnotationEditorUIManager.translateBig;

    return KeyboardManager<FreeTextEditor>([
      // Commit the text in case the user use ctrl+s to save the document.
      // The event must bubble in order to be caught by the viewer.
      // See bug 1831574.
      KeyboardShortcut(
        ['ctrl+s', 'mac+meta+s', 'ctrl+p', 'mac+meta+p'],
        (self, _) => self.commitOrRemove(),
        bubbles: true,
      ),
      KeyboardShortcut(
        ['ctrl+Enter', 'mac+meta+Enter', 'Escape', 'mac+Escape'],
        (self, _) => self.commitOrRemove(),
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

  /// [params] may contain `color` (hex string) and `fontSize` in
  /// `params.extra`.
  FreeTextEditor(AnnotationEditorParameters params)
      : _fontSize = (params.extra['fontSize'] as num?)?.toDouble() ??
            FreeTextEditor.defaultFontSize,
        super(params.copyWith(name: 'freeTextEditor')) {
    color = params.extra['color'] as String? ??
        FreeTextEditor.defaultColor ??
        AnnotationEditor.defaultLineColor;
    if (_fontSize == 0) {
      // `params.fontSize || FreeTextEditor._defaultFontSize`.
      _fontSize = FreeTextEditor.defaultFontSize;
    }
    if (annotationElementId == null) {
      uiManager.a11yAlert('pdfjs-editor-freetext-added-alert');
    }
    canAddComment = false;
  }

  @override
  String get editorType => FreeTextEditorClass.instance.type;

  @override
  int get mode => FreeTextEditorClass.instance.editorType;

  /// The font size (in PDF units).
  double get fontSize => _fontSize;

  /// The text content of this editor.
  String get content => _content;

  @override
  void updateParams(int type, Object? value) {
    switch (type) {
      case AnnotationEditorParamsType.freetextSize:
        _updateFontSize((value as num).toDouble());
      case AnnotationEditorParamsType.freetextColor:
        _updateColor(value as String);
    }
  }

  @override
  List<MapEntry<int, Object?>> get propertiesToUpdate => [
        MapEntry(AnnotationEditorParamsType.freetextSize, _fontSize),
        MapEntry(AnnotationEditorParamsType.freetextColor, color),
      ];

  @override
  List<EditorToolbarButton>? get toolbarButtons {
    colorPicker ??= BasicColorPicker(this);
    return [('colorPicker', colorPicker)];
  }

  @override
  int? get colorType => AnnotationEditorParamsType.freetextColor;

  /// Update the font size and make this action as undoable.
  void _updateFontSize(double fontSize) {
    void setFontsize(double size) {
      editorDiv!.style.fontSize =
          'calc(${_px(size)}px * var(--total-scale-factor))';
      translate(0, -(size - _fontSize) * parentScale);
      _fontSize = size;
      _setEditorDimensions();
    }

    final savedFontsize = _fontSize;
    addCommands(
      cmd: () => setFontsize(fontSize),
      undo: () => setFontsize(savedFontsize),
      post: () => uiManager.updateUI(this),
      mustExec: true,
      type: AnnotationEditorParamsType.freetextSize,
      overwriteIfSameType: true,
      keepUndo: true,
    );
  }

  @override
  void onUpdatedColor() {
    final color = this.color ?? '';
    editorDiv?.style.color = color;
    colorPicker?.update(color);
    super.onUpdatedColor();
  }

  /// Update the color and make this action undoable.
  void _updateColor(String color) {
    void setColor(String? col) {
      this.color = col;
      onUpdatedColor();
    }

    final savedColor = this.color;
    addCommands(
      cmd: () => setColor(color),
      undo: () => setColor(savedColor),
      post: () => uiManager.updateUI(this),
      mustExec: true,
      type: AnnotationEditorParamsType.freetextColor,
      overwriteIfSameType: true,
      keepUndo: true,
    );
  }

  /// Helper to translate the editor with the keyboard when it's empty.
  /// [x] and [y] are in page units (upstream `_translateEmpty`).
  void translateEmpty(double x, double y) {
    uiManager.translateSelectedEditors(x, y, /* noCommit = */ true);
  }

  @override
  List<double> getInitialTranslation() {
    // The start of the base line is where the user clicked.
    final scale = parentScale;
    return [
      -FreeTextEditor.internalPadding * scale,
      -(FreeTextEditor.internalPadding + _fontSize) * scale,
    ];
  }

  @override
  void rebuild() {
    final parent = this.parent;
    if (parent == null) {
      return;
    }
    super.rebuild();
    if (div == null) {
      return;
    }

    if (!isAttachedToDOM) {
      // At some point this editor was removed and we're rebuilting it,
      // hence we must add it to its parent.
      parent.add(this);
    }
  }

  @override
  bool enableEditMode() {
    if (!super.enableEditMode()) {
      return false;
    }

    final editorDiv = this.editorDiv!;
    overlayDiv!.classList.remove('enabled');
    editorDiv.contentEditable = 'true';
    isDraggable = false;
    div!.removeAttribute('aria-activedescendant');

    assert(
      _editModeAC == null,
      'No `this.#editModeAC` AbortController should exist.',
    );
    final ac = _editModeAC = web.AbortController();
    final signal = uiManager.combinedSignal(ac);

    addDomListener(
      editorDiv,
      'keydown',
      (e) => editorDivKeydown(e as web.KeyboardEvent),
      signal: signal,
    );
    addDomListener(
      editorDiv,
      'focus',
      (e) => editorDivFocus(e),
      signal: signal,
    );
    addDomListener(
      editorDiv,
      'blur',
      (e) => editorDivBlur(e),
      signal: signal,
    );
    addDomListener(
      editorDiv,
      'input',
      (e) => editorDivInput(e),
      signal: signal,
    );
    addDomListener(
      editorDiv,
      'paste',
      (e) => editorDivPaste(e as web.ClipboardEvent),
      signal: signal,
    );

    return true;
  }

  @override
  bool disableEditMode() {
    if (!super.disableEditMode()) {
      return false;
    }

    overlayDiv!.classList.add('enabled');
    editorDiv!.contentEditable = 'false';
    div!.setAttribute('aria-activedescendant', _editorDivId);
    isDraggable = true;

    _editModeAC?.abort();
    _editModeAC = null;

    // On Chrome, the focus is given to <body> when contentEditable is set to
    // false, hence we focus the div.
    div!.focus(
      web.FocusOptions(preventScroll: true /* See issue #15744 */),
    );

    // In case the blur callback hasn't been called.
    isEditing = false;
    parent?.div?.classList.add('freetextEditing');

    return true;
  }

  @override
  void focusin(web.FocusEvent event) {
    if (!focusEventsAllowed) {
      return;
    }
    super.focusin(event);
    if (event.target != editorDiv) {
      editorDiv?.focus();
    }
  }

  @override
  void onceAdded(bool focus) {
    if (width != 0) {
      // The editor was created in using ctrl+c.
      return;
    }
    enableEditMode();
    if (focus) {
      editorDiv?.focus();
    }
    if (initialOptions['isCentered'] == true) {
      center();
    }
    initialOptions.clear();
  }

  @override
  bool isEmpty() {
    final editorDiv = this.editorDiv;
    return editorDiv == null || editorDiv.innerText.trim() == '';
  }

  @override
  void remove() {
    isEditing = false;
    final parent = this.parent;
    if (parent != null) {
      parent.setEditingState(true);
      parent.div?.classList.add('freetextEditing');
    }
    super.remove();
  }

  /// Extract the text from this editor.
  String _extractText() {
    // We don't use innerText because there are some bugs with line breaks.
    final buffer = <String>[];
    final editorDiv = this.editorDiv!;
    editorDiv.normalize();
    web.Node? prevChild;
    final children = editorDiv.childNodes;
    for (var i = 0; i < children.length; i++) {
      final child = children.item(i)!;
      if (prevChild?.nodeType == web.Node.TEXT_NODE && child.nodeName == 'BR') {
        // It can happen if the user uses shift+enter to add a new line.
        // If we don't skip it, we'll end up with an extra line (one for the
        // text and one for the br element).
        continue;
      }
      buffer.add(_getNodeContent(child));
      prevChild = child;
    }
    return buffer.join('\n');
  }

  void _setEditorDimensions() {
    final [parentWidth, parentHeight] = parentDimensions;

    web.DOMRect rect;
    final div = this.div!;
    if (isAttachedToDOM) {
      rect = div.getBoundingClientRect();
    } else {
      // This editor isn't on screen but we need to get its dimensions, so
      // we just insert it in the DOM, get its bounding box and then remove it.
      final savedDisplay = div.style.display;
      final savedVisibility = div.classList.contains('hidden');
      div.classList.remove('hidden');
      div.style.display = 'hidden';
      currentLayer!.div!.append(div);
      rect = div.getBoundingClientRect();
      div.remove();
      div.style.display = savedDisplay;
      div.classList.toggle('hidden', savedVisibility);
    }

    // The dimensions are relative to the rotation of the page, hence we need to
    // take that into account (see issue #16636).
    if (rotation % 180 == parentRotation % 180) {
      width = rect.width / parentWidth;
      height = rect.height / parentHeight;
    } else {
      width = rect.height / parentWidth;
      height = rect.width / parentHeight;
    }
    fixAndSetPosition();
  }

  /// Commit the content we have in this editor.
  @override
  void commit() {
    if (!isInEditMode()) {
      return;
    }

    super.commit();
    disableEditMode();
    final savedText = _content;
    final newText = _content = _extractText().trimRight();
    if (savedText == newText) {
      return;
    }

    void setText(String text) {
      _content = text;
      if (text.isEmpty) {
        remove();
        return;
      }
      _setContent();
      uiManager.rebuild(this);
      _setEditorDimensions();
    }

    addCommands(
      cmd: () {
        setText(newText);
      },
      undo: () {
        setText(savedText);
      },
      mustExec: false,
    );
    _setEditorDimensions();
  }

  @override
  bool shouldGetKeyboardEvents() => isInEditMode();

  @override
  void enterInEditMode() {
    enableEditMode();
    editorDiv?.focus();
  }

  @override
  void keydown(web.KeyboardEvent event) {
    if (event.target == div && event.key == 'Enter') {
      enterInEditMode();
      // Avoid to add an unwanted new line.
      event.preventDefault();
    }
  }

  void editorDivKeydown(web.KeyboardEvent event) {
    FreeTextEditor.keyboardManager.exec(this, event);
  }

  void editorDivFocus(web.Event event) {
    isEditing = true;
  }

  void editorDivBlur(web.Event event) {
    isEditing = false;
  }

  void editorDivInput(web.Event event) {
    parent?.div?.classList.toggle('freetextEditing', isEmpty());
  }

  @override
  void disableEditing() {
    editorDiv?.setAttribute('role', 'comment');
    editorDiv?.removeAttribute('aria-multiline');
  }

  @override
  void enableEditing() {
    editorDiv?.setAttribute('role', 'textbox');
    editorDiv?.setAttribute('aria-multiline', 'true');
  }

  @override
  bool get canChangeContent => true;

  @override
  web.HTMLDivElement render() {
    final existing = this.div;
    if (existing != null) {
      return existing;
    }

    double baseX = 0, baseY = 0;
    if (isCopy || annotationElementId != null) {
      baseX = x;
      baseY = y;
    }

    final div = super.render();
    final editorDiv = this.editorDiv =
        web.document.createElement('div') as web.HTMLDivElement;
    editorDiv.className = 'internal';

    editorDiv.setAttribute('id', _editorDivId);
    editorDiv.setAttribute('data-l10n-id', 'pdfjs-free-text2');
    editorDiv.setAttribute('data-l10n-attrs', 'default-content');
    enableEditing();

    editorDiv.contentEditable = 'true';

    final style = editorDiv.style;
    style.fontSize = 'calc(${_px(_fontSize)}px * var(--total-scale-factor))';
    style.color = color ?? '';

    div.append(editorDiv);

    final overlayDiv = this.overlayDiv =
        web.document.createElement('div') as web.HTMLDivElement;
    overlayDiv.classList
      ..add('overlay')
      ..add('enabled');
    div.append(overlayDiv);

    if (isCopy || annotationElementId != null) {
      // This editor was created in using copy (ctrl+c).
      final [parentWidth, parentHeight] = parentDimensions;
      if (annotationElementId != null) {
        // This stuff is hard to test: if something is changed here, please
        // test with the following PDF file:
        //  - freetexts.pdf
        //  - rotated_freetexts.pdf
        // Only small variations between the original annotation and its editor
        // are allowed.

        // position is the position of the first glyph in the annotation
        // and it's relative to its container.
        final position = _toDoubles(initialData?['position']);
        final positionX = position.isNotEmpty ? position[0] : 0.0;
        final positionY = position.length > 1 ? position[1] : 0.0;
        var [tx, ty] = getInitialTranslation();
        [tx, ty] = pageTranslationToScreen(tx, ty);
        final [pageWidth, pageHeight] = pageDimensions;
        final [pageX, pageY] = pageTranslation;
        double posX = 0, posY = 0;
        switch (rotation) {
          case 0:
            posX = baseX + (positionX - pageX) / pageWidth;
            posY = baseY + height - (positionY - pageY) / pageHeight;
          case 90:
            posX = baseX + (positionX - pageX) / pageWidth;
            posY = baseY - (positionY - pageY) / pageHeight;
            [tx, ty] = [ty, -tx];
          case 180:
            posX = baseX - width + (positionX - pageX) / pageWidth;
            posY = baseY - (positionY - pageY) / pageHeight;
            [tx, ty] = [-tx, -ty];
          case 270:
            posX =
                baseX + (positionX - pageX - height * pageHeight) / pageWidth;
            posY = baseY + (positionY - pageY - width * pageWidth) / pageHeight;
            [tx, ty] = [-ty, tx];
        }
        setAt(posX * parentWidth, posY * parentHeight, tx, ty);
      } else {
        moveAfterPaste(baseX, baseY);
      }

      _setContent();
      isDraggable = true;
      editorDiv.contentEditable = 'false';
    } else {
      isDraggable = false;
      editorDiv.contentEditable = 'true';
    }

    return div;
  }

  static String _getNodeContent(web.Node node) {
    final text = node.nodeType == web.Node.TEXT_NODE
        ? node.nodeValue ?? ''
        : (node as web.HTMLElement).innerText;
    return text.replaceAll(_eolPattern, '');
  }

  void editorDivPaste(web.ClipboardEvent event) {
    final clipboardData = event.clipboardData;
    if (clipboardData == null) {
      return;
    }
    final types = clipboardData.types.toDart;
    if (types.length == 1 && types[0].toDart == 'text/plain') {
      return;
    }

    event.preventDefault();
    final paste = FreeTextEditor._deserializeContent(
      clipboardData.getData('text'),
    ).replaceAll(_eolPattern, '\n');
    if (paste.isEmpty) {
      return;
    }
    final selection = web.window.getSelection();
    if (selection == null || selection.rangeCount == 0) {
      return;
    }
    final editorDiv = this.editorDiv!;
    editorDiv.normalize();
    selection.deleteFromDocument();
    final range = selection.getRangeAt(0);
    if (!paste.contains('\n')) {
      range.insertNode(web.document.createTextNode(paste));
      editorDiv.normalize();
      selection.collapseToStart();
      return;
    }

    // Collect the text before and after the caret.
    final startContainer = range.startContainer;
    final startOffset = range.startOffset;
    final bufferBefore = <String>[];
    final bufferAfter = <String>[];
    final children = editorDiv.childNodes;
    if (startContainer.nodeType == web.Node.TEXT_NODE) {
      final parent = startContainer.parentElement;
      final nodeValue = startContainer.nodeValue ?? '';
      bufferAfter.add(
        nodeValue.substring(startOffset).replaceAll(_eolPattern, ''),
      );
      if (parent != editorDiv) {
        var buffer = bufferBefore;
        for (var i = 0; i < children.length; i++) {
          final child = children.item(i)!;
          if (child == parent) {
            buffer = bufferAfter;
            continue;
          }
          buffer.add(FreeTextEditor._getNodeContent(child));
        }
      }
      bufferBefore.add(
        nodeValue.substring(0, startOffset).replaceAll(_eolPattern, ''),
      );
    } else if (startContainer == editorDiv) {
      var buffer = bufferBefore;
      for (var i = 0; i < children.length; i++) {
        if (i == startOffset) {
          buffer = bufferAfter;
        }
        buffer.add(FreeTextEditor._getNodeContent(children.item(i)!));
      }
    }
    _content = '${bufferBefore.join('\n')}$paste${bufferAfter.join('\n')}';
    _setContent();

    // Set the caret at the right position.
    final newRange = web.Range();
    var beforeLength = bufferBefore.fold<int>(0, (a, line) => a + line.length);
    final newChildren = editorDiv.childNodes;
    for (var i = 0; i < newChildren.length; i++) {
      // Each child is either a div with a text node or a br element.
      final firstChild = newChildren.item(i)!.firstChild;
      if (firstChild != null && firstChild.nodeType == web.Node.TEXT_NODE) {
        final length = (firstChild.nodeValue ?? '').length;
        if (beforeLength <= length) {
          newRange.setStart(firstChild, beforeLength);
          newRange.setEnd(firstChild, beforeLength);
          break;
        }
        beforeLength -= length;
      }
    }
    selection.removeAllRanges();
    selection.addRange(newRange);
  }

  void _setContent() {
    final editorDiv = this.editorDiv!;
    // `replaceChildren()`.
    editorDiv.textContent = '';
    if (_content.isEmpty) {
      return;
    }
    _appendLines(editorDiv, _content);
  }

  static void _appendLines(web.HTMLElement container, String content) {
    for (final line in content.split('\n')) {
      final div = web.document.createElement('div') as web.HTMLDivElement;
      div.append(
        line.isNotEmpty
            ? web.document.createTextNode(line)
            : web.document.createElement('br'),
      );
      container.append(div);
    }
  }

  String _serializeContent() => _content.replaceAll('\xa0', ' ');

  static String _deserializeContent(String content) =>
      content.replaceAll(' ', '\xa0');

  @override
  web.HTMLElement? get contentDiv => editorDiv;

  @override
  List<double> getPDFRect() {
    final padding = FreeTextEditor.internalPadding * parentScale;
    return getRect(padding, padding);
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

    final color = AnnotationEditor.colorManager.convert(
      isAttachedToDOM
          ? web.window.getComputedStyle(editorDiv!).color
          : this.color ?? '',
    );
    final serialized = super.serialize(
      isForCopying: isForCopying,
      context: context,
    )!
      ..addAll({
        'color': color,
        'fontSize': _fontSize,
        'value': _serializeContent(),
      });
    addComment(serialized);

    if (isForCopying) {
      // Don't add the id when copying because the pasted editor mustn't be
      // linked to an existing annotation.
      serialized['isCopy'] = true;
      return serialized;
    }

    if (annotationElementId != null && !_hasElementChanged(serialized)) {
      return null;
    }

    serialized['id'] = annotationElementId;

    return serialized;
  }

  bool _hasElementChanged(Map<String, Object?> serialized) {
    final initialData = this.initialData ?? const <String, Object?>{};
    final value = initialData['value'];
    final fontSize = initialData['fontSize'];
    final color = _toDoubles(initialData['color']);
    final pageIndex = initialData['pageIndex'];
    final serializedColor = serialized['color']! as List<int>;

    var colorChanged = false;
    for (var i = 0; i < serializedColor.length; i++) {
      if (i >= color.length || serializedColor[i] != color[i]) {
        colorChanged = true;
        break;
      }
    }

    return hasEditedComment ||
        hasBeenMoved ||
        serialized['value'] != value ||
        serialized['fontSize'] != (fontSize as num?)?.toDouble() ||
        colorChanged ||
        serialized['pageIndex'] != pageIndex;
  }

  @override
  web.HTMLElement? renderAnnotationElement(EditableAnnotation annotation) {
    final content = super.renderAnnotationElement(annotation);
    if (content == null) {
      return null;
    }
    final style = content.style;
    style.fontSize = 'calc(${_px(_fontSize)}px * var(--total-scale-factor))';
    style.color = color ?? '';

    // `replaceChildren()`.
    content.textContent = '';
    _appendLines(content, _content);

    annotation.updateEdited(
      rect: getPDFRect(),
      popup: uiManager.hasCommentManager() || hasEditedComment
          ? comment
          : EditorCommentData(text: _content),
    );

    return content;
  }

  @override
  void resetAnnotationElement(EditableAnnotation annotation) {
    super.resetAnnotationElement(annotation);
    if (annotation is ResettableEditableAnnotation) {
      annotation.resetEdited();
    }
  }
}

/// The class-level behaviour of [FreeTextEditor].
class FreeTextEditorClass extends AnnotationEditorClass {
  FreeTextEditorClass._();

  static final FreeTextEditorClass instance = FreeTextEditorClass._();

  @override
  String get type => 'freetext';

  @override
  int get editorType => AnnotationEditorType.freetext;

  @override
  AnnotationEditor create(AnnotationEditorParameters params) =>
      FreeTextEditor(params);

  @override
  void initialize(EditorL10n? l10n, AnnotationEditorUIManager uiManager) {
    super.initialize(l10n, uiManager);
    final style = web.window.getComputedStyle(web.document.documentElement!);

    // Upstream asserts (in TESTING builds) that `--freetext-line-height`
    // agrees with `LINE_FACTOR`.

    // Without the viewer CSS the variable is missing (`parseFloat` would give
    // `NaN`), hence the `0` fallback.
    FreeTextEditor.internalPadding = double.tryParse(
          style
              .getPropertyValue('--freetext-padding')
              .trim()
              .replaceAll(RegExp(r'[a-z%]+$'), ''),
        ) ??
        0;
  }

  @override
  void updateDefaultParams(int type, Object? value) {
    switch (type) {
      case AnnotationEditorParamsType.freetextSize:
        FreeTextEditor.defaultFontSize = (value as num).toDouble();
      case AnnotationEditorParamsType.freetextColor:
        FreeTextEditor.defaultColor = value as String?;
    }
  }

  @override
  List<MapEntry<int, Object?>> get defaultPropertiesToUpdate => [
        MapEntry(
          AnnotationEditorParamsType.freetextSize,
          FreeTextEditor.defaultFontSize,
        ),
        MapEntry(
          AnnotationEditorParamsType.freetextColor,
          FreeTextEditor.defaultColor ?? AnnotationEditor.defaultLineColor,
        ),
      ];

  @override
  Future<AnnotationEditor?> deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) =>
      _deserialize(data, parent, uiManager, null);

  Future<AnnotationEditor?> _deserialize(
    Map<String, Object?> data,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
    Map<String, Object?>? initialData,
  ) async {
    final editor = await super.deserialize(data, parent, uiManager);
    if (editor is! FreeTextEditor) {
      return editor;
    }
    editor._fontSize = (data['fontSize'] as num?)?.toDouble() ??
        FreeTextEditor.defaultFontSize;
    final color = _toDoubles(data['color']);
    if (color.length >= 3) {
      editor.color = Util.makeHexColor(
        color[0].toInt(),
        color[1].toInt(),
        color[2].toInt(),
      );
    }
    editor._content =
        FreeTextEditor._deserializeContent(data['value'] as String? ?? '');
    editor.initialData = initialData;
    final comment = data['comment'] as String?;
    if (comment != null && comment.isNotEmpty) {
      editor.setCommentData(
        comment: comment,
        popupRef: data['popupRef'],
        richText: data['richText'],
      );
    }

    return editor;
  }

  /// Upstream `data instanceof FreeTextAnnotationElement` branch of
  /// `deserialize`.
  @override
  Future<AnnotationEditor?> deserializeAnnotationElement(
    EditableAnnotation annotation,
    AnnotationEditorLayer parent,
    AnnotationEditorUIManager uiManager,
  ) async {
    final annotationData = annotation.data;
    final textContent = annotationData['textContent'];
    // textContent is supposed to be an array of strings containing each line
    // of text. However, it can be null or empty.
    if (textContent is! List || textContent.isEmpty) {
      // Empty annotation.
      return null;
    }
    final defaultAppearanceData = annotationData['defaultAppearanceData'];
    final appearance = defaultAppearanceData is Map
        ? defaultAppearanceData
        : const <Object?, Object?>{};
    final contentsObj = annotationData['contentsObj'];
    final contents = contentsObj is Map ? contentsObj['str'] as String? : null;
    final id = annotationData['id'] as String?;
    final data = <String, Object?>{
      'annotationType': AnnotationEditorType.freetext,
      'color': [for (final c in _toDoubles(appearance['fontColor'])) c.toInt()],
      'fontSize': (appearance['fontSize'] as num?)?.toDouble(),
      'value': textContent.join('\n'),
      'position': _toDoubles(annotationData['textPosition']),
      'pageIndex': parent.pageIndex,
      'rect': _toDoubles(annotationData['rect']),
      'rotation': annotationData['rotation'],
      'annotationElementId': id,
      'id': id,
      'deleted': false,
      'popupRef': annotationData['popupRef'],
      'comment': (contents == null || contents.isEmpty) ? null : contents,
      'richText': annotationData['richText'],
      'creationDate': annotationData['creationDate'],
      'modificationDate': annotationData['modificationDate'],
    };
    return _deserialize(data, parent, uiManager, data);
  }
}

List<double> _toDoubles(Object? value) {
  if (value is! List) {
    return const [];
  }
  return [for (final v in value) (v as num).toDouble()];
}

String _px(double value) =>
    value == value.truncateToDouble() ? '${value.toInt()}' : '$value';
