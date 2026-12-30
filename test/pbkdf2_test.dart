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
}
