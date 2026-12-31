import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_lock.dart';

/// FEASIBILITY TEST ONLY: checks whether a FIDO2 security key can give the
/// app a stable secret (the hmac-secret extension) over NFC or USB.
///
/// Nothing here is stored: the credential and salt live only while this
/// screen is open, and the secret is shown only as a short fingerprint.
class SecurityKeyTestScreen extends StatefulWidget {
  const SecurityKeyTestScreen({super.key});

  @override
  State<SecurityKeyTestScreen> createState() => _SecurityKeyTestScreenState();
}

class _SecurityKeyTestScreenState extends State<SecurityKeyTestScreen> {
  static const _channel = MethodChannel('com.example.sgpwmobile/fido');

  final _pinController = TextEditingController();
  final _log = <String>[];
  String? _credentialId;
  String? _salt;
  String? _firstFingerprint;
  bool _busy = false;

  @override
  void dispose() {
    _pinController.dispose();
    if (_busy) _channel.invokeMethod('cancel');
    super.dispose();
  }

  String? get _pin => _pinController.text.isEmpty ? null : _pinController.text;

  void _add(String line) => setState(() => _log.insert(0, line));

  Future<void> _run(String label, Future<void> Function() work) async {
    setState(() => _busy = true);
    _add('$label: hold the key to the back of the phone or plug it in...');
    try {
      await AppLock.busy(work);
    } on PlatformException catch (e) {
      _add('$label failed: ${e.code} ${e.message ?? ''}');
    } catch (e) {
      _add('$label failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _info() => _run('Key info', () async {
        final r = Map<String, dynamic>.from(
            await _channel.invokeMethod('info') as Map);
        final extensions = List<String>.from(r['extensions'] as List? ?? []);
        final options = Map<String, dynamic>.from(r['options'] as Map? ?? {});
        _add('Key info (${r['transport']}): versions ${r['versions']}\n'
            'extensions $extensions\n'
            'hmac-secret: ${extensions.contains('hmac-secret') ? 'YES' : 'NO'}\n'
            'PIN set: ${options['clientPin'] ?? 'not supported'}\n'
            'options $options\n'
            'AAGUID ${r['aaguid']}, firmware ${r['firmware']}, '
            'min PIN length ${r['minPinLength']}');
      });

  Future<void> _register() => _run('Register', () async {
        final r = Map<String, dynamic>.from(
            await _channel.invokeMethod('register', {'pin': _pin}) as Map);
        final random = Random.secure();
        setState(() {
          _credentialId = r['credentialId'] as String;
          _salt = base64Url
              .encode(List<int>.generate(32, (_) => random.nextInt(256)))
              .replaceAll('=', '');
          _firstFingerprint = null;
        });
        _add('Registered (${r['transport']}): credential '
            '${_short(_credentialId!)}, hmacCreateSecret ${r['hmacCreateSecret']}');
      });

  Future<void> _secret() => _run('Get secret', () async {
        final r = Map<String, dynamic>.from(await _channel.invokeMethod(
            'secret',
            {'credentialId': _credentialId, 'salt': _salt, 'pin': _pin}) as Map);
        final secret = r['secret'] as String;
        final bytes = base64Url.decode(base64Url.normalize(secret));
        final fingerprint =
            sha256.convert(bytes).toString().substring(0, 16);
        final first = _firstFingerprint;
        _firstFingerprint ??= fingerprint;
        final verdict = first == null
            ? 'first read'
            : (first == fingerprint ? 'SAME as the first read' : 'DIFFERENT from the first read');
        _add('Secret (${r['transport']}): ${bytes.length} bytes, '
            'fingerprint $fingerprint ($verdict)');
      });

  String _short(String s) => s.length <= 12 ? s : '${s.substring(0, 12)}...';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Security key test')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Feasibility test. Enter the key\'s PIN if it has one; it is passed '
            'to the key only and never stored.',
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
              FilledButton(
                onPressed: _busy ? null : _info,
                child: const Text('Key info'),
              ),
              FilledButton(
                onPressed: _busy ? null : _register,
                child: const Text('Register'),
              ),
              FilledButton(
                onPressed: _busy || _credentialId == null ? null : _secret,
                child: const Text('Get secret'),
              ),
              if (_busy)
                OutlinedButton(
                  onPressed: () => _channel.invokeMethod('cancel'),
                  child: const Text('Cancel'),
                ),
            ],
          ),
          if (_busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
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
