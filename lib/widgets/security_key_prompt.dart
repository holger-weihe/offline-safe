import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_lock.dart';
import '../services/data_encryption_service.dart';
import '../services/security_key_service.dart';
import '../services/user_auth_service.dart';
import '../utils/recovery_code_formatter.dart';

/// Shows "hold your security key" while [action] waits for a key, with the
/// key handler's status and a Cancel button.
///
/// Returns the action's result, or null if the user cancelled. Other
/// failures are rethrown as [SecurityKeyException].
Future<T?> runWithSecurityKey<T>(
  BuildContext context, {
  required String title,
  required Future<T> Function(SecurityKeyStatusCallback onStatus) action,
}) async {
  const waiting = 'Hold your security key to the back of the phone, or plug it in.';
  final status = ValueNotifier<String>(waiting);
  final navigator = Navigator.of(context, rootNavigator: true);

  final dialog = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.key, size: 40),
            const SizedBox(height: 16),
            ValueListenableBuilder<String>(
              valueListenable: status,
              builder: (context, text, _) => Semantics(liveRegion: true, child: Text(text)),
            ),
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
          ],
        ),
        actions: [
          TextButton(
            onPressed: SecurityKeyService.cancel,
            child: const Text('Cancel'),
          ),
        ],
      ),
    ),
  );

  try {
    final result = await AppLock.busy(() => action((s) {
          status.value = switch (s) {
            SecurityKeyStatus.keyFound => 'Key found. Hold it still...',
            SecurityKeyStatus.keyLost => 'The key moved away. Hold it to the phone again.',
          };
        }));
    HapticFeedback.mediumImpact();
    return result;
  } on SecurityKeyException catch (e) {
    if (e.isCancelled) return null;
    rethrow;
  } finally {
    navigator.pop();
    await dialog;
    status.dispose();
  }
}

/// Asks for the security key's PIN. Returns null if cancelled.
Future<String?> askSecurityKeyPin(BuildContext context, {String? message}) {
  return showDialog<String>(
    context: context,
    builder: (context) => _PinDialog(message: message),
  );
}

class _PinDialog extends StatefulWidget {
  final String? message;
  const _PinDialog({this.message});

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_controller.text.length >= 4) Navigator.pop(context, _controller.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Security key PIN'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.message != null) ...[
            Text(widget.message!),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.visiblePassword,
            decoration: const InputDecoration(
              labelText: 'PIN',
              helperText: 'The PIN of the key itself, not your app password.',
              helperMaxLines: 2,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _controller.text.length >= 4 ? _submit : null,
          child: const Text('Continue'),
        ),
      ],
    );
  }
}

/// Asks for the recovery code. Returns null if cancelled.
Future<String?> askRecoveryCode(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (context) => const _RecoveryCodeInputDialog(),
  );
}

class _RecoveryCodeInputDialog extends StatefulWidget {
  const _RecoveryCodeInputDialog();

  @override
  State<_RecoveryCodeInputDialog> createState() => _RecoveryCodeInputDialogState();
}

class _RecoveryCodeInputDialogState extends State<_RecoveryCodeInputDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _valid => DataEncryptionService.normalizeRecoveryCode(_controller.text).length == 25;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Recovery code'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.characters,
        inputFormatters: [RecoveryCodeFormatter()],
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.visiblePassword,
        decoration: const InputDecoration(
          labelText: 'Recovery code',
          hintText: 'XXXXX-XXXXX-XXXXX-XXXXX-XXXXX',
          border: OutlineInputBorder(),
        ),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) {
          if (_valid) Navigator.pop(context, _controller.text);
        },
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _valid ? () => Navigator.pop(context, _controller.text) : null,
          child: const Text('Continue'),
        ),
      ],
    );
  }
}

/// Confirms [username] with one of their security keys or the recovery
/// code, for actions that would otherwise ask for the password. Returns
/// true when confirmed; failures are shown in a snack bar.
Future<bool> confirmWithSecondFactor(
  BuildContext context, {
  required String username,
  required UserAuthService userAuth,
  required String title,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  void show(String text) => messenger?.showSnackBar(SnackBar(content: Text(text)));

  final challenge = SecurityKeyService.isSupported ? await userAuth.securityKeyChallenge(username) : null;
  final hasCode = await DataEncryptionService().hasRecoveryCode(username);
  if (!context.mounted) return false;
  if (challenge == null && !hasCode) {
    show('This user has no security key or recovery code to confirm with.');
    return false;
  }

  final choice = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: const Text('Confirm with one of your security keys or your recovery code.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (hasCode)
          TextButton(onPressed: () => Navigator.pop(context, 'code'), child: const Text('Recovery code')),
        if (challenge != null)
          FilledButton(onPressed: () => Navigator.pop(context, 'key'), child: const Text('Security key')),
      ],
    ),
  );
  if (choice == null || !context.mounted) return false;

  try {
    bool ok;
    if (choice == 'key') {
      final pin = await askSecurityKeyPin(context);
      if (pin == null || !context.mounted) return false;
      final r = await runWithSecurityKey(
        context,
        title: title,
        action: (onStatus) => SecurityKeyService.getSecret(
          credentialIds: challenge!.credentialIds,
          salt: challenge.salt,
          pin: pin,
          onStatus: onStatus,
        ),
      );
      if (r == null) return false;
      ok = await userAuth.verifySecondFactor(username, credentialId: r.credentialId, secret: r.secret);
    } else {
      final code = await askRecoveryCode(context);
      if (code == null) return false;
      ok = await userAuth.verifySecondFactor(username, recoveryCode: code);
    }
    if (!ok) show(choice == 'key' ? 'This security key is not registered for this user.' : 'Wrong recovery code.');
    return ok;
  } on SecurityKeyException catch (e) {
    show(e.userMessage);
    return false;
  }
}
