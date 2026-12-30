import 'package:material_ui/material_ui.dart';

import '../utils/auto_hide_password.dart';
import '../utils/secure_clipboard.dart';
import '../utils/status_colors.dart';
import 'password_display.dart';

/// One read-only field of an entry.
class EntryField {
  final String label;
  final String? value;

  /// Shown, greyed out, when [value] is empty.
  final String emptyText;

  /// Shown under the field in the error colour, for example "expired".
  final String? error;

  const EntryField(this.label, Object? value, {this.emptyText = '(Not set)', this.error})
      : value = value == null ? null : '$value';
}

/// What the password section of [EntryDetailsView] shows.
class EntryPassword {
  /// The password, shown hidden until revealed.
  final String? password;

  /// The password is being fetched.
  final bool loading;

  /// Why there is no password to show.
  final String? message;
  final StatusKind kind;

  const EntryPassword.value(String this.password)
      : loading = false,
        message = null,
        kind = StatusKind.neutral;

  const EntryPassword.loading()
      : password = null,
        loading = true,
        message = null,
        kind = StatusKind.neutral;

  const EntryPassword.message(String this.message, {this.kind = StatusKind.neutral})
      : password = null,
        loading = false;
}

/// The details of one vault entry, the same for local and Safeguard
/// vaults: the fields read-only, each with a copy button, then the
/// password hidden until shown, colour-coded, with copy and a legend.
///
/// A shown password hides itself again after a while and when the app
/// leaves the foreground. Give each entry its own key, so switching
/// entries in the two-pane layout hides the password.
class EntryDetailsView extends StatefulWidget {
  final List<EntryField> fields;

  /// Null when the entry has no password.
  final EntryPassword? password;

  const EntryDetailsView({super.key, required this.fields, this.password});

  @override
  State<EntryDetailsView> createState() => _EntryDetailsViewState();
}

class _EntryDetailsViewState extends State<EntryDetailsView> with AutoHidePassword {
  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final field in widget.fields) ...[
          _field(field),
          const SizedBox(height: 12),
        ],
        ..._passwordSection(),
      ],
    );
  }

  Widget _field(EntryField field) {
    final text = field.value ?? '';
    final colors = Theme.of(context).colorScheme;
    return InputDecorator(
      decoration: InputDecoration(
        labelText: field.label,
        border: const OutlineInputBorder(),
        errorText: field.error,
        suffixIcon: text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Copy ${field.label}',
                icon: const Icon(Icons.content_copy, size: 20),
                onPressed: () => copyTextWithNotice(context, text),
              ),
      ),
      child: text.isEmpty
          ? Text(field.emptyText, style: TextStyle(color: colors.onSurfaceVariant))
          : SelectableText(text),
    );
  }

  List<Widget> _passwordSection() {
    final state = widget.password;
    if (state == null) return const [];
    final password = state.password;
    if (password != null && password.isNotEmpty) {
      return [
        InputDecorator(
          decoration: InputDecoration(
            labelText: 'Password',
            border: const OutlineInputBorder(),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: passwordShown ? 'Hide password' : 'Show password',
                  icon: Icon(passwordShown ? Icons.visibility_off : Icons.visibility),
                  onPressed: togglePasswordShown,
                ),
                IconButton(
                  tooltip: 'Copy Password',
                  icon: const Icon(Icons.content_copy, size: 20),
                  onPressed: () => copyPasswordWithNotice(context, password),
                ),
              ],
            ),
          ),
          child: passwordShown
              ? RichText(
                  text: TextSpan(
                    children: buildColoredPasswordSpans(password, colors: PasswordColors.of(context)),
                  ),
                )
              : Text(maskPassword(password), style: const TextStyle(fontFamily: 'monospace')),
        ),
        const SizedBox(height: 8),
        buildPasswordLegend(context),
      ];
    }

    final colors = Theme.of(context).colorScheme;
    final Widget message;
    if (state.loading) {
      message = Row(
        children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 8),
          Text('Loading password...', style: TextStyle(color: colors.onSurfaceVariant)),
        ],
      );
    } else {
      final color = state.kind == StatusKind.neutral
          ? colors.onSurfaceVariant
          : StatusColors.of(context, state.kind).accent;
      message = Text(state.message ?? 'No password available.', style: TextStyle(color: color));
    }
    return [
      InputDecorator(
        decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder()),
        child: message,
      ),
    ];
  }
}

/// The frame around an entry's details: a page with an app bar, or, in the
/// two-pane layout, a header row with the same title and actions above the
/// details.
class EntryDetailsFrame extends StatelessWidget {
  final String title;
  final List<Widget> actions;
  final Widget body;

  /// Shown in the right pane of the two-pane layout instead of as a page.
  final bool embedded;

  const EntryDetailsFrame({
    super.key,
    required this.title,
    required this.actions,
    required this.body,
    this.embedded = false,
  });

  @override
  Widget build(BuildContext context) {
    if (!embedded) {
      return Scaffold(
        appBar: AppBar(
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: actions,
        ),
        body: body,
      );
    }
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: theme.colorScheme.surfaceContainer,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ...actions,
              ],
            ),
          ),
        ),
        Expanded(child: body),
      ],
    );
  }
}

/// Shown in the right pane of the two-pane layout while no entry is chosen.
class NoEntrySelected extends StatelessWidget {
  const NoEntrySelected({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.touch_app_outlined, size: 48, color: colors.outline),
          const SizedBox(height: 12),
          Text('Select an entry to see its details.', style: TextStyle(color: colors.onSurfaceVariant)),
        ],
      ),
    );
  }
}

/// Width from which vault screens show the list and an entry's details
/// side by side (tablets, and phones in landscape).
const double twoPaneMinWidth = 840;
