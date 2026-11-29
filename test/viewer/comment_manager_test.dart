// Copyright 2025 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/pdfjs_web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../example/src/comment_manager.dart';
import '../../example/src/event_utils.dart';
import '../../example/src/overlay_manager.dart';
import '../../example/src/pdf_link_service.dart';
import '../display/editor/editor_test_utils.dart'
    show FakePdfDocument, TestEditor, registerTestEditor;

// ---------------------------------------------------------------------------
// DOM fixtures (mirroring example/index.html).
// ---------------------------------------------------------------------------

const String _dialogHtml = '''
<dialog class="dialog commentManager" id="commentManagerDialog">
  <div class="mainContainer">
    <div class="title" id="commentManagerToolbar">
      <span id="commentManagerTitle" role="sectionhead"></span>
    </div>
    <textarea id="commentManagerTextInput" tabindex="0"></textarea>
    <div class="dialogButtonsGroup">
      <button id="commentManagerCancelButton" type="button"></button>
      <button id="commentManagerSaveButton" type="button" disabled></button>
    </div>
  </div>
</dialog>''';

const String _sidebarHtml = '''
<button id="editorCommentButton" type="button"></button>
<div id="editorCommentsSidebar" class="menuContainer comment sidebar">
  <div id="editorCommentsSidebarResizer" class="sidebarResizer"></div>
  <div id="editorCommentsSidebarHeader">
    <span class="commentCount">
      <span id="editorCommentsSidebarTitle"
        data-l10n-args='{ "count": 0 }'></span>
      <span id="editorCommentsSidebarCount"></span>
    </span>
    <button id="editorCommentsSidebarCloseButton" type="button"></button>
  </div>
  <div id="editorCommentsSidebarListContainer" tabindex="-1">
    <ul id="editorCommentsSidebarList"></ul>
  </div>
</div>''';

class _Viewer implements PDFLinkViewer {
  final List<PDFViewerScrollRequest> requests = [];

  @override
  int currentPageNumber = 1;

  @override
  int pagesRotation = 0;

  @override
  bool get isInPresentationMode => false;

  @override
  int? pageLabelToPageNumber(String label) => null;

  @override
  void scrollPageIntoView(PDFViewerScrollRequest request) =>
      requests.add(request);

  @override
  void nextPage() {}

  @override
  void previousPage() {}

  @override
  Future<PDFOptionalContentConfig> get optionalContentConfig =>
      Completer<PDFOptionalContentConfig>().future;

  @override
  void replaceOptionalContentConfig(PDFOptionalContentConfig config) {}
}

class _Fixture {
  _Fixture({
    bool hasForcedColors = false,
    String? learnMoreUrl,
    bool withSidebar = true,
  }) {
    root = web.document.createElement('div') as web.HTMLDivElement;
    root.innerHTML = '$_dialogHtml$_sidebarHtml'.toJS;
    web.document.body!.append(root);
    linkService.setViewer(viewer);
    eventBus.on('reporttelemetry', (data) => telemetry.add(data! as Map));
    eventBus.on(
      'switchannotationeditormode',
      (data) => modeSwitches.add(data! as Map),
    );
    manager = CommentManager(
      dialogElements: CommentDialogElements.fromMap(_dialogGroup())!,
      sidebarElements: withSidebar
          ? CommentSidebarElements.fromMap(
              _sidebarGroup(),
              commentToolbarButton: byId('editorCommentButton'),
              learnMoreUrl: learnMoreUrl,
            )
          : null,
      eventBus: eventBus,
      linkService: linkService,
      overlayManager: overlayManager,
      ltr: true,
      hasForcedColors: hasForcedColors,
    );
  }

  late final web.HTMLDivElement root;
  final EventBus eventBus = EventBus();
  final OverlayManager overlayManager = OverlayManager();
  final _Viewer viewer = _Viewer();
  final PDFLinkService linkService = PDFLinkService();
  final List<Map<Object?, Object?>> telemetry = [];
  final List<Map<Object?, Object?>> modeSwitches = [];
  late final CommentManager manager;

