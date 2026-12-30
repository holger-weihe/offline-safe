import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:pointycastle/export.dart' as pc;

import '../models/local_vault.dart';
import '../utils/password_strength.dart';
import '../utils/pbkdf2.dart';
import '../utils/storage_scope.dart';
import 'avatar_service.dart';
import 'certificate_service.dart';
import 'configuration_manager.dart';
import 'data_encryption_service.dart';
import 'database_service.dart';
import 'local_vault_store.dart';
import 'vault_type_store.dart';

/// PBKDF2-HMAC-SHA256 iterations for a new backup. A backup file can be
/// attacked offline, so this is well above what login uses (OWASP
/// recommends 600,000 for PBKDF2-HMAC-SHA256).
const int backupIterations = 600000;

/// Shortest backup password accepted.
const int minBackupPasswordLength = 12;

/// File name extension for backups.
const String backupFileExtension = 'osbackup';

const String _fileFormat = 'offline-safe-backup';
const int _fileVersion = 1;
const String _contentsFormat = 'offline-safe-backup-contents';
const int _contentsVersion = 1;
const int _minIterations = 100000;
const int _maxIterations = 10000000;

/// A backup could not be created or read. [message] is meant for the user.
/// Reports how much of a backup, check or restore is done, from 0 to 1.
typedef BackupProgress = void Function(double fraction);

/// Maps a step's own progress into its share [start]..[end] of the whole.
BackupProgress? _part(BackupProgress? onProgress, double start, double end) =>
    onProgress == null ? null : (f) => onProgress(start + (end - start) * f);

class BackupException implements Exception {
  final String message;
  const BackupException(this.message);
  @override
  String toString() => message;
}

/// The password is wrong, or the file was changed after it was created.
class WrongBackupPasswordException extends BackupException {
  const WrongBackupPasswordException()
      : super('The password is wrong, or the backup file was changed.');
}

/// Why [password] can't protect a backup, or null if it can.
String? validateBackupPassword(String password) {
  if (password.length < minBackupPasswordLength) {
    return 'Use at least $minBackupPasswordLength characters.';
  }
  final level = PasswordStrength.of(password).level;
  if (level == PasswordStrengthLevel.weak || level == PasswordStrengthLevel.fair) {
    return 'This password is too easy to guess. Use a longer one, or add numbers and symbols.';
  }
  return null;
}

/// Encrypts [contents] with a key derived from [password] and returns the
/// backup file's bytes.
///
/// The file is JSON: a header naming the key derivation (PBKDF2-HMAC-SHA256
/// with a random 16-byte salt) and the cipher (AES-256-GCM with a random
/// 12-byte nonce), and the encrypted contents. The header is authenticated
/// too, so changing any part of the file makes it unreadable.
Future<Uint8List> sealBackup(
  Map<String, dynamic> contents,
  String password, {
  int iterations = backupIterations,
  BackupProgress? onProgress,
}) async {
  final random = Random.secure();
  final salt = Uint8List.fromList(List.generate(16, (_) => random.nextInt(256)));
  final iv = Uint8List.fromList(List.generate(12, (_) => random.nextInt(256)));
  final key = await pbkdf2Sha256(password, salt, iterations, onProgress: onProgress);
  final header = _header(iterations, salt, iv);
  final sealed = _gcm(true, key, iv, _aad(header), Uint8List.fromList(utf8.encode(jsonEncode(contents))));
  return Uint8List.fromList(utf8.encode(jsonEncode({...header, 'data': base64.encode(sealed)})));
}

/// Decrypts a backup file made by [sealBackup].
Future<Map<String, dynamic>> openBackup(
  Uint8List bytes,
  String password, {
  BackupProgress? onProgress,
}) async {
  final Map<String, dynamic> file;
  try {
    file = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  } catch (_) {
    throw const BackupException('This is not an Offline Safe backup file.');
  }
  if (file['format'] != _fileFormat) {
    throw const BackupException('This is not an Offline Safe backup file.');
  }
  if (file['version'] != _fileVersion) {
    throw const BackupException('This backup was made by a newer version of the app.');
  }
  final Uint8List salt, iv, data;
  final int iterations;
  try {
    if (file['kdf'] != 'pbkdf2-sha256' || file['cipher'] != 'aes-256-gcm') throw const FormatException();
    iterations = file['iterations'] as int;
    salt = base64.decode(file['salt'] as String);
    iv = base64.decode(file['iv'] as String);
    data = base64.decode(file['data'] as String);
    if (iterations < _minIterations || iterations > _maxIterations) throw const FormatException();
    if (salt.length < 16 || iv.length != 12 || data.length < 16) throw const FormatException();
  } catch (_) {
    throw const BackupException('The backup file is damaged.');
  }
  final key = await pbkdf2Sha256(password, salt, iterations, onProgress: onProgress);
  final Uint8List plain;
  try {
    plain = _gcm(false, key, iv, _aad(_header(iterations, salt, iv)), data);
  } on pc.InvalidCipherTextException {
    throw const WrongBackupPasswordException();
  } on ArgumentError {
    throw const WrongBackupPasswordException();
  }
  try {
    return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
  } catch (_) {
    throw const BackupException('The backup file is damaged.');
  }
}

