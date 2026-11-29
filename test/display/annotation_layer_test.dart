// Copyright 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/display/annotation_layer.dart';
import 'package:dart_pdfjs/src/display/annotation_storage.dart';
import 'package:dart_pdfjs/src/display/api.dart';
import 'package:dart_pdfjs/src/display/editor/editor_delegates.dart';
import 'package:dart_pdfjs/src/display/editor/editor_utils.dart';
import 'package:dart_pdfjs/src/display/editor/comment.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

// ---------------------------------------------------------------------------
// In-memory PDFs.
// ---------------------------------------------------------------------------

/// Builds a one-page PDF (MediaBox [0 0 200 100]) whose objects 1-4 are the
/// catalog, the page tree, the page and its (empty) content stream.
///
/// [objects] maps object numbers (>= 5) to their bodies; the page `/Annots`
/// lists [annots] (by default every object starting with `<< /Type /Annot`).
Uint8List _pdf(
  Map<int, String> objects, {
  List<int>? annots,
  String catalog = '',
  String? acroForm,
}) {
  final annotRefs = (annots ??
          [
            for (final MapEntry(:key, :value) in objects.entries)
              if (value.startsWith('<< /Type /Annot')) key,
          ])
      .map((n) => '$n 0 R')
      .join(' ');
  final all = <int, String>{
    1: '<< /Type /Catalog /Pages 2 0 R $catalog'
        '${acroForm != null ? ' /AcroForm $acroForm' : ''} >>',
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

// ---------------------------------------------------------------------------
// Fake viewer collaborators.
// ---------------------------------------------------------------------------

class _Bus implements EditorEventBus {
  final List<(String, Map<Object?, Object?>)> events = [];

  Iterable<Map<Object?, Object?>> named(String name) =>
      events.where((e) => e.$1 == name).map((e) => e.$2);

  Iterable<Map<Object?, Object?>> sandboxDetails() => named(
        'dispatcheventinsandbox',
      ).map((e) => e['detail']! as Map<Object?, Object?>);

  @override
  void dispatch(String eventName, [Object? data]) =>
      events.add((eventName, data as Map<Object?, Object?>));

  @override
  void internalOn(
    String eventName,
    EditorEventListener listener, {
    bool external = false,
    bool once = false,
    web.AbortSignal? signal,
  }) {}

  @override
  void internalOff(String eventName, EditorEventListener listener) {}
}

class _Links implements AnnotationLinkService {
  @override
  final _Bus eventBus = _Bus();
  final List<Object> destinations = [];
  final List<String> namedActions = [];
  final List<Map<String, dynamic>> ocgActions = [];

  @override
  void addLinkAttributes(
    web.HTMLAnchorElement link,
    String url, {
    bool newWindow = false,
  }) {
    link
      ..href = url
      ..title = url
      ..target = newWindow ? '_blank' : '_top'
      ..rel = 'noopener noreferrer nofollow';
  }

  @override
  String getDestinationHash(Object? destination) =>
      destination is String && destination.isNotEmpty ? '#$destination' : '#';

  @override
  String getAnchorUrl(String anchor) => anchor.isEmpty ? '#' : anchor;

  @override
  void goToDestination(Object destination) => destinations.add(destination);

  @override
  void executeNamedAction(String action) => namedActions.add(action);

  @override
  void executeSetOCGState(Map<String, dynamic> action) =>
      ocgActions.add(action);
}

class _Downloads implements AnnotationDownloadManager {
  final List<(Uint8List, String, String?)> calls = [];

  @override
  void openOrDownloadData(Uint8List data, String filename, [String? dest]) =>
      calls.add((data, filename, dest));
}

class _Accessibility implements AnnotationAccessibilityManager {
  final List<web.HTMLElement> added = [];
  final List<web.HTMLElement> removed = [];

  @override
  void addPointerInTextLayer(
    web.HTMLElement element, {
    required bool isRemovable,
  }) =>
      added.add(element);

  @override
  void removePointerInTextLayer(web.HTMLElement element) =>
      removed.add(element);
}

class _StructTree implements EditorStructTreeLayer {
  @override
  Future<Map<String, String>?> getAriaAttributes(String annotationId) async =>
      {'aria-label': 'label of $annotationId'};
}

class _Comments implements AnnotationCommentManager {
  final List<(PopupElement, bool, bool?, bool?)> toggles = [];
  final List<(PopupElement, double, double)> dialogs = [];

  @override
  String? makeCommentColor(List<int> color, double? opacity) =>
      'rgb(${color.join(', ')})';

  @override
  void showDialog(
    PopupElement popup,
    double posX,
    double posY,
    CommentDialogOptions options,
  ) =>
      dialogs.add((popup, posX, posY));

  @override
  void toggleCommentPopup(
    PopupElement popup,
    bool isSelected, [
    bool? visibility,
    bool? isEditable,
  ]) =>
      toggles.add((popup, isSelected, visibility, isEditable));
}

// ---------------------------------------------------------------------------
// Harness.
// ---------------------------------------------------------------------------

class _Harness {
  _Harness(this.document, this.page, this.annotations, this.div, this.layer);

  final PDFDocumentProxy document;
  final PDFPageProxy page;
  final List<Map<String, dynamic>> annotations;
  final web.HTMLDivElement div;
  final AnnotationLayer layer;

  AnnotationStorage get storage => document.annotationStorage;

  web.HTMLElement section(String id) =>
      div.querySelector('[data-annotation-id="$id"]')! as web.HTMLElement;

  web.HTMLElement? maybeSection(String id) =>
      div.querySelector('[data-annotation-id="$id"]') as web.HTMLElement?;

  web.HTMLElement element(String id) =>
      div.querySelector('[data-element-id="$id"]')! as web.HTMLElement;

  web.HTMLInputElement input(String id) => element(id) as web.HTMLInputElement;

  Map<String, dynamic> data(String id) =>
      annotations.firstWhere((a) => a['id'] == id);
}

final List<Future<void> Function()> _cleanups = [];

Future<_Harness> _render(
  Uint8List pdf, {
  AnnotationLinkService? linkService,
  AnnotationDownloadManager? downloadManager,
  AnnotationAccessibilityManager? accessibilityManager,
  EditorStructTreeLayer? structTreeLayer,
  AnnotationCommentManager? commentManager,
  Map<String, web.HTMLCanvasElement>? annotationCanvasMap,
  bool renderForms = true,
  bool enableComment = false,
  bool enableScripting = false,
  bool hasJSActions = false,
  Map<String, List<Map<String, dynamic>>>? fieldObjects,
  String imageResourcesPath = 'images/',
  void Function(AnnotationStorage storage)? beforeRender,
}) async {
  final document = await getDocument(pdf).promise;
  final page = await document.getPage(1);
  final annotations = await page.getAnnotations();
  final div = web.document.createElement('div') as web.HTMLDivElement
    ..className = 'annotationLayer';
  web.document.body!.append(div);
  _cleanups.add(() async {
    div.remove();
    await document.destroy();
  });
  beforeRender?.call(document.annotationStorage);
  final layer = AnnotationLayer(
    div: div,
    viewport: page.getViewport(scale: 1).clone(dontFlip: true),
    page: page,
    accessibilityManager: accessibilityManager,
    annotationCanvasMap: annotationCanvasMap,
    structTreeLayer: structTreeLayer,
    commentManager: commentManager,
    linkService: linkService,
    annotationStorage: document.annotationStorage,
  );
  await layer.render(AnnotationLayerParameters(
    annotations: annotations,
    downloadManager: downloadManager,
    imageResourcesPath: imageResourcesPath,
    renderForms: renderForms,
    enableComment: enableComment,
    enableScripting: enableScripting,
    hasJSActions: hasJSActions,
    fieldObjects: fieldObjects,
  ));
  return _Harness(document, page, annotations, div, layer);
}

void _dispatchFromSandbox(web.EventTarget target, Map<String, Object?> detail) {
  target.dispatchEvent(
    web.CustomEvent(
      'updatefromsandbox',
      web.CustomEventInit(detail: detail.jsify()),
    ),
  );
}

List<String> _optionValues(web.HTMLSelectElement select) => [
      for (var i = 0; i < select.options.length; i++)
        (select.options.item(i)! as web.HTMLOptionElement).value,
    ];

List<String> _selectedValues(web.HTMLSelectElement select) => [
      for (var i = 0; i < select.options.length; i++)
        if ((select.options.item(i)! as web.HTMLOptionElement).selected)
          (select.options.item(i)! as web.HTMLOptionElement).value,
    ];

bool _isHidden(web.Element element) => element.hasAttribute('hidden');

// ---------------------------------------------------------------------------
// Tests.
// ---------------------------------------------------------------------------

void main() {
  setUp(() => EditorFeatureTest.isMacOverride = false);

  tearDown(() async {
    EditorFeatureTest.isMacOverride = null;
    for (final cleanup in _cleanups.reversed) {
      await cleanup();
    }
    _cleanups.clear();
  });

  group('AnnotationLayer', () {
    test('sets the layer dimensions and orders the annotations', () async {
      final h = await _render(_pdf({
        // Bottom-left link, listed first.
        5: '<< /Type /Annot /Subtype /Link /Rect [10 10 50 30] '
            '/A << /S /Named /N /NextPage >> >>',
        // Top-left link: it must come first in the DOM.
        6: '<< /Type /Annot /Subtype /Link /Rect [10 70 50 90] '
            '/A << /S /Named /N /PrevPage >> >>',
        // Empty annotations are ignored.
        7: '<< /Type /Annot /Subtype /Link /Rect [10 10 10 30] '
            '/A << /S /Named /N /FirstPage >> >>',
      }));

      final style = h.div.style;
      expect(style.width, contains('var(--total-scale-factor)'));
      expect(style.width, contains('200px'));
      expect(style.height, contains('100px'));
      expect(h.div.getAttribute('data-main-rotation'), '0');

      expect(h.layer.elements, hasLength(2));
      expect(h.maybeSection('7R'), isNull);
      final children = h.div.children;
      expect(children.length, 2);
      expect(children.item(0)!.getAttribute('data-annotation-id'), '6R');
      expect(children.item(1)!.getAttribute('data-annotation-id'), '5R');

      final section = h.section('5R');
      expect(section.style.left, '5%');
      expect(section.style.top, '70%');
      expect(section.style.width, '20%');
      expect(section.style.height, '20%');
      final z5 = int.parse(section.style.zIndex);
      final z6 = int.parse(h.section('6R').style.zIndex);
      expect(z6 - z5, 2);
      // The link is the content element and gets the internal id.
      expect(section.querySelector('a')!.id, '${annotationPrefix}5R');

      h.layer.update(
        viewport: h.page.getViewport(scale: 2, rotation: 90),
      );
      expect(h.div.getAttribute('data-main-rotation'), '90');
      expect(_isHidden(h.div), isFalse);

      h.layer.togglePointerEvents(false);
      expect(h.div.classList.contains('disabled'), isTrue);
      h.layer.togglePointerEvents(true);
      expect(h.div.classList.contains('disabled'), isFalse);
    });

    test('binds links to every kind of action', () async {
      final links = _Links();
      final downloads = _Downloads();
      final h = await _render(
        _pdf(
          {
            5: '<< /Type /Annot /Subtype /Link /Rect [10 10 50 30] '
                '/Border [0 0 2] /C [1 0 0] '
                '/A << /S /URI /URI (https://example.com/doc.pdf) >> >>',
            6: '<< /Type /Annot /Subtype /Link /Rect [60 10 100 30] '
                '/Dest [3 0 R /Fit] >>',
            7: '<< /Type /Annot /Subtype /Link /Rect [110 10 150 30] '
                '/QuadPoints [110 30 150 30 110 10 150 10] '
                '/A << /S /Named /N /NextPage >> >>',
            8: '<< /Type /Annot /Subtype /Link /Rect [10 40 50 60] '
                '/QuadPoints [10 60 30 60 10 40 30 40] '
                '/A << /S /Named /N /PrevPage >> >>',
            9: '<< /Type /Annot /Subtype /Link /Rect [60 40 100 60] '
                '/A << /S /SetOCGState /State [/OFF 20 0 R] >> >>',
            10: '<< /Type /Annot /Subtype /Link /Rect [110 40 150 60] '
                '/A << /S /GoToE /T << /R /C /N (a.txt) >> >> >>',
            11: '<< /Type /Annot /Subtype /Link /Rect [160 40 190 60] '
                '/Dest (chapter2) >>',
            20: '<< /Type /OCG /Name (Layer) >>',
            21: '<< /Type /Filespec /F (a.txt) /UF (a.txt) '
                '/EF << /F 22 0 R >> /Desc (Attached file) >>',
            22: '<< /Length 3 >>\nstream\nabc\nendstream',
          },
          catalog: '/OCProperties << /OCGs [20 0 R] /D << /ON [20 0 R] >> >> '
              '/Names << /EmbeddedFiles << /Names [(a.txt) 21 0 R] >> >>',
        ),
        linkService: links,
        downloadManager: downloads,
      );

      web.HTMLAnchorElement link(String id) =>
          h.section(id).querySelector('a')! as web.HTMLAnchorElement;

      // URL.
      final external = link('5R');
      expect(external.href, 'https://example.com/doc.pdf');
      expect(external.getAttribute('data-element-id'), '5R');
      expect(h.section('5R').classList.contains('linkAnnotation'), isTrue);
      expect(h.section('5R').hasAttribute('data-internal-link'), isFalse);
      expect(h.section('5R').style.borderWidth, '2px');
      expect(h.section('5R').style.borderStyle, 'solid');
      expect(h.section('5R').style.borderColor, 'rgb(255, 0, 0)');
      // Links (and widgets) aren't focusable themselves.
      expect(h.section('5R').hasAttribute('tabindex'), isFalse);

      // Explicit destination.
      link('6R').click();
      expect(links.destinations.single, isA<List<Object?>>());
      expect(h.section('6R').hasAttribute('data-internal-link'), isTrue);

      // Named destination.
      expect(link('11R').getAttribute('href'), '#chapter2');
      link('11R').click();
      expect(links.destinations.last, 'chapter2');

      // Named actions; quadpoints covering the whole rect are ignored.
      link('7R').click();
      link('8R').click();
      expect(links.namedActions, ['NextPage', 'PrevPage']);
      expect(h.section('7R').querySelector('.quadrilateralsContainer'), isNull);
      final quads = h.section('8R').querySelector('.quadrilateralsContainer')!;
      final clipRect = quads.querySelector('clipPath rect')!;
      expect(clipRect.getAttribute('x'), '0');
      expect(clipRect.getAttribute('y'), '0');
      expect(clipRect.getAttribute('width'), '0.5');
      expect(clipRect.getAttribute('height'), '1');
      expect(
        h.section('8R').style.getPropertyValue('clip-path'),
        contains('clippath_8R'),
      );

      // SetOCGState.
      link('9R').click();
      expect(links.ocgActions.single['state'], ['OFF', '20R']);

      // Attachment.
      expect(link('10R').title, 'Attached file');
      link('10R').click();
      expect(downloads.calls.single.$2, 'a.txt');
      expect(utf8.decode(downloads.calls.single.$1), 'abc');
    });

    test('renders text annotations with their popup annotation', () async {
      final h = await _render(_pdf({
        5: '<< /Type /Annot /Subtype /Text /Rect [100 50 120 70] '
            '/Contents (Please revise) /T (Reviewer) /C [0 1 0] '
            '/M (D:20240102030405Z) /Popup 6 0 R >>',
        6: '<< /Type /Annot /Subtype /Popup /Rect [120 50 190 90] '
            '/Parent 5 0 R >>',
      }));

      final text = h.section('5R');
      expect(text.classList.contains('textAnnotation'), isTrue);
      expect(text.tabIndex, 0);
      final image = text.querySelector('img')! as web.HTMLImageElement;
      expect(image.getAttribute('src'), 'images/annotation-note.svg');
      expect(image.getAttribute('data-l10n-id'), 'pdfjs-text-annotation-type');
      expect(image.getAttribute('data-l10n-args'), '{"type":"Note"}');
      expect(text.getAttribute('aria-haspopup'), 'dialog');
      expect(text.classList.contains('popupTriggerArea'), isTrue);
      expect(text.classList.contains('highlightArea'), isTrue);

      final popup = h.section('6R');
      expect(text.nextElementSibling, popup);
      expect(popup.classList.contains('popupAnnotation'), isTrue);
      expect(popup.getAttribute('role'), 'comment');
      expect(popup.getAttribute('aria-controls'), '${annotationPrefix}5R');
      expect(popup.id, '${annotationPrefix}6R');
      expect(popup.querySelector('.popup'), isNull, reason: 'lazily created');
      expect(_isHidden(popup), isTrue);

      text.click();
      expect(_isHidden(popup), isFalse);
      // Next to the parent annotation: (100 + 22 + 5) / 200 and (100-70)/100.
      expect(popup.style.left, '63.5%');
      expect(popup.style.top, '30%');
      final content = popup.querySelector('.popup')! as web.HTMLElement;
      expect(content.style.backgroundColor, contains('color-mix'));
      expect(content.querySelector('.header .title')!.textContent, 'Reviewer');
      final time = content.querySelector('time.popupDate')!;
      expect(time.getAttribute('datetime'), '2024-01-02T03:04:05.000Z');
      expect(
        jsonDecode(time.getAttribute('data-l10n-args')!),
        {'dateObj': DateTime.utc(2024, 1, 2, 3, 4, 5).millisecondsSinceEpoch},
      );
      final paragraph = content.querySelector('p.richText.popupContent')!;
      expect(paragraph.textContent, 'Please revise');

      // Pinned: leaving the trigger doesn't hide it; a second click does.
      text.dispatchEvent(web.PointerEvent('pointerleave'));
      expect(_isHidden(popup), isFalse);
      text.click();
      expect(_isHidden(popup), isTrue);

      // Hovering shows/hides it.
      text.dispatchEvent(web.PointerEvent('pointerenter'));
      expect(_isHidden(popup), isFalse);
      text.dispatchEvent(web.PointerEvent('pointerleave'));
      expect(_isHidden(popup), isTrue);

      // Keyboard.
      text.dispatchEvent(
        web.KeyboardEvent('keydown', web.KeyboardEventInit(key: 'Enter')),
      );
      expect(_isHidden(popup), isFalse);
      text.dispatchEvent(
        web.KeyboardEvent('keydown', web.KeyboardEventInit(key: 'Escape')),
      );
      expect(_isHidden(popup), isTrue);

      // hide()/show() of the annotation force-hide/restore its popup.
      text.click();
      final element = h.layer.elements.single;
      element.hide();
      expect(_isHidden(text), isTrue);
      expect(_isHidden(popup), isTrue);
      element.show();
      expect(_isHidden(text), isFalse);
      expect(_isHidden(popup), isFalse);
    });

    test('creates popups for annotations without a popup annotation', () async {
      final h = await _render(_pdf({
        5: '<< /Type /Annot /Subtype /Text /Rect [10 50 30 70] /Open true '
            '/Contents (Rich) '
            '/RC (<body xmlns="http://www.w3.org/1999/xhtml">'
            '<p>Hello <b>bold</b></p></body>) >>',
      }));

      final popup = h.section('popup_5R');
      expect(h.section('5R').nextElementSibling, popup);
      expect(popup.classList.contains('popupAnnotation'), isTrue);
      expect(popup.classList.contains('norotate'), isTrue);
      expect(_isHidden(popup), isTrue);
      h.section('5R').click();
      expect(_isHidden(popup), isFalse);
      // The contents differ from the rich text: the plain text is used.
      expect(popup.querySelector('.popupContent')!.textContent, 'Rich');
    });

    test('renders rich text popups through the XFA layer', () async {
      final h = await _render(_pdf({
        5: '<< /Type /Annot /Subtype /Text /Rect [10 50 30 70] '
            '/RC (<body xmlns="http://www.w3.org/1999/xhtml">'
            '<p>Hello <b>bold</b></p></body>) >>',
      }));
      h.section('5R').click();
      final content =
          h.section('popup_5R').querySelector('.richText.popupContent')!;
      expect(content.querySelector('b')!.textContent, 'bold');
      expect(content.textContent, 'Hello bold');
    });

    test('renders markup annotations with invisible popup triggers', () async {
      final h = await _render(_pdf({
        5: '<< /Type /Annot /Subtype /Line /Rect [10 10 60 40] '
            '/L [10 10 60 40] /C [0 0 1] /Contents (Line note) >>',
        6: '<< /Type /Annot /Subtype /Square /Rect [100 10 150 40] '
            '/Border [0 0 2] /C [1 0 0] /Contents (Square note) >>',
        7: '<< /Type /Annot /Subtype /Circle /Rect [100 50 150 90] '
            '/Border [0 0 2] /C [1 0 0] >>',
        8: '<< /Type /Annot /Subtype /PolyLine /Rect [10 50 60 90] '
            '/Vertices [10 50 30 90 60 50] /C [0 0 1] >>',
        9: '<< /Type /Annot /Subtype /Polygon /Rect [60 50 100 90] '
            '/Vertices [60 50 80 90 100 50] /C [0 0 1] >>',
        10: '<< /Type /Annot /Subtype /Caret /Rect [160 10 170 20] '
            '/Contents (Insert) >>',
      }));

      final line = h.section('5R');
      expect(line.classList.contains('lineAnnotation'), isTrue);
      final svgLine = line.querySelector('svg line')!;
      final rect = (h.data('5R')['rect'] as List).cast<num>();
      expect(svgLine.getAttribute('x1'), '${(rect[2] - 10).round()}');
      expect(svgLine.getAttribute('stroke'), 'transparent');
      expect(svgLine.getAttribute('fill'), 'transparent');
      expect(svgLine.getAttribute('stroke-width'), isNot('0'));
      // The popup is bound to the line, not to the whole container.
      expect(svgLine.classList.contains('popupTriggerArea'), isTrue);
      expect(line.classList.contains('popupTriggerArea'), isFalse);
      expect(line.classList.contains('highlightArea'), isTrue);
      expect(h.maybeSection('popup_5R'), isNotNull);

      final square = h.section('6R').querySelector('svg rect')!;
      expect(square.getAttribute('x'), '1');
      expect(square.getAttribute('width'), '48');
      expect(square.getAttribute('stroke-width'), '2');
      expect(h.section('6R').style.borderWidth, isEmpty);

      final circle = h.section('7R').querySelector('svg ellipse')!;
      expect(circle.getAttribute('cx'), '25');
      expect(circle.getAttribute('rx'), '24');
      expect(h.maybeSection('popup_7R'), isNull);

      expect(
        h.section('8R').querySelector('svg polyline')!.getAttribute('points'),
        '0,40 20,0 50,40',
      );
      expect(h.section('9R').classList.contains('polygonAnnotation'), isTrue);
      expect(h.section('9R').querySelector('svg polygon'), isNotNull);

      expect(h.section('10R').classList.contains('caretAnnotation'), isTrue);
      expect(h.maybeSection('popup_10R'), isNotNull);
    });

    test('renders ink, highlight, text markup and stamp annotations', () async {
      final links = _Links();
      final h = await _render(
        _pdf({
          5: '<< /Type /Annot /Subtype /Ink /Rect [10 10 60 40] '
              '/InkList [[10 10 20 20 30 15]] /C [0 0 1] /CA 0.5 >>',
          6: '<< /Type /Annot /Subtype /Highlight /Rect [70 10 120 40] '
              '/QuadPoints [70 40 90 40 70 30 90 30 100 20 120 20 100 10 120 10] '
              '/C [1 1 0] >>',
          7: '<< /Type /Annot /Subtype /Underline /Rect [10 50 60 60] '
              '/QuadPoints [10 60 60 60 10 50 60 50] /C [1 0 0] >>',
          8: '<< /Type /Annot /Subtype /Squiggly /Rect [70 50 120 60] '
              '/QuadPoints [70 60 120 60 70 50 120 50] /C [1 0 0] >>',
          9: '<< /Type /Annot /Subtype /StrikeOut /Rect [130 50 180 60] '
              '/QuadPoints [130 60 180 60 130 50 180 50] /C [1 0 0] >>',
          10: '<< /Type /Annot /Subtype /Stamp /Rect [130 10 180 40] '
              '/Name /Approved >>',
          11: '<< /Type /Annot /Subtype /FreeText /Rect [10 70 100 90] '
              '/Contents (Free text) /DA (/Helv 10 Tf 1 0 0 rg) >>',
        }),
        linkService: links,
      );

      final ink = h.section('5R');
      expect(ink.classList.contains('inkAnnotation'), isTrue);
      final g = ink.querySelector('svg g')!;
      expect(g.getAttribute('transform'), 'translate(-10,40) scale(1,-1)');
      expect(g.getAttribute('stroke-linecap'), 'round');
      expect(
        g.querySelector('polyline')!.getAttribute('points'),
        '10,10,20,20,30,15',
      );

      final highlight = h.section('6R');
      expect(highlight.classList.contains('highlightAnnotation'), isTrue);
      expect(highlight.querySelector('.quadrilateralsContainer'), isNotNull);
      expect(h.section('7R').classList.contains('underlineAnnotation'), isTrue);
      expect(h.section('8R').classList.contains('squigglyAnnotation'), isTrue);
      expect(h.section('9R').classList.contains('strikeoutAnnotation'), isTrue);
      // Quadpoints covering the whole rectangle don't need a clip path.
      expect(h.section('7R').querySelector('.quadrilateralsContainer'), isNull);

      final stamp = h.section('10R');
      expect(stamp.classList.contains('stampAnnotation'), isTrue);
      expect(stamp.getAttribute('role'), 'img');

      final freeText = h.section('11R');
      expect(freeText.classList.contains('freeTextAnnotation'), isTrue);
      final lines = freeText.querySelector('.annotationTextContent')!;
      expect(lines.getAttribute('role'), 'comment');
      expect(lines.querySelector('span')!.textContent, 'Free text');
      // The text content is the content element.
      expect(lines.id, '${annotationPrefix}11R');

      // Editable annotations.
      final editable = {
        for (final element in h.layer.getEditableAnnotations())
          element.data['id']: element.annotationEditorType,
      };
      expect(editable['5R'], AnnotationEditorType.ink);
      expect(editable['6R'], AnnotationEditorType.highlight);
      expect(editable['11R'], AnnotationEditorType.freetext);
      expect(h.layer.hasEditableAnnotations(), isTrue);
      expect(h.layer.getEditableAnnotation('11R')!.container, freeText);

      freeText.dispatchEvent(web.MouseEvent('dblclick'));
      final event = links.eventBus.named('switchannotationeditormode').single;
      expect(event['mode'], AnnotationEditorType.freetext);
      expect(event['editId'], '11R');
      expect(event['mustEnterInEditMode'], isTrue);
    });

    test('updates and resets edited annotations', () async {
      final h = await _render(_pdf({
        5: '<< /Type /Annot /Subtype /FreeText /Rect [10 70 100 90] '
            '/Contents (Free text) /DA (/Helv 10 Tf 1 0 0 rg) >>',
        6: '<< /Type /Annot /Subtype /Ink /Rect [10 10 60 40] '
            '/InkList [[10 10 20 20 30 15]] /C [0 0 1] >>',
      }));
      final freeText = h.layer.getEditableAnnotation('5R')!;
      final section = h.section('5R');
      expect(section.style.left, '5%');

      freeText.updateEdited(
        rect: [20, 60, 110, 80],
        popup: const EditorCommentData(text: 'Edited'),
      );
      expect(section.style.left, '10%');
      expect(section.style.top, '20%');
      expect(section.style.width, '45%');
      expect(freeText.extraPopupElement, isNotNull);

      freeText.resetEdited();
      expect(section.style.left, '5%');
      expect(section.style.top, '10%');

      final ink = h.layer.getEditableAnnotation('6R')! as InkAnnotationElement;
      ink.updateEdited(
        thickness: 3,
        points: [
          [1, 2, 3, 4],
        ],
        rect: [0, 0, 50, 30],
      );
      final g = h.section('6R').querySelector('svg g')!;
      expect(g.getAttribute('stroke-width'), '3');
      expect(g.querySelector('polyline')!.getAttribute('points'), '1,2,3,4');
      expect(g.getAttribute('transform'), 'translate(0,30) scale(1,-1)');
      expect(g.parentElement!.getAttribute('viewBox'), '0 0 50 30');

      ink.updateEdited(deleted: true);
      ink.hide();
      expect(_isHidden(h.section('6R')), isTrue);
    });

    test('downloads file attachments', () async {
      final links = _Links();
      final downloads = _Downloads();
      final h = await _render(
        _pdf({
          5: '<< /Type /Annot /Subtype /FileAttachment /Rect [10 10 30 30] '
              '/FS 20 0 R /Name /Paperclip /Contents (See attached) >>',
          6: '<< /Type /Annot /Subtype /FileAttachment /Rect [40 10 60 30] '
              '/FS 20 0 R /CA 0.5 >>',
          20: '<< /Type /Filespec /F (a.txt) /UF (a.txt) '
              '/EF << /F 21 0 R >> >>',
          21: '<< /Length 3 >>\nstream\nabc\nendstream',
        }),
        linkService: links,
        downloadManager: downloads,
      );

      final events = links.eventBus.named('fileattachmentannotation').toList();
      expect(events, hasLength(2));
      expect(events.first['filename'], 'a.txt');

      final section = h.section('5R');
      final trigger = section.querySelector('img')! as web.HTMLImageElement;
      expect(trigger.getAttribute('src'), 'images/annotation-paperclip.svg');
      expect(trigger.classList.contains('popupTriggerArea'), isTrue);
      expect(h.maybeSection('popup_5R'), isNotNull);

      trigger.dispatchEvent(web.MouseEvent('dblclick'));
      expect(downloads.calls, hasLength(1));
      expect(utf8.decode(downloads.calls.single.$1), 'abc');
      section.dispatchEvent(web.KeyboardEvent(
        'keydown',
        web.KeyboardEventInit(key: 'Enter', ctrlKey: true),
      ));
      expect(downloads.calls, hasLength(2));

      final pushPin = h.section('6R').querySelector('img')!;
      expect(pushPin.getAttribute('src'), 'images/annotation-pushpin.svg');
    });

    test('injects link annotations', () async {
      final links = _Links();
      final h = await _render(
        _pdf({
          5: '<< /Type /Annot /Subtype /Link /Rect [10 10 50 30] '
              '/A << /S /Named /N /NextPage >> >>',
        }),
        linkService: links,
      );
      await h.layer.addLinkAnnotations([
        {
          'id': 'inferred_1',
          'annotationType': AnnotationType.link,
          'rect': [10.0, 70.0, 50.0, 90.0],
          'url': 'https://example.org/',
        },
      ]);
      final children = h.div.children;
      expect(children.length, 2);
      expect(
          children.item(0)!.getAttribute('data-annotation-id'), 'inferred_1');
      final link = h.section('inferred_1').querySelector('a')!;
      expect(link.id, '${annotationPrefix}inferred_1');
      expect(link.getAttribute('href'), 'https://example.org/');
    });

    test('integrates the accessibility manager and the structure tree',
        () async {
      final accessibility = _Accessibility();
      final h = await _render(
        _pdf({
          5: '<< /Type /Annot /Subtype /Link /Rect [10 10 50 30] '
              '/A << /S /Named /N /NextPage >> >>',
        }),
        accessibilityManager: accessibility,
        structTreeLayer: _StructTree(),
      );
      final link = h.section('5R').querySelector('a')!;
      expect(link.getAttribute('aria-label'), 'label of ${annotationPrefix}5R');
      expect(accessibility.added.single, link);
    });

    test('moves the rendered annotation canvases into the layer', () async {
      final canvas =
          web.document.createElement('canvas') as web.HTMLCanvasElement;
      final h = await _render(
        _pdf({
          5: '<< /Type /Annot /Subtype /FreeText /Rect [10 70 100 90] '
              '/Contents (Free text) /DA (/Helv 10 Tf 1 0 0 rg) >>',
        }),
        annotationCanvasMap: {'5R': canvas},
      );
      final section = h.section('5R');
      expect(section.firstElementChild, canvas);
      expect(canvas.className, 'annotationContent');
      final element = h.layer.getEditableAnnotation('5R')!;
      expect(element.canvas, canvas);
    });

    test('renders comment buttons with a comment manager', () async {
      final comments = _Comments();
      final h = await _render(
        _pdf({
          5: '<< /Type /Annot /Subtype /Text /Rect [100 50 120 70] '
              '/Contents (Comment) /C [1 0 0] /Popup 6 0 R >>',
          6: '<< /Type /Annot /Subtype /Popup /Rect [120 50 190 90] '
              '/Parent 5 0 R >>',
          7: '<< /Type /Annot /Subtype /Square /Rect [10 10 50 40] '
              '/C [0 0 1] /Contents (Own button) >>',
        }),
        commentManager: comments,
        enableComment: true,
      );

      // No popup section: the comment manager shows the comments.
      expect(h.maybeSection('6R'), isNull);
      expect(h.maybeSection('popup_7R'), isNull);

      final text = h.section('5R');
      final button = text.nextElementSibling! as web.HTMLButtonElement;
      expect(button.className, 'annotationCommentButton');
      expect(button.getAttribute('aria-controls'), 'commentPopup');
      expect(button.style.left, 'calc(61%)');
      expect(button.style.top, contains('30%'));
      expect(button.style.backgroundColor, 'rgb(255, 0, 0)');

      button.click();
      final (popup, isSelected, visibility, isEditable) =
          comments.toggles.single;
      expect(isSelected, isTrue);
      expect(visibility, isNull);
      expect(isEditable, isTrue);
      expect(popup.comment, 'Comment');
      expect(popup.getData()['contentsObj'], {'str': 'Comment'});

      popup.editComment();
      expect(comments.dialogs.single.$1, popup);

      // Editing the comment of an existing annotation goes to the storage.
      popup.comment = 'Updated';
      final stored =
          h.storage.getRawValue('${annotationEditorPrefix}5R') as Map;
      expect(stored['popup'], {'deleted': false, 'contents': 'Updated'});
      expect(h.layer.elements.first.commentText, 'Updated');

      // The square has its own button: the shape triggers the popup.
      final shape = h.section('7R').querySelector('svg rect')!;
      expect(shape.classList.contains('popupTriggerArea'), isTrue);
      shape.dispatchEvent(web.PointerEvent('pointerenter'));
      expect(comments.toggles.last.$3, isTrue);
    });
  });

  group('Widget annotations', () {
    Uint8List textFields() => _pdf(
          {
            5: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (Ada) '
                '/Rect [10 70 100 90] /MaxLen 10 /Ff 2 '
                '/DA (/Helv 12 Tf 0 0 1 rg) /MK << /BG [1 1 0] >> /Q 1 >>',
            6: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (notes) '
                '/V (Line1\\nLine2) /Ff 4096 /Rect [10 40 100 65] >>',
            7: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (pin) /Ff 8192 '
                '/Rect [110 70 190 90] >>',
            8: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (code) /V (12 34) '
                '/MaxLen 4 /Ff 16777216 /Rect [110 40 190 60] >>',
            9: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (locked) /V (x) '
                '/Ff 1 /Rect [110 10 190 30] >>',
          },
          acroForm: '<< /Fields [5 0 R 6 0 R 7 0 R 8 0 R 9 0 R] '
              '/DA (/Helv 0 Tf 0 g) >>',
        );

    test('text widgets synchronize their value with the storage', () async {
      final h = await _render(textFields());

      final section = h.section('5R');
      expect(section.classList.contains('textWidgetAnnotation'), isTrue);
      final input = h.input('5R');
      expect(input.getAttribute('value'), 'Ada');
      expect(input.value, 'Ada');
      expect(input.type, 'text');
      expect(input.name, 'name');
      expect(input.maxLength, 10);
      expect(input.tabIndex, 0);
      expect(input.getAttribute('required'), 'true');
      expect(input.getAttribute('aria-required'), 'true');
      expect(input.id, '${annotationPrefix}5R');
      expect(input.style.backgroundColor, 'rgb(255, 255, 0)');
      expect(input.style.color, 'rgb(0, 0, 255)');
      expect(input.style.textAlign, 'center');
      expect(input.style.fontSize, contains('12px'));

      input.value = 'Grace';
      input.dispatchEvent(web.Event('input'));
      expect(h.storage.getRawValue('5R'), {'value': 'Grace'});

      input.dispatchEvent(web.Event('resetform'));
      expect(input.value, '');

      final textarea = h.element('6R') as web.HTMLTextAreaElement;
      expect(textarea.value, 'Line1\nLine2');
      expect(textarea.getAttribute('aria-required'), 'false');
      textarea.value = 'Updated';
      textarea.dispatchEvent(web.Event('input'));
      expect(h.storage.getRawValue('6R'), {'value': 'Updated'});

      expect(h.input('7R').type, 'password');

      final comb = h.input('8R');
      expect(comb.classList.contains('comb'), isTrue);
      expect(comb.style.letterSpacing, contains('20px'));
      expect(comb.maxLength, 4);

      expect(h.input('9R').disabled, isTrue);
    });

    test('text widgets use the stored values and limits', () async {
      final h = await _render(
        textFields(),
        beforeRender: (storage) {
          storage.setValue('5R', {'value': 'Stored value'});
          storage.setValue('6R', {'formattedValue': 'Formatted'});
          storage.setValue('8R', {'formattedValue': '1 2'});
        },
      );
      // Truncated to the max length.
      expect(h.input('5R').value, 'Stored val');
      expect(h.element('6R').textContent, 'Formatted');
      // Comb fields don't show the spaces of the formatted value.
      expect(h.input('8R').value, '12');
    });

    test('text widgets update their siblings', () async {
      final h = await _render(_pdf(
        {
          5: '<< /FT /Tx /T (shared) /V (same) /Kids [6 0 R 7 0 R] >>',
          6: '<< /Type /Annot /Subtype /Widget /Parent 5 0 R '
              '/Rect [10 10 90 30] >>',
          7: '<< /Type /Annot /Subtype /Widget /Parent 5 0 R '
              '/Rect [110 10 190 30] >>',
        },
        acroForm: '<< /Fields [5 0 R] >>',
      ));
      final first = h.input('6R'), second = h.input('7R');
      expect(first.name, 'shared');
      expect(second.value, 'same');
      first.value = 'changed';
      first.dispatchEvent(web.Event('input'));
      expect(second.value, 'changed');
      expect(h.storage.getRawValue('7R'), {'value': 'changed'});
    });

    test('renders read-only text when forms are not rendered', () async {
      final h = await _render(textFields(), renderForms: false);
      final div = h.section('5R').querySelector('div')! as web.HTMLElement;
      expect(div.textContent, 'Ada');
      expect(div.style.display, 'table-cell');
      expect(h.div.querySelector('input'), isNull);
      // Empty fields aren't rendered.
      expect(h.maybeSection('7R'), isNull);
    });

    Uint8List buttons() => _pdf(
          {
            5: '<< /Type /Annot /Subtype /Widget /FT /Btn /T (agree) /V /Yes '
                '/AS /Yes /Rect [10 70 30 90] '
                '/AP << /N << /Yes 30 0 R /Off 30 0 R >> >> >>',
            6: '<< /Type /Annot /Subtype /Widget /FT /Btn /T (other) /V /Off '
                '/AS /Off /Rect [40 70 60 90] '
                '/AP << /N << /Yes 30 0 R /Off 30 0 R >> >> >>',
            7: '<< /FT /Btn /Ff 49152 /T (color) /V /B '
                '/Kids [8 0 R 9 0 R] >>',
            8: '<< /Type /Annot /Subtype /Widget /Parent 7 0 R '
                '/Rect [10 40 30 60] /AS /Off /Border [0 0 1] /MK << /BC [0 0 0] >> '
                '/AP << /N << /A 30 0 R /Off 30 0 R >> >> >>',
            9: '<< /Type /Annot /Subtype /Widget /Parent 7 0 R '
                '/Rect [40 40 60 60] /AS /B '
                '/AP << /N << /B 30 0 R /Off 30 0 R >> >> >>',
            30: '<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] '
                '/Length 0 >>\nstream\n\nendstream',
          },
          annots: [5, 6, 8, 9],
          acroForm: '<< /Fields [5 0 R 6 0 R 7 0 R] >>',
        );

    test('checkboxes and radio buttons', () async {
      final h = await _render(buttons());

      final agree = h.input('5R');
      expect(h.section('5R').classList.contains('checkBox'), isTrue);
      expect(agree.type, 'checkbox');
      expect(agree.checked, isTrue);
      expect(agree.getAttribute('exportValue'), 'Yes');
      expect(agree.name, 'agree');
      agree.click();
      expect(h.storage.getRawValue('5R'), {'value': false});
      agree.click();
      expect(h.storage.getRawValue('5R'), {'value': true});
      agree.dispatchEvent(web.Event('resetform'));
      expect(agree.checked, isFalse);

      expect(h.input('6R').checked, isFalse);

      final a = h.input('8R'), b = h.input('9R');
      expect(h.section('8R').classList.contains('radioButton'), isTrue);
      expect(a.type, 'radio');
      expect(a.name, 'color');
      expect(a.checked, isFalse);
      expect(b.checked, isTrue);
      expect(h.section('8R').style.borderRadius, contains('calc(20px'));
      a.click();
      expect(h.storage.getRawValue('8R'), {'value': true});
      expect(h.storage.getRawValue('9R'), {'value': false});
    });

    test('checkboxes use the value set by scripting in the storage', () async {
      final h = await _render(
        buttons(),
        beforeRender: (storage) => storage.setValue('6R', {'value': 'Yes'}),
      );
      expect(h.input('6R').checked, isTrue);
      expect(h.storage.getRawValue('6R'), {'value': true});
    });

    Uint8List choices() => _pdf(
          {
            5: '<< /Type /Annot /Subtype /Widget /FT /Ch /T (country) /V (pt) '
                '/Ff 131072 /Opt [[(br) (Brazil)] [(pt) (Portugal)]] '
                '/Rect [10 70 90 90] /DA (/Helv 10 Tf 0 g) >>',
            6: '<< /Type /Annot /Subtype /Widget /FT /Ch /T (letters) '
                '/V [(a) (c d)] /Ff 2097152 /Opt [(a) (b) (c d)] '
                '/Rect [10 10 90 60] >>',
            7: '<< /Type /Annot /Subtype /Widget /FT /Ch /T (empty) '
                '/Ff 131072 /Opt [(x) (y)] /Rect [110 70 190 90] >>',
          },
          acroForm: '<< /Fields [5 0 R 6 0 R 7 0 R] >>',
        );

    test('choice widgets store their selection', () async {
      final h = await _render(choices());

      final combo = h.element('5R') as web.HTMLSelectElement;
      expect(
          h.section('5R').classList.contains('choiceWidgetAnnotation'), isTrue);
      expect(_optionValues(combo), ['br', 'pt']);
      expect(combo.value, 'pt');
      expect(combo.multiple, isFalse);
      expect(combo.style.fontSize, contains('var(--total-scale-factor)'));
      combo.value = 'br';
      combo.dispatchEvent(web.Event('input'));
      expect(h.storage.getRawValue('5R'), {'value': 'br'});
      combo.value = 'pt';
      // No default value: nothing is selected, hence the browser falls back
      // to the first option.
      combo.dispatchEvent(web.Event('resetform'));
      expect(_selectedValues(combo), ['br']);

      final list = h.element('6R') as web.HTMLSelectElement;
      expect(list.size, 3);
      expect(list.multiple, isTrue);
      expect(_selectedValues(list), ['a', 'c d']);
      final third = list.options.item(2)! as web.HTMLOptionElement;
      // Spaces are replaced by non-breaking spaces.
      expect(third.textContent, 'c d');
      expect(third.getAttribute('display-value'), 'c d');
      (list.options.item(1)! as web.HTMLOptionElement).selected = true;
      list.dispatchEvent(web.Event('input'));
      expect(h.storage.getRawValue('6R'), {
        'value': ['a', 'b', 'c d'],
      });

      // Combo boxes without a value get a hidden empty entry.
      final empty = h.element('7R') as web.HTMLSelectElement;
      expect(_optionValues(empty), [' ', 'x', 'y']);
      expect(empty.value, ' ');
      empty.value = 'y';
      empty.dispatchEvent(web.Event('input'));
      expect(_optionValues(empty), ['x', 'y']);
      expect(h.storage.getRawValue('7R'), {'value': 'y'});
    });

    test('push buttons reset the form', () async {
      final links = _Links();
      final pdf = _pdf(
        {
          5: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (Ada) '
              '/Rect [10 70 100 90] >>',
          6: '<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 65536 /T (reset) '
              '/Rect [10 10 60 30] /A << /S /ResetForm >> >>',
          7: '<< /Type /Annot /Subtype /Widget /FT /Sig /T (sig) '
              '/Rect [110 10 190 30] >>',
        },
        acroForm: '<< /Fields [5 0 R 6 0 R 7 0 R] >>',
      );
      final h = await _render(
        pdf,
        linkService: links,
        enableScripting: true,
        fieldObjects: {
          'name': [
            {'id': '5R', 'type': 'text', 'defaultValue': 'Default', 'page': 0},
          ],
        },
      );
      final reset = h.section('6R');
      expect(reset.classList.contains('pushButton'), isTrue);
      expect(reset.classList.contains('buttonWidgetAnnotation'), isTrue);
      expect(reset.hasAttribute('data-internal-link'), isTrue);

      final input = h.input('5R');
      input.value = 'Changed';
      input.dispatchEvent(web.Event('input'));
      (reset.querySelector('a')! as web.HTMLAnchorElement).click();
      expect(h.storage.getRawValue('5R'), {'value': 'Default'});
      // `resetform` restores the default field value (none here).
      expect(input.value, '');
      final detail = links.eventBus.sandboxDetails().single;
      expect(detail['name'], 'ResetForm');
      expect(detail['ids'], ['5R']);

      // Signatures are only rendered when they have their own canvas.
      expect(h.maybeSection('7R'), isNull);
    });
  });

  group('Scripting', () {
    Uint8List scripted() => _pdf(
          {
            5: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (js) /V (start) '
                '/Rect [10 70 100 90] '
                '/AA << /K << /S /JavaScript /JS (1;) >> '
                '/Fo << /S /JavaScript /JS (2;) >> '
                '/D << /S /JavaScript /JS (3;) >> >> >>',
            6: '<< /Type /Annot /Subtype /Widget /FT /Btn /T (check) /V /Yes '
                '/AS /Yes /Rect [110 70 130 90] '
                '/AP << /N << /Yes 30 0 R /Off 30 0 R >> >> >>',
            7: '<< /Type /Annot /Subtype /Widget /FT /Ch /T (country) /V (pt) '
                '/Ff 131072 /Opt [[(br) (Brazil)] [(pt) (Portugal)]] '
                '/Rect [10 40 90 60] /AA << /K << /S /JavaScript /JS (4;) >> >> >>',
            8: '<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 65536 /T (run) '
                '/Rect [110 40 160 60] /A << /S /JavaScript /JS (5;) >> >>',
            9: '<< /FT /Btn /Ff 49152 /T (color) /V /B /Kids [10 0 R 11 0 R] >>',
            10: '<< /Type /Annot /Subtype /Widget /Parent 9 0 R '
                '/Rect [10 10 30 30] /AS /Off '
                '/AP << /N << /A 30 0 R /Off 30 0 R >> >> >>',
            11: '<< /Type /Annot /Subtype /Widget /Parent 9 0 R '
                '/Rect [40 10 60 30] /AS /B '
                '/AP << /N << /B 30 0 R /Off 30 0 R >> >> >>',
            30: '<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] '
                '/Length 0 >>\nstream\n\nendstream',
          },
          annots: [5, 6, 7, 8, 10, 11],
          acroForm: '<< /Fields [5 0 R 6 0 R 7 0 R 8 0 R 9 0 R] >>',
        );

    Future<(_Harness, _Links)> renderScripted({
      void Function(AnnotationStorage storage)? beforeRender,
    }) async {
      final links = _Links();
      final h = await _render(
        scripted(),
        linkService: links,
        enableScripting: true,
        hasJSActions: true,
        beforeRender: beforeRender,
      );
      return (h, links);
    }

    test('text widgets dispatch their events in the sandbox', () async {
      final (h, links) = await renderScripted();
      final input = h.input('5R');

      input.dispatchEvent(web.FocusEvent('focus'));
      final focus = links.eventBus.sandboxDetails().last;
      expect(focus['name'], 'Focus');
      expect(focus['id'], '5R');
      expect(focus['value'], 'start');

      input.dispatchEvent(web.MouseEvent(
        'mousedown',
        web.MouseEventInit(shiftKey: true, ctrlKey: true),
      ));
      final mouse = links.eventBus.sandboxDetails().last;
      expect(mouse['name'], 'Mouse Down');
      expect(mouse['shift'], isTrue);
      expect(mouse['modifier'], isTrue);

      input.value = 'typed';
      input.dispatchEvent(
        web.KeyboardEvent('keydown', web.KeyboardEventInit(key: 'Enter')),
      );
      final commit = links.eventBus.sandboxDetails().last;
      expect(commit['name'], 'Keystroke');
      expect(commit['value'], 'typed');
      expect(commit['willCommit'], isTrue);
      expect(commit['commitKey'], 2);

      final beforeInput = web.InputEvent(
        'beforeinput',
        web.InputEventInit(
            data: 'x', inputType: 'insertText', cancelable: true),
      );
      input.dispatchEvent(beforeInput);
      expect(beforeInput.defaultPrevented, isTrue);
      final keystroke = links.eventBus.sandboxDetails().last;
      expect(keystroke['name'], 'Keystroke');
      expect(keystroke['change'], 'x');
      expect(keystroke['willCommit'], isFalse);
    });

    test('text widgets are updated from the sandbox', () async {
      final (h, links) = await renderScripted();
      final input = h.input('5R');
      final section = h.section('5R');

      _dispatchFromSandbox(input, {
        'value': 'Hello',
        'bgColor': ['RGB', 1, 0, 0],
        'textColor': ['G', 0],
        'hidden': true,
        'userName': 'Tooltip',
        'readonly': true,
        'required': true,
      });
      expect(input.value, 'Hello');
      final stored = h.storage.getRawValue('5R') as Map;
      expect(stored['value'], 'Hello');
      expect(stored['backgroundColor'], [255, 0, 0]);
      expect(stored['noView'], isTrue);
      expect(input.style.backgroundColor, 'rgb(255, 0, 0)');
      expect(input.style.color, 'rgb(0, 0, 0)');
      expect(section.style.visibility, 'hidden');
      expect(input.title, 'Tooltip');
      expect(input.disabled, isTrue);
      expect(input.getAttribute('required'), 'true');

      _dispatchFromSandbox(input, {'charLimit': 2});
      expect(input.getAttribute('maxLength'), '2');
      expect(input.value, 'He');
      final keystroke = links.eventBus.sandboxDetails().last;
      expect(keystroke['name'], 'Keystroke');
      expect(keystroke['value'], 'He');

      _dispatchFromSandbox(input, {'formattedValue': '1.00 EUR'});
      expect(input.value, '1.00 EUR');
      expect(
        (h.storage.getRawValue('5R') as Map)['formattedValue'],
        '1.00 EUR',
      );

      _dispatchFromSandbox(input, {
        'display': 0,
        'rotation': 90,
      });
      expect(section.style.visibility, 'visible');
      expect(section.getAttribute('data-main-rotation'), '270');
      expect((h.storage.getRawValue('5R') as Map)['rotation'], 90);
    });

    test('the stored scripting properties are applied when rendering',
        () async {
      final (h, _) = await renderScripted(
        beforeRender: (storage) => storage.setValue('5R', {
          'fillColor': ['RGB', 0, 0, 1],
        }),
      );
      expect(h.input('5R').style.backgroundColor, 'rgb(0, 0, 255)');
      final stored = h.storage.getRawValue('5R') as Map;
      expect(stored.containsKey('fillColor'), isFalse);
      expect(stored['backgroundColor'], [0, 0, 255]);
    });

    test('buttons are updated from the sandbox', () async {
      final (h, links) = await renderScripted();

      final check = h.input('6R');
      expect(check.checked, isTrue);
      _dispatchFromSandbox(check, {'value': 'Off'});
      expect(check.checked, isFalse);
      expect(h.storage.getRawValue('6R'), {'value': false});
      check.click();
      final action = links.eventBus.sandboxDetails().last;
      expect(action['name'], 'Action');
      expect(action['value'], isTrue);

      final a = h.input('10R'), b = h.input('11R');
      _dispatchFromSandbox(a, {'value': 'A'});
      expect(a.checked, isTrue);
      expect(b.checked, isFalse);
      expect(h.storage.getRawValue('10R'), {'value': true});
      expect(h.storage.getRawValue('11R'), {'value': false});

      // Push button with a JavaScript action.
      (h.section('8R').querySelector('a')! as web.HTMLAnchorElement).click();
      final run = links.eventBus.sandboxDetails().last;
      expect(run, {'id': '8R', 'name': 'Action'});
    });

    test('choice widgets are updated from the sandbox', () async {
      final (h, links) = await renderScripted();
      final select = h.element('7R') as web.HTMLSelectElement;

      _dispatchFromSandbox(select, {
        'insert': {
          'index': 0,
          'displayValue': 'Argentina',
          'exportValue': 'ar'
        },
      });
      expect(_optionValues(select), ['ar', 'br', 'pt']);
      expect((h.storage.getRawValue('7R') as Map)['items'], hasLength(3));

      _dispatchFromSandbox(select, {'value': 'br'});
      expect(select.value, 'br');
      expect((h.storage.getRawValue('7R') as Map)['value'], 'br');

      _dispatchFromSandbox(select, {'remove': 1});
      expect(_optionValues(select), ['ar', 'pt']);
      expect(_selectedValues(select), ['ar']);

      _dispatchFromSandbox(select, {
        'indices': [1]
      });
      expect(select.value, 'pt');

      _dispatchFromSandbox(select, {
        'items': [
          {'displayValue': 'One', 'exportValue': '1'},
          {'displayValue': 'Two', 'exportValue': '2'},
        ],
      });
      expect(_optionValues(select), ['1', '2']);
      expect(select.value, '1');

      _dispatchFromSandbox(select, {'editable': false});
      expect(select.disabled, isTrue);

      select.value = '2';
      select.dispatchEvent(web.Event('input'));
      final keystroke = links.eventBus
          .sandboxDetails()
          .lastWhere((detail) => detail['name'] == 'Keystroke');
      expect(keystroke['value'], 'One');
      expect(keystroke['change'], 'Two');
      expect(keystroke['changeEx'], '2');
      expect(keystroke['willCommit'], isFalse);

      _dispatchFromSandbox(select, {'clear': null});
      expect(select.options.length, 0);
      expect((h.storage.getRawValue('7R') as Map)['value'], isNull);
    });
  });

  test('rotated widgets swap their dimensions', () async {
    final h = await _render(_pdf(
      {
        5: '<< /Type /Annot /Subtype /Widget /FT /Tx /T (rot) '
            '/Rect [50 10 90 30] /MK << /R 90 >> >>',
      },
      acroForm: '<< /Fields [5 0 R] >>',
    ));
    final section = h.section('5R');
    expect(section.getAttribute('data-main-rotation'), '270');
    expect(section.style.width, '10%');
    expect(section.style.height, '40%');
  });

  test('renderRichText renders plain text lines', () {
    final container = web.document.createElement('div');
    renderRichText(
      html: 'first\nsecond',
      className: 'popupContent',
      container: container,
    );
    final p = container.firstElementChild! as web.HTMLParagraphElement;
    expect(p.classList.contains('richText'), isTrue);
    expect(p.classList.contains('popupContent'), isTrue);
    expect(p.dir, 'auto');
    expect(p.querySelectorAll('br').length, 1);
    expect(p.textContent, 'firstsecond');
  });
}
