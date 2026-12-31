import 'dart:convert';
import 'dart:math' show Random;
import 'dart:io' show Platform;
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as encrypt;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../utils/app_log.dart';
import '../utils/pbkdf2.dart';
import '../utils/storage_scope.dart';

/// Encrypts sensitive data stored in the local database (cached passwords).
///
/// Each local user has a random 256-bit data key. The data key is never
/// stored as is; it is only stored wrapped (encrypted) by:
///
/// * the user's app password: AES-256-GCM with a key derived by
///   PBKDF2-HMAC-SHA256, see [unlockWithPassword];
/// * when biometric login is on, by a platform key that only biometrics can
///   unlock, and that stops working when the enrolled fingerprints or faces
///   change, see [unlockWithBiometric]: on Android a Keystore key that needs
///   a strong fingerprint check for every use, on iOS a Keychain item that
///   only Face ID / Touch ID can read.
///
/// After a successful login the data key is held in memory until [lock].
/// While a user is locked, [encryptData] and [decryptData] throw
/// [EncryptionLockedException].
///
/// Data format (v2): `{"v":2,"iv":"<base64 12-byte nonce>","ct":"<base64 ciphertext+tag>"}`
///
/// Legacy data format (v1, no "v" field) used AES-CTR with a key derived only
/// from SHA-256(username). It is still readable so existing caches can be
/// migrated, see [isLegacyFormat]; new data is never written in that format.
class DataEncryptionService {
  /// Earlier versions stored the data key itself here (protected only by the
  /// device). It is wrapped by the password on the next password login and
  /// then deleted.
  static const String _legacyKeyPrefix = 'data_encryption_key_v2_';
  static const String _passwordWrapPrefix = 'dek_pw_';
  static const String _biometricWrapPrefix = 'dek_bio_';
  static const String _securityKeysPrefix = 'dek_fido_';
  static const String _recoveryWrapPrefix = 'dek_rc_';
  static const String _passwordOffPrefix = 'dek_pw_off_';

  static const int _recoveryGroups = 5;
  static const int _recoveryGroupLength = 5;
  // 31 characters, without 0/O and 1/I/L.
  static const String _recoveryAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

  /// On other platforms (no biometric-bound key), biometric login keeps the
  /// data key here, protected by the device's secure storage only.
  static const String _deviceKeyPrefix = 'dek_device_';

  static const int _currentVersion = 2;
  // Stored in each wrap, so it can be raised later without a migration.
  static const int defaultPbkdf2Iterations = 100000;

  /// Unlocked data keys, shared by all instances (several screens create
  /// their own instance).
  static final Map<String, encrypt.Key> _unlockedKeys = {};

  final FlutterSecureStorage _storage;
  final BiometricKeyProtector _biometric;
  final int _pbkdf2Iterations;

