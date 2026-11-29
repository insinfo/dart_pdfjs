import 'dart:convert';
import 'dart:io';

import 'package:dart_pdfjs/src/shared/unicode_normalization.dart';
import 'package:test/test.dart';

String _hex(String s) =>
    s.runes.map((r) => r.toRadixString(16).padLeft(4, '0')).join(' ');

void main() {
  test('normalizes well-known cases', () {
    expect(toNFC('é'), 'é');
    expect(toNFD('é'), 'é');
    expect(toNFKC('ﬁ'), 'fi'); // Ligature.
    expect(toNFC('ﬁ'), 'ﬁ');
    expect(toNFKD('²'), '2');
    expect(toNFC('²'), '²');
    // Hangul syllables are composed algorithmically.
    expect(toNFD('한'), '한');
    expect(toNFC('한'), '한');
    // Canonical ordering of combining marks (ccc 230 after 220).
    expect(toNFD('ạ́'), 'ạ́');
    expect(toNFC('ạ́'), 'ạ́');
    // Composition exclusions are not recomposed.
    expect(toNFC('क़'), 'क़');
    // Singletons decompose (Ohm sign -> Omega).
    expect(toNFC('Ω'), 'Ω');
    // A leading non-starter is kept.
    expect(toNFC('́e'), '́e');
    // Supplementary-plane characters.
    expect(toNFKC('\u{1d400}'), 'A');
    expect(toNFC('ascii only'), 'ascii only');
  });

  test('matches the Python unicodedata oracle', () {
    final file = File('test/assets/unicode/normalization_vectors.json');
    final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    expect(json['unicodeVersion'], unicodeNormalizationVersion);
    final vectors = (json['vectors'] as List).cast<List<dynamic>>();
    expect(vectors.length, greaterThan(9000));
    final failures = <String>[];
    for (final vector in vectors) {
      final source = vector[0] as String;
      final expected = vector.sublist(1).cast<String>();
      final actual = [
        toNFC(source),
        toNFD(source),
        toNFKC(source),
        toNFKD(source),
      ];
      for (var i = 0; i < 4; i++) {
        if (actual[i] != expected[i] && failures.length < 10) {
          failures.add('${['NFC', 'NFD', 'NFKC', 'NFKD'][i]}(${_hex(source)}) '
              '= ${_hex(actual[i])}, expected ${_hex(expected[i])}');
        }
      }
    }
    expect(failures, isEmpty);
  });
}
