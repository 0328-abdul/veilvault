import 'package:flutter/material.dart';
import '../auth/auth_service.dart';
import 'security_settings_service.dart';

class SettingsScreen extends StatefulWidget {
  final AuthService authService;
  final SecuritySettingsService securitySettingsService;
  final String masterPassword;
  final VoidCallback onLockVault;

  const SettingsScreen({
    super.key,
    required this.authService,
    required this.securitySettingsService,
    required this.masterPassword,
    required this.onLockVault,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _flagSecureEnabled = true;
  bool _biometricsEnabled = false;
  bool _isBiometricsAvailable = false;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final flagSecure = await widget.securitySettingsService.isFlagSecureEnabled();
    final bioAvailable = await widget.authService.isBiometricsAvailable();
    final bioEnabled = await widget.authService.isBiometricsEnabled();

    setState(() {
      _flagSecureEnabled = flagSecure;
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
                    ],
                  ),
                ),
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
                          'VeilVault v2.0.0',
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
                const SizedBox(height: 32),
                const Center(
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.code, size: 14, color: Color(0xFFFFD700)),
                          SizedBox(width: 6),
                          Text(
                            'Maintained with ❤️ by Abdul Aleem',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFFFFD700),
                              letterSpacing: 0.5,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: 4),
                      Text(
                        'VeilVault v2.0.0 • Zero-Knowledge Encryption',
                        style: TextStyle(fontSize: 10, color: Colors.white38),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
    );
  }
}
