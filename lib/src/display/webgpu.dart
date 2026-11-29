// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Port of pdf.js `display/webgpu.js`: rasterization of the Gouraud-shaded
/// triangle meshes of the mesh shadings (types 4 to 7, and type 1 converted
/// to a lattice by the worker) with WebGPU.
///
/// The WebGPU API is accessed through the `dart:js_interop` bindings of
/// `webgpu_bindings.dart`. On platforms without `dart:js_interop`, import
/// `webgpu_stub.dart` instead (it reports that no GPU is available).
library;

import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'webgpu_bindings.dart';

/// WGSL shader for Gouraud-shaded triangle mesh rasterization.
/// Vertices arrive in PDF content-space coordinates; the vertex shader
/// applies the affine transform supplied via a uniform buffer to map them
/// to NDC (X: -1..1 left→right, Y: -1..1 bottom→top).
/// Colors are delivered as unorm8x4 (r,g,b,_) and passed through as-is.
const String meshWGSL = /* wgsl */ '''
struct Uniforms {
  offsetX      : f32,
  offsetY      : f32,
  scaleX       : f32,
  scaleY       : f32,
  paddedWidth  : f32,
  paddedHeight : f32,
  borderSize   : f32,
  _pad         : f32,
};

@group(0) @binding(0) var<uniform> u : Uniforms;

struct VertexInput {
  @location(0) position : vec2<f32>,
  @location(1) color    : vec4<f32>,
};

struct VertexOutput {
  @builtin(position) position : vec4<f32>,
  @location(0)       color    : vec3<f32>,
};

@vertex
fn vs_main(in : VertexInput) -> VertexOutput {
  var out : VertexOutput;
  let cx = (in.position.x + u.offsetX) * u.scaleX;
  let cy = (in.position.y + u.offsetY) * u.scaleY;
  out.position = vec4<f32>(
    ((cx + u.borderSize) / u.paddedWidth) * 2.0 - 1.0,
    1.0 - ((cy + u.borderSize) / u.paddedHeight) * 2.0,
    0.0,
    1.0
  );
  out.color = in.color.rgb;
  return out;
}

@fragment
fn fs_main(in : VertexOutput) -> @location(0) vec4<f32> {
  return vec4<f32>(in.color, 1.0);
}
''';

/// The affine transform mapping PDF content-space mesh coordinates to the
/// pixels of the (unpadded) render target: `(p + offset) * scale`.
///
/// It's the `context` argument (`offsetX`/`offsetY`/`scaleX`/`scaleY`) of
/// pdf.js' `drawMeshWithGPU`.
class MeshTransformContext {
  const MeshTransformContext({
    required this.offsetX,
    required this.offsetY,
    required this.scaleX,
    required this.scaleY,
  });

  final double offsetX;
  final double offsetY;
  final double scaleX;
  final double scaleY;
}

/// Contents of the uniform buffer of [meshWGSL] (the `Uniforms` struct):
/// 8 × float32 = 32 bytes.
Float32List meshUniformData(
  MeshTransformContext context,
  int paddedWidth,
  int paddedHeight,
  int borderSize,
) {
  return Float32List.fromList(<double>[
    context.offsetX,
    context.offsetY,
    context.scaleX,
    context.scaleY,
    paddedWidth.toDouble(),
    paddedHeight.toDouble(),
    borderSize.toDouble(),
    0, // padding to 32 bytes
  ]);
}

/// The CPU equivalent of the `vs_main` position transform of [meshWGSL]:
/// maps the PDF content-space point ([x], [y]) to normalized device
/// coordinates (X: -1..1 left→right, Y: -1..1 bottom→top).
({double x, double y}) meshVertexToNDC(
  double x,
  double y,
  MeshTransformContext context,
  int paddedWidth,
  int paddedHeight,
  int borderSize,
) {
  final cx = (x + context.offsetX) * context.scaleX;
  final cy = (y + context.offsetY) * context.scaleY;
  return (
    x: ((cx + borderSize) / paddedWidth) * 2.0 - 1.0,
    y: 1.0 - ((cy + borderSize) / paddedHeight) * 2.0,
  );
}

/// The clear color of the render pass: the opaque [backgroundColor]
/// (`[r, g, b]` in 0..255) or transparent black when it's `null`.
({double r, double g, double b, double a}) meshClearColor(
  List<int>? backgroundColor,
) {
  return backgroundColor != null
      ? (
          r: backgroundColor[0] / 255,
          g: backgroundColor[1] / 255,
          b: backgroundColor[2] / 255,
          a: 1,
        )
      : (r: 0, g: 0, b: 0, a: 0);
}

