// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Minimal, strongly typed `dart:js_interop` bindings for the subset of the
/// WebGPU API used by `webgpu.dart` (the port of pdf.js
/// `display/webgpu.js`).
///
/// `package:web` 1.1.1 only exposes the WebGPU flag namespaces
/// (`GPUBufferUsage`, `GPUTextureUsage`, ...), so the interfaces and
/// dictionaries are declared here, following the
/// [WebGPU IDL](https://www.w3.org/TR/webgpu/).
@JS()
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;

// ---------------------------------------------------------------------------
// Entry point: `navigator.gpu`.
// ---------------------------------------------------------------------------

/// `globalThis.navigator`, available both in windows and in workers (or
/// `null` when the global scope has no navigator).
@JS('navigator')
external JSObject? get _globalNavigator;

extension type _NavigatorGPU._(JSObject _) implements JSObject {
  // `undefined` when the browser doesn't implement WebGPU.
  external GPU? get gpu;
}

/// `globalThis.navigator?.gpu`, or `null` when WebGPU isn't available.
GPU? get navigatorGPU {
  final navigator = _globalNavigator;
  if (navigator == null) {
    return null;
  }
  return (navigator as _NavigatorGPU).gpu;
}

/// The `GPU` interface (`navigator.gpu`).
extension type GPU._(JSObject _) implements JSObject {
  /// Resolves to `null` when no adapter matches the options.
  external JSPromise<GPUAdapter?> requestAdapter([
    GPURequestAdapterOptions options,
  ]);

  /// The optimal `GPUTextureFormat` for canvas swapchains on this system
  /// (`"rgba8unorm"` or `"bgra8unorm"`).
  external String getPreferredCanvasFormat();
}

/// The `GPURequestAdapterOptions` dictionary.
extension type GPURequestAdapterOptions._(JSObject _) implements JSObject {
  external factory GPURequestAdapterOptions({
    String powerPreference,
    bool forceFallbackAdapter,
  });
}

/// The `GPUAdapter` interface.
extension type GPUAdapter._(JSObject _) implements JSObject {
  external JSPromise<GPUDevice> requestDevice([GPUDeviceDescriptor descriptor]);

  /// Removed from recent versions of the specification (replaced by
  /// `GPUAdapterInfo.isFallbackAdapter`); may be `undefined`.
  external bool? get isFallbackAdapter;
}

/// The `GPUDeviceDescriptor` dictionary.
extension type GPUDeviceDescriptor._(JSObject _) implements JSObject {
  external factory GPUDeviceDescriptor({String label});
}

// ---------------------------------------------------------------------------
// Device and queue.
// ---------------------------------------------------------------------------

/// The `GPUDevice` interface.
extension type GPUDevice._(JSObject _) implements web.EventTarget, JSObject {
  external GPUQueue get queue;

  external GPUBuffer createBuffer(GPUBufferDescriptor descriptor);

  external GPUShaderModule createShaderModule(
    GPUShaderModuleDescriptor descriptor,
  );

  external GPURenderPipeline createRenderPipeline(
    GPURenderPipelineDescriptor descriptor,
  );

  external GPUBindGroup createBindGroup(GPUBindGroupDescriptor descriptor);

  external GPUCommandEncoder createCommandEncoder([
    GPUCommandEncoderDescriptor descriptor,
  ]);

  external void destroy();

  /// Resolves with a `GPUDeviceLostInfo` when the device is lost.
  external JSPromise<GPUDeviceLostInfo> get lost;
}

/// The `GPUDeviceLostInfo` interface.
extension type GPUDeviceLostInfo._(JSObject _) implements JSObject {
  external String get reason;
  external String get message;
}

/// The `GPUQueue` interface.
extension type GPUQueue._(JSObject _) implements JSObject {
  /// [data] is an `AllowSharedBufferSource` (an `ArrayBuffer` or a typed
  /// array / `DataView`).
  external void writeBuffer(
    GPUBuffer buffer,
    int bufferOffset,
    JSObject data, [
    int dataOffset,
    int size,
  ]);

  external void submit(JSArray<GPUCommandBuffer> commandBuffers);

