import 'vault_help.dart';
import '../notifications/notification_settings.dart';
import 'legacy_cleanup_tile.dart';
import '../auth/portable_recovery.dart';
import 'preferences_ui.dart';
import '../../experience.dart';
import 'package:flutter/material.dart';
import '../auth/auth_service.dart';
import '../cloud_sync/drive_service.dart';
import '../vault/vault_service.dart';
import 'security_settings_service.dart';

class SettingsScreen extends StatefulWidget {
  final AuthService authService;
  final SecuritySettingsService securitySettingsService;
  final String masterPassword;
  final VoidCallback onLockVault;
  final VaultService? vaultService;
  final DriveService? driveService;
  final bool showSetup;
  final bool active;
  final ValueChanged<int>? selectTab;

  const SettingsScreen({
    super.key,
    required this.authService,
    required this.securitySettingsService,
    required this.masterPassword,
    required this.onLockVault,
    this.vaultService,
    this.driveService,
    this.showSetup = false,
    this.active = true,
    this.selectTab,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _flagSecureEnabled = true;
  bool _biometricsEnabled = false;
  bool _autoLockEnabled = false;
  bool _showWipeCloudData = true;
  bool _showCacheStats = true;
  bool _isBiometricsAvailable = false;
  bool _isLoading = true;
  bool _verifiedRecovery = false;

  int _cacheFileCount = 0;
  int _cacheSizeBytes = 0;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final flagSecure = await widget.securitySettingsService.isFlagSecureEnabled();
    final autoLock = await widget.securitySettingsService.isAutoLockEnabled();
    final wipeCloud = await widget.securitySettingsService.isWipeCloudDataVisible();
    final cacheStats = await widget.securitySettingsService.isCacheStatsVisible();
    final bioAvailable = await widget.authService.isBiometricsAvailable();
    final bioEnabled = await widget.authService.isBiometricsEnabled();

    int fileCount = 0;
    int sizeBytes = 0;
    if (widget.vaultService != null) {
      try {
        final stats = await widget.vaultService!.getDecryptedCacheStats();
        fileCount = stats['count'] as int? ?? 0;
        sizeBytes = stats['bytes'] as int? ?? 0;
      } catch (_) {}
    }

    if (!mounted) return;
    setState(() {
      _flagSecureEnabled = flagSecure;
      _autoLockEnabled = autoLock;
      _showWipeCloudData = wipeCloud;
      _showCacheStats = cacheStats;
      _cacheFileCount = fileCount;
      _cacheSizeBytes = sizeBytes;
      _isBiometricsAvailable = bioAvailable;
      _biometricsEnabled = bioEnabled;
      _isLoading = false;
    });
  }

  Future<void> _toggleFlagSecure(bool value) async {
    setState(() => _flagSecureEnabled = value);
    await widget.securitySettingsService.setFlagSecure(value);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            value
                ? 'Screen Security Enabled: Screenshots & app switcher previews are blocked.'
                : 'Screen Security Disabled: Screenshots are now allowed.',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _changePassword() async {
    final service = widget.vaultService!;
    final current = TextEditingController();
    final next = TextEditingController();
    final confirm = TextEditingController();
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        String? error;
        bool busy = false;
        String progress = '';
          bool keyVerified = false;
          bool rotateMedia = true;
        return StatefulBuilder(builder: (ctx, update) => PopScope(
          canPop: !busy,
          child: AlertDialog(
            title: const Text('Change master password'),
            content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (service.backups.cipher.contentKey != null)
                  SwitchListTile(title: const Text('Replace the file encryption key'),
                    value: rotateMedia,
                    onChanged: busy ? null : (value) => update(() => rotateMedia = value)),
                Text(rotateMedia
                    ? 'All files, including trash, will be re-encrypted. Future password changes can reuse the new file key.'
                    : 'Faster change. Anyone with an older backup and its password may still access files encrypted with the same key. Replace the key if you suspect exposure.'),
                const Text('Keep the previous password for old backups. Set up biometrics and recovery again and make a new backup. Older portable keys still recover the previous password.'),
              for (final field in [(current, widget.authService.primary ? 'Current password or recovery key' : 'Current password'), (next, 'New password (12+ characters)'), (confirm, 'Repeat new password')])
                if (!keyVerified || field.$1 != current)
                  TextField(controller: field.$1, enabled: !busy, obscureText: true,
                    autocorrect: false, enableSuggestions: false,
                    decoration: InputDecoration(labelText: field.$2)),
              if (keyVerified)
                const Text('Portable recovery key verified.')
              else
                TextButton(onPressed: busy ? null : () async {
                  update(() { busy = true; error = null; });
                  final password = await PortableRecovery.pick(ctx,
                      widget.securitySettingsService, service.backups.cipher.sodium);
                  if (!mounted || !ctx.mounted) return;
                  update(() {
                    busy = false;
                    keyVerified = password == widget.masterPassword;
                    if (password != null && !keyVerified) error = 'This key belongs to a different password.';
                  });
                }, child: const Text('Use recovery file')),
              if (busy) ...[const LinearProgressIndicator(), Text(progress)],
              if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ])),
            actions: [
              TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(onPressed: busy ? null : () async {
                if (next.text != confirm.text || service.backups.busy) {
                  update(() => error = service.backups.busy ? 'Wait for the current transfer.' : 'New passwords must match.');
                  return;
                }
                update(() { busy = true; error = null; });
                try {
                  var previous = keyVerified ? widget.masterPassword : current.text;
                      if (widget.authService.primary && previous != widget.masterPassword) {
                        try {
                          previous = await widget.authService.recover(previous) ?? previous;
                        } catch (_) { throw const FormatException('Check your current password or recovery key.'); }
                      }
                      if (!mounted || !ctx.mounted) return;
                      await service.rotation.change(widget.authService, previous, next.text,
                      () => !mounted || !ctx.mounted,
                    (done, total) { if (ctx.mounted) update(() => progress = 'Verified $done of $total'); },
                    rotateMedia: rotateMedia);
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  if (ctx.mounted) update(() { busy = false; error = e is FormatException ? e.message : friendly(e); });
                }
              }, child: const Text('Change password')),
            ],
          ),
        ));
      },
    );
    if (changed == true && mounted) widget.onLockVault();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    for (final field in [current, next, confirm]) { field.dispose(); }
  }

  Future<void> _toggleBiometrics(bool value) async {
    try {
      if (value) {
        await widget.authService.enableBiometrics(widget.masterPassword);
        if (mounted) setState(() => _biometricsEnabled = true);
      } else {
        await widget.authService.disableBiometrics();
        if (mounted) setState(() => _biometricsEnabled = false);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendly(e))),
        );
      }
    }
  }

  Future<void> _toggleAutoLock(bool value) async {
    setState(() => _autoLockEnabled = value);
    await widget.securitySettingsService.setAutoLock(value);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            value
                ? 'Auto-lock enabled.'
                : 'Auto-lock disabled.',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _toggleWipeCloudData(bool value) async {
    setState(() => _showWipeCloudData = value);
    await widget.securitySettingsService.setWipeCloudDataVisible(value);
  }

  Future<void> _toggleCacheStats(bool value) async {
    setState(() => _showCacheStats = value);
    await widget.securitySettingsService.setCacheStatsVisible(value);
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  late SettingsPage? _page = widget.showSetup ? SettingsPage.setup : null;
  bool _returnToSetup = false;

  void _open(SettingsPage page) => setState(() {
    _returnToSetup = _page == SettingsPage.setup;
    _page = page;
  });

  void _back() => setState(() {
    _page = _returnToSetup ? SettingsPage.setup : null;
    _returnToSetup = false;
  });

  Widget _checklist() {
    final protected = _autoLockEnabled && _flagSecureEnabled;
    final progress = [protected, _verifiedRecovery].where((done) => done).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Protect your vault', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      const Text('Check protection and recovery before moving your only copies.'),
      const SizedBox(height: 16),
      LinearProgressIndicator(value: progress / 2, semanticsLabel: 'Protection and recovery checks'),
      const SizedBox(height: 8),
      Text('$progress of 2 protection checks complete'),
      Card(child: Column(children: [
        ListTile(leading: Icon(protected ? Icons.check_circle_outline : Icons.lock_outline),
            title: const Text('Review security'),
            subtitle: Text(protected ? 'Auto-lock and screen protection enabled' : 'Check auto-lock and screen protection'),
            trailing: const Icon(Icons.chevron_right), onTap: () => _open(SettingsPage.security)),
        const Divider(height: 1),
        ListTile(leading: Icon(_verifiedRecovery ? Icons.check_circle_outline : Icons.key_outlined),
            title: const Text('Save and verify recovery'),
            subtitle: Text(_verifiedRecovery ? 'Verified in this session' : 'Save the file and code separately, then verify the pair.'),
            trailing: const Icon(Icons.chevron_right), onTap: () => _open(SettingsPage.recovery)),
      ])),
      const SizedBox(height: 12),
      const Text('Next, copy a few files to your vault and make a backup. A recovery key alone cannot restore your files.'),
      if (widget.selectTab != null) ...[
        const SizedBox(height: 12),
        FilledButton.icon(onPressed: () => widget.selectTab!(0),
            icon: const Icon(Icons.folder_open), label: const Text('Open vault')),
        OutlinedButton.icon(onPressed: () => widget.selectTab!(1),
            icon: const Icon(Icons.backup_outlined), label: const Text('Open backups')),
      ],
      TextButton(onPressed: _back, child: const Text('Return to settings')),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return PopScope(
      canPop: !widget.active || page == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && widget.active && page != null) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: page == null ? null : BackButton(onPressed: _back),
          title: Text(page?.label ?? 'Vault Settings'),
        ),
        body: _isLoading ? const Center(child: CircularProgressIndicator())
            : ListView(key: ValueKey(page), padding: const EdgeInsets.all(16), children: [
          if (page == null) ...[
          Card(child: ExpansionTile(
              leading: Icon(_autoLockEnabled && _flagSecureEnabled
                  ? Icons.shield_outlined : Icons.warning_amber_rounded),
              title: const Text('Security overview'),
              subtitle: Text(_autoLockEnabled && _flagSecureEnabled
                  ? 'Auto-lock and screen protection enabled'
                  : 'Review your protection settings'),
              children: [
                for (final item in [
                  (_flagSecureEnabled, 'Screen protection'),
                  (_autoLockEnabled, 'Automatic lock'),
                  if (widget.authService.primary) (_biometricsEnabled, 'Biometric unlock'),
                ])
                  ListTile(
                    dense: true,
                    leading: Icon(item.$1 ? Icons.check_circle_outline : Icons.info_outline),
                    title: Text(item.$2), subtitle: Text(item.$1 ? 'Enabled' : 'Off')),
                ListTile(dense: true, leading: const Icon(Icons.key_outlined),
                  title: const Text('Portable recovery'),
                  subtitle: Text(_verifiedRecovery ? 'Verified in this session' : 'Use Verify recovery key to check your saved pair')),
                if (widget.authService.primary && widget.vaultService != null)
                  ValueListenableBuilder(
                    valueListenable: widget.vaultService!.backups.health,
                    builder: (_, state, _) => ListTile(dense: true,
                      leading: const Icon(Icons.cloud_outlined),
                      title: const Text('Latest Drive backup'),
                      subtitle: Text(!state.connected ? 'Drive not connected'
                          : state.latest == null ? 'No backup found'
                          : !state.checked ? 'Verification required'
                          : 'Verified • ${state.latest!.toLocal().toString().split(".").first}'))),
              ],
            )),
            Card(child: Column(children: [
              for (final destination in SettingsPage.values)
                ListTile(leading: Icon(destination.icon), title: Text(destination.label),
                    trailing: const Icon(Icons.chevron_right), onTap: () => _open(destination)),
            ])),
          if (widget.authService.primary && widget.vaultService != null)
            ListTile(leading: const Icon(Icons.notifications_outlined), title: const Text('Notifications'),
              subtitle: const Text('Transfer controls, reminders and notification center'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => NotificationSettings(widget.vaultService!.backups)))),
          ListTile(leading: const Icon(Icons.help_outline), title: const Text('Help and setup'),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const VaultHelp()))),
          if (widget.vaultService != null)
            ListTile(leading: const Icon(Icons.history), title: const Text('Recent activity'),
                subtitle: const Text('Imports, exports, backups and restores'),
                onTap: () => Navigator.push(context, MaterialPageRoute(
                    builder: (_) => TransferHistory(widget.vaultService!.backups)))),
                Card(
                  color: Theme.of(context).colorScheme.surface,
                  child: ListTile(
                    leading: Icon(Icons.lock, color: Theme.of(context).colorScheme.error),
                    title: const Text('Lock Vault Immediately'),
                    subtitle: const Text('Close the current vault and return to unlock.'),
                    onTap: widget.onLockVault,
                  ),
                ),
          ],
          if (page == SettingsPage.setup) _checklist(),
          if (page == SettingsPage.security)
                Card(
                  color: Theme.of(context).colorScheme.surface,
                  child: Column(
                    children: [
                      if (widget.vaultService != null)
                        ListTile(leading: const Icon(Icons.password), title: const Text('Change master password'),
                            onTap: _changePassword),
                      SwitchListTile(
                        secondary: Icon(Icons.security, color: Theme.of(context).colorScheme.primary),
                        title: const Text('Prevent Screenshots & Screen Recording'),
                        subtitle: Text(
                          'Hide screenshots and previews in recent apps.',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                        value: _flagSecureEnabled,
                        activeColor: const Color(0xFFFFD700),
                        onChanged: widget.authService.primary ? _toggleFlagSecure : null,
                      ),
                      const Divider(height: 1),
                      if (widget.authService.primary) SwitchListTile(
                  secondary: Icon(Icons.fingerprint, color: Theme.of(context).colorScheme.primary),
                        title: const Text('Biometric Unlock'),
                        subtitle: Text(
                          _isBiometricsAvailable
                              ? 'Use a fingerprint or face scan.'
                              : 'Set up a strong biometric in Android settings to use this feature.',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                        value: _biometricsEnabled,
                        activeColor: const Color(0xFFFFD700),
                    onChanged: (_biometricsEnabled || _isBiometricsAvailable) ? _toggleBiometrics : null,
                  ),
                  if (widget.authService.primary && _biometricsEnabled)
                    ListTile(leading: const Icon(Icons.fingerprint),
                      title: const Text('Test biometric unlock'),
                      onTap: () async {
                        var passed = false;
                        try {
                          passed = await widget.authService.authenticateWithBiometrics() == widget.masterPassword;
                        } catch (_) {}
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text(passed ? 'Biometric unlock verified.' : 'Not verified. Retry or set up biometric unlock again.')));
                        }
                      }),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: Icon(Icons.run_circle_outlined, color: Theme.of(context).colorScheme.error),
                        title: const Text('Auto-lock'),
                        subtitle: Text(
                          'Lock when you leave the app. System pickers and sign-in can temporarily defer immediate locking for up to 60 seconds.',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                        value: _autoLockEnabled,
                        activeColor: Theme.of(context).colorScheme.error,
                        onChanged: widget.authService.primary ? _toggleAutoLock : null,
                      ),
                      if (_autoLockEnabled && widget.authService.primary)
                        ListTile(
                          title: const Text('Lock after'),
                          subtitle: DropdownButton<int>(
                  isExpanded: true,
                            value: widget.securitySettingsService.lockDelay,
                            items: [
                              for (final seconds in [0, 15, 60, 300])
                                DropdownMenuItem(value: seconds, child: Text(seconds == 0 ? 'Immediately' : '$seconds seconds')),
                            ],
                            onChanged: (value) async {
                              if (value == null) return;
                              await widget.securitySettingsService.setLockDelay(value);
                              if (mounted) setState(() {});
                            },
                          ),
                        ),
                    ],
                  ),
                ),
          if (page == SettingsPage.appearance || page == SettingsPage.recovery ||
              page == SettingsPage.storage || page == SettingsPage.about)
            PreferencesPanel(widget.authService, key: ValueKey(page), page: page!,
                settings: widget.securitySettingsService,
                onVerified: () { if (mounted) setState(() => _verifiedRecovery = true); }),
          if (page == SettingsPage.storage) ...[
              if (widget.vaultService != null)
                LegacyCleanupTile(widget.vaultService!, widget.authService),
            if (widget.selectTab != null)
              ListTile(leading: const Icon(Icons.backup_outlined), title: const Text('Open backups'),
                  onTap: () => widget.selectTab!(1)),
                Card(
                  color: Theme.of(context).colorScheme.surface,
                  child: Column(
                    children: [
                      if (widget.authService.primary) SwitchListTile(
                    secondary: Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
                        title: const Text('Show cloud deletion option'),
                        subtitle: Text(
                          'Allow deleting all Drive backups from the Backups tab.',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                        value: _showWipeCloudData,
                        activeColor: const Color(0xFFFFD700),
                        onChanged: _toggleWipeCloudData,
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: Icon(Icons.memory, color: Theme.of(context).colorScheme.primary),
                        title: const Text('Show temporary storage usage'),
                        subtitle: Text(
                          'Count temporary files.',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                        value: _showCacheStats,
                        activeColor: const Color(0xFFFFD700),
                        onChanged: _toggleCacheStats,
                      ),
                    ],
                  ),
                ),
                if (_showCacheStats) ...[
                  const SizedBox(height: 12),
                  Card(
                    color: Theme.of(context).colorScheme.surfaceContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(color: Theme.of(context).colorScheme.tertiary.withOpacity(0.5)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Row(
                        children: [
                          Icon(Icons.check_circle_outline, color: Theme.of(context).colorScheme.tertiary, size: 28),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Temporary storage',
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _cacheFileCount == 0
                                      ? 'No temporary files found'
                                      : '$_cacheFileCount temporary files (${_formatBytes(_cacheSizeBytes)})',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _cacheFileCount == 0 ? Theme.of(context).colorScheme.tertiary : Theme.of(context).colorScheme.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.refresh, size: 20, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            onPressed: _loadSettings,
                            tooltip: 'Refresh Stats',
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
          ],
          if (page == SettingsPage.about)
                Card(
                  color: Theme.of(context).colorScheme.surface,
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'VeilVault ${preferences.version}',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '• Encryption: Libsodium XChaCha20-Poly1305\n'
                          '• KDF: Argon2id (Interactive Profile)\n'
                          '• Credentials: Android secure storage\n'
                          '• Cloud Sync: Google Drive appDataFolder Sandbox\n'
                          '• Update checks connect to GitHub on request',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant, height: 1.5),
                        ),
                      ],
                    ),
                  ),
                ),
        ]),
      ),
    );
  }
}
