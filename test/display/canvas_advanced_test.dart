// Copyright 2026. Apache License 2.0.

@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_pdfjs/src/core/fonts.dart' show Glyph;
import 'package:dart_pdfjs/src/core/operator_list.dart';
import 'package:dart_pdfjs/src/display/canvas.dart';
import 'package:dart_pdfjs/src/display/font_face_object.dart';
import 'package:dart_pdfjs/src/display/optional_content_config.dart';
import 'package:dart_pdfjs/src/display/pdf_objects.dart';
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

class _Surface {
  final web.HTMLCanvasElement canvas;
  final web.CanvasRenderingContext2D context;
  final CanvasGraphics graphics;

  _Surface._(this.canvas, this.context, this.graphics);

  factory _Surface.create(
    int width,
    int height, {
    PDFObjects? commonObjs,
    PDFObjects? objs,
    OptionalContentConfig? optionalContentConfig,
    Map<String, web.HTMLCanvasElement>? annotationCanvasMap,
  }) {
    final canvas =
        web.document.createElement('canvas') as web.HTMLCanvasElement;
    canvas.width = width;
    canvas.height = height;
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    return _Surface._(
      canvas,
      context,
      CanvasGraphics(
        context,
        commonObjs: commonObjs,
        objs: objs,
        optionalContentConfig: optionalContentConfig,
        annotationCanvasMap: annotationCanvasMap,
      ),
    );
  }

  _Surface begin([String background = '#ffffff']) {
    graphics.beginDrawing(background: background);
    return this;
  }

  void end() => graphics.endDrawing();

  void run(OperatorList list) => graphics.executeOperatorList(list);

  List<int> pixel(int x, int y) {
    final p = context.getImageData(x, y, 1, 1).data.toDart;
    return <int>[p[0], p[1], p[2], p[3]];
  }

  bool hasInk() {
    final data =
        context.getImageData(0, 0, canvas.width, canvas.height).data.toDart;
    for (var i = 0; i < data.length; i += 4) {
      if (data[i] < 240 || data[i + 1] < 240 || data[i + 2] < 240) {
        return true;
      }
    }
    return false;
  }
}

Float32List _rectOps(double x, double y, double w, double h) =>
    Float32List.fromList(<double>[
      DrawOPS.moveTo.toDouble(), x, y, //
      DrawOPS.lineTo.toDouble(), x + w, y, //
      DrawOPS.lineTo.toDouble(), x + w, y + h, //
      DrawOPS.lineTo.toDouble(), x, y + h, //
      DrawOPS.closePath.toDouble(),
    ]);

List<Object?> _rect(int op, double x, double y, double w, double h) =>
    <Object?>[
      op,
      <Object?>[_rectOps(x, y, w, h)],
      Float32List.fromList(<double>[x, y, x + w, y + h]),
    ];

Map<String, Object?> _group({
  List<num>? bbox,
  List<num>? matrix,
  bool isolated = true,
  bool needsIsolation = true,
  Map<String, Object?>? smask,
}) =>
    <String, Object?>{
      'matrix': matrix,
      'bbox': bbox == null
          ? null
          : Float32List.fromList(bbox.map((v) => v.toDouble()).toList()),
      'smask': smask,
      'isolated': isolated,
      'knockout': false,
      'needsIsolation': needsIsolation,
    };

Glyph _glyph(String char, {num width = 1000, Object? operatorListId}) => Glyph(
      char.codeUnitAt(0),
      char,
      char,
      null,
      width,
      null,
      operatorListId,
      false,
      true,
    );

