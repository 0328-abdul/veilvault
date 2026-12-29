import 'package:flutter/material.dart';
import '../../models/vault_file.dart';
import '../../models/vault_folder.dart';
import '../cloud_sync/drive_service.dart';
import 'vault_service.dart';

class RecycleBinScreen extends StatefulWidget {
  final VaultService vaultService;
  final DriveService? driveService;

  const RecycleBinScreen({
    super.key,
    required this.vaultService,
    this.driveService,
  });

  @override
  State<RecycleBinScreen> createState() => _RecycleBinScreenState();
}

class _RecycleBinScreenState extends State<RecycleBinScreen> {
  List<VaultFolder> _trashFolders = [];
  List<VaultFile> _trashFiles = [];
  final Set<int> _selectedIds = {};
  bool _isLoading = true;
  bool _isSelectionMode = false;

  @override
  void initState() {
    super.initState();
    _loadTrash();
  }

  Future<void> _loadTrash() async {
    setState(() => _isLoading = true);
    final folders = await widget.vaultService.getTrashFolders();
    final files = await widget.vaultService.getTrashGallery();
    setState(() {
      _trashFolders = folders;
      _trashFiles = files;
      _isLoading = false;
      _selectedIds.clear();
      _isSelectionMode = false;
    });
  }

  void _toggleSelection(int? id) {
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
      if (_selectedIds.length == _trashFiles.length) {
        _selectedIds.clear();
        _isSelectionMode = false;
      } else {
        _selectedIds.clear();
        for (var file in _trashFiles) {
          if (file.id != null) _selectedIds.add(file.id!);
        }
        _isSelectionMode = true;
      }
    });
  }

  Future<bool> _perform(Future<void> Function() operation) async {
    try {
      await operation();
      return true;
    } catch (error) {
      if (mounted) {
        await _loadTrash();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Operation incomplete. $error')),
          );
        }
      }
      return false;
    }
  }

  Future<void> _batchRestore() async {
    for (var file in _trashFiles) {
      if (file.id != null && _selectedIds.contains(file.id)) {
        if (!await _perform(() => widget.vaultService.restoreFromTrash(file, driveService: widget.driveService))) return;
      }
    }
    await _loadTrash();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Restored selected files to Vault')),
      );
    }
  }

  Future<void> _batchDeletePermanently() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('Delete Permanently?'),
        content: Text('Are you sure you want to permanently delete ${_selectedIds.length} file(s)? Connected Drive copies will also be deleted.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      for (var file in _trashFiles) {
        if (file.id != null && _selectedIds.contains(file.id)) {
          if (!await _perform(() => widget.vaultService.deletePermanently(file, driveService: widget.driveService))) return;
        }
      }
      await _loadTrash();
    }
  }

  Future<void> _emptyAllTrash() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('Empty Recycle Bin?'),
        content: const Text('Are you sure you want to permanently delete ALL local items in the Recycle Bin? Drive backups are kept. This action cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Empty Recycle Bin'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      if (!mounted) return;

      final progressNotifier = ValueNotifier<Map<String, dynamic>>({
        'processed': 0,
        'total': 1,
      });

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.delete_sweep, color: Colors.redAccent),
              SizedBox(width: 10),
              Expanded(
                child: Text('Emptying Recycle Bin...', overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: ValueListenableBuilder<Map<String, dynamic>>(
              valueListenable: progressNotifier,
              builder: (context, val, child) {
                final processed = val['processed'] as int? ?? 0;
                final total = val['total'] as int? ?? 1;
                final double progress = total > 0 ? (processed / total).clamp(0.0, 1.0) : 0.0;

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
                      'Permanently deleting $processed of $total item(s)...',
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
        await widget.vaultService.emptyAllTrashPermanently(
          onProgress: (processed, total) {
            progressNotifier.value = {
              'processed': processed,
              'total': total,
            };
          },
        );
        await _loadTrash();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Recycle Bin emptied completely.')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Error emptying trash: $e')),
          );
        }
      } finally {
        if (mounted) Navigator.of(context, rootNavigator: true).pop();
      }
    }
  }

  Future<void> _restoreFolder(VaultFolder folder) async {
    await widget.vaultService.restoreFolderFromTrash(folder);
    await _loadTrash();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Restored folder "${folder.name}" & all contents to Vault')),
      );
    }
  }

  Future<void> _deleteFolderPermanently(VaultFolder folder) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: Text('Permanently Delete "${folder.name}"?'),
        content: const Text('This deletes the folder and all nested files, including matching backups on the connected Drive account. Older snapshots may become incomplete.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete Permanently'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      if (!await _perform(() => widget.vaultService.deleteFolderPermanently(folder, driveService: widget.driveService))) return;
      await _loadTrash();
    }
  }

  Future<void> _restoreFile(VaultFile file) async {
    if (!await _perform(() => widget.vaultService.restoreFromTrash(file, driveService: widget.driveService))) return;
    await _loadTrash();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Restored "${file.originalName}" to Vault')),
      );
    }
  }

  Future<void> _deletePermanently(VaultFile file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('Delete Permanently?'),
        content: Text('Are you sure you want to permanently delete "${file.originalName}"? Connected Drive copies will also be deleted.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      if (!await _perform(() => widget.vaultService.deletePermanently(file, driveService: widget.driveService))) return;
      await _loadTrash();
    }
  }

  IconData _getCategoryIcon(VaultFileCategory cat) {
    switch (cat) {
      case VaultFileCategory.image:
        return Icons.image;
      case VaultFileCategory.video:
        return Icons.videocam;
      case VaultFileCategory.document:
        return Icons.description;
      case VaultFileCategory.audio:
        return Icons.audiotrack;
      case VaultFileCategory.other:
        return Icons.insert_drive_file;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAllSelected = _trashFiles.isNotEmpty && _selectedIds.length == _trashFiles.length;
    final hasTrashItems = _trashFolders.isNotEmpty || _trashFiles.isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: _isSelectionMode ? Text('${_selectedIds.length} Selected') : const Text('Recycle Bin'),
        actions: _isSelectionMode
            ? [
                IconButton(
                  icon: Icon(isAllSelected ? Icons.select_all : Icons.deselect),
                  tooltip: isAllSelected ? 'Deselect All' : 'Select All',
                  onPressed: _toggleSelectAll,
                ),
                IconButton(
                  icon: const Icon(Icons.restore, color: Color(0xFFFFD700)),
                  tooltip: 'Restore Selected',
                  onPressed: _batchRestore,
                ),
                IconButton(
                  icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
                  tooltip: 'Delete Selected Permanently',
                  onPressed: _batchDeletePermanently,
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
                if (hasTrashItems)
                  IconButton(
                    icon: const Icon(Icons.delete_sweep, color: Colors.redAccent),
                    tooltip: 'Empty Recycle Bin',
                    onPressed: _emptyAllTrash,
                  ),
                IconButton(
                  icon: const Icon(Icons.refresh),
                  onPressed: _loadTrash,
                ),
              ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)))
          : (_trashFolders.isEmpty && _trashFiles.isEmpty)
              ? const Center(
                  child: Text(
                    'Recycle Bin is empty.',
                    style: TextStyle(color: Colors.white54),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    if (_trashFolders.isNotEmpty) ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8.0),
                        child: Text(
                          'Deleted Folders',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFFFFD700)),
                        ),
                      ),
                      ..._trashFolders.map((folder) {
                        return Card(
                          color: const Color(0xFF2A2A2A),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: const BorderSide(color: Color(0xFFFFD700), width: 1),
                          ),
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: const Icon(Icons.folder, color: Color(0xFFFFD700), size: 36),
                            title: Text(folder.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                            subtitle: const Text('Folder in Recycle Bin', style: TextStyle(fontSize: 12, color: Colors.white54)),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.restore, color: Color(0xFFFFD700)),
                                  tooltip: 'Restore Folder & Contents',
                                  onPressed: () => _restoreFolder(folder),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
                                  tooltip: 'Delete Folder Permanently',
                                  onPressed: () => _deleteFolderPermanently(folder),
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                      const SizedBox(height: 12),
                    ],
                    if (_trashFiles.isNotEmpty) ...[
                      if (_trashFolders.isNotEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8.0),
                          child: Text(
                            'Deleted Files',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white70),
                          ),
                        ),
                      ..._trashFiles.map((file) {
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
                            leading: Icon(
                              _getCategoryIcon(file.category),
                              color: const Color(0xFFFFD700),
                            ),
                            title: Text(file.originalName),
                            subtitle: Text(
                              'Deleted: ${file.deletedAt != null ? file.deletedAt.toString().split('.')[0] : 'Recently'}',
                              style: const TextStyle(fontSize: 12, color: Colors.white54),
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
                                        icon: const Icon(Icons.restore, color: Color(0xFFFFD700)),
                                        tooltip: 'Restore to Vault',
                                        onPressed: () => _restoreFile(file),
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
                                        tooltip: 'Delete Permanently',
                                        onPressed: () => _deletePermanently(file),
                                      ),
                                    ],
                                  ),
                          ),
                        );
                      }),
                    ],
                  ],
                ),
    );
  }
}
