part of '../account_passwords_screen.dart';

/// The details page of one vault entry, opened by tapping the entry in the
/// tree view or the account list. It uses the same details view as local
/// vault entries (widgets/entry_details_view.dart): the fields read-only,
/// each with a copy button, and the password hidden until shown, then
/// colour-coded.
///
/// Online, it offers the entry's actions: Edit, Share, Move (an Enterprise
/// entry with somewhere to move to) and Delete. They are the vault screen's
/// own actions; the page rebuilds from the vault screen's data whenever
/// that changes, so it shows the saved values after an edit and the
/// password once it has been fetched.
///
/// On a wide screen it is shown in the vault screen's right pane
/// ([embedded]) instead of as a page of its own. When the entry is deleted,
/// a page closes and a pane calls [onDeleted].
class _AccountDetailsPage extends StatefulWidget {
  final _AccountPasswordsScreenState vault;

  /// The entry as the tree view or the account list had it.
  final Map<String, dynamic> account;

  final bool embedded;
  final VoidCallback? onDeleted;

  const _AccountDetailsPage({
    super.key,
    required this.vault,
    required this.account,
    this.embedded = false,
    this.onDeleted,
  });

  @override
  State<_AccountDetailsPage> createState() => _AccountDetailsPageState();
}

class _AccountDetailsPageState extends State<_AccountDetailsPage> {
  _AccountPasswordsScreenState get _vault => widget.vault;

  String get _id => widget.account['Id']?.toString() ?? '';

  /// The entry with the vault screen's current data for it on top, so saved
  /// changes show after a reload.
  Map<String, dynamic> get _entry => {...widget.account, ...?_vault._accountsById[_id]};

  @override
  void initState() {
    super.initState();
    _fetchPassword();
  }

  @override
  void didUpdateWidget(_AccountDetailsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account['Id'] != widget.account['Id']) _fetchPassword();
  }

  void _fetchPassword() {
    final hasPassword = widget.account['HasPassword'] ?? _vault._accountsById[_id]?['HasPassword'] ?? false;
    if (hasPassword == true && _id.isNotEmpty && !_vault._passwordCache.containsKey(_id)) {
      // Not during build: the fetch marks the password as loading.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _vault._fetchPasswordIfNeeded(_entry);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) return _buildPage(context);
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

    return EntryDetailsFrame(
      embedded: widget.embedded,
      title: name,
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
            icon: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
            onPressed: () => _vault._deleteAccount(
              entry,
              onDeleted: () {
                if (!mounted) return;
                if (widget.embedded) {
                  widget.onDeleted?.call();
                } else {
                  Navigator.of(context).pop();
                }
              },
            ),
          ),
        ],
      ],
      body: EntryDetailsView(
        key: ValueKey('safeguard-entry-$_id'),
        fields: [
          EntryField('Name', entry['Name']),
          EntryField('Account Name', entry['AccountName']),
          EntryField('URL', entry['Url'] ?? entry['URL']),
          EntryField('Notes', entry['Notes']),
          EntryField('Created', created != null ? formatDateTime(created) : null, emptyText: '(Not available)'),
          EntryField(
            'Expiration',
            expiration != null ? formatDateTime(expiration) : null,
            emptyText: '(No expiration)',
            error: isExpired ? 'This entry has expired.' : null,
          ),
        ],
        password: _passwordState(entry),
      ),
    );
  }

  /// What the password section shows: the password, or why it cannot be
  /// shown. Null when the entry has no password.
  EntryPassword? _passwordState(Map<String, dynamic> entry) {
    if ((entry['HasPassword'] ?? false) != true) return null;

    final data = _vault._passwordCache[_id] ?? const <String, dynamic>{};
    final password = (data['Password'] ?? data['password'] ?? '').toString();
    final expired = data['status'] == 'account_expired';
    final offline = data['status'] == 'offline';
    final error = data['error'];

    if (password.isNotEmpty) return EntryPassword.value(password);
    if (offline) {
      return const EntryPassword.message(
        'Password not cached. Go online to view password.',
        kind: StatusKind.warning,
      );
    }
    if (error != null) {
      return EntryPassword.message('Error loading password: $error', kind: StatusKind.error);
    }
    if (data['status'] == 'loading' || !expired) return const EntryPassword.loading();
    return const EntryPassword.message('No password available.');
  }
}
