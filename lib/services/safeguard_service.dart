import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../models/auth_token.dart';
import '../models/api_request.dart';
import '../models/account_tree.dart';
import '../models/cached_password.dart';
import 'certificate_service.dart';
import 'database_service.dart';
import 'data_encryption_service.dart';
import 'tls_trust.dart';
import 'browser_login.dart';
import 'login_errors.dart';
import 'package:sgpwmobile/utils/app_log.dart';

class SafeguardService {
  final String serverAddress;
  final CertificateService certificateService;
  final DatabaseService? databaseService;
  final DataEncryptionService? dataEncryptionService;
  final String? username; // Current logged-in user

  /// SHA-256 fingerprint of the appliance certificate the user chose to trust
  /// (see TlsTrust). Null means only the OS trust store is accepted.
  final String? pinnedCertSha256;

  static const platform = MethodChannel('com.example.sgpwmobile/tls');
  
  AuthToken? _currentToken;
  AuthToken? _sessionToken;

  /// The vault type found on the last successful fetch, tried first next time.
  VaultType? _lastVaultType;
  String? _certPath;
  String? _keyPath;

  SafeguardService({
    required this.serverAddress,
    required this.certificateService,
    this.databaseService,
    this.dataEncryptionService,
    this.username,
    this.pinnedCertSha256,
  });

  /// Write certificate and key PEM strings to temporary files for the native
  /// mutual-TLS client
  Future<Map<String, String>> _writeCertificatesToTempFiles(String certPem, String keyPem) async {
    try {
      final tempDir = await getTemporaryDirectory();
      final certFile = File('${tempDir.path}/client_cert.pem');
      final keyFile = File('${tempDir.path}/client_key.pem');
      // Earlier versions also wrote a combined key+cert file; remove leftovers
      final legacyCombinedFile = File('${tempDir.path}/client_combined.pem');
      if (await legacyCombinedFile.exists()) {
        await legacyCombinedFile.delete();
      }
      
      // Write separate files
      await certFile.writeAsString(certPem);
      await keyFile.writeAsString(keyPem);
      
      appLog('[TLS] Wrote certificate to: ${certFile.path}');
      appLog('[TLS] Wrote private key to: ${keyFile.path}');
      
      return {
        'certPath': certFile.path,
        'keyPath': keyFile.path,
      };
    } catch (e) {
      appLog('[TLS] Error writing temporary certificate files: $e');
      rethrow;
    }
  }

  /// Get the full server URL
  String _getServerUrl(String path) {
    String base = serverAddress;
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'https://$base';
    }
    if (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return '$base$path';
  }

  /// Authenticate using username and password (Resource Owner Password Credentials)
  /// Three-step flow: RSTS token -> API token -> Verification
  /// Mirrors Java SDK pattern: Safeguard.connect(appliance, provider, username, password, null, true)
  /// Uses RstsProviderId from provider lookup for correct scope construction
  Future<AuthToken> authenticateWithPassword({
    required String providerName,
    required String rstsProviderId,
    required String username,
    required String password,
  }) async {
    try {
      appLog('[AUTH_PASSWORD] Starting password authentication for user: $username on provider: $providerName ($rstsProviderId)');
      
      // Step 1: Get RSTS token using password grant
      final rstsToken = await _requestRstsTokenWithPassword(rstsProviderId, username, password);
      appLog('[AUTH_PASSWORD] ✓ Got RSTS token (${rstsToken.length} chars)');
      
      // Step 2: Exchange RSTS token for Safeguard API token
      final apiToken = await _exchangeRstsTokenForApiToken(rstsToken);
      appLog('[AUTH_PASSWORD] ✓ Got API token, expires at: ${apiToken.expiresAt}');
      
      // Step 3: Verify token works
      await _verifyApiTokenWorks(apiToken.userToken);
      appLog('[AUTH_PASSWORD] ✓ Token verified successfully');
      
      _currentToken = apiToken;
      return apiToken;
    } on SafeguardLoginException catch (e) {
      appLog('[AUTH_PASSWORD] ✗ Password authentication failed: $e');
      rethrow;
    } catch (e) {
      appLog('[AUTH_PASSWORD] ✗ Password authentication failed: $e');
      throw Exception('Password authentication failed: $e');
    }
  }

