import 'package:flutter/services.dart';

/// Formats a recovery code while it is typed or pasted: upper case, only
/// letters and digits, a dash after every five characters
/// (`XXXXX-XXXXX-XXXXX-XXXXX-XXXXX`), and at most 25 characters. The cursor
/// stays after the same character it was after.
class RecoveryCodeFormatter extends TextInputFormatter {
  static const int groupLength = 5;
  static const int groups = 5;

  static final _notAllowed = RegExp(r'[^A-Z0-9]');

  /// [text] in the grouped form, cut to 25 characters.
  static String format(String text) {
    final chars = text.toUpperCase().replaceAll(_notAllowed, '');
    final limited = chars.length > groupLength * groups ? chars.substring(0, groupLength * groups) : chars;
    final buffer = StringBuffer();
    for (var i = 0; i < limited.length; i++) {
      if (i > 0 && i % groupLength == 0) buffer.write('-');
      buffer.write(limited[i]);
    }
    return buffer.toString();
  }

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    // Backspace over a dash only removes the dash, which the formatting would
    // put straight back. Remove the character before it as well.
    if (newValue.text.length == oldValue.text.length - 1 &&
        newValue.selection.isCollapsed &&
        oldValue.selection.isCollapsed &&
        oldValue.selection.end > 0 &&
        oldValue.selection.end <= oldValue.text.length &&
        oldValue.text[oldValue.selection.end - 1] == '-' &&
        newValue.selection.end == oldValue.selection.end - 1 &&
        newValue.selection.end > 0) {
      final at = newValue.selection.end;
      newValue = TextEditingValue(
        text: newValue.text.substring(0, at - 1) + newValue.text.substring(at),
        selection: TextSelection.collapsed(offset: at - 1),
      );
    }
    final formatted = format(newValue.text);

    // Characters of the code before the cursor, so the cursor can be placed
    // after the same one in the formatted text.
    final cursor = newValue.selection.isValid ? newValue.selection.end : newValue.text.length;
    var before = format(newValue.text.substring(0, cursor.clamp(0, newValue.text.length)))
        .replaceAll('-', '')
        .length;
    var offset = 0;
    while (before > 0 && offset < formatted.length) {
      if (formatted[offset] != '-') before--;
      offset++;
    }
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: offset),
    );
  }
}
