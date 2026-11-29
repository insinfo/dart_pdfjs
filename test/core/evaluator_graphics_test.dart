// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Focused tests for the operator-list features of `PartialEvaluator`:
// shadings, patterns, Type3 fonts, marked content, ExtGState, groups and the
// image caches.

import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/document.dart';
import 'package:dart_pdfjs/src/core/evaluator.dart';
import 'package:dart_pdfjs/src/core/operator_list.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/stream.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

import '../test_utils.dart';

class RecordingHandler {
  final List<List<dynamic>> calls = <List<dynamic>>[];

  void send(String action, dynamic data) {
    calls.add(<dynamic>[action, data]);
  }

  Future<dynamic> sendWithPromise(String action, dynamic data) async {
    calls.add(<dynamic>[action, data]);
    return null;
  }

  List<List<dynamic>> named(String action) =>
      calls.where((call) => call[0] == action).toList();
}

Dict dict(Map<String, dynamic> values) {
  final result = Dict();
  for (final entry in values.entries) {
    result.set(entry.key, entry.value);
  }
  return result;
}

Stream contentStream(String content, Map<String, dynamic> entries) {
  return Stream(Uint8List.fromList(content.codeUnits))..dict = dict(entries);
}

Dict axialShading() => dict(<String, dynamic>{
      'ShadingType': 2,
      'ColorSpace': Name.get('DeviceRGB'),
      'Coords': <dynamic>[0, 0, 100, 0],
      'Function': dict(<String, dynamic>{
        'FunctionType': 2,
        'Domain': <dynamic>[0, 1],
        'C0': <dynamic>[1, 0, 0],
        'C1': <dynamic>[0, 0, 1],
        'N': 1,
      }),
    });

Future<OperatorList> evaluate(
  String source, {
  Dict? resources,
  dynamic handler,
  dynamic xref,
  Map<String, dynamic>? options,
  OperatorList? operatorList,
}) async {
  final result = operatorList ?? OperatorList(RenderingIntentFlag.opList);
  final evaluator = PartialEvaluator(
    xref: xref ?? XRefMock(),
    handler: handler,
    pageIndex: 0,
    idFactory: PageLocalIdFactory(0, null, PDFGlobalIdFactory('d0')),
    options: options,
  );
  await evaluator.getOperatorList(
    stream: StringStream(source),
    resources: resources,
    operatorList: result,
  );
  return result;
}

