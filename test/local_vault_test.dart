import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/models/local_vault.dart';
import 'package:sgpwmobile/widgets/edit_account_screen.dart';

void main() {
  group('validateVaultName', () {
    test('accepts a new name', () {
      expect(validateVaultName('Private', ['Family']), isNull);
    });

    test('refuses an empty or blank name', () {
      expect(validateVaultName('', []), 'Enter a name');
      expect(validateVaultName('   ', []), 'Enter a name');
    });

    test('refuses names longer than 100 characters', () {
      expect(validateVaultName('x' * 100, []), isNull);
      expect(validateVaultName('x' * 101, []), 'Use at most 100 characters');
    });

    test('allows several Safeguard vaults with their own names', () {
      expect(validateVaultName('Safeguard', []), isNull);
      expect(validateVaultName('Safeguard Lab', ['Safeguard']), isNull);
      expect(validateVaultName('safeguard', ['Safeguard']), isNotNull);
    });

    test('refuses duplicates ignoring case and spaces', () {
      expect(validateVaultName(' family ', ['Family']), 'A vault named "family" already exists');
    });
  });

  group('applyAccountEdit', () {
    final fields = <String, dynamic>{
      'Name': 'Bank',
      'AccountName': 'me',
      'Notes': 'old',
      'Password': 'secret',
    };

    test('sets changed fields and keeps the others', () {
      final result = applyAccountEdit(fields, const AccountEdit({'Url': 'https://bank.example'}, null));
      expect(result['Url'], 'https://bank.example');
      expect(result['Name'], 'Bank');
      expect(result['Password'], 'secret');
    });

    test('removes fields cleared to empty or null', () {
      final result = applyAccountEdit(fields, const AccountEdit({'Notes': '', 'AccountName': null}, null));
      expect(result.containsKey('Notes'), isFalse);
      expect(result.containsKey('AccountName'), isFalse);
    });

    test('sets a new password', () {
      final result = applyAccountEdit(fields, const AccountEdit({}, 'n3w!'));
      expect(result['Password'], 'n3w!');
    });

    test('does not change the original fields', () {
      applyAccountEdit(fields, const AccountEdit({'Name': 'Other'}, 'x'));
      expect(fields['Name'], 'Bank');
      expect(fields['Password'], 'secret');
    });

    test('builds a new entry from an empty map', () {
      final result = applyAccountEdit(const {}, const AccountEdit({'Name': 'Router', 'AccountName': 'admin'}, 'pw'));
      expect(result, {'Name': 'Router', 'AccountName': 'admin', 'Password': 'pw'});
    });
  });

  test('accountMap leaves out the password', () {
    final entry = LocalVaultEntry(
      id: '1',
      vaultId: 'v',
      fields: const {'Name': 'Bank', 'Password': 'secret'},
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );
    expect(entry.accountMap.containsKey('Password'), isFalse);
    expect(entry.accountMap['Name'], 'Bank');
  });
}