Map<String, dynamic> _header(int iterations, Uint8List salt, Uint8List iv) => {
      'format': _fileFormat,
      'version': _fileVersion,
      'kdf': 'pbkdf2-sha256',
      'iterations': iterations,
      'salt': base64.encode(salt),
      'cipher': 'aes-256-gcm',
      'iv': base64.encode(iv),
    };

Uint8List _aad(Map<String, dynamic> header) => Uint8List.fromList(utf8.encode(jsonEncode(header)));

Uint8List _gcm(bool encrypt, Uint8List key, Uint8List iv, Uint8List aad, Uint8List input) {
  final cipher = pc.GCMBlockCipher(pc.AESEngine())
    ..init(encrypt, pc.AEADParameters(pc.KeyParameter(key), 128, iv, aad));
  return cipher.process(input);
}

/// What a backup holds for one local user: their vaults with the entries of
/// local vaults, the Setup and client certificate of Safeguard vaults, and
/// the avatar. Safeguard's offline copy is not included: going online
/// fetches it again.
class BackupContents {
  final DateTime createdAt;
  final String sourceUser;
  final List<BackupVault> vaults;
  final String? avatar;

  const BackupContents({
    required this.createdAt,
    required this.sourceUser,
    required this.vaults,
    this.avatar,
  });

  int get entryCount => vaults.fold(0, (n, v) => n + v.entries.length);

  Map<String, dynamic> toJson() => {
        'format': _contentsFormat,
        'version': _contentsVersion,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'sourceUser': sourceUser,
        'vaults': [for (final v in vaults) v.toJson()],
        if (avatar != null) 'avatar': avatar,
      };

  /// Reads and checks decrypted contents. Throws [BackupException] if
  /// anything is missing or of the wrong type, before anything is restored.
  factory BackupContents.fromJson(Map<String, dynamic> json) {
    if (json['format'] != _contentsFormat) {
      throw const BackupException('The backup file is damaged.');
    }
    if (json['version'] != _contentsVersion) {
      throw const BackupException('This backup was made by a newer version of the app.');
    }
    try {
      final vaults = [
        for (final v in json['vaults'] as List) BackupVault.fromJson(v as Map<String, dynamic>),
      ];
      final ids = vaults.map((v) => v.id).toSet();
      final entryIds = vaults.expand((v) => v.entries).map((e) => e.id).toSet();
      if (ids.length != vaults.length || entryIds.length != vaults.fold<int>(0, (n, v) => n + v.entries.length)) {
        throw const FormatException('Duplicate ids');
      }
      final avatar = json['avatar'] as String?;
      if (avatar != null) base64.decode(avatar);
      return BackupContents(
        createdAt: DateTime.parse(json['createdAt'] as String),
        sourceUser: json['sourceUser'] as String,
        vaults: vaults,
        avatar: avatar,
      );
    } on BackupException {
      rethrow;
    } catch (_) {
      throw const BackupException('The backup file is damaged.');
    }
  }
}

class BackupVault {
  final String id;
  final String name;
  final VaultKind kind;
  final DateTime createdAt;
  final List<BackupEntry> entries;
  final BackupSafeguard? safeguard;

