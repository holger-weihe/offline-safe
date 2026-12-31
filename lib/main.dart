import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'models/user.dart';
import 'models/auth_token.dart';
import 'services/configuration_manager.dart';
import 'services/safeguard_service.dart';
import 'services/certificate_service.dart';
import 'services/database_service.dart';
import 'services/data_encryption_service.dart';
import 'services/avatar_service.dart';
import 'screens/authentication_screen.dart';
import 'screens/account_management_screen.dart';
import 'screens/backup_screen.dart';
import 'screens/security_key_test_screen.dart';
import 'services/backup_service.dart';
import 'services/pending_vault_store.dart';
import 'services/app_lock.dart';
import 'screens/setup_screen.dart';
import 'screens/vaults_screen.dart';
import 'services/local_vault_store.dart';
import 'services/vault_type_store.dart';
import 'models/local_vault.dart';
import 'utils/storage_scope.dart';
import 'package:sgpwmobile/utils/app_log.dart';
import 'utils/secure_clipboard.dart';

import 'screens/account_passwords_screen.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Offline Safe',
      // Follows the system's light or dark setting.
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      themeMode: ThemeMode.system,
      // Any touch anywhere, also on pushed screens and dialogs, counts as use
      // for the idle lock.
      builder: (context, child) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => AppLock.activity(),
        onPointerMove: (_) => AppLock.activity(),
        onPointerSignal: (_) => AppLock.activity(),
        child: child,
      ),
      home: const AppNavigator(),
    );
  }
}

class AppNavigator extends StatefulWidget {
  const AppNavigator({super.key});

  @override
  State<AppNavigator> createState() => _AppNavigatorState();
}

class _AppNavigatorState extends State<AppNavigator> with WidgetsBindingObserver {
  // Authentication services
  late DatabaseService _databaseService;
  late ConfigurationManager _configManager;
  late CertificateService _certificateService;
  late DataEncryptionService _dataEncryptionService;

  // App services
  late SafeguardService _safeguardService;
  late AvatarService _avatarService;
  AuthToken? _currentSessionToken; // Session token, kept across service recreation

  // State
  User? _currentUser;
  /// Username to pre-fill on the login screen after "Switch User".
  String? _loginUsername;
  /// Shown on the login screen after the app locked itself; the login
  /// screen then also starts the fingerprint prompt.
  String? _lockNotice;
  int _lockCount = 0;
  // Idle lock: checks every few seconds; see [AppLock].
  Timer? _lockTicker;
  DateTime? _backgroundSince;
  bool _backgroundExempt = false;
  // The lock came while a backup or restore was running.
  bool _lockWhenFree = false;
  String? _lastTypedText;
  bool _isInitialized = false;
  bool _safeguardServiceReady = false; // Track if SafeguardService is initialized
  /// Screens in the IndexedStack: 0 Safeguard Setup, 1 Password Vault, 2 Vaults.
  static const int _setupIndex = 0;
  static const int _passwordVaultIndex = 1;
  static const int _vaultsIndex = 2;
  int _currentScreenIndex = _vaultsIndex; // Start at the Vaults list
  // When Back was last pressed on the Vaults list; a second press within
  // [_exitWindow] closes the app.
  DateTime? _lastBackOnVaults;
  static const _exitWindow = Duration(seconds: 2);
  /// Set when a Safeguard vault was opened or created before it was set up:
  /// the first successful Setup save then opens its Password Vault.
  bool _openVaultAfterSetup = false;
  // A Safeguard vault just created from the Vaults list whose Setup has not
  // been saved yet. It is removed again if the user leaves Setup without
  // saving, so no half-made vault stays in the list.
  LocalVault? _pendingNewVault;
  GlobalKey<State<AccountPasswordsScreen>> _accountPasswordsKey = GlobalKey();
  GlobalKey<SetupScreenState> _setupKey = GlobalKey();

