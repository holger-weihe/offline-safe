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

  /// For a passkey: false if the key cannot delete single passkeys (no
  /// credential management), so it stays on the key until a reset.
  final bool canDeletePasskey;
  const SecurityKeyRegistration(this.credentialId, this.secret, {this.canDeletePasskey = true});
}

/// A local user whose passkeys [SecurityKeyService.discover] looks for.
class PasskeyLookup {
  /// base64url user handle stored with the user's passkeys.
  final String userHandle;
  final String salt;
  final List<String> credentialIds;
  const PasskeyLookup({required this.userHandle, required this.salt, required this.credentialIds});

  Map<String, dynamic> toMap() =>
      {'userHandle': userHandle, 'salt': salt, 'credentialIds': credentialIds};
}

/// A passkey found on the presented key: whose it is, and its secret for
/// that user's salt.
class PasskeyMatch {
  final String userHandle;
  final String credentialId;
  final Uint8List secret;
  const PasskeyMatch(this.userHandle, this.credentialId, this.secret);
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
  ///
  /// With [passkey] (a user handle and name), the credential is stored on
  /// the key as a passkey, so [discover] can find it without a username.
  static Future<SecurityKeyRegistration> register({
    required String salt,
    String? pin,
    List<String> excludeCredentialIds = const [],
    ({String userHandle, String userName})? passkey,
    SecurityKeyStatusCallback? onStatus,
  }) async {
    final r = await _call(
      'register',
      {
        'salt': salt,
        'pin': _pin(pin),
        'excludeCredentialIds': excludeCredentialIds,
        'passkey': passkey != null,
        'userHandle': passkey?.userHandle,
        'userName': passkey?.userName,
      },
      onStatus,
    );
    return SecurityKeyRegistration(
      r['credentialId'] as String,
      decodeSecret(r['secret'] as String),
      canDeletePasskey: r['canDeletePasskey'] != false,
    );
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

  /// Finds which of [users] have a passkey on the presented key, and reads
  /// each one's secret, in one contact. Throws
  /// [SecurityKeyException.noPasskey] if none of them has one there.
  static Future<List<PasskeyMatch>> discover({
    required List<PasskeyLookup> users,
    String? pin,
    SecurityKeyStatusCallback? onStatus,
  }) async {
    final r = await _call(
      'discover',
      {'users': [for (final u in users) u.toMap()], 'pin': _pin(pin)},
      onStatus,
    );
    return [
      for (final m in (r['matches'] as List? ?? const []))
        PasskeyMatch(
          (m as Map)['userHandle'] as String,
          m['credentialId'] as String,
          decodeSecret(m['secret'] as String),
        ),
    ];
  }

  /// Deletes a passkey from the presented key. Returns false if it was not
  /// on that key. Throws [SecurityKeyException.deleteNotSupported] if the
  /// key cannot delete passkeys.
  static Future<bool> deletePasskey({
    required String credentialId,
    required String pin,
    SecurityKeyStatusCallback? onStatus,
  }) async {
    final r = await _call('deletePasskey', {'credentialId': credentialId, 'pin': pin}, onStatus);
    return r['deleted'] == true;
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
  static const storeFull = 'STORE_FULL';
  static const passkeyNotSupported = 'PASSKEY_NOT_SUPPORTED';
  static const noPasskey = 'NO_PASSKEY';
  static const deleteNotSupported = 'DELETE_NOT_SUPPORTED';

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
        storeFull => 'This security key has no room for another passkey. '
            'Delete one with the vendor\'s tool, or add the key without "Save as passkey".',
        passkeyNotSupported => 'This security key cannot store passkeys. '
            'Add it without "Save as passkey".',
        noPasskey => 'This security key holds no passkey for a user of this app. '
            'Enter your username, then tap "Use Security Key".',
        deleteNotSupported => 'This security key cannot delete single passkeys. Only resetting its '
            'FIDO2 application removes it, and that deletes all its passkeys and its PIN.',
        _ => 'The security key could not be used. Try again.',
      };

  @override
  String toString() => 'SecurityKeyException: $code${details == null ? '' : ' ($details)'}';
}
