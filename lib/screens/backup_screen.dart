import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/local_vault.dart';
import '../services/backup_service.dart';
import '../services/app_lock.dart';
import '../utils/app_log.dart';
import '../utils/status_colors.dart';
import '../widgets/edit_account_screen.dart' show PasswordStrengthBar;

/// Creates an encrypted backup of the logged-in user's data, or replaces
/// that data with a backup.
class BackupScreen extends StatefulWidget {
  final String username;
  final BackupService backupService;

  /// Called before a restore changes anything, to end the Safeguard session
  /// and close the vault screens.
  final Future<void> Function() onBeforeRestore;

  /// Called after a restore, to reload the Vaults list and avatar.
  final VoidCallback onRestored;

  const BackupScreen({
    super.key,
    required this.username,
    required this.backupService,
    required this.onBeforeRestore,
    required this.onRestored,
  });

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  final _backupPassword = TextEditingController();
  final _backupConfirm = TextEditingController();
  final _restorePassword = TextEditingController();
  bool _showBackupPassword = false;
  bool _showRestorePassword = false;
  bool _busy = false;
  String? _busyText;
  /// How much of the running backup, check or restore is done, 0 to 1; null
  /// when there is nothing to measure, such as while the save dialog is open.
  double? _progress;
  String? _backupError;
  String? _restoreError;
  String? _restoreFileName;
  Uint8List? _restoreBytes;

  @override
  void dispose() {
    _backupPassword.dispose();
    _backupConfirm.dispose();
    _restorePassword.dispose();
    super.dispose();
  }

