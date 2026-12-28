import 'dart:math';

/// Random passwords for vault entries.
///
/// Characters come from printable ASCII without the space (`!` to `~`):
/// upper and lower case letters, and optionally digits and punctuation
/// ("symbols"), with no language-specific characters such as umlauts, so
/// every keyboard and target system can take them.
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
  /// Letters are always used; [numbers] and [symbols] add digits and
  /// punctuation. Uses a cryptographically secure random source unless
  /// [random] is given (for tests). When the password is long enough it
  /// holds at least one character of each chosen kind, at random positions;
  /// the other characters are drawn from all chosen kinds.
  static String generate(
    int length, {
    bool numbers = true,
    bool symbols = true,
    Random? random,
  }) {
    if (length < minLength || length > maxLength) {
      throw ArgumentError.value(length, 'length', 'must be $minLength to $maxLength');
    }
    final rng = random ?? Random.secure();
    String pick(String chars) => chars[rng.nextInt(chars.length)];

    final classes = [upper, lower, if (numbers) digits, if (symbols) special];
    final pool = classes.join();

    final chars = <String>[];
    if (length >= classes.length) {
      chars.addAll(classes.map(pick));
    }
    while (chars.length < length) {
      chars.add(pick(pool));
    }
    chars.shuffle(rng);
    return chars.join();
  }
}
