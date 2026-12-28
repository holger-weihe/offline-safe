part of '../account_passwords_screen.dart';

/// Account cards, the account list, the tree view and the account details dialog.
extension _VaultCards on _AccountPasswordsScreenState {
  void _showAccountDetailsDialog(Map<String, dynamic> account) {
    // The entry shown; replaced with the reloaded entry after an edit.
    var shown = account;
    bool localShowPassword = false;
    String? copiedNotification; // Track copy notification
    
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setDialogState) {
            return Dialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 600, maxHeight: 800),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.blue.shade50,
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(12),
                          topRight: Radius.circular(12),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              shown['Name'] ?? shown['AccountName'] ?? 'Account Details',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: Colors.blue,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Stack(
                        children: [
                          SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: _buildAccountCard(
                              shown,
                              'dialog_account_${shown['Id']}',
                              initiallyExpanded: true,
                              passwordVisible: localShowPassword,
                              onDeleted: () => Navigator.pop(context),
                              onEdited: () {
                                if (!context.mounted) return;
                                final id = shown['Id']?.toString();
                                setDialogState(() => shown = _accountsById[id] ?? shown);
                              },
                              onPasswordVisibleChanged: (show) {
                                setDialogState(() {
                                  localShowPassword = show;
                                });
                              },
                              onCopied: (String field) {
                                // Show copy notification
                                setDialogState(() {
                                  copiedNotification = field;
                                });
                                // Hide after 2 seconds
                                Future.delayed(const Duration(seconds: 2), () {
                                  setDialogState(() {
                                    copiedNotification = null;
                                  });
                                });
                              },
                            ),
                          ),
                          // Copy notification overlay
                          if (copiedNotification != null)
                            Positioned(
                              bottom: 16,
                              left: 16,
                              right: 16,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                                decoration: BoxDecoration(
                                  color: Colors.grey.shade800,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.check_circle, color: Colors.white, size: 20),
                                    const SizedBox(width: 12),
                                    Text(
                                      'Copied to clipboard',
                                      style: const TextStyle(color: Colors.white, fontSize: 14),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildAccountListSection() {
    final accounts = _getFlatAccountList();
    
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: ExpansionTile(
        // The list is the only view of a Personal vault, so start it open.
        initiallyExpanded: _accountListExpanded || _isPersonalVault,
        onExpansionChanged: (expanded) {
          _setState(() {
            _accountListExpanded = expanded;
          });
        },
        title: Row(
          children: [
            const Icon(Icons.format_list_bulleted, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Account List (${accounts.length})',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
              ),
            ),
            // Sort buttons in trailing
            IconButton(
              icon: Icon(
                Icons.arrow_upward,
                size: 18,
                color: _sortOrder == 'asc' ? Colors.blue : Colors.grey,
              ),
              onPressed: () => _toggleSortOrder('asc'),
              tooltip: 'Sort A→Z',
              constraints: const BoxConstraints(),
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            IconButton(
              icon: Icon(
                Icons.arrow_downward,
                size: 18,
                color: _sortOrder == 'desc' ? Colors.blue : Colors.grey,
              ),
              onPressed: () => _toggleSortOrder('desc'),
              tooltip: 'Sort Z→A',
              constraints: const BoxConstraints(),
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
          ],
        ),
        children: [
          if (accounts.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                _searchQuery.isNotEmpty
                    ? 'No accounts match your search'
                    : 'No accounts available',
                style: TextStyle(color: Colors.grey.shade600),
                textAlign: TextAlign.center,
              ),
            )
          else
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              itemCount: accounts.length,
              itemBuilder: (context, index) {
                final account = accounts[index];
                final accountName =
                    account['Name'] ?? account['AccountName'] ?? 'Unknown';
                
                // Check if account is expired
                var expirationDateStr = account['ExpirationDate'] as String?;
                final expirationDate = expirationDateStr != null ? DateTime.tryParse(expirationDateStr) : null;
                final isAccountExpired = expirationDate != null && DateTime.now().isAfter(expirationDate);
                
                return ListTile(
                  leading: isAccountExpired
                      ? Tooltip(
                          message: 'Account expired on ${formatDateTime(expirationDate)}',
                          child: Icon(Icons.warning, size: 18, color: Colors.red.shade700),
                        )
                      : Icon(Icons.lock, size: 18, color: Colors.blue.shade700),
                  title: Text(
                    accountName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 18),
                  onTap: () => _showAccountDetailsDialog(account),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                );
              },
            ),
        ],
      ),
    );
  }

  /// One account's card, used in the tree view, the account list and the
  /// account details dialog.
  ///
  /// By default the card expands when it matched the search, and password
  /// visibility is kept per account for the whole screen. The details dialog
  /// passes [initiallyExpanded], its own [passwordVisible] state with
  /// [onPasswordVisibleChanged], [onCopied] to show its copy notice, and
  /// [onDeleted] and [onEdited] to react once the entry was deleted or saved.
  Widget _buildAccountCard(
    Map<String, dynamic> account,
    String accountKey, {
    bool? initiallyExpanded,
    bool? passwordVisible,
    ValueChanged<bool>? onPasswordVisibleChanged,
    ValueChanged<String>? onCopied,
    VoidCallback? onDeleted,
    VoidCallback? onEdited,
  }) {
    appLog('[ACCOUNT_CARD] Rendering account card with data: ${account.keys.toList()}');
    appLog('[ACCOUNT_CARD] Full account object: $account');
    
    final name = account['Name'] ?? 'Unknown';
    final accountName = account['AccountName'] ?? 'Unknown Account';
    final url = account['Url'] ?? account['URL'] ?? '';
    final notes = account['Notes'] ?? '';
    final hasPassword = account['HasPassword'] ?? false;
    final accountId = account['Id']?.toString() ?? '';
    
    // Extract date information
    var createdDateStr = account['CreatedDate'] as String?;
    var expirationDateStr = account['ExpirationDate'] as String?;
    
    appLog('[ACCOUNT_CARD] Initial date extraction: createdDateStr=$createdDateStr, expirationDateStr=$expirationDateStr');
    
    // If dates are missing, try to look them up from _accountsById (works for both online and offline)
    if ((createdDateStr == null || expirationDateStr == null) && accountId.isNotEmpty) {
      appLog('[ACCOUNT_CARD] Dates missing, looking up in _accountsById for accountId=$accountId');
      if (_accountsById.containsKey(accountId)) {
        final cachedAccountData = _accountsById[accountId];
        if (cachedAccountData != null) {
          if (createdDateStr == null) {
            createdDateStr = cachedAccountData['CreatedDate'] as String?;
            appLog('[ACCOUNT_CARD] Found CreatedDate from _accountsById: $createdDateStr');
          }
          if (expirationDateStr == null) {
            expirationDateStr = cachedAccountData['ExpirationDate'] as String?;
            appLog('[ACCOUNT_CARD] Found ExpirationDate from _accountsById: $expirationDateStr');
          }
        }
      }
      
      // Additional fallback: search in _accountsData if dates still missing (for online tree view accounts)
      if ((createdDateStr == null || expirationDateStr == null) && _accountsData != null) {
        appLog('[ACCOUNT_CARD] Dates still missing, searching in _accountsData for accountId=$accountId');
        try {
          final accountFromApi = _accountsData!.accounts
              .cast<Map<String, dynamic>>()
              .firstWhere(
                (acc) {
                  final accId = acc['Id']?.toString() ?? acc['id']?.toString();
                  return accId == accountId;
                },
                orElse: () => <String, dynamic>{},
              );
          
          if (accountFromApi.isNotEmpty) {
            if (createdDateStr == null) {
              createdDateStr = accountFromApi['CreatedDate'] as String?;
              appLog('[ACCOUNT_CARD] Found CreatedDate from _accountsData: $createdDateStr');
            }
            if (expirationDateStr == null) {
              expirationDateStr = accountFromApi['ExpirationDate'] as String?;
              appLog('[ACCOUNT_CARD] Found ExpirationDate from _accountsData: $expirationDateStr');
            }
          }
        } catch (e) {
          appLog('[ACCOUNT_CARD] Error searching _accountsData: $e');
        }
      }
    }
    
    // Fallback: check for dates in nested accountData field (from offline tree nodes)
    if ((createdDateStr == null || expirationDateStr == null) && account.containsKey('accountData')) {
      final accountData = account['accountData'];
      if (accountData is Map<String, dynamic>) {
        if (createdDateStr == null) {
          createdDateStr = accountData['CreatedDate'] as String?;
          if (createdDateStr != null) appLog('[ACCOUNT_CARD] Found CreatedDate from nested accountData: $createdDateStr');
        }
        if (expirationDateStr == null) {
          expirationDateStr = accountData['ExpirationDate'] as String?;
          if (expirationDateStr != null) appLog('[ACCOUNT_CARD] Found ExpirationDate from nested accountData: $expirationDateStr');
        }
      }
    }
    
    final createdDate = createdDateStr != null ? DateTime.tryParse(createdDateStr) : null;
    final expirationDate = expirationDateStr != null ? DateTime.tryParse(expirationDateStr) : null;
    final isAccountExpired = expirationDate != null && DateTime.now().isAfter(expirationDate);
    
    appLog('[ACCOUNT_CARD] Expiration check: accountId="$accountId", expirationDateStr="$expirationDateStr", expirationDate=$expirationDate, isAccountExpired=$isAccountExpired, now=${DateTime.now()}, expiredCheck=${expirationDate != null ? (DateTime.now().isAfter(expirationDate) ? "YES-EXPIRED" : "NO-NOT-YET") : "NO-DATE"}');
    
    appLog('[ACCOUNT_CARD] Extracted: name=$name, accountName=$accountName, url="$url", notes="$notes", hasPassword=$hasPassword, accountId="$accountId"');
    appLog('[ACCOUNT_CARD] Dates: created=$createdDate, expiration=$expirationDate, isExpired=$isAccountExpired');
    appLog('[ACCOUNT_CARD] _passwordCache keys available: ${_passwordCache.keys.toList()}');
    appLog('[ACCOUNT_CARD] Looking for accountId="$accountId" in cache: ${_passwordCache.containsKey(accountId)}');
    if (_passwordCache.containsKey(accountId)) {
      appLog('[ACCOUNT_CARD] Found in cache: ${_redactCacheEntry(_passwordCache[accountId])}');
    }

    // If this account has a password and we need to load it, do it now
    if (hasPassword && !_passwordCache.containsKey(accountId)) {
      appLog('[ACCOUNT_CARD] Attempting to fetch password for accountId="$accountId"');
      _fetchPasswordIfNeeded(account);
    } else if (!hasPassword) {
      appLog('[ACCOUNT_CARD] Account has no password (hasPassword=$hasPassword)');
    } else if (_passwordCache.containsKey(accountId)) {
      appLog('[ACCOUNT_CARD] Password already cached for accountId="$accountId"');
    }

    final passwordData = _passwordCache[accountId] ?? {};
    final passwordRaw = passwordData['Password'] ?? passwordData['password'] ?? '';
    
    // Expiry is shown from the account's ExpirationDate, not encoded in the password
    final String password = passwordRaw;
    
    // 'account_expired' status marks an expired account with no usable password
    final isAccountExpiredStatus = passwordData['status'] == 'account_expired';
    final isPasswordExpired = isAccountExpiredStatus;
    
    final isLoading =
        passwordData['status'] == 'loading' ||
        (hasPassword && password.isEmpty && 
         !passwordData.containsKey('error') &&
         passwordData['status'] != 'offline' &&
         !isPasswordExpired);
    final showPassword = passwordVisible ?? (_passwordVisibility[accountId] ?? false);

    appLog('[ACCOUNT_CARD] Password status: isLoading=$isLoading, hasPassword=$hasPassword, password.isEmpty=${password.isEmpty}, passwordData.keys=${passwordData.keys.toList()}, isPasswordExpired=$isPasswordExpired');

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 0, vertical: 4),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade300),
        borderRadius: BorderRadius.circular(8),
        color: Colors.white,
      ),
      child: ExpansionTile(
        key: ValueKey('$accountKey:${_searchQuery.hashCode}'),
        initiallyExpanded: initiallyExpanded ?? (account['_searchMatched'] ?? false),
        title: Row(
          mainAxisSize: MainAxisSize.max,
          children: [
            if (isAccountExpired)
              Tooltip(
                message: 'Account expired on ${formatDateTime(expirationDate)}',
                child: Icon(Icons.warning, size: 18, color: Colors.red.shade700),
              )
            else
              Icon(Icons.lock, size: 18, color: Colors.blue.shade700),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                name,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Entry Details Section. A Wrap, so that on narrow (nested)
                // cards the buttons move below the label instead of
                // squeezing it onto several lines.
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Entry Details',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    // Edits go straight to Safeguard, so only online.
                    if (!_isOfflineMode && _canEditAccount(account))
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                      TextButton.icon(
                        onPressed: () => _editAccount(account, onEdited: onEdited),
                        icon: const Icon(Icons.edit, size: 18),
                        label: const Text('Edit'),
                      ),
                      IconButton(
                        tooltip: 'Share entry',
                        onPressed: () => _shareAccount(account),
                        icon: const Icon(Icons.share_outlined),
                      ),
                      if (_moveTargets(account).isNotEmpty)
                        IconButton(
                          tooltip: 'Move to folder',
                          onPressed: () => _moveAccount(account),
                          icon: const Icon(Icons.drive_file_move_outlined),
                        ),
                      IconButton(
                        tooltip: 'Delete entry',
                        onPressed: () => _deleteAccount(account, onDeleted: onDeleted),
                        icon: Icon(Icons.delete_outline, color: Colors.red.shade700),
                      ),
                        ],
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                _buildDetailRow('Account Name', accountName, onCopied: onCopied),
                const SizedBox(height: 8),
                if (url.isNotEmpty)
                  _buildDetailRow('URL', url, onCopied: onCopied)
                else
                  _buildDetailRow('URL', '(Not set)', onCopied: onCopied),
                const SizedBox(height: 8),
                if (notes.isNotEmpty)
                  _buildDetailRow('Notes', notes, onCopied: onCopied)
                else
                  _buildDetailRow('Notes', '(Not set)', onCopied: onCopied),
                const SizedBox(height: 8),
                if (createdDate != null)
                  _buildDetailRow('Created', formatDateTime(createdDate), onCopied: onCopied)
                else
                  _buildDetailRow('Created', '(Not available)', onCopied: onCopied),
                const SizedBox(height: 8),
                if (expirationDate != null)
                  _buildDetailRow(
                    'Expiration',
                    formatDateTime(expirationDate),
                    isWarning: isAccountExpired,
                    onCopied: onCopied,
                  )
                else
                  _buildDetailRow('Expiration', '(No expiration)', onCopied: onCopied),
                if (hasPassword)
                  const SizedBox(height: 16)
                else
                  const SizedBox(height: 0),
                if (hasPassword) ...[
                  if (isLoading)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                Colors.blue.shade700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Loading password...',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade500,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (password.isNotEmpty) ...[
                    Row(
                      children: [
                        IconButton(
                          icon: Icon(
                            showPassword
                                ? Icons.visibility_off
                                : Icons.visibility,
                            size: 18,
                            color: Colors.blue.shade700,
                          ),
                          onPressed: () => onPasswordVisibleChanged != null
                              ? onPasswordVisibleChanged(!showPassword)
                              : _togglePasswordVisibility(accountId),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          icon: Icon(Icons.content_copy, size: 16, color: Colors.grey.shade600),
                          onPressed: () {
                            _copyToClipboard(password);
                            onCopied?.call('Password');
                          },
                          padding: const EdgeInsets.all(0),
                          constraints: const BoxConstraints(),
                          tooltip: 'Copy to clipboard',
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Password',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade50,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: Colors.grey.shade200),
                      ),
                      child: showPassword
                          ? RichText(
                              text: TextSpan(
                                children: buildColoredPasswordSpans(password),
                              ),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            )
                          : Text(
                              maskPassword(password),
                              style: const TextStyle(
                                fontSize: 13,
                                fontFamily: 'monospace',
                              ),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: Colors.blue.shade100),
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          buildColorLegendItem('Numbers', Colors.orange),
                          buildColorLegendItem('Special', Colors.blue),
                          buildColorLegendItem('Upper', Colors.black),
                          buildColorLegendItem('Lower', Colors.red),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ] else if (passwordData.containsKey('error')) ...[
                    Text(
                      'Error loading password: ${passwordData['error']}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.red.shade600,
                      ),
                    ),
                  ] else if (passwordData['status'] == 'offline') ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.cloud_off, size: 18, color: Colors.orange.shade700),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Password not cached. Go online to view password.',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.orange.shade700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Build tree node widget (handles both folders and accounts)
  Widget _buildTreeNode(
    Map<String, dynamic> node,
    String nodeKey, {
    required int depth,
  }) {
    // Check if this is an account node
    if (_isAccount(node)) {
      // Handle offline account nodes (have _isOfflineAccount flag)
      if (node.containsKey('_isOfflineAccount') &&
          node['_isOfflineAccount'] == true) {
        appLog('[TREE] Rendering offline account node: id=${node['accountId']}, nodeKeys=${node.keys.toList()}');
        
        // Flatten accountData into node for display (merge nested fields to top level)
        final displayNode = Map<String, dynamic>.from(node);
        if (node.containsKey('accountData') && node['accountData'] is Map) {
          final accountData = node['accountData'] as Map<String, dynamic>;
          appLog('[TREE] BEFORE FLATTEN - displayNode.Url=${displayNode['Url']}, accountData.Url=${accountData['Url']}');
          appLog('[TREE] BEFORE FLATTEN - displayNode.Notes=${displayNode['Notes']}, accountData.Notes=${accountData['Notes']}');
          
          // Merge accountData fields into display node for easier access
          for (final entry in accountData.entries) {
            if (!displayNode.containsKey(entry.key)) {
              displayNode[entry.key] = entry.value;
            }
          }
          appLog('[TREE] AFTER FLATTEN - displayNode.Url=${displayNode['Url']}, displayNode.Notes=${displayNode['Notes']}');
          appLog('[TREE] Flattened accountData for offline node ${node['accountId']}: merged fields from accountData');
        }
        
        // Ensure 'Id' field is set for password cache lookup consistency
        if (!displayNode.containsKey('Id') && node.containsKey('accountId')) {
          displayNode['Id'] = node['accountId'];
          appLog('[TREE] Set displayNode[\'Id\'] = ${node['accountId']} (from accountId)');
        }
        
        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Padding(
            padding: EdgeInsets.only(left: depth * 8.0),
            child: _buildAccountCard(displayNode, 'tree_account_$nodeKey'),
          ),
        );
      } else {
        // Handle online account nodes (from API, no _isOfflineAccount flag)
        appLog('[TREE] Rendering online account node: id=${node['Id'] ?? node['id']}, nodeKeys=${node.keys.toList()}');
        
        // For online accounts, merge tree node with full account data from API
        final displayNode = Map<String, dynamic>.from(node);
        
        // Extract account ID (can come from different keys - including enterpriseAccountId for nested accounts)
        String? accountId = node['Id']?.toString() ?? 
                            node['id']?.toString() ?? 
                            node['accountId']?.toString() ??
                            node['enterpriseAccountId']?.toString();
        
        appLog('[TREE] Online account merge attempt: accountId=$accountId, node.keys=${node.keys.toList()}, _accountsData=${_accountsData != null ? "SET" : "NULL"}, accounts.count=${_accountsData?.accounts.length ?? 0}');
        
        if (accountId != null && _accountsData != null) {
          try {
            // Find full account data in API response
            appLog('[TREE] Searching in ${_accountsData!.accounts.length} accounts for accountId=$accountId');
            final fullAccountData = _accountsData!.accounts
                .cast<Map<String, dynamic>>()
                .firstWhere(
                  (acc) {
                    final accId = acc['Id']?.toString() ?? acc['id']?.toString();
                    final matches = accId == accountId;
                    if (!matches) {
                      appLog('[TREE] Comparing: accId="$accId" vs target="$accountId" - NO MATCH');
                    }
                    return matches;
                  },
                  orElse: () => <String, dynamic>{},
                );
            
            if (fullAccountData.isNotEmpty) {
              appLog('[TREE] ✓ Found full account data for online account: id=$accountId, name=${fullAccountData['Name']}');
              
              // Merge all fields from full account data into display node
              for (final entry in fullAccountData.entries) {
                if (!displayNode.containsKey(entry.key)) {
                  displayNode[entry.key] = entry.value;
                }
              }
              
              appLog('[TREE] Merged online account data: Name=${fullAccountData['Name']}, CreatedDate=${fullAccountData['CreatedDate']}, ExpirationDate=${fullAccountData['ExpirationDate']}');
            } else {
              appLog('[TREE] ✗ Account not found in _accountsData.accounts for id=$accountId');
            }
          } catch (e) {
            appLog('[TREE] ✗ Error merging online account data: $e');
          }
        } else {
          appLog('[TREE] Skipping merge: accountId=${accountId != null ? "SET" : "NULL"}, _accountsData=${_accountsData != null ? "SET" : "NULL"}');
        }
        
        // Ensure 'Id' field is set for password cache lookup
        if (!displayNode.containsKey('Id') && accountId != null) {
          displayNode['Id'] = accountId;
          appLog('[TREE] Set displayNode[\'Id\'] = $accountId (from extracted accountId) for online account');
        }
        
        appLog('[TREE] Final displayNode before rendering: Id=${displayNode['Id']}, Name=${displayNode['Name']}, CreatedDate=${displayNode['CreatedDate']}, ExpirationDate=${displayNode['ExpirationDate']}');
        
        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Padding(
            padding: EdgeInsets.only(left: depth * 8.0),
            child: _buildAccountCard(displayNode, 'tree_account_$nodeKey'),
          ),
        );
      }
    }

    // Check if this is a folder node
    if (_isFolder(node)) {
      // Extract folder name with multiple fallbacks
      final rawFolderName = node['folderName'];
      var folderName = (rawFolderName ?? '').toString().trim();

      // If still empty or "Unknown", try other fields
      if (folderName.isEmpty || folderName == 'Unknown') {
        for (final key in [
          'Folder',
          'folder',
          'name',
          'Name',
          'title',
          'Title',
        ]) {
          if (node[key] != null) {
            final val = node[key].toString().trim();
            if (val.isNotEmpty && val != 'Unknown') {
              folderName = val;
              break;
            }
          }
        }
      }

      final displayName = folderName.isNotEmpty ? folderName : 'Unnamed Folder';
      final folderId = node['folderId'] ?? 'unknown';
      final children = _getNodeChildren(node);

      appLog(
        '[TREE] Rendering folder node: rawName=$rawFolderName, displayName=$displayName, id=$folderId, children.length=${children.length}',
      );

      // For folders with no children, still show them
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: Container(
          margin: EdgeInsets.only(
            left: depth * 2.0,
            right: 4,
            top: 4,
            bottom: 4,
          ),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.grey.shade200),
            borderRadius: BorderRadius.circular(8),
            color: Colors.grey.shade50,
          ),
          child: children.isEmpty
              ? ExpansionTile(
                  key: ValueKey('$nodeKey:${_searchQuery.hashCode}'),
                  initiallyExpanded: node['_searchMatched'] ?? false,
                  leading: Icon(
                    Icons.folder,
                    size: 20,
                    color: Colors.orange.shade600,
                  ),
                  title: _folderTitle(displayName, folderId.toString()),
                  subtitle: const Text(
                    '(empty)',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                  // An empty folder has nothing to expand; offer to delete it.
                  trailing: _canDeleteFolder(folderId.toString(), depth: depth)
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.red),
                          tooltip: 'Delete folder',
                          onPressed: () => _deleteFolder(folderId.toString(), displayName),
                        )
                      : null,
                  children: const [],
                )
              : ExpansionTile(
                  key: ValueKey('$nodeKey:${_searchQuery.hashCode}'),
                  initiallyExpanded: node['_searchMatched'] ?? false,
                  leading: Icon(
                    Icons.folder,
                    size: 20,
                    color: Colors.orange.shade600,
                  ),
                  title: _folderTitle(displayName, folderId.toString()),
                  subtitle: Text(
                    '${children.length} item(s)',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                  ),
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ...children.asMap().entries.map((entry) {
                            appLog(
                              '[TREE] Processing child ${entry.key} of folder $folderName',
                            );
                            return _buildTreeNode(
                              entry.value,
                              '${nodeKey}_child_${entry.key}',
                              depth: depth + 1,
                            );
                          }),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      );
    }

    // Unknown node type
    appLog('[TREE] Unknown node type: $node');
    return SizedBox.shrink();
  }

  /// Personal accounts shared with the user by someone else are read-only.
  bool _canEditAccount(Map<String, dynamic> account) {
    final id = account['Id']?.toString() ?? '';
    if (id.isEmpty) return false;
    final full = _accountsById[id] ?? account;
    return full['IsOwnedByMe'] != false && account['IsOwnedByMe'] != false;
  }

  /// Opens the edit screen and writes the changes to Safeguard. Afterwards
  /// the vault is reloaded so the offline cache matches Safeguard again.
  /// [onEdited] runs after that reload; the details dialog uses it to show
  /// the saved values.
  Future<void> _editAccount(Map<String, dynamic> account, {VoidCallback? onEdited}) async {
    final id = account['Id']?.toString() ?? '';
    final endpoint = _accountsData?.endpoint;
    if (id.isEmpty || endpoint == null || _isOfflineMode) return;
    final current = <String, dynamic>{...?_accountsById[id], ...account};

    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => EditAccountScreen(
          account: current,
          onSave: (edit) => _saveAccountEdit(endpoint, id, current, edit),
        ),
      ),
    );
    if (saved != true || !mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Entry saved to Safeguard.')),
    );
    await _loadAccountData();
    onEdited?.call();
  }

  /// The "Add entry" button. An Enterprise vault with folders can get a new
  /// entry or a new folder, so it asks which; otherwise it adds an entry.
  Future<void> _addAccount() async {
    if (!_canChangeFolders || _folderChoices().isEmpty) return _addEntry();
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.key),
              title: const Text('New entry'),
              onTap: () => Navigator.of(sheetContext).pop('entry'),
            ),
            ListTile(
              leading: Icon(Icons.create_new_folder, color: Colors.orange.shade600),
              title: const Text('New folder'),
              onTap: () => Navigator.of(sheetContext).pop('folder'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (choice == 'entry') await _addEntry();
    if (choice == 'folder') await _addFolder();
  }

  /// Opens an empty edit screen and creates the entry in Safeguard.
  Future<void> _addEntry() async {
    final endpoint = _accountsData?.endpoint;
    if (endpoint == null || _isOfflineMode) return;

    String? warning;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => EditAccountScreen(
          account: const {},
          isNew: true,
          onSave: (edit) => _saveNewAccount(endpoint, edit, (w) => warning = w),
        ),
      ),
    );
    if (saved != true || !mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(warning ?? 'Entry added to Safeguard.')),
    );
    await _loadAccountData();
  }

  /// Returns null on success, otherwise a message for the edit screen.
  /// [onWarning] gets a message when the entry was created but its password
  /// could not be set.
  Future<String?> _saveNewAccount(
    String endpoint,
    AccountEdit edit,
    void Function(String) onWarning,
  ) async {
    String? createdId;
    try {
      final created = await _safeguardService.createAccount(endpoint, edit.changes);
      createdId = created['Id'].toString();
      if (edit.newPassword != null && edit.newPassword!.isNotEmpty) {
        await _safeguardService.setAccountPassword(endpoint, createdId, edit.newPassword!);
        DateTime? parse(dynamic v) => v is String ? DateTime.tryParse(v) : null;
        await _safeguardService.cachePassword(
          accountId: createdId,
          accountName: (created['Name'] ?? '').toString(),
          passwordValue: edit.newPassword!,
          usernameParam: widget.currentUsername,
          accountExpirationDate: parse(created['ExpirationDate']),
          accountCreatedDate: parse(created['CreatedDate']),
        );
        final id = createdId;
        _setState(() => _passwordCache[id] = {'Password': edit.newPassword});
      }
      return null;
    } catch (e) {
      appLog('[EDIT] Creating an entry failed: $e');
      if (createdId != null) {
        // The entry exists but its password could not be set. Close the
        // screen so a second Save does not create a duplicate, and say so.
        onWarning('Entry added, but its password could not be set: '
            '${loginErrorMessage(e)} Use Edit to set it.');
        return null;
      }
      return loginErrorMessage(e);
    }
  }

  /// Opens the share screen for an entry. Shares change in Safeguard right
  /// away; if anything changed, the vault is reloaded afterwards so the
  /// entry's shared state is current.
  Future<void> _shareAccount(Map<String, dynamic> account) async {
    final id = account['Id']?.toString() ?? '';
    final endpoint = _accountsData?.endpoint;
    if (id.isEmpty || endpoint == null || _isOfflineMode) return;
    final name = (account['Name'] ?? _accountsById[id]?['Name'] ?? 'this entry').toString();

    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ShareAccountScreen(
          accountName: name,
          loadShares: () => _safeguardService.getAccountShares(endpoint, id),
          loadCandidates: () => _safeguardService.getShareCandidates(endpoint),
          onAdd: (target, expires) => _safeguardService.addAccountShare(endpoint, id, target, expires: expires),
          onRemove: (share) => _safeguardService.removeAccountShare(endpoint, id, share),
          singleShare: VaultType.fromEndpoint(endpoint) == VaultType.personal,
        ),
      ),
    );
    if (changed == true && mounted) await _loadAccountData();
  }

  /// Asks for confirmation, then deletes the entry in Safeguard and from the
  /// offline cache. [onDeleted] runs as soon as
  /// Safeguard has deleted it, before the vault reloads; the details dialog
  /// uses it to close itself.
  Future<void> _deleteAccount(Map<String, dynamic> account, {VoidCallback? onDeleted}) async {
    final id = account['Id']?.toString() ?? '';
    final endpoint = _accountsData?.endpoint;
    if (id.isEmpty || endpoint == null || _isOfflineMode) return;
    final name = (account['Name'] ?? _accountsById[id]?['Name'] ?? 'this entry').toString();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete entry'),
        content: Text('Delete "$name" and its password from Safeguard? This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await _safeguardService.deleteAccount(endpoint, id);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete "$name": ${loginErrorMessage(e)}')),
      );
      return;
    }

    onDeleted?.call();
    if (widget.currentUsername != null) {
      await _databaseService.deleteCachedPassword(widget.currentUsername!, id);
    }
    _setState(() {
      _passwordCache.remove(id);
      _accountsById.remove(id);
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Deleted "$name".')),
    );
    await _loadAccountData();
  }

  /// Whether folders can be created or deleted: only online, only in an
  /// Enterprise vault, and not while a search may be hiding entries.
  bool get _canChangeFolders =>
      !_isOfflineMode && _vaultType == VaultType.enterprise && _searchQuery.isEmpty;

  /// Whether the empty folder [folderId] at [depth] in the tree can be
  /// deleted: one of the Enterprise vault's own folders (not the single
  /// folder shown for a vault without folders), and never a top folder,
  /// which Safeguard needs.
  bool _canDeleteFolder(String folderId, {required int depth}) =>
      _canChangeFolders && depth > 0 && folderId != 'root' && folderId != 'unknown';

  /// The Enterprise vault's own folders as (Id, path) pairs, top folders
  /// first, for choosing where a new folder goes. Empty when the vault has
  /// no stored folder layout.
  List<(String, String)> _folderChoices() {
    final choices = <(String, String)>[];
    void walk(List<dynamic> nodes, String prefix) {
      for (final node in nodes.whereType<Map<String, dynamic>>()) {
        final id = node['folderId']?.toString();
        if (id == null || id == 'root' || id == 'unknown') continue;
        final path = '$prefix${node['folderName'] ?? 'Folder'}';
        choices.add((id, path));
        if (node['children'] is List) walk(node['children'] as List, '$path / ');
      }
    }

    final tree = _accountsData?.treeData?['tree'];
    if (tree is List) walk(tree, '');
    return choices;
  }

  /// Asks for a name and a parent folder, then creates the folder in the
  /// Enterprise vault's folder layout on Safeguard and reloads the vault.
  Future<void> _addFolder() async {
    final choices = _folderChoices();
    if (!_canChangeFolders || choices.isEmpty) return;
    final result = await showDialog<(String, String?)>(
      context: context,
      builder: (_) => _FolderDialog(title: 'New folder', action: 'Create', choices: choices),
    );
    if (result == null || !mounted) return;

    final (name, chosenParent) = result;
    final parent = chosenParent ?? choices.first.$1;
    try {
      await _safeguardService.createEnterpriseFolder(name, parent);
    } catch (e) {
      if (!mounted) return;
      final reason = e is StateError ? e.message : loginErrorMessage(e);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not create the folder "$name": $reason')),
      );
      await _loadAccountData();
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Created the folder "$name".')),
    );
    await _loadAccountData();
  }

  /// Whether the folder [folderId] can be renamed: one of the Enterprise
  /// vault's own folders, top folders included.
  bool _canRenameFolder(String folderId) =>
      _canChangeFolders && folderId != 'root' && folderId != 'unknown';

  /// A folder's name, followed by a rename button when it can be renamed.
  Widget _folderTitle(String name, String folderId) {
    final text = Text(
      name,
      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    if (!_canRenameFolder(folderId)) return text;
    return Row(
      children: [
        Flexible(child: text),
        IconButton(
          icon: const Icon(Icons.edit_outlined, size: 18),
          tooltip: 'Rename folder',
          visualDensity: VisualDensity.compact,
          onPressed: () => _renameFolder(folderId, name),
        ),
      ],
    );
  }

  /// The Id of the folder the tree shows [accountId] in, or null.
  String? _folderOfEntry(String accountId) {
    String? search(List<dynamic> nodes, String? folderId) {
      for (final node in nodes.whereType<Map<String, dynamic>>()) {
        final id = (node['enterpriseAccountId'] ?? node['accountId'])?.toString();
        if (id == accountId) return node['parentId']?.toString() ?? folderId;
        if (node['children'] is List) {
          final found = search(node['children'] as List, node['folderId']?.toString());
          if (found != null) return found;
        }
      }
      return null;
    }

    final tree = _accountsData?.treeData?['tree'];
    return tree is List ? search(tree, null) : null;
  }

  /// The folders [account] can be moved to: online, Enterprise only, every
  /// folder of the vault except the one it is in now.
  List<(String, String)> _moveTargets(Map<String, dynamic> account) {
    final id = account['Id']?.toString() ?? '';
    if (id.isEmpty || _isOfflineMode || _vaultType != VaultType.enterprise) return const [];
    final current = _folderOfEntry(id);
    return _folderChoices().where((c) => c.$1 != current).toList();
  }

  /// Asks for a folder, then moves [account] there in the Enterprise vault's
  /// folder layout on Safeguard and reloads the vault.
  Future<void> _moveAccount(Map<String, dynamic> account) async {
    final targets = _moveTargets(account);
    if (targets.isEmpty) return;
    final id = account['Id'].toString();
    final name = (account['Name'] ?? _accountsById[id]?['Name'] ?? 'this entry').toString();
    var target = targets.first.$1;
    final chosen = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Move entry'),
          content: DropdownButtonFormField<String>(
            initialValue: target,
            isExpanded: true,
            decoration: InputDecoration(labelText: 'Move "$name" to'),
            items: [
              for (final (folderId, path) in targets)
                DropdownMenuItem(
                  value: folderId,
                  child: Text(path, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (value) => setDialogState(() => target = value ?? target),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(target),
              child: const Text('Move'),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;

    final path = targets.firstWhere((t) => t.$1 == chosen).$2;
    try {
      await _safeguardService.moveEnterpriseEntry(id, chosen);
    } catch (e) {
      if (!mounted) return;
      final reason = e is StateError ? e.message : loginErrorMessage(e);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not move "$name": $reason')),
      );
      await _loadAccountData();
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Moved "$name" to "$path".')),
    );
    await _loadAccountData();
  }

  /// Asks for a new name, then renames the folder [folderId] in the
  /// Enterprise vault's folder layout on Safeguard and reloads the vault.
  Future<void> _renameFolder(String folderId, String name) async {
    if (!_canRenameFolder(folderId)) return;
    final result = await showDialog<(String, String?)>(
      context: context,
      builder: (_) => _FolderDialog(title: 'Rename folder', action: 'Rename', initialName: name),
    );
    if (result == null || !mounted) return;

    final (newName, _) = result;
    try {
      await _safeguardService.renameEnterpriseFolder(folderId, newName);
    } catch (e) {
      if (!mounted) return;
      final reason = e is StateError ? e.message : loginErrorMessage(e);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not rename the folder "$name": $reason')),
      );
      await _loadAccountData();
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Renamed the folder "$name" to "$newName".')),
    );
    await _loadAccountData();
  }

  /// Asks, then deletes the empty folder [folderId] from the Enterprise
  /// vault's folder layout on Safeguard and reloads the vault.
  Future<void> _deleteFolder(String folderId, String name) async {
    if (!_canChangeFolders) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete folder'),
        content: Text('Delete the empty folder "$name" from Safeguard?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await _safeguardService.deleteEnterpriseFolder(folderId);
    } catch (e) {
      if (!mounted) return;
      final reason = e is StateError ? e.message : loginErrorMessage(e);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete the folder "$name": $reason')),
      );
      await _loadAccountData();
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Deleted the folder "$name".')),
    );
    await _loadAccountData();
  }

  /// Returns null on success, otherwise a message for the edit screen.
  Future<String?> _saveAccountEdit(
    String endpoint,
    String id,
    Map<String, dynamic> current,
    AccountEdit edit,
  ) async {
    try {
      var updated = current;
      if (edit.changes.isNotEmpty) {
        updated = await _safeguardService.updateAccount(endpoint, id, edit.changes);
        // Show the new values until the vault has reloaded.
        current.addAll(edit.changes);
        _accountsById[id]?.addAll(edit.changes);
      }
      if (edit.newPassword != null) {
        await _safeguardService.setAccountPassword(endpoint, id, edit.newPassword!);
      }

      // Keep the offline password cache in step with Safeguard.
      final password = edit.newPassword ?? _passwordCache[id]?['Password'] as String?;
      if (password != null) {
        DateTime? parse(dynamic v) => v is String ? DateTime.tryParse(v) : null;
        await _safeguardService.cachePassword(
          accountId: id,
          accountName: (updated['Name'] ?? current['Name'] ?? '').toString(),
          passwordValue: password,
          usernameParam: widget.currentUsername,
          accountExpirationDate: parse(updated['ExpirationDate'] ?? current['ExpirationDate']),
          accountCreatedDate: parse(updated['CreatedDate'] ?? current['CreatedDate']),
        );
        _setState(() => _passwordCache[id] = {'Password': password});
      }
      return null;
    } catch (e) {
      appLog('[EDIT] Saving account $id failed: $e');
      return loginErrorMessage(e);
    }
  }

  Widget _buildDetailRow(String label, String value, {Function(String)? onCopied, bool isWarning = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(
              icon: Icon(Icons.content_copy, size: 16, color: Colors.grey.shade600),
              onPressed: () {
                _copyToClipboard(value);
                onCopied?.call(label);
              },
              padding: const EdgeInsets.all(0),
              constraints: const BoxConstraints(),
              tooltip: 'Copy to clipboard',
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: isWarning ? Colors.red.shade700 : Colors.grey.shade600,
              ),
            ),
            if (isWarning) ...[
              const SizedBox(width: 4),
              Icon(
                Icons.warning,
                size: 14,
                color: Colors.red.shade700,
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: isWarning ? Colors.red.shade50 : Colors.grey.shade50,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: isWarning ? Colors.red.shade200 : Colors.grey.shade200),
          ),
          child: Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontFamily: 'monospace',
              color: isWarning ? Colors.red.shade700 : Colors.black,
            ),
          ),
        ),
      ],
    );
  }

}

