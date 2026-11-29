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
import 'package:dart_pdfjs/src/core/stream.dart' as core;
import 'package:dart_pdfjs/src/display/canvas.dart';
import 'package:dart_pdfjs/src/display/pattern_helper.dart';
import 'package:dart_pdfjs/src/display/webgpu.dart';
import 'package:dart_pdfjs/src/display/webgpu_bindings.dart';
import 'package:dart_pdfjs/src/display/webgpu_stub.dart' as stub;
import 'package:dart_pdfjs/src/shared/util.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

class _FakeXRef {
  Object? fetchIfRef(Object? obj) => obj;

  Object? fetch(Object? obj) => obj;
}

class _NoFunctionFactory {
  Function create(Object? fnObj, [bool parseArray = false]) =>
      throw UnsupportedError('No functions in these tests');
}

/// Parses a mesh shading (types 4 and 5) whose data is [bytes], with 8 bits
/// per flag, coordinate and component, and identity-like decode ranges:
/// the coordinates are in 0..255 and the RGB components map 0..255 to 0..1.
List<Object?> _meshIR(int shadingType, List<int> bytes, {int? verticesPerRow}) {
  final dict = Dict();
  dict.set('ShadingType', shadingType);
  dict.set('ColorSpace', Name.get('DeviceRGB'));
  dict.set('BitsPerCoordinate', 8);
  dict.set('BitsPerComponent', 8);
  if (shadingType == 4) {
    dict.set('BitsPerFlag', 8);
  }
  if (verticesPerRow != null) {
    dict.set('VerticesPerRow', verticesPerRow);
  }
  dict.set('Decode', <num>[0, 255, 0, 255, 0, 1, 0, 1, 0, 1]);
  final stream = core.Stream(Uint8List.fromList(bytes), 0, bytes.length, dict);
  final shading = Pattern.parseShading(
    stream,
    _FakeXRef(),
    /* res = */ null,
    _NoFunctionFactory(),
    GlobalColorSpaceCache(),
    LocalColorSpaceCache(),
  );
  return shading.getIR() as List<Object?>;
}

/// A smooth color for the vertex at ([x], [y]), linear in both coordinates so
/// that the Gouraud interpolation is continuous across the triangles.
List<int> _color(int x, int y) => <int>[x * 4, y * 4, 255 - x * 2];

/// A free-form (type 4) mesh covering 0..60 × 0..60 with [n] × [n] squares,
/// each split in two independent triangles (flag 0).
List<Object?> _triangleMesh({int n = 6}) {
  final step = 60 ~/ n;
  final bytes = <int>[];
  void vertex(int x, int y) {
    bytes
      ..add(0)
      ..add(x)
      ..add(y)
      ..addAll(_color(x, y));
  }

  for (var j = 0; j < n; j++) {
    for (var i = 0; i < n; i++) {
      final x0 = i * step, y0 = j * step;
      final x1 = x0 + step, y1 = y0 + step;
      vertex(x0, y0);
      vertex(x1, y0);
      vertex(x0, y1);
      vertex(x1, y0);
      vertex(x1, y1);
      vertex(x0, y1);
    }
  }
  return _meshIR(4, bytes);
}

/// A lattice-form (type 5) mesh covering 0..60 × 0..60 with [n] × [n]
/// vertices.
List<Object?> _latticeMesh({int n = 7}) {
  final step = 60 ~/ (n - 1);
  final bytes = <int>[];
  for (var j = 0; j < n; j++) {
    for (var i = 0; i < n; i++) {
      final x = i * step, y = j * step;
      bytes
        ..add(x)
        ..add(y)
        ..addAll(_color(x, y));
    }
  }
  return _meshIR(5, bytes, verticesPerRow: n);
}

/// Fills a [size] × [size] canvas with the mesh shading [ir] and returns its
/// RGBA pixels.
Uint8ClampedList _renderShading(List<Object?> ir, {int size = 64}) {
  final canvas = web.document.createElement('canvas') as web.HTMLCanvasElement;
  canvas.width = size;
  canvas.height = size;
  final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
  final graphics = CanvasGraphics(context)..beginDrawing();
  graphics.executeOperatorList(
    OperatorList()..addOp(OPS.shadingFill, <Object?>[ir]),
  );
  graphics.endDrawing();
  return context.getImageData(0, 0, size, size).data.toDart;
}

