import 'dart:math';

/// Random passwords for vault entries.
///
/// Characters come from printable ASCII without the space (`!` to `~`):
/// upper and lower case letters, digits and punctuation, with no
/// language-specific characters such as umlauts, so every keyboard and
/// target system can take them.
class PasswordGenerator {
  static const int minLength = 3;
  static const int maxLength = 255;
  static const int defaultLength = 20;

  static const String upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static const String lower = 'abcdefghijklmnopqrstuvwxyz';
  static const String digits = '0123456789';
  static const String special = r'!"#$%&' "'" r'()*+,-./:;<=>?@[\]^_`{|}~';
  static const String all = upper + lower + digits + special;

  /// A password of [length] characters ([minLength] to [maxLength]).
  ///
  /// Uses a cryptographically secure random source unless [random] is given
  /// (for tests). From 4 characters up it holds at least one upper case
  /// letter, lower case letter, digit and special character, at random
  /// positions; the other characters are drawn from all of them.
  static String generate(int length, {Random? random}) {
    if (length < minLength || length > maxLength) {
      throw ArgumentError.value(length, 'length', 'must be $minLength to $maxLength');
    }
    final rng = random ?? Random.secure();
    String pick(String chars) => chars[rng.nextInt(chars.length)];

    final chars = <String>[];
    if (length >= 4) {
      chars.addAll([pick(upper), pick(lower), pick(digits), pick(special)]);
    }
    while (chars.length < length) {
      chars.add(pick(all));
    }
    chars.shuffle(rng);
    return chars.join();
  }
}
