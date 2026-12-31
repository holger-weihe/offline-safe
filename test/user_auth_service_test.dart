import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/models/user.dart';
import 'package:sgpwmobile/services/data_encryption_service.dart';
import 'package:sgpwmobile/services/database_service.dart';
import 'package:sgpwmobile/services/user_auth_service.dart';

/// In-memory stand-in for the users table.
class FakeUserDatabase extends DatabaseService {
  final Map<String, User> users = {};

  @override
  Future<void> insertUser(User user) async => users[user.username] = user;

  @override
  Future<User?> getUser(String username) async => users[username];

  @override
  Future<void> updateUser(User user) async => users[user.username] = user;

  @override
  Future<void> updateLastLogin(String username) async {}

  @override
  Future<void> deleteUser(String username) async => users.remove(username);

  @override
  Future<List<User>> getAllUsers() async => users.values.toList();
}

/// A hash exactly as earlier versions wrote it.
String legacyHash(String password, String salt) {
  var hash = password;
  for (var i = 0; i < 10000; i++) {
    hash = sha256.convert(utf8.encode(hash + salt)).toString();
  }
  return '$salt:$hash';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const password = 'Corr3ct-horse!';
  late FakeUserDatabase db;

  /// Low PBKDF2 cost keeps the tests fast; the app uses the defaults.
  UserAuthService newService({int hashIterations = 1000}) => UserAuthService(
        databaseService: db,
        encryptionService: DataEncryptionService(pbkdf2Iterations: 1000),
        hashIterations: hashIterations,
      );

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    DataEncryptionService.lockAll();
    db = FakeUserDatabase();
  });

  test('new hashes use PBKDF2-SHA256 with a random salt', () async {
    final service = newService();
    await service.register(username: 'alice', password: password);
    await service.register(username: 'bob', password: password);

    final alice = db.users['alice']!.passwordHash;
    final bob = db.users['bob']!.passwordHash;
    expect(alice, startsWith(r'pbkdf2-sha256$1000$'));
    expect(alice.split(r'$'), hasLength(4));
    expect(alice, isNot(bob)); // same password, different salt
    expect(alice, isNot(contains(password)));
  });

  test('login accepts the right password and rejects a wrong one', () async {
    final service = newService();
    await service.register(username: 'alice', password: password);

    expect((await service.login(username: 'alice', password: 'Wr0ng-password!')).success, isFalse);
    expect((await service.login(username: 'alice', password: password)).success, isTrue);
  });

  test('a legacy hash still logs in and is replaced at that login', () async {
    db.users['alice'] = User(
      username: 'alice',
      passwordHash: legacyHash(password, '0123456789abcdef'),
      createdAt: DateTime(2025),
    );
    final service = newService();

    expect((await service.login(username: 'alice', password: 'Wr0ng-password!')).success, isFalse);
    expect(db.users['alice']!.passwordHash, startsWith('0123456789abcdef:'));

    expect((await service.login(username: 'alice', password: password)).success, isTrue);
    expect(db.users['alice']!.passwordHash, startsWith(r'pbkdf2-sha256$'));

    // And the new hash works
    DataEncryptionService.lockAll();
    expect((await service.login(username: 'alice', password: password)).success, isTrue);
  });

  test('a hash with fewer iterations than current is upgraded at login', () async {
    await newService(hashIterations: 500).register(username: 'alice', password: password);
    expect(db.users['alice']!.passwordHash, startsWith(r'pbkdf2-sha256$500$'));

    expect((await newService().login(username: 'alice', password: password)).success, isTrue);
    expect(db.users['alice']!.passwordHash, startsWith(r'pbkdf2-sha256$1000$'));
  });

  test('changing the password writes a new hash', () async {
    final service = newService();
    await service.register(username: 'alice', password: password);
    await service.login(username: 'alice', password: password);

    const newPassword = 'N3w-password!!';
    final result = await service.changePassword(
      username: 'alice',
      oldPassword: password,
      newPassword: newPassword,
    );
    expect(result.success, isTrue);
    expect((await service.login(username: 'alice', password: password)).success, isFalse);
    expect((await service.login(username: 'alice', password: newPassword)).success, isTrue);
  });

  test('a malformed stored hash never matches', () async {
    db.users['alice'] = User(
      username: 'alice',
      passwordHash: r'pbkdf2-sha256$not-a-number$x$y',
      createdAt: DateTime(2025),
    );
    expect((await newService().login(username: 'alice', password: password)).success, isFalse);
  });
  group('password login off', () {
    final secretA = List<int>.generate(32, (i) => i);
    final secretB = List<int>.generate(32, (i) => 100 + i);

    /// Registers alice (logged in) with two security keys.
    Future<DataEncryptionService> aliceWithTwoKeys() async {
      final service = newService();
      await service.register(username: 'alice', password: password);
      await service.login(username: 'alice', password: password);
      final enc = DataEncryptionService(pbkdf2Iterations: 1000);
      await enc.securityKeySalt('alice');
      await enc.addSecurityKey('alice', name: 'A', credentialId: 'a', secret: secretA);
      await enc.addSecurityKey('alice', name: 'B', credentialId: 'b', secret: secretB);
      return enc;
    }

    test('is refused without enough security keys', () async {
      final service = newService();
      await service.register(username: 'alice', password: password);
      final result = await service.disablePasswordLogin('alice');
      expect(result.success, isFalse);
      expect(result.message, contains('second security key'));
      expect((await service.login(username: 'alice', password: password)).success, isTrue);
    });

    test('removes the password hash, so the password no longer logs in', () async {
      await aliceWithTwoKeys();
      final service = newService();
      final result = await service.disablePasswordLogin('alice');
      expect(result.success, isTrue);
      expect(db.users['alice']!.passwordHash, isEmpty);
      expect(await service.isPasswordLoginDisabled('alice'), isTrue);

      DataEncryptionService.lockAll();
      expect((await service.login(username: 'alice', password: password)).success, isFalse);
    });

    test('can be turned on with a valid new password after a key unlock', () async {
      final enc = await aliceWithTwoKeys();
      final service = newService();
      await service.disablePasswordLogin('alice');
      DataEncryptionService.lockAll();

      expect((await service.enablePasswordLogin('alice', 'New-pass-123')).success, isFalse,
          reason: 'locked: needs a key or recovery code unlock first');
      await enc.unlockWithSecurityKey('alice', credentialId: 'b', secret: secretB);
      expect((await service.enablePasswordLogin('alice', 'short')).success, isFalse);

      final result = await service.enablePasswordLogin('alice', 'New-pass-123');
      expect(result.success, isTrue);
      expect(await service.isPasswordLoginDisabled('alice'), isFalse);

      DataEncryptionService.lockAll();
      expect((await service.login(username: 'alice', password: 'New-pass-123')).success, isTrue);
      expect((await service.login(username: 'alice', password: password)).success, isFalse);
    });
  });
  group('security key and recovery code login', () {
    final secretA = List<int>.generate(32, (i) => i);
    final secretB = List<int>.generate(32, (i) => 100 + i);

    /// Registers alice with two keys and a recovery code, then locks.
    Future<String> aliceReady({bool passwordOff = false}) async {
      final service = newService();
      await service.register(username: 'alice', password: password);
      await service.login(username: 'alice', password: password);
      final enc = DataEncryptionService(pbkdf2Iterations: 1000);
      await enc.securityKeySalt('alice');
      await enc.addSecurityKey('alice', name: 'A', credentialId: 'a', secret: secretA);
      await enc.addSecurityKey('alice', name: 'B', credentialId: 'b', secret: secretB);
      final code = await enc.createRecoveryCode('alice');
      if (passwordOff) await service.disablePasswordLogin('alice');
      DataEncryptionService.lockAll();
      return code;
    }

    test('the challenge lists all credentials and the salt', () async {
      await aliceReady();
      final service = newService();
      final challenge = await service.securityKeyChallenge('alice');
      expect(challenge!.credentialIds, ['a', 'b']);
      expect(challenge.salt, await DataEncryptionService().securityKeySalt('alice'));
      expect(await service.securityKeyChallenge('bob'), isNull);
    });

    test('only users with passkeys are offered for a login without a username', () async {
      await aliceReady();
      final service = newService();
      await service.register(username: 'bob', password: password);
      expect(await service.passkeyUsers(), isEmpty, reason: 'alice has keys but no passkey');

      await service.login(username: 'alice', password: password);
      final enc = DataEncryptionService(pbkdf2Iterations: 1000);
      final handle = await enc.passkeyUserHandle('alice');
      await enc.addSecurityKey('alice',
          name: 'P', credentialId: 'p', secret: List<int>.generate(32, (i) => 200 - i), passkey: true);
      DataEncryptionService.lockAll();

      final users = await service.passkeyUsers();
      expect(users, hasLength(1));
      expect(users.single.username, 'alice');
      expect(users.single.userHandle, handle);
      expect(users.single.credentialIds, ['p']);
      expect(users.single.salt, await enc.securityKeySalt('alice'));
    });

    test('a registered key logs in and unlocks the data key', () async {
      await aliceReady(passwordOff: true);
      final service = newService();
      final result = await service.loginWithSecurityKey('alice', credentialId: 'b', secret: secretB);
      expect(result.success, isTrue);
      expect(result.user!.username, 'alice');
      expect(DataEncryptionService().isUnlocked('alice'), isTrue);
    });

    test('a wrong key, unknown credential or user does not log in', () async {
      await aliceReady();
      final service = newService();
      expect((await service.loginWithSecurityKey('alice', credentialId: 'a', secret: secretB)).success, isFalse);
      expect((await service.loginWithSecurityKey('alice', credentialId: 'x', secret: secretA)).success, isFalse);
      expect((await service.loginWithSecurityKey('bob', credentialId: 'a', secret: secretA)).message,
          'User not found');
      expect(DataEncryptionService().isUnlocked('alice'), isFalse);
    });

    test('the recovery code logs in; a wrong one does not', () async {
      final code = await aliceReady(passwordOff: true);
      final service = newService();
      final wrong = await service.loginWithRecoveryCode('alice', 'AAAAA-AAAAA-AAAAA-AAAAA-AAAAA');
      expect(wrong.success, isFalse);
      expect(wrong.message, 'Wrong recovery code.');
      expect((await service.loginWithRecoveryCode('alice', code.toLowerCase())).success, isTrue);
    });

    test('password login is refused with a clear message while it is off', () async {
      await aliceReady(passwordOff: true);
      final result = await newService().login(username: 'alice', password: password);
      expect(result.success, isFalse);
      expect(result.message, contains('Password login is turned off'));
    });

    test('verifySecondFactor checks a key or the code', () async {
      final code = await aliceReady();
      final service = newService();
      expect(await service.verifySecondFactor('alice', credentialId: 'a', secret: secretA), isTrue);
      expect(await service.verifySecondFactor('alice', credentialId: 'a', secret: secretB), isFalse);
      expect(await service.verifySecondFactor('alice', recoveryCode: code), isTrue);
      expect(await service.verifySecondFactor('alice', recoveryCode: 'nope'), isFalse);
      expect(await service.verifySecondFactor('alice'), isFalse);
    });

    test('deleting needs the password unless confirmed with a key or code', () async {
      await aliceReady(passwordOff: true);
      final service = newService();
      expect((await service.deleteUser(username: 'alice')).success, isFalse);
      expect(db.users, contains('alice'));
      expect((await service.deleteUser(username: 'alice', confirmedWithSecondFactor: true)).success, isTrue);
      expect(db.users, isNot(contains('alice')));
    });
  });
}
