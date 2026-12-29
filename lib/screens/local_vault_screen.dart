import 'package:material_ui/material_ui.dart';

import '../models/local_vault.dart';
import '../services/local_vault_store.dart';
import '../utils/secure_clipboard.dart';
import '../widgets/edit_account_screen.dart';
import '../widgets/entry_details_view.dart';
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

  // Two-pane layout on wide screens: the entry shown in the right pane.
  bool _twoPane = false;
  String? _selectedId;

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
    if (_twoPane) {
      setState(() => _selectedId = entry.id);
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => LocalEntryDetailsScreen(store: widget.store, entry: entry),
    ));
    await _load();
  }

  /// Swipe actions on an entry row: right copies the password, left
  /// deletes the entry after asking.
  Widget _swipeable(LocalVaultEntry entry, Widget child) {
    final colors = Theme.of(context).colorScheme;
    Widget background(IconData icon, String label, Color color, Color onColor, Alignment alignment) {
      return Container(
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.symmetric(vertical: 4),
        alignment: alignment,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: onColor),
            const SizedBox(width: 8),
            Text(label, style: TextStyle(color: onColor, fontWeight: FontWeight.w600)),
          ],
        ),
      );
    }

    return Dismissible(
      key: ValueKey('swipe-${entry.id}'),
      background: background(Icons.content_copy, 'Copy password', colors.primaryContainer,
          colors.onPrimaryContainer, Alignment.centerLeft),
      secondaryBackground: background(Icons.delete_outline, 'Delete', colors.errorContainer,
          colors.onErrorContainer, Alignment.centerRight),
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.startToEnd) {
          if (entry.password.isEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('"${entry.name}" has no password.')),
            );
          } else {
            await copyPasswordWithNotice(context, entry.password);
          }
          return false;
        }
        final deleted = await deleteLocalEntry(context, widget.store, entry);
        if (deleted && _selectedId == entry.id) _selectedId = null;
        // The row goes away with the reload, not with the swipe.
        if (deleted) await _load();
        return false;
      },
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      _twoPane = constraints.maxWidth >= twoPaneMinWidth;
      final list = _buildList(context);
      if (!_twoPane) return list;
      final selected = _entries.where((e) => e.id == _selectedId).firstOrNull;
      return Scaffold(
        appBar: AppBar(title: Text(widget.vault.name)),
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: (constraints.maxWidth * 0.45).clamp(360.0, 480.0), child: list),
            const VerticalDivider(width: 1),
            Expanded(
              child: selected == null
                  ? const NoEntrySelected()
                  : LocalEntryDetailsScreen(
                      key: ValueKey('pane-${selected.id}'),
                      store: widget.store,
                      entry: selected,
                      embedded: true,
                      onChanged: (deleted) async {
                        if (deleted) setState(() => _selectedId = null);
                        await _load();
                      },
                    ),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildList(BuildContext context) {
    final query = _search.trim().toLowerCase();
    final shown = query.isEmpty
        ? _entries
        : _entries
            .where((e) =>
                e.name.toLowerCase().contains(query) || e.accountName.toLowerCase().contains(query))
            .toList();

    return Scaffold(
      appBar: _twoPane ? null : AppBar(title: Text(widget.vault.name)),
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
                  _swipeable(entry, Card(
                    child: ListTile(
                      selected: _twoPane && entry.id == _selectedId,
                      leading: Icon(Icons.lock, color: Theme.of(context).colorScheme.primary),
                      title: Text(entry.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: entry.accountName.isEmpty ? null : Text(entry.accountName),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _openEntry(entry),
                    ),
                  )),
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

/// Asks for confirmation, then deletes [entry]. True when deleted.
Future<bool> deleteLocalEntry(BuildContext context, LocalVaultStore store, LocalVaultEntry entry) async {
  final colors = Theme.of(context).colorScheme;
  final messenger = ScaffoldMessenger.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Delete entry?'),
      content: Text('Delete "${entry.name}"? This cannot be undone.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text('Delete', style: TextStyle(color: colors.error)),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  try {
    await store.deleteEntry(entry.id);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Could not delete "${entry.name}": $e')));
    return false;
  }
  messenger.showSnackBar(SnackBar(content: Text('Deleted "${entry.name}".')));
  return true;
}

/// One entry of a local vault, shown with the same details view as a
/// Safeguard entry (widgets/entry_details_view.dart), with Edit and Delete.
///
/// On a wide screen it is shown in the vault's right pane ([embedded]);
/// it then calls [onChanged] after an edit or a delete instead of closing.
class LocalEntryDetailsScreen extends StatefulWidget {
  final LocalVaultStore store;
  final LocalVaultEntry entry;
  final bool embedded;

  /// Called with true after a delete, false after an edit.
  final ValueChanged<bool>? onChanged;

  const LocalEntryDetailsScreen({
    super.key,
    required this.store,
    required this.entry,
    this.embedded = false,
    this.onChanged,
  });

  @override
  State<LocalEntryDetailsScreen> createState() => _LocalEntryDetailsScreenState();
}

class _LocalEntryDetailsScreenState extends State<LocalEntryDetailsScreen> {
  late LocalVaultEntry _entry = widget.entry;

  @override
  void didUpdateWidget(LocalEntryDetailsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.entry, widget.entry)) _entry = widget.entry;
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
      widget.onChanged?.call(false);
    }
  }

  Future<void> _delete() async {
    if (!await deleteLocalEntry(context, widget.store, _entry) || !mounted) return;
    if (widget.embedded) {
      widget.onChanged?.call(true);
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = _entry;
    final expiration = entry.expiration;
    final expired = expiration != null && DateTime.now().isAfter(expiration);
    final password = entry.password;

    return EntryDetailsFrame(
      embedded: widget.embedded,
      title: entry.name,
      actions: [
        IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit), onPressed: _edit),
        IconButton(
          tooltip: 'Delete',
          icon: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
          onPressed: _delete,
        ),
      ],
      body: EntryDetailsView(
        key: ValueKey('local-entry-${entry.id}'),
        fields: [
          EntryField('Name', entry.fields['Name']),
          EntryField('Account Name', entry.fields['AccountName']),
          EntryField('URL', entry.fields['Url']),
          EntryField('Notes', entry.fields['Notes']),
          EntryField('Created', formatDateTime(entry.createdAt)),
          EntryField('Changed', formatDateTime(entry.updatedAt)),
          EntryField(
            'Expiration',
            expiration != null ? formatDateTime(expiration) : null,
            emptyText: '(No expiration)',
            error: expired ? 'This entry has expired.' : null,
          ),
        ],
        password: password.isEmpty ? null : EntryPassword.value(password),
      ),
    );
  }
}
