// Copyright 2017 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

part of 'annotation_spec_test.dart';

String _replaceDate(String data) =>
    data.replaceFirst(RegExp(r'\(D:\d+\)'), '(date)');

const String _utf16String =
    '\x30\x53\x30\x93\x30\x6b\x30\x61\x30\x6f\x4e\x16\x75\x4c\x30\x6e';

Future<String?> _getAppearance(
  Annotation annotation,
  PartialEvaluator evaluator,
  int intent,
  AnnotationStorageMap annotationStorage,
) async {
  final appearance = await (annotation as WidgetAnnotation).getAppearance(
    evaluator,
    WorkerTask('test print'),
    intent,
    annotationStorage,
  );
  return appearance?.content;
}

void widgetTests() {
  group('WidgetAnnotation', () {
    late Dict widgetDict;

    setUp(() {
      widgetDict = Dict();
      widgetDict.set('Type', Name.get('Annot'));
      widgetDict.set('Subtype', Name.get('Widget'));
    });

    test('should handle unknown field names', () async {
      final widgetRef = Ref.get(20, 0);
      final xref = XRefMock([XRefMockEntry(ref: widgetRef, data: widgetDict)]);

      final data = await createAnnotationData(xref, widgetRef);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['fieldName'], '');
    });

    test('should construct the field name when there are no ancestors',
        () async {
      widgetDict.set('T', 'foo');

      final widgetRef = Ref.get(21, 0);
      final xref = XRefMock([XRefMockEntry(ref: widgetRef, data: widgetDict)]);

      final data = await createAnnotationData(xref, widgetRef);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['fieldName'], 'foo');
    });

    test('should construct the field name when there are ancestors', () async {
      final firstParent = Dict();
      firstParent.set('T', 'foo');

      final secondParent = Dict();
      secondParent.set('Parent', firstParent);
      secondParent.set('T', 'bar');

      widgetDict.set('Parent', secondParent);
      widgetDict.set('T', 'baz');

      final widgetRef = Ref.get(22, 0);
      final xref = XRefMock([XRefMockEntry(ref: widgetRef, data: widgetDict)]);

      final data = await createAnnotationData(xref, widgetRef);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['fieldName'], 'foo.bar.baz');
    });

    test(
        'should construct the field name if a parent is not a dictionary '
        '(issue 8143)', () async {
      final parentDict = Dict();
      parentDict.set('Parent', null);
      parentDict.set('T', 'foo');

      widgetDict.set('Parent', parentDict);
      widgetDict.set('T', 'bar');

      final widgetRef = Ref.get(22, 0);
      final xref = XRefMock([XRefMockEntry(ref: widgetRef, data: widgetDict)]);

      final data = await createAnnotationData(xref, widgetRef);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['fieldName'], 'foo.bar');
    });
  });

  group('TextWidgetAnnotation', () {
    late Dict textWidgetDict;
    late XRefMockEntry helvRefObj, gothRefObj;

    setUp(() {
      textWidgetDict = Dict();
      textWidgetDict.set('Type', Name.get('Annot'));
      textWidgetDict.set('Subtype', Name.get('Widget'));
      textWidgetDict.set('FT', Name.get('Tx'));

      final helvDict = Dict();
      helvDict.set('BaseFont', Name.get('Helvetica'));
      helvDict.set('Type', Name.get('Font'));
      helvDict.set('Subtype', Name.get('Type1'));

      final gothDict = Dict();
      gothDict.set('BaseFont', Name.get('MSGothic'));
      gothDict.set('Type', Name.get('Font'));
      gothDict.set('Subtype', Name.get('Type0'));
      gothDict.set('Encoding', Name.get('UniJIS-UTF16-H'));
      gothDict.set('Name', Name.get('MSGothic'));

      final cidSysInfoDict = Dict();
      cidSysInfoDict.set('Ordering', 'Japan1');
      cidSysInfoDict.set('Registry', 'Adobe');
      cidSysInfoDict.set('Supplement', '5');

      final fontDescriptorDict = Dict();
      fontDescriptorDict.set('FontName', Name.get('MSGothic'));
      fontDescriptorDict.set('CapHeight', '680');

      final gothDescendantDict = Dict();
      gothDescendantDict.set('BaseFont', Name.get('MSGothic'));
      gothDescendantDict.set('CIDSystemInfo', cidSysInfoDict);
      gothDescendantDict.set('Subtype', Name.get('CIDFontType2'));
      gothDescendantDict.set('Type', Name.get('Font'));
      gothDescendantDict.set('FontDescriptor', fontDescriptorDict);

      gothDict.set('DescendantFonts', <Object?>[gothDescendantDict]);

      final helvRef = Ref.get(314, 0);
      final gothRef = Ref.get(159, 0);
      helvRefObj = XRefMockEntry(ref: helvRef, data: helvDict);
      gothRefObj = XRefMockEntry(ref: gothRef, data: gothDict);
      final resourceDict = Dict();
      final fontDict = Dict();
      fontDict.set('Helv', helvRef);
      resourceDict.set('Font', fontDict);

      textWidgetDict.set('DA', '/Helv 5 Tf');
      textWidgetDict.set('DR', resourceDict);
      textWidgetDict.set('Rect', <num>[0, 0, 32, 10]);
    });

    void useGoth() {
      ((textWidgetDict.get('DR') as Dict).get('Font') as Dict)
          .set('Goth', gothRefObj.ref);
    }

    test('should handle unknown text alignment, maximum length and flags',
        () async {
      textWidgetDict.set('DV', 'foo');

      final textWidgetRef = Ref.get(124, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
      ]);

      final data = await createAnnotationData(xref, textWidgetRef);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['textAlignment'], isNull);
      expect(data['maxLen'], 0);
      expect(data['readOnly'], false);
      expect(data['hidden'], false);
      expect(data['multiLine'], false);
      expect(data['comb'], false);
      expect(data['defaultFieldValue'], 'foo');
    });

    test('should not set invalid text alignment, maximum length and flags',
        () async {
      textWidgetDict.set('Q', 'center');
      textWidgetDict.set('MaxLen', 'five');
      textWidgetDict.set('Ff', 'readonly');

      final textWidgetRef = Ref.get(43, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
      ]);

      final data = await createAnnotationData(xref, textWidgetRef);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['textAlignment'], isNull);
      expect(data['maxLen'], 0);
      expect(data['readOnly'], false);
      expect(data['hidden'], false);
      expect(data['multiLine'], false);
      expect(data['comb'], false);
    });

    test('should set valid text alignment, maximum length and flags', () async {
      textWidgetDict.set('Q', 1);
      textWidgetDict.set('MaxLen', 20);
      textWidgetDict.set(
        'Ff',
        AnnotationFieldFlag.readOnly + AnnotationFieldFlag.multiline,
      );

      final textWidgetRef = Ref.get(84, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
      ]);

      final data = await createAnnotationData(xref, textWidgetRef);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['textAlignment'], 1);
      expect(data['maxLen'], 20);
      expect(data['readOnly'], true);
      expect(data['hidden'], false);
      expect(data['multiLine'], true);
    });

    test('should reject comb fields without a maximum length', () async {
      textWidgetDict.set('Ff', AnnotationFieldFlag.comb);

      final textWidgetRef = Ref.get(46, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
      ]);

      final data = await createAnnotationData(xref, textWidgetRef);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['comb'], false);
    });

    test('should accept comb fields with a maximum length', () async {
      textWidgetDict.set('MaxLen', 20);
      textWidgetDict.set('Ff', AnnotationFieldFlag.comb);

      final textWidgetRef = Ref.get(46, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
      ]);

      final data = await createAnnotationData(xref, textWidgetRef);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['comb'], true);
    });

    test('should only accept comb fields when the flags are valid', () async {
      final invalidFieldFlags = <int>[
        AnnotationFieldFlag.multiline,
        AnnotationFieldFlag.password,
        AnnotationFieldFlag.fileSelect,
      ];

      // Start with all invalid flags set and remove them one by one.
      // The field may only use combs when all invalid flags are unset.
      var flags = AnnotationFieldFlag.comb +
          AnnotationFieldFlag.multiline +
          AnnotationFieldFlag.password +
          AnnotationFieldFlag.fileSelect;

      for (var i = 0, ii = invalidFieldFlags.length; i <= ii; i++) {
        textWidgetDict.set('MaxLen', 20);
        textWidgetDict.set('Ff', flags);

        final textWidgetRef = Ref.get(93, 0);
        final xref = XRefMock([
          XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
        ]);

        final data = await createAnnotationData(xref, textWidgetRef);
        expect(data['annotationType'], AnnotationType.widget);

        final valid = invalidFieldFlags.isEmpty;
        expect(data['comb'], valid);

        // Remove the last invalid flag for the next iteration.
        if (!valid) {
          flags -= invalidFieldFlags.removeLast();
        }
      }
    });

    Future<(Annotation, PartialEvaluator)> createTextWidget(
      List<XRefMockEntry> extraEntries, [
      int num = 271,
    ]) async {
      final textWidgetRef = Ref.get(num, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
        ...extraEntries,
      ]);
      final evaluator = createEvaluator(xref);
      final annotation = await createAnnotation(xref, textWidgetRef);
      return (annotation, evaluator);
    }

    test('should render regular text for printing', () async {
      final (annotation, evaluator) = await createTextWidget([helvRefObj]);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'test\\print'},
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      expect(
        appearance,
        '/Tx BMC q BT /Helv 5 Tf 1 0 0 1 0 0 Tm'
        ' 2 3.07 Td (test\\\\print) Tj ET Q EMC',
      );
    });

    test('should render regular text in Japanese for printing', () async {
      useGoth();
      textWidgetDict.set('DA', '/Goth 5 Tf');

      final (annotation, evaluator) = await createTextWidget([gothRefObj]);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'こんにちは世界の'},
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      expect(
        appearance,
        '/Tx BMC q BT /Goth 5 Tf 1 0 0 1 0 0 Tm'
        ' 2 3.07 Td ($_utf16String) Tj ET Q EMC',
      );
    });

    test('should render regular text for printing using normal appearance',
        () async {
      final appearanceStatesDict = Dict();
      final normalAppearanceDict = Dict();

      final normalAppearanceStream = StringStream('0.1 0.2 0.3 rg');
      normalAppearanceStream.dict = normalAppearanceDict;

      appearanceStatesDict.set('N', normalAppearanceStream);
      textWidgetDict.set('AP', appearanceStatesDict);

      final (annotation, evaluator) = await createTextWidget([helvRefObj]);
      final annotationStorage = <String, dynamic>{};

      final result = await annotation.getOperatorList(
        evaluator,
        WorkerTask('test print'),
        RenderingIntentFlag.print,
        annotationStorage,
      );
      final opList = result.opList!;
      expect(opList.argsArray.length, 3);
      expect(opList.fnArray, <int>[
        OPS.beginAnnotation,
        OPS.setFillRGBColor,
        OPS.endAnnotation,
      ]);
      expect(opList.argsArray[0], <Object?>[
        '271R',
        <num>[0, 0, 32, 10],
        <num>[32, 0, 0, 10, 0, 0],
        <num>[1, 0, 0, 1, 0, 0],
        false,
      ]);
      expect(opList.argsArray[1], <Object?>[_rgb123]);
    });

    test('should render auto-sized text for printing', () async {
      textWidgetDict.set('DA', '/Helv 0 Tf');

      final (annotation, evaluator) = await createTextWidget([helvRefObj]);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'test (print)'},
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      expect(
        appearance,
        '/Tx BMC q BT /Helv 5.92 Tf 0 g 1 0 0 1 0 0 Tm'
        ' 2 3.07 Td (test \\(print\\)) Tj ET Q EMC',
      );
    });

    test('should render auto-sized text in Japanese for printing', () async {
      useGoth();
      textWidgetDict.set('DA', '/Goth 0 Tf');

      final (annotation, evaluator) = await createTextWidget([gothRefObj]);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'こんにちは世界の'},
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      expect(
        appearance,
        '/Tx BMC q BT /Goth 3.5 Tf 0 g 1 0 0 1 0 0 Tm'
        ' 2 3.07 Td ($_utf16String) Tj ET Q EMC',
      );
    });

    test('should not render a password for printing', () async {
      textWidgetDict.set('Ff', AnnotationFieldFlag.password);

      final (annotation, evaluator) = await createTextWidget([helvRefObj]);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'mypassword'},
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      expect(appearance, isNull);
    });

    test('should render multiline text for printing', () async {
      textWidgetDict.set('Ff', AnnotationFieldFlag.multiline);

      final (annotation, evaluator) = await createTextWidget([helvRefObj]);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {
          'value': 'a aa aaa aaaa aaaaa aaaaaa '
              'pneumonoultramicroscopicsilicovolcanoconiosis',
        },
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      expect(
        appearance,
        '/Tx BMC q BT /Helv 5 Tf 1 0 0 1 0 10 Tm '
        '2 -6.93 Td (a aa aaa ) Tj\n'
        '0 -8 Td (aaaa aaaaa ) Tj\n'
        '0 -8 Td (aaaaaa ) Tj\n'
        '0 -8 Td (pneumonoultr) Tj\n'
        '0 -8 Td (amicroscopi) Tj\n'
        '0 -8 Td (csilicovolca) Tj\n'
        '0 -8 Td (noconiosis) Tj ET Q EMC',
      );
    });

    test('should render multiline text in Japanese for printing', () async {
      textWidgetDict.set('Ff', AnnotationFieldFlag.multiline);
      useGoth();
      textWidgetDict.set('DA', '/Goth 5 Tf');

      final (annotation, evaluator) = await createTextWidget([gothRefObj]);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'こんにちは世界の'},
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      expect(
        appearance,
        '/Tx BMC q BT /Goth 5 Tf 1 0 0 1 0 10 Tm '
        '2 -6.93 Td (\x30\x53\x30\x93\x30\x6b\x30\x61\x30\x6f) Tj\n'
        '0 -8 Td (\x4e\x16\x75\x4c\x30\x6e) Tj ET Q EMC',
      );
    });

    test('should render multiline text with various EOL for printing',
        () async {
      textWidgetDict.set('Ff', AnnotationFieldFlag.multiline);
      textWidgetDict.set('Rect', <num>[0, 0, 128, 10]);

      final (annotation, evaluator) = await createTextWidget([helvRefObj]);
      const expectedAppearance = '/Tx BMC q BT /Helv 5 Tf 1 0 0 1 0 10 Tm '
          '2 -6.93 Td '
          '(Lorem ipsum dolor sit amet, consectetur adipiscing elit.) Tj\n'
          '0 -8 Td '
          '(Aliquam vitae felis ac lectus bibendum ultricies quis non) Tj\n'
          '0 -8 Td '
          '( diam.) Tj\n'
          '0 -8 Td '
          '(Morbi id porttitor quam, a iaculis dui.) Tj\n'
          '0 -8 Td '
          '(Pellentesque habitant morbi tristique senectus et netus ) Tj\n'
          '0 -8 Td '
          '(et malesuada fames ac turpis egestas.) Tj\n'
          '0 -8 Td () Tj\n'
          '0 -8 Td () Tj\n'
          '0 -8 Td '
          '(Nulla consectetur, ligula in tincidunt placerat, velit ) Tj\n'
          '0 -8 Td '
          '(augue consectetur orci, sed mattis libero nunc ut massa.) Tj\n'
          '0 -8 Td '
          '(Etiam facilisis tempus interdum.) Tj ET Q EMC';

      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {
          'value': 'Lorem ipsum dolor sit amet, consectetur adipiscing elit.\r'
              'Aliquam vitae felis ac lectus bibendum ultricies quis non '
              'diam.\n'
              'Morbi id porttitor quam, a iaculis dui.\r\n'
              'Pellentesque habitant morbi tristique senectus et '
              'netus et malesuada fames ac turpis egestas.\n\r\n\r'
              'Nulla consectetur, ligula in tincidunt placerat, '
              'velit augue consectetur orci, sed mattis libero nunc ut '
              'massa.\r'
              'Etiam facilisis tempus interdum.',
        },
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );

      expect(appearance, expectedAppearance);
    });

    test('should render comb for printing', () async {
      textWidgetDict.set('Ff', AnnotationFieldFlag.comb);
      textWidgetDict.set('MaxLen', 4);

      final (annotation, evaluator) = await createTextWidget([helvRefObj]);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'aa(aa)a\\'},
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      expect(
        appearance,
        '/Tx BMC q BT /Helv 5 Tf 1 0 0 1 2 3.07 Tm'
        ' (a) Tj 8 0 Td (a) Tj 8 0 Td (\\() Tj'
        ' 8 0 Td (a) Tj 8 0 Td (a) Tj'
        ' 8 0 Td (\\)) Tj 8 0 Td (a) Tj'
        ' 8 0 Td (\\\\) Tj ET Q EMC',
      );
    });

    test('should render comb with Japanese text for printing', () async {
      textWidgetDict.set('Ff', AnnotationFieldFlag.comb);
      textWidgetDict.set('MaxLen', 4);
      useGoth();
      textWidgetDict.set('DA', '/Goth 5 Tf');
      textWidgetDict.set('Rect', <num>[0, 0, 32, 10]);

      final (annotation, evaluator) = await createTextWidget([gothRefObj]);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'こんにちは世界の'},
      };

      final appearance = await _getAppearance(
        annotation,
        evaluator,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      expect(
        appearance,
        '/Tx BMC q BT /Goth 5 Tf 1 0 0 1 2 3.07 Tm'
        ' (\x30\x53) Tj 8 0 Td (\x30\x93) Tj 8 0 Td (\x30\x6b) Tj'
        ' 8 0 Td (\x30\x61) Tj 8 0 Td (\x30\x6f) Tj'
        ' 8 0 Td (\x4e\x16) Tj 8 0 Td (\x75\x4c) Tj'
        ' 8 0 Td (\x30\x6e) Tj ET Q EMC',
      );
    });

    test('should save text', () async {
      final textWidgetRef = Ref.get(123, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
        helvRefObj,
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test save');

      final annotation = await createAnnotation(xref, textWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'hello world'},
      };
      final changes = RefSetCache();

      await annotation.save(evaluator, task, annotationStorage, changes);
      final data = await writeChanges(changes, xref);
      expect(data.length, 2);
      final newData = data[0], oldData = data[1];
      expect(oldData.ref, Ref.get(123, 0));
      expect(newData.ref, Ref.get(2, 0));

      expect(
        _replaceDate(oldData.data as String),
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Tx /DA (/Helv 5 Tf) /DR '
        '<< /Font << /Helv 314 0 R>>>> /Rect [0 0 32 10] '
        '/V (hello world) /AP << /N 2 0 R>> /M (date)>>\nendobj\n',
      );
      expect(
        newData.data,
        '2 0 obj\n<< /Subtype /Form /Resources '
        '<< /Font << /Helv 314 0 R>>>> /BBox [0 0 32 10] /Length 74>> stream\n'
        '/Tx BMC q BT /Helv 5 Tf 1 0 0 1 0 0 Tm 2 3.07 Td (hello world) Tj '
        'ET Q EMC\nendstream\nendobj\n',
      );
    });

    test('should save the text in two fields with the same name', () async {
      final textWidget1Ref = Ref.get(123, 0);
      final textWidget2Ref = Ref.get(124, 0);

      final parentRef = Ref.get(125, 0);
      textWidgetDict.set('Parent', parentRef);
      final parentDict = Dict();
      parentDict.set('Kids', <Object?>[textWidget1Ref, textWidget2Ref]);
      parentDict.set('T', 'foo');
      final textWidget2Dict = textWidgetDict.clone();

      final xref = XRefMock([
        XRefMockEntry(ref: textWidget1Ref, data: textWidgetDict),
        XRefMockEntry(ref: textWidget2Ref, data: textWidget2Dict),
        XRefMockEntry(ref: parentRef, data: parentDict),
        helvRefObj,
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test save');

      final annotation1 = await createAnnotation(xref, textWidget1Ref);
      final annotation2 = await createAnnotation(xref, textWidget2Ref);
      final annotationStorage = <String, dynamic>{
        annotation1.data['id']: {'value': 'hello world'},
        annotation2.data['id']: {'value': 'hello world'},
      };
      final changes = RefSetCache();

      await annotation1.save(evaluator, task, annotationStorage, changes);
      await annotation2.save(evaluator, task, annotationStorage, changes);
      final data = await writeChanges(changes, xref);
      expect(data.length, 5);
      final data1 = data[2], data2 = data[3], parentData = data[4];
      expect(data1.ref, textWidget1Ref);
      expect(data2.ref, textWidget2Ref);
      expect(parentData.ref, parentRef);

      expect(
        _replaceDate(data1.data as String),
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Tx /DA (/Helv 5 Tf) /DR '
        '<< /Font << /Helv 314 0 R>>>> /Rect [0 0 32 10] '
        '/Parent 125 0 R /AP << /N 4 0 R>> /M (date)>>\nendobj\n',
      );
      expect(
        _replaceDate(data2.data as String),
        '124 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Tx /DA (/Helv 5 Tf) /DR '
        '<< /Font << /Helv 314 0 R>>>> /Rect [0 0 32 10] '
        '/Parent 125 0 R /AP << /N 5 0 R>> /M (date)>>\nendobj\n',
      );
      expect(
        parentData.data,
        '125 0 obj\n<< /Kids [123 0 R 124 0 R] /T (foo) /V (hello world)>>'
        '\nendobj\n',
      );
    });

    test('should save rotated text', () async {
      final textWidgetRef = Ref.get(123, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
        helvRefObj,
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test save');

      final annotation = await createAnnotation(xref, textWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'hello world', 'rotation': 90},
      };
      final changes = RefSetCache();

      await annotation.save(evaluator, task, annotationStorage, changes);
      final data = await writeChanges(changes, xref);
      expect(data.length, 2);
      final newData = data[0], oldData = data[1];
      expect(oldData.ref, Ref.get(123, 0));
      expect(newData.ref, Ref.get(2, 0));

      expect(
        _replaceDate(oldData.data as String),
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Tx /DA (/Helv 5 Tf) /DR '
        '<< /Font << /Helv 314 0 R>>>> /Rect [0 0 32 10] '
        '/V (hello world) /MK << /R 90>> /AP << /N 2 0 R>> /M (date)>>'
        '\nendobj\n',
      );
      expect(
        newData.data,
        '2 0 obj\n<< /Subtype /Form /Resources '
        '<< /Font << /Helv 314 0 R>>>> /BBox [0 0 10 32] '
        '/Matrix [0 1 -1 0 32 0] /Length 74>> stream\n'
        '/Tx BMC q BT /Helv 5 Tf 1 0 0 1 0 0 Tm 2 2.94 Td (hello world) Tj '
        'ET Q EMC\nendstream\nendobj\n',
      );
    });

    test('should compress and save text', () async {
      // pdf.js compresses with `CompressionStream`; the Dart writer uses the
      // `customStreamCompressor` hook, set here with `dart:io`'s zlib.
      final previousCompressor = customStreamCompressor;
      customStreamCompressor =
          (bytes) async => Uint8List.fromList(zlib.encode(bytes));
      addTearDown(() => customStreamCompressor = previousCompressor);

      final textWidgetRef = Ref.get(123, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
        helvRefObj,
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test save');

      final annotation = await createAnnotation(xref, textWidgetRef);
      final value = 'a' * 256;
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': value},
      };
      final changes = RefSetCache();

      await annotation.save(evaluator, task, annotationStorage, changes);
      final data = await writeChanges(changes, xref);
      expect(data.length, 2);
      final newData = data[0], oldData = data[1];
      expect(oldData.ref, Ref.get(123, 0));
      expect(newData.ref, Ref.get(2, 0));

      expect(
        _replaceDate(oldData.data as String),
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Tx /DA (/Helv 5 Tf) /DR '
        '<< /Font << /Helv 314 0 R>>>> /Rect [0 0 32 10] '
        '/V ($value) /AP << /N 2 0 R>> /M (date)>>\nendobj\n',
      );

      final newString = newData.data as String;
      final compressedStream = newString.substring(
        newString.indexOf('stream\n') + 'stream\n'.length,
        newString.indexOf('\nendstream'),
      );
      // Ensure that the data was in fact (significantly) compressed.
      expect(compressedStream.length, lessThan(value.length / 3));

      expect(
        newString,
        '2 0 obj\n<< /Subtype /Form /Resources '
        '<< /Font << /Helv 314 0 R>>>> /BBox [0 0 32 10] '
        '/Filter /FlateDecode /Length ${compressedStream.length}>> stream\n'
        '$compressedStream\nendstream\nendobj\n',
      );

      // Given that the exact compression-output may differ between environments
      // and browsers, ensure that the resulting data can be correctly decoded
      // by our `FlateStream`-implementation since that simulates opening the
      // generated data with the PDF.js library.
      final flateStream = FlateStream(StringStream(compressedStream));
      expect(
        flateStream.getString(),
        '/Tx BMC q BT /Helv 5 Tf 1 0 0 1 0 0 Tm 2 3.07 Td ($value) Tj ET Q EMC',
      );
    });

    test('should get field object for usage in JS sandbox', () async {
      final textWidgetRef = Ref.get(123, 0);
      final xDictRef = Ref.get(141, 0);
      final dDictRef = Ref.get(262, 0);
      final next0Ref = Ref.get(314, 0);
      final next1Ref = Ref.get(271, 0);
      final next2Ref = Ref.get(577, 0);
      final next00Ref = Ref.get(413, 0);
      final xDict = Dict();
      final dDict = Dict();
      final next0Dict = Dict();
      final next1Dict = Dict();
      final next2Dict = Dict();
      final next00Dict = Dict();

      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
        XRefMockEntry(ref: xDictRef, data: xDict),
        XRefMockEntry(ref: dDictRef, data: dDict),
        XRefMockEntry(ref: next0Ref, data: next0Dict),
        XRefMockEntry(ref: next00Ref, data: next00Dict),
        XRefMockEntry(ref: next1Ref, data: next1Dict),
        XRefMockEntry(ref: next2Ref, data: next2Dict),
      ]);

      final js = Name.get('JavaScript');
      final additionalActionsDict = Dict();
      final eDict = Dict();
      eDict.set('JS', 'hello()');
      eDict.set('S', js);
      additionalActionsDict.set('E', eDict);

      // Test the cycle detection here.
      xDict.set('JS', 'world()');
      xDict.set('S', js);
      xDict.set('Next', <Object?>[next0Ref, next1Ref, next2Ref, xDictRef]);

      next0Dict.set('JS', 'olleh()');
      next0Dict.set('S', js);
      next0Dict.set('Next', next00Ref);

      next00Dict.set('JS', 'foo()');
      next00Dict.set('S', js);
      next00Dict.set('Next', next0Ref);

      next1Dict.set('JS', 'dlrow()');
      next1Dict.set('S', js);
      next1Dict.set('Next', xDictRef);

      next2Dict.set('JS', 'oof()');
      next2Dict.set('S', js);

      dDict.set('JS', 'bar()');
      dDict.set('S', js);
      dDict.set('Next', dDictRef);
      additionalActionsDict.set('D', dDictRef);

      additionalActionsDict.set('X', xDictRef);
      textWidgetDict.set('AA', additionalActionsDict);

      final annotation = await createAnnotation(xref, textWidgetRef);
      final fieldObject = annotation.getFieldObject()!;
      final actions = fieldObject['actions'] as Map;
      expect(actions['Mouse Enter'], <String>['hello()']);
      expect(actions['Mouse Exit'], <String>[
        'world()',
        'olleh()',
        'foo()',
        'dlrow()',
        'oof()',
      ]);
      expect(actions['Mouse Down'], <String>['bar()']);
    });

    test('should save Japanese text', () async {
      useGoth();
      textWidgetDict.set('DA', '/Goth 5 Tf');

      final textWidgetRef = Ref.get(123, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: textWidgetRef, data: textWidgetDict),
        gothRefObj,
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test save');

      final annotation = await createAnnotation(xref, textWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': 'こんにちは世界の'},
      };
      final changes = RefSetCache();

      await annotation.save(evaluator, task, annotationStorage, changes);
      final data = await writeChanges(changes, xref);
      expect(data.length, 2);
      final newData = data[0], oldData = data[1];
      expect(oldData.ref, Ref.get(123, 0));
      expect(newData.ref, Ref.get(2, 0));

      expect(
        _replaceDate(oldData.data as String),
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Tx /DA (/Goth 5 Tf) /DR '
        '<< /Font << /Helv 314 0 R /Goth 159 0 R>>>> /Rect [0 0 32 10] '
        '/V (\xfe\xff$_utf16String) /AP << /N 2 0 R>> /M (date)>>\nendobj\n',
      );
      expect(
        newData.data,
        '2 0 obj\n<< /Subtype /Form /Resources '
        '<< /Font << /Helv 314 0 R /Goth 159 0 R>>>> /BBox [0 0 32 10] '
        '/Length 79>> stream\n'
        '/Tx BMC q BT /Goth 5 Tf 1 0 0 1 0 0 Tm 2 3.07 Td ($_utf16String) Tj '
        'ET Q EMC\nendstream\nendobj\n',
      );
    });
  });

  buttonWidgetTests();
  choiceWidgetTests();
}