  /// Resolves once all the work submitted so far has completed.
  external JSPromise<JSAny?> onSubmittedWorkDone();
}

// ---------------------------------------------------------------------------
// Buffers.
// ---------------------------------------------------------------------------

/// The `GPUBufferUsage` flags.
abstract final class GPUBufferUsage {
  static const int mapRead = 0x0001;
  static const int mapWrite = 0x0002;
  static const int copySrc = 0x0004;
  static const int copyDst = 0x0008;
  static const int index = 0x0010;
  static const int vertex = 0x0020;
  static const int uniform = 0x0040;
  static const int storage = 0x0080;
  static const int indirect = 0x0100;
  static const int queryResolve = 0x0200;
}

/// The `GPUBufferDescriptor` dictionary.
extension type GPUBufferDescriptor._(JSObject _) implements JSObject {
  external factory GPUBufferDescriptor({
    required int size,
    required int usage,
    bool mappedAtCreation,
    String label,
  });
}

/// The `GPUBuffer` interface.
extension type GPUBuffer._(JSObject _) implements JSObject {
  external int get size;
  external int get usage;
  external void destroy();
}

// ---------------------------------------------------------------------------
// Shaders and pipelines.
// ---------------------------------------------------------------------------

/// The `GPUShaderModuleDescriptor` dictionary.
extension type GPUShaderModuleDescriptor._(JSObject _) implements JSObject {
  external factory GPUShaderModuleDescriptor({
    required String code,
    String label,
  });
}

/// The `GPUShaderModule` interface.
extension type GPUShaderModule._(JSObject _) implements JSObject {}

/// The `GPURenderPipelineDescriptor` dictionary.
extension type GPURenderPipelineDescriptor._(JSObject _) implements JSObject {
  /// [layout] is a `GPUPipelineLayout` or the string `"auto"`
  /// (see [gpuAutoLayout]).
  external factory GPURenderPipelineDescriptor({
    required JSAny layout,
    required GPUVertexState vertex,
    GPUFragmentState fragment,
    GPUPrimitiveState primitive,
    String label,
  });
}

/// The `"auto"` value of `GPUPipelineDescriptorBase.layout`.
JSString get gpuAutoLayout => 'auto'.toJS;

/// The `GPUVertexState` dictionary.
extension type GPUVertexState._(JSObject _) implements JSObject {
  external factory GPUVertexState({
    required GPUShaderModule module,
    String entryPoint,
    JSArray<GPUVertexBufferLayout> buffers,
  });
}

/// The `GPUVertexBufferLayout` dictionary.
extension type GPUVertexBufferLayout._(JSObject _) implements JSObject {
  external factory GPUVertexBufferLayout({
    required int arrayStride,
    required JSArray<GPUVertexAttribute> attributes,
    String stepMode,
  });
}

/// The `GPUVertexAttribute` dictionary.
extension type GPUVertexAttribute._(JSObject _) implements JSObject {
  external factory GPUVertexAttribute({
    required String format,
    required int offset,
    required int shaderLocation,
  });
}

/// The `GPUFragmentState` dictionary.
extension type GPUFragmentState._(JSObject _) implements JSObject {
  external factory GPUFragmentState({
    required GPUShaderModule module,
    String entryPoint,
    required JSArray<GPUColorTargetState> targets,
  });
}

/// The `GPUColorTargetState` dictionary.
extension type GPUColorTargetState._(JSObject _) implements JSObject {
  external factory GPUColorTargetState({required String format});
}

/// The `GPUPrimitiveState` dictionary.
extension type GPUPrimitiveState._(JSObject _) implements JSObject {
  external factory GPUPrimitiveState({String topology, String cullMode});
}

/// The `GPURenderPipeline` interface.
extension type GPURenderPipeline._(JSObject _) implements JSObject {
  external GPUBindGroupLayout getBindGroupLayout(int index);
}

/// The `GPUBindGroupLayout` interface.
extension type GPUBindGroupLayout._(JSObject _) implements JSObject {}

/// The `GPUBindGroupDescriptor` dictionary.
extension type GPUBindGroupDescriptor._(JSObject _) implements JSObject {
  external factory GPUBindGroupDescriptor({
    required GPUBindGroupLayout layout,
    required JSArray<GPUBindGroupEntry> entries,
  });
}

