import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/utils/storage_scope.dart';

void main() {
  tearDown(() {
    StorageScope.forgetOwner('alice');
    StorageScope.forgetOwner('bob');
  });

  test('the Safeguard vault adopted from the old setup uses the username', () {
    expect(StorageScope.forSafeguardVault('alice', StorageScope.legacyVaultId), 'alice');
  });

  test('other Safeguard vaults get their own scope', () {
    final a = StorageScope.forSafeguardVault('alice', 'v1');
    final b = StorageScope.forSafeguardVault('alice', 'v2');
    expect(a, 'alice/safeguard/v1');
    expect(a, isNot(b));
    expect(StorageScope.forSafeguardVault('bob', 'v1'), isNot(a));
  });

  test('a registered scope belongs to its owner', () {
    final scope = StorageScope.forSafeguardVault('alice', 'v1');
    expect(StorageScope.ownerOf(scope), scope); // Unknown until registered
    StorageScope.register(scope, 'alice');
    expect(StorageScope.ownerOf(scope), 'alice');
    expect(StorageScope.ownerOf('alice'), 'alice');
  });

  test('forgetting an owner forgets only its scopes', () {
    final a = StorageScope.forSafeguardVault('alice', 'v1');
    final b = StorageScope.forSafeguardVault('bob', 'v1');
    StorageScope.register(a, 'alice');
    StorageScope.register(b, 'bob');
    StorageScope.forgetOwner('alice');
    expect(StorageScope.ownerOf(a), a);
    expect(StorageScope.ownerOf(b), 'bob');
  });
}