  DataEncryptionService({
    FlutterSecureStorage? storage,
    BiometricKeyProtector? biometricKeyProtector,
    this._pbkdf2Iterations = defaultPbkdf2Iterations,
  })  : _storage = storage ??
            const FlutterSecureStorage(
              iOptions: IOSOptions(
                // Not synced to iCloud / not restored onto another device
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            ),
        _biometric = biometricKeyProtector ?? PlatformBiometricKeyProtector();

  // ---------------------------------------------------------------------------
  // Unlocking and locking
  // ---------------------------------------------------------------------------

  bool isUnlocked(String username) => _unlockedKeys.containsKey(StorageScope.ownerOf(username));

  /// Forget the user's data key (on logout).
  static void lock(String username) => _unlockedKeys.remove(username);

  /// Forget all data keys.
  static void lockAll() => _unlockedKeys.clear();

  /// Unlock the user's data key with their app password. Call after the
  /// password was verified (login, registration).
  ///
  /// Creates the data key on first use, or adopts the key an earlier version
  /// stored unwrapped, and stores it wrapped by [password].
  Future<void> unlockWithPassword(String username, String password) async {
    if (await isPasswordLoginDisabled(username)) {
      throw PasswordLoginDisabledException();
    }
    final wrapJson = await _storage.read(key: '$_passwordWrapPrefix$username');
    if (wrapJson != null) {
      try {
        _unlockedKeys[username] = await _unwrapWithPassword(wrapJson, password);
        await _deleteLegacyKey(username);
        return;
      } catch (e) {
        // Only possible if the wrap is damaged: the password was verified.
        appLog('[CRYPTO] Password-wrapped data key unreadable: ${e.runtimeType}');
      }
    }

    var key = await _readLegacyKey(username);
    if (key == null) {
      // New user, or the old key is lost. Anything encrypted before can't be
      // read any more; cached passwords are simply fetched again online.
      key = encrypt.Key.fromSecureRandom(32);
      await _deleteBiometricWraps(username);
      await _deleteSecondFactorWraps(username);
    }
    await _storage.write(
      key: '$_passwordWrapPrefix$username',
      value: await _wrapWithPassword(key, password),
    );
    await _deleteLegacyKey(username);
    _unlockedKeys[username] = key;
  }

  /// Re-wrap the data key after the app password changed.
  Future<void> changePassword(String username, String oldPassword, String newPassword) async {
    if (!isUnlocked(username)) {
      await unlockWithPassword(username, oldPassword);
    }
    await _storage.write(
      key: '$_passwordWrapPrefix$username',
      value: await _wrapWithPassword(_unlockedKeys[username]!, newPassword),
    );
  }

  /// Whether this platform binds the data key to biometrics (Android, iOS).
  /// Elsewhere biometric login keeps the data key in device storage, and
  /// the caller must check biometrics itself.
  Future<bool> usesBiometricBoundKey() => _biometric.isSupported();

  /// Whether biometric login has a wrapped data key for this user.
  Future<bool> hasBiometricKey(String username) async {
    if (await _biometric.isSupported()) {
      return await _storage.read(key: '$_biometricWrapPrefix$username') != null;
    }
    return await _storage.read(key: '$_deviceKeyPrefix$username') != null;
  }

  /// Store the (unlocked) data key for biometric login. On Android and iOS this
  /// shows the biometric prompt: the key is wrapped by a new Keystore key or Keychain item
  /// that only biometrics can unlock.
  ///
  /// Throws [BiometricKeyException] if cancelled or not possible.
  Future<void> enableBiometric(String username, {required String reason}) async {
    final key = _unlockedKeys[username];
    if (key == null) throw EncryptionLockedException();

    if (await _biometric.isSupported()) {
      final wrap = await _biometric.wrap(username, key.bytes, reason: reason);
      await _storage.write(key: '$_biometricWrapPrefix$username', value: jsonEncode(wrap));
    } else {
      await _storage.write(key: '$_deviceKeyPrefix$username', value: base64.encode(key.bytes));
    }
  }

  /// Remove what biometric login needs to unlock the data key.
  Future<void> disableBiometric(String username) => _deleteBiometricWraps(username);

  /// Unlock the user's data key for biometric login.
  ///
  /// On Android and iOS this shows the biometric prompt itself, and a successful
  /// unlock is the proof that the user's face or fingerprint was recognised.
  /// Elsewhere the caller must have checked biometrics first.
  ///
  /// Throws [BiometricKeyException]; code [BiometricKeyException.invalidated]
  /// means the enrolled faces or fingerprints changed and the stored wrap was deleted.
  Future<void> unlockWithBiometric(String username, {required String reason}) async {
    if (await _biometric.isSupported()) {
      final wrapJson = await _storage.read(key: '$_biometricWrapPrefix$username');
      if (wrapJson == null) {
        throw BiometricKeyException(BiometricKeyException.notSetUp);
      }
      final wrap = Map<String, String>.from(jsonDecode(wrapJson) as Map);
      try {
        final bytes = await _biometric.unwrap(username, wrap, reason: reason);
        _unlockedKeys[username] = encrypt.Key(bytes);
      } on BiometricKeyException catch (e) {
        if (e.code == BiometricKeyException.invalidated) {
          await _deleteBiometricWraps(username);
        }
        rethrow;
      }
      return;
    }

    final stored = await _storage.read(key: '$_deviceKeyPrefix$username');
    if (stored == null) {
      throw BiometricKeyException(BiometricKeyException.notSetUp);
    }
    _unlockedKeys[username] = encrypt.Key(base64.decode(stored));
  }

  // ---------------------------------------------------------------------------
  // Security keys and recovery code
  // ---------------------------------------------------------------------------

  /// Whether the user turned password login off (only possible with enough
  /// security keys and/or a recovery code, see [canDisablePasswordLogin]).
  Future<bool> isPasswordLoginDisabled(String username) async =>
      await _storage.read(key: '$_passwordOffPrefix$username') != null;

  /// Password login may only be turned off while at least two other ways in
  /// remain: two security keys, or one security key and the recovery code.
  static bool canDisablePasswordLogin(int securityKeyCount, bool hasRecoveryCode) =>
      securityKeyCount >= 2 || (securityKeyCount >= 1 && hasRecoveryCode);

  /// The salt sent to every security key of this user (hmac-secret). It is
  /// created on first use and kept, so one request can name all of the
  /// user's keys and whichever key is presented answers.
  Future<String> securityKeySalt(String username) async {
    final record = await _readSecurityKeys(username);
    final salt = record['salt'] as String?;
    if (salt != null) return salt;
    final created = base64Url.encode(encrypt.IV.fromSecureRandom(32).bytes).replaceAll('=', '');
    record['salt'] = created;
    await _writeSecurityKeys(username, record);
    return created;
  }

  /// The user handle stored with this user's passkeys (base64url, 16 random
  /// bytes). It is created on first use and kept; a passkey on a key names
  /// its user by it, so a login needs no username.
  Future<String> passkeyUserHandle(String username) async {
    final record = await _readSecurityKeys(username);
    final handle = record['uid'] as String?;
    if (handle != null) return handle;
    final created = base64Url.encode(encrypt.IV.fromSecureRandom(16).bytes).replaceAll('=', '');
    record['uid'] = created;
    await _writeSecurityKeys(username, record);
    return created;
  }

  /// What a login without a username needs to find this user's passkeys:
  /// the user handle, the salt and the passkeys' credential ids. Null if the
  /// user has no passkeys.
  Future<({String userHandle, String salt, List<String> credentialIds})?> passkeyLookup(
      String username) async {
    final record = await _readSecurityKeys(username);
    final handle = record['uid'] as String?;
    final salt = record['salt'] as String?;
    final ids = [
      for (final k in (record['keys'] as List? ?? const []))
        if ((k as Map)['rk'] == true) k['cred'] as String,
    ];
    if (handle == null || salt == null || ids.isEmpty) return null;
    return (userHandle: handle, salt: salt, credentialIds: ids);
  }

  /// The user's registered security keys, oldest first.
  Future<List<SecurityKeyEntry>> securityKeys(String username) async {
    final record = await _readSecurityKeys(username);
    return [
      for (final k in (record['keys'] as List? ?? const []))
        SecurityKeyEntry.fromJson(Map<String, dynamic>.from(k as Map)),
    ];
  }

  /// Store the (unlocked) data key wrapped by a new security key's secret:
  /// the hmac-secret output for [securityKeySalt] and [credentialId].
  Future<SecurityKeyEntry> addSecurityKey(
    String username, {
    required String name,
    required String credentialId,
    required List<int> secret,
    bool passkey = false,
  }) async {
    final key = _unlockedKeys[username];
    if (key == null) throw EncryptionLockedException();
    _checkSecret(secret);

    final record = await _readSecurityKeys(username);
    if (record['salt'] == null) {
      throw StateError('securityKeySalt() must be read before registering a key');
    }
    final keys = List<Map<String, dynamic>>.from(
        (record['keys'] as List? ?? const []).map((k) => Map<String, dynamic>.from(k as Map)));
    keys.removeWhere((k) => k['cred'] == credentialId);

    final iv = encrypt.IV.fromSecureRandom(12);
    final wrapped = _secretEncrypter(secret).encryptBytes(key.bytes, iv: iv);
    final entry = SecurityKeyEntry(
      id: base64Url.encode(encrypt.IV.fromSecureRandom(9).bytes),
      name: name.trim().isEmpty ? 'Security key' : name.trim(),
      credentialId: credentialId,
      added: DateTime.now().toUtc(),
      passkey: passkey,
    );
    keys.add({
      ...entry.toJson(),
      'iv': base64.encode(iv.bytes),
      'ct': wrapped.base64,
    });
    record['keys'] = keys;
    await _writeSecurityKeys(username, record);
    return entry;
  }

  /// Remove a security key. Refused with [LoginMethodRequiredException] if
  /// password login is off and too few ways in would remain.
  Future<void> removeSecurityKey(String username, String id) async {
    final record = await _readSecurityKeys(username);
    final keys = List<Map<String, dynamic>>.from(
        (record['keys'] as List? ?? const []).map((k) => Map<String, dynamic>.from(k as Map)));
    final remaining = keys.where((k) => k['id'] != id).toList();
    if (remaining.length == keys.length) return;
    if (await isPasswordLoginDisabled(username) &&
        !canDisablePasswordLogin(remaining.length, await hasRecoveryCode(username))) {
      throw LoginMethodRequiredException();
    }
    record['keys'] = remaining;
    await _writeSecurityKeys(username, record);
  }

  /// Unlock the data key with the secret a security key returned.
  ///
  /// Throws [SecurityKeyUnlockException]: [SecurityKeyUnlockException.unknownKey]
  /// if the credential is not registered for this user,
  /// [SecurityKeyUnlockException.wrongSecret] if the secret does not open it.
  Future<void> unlockWithSecurityKey(
    String username, {
    required String credentialId,
    required List<int> secret,
  }) async {
    _checkSecret(secret);
    final record = await _readSecurityKeys(username);
    final match = (record['keys'] as List? ?? const [])
        .map((k) => Map<String, dynamic>.from(k as Map))
        .where((k) => k['cred'] == credentialId)
        .firstOrNull;
    if (match == null) {
      throw SecurityKeyUnlockException(SecurityKeyUnlockException.unknownKey);
    }
    try {
      final bytes = _secretEncrypter(secret).decryptBytes(
        encrypt.Encrypted.fromBase64(match['ct'] as String),
        iv: encrypt.IV(base64.decode(match['iv'] as String)),
      );
      _unlockedKeys[username] = encrypt.Key(Uint8List.fromList(bytes));
    } catch (e) {
      throw SecurityKeyUnlockException(SecurityKeyUnlockException.wrongSecret);
    }
  }

  Future<bool> hasRecoveryCode(String username) async =>
      await _storage.read(key: '$_recoveryWrapPrefix$username') != null;

  /// Create a new recovery code for the (unlocked) data key, replacing any
  /// earlier one. The code is returned once and never stored as is.
  Future<String> createRecoveryCode(String username) async {
    final key = _unlockedKeys[username];
    if (key == null) throw EncryptionLockedException();
    final code = generateRecoveryCode();
    await _storage.write(
      key: '$_recoveryWrapPrefix$username',
      value: await _wrapWithPassword(key, normalizeRecoveryCode(code)),
    );
    return code;
  }

  /// Delete the recovery code. Refused with [LoginMethodRequiredException] if
  /// password login is off and too few ways in would remain.
  Future<void> deleteRecoveryCode(String username) async {
    if (await isPasswordLoginDisabled(username) &&
        !canDisablePasswordLogin((await securityKeys(username)).length, false)) {
      throw LoginMethodRequiredException();
    }
    await _storage.delete(key: '$_recoveryWrapPrefix$username');
  }

  /// Unlock the data key with the recovery code. Spaces, dashes and case do
  /// not matter. Throws [RecoveryCodeException] if there is no code or it
  /// does not match.
  Future<void> unlockWithRecoveryCode(String username, String code) async {
    final wrapJson = await _storage.read(key: '$_recoveryWrapPrefix$username');
    if (wrapJson == null) throw RecoveryCodeException();
    try {
      _unlockedKeys[username] = await _unwrapWithPassword(wrapJson, normalizeRecoveryCode(code));
    } catch (e) {
      throw RecoveryCodeException();
    }
  }

  /// Turn password login off: the password-wrapped data key is deleted, so
  /// only security keys, the recovery code (and biometrics, if on) open it.
  /// Throws [LoginMethodRequiredException] if [canDisablePasswordLogin] is
  /// not met.
  Future<void> disablePasswordLogin(String username) async {
    if (!canDisablePasswordLogin(
        (await securityKeys(username)).length, await hasRecoveryCode(username))) {
      throw LoginMethodRequiredException();
    }
    await _storage.write(key: '$_passwordOffPrefix$username', value: '1');
    await _storage.delete(key: '$_passwordWrapPrefix$username');
  }

  /// Turn password login on again with a new password. The data key must be
  /// unlocked (by a security key or the recovery code).
  Future<void> enablePasswordLogin(String username, String password) async {
    final key = _unlockedKeys[username];
    if (key == null) throw EncryptionLockedException();
    await _storage.write(
      key: '$_passwordWrapPrefix$username',
      value: await _wrapWithPassword(key, password),
    );
    await _storage.delete(key: '$_passwordOffPrefix$username');
  }

  /// A new random recovery code: 25 characters in five groups (about 124 bits),
  /// without easily confused characters (0/O, 1/I/L).
  static String generateRecoveryCode() {
    final random = Random.secure();
    final groups = List.generate(
      _recoveryGroups,
      (_) => List.generate(
          _recoveryGroupLength, (_) => _recoveryAlphabet[random.nextInt(_recoveryAlphabet.length)]).join(),
    );
    return groups.join('-');
  }

  /// The form a recovery code is wrapped with: upper case, without spaces
  /// and dashes.
  static String normalizeRecoveryCode(String code) =>
      code.toUpperCase().replaceAll(RegExp(r'[\s-]'), '');

  static void _checkSecret(List<int> secret) {
    if (secret.length != 32) {
      throw ArgumentError('A security key secret has 32 bytes, not ${secret.length}');
    }
  }

  /// AES-256-GCM keyed by a security key's secret, separated from any other
  /// use of that secret by HMAC with a fixed label.
  static encrypt.Encrypter _secretEncrypter(List<int> secret) {
    final kek = Hmac(sha256, secret).convert(utf8.encode('offline-safe/data-key-wrap/v1')).bytes;
    return encrypt.Encrypter(
        encrypt.AES(encrypt.Key(Uint8List.fromList(kek)), mode: encrypt.AESMode.gcm));
  }

  Future<Map<String, dynamic>> _readSecurityKeys(String username) async {
    final json = await _storage.read(key: '$_securityKeysPrefix$username');
    if (json == null) return {'v': 1};
    return Map<String, dynamic>.from(jsonDecode(json) as Map);
  }

  Future<void> _writeSecurityKeys(String username, Map<String, dynamic> record) =>
      _storage.write(key: '$_securityKeysPrefix$username', value: jsonEncode(record));

  Future<void> _deleteSecondFactorWraps(String username) async {
    await _storage.delete(key: '$_securityKeysPrefix$username');
    await _storage.delete(key: '$_recoveryWrapPrefix$username');
    await _storage.delete(key: '$_passwordOffPrefix$username');
  }

  /// Delete all of the user's key material (call when the local user is
  /// deleted). Anything still encrypted with it becomes permanently unreadable.
  Future<void> deleteKey(String username) async {
    _unlockedKeys.remove(username);
    await _storage.delete(key: '$_passwordWrapPrefix$username');
    await _deleteLegacyKey(username);
    await _deleteBiometricWraps(username);
    await _deleteSecondFactorWraps(username);
  }

  // ---------------------------------------------------------------------------
  // Key wrapping
  // ---------------------------------------------------------------------------

  Future<String> _wrapWithPassword(encrypt.Key key, String password) async {
    final salt = encrypt.IV.fromSecureRandom(16).bytes;
    final kek = await _deriveKek(password, salt, _pbkdf2Iterations);
    final iv = encrypt.IV.fromSecureRandom(12);
    final encrypter = encrypt.Encrypter(encrypt.AES(encrypt.Key(kek), mode: encrypt.AESMode.gcm));
    final wrapped = encrypter.encryptBytes(key.bytes, iv: iv);
    return jsonEncode({
      'v': 1,
      'kdf': 'pbkdf2-sha256',
      'iter': _pbkdf2Iterations,
      'salt': base64.encode(salt),
      'iv': base64.encode(iv.bytes),
      'ct': wrapped.base64,
    });
  }

  Future<encrypt.Key> _unwrapWithPassword(String wrapJson, String password) async {
    final wrap = jsonDecode(wrapJson) as Map<String, dynamic>;
    final kek = await _deriveKek(
      password,
      base64.decode(wrap['salt'] as String),
      wrap['iter'] as int,
    );
    final encrypter = encrypt.Encrypter(encrypt.AES(encrypt.Key(kek), mode: encrypt.AESMode.gcm));
    final bytes = encrypter.decryptBytes(
      encrypt.Encrypted.fromBase64(wrap['ct'] as String),
      iv: encrypt.IV(base64.decode(wrap['iv'] as String)),
    );
    return encrypt.Key(Uint8List.fromList(bytes));
  }

  static Future<Uint8List> _deriveKek(String password, Uint8List salt, int iterations) =>
      pbkdf2Sha256(password, salt, iterations);

  Future<encrypt.Key?> _readLegacyKey(String username) async {
    try {
      final stored = await _storage.read(key: '$_legacyKeyPrefix$username');
      return stored == null ? null : encrypt.Key(base64.decode(stored));
    } catch (e) {
      appLog('[CRYPTO] Legacy data key unreadable: ${e.runtimeType}');
      return null;
    }
  }

  Future<void> _deleteLegacyKey(String username) =>
      _storage.delete(key: '$_legacyKeyPrefix$username');

  Future<void> _deleteBiometricWraps(String username) async {
    await _storage.delete(key: '$_biometricWrapPrefix$username');
    await _storage.delete(key: '$_deviceKeyPrefix$username');
    try {
      if (await _biometric.isSupported()) {
        await _biometric.delete(username);
      }
    } catch (e) {
      appLog('[CRYPTO] Could not delete biometric key: ${e.runtimeType}');
    }
  }

  // ---------------------------------------------------------------------------
  // Data encryption
  // ---------------------------------------------------------------------------

  encrypt.Key _getKey(String username) {
    // A Safeguard vault scope uses its owner's data key
    final key = _unlockedKeys[StorageScope.ownerOf(username)];
    if (key == null) throw EncryptionLockedException();
    return key;
  }

  /// Encrypt sensitive data (like cached passwords).
  Future<String> encryptData(String plaintext, String username) async {
    final key = _getKey(username);
    try {
      final iv = encrypt.IV.fromSecureRandom(12); // 96-bit nonce for GCM
      final encrypter = encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.gcm));
      final encrypted = encrypter.encrypt(plaintext, iv: iv);

      return jsonEncode({
        'v': _currentVersion,
        'iv': base64.encode(iv.bytes),
        'ct': encrypted.base64,
      });
    } catch (e) {
      throw EncryptionException('Failed to encrypt data: ${e.runtimeType}');
    }
  }

  /// Decrypt data produced by [encryptData] (or the legacy v1 format).
  Future<String> decryptData(String encryptedJson, String username) async {
    try {
      final data = jsonDecode(encryptedJson) as Map<String, dynamic>;

      if (data['v'] == _currentVersion) {
        final key = _getKey(username);
        final encrypter = encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.gcm));
        return encrypter.decrypt64(
          data['ct'] as String,
          iv: encrypt.IV(base64.decode(data['iv'] as String)),
        );
      }

      return _decryptLegacy(data, username);
    } on EncryptionLockedException {
      rethrow;
    } catch (e) {
      // Do not include the underlying message: it may echo input data
      throw EncryptionException('Failed to decrypt data: ${e.runtimeType}');
    }
  }

  /// True if [encryptedJson] uses the old, insecure format and should be
  /// re-encrypted with [encryptData].
  bool isLegacyFormat(String encryptedJson) {
    try {
      final data = jsonDecode(encryptedJson) as Map<String, dynamic>;
      return data['v'] != _currentVersion;
    } catch (_) {
      return false;
    }
  }

  /// v1: AES-CTR (encrypt package default "sic" mode) with SHA-256(username).
  /// Read-only; kept solely to migrate existing caches.
  String _decryptLegacy(Map<String, dynamic> data, String username) {
    final legacyKey = encrypt.Key(
      Uint8List.fromList(sha256.convert(utf8.encode(username)).bytes),
    );
    final encrypter = encrypt.Encrypter(encrypt.AES(legacyKey));
    final iv = encrypt.IV(base64Url.decode(data['iv'] as String));
    return encrypter.decrypt64(data['encrypted'] as String, iv: iv);
  }

  /// Encrypt a map of data to JSON
  Future<String> encryptMap(Map<String, dynamic> data, String username) =>
      encryptData(jsonEncode(data), username);

  /// Decrypt a JSON string back to a map
  Future<Map<String, dynamic>> decryptMap(String encryptedJson, String username) async =>
      jsonDecode(await decryptData(encryptedJson, username)) as Map<String, dynamic>;

  /// Encrypt a list of strings
  Future<String> encryptList(List<String> data, String username) =>
      encryptData(jsonEncode(data), username);

  /// Decrypt a JSON string back to a list of strings
  Future<List<String>> decryptList(String encryptedJson, String username) async =>
      List<String>.from(jsonDecode(await decryptData(encryptedJson, username)) as List);

  /// Validate that encrypted data can be decrypted with the given username
  Future<bool> validateEncryption(String encryptedJson, String username) async {
    try {
      await decryptData(encryptedJson, username);
      return true;
    } catch (e) {
      return false;
    }
  }
}

