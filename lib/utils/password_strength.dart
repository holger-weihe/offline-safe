import 'dart:math';

/// How hard a password is to guess, as shown under the password field.
enum PasswordStrengthLevel { weak, fair, strong, veryStrong }

/// A rough strength estimate: the password's length times the bits per
/// character of the kinds of characters it uses (upper case, lower case,
/// digits, symbols, others). It does not know dictionary words or common
/// passwords, so it is a guide, not a guarantee.
class PasswordStrength {
  /// Estimated bits of entropy.
  final double bits;

  const PasswordStrength._(this.bits);

  factory PasswordStrength.of(String password) {
    if (password.isEmpty) return const PasswordStrength._(0);
    var upper = false, lower = false, digit = false, symbol = false, other = false;
    for (final rune in password.runes) {
      if (rune >= 0x41 && rune <= 0x5A) {
        upper = true;
      } else if (rune >= 0x61 && rune <= 0x7A) {
        lower = true;
      } else if (rune >= 0x30 && rune <= 0x39) {
        digit = true;
      } else if (rune >= 0x21 && rune <= 0x7E) {
        symbol = true;
      } else {
        other = true;
      }
    }
    final pool = (upper ? 26 : 0) +
        (lower ? 26 : 0) +
        (digit ? 10 : 0) +
        (symbol ? 32 : 0) +
        (other ? 100 : 0);
    // Repeating one character adds next to nothing.
    final distinct = password.runes.toSet().length;
    final length = distinct == 1 ? 1 : password.runes.length;
    return PasswordStrength._(length * log(pool) / ln2);
  }

  PasswordStrengthLevel get level {
    if (bits < 40) return PasswordStrengthLevel.weak;
    if (bits < 60) return PasswordStrengthLevel.fair;
    if (bits < 100) return PasswordStrengthLevel.strong;
    return PasswordStrengthLevel.veryStrong;
  }

  /// 0 to 1, for a progress bar; full from 128 bits.
  double get fraction => (bits / 128).clamp(0.0, 1.0);

  String get label => switch (level) {
        PasswordStrengthLevel.weak => 'Weak',
        PasswordStrengthLevel.fair => 'Fair',
        PasswordStrengthLevel.strong => 'Strong',
        PasswordStrengthLevel.veryStrong => 'Very strong',
      };
}
