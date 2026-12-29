import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'portable_backup.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'backup_controller.dart';
import '../vault/vault_service.dart';
import 'drive_service.dart';

class CloudSyncScreen extends StatefulWidget {
  final DriveService driveService;
  final String password;
  final VaultService vaultService;

  const CloudSyncScreen({
    super.key,
    required this.driveService,
    required this.password,
    required this.vaultService,
  });

  @override
  State<CloudSyncScreen> createState() => CloudSyncScreenState();
}

class CloudSyncScreenState extends State<CloudSyncScreen> {
  void _update(VoidCallback update) { if (mounted) setState(update); }

  List<drive.File> _cloudFiles = [];
  final Set<String> _selectedIds = {};
  bool _isLoading = false;
  bool _isSelectionMode = false;
  List<drive.File> _indexes = [];
  bool _hasDatabaseBackup = false;
  bool _showWipeCloudButton = true;
  double _totalStorageBytes = 0.0;
  String? _statusMessage;
  static const _channel = MethodChannel('com.example.veilvault/security');
  String _queueStatus = '';
  bool _daily = false;
  bool _wifi = false;
  bool _charging = false;
  Timer? _schedule;

  @override
  void dispose() {
    _schedule?.cancel();
    super.dispose();
  }

  Future<void> _runScheduledBackup() async {
    final account = widget.driveService.currentUser?.id;
    final settings = widget.vaultService.securitySettingsService;
    if (widget.vaultService.rotation.busy || !_daily || _isLoading || account == null || settings == null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    try {
      if (!await settings.backupDue(account) || !mounted || !_daily) return;
      if (!await settings.conditionsMet() || !mounted) return;
      final local = await widget.vaultService.getAllActiveFiles();
      if (!mounted || local.isEmpty || _cloudFiles.length > local.length) return;
      _update(() => _isLoading = true);
      await widget.vaultService.backups.sync(widget.driveService, widget.password,
          cancelled: () => !mounted || !_daily || account != widget.driveService.currentUser?.id ||
              WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed,
          progress: (uploaded, skipped, total) => _update(() {
            _statusMessage = 'Daily backup • ${uploaded + skipped} of $total';
          }));
      await settings.recordBackup(account);
      if (mounted) await _loadCloudBackups();
    } catch (error) {
      _update(() => _statusMessage = 'Daily backup paused. $error');
    } finally {
      _update(() => _isLoading = false);
    }
  }

  @override
  void initState() {
    super.initState();
    refreshSettings();
    _initDriveSession().then((_) {
      if (mounted) _runScheduledBackup();
    });
    _schedule = Timer.periodic(const Duration(minutes: 15), (_) => _runScheduledBackup());
  }

  Future<void> _checkQueue() async {
    if (!Platform.isAndroid) return;
    final message = await _channel.invokeMethod<String>('queueStatus');
    _update(() => _queueStatus = message ?? '');
  }

  Future<void> _queueUpload() async {
    final account = widget.driveService.currentUser?.id;
    if (account == null || _isLoading || widget.vaultService.rotation.busy) return;
    final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Queue encrypted backup?'),
      content: const Text('Keep the app unlocked while it prepares the snapshot. Android can then finish the upload to your connected Drive account while the vault is locked. Wi-Fi and charging preferences apply.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Prepare')),
      ],
    ));
    if (!mounted || confirm != true) return;
    final service = widget.vaultService;
    final driveService = widget.driveService;
    _update(() { _isLoading = true; _statusMessage = 'Preparing encrypted files…'; });
    try {
      final cloud = await driveService.listEncryptedBackups();
      if (!mounted) return;
      final present = {for (final f in cloud) f.name: f.sha256Checksum};
      await service.backups.prepareSnapshot(widget.password, () => !mounted, (files) async {
        final entries = <Map<String, dynamic>>[];
        for (final entry in files.entries) {
          if (!mounted || driveService.currentUser?.id != account) throw StateError('Session ended');
          final digest = (await sha256.bind(entry.value.openRead()).first).toString();
          if (entry.key != DriveService.indexName && present[entry.key] == digest) continue;
          entries.add({'name': entry.key, 'hash': digest, 'size': await entry.value.length()});
        }
        if (!mounted) throw StateError('Session ended');
        await _channel.invokeMethod<void>('queueBackup', {
          'account': account, 'entries': jsonEncode(entries), 'path': files[DriveService.indexName]!.path,
          'wifi': _wifi, 'charging': _charging,
        });
      });
      _update(() => _statusMessage = null);
      await _checkQueue();
    } catch (e) {
      _update(() => _statusMessage = 'Queue error. $e');
    } finally {
      _update(() => _isLoading = false);
    }
  }

  Future<void> refreshSettings() async {
    await _checkQueue();
    if (!mounted) return;
    final secSettings = widget.vaultService.securitySettingsService;
    if (secSettings != null) {
      final showWipe = await secSettings.isWipeCloudDataVisible();
      if (mounted) {
        _update(() {
          _showWipeCloudButton = showWipe;
        });
      }
    }
  }

  Future<void> _initDriveSession() async {
    if (!widget.driveService.isSignedIn) {
      await widget.driveService.signInSilently();
    }
    if (widget.driveService.isSignedIn) {
      await _loadCloudBackups();
    }
  }

  Future<void> _handleSignIn() async {
    _update(() => _isLoading = true);
    try {
      final settings = widget.vaultService.securitySettingsService;
      if (settings != null) settings.isIntentionalBackground = true;
      final success = await widget.driveService.signIn().whenComplete(() {
        if (settings != null) settings.isIntentionalBackground = false;
      });
      if (success) {
        await _loadCloudBackups();
      } else {
        _update(() => _statusMessage = 'Google Sign-In canceled');
      }
    } catch (e) {
      _update(() => _statusMessage = 'Sign in failed: $e');
    } finally {
      _update(() => _isLoading = false);
    }
  }

  Future<void> _handleSignOut() async {
    if (Platform.isAndroid) await _channel.invokeMethod<void>('cancelQueue');
    await widget.driveService.signOut();
    _update(() {
      _daily = false;
      _indexes = [];
      _cloudFiles = [];
      _selectedIds.clear();
      _isSelectionMode = false;
      _hasDatabaseBackup = false;
      _totalStorageBytes = 0.0;
      _statusMessage = 'Signed out';
    });
  }

  Future<void> _loadCloudBackups() async {
    _update(() => _isLoading = true);
    try {
      final files = await widget.driveService.listEncryptedBackups();
      final hasDb = files.any((f) => DriveService.isIndex(f.name));
      final blobsOnly = files.where((f) => !DriveService.isIndex(f.name)).toList();

      double bytes = 0.0;
      for (var f in blobsOnly) {
        if (f.size != null) {
          bytes += double.tryParse(f.size!) ?? 0.0;
        }
      }

      final secSettings = widget.vaultService.securitySettingsService;
      bool showWipe = true;
      if (secSettings != null) {
        showWipe = await secSettings.isWipeCloudDataVisible();
      }

      final account = widget.driveService.currentUser?.id;
      final daily = account != null && secSettings != null && await secSettings.dailyBackup(account);
      final wifi = await secSettings?.condition('wifi') ?? false;
      final charging = await secSettings?.condition('charging') ?? false;
      _update(() {
        _wifi = wifi;
        _charging = charging;
        _daily = daily;
        _indexes = BackupController.indexes(files);
        _hasDatabaseBackup = hasDb;
        _cloudFiles = blobsOnly;
        _totalStorageBytes = bytes;
        _showWipeCloudButton = showWipe;
        _selectedIds.clear();
        _isSelectionMode = false;
        _statusMessage = null;
      });
    } catch (e) {
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('401') || errStr.contains('unauthorized')) {
        await _handleSignOut();
        _update(() => _statusMessage = 'Google session expired. Please connect again.');
      } else {
        _update(() => _statusMessage = 'Failed to load backups: $e');
      }
    } finally {
      _update(() => _isLoading = false);
    }
  }

  void _toggleSelection(String? id) {
    if (id == null) return;
    _update(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        if (_selectedIds.isEmpty) _isSelectionMode = false;
      } else {
        _selectedIds.add(id);
        _isSelectionMode = true;
      }
    });
  }

  void _toggleSelectAll() {
    _update(() {
      if (_selectedIds.length == _cloudFiles.length) {
        _selectedIds.clear();
        _isSelectionMode = false;
      } else {
        _selectedIds.clear();
        for (var file in _cloudFiles) {
          if (file.id != null) _selectedIds.add(file.id!);
        }
        _isSelectionMode = true;
      }
    });
  }

  Future<void> _portable(bool exporting) async {
    final service = widget.vaultService;
    final settings = service.securitySettingsService;
    if (_isLoading || service.backups.busy || service.rotation.busy) return;
    final password = widget.password;
    _update(() { _isLoading = true; _statusMessage = 'Preparing encrypted backup…'; });
    try {
      if (exporting) {
        await service.backups.exportPortable(password, () => !mounted, (file) async {
          if (settings != null) settings.isIntentionalBackground = true;
          const channel = MethodChannel('com.example.veilvault/security');
          if (await channel.invokeMethod<bool>('saveBackup', {'path': file.path}) != true) {
            throw StateError('Export cancelled');
          }
        });
        _update(() => _statusMessage = 'Encrypted archive saved. Keep the current password for recovery.');
      } else {
        if (settings != null) settings.isIntentionalBackground = true;
        final result = await FilePicker.platform.pickFiles(type: FileType.any);
        if (settings != null) settings.isIntentionalBackground = false;
        if (result == null || !mounted) {
          _update(() => _statusMessage = null);
          return;
        }
        final backup = PortableBackup(File(result.files.single.path!));
        String oldPassword = '';
        final accepted = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('Merge encrypted backup?'),
          content: TextField(obscureText: true, autocorrect: false, enableSuggestions: false,
              onChanged: (value) => oldPassword = value,
              decoration: const InputDecoration(labelText: 'Old password if different')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Merge')),
          ],
        ));
        if (accepted != true || !mounted) {
          _update(() => _statusMessage = null);
          return;
        }
        await service.backups.restore(driveService: backup, password: password,
            backupPassword: oldPassword.isEmpty ? null : oldPassword,
            onProgress: (_, __, message) => _update(() => _statusMessage = message));
        _update(() => _statusMessage = 'Archive verified and merged.');
      }
    } catch (error) {
      _update(() => _statusMessage = 'Archive operation incomplete. $error');
    } finally {
      if (settings != null) settings.isIntentionalBackground = false;
      _update(() => _isLoading = false);
    }
  }

  Future<void> _manageIndexes() async {
    final remove = <String>{};
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) =>
      StatefulBuilder(builder: (ctx, refresh) => AlertDialog(
        title: const Text('Manage backup history'),
        content: SizedBox(width: 360, child: ListView(shrinkWrap: true, children: [
          const Text('Selected indexes will be permanently deleted. Media files and the newest index will stay on Drive.'),
          for (final item in _indexes.skip(1))
            CheckboxListTile(value: remove.contains(item.id),
              title: Text('${item.modifiedTime?.toLocal()}'),
              subtitle: Text(item.name == DriveService.indexName ? 'Encrypted' : 'Legacy plaintext metadata'),
              onChanged: (checked) => refresh(() {
                if (checked == true) { remove.add(item.id!); } else { remove.remove(item.id); }
              })),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: remove.isEmpty ? null : () => Navigator.pop(ctx, true),
            child: Text('Permanently delete ${remove.length}')),
        ],
      )));
    if (confirmed != true || !mounted) return;
    _update(() => _isLoading = true);
    try {
      final current = BackupController.indexes(await widget.driveService.listEncryptedBackups());
      if (current.firstOrNull?.id != _indexes.first.id) throw StateError('History changed. Refresh first.');
      await widget.driveService.deleteBackupsInParallel(remove.toList());
      await _loadCloudBackups();
    } catch (error) {
      _update(() => _statusMessage = 'History cleanup incomplete. $error');
    } finally {
      _update(() => _isLoading = false);
    }
  }

  Future<void> _restoreFullVaultStructureAndFiles() async {
    final selected = await showDialog<drive.File>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Choose a backup'),
        children: [
          for (final item in _indexes)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, item),
              child: Text('${item.modifiedTime?.toLocal() ?? item.createdTime}\n${item.name == DriveService.indexName ? "Encrypted index" : "Legacy unencrypted index"}'),
            ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    String? historicalPassword;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.settings_backup_restore, color: Color(0xFFFFD700)),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Restore Entire Vault Structure?',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Files will be verified and merged. Keep the password blank for a current backup.'),
          TextField(obscureText: true, enableSuggestions: false, autocorrect: false,
            onChanged: (value) => historicalPassword = value.isEmpty ? null : value,
            decoration: const InputDecoration(labelText: 'Previous backup password (optional)')),
        ])),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFFD700), foregroundColor: Colors.black),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Restore Full Vault'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      if (!mounted) return;

      final progressNotifier = ValueNotifier<Map<String, dynamic>>({
        'processed': 0,
        'total': 1,
        'statusText': 'Downloading vault database metadata...',
      });

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PopScope(canPop: false, child: AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.settings_backup_restore, color: Color(0xFFFFD700)),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Restoring Vault...',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: ValueListenableBuilder<Map<String, dynamic>>(
              valueListenable: progressNotifier,
              builder: (context, val, child) {
                final processed = val['processed'] as int? ?? 0;
                final total = val['total'] as int? ?? 1;
                final statusText = val['statusText'] as String? ?? 'Restoring files...';
                final double progress = total > 0 ? (processed / total).clamp(0.0, 1.0) : 0.0;

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(
                      value: progress,
                      color: const Color(0xFFFFD700),
                      backgroundColor: Colors.white12,
                    ),
                    const SizedBox(height: 16),
                    _TransferActions(widget.vaultService.backups),
                    Text(
                      statusText,
                      style: const TextStyle(color: Colors.white70),
                      textAlign: TextAlign.center,
                    ),
                  ],
                );
              },
            ),
          ),
        )),
      );

      try {
        await widget.vaultService.backups.restore(
          indexId: selected.id,
          backupPassword: historicalPassword,
          password: widget.password,
          driveService: widget.driveService,
          onProgress: (processed, total, statusText) {
            progressNotifier.value = {
              'processed': processed,
              'total': total,
              'statusText': statusText,
            };
          },
        );
        await _loadCloudBackups();
        _update(() => _statusMessage = 'Backup verified and merged. Existing local entries were kept.');
      } catch (e) {
        _update(() => _statusMessage = 'Full restore error: $e');
      } finally {
        if (mounted) Navigator.of(context, rootNavigator: true).pop();
      }
    }
  }

  Future<void> _batchRestoreCloudBackups() async {
    final selectedFiles = _cloudFiles.where((f) => f.id != null && _selectedIds.contains(f.id)).toList();
    if (selectedFiles.isEmpty) return;

    if (!mounted) return;

    int restoredCount = 0;
    final progressStream = StreamController<double>();

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.download, color: Color(0xFFFFD700)),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Restoring Backups...',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: StreamBuilder<double>(
            stream: progressStream.stream,
            initialData: 0.0,
            builder: (context, snapshot) {
              final progress = snapshot.data ?? 0.0;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(
                    value: progress,
                    color: const Color(0xFFFFD700),
                    backgroundColor: Colors.white12,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Downloading $restoredCount of ${selectedFiles.length} file(s)...',
                    style: const TextStyle(color: Colors.white70),
                    textAlign: TextAlign.center,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );

    try {
      for (int i = 0; i < selectedFiles.length; i++) {
        final file = selectedFiles[i];
        if (file.id != null && file.name != null) {
          await widget.vaultService.restoreEncryptedBackup(
            password: widget.password,
            driveFileId: file.id!,
            fileName: file.name!,
            driveService: widget.driveService,
          );
          restoredCount++;
          await Future.delayed(const Duration(milliseconds: 10));
          progressStream.add((i + 1) / selectedFiles.length);
        }
      }
      _update(() => _statusMessage = 'Successfully restored $restoredCount backup(s) to Vault!');
    } catch (e) {
      _update(() => _statusMessage = 'Restore error: $e');
    } finally {
      progressStream.close();
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
      _update(() {
        _selectedIds.clear();
        _isSelectionMode = false;
      });
    }
  }

  Future<void> _batchDeleteCloudBackups() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Delete Cloud Backups?'),
        content: Text('Are you sure you want to delete ${_selectedIds.length} cloud backup(s) from Google Drive?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      _update(() => _isLoading = true);
      try {
        await widget.driveService.deleteBackupsInParallel(_selectedIds.toList());
        await _loadCloudBackups();
        _update(() => _statusMessage = 'Deleted selected cloud backups.');
      } catch (e) {
        _update(() => _statusMessage = 'Delete error: $e');
      } finally {
        _update(() => _isLoading = false);
      }
    }
  }

  Future<void> _wipeAllCloudDataConfirm() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.delete_forever, color: Colors.redAccent),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Wipe All Cloud Backups?',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: const SingleChildScrollView(
          child: Text(
            'This will permanently delete all encrypted files and the vault database backup from your Google Drive appDataFolder.',
            style: TextStyle(color: Colors.white70),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Wipe Everything'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      if (!mounted) return;

      final initialFiles = await widget.driveService.listEncryptedBackups();
      if (!mounted) return;

      if (initialFiles.isEmpty) {
        _update(() => _statusMessage = 'No cloud backups found to wipe.');
        return;
      }

      final progressNotifier = ValueNotifier<Map<String, int>>({
        'deleted': 0,
        'total': initialFiles.length,
      });

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.delete_forever, color: Colors.redAccent),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Wiping Cloud Data...',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: ValueListenableBuilder<Map<String, int>>(
              valueListenable: progressNotifier,
              builder: (context, val, child) {
                final deleted = val['deleted'] ?? 0;
                final total = val['total'] ?? 1;
                final double progress = total > 0 ? (deleted / total).clamp(0.0, 1.0) : 0.0;

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(
                      value: progress,
                      color: Colors.redAccent,
                      backgroundColor: Colors.white12,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Deleted $deleted of $total cloud item(s)...',
                      style: const TextStyle(color: Colors.white70),
                      textAlign: TextAlign.center,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );

      int totalWiped = 0;
      try {
        if (Platform.isAndroid) await _channel.invokeMethod<void>('cancelQueue');
        totalWiped = await widget.driveService.wipeAllAppData(
          onProgress: (deleted, total) {
            progressNotifier.value = {
              'deleted': deleted,
              'total': total,
            };
          },
        );
      } catch (e) {
        _update(() => _statusMessage = 'Wipe error: $e');
      } finally {
        if (mounted) Navigator.of(context, rootNavigator: true).pop();
      }

      await _loadCloudBackups();
      if (mounted) {
        _update(() => _statusMessage = 'Successfully wiped all $totalWiped cloud item(s) from Google Drive.');
      }
    }
  }

  Future<void> _syncLocalVaultToCloud() async {
    final localFiles = await widget.vaultService.getAllActiveFiles();

    if (!mounted) return;
    if (localFiles.isEmpty) {
      _update(() => _statusMessage = 'Vault is empty. No files to sync.');
      return;
    }

    // Overwrite Protection Safeguard:
    // If Cloud contains significantly more files than local vault, warn user before overwriting cloud database!
    if (_hasDatabaseBackup) {
      try {
        final cloudFiles = await widget.driveService.listEncryptedBackups();
        final blobsOnly = cloudFiles.where((f) => !DriveService.isIndex(f.name)).toList();

        if (blobsOnly.length > localFiles.length) {
          if (!mounted) return;
          final confirmOverwrite = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: const Color(0xFF1E1E1E),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: const Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: Colors.amber),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text('Cloud Backup Detected!'),
                  ),
                ],
              ),
              content: Text(
                'Google Drive already contains ${blobsOnly.length} file backups, but your current local vault only has ${localFiles.length} item(s).\n\n'
                'Sync will create a new snapshot of local items. Older indexes remain available. Restore first to include missing files.',
                style: const TextStyle(color: Colors.white70),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel & Restore First', style: TextStyle(color: Color(0xFFFFD700))),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Proceed Sync'),
                ),
              ],
            ),
          );

          if (confirmOverwrite != true) return;
        }
      } catch (e) {
        if (mounted) _update(() => _statusMessage = 'Could not check cloud backup: $e');
        return;
      }
    }
    if (!mounted) return;
    int uploadedCount = 0;
    int skippedCount = 0;
    int processedCount = 0;


    final progressStream = StreamController<double>();

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(canPop: false, child: AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.cloud_upload, color: Color(0xFFFFD700)),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Syncing Vault...',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: StreamBuilder<double>(
            stream: progressStream.stream,
            initialData: 0.0,
            builder: (context, snapshot) {
              final progress = snapshot.data ?? 0.0;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _TransferActions(widget.vaultService.backups),
                  LinearProgressIndicator(
                    value: progress,
                    color: const Color(0xFFFFD700),
                    backgroundColor: Colors.white12,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Uploaded: $uploadedCount | Skipped: $skippedCount\nProgress: $processedCount of ${localFiles.length} file(s)',
                    style: const TextStyle(color: Colors.white70),
                    textAlign: TextAlign.center,
                  ),
                ],
              );
            },
          ),
        ),
      )),
    );

    try {
      await widget.vaultService.backups.sync(widget.driveService, widget.password,
        cancelled: () => !mounted,
        progress: (uploaded, skipped, total) {
          uploadedCount = uploaded;
          skippedCount = skipped;
          processedCount = uploaded + skipped;
          progressStream.add(processedCount / total);
        },
      );
      if (!mounted) return;
      await _loadCloudBackups();
      final account = widget.driveService.currentUser?.id;
      if (account != null) await widget.vaultService.securitySettingsService?.recordBackup(account);
      if (mounted) _update(() => _statusMessage = 'Backup verified. Uploaded $uploadedCount, unchanged $skippedCount.');
    } catch (e) {
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('storagequotaexceeded')) {
        _update(() => _statusMessage = 'Google Drive storage is full (Quota Exceeded). Please free up space in your Google account.');
      } else if (errStr.contains('401') || errStr.contains('unauthorized')) {
        await _handleSignOut();
        _update(() => _statusMessage = 'Google session expired. Please connect again.');
      } else {
        _update(() => _statusMessage = 'Sync error: $e');
      }
    } finally {
      progressStream.close();
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
  }

  Future<void> _deleteCloudBackup(String fileId) async {
    _update(() => _isLoading = true);
    try {
      await widget.driveService.deleteBackup(fileId);
      await _loadCloudBackups();
    } catch (e) {
      _update(() => _statusMessage = 'Failed to delete backup: $e');
    } finally {
      _update(() => _isLoading = false);
    }
  }

  String _formatSize(double bytes) {
    if (bytes < 1024) return '${bytes.toStringAsFixed(0)} B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final isSignedIn = widget.driveService.isSignedIn;
    final isAllSelected = _cloudFiles.isNotEmpty && _selectedIds.length == _cloudFiles.length;

    return Scaffold(
      appBar: AppBar(
        title: _isSelectionMode ? Text('${_selectedIds.length} Selected') : const Text('Google Drive Backups'),
        actions: _isSelectionMode
            ? [
                IconButton(
                  icon: Icon(isAllSelected ? Icons.select_all : Icons.deselect),
                  tooltip: isAllSelected ? 'Deselect All' : 'Select All',
                  onPressed: _toggleSelectAll,
                ),
                IconButton(
                  icon: const Icon(Icons.download, color: Color(0xFFFFD700)),
                  tooltip: 'Restore Selected Backups',
                  onPressed: _batchRestoreCloudBackups,
                ),
                IconButton(
                  icon: const Icon(Icons.delete, color: Colors.redAccent),
                  tooltip: 'Delete Selected Backups',
                  onPressed: _batchDeleteCloudBackups,
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => _update(() {
                    _selectedIds.clear();
                    _isSelectionMode = false;
                  }),
                ),
              ]
            : [
                if (isSignedIn)
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    onPressed: _loadCloudBackups,
                  ),
              ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white12),
              ),
              child: Row(
                children: [
                  Icon(
                    isSignedIn ? Icons.cloud_done : Icons.cloud_off,
                    size: 40,
                    color: isSignedIn ? const Color(0xFFFFD700) : Colors.white38,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isSignedIn
                              ? 'Connected: ${widget.driveService.currentUser?.email}'
                              : 'Not Connected',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Zero-Knowledge: Encrypted binary blobs are stored in appDataFolder.',
                          style: TextStyle(fontSize: 12, color: Colors.white60),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (!isSignedIn)
              ElevatedButton.icon(
                onPressed: _isLoading ? null : _handleSignIn,
                icon: const Icon(Icons.login),
                label: const Text('Connect Google Drive'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFFD700),
                  foregroundColor: Colors.black,
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
              )
            else ...[
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E2A1E),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFFFD700).withOpacity(0.6), width: 1.5),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Cloud Storage Used',
                              style: TextStyle(fontSize: 13, color: Colors.white60),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _formatSize(_totalStorageBytes),
                              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Color(0xFFFFD700)),
                            ),
                          ],
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            const Text(
                              'Total Items Synced',
                              style: TextStyle(fontSize: 13, color: Colors.white60),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${_cloudFiles.length} Blobs',
                              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Colors.white),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const Divider(height: 32, color: Colors.white12),
                    Row(
                      children: [
                        Icon(
                          _hasDatabaseBackup ? Icons.check_circle : Icons.warning_amber_rounded,
                          color: _hasDatabaseBackup ? Colors.greenAccent : Colors.amber,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _hasDatabaseBackup
                                ? '${_indexes.length} backup indexes • ${_indexes.first.modifiedTime?.toLocal().toString().split('.').first ?? 'Unknown date'}'
                                : 'Folder Structure Backup Missing (Sync to upload)',
                            style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.8)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _isLoading ? null : _syncLocalVaultToCloud,
                      icon: const Icon(Icons.cloud_upload),
                      label: const Text('Sync Vault'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFFD700),
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _isLoading || !_hasDatabaseBackup ? null : _restoreFullVaultStructureAndFiles,
                      icon: const Icon(Icons.settings_backup_restore),
                      label: const Text('Restore Vault'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _hasDatabaseBackup ? Colors.white12 : Colors.white10,
                        foregroundColor: _hasDatabaseBackup ? Colors.white : Colors.white38,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Daily backup while unlocked'),
                subtitle: const Text('Runs while VeilVault is open. May use mobile data.'),
                value: _daily,
                onChanged: _isLoading ? null : (enabled) async {
                  final account = widget.driveService.currentUser?.id;
                  if (account == null) return;
                  await widget.vaultService.securitySettingsService?.setDailyBackup(account, enabled);
                  _update(() => _daily = enabled);
                  if (enabled && mounted) _update(() => _statusMessage = 'Schedule enabled. Conditions checked every 15 minutes.');
                },
              ),
              if (Platform.isAndroid) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Background upload'),
                  subtitle: Text(_queueStatus.isEmpty ? 'Upload a prepared snapshot after locking' : _queueStatus),
                  trailing: IconButton(tooltip: 'Refresh queue', onPressed: _checkQueue, icon: const Icon(Icons.refresh)),
                ),
                Wrap(children: [
                  TextButton(onPressed: _isLoading ? null : _queueUpload, child: const Text('Queue backup')),
                  if (_queueStatus.isNotEmpty)
                    TextButton(onPressed: () async {
                      await _channel.invokeMethod<void>('cancelQueue');
                      await _checkQueue();
                    }, child: const Text('Clear queue')),
                ]),
              ],
              if (_daily || Platform.isAndroid) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Start automatic uploads on Wi-Fi only'),
                  value: _wifi,
                  onChanged: (value) async {
                    await widget.vaultService.securitySettingsService?.setCondition('wifi', value);
                    _update(() => _wifi = value);
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Start only when charging'),
                  value: _charging,
                  onChanged: (value) async {
                    await widget.vaultService.securitySettingsService?.setCondition('charging', value);
                    _update(() => _charging = value);
                  },
                ),
              ],
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                children: [
                  OutlinedButton.icon(
                    onPressed: _isLoading ? null : _handleSignOut,
                    icon: const Icon(Icons.logout, size: 18, color: Colors.white60),
                    label: const Text('Disconnect Account', style: TextStyle(color: Colors.white60, fontSize: 12)),
                  ),
                  if (_showWipeCloudButton)
                    TextButton.icon(
                      onPressed: _isLoading ? null : _wipeAllCloudDataConfirm,
                      icon: const Icon(Icons.delete_forever, size: 18, color: Colors.redAccent),
                      label: const Text('Wipe Cloud Data', style: TextStyle(color: Colors.redAccent, fontSize: 12)),
                    ),
                ],
              ),
            ],
            if (_indexes.length > 1 && isSignedIn)
              TextButton(onPressed: _isLoading ? null : _manageIndexes, child: const Text('Manage backup history')),
            const Divider(),
            const Text('Portable encrypted backup', style: TextStyle(fontWeight: FontWeight.bold)),
            Wrap(spacing: 12, children: [
              OutlinedButton(onPressed: _isLoading ? null : () => _portable(true), child: const Text('Export .vvpk')),
              OutlinedButton(onPressed: _isLoading ? null : () => _portable(false), child: const Text('Restore archive')),
            ]),
            if (_statusMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.amber.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amber.withOpacity(0.5)),
                ),
                child: Text(
                  _statusMessage!,
                  style: const TextStyle(color: Colors.amber, fontSize: 13),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
            const SizedBox(height: 24),
            if (isSignedIn && _cloudFiles.isNotEmpty)
              Card(
                color: Theme.of(context).colorScheme.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: Colors.white12),
                ),
                child: ExpansionTile(
                  title: Text(
                    'Advanced: Inspect Encrypted Blobs (${_cloudFiles.length})',
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white70),
                  ),
                  subtitle: const Text('Raw hash files stored on Google Drive', style: TextStyle(fontSize: 11, color: Colors.white38)),
                  children: [
                    SizedBox(
                      height: 350,
                      child: ListView.builder(
                        itemCount: _cloudFiles.length,
                      itemBuilder: (context, index) {
                        final file = _cloudFiles[index];
                        final isSelected = _selectedIds.contains(file.id);

                        return ListTile(
                          onLongPress: () => _toggleSelection(file.id),
                          onTap: () {
                            if (_isSelectionMode) {
                              _toggleSelection(file.id);
                            }
                          },
                          leading: const Icon(Icons.lock_clock, color: Color(0xFFFFD700), size: 20),
                          title: Text(file.name ?? 'Encrypted Blob', style: const TextStyle(fontSize: 13)),
                          subtitle: Text(
                            'Size: ${file.size != null ? (int.parse(file.size!) / 1024).toStringAsFixed(1) : 0} KB',
                            style: const TextStyle(fontSize: 11),
                          ),
                          trailing: _isSelectionMode
                              ? Checkbox(
                                  value: isSelected,
                                  activeColor: const Color(0xFFFFD700),
                                  checkColor: Colors.black,
                                  onChanged: (_) => _toggleSelection(file.id),
                                )
                              : IconButton(
                                  icon: const Icon(Icons.delete, color: Colors.redAccent, size: 20),
                                  tooltip: 'Delete Blob',
                                  onPressed: () => _deleteCloudBackup(file.id!),
                                ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TransferActions extends StatefulWidget {
  const _TransferActions(this.controller);
  final BackupController controller;

  @override
  State<_TransferActions> createState() => _TransferActionsState();
}

class _TransferActionsState extends State<_TransferActions> {
  bool stopping = false;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return Wrap(children: [
      TextButton(
        onPressed: stopping ? null : () => setState(controller.togglePause),
        child: Text(controller.paused ? 'Resume' : 'Pause after file'),
      ),
      TextButton(
        onPressed: stopping ? null : () {
          controller.cancel();
          setState(() => stopping = true);
        },
        child: Text(stopping ? 'Stopping…' : 'Cancel'),
      ),
    ]);
  }
}
