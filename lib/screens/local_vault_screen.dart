import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../models/local_vault.dart';
import '../services/local_vault_store.dart';
import '../widgets/edit_account_screen.dart';
import '../widgets/password_display.dart';

/// The entries of one vault kept on this device.
class LocalVaultScreen extends StatefulWidget {
  final LocalVaultStore store;
  final LocalVault vault;

  const LocalVaultScreen({super.key, required this.store, required this.vault});

  @override
  State<LocalVaultScreen> createState() => _LocalVaultScreenState();
}

class _LocalVaultScreenState extends State<LocalVaultScreen> {
  List<LocalVaultEntry> _entries = const [];
  bool _loading = true;
  String? _error;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final entries = await widget.store.listEntries(widget.vault.id);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the entries: $e';
      });
    }
  }

  Future<void> _addEntry() async {
    final created = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => EditAccountScreen(
        account: const {},
        isNew: true,
        onSave: (edit) async {
          try {
            await widget.store.createEntry(widget.vault.id, applyAccountEdit(const {}, edit));
            return null;
          } catch (e) {
            return 'Could not save the entry: $e';
          }
        },
      ),
    ));
    if (created == true) {
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Entry created.')));
      }
    }
  }

  Future<void> _openEntry(LocalVaultEntry entry) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => LocalEntryDetailsScreen(store: widget.store, entry: entry),
    ));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.trim().toLowerCase();
    final shown = query.isEmpty
        ? _entries
        : _entries
            .where((e) =>
                e.name.toLowerCase().contains(query) || e.accountName.toLowerCase().contains(query))
            .toList();

    return Scaffold(
      appBar: AppBar(title: Text(widget.vault.name)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                TextField(
                  decoration: const InputDecoration(
                    hintText: 'Search entries...',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => setState(() => _search = v),
                ),
                const SizedBox(height: 12),
                if (_error != null)
                  Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                if (_entries.isEmpty && _error == null)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('No entries yet. Use "Add entry" to create one.')),
                  ),
                for (final entry in shown)
                  Card(
                    child: ListTile(
                      leading: Icon(Icons.lock, color: Theme.of(context).colorScheme.primary),
                      title: Text(entry.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: entry.accountName.isEmpty ? null : Text(entry.accountName),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _openEntry(entry),
                    ),
                  ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading ? null : _addEntry,
        icon: const Icon(Icons.add),
        label: const Text('Add entry'),
      ),
    );
  }
}

/// One entry of a local vault: its fields with copy buttons, the password
/// hidden until shown and then colour-coded, and Edit and Delete.
class LocalEntryDetailsScreen extends StatefulWidget {
  final LocalVaultStore store;
  final LocalVaultEntry entry;

  const LocalEntryDetailsScreen({super.key, required this.store, required this.entry});

  @override
  State<LocalEntryDetailsScreen> createState() => _LocalEntryDetailsScreenState();
}

class _LocalEntryDetailsScreenState extends State<LocalEntryDetailsScreen> {
  late LocalVaultEntry _entry = widget.entry;
  bool _showPassword = false;

  void _copy(String value) {
    Clipboard.setData(ClipboardData(text: value));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Copied to clipboard'), duration: Duration(seconds: 2)),
    );
  }

  Future<void> _edit() async {
    LocalVaultEntry? updated;
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => EditAccountScreen(
        account: _entry.accountMap,
        onSave: (edit) async {
          if (edit.isEmpty) return null;
          try {
            updated = await widget.store.updateEntry(_entry, applyAccountEdit(_entry.fields, edit));
            return null;
          } catch (e) {
            return 'Could not save the entry: $e';
          }
        },
      ),
    ));
    if (saved == true && updated != null && mounted) {
      setState(() => _entry = updated!);
    }
  }

  Future<void> _delete() async {
    final colors = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete entry?'),
        content: Text('Delete "${_entry.name}"? This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Delete', style: TextStyle(color: colors.error)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await widget.store.deleteEntry(_entry.id);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(SnackBar(content: Text('Deleted "${_entry.name}".')));
  }

  Widget _field(String label, Object? value, {String emptyText = '(Not set)', String? error}) {
    final text = value?.toString() ?? '';
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        errorText: error,
        suffixIcon: text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Copy $label',
                icon: const Icon(Icons.content_copy, size: 20),
                onPressed: () => _copy(text),
              ),
      ),
      child: text.isEmpty
          ? Text(emptyText, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))
          : SelectableText(text),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entry = _entry;
    final expiration = entry.expiration;
    final expired = expiration != null && DateTime.now().isAfter(expiration);
    final password = entry.password;

    return Scaffold(
      appBar: AppBar(
        title: Text(entry.name),
        actions: [
          IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit), onPressed: _edit),
          IconButton(
            tooltip: 'Delete',
            icon: Icon(Icons.delete, color: Theme.of(context).colorScheme.error),
            onPressed: _delete,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _field('Name', entry.fields['Name']),
          const SizedBox(height: 12),
          _field('Account Name', entry.fields['AccountName']),
          const SizedBox(height: 12),
          _field('URL', entry.fields['Url']),
          const SizedBox(height: 12),
          _field('Notes', entry.fields['Notes']),
          const SizedBox(height: 12),
          _field('Created', formatDateTime(entry.createdAt)),
          const SizedBox(height: 12),
          _field('Changed', formatDateTime(entry.updatedAt)),
          const SizedBox(height: 12),
          _field(
            'Expiration',
            expiration != null ? formatDateTime(expiration) : null,
            emptyText: '(No expiration)',
            error: expired ? 'This entry has expired.' : null,
          ),
          if (password.isNotEmpty) ...[
            const SizedBox(height: 12),
            InputDecorator(
              decoration: InputDecoration(
                labelText: 'Password',
                border: const OutlineInputBorder(),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: _showPassword ? 'Hide password' : 'Show password',
                      icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                      onPressed: () => setState(() => _showPassword = !_showPassword),
                    ),
                    IconButton(
                      tooltip: 'Copy Password',
                      icon: const Icon(Icons.content_copy, size: 20),
                      onPressed: () => _copy(password),
                    ),
                  ],
                ),
              ),
              child: _showPassword
                  ? RichText(text: TextSpan(children: buildColoredPasswordSpans(password)))
                  : Text(maskPassword(password), style: const TextStyle(fontFamily: 'monospace')),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                buildColorLegendItem('Numbers', Colors.orange),
                buildColorLegendItem('Special', Colors.blue),
                buildColorLegendItem('Upper', Colors.black),
                buildColorLegendItem('Lower', Colors.red),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
