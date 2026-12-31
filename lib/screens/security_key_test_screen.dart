import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_lock.dart';
import '../services/security_key_service.dart';

/// TEMPORARY TEST SCREEN: checks that FIDO2 security keys give the app a
/// stable secret (hmac-secret) over NFC or USB. Removed before release.
///
/// Nothing here is stored: credentials and the salt live only while this
/// screen is open, and secrets are shown only as a short fingerprint.
class SecurityKeyTestScreen extends StatefulWidget {
  const SecurityKeyTestScreen({super.key});

  @override
  State<SecurityKeyTestScreen> createState() => _SecurityKeyTestScreenState();
}

class _SecurityKeyTestScreenState extends State<SecurityKeyTestScreen> {
  final _pinController = TextEditingController();
  final _log = <String>[];

  /// Credential id -> fingerprint of the secret seen at registration.
  final _registered = <String, String>{};
  late final String _salt;
  bool _busy = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    final random = Random.secure();
    _salt = base64Url
        .encode(List<int>.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  @override
  void dispose() {
    _pinController.dispose();
    if (_busy) SecurityKeyService.cancel();
    super.dispose();
  }

  void _add(String line) => setState(() => _log.insert(0, line));

  void _onStatus(SecurityKeyStatus status) {
    if (!mounted) return;
    setState(() => _status = switch (status) {
          SecurityKeyStatus.keyFound => 'Key found. Hold it still...',
          SecurityKeyStatus.keyLost => 'The key moved away. Hold it to the phone again.',
        });
    if (status == SecurityKeyStatus.keyLost) _add('Key lost, waiting for it again');
  }

  Future<void> _run(String label, Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _status = 'Hold the key to the back of the phone or plug it in...';
    });
    try {
      await AppLock.busy(work);
      HapticFeedback.mediumImpact();
    } on SecurityKeyException catch (e) {
      _add('$label: ${e.userMessage} [${e.code}]');
    } catch (e) {
      _add('$label failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = null;
        });
      }
    }
  }

  String _fingerprint(List<int> secret) => sha256.convert(secret).toString().substring(0, 16);

  String _short(String s) => s.length <= 10 ? s : '${s.substring(0, 10)}...';

  Future<void> _info() => _run('Key info', () async {
        final r = await SecurityKeyService.info(onStatus: _onStatus);
        final extensions = List<String>.from(r['extensions'] as List? ?? []);
        final options = Map<String, dynamic>.from(r['options'] as Map? ?? {});
        _add('Key info (${r['transport']}): hmac-secret '
            '${extensions.contains('hmac-secret') ? 'YES' : 'NO'}, '
            'PIN set: ${options['clientPin'] ?? 'not supported'}\n'
            'versions ${r['versions']}\nextensions $extensions');
      });

  Future<void> _register() => _run('Register', () async {
        final r = await SecurityKeyService.register(
          salt: _salt,
          pin: _pinController.text,
          onStatus: _onStatus,
        );
        final fp = _fingerprint(r.secret);
        setState(() => _registered[r.credentialId] = fp);
        _add('Registered key ${_registered.length}: ${_short(r.credentialId)}, '
            'secret $fp');
      });

  Future<void> _secret() => _run('Get secret', () async {
        final r = await SecurityKeyService.getSecret(
          credentialIds: _registered.keys.toList(),
          salt: _salt,
          pin: _pinController.text,
          onStatus: _onStatus,
        );
        final fp = _fingerprint(r.secret);
        final index = _registered.keys.toList().indexOf(r.credentialId) + 1;
        final same = _registered[r.credentialId] == fp;
        _add('Key $index answered: secret $fp '
            '(${same ? 'SAME as at registration' : 'DIFFERENT from registration'})');
      });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Security key test')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Temporary test. Enter the key\'s PIN; it is passed to the key only '
            'and never stored. Register several keys, then Get secret with any '
            'of them.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pinController,
            obscureText: true,
            enabled: !_busy,
            keyboardType: TextInputType.visiblePassword,
            decoration: const InputDecoration(
              labelText: 'Security key PIN',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(onPressed: _busy ? null : _info, child: const Text('Key info')),
              FilledButton(onPressed: _busy ? null : _register, child: const Text('Register')),
              FilledButton(
                onPressed: _busy || _registered.isEmpty ? null : _secret,
                child: const Text('Get secret'),
              ),
              if (_busy)
                OutlinedButton(
                  onPressed: SecurityKeyService.cancel,
                  child: const Text('Cancel'),
                ),
            ],
          ),
          if (_busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Text(_status ?? ''),
          ],
          const SizedBox(height: 16),
          for (final line in _log)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SelectableText(line),
            ),
        ],
      ),
    );
  }
}
