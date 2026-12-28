import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sgpwmobile/utils/app_log.dart';
import 'safeguard_service.dart';

/// Remembers, per app user, which vault type (Enterprise or Personal) the
/// appliance had the last time the vault was loaded online. The offline
/// vault uses it to know how to show the cached entries, for example
/// without the Tree View for a Personal vault.
class VaultTypeStore {
  static const String _keyPrefix = 'vault_type_';

  final FlutterSecureStorage _storage;

  VaultTypeStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  String _key(String username) => '$_keyPrefix$username';

  /// The stored vault type, or null if none is stored or it can't be read.
  Future<VaultType?> load(String username) async {
    try {
      final value = await _storage.read(key: _key(username));
      return parseVaultType(value);
    } catch (e) {
      appLog('[VAULT_TYPE] Could not read the stored vault type: $e');
      return null;
    }
  }

  Future<void> save(String username, VaultType vaultType) async {
    try {
      await _storage.write(key: _key(username), value: vaultType.name);
    } catch (e) {
      appLog('[VAULT_TYPE] Could not store the vault type: $e');
    }
  }

  Future<void> delete(String username) async {
    try {
      await _storage.delete(key: _key(username));
    } catch (e) {
      appLog('[VAULT_TYPE] Could not delete the stored vault type: $e');
    }
  }
}

/// Turns a stored value back into a [VaultType]; null for anything unknown.
VaultType? parseVaultType(String? value) =>
    value == null ? null : VaultType.values.asNameMap()[value];
