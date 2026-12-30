import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pointycastle/export.dart' as pc;

import 'app_log.dart';

const _channel = MethodChannel('com.example.sgpwmobile/kdf');

/// Set to false when the native version is missing or failed once, so the
/// app doesn't keep trying.
bool _nativeAvailable = true;

/// Progress callbacks of running native calls, by the id passed to Android.
final Map<int, void Function(double)> _progressListeners = {};
int _nextProgressId = 0;
bool _progressHandlerSet = false;

void _listenForProgress() {
  if (_progressHandlerSet) return;
  _progressHandlerSet = true;
  _channel.setMethodCallHandler((call) async {
    if (call.method != 'progress') return;
    final args = call.arguments as Map;
    final listener = _progressListeners[args['id'] as int];
    listener?.call((args['fraction'] as num).toDouble().clamp(0.0, 1.0));
  });
}

/// PBKDF2-HMAC-SHA256. Slow on purpose, so it runs off the UI thread.
///
/// On Android it runs on the platform's native HMAC: the Dart version takes
/// 10-15 s per 100,000 iterations on 32-bit phones. Both take the password as
/// UTF-8 bytes and give the same result.
///
/// [onProgress], if given, is called with the share done, from 0 to 1, a few
/// dozen times while the key is derived.
Future<Uint8List> pbkdf2Sha256(
  String password,
  Uint8List salt,
  int iterations, {
  int length = 32,
  void Function(double fraction)? onProgress,
}) async {
  if (_nativeAvailable && !kIsWeb && Platform.isAndroid) {
    int? progressId;
    if (onProgress != null) {
      _listenForProgress();
      progressId = ++_nextProgressId;
      _progressListeners[progressId] = onProgress;
    }
    try {
      final key = await _channel.invokeMethod<Uint8List>('pbkdf2Sha256', {
        'password': Uint8List.fromList(utf8.encode(password)),
        'salt': salt,
        'iterations': iterations,
        'length': length,
        'progressId': ?progressId,
      });
      if (key != null && key.length == length) return key;
      _nativeAvailable = false;
    } on MissingPluginException {
      _nativeAvailable = false;
    } on PlatformException catch (e) {
      appLog('[KDF] Native PBKDF2 failed (${e.code}), using the Dart version');
      _nativeAvailable = false;
    } finally {
      if (progressId != null) _progressListeners.remove(progressId);
    }
  }
  if (onProgress != null) {
    return pbkdf2Sha256DartInSteps(password, salt, iterations, length: length, onProgress: onProgress);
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

/// The Dart version in steps, each on a background isolate, reporting
/// progress after each step.
@visibleForTesting
Future<Uint8List> pbkdf2Sha256DartInSteps(
  String password,
  Uint8List salt,
  int iterations, {
  int length = 32,
  required void Function(double fraction) onProgress,
  int steps = 20,
}) async {
  const hLen = 32;
  final passwordBytes = Uint8List.fromList(utf8.encode(password));
  final blocks = (length + hLen - 1) ~/ hLen;
  final total = blocks * iterations;
  final stepSize = max(1, iterations ~/ steps);
  final out = Uint8List(length);
  var done = 0;
  for (var block = 1; block <= blocks; block++) {
    var state = _BlockState(passwordBytes, salt, block, null, null, 0);
    var left = iterations;
    while (left > 0) {
      final n = min(stepSize, left);
      state = await compute(_pbkdf2Steps, state.withCount(n));
      left -= n;
      done += n;
      onProgress(done / total);
    }
    final offset = (block - 1) * hLen;
    out.setRange(offset, min(offset + hLen, length), state.t!);
  }
  return out;
}

class _BlockState {
  final Uint8List password;
  final Uint8List salt;
  final int block;
  final Uint8List? u;
  final Uint8List? t;
  final int count;
  const _BlockState(this.password, this.salt, this.block, this.u, this.t, this.count);
  _BlockState withCount(int n) => _BlockState(password, salt, block, u, t, n);
}

/// Runs [_BlockState.count] PBKDF2 iterations of one block (RFC 8018).
_BlockState _pbkdf2Steps(_BlockState s) {
  final mac = pc.HMac(pc.SHA256Digest(), 64)..init(pc.KeyParameter(s.password));
  var u = s.u;
  var t = s.t;
  var n = s.count;
  if (u == null) {
    mac.update(s.salt, 0, s.salt.length);
    final b = s.block;
    mac.update(Uint8List.fromList([b >> 24 & 0xff, b >> 16 & 0xff, b >> 8 & 0xff, b & 0xff]), 0, 4);
    u = Uint8List(32);
    mac.doFinal(u, 0);
    t = Uint8List.fromList(u);
    n--;
  } else {
    t = Uint8List.fromList(t!);
  }
  for (var i = 0; i < n; i++) {
    final next = Uint8List(32);
    mac.update(u!, 0, u.length);
    mac.doFinal(next, 0);
    u = next;
    for (var j = 0; j < 32; j++) {
      t[j] ^= u[j];
    }
  }
  return _BlockState(s.password, s.salt, s.block, u, t, 0);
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
