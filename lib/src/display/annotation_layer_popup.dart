// Copyright 2014 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

part of 'annotation_layer.dart';

class PopupAnnotationElement extends AnnotationElement {
  PopupAnnotationElement(super.parameters)
      : elements = parameters.elements ?? const [],
        super(
          isRenderable: parameters.parent.commentManager == null &&
              AnnotationElement._hasPopupData(parameters.data),
        ) {
    final hasCommentManager = parent.commentManager != null;
    if (hasCommentManager && AnnotationElement._hasPopupData(data)) {
      final popup = this.popup = _createPopupElement();
      for (final element in elements) {
        element.popup = popup;
      }
    } else {
      popup = null;
    }
  }

  final List<AnnotationElement> elements;

  PopupElement _createPopupElement() => PopupElement(
        container: _container,
        color: data['color'],
        titleObj: data['titleObj'],
        modificationDate: jsTruthy(data['modificationDate'])
            ? data['modificationDate']
            : data['creationDate'],
        contentsObj: data['contentsObj'],
        richText: data['richText'],
        rect: _doubles(data['rect']),
        parentRect: _doubles(data['parentRect']),
        parent: parent,
        elements: elements,
        open: data['open'] == true,
        commentManager: parent.commentManager,
      );

  @override
  web.HTMLElement render() {
    final container = this.container;
    container.classList.add('popupAnnotation');
    container.setAttribute('role', 'comment');

    final popup = this.popup = _createPopupElement();

    final elementIds = <Object?>[];
    for (final element in elements) {
      element.popup = popup;
      element.container.setAttribute('aria-haspopup', 'dialog');
      elementIds.add(element.data['id']);
      element.addHighlightArea();
    }

    container.setAttribute(
      'aria-controls',
      elementIds.map((id) => '$annotationPrefix$id').join(','),
    );

    return container;
  }
}

class PopupElement {
  PopupElement({
    required web.HTMLElement? container,
    Object? color,
    required List<AnnotationElement> elements,
    Object? titleObj,
    Object? modificationDate,
    Object? contentsObj,
    Object? richText,
    required AnnotationLayer parent,
    List<double>? rect,
    List<double>? parentRect,
    bool open = false,
    AnnotationCommentManager? commentManager,
  })  : _container = container,
        _titleObj = titleObj is Map ? titleObj : null,
        _contentsObj = contentsObj is Map ? contentsObj : null,
        _richText = richText is Map ? richText : null,
        _parent = parent,
        _color = color is List ? color : null,
        _rect = rect,
        _parentRect = parentRect,
        _elements = elements,
        _commentManager = commentManager,
        _firstElement = elements.first,
        // The modification date is shown in the popup instead of the creation
        // date if it is available and can be parsed correctly, which is
        // consistent with other viewers such as Adobe Acrobat.
        _dateObj = PDFDateString.toDateObject(modificationDate),
        // The elements that will trigger the popup.
        trigger = [
          for (final e in elements) ...e.getElementsToTriggerPopup(),
        ] {
    if (commentManager == null) {
      _addEventListeners();

      _container!.hidden = true.toJS;
      if (open) {
        _toggle();
      }
    }
  }

  final AnnotationCommentManager? _commentManager;

  late final JSFunction _boundKeyDown =
      ((web.Event event) => _keyDown(event as web.KeyboardEvent)).toJS;

  late final JSFunction _boundHide = ((web.Event _) => _hide()).toJS;

  late final JSFunction _boundShow = ((web.Event _) => _show()).toJS;

  late final JSFunction _boundToggle = ((web.Event _) => _toggle()).toJS;

  final List<Object?>? _color;

  final web.HTMLElement? _container;

  Map<Object?, Object?>? _contentsObj;

  DateTime? _dateObj;

  final List<AnnotationElement> _elements;

  final AnnotationLayer _parent;

  final List<double>? _parentRect;

  bool _pinned = false;

  web.HTMLDivElement? _popup;

  web.AbortController? _popupAbortController;

  List<double>? _position;

  web.HTMLElement? _commentButton;

  List<double>? _commentButtonPosition;

  List<double>? _popupPosition;

  final List<double>? _rect;

