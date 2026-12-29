import 'package:material_ui/material_ui.dart';

import '../models/local_vault.dart';
import '../services/local_vault_store.dart';
import 'local_vault_screen.dart';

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

  const VaultsScreen({
    super.key,
    required this.store,
    required this.safeguardAddressOf,
    required this.onOpenSafeguard,
    required this.onSafeguardSetup,
    required this.onSafeguardCreated,
    required this.onDeleteSafeguard,
    this.refreshToken = 0,
  });

  @override
  State<VaultsScreen> createState() => _VaultsScreenState();
}

class _VaultsScreenState extends State<VaultsScreen> {
  List<LocalVault> _vaults = const [];
  Map<String, String?> _addresses = const {};
  bool _loading = true;
  String? _error;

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
      if (!mounted) return;
      setState(() {
        _vaults = vaults;
        _addresses = addresses;
        _loading = false;
        _error = null;
      });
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
    if (vault.isSafeguard) return _addresses[vault.id] ?? 'Safeguard · not set up yet';
    return vault.entryCount == 1 ? '1 entry' : '${vault.entryCount} entries';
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
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text(
                    'Vaults (${_vaults.length})',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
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
                      leading: Icon(vault.isSafeguard ? Icons.shield : Icons.inventory_2, color: colors.primary),
                      title: Text(vault.name, style: const TextStyle(fontWeight: FontWeight.w600)),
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
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading ? null : _addVault,
        icon: const Icon(Icons.add),
        label: const Text('Add vault'),
      ),
    );
  }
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
