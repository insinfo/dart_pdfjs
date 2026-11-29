// Shared configuration of the upstream/Dart benchmark (tool/benchmark/run.dart).
// The PDFs and the generic build come from a pdf.js checkout in referencia/.
const P = '/referencia/pdf.js-master/test/pdfs/';
window.BENCH = {
  pdfs: [
    P + 'tracemonkey.pdf',      // Type1 text
    P + 'TAMReview.pdf',        // Type1/CFF fonts
    P + 'freeculture.pdf',      // long book
    P + 'mixedfonts.pdf',       // TrueType/Type1/Type3 mix
    P + 'images.pdf',           // images
    P + 'cmykjpeg.pdf',         // CMYK JPEG
    P + 'transparency_group.pdf',
    P + 'issue6127.pdf',
    P + 'S2.pdf',
    '/test/assets/pdfs/bitmap-symbol.pdf', // JBIG2
  ],
  maxPages: 10,
  runs: 3,
  scale: 1.5,
  cMapUrl: '/referencia/pdf.js-master/build/generic/web/cmaps/',
  standardFontDataUrl: '/referencia/pdf.js-master/build/generic/web/standard_fonts/',
};
