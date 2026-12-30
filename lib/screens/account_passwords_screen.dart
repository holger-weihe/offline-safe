import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import '../utils/status_colors.dart';
import 'package:collection/collection.dart';
import '../models/account_tree.dart';
import '../models/cached_account.dart';
import '../models/auth_token.dart';
import '../services/configuration_manager.dart';
import '../services/safeguard_service.dart';
import '../services/vault_type_store.dart';
import '../services/app_lock.dart';
import 'package:sgpwmobile/utils/app_log.dart';
import 'package:sgpwmobile/utils/login_browser.dart';

import '../services/database_service.dart';
import '../services/login_errors.dart';
import '../services/certificate_service.dart';
import 'setup_screen.dart';
import '../widgets/password_display.dart';
import '../widgets/safeguard_password_dialog.dart';
import '../widgets/edit_account_screen.dart';
import '../widgets/entry_details_view.dart';
import '../utils/secure_clipboard.dart';
import '../utils/time_ago.dart';
import '../widgets/share_account_screen.dart';

part 'account_passwords/auth.dart';
part 'account_passwords/offline.dart';
part 'account_passwords/account_data.dart';
part 'account_passwords/password_fetch.dart';
part 'account_passwords/account_cards.dart';
part 'account_passwords/account_details.dart';

/// Describe a password-cache entry for debug logs without exposing secrets.
String _redactCacheEntry(Map<String, dynamic>? entry) {
  if (entry == null) return 'null';
  return entry
      .map((k, v) => MapEntry(k, k.toLowerCase() == 'password' ? '<redacted>' : v))
      .toString();
}

class AccountPasswordsScreen extends StatefulWidget {
  final ConfigurationManager configManager;
  final SafeguardService safeguardService;
  final Function(VoidCallback)? onScreenReady;
  /// Storage scope of this Safeguard vault: configuration, certificate,
  /// vault type and offline cache are kept under it (see StorageScope).
  final String? currentUsername;

  /// The logged-in local user, for settings kept on the user (offline mode).
  /// Defaults to [currentUsername].
  final String? localUsername;
  final ValueChanged<int>? onNavigateToScreen;
  final VoidCallback? onLogout;
  final Function(AuthToken?)? onSessionToken;

  /// Called after the configuration was saved from this screen's setup
  /// overlay. The parent rebuilds its services from the new configuration
  /// (server address, certificate pin) and returns the new SafeguardService.
  final Future<SafeguardService?> Function()? onConfigSaved;

  /// Goes up each time the vault is opened from the Vaults list, so the
  /// screen (which is kept alive) can reload and sync a vault that has no
  /// offline copy yet.
  final int openCount;

  const AccountPasswordsScreen({
    super.key,
    required this.configManager,
    required this.safeguardService,
    this.onScreenReady,
    this.currentUsername,
    this.localUsername,
    this.onNavigateToScreen,
    this.onLogout,
    this.onSessionToken,
    this.onConfigSaved,
    this.openCount = 0,
  });

  @override
  State<AccountPasswordsScreen> createState() => _AccountPasswordsScreenState();
}

class _AccountPasswordsScreenState extends State<AccountPasswordsScreen> {
  late SafeguardService _safeguardService;
  late DatabaseService _databaseService;
  late CertificateService _certificateService;
  
  bool _isLoading = false;
  bool _isOfflineMode = true;
  // Set once this vault has tried to go online by itself because it had no
  // offline copy yet, so a cancelled login does not ask again straight away.
  bool _autoSyncTried = false;
  bool _isFetchingAllPasswords = false; // ← PREVENT concurrent password caching
  String? _errorMessage;
  // When the offline copy was last written, for the status row.
  DateTime? _cachedAt;
  Timer? _ageTimer;
  String? _lastLoadedUsername; // Track which user's data is currently loaded
  AccountsDataResponse? _accountsData; // Current view data: DB in offline mode, API in online mode
  final Map<String, dynamic> _folders = {};
  final Map<String, bool> _expandedNodes = {};
  final Map<String, Map<String, dynamic>> _passwordCache = {};

  final Map<String, Map<String, dynamic>> _accountsById =
      {}; // Accounts keyed by ID for fast lookup
  late TextEditingController _searchController;
  String _searchQuery = '';
  // Dual-view state
  bool _isListViewMode = false; // false = Tree View, true = Account List
  bool _accountListExpanded = false; // Account List section collapse state
  bool _treeViewExpanded = true; // Tree View section collapse state
  String _sortOrder = 'asc'; // Sort order for account list ('asc' or 'desc')
  final List<Map<String, dynamic>> _flatAccountList = []; // Cached flat account list

