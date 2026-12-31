import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_lock.dart';
import '../services/security_key_service.dart';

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
