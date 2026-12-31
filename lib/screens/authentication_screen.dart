import 'package:material_ui/material_ui.dart';
import '../models/user.dart';
import '../services/user_auth_service.dart';
import '../services/biometric_auth_service.dart';
import '../services/database_service.dart';
import '../services/data_encryption_service.dart';
import '../services/security_key_service.dart';
import '../widgets/security_key_prompt.dart';
import 'package:sgpwmobile/utils/app_log.dart';
import 'package:sgpwmobile/utils/login_browser.dart';

class AuthenticationScreen extends StatefulWidget {
  final VoidCallback onLoginSuccess;
  final Function(User)? onUserSelected;
  final String? initialUsername;
  /// A note above the fields, for example why the app locked.
  final String? notice;
  /// Start the fingerprint prompt for [initialUsername] right away, if that
  /// user has it turned on.
  final bool autoBiometric;

  const AuthenticationScreen({
    super.key,
    required this.onLoginSuccess,
    this.onUserSelected,
    this.initialUsername,
    this.notice,
    this.autoBiometric = false,
  });

  @override
  State<AuthenticationScreen> createState() => _AuthenticationScreenState();
}

class _AuthenticationScreenState extends State<AuthenticationScreen> {
  late UserAuthService _userAuthService;
  late BiometricAuthService _biometricAuthService;
  late DatabaseService _databaseService;

  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  bool _isLoading = false;
  bool _isLogin = true;
  bool _showPassword = false;
  bool _showConfirmPassword = false;
  String? _errorMessage;
  bool _canUseBiometric = false;
  List<User> _registeredUsers = [];
  /// Users who turned password login off (no password field for them).
  Set<String> _passwordOffUsers = {};

  @override
  void initState() {
    super.initState();
    if (widget.initialUsername != null) {
      _usernameController.text = widget.initialUsername!;
    }
    _initializeServices();
    _startUp();
  }

  Future<void> _startUp() async {
    await Future.wait([_checkBiometric(), _loadRegisteredUsers()]);
    final username = widget.initialUsername;
    if (!widget.autoBiometric || username == null || !_canUseBiometric || !mounted) return;
    final user = _registeredUsers.where((u) => u.username == username).firstOrNull;
    if (user == null || !user.biometricEnabled) return;
    // The lock may come while the app is in the background: prompt once the
    // user is back.
    await appInForeground();
    if (mounted && !_isLoading) await _handleBiometricLogin(username);
  }

  void _initializeServices() {
    _databaseService = DatabaseService();
    _userAuthService = UserAuthService(databaseService: _databaseService);
    _biometricAuthService = BiometricAuthService(databaseService: _databaseService);
  }

  Future<void> _checkBiometric() async {
    final canUse = await _biometricAuthService.canUseBiometric();
    if (!mounted) return;
    setState(() {
      _canUseBiometric = canUse;
    });
  }

  Future<void> _loadRegisteredUsers() async {
    try {
      final users = await _userAuthService.getAllUsers();
      final encryption = DataEncryptionService();
      final off = <String>{
        for (final u in users)
          if (await encryption.isPasswordLoginDisabled(u.username)) u.username,
      };
      if (!mounted) return;
      setState(() {
        _registeredUsers = users;
        _passwordOffUsers = off;
      });
    } catch (e) {
      appLog('Error loading users: $e');
    }
  }

  Future<void> _handleLogin() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final result = await _userAuthService.login(
        username: _usernameController.text,
        password: _passwordController.text,
      );