  const BackupVault({
    required this.id,
    required this.name,
    required this.kind,
    required this.createdAt,
    this.entries = const [],
    this.safeguard,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'entries': [for (final e in entries) e.toJson()],
        if (safeguard != null) 'safeguard': safeguard!.toJson(),
      };

  factory BackupVault.fromJson(Map<String, dynamic> json) {
    final kind = VaultKind.values.byName(json['kind'] as String);
    final name = (json['name'] as String).trim();
    final id = json['id'] as String;
    if (id.isEmpty || name.isEmpty) throw const FormatException('Empty id or name');
    final safeguard = json['safeguard'];
    return BackupVault(
      id: id,
      name: name,
      kind: kind,
      createdAt: DateTime.parse(json['createdAt'] as String),
      entries: kind == VaultKind.local
          ? [for (final e in json['entries'] as List) BackupEntry.fromJson(e as Map<String, dynamic>)]
          : const [],
      safeguard: kind == VaultKind.safeguard && safeguard != null
          ? BackupSafeguard.fromJson(safeguard as Map<String, dynamic>)
          : null,
    );
  }
}

class BackupEntry {
  final String id;
  final Map<String, dynamic> fields;
  final DateTime createdAt;
  final DateTime updatedAt;

  const BackupEntry({
    required this.id,
    required this.fields,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'fields': fields,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  factory BackupEntry.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String;
    if (id.isEmpty) throw const FormatException('Empty entry id');
    return BackupEntry(
      id: id,
      fields: Map<String, dynamic>.from(json['fields'] as Map),
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }
}

/// A Safeguard vault's Setup and client certificate. The Safeguard password
/// is never stored, so it is not in a backup either.
class BackupSafeguard {
  final Map<String, dynamic>? config;
  final String? certificate;
  final String? privateKey;
  final String? vaultType;

  const BackupSafeguard({this.config, this.certificate, this.privateKey, this.vaultType});

  Map<String, dynamic> toJson() => {
        if (config != null) 'config': config,
        if (certificate != null) 'certificate': certificate,
        if (privateKey != null) 'privateKey': privateKey,
        if (vaultType != null) 'vaultType': vaultType,
      };

  factory BackupSafeguard.fromJson(Map<String, dynamic> json) {
    final certificate = json['certificate'] as String?;
    final privateKey = json['privateKey'] as String?;
    if ((certificate == null) != (privateKey == null)) {
      throw const FormatException('Certificate without private key');
    }
    final config = json['config'] == null ? null : Map<String, dynamic>.from(json['config'] as Map);
    if (config != null && config['serverAddress'] is! String) {
      throw const FormatException('Setup without server address');
    }
    return BackupSafeguard(
      config: config,
      certificate: certificate,
      privateKey: privateKey,
      vaultType: json['vaultType'] as String?,
    );
  }
}

/// Creates and restores backups of one local user's data.
class BackupService {
  final DatabaseService databaseService;
  final DataEncryptionService encryptionService;
  final CertificateService certificateService;
  final ConfigurationManager configManager;
  final AvatarService avatarService;
  final VaultTypeStore vaultTypeStore;

  BackupService({
    required this.databaseService,
    required this.encryptionService,
    required this.certificateService,
    required this.configManager,
    required this.avatarService,
    VaultTypeStore? vaultTypeStore,
  }) : vaultTypeStore = vaultTypeStore ?? VaultTypeStore();

  LocalVaultStore _store(String username) => LocalVaultStore(
        databaseService: databaseService,
        encryptionService: encryptionService,
        username: username,
      );

  String _scope(String username, String vaultId) {
    final scope = StorageScope.forSafeguardVault(username, vaultId);
    StorageScope.register(scope, username);
    return scope;
  }

  /// Collects [username]'s data. Their data key must be unlocked.
  Future<BackupContents> collect(String username, {BackupProgress? onProgress}) async {
    final store = _store(username);
    final vaults = <BackupVault>[];
    final stored = await store.listVaults();
    for (final vault in stored) {
      onProgress?.call(vaults.length / (stored.length + 1));
      if (vault.isSafeguard) {
        final scope = _scope(username, vault.id);
        final config = await configManager.readStoredConfig(scope);
        final certificate = await certificateService.getCertificate(username: scope);
        final privateKey = await certificateService.getPrivateKey(username: scope);
        final hasCertificate = certificate != null && privateKey != null;
        vaults.add(BackupVault(
          id: vault.id,
          name: vault.name,
          kind: vault.kind,
          createdAt: vault.createdAt,
          safeguard: BackupSafeguard(
            config: config,
            certificate: hasCertificate ? certificate : null,
            privateKey: hasCertificate ? privateKey : null,
            vaultType: (await vaultTypeStore.load(scope))?.name,
          ),
        ));
      } else {
        vaults.add(BackupVault(
          id: vault.id,
          name: vault.name,
          kind: vault.kind,
          createdAt: vault.createdAt,
          entries: [
            for (final e in await store.listEntries(vault.id))
              BackupEntry(id: e.id, fields: e.fields, createdAt: e.createdAt, updatedAt: e.updatedAt),
          ],
        ));
      }
    }
    onProgress?.call(stored.length / (stored.length + 1));
    return BackupContents(
      createdAt: DateTime.now().toUtc(),
      sourceUser: username,
      vaults: vaults,
      avatar: await avatarService.getAvatar(username),
    );
  }

  /// Creates a backup file of [username]'s data, protected by [password].
  Future<Uint8List> createBackup(String username, String password, {BackupProgress? onProgress}) async {
    final problem = validateBackupPassword(password);
    if (problem != null) throw BackupException(problem);
    // Most of the time goes into deriving the key from the password.
    final contents = await collect(username, onProgress: _part(onProgress, 0, 0.15));
    final bytes = await sealBackup(contents.toJson(), password, onProgress: _part(onProgress, 0.15, 0.98));
    onProgress?.call(1);
    return bytes;
  }

  /// Decrypts and checks a backup file without changing anything.
  Future<BackupContents> readBackup(Uint8List bytes, String password, {BackupProgress? onProgress}) async {
    final json = await openBackup(bytes, password, onProgress: _part(onProgress, 0, 0.95));
    final contents = BackupContents.fromJson(json);
    onProgress?.call(1);
    return contents;
  }

  /// Replaces [username]'s vaults, entries, Safeguard Setups, client
  /// certificates and avatar with [contents]. Their data key must be
  /// unlocked. End any Safeguard session first.
  Future<void> restore(String username, BackupContents contents, {BackupProgress? onProgress}) async {
    final store = _store(username);

    // Encrypt every entry with this user's key before anything is changed:
    // the first 70 %.
    final entryRows = <Map<String, Object?>>[];
    final entryCount = contents.entryCount;
    onProgress?.call(0);
    for (final vault in contents.vaults) {
      for (final e in vault.entries) {
        entryRows.add({
          'id': e.id,
          'vault_id': vault.id,
          'data': await encryptionService.encryptMap(e.fields, username),
          'created_at': e.createdAt.toUtc().toIso8601String(),
          'updated_at': e.updatedAt.toUtc().toIso8601String(),
        });
        onProgress?.call(0.7 * entryRows.length / entryCount);
      }
    }
    onProgress?.call(0.7);

    // Remove what this device stores for the current Safeguard vaults
    for (final vault in await store.listVaults()) {
      if (!vault.isSafeguard) continue;
      final scope = _scope(username, vault.id);
      await certificateService.deleteCertificates(username: scope);
      await configManager.deleteConfig(username: scope);
      await vaultTypeStore.delete(scope);
      await databaseService.deleteScopeData(scope);
    }
    onProgress?.call(0.8);

    final db = await databaseService.getDatabase(username);
    await db.transaction((txn) async {
      await txn.delete(DatabaseService.localVaultEntriesTable);
      await txn.delete(DatabaseService.localVaultsTable);
      for (final vault in contents.vaults) {
        await txn.insert(DatabaseService.localVaultsTable, {
          'id': vault.id,
          'name': vault.name,
          'created_at': vault.createdAt.toUtc().toIso8601String(),
          'kind': vault.kind.name,
        });
      }
      for (final row in entryRows) {
        await txn.insert(DatabaseService.localVaultEntriesTable, row);
      }
    });
    onProgress?.call(0.9);

    for (final vault in contents.vaults) {
      final safeguard = vault.safeguard;
      if (safeguard == null) continue;
      final scope = _scope(username, vault.id);
      if (safeguard.config != null) {
        await configManager.writeStoredConfig(scope, safeguard.config!);
      }
      if (safeguard.certificate != null && safeguard.privateKey != null) {
        await certificateService.saveCertificateAndKey(
          certificate: safeguard.certificate!,
          privateKey: safeguard.privateKey!,
          username: scope,
        );
      }
      final vaultType = parseVaultType(safeguard.vaultType);
      if (vaultType != null) await vaultTypeStore.save(scope, vaultType);
    }

    if (contents.avatar != null) {
      await avatarService.saveAvatarBase64(username, contents.avatar!);
    } else {
      await avatarService.deleteAvatar(username);
    }
    onProgress?.call(1);
  }
}
