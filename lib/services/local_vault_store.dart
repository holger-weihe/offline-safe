import '../models/local_vault.dart';
import 'data_encryption_service.dart';
import 'database_service.dart';
import 'safeguard_service.dart' show newFolderId;

/// Reads and writes the vaults kept only on this device for one local user.
///
/// They live in the user's own database. An entry's fields, including its
/// password, are stored as one JSON object encrypted with the user's data
/// key, which is unlocked at login.
class LocalVaultStore {
  final DatabaseService databaseService;
  final DataEncryptionService encryptionService;
  final String username;

  LocalVaultStore({
    required this.databaseService,
    required this.encryptionService,
    required this.username,
  });

  Future<List<LocalVault>> listVaults() async {
    final db = await databaseService.getDatabase(username);
    final rows = await db.rawQuery('''
      SELECT v.id, v.name, v.created_at, COUNT(e.id) AS entry_count
      FROM ${DatabaseService.localVaultsTable} v
      LEFT JOIN ${DatabaseService.localVaultEntriesTable} e ON e.vault_id = v.id
      GROUP BY v.id
      ORDER BY v.name COLLATE NOCASE
    ''');
    return rows
        .map((r) => LocalVault(
              id: r['id'] as String,
              name: r['name'] as String,
              createdAt: DateTime.parse(r['created_at'] as String),
              entryCount: (r['entry_count'] as int?) ?? 0,
            ))
        .toList();
  }

  Future<LocalVault> createVault(String name) async {
    final existing = (await listVaults()).map((v) => v.name);
    final error = validateVaultName(name, existing);
    if (error != null) throw FormatException(error);
    final vault = LocalVault(id: newFolderId(), name: name.trim(), createdAt: DateTime.now().toUtc());
    final db = await databaseService.getDatabase(username);
    await db.insert(DatabaseService.localVaultsTable, {
      'id': vault.id,
      'name': vault.name,
      'created_at': vault.createdAt.toIso8601String(),
    });
    return vault;
  }

  Future<void> renameVault(String id, String name) async {
    final existing = (await listVaults()).where((v) => v.id != id).map((v) => v.name);
    final error = validateVaultName(name, existing);
    if (error != null) throw FormatException(error);
    final db = await databaseService.getDatabase(username);
    await db.update(DatabaseService.localVaultsTable, {'name': name.trim()},
        where: 'id = ?', whereArgs: [id]);
  }

  /// Deletes the vault and every entry in it.
  Future<void> deleteVault(String id) async {
    final db = await databaseService.getDatabase(username);
    await db.transaction((txn) async {
      await txn.delete(DatabaseService.localVaultEntriesTable, where: 'vault_id = ?', whereArgs: [id]);
      await txn.delete(DatabaseService.localVaultsTable, where: 'id = ?', whereArgs: [id]);
    });
  }

  /// The vault's entries, sorted by name.
  Future<List<LocalVaultEntry>> listEntries(String vaultId) async {
    final db = await databaseService.getDatabase(username);
    final rows = await db.query(DatabaseService.localVaultEntriesTable,
        where: 'vault_id = ?', whereArgs: [vaultId]);
    final entries = <LocalVaultEntry>[];
    for (final r in rows) {
      final fields = await encryptionService.decryptMap(r['data'] as String, username);
      entries.add(LocalVaultEntry(
        id: r['id'] as String,
        vaultId: vaultId,
        fields: fields,
        createdAt: DateTime.parse(r['created_at'] as String),
        updatedAt: DateTime.parse(r['updated_at'] as String),
      ));
    }
    entries.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return entries;
  }

  Future<LocalVaultEntry> createEntry(String vaultId, Map<String, dynamic> fields) async {
    final now = DateTime.now().toUtc();
    final entry = LocalVaultEntry(
      id: newFolderId(),
      vaultId: vaultId,
      fields: fields,
      createdAt: now,
      updatedAt: now,
    );
    final db = await databaseService.getDatabase(username);
    await db.insert(DatabaseService.localVaultEntriesTable, {
      'id': entry.id,
      'vault_id': vaultId,
      'data': await encryptionService.encryptMap(fields, username),
      'created_at': now.toIso8601String(),
      'updated_at': now.toIso8601String(),
    });
    return entry;
  }

  Future<LocalVaultEntry> updateEntry(LocalVaultEntry entry, Map<String, dynamic> fields) async {
    final now = DateTime.now().toUtc();
    final db = await databaseService.getDatabase(username);
    await db.update(
      DatabaseService.localVaultEntriesTable,
      {
        'data': await encryptionService.encryptMap(fields, username),
        'updated_at': now.toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [entry.id],
    );
    return LocalVaultEntry(
      id: entry.id,
      vaultId: entry.vaultId,
      fields: fields,
      createdAt: entry.createdAt,
      updatedAt: now,
    );
  }

  Future<void> deleteEntry(String id) async {
    final db = await databaseService.getDatabase(username);
    await db.delete(DatabaseService.localVaultEntriesTable, where: 'id = ?', whereArgs: [id]);
  }
}
