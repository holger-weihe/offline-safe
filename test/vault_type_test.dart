import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/models/api_request.dart';
import 'package:sgpwmobile/services/safeguard_service.dart';
import 'package:sgpwmobile/services/vault_type_store.dart';

ApiResponse _failure(int status, String body) => ApiResponse(
      statusCode: status,
      body: body,
      isSuccess: false,
      errorMessage: apiErrorMessage(status, body),
    );

// The reply of a real appliance with the Enterprise vault switched off.
const _enterpriseDisabled =
    '{"Code":61054,"Message":"The Enterprise Password Vault is not enabled. '
    'Contact your appliance administrator to enable it.","InnerError":null}';
const _personalDisabled =
    '{"Code":61055,"Message":"The Personal Password Vault is not enabled.","InnerError":null}';

void main() {
  group('VaultType', () {
    test('maps accounts and password endpoints back to their vault type', () {
      expect(VaultType.fromEndpoint('/service/core/v4/Me/EnterpriseAccounts'), VaultType.enterprise);
      expect(VaultType.fromEndpoint('/service/core/v4/Me/PersonalAccounts'), VaultType.personal);
      expect(VaultType.fromEndpoint('/service/core/v4/Me/PersonalAccounts/5/Password'), VaultType.personal);
    });

    test('returns null for unknown or empty endpoints', () {
      expect(VaultType.fromEndpoint(''), isNull);
      expect(VaultType.fromEndpoint('/service/core/v4/Me/Accounts'), isNull);
    });

    test('only the Enterprise vault has a folder tree preference', () {
      expect(VaultType.enterprise.treePreference, 'enterpriseVault.tree');
      expect(VaultType.personal.treePreference, isNull);
    });
  });

  group('vaultUnavailableMessage', () {
    test('says neither vault is enabled when both report "not enabled"', () {
      final message = vaultUnavailableMessage({
        VaultType.enterprise: _failure(400, _enterpriseDisabled),
        VaultType.personal: _failure(400, _personalDisabled),
      });
      expect(message, startsWith('Neither the Enterprise nor the Personal Password Vault is enabled'));
    });

    test('shows the real error instead of the disabled vault', () {
      final message = vaultUnavailableMessage({
        VaultType.enterprise: _failure(400, _enterpriseDisabled),
        VaultType.personal: _failure(403, '{"Code":60108,"Message":"Authorization is required for this request."}'),
      });
      expect(message,
          'Could not read the Personal Vault: HTTP 403 Forbidden: Authorization is required for this request. (code 60108)');
    });

    test('falls back to the HTTP status when there is no message', () {
      final message = vaultUnavailableMessage({
        VaultType.personal: ApiResponse(statusCode: 500, body: '', isSuccess: false),
      });
      expect(message, 'Could not read the Personal Vault: HTTP 500');
    });
  });

  group('buildFlatVaultTree', () {
    test('puts every account in one folder named after the vault', () {
      final tree = buildFlatVaultTree(VaultType.personal, [
        {'Id': 5, 'Name': 'ein account'},
        {'Id': 7, 'Name': 'other'},
      ]);
      final root = (tree!['tree'] as List).single as Map<String, dynamic>;
      expect(root['folderName'], 'Personal Vault');
      expect(root['folderId'], 'root');
      expect(root['children'], [
        {'parentId': 'root', 'enterpriseAccountId': 5},
        {'parentId': 'root', 'enterpriseAccountId': 7},
      ]);
    });

    test('returns null without accounts', () {
      expect(buildFlatVaultTree(VaultType.enterprise, []), isNull);
      expect(buildFlatVaultTree(VaultType.enterprise, [{'Name': 'no id'}]), isNull);
    });
  });

  group('completeVaultTree', () {
    Map<String, dynamic> stored() => {
          'tree': [
            {
              'folderId': 'f1',
              'folderName': 'Unternehmens-Vault',
              'children': [
                {'parentId': 'f1', 'enterpriseAccountId': 1},
                {
                  'folderId': 'f2',
                  'folderName': 'Sub',
                  'children': [
                    {'parentId': 'f2', 'enterpriseAccountId': 2},
                  ],
                },
              ],
            },
          ],
        };

    test('keeps the stored tree when it lists every account', () {
      final tree = completeVaultTree(VaultType.enterprise, stored(), [
        {'Id': 1},
        {'Id': 2},
      ]);
      expect(tree, stored());
    });

    test('adds accounts missing from the tree to the top folder', () {
      final tree = completeVaultTree(VaultType.enterprise, stored(), [
        {'Id': 1},
        {'Id': 2},
        {'Id': 9},
      ]);
      final top = (tree!['tree'] as List).first as Map<String, dynamic>;
      final children = top['children'] as List;
      expect(children.length, 3);
      expect(children.last, {'parentId': 'f1', 'enterpriseAccountId': 9});
    });

    test('leaves out entries the tree lists but the vault no longer has', () {
      // An entry deleted from the vault stays in the stored folder tree.
      final tree = completeVaultTree(VaultType.enterprise, stored(), [
        {'Id': 2},
      ]);
      final top = (tree!['tree'] as List).first as Map<String, dynamic>;
      final children = top['children'] as List;
      expect(children.length, 1, reason: 'entry 1 left out, folder Sub kept');
      final sub = children.single as Map<String, dynamic>;
      expect(sub['folderName'], 'Sub');
      expect(sub['children'], [
        {'parentId': 'f2', 'enterpriseAccountId': 2},
      ]);
    });

    test('keeps the folders when the vault is empty', () {
      final tree = completeVaultTree(VaultType.enterprise, stored(), []);
      final top = (tree!['tree'] as List).first as Map<String, dynamic>;
      expect(top['folderName'], 'Unternehmens-Vault');
      final sub = (top['children'] as List).single as Map<String, dynamic>;
      expect(sub['folderName'], 'Sub');
      expect(sub['children'], isEmpty);
    });

    test('does not change the stored tree it was given', () {
      final input = stored();
      completeVaultTree(VaultType.enterprise, input, [
        {'Id': 2},
      ]);
      expect(input, stored());
    });

    test('builds a flat tree without a stored tree', () {
      final tree = completeVaultTree(VaultType.personal, null, [
        {'Id': 5},
      ]);
      final root = (tree!['tree'] as List).single as Map<String, dynamic>;
      expect(root['folderName'], 'Personal Vault');
    });
  });

  group('removeEmptyFolder', () {
    // Shape of the folder layout stored on the test appliance.
    List<dynamic> layout() => [
          {
            'folderId': 'f1',
            'folderName': 'Unternehmens-Vault',
            'children': [
              {'parentId': 'f1', 'enterpriseAccountId': 5},
              {'parentId': 'f1', 'folderId': 'f2', 'folderName': 'Ein Ordner', 'children': []},
            ],
          },
        ];

    test('removes an empty subfolder and keeps the rest', () {
      final result = removeEmptyFolder(layout(), 'f2', {'5'});
      final top = result.single as Map<String, dynamic>;
      expect(top['children'], [
        {'parentId': 'f1', 'enterpriseAccountId': 5},
      ]);
    });

    test('refuses a folder that holds an entry', () {
      expect(() => removeEmptyFolder(layout(), 'f1', {'5'}), throwsStateError);
    });

    test('refuses a folder that holds a folder', () {
      expect(() => removeEmptyFolder(layout(), 'f1', {}), throwsStateError);
    });

    test('removes a folder holding only deleted entries', () {
      final tree = [
        {
          'folderId': 'f3',
          'folderName': 'Old',
          'children': [
            {'parentId': 'f3', 'enterpriseAccountId': 5},
          ],
        },
      ];
      expect(removeEmptyFolder(tree, 'f3', {}), isEmpty);
    });

    test('refuses a folder that does not exist', () {
      expect(() => removeEmptyFolder(layout(), 'nope', {'5'}), throwsStateError);
    });

    test('does not change the layout it was given', () {
      final input = layout();
      removeEmptyFolder(input, 'f2', {'5'});
      expect(input, layout());
    });
  });

  group('shares', () {
    test('parses Enterprise shares as Safeguard returns them', () {
      // Shape of the reply from the test appliance for an Enterprise entry.
      final shares = parseEnterpriseShares([
        {
          'DisplayName': 'Test Me',
          'Id': 7,
          'IdentityProviderName': 'Local',
          'Name': 'testme',
          'PrincipalKind': 'User',
          'ShareExpirationDate': null,
        },
        {
          'DisplayName': 'Admins',
          'Id': 3,
          'Name': 'Admins',
          'PrincipalKind': 'Group',
          'ShareExpirationDate': '2027-01-31T23:00:00Z',
        },
      ]);
      expect(shares, hasLength(2));
      expect(shares[0].id, 7);
      expect(shares[0].label, 'Test Me (testme)');
      expect(shares[0].isGroup, isFalse);
      expect(shares[0].expires, isNull);
      expect(shares[1].isGroup, isTrue);
      expect(shares[1].label, 'Admins');
      expect(shares[1].expires, DateTime.utc(2027, 1, 31, 23));
    });

    test('reads a Personal entry\'s share from its own fields', () {
      final shares = parsePersonalShares({
        'Id': 4,
        'Name': 'mine',
        'SharedWithId': 1,
        'SharedWithUser': {'Id': 1, 'Name': 'sglocaladmin', 'DisplayName': 'sglocaladmin'},
        'ShareExpirationDate': null,
      });
      expect(shares.single.id, 1);
      expect(shares.single.label, 'sglocaladmin');
    });

    test('parses groups to share with as Safeguard returns them', () {
      // Reply of Me/Certificates/ShareWithUserGroups on the test appliance.
      final groups = parseShareCandidates([
        {
          'Id': 11,
          'Name': 'sharegroup',
          'Description': null,
          'DirectoryProperties': {'DirectoryId': null},
        },
      ], kind: 'Group');
      expect(groups.single.id, 11);
      expect(groups.single.isGroup, isTrue);
      expect(groups.single.label, 'sharegroup');
      final users = parseShareCandidates([
        {'Id': 7, 'Name': 'testme', 'DisplayName': 'Test Me'},
      ], kind: 'User');
      expect(users.single.isGroup, isFalse);
      expect(users.single.label, 'Test Me (testme)');
    });

    test('an unshared Personal entry has no shares', () {
      expect(parsePersonalShares({'Id': 4, 'SharedWithId': null}), isEmpty);
      expect(parseEnterpriseShares('not a list'), isEmpty);
    });
  });

  group('shareRequestBody', () {
    const user = VaultShare(id: 7, name: 'testme', displayName: 'Test Me');
    const group = VaultShare(id: 11, name: 'sharegroup', displayName: 'sharegroup', kind: 'Group');
    final end = DateTime.utc(2027, 1, 15, 17, 30);

    test('without an end date leaves the default to Safeguard', () {
      expect(shareRequestBody(user, VaultType.personal, null), {'SharedWithId': 7});
      expect(shareRequestBody(group, VaultType.enterprise, null), {'Id': 11, 'PrincipalKind': 'Group'});
    });

    test('sends the end date in UTC for both vault types', () {
      expect(shareRequestBody(user, VaultType.personal, end), {
        'SharedWithId': 7,
        'ShareExpirationDate': '2027-01-15T17:30:00.000Z',
      });
      expect(shareRequestBody(user, VaultType.enterprise, end.toLocal()), {
        'Id': 7,
        'PrincipalKind': 'User',
        'ShareExpirationDate': '2027-01-15T17:30:00.000Z',
      });
    });
  });

  group('stored vault type', () {
    test('reads back both vault types', () {
      for (final type in VaultType.values) {
        expect(parseVaultType(type.name), type);
      }
    });

    test('ignores a missing or unknown value', () {
      expect(parseVaultType(null), isNull);
      expect(parseVaultType(''), isNull);
      expect(parseVaultType('Personal Vault'), isNull);
    });
  });
}
