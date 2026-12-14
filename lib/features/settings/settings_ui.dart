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
                        title: const Text('Panic Quit (Auto-Lock)'),
                        subtitle: const Text(
                          'Instantly lock the vault when the app is backgrounded, minimized, or screen turns off.',
                          style: TextStyle(fontSize: 12, color: Colors.white60),
                        ),
                        value: _autoLockEnabled,
                        activeColor: Colors.redAccent,
                        onChanged: _toggleAutoLock,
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
                        title: const Text('Show Decrypted RAM / Memory Stats'),
                        subtitle: const Text(
                          'Display active temporary decrypted file memory counters.',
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
                                      ? '0 Files (0 B) • 100% Clean & Isolated'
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
