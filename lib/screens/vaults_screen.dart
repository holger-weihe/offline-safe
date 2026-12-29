import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/local_vault.dart';
import '../services/local_vault_store.dart';
import '../utils/status_colors.dart';
import '../utils/time_ago.dart';
import 'local_vault_screen.dart';

/// An entry of a Safeguard vault's offline copy, for the search across
/// vaults. Passwords are not part of it.
typedef SafeguardEntryName = ({String name, String accountName});

/// The first screen after login: the user's vaults.
///
/// A vault is either kept on this device, or a Safeguard vault that shows the
/// accounts of one Safeguard appliance. Tapping a Safeguard vault opens its
/// Password Vault, or Safeguard Setup when it is not set up yet. Every vault
/// has a pencil to rename or delete it; for a Safeguard vault it also leads
/// to Safeguard Setup.
class VaultsScreen extends StatefulWidget {
  final LocalVaultStore store;

  /// The server address of a Safeguard vault, or null when not set up.
  final Future<String?> Function(LocalVault vault) safeguardAddressOf;

  /// Opens a Safeguard vault: its Password Vault, or Setup when not set up.
  final ValueChanged<LocalVault> onOpenSafeguard;

  /// Opens Safeguard Setup for a Safeguard vault.
  final ValueChanged<LocalVault> onSafeguardSetup;

  /// Called after a Safeguard vault was created, to set it up.
  final ValueChanged<LocalVault> onSafeguardCreated;

  /// Deletes what is stored for a Safeguard vault (setup, client
  /// certificate, offline cache) before the vault itself is deleted.
  final Future<void> Function(LocalVault vault) onDeleteSafeguard;

  /// Changed by the parent to make the list reload, for example after a
  /// Safeguard vault was set up.
  final int refreshToken;

  /// The Safeguard vault with a live session, if any.
  final String? connectedVaultId;

  /// When a Safeguard vault's offline copy was last saved, or null.
  final Future<DateTime?> Function(LocalVault vault)? safeguardCacheTimeOf;

  /// The entries of a Safeguard vault's offline copy, for the search.
  final Future<List<SafeguardEntryName>> Function(LocalVault vault)? safeguardEntriesOf;

  /// Opens a Safeguard vault with its search set to [query], from a search
  /// result.
  final void Function(LocalVault vault, String query)? onOpenSafeguardEntry;

  const VaultsScreen({
    super.key,
    required this.store,
    required this.safeguardAddressOf,
    required this.onOpenSafeguard,
    required this.onSafeguardSetup,
    required this.onSafeguardCreated,
    required this.onDeleteSafeguard,
    this.refreshToken = 0,
    this.connectedVaultId,
    this.safeguardCacheTimeOf,
    this.safeguardEntriesOf,
    this.onOpenSafeguardEntry,
  });

  @override
  State<VaultsScreen> createState() => _VaultsScreenState();
}

class _VaultsScreenState extends State<VaultsScreen> {
  List<LocalVault> _vaults = const [];
  Map<String, String?> _addresses = const {};
  Map<String, DateTime?> _cacheTimes = const {};
  bool _loading = true;
  String? _error;

