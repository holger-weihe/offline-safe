import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pointycastle/export.dart' as pc;

import 'app_log.dart';

const _channel = MethodChannel('com.example.sgpwmobile/kdf');

/// Set to false when the native version is missing or failed once, so the
/// app doesn't keep trying.
bool _nativeAvailable = true;

/// PBKDF2-HMAC-SHA256. Slow on purpose, so it runs off the UI thread.
///
/// On Android it runs on the platform's native HMAC: the Dart version takes
/// 10-15 s per 100,000 iterations on 32-bit phones. Both take the password as
/// UTF-8 bytes and give the same result.
Future<Uint8List> pbkdf2Sha256(
  String password,
  Uint8List salt,
  int iterations, {
  int length = 32,
}) async {
  if (_nativeAvailable && !kIsWeb && Platform.isAndroid) {
    try {
      final key = await _channel.invokeMethod<Uint8List>('pbkdf2Sha256', {
        'password': Uint8List.fromList(utf8.encode(password)),
        'salt': salt,
        'iterations': iterations,
        'length': length,
      });
      if (key != null && key.length == length) return key;
      _nativeAvailable = false;
    } on MissingPluginException {
      _nativeAvailable = false;
    } on PlatformException catch (e) {
      appLog('[KDF] Native PBKDF2 failed (${e.code}), using the Dart version');
      _nativeAvailable = false;
    }
  }
  return pbkdf2Sha256Dart(password, salt, iterations, length: length);
}

/// The Dart version, on a background isolate.
@visibleForTesting
Future<Uint8List> pbkdf2Sha256Dart(
  String password,
  Uint8List salt,
  int iterations, {
  int length = 32,
}) =>
    compute(_pbkdf2, _KdfInput(password, salt, iterations, length));

class _KdfInput {
  final String password;
  final Uint8List salt;
  final int iterations;
  final int length;
  const _KdfInput(this.password, this.salt, this.iterations, this.length);
}

Uint8List _pbkdf2(_KdfInput input) {
  final derivator = pc.PBKDF2KeyDerivator(pc.HMac(pc.SHA256Digest(), 64))
    ..init(pc.Pbkdf2Parameters(input.salt, input.iterations, input.length));
  return derivator.process(Uint8List.fromList(utf8.encode(input.password)));
}

/// Compares two byte lists in time that doesn't depend on where they differ.
bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
