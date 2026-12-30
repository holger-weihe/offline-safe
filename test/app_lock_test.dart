import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/services/app_lock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('idleExpired', () {
    final start = DateTime(2026, 1, 1, 12);
    test('not before the idle time', () {
      expect(
          AppLock.idleExpired(
              lastActivity: start, now: start.add(const Duration(minutes: 4, seconds: 59)), minutes: 5, held: false),
          isFalse);
    });
    test('once the idle time is reached', () {
      expect(
          AppLock.idleExpired(
              lastActivity: start, now: start.add(const Duration(minutes: 5)), minutes: 5, held: false),
          isTrue);
    });
    test('never while held', () {
      expect(
          AppLock.idleExpired(
              lastActivity: start, now: start.add(const Duration(hours: 1)), minutes: 5, held: true),
          isFalse);
    });
  });

  group('lockOnResume', () {
    test('short trips to the background do not lock', () {
      expect(AppLock.lockOnResume(inBackground: const Duration(seconds: 30), exempt: false), isFalse);
    });
    test('longer ones lock', () {
      expect(AppLock.lockOnResume(inBackground: const Duration(seconds: 31), exempt: false), isTrue);
    });
    test('the app\'s own pickers and browser login do not lock', () {
      expect(AppLock.lockOnResume(inBackground: const Duration(hours: 1), exempt: true), isFalse);
    });
  });

  group('away and busy', () {
    test('hold the idle time while running and release it after', () async {
      expect(AppLock.isHeld, isFalse);
      await AppLock.away(() async {
        expect(AppLock.isAway, isTrue);
        expect(AppLock.isHeld, isTrue);
      });
      await AppLock.busy(() async {
        expect(AppLock.isAway, isFalse);
        expect(AppLock.isHeld, isTrue);
      });
      expect(AppLock.isHeld, isFalse);
    });
    test('release the hold when the action fails', () async {
      await expectLater(AppLock.away<void>(() async => throw StateError('x')), throwsStateError);
      expect(AppLock.isHeld, isFalse);
    });
  });

  group('IdleLockStore', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('defaults to 5 minutes', () async {
      expect(await IdleLockStore().load('alice'), 5);
    });
    test('keeps each user\'s value', () async {
      final store = IdleLockStore();
      await store.save('alice', 12);
      expect(await store.load('alice'), 12);
      expect(await store.load('bob'), 5);
    });
    test('keeps values between 1 and 30 minutes', () async {
      final store = IdleLockStore();
      await store.save('alice', 0);
      expect(await store.load('alice'), 1);
      await store.save('alice', 99);
      expect(await store.load('alice'), 30);
    });
    test('falls back to the default on bad data', () async {
      FlutterSecureStorage.setMockInitialValues({'idle_lock_minutes_alice': 'x'});
      expect(await IdleLockStore().load('alice'), 5);
    });
  });
}
