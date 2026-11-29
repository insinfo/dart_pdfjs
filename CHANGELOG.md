# Changelog

All notable changes to this project will be documented in this file.

## 1.0.1 - 2026-11-29

About 6.5× faster in the browser: the benchmark of the README (same Chrome,
same PDFs) went from 8.9× to 1.37× the time of upstream pdf.js, with the same
extracted text.

### Added

- The `/BrotliDecode` filter: a port of the Brotli decoder of pdf.js
  (`external/brotli/decode.js`), with the browser `DecompressionStream`
  when available.
- Decoded images are sent to the main thread as `ImageBitmap`s when the
  worker has an `OffscreenCanvas` (`PDFImage.createBitmap` of pdf.js), and
  JPEG images can be decoded by the browser `ImageDecoder`
  (`JpegStream.getTransferableImage`), enabled by default like pdf.js
  (not in Chromium-based browsers). `ImageBitmap`s and `VideoFrame`s are
  transferred by the worker port.
- `tool/benchmark/run.dart`: compares dart_pdfjs with upstream pdf.js.

### Fixed

- Rendering hung forever on pages using a substituted (non-embedded) font
  with a real Web Worker: the `systemFontInfo` of the font could not go
  through the worker codec. It is now the plain object of upstream, so the
  display also loads the system font like pdf.js.
- Unicode normalization (NFC/NFD/NFKC/NFKD) did nothing outside the tests:
  the decomposition tables were only loaded by an `assert`. Ligatures such
  as `ﬁ` are again normalized in the text content.
- Compiled to JavaScript, the CIDs of the built-in binary CMaps (CJK fonts)
  and the PostScript `not` operator used the unsigned 32-bit result of the
  dart2js `~` operator instead of the signed one of pdf.js.
- CMYK JPEG images had wrong colors: their C, M and Y channels were copied as
  R, G and B instead of being converted like `JpegImage._convertCmykToRgb`.
  The `/Decode` transform of JPEG images and the `ColorTransform` entry (and
  "RGB" component ids) are now taken into account like pdf.js.
- `JpegImage.canUseImageDecoder` was a stub; `JpegStream.bytes` is read once
  like upstream.
- `PDFObjects.clear` couldn't close the `ImageBitmap`s in JavaScript.

### Changed

- FlateDecode streams (page contents, fonts, CMaps and images) are
  decompressed with the browser `DecompressionStream` when available, as in
  pdf.js; embedded CMap streams no longer throw when they are asynchronous.
- The text content stream uses the queueing strategy of pdf.js
  (`highWaterMark` of 100 items) and waits for the sink `ready` promise
  instead of yielding to the event loop after every operator.
- Faster rendering in the browser (about 6x on the benchmark documents):
  typed fast paths in the color spaces, images, JPEG and ICC conversions,
  Flate Huffman tables and matrix products, and a worker codec that no
  longer tests every typed array kind for each value.

## 1.0.0 - 2026-11-28

First public release of the pure Dart port of Mozilla PDF.js, published as
`dart_pdfjs` (the `pdfjs` name on pub.dev belongs to an unrelated package of
JavaScript bindings).

### Library

- `package:dart_pdfjs/pdfjs.dart`: the PDF.js display API (`getDocument`,
  `PDFDocumentProxy`, `PDFPageProxy`, `RenderTask`, `PDFWorker`,
  `GlobalWorkerOptions`, `PDFDataRangeTransport`, `AnnotationStorage`,
  `OptionalContentConfig`, `Metadata`, viewport and utility helpers, and the
  public constants), usable in browsers and on the Dart VM.
- `package:dart_pdfjs/pdfjs_web.dart`: the browser layers (`AnnotationLayer`,
  `TextLayer`, `XfaLayer`, `DrawLayer`) and the annotation editor
  (`AnnotationEditorUIManager`, `AnnotationEditorLayer`, free text, ink,
  highlight, stamp and signature editors).
- `package:dart_pdfjs/pdf_worker.dart`: `runPdfWorker()`, the entry point of
  the PDF Web Worker; without a worker script the same protocol runs on the
  main thread.
- Parsing of every PDF filter, object and cross-reference streams, recovery of
  broken documents, and encrypted documents (RC4, AES-128 and AES-256, user
  and owner passwords, `onPassword` prompts).
- Font translation for Type1, CFF, TrueType/OpenType (with repair), Type3 and
  CID fonts, built-in CMaps and standard font data (`cMapUrl`,
  `standardFontDataUrl`), and text-content extraction.
- Canvas 2D rendering with embedded fonts, patterns and shadings, images and
  masks, transparency groups, soft masks, blend modes, optional content and
  high-contrast page colors.
- Annotations and AcroForm fields (appearance generation), XFA forms, the
  structure tree, document outline, destinations, page labels, attachments,
  permissions and metadata.
- Saving: form values and new annotations with incremental updates
  (`saveDocument`), and page extraction/merging (`extractPages`).
- Acrobat scripting object model (`Doc`, `Field`, `App`, `Event`, `AForm`,
  `Util`, ...) with a pluggable script evaluator.
- Unicode normalization (`toNFC`, `toNFD`, `toNFKC`, `toNFKD`), used for form
  values, extracted text and search, implemented in pure Dart (Unicode 17).
- A pure Dart baseline JPEG encoder for the images of new stamp annotations.
- `RenderTask.onContinue` for incremental, prioritized rendering.
- ICC color management (a pure Dart port of qcms), WebAssembly PostScript
  functions and PDFium JBIG2/CCITT decoders (`wasmUrl`, `useWasm`), WebGPU
  mesh shadings (`enableWebGPU`), and the pdfBug tools (operation recording,
  stepper, stats; `pdfBug`, `recordOperations`).

### Example viewer

- `example/` contains the PDF.js viewer application ported to Dart: toolbars,
  sidebar (thumbnails, outline, attachments, layers), find bar, history,
  presentation mode, printing, document properties, password prompt, page
  organizer, annotation editing tools, and the comment, signature and
  alt-text managers.

### Not ported

- Node.js-specific code and the Firefox, Chrome-extension and GeckoView
  integrations.