  static Map<String, web.Element?> _dialogGroup() => {
        'dialog': byId('commentManagerDialog'),
        'toolbar': byId('commentManagerToolbar'),
        'title': byId('commentManagerTitle'),
        'textInput': byId('commentManagerTextInput'),
        'cancelButton': byId('commentManagerCancelButton'),
        'saveButton': byId('commentManagerSaveButton'),
      };

  static Map<String, web.Element?> _sidebarGroup() => {
        for (final id in const [
          'editorCommentsSidebar',
          'editorCommentsSidebarCount',
          'editorCommentsSidebarTitle',
          'editorCommentsSidebarCloseButton',
          'editorCommentsSidebarList',
          'editorCommentsSidebarResizer',
        ])
          id: byId(id),
      };

  static web.HTMLElement byId(String id) =>
      web.document.getElementById(id)! as web.HTMLElement;

  web.HTMLDialogElement get dialog =>
      byId('commentManagerDialog') as web.HTMLDialogElement;
  web.HTMLTextAreaElement get textInput =>
      byId('commentManagerTextInput') as web.HTMLTextAreaElement;
  web.HTMLButtonElement get saveButton =>
      byId('commentManagerSaveButton') as web.HTMLButtonElement;
  web.HTMLButtonElement get cancelButton =>
      byId('commentManagerCancelButton') as web.HTMLButtonElement;
  web.HTMLElement get title => byId('commentManagerTitle');
  web.HTMLElement get sidebar => byId('editorCommentsSidebar');
  web.HTMLElement get list => byId('editorCommentsSidebarList');
  web.HTMLElement get count => byId('editorCommentsSidebarCount');
  web.HTMLElement get sidebarTitle => byId('editorCommentsSidebarTitle');
  web.HTMLElement get closeButton => byId('editorCommentsSidebarCloseButton');

  web.HTMLElement? get popup =>
      web.document.getElementById('commentPopup') as web.HTMLElement?;

  List<web.HTMLElement> get items => [
        for (var i = 0; i < list.children.length; i++)
          list.children.item(i)! as web.HTMLElement,
      ];

  List<String> get itemTexts => [
        for (final item in items)
          item.querySelector('.sidebarCommentText')!.textContent!,
      ];

  void dispose() {
    manager.destroy();
    unawaited(overlayManager.dispose());
    root.remove();
  }
}

bool _hidden(web.HTMLElement element) => (element.hidden as JSBoolean).toDart;

Future<void> _settle() => Future<void>.delayed(Duration.zero);

Map<String, Object?> _annotation(
  String id, {
  String? date,
  int pageIndex = 0,
  List<num> rect = const [10, 10, 20, 20],
  String? text,
  Object? popupRef = '1R',
  List<int>? color,
  double? opacity,
}) =>
    {
      'id': id,
      'pageIndex': pageIndex,
      'rect': rect,
      'creationDate': date,
      'modificationDate': null,
      'contentsObj': {'str': text ?? 'Comment $id', 'dir': 'ltr'},
      'richText': null,
      'popupRef': popupRef,
      'color': color,
      'opacity': opacity,
    };

void _key(web.EventTarget target, String key, {bool ctrlKey = false}) {
  target.dispatchEvent(
    web.KeyboardEvent(
      'keydown',
      web.KeyboardEventInit(key: key, ctrlKey: ctrlKey, bubbles: true),
    ),
  );
}

void _type(web.HTMLTextAreaElement input, String value) {
  input.value = value;
  input.dispatchEvent(web.Event('input'));
}

// ---------------------------------------------------------------------------
// Editors.
// ---------------------------------------------------------------------------

class _EditorFixture {
  _EditorFixture(this.comments) {
    container = web.document.createElement('div') as web.HTMLDivElement;
    viewer = web.document.createElement('div') as web.HTMLDivElement;
    container.append(viewer);
    web.document.body!.append(container);
    uiManager = AnnotationEditorUIManager(
      container: container,
      viewer: viewer,
      eventBus: comments.eventBus,
      pdfDocument: FakePdfDocument(),
      commentManager: comments.manager,
    );
    final div = web.document.createElement('div') as web.HTMLDivElement;
    div.className = 'annotationEditorLayer';
    div.style
      ..position = 'relative'
      ..width = '816px'
      ..height = '1056px';
    viewer.append(div);
    layer = AnnotationEditorLayer(
      uiManager: uiManager,
      pageIndex: 0,
      div: div,
      viewport: PageViewport(
        viewBox: const [0, 0, 612, 792],
        scale: 1,
        rotation: 0,
        dontFlip: true,
      ),
    );
  }