  /// Request RSTS token using Resource Owner Password Credentials flow
  /// Uses verified TLS (system trust store or the pinned appliance certificate)
  Future<String> _requestRstsTokenWithPassword(
    String rstsProviderId,
    String username,
    String password,
  ) async {
    try {
      final rstsUrl = _getServerUrl('/RSTS/oauth2/token');
      appLog('[RSTS] Requesting token from: $rstsUrl');
      appLog('[RSTS] RstsProviderId: $rstsProviderId, Username: $username');
      
      // Verified TLS: system trust store, or the user-pinned appliance certificate
      final dio = TlsTrust.createDio(pinnedSha256: pinnedCertSha256);

      final body = {
        'grant_type': 'password',
        'username': username,
        'password': password,
        'scope': 'rsts:sts:primaryproviderid:$rstsProviderId',
      };

      final formBody = body.entries
          .map((e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}')
          .join('&');

      appLog('[RSTS] Sending password grant request...');
      final response = await dio.post(
        rstsUrl,
        data: formBody,
        options: Options(
          contentType: 'application/x-www-form-urlencoded',
          headers: {
            'Accept': 'application/json',
            'User-Agent': 'SGPWMobile/1.0',
          },
        ),
      );

      appLog('[RSTS] Response status: ${response.statusCode}');
      
      if (response.statusCode == 200) {
        final data = response.data as Map<String, dynamic>;
        final token = data['access_token'] as String?;
        if (token != null && token.isNotEmpty) {
          appLog('[RSTS] ✓ Token obtained (${token.length} chars)');
          return token;
        }
        throw Exception('Response does not contain access_token');
      } else {
        appLog('[RSTS] ✗ ${response.statusCode}: ${response.data}');
        throw SafeguardLoginException(
          rstsErrorMessage(response.statusCode, response.data),
        );
      }
    } on DioException catch (e) {
      appLog('[RSTS] ✗ DioException: $e');
      if (e.response != null) {
        throw SafeguardLoginException(
          rstsErrorMessage(e.response!.statusCode, e.response!.data),
        );
      }
      if (!TlsTrust.isCertificateError(e) &&
          (e.type == DioExceptionType.connectionError ||
              e.type == DioExceptionType.connectionTimeout)) {
        throw SafeguardLoginException(
          'Could not reach the appliance at $serverAddress. Check the '
          'address and the network connection.',
        );
      }
      rethrow;
    } catch (e) {
      appLog('[RSTS] ✗ Error: $e');
      rethrow;
    }
  }

  /// Browser login: OAuth 2.0 authorization code with PKCE, the login the
  /// Safeguard documentation recommends for interactive clients. The user
  /// logs in on the appliance's own rSTS page, so any identity provider and
  /// multi-factor setup the appliance offers works, and the app never sees
  /// the password.
  ///
  /// [openBrowser] shows the given URL to the user and returns false if it
  /// could not. [closeBrowser] is called once the code has arrived, to hide
  /// an in-app browser again. [rstsProviderId] and [loginHint] are optional
  /// hints for the rSTS login page.
  ///
  /// Each event on [returnedToApp] means the user came back to the app from
  /// the login page. If no code arrives within [returnGrace] after that,
  /// the login is given up as cancelled instead of waiting for [timeout].
  /// When [cancel] completes, the login is cancelled at once. Both end in a
  /// [BrowserLoginCancelledException].
  ///
  /// [untilInForeground] is awaited after the code has arrived and before it
  /// is exchanged with the appliance: Android blocks network access while
  /// the login page hides the app. It is bounded by [timeout] and [cancel].
  Future<AuthToken> authenticateWithBrowser({
    required Future<bool> Function(Uri url) openBrowser,
    Future<void> Function()? closeBrowser,
    String? rstsProviderId,
    String? loginHint,
    Duration timeout = const Duration(minutes: 5),
    Stream<void>? returnedToApp,
    Duration returnGrace = const Duration(seconds: 3),
    Future<void>? cancel,
    Future<void> Function()? untilInForeground,
  }) async {
    final pkce = PkcePair.generate();
    final receiver = await LoopbackCodeReceiver.start(timeout: timeout);
    final returnSubscription = returnedToApp?.listen((_) {
      appLog('[AUTH_BROWSER] Back in the app, waiting ${returnGrace.inSeconds}s for the login result');
      receiver.cancelUnlessCodeWithin(returnGrace);
    });
    cancel?.then((_) => receiver.close());
    try {
      final authorizeUri = buildRstsAuthorizeUri(
        serverAddress: serverAddress,
        codeChallenge: pkce.challenge,
        port: receiver.port,
        rstsProviderId: rstsProviderId,
        username: loginHint,
      );
      appLog('[AUTH_BROWSER] Opening rSTS login page (listener on port ${receiver.port})');
      if (!await openBrowser(authorizeUri)) {
        throw BrowserLoginException('Could not open a browser for the Safeguard login.');
      }

      final code = await receiver.code;
      appLog('[AUTH_BROWSER] ✓ Authorization code received');
      if (closeBrowser != null) {
        try {
          await closeBrowser();
        } catch (_) {
          // Nothing to close, or the platform can't: the user closes it.
        }
      }

      if (untilInForeground != null) {
        appLog('[AUTH_BROWSER] Waiting for the app to be in the foreground');
        var cancelled = false;
        await Future.any<void>([
          untilInForeground(),
          if (cancel != null) cancel.then((_) => cancelled = true),
        ]).timeout(timeout, onTimeout: () {
          throw BrowserLoginException(
              'The browser login was not finished in time. Please try again.');
        });
        if (cancelled) throw BrowserLoginCancelledException();
      }

      final rstsToken = await _exchangeAuthorizationCode(code, pkce.verifier);
      appLog('[AUTH_BROWSER] ✓ Got RSTS token');

      final apiToken = await _exchangeRstsTokenForApiToken(rstsToken);
      await _verifyApiTokenWorks(apiToken.userToken);
      appLog('[AUTH_BROWSER] ✓ Browser login complete, token expires at: ${apiToken.expiresAt}');

      _currentToken = apiToken;
      return apiToken;
    } catch (e) {
      appLog('[AUTH_BROWSER] ✗ Browser login failed: $e');
      rethrow;
    } finally {
      await returnSubscription?.cancel();
      receiver.close();
    }
  }

  /// Exchange the authorization code and PKCE verifier for an rSTS token.
  Future<String> _exchangeAuthorizationCode(String code, String codeVerifier) async {
    final url = _getServerUrl('/RSTS/oauth2/token');
    final dio = TlsTrust.createDio(pinnedSha256: pinnedCertSha256);
    try {
      final response = await dio.post(
        url,
        data: jsonEncode({
          'grant_type': 'authorization_code',
          'redirect_uri': rstsInstalledAppRedirectUri,
          'code': code,
          'code_verifier': codeVerifier,
        }),
        options: Options(
          contentType: 'application/json',
          headers: {
            'Accept': 'application/json',
            'User-Agent': 'SGPWMobile/1.0',
          },
        ),
      );
      final data = response.data;
      final token = data is Map ? data['access_token'] as String? : null;
      if (response.statusCode == 200 && token != null && token.isNotEmpty) {
        return token;
      }
      throw BrowserLoginException(
          'The appliance did not return a token for the browser login (${response.statusCode}).');
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      appLog('[AUTH_BROWSER] ✗ Code exchange failed: ${status ?? e.type}');
      if (TlsTrust.isCertificateError(e)) rethrow;
      throw BrowserLoginException(status != null
          ? 'The appliance rejected the browser login ($status).'
          : 'Could not reach the appliance to finish the browser login.');
    }
  }

  /// Sets the session token used for later API requests. It is set
  /// after every kind of login: certificate, password or browser.
  void setSessionToken(AuthToken? token) {
    _sessionToken = token;
    if (token != null) {
      appLog('[AUTH] Session token set (expires: ${token.expiresAt})');
    } else {
      appLog('[AUTH] Session token cleared');
    }
  }

  /// Certificate authentication (Safeguard "certificate" provider):
  /// 1. rSTS token via client_credentials over mutual TLS
  ///    (scope rsts:sts:primaryproviderid:certificate)
  /// 2. Exchange at /service/core/v4/Token/LoginResponse for the UserToken
  /// username: optional username parameter for loading per-user certificate
  Future<AuthToken> authenticate({String? usernameParam}) async {
    try {
      final authUsername = usernameParam ?? username;
      appLog('[AUTH] Starting certificate authentication for user: $authUsername');

      // Load certificate and key from storage (per-user)
      final cert = await certificateService.getCertificate(username: authUsername);
      final key = await certificateService.getPrivateKey(username: authUsername);
      appLog('[AUTH] Certificate loaded - Cert: ${cert != null}, Key: ${key != null}');

      if (cert == null || key == null) {
        throw Exception(
          'No client certificate configured. '
          'Upload an X.509 certificate and private key in Setup, or use password login.',
        );
      }

      // Set up mutual TLS by writing certs to temp files for the native client
      final paths = await _writeCertificatesToTempFiles(cert, key);
      _certPath = paths['certPath'];
      _keyPath = paths['keyPath'];

      // Step 1: Get rSTS token using certificate-based mutual TLS
      appLog('[AUTH] Requesting rSTS token from ${_getServerUrl('/RSTS/oauth2/token')}');
      final rStsToken = await _getRstsToken();

      // Step 2: Exchange for SPP API token
      appLog('[AUTH] Exchanging rSTS token for API token...');
      final apiToken = await _exchangeRstsTokenForApiToken(rStsToken);
      appLog('[AUTH] Got API token, expires at: ${apiToken.expiresAt}');

      _currentToken = apiToken;
      return apiToken;
    } catch (e) {
      appLog('[AUTH] Authentication failed: $e');
      throw Exception('Authentication failed: $e');
    }
  }

  /// Make HTTPS request using native Android TLS implementation for mutual TLS
  Future<Map<String, dynamic>> _makeNativeHttpsRequest({
    required String url,
    required String method,
    required Map<String, String> headers,
    String? body,
    int timeout = 30000,
  }) async {
    try {
      if (_certPath == null || _keyPath == null) {
        throw Exception('Certificate paths not set. Call authenticate first.');
      }

      appLog('[NATIVE_TLS] Calling native method channel for $method request to $url');

      final result = await platform.invokeMethod<Map<dynamic, dynamic>>(
        'makeHttpsRequest',
        {
          'url': url,
          'method': method,
          'body': body,
          'headers': headers,
          'certPath': _certPath,
          'keyPath': _keyPath,
          'pinnedSha256': pinnedCertSha256,
          'timeout': timeout,
        },
      );

      if (result == null) {
        throw Exception('Native method returned null');
      }

      appLog('[NATIVE_TLS] Native request successful, status: ${result['statusCode']}');

      return {
        'statusCode': result['statusCode'] as int,
        'body': result['body'] as String,
        'headers': (result['headers'] as Map<dynamic, dynamic>?)?.cast<String, String>() ?? {},
      };
    } on PlatformException catch (e) {
      appLog('[NATIVE_TLS] Platform exception: ${e.code} - ${e.message}');
      throw Exception('Native TLS error: ${e.message}');
    } catch (e) {
      appLog('[NATIVE_TLS] Exception during native request: $e');
      throw Exception('Failed to make native HTTPS request: $e');
    }
  }

  /// Step 1: Get rSTS OAuth token using mutual TLS authentication
  /// Uses native Android TLS implementation for proper client certificate handling
  Future<String> _getRstsToken() async {
    final url = _getServerUrl('/RSTS/oauth2/token');
    
    // OAuth2 request body - certificate is presented via mutual TLS in handshake
    final body = {
      'grant_type': 'client_credentials',
      'scope': 'rsts:sts:primaryproviderid:certificate',
    };

    // Form-encode the body
    final formBody = body.entries
        .map((e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}')
        .join('&');

    try {
      appLog('[AUTH] Sending rSTS token request via native Android TLS to: $url');
      
      final headers = {
        'Content-Type': 'application/x-www-form-urlencoded',
        'Accept': 'application/json',
      };

      // Use native implementation for mutual TLS
      final response = await _makeNativeHttpsRequest(
        url: url,
        method: 'POST',
        headers: headers,
        body: formBody,
      );

      appLog('[AUTH] rSTS response status: ${response['statusCode']}');
      final responseBody = response['body'] as String;
      appLog('[AUTH] rSTS response received (${responseBody.length} chars)');

      if (response['statusCode'] == 200) {
        final data = jsonDecode(responseBody) as Map<String, dynamic>;
        final accessToken = data['access_token'] as String?;
        if (accessToken == null) {
          throw Exception('No access token in response');
        }
        appLog('[AUTH] Successfully got rSTS token');
        return accessToken;
      } else {
        throw Exception(
          'rSTS authentication failed (${response['statusCode']}): $responseBody',
        );
      }
    } catch (e) {
      appLog('[AUTH] Exception during rSTS request: $e');
      throw Exception('Failed to get rSTS token: $e');
    }
  }

  /// Step 2: Exchange rSTS token for SPP API token using Dio
  /// Uses /service/core/v4/Token/LoginResponse endpoint
  Future<AuthToken> _exchangeRstsTokenForApiToken(String rStsToken) async {
    try {
      final url = _getServerUrl('/service/core/v4/Token/LoginResponse');
      appLog('[API_TOKEN] Exchanging RSTS token at: $url');
      
      // Verified TLS: system trust store, or the user-pinned appliance certificate
      final dio = TlsTrust.createDio(pinnedSha256: pinnedCertSha256);
      
      final body = {'StsAccessToken': rStsToken};

      appLog('[API_TOKEN] Sending token exchange request...');
      final response = await dio.post(
        url,
        data: jsonEncode(body),
        options: Options(
          contentType: 'application/json',
          headers: {
            'Accept': 'application/json',
            'User-Agent': 'SGPWMobile/1.0',
          },
        ),
      );

      appLog('[API_TOKEN] Response status: ${response.statusCode}');
      
      if (response.statusCode == 200) {
        final data = response.data as Map<String, dynamic>;
        appLog('[API_TOKEN] ✓ Exchanged successfully, token expires at: ${data['UserTokenExpirationDate']}');
        return AuthToken.fromJson(data);
      } else {
        throw Exception(
          'SPP API token exchange failed (${response.statusCode}): ${response.data}',
        );
      }
    } on DioException catch (e) {
      appLog('[API_TOKEN] ✗ DioException: $e');
      throw Exception('Failed to exchange for API token: $e');
    } catch (e) {
      appLog('[API_TOKEN] ✗ Error: $e');
      throw Exception('Failed to exchange for API token: $e');
    }
  }

  /// Step 3: Verify that the API token is valid
  /// Calls /service/core/v4/Me endpoint to verify token and get user info
  Future<void> _verifyApiTokenWorks(String apiToken) async {
    try {
      final url = _getServerUrl('/service/core/v4/Me');
      appLog('[VERIFY] Verifying API token at: $url');
      
      // Verified TLS: system trust store, or the user-pinned appliance certificate
      final dio = TlsTrust.createDio(pinnedSha256: pinnedCertSha256);
      
      appLog('[VERIFY] Making request with API token...');
      final response = await dio.get(
        url,
        options: Options(
          headers: {
            'Accept': 'application/json',
            'Authorization': 'Bearer $apiToken',
            'User-Agent': 'SGPWMobile/1.0',
          },
        ),
      );

      appLog('[VERIFY] Response status: ${response.statusCode}');
      
      if (response.statusCode == 200) {
        final data = response.data as Map<String, dynamic>;
        final displayName = data['DisplayName'] ?? 'Unknown';
        appLog('[VERIFY] ✓ Token verified! User: $displayName');
      } else {
        throw Exception(
          'Token verification failed (${response.statusCode}): ${response.data}',
        );
      }
    } on DioException catch (e) {
      appLog('[VERIFY] ✗ DioException: $e');
      throw Exception('Token verification failed: $e');
    } catch (e) {
      appLog('[VERIFY] ✗ Error: $e');
      throw Exception('Token verification failed: $e');
    }
  }

  /// Execute an API request to Safeguard
  /// Prefers the session token (set after any login) and falls back to the certificate token
  Future<ApiResponse> executeApiRequest(ApiRequest request) async {
    // Determine which token to use: prefer the session token if available
    final token = _sessionToken ?? _currentToken;
    
    if (token == null) {
      throw Exception('Not authenticated. Please authenticate first with password or certificate authentication.');
    }

    if (token.isExpired) {
      throw Exception('Token expired. Please re-authenticate.');
    }

    try {
      final url = _getServerUrl(request.endpoint);
      final headers = {
        'Authorization': 'Bearer ${token.userToken}',
        'Accept': 'application/json',
      };

      // Add content type for methods that have a body
      if (request.method != HttpMethod.get && request.method != HttpMethod.delete) {
        headers['Content-Type'] = 'application/json';
      }

      String? body;
      if (request.body != null) {
        body = request.body is String ? request.body : jsonEncode(request.body);
      }

      // Use Dio for a session token, native HTTPS for the certificate token
      appLog('[API] Executing ${request.method.value.toUpperCase()} request to $url');
      final authType = _sessionToken != null ? 'session' : 'certificate';
      appLog('[API] Using $authType token');
      
      final usesSessionToken = _sessionToken != null;
      
      if (usesSessionToken) {
        // For a session token, use Dio with verified TLS (system trust or pinned certificate)
        appLog('[API] Using Dio HTTP client for session token');
        
        // Verified TLS: system trust store, or the user-pinned appliance certificate
        final dio = TlsTrust.createDio(pinnedSha256: pinnedCertSha256);
        
        late Response<String> response;
        
        if (request.method == HttpMethod.get) {
          response = await dio.get<String>(url, options: Options(headers: headers));
        } else if (request.method == HttpMethod.post) {
          response = await dio.post<String>(url, data: body, options: Options(headers: headers));
        } else if (request.method == HttpMethod.put) {
          response = await dio.put<String>(url, data: body, options: Options(headers: headers));
        } else if (request.method == HttpMethod.delete) {
          response = await dio.delete<String>(url, options: Options(headers: headers));
        } else {
          throw Exception('Unsupported HTTP method: ${request.method}');
        }
        
        appLog('[API] Response status: ${response.statusCode}');
        final responseBody = response.data ?? '';
        appLog('[API] Response body length: ${responseBody.length}');
        
        final isSuccess = response.statusCode != null && response.statusCode! >= 200 && response.statusCode! < 300;
        
        return ApiResponse(
          statusCode: response.statusCode ?? 0,
          body: responseBody,
          isSuccess: isSuccess,
          errorMessage: isSuccess ? null : apiErrorMessage(response.statusCode ?? 0, responseBody),
        );
      } else {
        // For certificate auth, use native HTTPS
        appLog('[API] Using native HTTPS for certificate auth token');
        
        final response = await _makeNativeHttpsRequest(
          url: url,
          method: request.method.value.toUpperCase(),
          headers: headers,
          body: body,
        );
        
        appLog('[API] Response status: ${response['statusCode']}');
        appLog('[API] Response body length: ${(response['body'] as String).length}');

        final isSuccess = response['statusCode'] >= 200 && response['statusCode'] < 300;
        
        return ApiResponse(
          statusCode: response['statusCode'],
          body: response['body'],
          isSuccess: isSuccess,
          errorMessage: isSuccess ? null : apiErrorMessage(response['statusCode'] as int, response['body'] as String?),
        );
      }
    } catch (e) {
      return ApiResponse(
        statusCode: 0,
        body: '',
        isSuccess: false,
        errorMessage: 'Error executing request: $e',
      );
    }
  }

  /// Fetch accounts/enterprise accounts data from Safeguard API
  /// Returns AccountsDataResponse with accounts list and endpoint information
  Future<AccountsDataResponse> getAccountsData() async {
    // Check both the session token and the certificate token
    final token = _sessionToken ?? _currentToken;
    
    if (token == null) {
      throw Exception('Not authenticated. Please authenticate first.');
    }

    if (token.isExpired) {
      throw Exception('Token expired. Please re-authenticate.');
    }

    try {
      final usesSessionToken = _sessionToken != null;
      final authType = usesSessionToken ? 'SESSION' : 'CERTIFICATE';
      appLog('[ACCOUNTS] 📤 Using $authType auth token');
      appLog('[ACCOUNTS] Fetching account data from /service/core/v4/Me');
      
      // First, get the current user info to check what's available
      final userResponse = await executeApiRequest(
        ApiRequest(
          method: HttpMethod.get,
          endpoint: '/service/core/v4/Me',
        ),
      );

      if (!userResponse.isSuccess) {
        throw Exception('Failed to fetch /service/core/v4/Me: ${userResponse.errorMessage}');
      }

      final userData = jsonDecode(userResponse.body) as Map<String, dynamic>;
      appLog('[ACCOUNTS] User data keys: ${userData.keys.toList()}');
      appLog('[ACCOUNTS] User ID from API: ${userData['Id'] ?? userData['UserId'] ?? userData['UserName'] ?? "UNKNOWN"}');
      appLog('[ACCOUNTS] User DisplayName from API: ${userData['DisplayName'] ?? userData['Name'] ?? "UNKNOWN"}');
      
      // An appliance has either the Enterprise or the Personal Password Vault
      // enabled, and an administrator can switch at any time. The Enterprise
      // endpoint answers 400 ("not enabled") while Personal mode is on, but
      // the Personal endpoint still answers while Enterprise mode is on, so
      // always try Enterprise first.
      const order = [VaultType.enterprise, VaultType.personal];
      VaultType? vaultType;
      ApiResponse? accountsResponse;
      final failures = <VaultType, ApiResponse>{};
      for (final type in order) {
        final response = await executeApiRequest(
          ApiRequest(method: HttpMethod.get, endpoint: type.accountsEndpoint),
        );
        if (response.isSuccess) {
          vaultType = type;
          accountsResponse = response;
          break;
        }
        appLog('[ACCOUNTS] ${type.displayName} not available: ${response.errorMessage}');
        failures[type] = response;
      }

      if (vaultType == null || accountsResponse == null) {
        throw Exception(vaultUnavailableMessage(failures));
      }
      if (_lastVaultType != null && _lastVaultType != vaultType) {
        appLog('[ACCOUNTS] Vault type changed from ${_lastVaultType!.displayName} to ${vaultType.displayName}');
      }
      _lastVaultType = vaultType;

      final accountsEndpoint = vaultType.accountsEndpoint;
      final folderName = vaultType.displayName;

      // Enterprise folders live in a user preference. After a switch to
      // Personal it is still there and must not be used: its account IDs
      // belong to the other vault. The Personal vault has no folders.
      final treePreference = vaultType.treePreference;
      final treeData = treePreference == null
          ? null
          : _extractTreeFromPreferences(userData, treePreference);

      appLog('[ACCOUNTS] Successfully fetched from $accountsEndpoint');
      
      // Parse the response - handle both direct list and wrapped list scenarios
      final accountsData = jsonDecode(accountsResponse.body);
      
      List<dynamic> accounts = [];
      if (accountsData is List) {
        accounts = accountsData;
      } else if (accountsData is Map<String, dynamic>) {
        // Sometimes response is wrapped in a property like 'Accounts' or 'Items'
        accounts = accountsData.values.firstWhere(
          (v) => v is List,
          orElse: () => [],
        ) as List<dynamic>;
      }

      // Enterprise accounts say whether they have a password (HasPassword).
      // Personal accounts have no such field: every one of them stores a
      // password. Without the flag the vault would never fetch or cache it.
      if (vaultType == VaultType.personal) {
        for (final account in accounts) {
          if (account is Map<String, dynamic>) {
            account.putIfAbsent('HasPassword', () => true);
          }
        }
      }

      appLog('[ACCOUNTS] Fetched ${accounts.length} accounts from $folderName');

      // Without a folder preference (the Personal vault, or an Enterprise
      // vault where the user made no folders), build the same shape Safeguard
      // stores: one folder named after the vault holding every account. The
      // tree view and the offline cache then work the same for both types.
      // An entry created without a folder (for example from this app) is
      // not in the stored folder tree; add it to the top folder so it shows.
      final tree = completeVaultTree(vaultType, treeData, accounts);
      if (accounts.isNotEmpty) {
        final accountIds = accounts.take(5).map((a) => (a is Map ? a['Id'] ?? a['id'] : 'unknown')).toList();
        appLog('[ACCOUNTS] Account IDs (first 5): $accountIds');
      }

      return AccountsDataResponse(
        accounts: accounts,
        endpoint: accountsEndpoint,
        folderName: folderName,
        treeData: tree,
        vaultType: vaultType,
      );
    } catch (e) {
      appLog('[ACCOUNTS] Error fetching account data: $e');
      throw Exception('Failed to fetch account data: $e');
    }
  }

  /// Fetch password for a specific account
  /// endpoint: the accounts endpoint of the vault the account came from
  /// (`VaultType.accountsEndpoint`)
  /// accountId: The ID of the account
  Future<Map<String, dynamic>?> getAccountPassword(String endpoint, String accountId) async {
    // Check both the session token and the certificate token
    final token = _sessionToken ?? _currentToken;
    
    if (token == null) {
      throw Exception('Not authenticated. Please authenticate first.');
    }

    if (token.isExpired) {
      throw Exception('Token expired. Please re-authenticate.');
    }

    try {
      // The account's vault decides where its password is read from.
      final vaultType = VaultType.fromEndpoint(endpoint) ?? _lastVaultType ?? VaultType.enterprise;
      final passwordEndpoint = '${vaultType.accountsEndpoint}/$accountId/Password';

      appLog('[ACCOUNTS] Fetching password from $passwordEndpoint');
      
      final response = await executeApiRequest(
        ApiRequest(
          method: HttpMethod.get,
          endpoint: passwordEndpoint,
        ),
      );

      if (!response.isSuccess) {
        appLog('[ACCOUNTS] Failed to fetch password: ${response.errorMessage}');
        return null;
      }

      appLog('[ACCOUNTS] Password response body type: ${response.body.runtimeType}');
      
      // The password endpoint returns either a plain string or a JSON object
      dynamic passwordData;
      try {
        // Try parsing as JSON first
        passwordData = jsonDecode(response.body);
      } catch (e) {
        // If not JSON, treat as plain string password
        passwordData = response.body;
      }
      
      // Normalize to always return a Map with 'Password' key
      if (passwordData is String) {
        appLog('[ACCOUNTS] Password response is a plain string, wrapping it');
        return {'Password': passwordData};
      } else if (passwordData is Map<String, dynamic>) {
        appLog('[ACCOUNTS] Successfully fetched password data');
        return passwordData;
      } else {
        appLog('[ACCOUNTS] Unexpected password response type: ${passwordData.runtimeType}');
        return null;
      }
    } catch (e) {
      appLog('[ACCOUNTS] Error fetching account password: $e');
      return null;
    }
  }

  /// Change an account's fields in its vault.
  ///
  /// Safeguard's PUT replaces the whole account, so the current account is
  /// read first and only the keys in [changes] are replaced: Name,
  /// AccountName, Url, Notes and ExpirationDate (ISO 8601, or null for no
  /// expiration). Returns the account as Safeguard saved it.
  Future<Map<String, dynamic>> updateAccount(
    String endpoint,
    String accountId,
    Map<String, dynamic> changes,
  ) async {
    final vaultType = VaultType.fromEndpoint(endpoint) ?? _lastVaultType ?? VaultType.enterprise;
    final accountEndpoint = '${vaultType.accountsEndpoint}/$accountId';

    final current = await executeApiRequest(
      ApiRequest(method: HttpMethod.get, endpoint: accountEndpoint),
    );
    if (!current.isSuccess) {
      throw Exception(current.errorMessage ?? 'Could not read the account (HTTP ${current.statusCode})');
    }
    final account = jsonDecode(current.body) as Map<String, dynamic>;
    account.addAll(changes);

    appLog('[EDIT] Updating ${vaultType.displayName} account $accountId: ${changes.keys.toList()}');
    final response = await executeApiRequest(
      ApiRequest(method: HttpMethod.put, endpoint: accountEndpoint, body: jsonEncode(account)),
    );
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not save the account (HTTP ${response.statusCode})');
    }
    try {
      final saved = jsonDecode(response.body);
      if (saved is Map<String, dynamic>) return saved;
    } catch (_) {
      // An empty or non-JSON reply still means the save succeeded.
    }
    return account;
  }

  /// Set an account's password in its vault.
  Future<void> setAccountPassword(String endpoint, String accountId, String password) async {
    final vaultType = VaultType.fromEndpoint(endpoint) ?? _lastVaultType ?? VaultType.enterprise;
    appLog('[EDIT] Setting the password of ${vaultType.displayName} account $accountId');
    // The body is the password as a JSON string.
    final response = await executeApiRequest(
      ApiRequest(
        method: HttpMethod.put,
        endpoint: '${vaultType.accountsEndpoint}/$accountId/Password',
        body: jsonEncode(password),
      ),
    );
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not save the password (HTTP ${response.statusCode})');
    }
  }

