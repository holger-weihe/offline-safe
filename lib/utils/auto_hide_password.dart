import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// A revealed password that hides itself again: after [autoHideAfter], and
/// whenever the app leaves the foreground, so it is not left on screen or
/// in the app switcher's preview.
mixin AutoHidePassword<T extends StatefulWidget> on State<T> {
  static const revealFor = Duration(seconds: 30);

  bool _passwordShown = false;
  Timer? _hideTimer;
  _HideWhenInactive? _observer;

  /// How long a revealed password stays visible; null keeps it until the
  /// app leaves the foreground (for a password being typed).
  Duration? get autoHideAfter => revealFor;

  bool get passwordShown => _passwordShown;

  /// Shows or hides the password; showing it starts the timer.
  void setPasswordShown(bool shown) {
    _hideTimer?.cancel();
    _hideTimer = null;
    final after = autoHideAfter;
    if (shown && after != null) {
      _hideTimer = Timer(after, hidePassword);
    }
    if (shown && _observer == null) {
      _observer = _HideWhenInactive(hidePassword);
      WidgetsBinding.instance.addObserver(_observer!);
    }
    setState(() => _passwordShown = shown);
  }

  void togglePasswordShown() => setPasswordShown(!_passwordShown);

  void hidePassword() {
    _hideTimer?.cancel();
    _hideTimer = null;
    if (mounted && _passwordShown) {
      setState(() => _passwordShown = false);
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    if (_observer != null) {
      WidgetsBinding.instance.removeObserver(_observer!);
    }
    super.dispose();
  }
}

class _HideWhenInactive with WidgetsBindingObserver {
  _HideWhenInactive(this.onHide);

  final VoidCallback onHide;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) onHide();
  }
}
