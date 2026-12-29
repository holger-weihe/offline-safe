/// Storage scopes keep each Safeguard vault's data apart.
///
/// Everything stored for a Safeguard appliance (configuration, client
/// certificate, vault type, offline password cache) is keyed by a scope
/// string. The first Safeguard vault of a user, created from the setup that
/// existed before vaults were added, uses the username itself, so its stored
/// data stays where it is. Every other Safeguard vault gets
/// `<username>/safeguard/<vault id>`.
///
/// The offline cache of every scope lives in the owning user's database and
/// is encrypted with that user's data key, so the database and the key are
/// looked up through [ownerOf].
class StorageScope {
  StorageScope._();

  /// Vault id of the Safeguard vault made from the setup that existed before
  /// vaults were added. Its scope is the username.
  static const String legacyVaultId = 'safeguard';

  static final Map<String, String> _owners = {};

  /// The scope of the Safeguard vault [vaultId] of local user [username].
  static String forSafeguardVault(String username, String vaultId) =>
      vaultId == legacyVaultId ? username : '$username/safeguard/$vaultId';

  /// Records that [scope] belongs to local user [owner].
  static void register(String scope, String owner) {
    if (scope != owner) _owners[scope] = owner;
  }

  /// The local user a scope (or a plain username) belongs to.
  static String ownerOf(String scopeOrUsername) => _owners[scopeOrUsername] ?? scopeOrUsername;

  /// Forgets every scope of [owner], for example on logout.
  static void forgetOwner(String owner) => _owners.removeWhere((_, o) => o == owner);
}
