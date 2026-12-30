import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sgpwmobile/utils/app_log.dart';

/// Remembers, per app user, the Safeguard vaults that were created but whose
/// Setup has not been saved yet. If the app is ended before that (Android
/// may end it while a file picker is open, or the user logs out), the next
/// login removes these vaults, so no half-made vault stays in the list.
class PendingVaultStore {
  static const String _keyPrefix = 'pending_safeguard_vaults_';

  final FlutterSecureStorage _storage;

  PendingVaultStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  String _key(String username) => '$_keyPrefix$username';

  /// The ids of the user's vaults that were never saved.
  Future<Set<String>> load(String username) async {
    try {
      final value = await _storage.read(key: _key(username));
      if (value == null || value.isEmpty) return {};
      final decoded = jsonDecode(value);
      if (decoded is! List) return {};
      return decoded.whereType<String>().toSet();
    } catch (e) {
      appLog('[PENDING_VAULTS] Could not read the unsaved vaults: $e');
      return {};
    }
  }

  Future<void> add(String username, String vaultId) async {
    final ids = await load(username)..add(vaultId);
    await _write(username, ids);
  }

  Future<void> remove(String username, String vaultId) async {
    final ids = await load(username);
    if (!ids.remove(vaultId)) return;
    await _write(username, ids);
  }

  Future<void> _write(String username, Set<String> ids) async {
    try {
      if (ids.isEmpty) {
        await _storage.delete(key: _key(username));
      } else {
        await _storage.write(key: _key(username), value: jsonEncode(ids.toList()..sort()));
      }
    } catch (e) {
      appLog('[PENDING_VAULTS] Could not store the unsaved vaults: $e');
    }
  }
}
