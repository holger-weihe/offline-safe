import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/utils/pbkdf2.dart';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('matches the RFC 7914 PBKDF2-HMAC-SHA256 test vector', () async {
    final key = await pbkdf2Sha256Dart('passwd', Uint8List.fromList(utf8.encode('salt')), 1, length: 64);
    expect(
      hex(key),
      '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc'
      '49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783',
    );
  });

  test('off Android it uses the Dart version', () async {
    final salt = Uint8List.fromList(List.generate(16, (i) => i));
    final a = await pbkdf2Sha256('pässwörd €', salt, 1000);
    final b = await pbkdf2Sha256Dart('pässwörd €', salt, 1000);
    expect(a, b);
    expect(a.length, 32);
  });

  group('with progress', () {
    for (final c in [(1, 64), (1003, 32), (1003, 64), (7, 40)]) {
      test('gives the same key for ${c.$1} iterations and ${c.$2} bytes', () async {
        final salt = Uint8List.fromList(List.generate(16, (i) => i * 3));
        final seen = <double>[];
        final stepped = await pbkdf2Sha256DartInSteps('pässwörd €', salt, c.$1,
            length: c.$2, onProgress: seen.add);
        expect(stepped, await pbkdf2Sha256Dart('pässwörd €', salt, c.$1, length: c.$2));
        expect(seen.last, 1.0);
        for (var i = 1; i < seen.length; i++) {
          expect(seen[i], greaterThan(seen[i - 1]));
        }
      });
    }

    test('an empty password gives the same key', () async {
      final salt = Uint8List.fromList(List.generate(16, (i) => i));
      expect(
        await pbkdf2Sha256DartInSteps('', salt, 50, onProgress: (_) {}),
        await pbkdf2Sha256Dart('', salt, 50),
      );
    });

    test('pbkdf2Sha256 reports progress off Android too', () async {
      final salt = Uint8List.fromList(List.generate(16, (i) => i));
      final seen = <double>[];
      final key = await pbkdf2Sha256('passwd', salt, 1000, onProgress: seen.add);
      expect(key, await pbkdf2Sha256Dart('passwd', salt, 1000));
      expect(seen, isNotEmpty);
      expect(seen.last, 1.0);
    });
  });
}
