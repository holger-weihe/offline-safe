import 'package:flutter_test/flutter_test.dart';
import 'package:sgpwmobile/screens/setup_screen.dart';

void main() {
  // What an appliance returns for /service/core/v4/AuthenticationProviders
  final appliance = <Map<String, dynamic>>[
    {'Name': 'Certificate', 'RstsProviderId': 'certificate', 'RstsProviderScope': 'rsts:sts:primaryproviderid:certificate'},
    {'Name': 'Local', 'RstsProviderId': 'local', 'RstsProviderScope': 'rsts:sts:primaryproviderid:local'},
    {'Name': 'Starling', 'RstsProviderId': 'starling', 'RstsProviderScope': 'rsts:sts:primaryproviderid:starling'},
  ];
  // The built-in entry offered while the appliance cannot be reached
  final builtInLocal = <String, dynamic>{'Name': 'local', 'RstsProviderScope': 'rsts:sts:primaryproviderid:local'};

  group('matchAuthProvider', () {
    test('keeps the same name', () {
      expect(matchAuthProvider(appliance, 'Starling', null, null)?['Name'], 'Starling');
    });

    test('maps the built-in "local" entry to the appliance\'s "Local"', () {
      expect(matchAuthProvider(appliance, 'local', builtInLocal, null)?['Name'], 'Local');
    });

    test('matches by the saved provider id', () {
      final renamed = [
        {'Name': 'Company AD', 'RstsProviderId': 'ad-1'},
      ];
      expect(matchAuthProvider(renamed, 'Old AD name', null, 'AD-1')?['Name'], 'Company AD');
    });

    test('matches the name ignoring case when there is no id', () {
      expect(matchAuthProvider(appliance, 'STARLING', null, null)?['Name'], 'Starling');
    });

    test('returns null when the provider is not in the list', () {
      expect(matchAuthProvider(appliance, 'Radius', {'Name': 'Radius', 'RstsProviderId': 'radius'}, null), isNull);
    });
  });
}