/// As upstream: 76.5 (0.3 * 255) is rounded half to even, like a store into a
/// `Uint8ClampedArray`.
const String _rgb123 = '#1a334c';
const String _rgb321 = '#4c331a';

/// The checked/unchecked appearance states used by the button tests.
Dict _checkBoxAppearances(String checked, String unchecked) {
  final appearanceStatesDict = Dict();
  final normalAppearanceDict = Dict();
  final checkedAppearanceDict = Dict();
  final uncheckedAppearanceDict = Dict();

  final checkedStream = StringStream(checked);
  checkedStream.dict = checkedAppearanceDict;

  final uncheckedStream = StringStream(unchecked);
  uncheckedStream.dict = uncheckedAppearanceDict;

  checkedAppearanceDict.set('BBox', <num>[0, 0, 8, 8]);
  checkedAppearanceDict.set('FormType', 1);
  checkedAppearanceDict.set('Matrix', <num>[1, 0, 0, 1, 0, 0]);
  normalAppearanceDict.set('Checked', checkedStream);
  normalAppearanceDict.set('Off', uncheckedStream);
  appearanceStatesDict.set('N', normalAppearanceDict);
  return appearanceStatesDict;
}

void _expectColorOpList(
  AnnotationOperatorList result,
  String id,
  String color,
) {
  final opList = result.opList!;
  expect(opList.argsArray.length, 3);
  expect(opList.fnArray, <int>[
    OPS.beginAnnotation,
    OPS.setFillRGBColor,
    OPS.endAnnotation,
  ]);
  expect(opList.argsArray[0], <Object?>[
    id,
    <num>[0, 0, 0, 0],
    <num>[0, 0, 0, 0, 0, 0],
    <num>[1, 0, 0, 1, 0, 0],
    false,
  ]);
  expect(opList.argsArray[1], <Object?>[color]);
}