/// Asks for a folder name, for a new folder or a renamed one. With
/// [choices] ((Id, path) pairs, the first preselected) it also asks which
/// folder to put the new one in. Returns (name, chosen folder Id or null),
/// or null when cancelled. The action stays disabled while the name is
/// empty or still [initialName].
///
/// A widget of its own so the name field's controller is disposed only
/// after the dialog has finished closing.
class _FolderDialog extends StatefulWidget {
  const _FolderDialog({
    required this.title,
    required this.action,
    this.initialName = '',
    this.choices,
  });

  final String title;
  final String action;
  final String initialName;
  final List<(String, String)>? choices;

  @override
  State<_FolderDialog> createState() => _FolderDialogState();
}

class _FolderDialogState extends State<_FolderDialog> {
  late final _nameController = TextEditingController(text: widget.initialName);
  late String? _parentId = widget.choices?.first.$1;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = _nameController.text.trim();
    final choices = widget.choices;
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nameController,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Folder name *'),
            onChanged: (_) => setState(() {}),
          ),
          if (choices != null) ...[
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: _parentId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Inside'),
              items: [
                for (final (id, path) in choices)
                  DropdownMenuItem(
                    value: id,
                    child: Text(path, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (value) => setState(() => _parentId = value ?? _parentId),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: name.isEmpty || name == widget.initialName.trim()
              ? null
              : () => Navigator.of(context).pop((name, _parentId)),
          child: Text(widget.action),
        ),
      ],
    );
  }
}
