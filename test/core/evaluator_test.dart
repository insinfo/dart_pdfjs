// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/evaluator.dart';
import 'package:dart_pdfjs/src/core/operator_list.dart';
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/core/stream.dart';
import 'package:dart_pdfjs/src/core/xref.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';

class _Task {
  int checks = 0;
  bool terminated = false;
  final String name = 'test';

  void ensureNotTerminated() {
    checks++;
    if (terminated) throw StateError('terminated');
  }
}

PartialEvaluator evaluator({Map<String, dynamic>? options}) {
  final stream = StringStream('');
  return PartialEvaluator(
    xref: XRef(stream, null),
    pageIndex: 2,
    options: options,
  );
}

Future<OperatorList> evaluate(
  String source, {
  Dict? resources,
  _Task? task,
  Map<String, dynamic>? options,
}) async {
  final result = OperatorList(RenderingIntentFlag.opList);
  await evaluator(options: options).getOperatorList(
    stream: StringStream(source),
    task: task,
    operatorList: result,
    resources: resources,
  );
  return result;
}

Dict dictionary(Map<String, dynamic> values) {
  final result = Dict();
  for (final entry in values.entries) {
    result.set(entry.key, entry.value);
  }
  return result;
}

/// A standard (non-embedded) Type1 font with explicit, uniform widths.
Dict helvetica({num width = 500, String baseFont = 'Helvetica'}) {
  return dictionary(<String, dynamic>{
    'Type': Name.get('Font'),
    'Subtype': Name.get('Type1'),
    'BaseFont': Name.get(baseFont),
    'FirstChar': 32,
    'LastChar': 126,
    'Widths': List<num>.filled(95, width),
  });
}

Dict fontResources([Dict? font]) => dictionary(<String, dynamic>{
      'Font': dictionary(<String, dynamic>{'F1': font ?? helvetica()}),
    });