  /// Creates a vault entry in the vault type [endpoint] belongs to and
  /// returns it as Safeguard stored it, including its new `Id`.
  Future<Map<String, dynamic>> createAccount(String endpoint, Map<String, dynamic> fields) async {
    final vaultType = VaultType.fromEndpoint(endpoint) ?? _lastVaultType ?? VaultType.enterprise;
    appLog('[EDIT] Creating ${vaultType.displayName} account: ${fields.keys.toList()}');
    final response = await executeApiRequest(
      ApiRequest(
        method: HttpMethod.post,
        endpoint: vaultType.accountsEndpoint,
        body: jsonEncode(fields),
      ),
    );
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not create the entry (HTTP ${response.statusCode})');
    }
    final created = jsonDecode(response.body);
    if (created is! Map<String, dynamic> || created['Id'] == null) {
      throw Exception('Safeguard did not return the new entry.');
    }
    return created;
  }

  /// Deletes a vault entry from the vault type [endpoint] belongs to.
  Future<void> deleteAccount(String endpoint, String accountId) async {
    final vaultType = VaultType.fromEndpoint(endpoint) ?? _lastVaultType ?? VaultType.enterprise;
    appLog('[EDIT] Deleting ${vaultType.displayName} account $accountId');
    final response = await executeApiRequest(
      ApiRequest(method: HttpMethod.delete, endpoint: '${vaultType.accountsEndpoint}/$accountId'),
    );
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not delete the entry (HTTP ${response.statusCode})');
    }
    if (vaultType == VaultType.enterprise) {
      await _forgetEnterpriseEntry(accountId);
    }
  }

  /// Takes a deleted Enterprise entry out of the stored folder layout, which
  /// Safeguard does not do itself. The entry is already gone, so a failure
  /// here is only logged: the app leaves such references out anyway.
  Future<void> _forgetEnterpriseEntry(String accountId) async {
    try {
      final tree = await _readEnterpriseFolders();
      final updated = removeEntry(tree, accountId);
      if (updated == null) return;
      await _writeEnterpriseFolders(updated);
      appLog('[EDIT] Removed entry $accountId from the folder layout');
    } catch (e) {
      appLog('[EDIT] Could not remove entry $accountId from the folder layout: $e');
    }
  }

  /// Reads the Enterprise vault's folder layout, the user preference
  /// `enterpriseVault.tree`, as Safeguard stores it now.
  Future<List<dynamic>> _readEnterpriseFolders() async {
    final preference = VaultType.enterprise.treePreference!;
    final response = await executeApiRequest(ApiRequest(
      method: HttpMethod.get,
      endpoint: '/service/core/v4/Me/Preferences/$preference',
    ));
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not read the folders (HTTP ${response.statusCode})');
    }
    final value = (jsonDecode(response.body) as Map<String, dynamic>)['Value'];
    final tree = value is String ? jsonDecode(value) : null;
    if (tree is! List) throw Exception('The vault has no folders.');
    return tree;
  }

  /// Writes [tree] back as the Enterprise vault's folder layout.
  Future<void> _writeEnterpriseFolders(List<dynamic> tree) async {
    final preference = VaultType.enterprise.treePreference!;
    final response = await executeApiRequest(ApiRequest(
      method: HttpMethod.put,
      endpoint: '/service/core/v4/Me/Preferences/$preference',
      body: jsonEncode({'Name': preference, 'Value': jsonEncode(tree)}),
    ));
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not save the folders (HTTP ${response.statusCode})');
    }
  }

  /// Deletes an empty folder from the Enterprise vault's folder layout.
  ///
  /// Folders exist only in the user preference `enterpriseVault.tree`, so
  /// this reads the current layout and the current entries from Safeguard,
  /// removes the folder with [removeEmptyFolder] (which refuses the top
  /// folder and a folder that still holds subfolders or entries), and writes
  /// the layout back.
  Future<void> deleteEnterpriseFolder(String folderId) async {
    appLog('[FOLDER] Deleting Enterprise folder $folderId');
    final tree = await _readEnterpriseFolders();

    final accountsResponse = await executeApiRequest(ApiRequest(
      method: HttpMethod.get,
      endpoint: '${VaultType.enterprise.accountsEndpoint}?fields=Id',
    ));
    if (!accountsResponse.isSuccess) {
      throw Exception(accountsResponse.errorMessage ?? 'Could not read the entries (HTTP ${accountsResponse.statusCode})');
    }
    final existing = (jsonDecode(accountsResponse.body) as List)
        .whereType<Map<String, dynamic>>()
        .map((a) => a['Id']?.toString())
        .whereType<String>()
        .toSet();

    await _writeEnterpriseFolders(removeEmptyFolder(tree, folderId, existing));
  }

  /// Creates a folder named [name] inside [parentFolderId] in the Enterprise
  /// vault's folder layout, and returns the new folder's Id.
  ///
  /// Reads the current layout from Safeguard, adds the folder with
  /// [addFolder] and writes the layout back.
  Future<String> createEnterpriseFolder(String name, String parentFolderId) async {
    appLog('[FOLDER] Creating Enterprise folder in $parentFolderId');
    final tree = await _readEnterpriseFolders();
    final folderId = newFolderId();
    await _writeEnterpriseFolders(addFolder(tree, parentFolderId, name, folderId));
    return folderId;
  }

  /// Moves the entry [accountId] to the folder [folderId] in the Enterprise
  /// vault's folder layout. Reads the current layout from Safeguard, moves
  /// the entry with [moveEntry] and writes the layout back. The entry itself
  /// is not changed; only where it is listed.
  Future<void> moveEnterpriseEntry(String accountId, String folderId) async {
    appLog('[FOLDER] Moving Enterprise entry $accountId to folder $folderId');
    final tree = await _readEnterpriseFolders();
    await _writeEnterpriseFolders(moveEntry(tree, accountId, folderId));
  }

  /// Renames the folder [folderId] in the Enterprise vault's folder layout
  /// to [name]. Reads the current layout from Safeguard, renames the folder
  /// with [renameFolder] and writes the layout back.
  Future<void> renameEnterpriseFolder(String folderId, String name) async {
    appLog('[FOLDER] Renaming Enterprise folder $folderId');
    final tree = await _readEnterpriseFolders();
    await _writeEnterpriseFolders(renameFolder(tree, folderId, name));
  }

  /// The users and groups a vault entry is shared with.
  ///
  /// Enterprise entries list their shares at `{id}/Shares`. A Personal entry
  /// carries its share in its own `SharedWithId` and `SharedWithUser` fields.
  Future<List<VaultShare>> getAccountShares(String endpoint, String accountId) async {
    final vaultType = VaultType.fromEndpoint(endpoint) ?? _lastVaultType ?? VaultType.enterprise;
    final path = vaultType == VaultType.enterprise
        ? '${vaultType.accountsEndpoint}/$accountId/Shares'
        : '${vaultType.accountsEndpoint}/$accountId';
    final response = await executeApiRequest(ApiRequest(method: HttpMethod.get, endpoint: path));
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not read the shares (HTTP ${response.statusCode})');
    }
    final data = jsonDecode(response.body);
    return vaultType == VaultType.enterprise
        ? parseEnterpriseShares(data)
        : parsePersonalShares(data);
  }

  /// The users, and for Enterprise entries also the user groups, an entry
  /// can be shared with, as Safeguard offers them to the current user.
  ///
  /// Users come from `Me/PersonalAccounts/ShareWithUsers`, which serves both
  /// vault types. Normal users may not read `UserGroups`; the only group
  /// list open to them is `Me/Certificates/ShareWithUserGroups`. If that
  /// list cannot be read, only users are offered.
  Future<List<VaultShare>> getShareCandidates(String endpoint) async {
    final vaultType = VaultType.fromEndpoint(endpoint) ?? _lastVaultType ?? VaultType.enterprise;
    final response = await executeApiRequest(ApiRequest(
      method: HttpMethod.get,
      endpoint: '${VaultType.personal.accountsEndpoint}/ShareWithUsers',
    ));
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not read the users (HTTP ${response.statusCode})');
    }
    final candidates = parseShareCandidates(jsonDecode(response.body), kind: 'User');

    // Only the Enterprise vault can be shared with groups.
    if (vaultType == VaultType.enterprise) {
      final groups = await executeApiRequest(ApiRequest(
        method: HttpMethod.get,
        endpoint: '/service/core/v4/Me/Certificates/ShareWithUserGroups',
      ));
      if (groups.isSuccess) {
        candidates.addAll(parseShareCandidates(jsonDecode(groups.body), kind: 'Group'));
      } else {
        appLog('[SHARE] Groups to share with not readable (HTTP ${groups.statusCode}); offering users only');
      }
    }
    return candidates;
  }

  /// Shares a vault entry with [target], a user or (Enterprise only) a group.
  ///
  /// [expires] sets when the share ends. Without it Safeguard applies its
  /// default period (one day for Personal entries on the test appliance).
  Future<void> addAccountShare(String endpoint, String accountId, VaultShare target, {DateTime? expires}) async {
    final vaultType = VaultType.fromEndpoint(endpoint) ?? _lastVaultType ?? VaultType.enterprise;
    if (target.isGroup && vaultType != VaultType.enterprise) {
      throw Exception('Personal Vault entries can only be shared with users.');
    }
    appLog('[SHARE] Sharing ${vaultType.displayName} account $accountId with ${target.kind} ${target.id}'
        '${expires == null ? '' : ' until ${expires.toUtc().toIso8601String()}'}');
    final request = vaultType == VaultType.enterprise
        ? ApiRequest(
            method: HttpMethod.post,
            endpoint: '${vaultType.accountsEndpoint}/$accountId/Shares/Add',
            body: jsonEncode([shareRequestBody(target, vaultType, expires)]),
          )
        : ApiRequest(
            method: HttpMethod.post,
            endpoint: '${vaultType.accountsEndpoint}/$accountId/Share',
            body: jsonEncode(shareRequestBody(target, vaultType, expires)),
          );
    final response = await executeApiRequest(request);
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not share the entry (HTTP ${response.statusCode})');
    }
  }

  /// Stops sharing a vault entry with [share].
  Future<void> removeAccountShare(String endpoint, String accountId, VaultShare share) async {
    final vaultType = VaultType.fromEndpoint(endpoint) ?? _lastVaultType ?? VaultType.enterprise;
    appLog('[SHARE] Unsharing ${vaultType.displayName} account $accountId from ${share.kind} ${share.id}');
    final request = vaultType == VaultType.enterprise
        ? ApiRequest(
            method: HttpMethod.post,
            endpoint: '${vaultType.accountsEndpoint}/$accountId/Shares/Remove',
            body: jsonEncode([
              {'Id': share.id, 'PrincipalKind': share.kind}
            ]),
          )
        : ApiRequest(
            method: HttpMethod.delete,
            endpoint: '${vaultType.accountsEndpoint}/$accountId/Share/${share.id}',
          );
    final response = await executeApiRequest(request);
    if (!response.isSuccess) {
      throw Exception(response.errorMessage ?? 'Could not stop sharing (HTTP ${response.statusCode})');
    }
  }

  /// Get current authentication token
  AuthToken? get currentToken => _currentToken;

  /// The session token, kept so it survives when the service is recreated
  AuthToken? get sessionToken => _sessionToken;

  /// Check if authenticated (session token or certificate token)
  bool get isAuthenticated {
    final hasSessionToken = _sessionToken != null && !_sessionToken!.isExpired;
    final hasCertAuth = _currentToken != null && !_currentToken!.isExpired;
    return hasSessionToken || hasCertAuth;
  }

  /// Store account tree structure in database for a user
  Future<void> storeAccountTree(List<AccountTree> accountTree, {String? usernameParam}) async {
    if (databaseService == null) {
      appLog('[DB] DatabaseService not available, skipping account tree storage');
      return;
    }

    try {
      final targetUsername = usernameParam ?? username;
      if (targetUsername == null) {
        appLog('[DB] No username available for storing account tree');
        return;
      }

      // Delete existing tree for this user
      await databaseService!.deleteAccountTreeForUser(targetUsername);
      
      // Insert new tree
      await databaseService!.insertAccountTreeNodes(accountTree);
      appLog('[DB] Stored ${accountTree.length} account tree nodes for user $targetUsername');
    } catch (e) {
      appLog('[DB] Error storing account tree: $e');
    }
  }

  /// Store account tree from API response (recursive)
  Future<void> storeAccountTreeFromResponse(
    List<dynamic> accounts, {
    String? usernameParam,
  }) async {
    if (databaseService == null) {
      appLog('[DB] DatabaseService not available, skipping account tree storage');
      return;
    }

    try {
      final targetUsername = usernameParam ?? username;
      if (targetUsername == null) {
        appLog('[DB] No username available for storing account tree');
        return;
      }

      final nodesList = <AccountTree>[];
      _buildAccountTreeFromResponse(accounts, targetUsername, null, nodesList, 0);
      
      await storeAccountTree(nodesList, usernameParam: targetUsername);
    } catch (e) {
      appLog('[DB] Error storing account tree from response: $e');
    }
  }

  /// Recursively build account tree from API response
  void _buildAccountTreeFromResponse(
    List<dynamic> items,
    String username,
    String? parentId,
    List<AccountTree> nodesList,
    int depth,
  ) {
    for (final item in items) {
      if (item is! Map<String, dynamic>) continue;

      final node = AccountTree.fromApiResponse(
        username,
        item,
        parentId: parentId,
        depth: depth,
      );
      nodesList.add(node);

      // Recursively add children
      final children = item['Children'] as List<dynamic>?;
      if (children != null && children.isNotEmpty) {
        _buildAccountTreeFromResponse(
          children,
          username,
          item['ID'] as String?,
          nodesList,
          depth + 1,
        );
      }
    }
  }

  /// Cache a retrieved password with encryption
  Future<void> cachePassword({
    required String accountId,
    required String accountName,
    required String passwordValue,
    String? usernameParam,
    DateTime? accountExpirationDate,
    DateTime? accountCreatedDate,
  }) async {
    if (databaseService == null || dataEncryptionService == null) {
      appLog('[DB] Services not available, skipping password caching');
      return;
    }

    try {
      final targetUsername = usernameParam ?? username;
      appLog('[DB_CACHE] Starting password cache: accountId=$accountId, username=$targetUsername, accountExpirationDate=$accountExpirationDate');
      
      if (targetUsername == null) {
        appLog('[DB_CACHE] ERROR: No username available for caching password');
        return;
      }

      // Encrypt the password for this user
      appLog('[DB_CACHE] Encrypting password for username=$targetUsername');
      final encryptedPassword = await dataEncryptionService!.encryptData(
        passwordValue,
        targetUsername,
      );
      appLog('[DB_CACHE] Encrypted password length=${encryptedPassword.length}');

      // Set cache expiry based on account expiration:
      // - If account has no expiration date, cache indefinitely (expiresAt = null)
      // - If account has expiration date, use that as the cache expiry
      final cacheExpiresAt = accountExpirationDate;
      
      // Create cache entry
      final cachedPassword = CachedPassword(
        id: 0, // Will be auto-generated by SQLite
        username: targetUsername,
        accountId: accountId,
        accountName: accountName,
        encryptedPassword: encryptedPassword,
        cachedAt: DateTime.now(),
        expiresAt: cacheExpiresAt,
        accountExpirationDate: accountExpirationDate,
        accountCreatedDate: accountCreatedDate,
      );

      appLog('[DB_CACHE] Inserting into database: username=$targetUsername, accountId=$accountId, accountExpirationDate=$accountExpirationDate');
      // Store in database
      await databaseService!.insertCachedPassword(cachedPassword);
      appLog('[DB_CACHE] ✅ Successfully cached password for account $accountId with username=$targetUsername');
    } catch (e) {
      appLog('[DB_CACHE] ❌ CRITICAL ERROR caching password for account $accountId: $e');
      appLog('[DB_CACHE] Stack trace: $e');
      rethrow; // Re-throw so caller knows the cache failed
    }
  }

  /// Get cached password if available and not expired
  Future<String?> getCachedPassword({
    required String accountId,
    String? usernameParam,
    bool isOfflineMode = false,
  }) async {
    if (databaseService == null || dataEncryptionService == null) {
      appLog('[DB_RETRIEVE] ❌ Services not available: db=${databaseService!=null}, encryption=${dataEncryptionService!=null}');
      return null;
    }

    try {
      final targetUsername = usernameParam ?? username;
      appLog('[DB_RETRIEVE] Looking for cached password: accountId=$accountId, username=$targetUsername, param=$usernameParam, serviceUsername=$username, isOfflineMode=$isOfflineMode');
      
      if (targetUsername == null) {
        appLog('[DB_RETRIEVE] ❌ ERROR: No username available (param=$usernameParam, service=$username)');
        return null;
      }

      appLog('[DB_RETRIEVE] Calling databaseService.getCachedPassword($targetUsername, $accountId)');
      final cached = await databaseService!.getCachedPassword(
        targetUsername,
        accountId,
      );

      appLog('[DB_RETRIEVE] Database returned: cached=${cached != null ? "FOUND" : "NULL"}');
      
      if (cached == null) {
        appLog('[DB_RETRIEVE] ❌ No cached password found in database for accountId=$accountId, username=$targetUsername');
        return null;
      }
      
      appLog('[DB_RETRIEVE] Found cached password entry: cachedAt=${cached.cachedAt}, expiresAt=${cached.expiresAt}, accountExpirationDate=${cached.accountExpirationDate}, hasEncrypted=${cached.encryptedPassword.isNotEmpty}');

      // Check if the ACCOUNT itself is expired (based on account's ExpirationDate)
      // In offline mode, still show the password but with a warning
      // In online mode, also still show the password (don't block it completely)
      final isAccountExpired = cached.isAccountExpired;
      
      if (isAccountExpired && !isOfflineMode) {
        appLog('[DB_RETRIEVE] ⏰ ACCOUNT EXPIRED for accountId=$accountId (account expires at ${cached.accountExpirationDate})');
        // Still return the password; the UI shows the expiry warning
      }

      // Check if the CACHE itself (password storage) is expired
      // In offline mode, ignore cache expiry - use whatever cached data is available
      // In online mode, check if cache has expired
      if (cached.isExpired && !isOfflineMode) {
        appLog('[DB_RETRIEVE] ⏰ CACHE EXPIRED for accountId=$accountId (cache expires at ${cached.expiresAt})');
        return null;
      }
      
      if (cached.isExpired && isOfflineMode) {
        appLog('[DB_RETRIEVE] ⏰ CACHE EXPIRED but in offline mode - using anyway for accountId=$accountId');
      }

      // Decrypt the password
      appLog('[DB_RETRIEVE] Decrypting password for username=$targetUsername, encrypted length=${cached.encryptedPassword.length}');
      final decrypted = await dataEncryptionService!.decryptData(
        cached.encryptedPassword,
        targetUsername,
      );

      // Re-encrypt entries written with the old username-derived key
      if (dataEncryptionService!.isLegacyFormat(cached.encryptedPassword)) {
        await _reencryptCachedPassword(cached, decrypted, targetUsername);
      }
      
      // Always return the plain password. The UI shows the expiry warning from
      // the account's ExpirationDate; it must not be encoded into the value,
      // or it gets displayed/copied as part of the password.
      if (isAccountExpired) {
        appLog('[DB_RETRIEVE] ✅ Retrieved decrypted password for accountId=$accountId (account expired)');
        return decrypted;
      }

      appLog('[DB_RETRIEVE] ✅ Successfully retrieved and decrypted password for accountId=$accountId (decrypted length=${decrypted.length})');
      return decrypted;
    } catch (e) {
      appLog('[DB_RETRIEVE] ❌ Error retrieving cached password: $e');
      appLog('[DB_RETRIEVE] Stack trace: ${StackTrace.current}');
      return null;
    }
  }

  /// Replace a legacy-encrypted cache entry with one encrypted under the
  /// user's secure-storage key. Failures are non-fatal (entry stays readable).
  Future<void> _reencryptCachedPassword(
    CachedPassword cached,
    String plaintext,
    String targetUsername,
  ) async {
    try {
      final reencrypted = await dataEncryptionService!.encryptData(plaintext, targetUsername);
      await databaseService!.insertCachedPassword(
        cached.copyWith(encryptedPassword: reencrypted),
      );
      appLog('[DB_MIGRATE] Re-encrypted cached password for account ${cached.accountId}');
    } catch (e) {
      appLog('[DB_MIGRATE] Could not re-encrypt account ${cached.accountId}: $e');
    }
  }

  /// Re-encrypt every cached password still stored in the legacy format
  /// (key derived from the username). Call once after login.
  Future<int> migrateLegacyCachedPasswords({String? usernameParam}) async {
    final targetUsername = usernameParam ?? username;
    if (databaseService == null || dataEncryptionService == null || targetUsername == null) {
      return 0;
    }

    var migrated = 0;
    try {
      final entries = await databaseService!.getCachedPasswordsForUser(targetUsername);
      for (final cached in entries) {
        if (!dataEncryptionService!.isLegacyFormat(cached.encryptedPassword)) continue;
        try {
          final plaintext = await dataEncryptionService!.decryptData(
            cached.encryptedPassword,
            targetUsername,
          );
          await _reencryptCachedPassword(cached, plaintext, targetUsername);
          migrated++;
        } catch (e) {
          // Undecryptable leftovers are useless and only expose ciphertext
          appLog('[DB_MIGRATE] Dropping unreadable legacy entry ${cached.accountId}');
          await databaseService!.deleteCachedPassword(targetUsername, cached.accountId);
        }
      }
    } catch (e) {
      appLog('[DB_MIGRATE] Migration failed: $e');
    }
    if (migrated > 0) {
      appLog('[DB_MIGRATE] Re-encrypted $migrated cached password(s)');
    }
    return migrated;
  }

  /// Clear all cached passwords for the current user
  Future<void> clearCachedPasswords({String? usernameParam}) async {
    if (databaseService == null) return;

    try {
      final targetUsername = usernameParam ?? username;
      if (targetUsername == null) return;

      await databaseService!.deleteCachedPasswordsForUser(targetUsername);
      appLog('[DB] Cleared cached passwords for user $targetUsername');
    } catch (e) {
      appLog('[DB] Error clearing cached passwords: $e');
    }
  }

  /// Clear expired cached passwords
  Future<void> clearExpiredCachedPasswords() async {
    if (databaseService == null || username == null) return;

    try {
      await databaseService!.clearExpiredCachedPasswords(username!);
      appLog('[DB] Cleared expired cached passwords for user=$username');
    } catch (e) {
      appLog('[DB] Error clearing expired passwords: $e');
    }
  }

  /// Clear authentication
  void logout() {
    appLog('[AUTH] 🔑 LOGOUT STARTING: hasCertToken=${_currentToken != null}, hasSessionToken=${_sessionToken != null}');
    _currentToken = null;
    _sessionToken = null;
    appLog('[AUTH] 🔑 LOGOUT COMPLETE');
  }

  /// Extract tree structure from user preferences
  Map<String, dynamic>? _extractTreeFromPreferences(Map<String, dynamic> userData, String preferenceName) {
    try {
      final preferences = userData['Preferences'];
      if (preferences is! List) {
        appLog('[TREE] No Preferences found in user data');
        return null;
      }

      // Find the tree preference of the active vault type
      Map<String, dynamic>? treePreference;
      for (var pref in preferences) {
        if (pref is Map<String, dynamic> && pref['Name'] == preferenceName) {
          treePreference = pref;
          break;
        }
      }

      if (treePreference == null) {
        appLog('[TREE] No $preferenceName preference found');
        return null;
      }

      final treeString = treePreference['Value'];
      if (treeString is! String) {
        appLog('[TREE] Tree preference Value is not a string');
        return null;
      }

      // Parse the tree JSON string
      final treeParsed = jsonDecode(treeString);
      appLog('[TREE] Successfully parsed tree structure');
      
      // Log RAW tree structure for debugging folder issues
      appLog('[TREE] ====== RAW TREE STRUCTURE FROM API ======');
      try {
        appLog('[TREE] Raw JSON: $treeParsed');
        if (treeParsed is List) {
          appLog('[TREE] Tree is List with ${(treeParsed).length} root nodes');
          for (int i = 0; i < (treeParsed).length; i++) {
            final node = (treeParsed)[i];
            if (node is Map<String, dynamic>) {
              appLog('[TREE] Root node [$i]: name=${node['folderName'] ?? node['Name'] ?? 'Unknown'}, keys=${node.keys.toList()}');
              _logTreeNode(node, '  ');
            }
          }
        } else if (treeParsed is Map<String, dynamic>) {
          appLog('[TREE] Tree is Map with keys=${treeParsed.keys.toList()}');
          if (treeParsed.containsKey('tree')) {
            final tree = treeParsed['tree'];
            if (tree is List) {
              appLog('[TREE] tree.value has ${(tree).length} items');
              for (int i = 0; i < (tree).length; i++) {
                final node = (tree)[i];
                if (node is Map<String, dynamic>) {
                  appLog('[TREE] Root node [$i]: name=${node['folderName'] ?? node['Name'] ?? 'Unknown'}, keys=${node.keys.toList()}');
                  _logTreeNode(node, '  ');
                }
              }
            }
          }
        }
      } catch (e) {
        appLog('[TREE] Could not log tree structure: $e');
      }
      appLog('[TREE] ====== END RAW TREE ======');
      
      return {'tree': treeParsed};
    } catch (e) {
      appLog('[TREE] Error extracting tree from preferences: $e');
      return null;
    }
  }

  /// Recursively log tree node structure for debugging
  void _logTreeNode(Map<String, dynamic> node, String indent) {
    final name = node['folderName'] ?? node['Name'] ?? 'Unknown';
    final hasFolderId = node.containsKey('folderId');
    final hasFolderName = node.containsKey('folderName');
    final hasId = node.containsKey('Id');
    final hasChildren = (node['children'] as List?)?.isNotEmpty ?? false;
    final childCount = (node['children'] as List?)?.length ?? 0;
    
    appLog('[TREE] $indent- "$name" (type=${hasFolderId ? 'folderId' : hasFolderName ? 'folderName' : 'other'}, Id=$hasId, children=$childCount)');
    
    if (hasChildren) {
      final children = node['children'] as List;
      for (int i = 0; i < children.length; i++) {
        final child = children[i];
        if (child is Map<String, dynamic>) {
          _logTreeNode(child, '$indent  ');
        }
      }
    }
  }
}