  Map<Object?, Object?>? _richText;

  final Map<Object?, Object?>? _titleObj;

  bool _updated = false;

  Map<Object?, Object?>? _updatesContentsObj;

  Map<Object?, Object?>? _updatesRichText;

  bool _wasVisible = false;

  final AnnotationElement _firstElement;

  String? _commentText;

  /// The elements that will trigger the popup.
  final List<web.Element> trigger;

  void _addEventListeners() {
    if (_popupAbortController != null) {
      return;
    }
    final controller = _popupAbortController = web.AbortController();
    final options = web.AddEventListenerOptions(signal: controller.signal);

    // Attach the event listeners to the trigger element.
    for (final element in trigger) {
      element.addEventListener('click', _boundToggle, options);
      element.addEventListener('pointerenter', _boundShow, options);
      element.addEventListener('pointerleave', _boundHide, options);
      element.classList.add('popupTriggerArea');
    }

    // Attach the event listener to toggle the popup with the keyboard.
    for (final element in _elements) {
      element.containerOrNull
          ?.addEventListener('keydown', _boundKeyDown, options);
    }
  }

  void _setCommentButtonPosition() {
    final element = _elements.where((e) => e.hasCommentButton).firstOrNull;
    if (element == null) {
      return;
    }
    final position = element.commentButtonPosition;
    if (position == null) {
      return;
    }
    _commentButtonPosition = element._normalizePoint(List.of(position));
  }

  void renderCommentButton() {
    final commentButton = _commentButton;
    if (commentButton != null) {
      if (commentButton.parentNode == null) {
        _firstElement.container.after(commentButton);
      }
      return;
    }

    if (_commentButtonPosition == null) {
      _setCommentButtonPosition();
    }

    if (_commentButtonPosition == null) {
      return;
    }

    final controller = _popupAbortController = web.AbortController();
    final signal = controller.signal;
    final hasOwnButton = _firstElement.hasOwnCommentButton;
    void togglePopup(web.Event _) {
      _commentManager!.toggleCommentPopup(
        this,
        /* isSelected = */ true,
        /* visibility = */ null,
        /* isEditable = */ !hasOwnButton,
      );
    }

    void showPopup(web.Event _) {
      _commentManager!.toggleCommentPopup(
        this,
        /* isSelected = */ false,
        /* visibility = */ true,
        /* isEditable = */ !hasOwnButton,
      );
    }

    void hidePopup(web.Event _) {
      _commentManager!.toggleCommentPopup(
        this,
        /* isSelected = */ false,
        /* visibility = */ false,
      );
    }

    final options = web.AddEventListenerOptions(signal: signal);
    if (!hasOwnButton) {
      final button =
          web.document.createElement('button') as web.HTMLButtonElement;
      _commentButton = button;
      button.className = 'annotationCommentButton';
      final parentContainer = _firstElement.container;
      // Upstream concatenates the z-index string with 1.
      button.style.zIndex = '${parentContainer.style.zIndex}1';
      button.tabIndex = 0;
      button.setAttribute('aria-haspopup', 'dialog');
      button.setAttribute('aria-controls', 'commentPopup');
      button.setAttribute('data-l10n-id', 'pdfjs-show-comment-button');
      _updateColor();
      _updateCommentButtonPosition();
      button.addEventListener('keydown', _boundKeyDown, options);
      button.addEventListener('click', togglePopup.toJS, options);
      button.addEventListener('pointerenter', showPopup.toJS, options);
      button.addEventListener('pointerleave', hidePopup.toJS, options);
      parentContainer.after(button);
    } else {
      _commentButton = _firstElement.container;
      for (final element in trigger) {
        element.setAttribute('aria-haspopup', 'dialog');
        element.setAttribute('aria-controls', 'commentPopup');
        element.addEventListener('keydown', _boundKeyDown, options);
        element.addEventListener('click', togglePopup.toJS, options);
        element.addEventListener('pointerenter', showPopup.toJS, options);
        element.addEventListener('pointerleave', hidePopup.toJS, options);
        element.classList.add('popupTriggerArea');
      }
    }
  }