void buttonWidgetTests() {
  group('ButtonWidgetAnnotation', () {
    late Dict buttonWidgetDict;

    setUp(() {
      buttonWidgetDict = Dict();
      buttonWidgetDict.set('Type', Name.get('Annot'));
      buttonWidgetDict.set('Subtype', Name.get('Widget'));
      buttonWidgetDict.set('FT', Name.get('Btn'));
    });

    Future<Map<String, dynamic>> createButtonData([int num = 124]) {
      final buttonWidgetRef = Ref.get(num, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
      ]);
      return createAnnotationData(xref, buttonWidgetRef);
    }

    test('should handle checkboxes with export value', () async {
      buttonWidgetDict.set('V', Name.get('Checked'));
      buttonWidgetDict.set('DV', Name.get('Off'));

      final appearanceStatesDict = Dict();
      final normalAppearanceDict = Dict();

      normalAppearanceDict.set('Off', 0);
      normalAppearanceDict.set('Checked', 1);
      appearanceStatesDict.set('N', normalAppearanceDict);
      buttonWidgetDict.set('AP', appearanceStatesDict);

      final data = await createButtonData();
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['checkBox'], true);
      expect(data['fieldValue'], 'Checked');
      expect(data['defaultFieldValue'], 'Off');
      expect(data['radioButton'], false);
      expect(data['exportValue'], 'Checked');
    });

    test('should handle checkboxes without export value', () async {
      buttonWidgetDict.set('V', Name.get('Checked'));
      buttonWidgetDict.set('DV', Name.get('Off'));

      final data = await createButtonData();
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['checkBox'], true);
      expect(data['fieldValue'], 'Checked');
      expect(data['defaultFieldValue'], 'Off');
      expect(data['radioButton'], false);
    });

    test('should handle checkboxes without /Off appearance', () async {
      buttonWidgetDict.set('V', Name.get('Checked'));
      buttonWidgetDict.set('DV', Name.get('Off'));

      final appearanceStatesDict = Dict();
      final normalAppearanceDict = Dict();

      normalAppearanceDict.set('Checked', 1);
      appearanceStatesDict.set('N', normalAppearanceDict);
      buttonWidgetDict.set('AP', appearanceStatesDict);

      final data = await createButtonData();
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['checkBox'], true);
      expect(data['fieldValue'], 'Checked');
      expect(data['defaultFieldValue'], 'Off');
      expect(data['radioButton'], false);
      expect(data['exportValue'], 'Checked');
    });

    test('should render checkbox with fallback font for printing', () async {
      buttonWidgetDict.set('AP', _checkBoxAppearances('/ 12 Tf (4) Tj', ''));

      final buttonWidgetRef = Ref.get(124, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
      ]);
      final task = WorkerTask('test print');
      final checkboxEvaluator =
          createEvaluator(xref).clone(<String, dynamic>{'ignoreErrors': true});
      final annotation = await createAnnotation(xref, buttonWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': true},
      };

      final result = await annotation.getOperatorList(
        checkboxEvaluator,
        task,
        RenderingIntentFlag.print,
        annotationStorage,
      );
      final opList = result.opList!;
      expect(opList.argsArray.length, 5);
      expect(opList.fnArray, <int>[
        OPS.beginAnnotation,
        OPS.dependency,
        OPS.setFont,
        OPS.showText,
        OPS.endAnnotation,
      ]);
      expect(opList.argsArray[0], <Object?>[
        '124R',
        <num>[0, 0, 0, 0],
        <num>[0, 0, 0, 0, 0, 0],
        <num>[1, 0, 0, 1, 0, 0],
        false,
      ]);
      final glyphs = (opList.argsArray[3] as List)[0] as List;
      expect((glyphs[0] as dynamic).unicode, '4');
    });

    test('should render checkboxes for printing', () async {
      buttonWidgetDict.set(
        'AP',
        _checkBoxAppearances('0.1 0.2 0.3 rg', '0.3 0.2 0.1 rg'),
      );

      final buttonWidgetRef = Ref.get(124, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test print');

      final annotation = await createAnnotation(xref, buttonWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': true},
      };

      _expectColorOpList(
        await annotation.getOperatorList(
          evaluator,
          task,
          RenderingIntentFlag.print,
          annotationStorage,
        ),
        '124R',
        _rgb123,
      );

      annotationStorage[annotation.data['id']] = {'value': false};

      _expectColorOpList(
        await annotation.getOperatorList(
          evaluator,
          task,
          RenderingIntentFlag.print,
          annotationStorage,
        ),
        '124R',
        _rgb321,
      );
    });

    test('should render checkboxes for printing twice', () async {
      buttonWidgetDict.set(
        'AP',
        _checkBoxAppearances('0.1 0.2 0.3 rg', '0.3 0.2 0.1 rg'),
      );
      buttonWidgetDict.set('AS', Name.get('Off'));

      final buttonWidgetRef = Ref.get(1249, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test print');

      final annotation = await createAnnotation(xref, buttonWidgetRef);
      final annotationStorage = <String, dynamic>{};

      for (var i = 0; i < 2; i++) {
        annotationStorage[annotation.data['id']] = {'value': true};

        _expectColorOpList(
          await annotation.getOperatorList(
            evaluator,
            task,
            RenderingIntentFlag.print,
            annotationStorage,
          ),
          '1249R',
          _rgb123,
        );
      }
    });

    test('should render checkboxes for printing using normal appearance',
        () async {
      buttonWidgetDict.set(
        'AP',
        _checkBoxAppearances('0.1 0.2 0.3 rg', '0.3 0.2 0.1 rg'),
      );
      buttonWidgetDict.set('AS', Name.get('Checked'));

      final buttonWidgetRef = Ref.get(124, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test print');

      final annotation = await createAnnotation(xref, buttonWidgetRef);
      final annotationStorage = <String, dynamic>{};

      _expectColorOpList(
        await annotation.getOperatorList(
          evaluator,
          task,
          RenderingIntentFlag.print,
          annotationStorage,
        ),
        '124R',
        _rgb123,
      );
    });

    Future<void> checkSavedCheckbox(
      Map<String, dynamic> storageValue,
      String expected,
    ) async {
      final appearanceStatesDict = Dict();
      final normalAppearanceDict = Dict();

      normalAppearanceDict.set('Checked', Ref.get(314, 0));
      normalAppearanceDict.set('Off', Ref.get(271, 0));
      appearanceStatesDict.set('N', normalAppearanceDict);

      buttonWidgetDict.set('AP', appearanceStatesDict);
      buttonWidgetDict.set('V', Name.get('Off'));

      final buttonWidgetRef = Ref.get(123, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test save');

      final annotation = await createAnnotation(xref, buttonWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: storageValue,
      };
      final changes = RefSetCache();

      await annotation.save(evaluator, task, annotationStorage, changes);
      final oldData = (await writeChanges(changes, xref))[0];
      expect(oldData.ref, Ref.get(123, 0));
      expect(_replaceDate(oldData.data as String), expected);

      annotationStorage[annotation.data['id']] = {'value': false};

      changes.clear();
      await annotation.save(evaluator, task, annotationStorage, changes);
      expect(changes.size, 0);
    }

    test('should save checkboxes', () async {
      await checkSavedCheckbox(
        {'value': true},
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Btn '
        '/AP << /N << /Checked 314 0 R /Off 271 0 R>>>> '
        '/V /Checked /AS /Checked /M (date)>>\nendobj\n',
      );
    });

    test('should save rotated checkboxes', () async {
      await checkSavedCheckbox(
        {'value': true, 'rotation': 180},
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Btn '
        '/AP << /N << /Checked 314 0 R /Off 271 0 R>>>> '
        '/V /Checked /AS /Checked /M (date) /MK << /R 180>>>>\nendobj\n',
      );
    });

    test('should handle radio buttons with a field value', () async {
      final parentDict = Dict();
      parentDict.set('V', Name.get('1'));

      final normalAppearanceStateDict = Dict();
      normalAppearanceStateDict.set('2', null);

      final appearanceStatesDict = Dict();
      appearanceStatesDict.set('N', normalAppearanceStateDict);

      buttonWidgetDict.set('Ff', AnnotationFieldFlag.radio);
      buttonWidgetDict.set('Parent', parentDict);
      buttonWidgetDict.set('AP', appearanceStatesDict);

      final data = await createButtonData();
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['checkBox'], false);
      expect(data['radioButton'], true);
      expect(data['fieldValue'], '1');
      expect(data['buttonValue'], '2');
    });

    test(
        "should handle radio buttons with a field value that's not an ASCII "
        'string', () async {
      final parentDict = Dict();
      parentDict.set('V', Name.get('\x91I=\x91\xf0\x93\xe0\x97e3'));

      final normalAppearanceStateDict = Dict();
      normalAppearanceStateDict.set('\x91I=\x91\xf0\x93\xe0\x97e3', null);

      final appearanceStatesDict = Dict();
      appearanceStatesDict.set('N', normalAppearanceStateDict);

      buttonWidgetDict.set('Ff', AnnotationFieldFlag.radio);
      buttonWidgetDict.set('Parent', parentDict);
      buttonWidgetDict.set('AP', appearanceStatesDict);

      final data = await createButtonData();
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['checkBox'], false);
      expect(data['radioButton'], true);
      expect(data['fieldValue'], '‚I=‚ðﬁàŠe3');
      expect(data['buttonValue'], '‚I=‚ðﬁàŠe3');
    });

    test('should handle radio buttons without a field value', () async {
      final normalAppearanceStateDict = Dict();
      normalAppearanceStateDict.set('2', null);

      final appearanceStatesDict = Dict();
      appearanceStatesDict.set('N', normalAppearanceStateDict);

      buttonWidgetDict.set('Ff', AnnotationFieldFlag.radio);
      buttonWidgetDict.set('AP', appearanceStatesDict);

      final data = await createButtonData();
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['checkBox'], false);
      expect(data['radioButton'], true);
      expect(data['fieldValue'], isNull);
      expect(data['buttonValue'], '2');
    });

    test('should render radio buttons for printing', () async {
      buttonWidgetDict.set(
        'AP',
        _checkBoxAppearances('0.1 0.2 0.3 rg', '0.3 0.2 0.1 rg'),
      );
      buttonWidgetDict.set('Ff', AnnotationFieldFlag.radio);

      final buttonWidgetRef = Ref.get(124, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test print');

      final annotation = await createAnnotation(xref, buttonWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': true},
      };

      _expectColorOpList(
        await annotation.getOperatorList(
          evaluator,
          task,
          RenderingIntentFlag.print,
          annotationStorage,
        ),
        '124R',
        _rgb123,
      );

      annotationStorage[annotation.data['id']] = {'value': false};

      _expectColorOpList(
        await annotation.getOperatorList(
          evaluator,
          task,
          RenderingIntentFlag.print,
          annotationStorage,
        ),
        '124R',
        _rgb321,
      );
    });

    test('should render radio buttons for printing using normal appearance',
        () async {
      buttonWidgetDict.set(
        'AP',
        _checkBoxAppearances('0.1 0.2 0.3 rg', '0.3 0.2 0.1 rg'),
      );
      buttonWidgetDict.set('Ff', AnnotationFieldFlag.radio);
      buttonWidgetDict.set('AS', Name.get('Off'));

      final buttonWidgetRef = Ref.get(124, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test print');

      final annotation = await createAnnotation(xref, buttonWidgetRef);
      final annotationStorage = <String, dynamic>{};

      _expectColorOpList(
        await annotation.getOperatorList(
          evaluator,
          task,
          RenderingIntentFlag.print,
          annotationStorage,
        ),
        '124R',
        _rgb321,
      );
    });

    Future<void> checkSavedRadioButton({
      required bool withParentValue,
      required String expectedParent,
    }) async {
      final appearanceStatesDict = Dict();
      final normalAppearanceDict = Dict();

      normalAppearanceDict.set('Checked', Ref.get(314, 0));
      normalAppearanceDict.set('Off', Ref.get(271, 0));
      appearanceStatesDict.set('N', normalAppearanceDict);

      buttonWidgetDict.set('Ff', AnnotationFieldFlag.radio);
      buttonWidgetDict.set('AP', appearanceStatesDict);

      final buttonWidgetRef = Ref.get(123, 0);
      final parentRef = Ref.get(456, 0);

      final parentDict = Dict();
      if (withParentValue) {
        parentDict.set('V', Name.get('Off'));
      }
      parentDict.set('Kids', <Object?>[buttonWidgetRef]);
      parentDict.set('T', 'RadioGroup');
      buttonWidgetDict.set('Parent', parentRef);

      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
        XRefMockEntry(ref: parentRef, data: parentDict),
      ]);

      parentDict.assignXref(xref);
      buttonWidgetDict.assignXref(xref);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test save');

      final annotation = await createAnnotation(xref, buttonWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': true},
      };
      final changes = RefSetCache();

      await annotation.save(evaluator, task, annotationStorage, changes);
      final data = await writeChanges(changes, xref);
      expect(data.length, 2);
      final radioData = data[0], parentData = data[1];
      expect(radioData.ref, Ref.get(123, 0));
      expect(
        _replaceDate(radioData.data as String),
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 32768 '
        '/AP << /N << /Checked 314 0 R /Off 271 0 R>>>> '
        '/Parent 456 0 R /AS /Checked /M (date)>>\nendobj\n',
      );
      expect(parentData.ref, Ref.get(456, 0));
      expect(parentData.data, expectedParent);

      if (withParentValue) {
        annotationStorage[annotation.data['id']] = {'value': false};

        changes.clear();
        await annotation.save(evaluator, task, annotationStorage, changes);
        expect(changes.size, 0);
      }
    }

    test('should save radio buttons', () async {
      await checkSavedRadioButton(
        withParentValue: true,
        expectedParent:
            '456 0 obj\n<< /V /Checked /Kids [123 0 R] /T (RadioGroup)>>'
            '\nendobj\n',
      );
    });

    test('should save radio buttons without a field value', () async {
      await checkSavedRadioButton(
        withParentValue: false,
        expectedParent:
            '456 0 obj\n<< /Kids [123 0 R] /T (RadioGroup) /V /Checked>>'
            '\nendobj\n',
      );
    });

    test('should save nothing', () async {
      final buttonWidgetRef = Ref.get(124, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: buttonWidgetRef, data: buttonWidgetDict),
      ]);
      final task = WorkerTask('test save');

      final annotation = await createAnnotation(xref, buttonWidgetRef);
      final annotationStorage = <String, dynamic>{};
      final changes = RefSetCache();

      await annotation.save(
        createEvaluator(xref),
        task,
        annotationStorage,
        changes,
      );
      expect(changes.size, 0);
    });

    test('should handle push buttons', () async {
      buttonWidgetDict.set('Ff', AnnotationFieldFlag.pushButton);

      final actionDict = Dict();
      actionDict.set('S', Name.get('JavaScript'));
      actionDict.set('JS', 'do_something();');
      buttonWidgetDict.set('A', actionDict);

      final data = await createButtonData();
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['pushButton'], true);
      expect((data['actions'] as Map)['Action'], <String>['do_something();']);
    });

    test('should handle push buttons that act as a tooltip only', () async {
      buttonWidgetDict.set('Ff', AnnotationFieldFlag.pushButton);
      buttonWidgetDict.set('TU', 'An alternative text');

      final data = await createButtonData();
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['pushButton'], true);
      expect(data['alternativeText'], 'An alternative text');
    });

    test('should handle URL in A dict in push buttons', () async {
      buttonWidgetDict.set('Ff', AnnotationFieldFlag.pushButton);

      final actionDict = Dict();
      actionDict.set('S', Name.get('JavaScript'));
      actionDict.set(
        'JS',
        "app.launchURL('https://developer.mozilla.org/en-US/', true)",
      );
      buttonWidgetDict.set('A', actionDict);

      final data = await createButtonData();
      expect(data['url'], 'https://developer.mozilla.org/en-US/');
    });

    test('should handle URL in AA dict in push buttons', () async {
      buttonWidgetDict.set('Ff', AnnotationFieldFlag.pushButton);

      // D stands for MouseDown.
      final dDict = Dict();
      dDict.set('S', Name.get('JavaScript'));
      dDict.set(
        'JS',
        "app.launchURL('https://developer.mozilla.org/en-US/', true)",
      );
      final actionDict = Dict();
      actionDict.set('D', dDict);
      buttonWidgetDict.set('AA', actionDict);

      final data = await createButtonData();
      expect(data['url'], 'https://developer.mozilla.org/en-US/');
    });
  });
}

