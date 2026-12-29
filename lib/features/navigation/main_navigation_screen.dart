import 'package:flutter/material.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import '../auth/auth_service.dart';
import '../cloud_sync/drive_service.dart';
import '../cloud_sync/cloud_sync_ui.dart';
import '../settings/security_settings_service.dart';
import '../settings/settings_ui.dart';
import '../vault/vault_service.dart';
import '../vault/vault_ui.dart';

class MainNavigationScreen extends StatefulWidget {
  final VaultService vaultService;
  final DriveService driveService;
  final AuthService authService;
  final SecuritySettingsService securitySettingsService;
  final String masterPassword;
  final VoidCallback onLockVault;
  final List<SharedMediaFile>? pendingSharedMedia;
  final VoidCallback? onClearSharedMedia;

  const MainNavigationScreen({
    super.key,
    required this.vaultService,
    required this.driveService,
    required this.authService,
    required this.securitySettingsService,
    required this.masterPassword,
    required this.onLockVault,
    this.pendingSharedMedia,
    this.onClearSharedMedia,
  });

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> {
  int _currentIndex = 0;
  final GlobalKey<VaultGalleryScreenState> _vaultKey = GlobalKey<VaultGalleryScreenState>();
  final GlobalKey<CloudSyncScreenState> _cloudKey = GlobalKey<CloudSyncScreenState>();

  void _onTabTapped(int index) {
    setState(() => _currentIndex = index);
    if (index == 0) {
      _vaultKey.currentState?.loadFiles();
    } else if (index == 1) {
      _cloudKey.currentState?.refreshSettings();
    }
  }

  @override
  Widget build(BuildContext context) {
    final screens = [
      VaultGalleryScreen(
        key: _vaultKey,
        onLock: widget.onLockVault,
        vaultService: widget.vaultService,
        masterPassword: widget.masterPassword,
        pendingSharedMedia: widget.pendingSharedMedia,
        onClearSharedMedia: widget.onClearSharedMedia,
        driveService: widget.driveService,
      ),
      CloudSyncScreen(
        key: _cloudKey,
        password: widget.masterPassword,
        driveService: widget.driveService,
        vaultService: widget.vaultService,
      ),
      SettingsScreen(
        authService: widget.authService,
        securitySettingsService: widget.securitySettingsService,
        masterPassword: widget.masterPassword,
        onLockVault: widget.onLockVault,
        vaultService: widget.vaultService,
        driveService: widget.driveService,
      ),
    ];

    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: screens,
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _currentIndex,
        onTap: _onTabTapped,
        backgroundColor: const Color(0xFF1E1E1E),
        selectedItemColor: const Color(0xFFFFD700),
        unselectedItemColor: Colors.white54,
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.lock),
            label: 'Vault',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.cloud),
            label: 'Cloud Backups',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