  void _updateCommentButtonPosition() {
    if (_firstElement.extraPopupElement != null &&
        _firstElement is! EditorAnnotationElement) {
      // If there's no editor associated with the annotation then the comment
      // button position can't be changed.
      return;
    }
    if (_commentButton == null) {
      renderCommentButton();
    }
    final position = _commentButtonPosition;
    final commentButton = _commentButton;
    if (position == null || commentButton == null) {
      return;
    }
    final [x, y] = position;
    final style = commentButton.style;
    style.left = 'calc(${_n(x)}%)';
    style.top = 'calc(${_n(y)}% - var(--comment-button-dim))';
  }

  void _updateColor() {
    if (_firstElement.extraPopupElement != null) {
      return;
    }
    if (_commentButton == null) {
      renderCommentButton();
    }
    _commentButton?.style.backgroundColor = commentButtonColor ?? '';
  }

  String? get commentButtonColor {
    final commentData = _firstElement.commentData;
    final color = commentData['color'];
    final opacity = commentData['opacity'];
    if (color is! List) {
      return null;
    }
    return _parent.commentManager?.makeCommentColor(
      [for (final c in color) (c as num).toInt()],
      opacity is num ? opacity.toDouble() : null,
    );
  }

  void focusCommentButton() {
    Timer.run(() {
      _commentButton?.focus();
    });
  }

  Map<String, Object?> getData() {
    final commentData = _firstElement.commentData;
    return {
      'contentsObj': {'str': comment},
      'richText': commentData['richText'],
      'color': commentData['color'],
      'opacity': commentData['opacity'],
      'creationDate': commentData['creationDate'],
      'modificationDate': commentData['modificationDate'],
    };
  }

  web.HTMLElement? get elementBeforePopup => _commentButton;

  String get comment {
    final text = _commentText;
    if (text == null || text.isEmpty) {
      _commentText = _firstElement.commentText;
    }
    return _commentText!;
  }

  set comment(String? text) {
    if (text == comment) {
      return;
    }
    _firstElement.commentText = _commentText = text;
  }

  void focus() {
    _firstElement.containerOrNull?.focus();
  }

  web.DOMRect get parentBoundingClientRect =>
      _firstElement.layer!.getBoundingClientRect();

  void setCommentButtonStates(
      {required bool selected, required bool hasPopup}) {
    final commentButton = _commentButton;
    if (commentButton == null) {
      return;
    }
    commentButton.classList.toggle('selected', selected);
    commentButton.setAttribute('aria-expanded', '$hasPopup');
  }

  void setSelectedCommentButton(bool selected) {
    _commentButton!.classList.toggle('selected', selected);
  }

  List<double> get commentPopupPosition {
    final popupPosition = _popupPosition;
    if (popupPosition != null) {
      return popupPosition;
    }
    final buttonRect = _commentButton!.getBoundingClientRect();
    final parentRect = _firstElement.layer!.getBoundingClientRect();
    return [
      (buttonRect.x - parentRect.x) / parentRect.width,
      (buttonRect.y + buttonRect.height - parentRect.y) / parentRect.height,
    ];
  }

  set commentPopupPosition(List<double>? pos) {
    _popupPosition = pos;
  }

  bool hasDefaultPopupPosition() => _popupPosition == null;

  List<double>? get commentButtonPosition => _commentButtonPosition;

  double get commentButtonWidth =>
      _commentButton!.getBoundingClientRect().width /
      parentBoundingClientRect.width;

  void editComment([Map<String, Object?> options = const {}]) {
    final [posX, posY] =
        _popupPosition ?? commentButtonPosition!.map((x) => x / 100).toList();
    final parentDimensions = parentBoundingClientRect;
    _commentManager!.showDialog(
      this,
      parentDimensions.x + posX * parentDimensions.width,
      parentDimensions.y + posY * parentDimensions.height,
      CommentDialogOptions(
        parentDimensions: parentDimensions,
        extra: options,
      ),
    );
  }