  // Search across all vaults.
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  List<_SearchHit>? _index; // Built on the first search after a load
  bool _indexing = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(VaultsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshToken != widget.refreshToken) _load();
  }

  Future<void> _load() async {
    try {
      final vaults = await widget.store.listVaults();
      final addresses = <String, String?>{
        for (final v in vaults.where((v) => v.isSafeguard)) v.id: await widget.safeguardAddressOf(v),
      };
      final cacheTimes = <String, DateTime?>{
        for (final v in vaults.where((v) => v.isSafeguard)) v.id: await widget.safeguardCacheTimeOf?.call(v),
      };
      if (!mounted) return;
      setState(() {
        _vaults = vaults;
        _addresses = addresses;
        _cacheTimes = cacheTimes;
        _index = null;
        _loading = false;
        _error = null;
      });
      // Search results shown while the vaults reload are built again.
      if (_query.trim().isNotEmpty) unawaited(_buildIndex());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the vaults: $e';
      });
    }
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<_VaultDialogResult?> _showDialog({LocalVault? vault}) {
    return showDialog<_VaultDialogResult>(
      context: context,
      builder: (context) => _VaultDialog(
        vault: vault,
        existing: _vaults.where((v) => v.id != vault?.id).map((v) => v.name).toList(),
      ),
    );
  }

  Future<void> _addVault() async {
    final result = await _showDialog();
    if (result == null || result.action != _VaultAction.save) return;
    try {
      final kind = result.safeguard ? VaultKind.safeguard : VaultKind.local;
      final vault = await widget.store.createVault(result.name, kind: kind);
      await _load();
      if (vault.isSafeguard) {
        widget.onSafeguardCreated(vault);
      } else {
        _showMessage('Created vault "${vault.name}".');
      }
    } catch (e) {
      _showMessage(e is FormatException ? e.message : 'Could not create the vault: $e');
    }
  }

  Future<void> _editVault(LocalVault vault) async {
    final result = await _showDialog(vault: vault);
    if (result == null) return;
    try {
      switch (result.action) {
        case _VaultAction.setup:
          widget.onSafeguardSetup(vault);
          return;
        case _VaultAction.delete:
          if (!await _confirmDelete(vault)) return;
          if (vault.isSafeguard) await widget.onDeleteSafeguard(vault);
          await widget.store.deleteVault(vault.id);
          _showMessage('Deleted vault "${vault.name}".');
        case _VaultAction.save:
          if (result.name.trim() == vault.name) return;
          await widget.store.renameVault(vault.id, result.name);
          _showMessage('Renamed vault to "${result.name.trim()}".');
      }
      await _load();
    } catch (e) {
      _showMessage(e is FormatException ? e.message : 'Could not change the vault: $e');
    }
  }

  Future<bool> _confirmDelete(LocalVault vault) async {
    final colors = Theme.of(context).colorScheme;
    final String message;
    if (vault.isSafeguard) {
      message = 'Delete the Safeguard vault "${vault.name}"? Its Safeguard Setup, client '
          'certificate and offline password cache on this device are deleted. '
          'Nothing changes on the Safeguard appliance.';
    } else {
      final entries = vault.entryCount == 1 ? '1 entry' : '${vault.entryCount} entries';
      message = vault.entryCount == 0
          ? 'Delete the vault "${vault.name}"?'
          : 'Delete the vault "${vault.name}" and its $entries? This cannot be undone.';
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete vault?'),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Delete', style: TextStyle(color: colors.error)),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _openVault(LocalVault vault) async {
    if (vault.isSafeguard) {
      widget.onOpenSafeguard(vault);
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => LocalVaultScreen(store: widget.store, vault: vault),
    ));
    await _load(); // Entry counts may have changed
  }

  String _subtitle(LocalVault vault) {
    if (vault.isSafeguard) {
      final address = _addresses[vault.id];
      if (address == null) return 'Safeguard · not set up yet';
      final cachedAt = _cacheTimes[vault.id];
      final copy = cachedAt == null ? 'No offline copy yet' : 'Offline copy saved ${describeAge(cachedAt)}';
      return '$address\n$copy';
    }
    return vault.entryCount == 1 ? '1 entry' : '${vault.entryCount} entries';
  }

  bool _isConnected(LocalVault vault) => vault.isSafeguard && vault.id == widget.connectedVaultId;

  /// Collects the entries of every vault for the search: a local vault's
  /// entries, and the offline copy of each Safeguard vault.
  Future<void> _buildIndex() async {
    if (_indexing) return;
    _indexing = true;
    final hits = <_SearchHit>[];
    for (final vault in _vaults) {
      try {
        if (vault.isSafeguard) {
          final entries = await widget.safeguardEntriesOf?.call(vault) ?? const [];
          for (final e in entries) {
            hits.add(_SearchHit(vault, e.name, e.accountName));
          }
        } else {
          for (final e in await widget.store.listEntries(vault.id)) {
            hits.add(_SearchHit(vault, e.name, e.accountName, localEntry: e));
          }
        }
      } catch (_) {
        // A vault that cannot be read is left out of the results.
      }
    }
    _indexing = false;
    if (mounted) setState(() => _index = hits);
  }

  void _onSearch(String value) {
    setState(() => _query = value);
    if (value.trim().isNotEmpty && _index == null) _buildIndex();
  }

  Future<void> _openHit(_SearchHit hit) async {
    final entry = hit.localEntry;
    if (entry == null) {
      widget.onOpenSafeguardEntry?.call(hit.vault, hit.name);
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => LocalEntryDetailsScreen(store: widget.store, entry: entry),
    ));
    await _load();
  }

  Widget _buildSearchField() {
    return TextField(
      controller: _searchController,
      decoration: InputDecoration(
        hintText: 'Search all vaults...',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
                icon: const Icon(Icons.clear),
                onPressed: () {
                  _searchController.clear();
                  _onSearch('');
                },
              ),
        border: const OutlineInputBorder(),
      ),
      onChanged: _onSearch,
    );
  }

  List<Widget> _buildResults(ColorScheme colors) {
    final index = _index;
    if (index == null) {
      return const [Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))];
    }
    final query = _query.trim().toLowerCase();
    final hits = index.where((h) => h.matches(query)).toList();
    if (hits.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'No entries match "${_query.trim()}".',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
        ),
      ];
    }
    return [
      for (final hit in hits)
        Card(
          child: ListTile(
            leading: Icon(Icons.lock, color: colors.primary),
            title: Text(hit.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              [if (hit.accountName.isNotEmpty) hit.accountName, 'in ${hit.vault.name}'].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Icon(hit.vault.isSafeguard ? Icons.shield_outlined : Icons.chevron_right),
            onTap: () => _openHit(hit),
          ),
        ),
      if (_vaults.any((v) => v.isSafeguard))
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            'Safeguard vaults are searched in their offline copy.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
        ),
    ];
  }

  Widget _vaultIcon(LocalVault vault, ColorScheme colors) {
    final icon = Icon(vault.isSafeguard ? Icons.shield : Icons.inventory_2, color: colors.primary);
    if (!_isConnected(vault)) return icon;
    return Badge(
      backgroundColor: StatusColors.of(context, StatusKind.success).accent,
      smallSize: 10,
      child: icon,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                if (_vaults.isNotEmpty) ...[
                  _buildSearchField(),
                  const SizedBox(height: 12),
                ],
                if (_query.trim().isNotEmpty)
                  ..._buildResults(colors)
                else ...[
                if (_vaults.isEmpty && _error == null)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No vaults yet. Use "Add vault" to create one, either kept on this '
                      'device or connected to a Safeguard appliance.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                  ),
                for (final vault in _vaults)
                  Card(
                    child: ListTile(
                      leading: _vaultIcon(vault, colors),
                      title: Row(
                        children: [
                          Flexible(
                            child: Text(
                              vault.name,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (_isConnected(vault)) ...[
                            const SizedBox(width: 8),
                            Text(
                              'Connected',
                              style: TextStyle(
                                fontSize: 12,
                                color: StatusColors.of(context, StatusKind.success).accent,
                              ),
                            ),
                          ],
                        ],
                      ),
                      isThreeLine: vault.isSafeguard && _addresses[vault.id] != null,
                      subtitle: Text(_subtitle(vault)),
                      trailing: IconButton(
                        tooltip: 'Edit vault',
                        icon: const Icon(Icons.edit),
                        onPressed: () => _editVault(vault),
                      ),
                      onTap: () => _openVault(vault),
                    ),
                  ),
                ],
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading ? null : _addVault,
        icon: const Icon(Icons.add),
        label: const Text('Add vault'),
      ),
    );
  }
}

