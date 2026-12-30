import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sgpwmobile/widgets/edit_account_screen.dart';

void main() {
  Future<Finder> pumpEditScreen(WidgetTester tester, {String notes = ''}) async {
    await tester.pumpWidget(MaterialApp(
      home: EditAccountScreen(
        account: {'Name': 'entry', 'AccountName': 'acct', 'Notes': notes},
        onSave: (_) async => null,
      ),
    ));
    return find.widgetWithText(TextFormField, 'Notes');
  }

  String notesText(WidgetTester tester, Finder field) =>
      tester.widget<TextField>(find.descendant(of: field, matching: find.byType(TextField))).controller!.text;

  test('counter text counts down to zero', () {
    expect(notesRemainingText(0), '2000 characters left');
    expect(notesRemainingText(1999), '1 character left');
    expect(notesRemainingText(2000), '0 characters left');
  });

  testWidgets('shows the characters left for existing notes', (tester) async {
    await pumpEditScreen(tester, notes: 'hello');
    expect(find.text('1995 characters left'), findsOneWidget);
  });

  testWidgets('cuts pasted text off at the limit', (tester) async {
    final field = await pumpEditScreen(tester);
    await tester.enterText(field, 'x' * 2500);
    await tester.pump();
    expect(notesText(tester, field).length, notesMaxLength);
    expect(find.text('0 characters left'), findsOneWidget);
  });

  testWidgets('takes no more input once full', (tester) async {
    final field = await pumpEditScreen(tester, notes: 'y' * notesMaxLength);
    expect(find.text('0 characters left'), findsOneWidget);
    await tester.enterText(field, '${'y' * notesMaxLength}z');
    await tester.pump();
    expect(notesText(tester, field), 'y' * notesMaxLength);
  });
}
