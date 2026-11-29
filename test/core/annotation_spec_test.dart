// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Port of test/unit/annotation_spec.js.

import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/annotation.dart';
import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/evaluator.dart';
import 'package:dart_pdfjs/src/core/flate_stream.dart';
import 'package:dart_pdfjs/src/core/parser.dart';
import 'package:dart_pdfjs/src/core/pdf_manager.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/stream.dart';
import 'package:dart_pdfjs/src/core/worker.dart';
import 'package:dart_pdfjs/src/core/writer.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

import '../test_utils.dart';

part 'annotation_spec_widgets.dart';
part 'annotation_spec_markup.dart';

class PDFManagerMock extends LocalPdfManager {
  PDFManagerMock({String? docBaseUrl})
      : catalog = <String, dynamic>{'baseUrl': docBaseUrl},
        super(
          source: Uint8List(0),
          evaluatorOptions: const <String, dynamic>{
            'isOffscreenCanvasSupported': false,
          },
        );

  final Map<String, dynamic> catalog;
  final Map<String, dynamic> document = <String, dynamic>{};

  @override
  Future<dynamic> ensureCatalog(dynamic propOrAction, [List<dynamic>? args]) {
    return ensure(catalog, propOrAction, args);
  }

  @override
  Future<dynamic> ensureDoc(dynamic propOrAction, [List<dynamic>? args]) {
    return ensure(document, propOrAction, args);
  }
}

class HandlerMock {
  final List<Map<String, dynamic>> inputs = <Map<String, dynamic>>[];

  void send(String name, dynamic data) {
    inputs.add(<String, dynamic>{'name': name, 'data': data});
  }

  Future<dynamic> sendWithPromise(String name, dynamic data) async {
    throw UnsupportedError('Unsupported mock $name.');
  }
}

LocalIdFactory createIdFactory(int pageIndex) {
  return PageLocalIdFactory(pageIndex, null, PDFGlobalIdFactory('d0'));
}

const String cMapPath = 'test/assets/bcmaps/';

late PDFManagerMock pdfManagerMock;
late AnnotationGlobals annotationGlobalsMock;
late LocalIdFactory idFactoryMock;
final Map<String, dynamic> builtInCMapCache = <String, dynamic>{};
final HandlerMock handlerMock = HandlerMock();

/// Upstream shares one evaluator and assigns `partialEvaluator.xref` in each
/// test; the Dart evaluator's `xref` is final, hence a new evaluator (sharing
/// the caches) is created for every XRef.
final Map<String, dynamic> _standardFontDataCache = <String, dynamic>{};
final Map<String, dynamic> _systemFontCache = <String, dynamic>{};

PartialEvaluator createEvaluator(
  dynamic xref, [
  Map<String, dynamic>? options,
]) {
  return PartialEvaluator(
    xref: xref,
    handler: handlerMock,
    pageIndex: 0,
    idFactory: createIdFactory(/* pageIndex = */ 0),
    fontCache: RefSetCache(),
    builtInCMapCache: builtInCMapCache,
    standardFontDataCache: _standardFontDataCache,
    systemFontCache: _systemFontCache,
    options: options,
  );
}

/// `expect(data.<key>).toBeUndefined()`.
Matcher isUndefinedIn(String key) => isNot(contains(key));

Future<Annotation> createAnnotation(
  dynamic xref,
  Object? ref, [
  AnnotationGlobals? annotationGlobals,
]) async {
  final annotation = await AnnotationFactory.create(
    xref,
    ref,
    annotationGlobals ?? annotationGlobalsMock,
    idFactoryMock,
  );
  return annotation!;
}

Future<Map<String, dynamic>> createAnnotationData(
  dynamic xref,
  Object? ref, [
  AnnotationGlobals? annotationGlobals,
]) async {
  return (await createAnnotation(xref, ref, annotationGlobals)).data;
}

AnnotationParams baseParams(Dict dict, Ref ref) => AnnotationParams(
      dict: dict,
      ref: ref,
      annotationGlobals: annotationGlobalsMock,
      evaluatorOptions: pdfManagerMock.evaluatorOptions,
    );