  /// The Safeguard vault whose Setup and Password Vault are shown, and its
  /// storage scope. Only one Safeguard appliance is connected at a time.
  LocalVault? _activeVault;
  String? _activeScope;

  /// Bumped to make the Vaults list reload.
  int _vaultsRefresh = 0;
  // Passed to the vault screen; goes up each time a vault is opened.
  int _vaultOpenCount = 0;
  String? _avatarBase64;

  final Map<int, String> _screenTitles = {
    _setupIndex: 'Safeguard Setup',
    _passwordVaultIndex: 'Password Vault',
    _vaultsIndex: 'Vaults',
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onKey);
    _lockTicker = Timer.periodic(const Duration(seconds: 5), (_) => _checkIdle());
    _initializeApp();
  }

  bool _onKey(KeyEvent event) {
    AppLock.activity();
    return false;
  }

  /// Typing on the on-screen keyboard is not a touch the app sees, so a
  /// change in the focused text field counts as use too.
  void _noteTyping() {
    final context = FocusManager.instance.primaryFocus?.context;
    final text = context?.findAncestorStateOfType<EditableTextState>()?.textEditingValue.text;
    if (text != null && _lastTypedText != null && text != _lastTypedText) {
      AppLock.activity();
    }
    _lastTypedText = text;
  }

  void _checkIdle() {
    if (_currentUser == null) return;
    if (AppLock.isHeld) return;
    if (_lockWhenFree) {
      _lock('after the backup or restore');
      return;
    }
    _noteTyping();
    if (AppLock.idleExpired(
      lastActivity: AppLock.lastActivity,
      now: DateTime.now(),
      minutes: AppLock.idleMinutes,
      held: false,
    )) {
      _lock('idle');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        if (_backgroundSince == null) {
          _backgroundSince = DateTime.now();
          _backgroundExempt = AppLock.isAway;
        } else if (AppLock.isAway) {
          _backgroundExempt = true;
        }
      case AppLifecycleState.resumed:
        final since = _backgroundSince;
        final exempt = _backgroundExempt || AppLock.isAway;
        _backgroundSince = null;
        _backgroundExempt = false;
        if (since != null &&
            _currentUser != null &&
            AppLock.lockOnResume(inBackground: DateTime.now().difference(since), exempt: exempt)) {
          _lock('background');
        } else {
          AppLock.activity();
        }
      default:
        break;
    }
  }

  /// Locks like a logout, with the username already filled in on the login
  /// screen. A running backup or restore finishes first.
  void _lock(String reason) {
    final user = _currentUser;
    if (user == null || !mounted) return;
    if (AppLock.isHeld) {
      _lockWhenFree = true;
      return;
    }
    _lockWhenFree = false;
    appLog('[LOCK] Locked: $reason');
    // Close screens and dialogs opened on top, such as an entry being edited.
    Navigator.of(context).popUntil((route) => route.isFirst);
    _handleLogout();
    setState(() {
      _loginUsername = user.username;
      _lockCount++;
      _lockNotice = reason == 'idle'
          ? 'Locked after ${AppLock.idleMinutes} ${AppLock.idleMinutes == 1 ? 'minute' : 'minutes'} without use.'
          : 'Locked to protect your data. Log in again to continue.';
    });
  }

  Future<void> _initializeApp() async {
    // Initialize all services
    _databaseService = DatabaseService();
    _certificateService = CertificateService();
    _dataEncryptionService = DataEncryptionService();
    _configManager = ConfigurationManager();

    // Listen to configuration changes (e.g., when config is cleared)
    _configManager.addListener(_onConfigurationChanged);

    // Database is ready, process complete
    setState(() {
      _isInitialized = true;
    });
  }

  void _onConfigurationChanged() {
    // Rebuild when configuration changes (e.g., config cleared)
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _configManager.removeListener(_onConfigurationChanged);
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _lockTicker?.cancel();
    super.dispose();
  }

  Future<void> _onLoginSuccess(User user) async {
    AppLock.idleMinutes = await IdleLockStore().load(user.username);
    AppLock.activity();
    _lockWhenFree = false;
    setState(() {
      _lockNotice = null;
      _currentUser = user;
      _currentScreenIndex = _vaultsIndex; // The Vaults list comes first
      _openVaultAfterSetup = false;
    });
    await _loadUserServices();
  }

  Future<void> _loadUserServices() async {
    if (_currentUser == null) return;
    final username = _currentUser!.username;

    // Initialize avatar service and load avatar
    _avatarService = AvatarService();
    await _loadMainAvatar();

    // A Safeguard setup from before vaults were added becomes a Safeguard
    // vault named "Safeguard".
    try {
      final hasSetup = await _configManager.storedServerAddress(username) != null;
      await _vaultStore(username).adoptExistingSafeguardSetup(hasSetup: hasSetup);
    } catch (e) {
      appLog('[MAIN] Could not list the existing Safeguard setup as a vault: $e');
    }
    await _removeNeverSavedVaults(username);
    if (mounted) setState(() => _vaultsRefresh++);
  }

  /// Removes Safeguard vaults whose Setup was never saved, for example
  /// because Android ended the app while a file picker was open, or the user
  /// logged out during Setup.
  Future<void> _removeNeverSavedVaults(String username) async {
    final pending = PendingVaultStore();
    final ids = await pending.load(username);
    if (ids.isEmpty) return;
    try {
      final vaults = await _vaultStore(username).listVaults();
      for (final id in ids) {
        final matches = vaults.where((v) => v.id == id && v.isSafeguard);
        if (matches.isNotEmpty) {
          final vault = matches.first;
          final scope = StorageScope.forSafeguardVault(username, vault.id);
          final saved = await _configManager.storedServerAddress(scope) != null;
          if (!saved) {
            appLog('[VAULTS] Removing the never-saved Safeguard vault "${vault.name}"');
            await _deleteSafeguardData(vault);
            await _vaultStore(username).deleteVault(vault.id);
          }
        }
        await pending.remove(username, id);
      }
    } catch (e) {
      appLog('[VAULTS] Could not remove never-saved vaults: $e');
    }
  }

  LocalVaultStore _vaultStore(String username) => LocalVaultStore(
        databaseService: _databaseService,
        encryptionService: _dataEncryptionService,
        username: username,
      );

  /// Loads the active Safeguard vault's configuration and creates its
  /// SafeguardService. Called when a vault is opened and after its Setup
  /// was saved.
  Future<void> _reloadSafeguardService({String? forScope}) async {
    final scope = forScope ?? _activeScope;
    if (_currentUser == null || scope == null) return;

    await _configManager.loadConfig(username: scope);
    final config = _configManager.config;
    if (config != null) {
      _safeguardService = SafeguardService(
        serverAddress: config.serverAddress,
        pinnedCertSha256: config.pinnedCertSha256,
        certificateService: _certificateService,
        databaseService: _databaseService,
        dataEncryptionService: _dataEncryptionService,
        username: scope,
      );
      
      // Restore the session token if it was set
      if (_currentSessionToken != null && !_currentSessionToken!.isExpired) {
        _safeguardService.setSessionToken(_currentSessionToken);
        appLog('[MAIN] Session token restored to new SafeguardService instance');
      }
      
      // Re-encrypt any cached passwords still using the old username-derived key
      await _safeguardService.migrateLegacyCachedPasswords();

      // Mark SafeguardService as ready BEFORE rebuild
      _safeguardServiceReady = true;
    }
    
    // Rebuild UI after setup is complete
    if (mounted) {
      setState(() => _vaultsRefresh++);
    }
  }

  /// Ends the session with the connected Safeguard appliance: its tokens are
  /// dropped, so the next vault asks for its own login.
  void _endSafeguardSession() {
    if (_safeguardServiceReady) {
      _safeguardService.logout();
    }
    _safeguardServiceReady = false;
    _currentSessionToken = null;
  }

  /// Makes [vault] the connected Safeguard vault. Switching to another
  /// Safeguard vault logs out of the previous appliance first.
  Future<void> _activateSafeguardVault(LocalVault vault) async {
    final username = _currentUser!.username;
    final scope = StorageScope.forSafeguardVault(username, vault.id);
    if (scope == _activeScope) {
      setState(() => _activeVault = vault); // The name may have changed
      return;
    }
    appLog('[MAIN] Switching to Safeguard vault "${vault.name}"; logging out of the previous appliance');
    _endSafeguardSession();
    // Close the previous vault's screens before its configuration is
    // replaced, then load the new configuration before showing them again.
    setState(() {
      _activeVault = null;
      _activeScope = null;
    });
    StorageScope.register(scope, username);
    await _databaseService.ensureScopeRow(scope);
    await _reloadSafeguardService(forScope: scope);
    if (!mounted) return;
    setState(() {
      _activeVault = vault;
      _activeScope = scope;
      _accountPasswordsKey = GlobalKey(); // A fresh vault screen for this appliance
      _setupKey = GlobalKey(); // and a fresh Setup screen
    });
  }

  /// The storage scope of a Safeguard vault of the logged-in user,
  /// registered so its offline copy can be read.
  String _scopeOf(LocalVault vault) {
    final username = _currentUser!.username;
    final scope = StorageScope.forSafeguardVault(username, vault.id);
    StorageScope.register(scope, username);
    return scope;
  }

  /// Opens a Safeguard vault from a search result on the Vaults screen,
  /// with the vault's own search set to [query].
  Future<void> _openSafeguardWithSearch(LocalVault vault, String query) async {
    await _openSafeguard(vault);
    if (!mounted || _currentScreenIndex != _passwordVaultIndex) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      (_accountPasswordsKey.currentState as dynamic)?.setSearchQuery(query);
    });
  }

  /// Opens a Safeguard vault: its Password Vault, or Setup when it is not
  /// set up yet (the first save then opens the Password Vault).
  Future<void> _openSafeguard(LocalVault vault) async {
    await _activateSafeguardVault(vault);
    if (!mounted) return;
    setState(() {
      final hasConfig = _configManager.hasConfig;
      _openVaultAfterSetup = !hasConfig;
      _currentScreenIndex = hasConfig ? _passwordVaultIndex : _setupIndex;
      if (hasConfig) _vaultOpenCount++;
    });
  }

  Future<void> _openNewSafeguardVault(LocalVault vault) async {
    _pendingNewVault = vault;
    // Also remembered on the device, in case the app is ended before the
    // Setup is saved.
    if (_currentUser != null) {
      await PendingVaultStore().add(_currentUser!.username, vault.id);
    }
    await _openSafeguardSetup(vault, openVaultAfterSave: true);
  }

  /// Removes the vault created from the Vaults list if its Setup was never
  /// saved.
  Future<void> _discardPendingVault() async {
    final vault = _pendingNewVault;
    _pendingNewVault = null;
    if (vault == null || _currentUser == null) return;
    if (vault.id == _activeVault?.id && _configManager.hasConfig) return;
    try {
      await _deleteSafeguardData(vault);
      await _vaultStore(_currentUser!.username).deleteVault(vault.id);
      await PendingVaultStore().remove(_currentUser!.username, vault.id);
    } catch (e) {
      appLog('[VAULTS] Could not remove the unsaved vault: $e');
    }
    if (mounted) setState(() => _vaultsRefresh++);
  }

  Future<void> _openSafeguardSetup(LocalVault vault, {bool openVaultAfterSave = false}) async {
    await _activateSafeguardVault(vault);
    if (!mounted) return;
    setState(() {
      _openVaultAfterSetup = openVaultAfterSave;
      _currentScreenIndex = _setupIndex;
    });
  }

  /// Deletes what this device stores for a Safeguard vault: its Setup,
  /// client certificate, vault type and offline cache.
  Future<void> _deleteSafeguardData(LocalVault vault) async {
    final username = _currentUser!.username;
    final scope = StorageScope.forSafeguardVault(username, vault.id);
    StorageScope.register(scope, username);
    if (scope == _activeScope) {
      _endSafeguardSession();
      setState(() {
        _activeVault = null;
        _activeScope = null;
        _currentScreenIndex = _vaultsIndex;
      });
      _configManager.clearCurrentConfig();
    }
    await _certificateService.deleteCertificates(username: scope);
    await _configManager.deleteConfig(username: scope);
    await VaultTypeStore().delete(scope);
    await _databaseService.deleteScopeData(scope);
  }

  Future<void> _loadMainAvatar() async {
    if (_currentUser == null) return;
    final avatar = await _avatarService.getAvatar(_currentUser!.username);
    if (mounted) {
      setState(() {
        _avatarBase64 = avatar;
      });
    }
  }

  void _onSessionToken(AuthToken? token) {
    setState(() {
      _currentSessionToken = token;
      if (token != null) {
        appLog('[MAIN] Session token received (expires: ${token.expiresAt})');
      } else {
        appLog('[MAIN] Session token cleared');
      }
    });
  }

  void _handleLogout() {
    _lockNotice = null;
    // Do not leave a copied password behind for the next user.
    SecureClipboard.clearNow();

    // Forget the user's data key: cached passwords stay encrypted until
    // the next login.
    if (_currentUser != null) {
      DataEncryptionService.lock(_currentUser!.username);
    }

    // Close database for current user before clearing state
    if (_currentUser != null) {
      _databaseService.closeDatabase(_currentUser!.username);
      appLog('[MAIN] Database connection closed for user: ${_currentUser!.username}');
    }

    // Clear authentication tokens to prevent cross-contamination with next user
    _endSafeguardSession(); // The next user gets their own service
    if (_currentUser != null) {
      StorageScope.forgetOwner(_currentUser!.username);
    }
    appLog('[MAIN] Authentication tokens cleared for user: ${_currentUser?.username}');
  
    // CRITICAL: Clear the stored session token so it's not restored for next user
    // Without this, next user gets old user's token
    _currentSessionToken = null;
    appLog('[MAIN] 🔑 Cleared stored session token to prevent token reuse');

    setState(() {
      _currentUser = null;
      _currentScreenIndex = _vaultsIndex; // Start at the Vaults list on next login
      _openVaultAfterSetup = false;
      _activeVault = null;
      _activeScope = null;
    });
    _configManager.clearCurrentConfig();
  }

  /// Switching to another local user requires that user to log in (password
  /// or fingerprint), which also unlocks their data key.
  Future<void> _handleUserSwitch(User newUser) async {
    _handleLogout();
    setState(() {
      _loginUsername = newUser.username;
    });
  }

  /// Back on the Vaults list: the first press asks for a second one.
  void _backOnVaults() {
    final now = DateTime.now();
    final last = _lastBackOnVaults;
    if (last != null && now.difference(last) < _exitWindow) {
      _lastBackOnVaults = null;
      SystemNavigator.pop();
      return;
    }
    _lastBackOnVaults = now;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(
        content: Text('Press Back again to exit'),
        duration: _exitWindow,
      ));
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: const [
              SizedBox(
                width: 50,
                height: 50,
                child: CircularProgressIndicator(),
              ),
              SizedBox(height: 16),
              Text('Initializing app...'),
            ],
          ),
        ),
      );
    }

    // If not logged in, show authentication screen
    if (_currentUser == null) {
      return AuthenticationScreen(
        key: ValueKey('$_loginUsername-$_lockCount'),
        initialUsername: _loginUsername,
        notice: _lockNotice,
        autoBiometric: _lockNotice != null,
        onLoginSuccess: () {
          // Callback when login is successful (no-op, state already updated in _onLoginSuccess)
        },
        onUserSelected: _onLoginSuccess,
      );
    }

    final scope = _activeScope;
    final hasSafeguard = scope != null && _configManager.hasConfig;
    // Without a connected Safeguard vault only the Vaults list can be shown,
    // and without its configuration the Password Vault cannot be shown.
    final shownIndex = scope == null
        ? _vaultsIndex
        : !hasSafeguard && _currentScreenIndex == _passwordVaultIndex
            ? _setupIndex
            : _currentScreenIndex;
    final title = shownIndex == _passwordVaultIndex
        ? (_activeVault?.name ?? 'Password Vault')
        : shownIndex == _setupIndex
            ? 'Safeguard Setup'
            : (_screenTitles[shownIndex] ?? 'Offline Safe');

    // Back on Setup or the Password Vault returns to the Vaults list. On the
    // Vaults list it closes the app only when pressed twice, as the next
    // start needs another login.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (shownIndex != _vaultsIndex) {
          _showVaults();
          return;
        }
        _backOnVaults();
      },
      child: Scaffold(
      appBar: AppBar(
        title: Text(title),
        elevation: 0,
        leading: shownIndex == _vaultsIndex
            ? null
            : IconButton(
                tooltip: 'Vaults',
                icon: const Icon(Icons.arrow_back),
                onPressed: _showVaults,
              ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.menu),
            tooltip: 'Menu',
            onSelected: (String value) {
              if (value == 'vaults') {
                _showVaults();
              } else if (value == 'screen_0' && _activeVault != null) {
                _openSafeguardSetup(_activeVault!);
              } else if (value == 'screen_1' && _activeVault != null) {
                _openSafeguard(_activeVault!);
              } else if (value == 'account_management') {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (context) => AccountManagementScreen(
                      currentUsername: _currentUser!.username,
                      onLogout: _handleLogout,
                      onUserSwitched: _handleUserSwitch,
                    ),
                  ),
                ).then((_) async {
                  // Refresh avatar in all screens after returning
                  await _loadMainAvatar();
                  (_accountPasswordsKey.currentState as dynamic)?.refreshAvatar();
                  // Trigger rebuild to update avatar in main AppBar
                  setState(() {});
                });
              } else if (value == 'backup') {
                _openBackup();
              } else if (value == 'security_key_test') {
                Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const SecurityKeyTestScreen()));
              } else if (value == 'logout') {
                _handleLogout();
              }
            },
            itemBuilder: (BuildContext context) {
              return <PopupMenuEntry<String>>[
                const PopupMenuItem<String>(
                  value: 'vaults',
                  child: Row(
                    children: [
                      Icon(Icons.inventory_2, size: 20),
                      SizedBox(width: 12),
                      Text('Vaults'),
                    ],
                  ),
                ),
                if (_activeVault != null)
                const PopupMenuItem<String>(
                  value: 'screen_0',
                  child: Row(
                    children: [
                      Icon(Icons.settings, size: 20),
                      SizedBox(width: 12),
                      Text('Safeguard Setup'),
                    ],
                  ),
                ),
                if (_activeVault != null)
                PopupMenuItem<String>(
                  value: 'screen_1',
                  child: Row(
                    children: [
                      const Icon(Icons.lock, size: 20),
                      const SizedBox(width: 12),
                      Flexible(child: Text(_activeVault!.name, overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem<String>(
                  value: 'account_management',
                  child: Row(
                    children: [
                      Icon(Icons.person, size: 20),
                      SizedBox(width: 12),
                      Text('User Management'),
                    ],
                  ),
                ),
                const PopupMenuItem<String>(
                  value: 'backup',
                  child: Row(
                    children: [
                      Icon(Icons.backup, size: 20),
                      SizedBox(width: 12),
                      Text('Backup and Restore'),
                    ],
                  ),
                ),
                const PopupMenuItem<String>(
                  value: 'security_key_test',
                  child: Row(
                    children: [
                      Icon(Icons.key, size: 20),
                      SizedBox(width: 12),
                      Text('Security key test'),
                    ],
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'logout',
                  child: Row(
                    children: [
                      Icon(Icons.logout, size: 20, color: Theme.of(context).colorScheme.error),
                      const SizedBox(width: 12),
                      Text('Logout', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ],
                  ),
                ),
              ];
            },
          ),
          // Avatar display - clickable to navigate to user management
          if (_currentUser != null)
            Padding(
              padding: const EdgeInsets.all(8.0),
              child: GestureDetector(
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (context) => AccountManagementScreen(
                        currentUsername: _currentUser!.username,
                        onLogout: _handleLogout,
                        onUserSwitched: _handleUserSwitch,
                      ),
                    ),
                  ).then((_) async {
                    // Refresh avatar when returning
                    await _loadMainAvatar();
                    (_accountPasswordsKey.currentState as dynamic)?.refreshAvatar();
                    setState(() {});
                  });
                },
                child: Tooltip(
                  message: 'Click to manage avatar',
                  child: CircleAvatar(
                    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    backgroundImage: _avatarBase64 != null && _avatarBase64!.isNotEmpty
                        ? MemoryImage(base64Decode(_avatarBase64!))
                        : null,
                    child: _avatarBase64 == null || _avatarBase64!.isEmpty
                        ? Icon(Icons.person, color: Theme.of(context).colorScheme.onSurfaceVariant)
                        : null,
                  ),
                ),
              ),
            ),
        ],
      ),
      body: IndexedStack(
        index: shownIndex,
        children: [
          if (scope == null)
            const SizedBox.shrink()
          else
          SetupScreen(
            key: _setupKey,
            configManager: _configManager,
            onDiscard: () {
              // Drop the unsaved Setup: a new vault is removed, an existing
              // one is shown from its saved Setup next time.
              setState(() => _setupKey = GlobalKey());
              _leaveToVaults();
            },
            onConfigSaved: () async {
              // Config saved, reload services
              await _reloadSafeguardService();
              if (_configManager.hasConfig) {
                _pendingNewVault = null;
                final saved = _activeVault;
                if (saved != null && _currentUser != null) {
                  await PendingVaultStore().remove(_currentUser!.username, saved.id);
                }
              }
              if (_openVaultAfterSetup && _configManager.hasConfig && mounted) {
                setState(() {
                  _openVaultAfterSetup = false;
                  _currentScreenIndex = _passwordVaultIndex;
                });
              }
            },
            onSessionToken: _onSessionToken,
            currentUsername: scope,
            safeguardService: _safeguardServiceReady ? _safeguardService : SafeguardService(
              serverAddress: _configManager.config?.serverAddress ?? '',
              pinnedCertSha256: _configManager.config?.pinnedCertSha256,
              certificateService: _certificateService,
              databaseService: _databaseService,
              dataEncryptionService: _dataEncryptionService,
              username: scope,
            ),
            onNavigateToScreen: (index) {
              setState(() {
                _currentScreenIndex = index;
              });
            },
            onLogout: _handleLogout,
            isStandalone: false,
          ),
          if (!hasSafeguard)
            const SizedBox.shrink()
          else
          AccountPasswordsScreen(
            key: _accountPasswordsKey,
            localUsername: _currentUser!.username,
            configManager: _configManager,
            safeguardService: _safeguardServiceReady ? _safeguardService : SafeguardService(
              serverAddress: _configManager.config?.serverAddress ?? '',
              pinnedCertSha256: _configManager.config?.pinnedCertSha256,
              certificateService: _certificateService,
              databaseService: _databaseService,
              dataEncryptionService: _dataEncryptionService,
              username: scope,
            ),
            currentUsername: scope,
            openCount: _vaultOpenCount,
            onNavigateToScreen: (index) {
              setState(() {
                _currentScreenIndex = index;
              });
            },
            onLogout: _handleLogout,
            onSessionToken: _onSessionToken,
            onConfigSaved: () async {
              // Saved from the vault's setup overlay: rebuild services from
              // the new configuration and hand the new instance back.
              await _reloadSafeguardService();
              return _safeguardServiceReady ? _safeguardService : null;
            },
          ),
          VaultsScreen(
            key: ValueKey('vaults-${_currentUser!.username}'),
            store: _vaultStore(_currentUser!.username),
            refreshToken: _vaultsRefresh,
            safeguardAddressOf: (vault) => _configManager.storedServerAddress(
                StorageScope.forSafeguardVault(_currentUser!.username, vault.id)),
            onOpenSafeguard: _openSafeguard,
            onSafeguardSetup: _openSafeguardSetup,
            onSafeguardCreated: (vault) => _openNewSafeguardVault(vault),
            onDeleteSafeguard: _deleteSafeguardData,
            connectedVaultId: _currentSessionToken != null && !_currentSessionToken!.isExpired
                ? _activeVault?.id
                : null,
            safeguardCacheTimeOf: (vault) => _databaseService.getLatestCacheTime(_scopeOf(vault)),
            safeguardEntriesOf: (vault) async => [
              for (final a in await _databaseService.getCachedAccountsForUser(_scopeOf(vault)))
                (name: a.name, accountName: a.accountName ?? ''),
            ],
            onOpenSafeguardEntry: _openSafeguardWithSearch,
          ),
        ],
      ),
      ),
    );
  }

  void _openBackup() {
    final username = _currentUser!.username;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (context) => BackupScreen(
        username: username,
        backupService: BackupService(
          databaseService: _databaseService,
          encryptionService: _dataEncryptionService,
          certificateService: _certificateService,
          configManager: _configManager,
          avatarService: _avatarService,
        ),
        onBeforeRestore: () async {
          // The restore replaces every Safeguard vault: close the open one
          _endSafeguardSession();
          setState(() {
            _activeVault = null;
            _activeScope = null;
            _openVaultAfterSetup = false;
            _currentScreenIndex = _vaultsIndex;
          });
          _configManager.clearCurrentConfig();
        },
        onRestored: () async {
          await _loadMainAvatar();
          if (mounted) setState(() => _vaultsRefresh++);
        },
      ),
    ));
  }

  void _showVaults() {
    // Leaving the Setup of a new vault that was never saved: ask first.
    if (_pendingNewVault != null &&
        _currentScreenIndex == _setupIndex &&
        !_configManager.hasConfig) {
      unawaited(_confirmLeaveNewVault());
      return;
    }
    _leaveToVaults();
  }

  /// Asks whether to save, keep editing, or remove a new Safeguard vault
  /// whose Setup has not been saved yet.
  Future<void> _confirmLeaveNewVault() async {
    final vault = _pendingNewVault;
    if (vault == null) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded),
        title: const Text('Save the Setup?'),
        content: Text(
          'The Safeguard vault "${vault.name}" has not been saved yet. '
          'If you leave Setup without saving, the vault is removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, 'remove'),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            child: const Text('Remove vault'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, 'stay'),
            child: const Text('Keep editing'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, 'save'),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'remove':
        _leaveToVaults();
      case 'save':
        // On success the Setup opens the new vault (onConfigSaved); otherwise
        // it stays open and shows what is missing.
        await _setupKey.currentState?.save();
      default:
        break; // Keep editing
    }
  }

  void _leaveToVaults() {
    if (_pendingNewVault != null) unawaited(_discardPendingVault());
    setState(() {
      _openVaultAfterSetup = false;
      _currentScreenIndex = _vaultsIndex;
      _vaultsRefresh++; // A Setup may have changed a server address
    });
  }
}
