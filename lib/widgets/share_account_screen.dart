import 'package:material_ui/material_ui.dart';

import '../services/login_errors.dart';
import '../services/safeguard_service.dart';

/// Shows who a vault entry is shared with, and lets the owner add or remove
/// shares. Every change goes straight to Safeguard, then the list is read
/// again so it always shows what Safeguard holds.
class ShareAccountScreen extends StatefulWidget {
  const ShareAccountScreen({
    super.key,
    required this.accountName,
    required this.loadShares,
    required this.loadCandidates,
    required this.onAdd,
    required this.onRemove,
    this.singleShare = false,
  });

  final String accountName;
  final Future<List<VaultShare>> Function() loadShares;
  final Future<List<VaultShare>> Function() loadCandidates;
  /// Shares the entry with [target]. [expires] is the end of the share, or
  /// null to let Safeguard apply its default period.
  final Future<void> Function(VaultShare target, DateTime? expires) onAdd;
  final Future<void> Function(VaultShare share) onRemove;

  /// True for Personal entries: Safeguard keeps one share per entry, and
  /// sharing with someone else replaces the current share.
  final bool singleShare;

  @override
  State<ShareAccountScreen> createState() => _ShareAccountScreenState();
}

class _ShareAccountScreenState extends State<ShareAccountScreen> {
  List<VaultShare> _shares = const [];
  List<VaultShare> _candidates = const [];
  bool _loading = true;
  bool _busy = false;
  bool _changed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([widget.loadShares(), widget.loadCandidates()]);
      if (!mounted) return;
      setState(() {
        _shares = results[0];
        _candidates = results[1];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = loginErrorMessage(e);
        _loading = false;
      });
    }
  }

  /// Users and groups that can be added: offered by Safeguard and not yet
  /// shared with. A user and a group can have the same ID, so the kind counts.
  List<VaultShare> get _available {
    final shared = {for (final s in _shares) '${s.kind}:${s.id}'};
    return [
      for (final c in _candidates)
        if (!shared.contains('${c.kind}:${c.id}')) c,
    ];
  }

  Future<void> _run(Future<void> Function() action, String done) async {
    setState(() => _busy = true);
    try {
      await action();
      _changed = true;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(loginErrorMessage(e))),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(VaultShare share) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Stop sharing'),
        content: Text('Stop sharing "${widget.accountName}" with ${share.label}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Stop sharing'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() => widget.onRemove(share), 'No longer shared with ${share.label}.');
  }

  Future<void> _add() async {
    final user = await showDialog<VaultShare>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Share with'),
        children: [
          for (final candidate in _available)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(candidate),
              child: Row(
                children: [
                  Icon(candidate.isGroup ? Icons.group_outlined : Icons.person_outline),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(candidate.isGroup ? '${candidate.label} (group)' : candidate.label),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (user == null || !mounted) return;
    if (widget.singleShare && _shares.isNotEmpty) {
      final current = _shares.map((s) => s.label).join(', ');
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Replace share'),
          content: Text(
            'A Personal entry can be shared with one user only. Sharing '
            '"${widget.accountName}" with ${user.label} stops sharing it with $current.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Replace'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    if (!mounted) return;
    final until = await _askShareEnd(user);
    if (until == null || !mounted) return;
    final expires = until.date;
    await _run(
      () => widget.onAdd(user, expires),
      expires == null ? 'Shared with ${user.label}.' : 'Shared with ${user.label} ${_formatExpiry(expires)}.',
    );
  }

  /// Asks when the new share should end. Returns null if the user cancels;
  /// otherwise a [_ShareEnd] whose date is null for Safeguard's default.
  Future<_ShareEnd?> _askShareEnd(VaultShare target) {
    DateTime? expires;
    return showDialog<_ShareEnd>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text('Share with ${target.label}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Share ends'),
              const SizedBox(height: 4),
              Text(
                expires == null ? 'Safeguard default' : _formatDate(expires!),
                style: Theme.of(dialogContext).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  TextButton.icon(
                    icon: const Icon(Icons.event),
                    label: const Text('Set date'),
                    onPressed: () async {
                      final picked = await _pickShareEnd(dialogContext, expires);
                      if (picked != null) setDialogState(() => expires = picked);
                    },
                  ),
                  if (expires != null)
                    TextButton(
                      onPressed: () => setDialogState(() => expires = null),
                      child: const Text('Use default'),
                    ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(_ShareEnd(expires)),
              child: const Text('Share'),
            ),
          ],
        ),
      ),
    );
  }

  /// Date and time picker for the end of a share. Only future times count.
  Future<DateTime?> _pickShareEnd(BuildContext dialogContext, DateTime? current) async {
    final now = DateTime.now();
    final initial = current ?? now.add(const Duration(days: 7));
    final date = await showDatePicker(
      context: dialogContext,
      initialDate: initial,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 10),
    );
    if (date == null || !dialogContext.mounted) return null;
    final time = await showTimePicker(
      context: dialogContext,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (!dialogContext.mounted) return null;
    final t = time ?? TimeOfDay.fromDateTime(initial);
    final picked = DateTime(date.year, date.month, date.day, t.hour, t.minute);
    if (!picked.isAfter(DateTime.now())) {
      ScaffoldMessenger.of(dialogContext).showSnackBar(
        const SnackBar(content: Text('The share must end in the future.')),
      );
      return null;
    }
    return picked;
  }

  String _formatDate(DateTime date) {
    final d = date.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  String _formatExpiry(DateTime date) => 'until ${_formatDate(date)}';

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Close',
            onPressed: () => Navigator.of(context).pop(_changed),
          ),
          title: const Text('Share entry'),
        ),
        floatingActionButton: !_loading && _error == null && _available.isNotEmpty
            ? FloatingActionButton.extended(
                onPressed: _busy ? null : _add,
                icon: const Icon(Icons.person_add_alt_1),
                label: const Text('Share with...'),
              )
            : null,
        body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: _load, child: const Text('Try again')),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 88),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(
            widget.accountName,
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            _shares.isEmpty ? 'Not shared with anyone.' : 'Shared with:',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
        for (final share in _shares)
          ListTile(
            leading: Icon(share.isGroup ? Icons.group_outlined : Icons.person_outline),
            title: Text(share.label),
            subtitle: share.expires == null ? null : Text(_formatExpiry(share.expires!)),
            trailing: IconButton(
              tooltip: 'Stop sharing',
              icon: Icon(Icons.person_remove_outlined, color: Theme.of(context).colorScheme.error),
              onPressed: _busy ? null : () => _remove(share),
            ),
          ),
        if (_busy) const LinearProgressIndicator(),
        if (_available.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              _candidates.isEmpty
                  ? 'Safeguard offers no one to share with.'
                  : 'Shared with everyone Safeguard offers.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }
}

/// The end chosen for a new share; [date] is null for Safeguard's default.
class _ShareEnd {
  const _ShareEnd(this.date);
  final DateTime? date;
}