/// One entry found by the search across vaults.
class _SearchHit {
  final LocalVault vault;
  final String name;
  final String accountName;

  /// Set for an entry of a local vault.
  final LocalVaultEntry? localEntry;

  _SearchHit(this.vault, this.name, this.accountName, {this.localEntry});

  bool matches(String lowerQuery) =>
      name.toLowerCase().contains(lowerQuery) || accountName.toLowerCase().contains(lowerQuery);
}

enum _VaultAction { save, delete, setup }

class _VaultDialogResult {
  final _VaultAction action;
  final String name;
  final bool safeguard;

  const _VaultDialogResult(this.action, {this.name = '', this.safeguard = false});
}

/// New vault (name and the Safeguard switch), or edit an existing vault
/// (rename, delete, and Safeguard Setup for a Safeguard vault).
class _VaultDialog extends StatefulWidget {
  final LocalVault? vault;
  final List<String> existing;

  const _VaultDialog({required this.vault, required this.existing});

  @override
  State<_VaultDialog> createState() => _VaultDialogState();
}

class _VaultDialogState extends State<_VaultDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.vault?.name ?? '');
  bool _safeguard = false;

  bool get _isNew => widget.vault == null;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() => Navigator.pop(
        context,
        _VaultDialogResult(_VaultAction.save, name: _name.text, safeguard: _safeguard),
      );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = _name.text;
    final error = text.isEmpty ? null : validateVaultName(text, widget.existing);
    final canSave = text.trim().isNotEmpty && error == null && text.trim() != widget.vault?.name;
    final isSafeguardVault = widget.vault?.isSafeguard ?? false;

    return AlertDialog(
      title: Text(_isNew ? 'New vault' : 'Edit vault'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _name,
              autofocus: _isNew,
              maxLength: 100,
              decoration: InputDecoration(
                labelText: 'Name',
                border: const OutlineInputBorder(),
                errorText: error,
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (canSave) _save();
              },
            ),
            if (_isNew)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: Icon(Icons.shield, color: _safeguard ? colors.primary : colors.onSurfaceVariant),
                title: const Text('Safeguard vault'),
                subtitle: Text(_safeguard
                    ? 'Shows the accounts of a Safeguard appliance. Safeguard Setup opens next.'
                    : 'Off: entries are kept only on this device.'),
                value: _safeguard,
                onChanged: (value) => setState(() => _safeguard = value),
              ),
            if (isSafeguardVault) ...[
              const SizedBox(height: 4),
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(context, const _VaultDialogResult(_VaultAction.setup)),
                icon: const Icon(Icons.settings),
                label: const Text('Safeguard Setup'),
              ),
            ],
            if (!_isNew) ...[
              const SizedBox(height: 4),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: colors.error),
                onPressed: () => Navigator.pop(context, const _VaultDialogResult(_VaultAction.delete)),
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete vault'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: canSave ? _save : null,
          child: Text(_isNew ? 'Create' : 'Rename'),
        ),
      ],
    );
  }
}
