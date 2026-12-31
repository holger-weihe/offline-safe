import 'package:material_ui/material_ui.dart';

import '../services/data_encryption_service.dart';
import '../services/database_service.dart';
import '../services/security_key_service.dart';
import '../services/user_auth_service.dart';
import '../utils/app_log.dart';
import '../utils/secure_clipboard.dart';
import '../widgets/security_key_prompt.dart';

/// Security keys, the recovery code and the "Password login" switch of the
/// logged-in local user.
class SecurityKeysScreen extends StatefulWidget {
  final String username;

  const SecurityKeysScreen({super.key, required this.username});

  @override
  State<SecurityKeysScreen> createState() => _SecurityKeysScreenState();
}

class _SecurityKeysScreenState extends State<SecurityKeysScreen> {
  final _encryption = DataEncryptionService();
  late final UserAuthService _userAuth =
      UserAuthService(databaseService: DatabaseService(), encryptionService: _encryption);

  List<SecurityKeyEntry> _keys = [];
  bool _hasRecoveryCode = false;
  bool _passwordOff = false;
  bool _loading = true;
  bool _busy = false;

  String get _user => widget.username;

  bool get _canTurnPasswordOff =>
      DataEncryptionService.canDisablePasswordLogin(_keys.length, _hasRecoveryCode);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final keys = await _encryption.securityKeys(_user);
    final hasCode = await _encryption.hasRecoveryCode(_user);
    final off = await _encryption.isPasswordLoginDisabled(_user);
    if (!mounted) return;
    setState(() {
      _keys = keys;
      _hasRecoveryCode = hasCode;
      _passwordOff = off;
      _loading = false;
    });
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _guard(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } on SecurityKeyException catch (e) {
      appLog('[SECURITY_KEYS] $e');
      _snack(e.userMessage);
    } on LoginMethodRequiredException {
      _snack('Password login is off: keep two security keys, or one and the recovery code.');
    } on EncryptionLockedException {
      _snack('Log in again, then try once more.');
    } catch (e) {
      appLog('[SECURITY_KEYS] Failed: $e');
      _snack('That did not work. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _load();
    }
  }

  // ---------------------------------------------------------------------------
  // Security keys
  // ---------------------------------------------------------------------------

  Future<void> _addKey() => _guard(() async {
        final input = await showDialog<({String name, String pin, bool passkey})>(
          context: context,
          builder: (_) => _AddKeyDialog(defaultName: 'Security key ${_keys.length + 1}'),
        );
        if (input == null || !mounted) return;

        final salt = await _encryption.securityKeySalt(_user);
        final handle = input.passkey ? await _encryption.passkeyUserHandle(_user) : null;
        if (!mounted) return;
        final registration = await runWithSecurityKey(
          context,
          title: 'Add security key',
          action: (onStatus) => SecurityKeyService.register(
            salt: salt,
            pin: input.pin,
            excludeCredentialIds: _keys.map((k) => k.credentialId).toList(),
            passkey: handle == null ? null : (userHandle: handle, userName: _user),
            onStatus: onStatus,
          ),
        );
        if (registration == null) return;

        await _encryption.addSecurityKey(
          _user,
          name: input.name,
          credentialId: registration.credentialId,
          secret: registration.secret,
          passkey: input.passkey,
        );
        _snack(switch ((input.passkey, registration.canDeletePasskey)) {
          (false, _) => 'Security key "${input.name}" added.',
          (true, true) => 'Security key "${input.name}" added as a passkey.',
          (true, false) => 'Security key "${input.name}" added as a passkey. '
              'This key cannot delete single passkeys later.',
        });
      });

