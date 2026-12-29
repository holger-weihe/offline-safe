import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../utils/auto_hide_password.dart';
import '../utils/password_generator.dart';
import '../utils/password_strength.dart';
import '../utils/status_colors.dart';
import 'password_display.dart';

/// What the user changed in [EditAccountScreen].
class AccountEdit {
  /// Changed fields only, keyed by Safeguard's names: Name, AccountName,
  /// Url, Notes, ExpirationDate (ISO 8601 in UTC, or null to remove it).
  final Map<String, dynamic> changes;

  /// The new password, or null when the password is unchanged.
  final String? newPassword;

  const AccountEdit(this.changes, this.newPassword);

  bool get isEmpty => changes.isEmpty && newPassword == null;
}

/// The most characters Safeguard stores in an entry's notes.
const int notesMaxLength = 2000;

/// The counter shown under the Notes field.
String notesRemainingText(int length) {
  final left = notesMaxLength - length;
  return left == 1 ? '1 character left' : '$left characters left';
}

/// Edits one vault entry: its fields and, optionally, its password.
///
/// [onSave] writes the edit to Safeguard and returns null on success or an
/// error message to show; the screen stays open on error so nothing typed is
/// lost. The screen closes with `true` after a successful save.
class EditAccountScreen extends StatefulWidget {
  final Map<String, dynamic> account;
  final Future<String?> Function(AccountEdit edit) onSave;

  /// True to create a new entry: the fields start empty and the password
  /// section starts open.
  final bool isNew;

  const EditAccountScreen({
    super.key,
    required this.account,
    required this.onSave,
    this.isNew = false,
  });

  @override
  State<EditAccountScreen> createState() => _EditAccountScreenState();
}