void main() {
  group('normalizeBlendMode', () {
    test('maps normal and compatible to source-over', () {
      expect(normalizeBlendMode(Name.get('Normal')), 'source-over');
      expect(normalizeBlendMode(Name.get('Compatible')), 'source-over');
    });

    test('maps every PDF separable blend mode', () {
      expect(normalizeBlendMode(Name.get('Multiply')), 'multiply');
      expect(normalizeBlendMode(Name.get('Screen')), 'screen');
      expect(normalizeBlendMode(Name.get('Overlay')), 'overlay');
      expect(normalizeBlendMode(Name.get('Darken')), 'darken');
      expect(normalizeBlendMode(Name.get('Lighten')), 'lighten');
      expect(normalizeBlendMode(Name.get('ColorDodge')), 'color-dodge');
      expect(normalizeBlendMode(Name.get('ColorBurn')), 'color-burn');
      expect(normalizeBlendMode(Name.get('HardLight')), 'hard-light');
      expect(normalizeBlendMode(Name.get('SoftLight')), 'soft-light');
      expect(normalizeBlendMode(Name.get('Difference')), 'difference');
      expect(normalizeBlendMode(Name.get('Exclusion')), 'exclusion');
    });

    test('maps every PDF non-separable blend mode', () {
      expect(normalizeBlendMode(Name.get('Hue')), 'hue');
      expect(normalizeBlendMode(Name.get('Saturation')), 'saturation');
      expect(normalizeBlendMode(Name.get('Color')), 'color');
      expect(normalizeBlendMode(Name.get('Luminosity')), 'luminosity');
    });

    test('selects the first supported entry from an array', () {
      expect(
        normalizeBlendMode(<dynamic>[
          Name.get('Unsupported'),
          Name.get('Multiply'),
          Name.get('Screen'),
        ]),
        'multiply',
      );
    });

    test('uses source-over for malformed and unknown values', () {
      expect(normalizeBlendMode(null), 'source-over');
      expect(normalizeBlendMode(42), 'source-over');
      expect(normalizeBlendMode(Name.get('SomethingElse')), 'source-over');
      expect(normalizeBlendMode(<dynamic>[]), 'source-over');
    });
  });

  group('PartialEvaluator.getOperatorList', () {
    test('emits graphics state operators and a constructed path', () async {
      final result = await evaluate(
        'q 2 w 1 J 2 j 10 M [3 4] 1 d '
        '1 0 0 1 20 30 cm 10 20 m 30 40 l 50 60 70 80 90 100 c '
        '5 6 7 8 re S Q',
      );
      expect(
        result.fnArray,
        <int>[
          OPS.save,
          OPS.setLineWidth,
          OPS.setLineCap,
          OPS.setLineJoin,
          OPS.setMiterLimit,
          OPS.setDash,
          OPS.transform,
          OPS.constructPath,
          OPS.restore,
        ],
      );
      expect(result.argsArray[1], <dynamic>[2]);
      expect(result.argsArray[5], <dynamic>[
        <dynamic>[3, 4],
        1,
      ]);
      expect(result.argsArray[6], <dynamic>[1, 0, 0, 1, 20, 30]);

      final path = result.argsArray[7] as List<dynamic>;
      expect(path[0], OPS.stroke);
      final buffer = (path[1] as List<dynamic>).single as Float32List;
      expect(buffer.sublist(0, 6), <double>[
        DrawOPS.moveTo.toDouble(),
        10,
        20,
        DrawOPS.lineTo.toDouble(),
        30,
        40,
      ]);
      expect(buffer.last, DrawOPS.closePath.toDouble());
      final minMax = path[2] as Float32List;
      expect(minMax, <double>[5, 6, 90, 100]);
    });

    test('emits a path-painting constructPath for every variant', () async {
      final result = await evaluate('S s f F f* B B* b b* n W W*');
      expect(
        result.fnArray,
        <int>[
          ...List<int>.filled(10, OPS.constructPath),
          OPS.clip,
          OPS.eoClip,
        ],
      );
      expect(
        result.argsArray.take(10).map((args) => (args as List)[0]),
        <int>[
          OPS.stroke,
          OPS.closeStroke,
          OPS.fill,
          OPS.fill,
          OPS.eoFill,
          OPS.fillStroke,
          OPS.eoFillStroke,
          OPS.closeFillStroke,
          OPS.closeEOFillStroke,
          OPS.endPath,
        ],
      );
      // `s`, `b` and `b*` close the (empty) path before painting it.
      expect(result.argsArray[1], <dynamic>[
        OPS.closeStroke,
        <dynamic>[
          Float32List.fromList(<double>[4])
        ],
        Float32List.fromList(f32BboxInit),
      ]);
      expect(result.argsArray[0], <dynamic>[
        OPS.stroke,
        <dynamic>[null],
        null,
      ]);
    });

    test('emits text positioning and state operators', () async {
      final result = await evaluate(
        'BT 1 Tc 2 Tw 90 Tz 14 TL 2 Tr 3 Ts '
        '10 20 Td 2 3 TD 1 0 0 1 40 50 Tm T* ET',
      );
      expect(
        result.fnArray,
        <int>[
          OPS.beginText,
          OPS.setCharSpacing,
          OPS.setWordSpacing,
          OPS.setHScale,
          OPS.setLeading,
          OPS.setTextRenderingMode,
          OPS.setTextRise,
          OPS.moveText,
          OPS.setLeadingMoveText,
          OPS.setTextMatrix,
          OPS.nextLine,
          OPS.endText,
        ],
      );
      final textMatrix = result.argsArray[9].single;
      expect(textMatrix, isA<Float32List>());
      expect(textMatrix, <double>[1, 0, 0, 1, 40, 50]);
    });

    test('rejects text operators without a font (upstream)', () async {
      expect(
        () => evaluate('BT (hello) Tj ET'),
        throwsA(isA<FormatError>()),
      );
      final result = await evaluate(
        'BT (hello) Tj [(A) -120 (V)] TJ (line) \' 2 3 (spaced) " ET',
        options: <String, dynamic>{'ignoreErrors': true},
      );
      expect(result.fnArray, <int>[OPS.beginText, OPS.endText]);
    });

    test('registers a font dependency and replaces its resource name',
        () async {
      final result = await evaluate('BT /F1 12 Tf (Hello) Tj ET',
          resources: fontResources());
      expect(result.fnArray.first, OPS.beginText);
      expect(result.fnArray, contains(OPS.dependency));
      final setFont = result.fnArray.indexOf(OPS.setFont);
      expect(result.argsArray[setFont][0], startsWith('g_p2_f'));
      expect(result.argsArray[setFont][1], 12);
      expect(result.dependencies, hasLength(1));
    });

    test('reuses a dependency for repeated selection of the same font',
        () async {
      final result = await evaluate(
        'BT /F1 10 Tf (a) Tj /F1 20 Tf (b) Tj ET',
        resources: fontResources(),
      );
      final fontOps = <int>[];
      for (var i = 0; i < result.fnArray.length; i++) {
        if (result.fnArray[i] == OPS.setFont) fontOps.add(i);
      }
      expect(fontOps, hasLength(2));
      expect(result.argsArray[fontOps[0]][0], result.argsArray[fontOps[1]][0]);
      expect(
        result.fnArray.where((fn) => fn == OPS.dependency),
        hasLength(1),
      );
    });

    test('translates ExtGState values into renderer entries', () async {
      final gs = dictionary(<String, dynamic>{
        'LW': 2,
        'LC': 1,
        'LJ': 2,
        'ML': 5,
        'D': <dynamic>[
          <dynamic>[3, 2],
          1,
        ],
        'RI': Name.get('RelativeColorimetric'),
        'FL': 0.5,
        'CA': 0.75,
        'ca': 0.25,
        'BM': Name.get('Multiply'),
        'SMask': Name.get('None'),
      });
      final resources = dictionary(<String, dynamic>{
        'ExtGState': dictionary(<String, dynamic>{'GS1': gs}),
      });
      final result = await evaluate('/GS1 gs', resources: resources);
      expect(result.fnArray, <int>[OPS.setGState]);
      final entries = result.argsArray.single.single as List<dynamic>;
      expect(entries.any((e) => e[0] == 'LW' && e[1] == 2), isTrue);
      expect(
        entries.any((e) => e[0] == 'BM' && e[1] == 'multiply'),
        isTrue,
      );
      expect(entries.any((e) => e[0] == 'SMask' && e[1] == false), isTrue);
      expect(entries.any((e) => e[0] == 'ca' && e[1] == 0.25), isTrue);
    });

    test('rejects unresolved graphics states unless ignoring errors', () async {
      expect(() => evaluate('/Missing gs'), throwsA(isA<FormatError>()));
      final result = await evaluate(
        '/Missing gs',
        options: <String, dynamic>{'ignoreErrors': true},
      );
      expect(result.fnArray, isEmpty);
    });

    test('expands a Form XObject between begin and end operations', () async {
      final formDict = dictionary(<String, dynamic>{
        'Subtype': Name.get('Form'),
        'BBox': <dynamic>[0, 0, 100, 200],
        'Matrix': <dynamic>[1, 0, 0, 1, 5, 6],
      });
      final form = StringStream('1 2 m 3 4 l S')..dict = formDict;
      final resources = dictionary(<String, dynamic>{
        'XObject': dictionary(<String, dynamic>{'Fm1': form}),
      });
      final result = await evaluate('/Fm1 Do', resources: resources);
      expect(
        result.fnArray,
        <int>[
          OPS.paintFormXObjectBegin,
          OPS.constructPath,
          OPS.paintFormXObjectEnd,
        ],
      );
      final begin = result.argsArray.first;
      expect(begin[0], isA<Float32List>());
      expect(begin[0], orderedEquals(<double>[1, 0, 0, 1, 5, 6]));
      expect(begin[1], orderedEquals(<double>[0, 0, 100, 200]));
    });

    test('uses parent resources inside a Form without Resources', () async {
      final form = StringStream('BT /F1 9 Tf (form text) Tj ET')
        ..dict = dictionary(<String, dynamic>{
          'Subtype': Name.get('Form'),
          'BBox': <dynamic>[0, 0, 20, 20],
        });
      final resources = dictionary(<String, dynamic>{
        'Font': dictionary(<String, dynamic>{
          'F1': helvetica(baseFont: 'Courier'),
        }),
        'XObject': dictionary(<String, dynamic>{'Fm': form}),
      });
      final result = await evaluate('/Fm Do', resources: resources);
      expect(result.fnArray, contains(OPS.setFont));
      expect(result.fnArray, contains(OPS.showText));
      final setFont = result.fnArray.indexOf(OPS.setFont);
      expect(result.argsArray[setFont][0], isNot('g_font_error'));
    });

    test('uses local Form resources in preference to parent resources',
        () async {
      final localResources = dictionary(<String, dynamic>{
        'Font': dictionary(<String, dynamic>{
          'F1': helvetica(baseFont: 'Times-Roman'),
        }),
      });
      final form = StringStream('BT /F1 8 Tf (local) Tj ET')
        ..dict = dictionary(<String, dynamic>{
          'Subtype': Name.get('Form'),
          'Resources': localResources,
          'BBox': <dynamic>[0, 0, 20, 20],
        });
      final resources = dictionary(<String, dynamic>{
        'XObject': dictionary(<String, dynamic>{'Fm': form}),
      });
      final result = await evaluate('/Fm Do', resources: resources);
      expect(result.fnArray, contains(OPS.setFont));
      final setFont = result.fnArray.indexOf(OPS.setFont);
      expect(result.argsArray[setFont][0], isNot('g_font_error'));
    });

    test('inlines image XObject pixels without a handler', () async {
      final image = Stream(Uint8List.fromList(<int>[10, 20, 30]))
        ..dict = dictionary(<String, dynamic>{
          'Subtype': Name.get('Image'),
          'Width': 1,
          'Height': 1,
          'BitsPerComponent': 8,
          'ColorSpace': Name.get('DeviceRGB'),
        });
      final resources = dictionary(<String, dynamic>{
        'XObject': dictionary(<String, dynamic>{'Im1': image}),
      });
      final result = await evaluate('/Im1 Do', resources: resources);
      expect(result.fnArray, <int>[OPS.paintImageXObject]);
      final args = result.argsArray.last as List<dynamic>;
      expect(args.sublist(1), <dynamic>[1, 1]);
      expect(args.first['width'], 1);
      expect(args.first['height'], 1);
      expect(
        args.first['data'],
        orderedEquals(<int>[10, 20, 30, 255]),
      );
    });

    test('rejects unresolved XObjects unless ignoring errors', () async {
      expect(() => evaluate('/Missing Do'), throwsA(isA<FormatError>()));
      final result = await evaluate(
        '/Missing Do',
        options: <String, dynamic>{'ignoreErrors': true},
      );
      expect(result.fnArray, isEmpty);
    });

    test('converts device colors to RGB hex strings', () async {
      final result = await evaluate(
        '1 G 0 g 1 0 0 RG 0 1 0 rg '
        '0 0 0 0 K 0 0 0 1 k',
      );
      expect(
        result.fnArray,
        <int>[
          OPS.setStrokeRGBColor,
          OPS.setFillRGBColor,
          OPS.setStrokeRGBColor,
          OPS.setFillRGBColor,
          OPS.setStrokeRGBColor,
          OPS.setFillRGBColor,
        ],
      );
      expect(result.argsArray[0], <dynamic>['#ffffff']);
      expect(result.argsArray[1], <dynamic>['#000000']);
      expect(result.argsArray[2], <dynamic>['#ff0000']);
      expect(result.argsArray[3], <dynamic>['#00ff00']);
      expect(result.argsArray[4], <dynamic>['#ffffff']);
      expect((result.argsArray[5] as List).single, startsWith('#'));
    });

    test('uses the current color space for generic color operators', () async {
      final result = await evaluate(
        '/DeviceRGB CS /DeviceGray cs 1 0 0 SC 1 scn 0 0 1 sc',
      );
      expect(
        result.fnArray,
        <int>[
          OPS.setStrokeRGBColor,
          OPS.setFillRGBColor,
          OPS.setFillRGBColor,
        ],
      );
      expect(result.argsArray[0], <dynamic>['#ff0000']);
      expect(result.argsArray[1], <dynamic>['#ffffff']);
      // `sc` uses the first component of the DeviceGray color space.
      expect(result.argsArray[2], <dynamic>['#000000']);
    });

    test('drops operators that are no-ops in CanvasGraphics', () async {
      final result = await evaluate('/Point MP /Point << /MCID 3 >> DP BX EX');
      expect(result.fnArray, isEmpty);
    });

    test('consults the execution context while evaluating', () async {
      final task = _Task();
      await evaluate('q 1 0 0 1 0 0 cm Q', task: task);
      expect(task.checks, greaterThan(0));
    });

    test('propagates cancellation from the execution context', () async {
      final task = _Task()..terminated = true;
      expect(
        () => evaluate('q Q', task: task),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('PartialEvaluator.getTextContent', () {
    Future<Map<String, dynamic>> textContent(
      String source, {
      Dict? resources,
    }) {
      return evaluator().getTextContent(
        stream: StringStream(source),
        resources: resources ?? fontResources(),
      );
    }

    List<Map<String, dynamic>> items(Map<String, dynamic> content) =>
        (content['items'] as List).cast<Map<String, dynamic>>();

    test('extracts a basic text-show operation', () async {
      final result = await textContent('BT /F1 12 Tf 10 20 Td (Hello) Tj ET');
      final item = items(result).single;
      expect(item['str'], 'Hello');
      expect(item['dir'], 'ltr');
      expect(item['fontName'], startsWith('g_p2_f'));
      expect(item['width'], closeTo(30, 1e-9));
      expect(item['height'], closeTo(12, 1e-9));
      expect(item['transform'][4], 10);
      expect(item['transform'][5], 20);
      expect(item['hasEOL'], isFalse);
      expect(result['styles'], contains(item['fontName']));
    });

    test('joins the strings of a TJ array', () async {
      final result =
          await textContent('BT /F1 10 Tf [(A) -100 (V) 50 (A)] TJ ET');
      final item = items(result).single;
      expect(item['str'], 'AVA');
      expect(item['width'], closeTo(15.5, 1e-6));
    });

    test('inserts a space for a word-spacing gap', () async {
      final result = await textContent('BT /F1 10 Tf 0.5 Tw (A B) Tj ET');
      final item = items(result).single;
      expect(item['str'], 'A B');
      expect(item['width'], closeTo(15.5, 1e-6));
    });

    test('splits a chunk on a large horizontal gap', () async {
      final result = await textContent('BT /F1 10 Tf [(A) -2000 (B)] TJ ET');
      expect(
        items(result).map((item) => item['str']),
        <String>['A', ' ', 'B'],
      );
      expect(items(result)[1]['width'], closeTo(20, 1e-6));
    });

    test('accounts for horizontal scaling', () async {
      final result = await textContent('BT /F1 10 Tf 50 Tz (abcd) Tj ET');
      final item = items(result).single;
      expect(item['width'], closeTo(10, 1e-6));
      expect(item['transform'][0], 5);
    });

    test('marks the end of a line', () async {
      final result = await textContent(
        'BT /F1 10 Tf 12 TL 20 100 Td (one) Tj T* (two) Tj ET',
      );
      final list = items(result);
      expect(list, hasLength(2));
      expect(list[0]['str'], 'one');
      expect(list[0]['hasEOL'], isTrue);
      expect(list[0]['transform'][5], 100);
      expect(list[1]['transform'][5], 88);
    });

    test('handles the quote operators', () async {
      final result = await textContent(
        "BT /F1 10 Tf 10 TL 0 50 Td (first) Tj (second) ' "
        '0.5 0.05 (third) " ET',
      );
      expect(
        items(result).map((item) => item['str']),
        <String>['first', 'second', 'third'],
      );
      expect(items(result)[1]['transform'][5], 40);
      expect(items(result)[2]['transform'][5], 30);
    });

    test('applies text rise to the reported transform', () async {
      final result =
          await textContent('BT /F1 10 Tf 1 0 0 1 5 6 Tm 3 Ts (up) Tj ET');
      final item = items(result).single;
      expect(item['transform'][4], 5);
      expect(item['transform'][5], 9);
    });

    test('creates a style entry from the translated font', () async {
      final result = await textContent('BT /F1 12 Tf (hello) Tj ET');
      final fontName = items(result).single['fontName'] as String;
      final style = (result['styles'] as Map<String, dynamic>)[fontName];
      expect(style['fontFamily'], 'sans-serif');
      expect(style['vertical'], isFalse);
    });

    test('returns empty collections for a graphics-only stream', () async {
      final result = await textContent('0 0 m 10 10 l S');
      expect(result['items'], isEmpty);
      expect(result['styles'], isEmpty);
    });
  });

  group('PartialEvaluator.hasBlendModes', () {
    test('finds a direct non-normal blend mode', () {
      final resources = dictionary(<String, dynamic>{
        'ExtGState': dictionary(<String, dynamic>{
          'GS': dictionary(<String, dynamic>{'BM': Name.get('Multiply')}),
        }),
      });
      expect(evaluator().hasBlendModes(resources, RefSet()), isTrue);
    });

    test('accepts the Normal blend mode and remembers processed refs', () {
      final gs = dictionary(<String, dynamic>{'BM': Name.get('Normal')})
        ..objId = Ref(7, 0);
      final resources = dictionary(<String, dynamic>{
        'ExtGState': dictionary(<String, dynamic>{'A': gs}),
      })
        ..objId = Ref(8, 0);
      final processed = RefSet();
      expect(evaluator().hasBlendModes(resources, processed), isFalse);
      expect(processed.has(Ref(7, 0)), isTrue);
      expect(processed.has(Ref(8, 0)), isTrue);
      // A known blend-mode-free resource dictionary is skipped.
      expect(evaluator().hasBlendModes(resources, processed), isFalse);
    });

    test('treats Compatible as a blend mode (upstream)', () {
      final resources = dictionary(<String, dynamic>{
        'ExtGState': dictionary(<String, dynamic>{
          'B': dictionary(<String, dynamic>{'BM': Name.get('Compatible')}),
        }),
      });
      expect(evaluator().hasBlendModes(resources, RefSet()), isTrue);
    });

    test('finds a blend mode inside an array', () {
      final resources = dictionary(<String, dynamic>{
        'ExtGState': dictionary(<String, dynamic>{
          'GS': dictionary(<String, dynamic>{
            'BM': <dynamic>[Name.get('Normal'), Name.get('Screen')],
          }),
        }),
      });
      expect(evaluator().hasBlendModes(resources, RefSet()), isTrue);
    });

    test('descends into Form XObject resources', () {
      final nested = dictionary(<String, dynamic>{
        'ExtGState': dictionary(<String, dynamic>{
          'GS': dictionary(<String, dynamic>{'BM': Name.get('Overlay')}),
        }),
      });
      final form = StringStream('')
        ..dict = dictionary(<String, dynamic>{
          'Subtype': Name.get('Form'),
          'Resources': nested,
        });
      final resources = dictionary(<String, dynamic>{
        'XObject': dictionary(<String, dynamic>{'Fm': form}),
      });
      expect(evaluator().hasBlendModes(resources, RefSet()), isTrue);
    });

    test('returns false for missing or malformed resources', () {
      expect(evaluator().hasBlendModes(null, RefSet()), isFalse);
      expect(evaluator().hasBlendModes('bad', RefSet()), isFalse);
      expect(evaluator().hasBlendModes(Dict(), RefSet()), isFalse);
    });
  });
}