class _WebGPU {
  Future<bool>? _initPromise;

  GPUDevice? _device;

  GPURenderPipeline? _meshPipeline;

  // Format chosen to match the OffscreenCanvas swapchain on this device.
  String? _preferredFormat;

  Future<bool> _initGPU() async {
    final gpu = navigatorGPU;
    if (gpu == null) {
      return false;
    }
    try {
      final adapter = await gpu.requestAdapter().toDart;
      if (adapter == null) {
        return false;
      }
      _preferredFormat = gpu.getPreferredCanvasFormat();
      _device = await adapter.requestDevice().toDart;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Start GPU initialization.
  /// Completes with `true` when a GPU device is available.
  Future<bool> init() {
    return _initPromise ??= _initGPU();
  }

  bool get isReady => _device != null;

  /// Compile (and cache) the Gouraud-mesh pipeline.
  void loadMeshShader() {
    final device = _device;
    if (device == null || _meshPipeline != null) {
      return;
    }
    final shaderModule = device.createShaderModule(
      GPUShaderModuleDescriptor(code: meshWGSL),
    );
    _meshPipeline = device.createRenderPipeline(
      GPURenderPipelineDescriptor(
        layout: gpuAutoLayout,
        vertex: GPUVertexState(
          module: shaderModule,
          entryPoint: 'vs_main',
          buffers: <GPUVertexBufferLayout>[
            // Buffer 0: PDF content-space coords, 2 × float32 per vertex.
            GPUVertexBufferLayout(
              arrayStride: 2 * 4,
              attributes: <GPUVertexAttribute>[
                GPUVertexAttribute(
                  shaderLocation: 0,
                  offset: 0,
                  format: 'float32x2',
                ),
              ].toJS,
            ),
            // Buffer 1: vertex colors, 4 × unorm8 per vertex (r, g, b, _).
            GPUVertexBufferLayout(
              arrayStride: 4,
              attributes: <GPUVertexAttribute>[
                GPUVertexAttribute(
                  shaderLocation: 1,
                  offset: 0,
                  format: 'unorm8x4',
                ),
              ].toJS,
            ),
          ].toJS,
        ),
        fragment: GPUFragmentState(
          module: shaderModule,
          entryPoint: 'fs_main',
          // Use the canvas-preferred format so the OffscreenCanvas swapchain
          // and the pipeline output format always agree.
          targets: <GPUColorTargetState>[
            GPUColorTargetState(format: _preferredFormat!),
          ].toJS,
        ),
        primitive: GPUPrimitiveState(topology: 'triangle-list'),
      ),
    );
  }

  /// Render a mesh shading to an ImageBitmap using WebGPU.
  ///
  /// The flat vertex streams (positions and colors) were pre-built by the
  /// worker and arrive ready to upload. A uniform buffer carries the affine
  /// transform so the vertex shader maps PDF content-space coordinates to NDC
  /// without any CPU arithmetic per vertex.
  ///
  /// After `device.queue.submit()`, `transferToImageBitmap()` presents the
  /// current GPU frame synchronously – the browser ensures all submitted GPU
  /// commands are complete before returning. The resulting ImageBitmap stays
  /// GPU-resident; `ctx2d.drawImage(bitmap)` is a zero-copy GPU-to-GPU blit.
  ///
  /// The GPU device must already be initialized (`isReady == true`).
  web.ImageBitmap draw(
    Float32List posData,
    Uint8List colData,
    int vertexCount,
    MeshTransformContext context,
    List<int>? backgroundColor,
    int paddedWidth,
    int paddedHeight,
    int borderSize,
  ) {
    // Lazily compile the mesh pipeline the first time we need to draw.
    loadMeshShader();

    final device = _device!;
    final meshPipeline = _meshPipeline!;

    // Upload vertex positions (raw PDF coords) and colors as separate buffers.
    // GPUBufferUsage requires size > 0.
    final posBuffer = device.createBuffer(
      GPUBufferDescriptor(
        size: math.max(posData.lengthInBytes, 4),
        usage: GPUBufferUsage.vertex | GPUBufferUsage.copyDst,
      ),
    );
    if (posData.lengthInBytes > 0) {
      device.queue.writeBuffer(posBuffer, 0, posData.toJS);
    }

    final colBuffer = device.createBuffer(
      GPUBufferDescriptor(
        size: math.max(colData.lengthInBytes, 4),
        usage: GPUBufferUsage.vertex | GPUBufferUsage.copyDst,
      ),
    );
    if (colData.lengthInBytes > 0) {
      device.queue.writeBuffer(colBuffer, 0, colData.toJS);
    }

    // Uniform buffer: affine transform parameters for the vertex shader.
    final uniformBuffer = device.createBuffer(
      GPUBufferDescriptor(
        size: 8 * 4, // 8 × float32 = 32 bytes
        usage: GPUBufferUsage.uniform | GPUBufferUsage.copyDst,
      ),
    );
    device.queue.writeBuffer(
      uniformBuffer,
      0,
      meshUniformData(context, paddedWidth, paddedHeight, borderSize).toJS,
    );

    final bindGroup = device.createBindGroup(
      GPUBindGroupDescriptor(
        layout: meshPipeline.getBindGroupLayout(0),
        entries: <GPUBindGroupEntry>[
          GPUBindGroupEntry(
            binding: 0,
            resource: GPUBufferBinding(buffer: uniformBuffer),
          ),
        ].toJS,
      ),
    );

    // The canvas covers the full padded area so the border is naturally clear.
    final offscreen = web.OffscreenCanvas(paddedWidth, paddedHeight);
    final gpuCtx = offscreen.getContext('webgpu')! as GPUCanvasContext;
    gpuCtx.configure(
      GPUCanvasConfiguration(
        device: device,
        format: _preferredFormat!,
        // "premultiplied" allows fully transparent border pixels when there
        // is no backgroundColor; "opaque" is slightly more efficient
        // otherwise.
        alphaMode: backgroundColor != null ? 'opaque' : 'premultiplied',
      ),
    );

    final clear = meshClearColor(backgroundColor);
    final clearValue = GPUColorDict(
      r: clear.r,
      g: clear.g,
      b: clear.b,
      a: clear.a,
    );

    final commandEncoder = device.createCommandEncoder();
    final renderPass = commandEncoder.beginRenderPass(
      GPURenderPassDescriptor(
        colorAttachments: <GPURenderPassColorAttachment>[
          GPURenderPassColorAttachment(
            view: gpuCtx.getCurrentTexture().createView(),
            clearValue: clearValue,
            loadOp: 'clear',
            storeOp: 'store',
          ),
        ].toJS,
      ),
    );
    if (vertexCount > 0) {
      renderPass.setPipeline(meshPipeline);
      renderPass.setBindGroup(0, bindGroup);
      renderPass.setVertexBuffer(0, posBuffer);
      renderPass.setVertexBuffer(1, colBuffer);
      renderPass.draw(vertexCount);
    }
    renderPass.end();

    device.queue.submit(<GPUCommandBuffer>[commandEncoder.finish()].toJS);
    posBuffer.destroy();
    colBuffer.destroy();
    uniformBuffer.destroy();

    // Present the current GPU frame and capture it as an ImageBitmap.
    // The browser flushes all pending GPU commands before returning, so this
    // is synchronous from the Dart perspective. The ImageBitmap is
    // GPU-resident; drawing it onto a 2D canvas is a GPU-to-GPU blit.
    return offscreen.transferToImageBitmap();
  }
}

final _WebGPU _webGPU = _WebGPU();

/// Start GPU initialization as early as possible.
/// Completes with `true` if a GPU device was acquired.
Future<bool> initGPU() {
  return _webGPU.init();
}

/// Whether a GPU device was acquired by [initGPU].
bool isGPUReady() {
  return _webGPU.isReady;
}

/// Pre-compile the Gouraud-mesh WGSL pipeline.
void loadMeshShader() {
  _webGPU.loadMeshShader();
}

/// Render the mesh described by the flat vertex streams [posData] (x, y per
/// vertex) and [colData] (r, g, b, _ per vertex) to an `ImageBitmap` of
/// [paddedWidth] × [paddedHeight] pixels, with a transparent border of
/// [borderSize] pixels, filled with [backgroundColor] (`[r, g, b]`) or
/// transparent when it's `null`.
///
/// [isGPUReady] must be `true`.
web.ImageBitmap drawMeshWithGPU(
  Float32List posData,
  Uint8List colData,
  int vertexCount,
  MeshTransformContext context,
  List<int>? backgroundColor,
  int paddedWidth,
  int paddedHeight,
  int borderSize,
) {
  return _webGPU.draw(
    posData,
    colData,
    vertexCount,
    context,
    backgroundColor,
    paddedWidth,
    paddedHeight,
    borderSize,
  );
}
