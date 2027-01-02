import '../auth/portable_recovery.dart';
import '../vault/cache_maintenance.dart';
import '../vault/library_summary.dart';
import '../../experience.dart';
import 'dart:convert';
import 'file_digest.dart';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'portable_backup.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'backup_controller.dart';
import 'restore_selection.dart';
import '../vault/vault_service.dart';
import 'drive_service.dart';

class CloudSyncScreen extends StatefulWidget {
  final DriveService driveService;
  final String password;
  final bool localOnly;
  final int restoreIntent;
  final VaultService vaultService;

  const CloudSyncScreen({
    super.key, this.localOnly = false, this.restoreIntent = 0,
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
  int _summaryRevision = 0;
  String? _signInCode;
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
      if (!await settings.conditionsMet() || !mounted) {
        _update(() => _statusMessage = 'Waiting for your Wi-Fi or charging conditions.');
        return;
      }
      final active = await widget.vaultService.activeNames();
      if (!mounted || active.isEmpty) return;
      final health = widget.vaultService.backups.health.value;

      if (!health.checked || !await widget.vaultService.backups.repo.database
          .accountedFor(health.verified.difference(active))) {
        _update(() => _statusMessage = 'Daily backup paused. Check the latest backup and restore missing files or back up manually.');
        return;
      }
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
      _update(() => _statusMessage = friendly(error));
    } finally {
      _update(() => _isLoading = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (!widget.localOnly) {
        await refreshSettings();
        if (!mounted) return;
        try { await _initDriveSession(); } catch (e) { _update(() => _statusMessage = friendly(e)); }
      }
      if (!mounted) return;
      if (widget.restoreIntent == 2) {
        await _portable(false);
      } else if (widget.restoreIntent == 1 && !widget.localOnly) {
        if (!widget.driveService.isSignedIn) await _handleSignIn();
        if (mounted && _indexes.isNotEmpty) await _restoreFullVaultStructureAndFiles();
      } else if (!widget.localOnly) {
        await _runScheduledBackup();
      }
    });
    if (!widget.localOnly) _schedule = Timer.periodic(const Duration(minutes: 15), (_) => _runScheduledBackup());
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
      final digests = <String, String>{};
      await service.backups.prepareSnapshot(widget.password, () => !mounted, (files) async {
        final index = files[DriveService.indexName]!;
        final descriptor = File('${index.parent.path}/queue.jsonl');
        final writer = descriptor.openWrite();
        int count = 0;
        try {
          for (final entry in files.entries) {
            if (!mounted || driveService.currentUser?.id != account || service.backups.stopped) {
              throw StateError('Backup cancelled');
            }
            final digest = digests[entry.key] ?? await fileDigest(entry.value);
            final skip = entry.key != DriveService.indexName && present[entry.key] == digest;
            writer.writeln(jsonEncode({'name': entry.key, 'skip': skip, 'hash': digest, 'size': await entry.value.length()}));
            if (++count % 200 == 0) await writer.flush();
          }
        } finally { await writer.close(); }
        if (!mounted || driveService.currentUser?.id != account || service.backups.stopped) {
          throw StateError('Backup cancelled');
        }
        await _channel.invokeMethod<void>('queueBackup', {
          'account': account, 'count': count, 'path': index.path,
          'wifi': _wifi, 'charging': _charging,
        });
      }, digests: digests);
      _update(() => _statusMessage = null);
      await _checkQueue();
    } catch (e) {
      _update(() => _statusMessage = friendly(e));
    } finally {
      _update(() => _isLoading = false);
    }
  }

  Future<void> refreshSettings() async {
    _update(() => _summaryRevision++);
    if (widget.localOnly) return;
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
    _signInCode = null;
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
        _update(() => _statusMessage = 'Google sign-in cancelled.');
      }
    } catch (e) {
      _update(() {
        _statusMessage = friendly(e);
        _signInCode = e is PlatformException && e.message?.contains('10:') == true
          ? 'Google Sign-In • DEVELOPER_ERROR (10)' : 'Google Sign-In • ${e.runtimeType}';
      });
    } finally {
      _update(() => _isLoading = false);
    }
  }

  Future<void> _handleSignOut() async {
    if (Platform.isAndroid) await _channel.invokeMethod<void>('cancelQueue');
    await widget.driveService.signOut();
    widget.vaultService.backups.clearHealth();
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
      final owner = widget.driveService.currentUser?.id;
      if (!mounted || owner == null) return;
      await widget.vaultService.backups.refreshHealth(files, owner, widget.password, widget.driveService);
      if (!mounted || widget.driveService.currentUser?.id != owner) return;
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
      widget.vaultService.backups.clearHealth();
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('401') || errStr.contains('unauthorized')) {
        await _handleSignOut();
        _update(() => _statusMessage = 'Google session expired. Please connect again.');
      } else {
        _update(() => _statusMessage = friendly(e));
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

  Future<void> _checkIntegrity() async {
    final service = widget.vaultService;
    if (_isLoading || service.rotation.busy || service.backups.busy) return;
    if (!await ask(context, 'Check vault files?',
        'VeilVault will read and authenticate every active file locally. Large libraries can take several minutes. No files will be changed.',
        'Start check') || !mounted) {
      return;
    }
    _update(() => _isLoading = true);
    final progress = ValueNotifier<(int, int)>((0, 0));
    final dialog = showDialog<void>(context: context, barrierDismissible: false,
      builder: (ctx) => PopScope(canPop: false, child: AlertDialog(
        title: const Text('Checking vault'),
        scrollable: true,
        content: ValueListenableBuilder<(int, int)>(valueListenable: progress,
          builder: (_, value, _) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: value.$2 == 0 ? null : value.$1 / value.$2),
            Text('${value.$1} of ${value.$2} files checked'),
            _TransferActions(service.backups),
          ])),
      )));
    var checked = 0;
    Map<String, String>? damaged;
    try {
      damaged = await service.backups.checkIntegrity(widget.password,
          (done, total) { checked = done; progress.value = (done, total); });
    } catch (error) {
      _update(() => _statusMessage = friendly(error));
    } finally {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
      await dialog;
      progress.dispose();
      _update(() => _isLoading = false);
    }
    if (!mounted || damaged == null) return;
    final report = damaged;
    if (report.isEmpty) {
      _update(() => _statusMessage = checked == 0 ? 'No active files to check.' : 'All $checked active files passed verification.');
      return;
    }
    final action = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: Text('${report.length} files need attention'),
      scrollable: true,
      content: Text(['Missing or unreadable files can be repaired from a healthy backup.',
          ...report.values.take(15), if (report.length > 15) 'And ${report.length - 15} more'].join('\n')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        TextButton(onPressed: () => Navigator.pop(ctx, 'file'), child: const Text('Use backup file')),
        if (_indexes.isNotEmpty) FilledButton(onPressed: () => Navigator.pop(ctx, 'drive'),
            child: const Text('Use Drive')),
      ],
    ));
    if (!mounted) return;
    if (action == 'file') await _portable(false, initial: report.keys.toSet());
    if (action == 'drive') await _restoreFullVaultStructureAndFiles(initial: report.keys.toSet());
  }

  Future<void> _portable(bool exporting, {Set<String>? initial}) async {
    final service = widget.vaultService;
    final settings = service.securitySettingsService;
    if (_isLoading || service.backups.busy || service.rotation.busy) return;
    final password = widget.password;
    String? pickerCopy;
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
        _update(() => _statusMessage = 'Encrypted backup saved. Keep this password for recovery.');
      } else {
        if (settings != null) settings.isIntentionalBackground = true;
        final result = await FilePicker.platform.pickFiles(type: FileType.any);
        pickerCopy = result?.files.single.path;
        if (settings != null) settings.isIntentionalBackground = false;
        if (result == null || !mounted) {
          _update(() => _statusMessage = null);
          return;
        }
        final backup = PortableBackup(File(result.files.single.path!));
        String oldPassword = '';
        var useKey = false;
        final accepted = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('Merge backup or encrypted share?'),
          content: TextField(obscureText: true, autocorrect: false, enableSuggestions: false,
              onChanged: (value) => oldPassword = value,
              decoration: const InputDecoration(labelText: 'Share or previous backup password')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(onPressed: () {
              useKey = true;
              Navigator.pop(ctx, true);
            }, child: const Text('Use recovery file')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Review')),
          ],
        ));
        if (accepted == true && useKey && mounted) {
          final recovered = await PortableRecovery.pick(context, settings, service.backups.cipher.sodium);
          if (recovered == null || !mounted) {
            _update(() => _statusMessage = null);
            return;
          }
          oldPassword = recovered;
        }
        if (accepted != true || !mounted) {
          _update(() => _statusMessage = null);
          return;
        }
        await service.backups.restore(selectFiles: (index) => _chooseFiles(index, initial: initial), preview: (index, bytes, _) async => _preview(index, bytes, await backup.archive.lastModified()), driveService: backup, password: password,
            backupPassword: oldPassword.isEmpty ? null : oldPassword,
            onProgress: (_, __, message) => _update(() => _statusMessage = message));
        _update(() => _statusMessage = 'Archive verified and merged.');
      }
    } catch (error) {
      _update(() => _statusMessage = friendly(error));
    } finally {
      if (settings != null) settings.isIntentionalBackground = false;
      await CacheMaintenance.releasePickerCopy(pickerCopy);
      _update(() { _summaryRevision++; _isLoading = false; });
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
      _update(() => _statusMessage = friendly(error));
    } finally {
      _update(() => _isLoading = false);
    }
  }

  Future<Set<String>?> _chooseFiles(BackupIndex index, {Set<String>? initial}) async {
    if (!mounted) return null;
    if (initial != null && initial.isNotEmpty) {
      final available = index.files.map((f) => f.encryptedFileName).toSet();
      if (!available.containsAll(initial)) {
        final missing = initial.difference(available).length;
        if (!await ask(context, 'Different snapshot',
            '$missing requested files are absent from this backup. Choose another snapshot or review the available files.',
            'Review available files') || !mounted) {
          return null;
        }
      }
    }
    return showDialog<Set<String>>(context: context, barrierDismissible: false,
        builder: (_) => RestoreSelection(index, initial: initial));
  }

  Future<bool> _preview(BackupIndex index, int space, DateTime? date) async {
    if (!mounted) return false;
    final files = index.files;
    return ask(context, 'Review restore',
      [if (date != null) date.toLocal().toString().split('.').first,
        '${files.length} files • ${index.folders.length} folders',
        'Backup data: ${storageSize(files.fold<int>(0,(n,f) => n + f.size))}',
        'Estimated free space needed: ${storageSize(space)}',
        ...files.take(5).map((f) => f.originalName),
        if (files.length > 5) '+ ${files.length-5}',
        'Verified files are kept. Damaged files can be repaired from this backup.',
      ].join('\n'), 'Restore and merge');
  }

  Future<void> _restoreFullVaultStructureAndFiles({Set<String>? initial}) async {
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
    var useKey = false;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.settings_backup_restore, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Open backup?',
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
            child: Text('Cancel', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
            TextButton(onPressed: () {
              useKey = true;
              Navigator.pop(ctx, true);
            }, child: const Text('Use recovery file')),
            ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFFD700), foregroundColor: Colors.black),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Review backup'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      if (!mounted) return;
      if (useKey) {
        final service = widget.vaultService;
        historicalPassword = await PortableRecovery.pick(context,
            service.securitySettingsService, service.backups.cipher.sodium);
        if (historicalPassword == null || !mounted) return;
      }

      final progressNotifier = ValueNotifier<Map<String, dynamic>>({
        'processed': 0,
        'total': 1,
        'statusText': 'Downloading vault database metadata...',
      });

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PopScope(canPop: false, child: AlertDialog(
          backgroundColor: Theme.of(context).colorScheme.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Icon(Icons.settings_backup_restore, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Restoring files',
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
                      color: Theme.of(context).colorScheme.primary,
                      backgroundColor: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    const SizedBox(height: 16),
                    _TransferActions(widget.vaultService.backups),
                    Text(
                      statusText,
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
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
          indexId: selected.id, preview: _preview,
          selectFiles: (index) => _chooseFiles(index, initial: initial),
          backupPassword: historicalPassword,
          password: widget.password,
          driveService: widget.driveService,
          onProgress: (processed, total, statusText) {
            if (!mounted) return;
            progressNotifier.value = {
              'processed': processed,
              'total': total,
              'statusText': statusText,
            };
          },
        );
        if (!mounted) return;
        await _loadCloudBackups();
        _update(() => _statusMessage = 'Backup verified and merged. Existing local entries were kept.');
      } catch (e) {
        _update(() => _statusMessage = friendly(e));
      } finally {
        if (mounted) Navigator.of(context, rootNavigator: true).pop();
      }
    }
  }

  Future<void> _batchRestoreCloudBackups() async {
    final names = <String>{
      for (final f in _cloudFiles)
        if (f.name != null && _selectedIds.contains(f.id)) f.name!,
    };
    if (names.isEmpty) return;
    if (_indexes.isEmpty) {
      if (!await ask(context, 'Recover without an index?',
          'Original names and folders are unavailable. Use the current password and recover these items as encrypted object names?',
          'Recover files') || !mounted) {
        return;
      }
      _update(() => _isLoading = true);
      try {
        final service = widget.vaultService;
        final password = widget.password;
        final drive = widget.driveService;
        final files = _cloudFiles.where((f) => f.name != null && _selectedIds.contains(f.id)).toList();
        var count = 0;
        await service.backups.recoverDriveFiles(files, (file) async {
          await service.restoreEncryptedBackup(password: password,
              driveFileId: file.id!, fileName: file.name!, driveService: drive);
          count++;
          _update(() => _statusMessage = 'Recovered $count of ${files.length} files');
        });
      } catch (error) {
        _update(() => _statusMessage = friendly(error));
      } finally {
        _update(() { _isLoading = false; _selectedIds.clear(); _isSelectionMode = false; });
      }
      return;
    }
    await _restoreFullVaultStructureAndFiles(initial: names);
  }

  Future<void> _batchDeleteCloudBackups() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Delete Cloud Backups?'),
        content: Text('Delete ${_selectedIds.length} files from Drive? This may break several backups permanently.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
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
        _update(() => _statusMessage = friendly(e));
      } finally {
        _update(() => _isLoading = false);
      }
    }
  }

  Future<void> _wipeAllCloudDataConfirm() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Wipe All Cloud Backups?',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Text(
            'This will permanently delete all encrypted files and the vault database backup from your Google Drive appDataFolder.',
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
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
          backgroundColor: Theme.of(context).colorScheme.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
              const SizedBox(width: 10),
              const Expanded(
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
                      color: Theme.of(context).colorScheme.error,
                      backgroundColor: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Deleted $deleted of $total cloud item(s)...',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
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
        _update(() => _statusMessage = friendly(e));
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
    final localCount = await widget.vaultService.activeCount();

    if (!mounted) return;
    if (localCount == 0) {
      _update(() => _statusMessage = 'Vault is empty. No files to sync.');
      return;
    }

    // Overwrite Protection Safeguard:
    // If Cloud contains significantly more files than local vault, warn user before overwriting cloud database!
    if (_hasDatabaseBackup) {
      try {
        final cloudFiles = await widget.driveService.listEncryptedBackups();
        final blobsOnly = cloudFiles.where((f) => !DriveService.isIndex(f.name)).toList();

        if (blobsOnly.length > localCount) {
          if (!mounted) return;
          final confirmOverwrite = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: Theme.of(context).colorScheme.surface,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text('Cloud Backup Detected!'),
                  ),
                ],
              ),
              content: Text(
                'Google Drive already contains ${blobsOnly.length} file backups, but your current local vault only has $localCount item(s).\n\n'
                'Sync will create a new snapshot of local items. Older indexes remain available. Restore first to include missing files.',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text('Cancel & Restore First', style: TextStyle(color: Theme.of(context).colorScheme.primary)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Proceed Sync'),
                ),
              ],
            ),
          );

          if (confirmOverwrite != true) return;
        }
      } catch (e) {
        if (mounted) _update(() => _statusMessage = friendly(e));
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
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.cloud_upload, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            const Expanded(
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
                ValueListenableBuilder<String>(valueListenable: widget.vaultService.backups.activity,
                    builder: (_, message, child) => Text(message, maxLines: 2, overflow: TextOverflow.ellipsis)),
                LinearProgressIndicator(
                    value: progress,
                    color: Theme.of(context).colorScheme.primary,
                    backgroundColor: Theme.of(context).colorScheme.outlineVariant,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Uploaded: $uploadedCount | Skipped: $skippedCount\nProgress: $processedCount of $localCount file(s)',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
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
        _update(() => _statusMessage = friendly(e));
      }
    } finally {
      progressStream.close();
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
  }

  Future<void> _deleteCloudBackup(String fileId) async {
    if (_isLoading || !await ask(context, 'Delete from Drive?',
        'This cannot be undone. Multiple backups can become impossible to restore.',
        'Delete permanently') || !mounted) {
      return;
    }
    _update(() => _isLoading = true);
    try {
      await widget.driveService.deleteBackup(fileId);
      await _loadCloudBackups();
    } catch (e) {
      _update(() => _statusMessage = friendly(e));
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
    final isSignedIn = !widget.localOnly && widget.driveService.isSignedIn;
    final isAllSelected = _cloudFiles.isNotEmpty && _selectedIds.length == _cloudFiles.length;

    return Scaffold(
      appBar: AppBar(
        title: _isSelectionMode ? Text('${_selectedIds.length} Selected') : const Text('Backups'),
        actions: _isSelectionMode
            ? [
                IconButton(
                  icon: Icon(isAllSelected ? Icons.select_all : Icons.deselect),
                  tooltip: isAllSelected ? 'Deselect All' : 'Select All',
                  onPressed: _toggleSelectAll,
                ),
                IconButton(
                  icon: Icon(Icons.download, color: Theme.of(context).colorScheme.primary),
                  tooltip: 'Restore Selected Backups',
                  onPressed: _batchRestoreCloudBackups,
                ),
                IconButton(
                  icon: Icon(Icons.delete, color: Theme.of(context).colorScheme.error),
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
                    onPressed: _isLoading ? null : _loadCloudBackups,
                  ),
              ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (isSignedIn) LibrarySummary(service: widget.vaultService, expanded: true,
              revision: (_summaryRevision, _indexes.firstOrNull?.id), retry: _isLoading ? null : _syncLocalVaultToCloud),
            ValueListenableBuilder<String>(valueListenable: widget.vaultService.backups.activity,
                builder: (_, message, child) => message.isEmpty ? const SizedBox.shrink() : Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(children: [const LinearProgressIndicator(), Text(message),
                    if (_isLoading) _TransferActions(widget.vaultService.backups)]))),
            if (_statusMessage != null) Card(child: Padding(padding: const EdgeInsets.all(12), child: Text(_statusMessage!))),
            if (_signInCode != null && !isSignedIn)
              ExpansionTile(title: const Text('Technical details'), children: [Text(_signInCode!)]),
            if (widget.localOnly) const Padding(padding: EdgeInsets.only(bottom: 16), child: Text(
              'This vault uses local backups. Keep a copy off your phone and remember the password used at export.')),
            if (!widget.localOnly) ...[
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
              ),
              child: Row(
                children: [
                  Icon(
                    isSignedIn ? Icons.cloud_done : Icons.cloud_off,
                    size: 40,
                    color: isSignedIn ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.onSurfaceVariant,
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
                        Text(
                          'Files are encrypted before they are sent to Drive.',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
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
                  color: Theme.of(context).colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Theme.of(context).colorScheme.primary.withOpacity(0.6), width: 1.5),
                ),
                child: Column(
                  children: [
                    Wrap(spacing: 12, runSpacing: 10,
                      alignment: WrapAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Cloud Storage Used',
                              style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _formatSize(_totalStorageBytes),
                              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.primary),
                            ),
                          ],
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              'Stored files',
                              style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${_cloudFiles.length} files',
                              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.onSurface),
                            ),
                          ],
                        ),
                      ],
                    ),
                    Divider(height: 32, color: Theme.of(context).colorScheme.outlineVariant),
                    Row(
                      children: [
                        Icon(
                          _hasDatabaseBackup ? Icons.check_circle : Icons.warning_amber_rounded,
                          color: _hasDatabaseBackup ? Theme.of(context).colorScheme.tertiary : Theme.of(context).colorScheme.primary,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _hasDatabaseBackup
                                ? '${_indexes.length} backups • ${_indexes.first.modifiedTime?.toLocal().toString().split('.').first ?? 'Unknown date'}'
                                : 'Folder Structure Backup Missing (Sync to upload)',
                            style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
                LayoutBuilder(builder: (context, constraints) {
                  final buttons = <Widget>[
                    ElevatedButton.icon(
                      onPressed: _isLoading ? null : _syncLocalVaultToCloud,
                      icon: const Icon(Icons.cloud_upload),
                      label: const Text('Back up now'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFFD700),
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),

                    ElevatedButton.icon(
                      onPressed: _isLoading || !_hasDatabaseBackup ? null : _restoreFullVaultStructureAndFiles,
                      icon: const Icon(Icons.settings_backup_restore),
                      label: const Text('Restore files'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
                        foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),

                  ];
                  if (constraints.maxWidth < 360 || MediaQuery.textScalerOf(context).scale(16) > 20) {
                    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      buttons.first, const SizedBox(height: 12), buttons.last,
                    ]);
                  }
                  return Row(children: [
                    Expanded(child: buttons.first), const SizedBox(width: 12), Expanded(child: buttons.last),
                  ]);
                }),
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
                  TextButton(onPressed: _isLoading ? null : _queueUpload, child: const Text('Back up in background')),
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
                    icon: Icon(Icons.logout, size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    label: Text('Disconnect Account', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12)),
                  ),
                  if (_showWipeCloudButton)
                    TextButton.icon(
                      onPressed: _isLoading ? null : _wipeAllCloudDataConfirm,
                      icon: Icon(Icons.delete_forever, size: 18, color: Theme.of(context).colorScheme.error),
                      label: Text('Delete all cloud backups', style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12)),
                    ),
                ],
              ),
            ],
            if (_indexes.length > 1 && isSignedIn)
              TextButton(onPressed: _isLoading ? null : _manageIndexes, child: const Text('Manage backup history')),
            const Divider(),
            ],
            const Text('Portable encrypted backup', style: TextStyle(fontWeight: FontWeight.bold)),
            Wrap(spacing: 12, children: [
              OutlinedButton(onPressed: _isLoading ? null : () => _portable(true), child: const Text('Save encrypted backup')),
              OutlinedButton.icon(onPressed: _isLoading ? null : _checkIntegrity,
                icon: const Icon(Icons.health_and_safety_outlined), label: const Text('Check vault integrity')),
              OutlinedButton(onPressed: _isLoading ? null : () => _portable(false), child: const Text('Restore from file')),
            ]),

            const SizedBox(height: 24),
            if (isSignedIn && _cloudFiles.isNotEmpty)
              Card(
                color: Theme.of(context).colorScheme.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
                ),
                child: ExpansionTile(
                  title: Text(
                    'Advanced: Encrypted files (${_cloudFiles.length})',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                  subtitle: Text('Deleting shared files can break older backups', style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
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
                          leading: Icon(Icons.lock_clock, color: Theme.of(context).colorScheme.primary, size: 20),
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
                                  icon: Icon(Icons.delete, color: Theme.of(context).colorScheme.error, size: 20),
                                  tooltip: 'Delete from Drive',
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

class _TransferActions extends StatelessWidget {
  const _TransferActions(this.controller);
  final BackupController controller;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: controller.controls,
    builder: (_, _, _) => Wrap(children: [
      TextButton(
        onPressed: controller.stopped ? null : controller.togglePause,
        child: Text(controller.paused ? 'Resume' : 'Pause after file'),
      ),
      TextButton(
        onPressed: controller.stopped ? null : controller.cancel,
        child: Text(controller.stopped ? 'Stopping…' : 'Cancel'),
      ),
    ]),
  );
}
