# Test assets

Files copied from the [Mozilla PDF.js](https://github.com/mozilla/pdf.js)
repository so that the tests which need real documents also run in CI.

| Folder | Origin | License |
|--------|--------|---------|
| `pdfs/` | `test/pdfs/` | Test corpus of pdf.js (Apache License 2.0 unless the PDF states otherwise) |
| `standard_fonts/` | `external/standard_fonts/` | Foxit fonts: `LICENSE_FOXIT`; Liberation fonts: `LICENSE_LIBERATION` |
| `bcmaps/` | `external/bcmaps/` | Adobe CMap resources: `LICENSE` |
| `font/` | `test/font/` (`font_*_spec.js`, base64 test fonts) | Apache License 2.0 |
| `iccs/` | `external/iccs/` (`CGATS001Compat-v2-micro.icc`, from [Compact-ICC-Profiles](https://github.com/saucecontrol/Compact-ICC-Profiles) at revision bdd84663061bc4ae95ca70decff54f581e27f702) | CC0-1.0: `iccs/LICENSE` |
| `wasm/` | `external/jbig2/` (`jbig2.wasm`: PDFium's JBIG2/CCITTFax decoders built by [pdf.js.jbig2](https://github.com/mozilla/pdf.js.jbig2/)) | Apache License 2.0: `LICENSE_JBIG2` (PDFium), `LICENSE_PDFJS_JBIG2` |

The JBIG2 (`bitmap-*.pdf`) and CCITTFax (`ccitt_EndOfBlock_false.pdf`,
`images_1bit_grayscale.pdf`, `issue4379.pdf`, `issue1985.pdf`) PDFs of
`pdfs/` are used by `test/core/jbig2_ccittfax_wasm_browser_test.dart`, which
loads `wasm/jbig2.wasm` (the JPEG 2000 decoder stays pure Dart, so
`external/openjpeg/openjpeg.wasm` isn't copied).

The ICCBased PDFs of `pdfs/` (`issue6113.pdf`, `bug1001080.pdf` and
`pdfjs_wikipedia.pdf`: RGB matrix/TRC profiles, v2 and v4; `pdfjsbad1586.pdf`:
gray; `bug886717.pdf`: CMYK `mft1` profile with a Lab PCS) and `iccs/` are
used by `test/core/icc_colorspace_test.dart`, which checks the pure Dart qcms
port against values computed with the upstream qcms wasm module.

`brotli/` holds Brotli streams made for `test/core/brotli_test.dart` with the
reference `brotli` tool (version 1.2.1) from the deterministic inputs of
`test/core/brotli_fixtures.dart` (and from the repository `LICENSE` for
`license_*.br`); `pdfs/Brotli-Prototype-FileA.pdf` (`/BrotliDecode` streams)
is used by the same test.

These files are excluded from the published package (see `.pubignore`).
