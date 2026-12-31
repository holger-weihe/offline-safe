import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What the key handler reports while a request waits:
/// [keyFound] when a key was tapped or plugged in, [keyLost] when it was
/// taken away too early (the request keeps waiting for it).
enum SecurityKeyStatus { keyFound, keyLost }

typedef SecurityKeyStatusCallback = void Function(SecurityKeyStatus status);

/// A new credential on a security key, with its secret for the salt.
class SecurityKeyRegistration {
  final String credentialId;
  final Uint8List secret;
  const SecurityKeyRegistration(this.credentialId, this.secret);
}

/// The secret a security key returned, and which credential gave it.
class SecurityKeySecret {
  final String credentialId;
  final Uint8List secret;
  const SecurityKeySecret(this.credentialId, this.secret);
}

/// Talks to FIDO2 security keys (any vendor with the hmac-secret
/// extension) over NFC or USB. Android only for now.
///
/// Every request waits up to 60 seconds for a key. The PIN is passed to the
/// key and never stored.
class SecurityKeyService {
  static const _channel = MethodChannel('com.example.sgpwmobile/fido');
  static SecurityKeyStatusCallback? _onStatus;
  static bool _handlerSet = false;

  static bool get isSupported => !kIsWeb && Platform.isAndroid;

  static void _listen(SecurityKeyStatusCallback? onStatus) {
    _onStatus = onStatus;
    if (_handlerSet) return;
    _handlerSet = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'status') return;
      final state = (call.arguments as Map)['state'];
      final status = switch (state) {
        'keyFound' => SecurityKeyStatus.keyFound,
        'keyLost' => SecurityKeyStatus.keyLost,
        _ => null,
      };
      if (status != null) _onStatus?.call(status);
    });
  }

  static Future<Map<String, dynamic>> _call(
    String method,
    Map<String, dynamic> args,
    SecurityKeyStatusCallback? onStatus,
  ) async {
    _listen(onStatus);
    try {
      final result = await _channel.invokeMethod<Map>(method, args);
      return Map<String, dynamic>.from(result ?? const {});
    } on PlatformException catch (e) {
      throw SecurityKeyException(e.code, e.message);
    } finally {
      _onStatus = null;
    }
  }

  /// Makes a new credential on the presented key and reads its secret for
  /// [salt] in the same contact. A key that already holds one of
  /// [excludeCredentialIds] refuses with [SecurityKeyException.alreadyRegistered].
  static Future<SecurityKeyRegistration> register({
    required String salt,
    String? pin,
    List<String> excludeCredentialIds = const [],
    SecurityKeyStatusCallback? onStatus,
  }) async {
    final r = await _call(
      'register',
      {'salt': salt, 'pin': _pin(pin), 'excludeCredentialIds': excludeCredentialIds},
      onStatus,
    );
    return SecurityKeyRegistration(r['credentialId'] as String, decodeSecret(r['secret'] as String));
  }

  /// Reads the secret for [salt] from whichever of [credentialIds] is on the
  /// presented key.
  static Future<SecurityKeySecret> getSecret({
    required List<String> credentialIds,
    required String salt,
    String? pin,
    SecurityKeyStatusCallback? onStatus,
  }) async {
    final r = await _call(
      'secret',
      {'credentialIds': credentialIds, 'salt': salt, 'pin': _pin(pin)},
      onStatus,
    );
    return SecurityKeySecret(r['credentialId'] as String, decodeSecret(r['secret'] as String));
  }

  /// CTAP2 getInfo of the presented key (for diagnostics).
  static Future<Map<String, dynamic>> info({SecurityKeyStatusCallback? onStatus}) =>
      _call('info', const {}, onStatus);

  /// Stops waiting for a key; the pending request fails with
  /// [SecurityKeyException.cancelled].
  static Future<void> cancel() => _channel.invokeMethod('cancel');

  static String? _pin(String? pin) => (pin == null || pin.isEmpty) ? null : pin;

  /// Secrets come as base64url without padding.
  @visibleForTesting
  static Uint8List decodeSecret(String text) => base64Url.decode(base64Url.normalize(text));
}

/// A security key request failed. [code] comes from the key handler.
class SecurityKeyException implements Exception {
  static const cancelled = 'CANCELLED';
  static const timeout = 'TIMEOUT';
  static const pinRequired = 'PIN_REQUIRED';
  static const wrongPin = 'WRONG_PIN';
  static const pinBlocked = 'PIN_BLOCKED';
  static const pinAuthBlocked = 'PIN_AUTH_BLOCKED';
  static const pinNotSet = 'PIN_NOT_SET';
  static const pinPolicy = 'PIN_POLICY';
  static const wrongKey = 'WRONG_KEY';
  static const alreadyRegistered = 'ALREADY_REGISTERED';
  static const notSupported = 'NOT_SUPPORTED';
  static const denied = 'DENIED';

  final String code;
  final String? details;
  SecurityKeyException(this.code, [this.details]);

  bool get isCancelled => code == cancelled;

  /// A message for the user; technical details stay in [details].
  String get userMessage => switch (code) {
        cancelled => 'Cancelled.',
        timeout => 'No security key was found. Hold it to the back of the phone or plug it in.',
        pinRequired => 'Enter the security key\'s PIN.',
        wrongPin => 'Wrong PIN for this security key.',
        pinBlocked => 'This security key\'s PIN is blocked. Reset the key with its vendor\'s tool.',
        pinAuthBlocked => 'Too many wrong PINs. Remove the key or take it away, then try again.',
        pinNotSet => 'This security key has no PIN. Set one with its vendor\'s tool first.',
        pinPolicy => 'The PIN does not meet the key\'s rules.',
        wrongKey => 'This security key is not registered for this user.',
        alreadyRegistered => 'This security key is already registered.',
        notSupported => 'This security key does not support what the app needs (hmac-secret).',
        denied => 'The security key refused the request.',
        _ => 'The security key could not be used. Try again.',
      };

  @override
  String toString() => 'SecurityKeyException: $code${details == null ? '' : ' ($details)'}';
}
