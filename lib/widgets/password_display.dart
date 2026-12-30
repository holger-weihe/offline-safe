import 'package:material_ui/material_ui.dart';

/// Helpers for showing passwords and account details in the vault.

String maskPassword(String password) {
  if (password.isEmpty) return '';
  return '•' * password.length;
}

String formatDateTime(DateTime date) {
  // Shown in the device's local time; Safeguard sends UTC.
  date = date.toLocal();
  // Format: "2026-03-24 at 17:00"
  return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} at ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}

/// The colours that tell a password's kinds of characters apart: the same
/// as before in the light theme, lighter shades in the dark theme so they
/// stay readable.
class PasswordColors {
  const PasswordColors({
    required this.numbers,
    required this.upper,
    required this.lower,
    required this.special,
    required this.other,
  });

  final Color numbers;
  final Color upper;
  final Color lower;
  final Color special;
  final Color other;

  static const light = PasswordColors(
    numbers: Colors.orange,
    upper: Colors.black,
    lower: Colors.red,
    special: Colors.blue,
    other: Colors.grey,
  );

  static PasswordColors of(BuildContext context) {
    final theme = Theme.of(context);
    if (theme.brightness == Brightness.light) return light;
    return PasswordColors(
      numbers: Colors.orange.shade300,
      upper: theme.colorScheme.onSurface,
      lower: Colors.red.shade300,
      special: Colors.lightBlue.shade300,
      other: Colors.grey.shade500,
    );
  }
}

List<TextSpan> buildColoredPasswordSpans(
  String password, {
  PasswordColors colors = PasswordColors.light,
}) {
  final List<TextSpan> spans = [];
  const specialChars = '!@#\$%^&*()_+-=[]{}:;<>,.?/\\|`~"\'';

  for (int i = 0; i < password.length; i++) {
    final char = password[i];
    Color charColor;

    // Determine color based on character type
    if (RegExp(r'^[0-9]$').hasMatch(char)) {
      charColor = colors.numbers;
    } else if (RegExp(r'^[A-Z]$').hasMatch(char)) {
      charColor = colors.upper;
    } else if (RegExp(r'^[a-z]$').hasMatch(char)) {
      charColor = colors.lower;
    } else if (specialChars.contains(char)) {
      charColor = colors.special;
    } else {
      charColor = colors.other;
    }

    spans.add(
      TextSpan(
        text: char,
        style: TextStyle(
          color: charColor,
          fontSize: 13,
          fontWeight: FontWeight.bold,
          fontFamily: 'monospace',
        ),
      ),
    );
  }

  return spans;
}

Widget buildColorLegendItem(String label, Color color) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
      const SizedBox(width: 4),
      Text(
        label,
        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w500),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ],
  );
}


/// The legend under a shown password, in the colours [buildColoredPasswordSpans]
/// uses for [context]'s theme.
Widget buildPasswordLegend(BuildContext context) {
  final colors = PasswordColors.of(context);
  return Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      buildColorLegendItem('Numbers', colors.numbers),
      buildColorLegendItem('Special', colors.special),
      buildColorLegendItem('Upper', colors.upper),
      buildColorLegendItem('Lower', colors.lower),
    ],
  );
}