  /// Render the popup content (lazily called when the popup is shown).
  void render() {
    if (_popup != null) {
      return;
    }

    final popup =
        _popup = web.document.createElement('div') as web.HTMLDivElement;
    popup.className = 'popup';

    final color = _hexColor(_color);
    if (color != null) {
      final baseColor = popup.style.outlineColor = color;
      popup.style.backgroundColor = 'color-mix(in srgb, $baseColor 30%, white)';
    }

    final header = web.document.createElement('span') as web.HTMLSpanElement;
    header.className = 'header';
    final titleStr = _str(_titleObj);
    if (titleStr != null && titleStr.isNotEmpty) {
      final title = web.document.createElement('span') as web.HTMLSpanElement;
      title.className = 'title';
      header.append(title);
      title.dir = _titleObj!['dir'] as String? ?? '';
      title.textContent = titleStr;
    }
    popup.append(header);

    final dateObj = _dateObj;
    if (dateObj != null) {
      final modificationDate =
          web.document.createElement('time') as web.HTMLTimeElement;
      modificationDate.className = 'popupDate';
      modificationDate.setAttribute(
        'data-l10n-id',
        'pdfjs-annotation-date-time-string',
      );
      modificationDate.setAttribute(
        'data-l10n-args',
        jsonEncode({'dateObj': dateObj.millisecondsSinceEpoch}),
      );
      modificationDate.dateTime = dateObj.toUtc().toIso8601String();
      header.append(modificationDate);
    }

    renderRichText(
      html: _html ?? _str(_contentsObj),
      dir: _contentsObj?['dir'] as String?,
      className: 'popupContent',
      container: popup,
    );

    _container!.append(popup);
  }

  Map<Object?, Object?>? get _html {
    final richText = _richText;
    final contentsObj = _contentsObj;
    final richTextStr = _str(richText);
    final contentsStr = _str(contentsObj);
    if (richTextStr != null &&
        richTextStr.isNotEmpty &&
        (contentsStr == null ||
            contentsStr.isEmpty ||
            contentsStr == richTextStr)) {
      final html = richText!['html'];
      return html is Map ? html : null;
    }
    return null;
  }

  Map<Object?, Object?>? get _htmlStyle {
    final attributes = _html?['attributes'];
    final style = attributes is Map ? attributes['style'] : null;
    return style is Map ? style : null;
  }

  num get _fontSize {
    final fontSize = _htmlStyle?['fontSize'];
    return fontSize is num ? fontSize : 0;
  }

  Object? get _fontColor => _htmlStyle?['color'];

  Map<Object?, Object?> _makePopupContent(String text) {
    final popupLines = <Map<String, Object?>>[];
    final popupContent = <Object?, Object?>{
      'str': text,
      'html': <String, Object?>{
        'name': 'div',
        'attributes': <String, Object?>{
          'dir': 'auto',
        },
        'children': [
          <String, Object?>{
            'name': 'p',
            'children': popupLines,
          },
        ],
      },
    };
    final fontSize = _fontSize;
    final lineAttributes = <String, Object?>{
      'style': <String, Object?>{
        'color': _fontColor,
        'fontSize': fontSize != 0
            ? 'calc(${_n(fontSize)}px * var(--total-scale-factor))'
            : '',
      },
    };
    for (final line in text.split('\n')) {
      popupLines.add({
        'name': 'span',
        'value': line,
        'attributes': lineAttributes,
      });
    }
    return popupContent;
  }

  void _keyDown(web.KeyboardEvent event) {
    if (event.altKey || event.shiftKey || event.ctrlKey || event.metaKey) {
      return;
    }

    if (event.key == 'Enter' || (event.key == 'Escape' && _pinned)) {
      _toggle();
    }
  }

  void updateEdited({
    List<double>? rect,
    EditorCommentData? popup,
    bool deleted = false,
  }) {
    if (_commentManager != null) {
      if (deleted) {
        remove();
        _commentText = null;
      } else if (popup != null) {
        if (popup.deleted) {
          remove();
        } else {
          _updateColor();
          _commentText = popup.text;
        }
      }
      if (rect != null) {
        _commentButtonPosition = null;
        _setCommentButtonPosition();
        _updateCommentButtonPosition();
      }
      return;
    }
    if (deleted || (popup?.deleted ?? false)) {
      remove();
      return;
    }
    _addEventListeners();
    if (!_updated) {
      _updated = true;
      _updatesContentsObj = _contentsObj;
      _updatesRichText = _richText;
    }
    if (rect != null) {
      _position = null;
    }
    final text = popup?.text;
    if (text != null && text.isNotEmpty) {
      _richText = _makePopupContent(text);
      _dateObj = PDFDateString.toDateObject(popup!.date);
      _contentsObj = null;
    }
    _popup?.remove();
    _popup = null;
  }