  // Two-pane layout on wide screens: the entry shown in the right pane.
  bool _twoPane = false;
  Map<String, dynamic>? _selectedAccount;

  // Vault type seen the last time the vault was loaded online, kept across
  // app restarts so the offline vault knows it too.
  final VaultTypeStore _vaultTypeStore = VaultTypeStore();
  VaultType? _storedVaultType;

  /// The appliance's vault type: from the online data, or else the one
  /// remembered from the last online load. Null if never loaded online.
  VaultType? get _vaultType => _accountsData?.vaultType ?? _storedVaultType;

  /// A Personal vault has no folders, so it is shown as a list only and
  /// the Tree View switch is hidden.
  bool get _isPersonalVault => _vaultType == VaultType.personal;
  bool get _showListView => _isListViewMode || _isPersonalVault;

  /// [setState] for the part files (account_passwords/), whose extension
  /// methods may not call the protected [setState] directly.
  void _setState(VoidCallback fn) => setState(fn);

  /// Changes on every [setState], so an open entry details page
  /// (account_passwords/account_details.dart), which is a route of its own,
  /// rebuilds when a password arrives or the vault reloads.
  final ValueNotifier<int> _vaultChanged = ValueNotifier(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _vaultChanged.value++;
  }

  @override
  void initState() {
    super.initState();
    _safeguardService = widget.safeguardService;
    _databaseService = DatabaseService();
    _certificateService = CertificateService();
    _searchController = TextEditingController();
    _searchController.addListener(_onSearchChanged);
    _loadStoredVaultType();
    _initializeOfflineMode();
    unawaited(_refreshCacheTime());
    // Keeps "Offline copy saved 5 min ago" current.
    _ageTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && _isOfflineMode) setState(() {});
    });
  }

  /// Reads when this vault's offline copy was last written.
  Future<void> _refreshCacheTime() async {
    final scope = widget.currentUsername;
    if (scope == null) return;
    final cachedAt = await _databaseService.getLatestCacheTime(scope);
    if (mounted && cachedAt != _cachedAt) {
      setState(() => _cachedAt = cachedAt);
    }
  }

  /// Read the vault type remembered for the current user.
  Future<void> _loadStoredVaultType() async {
    final username = widget.currentUsername;
    if (username == null) return;
    final vaultType = await _vaultTypeStore.load(username);
    if (!mounted || username != widget.currentUsername) return;
    setState(() => _storedVaultType = vaultType);
  }

  /// Remember the vault type from freshly loaded online data.
  void _rememberVaultType(AccountsDataResponse? data) {
    final vaultType = data?.vaultType;
    final username = widget.currentUsername;
    if (vaultType == null || username == null || vaultType == _storedVaultType) return;
    _storedVaultType = vaultType;
    _vaultTypeStore.save(username, vaultType);
  }

  @override
  void didUpdateWidget(AccountPasswordsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The parent recreates SafeguardService whenever the configuration is
    // saved (new server address or certificate pin). Use the new instance;
    // otherwise this screen keeps talking to the old configuration.
    if (!identical(oldWidget.safeguardService, widget.safeguardService)) {
      appLog('[CONFIG] SafeguardService replaced by parent, switching to new instance');
      _safeguardService = widget.safeguardService;
    }

    // Opened again from the Vaults list: reload the offline copy, and go
    // online once more if there still is none.
    if (oldWidget.openCount != widget.openCount &&
        oldWidget.currentUsername == widget.currentUsername &&
        _isOfflineMode &&
        !_isLoading) {
      _autoSyncTried = false;
      _loadAccountDataOffline();
    }

    // If user switched, clear all in-memory cached data to prevent cross-contamination
    if (oldWidget.currentUsername != widget.currentUsername) {
      appLog('[USER_SWITCH] User changed from ${oldWidget.currentUsername} to ${widget.currentUsername}');
      appLog('[USER_SWITCH] Clearing in-memory state...');
      
      // Clear in-memory state (database clearing happens in _initializeOfflineMode)
      _accountsData = null;
      _folders.clear();
      _accountsById.clear();
      _passwordCache.clear();
      _expandedNodes.clear();
      _flatAccountList.clear();
      _searchController.clear();
      _searchQuery = '';
      _errorMessage = null;
      _selectedAccount = null;
      _isOfflineMode = true;
      _isListViewMode = false;
      _autoSyncTried = false;
      _storedVaultType = null;
      _cachedAt = null;

      // Reload for new user
      _loadStoredVaultType();
      _initializeOfflineMode();
      unawaited(_refreshCacheTime());
    }
  }

  @override
  void dispose() {
    _ageTimer?.cancel();
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    _vaultChanged.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    setState(() {
      _searchQuery = _searchController.text.toLowerCase();
    });
  }

  /// Sets the search field, for example from a search result on the
  /// Vaults screen. Called by the parent through its key.
  void setSearchQuery(String query) {
    _searchController.text = query;
  }

  void _toggleViewMode() {
    setState(() {
      _isListViewMode = !_isListViewMode;
    });
  }

  void _toggleSortOrder(String newOrder) {
    setState(() {
      _sortOrder = newOrder;
    });
  }

  /// Public method to load account data - called from Connection screen after successful auth
  void loadAccounts() {
    if (mounted) {
      if (_isOfflineMode) {
        _loadAccountDataOffline();
      } else {
        _loadAccountData();
      }
    }
  }

  /// Lower-case text a search is matched against: the name shown on the
  /// account card and the account's login name, so either can be searched.
  String _accountSearchText(Map<String, dynamic> account) {
    return [
      account['Name'],
      account['AccountName'],
      account['accountName'],
    ].whereType<Object>().map((v) => v.toString()).join('\n').toLowerCase();
  }

  /// Filter tree structure based on search query
  List<Map<String, dynamic>> _filterTreeStructure(List<Map<String, dynamic>> tree) {
    if (_searchQuery.isEmpty) {
      return tree;
    }

    final filtered = <Map<String, dynamic>>[];

    for (final node in tree) {
      final filteredNode = _filterNode(node);
      if (filteredNode != null) {
        filtered.add(filteredNode);
      }
    }

    return filtered;
  }

  /// Recursively filter a node and its children based on search query
  Map<String, dynamic>? _filterNode(Map<String, dynamic> node) {
    // For account nodes, look up the account data to check accountName
    String searchText = '';
    
    if (_isAccount(node)) {
      // For offline accounts, use AccountName/Name from the node (populated during offline tree build)
      if (node.containsKey('_isOfflineAccount') && node['_isOfflineAccount'] == true) {
        searchText = _accountSearchText(node);
      } else {
        // For online accounts, look up the account data
        final enterpriseAccountId = node['enterpriseAccountId'];
        final account = _getAccountById(enterpriseAccountId);
        if (account != null) {
          searchText = _accountSearchText(account);
        }
      }
    } else {
      // For folders, don't filter - just pass through
      searchText = '';
    }
    
    // Check if current node matches
    final nodeMatches = searchText.isNotEmpty && searchText.contains(_searchQuery);
    
    // Get children - handle as List<dynamic> and convert safely
    final childrenRaw = node['children'];
    final filteredChildren = <Map<String, dynamic>>[];
    bool hasMatchedChildren = false;
    
    if (childrenRaw is List) {
      for (final child in childrenRaw) {
        if (child is Map<String, dynamic>) {
          final filteredChild = _filterNode(child);
          if (filteredChild != null) {
            filteredChildren.add(filteredChild);
            // Check if this child or its descendants are matched
            if (filteredChild['_searchMatched'] == true || 
                _hasMatchedDescendants(filteredChild)) {
              hasMatchedChildren = true;
            }
          }
        }
      }
    }
    
    // Include node if:
    // 1. Node matches search query, OR
    // 2. Any child is included after filtering
    if (nodeMatches || filteredChildren.isNotEmpty) {
      final result = Map<String, dynamic>.from(node);
      if (filteredChildren.isNotEmpty) {
        result['children'] = filteredChildren;
      }
      // Mark this node as matched by search (for auto-expand)
      if (nodeMatches) {
        result['_searchMatched'] = true;
      }
      // Mark folder as matched if it contains matched children
      if (hasMatchedChildren && !nodeMatches) {
        result['_searchMatched'] = true;
      }
      return result;
    }
    
    return null;
  }

  /// Helper to check if a node has matched descendants
  bool _hasMatchedDescendants(Map<String, dynamic> node) {
    if (node['_searchMatched'] == true) {
      return true;
    }
    
    final children = node['children'];
    if (children is List) {
      for (final child in children) {
        if (child is Map<String, dynamic> && _hasMatchedDescendants(child)) {
          return true;
        }
      }
    }
    
    return false;
  }

  /// Sort accounts by name with natural/alphanumeric ordering using collection package
  List<Map<String, dynamic>> _sortAccountsByName(
    List<Map<String, dynamic>> accounts,
    String order,
  ) {
    final sorted = List<Map<String, dynamic>>.from(accounts);
    
    sorted.sort((a, b) {
      final nameA = (a['Name'] ?? a['AccountName'] ?? '').toString();
      final nameB = (b['Name'] ?? b['AccountName'] ?? '').toString();
      final cmp = compareNatural(nameA, nameB);
      return order == 'asc' ? cmp : -cmp;
    });
    
    return sorted;
  }

  /// Build flat account list from tree structure with search and sort applied
  List<Map<String, dynamic>> _getFlatAccountList() {
    // Use cached accounts from _accountsById (populated during data load)
    var flatList = _accountsById.values.toList();

    // Apply search filter
    if (_searchQuery.isNotEmpty) {
      flatList = flatList.where((account) {
        return _accountSearchText(account).contains(_searchQuery);
      }).toList();
    }

    // Apply sorting
    flatList = _sortAccountsByName(flatList, _sortOrder);

    return flatList;
  }

  /// Check if node is a folder (has folderId and folderName, or isFolder=true)
  bool _isFolder(Map<String, dynamic> node) {
    if (node.containsKey('folderId') && node.containsKey('folderName')) {
      return true;
    }
    // For offline nodes, check if explicitly marked as folder
    if (node.containsKey('isFolder')) {
      return node['isFolder'] == true;
    }
    return false;
  }

  /// Check if node is an account (has enterpriseAccountId or accountId with isFolder=false)
  bool _isAccount(Map<String, dynamic> node) {
    // Online mode: has enterpriseAccountId
    if (node.containsKey('enterpriseAccountId')) {
      return true;
    }
    // Offline mode: has accountId and isFolder=false
    if (node.containsKey('accountId') &&
        node.containsKey('isFolder') &&
        node['isFolder'] == false) {
      return true;
    }
    return false;
  }

  /// Build the content widget based on loading/error state
  Widget _buildContent() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_errorMessage != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.info_outline, size: 64, color: Colors.orange.shade400),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 16),
              ),
            ),
          ],
        ),
      );
    }

    if (_accountsData == null &&
        !_isOfflineMode &&
        _folders.isEmpty &&
        _accountsData == null) {
      return const Center(child: Text('No accounts found'));
    }

    // Get tree structure based on mode and data availability
    // Prefer offline tree if in offline mode, prefer online tree if in online mode
    List<Map<String, dynamic>> treeStructure = [];

    if (_isOfflineMode) {
      // In offline mode, use offline tree structure
      if (_folders.isNotEmpty) {
        treeStructure = _buildOfflineTreeStructure();
        appLog(
          '[CONTENT] Offline mode: rendered ${treeStructure.length} root nodes from _folders',
        );
      } else {
        appLog('[CONTENT] Offline mode but _folders is empty');
      }
    } else {
      // In online mode, use API tree structure (don't use offline _folders)
      if (_accountsData != null) {
        treeStructure = _buildTreestructure();
        appLog(
          '[CONTENT] Online mode: rendered ${treeStructure.length} root nodes from API tree',
        );
      } else if (_accountsData != null) {
        // Use current data for display
        treeStructure = _buildTreestructure();
        appLog('[CONTENT] Online mode (no online data): using cached data');
      }
    }

    if (treeStructure.isEmpty) {
      return const Center(child: Text('No account data available'));
    }

    // Apply search filter if query is not empty
    if (_searchQuery.isNotEmpty) {
      treeStructure = _filterTreeStructure(treeStructure);
      
      if (treeStructure.isEmpty) {
        return Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.search_off, size: 64, color: Theme.of(context).colorScheme.outline),
              const SizedBox(height: 16),
              Text(
                'No accounts match "$_searchQuery"',
                style: TextStyle(fontSize: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        );
      }
    }

    try {
      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.all(8.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Render tree nodes from preferences or offline storage
                  ...treeStructure.asMap().entries.map((entry) {
                    final rootNode = entry.value;
                    try {
                      return _buildTreeNode(
                        rootNode,
                        'root_node_${entry.key}',
                        depth: 0,
                      );
                    } catch (e) {
                      appLog('[ERROR] Failed to render tree node: $e');
                      return Center(child: Text('Error rendering node: $e'));
                    }
                  }),
                ],
              ),
            ),
          ],
        ),
      );
    } catch (e) {
      appLog('[ERROR] Failed to build tree content: $e');
      return Center(child: Text('Error loading tree: $e'));
    }
  }

  Widget _buildTreeViewSection() {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: ExpansionTile(
        initiallyExpanded: _treeViewExpanded,
        onExpansionChanged: (expanded) {
          setState(() {
            _treeViewExpanded = expanded;
          });
        },
        title: Row(
          children: [
            const Icon(Icons.folder_open, size: 20),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                'Tree View',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
              ),
            ),
          ],
        ),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: _buildContent(),
          ),
        ],
      ),
    );
  }

  /// Says whether the vault shows live data or the offline copy, and how
  /// old that copy is. The switch next to it changes the mode.
  Widget _buildModeStatus(BuildContext context) {
    final theme = Theme.of(context);
    final online = !_isOfflineMode;
    final cachedAt = _cachedAt;
    final detail = online
        ? 'Live data from Safeguard'
        : cachedAt == null
            ? 'No offline copy yet'
            : 'Offline copy saved ${describeAge(cachedAt)}';
    return Row(
      children: [
        Icon(
          online ? Icons.cloud_done : Icons.cloud_off,
          color: online ? theme.colorScheme.primary : theme.colorScheme.tertiary,
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                online ? 'Online' : 'Offline',
                style: theme.textTheme.titleSmall,
              ),
              Text(
                detail,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Room below the last entry so the "Add entry" button does not cover it.
  EdgeInsets get _listBottomPadding =>
      EdgeInsets.only(bottom: _isOfflineMode ? 0 : 88);

  /// The entry list or tree, which can be pulled down to reload it from
  /// Safeguard while online.
  Widget _buildEntries() {
    final scrollView = SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: _listBottomPadding,
      child: _showListView ? _buildAccountListSection() : _buildTreeViewSection(),
    );
    return RefreshIndicator(
      onRefresh: _loadAccountData,
      notificationPredicate: (notification) => !_isOfflineMode && notification.depth == 0,
      child: scrollView,
    );
  }

  /// The right pane of the two-pane layout: the chosen entry's details.
  Widget _buildDetailsPane() {
    final selected = _selectedAccount;
    final id = selected?['Id']?.toString();
    // Gone after a reload, for example deleted elsewhere.
    final gone = id != null && !_isLoading && _accountsById.isNotEmpty && !_accountsById.containsKey(id);
    if (selected == null || id == null || gone) return const NoEntrySelected();
    return _AccountDetailsPage(
      key: ValueKey('pane-$id'),
      vault: this,
      account: selected,
      embedded: true,
      onDeleted: () => setState(() => _selectedAccount = null),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      _twoPane = constraints.maxWidth >= twoPaneMinWidth;
      final vault = _buildVault(context);
      if (!_twoPane) return vault;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: (constraints.maxWidth * 0.45).clamp(360.0, 480.0), child: vault),
          const VerticalDivider(width: 1),
          Expanded(child: _buildDetailsPane()),
        ],
      );
    });
  }

  Widget _buildVault(BuildContext context) {
    return Scaffold(
      // AppBar is handled by main.dart in the parent scaffold
      // New entries go straight to Safeguard, so only online.
      floatingActionButton: !_isOfflineMode && _accountsData != null && !_isLoading
          ? FloatingActionButton.extended(
              onPressed: _addAccount,
              icon: const Icon(Icons.add),
              label: const Text('Add entry'),
            )
          : null,
      body: Column(
        children: [
          // Online/offline status and switch
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: Theme.of(context).colorScheme.surfaceContainer,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(child: _buildModeStatus(context)),
                // On = online, off = offline with the cached passwords.
                Switch(
                  value: !_isOfflineMode,
                  onChanged: _isLoading
                      ? null
                      : (value) {
                          _toggleOfflineMode(!value);
                        },
                ),
              ],
            ),
          ),
          // Search field
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Search accounts...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchController.clear();
                          setState(() {
                            _searchQuery = '';
                          });
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              ),
            ),
          ),
          // View Mode toggle; a Personal vault has no folders, so no toggle.
          if (!_isPersonalVault)
          Container(
            padding: const EdgeInsets.all(12),
            color: Theme.of(context).colorScheme.surfaceContainer,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.account_tree,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    const Text(
                      'Tree View',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                // On = Tree View (the default), off = flat account list.
                Switch(
                  value: !_isListViewMode,
                  onChanged: (value) {
                    _toggleViewMode();
                  },
                ),
              ],
            ),
          ),
          // Content - show list or tree based on mode
          Expanded(child: _buildEntries()),
        ],
      ),
    );
  }
}
