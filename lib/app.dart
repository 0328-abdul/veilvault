import 'dart:async';
import 'package:flutter/material.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:sodium/sodium_sumo.dart';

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

class _VeilVaultAppState extends State<VeilVaultApp> with WidgetsBindingObserver {
  VaultService? _vaultService;
  AuthService? _authService;
  DriveService? _driveService;
  SecuritySettingsService? _securitySettingsService;
  String? _masterPassword;
  bool _isInit = false;

  List<SharedMediaFile> _pendingSharedMedia = [];
  StreamSubscription? _intentSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initSharingIntent();
    _start();
  }

  bool _startupFailed = false;

  Future<void> _start() async {
    try {
      await _initializeServices();
    } catch (_) {
      if (mounted) setState(() => _startupFailed = true);
    }
  }

  void _initSharingIntent() {
    _intentSubscription = ReceiveSharingIntent.instance.getMediaStream().listen((List<SharedMediaFile> value) {
      if (mounted && value.isNotEmpty) {
        setState(() => _pendingSharedMedia = value);
      }
    });

    ReceiveSharingIntent.instance.getInitialMedia().then((List<SharedMediaFile> value) {
      if (mounted && value.isNotEmpty) {
        setState(() => _pendingSharedMedia = value);
      }
    });
  }

  void _clearPendingSharedMedia() {
    setState(() {
      _pendingSharedMedia = [];
    });
  }

  @override
  void dispose() {
    _lockTimer?.cancel();
    _intentSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Timer? _lockTimer;
  DateTime? _deadline;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final settings = _securitySettingsService;
    if (_masterPassword == null || settings == null || !settings.autoLock) return;
    if (state == AppLifecycleState.resumed) {
      _lockTimer?.cancel();
      if (_deadline != null && !DateTime.now().isBefore(_deadline!)) _lockVault();
      _deadline = null;
    } else if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      if (_deadline != null || settings.isIntentionalBackground) return;
      if (settings.lockDelay == 0) {
        _lockVault();
      } else {
        final delay = Duration(seconds: settings.lockDelay);
        _deadline = DateTime.now().add(delay);
        _lockTimer = Timer(delay, _lockVault);
      }
    }
  }

  Future<void> _initializeServices() async {
    final sodium = await SodiumSumoInit.init();

    final encryptor = FileEncryptor(sodium);
    final repo = VaultRepository();
    final secSettings = SecuritySettingsService();
    final vaultServ = VaultService(encryptor, repo, securitySettingsService: secSettings);

    await repo.wipeAllTempDecryptedFiles();
    await vaultServ.rotation.cleanup();
    await vaultServ.autoPurgeOldTrash();
    await secSettings.loadLockSettings();
    await secSettings.applyInitialSecuritySettings();

    if (!mounted) return;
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
    _lockTimer?.cancel();
    _deadline = null;
    if (!mounted || _masterPassword == null) return;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    setState(() {
      _masterPassword = null;
      _vaultService?.backups.cancel();
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      key: ValueKey(_masterPassword != null),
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
      home: _startupFailed ? Scaffold(body: Center(child: ElevatedButton(onPressed: () { setState(() => _startupFailed = false); _start(); }, child: const Text('Vault unavailable. Retry initialization')))) : !_isInit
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
                pendingSharedMedia: _pendingSharedMedia,
                onClearSharedMedia: _clearPendingSharedMedia,
              ),
    );
  }
}