  void _snack(String text, {bool error = false}) {
    if (!mounted) return;
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? scheme.error : null,
    ));
  }

  /// Shows [fraction] in the progress bar; never goes back.
  void _setProgress(double fraction) {
    if (!mounted) return;
    final current = _progress;
    if (current != null && fraction <= current) return;
    setState(() => _progress = fraction);
  }

  /// The backup password is long and strong enough and repeated correctly.
  bool get _canCreateBackup =>
      !_busy &&
      validateBackupPassword(_backupPassword.text) == null &&
      _backupPassword.text == _backupConfirm.text;

  /// The repeated password can no longer match by typing on.
  bool get _confirmMismatch =>
      _backupConfirm.text.isNotEmpty && !_backupPassword.text.startsWith(_backupConfirm.text);

  Future<void> _createBackup() async {
    final password = _backupPassword.text;
    final problem = validateBackupPassword(password);
    if (problem != null) {
      setState(() => _backupError = problem);
      return;
    }
    if (password != _backupConfirm.text) {
      setState(() => _backupError = 'The passwords do not match.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _backupError = null;
      _busy = true;
      _busyText = 'Encrypting the backup...';
      _progress = 0;
    });
    try {
      final bytes = await AppLock.busy(
        () => widget.backupService.createBackup(widget.username, password, onProgress: _setProgress),
      );
      final stamp = DateFormat('yyyy-MM-dd-HHmm').format(DateTime.now());
      final fileName = 'offline-safe-${widget.username}-$stamp.$backupFileExtension';
      if (mounted) {
        setState(() {
          _busyText = 'Choose where to save the backup...';
          _progress = null;
        });
      }
      final path = await AppLock.away(() => FilePicker.saveFile(
        dialogTitle: 'Save backup',
        fileName: fileName,
        bytes: bytes,
      ));
      if (path == null) {
        _snack('The backup was not saved.');
        return;
      }
      // On desktop the dialog only picks the path
      if (!kIsWeb && !Platform.isAndroid && !Platform.isIOS) {
        await File(path).writeAsBytes(bytes, flush: true);
      }
      _backupPassword.clear();
      _backupConfirm.clear();
      _snack('Backup saved. Keep its password safe: without it the backup cannot be restored.');
    } on BackupException catch (e) {
      setState(() => _backupError = e.message);
    } catch (e) {
      appLog('[BACKUP] Creating the backup failed: ${e.runtimeType}');
      _snack('The backup could not be created.', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _chooseFile() async {
    try {
      final result = await AppLock.away(() => FilePicker.pickFiles(withData: true));
      final file = result?.files.single;
      if (file == null || file.bytes == null) return;
      setState(() {
        _restoreBytes = file.bytes;
        _restoreFileName = file.name;
        _restoreError = null;
      });
    } catch (e) {
      appLog('[BACKUP] Choosing a backup file failed: ${e.runtimeType}');
      _snack('The file could not be opened.', error: true);
    }
  }

  Future<void> _restore() async {
    final bytes = _restoreBytes;
    if (bytes == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _restoreError = null;
      _busy = true;
      _busyText = 'Checking the backup...';
      _progress = 0;
    });
    BackupContents contents;
    try {
      contents = await AppLock.busy(
        () => widget.backupService.readBackup(bytes, _restorePassword.text, onProgress: _setProgress),
      );
    } on BackupException catch (e) {
      setState(() {
        _restoreError = e.message;
        _busy = false;
        _progress = null;
      });
      return;
    } catch (e) {
      appLog('[BACKUP] Reading the backup failed: ${e.runtimeType}');
      setState(() {
        _restoreError = 'The backup file is damaged.';
        _busy = false;
        _progress = null;
      });
      return;
    }
    setState(() {
      _busy = false;
      _progress = null;
    });
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Replace your data?'),
        content: Text(_describe(contents)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Replace'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _busyText = 'Restoring...';
      _progress = 0;
    });
    try {
      await AppLock.busy(() async {
        await widget.onBeforeRestore();
        await widget.backupService.restore(widget.username, contents, onProgress: _setProgress);
      });
      widget.onRestored();
      _restorePassword.clear();
      setState(() {
        _restoreBytes = null;
        _restoreFileName = null;
      });
      _snack('Backup restored.');
    } catch (e) {
      appLog('[BACKUP] Restoring failed: ${e.runtimeType}');
      widget.onRestored();
      _snack('The backup could not be restored completely.', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  String _describe(BackupContents c) {
    final created = DateFormat.yMMMd().add_Hm().format(c.createdAt.toLocal());
    final local = c.vaults.where((v) => v.kind == VaultKind.local).length;
    final safeguard = c.vaults.length - local;
    final from = c.sourceUser == widget.username ? '' : ' from user "${c.sourceUser}"';
    return 'This backup$from was made on $created. It holds $local local '
        '${local == 1 ? 'vault' : 'vaults'} with ${c.entryCount} '
        '${c.entryCount == 1 ? 'entry' : 'entries'} and $safeguard Safeguard '
        '${safeguard == 1 ? 'vault' : 'vaults'}.\n\n'
        'All your current vaults, entries, Safeguard Setups, client certificates '
        'and your avatar will be replaced. The offline copies of Safeguard vaults '
        'are not in the backup; go online to fetch them again.';
  }

  Widget _passwordField({
    required TextEditingController controller,
    required String label,
    required bool visible,
    required VoidCallback onToggle,
    ValueChanged<String>? onChanged,
    String? errorText,
  }) {
    return TextField(
      controller: controller,
      obscureText: !visible,
      enableSuggestions: false,
      autocorrect: false,
      enabled: !_busy,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        errorText: errorText,
        border: const OutlineInputBorder(),
        prefixIcon: const Icon(Icons.key),
        suffixIcon: IconButton(
          tooltip: visible ? 'Hide password' : 'Show password',
          icon: Icon(visible ? Icons.visibility_off : Icons.visibility),
          onPressed: onToggle,
        ),
      ),
    );
  }

  Widget _section({required IconData icon, required String title, required List<Widget> children}) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(icon, color: theme.colorScheme.primary),
              const SizedBox(width: 12),
              Text(title, style: theme.textTheme.titleLarge),
            ]),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Leaving the screen while a backup or restore runs would interrupt it:
    // Back is blocked and the back arrow greyed out until it has finished.
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _snack('Please wait until this has finished.');
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Backup and Restore'),
          leading: _busy
              ? const IconButton(icon: BackButtonIcon(), tooltip: 'Back', onPressed: null)
              : null,
        ),
        body: Stack(
          children: [
            ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _section(
                  icon: Icons.backup,
                  title: 'Create backup',
                  children: [
                    Text(
                      'Saves your vaults and entries, your Safeguard vaults with their Setup '
                      'and client certificates, and your avatar in one file, encrypted with '
                      'a password you choose (AES-256). The offline copies of Safeguard vaults '
                      'are not included.',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 16),
                    _passwordField(
                      controller: _backupPassword,
                      label: 'Backup password',
                      visible: _showBackupPassword,
                      onToggle: () => setState(() => _showBackupPassword = !_showBackupPassword),
                      onChanged: (_) => setState(() => _backupError = null),
                    ),
                    if (_backupPassword.text.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      PasswordStrengthBar(password: _backupPassword.text),
                    ],
                    const SizedBox(height: 12),
                    _passwordField(
                      controller: _backupConfirm,
                      label: 'Repeat the password',
                      visible: _showBackupPassword,
                      onToggle: () => setState(() => _showBackupPassword = !_showBackupPassword),
                      onChanged: (_) => setState(() => _backupError = null),
                      errorText: _confirmMismatch ? 'The passwords do not match.' : null,
                    ),
                    // Long enough but too easy to guess: say why Create backup stays off.
                    if (_backupPassword.text.length >= minBackupPasswordLength &&
                        validateBackupPassword(_backupPassword.text) != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        validateBackupPassword(_backupPassword.text)!,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      'At least $minBackupPasswordLength characters. There is no way to restore '
                      'a backup without its password.',
                      style: theme.textTheme.bodySmall,
                    ),
                    if (_backupError != null) ...[
                      const SizedBox(height: 12),
                      StatusBox.text(kind: StatusKind.error, icon: Icons.error_outline, text: _backupError!),
                    ],
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _canCreateBackup ? _createBackup : null,
                      icon: const Icon(Icons.save_alt),
                      label: const Text('Create backup'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                _section(
                  icon: Icons.settings_backup_restore,
                  title: 'Restore backup',
                  children: [
                    Text(
                      'Replaces all your vaults, entries, Safeguard Setups, client certificates '
                      'and your avatar with those in a backup file.',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _chooseFile,
                      icon: const Icon(Icons.folder_open),
                      label: Text(_restoreFileName ?? 'Choose backup file'),
                    ),
                    if (_restoreBytes != null) ...[
                      const SizedBox(height: 12),
                      _passwordField(
                        controller: _restorePassword,
                        label: 'Backup password',
                        visible: _showRestorePassword,
                        onToggle: () => setState(() => _showRestorePassword = !_showRestorePassword),
                        onChanged: (_) => setState(() => _restoreError = null),
                      ),
                    ],
                    if (_restoreError != null) ...[
                      const SizedBox(height: 12),
                      StatusBox.text(kind: StatusKind.error, icon: Icons.error_outline, text: _restoreError!),
                    ],
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _busy || _restoreBytes == null || _restorePassword.text.isEmpty
                          ? null
                          : _restore,
                      icon: const Icon(Icons.restore),
                      label: const Text('Restore'),
                    ),
                  ],
                ),
              ],
            ),
            if (_busy)
              Positioned.fill(
                child: ColoredBox(
                  color: theme.colorScheme.scrim.withValues(alpha: 0.4),
                  child: Center(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 16),
                          Text(_busyText ?? ''),
                          if (_progress != null) ...[
                            const SizedBox(height: 16),
                            SizedBox(
                              width: 220,
                              child: LinearProgressIndicator(value: _progress),
                            ),
                            const SizedBox(height: 8),
                            Text('${(_progress! * 100).floor()} %'),
                          ],
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
