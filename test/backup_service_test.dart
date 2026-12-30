import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/models/local_vault.dart';
import 'package:sgpwmobile/services/backup_service.dart';

// The lowest iteration count a backup file may name, to keep tests fast
const _iterations = 100000;
const _password = 'Correct-Horse-Battery-9';

Map<String, dynamic> _file(Uint8List bytes) => jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
Uint8List _bytes(Map<String, dynamic> file) => Uint8List.fromList(utf8.encode(jsonEncode(file)));

BackupContents _sample() => BackupContents(
      createdAt: DateTime.utc(2026, 12, 30, 10),
      sourceUser: 'alice',
      avatar: base64.encode([1, 2, 3]),
      vaults: [
        BackupVault(
          id: 'v1',
          name: 'Home',
          kind: VaultKind.local,
          createdAt: DateTime.utc(2026, 1, 1),
          entries: [
            BackupEntry(
              id: 'e1',
              fields: {'Name': 'Router', 'AccountName': 'admin', 'Password': 'p@ss'},
              createdAt: DateTime.utc(2026, 1, 2),
              updatedAt: DateTime.utc(2026, 1, 3),
            ),
          ],
        ),
        BackupVault(
          id: 'v2',
          name: 'Work',
          kind: VaultKind.safeguard,
          createdAt: DateTime.utc(2026, 1, 1),
          safeguard: const BackupSafeguard(
            config: {
              'serverAddress': 'https://sg.example.com',
              'certificateKey': 'safeguard_certificate',
              'privateKeyKey': 'safeguard_private_key',
            },
            certificate: 'CERT',
            privateKey: 'KEY',
            vaultType: 'enterprise',
          ),
        ),
      ],
    );

Map<String, dynamic> _json() => jsonDecode(jsonEncode(_sample().toJson())) as Map<String, dynamic>;

