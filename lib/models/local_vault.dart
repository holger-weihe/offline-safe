import '../widgets/edit_account_screen.dart';

/// A vault kept only on this device, next to the Safeguard vault.
class LocalVault {
  final String id;
  final String name;
  final DateTime createdAt;

  /// Number of entries, filled in when vaults are listed.
  final int entryCount;

  const LocalVault({
    required this.id,
    required this.name,
    required this.createdAt,
    this.entryCount = 0,
  });
}

/// One password entry in a [LocalVault].
///
/// [fields] uses the same keys as a Safeguard entry (Name, AccountName, Url,
/// Notes, ExpirationDate) plus Password, so the Safeguard entry form can edit
/// it. The fields are stored encrypted.
class LocalVaultEntry {
  final String id;
  final String vaultId;
  final Map<String, dynamic> fields;
  final DateTime createdAt;
  final DateTime updatedAt;

  const LocalVaultEntry({
    required this.id,
    required this.vaultId,
    required this.fields,
    required this.createdAt,
    required this.updatedAt,
  });

  String get name => (fields['Name'] ?? '').toString();
  String get accountName => (fields['AccountName'] ?? '').toString();
  String get password => (fields['Password'] ?? '').toString();

  DateTime? get expiration {
    final value = fields['ExpirationDate'];
    return value is String ? DateTime.tryParse(value) : null;
  }

  /// The fields in the shape [EditAccountScreen] expects.
  Map<String, dynamic> get accountMap => {
        'Name': fields['Name'],
        'AccountName': fields['AccountName'],
        'Url': fields['Url'],
        'Notes': fields['Notes'],
        'ExpirationDate': fields['ExpirationDate'],
      };
}

/// Applies what the user changed in [EditAccountScreen] to an entry's fields
/// and returns the new fields; [fields] is not changed.
Map<String, dynamic> applyAccountEdit(Map<String, dynamic> fields, AccountEdit edit) {
  final result = Map<String, dynamic>.from(fields);
  edit.changes.forEach((key, value) {
    if (value == null || (value is String && value.isEmpty)) {
      result.remove(key);
    } else {
      result[key] = value;
    }
  });
  if (edit.newPassword != null) result['Password'] = edit.newPassword;
  return result;
}

/// Checks a vault name; returns a message for the user, or null when fine.
///
/// "Safeguard" is reserved for the Safeguard vault, and names are unique
/// (ignoring case) among [existing].
String? validateVaultName(String name, Iterable<String> existing) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return 'Enter a name';
  if (trimmed.length > 100) return 'Use at most 100 characters';
  final lower = trimmed.toLowerCase();
  if (lower == 'safeguard') return '"Safeguard" is the Safeguard vault';
  if (existing.any((e) => e.trim().toLowerCase() == lower)) {
    return 'A vault named "$trimmed" already exists';
  }
  return null;
}
