import 'experience.dart';
import 'features/notifications/notifications.dart';
import 'features/vault/vault_db.dart';
import 'features/vault/cache_maintenance.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:sodium/sodium_sumo.dart';

import 'features/auth/auth_service.dart';
import 'features/auth/auth_ui.dart';
import 'features/cloud_sync/drive_service.dart';
import 'features/cloud_sync/backup_controller.dart';
import 'features/cryptography/file_encryptor.dart';
import 'features/navigation/main_navigation_screen.dart';
import 'features/settings/security_settings_service.dart';
import 'features/vault/vault_repository.dart';
import 'features/vault/vault_service.dart';

// Keep other vault mutations unavailable until the detached merge finishes.
class _RestoreInProgress extends StatelessWidget {
  const _RestoreInProgress(this.controller);
  final BackupController controller;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Restoring from Drive')),
    body: Center(child: Padding(padding: const EdgeInsets.all(24),
      child: ValueListenableBuilder(
        valueListenable: controller.driveProgress,
        builder: (_, progress, _) {
          final (done, total) = progress ?? (0, 0);
          return Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: total == 0 ? null : done / total),
            const SizedBox(height: 12),
            Text(done == total ? 'Finishing restore…' : '$done of $total files verified'),
            ValueListenableBuilder(
              valueListenable: controller.controls,
              builder: (_, _, _) => Wrap(children: [
                TextButton(onPressed: controller.stopped ? null : controller.togglePause,
                    child: Text(controller.paused ? 'Resume' : 'Pause after file')),
                TextButton(onPressed: controller.stopped ? null : controller.cancel,
                    child: Text(controller.stopped ? 'Stopping…' : 'Cancel')),
              ]),
            ),
          ]);
        },
      ),
    )),
  );
}

class VeilVaultApp extends StatefulWidget {
  const VeilVaultApp({super.key});

  @override
  State<VeilVaultApp> createState() => _VeilVaultAppState();
}

class _VeilVaultAppState extends State<VeilVaultApp> with WidgetsBindingObserver {

  AuthService? _authService;
  DriveService? _driveService;
  SecuritySettingsService? _securitySettingsService;
  String? _masterPassword;
  AuthService? _activeAuth;
  VaultService? _activeVault;
  BackupController? _pendingRestore;

  void _restoreChanged() {
    final controller = _pendingRestore;
    if (controller == null || controller.restoringDrive) return;
    controller.driveProgress.removeListener(_restoreChanged);
    _pendingRestore = null;
    if (mounted && _activeAuth?.primary == true) setState(() {});
  }
  final _localDrive = DriveService();
  int _startTab = 0;
  void _preferencesChanged() { if (mounted) setState(() {}); }
  bool _isInit = false;

