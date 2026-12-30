/// Checks and normalizes the Safeguard server address typed in Setup.
///
/// The app stores the address as `host` or `host:port` and always talks to
/// the appliance over HTTPS. Users may type a bare host name or a full URL;
/// both end up in the same stored form.
class ServerAddress {
  ServerAddress._();

  static final RegExp _hostLabel = RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?$');

  /// Returns the address to store (`host` or `host:port`), or throws
  /// [FormatException] with a message for the user.
  ///
  /// - Surrounding spaces are removed.
  /// - `https://` is accepted, `http://` is changed to `https://` (Safeguard
  ///   is only reachable over HTTPS), any other scheme is refused.
  /// - Without a scheme, `https://` is assumed.
  /// - A path, query or fragment (for example a pasted login page URL) and a
  ///   trailing slash are dropped. User names or passwords in the URL are
  ///   refused.
  /// - The host is lower-cased; port 443 is dropped because it is the default.
  static String normalize(String input) {
    var text = input.trim();
    if (text.isEmpty) {
      throw const FormatException('Please enter a server address');
    }
    if (text.contains(RegExp(r'\s'))) {
      throw const FormatException('The server address must not contain spaces');
    }

    final schemeMatch = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*)://').firstMatch(text);
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      if (scheme != 'https' && scheme != 'http') {
        throw FormatException(
            'Only https:// addresses are supported, not $scheme://');
      }
      text = text.substring(schemeMatch.end);
    }

    final Uri uri;
    try {
      uri = Uri.parse('https://$text');
    } on FormatException {
      throw const FormatException('This is not a valid server address');
    }

    if (uri.userInfo.isNotEmpty) {
      throw const FormatException(
          'Do not put a user name or password in the server address');
    }

    final host = uri.host.toLowerCase();
    if (host.isEmpty) {
      throw const FormatException('Please enter a server address');
    }

    final isIpv6 = host.contains(':');
    if (!isIpv6) {
      final labels = host.split('.');
      if (labels.any((l) => !_hostLabel.hasMatch(l))) {
        throw const FormatException('This is not a valid server address');
      }
    }

    final portText = RegExp(r'^[^/?#]*\]?:(\d*)(?:[/?#]|$)')
        .firstMatch(text.startsWith('[') ? text.substring(text.indexOf(']') + 1) : text)
        ?.group(1);
    String portPart = '';
    if (portText != null) {
      final port = int.tryParse(portText);
      if (port == null || port < 1 || port > 65535) {
        throw const FormatException('The port must be a number from 1 to 65535');
      }
      if (port != 443) portPart = ':$port';
    }

    return '${isIpv6 ? '[$host]' : host}$portPart';
  }

  /// Like [normalize], but returns null instead of throwing.
  static String? tryNormalize(String input) {
    try {
      return normalize(input);
    } on FormatException {
      return null;
    }
  }

  /// The message [normalize] would throw, or null when the address is fine.
  static String? validate(String input) {
    try {
      normalize(input);
      return null;
    } on FormatException catch (e) {
      return e.message;
    }
  }
}
