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
  State<CloudSyncScreen> createState() => _CloudSyncScreenState();
}

class _CloudSyncScreenState extends State<CloudSyncScreen> {
  List<drive.File> _cloudFiles = [];
  final Set<String> _selectedIds = {};
  bool _isLoading = false;
  bool _isSelectionMode = false;
  bool _hasDatabaseBackup = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    if (widget.driveService.isSignedIn) {
      _loadCloudBackups();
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
      _statusMessage = 'Signed out';
    });
  }

  Future<void> _loadCloudBackups() async {
    setState(() => _isLoading = true);
    try {
      final files = await widget.driveService.listEncryptedBackups();
      final hasDb = files.any((f) => f.name == 'vault.db');
      final blobsOnly = files.where((f) => f.name != 'vault.db').toList();

      setState(() {
        _hasDatabaseBackup = hasDb;
        _cloudFiles = blobsOnly;
        _selectedIds.clear();
        _isSelectionMode = false;
        _statusMessage = null;
      });
    } catch (e) {
      setState(() => _statusMessage = 'Failed to load backups: $e');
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
        title: const Text('Restore Entire Vault Structure?'),
        content: const Text(
          'This will download the cloud database (Vault Folders & Metadata) and sync all missing encrypted files from Google Drive.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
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
      setState(() => _isLoading = true);
      try {
        await widget.vaultService.restoreFullVaultFromCloud(driveService: widget.driveService);
        await _loadCloudBackups();
        setState(() => _statusMessage = 'Successfully restored full vault structure & missing files from Google Drive!');
      } catch (e) {
        setState(() => _statusMessage = 'Full restore error: $e');
      } finally {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _batchRestoreCloudBackups() async {
    setState(() => _isLoading = true);
    int restoredCount = 0;
    try {
      for (var file in _cloudFiles) {
        if (file.id != null && file.name != null && _selectedIds.contains(file.id)) {
          await widget.vaultService.restoreEncryptedBackup(
            driveFileId: file.id!,
            fileName: file.name!,
            driveService: widget.driveService,
          );
          restoredCount++;
        }
      }
      setState(() => _statusMessage = 'Successfully restored $restoredCount backup(s) to Vault!');
    } catch (e) {
      setState(() => _statusMessage = 'Restore error: $e');
    } finally {
      setState(() {
        _selectedIds.clear();
        _isSelectionMode = false;
        _isLoading = false;
      });
    }
  }

  Future<void> _batchDeleteCloudBackups() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Cloud Backups?'),
        content: Text('Are you sure you want to delete ${_selectedIds.length} cloud backup(s) from Google Drive?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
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
        for (var fileId in _selectedIds) {
          await widget.driveService.deleteBackup(fileId);
        }
        await _loadCloudBackups();
        setState(() => _statusMessage = 'Deleted selected cloud backups.');
      } catch (e) {
        setState(() => _statusMessage = 'Delete error: $e');
      } finally {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _syncLocalVaultToCloud() async {
    final localFiles = await widget.vaultService.getAllActiveFiles();

    if (!mounted) return;

    int uploadedCount = 0;
    int skippedCount = 0;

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
            Text('Syncing to Drive...'),
          ],
        ),
        content: StreamBuilder<double>(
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
                  'Uploading missing files: $uploadedCount of ${localFiles.length}\nSkipped: $skippedCount',
                  style: const TextStyle(color: Colors.white70),
                  textAlign: TextAlign.center,
                ),
              ],
            );
          },
        ),
      ),
    );

    try {
      final cloudFiles = await widget.driveService.listEncryptedBackups();
      final Set<String> cloudFileNames = cloudFiles.map((e) => e.name ?? '').toSet();

      final dbFile = await widget.vaultService.getDatabaseFile();
      if (dbFile != null && await dbFile.exists()) {
        await widget.driveService.uploadDatabaseBackup(dbFile);
      }

      int processed = 0;
      for (VaultFile vaultFile in localFiles) {
        if (!cloudFileNames.contains(vaultFile.encryptedFileName)) {
          final encryptedFile = await widget.vaultService.getEncryptedFile(vaultFile);
          if (encryptedFile != null && await encryptedFile.exists()) {
            await widget.driveService.uploadEncryptedFile(encryptedFile);
            uploadedCount++;
          }
        } else {
          skippedCount++;
        }

        processed++;
        await Future.delayed(const Duration(milliseconds: 10));
        progressStream.add(processed / localFiles.length);
      }

      await _loadCloudBackups();
      setState(() {
        _statusMessage = 'Sync Complete!\nUploaded: $uploadedCount new file(s) & DB\nSkipped: $skippedCount already synced.';
      });
    } catch (e) {
      setState(() => _statusMessage = 'Sync error: $e');
    } finally {
      progressStream.close();
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
  }

  Future<void> _restoreCloudBackup(drive.File file) async {
    if (file.id == null || file.name == null) return;
    setState(() => _isLoading = true);
    try {
      await widget.vaultService.restoreEncryptedBackup(
        driveFileId: file.id!,
        fileName: file.name!,
        driveService: widget.driveService,
      );
      setState(() => _statusMessage = 'Successfully restored "${file.name}" to local Vault!');
    } catch (e) {
      setState(() => _statusMessage = 'Failed to restore: $e');
    } finally {
      setState(() => _isLoading = false);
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
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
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
                  const Icon(Icons.cloud_done, size: 40, color: Color(0xFFFFD700)),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isSignedIn
                              ? 'Connected: ${widget.driveService.currentUser?.email}'
                              : 'Not Connected',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Only encrypted binary blobs are sent to Google Drive appDataFolder. Keys are never uploaded.',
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
                ),
              )
            else
              Column(
                children: [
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
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed: _handleSignOut,
                        icon: const Icon(Icons.logout, color: Colors.redAccent),
                        label: const Text('Disconnect', style: TextStyle(color: Colors.redAccent)),
                      ),
                    ],
                  ),
                  if (_hasDatabaseBackup) ...[
                    const SizedBox(height: 12),
                    Card(
                      color: const Color(0xFF1E2A1E),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: Color(0xFFFFD700), width: 1),
                      ),
                      child: ListTile(
                        leading: const Icon(Icons.folder_special, color: Color(0xFFFFD700)),
                        title: const Text('Cloud Vault Structure Backup Found'),
                        subtitle: const Text('Contains folders hierarchy & metadata index'),
                        trailing: ElevatedButton.icon(
                          onPressed: _isLoading ? null : _restoreFullVaultStructureAndFiles,
                          icon: const Icon(Icons.settings_backup_restore, size: 18),
                          label: const Text('Restore Full Vault'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFFFD700),
                            foregroundColor: Colors.black,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 12),
              Text(_statusMessage!, style: const TextStyle(color: Colors.amber)),
            ],
            const SizedBox(height: 24),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Encrypted File Blobs',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)))
                  : _cloudFiles.isEmpty
                      ? Center(
                          child: Text(
                            isSignedIn
                                ? 'No file blobs found in cloud.'
                                : 'Connect your account to view cloud backups.',
                            style: const TextStyle(color: Colors.white54),
                          ),
                        )
                      : ListView.builder(
                          itemCount: _cloudFiles.length,
                          itemBuilder: (context, index) {
                            final file = _cloudFiles[index];
                            final isSelected = _selectedIds.contains(file.id);

                            return Card(
                              color: isSelected ? const Color(0xFF2A2A2A) : Theme.of(context).colorScheme.surface,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                                side: BorderSide(
                                  color: isSelected ? const Color(0xFFFFD700) : Colors.transparent,
                                  width: 1.5,
                                ),
                              ),
                              margin: const EdgeInsets.only(bottom: 8),
                              child: ListTile(
                                onLongPress: () => _toggleSelection(file.id),
                                onTap: () {
                                  if (_isSelectionMode) {
                                    _toggleSelection(file.id);
                                  }
                                },
                                leading: const Icon(Icons.lock_clock, color: Color(0xFFFFD700)),
                                title: Text(file.name ?? 'Encrypted Blob'),
                                subtitle: Text(
                                  'Size: ${file.size != null ? (int.parse(file.size!) / 1024).toStringAsFixed(1) : 0} KB',
                                ),
                                trailing: _isSelectionMode
                                    ? Checkbox(
                                        value: isSelected,
                                        activeColor: const Color(0xFFFFD700),
                                        checkColor: Colors.black,
                                        onChanged: (_) => _toggleSelection(file.id),
                                      )
                                    : Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          IconButton(
                                            icon: const Icon(Icons.download, color: Color(0xFFFFD700)),
                                            tooltip: 'Download & Restore to Local Vault',
                                            onPressed: () => _restoreCloudBackup(file),
                                          ),
                                          IconButton(
                                            icon: const Icon(Icons.delete, color: Colors.redAccent),
                                            tooltip: 'Delete Cloud Backup',
                                            onPressed: () => _deleteCloudBackup(file.id!),
                                          ),
                                        ],
                                      ),
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