  void resetEdited() {
    if (!_updated) {
      return;
    }
    _contentsObj = _updatesContentsObj;
    _richText = _updatesRichText;
    _updated = false;
    _updatesContentsObj = _updatesRichText = null;
    _popup?.remove();
    _popup = null;
    _position = null;
  }

  void remove() {
    _popupAbortController?.abort();
    _popupAbortController = null;
    _popup?.remove();
    _popup = null;
    _wasVisible = false;
    _pinned = false;
    _commentButton?.remove();
    _commentButton = null;
    for (final element in trigger) {
      element.classList.remove('popupTriggerArea');
    }
  }

  void _setPosition() {
    if (_position != null) {
      return;
    }
    final view = _parent.pageView;
    final dims = _parent.viewport.rawDims;

    var useParentRect = _parentRect != null;
    var rect = useParentRect ? _parentRect : _rect;
    for (final element in _elements) {
      final elementRect = _doubles(element.data['rect']);
      if (elementRect == null) {
        continue;
      }
      if (rect == null || Util.intersect(elementRect, rect) != null) {
        rect = elementRect;
        useParentRect = true;
        break;
      }
    }
    if (rect == null) {
      return;
    }

    final normalizedRect = Util.normalizeRect([
      rect[0],
      view[3] - rect[1] + view[1],
      rect[2],
      view[3] - rect[3] + view[1],
    ]);

    const horizontalSpaceAfterAnnotation = 5;
    final parentWidth =
        useParentRect ? rect[2] - rect[0] + horizontalSpaceAfterAnnotation : 0;
    final popupLeft = normalizedRect[0] + parentWidth;
    final popupTop = normalizedRect[1];
    final position = _position = [
      (100 * (popupLeft - dims.pageX)) / dims.pageWidth,
      (100 * (popupTop - dims.pageY)) / dims.pageHeight,
    ];

    final style = _container!.style;
    style.left = '${_n(position[0])}%';
    style.top = '${_n(position[1])}%';
  }

  /// Toggle the visibility of the popup.
  void _toggle() {
    final commentManager = _commentManager;
    if (commentManager != null) {
      commentManager.toggleCommentPopup(this, /* isSelected = */ false);
      return;
    }

    final container = _container!;
    _pinned = !_pinned;
    if (_pinned) {
      _show();
      container.addEventListener('click', _boundToggle);
      container.addEventListener('keydown', _boundKeyDown);
    } else {
      _hide();
      container.removeEventListener('click', _boundToggle);
      container.removeEventListener('keydown', _boundKeyDown);
    }
  }

  /// Show the popup.
  void _show() {
    final container = _container!;
    if (_popup == null) {
      render();
    }
    if (!isVisible) {
      _setPosition();
      container.hidden = false.toJS;
      container.style.zIndex =
          '${(int.tryParse(container.style.zIndex) ?? 0) + 1000}';
    } else if (_pinned) {
      container.classList.add('focused');
    }
  }

  /// Hide the popup.
  void _hide() {
    final container = _container!;
    container.classList.remove('focused');
    if (_pinned || !isVisible) {
      return;
    }
    container.hidden = true.toJS;
    container.style.zIndex =
        '${(int.tryParse(container.style.zIndex) ?? 0) - 1000}';
  }

  void forceHide() {
    _wasVisible = isVisible;
    if (!_wasVisible) {
      return;
    }
    _container!.hidden = true.toJS;
  }

  void maybeShow() {
    if (_commentManager != null) {
      return;
    }
    _addEventListeners();
    if (!_wasVisible) {
      return;
    }
    if (_popup == null) {
      _show();
    }
    _wasVisible = false;
    _container!.hidden = false.toJS;
  }

  bool get isVisible {
    if (_commentManager != null) {
      return false;
    }
    return !(_container?.hasAttribute('hidden') ?? true);
  }
}
