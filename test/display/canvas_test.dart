// Copyright 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:js_interop';

import 'package:dart_pdfjs/src/core/fonts.dart' show Glyph;
import 'package:dart_pdfjs/src/core/operator_list.dart';
import 'package:dart_pdfjs/src/display/canvas.dart';
import 'package:dart_pdfjs/src/display/display_utils.dart';
import 'package:dart_pdfjs/src/display/font_face_object.dart';
import 'package:dart_pdfjs/src/display/pattern_helper.dart' show PathType;
import 'package:dart_pdfjs/src/display/pdf_objects.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

class _Surface {
  final web.HTMLCanvasElement canvas;
  final web.CanvasRenderingContext2D context;
  final CanvasGraphics graphics;

  _Surface._(this.canvas, this.context, this.graphics);

  factory _Surface.create([
    int width = 32,
    int height = 32,
    PDFObjects? commonObjs,
    PDFObjects? objs,
  ]) {
    final canvas =
        web.document.createElement('canvas') as web.HTMLCanvasElement;
    canvas.width = width;
    canvas.height = height;
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    return _Surface._(
      canvas,
      context,
      CanvasGraphics(context, commonObjs: commonObjs, objs: objs),
    );
  }

  List<int> pixel(int x, int y) {
    final data = context.getImageData(x, y, 1, 1).data.toDart;
    return <int>[data[0], data[1], data[2], data[3]];
  }

  void begin({String background = '#ffffff'}) =>
      graphics.beginDrawing(background: background);

  void end() => graphics.endDrawing();

  int run(OperatorList list) => graphics.executeOperatorList(list);
}

/// `constructPath` arguments of a rectangle (`re` + painting operator), in
/// the `DrawOPS` encoding used by the evaluator.
List<Object?> _rect(int op, double x, double y, double w, double h) =>
    _path(op, <double>[
      DrawOPS.moveTo.toDouble(), x, y, //
      DrawOPS.lineTo.toDouble(), x + w, y, //
      DrawOPS.lineTo.toDouble(), x + w, y + h, //
      DrawOPS.lineTo.toDouble(), x, y + h, //
      DrawOPS.closePath.toDouble(),
    ]);

List<Object?> _path(int op, List<double> ops) {
  final minMax = Float32List.fromList(<double>[
    double.infinity,
    double.infinity,
    double.negativeInfinity,
    double.negativeInfinity,
  ]);
  for (var i = 0; i < ops.length;) {
    final n = switch (ops[i++].toInt()) {
      DrawOPS.moveTo || DrawOPS.lineTo => 2,
      DrawOPS.curveTo => 6,
      DrawOPS.quadraticCurveTo => 4,
      _ => 0,
    };
    for (var k = 0; k < n; k += 2) {
      final x = ops[i + k], y = ops[i + k + 1];
      if (x < minMax[0]) minMax[0] = x;
      if (y < minMax[1]) minMax[1] = y;
      if (x > minMax[2]) minMax[2] = x;
      if (y > minMax[3]) minMax[3] = y;
    }
    i += n;
  }
  return <Object?>[
    op,
    <Object?>[Float32List.fromList(ops)],
    minMax,
  ];
}

Glyph _glyph(
  String char, {
  num width = 500,
  bool isSpace = false,
  Object? vmetric,
}) =>
    Glyph(
      char.codeUnitAt(0),
      char,
      char,
      null,
      width,
      vmetric,
      null,
      isSpace,
      true,
    );

FontFaceObject _font({
  bool vertical = false,
  List<num>? defaultVMetrics,
  bool missingFile = true,
}) =>
    FontFaceObject(<String, dynamic>{
      'buffer': <String, dynamic>{
        'loadedName': 'g_d0_f1',
        'fallbackName': 'sans-serif',
        'fontMatrix': fontIdentityMatrix,
        'missingFile': missingFile,
        'vertical': vertical,
        'disableFontFace': false,
        'fontExtraProperties': false,
        if (defaultVMetrics != null) 'defaultVMetrics': defaultVMetrics,
      },
    });

