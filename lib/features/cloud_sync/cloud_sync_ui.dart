import 'dart:async';
import 'package:flutter/material.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import '../../models/vault_file.dart';
import '../vault/vault_service.dart';
import 'drive_service.dart';

class CloudSyncScreen extends StatefulWidget {
  final DriveService driveService;
  final VaultService vaultService;

  const CloudSyncScreen({
    super.key,
    required this.driveService,
    required this.vaultService,
  });

  @override
  State<CloudSyncScreen> createState() => CloudSyncScreenState();
}

class CloudSyncScreenState extends State<CloudSyncScreen> {
  List<drive.File> _cloudFiles = [];
  final Set<String> _selectedIds = {};
  bool _isLoading = false;
  bool _isSelectionMode = false;
  bool _hasDatabaseBackup = false;
  bool _showWipeCloudButton = true;
  double _totalStorageBytes = 0.0;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    refreshSettings();
    _initDriveSession();
  }

  Future<void> refreshSettings() async {
    final secSettings = widget.vaultService.securitySettingsService;
    if (secSettings != null) {
      final showWipe = await secSettings.isWipeCloudDataVisible();
      if (mounted) {
        setState(() {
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
    setState(() => _isLoading = true);
    try {
      final success = await widget.driveService.signIn();
      if (success) {
        await _loadCloudBackups();
      } else {
        setState(() => _statusMessage = 'Google Sign-In canceled');
      }
    } catch (e) {
      setState(() => _statusMessage = 'Sign in failed: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _handleSignOut() async {
    await widget.driveService.signOut();
    setState(() {
      _cloudFiles = [];
      _selectedIds.clear();
      _isSelectionMode = false;
      _hasDatabaseBackup = false;
      _totalStorageBytes = 0.0;
      _statusMessage = 'Signed out';
    });
  }

  Future<void> _loadCloudBackups() async {
    setState(() => _isLoading = true);
    try {
      final files = await widget.driveService.listEncryptedBackups();
      final hasDb = files.any((f) => (f.name ?? '').trim() == 'vault.db');
      final blobsOnly = files.where((f) => (f.name ?? '').trim() != 'vault.db').toList();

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

      setState(() {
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
        setState(() => _statusMessage = 'Google session expired. Please connect again.');
      } else {
        setState(() => _statusMessage = 'Failed to load backups: $e');
      }
    } finally {
      setState(() => _isLoading = false);
    }
  }

  void _toggleSelection(String? id) {
    if (id == null) return;
    setState(() {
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
    setState(() {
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

  Future<void> _restoreFullVaultStructureAndFiles() async {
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
        content: const SingleChildScrollView(
          child: Text(
            'This will download the cloud database (Vault Folders & Metadata) and sync all missing encrypted files from Google Drive.',
            style: TextStyle(color: Colors.white70),
          ),
        ),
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
        builder: (ctx) => AlertDialog(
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
        ),
      );

      try {
        await widget.vaultService.restoreFullVaultFromCloud(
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
        setState(() => _statusMessage = 'Successfully restored full vault structure & missing files from Google Drive!');
      } catch (e) {
        setState(() => _statusMessage = 'Full restore error: $e');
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
            driveFileId: file.id!,
            fileName: file.name!,
            driveService: widget.driveService,
          );
          restoredCount++;
          await Future.delayed(const Duration(milliseconds: 10));
          progressStream.add((i + 1) / selectedFiles.length);
        }
      }
      setState(() => _statusMessage = 'Successfully restored $restoredCount backup(s) to Vault!');
    } catch (e) {
      setState(() => _statusMessage = 'Restore error: $e');
    } finally {
      progressStream.close();
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
      setState(() {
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
      setState(() => _isLoading = true);
      try {
        await widget.driveService.deleteBackupsInParallel(_selectedIds.toList());
        await _loadCloudBackups();
        setState(() => _statusMessage = 'Deleted selected cloud backups.');
      } catch (e) {
        setState(() => _statusMessage = 'Delete error: $e');
      } finally {
        setState(() => _isLoading = false);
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
        setState(() => _statusMessage = 'No cloud backups found to wipe.');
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
        totalWiped = await widget.driveService.wipeAllAppData(
          onProgress: (deleted, total) {
            progressNotifier.value = {
              'deleted': deleted,
              'total': total,
            };
          },
        );
      } catch (e) {
        setState(() => _statusMessage = 'Wipe error: $e');
      } finally {
        if (mounted) Navigator.of(context, rootNavigator: true).pop();
      }

      await _loadCloudBackups();
      if (mounted) {
        setState(() => _statusMessage = 'Successfully wiped all $totalWiped cloud item(s) from Google Drive.');
      }
    }
  }

  Future<void> _syncLocalVaultToCloud() async {
    final localFiles = await widget.vaultService.getAllActiveFiles();

    if (!mounted) return;
    if (localFiles.isEmpty) {
      setState(() => _statusMessage = 'Vault is empty. No files to sync.');
      return;
    }

    // Overwrite Protection Safeguard:
    // If Cloud contains significantly more files than local vault, warn user before overwriting cloud database!
    if (_hasDatabaseBackup) {
      try {
        final cloudFiles = await widget.driveService.listEncryptedBackups();
        final blobsOnly = cloudFiles.where((f) => (f.name ?? '').trim() != 'vault.db').toList();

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
                'Syncing now will update your cloud database. Do you want to proceed with Sync, or Cancel and Restore first?',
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
      } catch (_) {}
    }

    if (!mounted) return;

    int uploadedCount = 0;
    int skippedCount = 0;
    int failedCount = 0;
    int processedCount = 0;

    final progressStream = StreamController<double>();

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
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
      ),
    );

    try {
      // 1. Fetch Cloud files for normalized Delta Sync comparison
      final cloudFiles = await widget.driveService.listEncryptedBackups();
      final Set<String> cloudFileNames = cloudFiles
          .map((e) => (e.name ?? '').trim().toLowerCase())
          .where((n) => n.isNotEmpty)
          .toSet();

      // 2. Phase 1 DB upload (Initial Metadata Payload)
      final dbFile = await widget.vaultService.getDatabaseFile();
      if (dbFile != null && await dbFile.exists()) {
        await widget.driveService.uploadDatabaseBackup(dbFile);
      }

      // 3. Separate files to upload vs skip with normalized case & space matching
      final List<VaultFile> filesToUpload = [];
      for (var f in localFiles) {
        final localName = f.encryptedFileName.trim().toLowerCase();
        if (cloudFileNames.contains(localName)) {
          skippedCount++;
          processedCount++;
        } else {
          filesToUpload.add(f);
        }
      }

      progressStream.add(processedCount / localFiles.length);

      // 4. Parallel Pool Upload Engine (Batch Size = 4 concurrent workers)
      const int batchSize = 4;
      for (int i = 0; i < filesToUpload.length; i += batchSize) {
        final end = (i + batchSize < filesToUpload.length) ? i + batchSize : filesToUpload.length;
        final batch = filesToUpload.sublist(i, end);

        await Future.wait(batch.map((vaultFile) async {
          try {
            final encryptedFile = await widget.vaultService.getEncryptedFile(vaultFile);
            if (encryptedFile != null && await encryptedFile.exists()) {
              await widget.driveService.uploadEncryptedFile(encryptedFile);
              uploadedCount++;
            } else {
              failedCount++;
            }
          } catch (e) {
            failedCount++;
          } finally {
            processedCount++;
            progressStream.add(processedCount / localFiles.length);
          }
        }));

        await Future.delayed(const Duration(milliseconds: 10));
      }

      // 5. Phase 2 DB upload (Finalize DB sync)
      if (dbFile != null && await dbFile.exists()) {
        await widget.driveService.uploadDatabaseBackup(dbFile);
      }

      await _loadCloudBackups();
      setState(() {
        _statusMessage = 'Sync Complete!\nUploaded: $uploadedCount new file(s)\nSkipped: $skippedCount already synced${failedCount > 0 ? '\nFailed: $failedCount' : ''}';
      });
    } catch (e) {
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('403') || errStr.contains('quotaexceeded') || errStr.contains('quota')) {
        setState(() => _statusMessage = 'Google Drive storage is full (Quota Exceeded). Please free up space in your Google account.');
      } else if (errStr.contains('401') || errStr.contains('unauthorized')) {
        await _handleSignOut();
        setState(() => _statusMessage = 'Google session expired. Please connect again.');
      } else {
        setState(() => _statusMessage = 'Sync error: $e');
      }
    } finally {
      progressStream.close();
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
  }

  Future<void> _deleteCloudBackup(String fileId) async {
    setState(() => _isLoading = true);
    try {
      await widget.driveService.deleteBackup(fileId);
      await _loadCloudBackups();
    } catch (e) {
      setState(() => _statusMessage = 'Failed to delete backup: $e');
    } finally {
      setState(() => _isLoading = false);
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
                  onPressed: () => setState(() {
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
                                ? 'Vault Folder Structure & Metadata Synced (vault.db)'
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
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  OutlinedButton.icon(
                    onPressed: _handleSignOut,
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
