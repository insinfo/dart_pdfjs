// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

part of 'annotation_spec_test.dart';

const double _nan = double.nan;

List<num> _inkLine(int offset) => <num>[
      _nan, _nan, _nan, _nan, //
      offset + 10, offset + 11, offset + 12, offset + 13, offset + 14,
      offset + 15, offset + 16, offset + 17, offset + 22, offset + 23,
      offset + 24, offset + 25, offset + 26, offset + 27,
    ];

Future<Map<String, dynamic>> _createData(String subtype, int num,
    [void Function(Dict dict)? fill]) {
  final dict = Dict();
  dict.set('Type', Name.get('Annot'));
  dict.set('Subtype', Name.get(subtype));
  fill?.call(dict);

  final ref = Ref.get(num, 0);
  final xref = XRefMock([XRefMockEntry(ref: ref, data: dict)]);
  return createAnnotationData(xref, ref);
}

Future<List<String>> _saveNewAnnotations(
  XRefMock xref,
  List<Map<String, dynamic>> annotations,
) async {
  final evaluator = createEvaluator(xref);
  final changes = RefSetCache();
  await AnnotationFactory.saveNewAnnotations(
    evaluator,
    xref,
    WorkerTask('test creation'),
    annotations,
    null,
    changes,
  );
  final data = await writeChanges(changes, xref);
  return <String>[for (final entry in data) entry.data as String];
}

Future<(Annotation, PartialEvaluator)> _printNewAnnotation(
  Map<String, dynamic> annotation,
) async {
  final evaluator = createEvaluator(XRefMock());
  final annotations = await AnnotationFactory.printNewAnnotations(
    annotationGlobalsMock,
    evaluator,
    WorkerTask('test printing'),
    <Map<String, dynamic>>[annotation],
    null,
  );
  return (annotations![0], evaluator);
}

String _replaceDates(String data) =>
    data.replaceAll(RegExp(r'\(D:\d+\)'), '(date)');

