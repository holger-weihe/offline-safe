import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sgpwmobile/utils/auto_hide_password.dart';
import 'package:sgpwmobile/utils/secure_clipboard.dart';
import 'package:sgpwmobile/utils/status_colors.dart';
import 'package:sgpwmobile/utils/time_ago.dart';
import 'package:sgpwmobile/widgets/password_display.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('describeAge', () {
    final now = DateTime(2026, 12, 29, 12);

    test('uses minutes, hours and days', () {
      expect(describeAge(now.subtract(const Duration(seconds: 20)), now: now), 'just now');
      expect(describeAge(now.subtract(const Duration(minutes: 5)), now: now), '5 min ago');
      expect(describeAge(now.subtract(const Duration(hours: 2)), now: now), '2 h ago');
      expect(describeAge(now.subtract(const Duration(days: 1, hours: 3)), now: now), '1 day ago');
      expect(describeAge(now.subtract(const Duration(days: 3)), now: now), '3 days ago');
    });

    test('gives the date for a copy older than a week', () {
      expect(describeAge(DateTime(2026, 12, 1, 9), now: now), 'on 2026-12-01');
    });
  });

  group('SecureClipboard on Android', () {
    const channel = MethodChannel('com.example.sgpwmobile/clipboard');
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'clearIfUnchanged' ? true : null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    testWidgets('copies as sensitive and clears after 30 seconds', (tester) async {
      await SecureClipboard.copyPassword('s3cret!');
      await tester.pump();
      expect(calls.single.method, 'copySensitive');
      expect(calls.single.arguments, {'text': 's3cret!'});

      await tester.pump(const Duration(seconds: 29));
      expect(calls, hasLength(1));
      await tester.pump(const Duration(seconds: 2));
      expect(calls.last.method, 'clearIfUnchanged');
      expect(SecureClipboard.isPending, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a second copy restarts the timer', (tester) async {
      await SecureClipboard.copyPassword('first');
      await tester.pump(const Duration(seconds: 20));
      await SecureClipboard.copyPassword('second');
      await tester.pump(const Duration(seconds: 20));
      expect(calls.where((c) => c.method == 'clearIfUnchanged'), isEmpty);
      await tester.pump(const Duration(seconds: 11));
      expect(calls.where((c) => c.method == 'clearIfUnchanged'), hasLength(1));
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('clearNow clears at once, as at logout', (tester) async {
      await SecureClipboard.copyPassword('s3cret!');
      await tester.pump();
      await SecureClipboard.clearNow();
      await tester.pump();
      expect(calls.last.method, 'clearIfUnchanged');
      expect(SecureClipboard.isPending, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });

  group('SecureClipboard elsewhere', () {
    String? clipboard;

    setUp(() {
      clipboard = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        } else if (call.method == 'Clipboard.getData') {
          return {'text': clipboard};
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets('clears the password after 30 seconds', (tester) async {
      await SecureClipboard.copyPassword('s3cret!');
      await tester.pump();
      expect(clipboard, 's3cret!');
      await tester.pump(const Duration(seconds: 31));
      expect(clipboard, '');
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('leaves something copied later alone', (tester) async {
      await SecureClipboard.copyPassword('s3cret!');
      await tester.pump();
      clipboard = 'copied from another app';
      await tester.pump(const Duration(seconds: 31));
      expect(clipboard, 'copied from another app');
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  group('AutoHidePassword', () {
    testWidgets('hides a shown password after 30 seconds', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _RevealTester()));
      expect(find.text('hidden'), findsOneWidget);

      await tester.tap(find.byType(TextButton));
      await tester.pump();
      expect(find.text('shown'), findsOneWidget);

      await tester.pump(const Duration(seconds: 29));
      expect(find.text('shown'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('hidden'), findsOneWidget);
    });

    testWidgets('hides it when the app leaves the foreground', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: _RevealTester()));
      await tester.tap(find.byType(TextButton));
      await tester.pump();
      expect(find.text('shown'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('hidden'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });

    testWidgets('without a timeout it stays shown until the app leaves',
        (tester) async {
      await tester.pumpWidget(
          const MaterialApp(home: _RevealTester(hideAfter: null)));
      await tester.tap(find.byType(TextButton));
      await tester.pump(const Duration(minutes: 5));
      expect(find.text('shown'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(find.text('hidden'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  });

  group('Theme colours', () {
    testWidgets('password colours stay readable in the dark theme',
        (tester) async {
      late PasswordColors light;
      late PasswordColors dark;
      await tester.pumpWidget(Theme(
        data: ThemeData(brightness: Brightness.light),
        child: Builder(builder: (context) {
          light = PasswordColors.of(context);
          return const SizedBox();
        }),
      ));
      await tester.pumpWidget(Theme(
        data: ThemeData(
          colorScheme: ColorScheme.fromSeed(
              seedColor: Colors.blue, brightness: Brightness.dark),
        ),
        child: Builder(builder: (context) {
          dark = PasswordColors.of(context);
          return const SizedBox();
        }),
      ));
      expect(light.upper, Colors.black);
      expect(dark.upper.computeLuminance(), greaterThan(0.5));
    });

    testWidgets('status boxes differ between light and dark', (tester) async {
      final colors = <Brightness, StatusColors>{};
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(Theme(
          data: ThemeData(
            colorScheme: ColorScheme.fromSeed(
                seedColor: Colors.blue, brightness: brightness),
          ),
          child: Builder(builder: (context) {
            colors[brightness] = StatusColors.of(context, StatusKind.success);
            return const SizedBox();
          }),
        ));
      }
      final light = colors[Brightness.light]!;
      final dark = colors[Brightness.dark]!;
      expect(light.background.computeLuminance(),
          greaterThan(dark.background.computeLuminance()));
      expect(dark.foreground.computeLuminance(),
          greaterThan(dark.background.computeLuminance()));
    });
  });
}

class _RevealTester extends StatefulWidget {
  const _RevealTester({this.hideAfter = AutoHidePassword.revealFor});

  final Duration? hideAfter;

  @override
  State<_RevealTester> createState() => _RevealTesterState();
}

class _RevealTesterState extends State<_RevealTester> with AutoHidePassword {
  @override
  Duration? get autoHideAfter => widget.hideAfter;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(
          children: [
            Text(passwordShown ? 'shown' : 'hidden'),
            TextButton(onPressed: togglePasswordShown, child: const Text('toggle')),
          ],
        ),
      );
}
