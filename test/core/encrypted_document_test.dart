import 'dart:io';
import 'dart:typed_data';

import 'package:dart_pdfjs/pdfjs.dart';
import 'package:test/test.dart';

/// Encrypted documents of the pdf.js test corpus (copied to `test/assets/`).
const _pdfs = 'test/assets/pdfs';

Uint8List? _read(String name) {
  final file = File('$_pdfs/$name');
  return file.existsSync() ? file.readAsBytesSync() : null;
}

void main() {
  final skip = Directory(_pdfs).existsSync()
      ? null
      : 'The pdf.js test corpus is not available.';

  group('encrypted documents', skip: skip, () {
    // file, password (null: none needed), expected text of page 1 (null:
    // the page has no text; empty_protected and secHandler have empty
    // content streams).
    const documents = <(String, String?, String?)>[
      ('pr6531_2.pdf', 'asdfasdf', null), // AES-256, user password only.
      ('pr6531_1.pdf', 'asdfasdf', null), // User and owner passwords.
      ('issue3371.pdf', 'ELXRTQWS', null),
      ('issue6010_1.pdf', 'abc', 'Issue 6010'), // AES-256 (revision 6).
      ('issue6010_2.pdf', 'æøå', 'Issue 6010'), // UTF-8 password.
      ('issue15893_reduced.pdf', 'test', 'Issue 15893 - password'),
      ('bug1782186.pdf', 'Hello', null),
      ('issue7665.pdf', null, 'Issue 7665'), // Indirect Encrypt entries.
      // Key shorter than 16 bytes (V4).
      ('issue19484_1.pdf', null, 'This PDF demonstrates an unusual'),
      ('issue19484_2.pdf', null, 'This PDF demonstrates an unusual'),
      ('empty_protected.pdf', null, null), // Empty user password.
      ('secHandler.pdf', null, null), // Encrypted object streams.
    ];

    for (final (name, password, text) in documents) {
      test('opens $name', () async {
        final bytes = _read(name);
        if (bytes == null) {
          markTestSkipped('$name is not available.');
          return;
        }
        final document = await getDocument(<String, dynamic>{
          'data': bytes,
          'password': password,
        }).promise;
        expect(document.numPages, greaterThan(0));
        final page = await document.getPage(1);
        await page.getOperatorList();
        final content = await page.getTextContent();
        final str = (content['items'] as List)
            .map((item) => (item as Map)['str'])
            .join();
        if (text == null) {
          expect(str, isEmpty);
        } else {
          expect(str, startsWith(text));
        }
        await document.destroy();
      });
    }

    test('requires the user password of print_protection.pdf', () async {
      final bytes = _read('print_protection.pdf');
      if (bytes == null) {
        markTestSkipped('print_protection.pdf is not available.');
        return;
      }
      await expectLater(
        getDocument(bytes).promise,
        throwsA(isA<PasswordException>()
            .having((e) => e.code, 'code', PasswordResponses.needPassword)),
      );
    });

    test('reports a missing or wrong user password', () async {
      final bytes = _read('pr6531_2.pdf')!;
      await expectLater(
        getDocument(<String, dynamic>{'data': bytes, 'password': ''}).promise,
        throwsA(isA<PasswordException>()
            .having((e) => e.code, 'code', PasswordResponses.needPassword)),
      );
      await expectLater(
        getDocument(<String, dynamic>{'data': bytes, 'password': 'qwerty'})
            .promise,
        throwsA(isA<PasswordException>().having(
            (e) => e.code, 'code', PasswordResponses.incorrectPassword)),
      );
    });

    test('asks for passwords through onPassword', () async {
      final task = getDocument(_read('pr6531_1.pdf')!);
      final reasons = <int>[];
      task.onPassword = (updatePassword, reason) {
        reasons.add(reason);
        updatePassword(
          reason == PasswordResponses.needPassword ? 'qwerty' : 'asdfasdf',
        );
      };
      final document = await task.promise;
      expect(reasons, [
        PasswordResponses.needPassword,
        PasswordResponses.incorrectPassword,
      ]);
      expect(document.numPages, 1);
      await task.destroy();
    });

    test('aborts loading when onPassword rejects', () async {
      final task = getDocument(_read('pr6531_1.pdf')!);
      task.onPassword = (updatePassword, reason) {
        updatePassword(PasswordException('Cancelled', 0));
      };
      await expectLater(task.promise, throwsA(isA<PasswordException>()));
    });
  });
}
