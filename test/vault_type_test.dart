import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/models/api_request.dart';
import 'package:sgpwmobile/services/safeguard_service.dart';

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

    test('each type reads its own folder tree preference', () {
      expect(VaultType.enterprise.treePreference, 'enterpriseVault.tree');
      expect(VaultType.personal.treePreference, 'personalVault.tree');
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
}