class _EditAccountScreenState extends State<EditAccountScreen>
    with AutoHidePassword {
  // A password being typed stays visible until the app leaves the foreground.
  @override
  Duration? get autoHideAfter => null;

  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _accountName;
  late final TextEditingController _url;
  late final TextEditingController _notes;
  final _password = TextEditingController();

  DateTime? _originalExpiration;
  DateTime? _expiration;
  bool _changePassword = false;
  double _length = PasswordGenerator.defaultLength.toDouble();
  bool _numbers = true;
  bool _symbols = true;
  // True while the password field holds a generated password, so changing
  // the options makes a new one.
  bool _generated = false;
  bool _saving = false;
  String? _error;

  String _text(String key) => (widget.account[key] ?? '').toString();

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: _text('Name'));
    _accountName = TextEditingController(text: _text('AccountName'));
    _url = TextEditingController(text: _text('Url'));
    _notes = TextEditingController(text: _text('Notes'));
    final exp = widget.account['ExpirationDate'];
    _originalExpiration = exp is String ? DateTime.tryParse(exp)?.toLocal() : null;
    _expiration = _originalExpiration;
    _changePassword = widget.isNew;
    if (widget.isNew) {
      // Start a new entry with a generated password; the user can change it.
      _password.text = PasswordGenerator.generate(_length.round());
      _generated = true;
      setPasswordShown(true);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _accountName.dispose();
    _url.dispose();
    _notes.dispose();
    _password.dispose();
    super.dispose();
  }

  AccountEdit _collectEdit() {
    final changes = <String, dynamic>{};
    void textField(String key, TextEditingController c) {
      if (c.text != _text(key)) changes[key] = c.text;
    }

    textField('Name', _name);
    textField('AccountName', _accountName);
    textField('Url', _url);
    textField('Notes', _notes);
    if (_expiration != _originalExpiration) {
      changes['ExpirationDate'] = _expiration?.toUtc().toIso8601String();
    }
    return AccountEdit(changes, _changePassword ? _password.text : null);
  }

  Future<void> _save() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final edit = _collectEdit();
    if (edit.isEmpty) {
      Navigator.of(context).pop(false);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await widget.onSave(edit);
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _saving = false;
        _error = error;
      });
    }
  }

  Future<void> _pickExpiration() async {
    final now = DateTime.now();
    final initial = _expiration ?? now.add(const Duration(days: 90));
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 50),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(initial));
    if (!mounted) return;
    final t = time ?? TimeOfDay.fromDateTime(initial);
    setState(() => _expiration = DateTime(date.year, date.month, date.day, t.hour, t.minute));
  }

  void _generate() {
    setState(() {
      _password.text = PasswordGenerator.generate(
        _length.round(),
        numbers: _numbers,
        symbols: _symbols,
      );
      _generated = true;
    });
    setPasswordShown(true);
  }

  /// Applies a changed generator option and, if the field holds a
  /// generated password, generates a new one that matches it.
  void _setOption(VoidCallback change) {
    setState(change);
    if (_generated) _generate();
  }

  String? _maxLength(String? value, int max) =>
      (value?.length ?? 0) > max ? 'At most $max characters' : null;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isNew ? 'New entry' : 'Edit entry'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.save),
              label: const Text('Save'),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
      body: AbsorbPointer(
        absorbing: _saving,
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_saving) const LinearProgressIndicator(),
              if (_error != null)
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.errorContainer,
                    border: Border.all(color: Theme.of(context).colorScheme.error),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer)),
                ),
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder()),
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter a name' : _maxLength(v, 255),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _accountName,
                decoration: InputDecoration(
                  // Safeguard refuses an entry without an Account Name, in both vaults,
                  // when creating it and when clearing it later.
                  labelText: 'Account Name *',
                  border: const OutlineInputBorder(),
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Enter an account name'
                    : _maxLength(v, 255),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _url,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(labelText: 'URL', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _notes,
                minLines: 2,
                maxLines: 6,
                // Safeguard stores at most this many characters of notes.
                // Typing stops there, and pasted text is cut off at the limit.
                maxLength: notesMaxLength,
                maxLengthEnforcement: MaxLengthEnforcement.enforced,
                buildCounter: (context, {required currentLength, required isFocused, maxLength}) =>
                    Text(notesRemainingText(currentLength)),
                decoration: const InputDecoration(labelText: 'Notes', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              InputDecorator(
                decoration: const InputDecoration(labelText: 'Expiration', border: OutlineInputBorder()),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(_expiration == null ? 'No expiration' : formatDateTime(_expiration!)),
                    ),
                    TextButton(onPressed: _pickExpiration, child: const Text('Set')),
                    if (_expiration != null)
                      TextButton(
                        onPressed: () => setState(() => _expiration = null),
                        child: const Text('Clear'),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(widget.isNew ? 'Set password' : 'Change password'),
                value: _changePassword,
                onChanged: (v) => setState(() => _changePassword = v),
              ),
              if (_changePassword) ...[
                TextFormField(
                  controller: _password,
                  obscureText: !passwordShown,
                  autocorrect: false,
                  enableSuggestions: false,
                  // Typing replaces a generated password, so options no longer regenerate it.
                  onChanged: (_) => setState(() => _generated = false),
                  style: const TextStyle(fontFamily: 'monospace'),
                  decoration: InputDecoration(
                    labelText: 'New password',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: passwordShown ? 'Hide password' : 'Show password',
                      icon: Icon(passwordShown ? Icons.visibility_off : Icons.visibility),
                      onPressed: togglePasswordShown,
                    ),
                  ),
                  validator: (v) => (v == null || v.isEmpty) ? 'Enter or generate a password' : null,
                ),
                if (_password.text.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  PasswordStrengthBar(password: _password.text),
                ],
                const SizedBox(height: 12),
                Text('Length: ${_length.round()} characters'),
                Slider(
                  value: _length,
                  min: PasswordGenerator.minLength.toDouble(),
                  max: PasswordGenerator.maxLength.toDouble(),
                  divisions: PasswordGenerator.maxLength - PasswordGenerator.minLength,
                  label: '${_length.round()}',
                  onChanged: (v) => setState(() => _length = v),
                  onChangeEnd: (_) => _setOption(() {}),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Numbers'),
                  subtitle: const Text('0-9'),
                  value: _numbers,
                  onChanged: (v) => _setOption(() => _numbers = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Symbols'),
                  subtitle: const Text(PasswordGenerator.special),
                  value: _symbols,
                  onChanged: (v) => _setOption(() => _symbols = v),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _generate,
                    icon: const Icon(Icons.casino),
                    label: const Text('Generate'),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Always upper and lower case letters. No spaces, umlauts or '
                  'other language-specific characters.',
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A bar and a word for how hard [password] is to guess.
class PasswordStrengthBar extends StatelessWidget {
  final String password;

  const PasswordStrengthBar({super.key, required this.password});

  @override
  Widget build(BuildContext context) {
    final strength = PasswordStrength.of(password);
    final kind = switch (strength.level) {
      PasswordStrengthLevel.weak => StatusKind.error,
      PasswordStrengthLevel.fair => StatusKind.warning,
      PasswordStrengthLevel.strong || PasswordStrengthLevel.veryStrong => StatusKind.success,
    };
    final color = StatusColors.of(context, kind).accent;
    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: strength.fraction,
              minHeight: 6,
              color: color,
              backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Text('Strength: ${strength.label}', style: TextStyle(fontSize: 12, color: color)),
      ],
    );
  }
}
