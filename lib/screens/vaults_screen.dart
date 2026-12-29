import 'package:material_ui/material_ui.dart';

import '../models/local_vault.dart';
import '../services/local_vault_store.dart';
import 'local_vault_screen.dart';

/// The first screen after login: the Safeguard vault and the user's vaults
/// kept on this device.
///
/// "Safeguard" is always listed and cannot be deleted. Tapping it opens the
/// Password Vault, or Safeguard Setup when no appliance is set up yet; its
/// pencil opens Setup. Other vaults open their own list of entries; their
/// pencil renames or deletes them.
class VaultsScreen extends StatefulWidget {
  final LocalVaultStore store;

  /// The Safeguard server address, or null when Safeguard is not set up.
  final String? safeguardAddress;

  final VoidCallback onOpenSafeguard;
  final VoidCallback onEditSafeguard;

  const VaultsScreen({
    super.key,
    required this.store,
    required this.safeguardAddress,
    required this.onOpenSafeguard,
    required this.onEditSafeguard,
  });

  @override
  State<VaultsScreen> createState() => _VaultsScreenState();
}

class _VaultsScreenState extends State<VaultsScreen> {
  List<LocalVault> _vaults = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final vaults = await widget.store.listVaults();
      if (!mounted) return;
      setState(() {
        _vaults = vaults;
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

  /// Asks for a vault name. [vault] is null for a new vault; for an existing
  /// one the dialog also offers Delete. Returns the name, '' for delete, or
  /// null when cancelled.
  Future<String?> _askName({LocalVault? vault}) {
    return showDialog<String>(
      context: context,
      builder: (context) => _VaultNameDialog(
        initial: vault?.name ?? '',
        existing: _vaults.where((v) => v.id != vault?.id).map((v) => v.name).toList(),
        canDelete: vault != null,
      ),
    );
  }

  Future<void> _addVault() async {
    final name = await _askName();
    if (name == null || name.isEmpty) return;
    try {
      await widget.store.createVault(name);
      await _load();
      _showMessage('Created vault "${name.trim()}".');
    } catch (e) {
      _showMessage(e is FormatException ? e.message : 'Could not create the vault: $e');
    }
  }

  Future<void> _editVault(LocalVault vault) async {
    final name = await _askName(vault: vault);
    if (name == null) return;
    try {
      if (name.isEmpty) {
        if (!await _confirmDelete(vault)) return;
        await widget.store.deleteVault(vault.id);
        _showMessage('Deleted vault "${vault.name}".');
      } else if (name.trim() != vault.name) {
        await widget.store.renameVault(vault.id, name);
        _showMessage('Renamed vault to "${name.trim()}".');
      }
      await _load();
    } catch (e) {
      _showMessage(e is FormatException ? e.message : 'Could not change the vault: $e');
    }
  }

  Future<bool> _confirmDelete(LocalVault vault) async {
    final colors = Theme.of(context).colorScheme;
    final entries = vault.entryCount == 1 ? '1 entry' : '${vault.entryCount} entries';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete vault?'),
        content: Text(vault.entryCount == 0
            ? 'Delete the vault "${vault.name}"?'
            : 'Delete the vault "${vault.name}" and its $entries? This cannot be undone.'),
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
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => LocalVaultScreen(store: widget.store, vault: vault),
    ));
    await _load(); // Entry counts may have changed
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final address = widget.safeguardAddress;

    return Scaffold(
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text(
                    'Vaults (${_vaults.length + 1})',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_error!, style: TextStyle(color: colors.error)),
                  ),
                Card(
                  child: ListTile(
                    leading: Icon(Icons.shield, color: colors.primary),
                    title: const Text('Safeguard', style: TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(address ?? 'Not set up yet'),
                    trailing: IconButton(
                      tooltip: 'Safeguard Setup',
                      icon: const Icon(Icons.edit),
                      onPressed: widget.onEditSafeguard,
                    ),
                    onTap: widget.onOpenSafeguard,
                  ),
                ),
                for (final vault in _vaults)
                  Card(
                    child: ListTile(
                      leading: Icon(Icons.inventory_2, color: colors.primary),
                      title: Text(vault.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(vault.entryCount == 1 ? '1 entry' : '${vault.entryCount} entries'),
                      trailing: IconButton(
                        tooltip: 'Rename or delete',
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

/// Name dialog for a new vault, or rename/delete for an existing one.
class _VaultNameDialog extends StatefulWidget {
  final String initial;
  final List<String> existing;
  final bool canDelete;

  const _VaultNameDialog({required this.initial, required this.existing, required this.canDelete});

  @override
  State<_VaultNameDialog> createState() => _VaultNameDialogState();
}

class _VaultNameDialogState extends State<_VaultNameDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = _name.text;
    final error = text.isEmpty ? null : validateVaultName(text, widget.existing);
    final canSave = text.trim().isNotEmpty && error == null && text.trim() != widget.initial;

    return AlertDialog(
      title: Text(widget.canDelete ? 'Edit vault' : 'New vault'),
      content: TextField(
        controller: _name,
        autofocus: true,
        maxLength: 100,
        decoration: InputDecoration(
          labelText: 'Name',
          border: const OutlineInputBorder(),
          errorText: error,
        ),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) {
          if (canSave) Navigator.pop(context, _name.text);
        },
      ),
      actions: [
        if (widget.canDelete)
          TextButton(
            onPressed: () => Navigator.pop(context, ''),
            child: Text('Delete', style: TextStyle(color: colors.error)),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: canSave ? () => Navigator.pop(context, _name.text) : null,
          child: Text(widget.canDelete ? 'Rename' : 'Create'),
        ),
      ],
    );
  }
}
