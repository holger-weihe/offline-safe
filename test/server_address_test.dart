import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/utils/server_address.dart';

void main() {
  group('ServerAddress.normalize', () {
    test('keeps a bare host name or IP address', () {
      expect(ServerAddress.normalize('safeguard.example.com'), 'safeguard.example.com');
      expect(ServerAddress.normalize('192.168.178.50'), '192.168.178.50');
    });

    test('removes the https:// scheme and surrounding spaces', () {
      expect(ServerAddress.normalize('  https://safeguard.example.com  '), 'safeguard.example.com');
      expect(ServerAddress.normalize('HTTPS://Safeguard.Example.com'), 'safeguard.example.com');
    });

    test('changes http:// to https://', () {
      expect(ServerAddress.normalize('http://192.168.178.50'), '192.168.178.50');
    });

    test('drops a trailing slash, path, query and fragment', () {
      expect(ServerAddress.normalize('https://sg.example.com/'), 'sg.example.com');
      expect(ServerAddress.normalize('https://sg.example.com/RSTS/Login?x=1#top'), 'sg.example.com');
      expect(ServerAddress.normalize('sg.example.com/service/core/v4'), 'sg.example.com');
    });

    test('keeps a port other than 443', () {
      expect(ServerAddress.normalize('https://sg.example.com:8443/'), 'sg.example.com:8443');
      expect(ServerAddress.normalize('sg.example.com:443'), 'sg.example.com');
    });

    test('keeps IPv6 addresses in brackets', () {
      expect(ServerAddress.normalize('https://[fe80::1]/'), '[fe80::1]');
      expect(ServerAddress.normalize('[fe80::1]:8443'), '[fe80::1]:8443');
    });

    test('refuses empty input, spaces and other schemes', () {
      expect(() => ServerAddress.normalize('   '), throwsFormatException);
      expect(() => ServerAddress.normalize('sg example.com'), throwsFormatException);
      expect(() => ServerAddress.normalize('ftp://sg.example.com'), throwsFormatException);
      expect(() => ServerAddress.normalize('https://'), throwsFormatException);
    });

    test('refuses invalid host names, ports and user info', () {
      expect(() => ServerAddress.normalize('sg_example.com'), throwsFormatException);
      expect(() => ServerAddress.normalize('-sg.example.com'), throwsFormatException);
      expect(() => ServerAddress.normalize('sg..example.com'), throwsFormatException);
      expect(() => ServerAddress.normalize('sg.example.com:0'), throwsFormatException);
      expect(() => ServerAddress.normalize('sg.example.com:70000'), throwsFormatException);
      expect(() => ServerAddress.normalize('sg.example.com:'), throwsFormatException);
      expect(() => ServerAddress.normalize('https://admin:pw@sg.example.com'), throwsFormatException);
    });
  });

  test('validate returns a message only for bad input', () {
    expect(ServerAddress.validate('sg.example.com'), isNull);
    expect(ServerAddress.validate('ftp://sg.example.com'), contains('https://'));
  });
}
