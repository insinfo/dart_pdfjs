// Worker script used by the browser tests. Compile it before running them:
//
//   dart compile js test/fixtures/pdf_worker.dart -o build/test_worker/pdf.worker.js
import 'package:dart_pdfjs/pdf_worker.dart';

void main() => runPdfWorker();