/// Wraps the data key with a key that only biometrics can unlock.
abstract class BiometricKeyProtector {
  /// Whether this platform has a biometric-bound key.
  Future<bool> isSupported();

  /// Encrypt [key] with a new biometric-bound key for [username].
  /// Shows the biometric prompt.
  Future<Map<String, String>> wrap(String username, List<int> key, {required String reason});

  /// Decrypt a [wrap] made by [wrap]. Shows the biometric prompt.
  Future<Uint8List> unwrap(String username, Map<String, String> wrap, {required String reason});

  /// Delete the biometric-bound key for [username].
  Future<void> delete(String username);
}

/// Native biometric-bound key: Android Keystore (MainActivity.kt) or iOS
/// Keychain with Face ID / Touch ID (AppDelegate.swift).
class PlatformBiometricKeyProtector implements BiometricKeyProtector {
  static const _channel = MethodChannel('com.example.sgpwmobile/biometric');

  @override
  Future<bool> isSupported() async => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  Future<Map<String, String>> wrap(String username, List<int> key, {required String reason}) async {
    try {
      final result = await _channel.invokeMapMethod<String, String>('wrapKey', {
        'username': username,
        'data': base64.encode(key),
        'reason': reason,
      });
      if (result == null) throw BiometricKeyException(BiometricKeyException.failed);
      return result;
    } on PlatformException catch (e) {
      throw BiometricKeyException(e.code);
    }
  }

