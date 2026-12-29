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

  const SettingsScreen({
    super.key,
    required this.authService,
    required this.securitySettingsService,
    required this.masterPassword,
    required this.onLockVault,
    this.vaultService,
    this.driveService,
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
        return StatefulBuilder(builder: (ctx, update) => PopScope(
          canPop: !busy,
          child: AlertDialog(
            title: const Text('Change master password'),
            content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('All local files, including trash, will be re-encrypted. Keep the old password for older backups. Biometric unlock will be disabled. Create a fresh backup after signing in again.'),
              for (final field in [(current, 'Current password'), (next, 'New password (12+ characters)'), (confirm, 'Repeat new password')])
                TextField(controller: field.$1, enabled: !busy, obscureText: true,
                    autocorrect: false, enableSuggestions: false,
                    decoration: InputDecoration(labelText: field.$2)),
              if (busy) ...[const LinearProgressIndicator(), Text(progress)],
              if (error != null) Text(error!, style: const TextStyle(color: Colors.redAccent)),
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
                  await service.rotation.change(widget.authService, current.text, next.text,
                      () => !mounted || !ctx.mounted,
                      (done, total) { if (ctx.mounted) update(() => progress = 'Verified $done of $total'); });
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (e) {
                  if (ctx.mounted) update(() { busy = false; error = e.toString(); });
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
        setState(() => _biometricsEnabled = true);
      } else {
        await widget.authService.disableBiometrics();
        setState(() => _biometricsEnabled = false);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to update biometrics: $e')),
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
                ? 'Panic Quit Enabled: Vault will auto-lock instantly when backgrounded or screen locks.'
                : 'Panic Quit Disabled.',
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Vault Settings'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Security & Protection',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFFFFD700),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  color: Theme.of(context).colorScheme.surface,
                  child: Column(
                    children: [
                      if (widget.vaultService != null)
                        ListTile(leading: const Icon(Icons.password), title: const Text('Change master password'),
                            onTap: _changePassword),
                      SwitchListTile(
                        secondary: const Icon(Icons.security, color: Color(0xFFFFD700)),
                        title: const Text('Prevent Screenshots & Screen Recording'),
                        subtitle: const Text(
                          'Blocks system screenshots and hides previews in the Recent Apps switcher (FLAG_SECURE).',
                          style: TextStyle(fontSize: 12, color: Colors.white60),
                        ),
                        value: _flagSecureEnabled,
                        activeColor: const Color(0xFFFFD700),
                        onChanged: _toggleFlagSecure,
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.fingerprint, color: Color(0xFFFFD700)),
                        title: const Text('Biometric Unlock'),
                        subtitle: Text(
                          _isBiometricsAvailable
                              ? 'Unlock vault using fingerprint or face scanner.'
                              : 'Biometric hardware not available on this device.',
                          style: const TextStyle(fontSize: 12, color: Colors.white60),
                        ),
                        value: _biometricsEnabled,
                        activeColor: const Color(0xFFFFD700),
                        onChanged: _isBiometricsAvailable ? _toggleBiometrics : null,
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.run_circle_outlined, color: Colors.redAccent),
                        title: const Text('Auto-lock'),
                        subtitle: const Text(
                          'Lock when the app goes into the background.',
                          style: TextStyle(fontSize: 12, color: Colors.white60),
                        ),
                        value: _autoLockEnabled,
                        activeColor: Colors.redAccent,
                        onChanged: _toggleAutoLock,
                      ),
                      if (_autoLockEnabled)
                        ListTile(
                          title: const Text('Lock after'),
                          trailing: DropdownButton<int>(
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
                const SizedBox(height: 24),
                const Text(
                  'Cloud & Storage Controls',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFFFFD700),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  color: Theme.of(context).colorScheme.surface,
                  child: Column(
                    children: [
                      SwitchListTile(
                        secondary: const Icon(Icons.delete_forever, color: Colors.redAccent),
                        title: const Text("Show 'Wipe Cloud Data' Button"),
                        subtitle: const Text(
                          "Display the red Wipe Cloud Data button in Cloud Backups tab.",
                          style: TextStyle(fontSize: 12, color: Colors.white60),
                        ),
                        value: _showWipeCloudData,
                        activeColor: const Color(0xFFFFD700),
                        onChanged: _toggleWipeCloudData,
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.memory, color: Color(0xFFFFD700)),
                        title: const Text('Show temporary storage usage'),
                        subtitle: const Text(
                          'Count files in the vault preview cache.',
                          style: TextStyle(fontSize: 12, color: Colors.white60),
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
                    color: const Color(0xFF1E2A1E),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(color: Colors.greenAccent.withOpacity(0.5)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Row(
                        children: [
                          const Icon(Icons.check_circle_outline, color: Colors.greenAccent, size: 28),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Decrypted Temporary Storage Status',
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _cacheFileCount == 0
                                      ? 'No preview files found'
                                      : '$_cacheFileCount Active Temp File(s) (${_formatBytes(_cacheSizeBytes)})',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _cacheFileCount == 0 ? Colors.greenAccent : Colors.amber,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.refresh, size: 20, color: Colors.white60),
                            onPressed: _loadSettings,
                            tooltip: 'Refresh Stats',
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                const Text(
                  'Vault Session',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFFFFD700),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  color: Theme.of(context).colorScheme.surface,
                  child: ListTile(
                    leading: const Icon(Icons.lock, color: Colors.redAccent),
                    title: const Text('Lock Vault Immediately'),
                    subtitle: const Text('Wipes in-memory keys and locks the vault.'),
                    onTap: widget.onLockVault,
                  ),
                ),
                const SizedBox(height: 24),
                const Text(
                  'About VeilVault',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFFFFD700),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  color: Theme.of(context).colorScheme.surface,
                  child: const Padding(
                    padding: EdgeInsets.all(16.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'VeilVault v2.3.0',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        SizedBox(height: 8),
                        Text(
                          '• Encryption: Libsodium XChaCha20-Poly1305\n'
                          '• KDF: Argon2id (Interactive Profile)\n'
                          '• Storage: Android Keystore Hardware-backed\n'
                          '• Cloud Sync: Google Drive appDataFolder Sandbox\n'
                          '• Privacy: Zero Third-Party Servers or Tracking',
                          style: TextStyle(fontSize: 12, color: Colors.white70, height: 1.5),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