/// Data class to hold accounts response with endpoint information
class AccountsDataResponse {
  final List<dynamic> accounts;
  final String endpoint; // VaultType.accountsEndpoint, or empty offline
  final String folderName; // VaultType.displayName, or 'Offline'
  final Map<String, dynamic>? treeData; // Tree structure from preferences
  final VaultType? vaultType; // Null for data loaded from the offline cache

  AccountsDataResponse({
    required this.accounts,
    required this.endpoint,
    required this.folderName,
    this.treeData,
    this.vaultType,
  });
}

/// A user or group a vault entry is shared with, or a user it can be shared
/// with.
class VaultShare {
  const VaultShare({
    required this.id,
    required this.name,
    required this.displayName,
    this.kind = 'User',
    this.expires,
  });

  final int id;
  final String name;
  final String displayName;

  /// Safeguard's `PrincipalKind`: `User` or `Group`.
  final String kind;

  /// When the share ends, or null if it does not.
  final DateTime? expires;

  bool get isGroup => kind == 'Group';

  /// "Display Name (name)", or just one of them when they are the same.
  String get label =>
      displayName.isEmpty || displayName == name ? name : '$displayName ($name)';
}

/// Users from `Me/PersonalAccounts/ShareWithUsers` (kind `User`) or groups
/// from `Me/Certificates/ShareWithUserGroups` (kind `Group`).
List<VaultShare> parseShareCandidates(dynamic data, {required String kind}) {
  if (data is! List) return <VaultShare>[];
  return [
    for (final item in data)
      if (item is Map<String, dynamic> && item['Id'] is int)
        VaultShare(
          id: item['Id'] as int,
          name: (item['Name'] ?? '').toString(),
          displayName: (item['DisplayName'] ?? item['Name'] ?? '').toString(),
          kind: kind,
        ),
  ];
}

