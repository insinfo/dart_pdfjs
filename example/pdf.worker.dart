// Web Worker of the example viewer. Compile it next to main.dart.js:
//
//   dart compile js -O2 example/pdf.worker.dart -o example/pdf.worker.js
import 'package:dart_pdfjs/pdf_worker.dart';

void main() => runPdfWorker();
