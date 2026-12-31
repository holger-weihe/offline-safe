import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/services/data_encryption_service.dart';
import 'package:sgpwmobile/services/security_key_service.dart';

class _NoBiometrics implements BiometricKeyProtector {
  @override
  Future<bool> isSupported() async => false;
  @override
  Future<Map<String, String>> wrap(String username, List<int> key, {required String reason}) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> unwrap(String username, Map<String, String> wrap, {required String reason}) =>
      throw UnimplementedError();
  @override
  Future<void> delete(String username) async {}
}

DataEncryptionService newService() =>
    DataEncryptionService(biometricKeyProtector: _NoBiometrics(), pbkdf2Iterations: 1000);

final _random = Random.secure();
Uint8List randomSecret() => Uint8List.fromList(List.generate(32, (_) => _random.nextInt(256)));

const storage = FlutterSecureStorage();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    DataEncryptionService.lockAll();
  });

  /// Unlocks alice with her password, adds one key and returns its secret.
  Future<Uint8List> aliceWithKey(DataEncryptionService s, {String cred = 'cred-A'}) async {
    if (!s.isUnlocked('alice')) await s.unlockWithPassword('alice', 'pw');
    await s.securityKeySalt('alice');
    final secret = randomSecret();
    await s.addSecurityKey('alice', name: 'Key $cred', credentialId: cred, secret: secret);
    return secret;
  }

  group('security keys', () {
    test('the salt is created once and then kept', () async {
      final s = newService();
      final salt = await s.securityKeySalt('alice');
      expect(base64Url.decode(base64Url.normalize(salt)), hasLength(32));
      expect(await s.securityKeySalt('alice'), salt);
      expect(await s.securityKeySalt('bob'), isNot(salt));
    });

    test('a registered key unlocks the same data key as the password', () async {
      final s = newService();
      final secret = await aliceWithKey(s);
      final cipher = await s.encryptData('vault-password', 'alice');

      DataEncryptionService.lock('alice');
      await s.unlockWithSecurityKey('alice', credentialId: 'cred-A', secret: secret);
      expect(await s.decryptData(cipher, 'alice'), 'vault-password');
    });

    test('adding a key needs the data key unlocked and the salt first', () async {
      final s = newService();
      expect(
        () => s.addSecurityKey('alice', name: 'k', credentialId: 'c', secret: randomSecret()),
        throwsA(isA<EncryptionLockedException>()),
      );
      await s.unlockWithPassword('alice', 'pw');
      expect(
        () => s.addSecurityKey('alice', name: 'k', credentialId: 'c', secret: randomSecret()),
        throwsStateError,
      );
    });

    test('secrets must have 32 bytes', () async {
      final s = newService();
      await s.unlockWithPassword('alice', 'pw');
      await s.securityKeySalt('alice');
      expect(
        () => s.addSecurityKey('alice', name: 'k', credentialId: 'c', secret: [1, 2, 3]),
        throwsArgumentError,
      );
    });

    test('a wrong secret or unknown credential does not unlock', () async {
      final s = newService();
      await aliceWithKey(s);
      DataEncryptionService.lock('alice');

      await expectLater(
        s.unlockWithSecurityKey('alice', credentialId: 'cred-A', secret: randomSecret()),
        throwsA(isA<SecurityKeyUnlockException>()
            .having((e) => e.code, 'code', SecurityKeyUnlockException.wrongSecret)),
      );
      await expectLater(
        s.unlockWithSecurityKey('alice', credentialId: 'cred-X', secret: randomSecret()),
        throwsA(isA<SecurityKeyUnlockException>()
            .having((e) => e.code, 'code', SecurityKeyUnlockException.unknownKey)),
      );
      expect(s.isUnlocked('alice'), isFalse);
    });

    test('keys are listed with name and credential; the wrap is not exposed', () async {
      final s = newService();
      await aliceWithKey(s, cred: 'cred-A');
      await aliceWithKey(s, cred: 'cred-B');
      final keys = await s.securityKeys('alice');
      expect(keys.map((k) => k.credentialId), ['cred-A', 'cred-B']);
      expect(keys.first.name, 'Key cred-A');
      expect(keys.first.toJson().keys, isNot(contains('ct')));
    });

    test('registering the same credential again replaces it', () async {
      final s = newService();
      await aliceWithKey(s, cred: 'cred-A');
      final newer = await aliceWithKey(s, cred: 'cred-A');
      expect(await s.securityKeys('alice'), hasLength(1));
      DataEncryptionService.lock('alice');
      await s.unlockWithSecurityKey('alice', credentialId: 'cred-A', secret: newer);
    });

    test('a removed key no longer unlocks', () async {
      final s = newService();
      final secret = await aliceWithKey(s);
      final id = (await s.securityKeys('alice')).single.id;
      await s.removeSecurityKey('alice', id);
      DataEncryptionService.lock('alice');
      await expectLater(
        s.unlockWithSecurityKey('alice', credentialId: 'cred-A', secret: secret),
        throwsA(isA<SecurityKeyUnlockException>()),
      );
    });

    test('the secret is not stored', () async {
      final s = newService();
      final secret = await aliceWithKey(s);
      final all = (await storage.readAll()).values.join();
      expect(all, isNot(contains(base64.encode(secret))));
      expect(all, isNot(contains(base64Url.encode(secret).replaceAll('=', ''))));
    });
  });

  group('passkeys', () {
    test('the user handle is created once and differs between users', () async {
      final s = newService();
      final handle = await s.passkeyUserHandle('alice');
      expect(base64Url.decode(base64Url.normalize(handle)), hasLength(16));
      expect(await s.passkeyUserHandle('alice'), handle);
      expect(await s.passkeyUserHandle('bob'), isNot(handle));
    });

    test('a key added as a passkey is marked and kept so', () async {
      final s = newService();
      await s.unlockWithPassword('alice', 'pw');
      await s.securityKeySalt('alice');
      await s.addSecurityKey('alice',
          name: 'Yubi', credentialId: 'cred-P', secret: randomSecret(), passkey: true);
      await aliceWithKey(s, cred: 'cred-N');
      final keys = await s.securityKeys('alice');
      expect({for (final k in keys) k.credentialId: k.passkey}, {'cred-P': true, 'cred-N': false});
    });

    test('the lookup names only passkeys, with handle and salt', () async {
      final s = newService();
      await aliceWithKey(s, cred: 'cred-N');
      final handle = await s.passkeyUserHandle('alice');
      expect(await s.passkeyLookup('alice'), isNull, reason: 'no passkey yet');

      await s.addSecurityKey('alice',
          name: 'Yubi', credentialId: 'cred-P', secret: randomSecret(), passkey: true);
      final lookup = await s.passkeyLookup('alice');
      expect(lookup, isNotNull);
      expect(lookup!.userHandle, handle);
      expect(lookup.salt, await s.securityKeySalt('alice'));
      expect(lookup.credentialIds, ['cred-P']);
    });

    test('a passkey unlocks like any key, and not after removal', () async {
      final s = newService();
      await s.unlockWithPassword('alice', 'pw');
      await s.securityKeySalt('alice');
      final secret = randomSecret();
      final entry = await s.addSecurityKey('alice',
          name: 'Yubi', credentialId: 'cred-P', secret: secret, passkey: true);
      DataEncryptionService.lockAll();
      await s.unlockWithSecurityKey('alice', credentialId: 'cred-P', secret: secret);
      expect(s.isUnlocked('alice'), isTrue);

      await s.removeSecurityKey('alice', entry.id);
      expect(await s.passkeyLookup('alice'), isNull);
    });
  });

  group('recovery code', () {
    test('looks like XXXXX-XXXXX-XXXXX-XXXXX-XXXXX without confusable characters', () {
      for (var i = 0; i < 50; i++) {
        final code = DataEncryptionService.generateRecoveryCode();
        expect(code, matches(RegExp(r'^[A-HJKMNP-Z2-9]{5}(-[A-HJKMNP-Z2-9]{5}){4}$')));
      }
      expect(DataEncryptionService.generateRecoveryCode(),
          isNot(DataEncryptionService.generateRecoveryCode()));
    });

    test('unlocks the data key, ignoring case, spaces and dashes', () async {
      final s = newService();
      await s.unlockWithPassword('alice', 'pw');
      final cipher = await s.encryptData('x', 'alice');
      final code = await s.createRecoveryCode('alice');
      expect(await s.hasRecoveryCode('alice'), isTrue);

      DataEncryptionService.lock('alice');
      final typed = ' ${code.toLowerCase().replaceAll('-', ' ')} ';
      await s.unlockWithRecoveryCode('alice', typed);
      expect(await s.decryptData(cipher, 'alice'), 'x');
    });

    test('a wrong or replaced code does not unlock', () async {
      final s = newService();
      await s.unlockWithPassword('alice', 'pw');
      final first = await s.createRecoveryCode('alice');
      await s.createRecoveryCode('alice');
      DataEncryptionService.lock('alice');

      await expectLater(s.unlockWithRecoveryCode('alice', first), throwsA(isA<RecoveryCodeException>()));
      await expectLater(
          s.unlockWithRecoveryCode('alice', 'AAAAA-AAAAA-AAAAA-AAAAA-AAAAA'), throwsA(isA<RecoveryCodeException>()));
      await expectLater(s.unlockWithRecoveryCode('bob', first), throwsA(isA<RecoveryCodeException>()));
    });

    test('is not stored as is', () async {
      final s = newService();
      await s.unlockWithPassword('alice', 'pw');
      final code = await s.createRecoveryCode('alice');
      final all = (await storage.readAll()).values.join();
      expect(all, isNot(contains(code)));
      expect(all, isNot(contains(DataEncryptionService.normalizeRecoveryCode(code))));
    });
  });

  group('password login off', () {
    test('needs two keys, or one key and the recovery code', () {
      expect(DataEncryptionService.canDisablePasswordLogin(0, true), isFalse);
      expect(DataEncryptionService.canDisablePasswordLogin(1, false), isFalse);
      expect(DataEncryptionService.canDisablePasswordLogin(1, true), isTrue);
      expect(DataEncryptionService.canDisablePasswordLogin(2, false), isTrue);
    });

    test('is refused with only one key', () async {
      final s = newService();
      await aliceWithKey(s);
      await expectLater(s.disablePasswordLogin('alice'), throwsA(isA<LoginMethodRequiredException>()));
      expect(await s.isPasswordLoginDisabled('alice'), isFalse);
    });

    test('removes the password wrap, so the password no longer unlocks', () async {
      final s = newService();
      final secret = await aliceWithKey(s);
      await s.createRecoveryCode('alice');
      await s.disablePasswordLogin('alice');
      expect(await s.isPasswordLoginDisabled('alice'), isTrue);
      expect(await storage.read(key: 'dek_pw_alice'), isNull);

      DataEncryptionService.lock('alice');
      // Must not quietly create a new data key either.
      await expectLater(s.unlockWithPassword('alice', 'pw'), throwsA(isA<PasswordLoginDisabledException>()));
      expect(s.isUnlocked('alice'), isFalse);
      await s.unlockWithSecurityKey('alice', credentialId: 'cred-A', secret: secret);
    });

    test('keeps enough ways in: removing a key or the code is refused', () async {
      final s = newService();
      await aliceWithKey(s, cred: 'cred-A');
      await aliceWithKey(s, cred: 'cred-B');
      await s.createRecoveryCode('alice');
      await s.disablePasswordLogin('alice');

      final keys = await s.securityKeys('alice');
      await s.removeSecurityKey('alice', keys[0].id); // key B + code remain
      await expectLater(s.removeSecurityKey('alice', keys[1].id), throwsA(isA<LoginMethodRequiredException>()));
      await expectLater(s.deleteRecoveryCode('alice'), throwsA(isA<LoginMethodRequiredException>()));
      expect(await s.securityKeys('alice'), hasLength(1));
      expect(await s.hasRecoveryCode('alice'), isTrue);
    });

    test('can be turned on again with a new password after a key unlock', () async {
      final s = newService();
      final secret = await aliceWithKey(s);
      await s.createRecoveryCode('alice');
      final cipher = await s.encryptData('x', 'alice');
      await s.disablePasswordLogin('alice');
      DataEncryptionService.lock('alice');

      await expectLater(s.enablePasswordLogin('alice', 'new'), throwsA(isA<EncryptionLockedException>()));
      await s.unlockWithSecurityKey('alice', credentialId: 'cred-A', secret: secret);
      await s.enablePasswordLogin('alice', 'new');
      DataEncryptionService.lock('alice');

      await s.unlockWithPassword('alice', 'new');
      expect(await s.decryptData(cipher, 'alice'), 'x');
    });
  });

  test('deleting the user removes keys, recovery code and the switch', () async {
    final s = newService();
    await aliceWithKey(s);
    await s.createRecoveryCode('alice');
    await s.disablePasswordLogin('alice');
    await s.deleteKey('alice');
    expect(await storage.readAll(), isEmpty);
  });

  test('a new data key drops wraps of the old one', () async {
    final s = newService();
    await aliceWithKey(s);
    await s.createRecoveryCode('alice');
    // The password wrap is lost (e.g. damaged): the next password login
    // creates a new data key, which the old key and code cannot open.
    await storage.delete(key: 'dek_pw_alice');
    DataEncryptionService.lock('alice');
    await s.unlockWithPassword('alice', 'pw');
    expect(await s.securityKeys('alice'), isEmpty);
    expect(await s.hasRecoveryCode('alice'), isFalse);
  });

  group('SecurityKeyException', () {
    test('every known code has its own message', () {
      const codes = [
        SecurityKeyException.cancelled,
        SecurityKeyException.timeout,
        SecurityKeyException.pinRequired,
        SecurityKeyException.wrongPin,
        SecurityKeyException.pinBlocked,
        SecurityKeyException.pinAuthBlocked,
        SecurityKeyException.pinNotSet,
        SecurityKeyException.pinPolicy,
        SecurityKeyException.wrongKey,
        SecurityKeyException.alreadyRegistered,
        SecurityKeyException.notSupported,
        SecurityKeyException.denied,
        SecurityKeyException.storeFull,
        SecurityKeyException.passkeyNotSupported,
        SecurityKeyException.noPasskey,
        SecurityKeyException.deleteNotSupported,
      ];
      final fallback = SecurityKeyException('SOMETHING_ELSE').userMessage;
      final messages = codes.map((c) => SecurityKeyException(c).userMessage).toSet();
      expect(messages, hasLength(codes.length));
      expect(messages, isNot(contains(fallback)));
    });

    test('a key that cannot delete passkeys points to a reset, not a tool', () {
      final message = SecurityKeyException(SecurityKeyException.deleteNotSupported).userMessage;
      expect(message, contains('resetting'));
      expect(message, isNot(contains('vendor')));
    });

    test('a registration can delete its passkey unless the key says otherwise', () {
      final secret = Uint8List(32);
      expect(SecurityKeyRegistration('id', secret).canDeletePasskey, isTrue);
      expect(SecurityKeyRegistration('id', secret, canDeletePasskey: false).canDeletePasskey, isFalse);
    });

    test('details stay out of the user message', () {
      final e = SecurityKeyException('FAILED', 'IOException: internal detail');
      expect(e.userMessage, isNot(contains('IOException')));
      expect(e.toString(), contains('IOException'));
    });

    test('secrets are decoded from base64url without padding', () {
      final secret = randomSecret();
      final text = base64Url.encode(secret).replaceAll('=', '');
      expect(SecurityKeyService.decodeSecret(text), secret);
    });
  });
}
