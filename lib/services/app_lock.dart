import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../utils/app_log.dart';

/// Locks the app after a period without use, and when it comes back from
/// the background after more than [backgroundGrace].
///
/// The app itself sometimes leaves the foreground on purpose: the file
/// picker, the save dialog, the photo picker and browser login. Those run
/// through [away], so returning from them never locks. Long work inside the
/// app (backup, restore) runs through [busy]. While either is running the
/// idle time does not count.
class AppLock {
  AppLock._();

  static const int minMinutes = 1;
  static const int maxMinutes = 30;
  static const int defaultMinutes = 5;

  /// How long the app may stay in the background without locking.
  static const Duration backgroundGrace = Duration(seconds: 30);

  /// The logged-in user's idle time in minutes.
  static int idleMinutes = defaultMinutes;

  static int _away = 0;
  static int _busy = 0;
  static DateTime _lastActivity = DateTime.now();

  /// True while the app has opened a picker, dialog or browser of the system.
  static bool get isAway => _away > 0;

  /// True while the idle time does not count.
  static bool get isHeld => _away > 0 || _busy > 0;

  static DateTime get lastActivity => _lastActivity;

  /// A tap, scroll, key press or typed text.
  static void activity() => _lastActivity = DateTime.now();

  /// Runs [action], which shows something outside the app.
  static Future<T> away<T>(Future<T> Function() action) async {
    _away++;
    try {
      return await action();
    } finally {
      _away--;
      activity();
    }
  }

  /// Runs [action], long work inside the app that must not be interrupted.
  static Future<T> busy<T>(Future<T> Function() action) async {
    _busy++;
    try {
      return await action();
    } finally {
      _busy--;
      activity();
    }
  }

  static int clampMinutes(int minutes) =>
      minutes.clamp(minMinutes, maxMinutes);

  /// Whether the idle time has run out.
  static bool idleExpired({
    required DateTime lastActivity,
    required DateTime now,
    required int minutes,
    required bool held,
  }) =>
      !held && now.difference(lastActivity) >= Duration(minutes: minutes);

  /// Whether coming back from the background should lock. [exempt] is true
  /// when the app went to the background for one of its own [away] actions.
  static bool lockOnResume({required Duration inBackground, required bool exempt}) =>
      !exempt && inBackground > backgroundGrace;
}

/// Each local user's idle time, in minutes.
class IdleLockStore {
  final FlutterSecureStorage _storage;

  IdleLockStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static String _key(String username) => 'idle_lock_minutes_$username';

  Future<int> load(String username) async {
    try {
      final value = int.tryParse(await _storage.read(key: _key(username)) ?? '');
      return value == null ? AppLock.defaultMinutes : AppLock.clampMinutes(value);
    } catch (e) {
      appLog('[LOCK] Reading the idle time failed: ${e.runtimeType}');
      return AppLock.defaultMinutes;
    }
  }

  Future<void> save(String username, int minutes) async {
    try {
      await _storage.write(key: _key(username), value: '${AppLock.clampMinutes(minutes)}');
    } catch (e) {
      appLog('[LOCK] Saving the idle time failed: ${e.runtimeType}');
    }
  }

  Future<void> delete(String username) async {
    try {
      await _storage.delete(key: _key(username));
    } catch (_) {}
  }
}