  @override
  Future<Uint8List> unwrap(String username, Map<String, String> wrap, {required String reason}) async {
    try {
      final data = await _channel.invokeMethod<String>('unwrapKey', {
        'username': username,
        ...wrap, // Android: iv, ct. iOS: domainState
        'reason': reason,
      });
      if (data == null) throw BiometricKeyException(BiometricKeyException.failed);
      return base64.decode(data);
    } on PlatformException catch (e) {
      throw BiometricKeyException(e.code);
    }
  }

  @override
  Future<void> delete(String username) async {
    await _channel.invokeMethod<void>('deleteKey', {'username': username});
  }
}

/// Exception for encryption-related errors
class EncryptionException implements Exception {
  final String message;

  EncryptionException(this.message);

  @override
  String toString() => 'EncryptionException: $message';
}

/// The user's data key isn't unlocked (not logged in, or logged out).
/// A security key registered for a local user (the wrapped data key itself
/// is not part of it).
class SecurityKeyEntry {
  final String id;
  final String name;

  /// base64url (no padding) credential id on the key.
  final String credentialId;
  final DateTime added;

  /// Stored on the key as a passkey, so it can log in without a username.
  final bool passkey;

  const SecurityKeyEntry({
    required this.id,
    required this.name,
    required this.credentialId,
    required this.added,
    this.passkey = false,
  });

