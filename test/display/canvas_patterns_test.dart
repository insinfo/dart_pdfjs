// Copyright 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/colorspace_utils.dart'
    show GlobalColorSpaceCache, LocalColorSpaceCache;
import 'package:dart_pdfjs/src/core/operator_list.dart';
import 'package:dart_pdfjs/src/core/pattern.dart' show Pattern;
import 'package:dart_pdfjs/src/core/primitives.dart';
import 'package:dart_pdfjs/src/display/canvas.dart';
import 'package:dart_pdfjs/src/display/pattern_helper.dart';
import 'package:dart_pdfjs/src/display/pdf_objects.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

class _Surface {
  final web.HTMLCanvasElement canvas;
  final web.CanvasRenderingContext2D context;
  final CanvasGraphics graphics;

  _Surface._(this.canvas, this.context, this.graphics);

  factory _Surface.create([int width = 32, int height = 16, PDFObjects? objs]) {
    final canvas =
        web.document.createElement('canvas') as web.HTMLCanvasElement;
    canvas.width = width;
    canvas.height = height;
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    return _Surface._(canvas, context, CanvasGraphics(context, objs: objs));
  }

  _Surface begin() {
    graphics.beginDrawing();
    return this;
  }

  void end() => graphics.endDrawing();

  void run(OperatorList list) => graphics.executeOperatorList(list);

  List<int> pixel(int x, int y) {
    final data = context.getImageData(x, y, 1, 1).data.toDart;
    return <int>[data[0], data[1], data[2], data[3]];
  }
}

List<Object?> _rect(int op, double x, double y, double w, double h) =>
    <Object?>[
      op,
      <Object?>[
        Float32List.fromList(<double>[
          DrawOPS.moveTo.toDouble(), x, y, //
          DrawOPS.lineTo.toDouble(), x + w, y, //
          DrawOPS.lineTo.toDouble(), x + w, y + h, //
          DrawOPS.lineTo.toDouble(), x, y + h, //
          DrawOPS.closePath.toDouble(),
        ]),
      ],
      Float32List.fromList(<double>[x, y, x + w, y + h]),
    ];

List<Object?> _line(double x0, double y0, double x1, double y1) => <Object?>[
      OPS.stroke,
      <Object?>[
        Float32List.fromList(<double>[
          DrawOPS.moveTo.toDouble(), x0, y0, //
          DrawOPS.lineTo.toDouble(), x1, y1,
        ]),
      ],
      Float32List.fromList(<double>[x0, y0, x1, y1]),
    ];

List<Object?> _axial({
  String from = '#ff0000',
  String to = '#0000ff',
  List<num> p0 = const <num>[0, 0],
  List<num> p1 = const <num>[20, 0],
}) =>
    <Object?>[
      'RadialAxial',
      'axial',
      null,
      <Object?>[
        <Object?>[0, from],
        <Object?>[1, to],
      ],
      p0,
      p1,
      null,
      null,
    ];