void main() {
  group('transparency groups', () {
    test('isolates drawing until the group ends', () {
      final s = _Surface.create(20, 20).begin();
      s.graphics.beginGroup(0, _group(bbox: <num>[2, 2, 12, 12]));
      s.run(
        OperatorList()
          ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 20, 20)),
      );

      expect(s.pixel(5, 5), <int>[255, 255, 255, 255]);
      s.graphics.endGroup(0, _group(bbox: <num>[2, 2, 12, 12]));
      expect(s.pixel(5, 5), <int>[255, 0, 0, 255]);
      // The bounding box clips the group.
      expect(s.pixel(15, 15), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('composites with the alpha of the enclosing graphics state', () {
      final s = _Surface.create(12, 12).begin();
      final group = _group(bbox: <num>[0, 0, 12, 12]);
      s.run(
        OperatorList()
          ..addOp(OPS.setGState, <Object?>[
            <Object?>[
              <Object?>['ca', 0.5],
            ],
          ])
          ..addOp(OPS.beginGroup, <Object?>[group])
          ..addOp(OPS.setFillRGBColor, <Object?>['#0000ff'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 12, 12))
          // The group content itself is painted opaque.
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 12, 12))
          ..addOp(OPS.endGroup, <Object?>[group]),
      );

      final p = s.pixel(5, 5);
      expect(p[0], inInclusiveRange(126, 129));
      expect(p[1], inInclusiveRange(126, 129));
      expect(p[2], 255);
      s.end();
    });

    test('draws a group without isolation directly, clipped to its bbox', () {
      final s = _Surface.create(20, 20).begin();
      final group = _group(bbox: <num>[0, 0, 10, 10], needsIsolation: false);
      s.run(
        OperatorList()
          ..addOp(OPS.beginGroup, <Object?>[group])
          ..addOp(OPS.setFillRGBColor, <Object?>['#00ff00'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 20, 20)),
      );
      // No intermediate canvas: the content is already visible.
      expect(s.pixel(5, 5), <int>[0, 255, 0, 255]);
      expect(s.pixel(15, 15), <int>[255, 255, 255, 255]);
      s.run(OperatorList()..addOp(OPS.endGroup, <Object?>[group]));
      expect(s.graphics.groupStack, isEmpty);
      s.end();
    });

    test('supports nested groups and group matrices', () {
      final s = _Surface.create(20, 20).begin();
      final outer = _group(bbox: <num>[0, 0, 20, 20]);
      final inner = _group(
        bbox: <num>[0, 0, 5, 5],
        matrix: <num>[2, 0, 0, 2, 5, 5],
      );
      s.run(
        OperatorList()
          ..addOp(OPS.beginGroup, <Object?>[outer])
          ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 20, 20))
          ..addOp(OPS.setGState, <Object?>[
            <Object?>[
              <Object?>['ca', 0.5],
            ],
          ])
          ..addOp(OPS.beginGroup, <Object?>[inner])
          ..addOp(OPS.transform, <Object?>[2, 0, 0, 2, 5, 5])
          ..addOp(OPS.setFillRGBColor, <Object?>['#0000ff'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, -10, -10, 40, 40))
          ..addOp(OPS.endGroup, <Object?>[inner])
          ..addOp(OPS.endGroup, <Object?>[outer]),
      );

      expect(s.pixel(2, 2), <int>[255, 0, 0, 255]);
      final mixed = s.pixel(8, 8);
      expect(mixed[0], inInclusiveRange(126, 129));
      expect(mixed[2], inInclusiveRange(126, 129));
      // Outside of the inner bbox ([5, 15] in device space).
      expect(s.pixel(17, 17), <int>[255, 0, 0, 255]);
      s.end();
    });
  });

  group('form XObjects', () {
    test('apply the matrix, clip to the bbox and set the base transform', () {
      final s = _Surface.create(20, 20).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.paintFormXObjectBegin, <Object?>[
            Float32List.fromList(<double>[1, 0, 0, 1, 4, 4]),
            Float32List.fromList(<double>[0, 0, 6, 6]),
          ]),
      );
      expect(s.graphics.baseTransform, <double>[1, 0, 0, 1, 4, 4]);
      s.run(
        OperatorList()
          ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 20, 20))
          ..addOp(OPS.paintFormXObjectEnd),
      );

      expect(s.pixel(6, 6), <int>[255, 0, 0, 255]);
      expect(s.pixel(2, 2), <int>[255, 255, 255, 255]);
      expect(s.pixel(12, 12), <int>[255, 255, 255, 255]);
      expect(s.graphics.baseTransform, <double>[1, 0, 0, 1, 0, 0]);
      s.end();
    });
  });

  group('annotation boundaries', () {
    test('clips an appearance to its annotation rectangle', () {
      final s = _Surface.create(24, 24).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.beginAnnotation, <Object?>[
            'annotation-1',
            <num>[4, 4, 12, 12],
            <num>[1, 0, 0, 1, 0, 0],
            <num>[1, 0, 0, 1, 0, 0],
            false,
          ])
          ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 20, 20))
          ..addOp(OPS.endAnnotation),
      );

      expect(s.pixel(7, 7), <int>[255, 0, 0, 255]);
      expect(s.pixel(2, 2), <int>[255, 255, 255, 255]);
      expect(s.pixel(15, 15), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('restores the initial state at the annotation boundary', () {
      final s = _Surface.create(24, 24).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.transform, <Object?>[1, 0, 0, 1, 50, 50])
          ..addOp(OPS.setFillRGBColor, <Object?>['#00ff00'])
          ..addOp(OPS.beginAnnotation, <Object?>[
            'annotation-2',
            <num>[10, 10, 15, 15],
            <num>[1, 0, 0, 1, 10, 10],
            <num>[1, 0, 0, 1, 0, 0],
            false,
          ])
          // The fill color was reset to black.
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 5, 5))
          ..addOp(OPS.endAnnotation),
      );

      expect(s.pixel(12, 12), <int>[0, 0, 0, 255]);
      expect(s.pixel(2, 2), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('paints annotations with their own canvas separately', () {
      final canvases = <String, web.HTMLCanvasElement>{};
      final s = _Surface.create(24, 24, annotationCanvasMap: canvases).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.beginAnnotation, <Object?>[
            'annotation-3',
            <num>[4, 4, 12, 12],
            <num>[1, 0, 0, 1, 4, 4],
            <num>[1, 0, 0, 1, 0, 0],
            true,
          ])
          ..addOp(OPS.setFillRGBColor, <Object?>['#0000ff'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 8, 8))
          ..addOp(OPS.endAnnotation),
      );

      final own = canvases['annotation-3']!;
      expect(own.width, 8);
      expect(own.height, 8);
      final ctx = own.getContext('2d')! as web.CanvasRenderingContext2D;
      final p = ctx.getImageData(4, 4, 1, 1).data.toDart;
      expect(<int>[p[0], p[1], p[2], p[3]], <int>[0, 0, 255, 255]);
      // Nothing was painted on the page canvas.
      expect(s.pixel(7, 7), <int>[255, 255, 255, 255]);
      s.end();
    });
  });

  group('image masks', () {
    test('uses one-bit samples as a stencil of the fill color', () {
      final s = _Surface.create(16, 8).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
          ..addOp(OPS.transform, <Object?>[16, 0, 0, 8, 0, 0])
          ..addOp(OPS.paintImageMaskXObject, <Object?>[
            <String, Object?>{
              'data': Uint8List.fromList(<int>[0x55]),
              'width': 8,
              'height': 1,
              'interpolate': false,
              'count': 1,
            },
          ]),
      );

      // The decode array was applied by the worker: 0 means painted.
      expect(s.pixel(1, 3), <int>[255, 0, 0, 255]);
      expect(s.pixel(3, 3), <int>[255, 255, 255, 255]);
      expect(s.pixel(5, 3), <int>[255, 0, 0, 255]);
      s.end();
    });

    test('resolves the mask data sent as an object', () {
      final objs = PDFObjects()
        ..resolve('mask_p0_1', <String, Object?>{
          'data': Uint8List.fromList(<int>[0x0f]),
          'width': 8,
          'height': 1,
          'interpolate': false,
        });
      final s = _Surface.create(16, 8, objs: objs).begin();
      final list = OperatorList()
        ..addOp(OPS.setFillRGBColor, <Object?>['#0000ff'])
        ..addOp(OPS.transform, <Object?>[16, 0, 0, 8, 0, 0]);
      // A mask used several times is cached.
      for (var i = 0; i < 2; i++) {
        list.addOp(OPS.paintImageMaskXObject, <Object?>[
          <String, Object?>{
            'data': 'mask_p0_1',
            'width': 8,
            'height': 1,
            'interpolate': false,
            'count': 2,
          },
        ]);
      }
      s.run(list);

      expect(s.pixel(3, 3), <int>[0, 0, 255, 255]);
      expect(s.pixel(12, 3), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('repeats a stencil at all supplied positions', () {
      final s = _Surface.create(20, 10).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setFillRGBColor, <Object?>['#00ff00'])
          ..addOp(OPS.paintImageMaskXObjectRepeat, <Object?>[
            <String, Object?>{
              'data': Uint8List.fromList(<int>[0x00]),
              'width': 1,
              'height': 1,
              'count': 1,
            },
            4,
            0,
            0,
            4,
            Float32List.fromList(<double>[1, 5, 10, 5]),
          ]),
      );

      expect(s.pixel(2, 7), <int>[0, 255, 0, 255]);
      expect(s.pixel(11, 7), <int>[0, 255, 0, 255]);
      expect(s.pixel(7, 7), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('paints a transformed mask group', () {
      final s = _Surface.create(16, 16).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setFillRGBColor, <Object?>['#ff00ff'])
          ..addOp(OPS.paintImageMaskXObjectGroup, <Object?>[
            <Object?>[
              <String, Object?>{
                'data': Uint8List.fromList(<int>[0x00]),
                'width': 1,
                'height': 1,
                'interpolate': false,
                'count': 1,
                'transform': <num>[5, 0, 0, 5, 3, 8],
              },
            ],
          ]),
      );
      expect(s.pixel(4, 10), <int>[255, 0, 255, 255]);
      expect(s.pixel(10, 10), <int>[255, 255, 255, 255]);
      s.end();
    });

    test('paints a solid color image mask in the unit square', () {
      final s = _Surface.create(8, 8).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
          ..addOp(OPS.transform, <Object?>[4, 0, 0, 4, 0, 0])
          ..addOp(OPS.paintSolidColorImageMask),
      );
      expect(s.pixel(2, 2), <int>[255, 0, 0, 255]);
      expect(s.pixel(6, 6), <int>[255, 255, 255, 255]);
      s.end();
    });
  });

  group('glyph paths and text rendering modes', () {
    // A font whose glyphs are rendered from their outlines ("FontPath"
    // objects): the square glyph covers the em box.
    PDFObjects pathFont() => PDFObjects()
      ..resolve(
        'g_d0_f2',
        FontFaceObject(<String, dynamic>{
          'buffer': <String, dynamic>{
            'loadedName': 'g_d0_f2',
            'fallbackName': 'sans-serif',
            'fontMatrix': fontIdentityMatrix,
            'disableFontFace': true,
            'fontExtraProperties': false,
            'missingFile': false,
          },
        }),
      )
      ..resolve(
        'g_d0_f2_path_A',
        Float32List.fromList(<double>[
          DrawOPS.moveTo.toDouble(), 0, 0, //
          DrawOPS.lineTo.toDouble(), 1, 0, //
          DrawOPS.lineTo.toDouble(), 1, 1, //
          DrawOPS.lineTo.toDouble(), 0, 1, //
          DrawOPS.closePath.toDouble(),
        ]).buffer,
      );

    OperatorList text(int mode, {String fill = '#ff0000'}) => OperatorList()
      ..addOp(OPS.setFillRGBColor, <Object?>[fill])
      ..addOp(OPS.setStrokeRGBColor, <Object?>['#0000ff'])
      ..addOp(OPS.beginText)
      ..addOp(OPS.setFont, <Object?>['g_d0_f2', 10])
      ..addOp(OPS.setTextRenderingMode, <Object?>[mode])
      ..addOp(
        OPS.setTextMatrix,
        <Object?>[
          Float32List.fromList(<double>[1, 0, 0, 1, 5, 5]),
        ],
      )
      ..addOp(OPS.showText, <Object?>[
        <Object?>[_glyph('A')],
      ])
      ..addOp(OPS.endText);

    test('fill mode paints the glyph outline', () {
      final s = _Surface.create(20, 20, commonObjs: pathFont()).begin();
      s.run(text(TextRenderingMode.fill));
      expect(s.pixel(10, 10), <int>[255, 0, 0, 255]);
      expect(s.pixel(2, 2), <int>[255, 255, 255, 255]);
      expect(s.graphics.current.x, closeTo(10, 1e-9));
      s.end();
    });

    test('stroke mode paints the outline only', () {
      final s = _Surface.create(20, 20, commonObjs: pathFont()).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setLineWidth, <Object?>[2])
          ..addOpList(text(TextRenderingMode.stroke)),
      );
      expect(s.pixel(10, 10), <int>[255, 255, 255, 255]);
      expect(s.pixel(5, 10)[2], greaterThan(200));
      s.end();
    });

    test('invisible mode advances without painting', () {
      final s = _Surface.create(20, 20, commonObjs: pathFont()).begin();
      s.run(text(TextRenderingMode.invisible));
      expect(s.hasInk(), isFalse);
      expect(s.graphics.current.x, closeTo(10, 1e-9));
      s.end();
    });

    test('add-to-path modes clip to the glyphs at endText', () {
      final s = _Surface.create(20, 20, commonObjs: pathFont()).begin();
      s.run(
        OperatorList()
          ..addOpList(text(TextRenderingMode.addToPath))
          ..addOp(OPS.setFillRGBColor, <Object?>['#00ff00'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 20, 20)),
      );
      expect(s.pixel(10, 10), <int>[0, 255, 0, 255]);
      expect(s.pixel(2, 2), <int>[255, 255, 255, 255]);
      expect(s.pixel(17, 17), <int>[255, 255, 255, 255]);
      s.end();
    });
  });

  group('Type3 fonts', () {
    PDFObjects type3Font() => PDFObjects()
      ..resolve(
        'g_d0_f3',
        FontFaceObject(<String, dynamic>{
          'buffer': <String, dynamic>{
            'loadedName': 'g_d0_f3',
            'fontMatrix': fontIdentityMatrix,
            'isType3Font': true,
            'disableFontFace': false,
            'fontExtraProperties': false,
          },
          'charProcOperatorList': <String, dynamic>{
            'square': (OperatorList()
                  ..addOp(OPS.setCharWidthAndBounds, <Object?>[
                    1000,
                    0,
                    0,
                    0,
                    500,
                    1000,
                  ])
                  ..addOp(
                    OPS.constructPath,
                    _rect(OPS.fill, 0, 0, 1000, 1000),
                  ))
                .getIR(),
            'bar': (OperatorList()
                  ..addOp(OPS.setCharWidth, <Object?>[500, 0])
                  ..addOp(
                    OPS.constructPath,
                    _rect(OPS.fill, 0, 0, 500, 1000),
                  ))
                .getIR(),
          },
        }),
      );

    test('executes the glyph procedures with the font matrix', () {
      final s = _Surface.create(40, 20, commonObjs: type3Font()).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.setFillRGBColor, <Object?>['#0000ff'])
          ..addOp(OPS.beginText)
          ..addOp(OPS.setFont, <Object?>['g_d0_f3', 10])
          ..addOp(
            OPS.setTextMatrix,
            <Object?>[
              Float32List.fromList(<double>[1, 0, 0, 1, 2, 5]),
            ],
          )
          ..addOp(OPS.showText, <Object?>[
            <Object?>[
              _glyph('a', operatorListId: 'square'),
              _glyph('b', width: 500, operatorListId: 'bar'),
              _glyph('c', operatorListId: 'missing'),
            ],
          ])
          ..addOp(OPS.endText),
      );

      // d1 clips the first glyph to its bounding box [0, 0, 500, 1000].
      expect(s.pixel(4, 10), <int>[0, 0, 255, 255]);
      expect(s.pixel(9, 10), <int>[255, 255, 255, 255]);
      // The second glyph starts after the width of the first one.
      expect(s.pixel(13, 10), <int>[0, 0, 255, 255]);
      expect(s.graphics.current.x, closeTo(25, 1e-9));
      s.end();
    });
  });

  group('marked content', () {
    test('hides optional content that is not visible', () {
      final config = OptionalContentConfig(<String, dynamic>{
        'groups': <Object?>[
          <String, dynamic>{'id': '10R', 'name': 'Layer'},
        ],
        'off': <Object?>['10R'],
      });
      final s = _Surface.create(20, 20, optionalContentConfig: config).begin();
      s.run(
        OperatorList()
          ..addOp(OPS.beginMarkedContentProps, <Object?>[
            'OC',
            <String, dynamic>{'type': 'OCG', 'id': '10R'},
          ])
          ..addOp(OPS.setFillRGBColor, <Object?>['#ff0000'])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 0, 0, 10, 20))
          ..addOp(OPS.endMarkedContent)
          ..addOp(OPS.beginMarkedContentProps, <Object?>['Span', 3])
          ..addOp(OPS.constructPath, _rect(OPS.fill, 10, 0, 10, 20))
          ..addOp(OPS.endMarkedContent),
      );

      expect(s.pixel(5, 5), <int>[255, 255, 255, 255]);
      expect(s.pixel(15, 5), <int>[255, 0, 0, 255]);
      expect(s.graphics.contentVisible, isTrue);
      s.end();
    });
  });
}
