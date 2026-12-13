import 'package:flutter/material.dart';
import 'package:sodium_libs/sodium_libs_sumo.dart';

import 'features/auth/auth_service.dart';
import 'features/auth/auth_ui.dart';
import 'features/cloud_sync/drive_service.dart';
import 'features/cryptography/file_encryptor.dart';
import 'features/navigation/main_navigation_screen.dart';
import 'features/settings/security_settings_service.dart';
import 'features/vault/vault_repository.dart';
import 'features/vault/vault_service.dart';

class VeilVaultApp extends StatefulWidget {
  const VeilVaultApp({super.key});

  @override
  State<VeilVaultApp> createState() => _VeilVaultAppState();
}

class _VeilVaultAppState extends State<VeilVaultApp> {
  VaultService? _vaultService;
  AuthService? _authService;
  DriveService? _driveService;
  SecuritySettingsService? _securitySettingsService;
  String? _masterPassword;
  bool _isInit = false;

  @override
  void initState() {
    super.initState();
    _initializeServices();
  }

  Future<void> _initializeServices() async {
    // 1. Initialize Libsodium Sumo
    final sodium = await SodiumSumoInit.init();

    // 2. Initialize Services
    final encryptor = FileEncryptor(sodium);
    final repo = VaultRepository();
    final secSettings = SecuritySettingsService();
    final vaultServ = VaultService(encryptor, repo);

    // 3. Clean up any leftover decrypted temp files from a previous app crash
    await repo.wipeAllTempDecryptedFiles();

    // 4. Auto-purge Recycle Bin items older than 30 days
    await vaultServ.autoPurgeOldTrash();

    // 5. Apply FLAG_SECURE on launch based on user preference
    await secSettings.applyInitialSecuritySettings();

    setState(() {
      _vaultService = vaultServ;
      _authService = AuthService(sodium: sodium);
      _driveService = DriveService();
      _securitySettingsService = secSettings;
      _isInit = true;
    });
  }

  void _onVaultUnlocked(String password) {
    setState(() {
      _masterPassword = password;
    });
  }

  void _lockVault() {
    setState(() {
      _masterPassword = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VeilVault',
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF121212),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFFD700), // Gold accent
          surface: Color(0xFF1E1E1E), // Charcoal
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF121212),
          elevation: 0,
        ),
        useMaterial3: true,
      ),
      home: !_isInit
        ? const Scaffold(body: Center(child: CircularProgressIndicator(color: Color(0xFFFFD700))))
        : _masterPassword == null
            ? AuthScreen(
                authService: _authService!,
                onUnlocked: _onVaultUnlocked,
              )
            : MainNavigationScreen(
                vaultService: _vaultService!,
                driveService: _driveService!,
                authService: _authService!,
                securitySettingsService: _securitySettingsService!,
                masterPassword: _masterPassword!,
                onLockVault: _lockVault,
              ),
    );
  }
}