void markupTests() {
  group('LineAnnotation', () {
    test('should set the line coordinates', () async {
      final data = await _createData('Line', 122, (lineDict) {
        lineDict.set('L', <num>[1, 2, 3, 4]);
        lineDict.set('LE', <Object?>['Square', 'Circle']);
      });
      expect(data['annotationType'], AnnotationType.line);
      expect(data['lineCoordinates'], <num>[1, 2, 3, 4]);
      expect(data['lineEndings'], <String>['None', 'None']);
    });

    test('should set the line endings', () async {
      final data = await _createData('Line', 122, (lineDict) {
        lineDict.set('L', <num>[1, 2, 3, 4]);
        lineDict.set('LE', <Object?>[Name.get('Square'), Name.get('Circle')]);
      });
      expect(data['annotationType'], AnnotationType.line);
      expect(data['lineCoordinates'], <num>[1, 2, 3, 4]);
      expect(data['lineEndings'], <String>['Square', 'Circle']);
    });
  });

  group('FileAttachmentAnnotation', () {
    test('should correctly parse a file attachment', () async {
      final fileStream = StringStream(
        '<<\n'
        '/Type /EmbeddedFile\n'
        '/Subtype /text#2Fplain\n'
        '>>\n'
        'stream\n'
        'Test attachment'
        'endstream\n',
      );
      final parser = Parser(
        lexer: Lexer(fileStream),
        xref: null,
        allowStreams: true,
      );

      final fileStreamRef = Ref.get(18, 0);
      final fileStreamDict = parser.getObj();

      final embeddedFileDict = Dict();
      embeddedFileDict.set('F', fileStreamRef);

      final fileSpecRef = Ref.get(19, 0);
      final fileSpecDict = Dict();
      fileSpecDict.set('Type', Name.get('Filespec'));
      fileSpecDict.set('Desc', 'abc');
      fileSpecDict.set('EF', embeddedFileDict);
      fileSpecDict.set('UF', 'Test.txt');

      final fileAttachmentRef = Ref.get(20, 0);
      final fileAttachmentDict = Dict();
      fileAttachmentDict.set('Type', Name.get('Annot'));
      fileAttachmentDict.set('Subtype', Name.get('FileAttachment'));
      fileAttachmentDict.set('FS', fileSpecRef);
      fileAttachmentDict.set('T', 'Topic');
      fileAttachmentDict.set('Contents', 'Test.txt');

      final xref = XRefMock([
        XRefMockEntry(ref: fileStreamRef, data: fileStreamDict),
        XRefMockEntry(ref: fileSpecRef, data: fileSpecDict),
        XRefMockEntry(ref: fileAttachmentRef, data: fileAttachmentDict),
      ]);
      embeddedFileDict.assignXref(xref);
      fileSpecDict.assignXref(xref);
      fileAttachmentDict.assignXref(xref);

      final data = await createAnnotationData(xref, fileAttachmentRef);
      expect(data['annotationType'], AnnotationType.fileattachment);
      expect(data['file'], <String, dynamic>{
        'rawFilename': 'Test.txt',
        'filename': 'Test.txt',
        'content': stringToBytes('Test attachment'),
        'description': 'abc',
      });
    });
  });

  group('PopupAnnotation', () {
    Future<Annotation> createPopup(
      Dict parentDict, [
      void Function(Dict dict)? fill,
    ]) {
      final popupDict = Dict();
      popupDict.set('Type', Name.get('Annot'));
      popupDict.set('Subtype', Name.get('Popup'));
      fill?.call(popupDict);
      popupDict.set('Parent', parentDict);

      final popupRef = Ref.get(13, 0);
      final xref = XRefMock([XRefMockEntry(ref: popupRef, data: popupDict)]);
      return createAnnotation(xref, popupRef);
    }

    test('should inherit properties from its parent', () async {
      final parentDict = Dict();
      parentDict.set('Type', Name.get('Annot'));
      parentDict.set('Subtype', Name.get('Text'));
      parentDict.set('M', 'D:20190423');
      parentDict.set('C', <num>[0, 0, 1]);

      final data = (await createPopup(parentDict)).data;
      expect(data['annotationType'], AnnotationType.popup);
      expect(data['modificationDate'], 'D:20190423');
      expect(data['color'], Uint8List.fromList(<int>[0, 0, 255]));
    });

    test('should handle missing parent properties', () async {
      final parentDict = Dict();
      parentDict.set('Type', Name.get('Annot'));
      parentDict.set('Subtype', Name.get('Text'));

      final data = (await createPopup(parentDict)).data;
      expect(data['annotationType'], AnnotationType.popup);
      expect(data['modificationDate'], isNull);
      expect(data['color'], isNull);
    });

    test(
        'should inherit the parent flags when the Popup is not viewable, '
        'but the parent is (PR 7352)', () async {
      final parentDict = Dict();
      parentDict.set('Type', Name.get('Annot'));
      parentDict.set('Subtype', Name.get('Text'));
      parentDict.set('F', 28); // viewable

      final annotation = await createPopup(parentDict, (popupDict) {
        popupDict.set('F', 56); // not viewable
      });
      final data = annotation.data;
      expect(data['annotationType'], AnnotationType.popup);
      // We should not modify the `annotationFlags` returned through
      // e.g., the API.
      expect(data['annotationFlags'], 56);
      // The popup should inherit the `viewable` property of the parent.
      expect(annotation.viewable, true);
    });

    test(
        'should correctly inherit Contents from group-master annotation '
        'if parent has ReplyType == Group', () async {
      final annotationRef = Ref.get(819, 0);
      final annotationDict = Dict();
      annotationDict.set('Type', Name.get('Annot'));
      annotationDict.set('Subtype', Name.get('Text'));
      annotationDict.set('T', 'Correct Title');
      annotationDict.set('Contents', 'Correct Text');
      annotationDict.set('M', 'D:20190423');
      annotationDict.set('C', <num>[0, 0, 1]);

      final replyRef = Ref.get(820, 0);
      final replyDict = Dict();
      replyDict.set('Type', Name.get('Annot'));
      replyDict.set('Subtype', Name.get('Text'));
      replyDict.set('IRT', annotationRef);
      replyDict.set('RT', Name.get('Group'));
      replyDict.set('T', 'Reply Title');
      replyDict.set('Contents', 'Reply Text');
      replyDict.set('M', 'D:20190523');
      replyDict.set('C', <num>[0.4]);

      final popupRef = Ref.get(821, 0);
      final popupDict = Dict();
      popupDict.set('Type', Name.get('Annot'));
      popupDict.set('Subtype', Name.get('Popup'));
      popupDict.set('T', 'Wrong Title');
      popupDict.set('Contents', 'Wrong Text');
      popupDict.set('Parent', replyRef);
      popupDict.set('M', 'D:20190623');
      popupDict.set('C', <num>[0.8]);
      replyDict.set('Popup', popupRef);

      final xref = XRefMock([
        XRefMockEntry(ref: annotationRef, data: annotationDict),
        XRefMockEntry(ref: replyRef, data: replyDict),
        XRefMockEntry(ref: popupRef, data: popupDict),
      ]);
      annotationDict.assignXref(xref);
      popupDict.assignXref(xref);
      replyDict.assignXref(xref);

      final data = await createAnnotationData(xref, popupRef);
      expect(data['titleObj'], {'str': 'Correct Title', 'dir': 'ltr'});
      expect(data['contentsObj'], {'str': 'Correct Text', 'dir': 'ltr'});
      expect(data['modificationDate'], 'D:20190423');
      expect(data['color'], Uint8List.fromList(<int>[0, 0, 255]));
    });
  });

  group('FreeTextAnnotation', () {
    test('should create a new FreeText annotation', () async {
      final data = await _saveNewAnnotations(XRefMock(), [
        {
          'annotationType': AnnotationEditorType.freetext,
          'rect': <num>[12, 34, 56, 78],
          'rotation': 0,
          'fontSize': 10,
          'color': <int>[0, 0, 0],
          'value': 'Hello PDF.js World!',
        },
      ]);

      expect(
        _replaceDate(data[1]),
        '2 0 obj\n'
        '<< /Type /Annot /Subtype /FreeText /CreationDate (date) '
        '/Rect [12 34 56 78] /DA (/Helv 10 Tf 0 g) '
        '/Contents (Hello PDF.js World!) '
        '/F 4 /Border [0 0 0] /Rotate 0 /AP << /N 3 0 R>>>>\n'
        'endobj\n',
      );

      expect(
        data[0],
        '1 0 obj\n'
        '<< /BaseFont /Helvetica /Type /Font /Subtype /Type1 /Encoding '
        '/WinAnsiEncoding>>\n'
        'endobj\n',
      );

      expect(
        data[2],
        '3 0 obj\n'
        '<< /FormType 1 /Subtype /Form /Type /XObject /BBox [12 34 56 78] '
        '/Resources << /Font << /Helv 1 0 R>>>> /Matrix [1 0 0 1 -12 -34] '
        '/Length 98>> stream\n'
        'q\n'
        '1 0 0 1 0 0 cm\n'
        '12 34 44 44 re W n\n'
        'BT\n'
        '0 g\n'
        '0 Tc /Helv 10 Tf\n'
        '12 68 Td (Hello PDF.js World!) Tj\n'
        'ET\n'
        'Q\n'
        'endstream\n'
        'endobj\n',
      );
    });

    test('should render an added FreeText annotation for printing', () async {
      final (freetextAnnotation, evaluator) = await _printNewAnnotation({
        'annotationType': AnnotationEditorType.freetext,
        'rect': <num>[12, 34, 56, 78],
        'rotation': 0,
        'fontSize': 10,
        'color': <int>[0, 0, 0],
        'value': 'A',
      });

      final result = await freetextAnnotation.getOperatorList(
        evaluator,
        WorkerTask('test FreeText printing'),
        RenderingIntentFlag.print,
        null,
      );
      final opList = result.opList!;

      expect(opList.fnArray.length, 15);
      expect(opList.fnArray, <int>[
        OPS.beginAnnotation,
        OPS.save,
        OPS.transform,
        OPS.clip,
        OPS.constructPath,
        OPS.beginText,
        OPS.setFillRGBColor,
        OPS.setCharSpacing,
        OPS.dependency,
        OPS.setFont,
        OPS.moveText,
        OPS.showText,
        OPS.endText,
        OPS.restore,
        OPS.endAnnotation,
      ]);
    });

    test('should update an existing FreeText annotation', () async {
      final freeTextDict = Dict();
      freeTextDict.set('Type', Name.get('Annot'));
      freeTextDict.set('Subtype', Name.get('FreeText'));
      freeTextDict.set('CreationDate', 'D:20190423');
      freeTextDict.set('Foo', Name.get('Bar'));

      final freeTextRef = Ref.get(143, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: freeTextRef, data: freeTextDict),
      ]);

      final data = await _saveNewAnnotations(xref, [
        {
          'annotationType': AnnotationEditorType.freetext,
          'rect': <num>[12, 34, 56, 78],
          'rotation': 0,
          'fontSize': 10,
          'color': <int>[0, 0, 0],
          'value': 'Hello PDF.js World !',
          'id': '143R',
          'ref': freeTextRef,
          'oldAnnotation': freeTextDict,
        },
      ]);

      expect(
        _replaceDates(data[2]),
        '143 0 obj\n'
        '<< /Type /Annot /Subtype /FreeText /CreationDate (date) /Foo /Bar '
        '/M (date) '
        '/Rect [12 34 56 78] /DA (/Helv 10 Tf 0 g) '
        '/Contents (Hello PDF.js World !) '
        '/F 4 /Border [0 0 0] /Rotate 0 /AP << /N 2 0 R>>>>\n'
        'endobj\n',
      );
    });

    test('should extract the text from a FreeText annotation', () async {
      final (freetextAnnotation, evaluator) = await _printNewAnnotation({
        'annotationType': AnnotationEditorType.freetext,
        'rect': <num>[12, 34, 56, 78],
        'rotation': 0,
        'fontSize': 10,
        'color': <int>[0, 0, 0],
        'value': 'Hello PDF.js\nWorld !',
      });

      await freetextAnnotation.extractTextContent(
        evaluator,
        WorkerTask('test FreeText text extraction'),
        <num>[
          double.negativeInfinity,
          double.negativeInfinity,
          double.infinity,
          double.infinity,
        ],
      );

      expect(freetextAnnotation.data['textContent'], <String>[
        'Hello PDF.js',
        'World !',
      ]);
    });
  });

  group('InkAnnotation', () {
    test('should handle a single ink list', () async {
      final inkList = <num>[1, 1, 1, 2, 2, 2, 3, 3];
      final data = await _createData('Ink', 142, (inkDict) {
        inkDict.set('InkList', <Object?>[inkList]);
      });
      expect(data['annotationType'], AnnotationType.ink);
      final inkLists = data['inkLists'] as List;
      expect(inkLists.length, 1);
      expect(
        inkLists[0],
        Float32List.fromList(inkList.map((v) => v.toDouble()).toList()),
      );
    });

    test('should handle multiple ink lists', () async {
      final inkList0 = <num>[1, 1, 1, 2];
      final inkList1 = <num>[3, 3, 4, 5];
      final data = await _createData('Ink', 143, (inkDict) {
        inkDict.set('InkList', <Object?>[inkList0, inkList1]);
      });
      expect(data['annotationType'], AnnotationType.ink);
      final inkLists = data['inkLists'] as List;
      expect(inkLists.length, 2);
      expect(
        inkLists[0],
        Float32List.fromList(inkList0.map((v) => v.toDouble()).toList()),
      );
      expect(
        inkLists[1],
        Float32List.fromList(inkList1.map((v) => v.toDouble()).toList()),
      );
    });

    Map<String, dynamic> newInk(num opacity) => {
          'annotationType': AnnotationEditorType.ink,
          'rect': <num>[12, 34, 56, 78],
          'rotation': 0,
          'thickness': 1,
          'opacity': opacity,
          'color': <int>[0, 0, 0],
          'paths': {
            'lines': <List<num>>[_inkLine(0), _inkLine(900)],
            'points': <List<num>>[
              <num>[1, 2, 3, 4, 5, 6, 7, 8],
              <num>[91, 92, 93, 94, 95, 96, 97, 98],
            ],
          },
        };

    test('should create a new Ink annotation', () async {
      final data = await _saveNewAnnotations(XRefMock(), [newInk(1)]);

      expect(
        _replaceDate(data[0]),
        '1 0 obj\n'
        '<< /Type /Annot /Subtype /Ink /CreationDate (date) '
        '/Rect [12 34 56 78] '
        '/InkList [[1 2 3 4 5 6 7 8] [91 92 93 94 95 96 97 98]] /F 4 '
        '/Rotate 0 /BS << /W 1>> /C [0 0 0] /CA 1 /AP << /N 2 0 R>>>>\n'
        'endobj\n',
      );

      expect(
        data[1],
        '2 0 obj\n'
        '<< /FormType 1 /Subtype /Form /Type /XObject /BBox [12 34 56 78] '
        '/Length 127>> stream\n'
        '1 w 1 J 1 j\n'
        '0 G\n'
        '10 11 m\n'
        '12 13 14 15 16 17 c\n'
        '22 23 24 25 26 27 c\n'
        '910 911 m\n'
        '912 913 914 915 916 917 c\n'
        '922 923 924 925 926 927 c\n'
        'S\n'
        'endstream\n'
        'endobj\n',
      );
    });

    test('should create a new Ink annotation with some transparency', () async {
      final data = await _saveNewAnnotations(XRefMock(), [newInk(0.12)]);

      expect(
        _replaceDate(data[0]),
        '1 0 obj\n'
        '<< /Type /Annot /Subtype /Ink /CreationDate (date) '
        '/Rect [12 34 56 78] '
        '/InkList [[1 2 3 4 5 6 7 8] [91 92 93 94 95 96 97 98]] /F 4 '
        '/Rotate 0 /BS << /W 1>> /C [0 0 0] /CA 0.12 /AP << /N 2 0 R>>>>\n'
        'endobj\n',
      );

      expect(
        data[1],
        '2 0 obj\n'
        '<< /FormType 1 /Subtype /Form /Type /XObject /BBox [12 34 56 78] '
        '/Length 134 /Resources '
        '<< /ExtGState << /R0 << /CA 0.12 /Type /ExtGState>>>>>>>> stream\n'
        '1 w 1 J 1 j\n'
        '0 G\n'
        '/R0 gs\n'
        '10 11 m\n'
        '12 13 14 15 16 17 c\n'
        '22 23 24 25 26 27 c\n'
        '910 911 m\n'
        '912 913 914 915 916 917 c\n'
        '922 923 924 925 926 927 c\n'
        'S\n'
        'endstream\n'
        'endobj\n',
      );
    });

    test('should render an added Ink annotation for printing', () async {
      final (inkAnnotation, evaluator) = await _printNewAnnotation({
        'annotationType': AnnotationEditorType.ink,
        'rect': <num>[12, 34, 56, 78],
        'rotation': 0,
        'thickness': 3,
        'opacity': 1,
        'color': <int>[0, 255, 0],
        'paths': {
          'lines': <List<num>>[
            <num>[_nan, _nan, _nan, _nan, 1, 2, 3, 4, 5, 6, 7, 8],
          ],
          'points': <List<num>>[
            <num>[1, 2, 3, 4, 5, 6, 7, 8],
          ],
        },
      });

      final result = await inkAnnotation.getOperatorList(
        evaluator,
        WorkerTask('test Ink printing'),
        RenderingIntentFlag.print,
        null,
      );
      final opList = result.opList!;

      expect(opList.argsArray.length, 7);
      expect(opList.fnArray, <int>[
        OPS.beginAnnotation,
        OPS.setLineWidth,
        OPS.setLineCap,
        OPS.setLineJoin,
        OPS.setStrokeRGBColor,
        OPS.constructPath,
        OPS.endAnnotation,
      ]);

      // Linewidth.
      expect(opList.argsArray[1], <num>[3]);
      // LineCap.
      expect(opList.argsArray[2], <num>[1]);
      // LineJoin.
      expect(opList.argsArray[3], <num>[1]);
      // Color.
      expect(opList.argsArray[4], <Object?>['#00ff00']);
      // Path.
      final path = opList.argsArray[5] as List;
      expect(path[0], OPS.stroke);
      expect(path[1], <Object?>[
        Float32List.fromList(<double>[
          DrawOPS.moveTo + 0.0,
          1,
          2,
          DrawOPS.curveTo + 0.0,
          3,
          4,
          5,
          6,
          7,
          8,
        ]),
      ]);
      // Min-max.
      expect(path[2], Float32List.fromList(<double>[1, 2, 7, 8]));
    });
  });

  group('HighlightAnnotation', () {
    test('should set quadpoints to null if not defined', () async {
      final data = await _createData('Highlight', 121);
      expect(data['annotationType'], AnnotationType.highlight);
      expect(data['quadPoints'], isNull);
    });

    test('should set quadpoints if defined', () async {
      final data = await _createData('Highlight', 121, (highlightDict) {
        highlightDict.set('Rect', <num>[10, 10, 20, 20]);
        highlightDict.set(
          'QuadPoints',
          <num>[10, 20, 20, 20, 10, 10, 20, 10],
        );
      });
      expect(data['annotationType'], AnnotationType.highlight);
      expect(
        data['quadPoints'],
        Float32List.fromList(<double>[10, 20, 20, 20, 10, 10, 20, 10]),
      );
    });

    test('should set quadpoints to null when empty', () async {
      final data = await _createData('Highlight', 121, (highlightDict) {
        highlightDict.set('Rect', <num>[10, 10, 20, 20]);
        highlightDict.set('QuadPoints', <num>[]);
      });
      expect(data['annotationType'], AnnotationType.highlight);
      expect(data['quadPoints'], isNull);
    });

    test('should create a new Highlight annotation', () async {
      final data = await _saveNewAnnotations(XRefMock(), [
        {
          'annotationType': AnnotationEditorType.highlight,
          'rect': <num>[12, 34, 56, 78],
          'rotation': 0,
          'opacity': 1,
          'color': <int>[0, 0, 0],
          'quadPoints': <num>[1, 2, 3, 4, 5, 6, 7],
          'outlines': <List<num>>[
            <num>[8, 9, 10, 11],
            <num>[12, 13, 14, 15],
          ],
        },
      ]);

      expect(
        _replaceDate(data[0]),
        '1 0 obj\n'
        '<< /Type /Annot /Subtype /Highlight /CreationDate (date) '
        '/Rect [12 34 56 78] '
        '/F 4 /Border [0 0 0] /Rotate 0 /QuadPoints [1 2 3 4 5 6 7] '
        '/C [0 0 0] '
        '/CA 1 /AP << /N 2 0 R>>>>\n'
        'endobj\n',
      );

      expect(
        data[1],
        '2 0 obj\n'
        '<< /FormType 1 /Subtype /Form /Type /XObject /BBox [12 34 56 78] '
        '/Length 47 /Resources << /ExtGState << /R0 << /BM /Multiply>>>>>>>> '
        'stream\n'
        '0 g\n'
        '/R0 gs\n'
        '8 9 m\n'
        '10 11 l\n'
        'h\n'
        '12 13 m\n'
        '14 15 l\n'
        'h\n'
        'f*\n'
        'endstream\n'
        'endobj\n',
      );
    });

    test('should render a new Highlight annotation for printing', () async {
      final (highlightAnnotation, evaluator) = await _printNewAnnotation({
        'annotationType': AnnotationEditorType.highlight,
        'rect': <num>[12, 34, 56, 78],
        'rotation': 0,
        'opacity': 0.5,
        'color': <int>[0, 255, 0],
        'quadPoints': <num>[1, 2, 3, 4, 5, 6, 7],
        'outlines': <List<num>>[
          <num>[8, 9, 10, 11],
        ],
      });

      final result = await highlightAnnotation.getOperatorList(
        evaluator,
        WorkerTask('test Highlight printing'),
        RenderingIntentFlag.print,
        null,
      );
      final opList = result.opList!;

      expect(opList.argsArray.length, 5);
      expect(opList.fnArray, <int>[
        OPS.beginAnnotation,
        OPS.setFillRGBColor,
        OPS.setGState,
        OPS.constructPath,
        OPS.endAnnotation,
      ]);
    });

    Map<String, dynamic> newFreeHighlight(num opacity, List<int> color) => {
          'annotationType': AnnotationEditorType.highlight,
          'rect': <num>[12, 34, 56, 78],
          'rotation': 0,
          'opacity': opacity,
          'color': color,
          'thickness': 3.14,
          'quadPoints': null,
          'outlines': {
            'outline': Float32List.fromList(<double>[
              _nan, _nan, 8, 9, 10, 11, _nan, _nan, 12, 13, 14, 15, //
            ]),
            'points': <Float32List>[
              Float32List.fromList(<double>[16, 17, 18, 19]),
            ],
          },
        };

    test('should create a new free Highlight annotation', () async {
      final data = await _saveNewAnnotations(
        XRefMock(),
        [
          newFreeHighlight(1, <int>[0, 0, 0])
        ],
      );

      expect(
        _replaceDate(data[0]),
        '1 0 obj\n'
        '<< /Type /Annot /Subtype /Ink /CreationDate (date) '
        '/Rect [12 34 56 78] '
        '/InkList [[16 17 18 19]] /F 4 /Rotate 0 /IT /InkHighlight '
        '/BS << /W 3.14>> '
        '/C [0 0 0] /CA 1 /AP << /N 2 0 R>>>>\n'
        'endobj\n',
      );

      expect(
        data[1],
        '2 0 obj\n'
        '<< /FormType 1 /Subtype /Form /Type /XObject /BBox [12 34 56 78] '
        '/Length 30 /Resources << /ExtGState << /R0 << /BM /Multiply>>>>>>>> '
        'stream\n'
        '0 g\n'
        '/R0 gs\n'
        '10 11 m\n'
        '14 15 l\n'
        'h f\n'
        'endstream\n'
        'endobj\n',
      );
    });

    test('should render a new free Highlight annotation for printing',
        () async {
      final (highlightAnnotation, evaluator) =
          await _printNewAnnotation(newFreeHighlight(0.5, <int>[0, 255, 0]));

      final result = await highlightAnnotation.getOperatorList(
        evaluator,
        WorkerTask('test free Highlight printing'),
        RenderingIntentFlag.print,
        null,
      );
      final opList = result.opList!;

      expect(opList.argsArray.length, 5);
      expect(opList.fnArray, <int>[
        OPS.beginAnnotation,
        OPS.setFillRGBColor,
        OPS.setGState,
        OPS.constructPath,
        OPS.endAnnotation,
      ]);
    });

    test('should update an existing Highlight annotation', () async {
      final highlightDict = Dict();
      highlightDict.set('Type', Name.get('Annot'));
      highlightDict.set('Subtype', Name.get('Highlight'));
      highlightDict.set('Rotate', 0);
      highlightDict.set('CreationDate', 'D:20190423');

      final highlightRef = Ref.get(143, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: highlightRef, data: highlightDict),
      ]);

      final data = await _saveNewAnnotations(xref, [
        {
          'annotationType': AnnotationEditorType.highlight,
          'rotation': 90,
          'popup': {
            'contents': 'Hello PDF.js World !',
            'rect': <num>[1, 2, 3, 4],
          },
          'id': '143R',
          'ref': highlightRef,
          'oldAnnotation': highlightDict,
        },
      ]);

      expect(
        data[0],
        '1 0 obj\n'
        '<< /Type /Annot /Subtype /Popup /Open false /Rect [1 2 3 4] '
        '/Parent 143 0 R>>\n'
        'endobj\n',
      );

      expect(
        _replaceDates(data[1]),
        '143 0 obj\n'
        '<< /Type /Annot /Subtype /Highlight /Rotate 90 /CreationDate (date) '
        '/M (date) '
        '/F 4 /Contents (Hello PDF.js World !) /Popup 1 0 R>>\n'
        'endobj\n',
      );
    });

    test(
        'should update an existing Highlight annotation in removing its '
        'popup', () async {
      final popupRef = Ref.get(111, 0);
      final highlightDict = Dict();
      highlightDict.set('Type', Name.get('Annot'));
      highlightDict.set('Subtype', Name.get('Highlight'));
      highlightDict.set('Rotate', 0);
      highlightDict.set('CreationDate', 'D:20190423');
      highlightDict.set('Contents', 'Hello PDF.js World !');
      highlightDict.set('Popup', popupRef);
      final highlightRef = Ref.get(143, 0);

      final highlightPopupDict = Dict();
      highlightPopupDict.set('Type', Name.get('Annot'));
      highlightPopupDict.set('Subtype', Name.get('Popup'));
      highlightPopupDict.set('Open', false);
      highlightPopupDict.set('Rect', <num>[1, 2, 3, 4]);
      highlightPopupDict.set('Parent', highlightRef);

      final xref = XRefMock([
        XRefMockEntry(ref: highlightRef, data: highlightDict),
        XRefMockEntry(ref: popupRef, data: highlightPopupDict),
      ]);

      final data = await _saveNewAnnotations(xref, [
        {
          'annotationType': AnnotationEditorType.highlight,
          'rotation': 90,
          'popup': {
            'contents': '',
            'deleted': true,
            'rect': <num>[1, 2, 3, 4],
          },
          'id': '143R',
          'ref': highlightRef,
          'oldAnnotation': highlightDict,
          'popupRef': popupRef,
        },
      ]);

      expect(
        _replaceDates(data[0]),
        '143 0 obj\n'
        '<< /Type /Annot /Subtype /Highlight /Rotate 90 /CreationDate (date) '
        '/M (date) '
        '/F 4>>\n'
        'endobj\n',
      );
    });
  });

  for (final (subtype, type) in <(String, int)>[
    ('Underline', AnnotationType.underline),
    ('Squiggly', AnnotationType.squiggly),
    ('StrikeOut', AnnotationType.strikeout),
  ]) {
    group('${subtype}Annotation', () {
      test('should set quadpoints to null if not defined', () async {
        final data = await _createData(subtype, 121);
        expect(data['annotationType'], type);
        expect(data['quadPoints'], isNull);
      });

      test('should set quadpoints if defined', () async {
        final data = await _createData(subtype, 121, (dict) {
          dict.set('Rect', <num>[10, 10, 20, 20]);
          dict.set('QuadPoints', <num>[10, 20, 20, 20, 10, 10, 20, 10]);
        });
        expect(data['annotationType'], type);
        expect(
          data['quadPoints'],
          Float32List.fromList(<double>[10, 20, 20, 20, 10, 10, 20, 10]),
        );
      });
    });
  }

  group('StampAnnotation for signatures', () {
    test('should create a new Stamp annotation', () async {
      final data = await _saveNewAnnotations(XRefMock(), [
        {
          'annotationType': 101,
          'isSignature': true,
          'areContours': true,
          'color': <int>[0, 0, 0],
          'thickness': 0,
          'pageIndex': 0,
          'rect': <num>[12, 34, 56, 78],
          'rotation': 0,
          'structTreeParentId': null,
          'lines': <List<num>>[
            <num>[_nan, _nan, _nan, _nan, 1, 2, 3, 4, 5, 6, 7, 8],
          ],
        },
      ]);

      expect(
        _replaceDate(data[0]),
        '1 0 obj\n'
        '<< /Type /Annot /Subtype /Stamp /CreationDate (date) '
        '/Rect [12 34 56 78] '
        '/F 4 /Border [0 0 0] '
        '/Rotate 0 /AP << /N 2 0 R>>>>\n'
        'endobj\n',
      );

      expect(
        data[1],
        '2 0 obj\n'
        '<< /FormType 1 /Subtype /Form /Type /XObject /BBox [12 34 56 78] '
        '/Length 37>> stream\n'
        '0 w 1 J 1 j\n'
        '0 g\n'
        '1 2 m\n'
        '3 4 5 6 7 8 c\n'
        'F\n'
        'endstream\n'
        'endobj\n',
      );
    });
  });
}
