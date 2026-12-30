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
    // Shape of the folder layout stored on the test appliance, plus a
    // subfolder f3 holding entry 7 and a subfolder f4 holding folder f5.
    List<dynamic> layout() => [
          {
            'folderId': 'f1',
            'folderName': 'Unternehmens-Vault',
            'children': [
              {'parentId': 'f1', 'enterpriseAccountId': 5},
              {'parentId': 'f1', 'folderId': 'f2', 'folderName': 'Ein Ordner'},
              {
                'parentId': 'f1',
                'folderId': 'f3',
                'folderName': 'With entry',
                'children': [
                  {'parentId': 'f3', 'enterpriseAccountId': 7},
                ],
              },
              {
                'parentId': 'f1',
                'folderId': 'f4',
                'folderName': 'With folder',
                'children': [
                  {'parentId': 'f4', 'folderId': 'f5', 'folderName': 'Inner'},
                ],
              },
            ],
          },
        ];

    test('removes an empty subfolder and keeps the rest', () {
      final result = removeEmptyFolder(layout(), 'f2', {'5', '7'});
      final children = (result.single as Map<String, dynamic>)['children'] as List;
      expect(children.map((c) => c['folderId'] ?? c['enterpriseAccountId']), [5, 'f3', 'f4']);
    });

    test('refuses a folder that holds an entry', () {
      expect(() => removeEmptyFolder(layout(), 'f3', {'5', '7'}), throwsStateError);
    });

    test('refuses a folder that holds a folder', () {
      expect(() => removeEmptyFolder(layout(), 'f4', {}), throwsStateError);
    });

    test('removes a folder holding only deleted entries', () {
      final result = removeEmptyFolder(layout(), 'f3', {'5'});
      final children = (result.single as Map<String, dynamic>)['children'] as List;
      expect(children.map((c) => c['folderId'] ?? c['enterpriseAccountId']), [5, 'f2', 'f4']);
    });

    test('never removes a top folder, even an empty one', () {
      final tree = [
        {'folderId': 'top', 'folderName': 'Empty top', 'children': []},
      ];
      expect(
        () => removeEmptyFolder(tree, 'top', {}),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'The top folder cannot be deleted.')),
      );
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

  group('addFolder', () {
    List<dynamic> layout() => [
          {
            'folderId': 'f1',
            'folderName': 'Unternehmens-Vault',
            'children': [
              {'parentId': 'f1', 'enterpriseAccountId': 5},
              {'parentId': 'f1', 'folderId': 'f2', 'folderName': 'Ein Ordner'},
            ],
          },
        ];

    test('adds a folder to a top folder, stored like Safeguard stores it', () {
      final result = addFolder(layout(), 'f1', '  New one ', 'n1');
      final children = (result.single as Map<String, dynamic>)['children'] as List;
      expect(children.last, {'parentId': 'f1', 'folderId': 'n1', 'folderName': 'New one'});
      expect(children, hasLength(3));
    });

    test('adds a folder to a subfolder without a children list', () {
      final result = addFolder(layout(), 'f2', 'Inner', 'n2');
      final sub = ((result.single as Map<String, dynamic>)['children'] as List)[1] as Map<String, dynamic>;
      expect(sub['children'], [
        {'parentId': 'f2', 'folderId': 'n2', 'folderName': 'Inner'},
      ]);
    });

    test('refuses an empty name, a taken name and a missing parent', () {
      expect(() => addFolder(layout(), 'f1', '   ', 'n'), throwsStateError);
      expect(() => addFolder(layout(), 'f1', 'ein ordner', 'n'), throwsStateError);
      expect(() => addFolder(layout(), 'gone', 'X', 'n'), throwsStateError);
    });

    test('does not change the layout it was given', () {
      final input = layout();
      addFolder(input, 'f2', 'Inner', 'n2');
      expect(input, layout());
    });

    test('new folder Ids are version 4 UUIDs', () {
      final id = newFolderId();
      expect(id, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      expect(newFolderId(), isNot(id));
    });
  });

  group('removeEntry', () {
    List<dynamic> layout() => [
          {
            'folderId': 'f1',
            'folderName': 'Unternehmens-Vault',
            'children': [
              {'parentId': 'f1', 'enterpriseAccountId': 19},
              {'parentId': 'f1', 'folderId': 'f2', 'folderName': 'Ein Ordner'},
              {
                'parentId': 'f1',
                'folderId': 'f3',
                'folderName': 'Full',
                'children': [
                  {'parentId': 'f3', 'enterpriseAccountId': 21},
                ],
              },
            ],
          },
        ];

    test('removes an entry from a subfolder and keeps the folder', () {
      final result = removeEntry(layout(), '21')!;
      final children = (result.single as Map<String, dynamic>)['children'] as List;
      final full = children[2] as Map<String, dynamic>;
      expect(full['folderName'], 'Full');
      expect(full['children'], isEmpty);
      expect(children.first, {'parentId': 'f1', 'enterpriseAccountId': 19});
    });

    test('removes an entry from the top folder and keeps the other folders as they are', () {
      final result = removeEntry(layout(), '19')!;
      final children = (result.single as Map<String, dynamic>)['children'] as List;
      expect(children.map((c) => (c as Map)['folderName']), ['Ein Ordner', 'Full']);
      expect((children.first as Map).containsKey('children'), isFalse);
    });

    test('returns null when the layout does not list the entry', () {
      expect(removeEntry(layout(), '99'), isNull);
    });

    test('does not change the layout it was given', () {
      final input = layout();
      removeEntry(input, '21');
      expect(input, layout());
    });
  });

  group('moveEntry', () {
    List<dynamic> layout() => [
          {
            'folderId': 'f1',
            'folderName': 'Unternehmens-Vault',
            'children': [
              {'parentId': 'f1', 'enterpriseAccountId': 19},
              {'parentId': 'f1', 'folderId': 'f2', 'folderName': 'Ein Ordner'},
              {
                'parentId': 'f1',
                'folderId': 'f3',
                'folderName': 'Full',
                'children': [
                  {'parentId': 'f3', 'enterpriseAccountId': 7},
                ],
              },
            ],
          },
        ];

    Map<String, dynamic> folder(List<dynamic> tree, String id) {
      Map<String, dynamic>? find(List<dynamic> nodes) {
        for (final n in nodes.whereType<Map<String, dynamic>>()) {
          if (n['folderId'] == id) return n;
          if (n['children'] is List) {
            final f = find(n['children'] as List);
            if (f != null) return f;
          }
        }
        return null;
      }

      return find(tree)!;
    }

    test('moves an entry into a folder without a children list', () {
      final result = moveEntry(layout(), '19', 'f2');
      expect(folder(result, 'f2')['children'], [
        {'parentId': 'f2', 'enterpriseAccountId': 19},
      ]);
      final top = folder(result, 'f1')['children'] as List;
      expect(top.any((n) => n['enterpriseAccountId'] == 19), isFalse);
    });

    test('moves an entry out of a subfolder to the top folder', () {
      final result = moveEntry(layout(), '7', 'f1');
      expect(folder(result, 'f3')['children'], isEmpty);
      expect((folder(result, 'f1')['children'] as List).last, {'parentId': 'f1', 'enterpriseAccountId': 7});
    });

    test('adds an entry the layout did not list yet', () {
      final result = moveEntry(layout(), '42', 'f3');
      expect(folder(result, 'f3')['children'], [
        {'parentId': 'f3', 'enterpriseAccountId': 7},
        {'parentId': 'f3', 'enterpriseAccountId': 42},
      ]);
    });

    test('refuses a missing folder and the folder the entry is already in', () {
      expect(() => moveEntry(layout(), '19', 'gone'), throwsStateError);
      expect(() => moveEntry(layout(), '7', 'f3'), throwsStateError);
    });

    test('does not change the layout it was given', () {
      final input = layout();
      moveEntry(input, '19', 'f2');
      expect(input, layout());
    });
  });

  group('renameFolder', () {
    List<dynamic> layout() => [
          {
            'folderId': 'f1',
            'folderName': 'Unternehmens-Vault',
            'children': [
              {'parentId': 'f1', 'enterpriseAccountId': 5},
              {'parentId': 'f1', 'folderId': 'f2', 'folderName': 'Ein Ordner'},
              {'parentId': 'f1', 'folderId': 'f3', 'folderName': 'Other'},
            ],
          },
        ];

    test('renames a subfolder and keeps everything else', () {
      final result = renameFolder(layout(), 'f2', '  Renamed ');
      final children = (result.single as Map<String, dynamic>)['children'] as List;
      expect(children[1], {'parentId': 'f1', 'folderId': 'f2', 'folderName': 'Renamed'});
      expect(children[0], {'parentId': 'f1', 'enterpriseAccountId': 5});
      expect(children[2], {'parentId': 'f1', 'folderId': 'f3', 'folderName': 'Other'});
    });

    test('renames a top folder, changing only its name', () {
      final result = renameFolder(layout(), 'f1', 'Vault');
      final top = result.single as Map<String, dynamic>;
      expect(top['folderName'], 'Vault');
      expect(top['children'], (layout().single as Map<String, dynamic>)['children']);
    });

    test('allows a change of case only', () {
      final result = renameFolder(layout(), 'f2', 'EIN ORDNER');
      expect(((result.single as Map<String, dynamic>)['children'] as List)[1]['folderName'], 'EIN ORDNER');
    });

    test('refuses an empty name, a name used next to it and a missing folder', () {
      expect(() => renameFolder(layout(), 'f2', '  '), throwsStateError);
      expect(() => renameFolder(layout(), 'f2', 'other'), throwsStateError);
      expect(() => renameFolder(layout(), 'gone', 'X'), throwsStateError);
    });

    test('does not change the layout it was given', () {
      final input = layout();
      renameFolder(input, 'f2', 'Renamed');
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