  final _Fixture comments;
  late final web.HTMLDivElement container;
  late final web.HTMLDivElement viewer;
  late final AnnotationEditorUIManager uiManager;
  late final AnnotationEditorLayer layer;

  TestEditor addEditor({double x = 100, double y = 200}) =>
      layer.createAndAddNewEditor(
        offsetX: x,
        offsetY: y,
        isCentered: false,
      )! as TestEditor;

  void dispose() {
    uiManager.destroy();
    container.remove();
  }
}

// ---------------------------------------------------------------------------
// In-memory PDF (see test/display/annotation_layer_test.dart).
// ---------------------------------------------------------------------------

Uint8List _pdf(Map<int, String> objects) {
  final annotRefs = [
    for (final MapEntry(:key, :value) in objects.entries)
      if (value.startsWith('<< /Type /Annot')) '$key 0 R',
  ].join(' ');
  final all = <int, String>{
    1: '<< /Type /Catalog /Pages 2 0 R >>',
    2: '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    3: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] '
        '/Resources << >> /Contents 4 0 R /Annots [$annotRefs] >>',
    4: '<< /Length 0 >>\nstream\n\nendstream',
    ...objects,
  };
  final size = all.keys.reduce((a, b) => a > b ? a : b) + 1;
  final output = BytesBuilder();
  final offsets = <int>[];
  void write(String text) => output.add(latin1.encode(text));
  write('%PDF-1.7\n');
  for (var n = 1; n < size; n++) {
    offsets.add(output.length);
    write('$n 0 obj\n${all[n] ?? 'null'}\nendobj\n');
  }
  final xrefOffset = output.length;
  write('xref\n0 $size\n0000000000 65535 f \n');
  for (final offset in offsets) {
    write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  write('trailer\n<< /Size $size /Root 1 0 R >>\n'
      'startxref\n$xrefOffset\n%%EOF\n');
  return output.toBytes();
}

void main() {
  late _Fixture f;

  setUpAll(registerTestEditor);

  setUp(() => f = _Fixture());

  tearDown(() => f.dispose());

  group('elements', () {
    test('fromMap returns null when an element is missing', () {
      expect(
        CommentDialogElements.fromMap({
          ..._Fixture._dialogGroup(),
          'saveButton': null,
        }),
        isNull,
      );
      expect(
        CommentSidebarElements.fromMap(
          _Fixture._sidebarGroup(),
          commentToolbarButton: null,
        ),
        isNull,
      );
      final sidebar = CommentSidebarElements.fromMap(
        _Fixture._sidebarGroup(),
        commentToolbarButton: _Fixture.byId('editorCommentButton'),
        learnMoreUrl: 'https://example.com',
      )!;
      expect(sidebar.commentsList.id, 'editorCommentsSidebarList');
      expect(sidebar.learnMoreUrl, 'https://example.com');
      expect(f.manager.dialogElement, f.dialog);
      // The sidebar starts hidden.
      expect(_hidden(f.sidebar), isTrue);
    });
  });

  group('makeCommentColor', () {
    test('mixes the color with the opacity and finds a contrast color', () {
      expect(
        f.manager.makeCommentColor([255, 0, 0], 0.5),
        findContrastColor(
          applyOpacity([255, 0, 0], 0.5),
          CSSConstants.commentForegroundColor,
        ),
      );
      expect(
        f.manager.annotationCommentManager.makeCommentColor([0, 0, 255], null),
        findContrastColor([0, 0, 255], CSSConstants.commentForegroundColor),
      );
    });

    test('returns null in forced colors mode', () {
      f.dispose();
      f = _Fixture(hasForcedColors: true);
      expect(f.manager.makeCommentColor([255, 0, 0], 1), isNull);
    });
  });

  group('sidebar', () {
    test('shows the comments sorted by date, page and position', () {
      f.manager.showSidebar([
        _annotation('a', date: 'D:20240101000000Z', pageIndex: 1),
        _annotation('b', date: 'D:20250615120000Z'),
        // No date: last, sorted by page and position.
        _annotation('c', pageIndex: 1),
        _annotation('d', rect: [10, 10, 20, 50]),
        _annotation('e', rect: [5, 10, 20, 50]),
      ]);
      expect(_hidden(f.sidebar), isFalse);
      expect(f.itemTexts, [
        'Comment b',
        'Comment a',
        'Comment e',
        'Comment d',
        'Comment c',
      ]);
      expect(f.count.textContent, '5');
      expect(
        jsonDecode(f.sidebarTitle.getAttribute('data-l10n-args')!),
        {'count': 5},
      );
      final first = f.items.first;
      expect(first.getAttribute('role'), 'button');
      expect(first.tabIndex, -1);
      final time = first.querySelector('time')! as web.HTMLTimeElement;
      expect(time.dateTime, '2025-06-15T12:00:00.000Z');
      expect(time.textContent, contains('2025'));
      expect(first.querySelector('p.richText'), isNotNull);
      expect(
        f.telemetry.single['details'],
        {
          'type': 'commentSidebar',
          'data': {'numberOfAnnotations': 5},
        },
      );

      f.manager.hideSidebar();
      expect(_hidden(f.sidebar), isTrue);
      expect(f.items, isEmpty);
    });

    test('sets the background color of the comments', () {
      f.manager.showSidebar([
        _annotation('a', date: 'D:20240101', color: [255, 0, 0]),
        _annotation('b', date: 'D:20230101'),
      ]);
      expect(
        f.items[0].style.backgroundColor,
        isNot(isEmpty),
      );
      expect(f.items[1].style.backgroundColor, isEmpty);
    });

    test('shows a message (and a link) when there are no comments', () {
      f.dispose();
      f = _Fixture(learnMoreUrl: 'https://example.com/learn');
      f.manager.showSidebar([]);
      expect(f.count.textContent, '0');
      final item = f.items.single;
      expect(item.classList.contains('noComments'), isTrue);
      expect(
        item.querySelector('.sidebarCommentText')!.getAttribute('data-l10n-id'),
        'pdfjs-editor-comments-sidebar-no-comments1',
      );
      final link = item.querySelector('a')! as web.HTMLAnchorElement;
      expect(link.href, 'https://example.com/learn');
      expect(link.target, '_blank');
      expect(link.rel, 'noopener noreferrer');
    });

    test('removeComments removes some or all the comments', () {
      f.manager.showSidebar([
        _annotation('a', date: 'D:2024'),
        _annotation('b', date: 'D:2023'),
        _annotation('c', date: 'D:2022'),
      ]);
      f.manager.removeComments(['b']);
      expect(f.itemTexts, ['Comment a', 'Comment c']);
      expect(f.count.textContent, '2');
      f.manager.removeComments(['a', 'c', 'unknown']);
      expect(f.count.textContent, '0');
      expect(f.items.single.classList.contains('noComments'), isTrue);
      // Nothing happens when the sidebar isn't shown.
      f.manager.hideSidebar();
      f.manager.removeComments(['a']);
    });

    test('addComment and updateComment keep the order', () {
      f.manager.showSidebar([
        _annotation('a', date: 'D:2024'),
        _annotation('b', date: 'D:2022'),
      ]);
      f.manager.addComment(_annotation('c', date: 'D:2023'));
      // Without a comment, an annotation isn't added.
      f.manager.addComment(_annotation('d', date: 'D:2023', popupRef: null));
      expect(f.itemTexts, ['Comment a', 'Comment c', 'Comment b']);
      expect(f.count.textContent, '3');

      f.manager.updateComment(
        _annotation('b', date: 'D:2025', text: 'Updated b'),
      );
      expect(f.itemTexts, ['Updated b', 'Comment a', 'Comment c']);
      f.manager.updateComment(
        _annotation('b', date: 'D:2021', text: 'Again b'),
      );
      expect(f.itemTexts, ['Comment a', 'Comment c', 'Again b']);

      // A deleted comment is removed.
      f.manager.updateComment(
        _annotation('a', date: 'D:2024', popupRef: false),
      );
      expect(f.itemTexts, ['Comment c', 'Again b']);
      expect(f.count.textContent, '2');
    });

    test('adds the first comment in an empty sidebar', () {
      f.manager.showSidebar([]);
      f.manager.addComment(_annotation('a', date: 'D:2024'));
      expect(f.itemTexts, ['Comment a']);
      expect(f.count.textContent, '1');
    });

    test('clicking a comment scrolls to it and selects it', () async {
      f.manager.showSidebar([
        _annotation('a', date: 'D:2024', pageIndex: 2, rect: [1, 2, 3, 4]),
        _annotation('b', date: 'D:2023'),
      ]);
      final item = f.items.first;
      item.click();
      await _settle();
      final request = f.viewer.requests.single;
      expect(request.pageNumber, 3);
      expect(request.destination!.sublist(2), [1, 4]);
      expect(request.ignoreDestinationZoom, isTrue);
      expect(item.classList.contains('selected'), isTrue);
      expect(f.items[1].classList.contains('selected'), isFalse);

      // A second click unselects it.
      item.click();
      await _settle();
      expect(item.classList.contains('selected'), isFalse);
      expect(f.viewer.requests, hasLength(1));

      f.manager.selectComment('b');
      expect(f.items[1].classList.contains('selected'), isTrue);
      f.manager.selectComment(null);
      expect(f.items[1].classList.contains('selected'), isFalse);
    });

    test('keyboard navigation in the list', () {
      f.manager.showSidebar([
        _annotation('a', date: 'D:2024'),
        _annotation('b', date: 'D:2023'),
        _annotation('c', date: 'D:2022'),
      ]);
      final [a, b, c] = f.items;
      _key(_Fixture.byId('editorCommentButton'), 'ArrowDown');
      expect(web.document.activeElement, a);
      _key(a, 'ArrowDown');
      expect(web.document.activeElement, b);
      _key(b, 'ArrowUp');
      expect(web.document.activeElement, a);
      _key(a, 'ArrowUp');
      expect(web.document.activeElement, c);
      _key(c, 'ArrowDown');
      expect(web.document.activeElement, a);
      _key(a, 'End');
      expect(web.document.activeElement, c);
      _key(c, 'Home');
      expect(web.document.activeElement, a);
      _key(_Fixture.byId('editorCommentButton'), 'ArrowUp');
      expect(web.document.activeElement, c);
    });

    test('the close button leaves the comment mode', () {
      f.closeButton.click();
      expect(f.modeSwitches.single['mode'], AnnotationEditorType.none);
    });
  });

  group('editors', () {
    late _EditorFixture e;

    setUp(() async {
      e = _EditorFixture(f);
      await e.uiManager.updateMode(AnnotationEditorType.ink);
    });

    tearDown(() => e.dispose());

    test('adds, edits and cancels a comment in the dialog', () async {
      final editor = e.addEditor();
      expect(editor.hasComment, isFalse);
      await editor.editComment();
      await _settle();
      expect(f.dialog.open, isTrue);
      expect(f.overlayManager.active, f.dialog);
      expect(
        f.title.getAttribute('data-l10n-id'),
        'pdfjs-editor-edit-comment-dialog-title-when-adding',
      );
      expect(
        f.saveButton.getAttribute('data-l10n-id'),
        'pdfjs-editor-edit-comment-dialog-save-button-when-adding',
      );
      expect(f.saveButton.disabled, isTrue);
      expect(web.document.activeElement, f.textInput);
      expect(f.dialog.style.left, endsWith('%'));

      _type(f.textInput, 'Hello');
      expect(f.saveButton.disabled, isFalse);
      _type(f.textInput, '');
      expect(f.saveButton.disabled, isTrue);
      _type(f.textInput, 'Hello');
      f.saveButton.click();
      await _settle();
      expect(editor.comment!.text, 'Hello');
      expect(editor.hasComment, isTrue);
      expect(f.dialog.open, isFalse);
      expect(f.overlayManager.active, isNull);
      expect(f.textInput.value, isEmpty);
      expect(f.telemetry.last['details'], {
        'type': 'comment',
        'data': {'edited': true},
      });

      // Edit it: the dialog is filled with the comment.
      await editor.editComment();
      await _settle();
      expect(f.textInput.value, 'Hello');
      expect(
        f.title.getAttribute('data-l10n-id'),
        'pdfjs-editor-edit-comment-dialog-title-when-editing',
      );
      _type(f.textInput, 'Changed');
      f.cancelButton.click();
      await _settle();
      expect(editor.comment!.text, 'Hello');
      expect(f.dialog.open, isFalse);
      expect(f.telemetry.last['details'], {
        'type': 'comment',
        'data': {'edited': true},
      });

      // Ctrl+Enter saves.
      await editor.editComment();
      await _settle();
      _type(f.textInput, 'World');
      _key(f.textInput, 'Enter', ctrlKey: true);
      await _settle();
      expect(editor.comment!.text, 'World');
      expect(f.dialog.open, isFalse);
    });

    test('toggles the comment popup of an editor', () async {
      final editor = e.addEditor();
      editor.setComment('Hello');
      final button = editor.div!.querySelector('.annotationCommentButton')!;

      editor.toggleComment(/* isSelected */ true);
      final popup = f.popup!;
      expect(popup.classList.contains('hidden'), isFalse);
      expect(popup.classList.contains('selected'), isTrue);
      expect(popup.getAttribute('role'), 'dialog');
      expect(popup.querySelector('.commentPopupText')!.textContent, 'Hello');
      expect(popup.querySelector('.commentPopupTime')!.textContent,
          isNot(isEmpty));
      expect(
        popup.querySelector('.commentPopupButtons')!.classList.contains(
              'hidden',
            ),
        isFalse,
      );
      expect(identical(popup.previousElementSibling, editor.div), isTrue);
      expect(button.classList.contains('selected'), isTrue);
      expect(button.getAttribute('aria-expanded'), 'true');

      // Toggling it again hides it.
      editor.toggleComment(/* isSelected */ true);
      expect(popup.classList.contains('hidden'), isTrue);
      expect(button.classList.contains('selected'), isFalse);
      expect(button.getAttribute('aria-expanded'), 'false');

      // Hovering shows it without selecting it.
      editor.toggleComment(/* isSelected */ false, /* visibility */ true);
      expect(popup.classList.contains('hidden'), isFalse);
      expect(popup.classList.contains('selected'), isFalse);
      editor.toggleComment(/* isSelected */ false, /* visibility */ false);
      expect(popup.classList.contains('hidden'), isTrue);

      // A null editor destroys the popup.
      editor.toggleComment(true);
      e.uiManager.toggleComment(null);
      expect(f.popup, isNull);
    });

    test('Escape closes the popup', () async {
      final editor = e.addEditor();
      editor.setComment('Hello');
      editor.toggleComment(true);
      final popup = f.popup!;
      _key(popup, 'Escape');
      expect(popup.classList.contains('hidden'), isTrue);
    });

    test('the popup buttons edit and delete the comment', () async {
      final editor = e.addEditor();
      editor.setComment('Hello');
      editor.toggleComment(true);
      final popup = f.popup!;

      (popup.querySelector('.commentPopupEdit')! as web.HTMLElement).click();
      await _settle();
      expect(popup.classList.contains('hidden'), isTrue);
      expect(f.dialog.open, isTrue);
      expect(f.textInput.value, 'Hello');
      expect(f.textInput.style.height, endsWith('px'));
      f.cancelButton.click();
      await _settle();
      expect(f.textInput.style.height, isEmpty);

      editor.toggleComment(true);
      (f.popup!.querySelector('.commentPopupDelete')! as web.HTMLElement)
          .click();
      expect(editor.hasComment, isFalse);
      expect(f.popup, isNull);
      expect(f.telemetry.last['details'], {
        'type': 'comment',
        'data': {'deleted': true},
      });
      // The deletion can be undone.
      e.uiManager.undo();
      expect(editor.comment!.text, 'Hello');
    });

    test('the sidebar lists the comments of the editors', () async {
      final first = e.addEditor(x: 100, y: 100);
      first.setComment('First');
      final second = e.addEditor(x: 200, y: 300);
      second.setComment('Second');
      await e.uiManager.updateMode(AnnotationEditorType.popup);
      expect(_hidden(f.sidebar), isFalse);
      expect(f.itemTexts.toSet(), {'First', 'Second'});
      expect(f.count.textContent, '2');

      // Editing a comment updates the sidebar.
      first.setComment('First updated');
      expect(f.itemTexts.first, 'First updated');

      // Clicking a comment shows its popup.
      final item = f.items.firstWhere(
        (item) => item.textContent!.contains('Second'),
      );
      item.click();
      await _settle();
      expect(f.viewer.requests.single.pageNumber, 1);
      expect(item.classList.contains('selected'), isTrue);
      expect(
        f.popup!.querySelector('.commentPopupText')!.textContent,
        'Second',
      );

      // Deleting a comment removes it from the sidebar.
      second.setComment(null);
      expect(f.itemTexts, ['First updated']);
      expect(f.count.textContent, '1');

      await e.uiManager.updateMode(AnnotationEditorType.none);
      expect(_hidden(f.sidebar), isTrue);
    });
  });

  group('annotation layer popups', () {
    test('toggles the popup and edits the comment of an annotation', () async {
      final document = await getDocument(_pdf({
        5: '<< /Type /Annot /Subtype /Text /Rect [100 50 120 70] '
            '/Contents (Comment) /C [1 0 0] /Popup 6 0 R '
            '/M (D:20240501120000Z) >>',
        6: '<< /Type /Annot /Subtype /Popup /Rect [120 50 190 90] '
            '/Parent 5 0 R >>',
      })).promise;
      addTearDown(document.destroy);
      final page = await document.getPage(1);
      final annotations = await page.getAnnotations();
      final div = web.document.createElement('div') as web.HTMLDivElement
        ..className = 'annotationLayer';
      web.document.body!.append(div);
      addTearDown(() => div.remove());
      final layer = AnnotationLayer(
        div: div,
        viewport: page.getViewport(scale: 1).clone(dontFlip: true),
        page: page,
        commentManager: f.manager.annotationCommentManager,
        annotationStorage: document.annotationStorage,
      );
      await layer.render(AnnotationLayerParameters(
        annotations: annotations,
        enableComment: true,
      ));

      final button = div.querySelector('.annotationCommentButton')!
          as web.HTMLButtonElement;
      // The color comes from the comment manager.
      expect(button.style.backgroundColor, isNot(isEmpty));

      button.click();
      final popup = f.popup!;
      expect(popup.classList.contains('hidden'), isFalse);
      expect(popup.classList.contains('selected'), isTrue);
      expect(identical(popup.previousElementSibling, button), isTrue);
      expect(popup.querySelector('.commentPopupText')!.textContent, 'Comment');
      expect(
        popup.querySelector('.commentPopupTime')!.textContent,
        contains('2024'),
      );
      expect(button.classList.contains('selected'), isTrue);

      // Edit the comment from the popup.
      (popup.querySelector('.commentPopupEdit')! as web.HTMLElement).click();
      await _settle();
      expect(f.dialog.open, isTrue);
      expect(f.textInput.value, 'Comment');
      expect(
        f.title.getAttribute('data-l10n-id'),
        'pdfjs-editor-edit-comment-dialog-title-when-editing',
      );
      _type(f.textInput, 'Updated');
      f.saveButton.click();
      await _settle();
      expect(f.dialog.open, isFalse);
      expect(layer.elements.first.commentText, 'Updated');

      // Hovering the button shows the popup, leaving it hides it.
      button.dispatchEvent(web.PointerEvent('pointerenter'));
      expect(f.popup!.classList.contains('hidden'), isFalse);
      expect(
        f.popup!.querySelector('.commentPopupText')!.textContent,
        'Updated',
      );
      button.dispatchEvent(web.PointerEvent('pointerleave'));
      expect(f.popup!.classList.contains('hidden'), isTrue);

      // Delete it.
      button.click();
      (f.popup!.querySelector('.commentPopupDelete')! as web.HTMLElement)
          .click();
      expect(f.popup, isNull);
      // As upstream, the deletion is stored (the text falls back to the
      // original contents).
      expect(
        (document.annotationStorage.getRawValue('pdfjs_internal_editor_5R')!
            as Map)['popup'],
        {'deleted': true, 'contents': ''},
      );
    });
  });

  test('works without a sidebar', () {
    f.dispose();
    f = _Fixture(withSidebar: false);
    f.manager.showSidebar([_annotation('a')]);
    f.manager.removeComments(['a']);
    f.manager.updateComment(_annotation('a'));
    f.manager.hideSidebar();
  });
}
