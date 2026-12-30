import 'package:material_ui/material_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'dart:io';
import 'dart:async';
import 'dart:typed_data';
import '../models/safeguard_config.dart';
import '../models/user.dart';
import '../models/auth_token.dart';
import '../services/certificate_service.dart';
import '../services/configuration_manager.dart';
import '../services/login_errors.dart';
import '../services/safeguard_service.dart';
import '../services/tls_trust.dart';
import '../services/app_lock.dart';
import 'package:sgpwmobile/utils/app_log.dart';
import 'package:sgpwmobile/utils/server_address.dart';
import 'package:sgpwmobile/utils/login_browser.dart';
import '../widgets/safeguard_password_dialog.dart';
import '../utils/status_colors.dart';

class SetupScreen extends StatefulWidget {
  final ConfigurationManager configManager;
  final VoidCallback onConfigSaved;

  /// Called when the user chooses to discard this Setup instead of
  /// finishing a login method. The parent leaves Setup and drops the
  /// unsaved changes (or the new vault).
  final VoidCallback? onDiscard;
  final ValueChanged<AuthToken?>? onSessionToken; // Callback to pass token to parent
  final String? currentUsername;
  final User? currentUser;
  final ValueChanged<int>? onNavigateToScreen;
  final VoidCallback? onLogout;
  final SafeguardService? safeguardService;
  final bool isStandalone;

  const SetupScreen({
    super.key,
    required this.configManager,
    required this.onConfigSaved,
    this.onDiscard,
    this.onSessionToken,
    this.currentUsername,
    this.currentUser,
    this.onNavigateToScreen,
    this.onLogout,
    this.safeguardService,
    this.isStandalone = true,
  });

  @override
  State<SetupScreen> createState() => SetupScreenState();
}

class SetupScreenState extends State<SetupScreen> {
  /// Saves the Setup as the Save Configuration button does. Returns false
  /// if it could not be saved; the reason is shown on the screen.
  Future<bool> save() => _saveConfiguration();

  final _serverAddressController = TextEditingController();
  final _addressFocus = FocusNode();
  final _passwordLoginUsernameController = TextEditingController();
  final _passwordLoginPasswordController = TextEditingController();
  
  String? _certificateContent;
  String? _privateKeyContent;
  bool _isLoading = false;
  // Set while a browser login waits for its result; completing it cancels
  // the login.
  Completer<void>? _browserLoginCancel;
  String? _errorMessage;
  // True after a failed password test login, until the user changes the
  // provider, username or password or tests again.
  bool _passwordLoginTestFailed = false;
  Timer? _providerDebounceTimer;
  
  // Password login related
  List<Map<String, dynamic>> _authenticationProviders = [];
  String? _selectedAuthProvider;
  Map<String, dynamic>? _selectedProviderData;
  // RSTS provider ID saved with the restored provider, used until the
  // provider list has been fetched from the server again.
  String? _savedRstsProviderId;
  // Log in to Safeguard in a browser (authorization code with PKCE)
  bool _browserLogin = false;
  AuthToken? _currentAuthToken;

  // Server TLS certificate trust
  String? _pinnedCertSha256; // Fingerprint the user explicitly trusted
  String? _pinnedForAddress; // Server address the pin belongs to
  String? _lastCheckedAddress; // Address _serverCertInfo was fetched for
  ServerCertificateInfo? _serverCertInfo;
  bool _checkingCertificate = false;
  String? _certificateCheckError;
  String? _addressError; // Shown under the address field while typing

  @override
  void initState() {
    super.initState();
    
    if (widget.configManager.hasConfig) {
      final config = widget.configManager.config!;
      // Older versions may have stored a scheme or a trailing slash.
      final cleanedAddress =
          ServerAddress.tryNormalize(config.serverAddress) ?? config.serverAddress;
      _serverAddressController.text = cleanedAddress;
      _pinnedCertSha256 = config.pinnedCertSha256;
      _pinnedForAddress = cleanedAddress;
      _browserLogin = config.browserLogin;

      // Load saved password authentication credentials
      if (config.authenticationProviderName != null) {
        _selectedAuthProvider = config.authenticationProviderName;
        _savedRstsProviderId = config.authenticationRstsProviderId;
      }
      if (config.authenticationUsername != null) {
        _passwordLoginUsernameController.text = config.authenticationUsername!;
      }
    }
    
    // Listen for server address changes and reload providers
    _serverAddressController.addListener(() {
      appLog('[SETUP] Server address changed: ${_serverAddressController.text}');
      
      // Check the address while typing; a scheme like https:// is allowed and
      // is handled by ServerAddress.normalize.
      final text = _serverAddressController.text;
      // No error while the text is still empty or a partly typed scheme.
      final typed = text.trim().toLowerCase();
      final partialScheme =
          'https://'.startsWith(typed) || 'http://'.startsWith(typed);
      final addressError = partialScheme ? null : ServerAddress.validate(text);
      if (addressError != _addressError) {
        setState(() => _addressError = addressError);
      }

      // Certificate details belong to the address they were fetched for.
      // A pin is kept but only applies while the address matches it (see
      // _activePin), so typing or pasting the same server keeps it.
      final address = _normalizedAddress;
      setState(() {
        if (address != _lastCheckedAddress) {
          _serverCertInfo = null;
          _certificateCheckError = null;
        }
      });

      // Debounce: cancel previous timer and start a new one
      _providerDebounceTimer?.cancel();
      _providerDebounceTimer = Timer(const Duration(milliseconds: 500), () {
        if (_normalizedAddress != null && !_isLoading) {
          appLog('[SETUP] Triggering provider load after debounce');
          _loadAuthenticationProviders();
        }
      });
    });
    
    _loadCertificatesAndKeys();
    _loadAuthenticationProviders();
  }

