import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/utils/password_generator.dart';

void main() {
  group('PasswordGenerator', () {
    test('produces the requested length across the slider range', () {
      for (final length in [3, 4, 20, 128, 255]) {
        expect(PasswordGenerator.generate(length).length, length);
      }
    });

    test('rejects lengths outside 3 to 255', () {
      expect(() => PasswordGenerator.generate(2), throwsArgumentError);
      expect(() => PasswordGenerator.generate(256), throwsArgumentError);
    });

    test('uses printable ASCII only, without spaces', () {
      final pw = PasswordGenerator.generate(255);
      for (final unit in pw.codeUnits) {
        expect(unit, inInclusiveRange(0x21, 0x7E));
      }
    });

    test('contains every character class from 4 characters up', () {
      final rng = Random(42);
      for (var i = 0; i < 200; i++) {
        final pw = PasswordGenerator.generate(4, random: rng);
        expect(pw, matches(RegExp('[A-Z]')));
        expect(pw, matches(RegExp('[a-z]')));
        expect(pw, matches(RegExp('[0-9]')));
        expect(pw.split('').any(PasswordGenerator.special.contains), isTrue);
      }
    });

    test('the special characters are all ASCII punctuation', () {
      expect(PasswordGenerator.special.length, 32);
      expect(PasswordGenerator.all.length, 94);
      expect(PasswordGenerator.all.split('').toSet().length, 94);
    });

    test('two passwords differ', () {
      expect(PasswordGenerator.generate(20), isNot(PasswordGenerator.generate(20)));
    });

    test('without numbers and symbols uses letters only', () {
      final pw = PasswordGenerator.generate(255, numbers: false, symbols: false);
      expect(pw, matches(RegExp(r'^[A-Za-z]+$')));
      expect(pw, matches(RegExp('[A-Z]')));
      expect(pw, matches(RegExp('[a-z]')));
    });

    test('numbers without symbols', () {
      final rng = Random(7);
      for (var i = 0; i < 100; i++) {
        final pw = PasswordGenerator.generate(3, symbols: false, random: rng);
        expect(pw, matches(RegExp(r'^[A-Za-z0-9]{3}$')));
        expect(pw, matches(RegExp('[0-9]')));
      }
    });

    test('symbols without numbers', () {
      final rng = Random(9);
      for (var i = 0; i < 100; i++) {
        final pw = PasswordGenerator.generate(3, numbers: false, random: rng);
        expect(pw, isNot(matches(RegExp('[0-9]'))));
        expect(pw.split('').any(PasswordGenerator.special.contains), isTrue);
      }
    });
  });
}
