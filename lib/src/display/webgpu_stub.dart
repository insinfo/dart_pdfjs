// Copyright 2026 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

/// Fallback of `webgpu.dart` for platforms without `dart:js_interop`
/// (WebGPU is never available there).
///
/// Import it as
/// `import 'webgpu_stub.dart' if (dart.library.js_interop) 'webgpu.dart';`
/// from code shared with the VM (e.g. `api.dart`).
library;

/// Start GPU initialization as early as possible.
/// Completes with `true` if a GPU device was acquired; always `false` here.
Future<bool> initGPU() => Future<bool>.value(false);

/// Whether a GPU device was acquired by [initGPU]; always `false` here.
bool isGPUReady() => false;

/// Pre-compile the Gouraud-mesh WGSL pipeline; a no-op here.
void loadMeshShader() {}