/// The `GPUBindGroupEntry` dictionary.
extension type GPUBindGroupEntry._(JSObject _) implements JSObject {
  /// [resource] is a `GPUBufferBinding`, a sampler or a texture view.
  external factory GPUBindGroupEntry({
    required int binding,
    required JSObject resource,
  });
}

/// The `GPUBufferBinding` dictionary.
extension type GPUBufferBinding._(JSObject _) implements JSObject {
  external factory GPUBufferBinding({
    required GPUBuffer buffer,
    int offset,
    int size,
  });
}

/// The `GPUBindGroup` interface.
extension type GPUBindGroup._(JSObject _) implements JSObject {}

// ---------------------------------------------------------------------------
// Command encoding.
// ---------------------------------------------------------------------------

/// The `GPUCommandEncoderDescriptor` dictionary.
extension type GPUCommandEncoderDescriptor._(JSObject _) implements JSObject {
  external factory GPUCommandEncoderDescriptor({String label});
}

/// The `GPUCommandEncoder` interface.
extension type GPUCommandEncoder._(JSObject _) implements JSObject {
  external GPURenderPassEncoder beginRenderPass(
    GPURenderPassDescriptor descriptor,
  );

  external GPUCommandBuffer finish();
}

/// The `GPUCommandBuffer` interface.
extension type GPUCommandBuffer._(JSObject _) implements JSObject {}

/// The `GPURenderPassDescriptor` dictionary.
extension type GPURenderPassDescriptor._(JSObject _) implements JSObject {
  external factory GPURenderPassDescriptor({
    required JSArray<GPURenderPassColorAttachment> colorAttachments,
  });
}

/// The `GPURenderPassColorAttachment` dictionary.
extension type GPURenderPassColorAttachment._(JSObject _) implements JSObject {
  external factory GPURenderPassColorAttachment({
    required GPUTextureView view,
    GPUColorDict clearValue,
    required String loadOp,
    required String storeOp,
  });
}

/// The `GPUColorDict` dictionary (components in the 0..1 range).
extension type GPUColorDict._(JSObject _) implements JSObject {
  external factory GPUColorDict({
    required double r,
    required double g,
    required double b,
    required double a,
  });

  external double get r;
  external double get g;
  external double get b;
  external double get a;
}

/// The `GPURenderPassEncoder` interface.
extension type GPURenderPassEncoder._(JSObject _) implements JSObject {
  external void setPipeline(GPURenderPipeline pipeline);

  external void setBindGroup(int index, GPUBindGroup? bindGroup);

  external void setVertexBuffer(
    int slot,
    GPUBuffer? buffer, [
    int offset,
    int size,
  ]);

  external void draw(
    int vertexCount, [
    int instanceCount,
    int firstVertex,
    int firstInstance,
  ]);

  external void end();
}

// ---------------------------------------------------------------------------
// Textures and canvas.
// ---------------------------------------------------------------------------

/// The `GPUTextureUsage` flags.
abstract final class GPUTextureUsage {
  static const int copySrc = 0x01;
  static const int copyDst = 0x02;
  static const int textureBinding = 0x04;
  static const int storageBinding = 0x08;
  static const int renderAttachment = 0x10;
}

/// The `GPUTexture` interface.
extension type GPUTexture._(JSObject _) implements JSObject {
  external GPUTextureView createView();

  external int get width;
  external int get height;
  external String get format;

  external void destroy();
}

/// The `GPUTextureView` interface.
extension type GPUTextureView._(JSObject _) implements JSObject {}

/// The `GPUCanvasConfiguration` dictionary.
extension type GPUCanvasConfiguration._(JSObject _) implements JSObject {
  external factory GPUCanvasConfiguration({
    required GPUDevice device,
    required String format,
    int usage,
    String alphaMode,
  });
}

/// The `GPUCanvasContext` interface, as returned by
/// `canvas.getContext("webgpu")`.
extension type GPUCanvasContext._(JSObject _) implements JSObject {
  external void configure(GPUCanvasConfiguration configuration);

  external void unconfigure();

  external GPUTexture getCurrentTexture();
}