void choiceWidgetTests() {
  group('ChoiceWidgetAnnotation', () {
    late Dict choiceWidgetDict;
    late XRefMockEntry fontRefObj;

    setUp(() {
      choiceWidgetDict = Dict();
      choiceWidgetDict.set('Type', Name.get('Annot'));
      choiceWidgetDict.set('Subtype', Name.get('Widget'));
      choiceWidgetDict.set('FT', Name.get('Ch'));

      final helvDict = Dict();
      helvDict.set('BaseFont', Name.get('Helvetica'));
      helvDict.set('Type', Name.get('Font'));
      helvDict.set('Subtype', Name.get('Type1'));

      final fontRef = Ref.get(314, 0);
      fontRefObj = XRefMockEntry(ref: fontRef, data: helvDict);
      final resourceDict = Dict();
      final fontDict = Dict();
      fontDict.set('Helv', fontRef);
      resourceDict.set('Font', fontDict);

      choiceWidgetDict.set('DA', '/Helv 5 Tf');
      choiceWidgetDict.set('DR', resourceDict);
      choiceWidgetDict.set('Rect', <num>[0, 0, 32, 10]);
    });

    Future<Map<String, dynamic>> createChoiceData(
      int num, [
      List<XRefMockEntry> extraEntries = const <XRefMockEntry>[],
    ]) {
      final choiceWidgetRef = Ref.get(num, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: choiceWidgetRef, data: choiceWidgetDict),
        ...extraEntries,
      ]);
      return createAnnotationData(xref, choiceWidgetRef);
    }

    test('should handle missing option arrays', () async {
      final data = await createChoiceData(122);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['options'], isEmpty);
    });

    test('should handle option arrays with array elements', () async {
      final optionBarRef = Ref.get(20, 0);
      const optionBarStr = 'Bar';
      final optionOneRef = Ref.get(10, 0);
      final optionOneArr = <Object?>['bar_export', optionBarRef];

      final options = <Object?>[
        <Object?>['foo_export', 'Foo'],
        optionOneRef,
      ];
      final expected = <Map<String, dynamic>>[
        {'exportValue': 'foo_export', 'displayValue': 'Foo'},
        {'exportValue': 'bar_export', 'displayValue': 'Bar'},
      ];

      choiceWidgetDict.set('Opt', options);

      final data = await createChoiceData(123, [
        XRefMockEntry(ref: optionBarRef, data: optionBarStr),
        XRefMockEntry(ref: optionOneRef, data: optionOneArr),
      ]);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['options'], expected);
    });

    test('should handle option arrays with string elements', () async {
      final optionBarRef = Ref.get(10, 0);
      const optionBarStr = 'Bar';

      final options = <Object?>['Foo', optionBarRef];
      final expected = <Map<String, dynamic>>[
        {'exportValue': 'Foo', 'displayValue': 'Foo'},
        {'exportValue': 'Bar', 'displayValue': 'Bar'},
      ];

      choiceWidgetDict.set('Opt', options);

      final data = await createChoiceData(981, [
        XRefMockEntry(ref: optionBarRef, data: optionBarStr),
      ]);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['options'], expected);
    });

    test('should handle inherited option arrays (issue 8094)', () async {
      final options = <Object?>[
        <Object?>['Value1', 'Description1'],
        <Object?>['Value2', 'Description2'],
      ];
      final expected = <Map<String, dynamic>>[
        {'exportValue': 'Value1', 'displayValue': 'Description1'},
        {'exportValue': 'Value2', 'displayValue': 'Description2'},
      ];

      final parentDict = Dict();
      parentDict.set('Opt', options);

      choiceWidgetDict.set('Parent', parentDict);

      final data = await createChoiceData(123);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['options'], expected);
    });

    test('should decode form values', () async {
      const encodedString = '\xFE\xFF\x00F\x00o\x00o';
      const decodedString = 'Foo';

      choiceWidgetDict.set('Opt', <Object?>[encodedString]);
      choiceWidgetDict.set('V', encodedString);
      choiceWidgetDict.set('DV', Name.get('foo'));

      final data = await createChoiceData(984);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['fieldValue'], <String>[decodedString]);
      expect(data['defaultFieldValue'], 'foo');
      expect(data['options'], <Map<String, dynamic>>[
        {'exportValue': decodedString, 'displayValue': decodedString},
      ]);
    });

    test('should convert the field value to an array', () async {
      final inputs = <Object?>[
        null,
        'Foo',
        <Object?>['Foo', 'Bar'],
      ];
      final outputs = <List<String>>[
        <String>[],
        <String>['Foo'],
        <String>['Foo', 'Bar'],
      ];

      for (var i = 0, ii = inputs.length; i < ii; i++) {
        choiceWidgetDict.set('V', inputs[i]);

        final data = await createChoiceData(968);
        expect(data['annotationType'], AnnotationType.widget);
        expect(data['fieldValue'], outputs[i]);
      }
    });

    test('should handle unknown flags', () async {
      final data = await createChoiceData(166);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['readOnly'], false);
      expect(data['hidden'], false);
      expect(data['combo'], false);
      expect(data['multiSelect'], false);
    });

    test('should not set invalid flags', () async {
      choiceWidgetDict.set('Ff', 'readonly');

      final data = await createChoiceData(165);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['readOnly'], false);
      expect(data['hidden'], false);
      expect(data['combo'], false);
      expect(data['multiSelect'], false);
    });

    test('should set valid flags', () async {
      choiceWidgetDict.set(
        'Ff',
        AnnotationFieldFlag.readOnly +
            AnnotationFieldFlag.combo +
            AnnotationFieldFlag.multiSelect,
      );

      final data = await createChoiceData(512);
      expect(data['annotationType'], AnnotationType.widget);
      expect(data['readOnly'], true);
      expect(data['hidden'], false);
      expect(data['combo'], true);
      expect(data['multiSelect'], true);
    });

    Future<String?> choiceAppearance(Object? value) async {
      final choiceWidgetRef = Ref.get(271, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: choiceWidgetRef, data: choiceWidgetDict),
        fontRefObj,
      ]);
      final annotation = await createAnnotation(xref, choiceWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: {'value': value},
      };

      return _getAppearance(
        annotation,
        createEvaluator(xref),
        RenderingIntentFlag.print,
        annotationStorage,
      );
    }

    void setMultipleSelections() {
      choiceWidgetDict.set('Ff', AnnotationFieldFlag.multiSelect);
      choiceWidgetDict.set('Opt', <Object?>[
        <Object?>['A', 'a'],
        <Object?>['B', 'b'],
        <Object?>['C', 'c'],
        <Object?>['D', 'd'],
      ]);
      choiceWidgetDict.set('V', <Object?>['A']);
    }

    test('should render choice for printing', () async {
      expect(
        await choiceAppearance('a value'),
        <String>[
          '/Tx BMC q',
          '1 1 32 10 re W n',
          'BT',
          '/Helv 5 Tf',
          '1 0 0 1 0 10 Tm',
          'ET Q EMC',
        ].join('\n'),
      );
    });

    test(
        'should render choice with multiple selections but one is visible '
        'for printing', () async {
      setMultipleSelections();
      expect(
        await choiceAppearance(<String>['A', 'C']),
        <String>[
          '/Tx BMC q',
          '1 1 32 10 re W n',
          '0.600006 0.756866 0.854904 rg',
          '1 3.25 32 6.75 re f',
          'BT',
          '/Helv 5 Tf',
          '1 0 0 1 0 10 Tm',
          '2 -5.88 Td (a) Tj',
          '0 -6.75 Td (b) Tj',
          'ET Q EMC',
        ].join('\n'),
      );
    });

    test('should render choice with multiple selections for printing',
        () async {
      setMultipleSelections();
      expect(
        await choiceAppearance(<String>['B', 'C']),
        <String>[
          '/Tx BMC q',
          '1 1 32 10 re W n',
          '0.600006 0.756866 0.854904 rg',
          '1 3.25 32 6.75 re f',
          '1 -3.5 32 6.75 re f',
          'BT',
          '/Helv 5 Tf',
          '1 0 0 1 0 10 Tm',
          '2 -5.88 Td (b) Tj',
          '0 -6.75 Td (c) Tj',
          'ET Q EMC',
        ].join('\n'),
      );
    });

    Future<(String, String)> saveChoice(Map<String, dynamic> value) async {
      final choiceWidgetRef = Ref.get(123, 0);
      final xref = XRefMock([
        XRefMockEntry(ref: choiceWidgetRef, data: choiceWidgetDict),
        fontRefObj,
      ]);
      final evaluator = createEvaluator(xref);
      final task = WorkerTask('test save');

      final annotation = await createAnnotation(xref, choiceWidgetRef);
      final annotationStorage = <String, dynamic>{
        annotation.data['id']: value,
      };
      final changes = RefSetCache();

      await annotation.save(evaluator, task, annotationStorage, changes);
      final data = await writeChanges(changes, xref);
      expect(data.length, 2);
      final newData = data[0], oldData = data[1];
      expect(oldData.ref, Ref.get(123, 0));
      expect(newData.ref, Ref.get(2, 0));
      return (_replaceDate(oldData.data as String), newData.data as String);
    }

    test('should save rotated choice', () async {
      choiceWidgetDict.set('Opt', <Object?>['A', 'B', 'C']);
      choiceWidgetDict.set('V', 'A');

      final (oldData, newData) = await saveChoice({
        'value': 'C',
        'rotation': 270,
      });
      expect(
        oldData,
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Ch /DA (/Helv 5 Tf) /DR '
        '<< /Font << /Helv 314 0 R>>>> '
        '/Rect [0 0 32 10] /Opt [(A) (B) (C)] /V (C) '
        '/MK << /R 270>> /AP << /N 2 0 R>> /M (date)>>\nendobj\n',
      );
      expect(
        newData,
        <String>[
          '2 0 obj',
          '<< /Subtype /Form /Resources << /Font << /Helv 314 0 R>>>> '
              '/BBox [0 0 10 32] /Matrix [0 -1 1 0 0 10] /Length 170>> stream',
          '/Tx BMC q',
          '1 1 10 32 re W n',
          '0.600006 0.756866 0.854904 rg',
          '1 11.75 10 6.75 re f',
          'BT',
          '/Helv 5 Tf',
          '1 0 0 1 0 32 Tm',
          '2 -5.88 Td (A) Tj',
          '0 -6.75 Td (B) Tj',
          '0 -6.75 Td (C) Tj',
          'ET Q EMC',
          'endstream',
          'endobj\n',
        ].join('\n'),
      );
    });

    test('should save choice', () async {
      choiceWidgetDict.set('Opt', <Object?>['A', 'B', 'C']);
      choiceWidgetDict.set('V', 'A');

      final (oldData, newData) = await saveChoice({'value': 'C'});
      expect(
        oldData,
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Ch /DA (/Helv 5 Tf) /DR '
        '<< /Font << /Helv 314 0 R>>>> '
        '/Rect [0 0 32 10] /Opt [(A) (B) (C)] /V (C) '
        '/AP << /N 2 0 R>> /M (date)>>\nendobj\n',
      );
      expect(
        newData,
        <String>[
          '2 0 obj',
          '<< /Subtype /Form /Resources << /Font << /Helv 314 0 R>>>> '
              '/BBox [0 0 32 10] /Length 133>> stream',
          '/Tx BMC q',
          '1 1 32 10 re W n',
          '0.600006 0.756866 0.854904 rg',
          '1 3.25 32 6.75 re f',
          'BT',
          '/Helv 5 Tf',
          '1 0 0 1 0 10 Tm',
          '2 -5.88 Td (C) Tj',
          'ET Q EMC',
          'endstream',
          'endobj\n',
        ].join('\n'),
      );
    });

    test('should save choice with multiple selections', () async {
      setMultipleSelections();

      final (oldData, newData) = await saveChoice({
        'value': <String>['B', 'C'],
      });
      expect(
        oldData,
        '123 0 obj\n'
        '<< /Type /Annot /Subtype /Widget /FT /Ch /DA (/Helv 5 Tf) /DR '
        '<< /Font << /Helv 314 0 R>>>> /Rect [0 0 32 10] /Ff 2097152 /Opt '
        '[[(A) (a)] [(B) (b)] [(C) (c)] [(D) (d)]] /V [(B) (C)] /AP '
        '<< /N 2 0 R>> /M (date)>>\nendobj\n',
      );
      expect(
        newData,
        <String>[
          '2 0 obj',
          '<< /Subtype /Form /Resources << /Font << /Helv 314 0 R>>>> '
              '/BBox [0 0 32 10] /Length 171>> stream',
          '/Tx BMC q',
          '1 1 32 10 re W n',
          '0.600006 0.756866 0.854904 rg',
          '1 3.25 32 6.75 re f',
          '1 -3.5 32 6.75 re f',
          'BT',
          '/Helv 5 Tf',
          '1 0 0 1 0 10 Tm',
          '2 -5.88 Td (b) Tj',
          '0 -6.75 Td (c) Tj',
          'ET Q EMC',
          'endstream',
          'endobj\n',
        ].join('\n'),
      );
    });
  });
}