  Future<void> _removeKey(SecurityKeyEntry key) async {
    if (!key.passkey) {
      final ok = await _confirm(
        title: 'Remove security key?',
        message: '"${key.name}" will no longer unlock the app. '
            'The credential stays on the key itself and does no harm there.',
        action: 'Remove',
      );
      if (!ok) return;
      await _guard(() async {
        await _encryption.removeSecurityKey(_user, key.id);
        _snack('Security key "${key.name}" removed.');
      });
      return;
    }

    final choice = await showDialog<_RemovePasskey>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove security key?'),
        content: Text(
          '"${key.name}" will no longer unlock the app. Its passkey takes up a slot on the key; '
          'delete it there too if you have the key at hand.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, _RemovePasskey.appOnly),
            child: const Text('Remove only here'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, _RemovePasskey.fromKeyToo),
            child: const Text('Also delete from key'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;

    String? pin;
    if (choice == _RemovePasskey.fromKeyToo) {
      pin = await askSecurityKeyPin(context);
      if (pin == null || !mounted) return;
    }
    await _guard(() async {
      // Removed here first: refused if password login is off and too few
      // ways in would remain, and then the key is left alone too.
      await _encryption.removeSecurityKey(_user, key.id);
      if (pin == null) {
        _snack('Security key "${key.name}" removed. Its passkey is still on the key.');
        return;
      }
      if (!mounted) return;
      try {
        final deleted = await runWithSecurityKey(
          context,
          title: 'Delete passkey from key',
          action: (onStatus) => SecurityKeyService.deletePasskey(
            credentialId: key.credentialId,
            pin: pin!,
            onStatus: onStatus,
          ),
        );
        if (deleted == null) {
          _snack('Security key "${key.name}" removed. Its passkey is still on the key.');
        } else if (deleted) {
          _snack('Security key "${key.name}" removed and its passkey deleted from the key.');
        } else {
          _snack('Security key "${key.name}" removed. That key did not hold its passkey.');
        }
      } on SecurityKeyException catch (e) {
        appLog('[SECURITY_KEYS] Delete passkey: $e');
        _snack('Security key "${key.name}" removed, but its passkey is still on the key: '
            '${e.userMessage}');
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Recovery code
  // ---------------------------------------------------------------------------

  Future<void> _createRecoveryCode() async {
    if (_hasRecoveryCode) {
      final ok = await _confirm(
        title: 'Create a new recovery code?',
        message: 'The current recovery code will stop working.',
        action: 'Create',
      );
      if (!ok) return;
    }
    await _guard(() async {
      final code = await _encryption.createRecoveryCode(_user);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _RecoveryCodeDialog(code: code),
      );
    });
  }

  Future<void> _deleteRecoveryCode() async {
    final ok = await _confirm(
      title: 'Delete the recovery code?',
      message: 'The recovery code will no longer unlock the app.',
      action: 'Delete',
    );
    if (!ok) return;
    await _guard(() async {
      await _encryption.deleteRecoveryCode(_user);
      _snack('Recovery code deleted.');
    });
  }

  // ---------------------------------------------------------------------------
  // Password login
  // ---------------------------------------------------------------------------

  Future<void> _setPasswordLogin(bool on) async {
    if (on) {
      // Someone with the unlocked phone must not be able to set a password
      // of their own: confirm with a key or the recovery code first.
      final confirmed = await confirmWithSecondFactor(
        context,
        username: _user,
        userAuth: _userAuth,
        title: 'Turn password login on',
      );
      if (!confirmed || !mounted) return;
      final password = await showDialog<String>(
        context: context,
        builder: (_) => _NewPasswordDialog(validate: _userAuth.validatePassword),
      );
      if (password == null) return;
      await _guard(() async {
        final result = await _userAuth.enablePasswordLogin(_user, password);
        _snack(result.success ? 'Password login is on.' : result.message);
      });
      return;
    }

    final ok = await _confirm(
      title: 'Turn password login off?',
      message: 'Your app password will stop working. You then log in with a '
          'security key or the recovery code (or your fingerprint, if it is on).\n\n'
          'Keep the recovery code and your keys safe: without them the data '
          'in this app cannot be opened again.',
      action: 'Turn off',
    );
    if (!ok) return;
    await _guard(() async {
      final result = await _userAuth.disablePasswordLogin(_user);
      _snack(result.success ? 'Password login is off.' : result.message);
    });
  }

  Future<bool> _confirm({required String title, required String message, required String action}) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
        ],
      ),
    );
    return result ?? false;
  }

  String _date(DateTime d) {
    final local = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Security Keys')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : AbsorbPointer(
              absorbing: _busy,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    'Log in with a FIDO2 security key (for example a YubiKey) instead of '
                    'your password. The key needs a PIN and support for the hmac-secret '
                    'extension; hold it to the back of the phone or plug it in. Saved as a passkey, a key '
                    'also logs you in without typing your username.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 16),
                  Text('Security keys', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Card(
                    child: Column(
                      children: [
                        if (_keys.isEmpty)
                          const ListTile(
                            leading: Icon(Icons.key_off),
                            title: Text('No security keys yet'),
                          ),
                        for (final key in _keys)
                          ListTile(
                            leading: Icon(key.passkey ? Icons.badge_outlined : Icons.key),
                            title: Text(key.name),
                            subtitle: Text('${key.passkey ? 'Passkey · ' : ''}Added ${_date(key.added)}'),
                            trailing: IconButton(
                              icon: Icon(Icons.delete_outline, color: theme.colorScheme.error),
                              tooltip: 'Remove ${key.name}',
                              onPressed: () => _removeKey(key),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FilledButton.icon(
                              onPressed: _addKey,
                              icon: const Icon(Icons.add),
                              label: const Text('Add security key'),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text('Recovery code', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _hasRecoveryCode
                                ? 'A recovery code is set. Use it if your security keys are lost.'
                                : 'A code to get in if your security keys are lost.',
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonal(
                                onPressed: _createRecoveryCode,
                                child: Text(_hasRecoveryCode ? 'Create new code' : 'Create recovery code'),
                              ),
                              if (_hasRecoveryCode)
                                TextButton(
                                  onPressed: _deleteRecoveryCode,
                                  style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
                                  child: const Text('Delete code'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Card(
                    child: SwitchListTile(
                      secondary: const Icon(Icons.password),
                      title: const Text('Password login'),
                      subtitle: Text(
                        _passwordOff
                            ? 'Off: log in with a security key or the recovery code.'
                            : _canTurnPasswordOff
                                ? 'On. You can turn it off to log in only with your keys.'
                                : 'To turn it off, add two security keys, or one key and a recovery code.',
                      ),
                      value: !_passwordOff,
                      onChanged: (_passwordOff || _canTurnPasswordOff)
                          ? (on) => _setPasswordLogin(on)
                          : null,
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

enum _RemovePasskey { appOnly, fromKeyToo }

class _AddKeyDialog extends StatefulWidget {
  final String defaultName;
  const _AddKeyDialog({required this.defaultName});

  @override
  State<_AddKeyDialog> createState() => _AddKeyDialogState();
}

class _AddKeyDialogState extends State<_AddKeyDialog> {
  late final _name = TextEditingController(text: widget.defaultName);
  final _pin = TextEditingController();
  bool _passkey = true;

  @override
  void dispose() {
    _name.dispose();
    _pin.dispose();
    super.dispose();
  }

  bool get _valid => _name.text.trim().isNotEmpty && _pin.text.length >= 4;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add security key'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            maxLength: 40,
            decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder()),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _pin,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.visiblePassword,
            decoration: const InputDecoration(
              labelText: 'Security key PIN',
              helperText: 'The PIN of the key itself, not your app password.',
              helperMaxLines: 2,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 4),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _passkey,
            onChanged: (v) => setState(() => _passkey = v),
            title: const Text('Save as passkey'),
            subtitle: const Text(
              'Log in without typing your username. Uses one of the key\'s passkey slots.',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _valid
              ? () => Navigator.pop(context, (name: _name.text.trim(), pin: _pin.text, passkey: _passkey))
              : null,
          child: const Text('Continue'),
        ),
      ],
    );
  }
}

class _RecoveryCodeDialog extends StatefulWidget {
  final String code;
  const _RecoveryCodeDialog({required this.code});

  @override
  State<_RecoveryCodeDialog> createState() => _RecoveryCodeDialogState();
}

class _RecoveryCodeDialogState extends State<_RecoveryCodeDialog> {
  bool _stored = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Your recovery code'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Write it down and keep it somewhere safe. It is shown only now.'),
            const SizedBox(height: 16),
            Center(
              child: SelectableText(
                widget.code,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontFamily: 'monospace',
                  letterSpacing: 1.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            Center(
              child: TextButton.icon(
                onPressed: () async {
                  await SecureClipboard.copyPassword(widget.code);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Copied. The clipboard is cleared again shortly.')),
                    );
                  }
                },
                icon: const Icon(Icons.copy),
                label: const Text('Copy'),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _stored,
              onChanged: (v) => setState(() => _stored = v ?? false),
              title: const Text('I have stored the code in a safe place'),
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: _stored ? () => Navigator.pop(context) : null,
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }
}

class _NewPasswordDialog extends StatefulWidget {
  final ValidationResult Function(String) validate;
  const _NewPasswordDialog({required this.validate});

  @override
  State<_NewPasswordDialog> createState() => _NewPasswordDialogState();
}

class _NewPasswordDialogState extends State<_NewPasswordDialog> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final validation = widget.validate(_password.text);
    final mismatch = _confirm.text.isNotEmpty && _confirm.text != _password.text;
    final ok = validation.isValid && _confirm.text == _password.text;
    return AlertDialog(
      title: const Text('Turn password login on'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _password,
            autofocus: true,
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'New app password',
              border: const OutlineInputBorder(),
              errorText: _password.text.isEmpty || validation.isValid ? null : validation.message,
              errorMaxLines: 3,
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _confirm,
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'Repeat the password',
              border: const OutlineInputBorder(),
              errorText: mismatch ? 'The passwords do not match.' : null,
            ),
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: ok ? () => Navigator.pop(context, _password.text) : null,
          child: const Text('Turn on'),
        ),
      ],
    );
  }
}