/// Shares from `Me/EnterpriseAccounts/{id}/Shares`.
List<VaultShare> parseEnterpriseShares(dynamic data) {
  if (data is! List) return const [];
  return [
    for (final share in data)
      if (share is Map<String, dynamic> && share['Id'] is int)
        VaultShare(
          id: share['Id'] as int,
          name: (share['Name'] ?? '').toString(),
          displayName: (share['DisplayName'] ?? share['Name'] ?? '').toString(),
          kind: (share['PrincipalKind'] ?? 'User').toString(),
          expires: DateTime.tryParse((share['ShareExpirationDate'] ?? '').toString()),
        ),
  ];
}

/// The JSON body that shares an entry with [target]: one element of the
/// Enterprise `Shares/Add` list, or the Personal `Share` object. [expires]
/// is sent in UTC; without it Safeguard applies its default period.
Map<String, dynamic> shareRequestBody(VaultShare target, VaultType vaultType, DateTime? expires) {
  final body = vaultType == VaultType.enterprise
      ? <String, dynamic>{'Id': target.id, 'PrincipalKind': target.kind}
      : <String, dynamic>{'SharedWithId': target.id};
  if (expires != null) body['ShareExpirationDate'] = expires.toUtc().toIso8601String();
  return body;
}

/// The share of a Personal entry, from its `SharedWithId` and
/// `SharedWithUser` fields.
List<VaultShare> parsePersonalShares(dynamic account) {
  if (account is! Map<String, dynamic>) return const [];
  final id = account['SharedWithId'];
  if (id is! int) return const [];
  final user = account['SharedWithUser'];
  final name = user is Map ? (user['Name'] ?? '').toString() : '';
  final displayName = user is Map ? (user['DisplayName'] ?? user['Name'] ?? '').toString() : '';
  return [
    VaultShare(
      id: id,
      name: name.isEmpty ? 'User $id' : name,
      displayName: displayName,
      expires: DateTime.tryParse((account['ShareExpirationDate'] ?? '').toString()),
    ),
  ];
}

