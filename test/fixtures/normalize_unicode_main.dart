// Prints the code units of normalized ligatures; run without assertions by
// test/shared/unicode_normalization_release_test.dart.
import 'package:dart_pdfjs/src/core/evaluator_normalize_unicode.dart';
import 'package:dart_pdfjs/src/shared/unicode_normalization.dart';

void main() {
  print([
    normalizeUnicode('ofﬁce').codeUnits.join(' '),
    toNFKC('ﬁ').codeUnits.join(' '),
    toNFC('é').codeUnits.join(' '),
    toNFD('é').codeUnits.join(' '),
  ].join(','));
}
