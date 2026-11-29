// Copyright 2012 Mozilla Foundation
// Ported to Dart, 2026. Apache License 2.0.

// Preserve formatting
// dart format width=5000

/// Port of `normalizeUnicode` from `shared/util.js`, used by
/// `PartialEvaluator.getTextContent`.
///
/// As upstream, the characters matched by `NormalizeRegex` are normalized to
/// NFKC (see `shared/unicode_normalization.dart`).
library;

import '../shared/unicode_normalization.dart';

/// It appears that most the chars here contain some ligatures.
final RegExp _normalizeRegex = RegExp(
  r'([\u00a0\u00b5\u037e\u0eb3\u2000-\u200a\u202f\u2126\ufb00-\ufb04\ufb06\ufb20-\ufb36\ufb38-\ufb3c\ufb3e\ufb40-\ufb41\ufb43-\ufb44\ufb46-\ufba1\ufba4-\ufba9\ufbae-\ufbb1\ufbd3-\ufbdc\ufbde-\ufbe7\ufbea-\ufbf8\ufbfc-\ufbfd\ufc00-\ufc5d\ufc64-\ufcf1\ufcf5-\ufd3d\ufd88\ufdf4\ufdfa-\ufdfb\ufe71\ufe77\ufe79\ufe7b\ufe7d]+)|(\ufb05+)',
  unicode: true,
);

const Map<String, String> _normalizationMap = <String, String>{
  '\ufb05': '\u017f\u0074'
};

/// Normalizes ligatures and other compatibility characters (NFKC) commonly
/// found in PDF text, e.g. `\ufb01` becomes `fi`.
String normalizeUnicode(String str) {
  return str.replaceAllMapped(_normalizeRegex, (match) {
    final p1 = match.group(1);
    if (p1 != null) {
      return toNFKC(p1);
    }
    final p2 = match.group(2)!;
    return _normalizationMap['\ufb05']! * p2.length;
  });
}
