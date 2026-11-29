// Copyright 2020 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

/// Port of `web/generic_scripting.js`.
///
/// PDF.js loads a QuickJS based sandbox bundle (`pdf.sandbox.js`) here. The
/// Dart port has no JavaScript sandbox, so the sandbox is provided by an
/// injectable [SandboxBackendFactory]. The default backend reports that
/// scripting is unsupported, which makes `PDFScriptingManager.setDocument`
/// log the failure and tear the scripting support down, exactly as PDF.js
/// does when the sandbox bundle cannot be loaded.
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:dart_pdfjs/src/display/display_utils.dart'
    show getPdfFilenameFromUrl;
import 'package:web/web.dart' as web;

import 'pdf_scripting_manager.dart';

/// Looks up the document properties passed, as `docInfo`, to the sandbox.
Future<Map<String, Object?>> docProperties(
  ScriptingDocument pdfDocument,
) async {
  const url = '', baseUrl = '';
  final metadataResult = await pdfDocument.getMetadata();
  final metadata = metadataResult.metadata;
  final contentLength = metadataResult.contentLength;

  return <String, Object?>{
    ...metadataResult.info,
    'baseURL': baseUrl,
    'filesize': contentLength != null && contentLength != 0
        ? contentLength
        : (await pdfDocument.getDownloadInfo()).length,
    'filename': (metadataResult.contentDispositionFilename?.isNotEmpty ?? false)
        ? metadataResult.contentDispositionFilename
        : getPdfFilenameFromUrl(url),
    'metadata': metadata?.getRaw(),
    'authors': metadata?.get('dc:creator'),
    'numPages': pdfDocument.numPages,
    'URL': url,
  };
}

/// Sends data from the sandbox to the viewer (the `send` external of
/// `src/pdf.sandbox.external.js`).
typedef ScriptingSandboxSend = void Function(Map<String, Object?> detail);

/// A sandbox instance, mirroring the object returned by
/// `pdfjsSandbox.QuickJSSandbox()` in PDF.js.
abstract interface class SandboxBackend {
  /// Initializes the sandbox with the document data.
  void create(Map<String, Object?> data);

  /// Dispatches [event] inside the sandbox.
  void dispatchEvent(Map<String, Object?> event);

  /// Destroys the sandbox.
  void nukeSandbox();
}

/// Creates a sandbox; [send] must be used to report updates to the viewer.
typedef SandboxBackendFactory = FutureOr<SandboxBackend> Function(
  ScriptingSandboxSend send,
);

/// Default [ScriptingSandboxSend]: dispatches an `updatefromsandbox`
/// `CustomEvent` on `window`, as the PDF.js sandbox does.
///
/// The [detail] is converted with `jsify`; the application forwards the event
/// to the event bus as `{source: window, detail: event.detail.dartify()}`.
void dispatchUpdateFromSandboxEvent(Map<String, Object?> detail) {
  web.window.dispatchEvent(
    web.CustomEvent(
      'updatefromsandbox',
      web.CustomEventInit(detail: detail.jsify()),
    ),
  );
}

/// The default backend: no JavaScript sandbox is available in Dart.
final class UnsupportedSandboxBackend implements SandboxBackend {
  const UnsupportedSandboxBackend();

  @override
  void create(Map<String, Object?> data) {
    web.console.warn(
      'Scripting is not supported: no sandbox backend is configured.'.toJS,
    );
    throw UnsupportedError('No scripting sandbox backend is available.');
  }

  @override
  void dispatchEvent(Map<String, Object?> event) {}

  @override
  void nukeSandbox() {}
}

SandboxBackend _unsupportedSandboxBackend(ScriptingSandboxSend send) =>
    const UnsupportedSandboxBackend();

/// The generic [ScriptingBackend], returned by
/// `ExternalServices.createScripting()` in the generic viewer.
class GenericScripting implements ScriptingBackend {
  /// [backendFactory] creates the sandbox (default: unsupported); [send] is
  /// handed to it to report updates (default:
  /// [dispatchUpdateFromSandboxEvent]).
  GenericScripting({
    SandboxBackendFactory? backendFactory,
    ScriptingSandboxSend? send,
  }) : _ready = Future<SandboxBackend>(
          () => (backendFactory ?? _unsupportedSandboxBackend)(
            send ?? dispatchUpdateFromSandboxEvent,
          ),
        ) {
    // The error, if any, is reported when the sandbox is used.
    _ready.ignore();
  }

  final Future<SandboxBackend> _ready;

  @override
  Future<void> createSandbox(Map<String, Object?> data) async {
    final sandbox = await _ready;
    sandbox.create(data);
  }

  @override
  Future<void> dispatchEventInSandbox(Map<String, Object?> event) async {
    final sandbox = await _ready;
    Timer.run(() => sandbox.dispatchEvent(event));
  }

  @override
  Future<void> destroySandbox() async {
    final sandbox = await _ready;
    sandbox.nukeSandbox();
  }
}
