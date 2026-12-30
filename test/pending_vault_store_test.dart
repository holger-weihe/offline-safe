import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/services/pending_vault_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('starts empty', () async {
    expect(await PendingVaultStore().load('alice'), isEmpty);
  });

  test('adds and removes vault ids per user', () async {
    final store = PendingVaultStore();
    await store.add('alice', 'v1');
    await store.add('alice', 'v2');
    await store.add('bob', 'v3');
    expect(await store.load('alice'), {'v1', 'v2'});
    expect(await store.load('bob'), {'v3'});

    await store.remove('alice', 'v1');
    expect(await store.load('alice'), {'v2'});
    await store.remove('alice', 'v2');
    expect(await store.load('alice'), isEmpty);
    expect(await store.load('bob'), {'v3'});
  });

  test('removing an unknown id changes nothing', () async {
    final store = PendingVaultStore();
    await store.add('alice', 'v1');
    await store.remove('alice', 'other');
    expect(await store.load('alice'), {'v1'});
  });

  test('a damaged stored value reads as empty', () async {
    FlutterSecureStorage.setMockInitialValues({'pending_safeguard_vaults_alice': 'not json'});
    expect(await PendingVaultStore().load('alice'), isEmpty);
  });
}