  List<SharedMediaFile> _pendingSharedMedia = [];
  StreamSubscription? _intentSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    preferences.addListener(_preferencesChanged);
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
    VaultNotifications.lock();
    _pendingRestore?.driveProgress.removeListener(_restoreChanged);
    preferences.removeListener(_preferencesChanged);
    _intentSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool _firstUnlock = true;
  Timer? _lockTimer;
  DateTime? _deadline;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final settings = _securitySettingsService;
    if (state == AppLifecycleState.inactive && _activeAuth?.primary == true && _activeVault != null) {
      unawaited(VaultNotifications.reminders(_activeVault!.backups.repo));
    }
    if (_masterPassword == null || settings == null || !settings.autoLock) return;
    if (state == AppLifecycleState.resumed) {
      _lockTimer?.cancel();
      if (_deadline != null && !DateTime.now().isBefore(_deadline!)) _autoLock();
      _deadline = null;
    } else if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      if (_deadline != null) return;
      final seconds = settings.takeBackgroundDelay();
      if (seconds == 0) {
        _autoLock();
      } else {
        final delay = Duration(seconds: seconds);
        _deadline = DateTime.now().add(delay);
        _lockTimer = Timer(delay, _autoLock);
      }
    }
  }

  Future<void> _initializeServices() async {
    await preferences.load();
    final sodium = await SodiumSumoInit.init();

    final encryptor = FileEncryptor(sodium);
    final repo = VaultRepository();
    final secSettings = SecuritySettingsService();
    final vaultServ = VaultService(encryptor, repo, securitySettingsService: secSettings);

    await CacheMaintenance.coldStart();
    for (final db in VaultDatabase.spaces) {
      final space = VaultRepository(db: db);
      await space.wipeAllTempDecryptedFiles();
      unawaited(CacheMaintenance.trimPreviews(Directory(await space.vaultDirectoryPath)));
    }
    await vaultServ.rotation.cleanup();
    await vaultServ.autoPurgeOldTrash();
    await secSettings.loadLockSettings();
    await secSettings.applyInitialSecuritySettings();

    if (!mounted) return;
    setState(() {

      _authService = AuthService(sodium: sodium);
      _driveService = DriveService();
      _securitySettingsService = secSettings;
      _isInit = true;
    });
  }

  Future<void> _onVaultUnlocked(String password, AuthService auth, int destination) async {
    final service = VaultService(
        FileEncryptor(await SodiumSumoInit.init()), VaultRepository(db: auth.db),
        securitySettingsService: _securitySettingsService);
    await service.rotation.unlock(password);
    if (!auth.primary) {
      await service.rotation.cleanup();
      await service.autoPurgeOldTrash();
    }
    // Android can deliver the prompt result before Flutter regains focus.
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.inactive) {
      final ready = Completer<void>();
      final listener = AppLifecycleListener(onStateChange: (state) {
        if (state != AppLifecycleState.inactive && !ready.isCompleted) ready.complete();
      });
      try {
        await ready.future.timeout(const Duration(seconds: 2), onTimeout: () {});
      } finally {
        listener.dispose();
      }
    }
    if (!mounted || _masterPassword != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    setState(() {
      _firstUnlock = false;
      if (auth.primary) VaultNotifications.unlock(service.backups.repo, _lockVault);
      _activeVault = service;
      _activeAuth = auth;
      _startTab = destination;
      _masterPassword = password;
    });
  }

  void _autoLock() => _lockVault(automatic: true);

  void _lockVault({bool automatic = false}) {
    _lockTimer?.cancel();
    _deadline = null;
    if (!mounted || _masterPassword == null) return;
    final controller = _activeVault?.backups;
    if (automatic && _activeAuth?.primary == true && controller != null &&
        controller.restoringDrive && _pendingRestore == null) {
      _pendingRestore = controller;
      controller.driveProgress.addListener(_restoreChanged);
    }
    VaultNotifications.lock(keepDrive: _pendingRestore != null);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    setState(() {
      _masterPassword = null;
      _securitySettingsService?.isIntentionalBackground = false;
      if (controller != _pendingRestore) controller?.cancel();
      _activeVault?.backups.cipher.endSession();
      _activeVault = null;
      _activeAuth = null;
      _pendingSharedMedia = [];
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      key: ValueKey(_masterPassword != null),
      title: 'VeilVault',
      themeMode: preferences.mode,
      theme: ThemeData(useMaterial3: true, colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF876600))),
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: preferences.pureBlack ? Colors.black : const Color(0xFF121212),
        colorScheme: ColorScheme.dark(
          primary: const Color(0xFFFFD700), // Gold accent
          surface: preferences.pureBlack ? Colors.black : const Color(0xFF1E1E1E),
        ),
        appBarTheme: AppBarTheme(
          backgroundColor: preferences.pureBlack ? Colors.black : const Color(0xFF121212),
          elevation: 0,
        ),
        useMaterial3: true,
      ),
      home: _startupFailed ? Scaffold(body: Center(child: ElevatedButton(onPressed: () { setState(() => _startupFailed = false); _start(); }, child: const Text('Vault unavailable. Retry initialization')))) : !_isInit
        ? const Scaffold(body: Center(child: CircularProgressIndicator()))
        : _masterPassword == null
            ? AuthScreen(
                authService: _authService!,
                  autoPrompt: _firstUnlock,
                onUnlocked: _onVaultUnlocked,
              )
            : _activeAuth!.primary && _pendingRestore != null
                ? _RestoreInProgress(_pendingRestore!)
                : MainNavigationScreen(
                vaultService: _activeVault!,
                driveService: _activeAuth!.primary ? _driveService! : _localDrive,
                startTab: _startTab,
                authService: _activeAuth!,
                securitySettingsService: _securitySettingsService!,
                masterPassword: _masterPassword!,
                onLockVault: _lockVault,
                pendingSharedMedia: _pendingSharedMedia,
                onClearSharedMedia: _clearPendingSharedMedia,
              ),
    );
  }
}