void main() {
  setUpAll(() async {
    pdfManagerMock = PDFManagerMock();

    annotationGlobalsMock =
        (await AnnotationFactory.createGlobals(pdfManagerMock))!;

    for (final name in <String>['UniJIS-UTF16-H', 'Adobe-Japan1-UCS2']) {
      builtInCMapCache[name] = <String, dynamic>{
        'cMapData': File('$cMapPath$name.bcmap').readAsBytesSync(),
        'isCompressed': true,
      };
    }

    idFactoryMock = createIdFactory(/* pageIndex = */ 0);
  });

  group('AnnotationFactory', () {
    test('should get id for annotation', () async {
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Link'));

      final annotationRef = Ref.get(10, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
      ]);

      final data = await createAnnotationData(xref, annotationRef);
      expect(data['annotationType'], AnnotationType.link);
      expect(data['id'], '10R');
    });

    test(
        'should handle, and get fallback IDs for, annotations that are not '
        'indirect objects (issue 7569)', () async {
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Link'));

      final xref = XRefMock();
      final idFactory = createIdFactory(/* pageIndex = */ 0);

      final annotation1 = AnnotationFactory.create(
        xref,
        annotationDict,
        annotationGlobalsMock,
        idFactory,
      ).then((annotation) {
        expect(annotation!.data['annotationType'], AnnotationType.link);
        expect(annotation.data['id'], 'annot_p0_1');
      });

      final annotation2 = AnnotationFactory.create(
        xref,
        annotationDict,
        annotationGlobalsMock,
        idFactory,
      ).then((annotation) {
        expect(annotation!.data['annotationType'], AnnotationType.link);
        expect(annotation.data['id'], 'annot_p0_2');
      });

      await Future.wait(<Future<void>>[annotation1, annotation2]);
    });

    test('should handle missing /Subtype', () async {
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));

      final annotationRef = Ref.get(1, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
      ]);

      final data = await createAnnotationData(xref, annotationRef);
      expect(data['annotationType'], isNull);
    });
  });

  group('getQuadPoints', () {
    late Dict dict;
    late List<num> rect;

    setUp(() {
      dict = Dict();
      rect = <num>[];
    });

    test('should ignore missing quadpoints', () {
      expect(getQuadPoints(dict, rect), isNull);
    });

    test('should ignore non-array values', () {
      dict.set('QuadPoints', 'foo');
      expect(getQuadPoints(dict, rect), isNull);
    });

    test('should ignore arrays where the length is not a multiple of eight',
        () {
      dict.set('QuadPoints', <num>[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
      expect(getQuadPoints(dict, rect), isNull);
    });

    test(
        'should ignore quadpoints if one coordinate lies outside the '
        'rectangle', () {
      rect = <num>[10, 10, 20, 20];
      final inputs = <List<num>>[
        <num>[11, 11, 12, 12, 9, 13, 14, 14], // Smaller than lower x.
        <num>[11, 11, 12, 12, 13, 9, 14, 14], // Smaller than lower y.
        <num>[11, 11, 12, 12, 21, 13, 14, 14], // Larger than upper x.
        <num>[11, 11, 12, 12, 13, 21, 14, 14], // Larger than upper y.
      ];
      for (final input in inputs) {
        dict.set('QuadPoints', input);
        expect(getQuadPoints(dict, rect), isNull);
      }
    });

    test('should process quadpoints in the standard order', () {
      rect = <num>[10, 10, 20, 20];
      final quadPoints = <double>[
        10, 20, 20, 20, 10, 10, 20, 10, 11, 19, 19, 19, 11, 11, 19, 11, //
      ];
      dict.set('QuadPoints', quadPoints);
      expect(getQuadPoints(dict, rect), Float32List.fromList(quadPoints));
    });

    test('should normalize and process quadpoints in non-standard orders', () {
      rect = <num>[10, 10, 20, 20];
      final nonStandardOrders = <List<num>>[
        // Bottom left, bottom right, top right and top left.
        <num>[10, 20, 20, 20, 20, 10, 10, 10],

        // Top left, top right, bottom left and bottom right.
        <num>[10, 10, 20, 10, 10, 20, 20, 20],

        // Top left, top right, bottom right and bottom left.
        <num>[10, 10, 20, 10, 20, 20, 10, 20],
      ];

      for (final nonStandardOrder in nonStandardOrders) {
        dict.set('QuadPoints', nonStandardOrder);
        expect(
          getQuadPoints(dict, rect),
          Float32List.fromList(<double>[10, 20, 20, 20, 10, 10, 20, 10]),
        );
      }
    });
  });

  group('Annotation', () {
    late Dict dict;
    late Ref ref;

    setUpAll(() {
      dict = Dict();
      ref = Ref.get(1, 0);
    });

    test('should set and get valid contents', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setContents('Foo bar baz');

      expect(annotation.contentsObj, {'str': 'Foo bar baz', 'dir': 'ltr'});
    });

    test('should not set and get invalid contents', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setContents(null);

      expect(annotation.contentsObj, {'str': '', 'dir': 'ltr'});
    });

    test('should set and get a valid modification date', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setModificationDate('D:20190422');

      expect(annotation.modificationDate, 'D:20190422');
    });

    test('should not set and get an invalid modification date', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setModificationDate(null);

      expect(annotation.modificationDate, isNull);
    });

    test('should set and get flags', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setFlags(13);

      expect(annotation.hasFlag(AnnotationFlag.invisible), true);
      expect(annotation.hasFlag(AnnotationFlag.noZoom), true);
      expect(annotation.hasFlag(AnnotationFlag.print), true);
      expect(annotation.hasFlag(AnnotationFlag.readOnly), false);
      expect(annotation.hasFlag(AnnotationFlag.hidden), false);
    });

    test('should be viewable and not printable by default', () {
      final annotation = Annotation(baseParams(dict, ref));

      expect(annotation.viewable, true);
      expect(annotation.printable, false);
    });

    test('should set and get a valid rectangle', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setRectangle(<num>[117, 694, 164.298, 720]);

      expect(annotation.rectangle, <num>[117, 694, 164.298, 720]);
    });

    test('should not set and get an invalid rectangle', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setRectangle(<num>[117, 694, 164.298]);

      expect(annotation.rectangle, <num>[0, 0, 0, 0]);
    });

    test('should reject a color if it is not an array', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setColor('red');

      expect(annotation.color, Uint8List.fromList(<int>[0, 0, 0]));
    });

    test('should set and get a transparent color', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setColor(<num>[]);

      expect(annotation.color, isNull);
    });

    test('should set and get a grayscale color', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setColor(<num>[0.4]);

      expect(annotation.color, Uint8List.fromList(<int>[102, 102, 102]));
    });

    test('should set and get an RGB color', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setColor(<num>[0, 0, 1]);

      expect(annotation.color, Uint8List.fromList(<int>[0, 0, 255]));
    });

    test('should set and get a CMYK color', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setColor(<num>[0.1, 0.92, 0.84, 0.02]);

      expect(annotation.color, Uint8List.fromList(<int>[234, 59, 48]));
    });

    test('should not set and get an invalid color', () {
      final annotation = Annotation(baseParams(dict, ref));
      annotation.setColor(<num>[0.4, 0.6]);

      expect(annotation.color, Uint8List.fromList(<int>[0, 0, 0]));
    });
  });

  group('AnnotationBorderStyle', () {
    test('should set and get a valid width', () {
      final borderStyleInt = AnnotationBorderStyle();
      borderStyleInt.setWidth(3);
      final borderStyleNum = AnnotationBorderStyle();
      borderStyleNum.setWidth(2.5);

      expect(borderStyleInt.width, 3);
      expect(borderStyleNum.width, 2.5);
    });

    test('should not set and get an invalid width', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setWidth('three');

      expect(borderStyle.width, 1);
    });

    test(
        'should set the width to zero, when the input is a `Name` '
        '(issue 10385)', () {
      final borderStyleZero = AnnotationBorderStyle();
      borderStyleZero.setWidth(Name.get('0'));
      final borderStyleFive = AnnotationBorderStyle();
      borderStyleFive.setWidth(Name.get('5'));

      expect(borderStyleZero.width, 0);
      expect(borderStyleFive.width, 0);
    });

    test('should set and get a valid style', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setStyle(Name.get('D'));

      expect(borderStyle.style, AnnotationBorderStyleType.dashed);
    });

    test('should not set and get an invalid style', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setStyle('Dashed');

      expect(borderStyle.style, AnnotationBorderStyleType.solid);
    });

    test('should set and get a valid dash array', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setDashArray(<num>[1, 2, 3]);

      expect(borderStyle.dashArray, <num>[1, 2, 3]);
    });

    test('should not set and get an invalid dash array', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setDashArray(<num>[0, 0]);

      expect(borderStyle.dashArray, <num>[3]);
    });

    test(
        'should not set the width to zero if the dash array is empty '
        '(issue 17904)', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setWidth(3);
      borderStyle.setDashArray(<num>[]);

      expect(borderStyle.width, 3);
      expect(borderStyle.dashArray, isEmpty);
    });

    test('should set and get a valid horizontal corner radius', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setHorizontalCornerRadius(3);

      expect(borderStyle.horizontalCornerRadius, 3);
    });

    test('should not set and get an invalid horizontal corner radius', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setHorizontalCornerRadius('three');

      expect(borderStyle.horizontalCornerRadius, 0);
    });

    test('should set and get a valid vertical corner radius', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setVerticalCornerRadius(3);

      expect(borderStyle.verticalCornerRadius, 3);
    });

    test('should not set and get an invalid vertical corner radius', () {
      final borderStyle = AnnotationBorderStyle();
      borderStyle.setVerticalCornerRadius('three');

      expect(borderStyle.verticalCornerRadius, 0);
    });
  });

  group('MarkupAnnotation', () {
    late Dict dict;
    late Ref ref;

    setUpAll(() {
      dict = Dict();
      ref = Ref.get(1, 0);
    });

    test('should set and get a valid creation date', () {
      final markupAnnotation = MarkupAnnotation(baseParams(dict, ref));
      markupAnnotation.setCreationDate('D:20190422');

      expect(markupAnnotation.creationDate, 'D:20190422');
    });

    test('should not set and get an invalid creation date', () {
      final markupAnnotation = MarkupAnnotation(baseParams(dict, ref));
      markupAnnotation.setCreationDate(null);

      expect(markupAnnotation.creationDate, isNull);
    });

    test('should not parse IRT/RT when not defined', () async {
      dict.set('Type', Name.get('Annot'));
      dict.set('Subtype', Name.get('Text'));

      final xref = XRefMock([XRefMockEntry(ref: ref, data: dict)]);
      final data = await createAnnotationData(xref, ref);
      expect(data, isUndefinedIn('inReplyTo'));
      expect(data, isUndefinedIn('replyType'));
    });

    test('should parse IRT and set default RT when not defined', () async {
      final annotationRef = Ref.get(819, 0);
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Text'));

      final replyRef = Ref.get(820, 0);
      final replyDict = Dict();
      replyDict.set('Type', Name.get('Annot'));
      replyDict.set('Subtype', Name.get('Text'));
      replyDict.set('IRT', annotationRef);

      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
        XRefMockEntry(ref: replyRef, data: replyDict),
      ]);
      annotationDict.assignXref(xref);
      replyDict.assignXref(xref);

      final data = await createAnnotationData(xref, replyRef);
      expect(data['inReplyTo'], annotationRef.toString());
      expect(data['replyType'], 'R');
    });

    Future<Map<String, dynamic>> createReply(String replyType) async {
      final annotationRef = Ref.get(819, 0);
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Text'));
      annotationDict.set('T', 'ParentTitle');
      annotationDict.set('Contents', 'ParentText');
      annotationDict.set('CreationDate', 'D:20180423');
      annotationDict.set('M', 'D:20190423');
      annotationDict.set('C', <num>[0, 0, 1]);

      final popupRef = Ref.get(820, 0);
      final popupDict = Dict();
      popupDict.set('Type', Name.get('Annot'));
      popupDict.set('Subtype', Name.get('Popup'));
      popupDict.set('Parent', annotationRef);
      annotationDict.set('Popup', popupRef);

      final replyRef = Ref.get(821, 0);
      final replyDict = Dict();
      replyDict.set('Type', Name.get('Annot'));
      replyDict.set('Subtype', Name.get('Text'));
      replyDict.set('IRT', annotationRef);
      replyDict.set('RT', Name.get(replyType));
      replyDict.set('T', 'ReplyTitle');
      replyDict.set('Contents', 'ReplyText');
      replyDict.set('CreationDate', 'D:20180523');
      replyDict.set('M', 'D:20190523');
      replyDict.set('C', <num>[0.4]);

      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
        XRefMockEntry(ref: popupRef, data: popupDict),
        XRefMockEntry(ref: replyRef, data: replyDict),
      ]);
      annotationDict.assignXref(xref);
      popupDict.assignXref(xref);
      replyDict.assignXref(xref);

      return createAnnotationData(xref, replyRef);
    }

    test('should parse IRT/RT for a group type', () async {
      final data = await createReply('Group');
      expect(data['inReplyTo'], Ref.get(819, 0).toString());
      expect(data['replyType'], 'Group');
      expect(data['titleObj'], {'str': 'ParentTitle', 'dir': 'ltr'});
      expect(data['contentsObj'], {'str': 'ParentText', 'dir': 'ltr'});
      expect(data['creationDate'], 'D:20180423');
      expect(data['modificationDate'], 'D:20190423');
      expect(data['color'], Uint8List.fromList(<int>[0, 0, 255]));
      expect(data['popupRef'], '820R');
    });

    test('should parse IRT/RT for a reply type', () async {
      final data = await createReply('R');
      expect(data['inReplyTo'], Ref.get(819, 0).toString());
      expect(data['replyType'], 'R');
      expect(data['titleObj'], {'str': 'ReplyTitle', 'dir': 'ltr'});
      expect(data['contentsObj'], {'str': 'ReplyText', 'dir': 'ltr'});
      expect(data['creationDate'], 'D:20180523');
      expect(data['modificationDate'], 'D:20190523');
      expect(data['color'], Uint8List.fromList(<int>[102, 102, 102]));
      expect(data['popupRef'], isNull);
    });
  });

  group('TextAnnotation', () {
    test('should not parse state model and state when not defined', () async {
      final annotationRef = Ref.get(819, 0);
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Text'));
      annotationDict.set('Contents', 'TestText');

      final replyRef = Ref.get(820, 0);
      final replyDict = Dict();
      replyDict.set('Type', Name.get('Annot'));
      replyDict.set('Subtype', Name.get('Text'));
      replyDict.set('IRT', annotationRef);
      replyDict.set('RT', Name.get('R'));
      replyDict.set('Contents', 'ReplyText');

      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
        XRefMockEntry(ref: replyRef, data: replyDict),
      ]);
      annotationDict.assignXref(xref);
      replyDict.assignXref(xref);

      final data = await createAnnotationData(xref, replyRef);
      expect(data['stateModel'], isNull);
      expect(data['state'], isNull);
    });

    test('should correctly parse state model and state when defined', () async {
      final annotationRef = Ref.get(819, 0);
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Text'));

      final replyRef = Ref.get(820, 0);
      final replyDict = Dict();
      replyDict.set('Type', Name.get('Annot'));
      replyDict.set('Subtype', Name.get('Text'));
      replyDict.set('IRT', annotationRef);
      replyDict.set('RT', Name.get('R'));
      replyDict.set('StateModel', 'Review');
      replyDict.set('State', 'Rejected');

      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
        XRefMockEntry(ref: replyRef, data: replyDict),
      ]);
      annotationDict.assignXref(xref);
      replyDict.assignXref(xref);

      final data = await createAnnotationData(xref, replyRef);
      expect(data['stateModel'], 'Review');
      expect(data['state'], 'Rejected');
    });
  });

  group('LinkAnnotation', () {
    Future<Map<String, dynamic>> createLink(
      Dict actionDict,
      int num, [
      AnnotationGlobals? annotationGlobals,
    ]) {
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Link'));
      annotationDict.set('A', actionDict);

      final annotationRef = Ref.get(num, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
      ]);
      return createAnnotationData(xref, annotationRef, annotationGlobals);
    }

    Dict action(String type, Map<String, Object?> entries) {
      final actionDict = Dict();
      actionDict.set('Type', Name.get('Action'));
      actionDict.set('S', Name.get(type));
      for (final entry in entries.entries) {
        actionDict.set(entry.key, entry.value);
      }
      return actionDict;
    }

    test('should correctly parse a URI action', () async {
      final data = await createLink(
        action('URI', {'URI': 'http://www.ctan.org/tex-archive/info/lshort'}),
        820,
      );
      expect(data['annotationType'], AnnotationType.link);
      expect(data['url'], 'http://www.ctan.org/tex-archive/info/lshort');
      expect(data['unsafeUrl'], 'http://www.ctan.org/tex-archive/info/lshort');
      expect(data, isUndefinedIn('dest'));
    });

    test(
        'should correctly parse a URI action, where the URI entry '
        'is missing a protocol', () async {
      final data =
          await createLink(action('URI', {'URI': 'www.hmrc.gov.uk'}), 353);
      expect(data['annotationType'], AnnotationType.link);
      expect(data['url'], 'http://www.hmrc.gov.uk/');
      expect(data['unsafeUrl'], 'www.hmrc.gov.uk');
      expect(data, isUndefinedIn('dest'));
    });

    test(
        'should correctly parse a URI action, where the URI entry '
        'has an incorrect encoding (bug 1122280)', () async {
      final actionStream = StringStream(
        '<<\n'
        '/Type /Action\n'
        '/S /URI\n'
        '/URI (http://www.example.com/\\303\\274\\303\\266\\303\\244)\n'
        '>>\n',
      );
      final parser = Parser(lexer: Lexer(actionStream), xref: null);
      final actionDict = parser.getObj() as Dict;

      final data = await createLink(actionDict, 8);
      expect(data['annotationType'], AnnotationType.link);
      expect(
        data['url'],
        Uri.parse(stringToUTF8String(
          'http://www.example.com/\xC3\xBC\xC3\xB6\xC3\xA4',
        )).toString(),
      );
      expect(
        data['unsafeUrl'],
        'http://www.example.com/\xC3\xBC\xC3\xB6\xC3\xA4',
      );
      expect(data, isUndefinedIn('dest'));
    });

    test('should correctly parse a GoTo action', () async {
      final data = await createLink(action('GoTo', {'D': 'page.157'}), 798);
      expect(data['annotationType'], AnnotationType.link);
      expect(data, isUndefinedIn('url'));
      expect(data, isUndefinedIn('unsafeUrl'));
      expect(data['dest'], 'page.157');
    });

    test(
        'should correctly parse a GoToR action, where the FileSpec entry '
        'is a string containing a relative URL', () async {
      final data = await createLink(
        action('GoToR', {
          'F': '../../0013/001346/134685E.pdf',
          'D': '4.3',
          'NewWindow': true,
        }),
        489,
      );
      expect(data['annotationType'], AnnotationType.link);
      expect(data, isUndefinedIn('url'));
      expect(data['unsafeUrl'], '../../0013/001346/134685E.pdf#4.3');
      expect(data, isUndefinedIn('dest'));
      expect(data['newWindow'], true);
    });

    test(
        'should correctly parse a GoToR action, containing a relative URL, '
        'with the "docBaseUrl" parameter specified', () async {
      final pdfManager = PDFManagerMock(
        docBaseUrl: 'http://www.example.com/test/pdfs/qwerty.pdf',
      );
      final annotationGlobals =
          await AnnotationFactory.createGlobals(pdfManager);

      final data = await createLink(
        action('GoToR', {'F': '../../0013/001346/134685E.pdf', 'D': '4.3'}),
        489,
        annotationGlobals,
      );
      expect(data['annotationType'], AnnotationType.link);
      expect(
        data['url'],
        'http://www.example.com/0013/001346/134685E.pdf#4.3',
      );
      expect(data['unsafeUrl'], '../../0013/001346/134685E.pdf#4.3');
      expect(data, isUndefinedIn('dest'));
    });

    test('should correctly parse a GoToR action, with named destination',
        () async {
      final data = await createLink(
        action('GoToR', {'F': 'http://www.example.com/test.pdf', 'D': '15'}),
        495,
      );
      expect(data['annotationType'], AnnotationType.link);
      expect(data['url'], 'http://www.example.com/test.pdf#15');
      expect(data['unsafeUrl'], 'http://www.example.com/test.pdf#15');
      expect(data, isUndefinedIn('dest'));
      expect(data['newWindow'] ?? false, false);
    });

    test(
        'should correctly parse a GoToR action, with explicit destination '
        'array', () async {
      final data = await createLink(
        action('GoToR', {
          'F': 'http://www.example.com/test.pdf',
          'D': <Object?>[14, Name.get('XYZ'), null, 298.043, null],
        }),
        489,
      );
      expect(data['annotationType'], AnnotationType.link);
      expect(
        data['url'],
        Uri.parse(
          'http://www.example.com/test.pdf#'
          '[14,{"name":"XYZ"},null,298.043,null]',
        ).toString(),
      );
      expect(
        data['unsafeUrl'],
        'http://www.example.com/test.pdf#'
        '[14,{"name":"XYZ"},null,298.043,null]',
      );
      expect(data, isUndefinedIn('dest'));
      expect(data['newWindow'] ?? false, false);
    });

    test(
        'should correctly parse a Launch action, where the FileSpec dict '
        'contains a relative URL, with the "docBaseUrl" parameter specified',
        () async {
      final fileSpecDict = Dict();
      fileSpecDict.set('Type', Name.get('FileSpec'));
      fileSpecDict.set('F', 'Part II/Part II.pdf');
      fileSpecDict.set('UF', 'Part II/Part II.pdf');

      final pdfManager = PDFManagerMock(
        docBaseUrl: 'http://www.example.com/test/pdfs/qwerty.pdf',
      );
      final annotationGlobals =
          await AnnotationFactory.createGlobals(pdfManager);

      final data = await createLink(
        action('Launch', {'F': fileSpecDict, 'NewWindow': true}),
        88,
        annotationGlobals,
      );
      expect(data['annotationType'], AnnotationType.link);
      expect(
        data['url'],
        Uri.parse('http://www.example.com/test/pdfs/Part II/Part II.pdf')
            .toString(),
      );
      expect(data['unsafeUrl'], 'Part II/Part II.pdf');
      expect(data, isUndefinedIn('dest'));
      expect(data['newWindow'], true);
    });

    test(
        'should recover valid URLs from JavaScript actions having certain '
        'white-listed formats', () async {
      Future<void> checkJsAction({
        required Object jsEntry,
        required String? expectedUrl,
        required String? expectedUnsafeUrl,
        required bool? expectedNewWindow,
      }) async {
        final data = await createLink(
          action('JavaScript', {'JS': jsEntry}),
          46,
        );
        expect(data['annotationType'], AnnotationType.link);
        expect(data['url'], expectedUrl);
        expect(data['unsafeUrl'], expectedUnsafeUrl);
        expect(data, isUndefinedIn('dest'));
        expect(data['newWindow'], expectedNewWindow);
      }

      // Check that we reject a 'JS' entry containing arbitrary JavaScript.
      await checkJsAction(
        jsEntry: 'function someFun() { return "qwerty"; } someFun();',
        expectedUrl: null,
        expectedUnsafeUrl: null,
        expectedNewWindow: null,
      );

      // Check that we accept a white-listed {string} 'JS' entry.
      await checkJsAction(
        jsEntry: "window.open('http://www.example.com/test.pdf')",
        expectedUrl: 'http://www.example.com/test.pdf',
        expectedUnsafeUrl: 'http://www.example.com/test.pdf',
        expectedNewWindow: false,
      );

      // Check that we accept a white-listed {Stream} 'JS' entry.
      await checkJsAction(
        jsEntry: StringStream(
          'app.launchURL("http://www.example.com/test.pdf", true)',
        ),
        expectedUrl: 'http://www.example.com/test.pdf',
        expectedUnsafeUrl: 'http://www.example.com/test.pdf',
        expectedNewWindow: true,
      );
    });

    test('should correctly parse a Named action', () async {
      final data = await createLink(
        action('Named', {'N': Name.get('GoToPage')}),
        12,
      );
      expect(data['annotationType'], AnnotationType.link);
      expect(data, isUndefinedIn('url'));
      expect(data, isUndefinedIn('unsafeUrl'));
      expect(data['action'], 'GoToPage');
    });

    Future<Map<String, dynamic>> createDestLink(Object dest, int num) {
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Link'));
      annotationDict.set('Dest', dest);

      final annotationRef = Ref.get(num, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
      ]);
      return createAnnotationData(xref, annotationRef);
    }

    test('should correctly parse a simple Dest', () async {
      final data = await createDestLink(Name.get('LI0'), 583);
      expect(data['annotationType'], AnnotationType.link);
      expect(data, isUndefinedIn('url'));
      expect(data, isUndefinedIn('unsafeUrl'));
      expect(data['dest'], 'LI0');
    });

    test(
        'should correctly parse a simple Dest, with explicit destination '
        'array', () async {
      final data = await createDestLink(
        <Object?>[Ref.get(17, 0), Name.get('XYZ'), 0, 841.89, null],
        10,
      );
      expect(data['annotationType'], AnnotationType.link);
      expect(data, isUndefinedIn('url'));
      expect(data, isUndefinedIn('unsafeUrl'));
      expect(
        data['dest'],
        <Object?>[Ref.get(17, 0), Name.get('XYZ'), 0, 841.89, null],
      );
    });

    test(
        'should correctly parse a Dest, which violates the specification '
        'by containing a dictionary', () async {
      final destDict = Dict();
      destDict.set('Type', Name.get('Action'));
      destDict.set('S', Name.get('GoTo'));
      destDict.set('D', 'page.157');

      // The /Dest must be a Name or an Array, refer to ISO 32000-1:2008
      // section 12.3.3, but there are PDF files where it's a dictionary.
      final data = await createDestLink(destDict, 798);
      expect(data['annotationType'], AnnotationType.link);
      expect(data, isUndefinedIn('url'));
      expect(data, isUndefinedIn('unsafeUrl'));
      expect(data['dest'], 'page.157');
    });

    test('should not set quadpoints if not defined', () async {
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Link'));

      final annotationRef = Ref.get(121, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
      ]);

      final data = await createAnnotationData(xref, annotationRef);
      expect(data['annotationType'], AnnotationType.link);
      expect(data, isUndefinedIn('quadPoints'));
    });

    test('should set quadpoints if defined', () async {
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Link'));
      annotationDict.set('Rect', <num>[10, 10, 20, 20]);
      annotationDict.set('QuadPoints', <num>[10, 20, 20, 20, 10, 10, 20, 10]);

      final annotationRef = Ref.get(121, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
      ]);

      final data = await createAnnotationData(xref, annotationRef);
      expect(data['annotationType'], AnnotationType.link);
      expect(
        data['quadPoints'],
        Float32List.fromList(<double>[10, 20, 20, 20, 10, 10, 20, 10]),
      );
    });
  });

  widgetTests();
  markupTests();
}
