import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sgpwmobile/utils/password_strength.dart';
import 'package:sgpwmobile/utils/status_colors.dart';
import 'package:sgpwmobile/widgets/edit_account_screen.dart';
import 'package:sgpwmobile/widgets/entry_details_view.dart';

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('PasswordStrength', () {
    test('an empty password is weak with no bits', () {
      final s = PasswordStrength.of('');
      expect(s.bits, 0);
      expect(s.level, PasswordStrengthLevel.weak);
      expect(s.fraction, 0);
    });

    test('short or single-kind passwords are weak', () {
      expect(PasswordStrength.of('abc').level, PasswordStrengthLevel.weak);
      expect(PasswordStrength.of('password').level, PasswordStrengthLevel.weak);
      expect(PasswordStrength.of('12345678').level, PasswordStrengthLevel.weak);
    });

    test('repeating one character counts as one character', () {
      expect(PasswordStrength.of('a' * 50).level, PasswordStrengthLevel.weak);
    });

    test('more kinds and more length make it stronger', () {
      expect(PasswordStrength.of('Abcdefgh12').level, PasswordStrengthLevel.fair);
      expect(PasswordStrength.of(r'Abcdefgh12!$xyZ').level, PasswordStrengthLevel.strong);
      expect(PasswordStrength.of(r'Abcdefgh12!$xyZ#Qw9:Lm0+Rt').level, PasswordStrengthLevel.veryStrong);
    });

    test('a generated 20 character password is very strong, 255 is full', () {
      expect(PasswordStrength.of(r'aB3$dE6^gH9*jK2@mN5!').level, PasswordStrengthLevel.veryStrong);
      expect(PasswordStrength.of(r'aB3$' * 64).fraction, 1);
    });

    test('labels', () {
      expect(PasswordStrength.of('a').label, 'Weak');
      expect(PasswordStrength.of(r'Abcdefgh12!$xyZ#Qw9:Lm0+Rt').label, 'Very strong');
    });
  });

  group('EntryDetailsView', () {
    testWidgets('shows each field, empty ones with their empty text', (tester) async {
      await tester.pumpWidget(_app(const EntryDetailsView(fields: [
        EntryField('Name', 'Router'),
        EntryField('URL', null),
        EntryField('Expiration', null, emptyText: '(No expiration)'),
      ])));
      expect(find.text('Router'), findsOneWidget);
      expect(find.text('(Not set)'), findsOneWidget);
      expect(find.text('(No expiration)'), findsOneWidget);
      // Copy only for a field with a value
      expect(find.byTooltip('Copy Name'), findsOneWidget);
      expect(find.byTooltip('Copy URL'), findsNothing);
      expect(find.text('Password'), findsNothing);
    });

    testWidgets('the password is hidden until shown', (tester) async {
      await tester.pumpWidget(_app(const EntryDetailsView(
        fields: [],
        password: EntryPassword.value('Secret1!'),
      )));
      expect(find.text('Secret1!'), findsNothing);
      expect(find.byTooltip('Show password'), findsOneWidget);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(find.byTooltip('Hide password'), findsOneWidget);
      expect(find.byType(RichText), findsWidgets);
      // Hides again after a while
      await tester.pump(const Duration(seconds: 31));
      expect(find.byTooltip('Show password'), findsOneWidget);
    });

    testWidgets('shows loading and messages instead of a password', (tester) async {
      await tester.pumpWidget(_app(const EntryDetailsView(fields: [], password: EntryPassword.loading())));
      expect(find.text('Loading password...'), findsOneWidget);

      await tester.pumpWidget(_app(const EntryDetailsView(
        fields: [],
        password: EntryPassword.message('Go online to view password.', kind: StatusKind.warning),
      )));
      expect(find.text('Go online to view password.'), findsOneWidget);
    });
  });

  group('EntryDetailsFrame', () {
    testWidgets('a page has an app bar with the actions', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: EntryDetailsFrame(
          title: 'Router',
          actions: [IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit), onPressed: () {})],
          body: const SizedBox(),
        ),
      ));
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byTooltip('Edit'), findsOneWidget);
    });

    testWidgets('embedded it has a header row instead', (tester) async {
      await tester.pumpWidget(_app(EntryDetailsFrame(
        embedded: true,
        title: 'Router',
        actions: [IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit), onPressed: () {})],
        body: const SizedBox(),
      )));
      expect(find.byType(AppBar), findsNothing);
      expect(find.text('Router'), findsOneWidget);
      expect(find.byTooltip('Edit'), findsOneWidget);
    });
  });

  testWidgets('the strength bar names the strength', (tester) async {
    await tester.pumpWidget(_app(const PasswordStrengthBar(password: 'abc')));
    expect(find.text('Strength: Weak'), findsOneWidget);
    await tester.pumpWidget(_app(const PasswordStrengthBar(password: r'Abcdefgh12!$xyZ#Qw9:Lm0+Rt')));
    expect(find.text('Strength: Very strong'), findsOneWidget);
  });
}