void main() {
  group('shadings (sh)', () {
    test('inlines the shading IR without a handler', () async {
      final resources = dict(<String, dynamic>{
        'Shading': dict(<String, dynamic>{'Sh1': axialShading()}),
      });
      final result = await evaluate('/Sh1 sh', resources: resources);
      expect(result.fnArray, <int>[OPS.shadingFill]);
      final ir = (result.argsArray.single as List).single as List;
      expect(ir[0], 'RadialAxial');
      expect(ir[1], 'axial');
    });

    test('sends a pattern object once through the handler', () async {
      final handler = RecordingHandler();
      final resources = dict(<String, dynamic>{
        'Shading': dict(<String, dynamic>{'Sh1': axialShading()}),
      });
      final result = await evaluate('/Sh1 sh /Sh1 sh',
          resources: resources, handler: handler);
      expect(result.fnArray, <int>[OPS.shadingFill, OPS.shadingFill]);
      expect(result.argsArray[0], <dynamic>['pattern_p0_1']);
      expect(result.argsArray[1], <dynamic>['pattern_p0_1']);
      final sent = handler.named('obj');
      expect(sent, hasLength(1));
      final data = sent.single[1] as List;
      expect(data.sublist(0, 3), <dynamic>['pattern_p0_1', 0, 'Pattern']);
      expect((data[3] as List)[0], 'RadialAxial');
    });

    test('reports a missing shading resource', () async {
      expect(() => evaluate('/Sh1 sh'), throwsA(isA<FormatError>()));
      final result = await evaluate(
        '/Sh1 sh',
        options: <String, dynamic>{'ignoreErrors': true},
      );
      expect(result.fnArray, isEmpty);
    });
  });

  group('pattern colors (scn/SCN)', () {
    test('emits a shading pattern with its matrix', () async {
      final handler = RecordingHandler();
      final pattern = dict(<String, dynamic>{
        'PatternType': 2,
        'Shading': axialShading(),
        'Matrix': <dynamic>[2, 0, 0, 2, 10, 20],
      });
      final resources = dict(<String, dynamic>{
        'Pattern': dict(<String, dynamic>{'P1': pattern}),
      });
      final result = await evaluate(
        '/Pattern cs /P1 scn /Pattern CS /P1 SCN',
        resources: resources,
        handler: handler,
      );
      expect(result.fnArray, <int>[OPS.setFillColorN, OPS.setStrokeColorN]);
      expect(result.argsArray[0], <dynamic>[
        'Shading',
        'pattern_p0_1',
        <dynamic>[2, 0, 0, 2, 10, 20],
      ]);
      // The same shading object is cached for the whole content stream.
      expect(result.argsArray[1][1], 'pattern_p0_1');
    });

    test('emits a colored tiling pattern IR', () async {
      final tile = contentStream('0 0 5 5 re f', <String, dynamic>{
        'PatternType': 1,
        'PaintType': 1,
        'TilingType': 1,
        'BBox': <dynamic>[0, 0, 10, 10],
        'XStep': 10,
        'YStep': 10,
      });
      final resources = dict(<String, dynamic>{
        'Pattern': dict(<String, dynamic>{'P1': tile}),
      });
      final result =
          await evaluate('/Pattern cs /P1 scn', resources: resources);
      expect(result.fnArray, <int>[OPS.setFillColorN]);
      final ir = result.argsArray.single as List;
      expect(ir[0], 'TilingPattern');
      expect(ir[1], isNull);
      final opList = ir[2] as Map<String, dynamic>;
      expect(opList['fnArray'], <int>[OPS.constructPath]);
      expect(ir.sublist(3), <dynamic>[
        <num>[1, 0, 0, 1, 0, 0],
        <double>[0, 0, 10, 10],
        10,
        10,
        1,
        1,
        false,
      ]);
    });

    test('colors an uncolored tiling pattern and caches it by ref', () async {
      final tileRef = Ref(10, 0);
      final tile = contentStream('0 0 5 5 re f', <String, dynamic>{
        'PatternType': 1,
        'PaintType': 2,
        'TilingType': 1,
        'BBox': <dynamic>[0, 0, 10, 10],
        'XStep': 10,
        'YStep': 10,
      });
      tile.dict!.objId = tileRef;
      final xref = XRefMock(<dynamic>[
        XRefMockEntry(ref: tileRef, data: tile),
      ]);
      final resources = dict(<String, dynamic>{
        'ColorSpace': dict(<String, dynamic>{
          'Cs1': <dynamic>[Name.get('Pattern'), Name.get('DeviceRGB')],
        }),
        'Pattern': dict(<String, dynamic>{'P1': tileRef}),
      });
      final result = await evaluate(
        '/Cs1 cs 1 0 0 /P1 scn 0 0 1 /P1 scn',
        resources: resources,
        xref: xref,
      );
      expect(result.fnArray, <int>[OPS.setFillColorN, OPS.setFillColorN]);
      expect(result.argsArray[0][1], '#ff0000');
      expect(result.argsArray[1][1], '#0000ff');
      // The second operator reuses the cached operator list.
      expect(
        identical(result.argsArray[0][2], result.argsArray[1][2]),
        isTrue,
      );
    });

    test('uses a transparent color without a pattern color space', () async {
      final result = await evaluate('/P1 scn 0.5 SCN');
      expect(
        result.fnArray,
        <int>[OPS.setFillTransparent, OPS.setStrokeRGBColor],
      );
    });

    test('rejects an unknown pattern', () async {
      expect(
        () => evaluate('/Pattern cs /Nope scn'),
        throwsA(isA<FormatError>()),
      );
    });
  });

  group('marked content', () {
    test('resolves optional content groups', () async {
      final ocg = dict(<String, dynamic>{'Type': Name.get('OCG')})
        ..objId = Ref(5, 0);
      final resources = dict(<String, dynamic>{
        'Properties': dict(<String, dynamic>{'oc1': ocg}),
      });
      final result = await evaluate(
        '/OC /oc1 BDC 0 0 m S EMC',
        resources: resources,
      );
      expect(result.fnArray, <int>[
        OPS.beginMarkedContentProps,
        OPS.constructPath,
        OPS.endMarkedContent,
      ]);
      expect(result.argsArray[0], <dynamic>[
        'OC',
        <String, dynamic>{'type': 'OCG', 'id': '5R'},
      ]);
    });

    test('parses optional content membership dictionaries', () async {
      final membership = dict(<String, dynamic>{
        'Type': Name.get('OCMD'),
        'OCGs': <dynamic>[Ref(1, 0), Ref(2, 0)],
        'P': Name.get('AllOn'),
      });
      final expression = dict(<String, dynamic>{
        'Type': Name.get('OCMD'),
        'VE': <dynamic>[
          Name.get('And'),
          Ref(1, 0),
          <dynamic>[Name.get('Not'), Ref(2, 0)],
        ],
      });
      final resources = dict(<String, dynamic>{
        'Properties': dict(<String, dynamic>{'m': membership, 'e': expression}),
      });
      final result = await evaluate(
        '/OC /m BDC EMC /OC /e BDC EMC',
        resources: resources,
      );
      expect(result.argsArray[0], <dynamic>[
        'OC',
        <String, dynamic>{
          'type': 'OCMD',
          'ids': <String>['1R', '2R'],
          'policy': 'AllOn',
          'expression': null,
        },
      ]);
      expect(result.argsArray[2], <dynamic>[
        'OC',
        <String, dynamic>{
          'type': 'OCMD',
          'expression': <dynamic>[
            'And',
            '1R',
            <dynamic>['Not', '2R'],
          ],
        },
      ]);
    });

    test('keeps the tag and MCID of other marked content', () async {
      final result = await evaluate(
        '/Span <</MCID 3>> BDC EMC /Artifact BMC EMC /X 7 BDC EMC',
      );
      expect(result.fnArray, <int>[
        OPS.beginMarkedContentProps,
        OPS.endMarkedContent,
        OPS.beginMarkedContent,
        OPS.endMarkedContent,
        OPS.beginMarkedContentProps,
        OPS.endMarkedContent,
      ]);
      expect(result.argsArray[0], <dynamic>['Span', 3]);
      expect((result.argsArray[2].single as Name).name, 'Artifact');
      expect(result.argsArray[4], <dynamic>['X', null]);
    });
  });

  group('ExtGState', () {
    test('caches simple graphics states by name', () async {
      final resources = dict(<String, dynamic>{
        'ExtGState': dict(<String, dynamic>{
          'GS1':
              dict(<String, dynamic>{'CA': 0.5, 'Type': Name.get('ExtGState')}),
        }),
      });
      final result = await evaluate('/GS1 gs /GS1 gs', resources: resources);
      expect(result.fnArray, <int>[OPS.setGState, OPS.setGState]);
      expect(result.argsArray[0], <dynamic>[
        <dynamic>[
          <dynamic>['CA', 0.5],
        ],
      ]);
      expect(identical(result.argsArray[0][0], result.argsArray[1][0]), isTrue);
    });

    test('builds transfer maps', () async {
      final tr = dict(<String, dynamic>{
        'FunctionType': 2,
        'Domain': <dynamic>[0, 1],
        'C0': <dynamic>[1],
        'C1': <dynamic>[0],
        'N': 1,
      });
      final resources = dict(<String, dynamic>{
        'ExtGState': dict(<String, dynamic>{
          'GS1': dict(<String, dynamic>{'TR': tr}),
          'GS2': dict(<String, dynamic>{'TR': Name.get('Identity')}),
        }),
      });
      final result = await evaluate('/GS1 gs /GS2 gs', resources: resources);
      final entry = (result.argsArray[0][0] as List).single as List;
      expect(entry[0], 'TR');
      final maps = entry[1] as List<Uint8List?>;
      expect(maps, hasLength(1));
      expect(maps.single![0], 255);
      expect(maps.single![255], 0);
      // An /Identity transfer function is a no-op.
      expect(result.argsArray[1][0], <dynamic>[
        <dynamic>['TR', null],
      ]);
    });

    test('evaluates a soft mask group before the graphics state', () async {
      final group = dict(<String, dynamic>{
        'S': Name.get('Transparency'),
        'CS': Name.get('DeviceGray'),
      });
      final maskForm = contentStream('0 0 10 10 re f', <String, dynamic>{
        'Subtype': Name.get('Form'),
        'BBox': <dynamic>[0, 0, 10, 10],
        'Group': group,
      });
      final smask = dict(<String, dynamic>{
        'S': Name.get('Luminosity'),
        'G': maskForm,
        'BC': <dynamic>[1],
      });
      final resources = dict(<String, dynamic>{
        'ExtGState': dict(<String, dynamic>{
          'GS1': dict(<String, dynamic>{
            'SMask': smask,
            'BM': Name.get('Multiply'),
          }),
        }),
      });
      final result = await evaluate('/GS1 gs', resources: resources);
      expect(result.fnArray, <int>[
        OPS.beginGroup,
        OPS.paintFormXObjectBegin,
        OPS.constructPath,
        OPS.paintFormXObjectEnd,
        OPS.endGroup,
        OPS.setGState,
      ]);
      final groupOptions = result.argsArray[0].single as Map<String, dynamic>;
      final smaskOptions = groupOptions['smask'] as Map<String, dynamic>;
      expect(smaskOptions['subtype'], 'Luminosity');
      expect(smaskOptions['backdrop'], '#ffffff');
      expect(groupOptions['needsIsolation'], isTrue);
      expect(groupOptions['bbox'], <double>[0, 0, 10, 10]);
      // The group bbox is not passed to paintFormXObjectBegin.
      expect(result.argsArray[1], <dynamic>[null, null]);
      expect(result.argsArray[5], <dynamic>[
        <dynamic>[
          <dynamic>['SMask', true],
          <dynamic>['BM', 'multiply'],
        ],
      ]);
    });

    test('loads the font of a graphics state', () async {
      final fontRef = Ref(3, 0);
      final font = dict(<String, dynamic>{
        'Type': Name.get('Font'),
        'Subtype': Name.get('Type1'),
        'BaseFont': Name.get('Helvetica'),
      });
      final xref = XRefMock(<dynamic>[XRefMockEntry(ref: fontRef, data: font)]);
      final resources = dict(<String, dynamic>{
        'ExtGState': dict(<String, dynamic>{
          'GS1': dict(<String, dynamic>{
            'Font': <dynamic>[fontRef, 9],
            'LW': 3,
          }),
        }),
      });
      final result =
          await evaluate('/GS1 gs', resources: resources, xref: xref);
      expect(result.fnArray, <int>[OPS.dependency, OPS.setGState]);
      final loadedName = result.argsArray[0].single as String;
      expect(loadedName, 'g_d0_f1');
      expect(result.argsArray[1].single, <dynamic>[
        <dynamic>['LW', 3],
        <dynamic>[
          'Font',
          <dynamic>[loadedName, 9],
        ],
      ]);
    });
  });

  group('Form XObjects', () {
    test('wraps a transparency group', () async {
      final form = contentStream('0 0 1 1 re f', <String, dynamic>{
        'Subtype': Name.get('Form'),
        'BBox': <dynamic>[0, 0, 50, 50],
        'Matrix': <dynamic>[1, 0, 0, 1, 2, 3],
        'Group': dict(<String, dynamic>{
          'S': Name.get('Transparency'),
          'I': true,
          'K': false,
        }),
      });
      final resources = dict(<String, dynamic>{
        'XObject': dict(<String, dynamic>{'Fm': form}),
      });
      final result = await evaluate('/Fm Do', resources: resources);
      expect(result.fnArray, <int>[
        OPS.beginGroup,
        OPS.paintFormXObjectBegin,
        OPS.constructPath,
        OPS.paintFormXObjectEnd,
        OPS.endGroup,
      ]);
      final options = result.argsArray[0].single as Map<String, dynamic>;
      expect(options['isolated'], isTrue);
      expect(options['knockout'], isFalse);
      expect(options['needsIsolation'], isFalse);
      expect(options['smask'], isNull);
      expect(options['matrix'], <dynamic>[1, 0, 0, 1, 2, 3]);
      expect(identical(result.argsArray[0].single, result.argsArray[4].single),
          isTrue);
    });

    test('wraps optional content and skips circular references', () async {
      final ocg = dict(<String, dynamic>{'Type': Name.get('OCG')})
        ..objId = Ref(9, 0);
      final formRef = Ref(4, 0);
      final form = contentStream('/Fm Do', <String, dynamic>{
        'Subtype': Name.get('Form'),
        'BBox': <dynamic>[0, 0, 1, 1],
        'OC': ocg,
      });
      form.dict!.objId = formRef;
      final xref = XRefMock(<dynamic>[XRefMockEntry(ref: formRef, data: form)]);
      final resources = dict(<String, dynamic>{
        'XObject': dict(<String, dynamic>{'Fm': formRef}),
      });
      form.dict!.set('Resources', resources);
      final result = await evaluate(
        '/Fm Do',
        resources: resources,
        xref: xref,
        options: <String, dynamic>{'ignoreErrors': true},
      );
      expect(result.fnArray.first, OPS.beginMarkedContentProps);
      expect(result.argsArray.first, <dynamic>[
        'OC',
        <String, dynamic>{'type': 'OCG', 'id': '9R'},
      ]);
      expect(result.fnArray.last, OPS.endMarkedContent);
      // The nested self-reference is rejected (and ignored), as upstream
      // after its paintFormXObjectBegin: only one level is completed.
      expect(
        result.fnArray.where((fn) => fn == OPS.paintFormXObjectEnd),
        hasLength(1),
      );
    });
  });

  group('images', () {
    Stream rgbImage() => Stream(Uint8List.fromList(<int>[1, 2, 3]))
      ..dict = dict(<String, dynamic>{
        'Subtype': Name.get('Image'),
        'Width': 1,
        'Height': 1,
        'BitsPerComponent': 8,
        'ColorSpace': Name.get('DeviceRGB'),
      });

    test('reuses the local image cache', () async {
      final handler = RecordingHandler();
      final resources = dict(<String, dynamic>{
        'XObject': dict(<String, dynamic>{'Im1': rgbImage()}),
      });
      final result = await evaluate(
        '/Im1 Do /Im1 Do',
        resources: resources,
        handler: handler,
      );
      expect(result.fnArray, <int>[
        OPS.dependency,
        OPS.paintImageXObject,
        OPS.paintImageXObject,
      ]);
      expect(result.argsArray[1], <dynamic>['img_p0_1', 1, 1]);
      expect(result.argsArray[2], <dynamic>['img_p0_1', 1, 1]);
      // The image is decoded asynchronously, then sent once.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final sent = handler.named('obj');
      expect(sent, hasLength(1));
      final data = sent.single[1] as List;
      expect(data.sublist(0, 3), <dynamic>['img_p0_1', 0, 'Image']);
      expect((data[3] as Map)['width'], 1);
    });

    test('uses paintSolidColorImageMask for a single opaque pixel', () async {
      final mask = Stream(Uint8List.fromList(<int>[0]))
        ..dict = dict(<String, dynamic>{
          'Subtype': Name.get('Image'),
          'Width': 1,
          'Height': 1,
          'ImageMask': true,
        });
      final resources = dict(<String, dynamic>{
        'XObject': dict(<String, dynamic>{'M': mask}),
      });
      final result = await evaluate('/M Do', resources: resources);
      expect(result.fnArray, <int>[OPS.paintSolidColorImageMask]);
    });

    test('emits image masks with their dimensions', () async {
      final mask = Stream(Uint8List.fromList(<int>[0xf0, 0x0f]))
        ..dict = dict(<String, dynamic>{
          'Subtype': Name.get('Image'),
          'Width': 8,
          'Height': 2,
          'ImageMask': true,
        });
      final resources = dict(<String, dynamic>{
        'XObject': dict(<String, dynamic>{'M': mask}),
      });
      final handler = RecordingHandler();
      final result = await evaluate(
        '/M Do /M Do',
        resources: resources,
        handler: handler,
      );
      expect(result.fnArray, <int>[
        OPS.dependency,
        OPS.paintImageMaskXObject,
        OPS.paintImageMaskXObject,
      ]);
      final args = result.argsArray[1].single as Map<String, dynamic>;
      expect(args['data'], 'mask_p0_1');
      expect(args['width'], 8);
      expect(args['height'], 2);
      // `addCachedImageOps` counts the repeated uses.
      expect(args['count'], 2);
      expect(handler.named('obj'), hasLength(1));
    });

    test('wraps an image with optional content', () async {
      final ocg = dict(<String, dynamic>{'Type': Name.get('OCG')})
        ..objId = Ref(2, 0);
      final image = rgbImage();
      image.dict!.set('OC', ocg);
      final resources = dict(<String, dynamic>{
        'XObject': dict(<String, dynamic>{'Im1': image}),
      });
      final result = await evaluate('/Im1 Do', resources: resources);
      expect(result.fnArray, <int>[
        OPS.beginMarkedContentProps,
        OPS.paintImageXObject,
        OPS.endMarkedContent,
      ]);
    });

    test('decodes small inline images every time (upstream)', () async {
      final result = await evaluate(
        'BI /W 1 /H 1 /BPC 8 /CS /G ID a EI BI /W 1 /H 1 /BPC 8 /CS /G ID a EI',
      );
      expect(result.fnArray, <int>[
        OPS.paintInlineImageXObject,
        OPS.paintInlineImageXObject,
      ]);
    });

    test('reuses identical larger inline images', () async {
      final image = 'BI /W 150 /H 50 /BPC 1 /CS /G ID ${'a' * 950} EI ';
      final result = await evaluate('$image$image');
      expect(result.fnArray, <int>[
        OPS.paintImageXObject,
        OPS.paintImageXObject,
      ]);
      expect(result.argsArray[0].sublist(1), <dynamic>[150, 50]);
      expect(identical(result.argsArray[0], result.argsArray[1]), isTrue);
    });

    test('skips images without valid dimensions', () async {
      final image = Stream(Uint8List(0))
        ..dict = dict(<String, dynamic>{'Subtype': Name.get('Image')});
      final resources = dict(<String, dynamic>{
        'XObject': dict(<String, dynamic>{'Im1': image}),
      });
      final result = await evaluate('/Im1 Do', resources: resources);
      expect(result.fnArray, isEmpty);
    });
  });

  group('Type3 fonts', () {
    Dict type3Font(String glyph) => dict(<String, dynamic>{
          'Type': Name.get('Font'),
          'Subtype': Name.get('Type3'),
          'FontBBox': <dynamic>[0, 0, 1000, 1000],
          'FontMatrix': <dynamic>[0.001, 0, 0, 0.001, 0, 0],
          'FirstChar': 97,
          'LastChar': 97,
          'Widths': <dynamic>[1000],
          'Encoding': dict(<String, dynamic>{
            'Type': Name.get('Encoding'),
            'Differences': <dynamic>[97, Name.get('a')],
          }),
          'CharProcs': dict(<String, dynamic>{
            'a': contentStream(glyph, <String, dynamic>{}),
          }),
        });

    test('compiles the glyph procedures and strips d1 colors', () async {
      final handler = RecordingHandler();
      final resources = dict(<String, dynamic>{
        'Font': dict(<String, dynamic>{
          'T3': type3Font('1000 0 0 0 750 750 d1 1 0 0 rg 0 0 750 750 re f'),
        }),
      });
      final result = await evaluate(
        'BT /T3 12 Tf (a) Tj ET',
        resources: resources,
        handler: handler,
      );
      expect(result.fnArray, contains(OPS.showText));
      final fonts = handler.named('commonobj');
      expect(fonts, hasLength(1));
      final data = (fonts.single[1] as List)[2] as Map;
      final charProcs = data['charProcOperatorList'] as Map;
      final glyph = charProcs['a'] as Map<String, dynamic>;
      expect(glyph['fnArray'], <int>[
        OPS.setCharWidthAndBounds,
        OPS.constructPath,
      ]);
    });

    test('drops a d1 operator with empty bounds', () async {
      final handler = RecordingHandler();
      final resources = dict(<String, dynamic>{
        'Font': dict(<String, dynamic>{
          'T3': type3Font('1000 0 0 0 0 0 d1 0 0 750 750 re f'),
        }),
      });
      await evaluate(
        'BT /T3 12 Tf (a) Tj ET',
        resources: resources,
        handler: handler,
      );
      final data = (handler.named('commonobj').single[1] as List)[2] as Map;
      final glyph = (data['charProcOperatorList'] as Map)['a'] as Map;
      expect(glyph['fnArray'], <int>[OPS.constructPath]);
    });

    test('keeps the d0 glyph operators', () async {
      final handler = RecordingHandler();
      final resources = dict(<String, dynamic>{
        'Font': dict(<String, dynamic>{
          'T3': type3Font('1000 0 d0 0 1 0 rg 0 0 750 750 re f'),
        }),
      });
      await evaluate(
        'BT /T3 12 Tf (a) Tj ET',
        resources: resources,
        handler: handler,
      );
      final data = (handler.named('commonobj').single[1] as List)[2] as Map;
      final glyph = (data['charProcOperatorList'] as Map)['a'] as Map;
      expect(glyph['fnArray'], <int>[
        OPS.setCharWidth,
        OPS.setFillRGBColor,
        OPS.constructPath,
      ]);
    });
  });
}