  @override
  void dispose() {
    _providerDebounceTimer?.cancel();
    _serverAddressController.dispose();
    _addressFocus.dispose();
    _passwordLoginUsernameController.dispose();
    _passwordLoginPasswordController.dispose();
    super.dispose();
  }

  /// The typed server address as stored and used (`host` or `host:port`),
  /// or null when it is empty or not valid.
  String? get _normalizedAddress =>
      ServerAddress.tryNormalize(_serverAddressController.text);

  /// The pinned fingerprint if it belongs to the address now typed.
  String? get _activePin =>
      _pinnedCertSha256 != null && _normalizedAddress == _pinnedForAddress
          ? _pinnedCertSha256
          : null;

  /// The normalized address, or null after showing why it is not valid.
  String? _requireAddress() {
    try {
      return ServerAddress.normalize(_serverAddressController.text);
    } on FormatException catch (e) {
      setState(() {
        _errorMessage = e.message;
        _addressError = e.message;
      });
      return null;
    }
  }

  Future<void> _loadCertificatesAndKeys() async {
    if (widget.currentUsername == null) return;
    
    try {
      final certService = CertificateService();
      
      final cert = await certService.getCertificate(username: widget.currentUsername);
      final key = await certService.getPrivateKey(username: widget.currentUsername);
      
      if (mounted) {
        setState(() {
          _certificateContent = cert;
          _privateKeyContent = key;
        });
        appLog('Loaded certificate and key from storage for ${widget.currentUsername}');
      }
    } catch (e) {
      appLog('Error loading certificates: $e');
    }
  }

  /// The token from the last test login or browser login in Setup
  AuthToken? getCurrentAuthToken() => _currentAuthToken;