/// The two password vault types of a Safeguard appliance. Only one is
/// enabled at a time, and an administrator can switch between them.
enum VaultType {
  enterprise(
    accountsEndpoint: '/service/core/v4/Me/EnterpriseAccounts',
    treePreference: 'enterpriseVault.tree',
    displayName: 'Enterprise Vault',
  ),
  personal(
    accountsEndpoint: '/service/core/v4/Me/PersonalAccounts',
    displayName: 'Personal Vault',
  );

  const VaultType({
    required this.accountsEndpoint,
    this.treePreference,
    required this.displayName,
  });

  /// Lists the vault's accounts; `$accountsEndpoint/{id}/Password` reads one password.
  final String accountsEndpoint;

  /// User preference holding the vault's folder tree, if the user made
  /// folders. Null for the Personal vault, which has no folders.
  final String? treePreference;

  final String displayName;

  /// The vault type an accounts endpoint belongs to, or null if unknown.
  static VaultType? fromEndpoint(String endpoint) {
    for (final type in values) {
      if (endpoint.startsWith(type.accountsEndpoint)) return type;
    }
    return null;
  }
}

/// A folder tree in the shape of Safeguard's `enterpriseVault.tree`
/// preference: one folder named after [type] that holds every account.
/// Returns null when there are no accounts, so the vault shows "no data".
Map<String, dynamic>? buildFlatVaultTree(VaultType type, List<dynamic> accounts) {
  final children = <Map<String, dynamic>>[];
  for (final account in accounts) {
    if (account is! Map<String, dynamic>) continue;
    final id = account['Id'] ?? account['id'];
    if (id == null) continue;
    // `enterpriseAccountId` is the key Safeguard's tree uses for an account
    // node; here it holds the account ID of either vault type.
    children.add({'parentId': 'root', 'enterpriseAccountId': id});
  }
  if (children.isEmpty) return null;
  return {
    'tree': [
      {'folderId': 'root', 'folderName': type.displayName, 'children': children},
    ],
  };
}