  factory SecurityKeyEntry.fromJson(Map<String, dynamic> json) => SecurityKeyEntry(
        id: json['id'] as String,
        name: json['name'] as String,
        credentialId: json['cred'] as String,
        added: DateTime.parse(json['added'] as String),
        passkey: json['rk'] == true,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'cred': credentialId,
        'added': added.toIso8601String(),
        if (passkey) 'rk': true,
      };
}

/// The user turned password login off.
class PasswordLoginDisabledException implements Exception {
  @override
  String toString() => 'PasswordLoginDisabledException: password login is turned off';
}

/// The change would leave too few ways to unlock the data key while
/// password login is off.
class LoginMethodRequiredException implements Exception {
  @override
  String toString() =>
      'LoginMethodRequiredException: keep two security keys, or one and the recovery code';
}

/// Unlocking with a security key failed; [code] is one of the constants.
class SecurityKeyUnlockException implements Exception {
  static const unknownKey = 'UNKNOWN_KEY';
  static const wrongSecret = 'WRONG_SECRET';

  final String code;
  SecurityKeyUnlockException(this.code);

  @override
  String toString() => 'SecurityKeyUnlockException: $code';
}

/// The recovery code is missing or does not match.
class RecoveryCodeException implements Exception {
  @override
  String toString() => 'RecoveryCodeException: wrong recovery code';
}

