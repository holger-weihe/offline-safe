import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/utils/recovery_code_formatter.dart';

TextEditingValue _type(TextEditingValue old, String text, int cursor) =>
    RecoveryCodeFormatter().formatEditUpdate(
      old,
      TextEditingValue(text: text, selection: TextSelection.collapsed(offset: cursor)),
    );

TextEditingValue _value(String text, [int? cursor]) =>
    TextEditingValue(text: text, selection: TextSelection.collapsed(offset: cursor ?? text.length));

void main() {
  group('RecoveryCodeFormatter.format', () {
    test('groups by five and upper-cases', () {
      expect(RecoveryCodeFormatter.format('abcde'), 'ABCDE');
      expect(RecoveryCodeFormatter.format('abcdef'), 'ABCDE-F');
      expect(RecoveryCodeFormatter.format('abcdefghijklmnopqrstuvwxy'), 'ABCDE-FGHIJ-KLMNO-PQRST-UVWXY');
    });

    test('drops spaces, dashes and other characters', () {
      expect(RecoveryCodeFormatter.format(' ab-cd e\nfg_h'), 'ABCDE-FGH');
      expect(RecoveryCodeFormatter.format('ABCDE-FGHIJ'), 'ABCDE-FGHIJ');
    });

    test('stops at 25 characters', () {
      expect(RecoveryCodeFormatter.format('A' * 40), List.filled(5, 'AAAAA').join('-'));
    });
  });

  group('RecoveryCodeFormatter typing', () {
    test('adds the dash when the sixth character is typed', () {
      final v = _type(_value('ABCDE'), 'ABCDEf', 6);
      expect(v.text, 'ABCDE-F');
      expect(v.selection.end, 7);
    });

    test('keeps the cursor after the fifth character', () {
      final v = _type(_value('ABCD'), 'ABCDe', 5);
      expect(v.text, 'ABCDE');
      expect(v.selection.end, 5);
    });

    test('a pasted code is grouped and the cursor goes to the end', () {
      final v = _type(_value(''), 'abcdefghijklmnopqrstuvwxy', 25);
      expect(v.text, 'ABCDE-FGHIJ-KLMNO-PQRST-UVWXY');
      expect(v.selection.end, 29);
    });

    test('typing in the middle keeps the cursor after the new character', () {
      final v = _type(_value('ABCDE-FGH', 2), 'ABxCDE-FGH', 3);
      expect(v.text, 'ABXCD-EFGH');
      expect(v.selection.end, 3);
    });

    test('backspace after a dash removes the character before it', () {
      final v = _type(_value('ABCDE-'), 'ABCDE', 5);
      expect(v.text, 'ABCD');
      expect(v.selection.end, 4);
      final w = _type(_value('ABCDE-FG', 6), 'ABCDEFG', 5);
      expect(w.text, 'ABCDF-G');
      expect(w.selection.end, 4);
    });

    test('backspace on a normal character removes it', () {
      final v = _type(_value('ABCDE-FG'), 'ABCDE-F', 7);
      expect(v.text, 'ABCDE-F');
      expect(v.selection.end, 7);
    });
  });
}