/// The folder tree to show: [treeData] (Safeguard's stored folder tree) with
/// every account in [accounts] that it does not mention added to its first
/// top-level folder, or a flat tree from [buildFlatVaultTree] when there is
/// no stored tree or it has no top-level folder.
///
/// The stored tree is a separate user preference that Safeguard does not
/// update when an entry is deleted, so it can still list entries that no
/// longer exist. Those are left out; otherwise they show as "Unknown"
/// entries that cannot be opened or deleted. Folders are kept.
Map<String, dynamic>? completeVaultTree(
  VaultType type,
  Map<String, dynamic>? treeData,
  List<dynamic> accounts,
) {
  final storedRoots = treeData?['tree'];
  if (storedRoots is! List) return buildFlatVaultTree(type, accounts);

  final existing = accounts
      .whereType<Map<String, dynamic>>()
      .map((a) => (a['Id'] ?? a['id'])?.toString())
      .whereType<String>()
      .toSet();
  final listed = <String>{};
  List<dynamic> prune(List<dynamic> nodes) {
    final kept = <dynamic>[];
    for (final node in nodes) {
      if (node is! Map<String, dynamic>) {
        kept.add(node);
        continue;
      }
      final id = (node['enterpriseAccountId'] ?? node['accountId'])?.toString();
      if (id != null) {
        if (!existing.contains(id)) {
          appLog('[TREE] Leaving out entry $id: listed in the folder tree but not in the vault');
          continue;
        }
        listed.add(id);
      }
      final children = node['children'];
      kept.add(children is List ? {...node, 'children': prune(children)} : node);
    }
    return kept;
  }

  final roots = prune(storedRoots);
  final topFolder = roots.whereType<Map<String, dynamic>>().firstWhereOrNull((n) => n.containsKey('folderId'));
  if (topFolder == null) return buildFlatVaultTree(type, accounts);
  final result = {...treeData!, 'tree': roots};

  final missing = accounts
      .whereType<Map<String, dynamic>>()
      .map((a) => a['Id'] ?? a['id'])
      .where((id) => id != null && !listed.contains(id.toString()))
      .toList();
  if (missing.isEmpty) return result;

  final children = [...?(topFolder['children'] as List?)];
  for (final id in missing) {
    children.add({'parentId': topFolder['folderId'], 'enterpriseAccountId': id});
  }
  topFolder['children'] = children;
  return result;
}

