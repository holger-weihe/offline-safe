part of '../account_passwords_screen.dart';

/// The details page of one vault entry, opened by tapping the entry in the
/// tree view or the account list. It shows the entry's fields like the
/// New entry / Edit entry screen does, read-only, each with a copy button,
/// and the password hidden until shown, then colour-coded.
///
/// Online, its app bar offers the entry's actions: Edit, Share, Move (an
/// Enterprise entry with somewhere to move to) and Delete. They are the
/// vault screen's own actions; the page rebuilds from the vault screen's
/// data whenever that changes, so it shows the saved values after an edit
/// and the password once it has been fetched. It closes when the entry is
/// deleted.
class _AccountDetailsPage extends StatefulWidget {
  final _AccountPasswordsScreenState vault;

  /// The entry as the tree view or the account list had it.
  final Map<String, dynamic> account;

  const _AccountDetailsPage({required this.vault, required this.account});

  @override
  State<_AccountDetailsPage> createState() => _AccountDetailsPageState();
}

class _AccountDetailsPageState extends State<_AccountDetailsPage> {
  bool _showPassword = false;

  _AccountPasswordsScreenState get _vault => widget.vault;

  String get _id => widget.account['Id']?.toString() ?? '';

  /// The entry with the vault screen's current data for it on top, so saved
  /// changes show after a reload.
  Map<String, dynamic> get _entry => {...widget.account, ...?_vault._accountsById[_id]};

  @override
  void initState() {
    super.initState();
    final hasPassword = widget.account['HasPassword'] ?? _vault._accountsById[_id]?['HasPassword'] ?? false;
    if (hasPassword == true && _id.isNotEmpty && !_vault._passwordCache.containsKey(_id)) {
      _vault._fetchPasswordIfNeeded(_entry);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: _vault._vaultChanged,
      builder: (context, _, _) => _buildPage(context),
    );
  }

  Widget _buildPage(BuildContext context) {
    final entry = _entry;
    final name = (entry['Name'] ?? entry['AccountName'] ?? 'Entry').toString();
    final canChange = !_vault._isOfflineMode && _vault._canEditAccount(entry);
    final canMove = canChange && _vault._moveTargets(entry).isNotEmpty;
    final (created, expiration) = _vault._entryDates(entry);
    final isExpired = expiration != null && DateTime.now().isAfter(expiration);

    return Scaffold(
      appBar: AppBar(
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (canChange) ...[
            IconButton(
              tooltip: 'Edit entry',
              icon: const Icon(Icons.edit),
              onPressed: () => _vault._editAccount(entry),
            ),
            IconButton(
              tooltip: 'Share entry',
              icon: const Icon(Icons.share_outlined),
              onPressed: () => _vault._shareAccount(entry),
            ),
            if (canMove)
              IconButton(
                tooltip: 'Move to folder',
                icon: const Icon(Icons.drive_file_move_outlined),
                onPressed: () => _vault._moveAccount(entry),
              ),
            IconButton(
              tooltip: 'Delete entry',
              icon: Icon(Icons.delete_outline, color: Colors.red.shade700),
              onPressed: () => _vault._deleteAccount(
                entry,
                onDeleted: () {
                  if (mounted) Navigator.of(context).pop();
                },
              ),
            ),
          ],
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _field('Name', entry['Name']),
          const SizedBox(height: 12),
          _field('Account Name', entry['AccountName']),
          const SizedBox(height: 12),
          _field('URL', entry['Url'] ?? entry['URL']),
          const SizedBox(height: 12),
          _field('Notes', entry['Notes']),
          const SizedBox(height: 12),
          _field('Created', created != null ? formatDateTime(created) : null, emptyText: '(Not available)'),
          const SizedBox(height: 12),
          _field(
            'Expiration',
            expiration != null ? formatDateTime(expiration) : null,
            emptyText: '(No expiration)',
            error: isExpired ? 'This entry has expired.' : null,
          ),
          const SizedBox(height: 12),
          ..._passwordSection(entry),
        ],
      ),
    );
  }

  /// A read-only field in the style of the edit screen, with a copy button
  /// when it has a value.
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
                onPressed: () => _vault._copyToClipboard(text),
              ),
      ),
      child: text.isEmpty
          ? Text(emptyText, style: TextStyle(color: Colors.grey.shade600))
          : SelectableText(text),
    );
  }

  /// The password, hidden until shown, then colour-coded with a legend; or
  /// why it cannot be shown.
  List<Widget> _passwordSection(Map<String, dynamic> entry) {
    final hasPassword = entry['HasPassword'] ?? false;
    if (hasPassword != true) return const [];

    final data = _vault._passwordCache[_id] ?? const <String, dynamic>{};
    final password = (data['Password'] ?? data['password'] ?? '').toString();
    final expired = data['status'] == 'account_expired';
    final offline = data['status'] == 'offline';
    final error = data['error'];
    final loading = data['status'] == 'loading' ||
        (password.isEmpty && error == null && !offline && !expired);

    if (password.isNotEmpty) {
      return [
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
                  onPressed: () => _vault._copyToClipboard(password),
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
      ];
    }

    final Widget message;
    if (loading) {
      message = Row(
        children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 8),
          Text('Loading password...', style: TextStyle(color: Colors.grey.shade600)),
        ],
      );
    } else if (offline) {
      message = Text(
        'Password not cached. Go online to view password.',
        style: TextStyle(color: Colors.orange.shade800),
      );
    } else if (error != null) {
      message = Text('Error loading password: $error', style: TextStyle(color: Colors.red.shade700));
    } else {
      message = Text('No password available.', style: TextStyle(color: Colors.grey.shade600));
    }
    return [
      InputDecorator(
        decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder()),
        child: message,
      ),
    ];
  }
}