void main() {
  group('shading patterns', () {
    test('fills with an axial gradient IR', () {
      final s = _Surface.create(20, 10).begin();
      s.run(OperatorList()..addOp(OPS.shadingFill, <Object?>[_axial()]));
      final left = s.pixel(1, 5);
      final right = s.pixel(18, 5);
      expect(left[0], greaterThan(left[2]));
      expect(right[2], greaterThan(right[0]));
      s.end();
    });

    test('resolves the shading IR sent as a page object', () {
      final objs = PDFObjects()..resolve('pattern_p0_1', _axial());
      final s = _Surface.create(20, 10, objs).begin();
      s.run(
        OperatorList()..addOp(OPS.shadingFill, <Object?>['pattern_p0_1']),
      );
      final left = s.pixel(1, 5);
      expect(left[0], greaterThan(left[2]));
      expect(s.graphics.cachedPatterns, contains('pattern_p0_1'));
      s.end();
      expect(s.graphics.cachedPatterns, isEmpty);
    });

    test('fills a path through setFillColorN', () {
      for (final p0 in <List<num>>[
        <num>[0, 0], // Origin based: a gradient is used directly.
        <num>[0.5, 0], // Painted on a temporary canvas.
      ]) {
        final objs = PDFObjects()..resolve('pattern_p0_2', _axial(p0: p0));
        final s = _Surface.create(20, 10, objs).begin();
        s.run(
          OperatorList()
            ..addOp(OPS.setFillColorN, <Object?>[
              'Shading',
              'pattern_p0_2',
              null,
            ])
            ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 20, 10)),
        );
        expect(s.pixel(2, 5)[0], greaterThan(s.pixel(2, 5)[2]));
        expect(s.pixel(17, 5)[2], greaterThan(s.pixel(17, 5)[0]));
        expect(s.graphics.current.patternFill, isTrue);
        s.end();
      }
    });

    test('applies the pattern matrix', () {
      final objs = PDFObjects()..resolve('pattern_p0_3', _axial());
      final s = _Surface.create(20, 10, objs).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setFillColorN, <Object?>[
            'Shading',
            'pattern_p0_3',
            <num>[-1, 0, 0, 1, 20, 0],
          ])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 20, 10)),
      );
      // The gradient is mirrored.
      expect(s.pixel(2, 5)[2], greaterThan(s.pixel(2, 5)[0]));
      expect(s.pixel(17, 5)[0], greaterThan(s.pixel(17, 5)[2]));
      s.end();
    });

    test('strokes a path through setStrokeColorN', () {
      final objs = PDFObjects()..resolve('pattern_p0_4', _axial());
      final s = _Surface.create(20, 10, objs).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setStrokeColorN, <Object?>[
            'Shading',
            'pattern_p0_4',
            null,
          ])
          ..addOp(OPS.setLineWidth, <Object?>[4])
          ..addOp(OPS.constructPath, _line(0, 5, 20, 5)),
      );
      expect(s.pixel(2, 5)[0], greaterThan(s.pixel(2, 5)[2]));
      expect(s.pixel(17, 5)[2], greaterThan(s.pixel(17, 5)[0]));
      expect(s.pixel(10, 0), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('creates radial gradients, including conic ones', () {
      List<Object?> radial(List<num> p0, num r0, List<num> p1, num r1) =>
          <Object?>[
            'RadialAxial',
            'radial',
            null,
            <Object?>[
              <Object?>[0, '#ffffff'],
              <Object?>[1, '#000000'],
            ],
            p0,
            p1,
            r0,
            r1,
          ];

      final s = _Surface.create(20, 20).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.shadingFill, <Object?>[
            radial(<num>[10, 10], 0, <num>[10, 10], 10),
          ]),
      );
      expect(s.pixel(10, 10)[0], greaterThan(220));
      expect(s.pixel(1, 1)[0], lessThan(100));
      s.end();

      final conic = RadialAxialShadingPattern(
        radial(<num>[2, 10], 4, <num>[16, 10], 6),
      );
      expect(conic.areConic(), isTrue);
      expect(conic.isOriginBased(), isFalse);
      final c = _Surface.create(20, 20).begin();
      c.graphics.shadingFill(0, radial(<num>[2, 10], 4, <num>[16, 10], 6));
      expect(c.pixel(16, 10)[3], 255);
      c.end();
    });

    test('rasterizes the triangles of a mesh shading', () {
      final mesh = <Object?>[
        'Mesh',
        4,
        Float32List.fromList(<double>[0, 0, 20, 0, 0, 20]),
        Uint8List.fromList(<int>[
          255, 0, 0, 255, //
          255, 0, 0, 255, //
          255, 0, 0, 255,
        ]),
        3,
        <num>[0, 0, 20, 20],
        null,
        null,
      ];
      final s = _Surface.create(20, 20).begin();
      s.run(OperatorList()..addOp(OPS.shadingFill, <Object?>[mesh]));
      expect(s.pixel(3, 3), <int>[255, 0, 0, 255]);
      expect(s.pixel(17, 17), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('paints unsupported shadings in hotpink', () {
      final s = _Surface.create(8, 8).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.shadingFill, <Object?>[
            <Object?>['Dummy'],
          ]),
      );
      expect(s.pixel(4, 4), <int>[255, 105, 180, 255]);
      s.end();
      expect(() => getShadingPattern(<Object?>['Unknown']), throwsStateError);
    });
  });

  group('tiling patterns', () {
    List<Object?> tileIR({
      int paintType = 1,
      String? color,
      bool needsIsolation = true,
      List<num> matrix = const <num>[1, 0, 0, 1, 0, 0],
    }) {
      final tileOps = OperatorList()
        ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 2, 2));
      return <Object?>[
        'TilingPattern',
        color,
        tileOps.getIR(),
        matrix,
        <num>[0, 0, 4, 4],
        4,
        4,
        paintType,
        1,
        needsIsolation,
      ];
    }

    test('repeats a colored operator-list tile', () {
      final s = _Surface.create(12, 8).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
          ..addOp(OPS.setFillColorN, tileIR())
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 12, 8)),
      );
      expect(s.graphics.current.fillColor, isA<TilingPattern>());
      expect(s.pixel(1, 1), <int>[255, 0, 0, 255]);
      expect(s.pixel(5, 1), <int>[255, 0, 0, 255]);
      expect(s.pixel(9, 5), <int>[255, 0, 0, 255]);
      expect(s.pixel(3, 3), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('paints an uncolored tile with the pattern color', () {
      final s = _Surface.create(12, 8).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setFillColorN, tileIR(paintType: 2, color: '#00ff00'))
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 12, 8)),
      );
      expect(s.pixel(1, 1), <int>[0, 255, 0, 255]);
      expect(s.pixel(5, 5), <int>[0, 255, 0, 255]);
      expect(s.pixel(3, 1), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('draws a single tile directly when the path fits in it', () {
      for (final needsIsolation in <bool>[true, false]) {
        final s = _Surface.create(12, 8).begin();
        final ir = tileIR(
          paintType: 2,
          color: '#0000ff',
          needsIsolation: needsIsolation,
          matrix: const <num>[1, 0, 0, 1, 4, 0],
        );
        final pattern = TilingPattern(
          ir,
          s.context,
          (ctx, _) => CanvasGraphics(ctx),
          <double>[1, 0, 0, 1, 0, 0],
        );
        expect(
          pattern.canSkipPatternCanvas(<double>[2, 2, 0.5, 0.5]),
          <int>[0, 0],
        );
        expect(pattern.canSkipPatternCanvas(<double>[6, 2, 0, 0]), isNull);

        s.run(
          OperatorList()
            ..addOp(OPS.setFillColorN, ir)
            ..addOp(OPS.constructPath, _rect(OPS.fill, 4, 0, 3, 3)),
        );
        expect(s.pixel(5, 1), <int>[0, 0, 255, 255]);
        expect(s.pixel(6, 2), <int>[255, 255, 255, 255]);
        expect(s.pixel(1, 1), <int>[255, 255, 255, 255]);
        s.end();
      }
    });

    test('strokes with a tiling pattern', () {
      final s = _Surface.create(12, 8).begin();
      s.run(
        OperatorList()
          ..addOp(
            OPS.setStrokeColorN,
            tileIR(paintType: 2, color: '#ff00ff'),
          )
          ..addOp(OPS.setLineWidth, <Object?>[2])
          ..addOp(OPS.constructPath, _line(0, 1, 12, 1)),
      );
      expect(s.pixel(1, 1), <int>[255, 0, 255, 255]);
      expect(s.pixel(5, 1), <int>[255, 0, 255, 255]);
      expect(s.pixel(3, 1), <int>[255, 255, 255, 255]);
      s.end();
    });
  });

  group('soft masks', () {
    web.CanvasRenderingContext2D? lastContext;

    OperatorList softMask(
      Map<String, Object?> smask,
      OperatorList maskContent, {
      String fill = '#ff0000',
    }) {
      final group = <String, Object?>{
        'matrix': null,
        'bbox': Float32List.fromList(<double>[0, 0, 12, 8]),
        'smask': smask,
        'isolated': false,
        'knockout': false,
        'needsIsolation': true,
      };
      return OperatorList()
        ..addOp(OPS.save)
        ..addOp(OPS.beginGroup, <Object?>[group])
        ..addOpList(maskContent)
        ..addOp(OPS.endGroup, <Object?>[group])
        ..addOp(OPS.setGState, <Object?>[
          <Object?>[
            <Object?>['SMask', true],
          ],
        ])
        ..addOp(OPS.setFillRGBColor, <Object?>[fill])
        ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 12, 8))
        ..addOp(OPS.restore);
    }

    test('uses the alpha of the mask group', () {
      final s = _Surface.create(12, 8).begin();
      lastContext = s.context;
      s.run(
        softMask(
          <String, Object?>{'subtype': 'Alpha'},
          OperatorList()
            ..addOp(OPS.setGState, <Object?>[
              <Object?>[
                <Object?>['ca', 0.5],
              ],
            ])
            ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 6, 8)),
        ),
      );
      final p = s.pixel(2, 4);
      expect(p[0], 255);
      expect(p[1], inInclusiveRange(126, 129));
      expect(p[2], inInclusiveRange(126, 129));
      expect(s.pixel(9, 4), <int>[255, 255, 255, 255]);
      expect(s.graphics.inSMaskMode, isFalse);
      s.end();
    });

    test('derives the mask from the luminosity', () {
      final s = _Surface.create(12, 8).begin();
      s.run(
        softMask(
          <String, Object?>{'subtype': 'Luminosity'},
          OperatorList()
            ..addOp(OPS.setFillRGBColor, <Object?>['#ffffff'])
            ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 6, 8)),
          fill: '#0000ff',
        ),
      );
      expect(s.pixel(2, 4), <int>[0, 0, 255, 255]);
      expect(s.pixel(9, 4), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('fills the area outside the mask group with the backdrop', () {
      final s = _Surface.create(12, 8).begin();
      s.run(
        softMask(
          <String, Object?>{'subtype': 'Luminosity', 'backdrop': '#ffffff'},
          OperatorList(),
          fill: '#00ff00',
        ),
      );
      expect(s.pixel(4, 4), <int>[0, 255, 0, 255]);
      s.end();
    });

    test('applies the transfer function of the mask', () {
      final s = _Surface.create(12, 8).begin();
      s.run(
        softMask(
          <String, Object?>{
            'subtype': 'Alpha',
            'transferMap': Uint8List.fromList(
              List<int>.generate(256, (i) => 255 - i),
            ),
          },
          OperatorList()..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 6, 8)),
        ),
      );
      // Inverted alpha: the opaque part of the mask hides the content.
      expect(s.pixel(2, 4), <int>[255, 255, 255, 255]);
      expect(s.pixel(9, 4), <int>[255, 0, 0, 255]);
      s.end();
    });

    test('stops mirroring the suspended context when the mask ends', () {
      final s = _Surface.create(12, 8).begin();
      final ctx = s.context;
      s.run(
        softMask(
          <String, Object?>{'subtype': 'Alpha'},
          OperatorList()
            ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 12, 8)),
        ),
      );
      expect(identical(s.graphics.ctx, ctx), isTrue);
      expect(s.graphics.suspendedCtx, isNull);
      s.end();
      expect(lastContext, isNotNull);
    });
  });

  // Port of test/unit/pattern_spec.js: the function-based shadings are
  // converted to meshes, which are then drawn by MeshShadingPattern.
  group('FunctionBasedShading', () {
    List<Object?> createFunctionBasedShading({
      String colorSpace = 'DeviceRGB',
      List<num> domain = const <num>[0, 1, 0, 1],
      List<num> matrix = const <num>[2, 0, 0, 3, 10, 20],
      void Function(
              Float32List src, int srcOffset, Float32List dest, int destOffset)?
          fn,
    }) {
      final dict = Dict();
      dict.set('ShadingType', 1);
      dict.set('ColorSpace', Name.get(colorSpace));
      dict.set('Domain', domain);
      dict.set('Matrix', matrix);
      final function = fn ??
          (Float32List src, int srcOffset, Float32List dest, int destOffset) {
            dest[destOffset] = src[srcOffset];
            dest[destOffset + 1] = src[srcOffset + 1];
            dest[destOffset + 2] = 0;
          };
      dict.set('Function', Dict()..set('FunctionType', 2));

      final shading = Pattern.parseShading(
        dict,
        _FakeXRef(),
        /* res = */ null,
        _FakeFunctionFactory(function),
        GlobalColorSpaceCache(),
        LocalColorSpaceCache(),
      );
      return shading.getIR() as List<Object?>;
    }

    test('must convert Type 1 shading into packed mesh IR', () {
      final ir = createFunctionBasedShading();

      expect(ir[0], 'Mesh');
      expect(ir[1], 1);
      // Vertices are pre-expanded: 3×4 lattice →
      // 6 quads → 12 triangles → 36 vertices
      expect(ir[2], isA<Float32List>());
      expect((ir[2]! as Float32List).length, 72); // 36 vertices × 2 coords
      expect(ir[3], isA<Uint8List>());
      expect((ir[3]! as Uint8List).length, 144); // 36 vertices × 4 bytes
      expect(ir[4], 36); // vertexCount
      expect(ir[5], <num>[10, 20, 12, 23]);
      expect(ir[6], isNull);
      expect(ir[7], isNull);
    });

    test('must sample the upper and right edges half a step inside', () {
      final ir = createFunctionBasedShading(
        colorSpace: 'DeviceGray',
        fn: (src, srcOffset, dest, destOffset) {
          dest[destOffset] =
              src[srcOffset] == 1 || src[srcOffset + 1] == 1 ? 1 : 0;
        },
      );
      final colors = ir[3]! as Uint8List;

      expect(colors.length, 144);
      expect(colors, List<int>.filled(144, 0));
    });

    test('renders the mesh of a function-based shading', () {
      final ir = createFunctionBasedShading(
        matrix: const <num>[20, 0, 0, 20, 0, 0],
        fn: (src, srcOffset, dest, destOffset) {
          dest[destOffset] = 0;
          dest[destOffset + 1] = 0;
          dest[destOffset + 2] = 1;
        },
      );
      final s = _Surface.create(30, 30).begin();
      s.run(OperatorList()..addOp(OPS.shadingFill, <Object?>[ir]));
      expect(s.pixel(10, 10), <int>[0, 0, 255, 255]);
      expect(s.pixel(25, 25), <int>[255, 255, 255, 255]);
      s.end();
    });
  });
}

class _FakeXRef {
  Object? fetchIfRef(Object? obj) => obj;

  Object? fetch(Object? obj) => obj;
}

class _FakeFunctionFactory {
  _FakeFunctionFactory(this.fn);

  final Function fn;

  Function create(Object? fnObj, [bool parseArray = false]) => fn;
}