void main() {
  group('sealBackup and openBackup', () {
    test('round-trips the contents with the right password', () async {
      final contents = {'hello': 'world', 'n': 1};
      final bytes = await sealBackup(contents, _password, iterations: _iterations);
      expect(await openBackup(bytes, _password), contents);
    });

    test('the file names its algorithms and does not contain the plaintext', () async {
      final bytes = await sealBackup({'secret': 'p@ssw0rd-in-backup'}, _password, iterations: _iterations);
      final file = _file(bytes);
      expect(file['format'], 'offline-safe-backup');
      expect(file['kdf'], 'pbkdf2-sha256');
      expect(file['cipher'], 'aes-256-gcm');
      expect(file['iterations'], _iterations);
      expect(utf8.decode(bytes), isNot(contains('p@ssw0rd-in-backup')));
    });

    test('uses a fresh salt and nonce every time', () async {
      final a = _file(await sealBackup({'x': 1}, _password, iterations: _iterations));
      final b = _file(await sealBackup({'x': 1}, _password, iterations: _iterations));
      expect(a['salt'], isNot(b['salt']));
      expect(a['iv'], isNot(b['iv']));
    });

    test('reports rising progress up to 100 % while sealing and opening', () async {
      final sealing = <double>[];
      final bytes = await sealBackup({'x': 1}, _password, iterations: _iterations, onProgress: sealing.add);
      final opening = <double>[];
      expect(await openBackup(bytes, _password, onProgress: opening.add), {'x': 1});
      for (final seen in [sealing, opening]) {
        expect(seen, isNotEmpty);
        expect(seen.last, 1.0);
        for (var i = 1; i < seen.length; i++) {
          expect(seen[i], greaterThan(seen[i - 1]));
        }
      }
    });

    test('a new backup uses 600,000 iterations by default', () {
      expect(backupIterations, 600000);
    });

    test('rejects a wrong password', () async {
      final bytes = await sealBackup({'x': 1}, _password, iterations: _iterations);
      expect(() => openBackup(bytes, 'Wrong-Horse-Battery-9'), throwsA(isA<WrongBackupPasswordException>()));
    });

    test('rejects changed contents', () async {
      final file = _file(await sealBackup({'x': 1}, _password, iterations: _iterations));
      final data = base64.decode(file['data'] as String);
      data[0] ^= 1;
      file['data'] = base64.encode(data);
      expect(() => openBackup(_bytes(file), _password), throwsA(isA<WrongBackupPasswordException>()));
    });

    test('rejects a changed header, because it is authenticated', () async {
      final file = _file(await sealBackup({'x': 1}, _password, iterations: _iterations));
      final iv = base64.decode(file['iv'] as String);
      iv[0] ^= 1;
      file['iv'] = base64.encode(iv);
      expect(() => openBackup(_bytes(file), _password), throwsA(isA<WrongBackupPasswordException>()));
    });

    test('rejects files that are not backups', () async {
      expect(() => openBackup(Uint8List.fromList(utf8.encode('hello')), _password),
          throwsA(isA<BackupException>().having((e) => e.message, 'message', contains('not an Offline Safe backup'))));
      expect(() => openBackup(_bytes({'format': 'something-else'}), _password),
          throwsA(isA<BackupException>()));
    });

    test('rejects a newer file version', () async {
      final file = _file(await sealBackup({'x': 1}, _password, iterations: _iterations));
      file['version'] = 2;
      expect(() => openBackup(_bytes(file), _password),
          throwsA(isA<BackupException>().having((e) => e.message, 'message', contains('newer version'))));
    });

    test('rejects too few iterations without deriving a key', () async {
      final file = _file(await sealBackup({'x': 1}, _password, iterations: _iterations));
      file['iterations'] = 1000;
      expect(() => openBackup(_bytes(file), _password),
          throwsA(isA<BackupException>().having((e) => e.message, 'message', contains('damaged'))));
    });
  });

  group('validateBackupPassword', () {
    test('needs at least 12 characters', () {
      expect(validateBackupPassword('Ab1!Ab1!Ab1'), isNotNull);
    });

    test('rejects long but easy passwords', () {
      expect(validateBackupPassword('aaaaaaaaaaaaaaaaaaaa'), isNotNull);
    });

    test('accepts a strong password', () {
      expect(validateBackupPassword(_password), isNull);
    });
  });

  group('BackupContents', () {
    test('round-trips through JSON', () {
      final json = jsonDecode(jsonEncode(_sample().toJson())) as Map<String, dynamic>;
      final back = BackupContents.fromJson(json);
      expect(back.sourceUser, 'alice');
      expect(back.entryCount, 1);
      expect(back.vaults.first.entries.single.fields['Password'], 'p@ss');
      expect(back.vaults.last.safeguard!.certificate, 'CERT');
      expect(back.vaults.last.safeguard!.config!['serverAddress'], 'https://sg.example.com');
      expect(back.avatar, base64.encode([1, 2, 3]));
    });

    test('a whole backup survives sealing and reading', () async {
      final bytes = await sealBackup(_sample().toJson(), _password, iterations: _iterations);
      final back = BackupContents.fromJson(await openBackup(bytes, _password));
      expect(back.vaults.map((v) => v.name), ['Home', 'Work']);
    });

    test('rejects a certificate without its private key', () {
      final json = _json();
      (((json['vaults'] as List)[1] as Map)['safeguard'] as Map).remove('privateKey');
      expect(() => BackupContents.fromJson(json), throwsA(isA<BackupException>()));
    });

    test('rejects duplicate vault ids', () {
      final json = _json();
      ((json['vaults'] as List)[1] as Map)['id'] = 'v1';
      expect(() => BackupContents.fromJson(json), throwsA(isA<BackupException>()));
    });

    test('rejects an unknown vault kind', () {
      final json = _json();
      ((json['vaults'] as List)[0] as Map)['kind'] = 'cloud';
      expect(() => BackupContents.fromJson(json), throwsA(isA<BackupException>()));
    });

    test('rejects a Setup without a server address', () {
      final json = _json();
      ((((json['vaults'] as List)[1] as Map)['safeguard'] as Map)['config'] as Map).remove('serverAddress');
      expect(() => BackupContents.fromJson(json), throwsA(isA<BackupException>()));
    });

    test('rejects contents of a newer version', () {
      final json = _json()..['version'] = 2;
      expect(() => BackupContents.fromJson(json),
          throwsA(isA<BackupException>().having((e) => e.message, 'message', contains('newer version'))));
    });
  });
}