void main() {
  group('CanvasExtraState', () {
    test('clone copies the boxes and keeps the text state', () {
      final state = CanvasExtraState(32, 16)
        ..charSpacing = 2
        ..wordSpacing = 3
        ..fontSize = 12
        ..tilingPatternDims = <double>[1, 2, 3, 4];
      state.minMax[0] = 5;

      final copy = state.clone();
      copy.clipBox[2] = 99;
      copy.minMax[0] = 7;
      copy.tilingPatternDims![0] = 42;
      copy.charSpacing = 8;

      expect(state.clipBox, <double>[0, 0, 32, 16]);
      expect(state.minMax[0], 5);
      expect(state.tilingPatternDims, <double>[1, 2, 3, 4]);
      expect(state.charSpacing, 2);
      expect(copy.wordSpacing, 3);
      expect(copy.fontSize, 12);
    });

    test('tracks the clipped path bounding box', () {
      final state = CanvasExtraState(20, 20);
      expect(state.isEmptyClip(), isTrue);
      state.minMax.setAll(0, <double>[-5, 2, 10, 30]);
      expect(state.getClippedPathBoundingBox(), <double>[0, 2, 10, 20]);
      // Strokes extend the box by half the line width.
      state.lineWidth = 4;
      expect(
        state.getPathBoundingBox(PathType.stroke, <double>[
          1,
          0,
          0,
          1,
          0,
          0,
        ]),
        <double>[-7, 0, 12, 32],
      );
      state.updateClipFromPath();
      expect(state.clipBox, <double>[0, 2, 10, 20]);
      expect(state.isEmptyClip(), isTrue);
    });
  });

  group('operator-list execution', () {
    test('fills a constructed path from an OperatorList', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
        ..addOp(OPS.constructPath, _rect(OPS.fill, 2, 3, 12, 10));

      expect(surface.run(list), 2);
      expect(surface.pixel(5, 5), <int>[255, 0, 0, 255]);
      expect(surface.pixel(20, 20), <int>[255, 255, 255, 255]);
      surface.end();
    });

    test('accepts an operator list IR, as sent for patterns and Type3', () {
      final surface = _Surface.create()..begin();
      final ir = <String, dynamic>{
        'fnArray': <Object?>[OPS.setFillRGBColor, OPS.constructPath],
        'argsArray': <Object?>[
          <Object?>['#000000'],
          _rect(OPS.fill, 4, 4, 8, 8),
        ],
        'length': 2,
      };

      expect(surface.graphics.executeOperatorList(ir), 2);
      expect(surface.pixel(6, 6), <int>[0, 0, 0, 255]);
      surface.end();
    });

    test('starts at an offset and applies an operation filter', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
        ..addOp(OPS.setFillRGBColor, <Object?>['#0000ff'])
        ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 10, 10));

      surface.graphics.executeOperatorList(
        list,
        executionStartIdx: 1,
        operationsFilter: (index) => index != 1,
      );

      // The initial red and filtered blue operations were both skipped.
      expect(surface.pixel(2, 2), <int>[0, 0, 0, 255]);
      surface.end();
    });

    test('rejects malformed and unknown list containers', () {
      final surface = _Surface.create();
      expect(
        () => surface.graphics.executeOperatorList(<String, dynamic>{
          'fnArray': <int>[OPS.save],
          'argsArray': <dynamic>[],
        }),
        throwsStateError,
      );
      expect(
        () => surface.graphics.executeOperatorList('invalid'),
        throwsArgumentError,
      );
    });

    test('waits for unresolved dependencies', () async {
      final objs = PDFObjects();
      final surface = _Surface.create(32, 32, null, objs)..begin();
      final list = OperatorList()
        ..addOp(OPS.setFillRGBColor, <Object?>['#00ff00'])
        ..addOp(OPS.dependency, <Object?>['img_1'])
        ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 10, 10));

      final resumed = Completer<void>();
      var index = surface.graphics.executeOperatorList(
        list,
        continueCallback: resumed.complete,
      );
      expect(index, 1);
      expect(surface.pixel(2, 2), <int>[255, 255, 255, 255]);

      objs.resolve('img_1', <String, dynamic>{});
      await resumed.future;
      index = surface.graphics.executeOperatorList(
        list,
        executionStartIdx: index,
      );
      expect(index, 3);
      expect(surface.pixel(2, 2), <int>[0, 255, 0, 255]);
      surface.end();
    });

    test('ignores the operators that the evaluator no longer emits', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.beginCompat)
        ..addOp(OPS.markPoint, <Object?>['Tag'])
        ..addOp(OPS.endCompat)
        ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
        ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 4, 4));
      expect(surface.run(list), 5);
      expect(surface.pixel(1, 1), <int>[255, 0, 0, 255]);
      surface.end();
    });
  });

  group('path painting', () {
    test('strokes lines with width, cap, join and dash settings', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.setStrokeRGBColor, <Object?>['#00ff00'])
        ..addOp(OPS.setLineWidth, <Object?>[4])
        ..addOp(OPS.setLineCap, <Object?>[1])
        ..addOp(OPS.setLineJoin, <Object?>[2])
        ..addOp(OPS.setDash, <Object?>[
          <Object?>[100, 1],
          0,
        ])
        ..addOp(
          OPS.constructPath,
          _path(OPS.stroke, <double>[
            DrawOPS.moveTo.toDouble(), 4, 10, //
            DrawOPS.lineTo.toDouble(), 24, 10,
          ]),
        );

      surface.run(list);

      expect(surface.context.lineWidth, 4);
      expect(surface.context.lineCap, 'round');
      expect(surface.context.lineJoin, 'bevel');
      expect(surface.pixel(10, 10)[1], greaterThan(200));
      expect(surface.pixel(10, 10)[0], lessThan(50));
      surface.end();
    });

    test('supports cubic curves and close-fill-stroke', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.setFillRGBColor, <Object?>['#0000ff'])
        ..addOp(OPS.setStrokeRGBColor, <Object?>['#ff0000'])
        ..addOp(OPS.setLineWidth, <Object?>[2])
        ..addOp(
          OPS.constructPath,
          _path(OPS.closeFillStroke, <double>[
            DrawOPS.moveTo.toDouble(), 4, 20, //
            DrawOPS.curveTo.toDouble(), 4, 4, 20, 4, 20, 20, //
            DrawOPS.closePath.toDouble(),
          ]),
        );
      surface.run(list);

      expect(surface.pixel(12, 14)[2], greaterThan(150));
      expect(surface.pixel(12, 20)[0], greaterThan(150));
      surface.end();
    });

    test('even-odd fills leave the inner sub-path empty', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.setFillRGBColor, <Object?>['#000000'])
        ..addOp(
          OPS.constructPath,
          _path(OPS.eoFill, <double>[
            ...(_rect(0, 0, 0, 30, 30)[1]! as List)[0] as Float32List,
            ...(_rect(0, 8, 8, 14, 14)[1]! as List)[0] as Float32List,
          ]),
        );
      surface.run(list);

      expect(surface.pixel(4, 4), <int>[0, 0, 0, 255]);
      expect(surface.pixel(12, 12), <int>[255, 255, 255, 255]);
      surface.end();
    });

    test('applies a pending nonzero clip when the path is consumed', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.clip)
        ..addOp(OPS.constructPath, _rect(OPS.endPath, 0, 0, 10, 32))
        ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
        ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 32, 32));
      surface.run(list);

      expect(surface.pixel(5, 5), <int>[255, 0, 0, 255]);
      expect(surface.pixel(20, 5), <int>[255, 255, 255, 255]);
      expect(surface.graphics.current.clipBox, <double>[0, 0, 10, 32]);
      surface.end();
    });

    test('applies even-odd clipping', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.eoClip)
        ..addOp(
          OPS.constructPath,
          _path(OPS.endPath, <double>[
            ...(_rect(0, 0, 0, 30, 30)[1]! as List)[0] as Float32List,
            ...(_rect(0, 8, 8, 14, 14)[1]! as List)[0] as Float32List,
          ]),
        )
        ..addOp(OPS.setFillRGBColor, <Object?>['#000000'])
        ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 30, 30));
      surface.run(list);

      expect(surface.pixel(4, 4), <int>[0, 0, 0, 255]);
      expect(surface.pixel(12, 12), <int>[255, 255, 255, 255]);
      surface.end();
    });

    test('an empty path consumes a pending clip', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.save)
        ..addOp(OPS.clip)
        ..addOp(OPS.constructPath, <Object?>[
          OPS.endPath,
          <Object?>[null],
          null,
        ])
        ..addOp(OPS.restore)
        ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
        ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 8, 8));
      surface.run(list);

      expect(surface.pixel(4, 4), <int>[255, 0, 0, 255]);
      surface.end();
    });
  });

  group('graphics state and transforms', () {
    test('save and restore isolate colors and text settings', () {
      final surface = _Surface.create()..begin();
      final list = OperatorList()
        ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
        ..addOp(OPS.setCharSpacing, <Object?>[2])
        ..addOp(OPS.save)
        ..addOp(OPS.setFillRGBColor, <Object?>['#0000ff'])
        ..addOp(OPS.setCharSpacing, <Object?>[9])
        ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 8, 8))
        ..addOp(OPS.restore)
        ..addOp(OPS.constructPath, _rect(OPS.fill, 10, 0, 8, 8));
      surface.run(list);

      expect(surface.pixel(4, 4), <int>[0, 0, 255, 255]);
      expect(surface.pixel(14, 4), <int>[255, 0, 0, 255]);
      expect(surface.graphics.current.charSpacing, 2);
      surface.end();
    });

    test('applies the output and viewport transforms', () {
      final surface = _Surface.create();
      surface.graphics.beginDrawing(
        transform: <num>[1, 0, 0, 1, 10, 8],
        viewport: PageViewport(
          viewBox: <num>[0, 0, 16, 16],
          scale: 1,
          rotation: 0,
        ),
      );
      surface.run(
        OperatorList()
          ..addOp(OPS.setFillRGBColor, <Object?>['#000000'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 5, 5)),
      );

      // The viewport flips the y axis: PDF (0, 0) is the bottom-left corner.
      expect(surface.pixel(11, 22), <int>[0, 0, 0, 255]);
      expect(surface.pixel(11, 10), <int>[255, 255, 255, 255]);
      expect(surface.graphics.baseTransform, <double>[1, 0, 0, -1, 10, 24]);
      surface.end();
    });

    test('setGState applies blend mode, alphas and line settings', () {
      final surface = _Surface.create();
      surface.graphics.setGState(0, <Object?>[
        <Object?>['BM', 'multiply'],
        <Object?>['ca', 0.25],
        <Object?>['CA', 0.5],
        <Object?>['LW', 3],
        <Object?>['LC', 2],
        <Object?>['LJ', 1],
        <Object?>['ML', 4],
        <Object?>[
          'D',
          <Object?>[
            <Object?>[2, 1],
            1,
          ],
        ],
      ]);

      expect(surface.context.globalCompositeOperation, 'multiply');
      expect(surface.context.globalAlpha, closeTo(0.25, 0.001));
      expect(surface.graphics.current.strokeAlpha, 0.5);
      expect(surface.context.lineWidth, 3);
      expect(surface.context.lineCap, 'square');
      expect(surface.context.lineJoin, 'round');
      expect(surface.context.miterLimit, 4);
      expect(surface.context.lineDashOffset, 1);
    });

    test('strokes with the stroke alpha', () {
      final surface = _Surface.create()..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.setGState, <Object?>[
            <Object?>[
              <Object?>['CA', 0.5],
            ],
          ])
          ..addOp(OPS.setStrokeRGBColor, <Object?>['#000000'])
          ..addOp(OPS.setLineWidth, <Object?>[6])
          ..addOp(
            OPS.constructPath,
            _path(OPS.stroke, <double>[
              DrawOPS.moveTo.toDouble(), 0, 10, //
              DrawOPS.lineTo.toDouble(), 32, 10,
            ]),
          ),
      );
      expect(surface.pixel(10, 10)[0], inInclusiveRange(125, 130));
      expect(surface.context.globalAlpha, 1);
      surface.end();
    });

    test('a transfer function becomes a canvas filter', () {
      final surface = _Surface.create()..begin();
      final inverted = Uint8List.fromList(
        List<int>.generate(256, (i) => 255 - i),
      );
      surface.graphics.setGState(0, <Object?>[
        <Object?>[
          'TR',
          <Object?>[inverted],
        ],
      ]);
      expect(surface.context.filter, startsWith('url('));
      expect(surface.graphics.current.transferMaps, surface.context.filter);
      surface.end();
    });

    test('transparent colors paint nothing', () {
      final surface = _Surface.create()..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.setFillTransparent)
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 32, 32)),
      );
      expect(surface.pixel(5, 5), <int>[255, 255, 255, 255]);
      expect(surface.graphics.current.fillColor, 'transparent');
      surface.end();
    });
  });

  group('text', () {
    PDFObjects fonts(FontFaceObject font) =>
        PDFObjects()..resolve('g_d0_f1', font);

    test('setFont builds the canvas font and the size scale', () {
      final surface = _Surface.create(100, 40, fonts(_font()))..begin();
      surface.graphics.setFont(0, 'g_d0_f1', 10);

      expect(surface.context.font, contains('16px'));
      expect(surface.context.font, contains('sans-serif'));
      expect(surface.graphics.current.fontSizeScale, closeTo(10 / 16, 1e-9));
      expect(surface.graphics.current.fontDirection, 1);

      surface.graphics.setFont(0, 'g_d0_f1', -200);
      expect(surface.context.font, contains('100px'));
      expect(surface.graphics.current.fontDirection, -1);
      surface.end();
    });

    test('showText paints and advances by the glyph widths', () {
      final surface = _Surface.create(100, 40, fonts(_font()))..begin();
      final list = OperatorList()
        ..addOp(OPS.beginText)
        ..addOp(OPS.setFont, <Object?>['g_d0_f1', 20])
        ..addOp(OPS.setFillRGBColor, <Object?>['#000000'])
        ..addOp(
          OPS.setTextMatrix,
          <Object?>[
            Float32List.fromList(<double>[1, 0, 0, -1, 5, 30]),
          ],
        )
        ..addOp(OPS.showText, <Object?>[
          <Object?>[_glyph('H'), _glyph('I')],
        ]);
      surface.run(list);

      // Two glyphs of 500/1000 em at 20pt.
      expect(surface.graphics.current.x, closeTo(20, 1e-9));
      var ink = false;
      final data = surface.context.getImageData(0, 0, 100, 40).data.toDart;
      for (var i = 0; i < data.length; i += 4) {
        if (data[i] < 128) {
          ink = true;
          break;
        }
      }
      expect(ink, isTrue);
      surface.end();
    });

    test('applies char spacing, word spacing and kerning numbers', () {
      final surface = _Surface.create(100, 40, fonts(_font()))..begin();
      final list = OperatorList()
        ..addOp(OPS.beginText)
        ..addOp(OPS.setFont, <Object?>['g_d0_f1', 10])
        ..addOp(OPS.setCharSpacing, <Object?>[1])
        ..addOp(OPS.setWordSpacing, <Object?>[3])
        ..addOp(OPS.showText, <Object?>[
          <Object?>[
            _glyph('A'),
            _glyph(' ', isSpace: true),
            -1000,
            _glyph('B'),
          ],
        ]);
      surface.run(list);

      // 3 × 5 (widths) + 3 × 1 (char spacing) + 3 (word spacing) + 10 (TJ).
      expect(surface.graphics.current.x, closeTo(31, 1e-9));
      surface.end();
    });

    test('applies the horizontal scaling', () {
      final surface = _Surface.create(100, 40, fonts(_font()))..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.beginText)
          ..addOp(OPS.setFont, <Object?>['g_d0_f1', 10])
          ..addOp(OPS.setHScale, <Object?>[50])
          ..addOp(OPS.showText, <Object?>[
            <Object?>[_glyph('A'), _glyph('B')],
          ]),
      );
      expect(surface.graphics.current.textHScale, 0.5);
      expect(surface.graphics.current.x, closeTo(5, 1e-9));
      surface.end();
    });

    test('vertical fonts advance downwards with the vertical metrics', () {
      final surface = _Surface.create(
        40,
        100,
        fonts(_font(vertical: true, defaultVMetrics: <num>[-1000, 500, 880])),
      )..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.beginText)
          ..addOp(OPS.setFont, <Object?>['g_d0_f1', 10])
          ..addOp(OPS.setCharSpacing, <Object?>[1])
          ..addOp(OPS.showText, <Object?>[
            <Object?>[
              _glyph('A', width: 1000),
              _glyph('B', vmetric: <num>[-500, 500, 880]),
            ],
          ]),
      );
      // (1000 + 500) / 1000 × 10, minus the char spacing of both glyphs.
      expect(surface.graphics.current.y, closeTo(-13, 1e-9));
      expect(surface.graphics.current.x, 0);
      surface.end();
    });

    test('moveText, leading and nextLine update text coordinates', () {
      final surface = _Surface.create();
      surface.run(
        OperatorList()
          ..addOp(OPS.beginText)
          ..addOp(OPS.setLeadingMoveText, <Object?>[4, -12])
          ..addOp(OPS.nextLine),
      );

      expect(surface.graphics.current.leading, -12);
      expect(surface.graphics.current.x, 4);
      expect(surface.graphics.current.y, -24);
    });

    test('a zero font size paints nothing', () {
      final surface = _Surface.create(32, 32, fonts(_font()))..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.beginText)
          ..addOp(OPS.setFont, <Object?>['g_d0_f1', 0])
          ..addOp(OPS.showText, <Object?>[
            <Object?>[_glyph('A')],
          ]),
      );
      expect(surface.graphics.current.x, 0);
      surface.end();
    });
  });

  group('images', () {
    Map<String, Object?> image(int kind, int w, int h, List<int> data) =>
        <String, Object?>{
          'width': w,
          'height': h,
          'kind': kind,
          'data': Uint8ClampedList.fromList(data),
        };

    test('paints RGBA image data into the unit square', () {
      final surface = _Surface.create(8, 8)..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.transform, <Object?>[4, 0, 0, -4, 0, 4])
          ..addOp(OPS.paintInlineImageXObject, <Object?>[
            image(ImageKind.rgba32bpp, 1, 1, <int>[255, 0, 0, 255]),
          ]),
      );

      expect(surface.pixel(2, 2), <int>[255, 0, 0, 255]);
      surface.end();
    });

    test('expands RGB data of named image objects', () {
      final objs = PDFObjects()
        ..resolve(
          'img_p0_1',
          image(ImageKind.rgb24bpp, 2, 1, <int>[0, 255, 0, 0, 0, 255]),
        );
      final surface = _Surface.create(8, 8, null, objs)..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.transform, <Object?>[8, 0, 0, 8, 0, 0])
          ..addOp(OPS.paintImageXObject, <Object?>['img_p0_1', 2, 1]),
      );

      expect(surface.pixel(2, 4), <int>[0, 255, 0, 255]);
      expect(surface.pixel(6, 4), <int>[0, 0, 255, 255]);
      surface.end();
    });

    test('expands black and white (1 bpp) data', () {
      final surface = _Surface.create(8, 8)..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.transform, <Object?>[8, 0, 0, 8, 0, 0])
          ..addOp(OPS.paintInlineImageXObject, <Object?>[
            // The decoder pads the last row (pdf.js stops one pixel early
            // when the data ends exactly with the row).
            image(ImageKind.grayscale1bpp, 2, 1, <int>[0x80, 0x00]),
          ]),
      );

      expect(surface.pixel(2, 4), <int>[255, 255, 255, 255]);
      expect(surface.pixel(6, 4), <int>[0, 0, 0, 255]);
      surface.end();
    });

    test('paints the images of an inline image group', () {
      final surface = _Surface.create(16, 8)..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.paintInlineImageXObjectGroup, <Object?>[
            image(ImageKind.rgba32bpp, 4, 1, <int>[
              255, 0, 0, 255, 255, 0, 0, 255, //
              0, 0, 255, 255, 0, 0, 255, 255,
            ]),
            <Object?>[
              <String, Object?>{
                'transform': <num>[4, 0, 0, 4, 0, 0],
                'x': 0,
                'y': 0,
                'w': 2,
                'h': 1,
              },
              <String, Object?>{
                'transform': <num>[4, 0, 0, 4, 8, 0],
                'x': 2,
                'y': 0,
                'w': 2,
                'h': 1,
              },
            ],
          ]),
      );

      expect(surface.pixel(1, 2), <int>[255, 0, 0, 255]);
      expect(surface.pixel(10, 2), <int>[0, 0, 255, 255]);
      expect(surface.pixel(6, 2), <int>[255, 255, 255, 255]);
      surface.end();
    });

    test('repeats an image at the given positions', () {
      final objs = PDFObjects()
        ..resolve(
          'img_p0_2',
          image(ImageKind.rgba32bpp, 1, 1, <int>[0, 128, 0, 255]),
        );
      final surface = _Surface.create(20, 8, null, objs)..begin();
      surface.run(
        OperatorList()
          ..addOp(OPS.paintImageXObjectRepeat, <Object?>[
            'img_p0_2',
            4,
            4,
            Float32List.fromList(<double>[0, 0, 12, 0]),
          ]),
      );

      expect(surface.pixel(2, 2), <int>[0, 128, 0, 255]);
      expect(surface.pixel(14, 2), <int>[0, 128, 0, 255]);
      expect(surface.pixel(8, 2), <int>[255, 255, 255, 255]);
      surface.end();
    });
  });
}