  /// Pick the client certificate: a PFX/PKCS#12 file (certificate and key in
  /// one file), or a PEM file, which may also contain the private key.
  Future<void> _pickCertificate() async {
    try {
      final result = await AppLock.away(() => FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: [...CertificateService.pkcs12Extensions, 'pem', 'crt', 'cer'],
      ));

      if (result != null && result.files.isNotEmpty) {
        final file = result.files.first;

        if (CertificateService.isPkcs12FileName(file.name)) {
          await _importPkcs12File(file.name, await File(file.path!).readAsBytes());
          return;
        }

        final content = await File(file.path!).readAsString();
        final certificate = CertificateService.extractPemCertificate(content);
        if (certificate == null) {
          setState(() {
            _errorMessage = 'Invalid certificate format. Select a PFX/P12 file or a PEM certificate.';
          });
          return;
        }
        final privateKey = CertificateService.extractPemPrivateKey(content);

        setState(() {
          _certificateContent = certificate;
          if (privateKey != null) _privateKeyContent = privateKey;
          _errorMessage = null;
        });
      }
    } catch (e) {
      setState(() {
        _errorMessage = 'Failed to read certificate: $e';
      });
    }
  }

  /// Ask for the PFX file's password and convert the file into the PEM
  /// certificate and private key. A wrong password asks again.
  Future<void> _importPkcs12File(String fileName, Uint8List data) async {
    String? hint;
    while (mounted) {
      final password = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => SafeguardPasswordDialog(
          username: '',
          title: 'Certificate file password',
          message: hint ?? 'Enter the password for $fileName. Leave it empty if the file has none.',
          submitLabel: 'Import',
          allowEmpty: true,
        ),
      );
      if (password == null) return; // cancelled

      setState(() => _isLoading = true);
      try {
        final imported = await CertificateService.importPkcs12(data, password);
        if (!mounted) return;
        setState(() {
          _certificateContent = imported.certificate;
          _privateKeyContent = imported.privateKey;
          _errorMessage = null;
          _isLoading = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Certificate and private key loaded from $fileName')),
        );
        return;
      } on CertificateImportException catch (e) {
        if (!mounted) return;
        setState(() => _isLoading = false);
        if (e.wrongPassword) {
          hint = 'The password for $fileName is wrong. Try again.';
          continue;
        }
        setState(() => _errorMessage = e.message);
        return;
      }
    }
  }

  Future<void> _pickPrivateKey() async {
    try {
      final result = await AppLock.away(() => FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pem', 'key'],
      ));

      if (result != null && result.files.isNotEmpty) {
        final file = result.files.first;
        final content = await File(file.path!).readAsString();

        final privateKey = CertificateService.extractPemPrivateKey(content);
        if (privateKey == null) {
          setState(() {
            _errorMessage = 'Invalid private key format. Expected PEM format.';
          });
          return;
        }

        setState(() {
          _privateKeyContent = privateKey;
          _errorMessage = null;
        });
      }
    } catch (e) {
      setState(() {
        _errorMessage = 'Failed to read private key: $e';
      });
    }
  }

  Future<void> _removeCertificates() async {
    try {
      final certificateService = CertificateService();
      await certificateService.deleteCertificates(username: widget.currentUsername);
      
      if (mounted) {
        setState(() {
          _certificateContent = null;
          _privateKeyContent = null;
          _errorMessage = null;
        });
        
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Certificates removed successfully'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      setState(() {
        _errorMessage = 'Failed to remove certificates: $e';
      });
    }
  }

  Future<void> _clearConfiguration() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Clear Configuration?'),
        content: const Text(
          'This will remove all setup data including:\n'
          '• Safeguard Server Address\n'
          '• Certificates and Private Keys\n'
          '• Password Login Credentials\n\n'
          'Are you sure you want to continue?'
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Clear', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      setState(() => _isLoading = true);

      final certificateService = CertificateService();
      
      // Remove certificates
      await certificateService.deleteCertificates(username: widget.currentUsername);
      
      // Clear configuration
      await widget.configManager.deleteConfig(username: widget.currentUsername);

      if (mounted) {
        setState(() {
          _serverAddressController.clear();
          _certificateContent = null;
          _privateKeyContent = null;
          _passwordLoginUsernameController.clear();
          _passwordLoginPasswordController.clear();
          _selectedAuthProvider = null;
          _selectedProviderData = null;
          _currentAuthToken = null;
          _savedRstsProviderId = null;
          _passwordLoginTestFailed = false;
          _browserLogin = false;
          // Clear the session token from SafeguardService too
          if (widget.safeguardService != null) {
            widget.safeguardService!.setSessionToken(null);
          }
          // Also clear from parent via callback
          if (widget.onSessionToken != null) {
            widget.onSessionToken!(null);
          }
          _errorMessage = null;
          _isLoading = false;
        });

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Configuration cleared successfully'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      setState(() {
        _errorMessage = 'Failed to clear configuration: $e';
        _isLoading = false;
      });
    }
  }

  Future<bool> _saveConfiguration() async {
    // Everything that is missing (address, login method) is listed in one
    // dialog instead of as errors on the screen.
    String? normalized;
    String? addressProblem;
    try {
      normalized = ServerAddress.normalize(_serverAddressController.text);
    } on FormatException catch (e) {
      addressProblem = e.message;
    }
    final problems = [
      if (addressProblem != null) 'Server address: $addressProblem',
      ..._loginProblems(),
    ];
    if (problems.isNotEmpty) {
      setState(() {
        _errorMessage = null;
        _addressError = null;
      });
      await _showIncompleteSetup(problems, focusAddress: addressProblem != null);
      return false;
    }
    final serverAddress = normalized!;

    setState(() => _isLoading = true);

    try {
      final certificateService = CertificateService();
      
      // Save certificate and key if provided (used for certificate login)
      if (_certificateContent != null && _privateKeyContent != null) {
        await certificateService.saveCertificateAndKey(
          certificate: _certificateContent!,
          privateKey: _privateKeyContent!,
          username: widget.currentUsername,
        );
      }

      // Save configuration. The password-login password is never saved: it is
      // asked for at login and only the resulting token is kept in memory.
      // No provider selected (certificate login only): save no provider ID.
      // Provider restored from the saved config but the list not fetched yet:
      // keep the ID that was saved with it.
      String? rstsProviderId;
      if (_selectedAuthProvider != null) {
        rstsProviderId = _selectedProviderData != null
            ? (_selectedProviderData!['RstsProviderId'] as String? ?? _selectedAuthProvider)
            : (_savedRstsProviderId ?? _selectedAuthProvider);
      }
      final config = SafeguardConfig(
        serverAddress: serverAddress,
        certificateKey: 'safeguard_certificate',
        privateKeyKey: 'safeguard_private_key',
        authenticationProviderName: _selectedAuthProvider,
        authenticationRstsProviderId: rstsProviderId,
        authenticationUsername: _passwordLoginUsernameController.text.isNotEmpty ? _passwordLoginUsernameController.text : null,
        pinnedCertSha256: _activePin,
        browserLogin: _browserLogin,
      );

      await widget.configManager.saveConfig(config, username: widget.currentUsername);

      // Show the address as stored, e.g. "HTTP://sg.example.com/RSTS/Login"
      // becomes "sg.example.com". The pin still applies: same address.
      if (_serverAddressController.text != serverAddress) {
        _serverAddressController.text = serverAddress;
      }

      setState(() {
        _errorMessage = null;
        _isLoading = false;
      });

      // Show success message
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Configuration saved successfully!'),
            duration: Duration(seconds: 2),
          ),
        );
      }

      widget.onConfigSaved();
      return true;
    } catch (e) {
      setState(() {
        _errorMessage = 'Failed to save configuration: $e';
        _isLoading = false;
      });
      return false;
    }
  }

  Future<void> _loadAuthenticationProviders() async {
    try {
      appLog('[PROVIDERS] Starting provider load...');
      // Start with default providers
      List<Map<String, dynamic>> providers = [
        {'Name': 'local', 'RstsProviderScope': 'rsts:sts:primaryproviderid:local'},
      ];
      // Set only when the list really came from the appliance. With the
      // fallback list, a saved provider that is not in it is kept, not
      // dropped: the appliance may just not be reachable or trusted yet.
      var providersFromAppliance = false;

      // Try to load additional providers from the appliance if server address is available
      final serverAddress = _normalizedAddress;
      if (serverAddress != null) {
        try {
          final url = 'https://$serverAddress/service/core/v4/AuthenticationProviders?count=false&orderby=Name';
          appLog('[PROVIDERS] Making request to: $url');

          // Verified TLS: system trust store, or the certificate pinned below
          final dio = TlsTrust.createDio(
            pinnedSha256: _activePin,
            timeout: const Duration(seconds: 5),
          );

          appLog('[PROVIDERS] Sending GET request...');
          final response = await dio.get(url);
          appLog('[PROVIDERS] Response status code: ${response.statusCode}');
          appLog('[PROVIDERS] Response data type: ${response.data.runtimeType}');
          appLog('[PROVIDERS] Response data: ${response.data}');

          if (response.statusCode == 200) {
            dynamic data = response.data;
            List<Map<String, dynamic>> loadedProviders = [];
            
            // Handle OData response format with $values property
            if (data is List) {
              appLog('[PROVIDERS] Response is a List');
              loadedProviders = List<Map<String, dynamic>>.from(data);
            } else if (data is Map && data.containsKey('\$values')) {
              appLog('[PROVIDERS] Response is a Map with \$values property');
              loadedProviders = List<Map<String, dynamic>>.from(data['\$values']);
            } else if (data is Map) {
              appLog('[PROVIDERS] Response is a Map without \$values');
              loadedProviders = [Map<String, dynamic>.from(data)];
            } else {
              appLog('[PROVIDERS] Response is of unexpected type: ${data.runtimeType}');
            }
            
            appLog('[PROVIDERS] Parsed ${loadedProviders.length} providers');
            if (loadedProviders.isNotEmpty) {
              providers = loadedProviders;
              providersFromAppliance = true;
              appLog('[PROVIDERS] ✓ Loaded ${providers.length} providers from appliance: ${providers.map((p) => p['Name']).toList()}');
            } else {
              appLog('[PROVIDERS] No providers parsed from response');
            }
          } else {
            appLog('[PROVIDERS] ✗ API returned status ${response.statusCode}: ${response.data}');
          }
        } catch (e, stackTrace) {
          appLog('[PROVIDERS] ✗ Failed to load from appliance: $e');
          appLog('[PROVIDERS] Stack trace: $stackTrace');
          // Continue with default providers
        }
      } else {
        appLog('[PROVIDERS] Server address is empty, using defaults');
      }
      
      if (mounted) {
        if (!providersFromAppliance &&
            _selectedAuthProvider != null &&
            !providers.any((p) => p['Name'] == _selectedAuthProvider)) {
          appLog('[PROVIDERS] Keeping saved provider $_selectedAuthProvider (list not loaded from appliance)');
          providers = [
            ...providers,
            {
              'Name': _selectedAuthProvider,
              if (_savedRstsProviderId != null) 'RstsProviderId': _savedRstsProviderId,
            },
          ];
        }
        // Keep the selection when the list changes, e.g. from the built-in
        // "local" entry to the appliance's "Local" after trusting its
        // certificate: match by provider id, then by name ignoring case.
        final previous = _selectedAuthProvider;
        final match = previous == null
            ? null
            : matchAuthProvider(providers, previous, _selectedProviderData, _savedRstsProviderId);
        setState(() {
          _authenticationProviders = providers;
          appLog('[PROVIDERS] Updated UI with ${_authenticationProviders.length} providers');
          if (previous != null && match == null) {
            _selectedAuthProvider = null;
            _selectedProviderData = null;
          } else if (match != null) {
            _selectedAuthProvider = match['Name'] as String?;
            _selectedProviderData = match;
          }
          _errorMessage = null;
        });
        if (previous != null && match == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'The authentication provider "$previous" is not on this appliance. '
                'Choose one under Password Login.',
              ),
              duration: const Duration(seconds: 5),
            ),
          );
        }
      }
    } catch (e) {
      appLog('[PROVIDERS] ✗ Unexpected error in _loadAuthenticationProviders: $e');
      if (mounted) {
        setState(() {
          _errorMessage = 'Failed to load authentication providers: ${e.toString()}';
        });
      }
    }
  }

  Future<void> _testConnection() async {
    if (_selectedAuthProvider == null || _selectedProviderData == null || _passwordLoginUsernameController.text.isEmpty || _passwordLoginPasswordController.text.isEmpty) {
      setState(() {
        _errorMessage = 'Please select a provider and enter username/password';
      });
      return;
    }

    final serverAddress = _requireAddress();
    if (serverAddress == null) return;

    setState(() {
      _isLoading = true;
      _passwordLoginTestFailed = false;
    });

    try {
      final username = _passwordLoginUsernameController.text;
      final password = _passwordLoginPasswordController.text;
      final providerName = _selectedAuthProvider!;
      final rstsProviderId = _selectedProviderData!['RstsProviderId'] as String? ?? providerName;

      appLog('[SETUP] Testing connection with provider: $providerName (RstsProviderId: $rstsProviderId)');

      // Create SafeguardService and test password authentication
      final safeguardService = SafeguardService(
        serverAddress: serverAddress,
        certificateService: CertificateService(),
        username: username,
        pinnedCertSha256: _activePin,
      );

      // Test authentication with provided credentials and RSTS provider ID
      final authToken = await safeguardService.authenticateWithPassword(
        providerName: providerName,
        rstsProviderId: rstsProviderId,
        username: username,
        password: password,
      );

      // Persist the API token in memory
      _currentAuthToken = authToken;
      appLog('[SETUP] ✓ API token persisted in memory for user: $username');
      
      // Pass the token to the main SafeguardService so the vault can use it
      if (widget.safeguardService != null) {
        widget.safeguardService!.setSessionToken(authToken);
        appLog('[SETUP] ✓ Password auth token passed to SafeguardService');
      }
      
      // Also pass token back to parent (main.dart) via callback so it can be preserved after service recreation
      if (widget.onSessionToken != null) {
        widget.onSessionToken!(authToken);
        appLog('[SETUP] ✓ Password auth token passed to parent via callback');
      }

      setState(() {
        _errorMessage = null;
        _isLoading = false;
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('✓ Successfully authenticated as $username'),
            duration: const Duration(seconds: 3),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      setState(() {
        _errorMessage = TlsTrust.isCertificateError(e)
            ? 'Test login failed: the server certificate is not trusted. '
                'Use "Check server certificate" to review and trust it.'
            : 'Test login failed: ${loginErrorMessage(e)}';
        _passwordLoginTestFailed = true;
        _isLoading = false;
      });
    }
  }

  /// Log in to Safeguard in a browser (authorization code with PKCE) and
  /// keep the token in memory, like the password login test.
  Future<void> _testBrowserLogin() async {
    final serverAddress = _requireAddress();
    if (serverAddress == null) return;

    final cancel = Completer<void>();
    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _browserLoginCancel = cancel;
    });

    try {
      final safeguardService = SafeguardService(
        serverAddress: serverAddress,
        certificateService: CertificateService(),
        username: widget.currentUsername,
        pinnedCertSha256: _activePin,
      );
      final rstsProviderId = _selectedProviderData?['RstsProviderId'] as String? ??
          _savedRstsProviderId;
      final loginHint = _passwordLoginUsernameController.text.trim();

      final authToken = await AppLock.away(() => safeguardService.authenticateWithBrowser(
        openBrowser: openLoginBrowser,
        closeBrowser: closeLoginBrowser,
        rstsProviderId: _selectedAuthProvider != null ? rstsProviderId : null,
        loginHint: loginHint.isNotEmpty ? loginHint : null,
        returnedToApp: loginBrowserReturns(),
        untilInForeground: appInForeground,
        cancel: cancel.future,
      ));

      _currentAuthToken = authToken;
      widget.safeguardService?.setSessionToken(authToken);
      widget.onSessionToken?.call(authToken);
      appLog('[SETUP] ✓ Browser login token kept in memory');

      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _browserLoginCancel = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('✓ Logged in to Safeguard in the browser'),
          duration: Duration(seconds: 3),
          backgroundColor: Colors.green,
        ),
      );
    } on LoginCancelledException {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _browserLoginCancel = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Browser login cancelled'),
          duration: Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = TlsTrust.isCertificateError(e)
            ? 'Browser login failed: the server certificate is not trusted. '
                'Use "Check server certificate" to review and trust it.'
            : 'Browser login failed: $e';
        _isLoading = false;
        _browserLoginCancel = null;
      });
    }
  }

  /// Stop waiting for a browser login, for example after the user closed the
  /// login page without finishing it.
  void _cancelBrowserLogin() {
    final cancel = _browserLoginCancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  /// Fetch the appliance's TLS certificate and show it to the user.
  /// With [pin], also offer to pin a certificate the device already trusts.
  Future<void> _checkServerCertificate({bool pin = false}) async {
    final address = ServerAddress.tryNormalize(_serverAddressController.text);
    if (address == null) {
      setState(() => _certificateCheckError =
          ServerAddress.validate(_serverAddressController.text));
      return;
    }

    setState(() {
      _checkingCertificate = true;
      _certificateCheckError = null;
    });

    try {
      final info = await TlsTrust.inspectServer(address);
      if (!mounted) return;
      setState(() {
        _serverCertInfo = info;
        _lastCheckedAddress = address;
        _checkingCertificate = false;
      });

      // An OS-trusted certificate needs no pin unless the user asks for one.
      if (!info.trustedBySystem || pin) {
        final alreadyPinned = _activePin != null &&
            TlsTrust.normalizeFingerprint(_activePin!) ==
                TlsTrust.normalizeFingerprint(info.sha256Fingerprint);
        if (!alreadyPinned) {
          await _confirmPinCertificate(info, address);
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checkingCertificate = false;
        _certificateCheckError = 'Could not connect to $address: $e';
      });
    }
  }

  Future<void> _confirmPinCertificate(ServerCertificateInfo info, String address) async {
    final changed = _activePin != null;
    final trust = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(changed
            ? 'Server certificate changed'
            : info.trustedBySystem
                ? 'Pin server certificate'
                : 'Untrusted server certificate'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                changed
                    ? 'The certificate presented by $address does not match the one you trusted before. '
                        'This can mean the appliance certificate was replaced - or that someone is intercepting the connection.'
                    : info.trustedBySystem
                        ? 'The certificate presented by $address is trusted by this device. '
                            'Pinning it means the app accepts only this certificate, so you '
                            'have to pin again when the appliance certificate is replaced.'
                        : 'The certificate presented by $address is not trusted by this device '
                            '(e.g. the appliance\'s self-signed default certificate).',
              ),
              const SizedBox(height: 12),
              const Text(
                'Only trust it if the SHA-256 fingerprint matches the one shown in the '
                'Safeguard appliance settings (Appliance Management > Certificates).',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              _certificateDetails(info),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(info.trustedBySystem ? 'Pin this certificate' : 'Trust this certificate'),
          ),
        ],
      ),
    );

    if (trust == true && mounted) {
      setState(() {
        _pinnedCertSha256 = info.sha256Fingerprint;
        _pinnedForAddress = address;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Certificate trusted. Save the configuration to keep it.'),
          duration: Duration(seconds: 3),
        ),
      );
      // Now that the server is reachable, refresh the provider list
      _loadAuthenticationProviders();
    }
  }

  Widget _certificateDetails(ServerCertificateInfo info) {
    String date(DateTime d) => d.toLocal().toString().split('.').first;
    return SelectableText(
      'Subject: ${info.subject}\n'
      'Issuer: ${info.issuer}\n'
      'Valid: ${date(info.validFrom)} - ${date(info.validUntil)}\n'
      'SHA-256:\n${info.sha256Fingerprint}',
      style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
    );
  }

  Widget _buildServerCertificateSection() {
    final colors = Theme.of(context).colorScheme;
    final pinned = _activePin != null;
    final info = _serverCertInfo;
    final canPin = pinned || _normalizedAddress != null;

    final String subtitle;
    if (pinned) {
      subtitle = 'Only this appliance certificate is accepted';
    } else if (info != null && info.trustedBySystem) {
      subtitle = 'Trusted by this device, so pinning is optional';
    } else {
      subtitle = 'Needed for a self-signed appliance certificate. '
          'Otherwise only certificates trusted by this device are accepted.';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: Icon(
            pinned ? Icons.push_pin : Icons.push_pin_outlined,
            color: pinned ? colors.primary : colors.onSurfaceVariant,
          ),
          title: const Text('Pin server certificate'),
          subtitle: Text(subtitle),
          value: pinned,
          onChanged: _checkingCertificate || !canPin
              ? null
              : (value) {
                  if (value) {
                    _checkServerCertificate(pin: true);
                  } else {
                    setState(() {
                      _pinnedCertSha256 = null;
                      _pinnedForAddress = null;
                    });
                  }
                },
        ),
        if (_certificateCheckError != null) ...[
          const SizedBox(height: 4),
          Text(_certificateCheckError!, style: TextStyle(color: colors.error, fontSize: 12)),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _checkingCertificate ? null : _checkServerCertificate,
            icon: _checkingCertificate
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.security),
            label: const Text('Check server certificate'),
          ),
        ),
      ],
    );
  }

  /// Main actions (Login, Save): the theme's primary colour.
  ButtonStyle _primaryButtonStyle() => FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 14),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      );

  /// Actions that remove data: the theme's error colour.
  ButtonStyle _destructiveButtonStyle(BuildContext context, {bool large = false}) {
    final colors = Theme.of(context).colorScheme;
    return FilledButton.styleFrom(
      backgroundColor: colors.error,
      foregroundColor: colors.onError,
      padding: large ? const EdgeInsets.symmetric(vertical: 14) : null,
      textStyle: large ? const TextStyle(fontSize: 16, fontWeight: FontWeight.w600) : null,
    );
  }

  Widget _buttonSpinner(BuildContext context) => SizedBox(
        height: 20,
        width: 20,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: Theme.of(context).colorScheme.onPrimary,
        ),
      );

  /// Whether at least one login method is fully set up: a certificate with
  /// its private key, a provider and username for Password Login, or
  /// Browser Login.
  bool get _hasLoginMethod =>
      (_certificateContent != null && _privateKeyContent != null) ||
      (_selectedAuthProvider != null &&
          _passwordLoginUsernameController.text.trim().isNotEmpty) ||
      _browserLogin;

  /// What is missing for logging in, one line each; empty when at least one
  /// login method is fully set up and nothing is half done in a way that
  /// would break it.
  List<String> _loginProblems() {
    final user = _passwordLoginUsernameController.text.trim();
    if (user.isNotEmpty && _selectedAuthProvider == null) {
      return [
        'Password Login: choose the authentication provider, or clear the username.',
      ];
    }
    if (_hasLoginMethod) return const [];
    return [
      'Login method: set up at least one of Certificate Login (a certificate '
          'with its private key), Password Login (an authentication provider '
          'and a username) or Browser Login.',
      if (_certificateContent != null && _privateKeyContent == null)
        'Certificate Login: the private key is missing.',
      if (_selectedAuthProvider != null && user.isEmpty)
        'Password Login: the username is missing.',
    ];
  }

  /// Lists everything that keeps the Setup from being saved, in one place,
  /// and lets the user finish it or discard it.
  Future<void> _showIncompleteSetup(List<String> problems, {required bool focusAddress}) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded),
        title: const Text('Setup is incomplete'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Before this Setup can be saved:'),
              const SizedBox(height: 12),
              for (final problem in problems)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('\u2022  '),
                      Expanded(child: Text(problem)),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          if (widget.onDiscard != null)
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'discard'),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(dialogContext).colorScheme.error,
              ),
              child: const Text('Discard'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, 'complete'),
            child: const Text('Complete Setup'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'discard') {
      widget.onDiscard?.call();
    } else if (focusAddress) {
      _addressFocus.requestFocus();
    }
  }

  /// What each login section holds, shown under its closed header.
  String get _certificateSummary {
    if (_certificateContent != null && _privateKeyContent != null) {
      return 'Certificate and private key loaded';
    }
    if (_certificateContent != null) return 'Private key missing';
    return 'Not set up';
  }

  String get _passwordSummary {
    if (_passwordLoginTestFailed) return 'Test login failed';
    final user = _passwordLoginUsernameController.text.trim();
    if (_selectedAuthProvider != null && user.isNotEmpty) {
      return '$user ($_selectedAuthProvider)';
    }
    return 'Not set up';
  }

  String get _browserSummary =>
      _browserLogin ? 'Used instead of the password prompt' : 'Off';

  @override
  Widget build(BuildContext context) {
    if (!widget.isStandalone) {
      // When used as part of main navigation, only render content without Scaffold
      return _buildContent();
    }
    
    return Scaffold(
      appBar: widget.isStandalone ? AppBar(
        title: const Text('Safeguard Setup'),
        elevation: 0,
      ) : null,
      body: _buildContent(),
    );
  }

  /// The settings scroll; the error and Save stay in a bar at the bottom, so
  /// a tap on Save is never taken as stopping a scroll. The bar steps aside
  /// while the keyboard is open.
  Widget _buildContent() {
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Column(
      children: [
        Expanded(child: _buildSettings()),
        if (!keyboardOpen) _buildSaveBar(),
      ],
    );
  }

  Widget _buildSaveBar() {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      elevation: 3,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_errorMessage != null) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 120),
                  child: SingleChildScrollView(
                    child: StatusBox.text(
                      kind: StatusKind.error,
                      icon: Icons.error,
                      text: _errorMessage!,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              FilledButton.icon(
                onPressed: _isLoading ? null : _saveConfiguration,
                icon: _isLoading ? _buttonSpinner(context) : const Icon(Icons.save),
                label: const Text('Save Configuration'),
                style: _primaryButtonStyle(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSettings() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          const Text(
            'Safeguard Server Address',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _serverAddressController,
            focusNode: _addressFocus,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: 'Enter server address (e.g., safeguard.example.com)',
              prefixIcon: const Icon(Icons.link),
              errorText: _addressError,
              errorMaxLines: 2,
            ),
          ),
          const SizedBox(height: 12),
          _buildServerCertificateSection(),
          const SizedBox(height: 24),
          ExpansionTile(
            title: Row(
              children: [
                if (_certificateContent != null && _privateKeyContent != null)
                  Icon(Icons.check_circle, color: StatusColors.of(context, StatusKind.success).accent, size: 20)
                else
                  Icon(Icons.info_outline, color: Theme.of(context).colorScheme.onSurfaceVariant, size: 20),
                const SizedBox(width: 12),
                const Text(
                  'Certificate Login',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            subtitle: Text(_certificateSummary),
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Certificate Upload',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Optional: client certificate for certificate login. '
                      'A PFX/P12 file holds the certificate and its private key in one file. '
                      'A PEM file may also contain the private key.',
                      style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 12),
                    StatusBox.text(
                      kind: _certificateContent != null ? StatusKind.success : StatusKind.neutral,
                      icon: _certificateContent != null ? Icons.check_circle : Icons.info_outline,
                      text: _certificateContent != null
                          ? 'Certificate loaded (\${_certificateContent!.length} bytes)'
                          : 'No certificate selected',
                      padding: const EdgeInsets.all(8),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      onPressed: _isLoading ? null : _pickCertificate,
                      icon: const Icon(Icons.upload_file),
                      label: const Text('Select Certificate (PFX or PEM)'),
                    ),
                    const SizedBox(height: 24),
                    const Text(
                      'Private Key Upload',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Only needed for a PEM certificate whose file does not contain the private key',
                      style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 12),
                    StatusBox.text(
                      kind: _privateKeyContent != null ? StatusKind.success : StatusKind.neutral,
                      icon: _privateKeyContent != null ? Icons.check_circle : Icons.info_outline,
                      text: _privateKeyContent != null
                          ? 'Private key loaded (\${_privateKeyContent!.length} bytes)'
                          : 'No private key selected',
                      padding: const EdgeInsets.all(8),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      onPressed: _isLoading ? null : _pickPrivateKey,
                      icon: const Icon(Icons.upload_file),
                      label: const Text('Select Private Key'),
                    ),
                    if (_certificateContent != null && _privateKeyContent != null) ...[
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        onPressed: _isLoading ? null : _removeCertificates,
                        icon: const Icon(Icons.delete),
                        label: const Text('Remove Certificates'),
                        style: _destructiveButtonStyle(context),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          ExpansionTile(
            title: Row(
              children: [
                if (_passwordLoginTestFailed)
                  Icon(Icons.error, color: Theme.of(context).colorScheme.error, size: 20)
                else if (_selectedAuthProvider != null && _passwordLoginUsernameController.text.isNotEmpty)
                  Icon(Icons.check_circle, color: StatusColors.of(context, StatusKind.success).accent, size: 20)
                else
                  Icon(Icons.info_outline, color: Theme.of(context).colorScheme.onSurfaceVariant, size: 20),
                const SizedBox(width: 12),
                const Text(
                  'Password Login',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            subtitle: Text(_passwordSummary),
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Authentication Provider',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_authenticationProviders.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16.0),
                        child: ElevatedButton.icon(
                          onPressed: _isLoading ? null : _loadAuthenticationProviders,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Load Providers'),
                        ),
                      )
                    else
                      DropdownButtonFormField<String>(
                        // initialValue is only read when the field is created:
                        // rebuild it when the selection or the list changes.
                        key: ValueKey('provider-$_selectedAuthProvider-${_authenticationProviders.length}'),
                        initialValue: _selectedAuthProvider,
                        decoration: const InputDecoration(
                          border: OutlineInputBorder(),
                          hintText: 'Select authentication provider',
                        ),
                        items: _authenticationProviders
                            .map((provider) => DropdownMenuItem<String>(
                              value: provider['Name'],
                              child: Text(provider['Name'] ?? 'Unknown'),
                            ))
                            .toList(),
                        onChanged: (value) {
                          setState(() {
                            _passwordLoginTestFailed = false;
                            _selectedAuthProvider = value;
                            _selectedProviderData = _authenticationProviders
                                .firstWhere((p) => p['Name'] == value, orElse: () => {});
                          });
                        },
                      ),
                    const SizedBox(height: 16),
                    const Text(
                      'Username',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _passwordLoginUsernameController,
                      onChanged: (_) => setState(() => _passwordLoginTestFailed = false),
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        hintText: 'Enter your username',
                        prefixIcon: Icon(Icons.person),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Password',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _passwordLoginPasswordController,
                      onChanged: (_) => setState(() => _passwordLoginTestFailed = false),
                      obscureText: true,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        hintText: 'Enter your password',
                        prefixIcon: Icon(Icons.lock),
                      ),
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: _isLoading ? null : _testConnection,
                      icon: _isLoading ? _buttonSpinner(context) : const Icon(Icons.link),
                      label: const Text('Login'),
                      style: _primaryButtonStyle(),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          ExpansionTile(
            title: Row(
              children: [
                if (_browserLogin)
                  Icon(Icons.check_circle, color: StatusColors.of(context, StatusKind.success).accent, size: 20)
                else
                  Icon(Icons.info_outline, color: Theme.of(context).colorScheme.onSurfaceVariant, size: 20),
                const SizedBox(width: 12),
                const Text(
                  'Browser Login',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            subtitle: Text(_browserSummary),
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Log in on the appliance\'s own login page in a browser. '
                      'This works with every login method the appliance offers, '
                      'including external identity providers and multi-factor '
                      'authentication, and the app never sees your password. '
                      'If a provider and username are set under Password Login, '
                      'the login page starts with them.',
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Use browser login'),
                      subtitle: const Text('Instead of asking for the password in the app'),
                      value: _browserLogin,
                      onChanged: _isLoading
                          ? null
                          : (value) => setState(() => _browserLogin = value),
                    ),
                    const SizedBox(height: 16),
                    if (_browserLoginCancel != null)
                      OutlinedButton.icon(
                        onPressed: _cancelBrowserLogin,
                        icon: const Icon(Icons.close),
                        label: const Text('Cancel browser login'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      )
                    else
                      FilledButton.icon(
                        onPressed: _isLoading ? null : _testBrowserLogin,
                        icon: const Icon(Icons.open_in_browser),
                        label: const Text('Log in with browser'),
                        style: _primaryButtonStyle(),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 32),
          FilledButton.icon(
            onPressed: _isLoading ? null : _clearConfiguration,
            icon: const Icon(Icons.delete_outline),
            label: const Text('Clear Configuration'),
            style: _destructiveButtonStyle(context, large: true),
          ),
        ],
      ),
    );
  }
}

/// Finds [selected] in a new provider list: the same name, else the same
/// provider id (RstsProviderId or the end of RstsProviderScope, as the
/// built-in "local" entry has), else the same name ignoring case.
@visibleForTesting
Map<String, dynamic>? matchAuthProvider(
  List<Map<String, dynamic>> providers,
  String selected,
  Map<String, dynamic>? selectedData,
  String? savedRstsProviderId,
) {
  String? idOf(Map<String, dynamic>? p) {
    if (p == null) return null;
    final id = p['RstsProviderId'];
    if (id is String && id.isNotEmpty) return id.toLowerCase();
    final scope = p['RstsProviderScope'];
    if (scope is String && scope.contains(':')) {
      return scope.substring(scope.lastIndexOf(':') + 1).toLowerCase();
    }
    return null;
  }

  for (final p in providers) {
    if (p['Name'] == selected) return p;
  }
  final ids = {
    idOf(selectedData),
    savedRstsProviderId?.toLowerCase(),
  }.whereType<String>().toSet();
  if (ids.isNotEmpty) {
    for (final p in providers) {
      final id = idOf(p);
      if (id != null && ids.contains(id)) return p;
    }
  }
  final lower = selected.toLowerCase();
  for (final p in providers) {
    final name = p['Name'];
    if (name is String && name.toLowerCase() == lower) return p;
  }
  return null;
}