      if (result.success && result.user != null) {
        if (mounted) {
          widget.onUserSelected?.call(result.user!);
          widget.onLoginSuccess();
        }
      } else {
        setState(() {
          _errorMessage = result.message;
        });
      }
    } catch (e) {
      setState(() {
        _errorMessage = 'Login error: ${e.toString()}';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _handleBiometricLogin(String username) async {
    // Biometric login unlocks one user's data, so it needs to know which.
    if (username.trim().isEmpty) {
      setState(() {
        _errorMessage = 'Enter your username, then tap "Use Biometric".';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final result = await _biometricAuthService.authenticateUser(
        username: username,
      );

      if (result.success && result.user != null) {
        if (mounted) {
          widget.onUserSelected?.call(result.user!);
          widget.onLoginSuccess();
        }
      } else {
        setState(() {
          _errorMessage = result.message;
        });
      }
    } catch (e) {
      setState(() {
        _errorMessage = 'Biometric auth error: ${e.toString()}';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  /// Whether the typed username belongs to a user with password login off.
  bool get _passwordOff => _passwordOffUsers.contains(_usernameController.text.trim());

  void _finishLogin(AuthResult result) {
    if (result.success && result.user != null) {
      if (mounted) {
        widget.onUserSelected?.call(result.user!);
        widget.onLoginSuccess();
      }
    } else {
      setState(() => _errorMessage = result.message);
    }
  }

  /// The typed username, or null after asking for it.
  String? _usernameFor(String what) {
    final username = _usernameController.text.trim();
    if (username.isEmpty) {
      setState(() => _errorMessage = 'Enter your username, then tap "$what".');
      return null;
    }
    return username;
  }

  /// With a username: any of that user's keys. Without one: a passkey on
  /// the key says whose it is.
  Future<void> _handleSecurityKeyLogin() async {
    final username = _usernameController.text.trim();
    if (username.isEmpty) return _handlePasskeyLogin();
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final challenge = await _userAuthService.securityKeyChallenge(username);
      if (!mounted) return;
      if (challenge == null) {
        setState(() => _errorMessage = 'No security key is registered for this user.');
        return;
      }
      final pin = await askSecurityKeyPin(context);
      if (pin == null || !mounted) return;
      final secret = await runWithSecurityKey(
        context,
        title: 'Log in with security key',
        action: (onStatus) => SecurityKeyService.getSecret(
          credentialIds: challenge.credentialIds,
          salt: challenge.salt,
          pin: pin,
          onStatus: onStatus,
        ),
      );
      if (secret == null) return;
      _finishLogin(await _userAuthService.loginWithSecurityKey(
        username,
        credentialId: secret.credentialId,
        secret: secret.secret,
      ));
    } on SecurityKeyException catch (e) {
      appLog('[LOGIN] Security key: $e');
      setState(() => _errorMessage = e.userMessage);
    } catch (e) {
      setState(() => _errorMessage = 'Login error: ${e.toString()}');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handlePasskeyLogin() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final users = await _userAuthService.passkeyUsers();
      if (!mounted) return;
      if (users.isEmpty) {
        setState(() => _errorMessage = 'Enter your username, then tap "Use Security Key".');
        return;
      }
      final pin = await askSecurityKeyPin(context);
      if (pin == null || !mounted) return;
      final matches = await runWithSecurityKey(
        context,
        title: 'Log in with security key',
        action: (onStatus) => SecurityKeyService.discover(
          users: [
            for (final u in users)
              PasskeyLookup(userHandle: u.userHandle, salt: u.salt, credentialIds: u.credentialIds),
          ],
          pin: pin,
          onStatus: onStatus,
        ),
      );
      if (matches == null || matches.isEmpty || !mounted) return;

      final names = {for (final u in users) u.userHandle: u.username};
      var match = matches.first;
      if (matches.length > 1) {
        // Several users of this phone have a passkey on this key.
        final chosen = await showDialog<PasskeyMatch>(
          context: context,
          builder: (dialogContext) => SimpleDialog(
            title: const Text('Log in as'),
            children: [
              for (final m in matches)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialogContext, m),
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                  child: Text(names[m.userHandle] ?? m.userHandle),
                ),
            ],
          ),
        );
        if (chosen == null || !mounted) return;
        match = chosen;
      }
      final username = names[match.userHandle];
      if (username == null) return;
      _usernameController.text = username;
      _finishLogin(await _userAuthService.loginWithSecurityKey(
        username,
        credentialId: match.credentialId,
        secret: match.secret,
      ));
    } on SecurityKeyException catch (e) {
      appLog('[LOGIN] Passkey: $e');
      setState(() => _errorMessage = e.userMessage);
    } catch (e) {
      setState(() => _errorMessage = 'Login error: ${e.toString()}');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleRecoveryCodeLogin() async {
    final username = _usernameFor('Use Recovery Code');
    if (username == null) return;
    final code = await askRecoveryCode(context);
    if (code == null || !mounted) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      _finishLogin(await _userAuthService.loginWithRecoveryCode(username, code));
    } catch (e) {
      setState(() => _errorMessage = 'Login error: ${e.toString()}');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleRegister() async {
    // Validate passwords match
    if (_passwordController.text != _confirmPasswordController.text) {
      setState(() {
        _errorMessage = 'Passwords do not match';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final result = await _userAuthService.register(
        username: _usernameController.text,
        password: _passwordController.text,
      );

      if (result.success && result.user != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('User created successfully. Please login.')),
          );
          _usernameController.clear();
          _passwordController.clear();
          _confirmPasswordController.clear();
          setState(() {
            _isLogin = true;
          });
          _loadRegisteredUsers();
        }
      } else {
        setState(() {
          _errorMessage = result.message;
        });
      }
    } catch (e) {
      setState(() {
        _errorMessage = 'Registration error: ${e.toString()}';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              const SizedBox(height: 24),
              Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: Image.asset(
                    'assets/images/PocketSafe.png',
                    width: 120,
                    height: 120,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Offline Safe',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 32),
              Text(
                _isLogin ? 'Login' : 'Create User',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 32),

              // Error message
              if (widget.notice != null && _errorMessage == null) ...[
                Row(
                  children: [
                    Icon(Icons.lock_clock, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(child: Text(widget.notice!)),
                  ],
                ),
                const SizedBox(height: 16),
              ],
              if (_errorMessage != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _errorMessage!,
                    style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
                  ),
                ),
              if (_errorMessage != null) const SizedBox(height: 16),

              // Username field
              TextField(
                controller: _usernameController,
                decoration: InputDecoration(
                  labelText: 'Username',
                  prefixIcon: const Icon(Icons.person),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                enabled: !_isLoading,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 16),

              // Password field
              if (!_isLogin || !_passwordOff) ...[
              TextField(
                controller: _passwordController,
                decoration: InputDecoration(
                  labelText: 'Password',
                  prefixIcon: const Icon(Icons.lock),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _showPassword ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: () {
                      setState(() {
                        _showPassword = !_showPassword;
                      });
                    },
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                obscureText: !_showPassword,
                enabled: !_isLoading,
              ),
              const SizedBox(height: 16),
              ] else ...[
                Text(
                  'Password login is off for this user. Log in with a security key or the recovery code.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
              ],

              // Confirm password field (for register)
              if (!_isLogin)
                Column(
                  children: [
                    TextField(
                      controller: _confirmPasswordController,
                      decoration: InputDecoration(
                        labelText: 'Confirm Password',
                        prefixIcon: const Icon(Icons.lock),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _showConfirmPassword
                                ? Icons.visibility_off
                                : Icons.visibility,
                          ),
                          onPressed: () {
                            setState(() {
                              _showConfirmPassword = !_showConfirmPassword;
                            });
                          },
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      obscureText: !_showConfirmPassword,
                      enabled: !_isLoading,
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Password must contain:\n'
                        '• At least 8 characters\n'
                        '• One uppercase letter\n'
                        '• One lowercase letter\n'
                        '• One number\n'
                        r'• One special character (!@#$%^&*)',
                        style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSecondaryContainer),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),

              // Login/Register button
              if (!_isLogin || !_passwordOff) ...[
              ElevatedButton(
                onPressed: _isLoading
                    ? null
                    : (_isLogin ? _handleLogin : _handleRegister),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                child: _isLoading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(_isLogin ? 'Login' : 'Create User'),
              ),
              const SizedBox(height: 16),
              ],

              // Security key and recovery code (login mode)
              if (_isLogin && SecurityKeyService.isSupported && _registeredUsers.isNotEmpty) ...[
                if (_passwordOff)
                  FilledButton.icon(
                    onPressed: _isLoading ? null : _handleSecurityKeyLogin,
                    icon: const Icon(Icons.key),
                    label: const Text('Use Security Key'),
                    style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 12)),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: _isLoading ? null : _handleSecurityKeyLogin,
                    icon: const Icon(Icons.key),
                    label: const Text('Use Security Key'),
                  ),
                Center(
                  child: TextButton(
                    onPressed: _isLoading ? null : _handleRecoveryCodeLogin,
                    child: const Text('Use Recovery Code'),
                  ),
                ),
                const SizedBox(height: 8),
              ],


              // Biometric button (if available and login mode)
              if (_canUseBiometric && _isLogin && _registeredUsers.isNotEmpty)
                OutlinedButton(
                  onPressed: _isLoading
                      ? null
                      : () => _handleBiometricLogin(_usernameController.text),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.fingerprint),
                      SizedBox(width: 8),
                      Text('Use Biometric'),
                    ],
                  ),
                ),
              if (_canUseBiometric && _isLogin && _registeredUsers.isNotEmpty)
                const SizedBox(height: 16),

              // Toggle between login/register
              Center(
                child: TextButton(
                  onPressed: _isLoading
                      ? null
                      : () {
                          setState(() {
                            _isLogin = !_isLogin;
                            _errorMessage = null;
                            _usernameController.clear();
                            _passwordController.clear();
                            _confirmPasswordController.clear();
                          });
                        },
                  child: Text(
                    _isLogin
                        ? "Don't have a user? Register"
                        : 'Already have a user? Login',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }
}
