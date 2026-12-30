import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Copies passwords to the clipboard and clears them again after
/// [clearAfter]. On Android the copy is marked sensitive, so Android 13 and
/// later do not show it in the clipboard preview.
class SecureClipboard {
  SecureClipboard._();

  static const clearAfter = Duration(seconds: 30);

  static const MethodChannel _channel =
      MethodChannel('com.example.sgpwmobile/clipboard');

  static Timer? _timer;

  // What was copied, for platforms where the clipboard can be read back.
  static String? _copied;

  static bool get _useNative =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Copies [password] and starts the timer that clears it.
  static Future<void> copyPassword(String password) async {
    _timer?.cancel();
    var copied = false;
    if (_useNative) {
      try {
        await _channel.invokeMethod('copySensitive', {'text': password});
        copied = true;
      } on PlatformException {
        // Fall back to a plain copy below.
      } on MissingPluginException {
        // Fall back to a plain copy below.
      }
    }
    if (!copied) {
      await Clipboard.setData(ClipboardData(text: password));
      _copied = password;
    }
    _timer = Timer(clearAfter, () => unawaited(clearNow()));
  }

  /// Clears a password copied with [copyPassword] if it is still on the
  /// clipboard, and stops the timer. Used by the timer and at logout.
  static Future<void> clearNow() async {
    _timer?.cancel();
    _timer = null;
    final copied = _copied;
    _copied = null;
    if (copied != null) {
      final current = await Clipboard.getData(Clipboard.kTextPlain);
      if (current?.text == copied) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
      return;
    }
    if (_useNative) {
      try {
        await _channel.invokeMethod('clearIfUnchanged');
      } on PlatformException {
        // Nothing more can be done.
      } on MissingPluginException {
        // Nothing more can be done.
      }
    }
  }

  /// Whether a copied password is waiting to be cleared (for tests).
  @visibleForTesting
  static bool get isPending => _timer?.isActive ?? false;
}

/// Copies [password] with [SecureClipboard] and says when it is cleared.
Future<void> copyPasswordWithNotice(BuildContext context, String password) async {
  final messenger = ScaffoldMessenger.of(context);
  await SecureClipboard.copyPassword(password);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        'Password copied. The clipboard is cleared in '
        '${SecureClipboard.clearAfter.inSeconds} seconds.',
      ),
      duration: const Duration(seconds: 3),
    ),
  );
}

/// Copies [text] (a name, URL or note, not a password) and says so.
Future<void> copyTextWithNotice(BuildContext context, String text) async {
  final messenger = ScaffoldMessenger.of(context);
  await Clipboard.setData(ClipboardData(text: text));
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    const SnackBar(content: Text('Copied to clipboard'), duration: Duration(seconds: 2)),
  );
}