/// [tree] (the stored Enterprise folder layout) without the folder
/// [folderId]. Throws a [StateError] with a message for the user if there
/// is no such folder, if it is a top folder (Safeguard needs it and reports
/// an error before rebuilding it), or if it still holds a subfolder or an
/// entry that is in [existingAccountIds]. References to entries no longer in the vault
/// (see [completeVaultTree]) do not count and are removed with the folder.
/// [tree] itself is not changed.
List<dynamic> removeEmptyFolder(List<dynamic> tree, String folderId, Set<String> existingAccountIds) {
  var found = false;
  List<dynamic> without(List<dynamic> nodes, {required bool top}) {
    final kept = <dynamic>[];
    for (final node in nodes) {
      if (node is Map<String, dynamic> && node['folderId']?.toString() == folderId) {
        if (top) throw StateError('The top folder cannot be deleted.');
        found = true;
        final children = node['children'] is List ? node['children'] as List : const [];
        for (final child in children.whereType<Map<String, dynamic>>()) {
          if (child.containsKey('folderId')) {
            throw StateError('The folder still contains a folder.');
          }
          final id = (child['enterpriseAccountId'] ?? child['accountId'])?.toString();
          if (id != null && existingAccountIds.contains(id)) {
            throw StateError('The folder still contains an entry.');
          }
        }
        continue;
      }
      if (node is Map<String, dynamic> && node['children'] is List) {
        kept.add({...node, 'children': without(node['children'] as List, top: false)});
      } else {
        kept.add(node);
      }
    }
    return kept;
  }

  final result = without(tree, top: true);
  if (!found) throw StateError('The folder no longer exists.');
  return result;
}

/// [tree] (the stored Enterprise folder layout) with a new folder [name]
/// (trimmed), Id [folderId], inside the folder [parentFolderId]. The new
/// folder is stored the way Safeguard stores an empty folder, without a
/// `children` list. Throws a [StateError] with a message for the user if the
/// name is empty, the parent folder no longer exists, or it already holds a
/// folder with that name. [tree] itself is not changed.
List<dynamic> addFolder(List<dynamic> tree, String parentFolderId, String name, String folderId) {
  final folderName = name.trim();
  if (folderName.isEmpty) throw StateError('Enter a folder name.');
  var found = false;
  List<dynamic> withFolder(List<dynamic> nodes) {
    final result = <dynamic>[];
    for (final node in nodes) {
      if (node is! Map<String, dynamic>) {
        result.add(node);
        continue;
      }
      final children = node['children'] is List ? node['children'] as List : const [];
      if (node['folderId']?.toString() == parentFolderId) {
        found = true;
        final taken = children.whereType<Map<String, dynamic>>().any((c) =>
            c.containsKey('folderId') &&
            c['folderName']?.toString().toLowerCase() == folderName.toLowerCase());
        if (taken) throw StateError('A folder named "$folderName" already exists there.');
        result.add({
          ...node,
          'children': [
            ...children,
            {'parentId': node['folderId'], 'folderId': folderId, 'folderName': folderName},
          ],
        });
      } else if (node['children'] is List) {
        result.add({...node, 'children': withFolder(children)});
      } else {
        result.add(node);
      }
    }
    return result;
  }

  final result = withFolder(tree);
  if (!found) throw StateError('The folder no longer exists.');
  return result;
}

/// [tree] (the stored Enterprise folder layout) with the entry [accountId]
/// listed in the folder [folderId] only. Every other place the layout lists
/// it is removed; an entry the layout did not list yet (Safeguard does not
/// always add new entries) is simply added. The Id is stored as a number,
/// as Safeguard stores it. Throws a [StateError] with a message for the
/// user if the folder no longer exists or the entry is already there.
/// [tree] itself is not changed.
List<dynamic> moveEntry(List<dynamic> tree, String accountId, String folderId) {
  bool isEntry(dynamic n) =>
      n is Map<String, dynamic> && (n['enterpriseAccountId'] ?? n['accountId'])?.toString() == accountId;
  var found = false;
  List<dynamic> moved(List<dynamic> nodes) {
    final result = <dynamic>[];
    for (final node in nodes) {
      if (isEntry(node)) continue;
      if (node is! Map<String, dynamic>) {
        result.add(node);
        continue;
      }
      final original = node['children'] is List ? node['children'] as List : null;
      if (node['folderId']?.toString() == folderId) {
        found = true;
        if (original != null && original.any(isEntry)) {
          throw StateError('The entry is already in that folder.');
        }
        result.add({
          ...node,
          'children': [
            ...moved(original ?? const []),
            {'parentId': node['folderId'], 'enterpriseAccountId': int.tryParse(accountId) ?? accountId},
          ],
        });
      } else if (original != null) {
        result.add({...node, 'children': moved(original)});
      } else {
        result.add(node);
      }
    }
    return result;
  }

  final result = moved(tree);
  if (!found) throw StateError('The folder no longer exists.');
  return result;
}

/// [tree] (the stored Enterprise folder layout) without the entry
/// [accountId], wherever it is listed, or null if the layout does not list
/// it (so nothing needs to be written). Folders are kept as they are.
/// [tree] itself is not changed.
List<dynamic>? removeEntry(List<dynamic> tree, String accountId) {
  bool isEntry(dynamic n) =>
      n is Map<String, dynamic> && (n['enterpriseAccountId'] ?? n['accountId'])?.toString() == accountId;
  var found = false;
  List<dynamic> without(List<dynamic> nodes) {
    final result = <dynamic>[];
    for (final node in nodes) {
      if (isEntry(node)) {
        found = true;
        continue;
      }
      if (node is Map<String, dynamic> && node['children'] is List) {
        result.add({...node, 'children': without(node['children'] as List)});
      } else {
        result.add(node);
      }
    }
    return result;
  }

  final result = without(tree);
  return found ? result : null;
}

/// [tree] (the stored Enterprise folder layout) with the folder [folderId]
/// renamed to [name] (trimmed). Top folders can be renamed too; only the
/// name changes. Throws a [StateError] with a message for the user if the
/// name is empty, the folder no longer exists, or another folder next to it
/// already has that name (ignoring case). [tree] itself is not changed.
List<dynamic> renameFolder(List<dynamic> tree, String folderId, String name) {
  final folderName = name.trim();
  if (folderName.isEmpty) throw StateError('Enter a folder name.');
  List<dynamic> renamed(List<dynamic> nodes) {
    final isHere = nodes.whereType<Map<String, dynamic>>().any((n) => n['folderId']?.toString() == folderId);
    if (isHere) {
      final taken = nodes.whereType<Map<String, dynamic>>().any((n) =>
          n.containsKey('folderId') &&
          n['folderId']?.toString() != folderId &&
          n['folderName']?.toString().toLowerCase() == folderName.toLowerCase());
      if (taken) throw StateError('A folder named "$folderName" already exists there.');
    }
    return [
      for (final node in nodes)
        if (node is Map<String, dynamic> && node['folderId']?.toString() == folderId)
          {...node, 'folderName': folderName}
        else if (node is Map<String, dynamic> && node['children'] is List)
          {...node, 'children': renamed(node['children'] as List)}
        else
          node,
    ];
  }

  final result = renamed(tree);
  if (!_containsFolder(result, folderId)) throw StateError('The folder no longer exists.');
  return result;
}

bool _containsFolder(List<dynamic> nodes, String folderId) => nodes.whereType<Map<String, dynamic>>().any((n) =>
    n['folderId']?.toString() == folderId || (n['children'] is List && _containsFolder(n['children'] as List, folderId)));

/// A random version 4 UUID, the form Safeguard uses for folder Ids.
String newFolderId([Random? random]) {
  final r = random ?? Random.secure();
  final bytes = List<int>.generate(16, (_) => r.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// Error message when neither vault type could be read.
///
/// [failures] holds the failed reply for each vault type tried. Safeguard
/// answers 400 with "... Password Vault is not enabled ..." (code 61054 for
/// Enterprise) for the type that is switched off. Any other failure, such as
/// an expired login, missing permission or a server error, is the one worth
/// showing.
String vaultUnavailableMessage(Map<VaultType, ApiResponse> failures) {
  bool isDisabled(ApiResponse r) =>
      r.statusCode == 400 && (r.body.contains('not enabled') || r.body.contains('61054'));
  final real = failures.entries.where((e) => !isDisabled(e.value)).toList();
  if (real.isEmpty) {
    return 'Neither the Enterprise nor the Personal Password Vault is enabled on the appliance. '
        'Ask your Safeguard administrator to enable one.';
  }
  final first = real.first;
  return 'Could not read the ${first.key.displayName}: '
      '${first.value.errorMessage ?? 'HTTP ${first.value.statusCode}'}';
}