class EncryptionLockedException implements Exception {
  @override
  String toString() => 'EncryptionLockedException: data key is locked';
}

/// Biometric key operation failed. [code] is one of the constants below
/// (the same codes MainActivity.kt and AppDelegate.swift report).
class BiometricKeyException implements Exception {
  static const cancelled = 'CANCELLED';
  static const lockout = 'LOCKOUT';
  static const notAvailable = 'NOT_AVAILABLE';
  static const invalidated = 'KEY_INVALIDATED';
  static const notSetUp = 'NOT_SET_UP';
  static const failed = 'FAILED';

  final String code;

  BiometricKeyException(this.code);

  static bool get _isIOS => !kIsWeb && Platform.isIOS;

  String get userMessage {
    switch (code) {
      case cancelled:
        return _isIOS ? 'Face ID check cancelled.' : 'Fingerprint check cancelled.';
      case lockout:
        return 'Too many attempts. Try again later or log in with your password.';
      case notAvailable:
        return _isIOS
            ? 'Face ID login isn\'t available on this device. Check that Face ID is set up and a passcode is set.'
            : 'Fingerprint login isn\'t available on this device. Check that a fingerprint is enrolled and a screen lock is set.';
      case invalidated:
        return '${_isIOS ? 'The Face ID data' : 'The fingerprints'} on this device changed, so biometric login was turned off. '
            'Log in with your password and turn it on again in Account settings.';
      case notSetUp:
        return 'Biometric login needs to be set up again. '
            'Log in with your password, then turn it on in Account settings.';
      default:
        return 'Biometric login failed. Try again or log in with your password.';
    }
  }

  @override
  String toString() => 'BiometricKeyException: $code';
}