/// Compares the RGB channels of the pixels of [a] and [b] inside the
/// [margin]-pixel inset of the 0..[extent] square (the anti-aliased edges of
/// the shading are rasterized differently by the GPU and the CPU).
({double mean, int max}) _compare(
  Uint8ClampedList a,
  Uint8ClampedList b, {
  int size = 64,
  int extent = 60,
  int margin = 3,
}) {
  var sum = 0, count = 0, max = 0;
  for (var y = margin; y < extent - margin; y++) {
    for (var x = margin; x < extent - margin; x++) {
      final i = (y * size + x) * 4;
      for (var c = 0; c < 3; c++) {
        final d = (a[i + c] - b[i + c]).abs();
        sum += d;
        count++;
        if (d > max) max = d;
      }
    }
  }
  return (mean: sum / count, max: max);
}

void main() {
  group('pure parts', () {
    test('the WGSL source declares the mesh pipeline interface', () {
      expect(meshWGSL, contains('@vertex'));
      expect(meshWGSL, contains('fn vs_main(in : VertexInput)'));
      expect(meshWGSL, contains('@fragment'));
      expect(meshWGSL, contains('fn fs_main(in : VertexOutput)'));
      expect(
        meshWGSL,
        contains('@group(0) @binding(0) var<uniform> u : Uniforms;'),
      );
      expect(meshWGSL, contains('@location(0) position : vec2<f32>'));
      expect(meshWGSL, contains('@location(1) color    : vec4<f32>'));
      // 8 × f32 = 32 bytes, as allocated for the uniform buffer.
      final struct =
          RegExp(r'struct Uniforms \{([^}]*)\}').firstMatch(meshWGSL);
      expect(struct, isNotNull);
      expect(': f32'.allMatches(struct!.group(1)!).length, 8);
    });

    test('packs the uniforms in the order of the WGSL struct', () {
      final data = meshUniformData(
        const MeshTransformContext(
          offsetX: -10,
          offsetY: -20,
          scaleX: 0.5,
          scaleY: 2,
        ),
        104,
        54,
        2,
      );
      expect(data.lengthInBytes, 32);
      expect(data, <double>[-10, -20, 0.5, 2, 104, 54, 2, 0]);
    });

    test('maps content-space vertices to NDC like vs_main', () {
      const context = MeshTransformContext(
        offsetX: -10,
        offsetY: -20,
        scaleX: 2,
        scaleY: 2,
      );
      // The bounds origin lands right after the border, at the top-left.
      final origin = meshVertexToNDC(10, 20, context, 24, 14, 2);
      expect(origin.x, closeTo(2 / 24 * 2 - 1, 1e-12));
      expect(origin.y, closeTo(1 - 2 / 14 * 2, 1e-12));
      // The opposite corner of a 10 × 5 content box (20 × 10 pixels).
      final corner = meshVertexToNDC(20, 25, context, 24, 14, 2);
      expect(corner.x, closeTo(22 / 24 * 2 - 1, 1e-12));
      expect(corner.y, closeTo(1 - 12 / 14 * 2, 1e-12));
      // The padded canvas corners are the NDC corners.
      final topLeft = meshVertexToNDC(9, 19, context, 24, 14, 2);
      expect(topLeft.x, closeTo(-1, 1e-12));
      expect(topLeft.y, closeTo(1, 1e-12));
    });

    test('computes the clear color', () {
      expect(meshClearColor(null), (r: 0.0, g: 0.0, b: 0.0, a: 0.0));
      final c = meshClearColor(<int>[255, 0, 51]);
      expect(c.r, 1);
      expect(c.g, 0);
      expect(c.b, closeTo(0.2, 1e-12));
      expect(c.a, 1);
    });

    test('packs the vertices and colors of a triangle mesh (type 4)', () {
      // Two independent triangles (flag 0).
      final ir = _meshIR(4, <int>[
        0, 0, 0, 255, 0, 0, //
        0, 10, 0, 0, 255, 0, //
        0, 0, 10, 0, 0, 255, //
        0, 10, 0, 0, 255, 0, //
        0, 0, 10, 0, 0, 255, //
        0, 10, 10, 255, 255, 255,
      ]);
      expect(ir[0], 'Mesh');
      expect(ir[1], 4);
      final pos = ir[2]! as Float32List;
      final col = ir[3]! as Uint8List;
      expect(ir[4], 6);
      expect(pos, <double>[0, 0, 10, 0, 0, 10, 10, 0, 0, 10, 10, 10]);
      // Stride 4 (RGB + 1 padding byte).
      expect(col, <int>[
        255, 0, 0, 0, 0, 255, 0, 0, 0, 0, 255, 0, //
        0, 255, 0, 0, 0, 0, 255, 0, 255, 255, 255, 0,
      ]);
      expect(ir[5], <num>[0, 0, 10, 10]);
    });

    test(
      'shares the previous vertices with the flags 1 and 2 (type 4)',
      () {
        // A triangle (flag 0), one sharing its last two vertices (flag 1),
        // then one sharing the first and last vertices of the previous one
        // (flag 2).
        final ir = _meshIR(4, <int>[
          0, 0, 0, 1, 0, 0, //
          0, 10, 0, 2, 0, 0, //
          0, 0, 10, 3, 0, 0, //
          1, 10, 10, 4, 0, 0, //
          2, 20, 20, 5, 0, 0,
        ]);
        expect(ir[4], 9);
        final col = ir[3]! as Uint8List;
        // pdf.js: `ps.push(ps.at(-2), ps.at(-1))` and
        // `ps.push(ps.at(-3), ps.at(-1))`.
        expect(<int>[
          for (var i = 0; i < 9; i++) col[i * 4]
        ], <int>[
          1, 2, 3, //
          2, 3, 4, //
          2, 4, 5,
        ]);
      },
    );

    test('expands a lattice (type 5) into triangles', () {
      // 3 × 2 vertices → 2 quads → 4 triangles → 12 vertices.
      final ir = _meshIR(
        5,
        <int>[
          0, 0, 1, 0, 0, 10, 0, 2, 0, 0, 20, 0, 3, 0, 0, //
          0, 10, 4, 0, 0, 10, 10, 5, 0, 0, 20, 10, 6, 0, 0,
        ],
        verticesPerRow: 3,
      );
      expect(ir[4], 12);
      final pos = ir[2]! as Float32List;
      final col = ir[3]! as Uint8List;
      expect(pos.length, 24);
      expect(col.length, 48);
      // q, q + 1, q + vpr, q + vpr + 1, q + 1, q + vpr.
      expect(<int>[
        for (var i = 0; i < 12; i++) col[i * 4]
      ], <int>[
        1, 2, 4, 5, 2, 4, //
        2, 3, 5, 6, 3, 5,
      ]);
      expect(pos.sublist(0, 12),
          <double>[0, 0, 10, 0, 0, 10, 10, 10, 10, 0, 0, 10]);
    });

    test('accepts untyped vertex streams', () {
      final pattern = MeshShadingPattern(<Object?>[
        'Mesh',
        4,
        <num>[0, 0, 20, 0, 0, 20],
        <int>[0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0],
        3,
        <num>[0, 0, 20, 20],
        null,
        null,
      ]);
      expect(pattern.isModifyingCurrentTransform(), isTrue);
    });

    test('the stub never reports a GPU', () async {
      expect(await stub.initGPU(), isFalse);
      expect(stub.isGPUReady(), isFalse);
      stub.loadMeshShader();
    });
  });

  group('GPU rendering', () {
    // The CPU references are rendered before the GPU initialization: once a
    // device is acquired, the large meshes go through the GPU path.
    late final Uint8ClampedList cpuTriangles;
    late final Uint8ClampedList cpuLattice;
    late final bool hasGPU;
    late final String skipReason;

    setUpAll(() async {
      final triangles = _triangleMesh();
      final lattice = _latticeMesh();
      expect(triangles[4] as int,
          greaterThan(MeshShadingPattern.gpuMinVertexCount));
      expect(
          lattice[4] as int, greaterThan(MeshShadingPattern.gpuMinVertexCount));
      expect(isGPUReady(), isFalse);
      cpuTriangles = _renderShading(triangles);
      cpuLattice = _renderShading(lattice);

      final gpu = navigatorGPU;
      if (gpu == null) {
        hasGPU = false;
        skipReason = 'navigator.gpu is not available in this browser '
            '(WebGPU disabled, e.g. in headless Chrome)';
        return;
      }
      GPUAdapter? adapter;
      try {
        adapter = await gpu.requestAdapter().toDart;
      } catch (_) {
        adapter = null;
      }
      if (adapter == null) {
        hasGPU = false;
        skipReason = 'navigator.gpu.requestAdapter() returned no adapter '
            '(no WebGPU-capable GPU in this browser)';
        return;
      }
      hasGPU = await initGPU();
      skipReason = hasGPU ? '' : 'GPUAdapter.requestDevice() failed';
    });

    test('the CPU path renders the meshes', () {
      // The color of the vertex (30, 30) is (120, 120, 195).
      final i = (30 * 64 + 30) * 4;
      expect(cpuTriangles[i + 3], 255);
      expect(cpuTriangles[i], closeTo(120, 8));
      expect(cpuTriangles[i + 1], closeTo(120, 8));
      expect(cpuTriangles[i + 2], closeTo(195, 8));
      expect(cpuLattice[i], closeTo(120, 8));
      expect(cpuLattice[i + 1], closeTo(120, 8));
    });

    test('initGPU is idempotent', () async {
      if (!hasGPU) {
        markTestSkipped(skipReason);
        return;
      }
      expect(identical(initGPU(), initGPU()), isTrue);
      expect(await initGPU(), isTrue);
      expect(isGPUReady(), isTrue);
      loadMeshShader();
    });

    test('renders a Gouraud triangle mesh (type 4) like the CPU', () {
      if (!hasGPU) {
        markTestSkipped(skipReason);
        return;
      }
      expect(isGPUReady(), isTrue);
      final gpuPixels = _renderShading(_triangleMesh());
      final diff = _compare(gpuPixels, cpuTriangles);
      printOnFailure('type 4 GPU/CPU difference: $diff');
      expect(diff.mean, lessThan(3), reason: 'mean RGB difference');
      expect(diff.max, lessThan(12), reason: 'max RGB difference');
    });

    test('renders a lattice (type 5) like the CPU', () {
      if (!hasGPU) {
        markTestSkipped(skipReason);
        return;
      }
      expect(isGPUReady(), isTrue);
      final gpuPixels = _renderShading(_latticeMesh());
      final diff = _compare(gpuPixels, cpuLattice);
      printOnFailure('type 5 GPU/CPU difference: $diff');
      expect(diff.mean, lessThan(3), reason: 'mean RGB difference');
      expect(diff.max, lessThan(12), reason: 'max RGB difference');
    });

    test('drawMeshWithGPU clears to the background or transparency', () {
      if (!hasGPU) {
        markTestSkipped(skipReason);
        return;
      }
      // One red triangle covering the lower-left half of a 10 × 10 box.
      final pos = Float32List.fromList(<double>[0, 0, 0, 10, 10, 10]);
      final col = Uint8List.fromList(<int>[
        255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, //
      ]);
      const context = MeshTransformContext(
        offsetX: 0,
        offsetY: 0,
        scaleX: 1,
        scaleY: 1,
      );

      List<int> pixels(List<int>? background, int x, int y) {
        final bitmap =
            drawMeshWithGPU(pos, col, 3, context, background, 14, 14, 2);
        expect(bitmap.width, 14);
        expect(bitmap.height, 14);
        final canvas =
            web.document.createElement('canvas') as web.HTMLCanvasElement;
        canvas.width = 14;
        canvas.height = 14;
        final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;
        ctx.drawImage(bitmap, 0, 0);
        return ctx.getImageData(x, y, 1, 1).data.toDart;
      }

      // Inside the triangle (y grows downwards).
      expect(pixels(null, 4, 10), <int>[255, 0, 0, 255]);
      // Outside: transparent without background, opaque with it.
      expect(pixels(null, 10, 4)[3], 0);
      expect(pixels(null, 0, 0)[3], 0);
      expect(pixels(<int>[0, 0, 255], 10, 4), <int>[0, 0, 255, 255]);
      // An empty mesh only clears.
      final empty = drawMeshWithGPU(
        Float32List(0),
        Uint8List(0),
        0,
        context,
        null,
        4,
        4,
        2,
      );
      expect(empty.width, 4);
    });
  });
}
