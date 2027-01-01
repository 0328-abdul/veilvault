import '../../experience.dart';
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
            SnackBar(content: Text(friendly(error))),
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

  String _expiry(DateTime? date) {
    if (date == null) return 'In recycle bin';
    final days = (date.add(const Duration(days: 30)).difference(DateTime.now()).inSeconds / 86400).ceil().clamp(0,30);
    return '$days days until automatic removal';
  }

  Future<bool?> _deleteScope(String name) async {
    final email = widget.driveService?.currentUser?.email;
    final cloud = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      scrollable: true, title: const Text('Delete permanently?'),
      content: Text('$name\n\n${"This cannot be undone."}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        if (email != null) TextButton(onPressed: () => Navigator.pop(ctx,true),
            child: const Text('Device and Drive…')),
        FilledButton(onPressed: () => Navigator.pop(ctx,false),
            child: const Text('This device only')),
      ],
    ));
    if (cloud != true || !mounted) return cloud;
    if (!await ask(context, 'Also delete from Drive?',
        'Removing shared files from $email can break multiple older backups.',
        'Delete both copies')) {
      return null;
    }
    if (widget.driveService?.currentUser?.email != email) return null;
    return true;
  }

  Future<void> _batchDeletePermanently() async {
    final scope = await _deleteScope('${_selectedIds.length} files');
    if (scope != null && mounted) {
      for (final file in _trashFiles) {
        if (_selectedIds.contains(file.id)) {
      if (!await _perform(() => widget.vaultService.deletePermanently(file, driveService: scope ? widget.driveService : null))) return;
        }
      }
      await _loadTrash();
    }
  }

  Future<void> _emptyAllTrash() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        title: const Text('Empty Recycle Bin?'),
        content: const Text('Are you sure you want to permanently delete ALL local items in the Recycle Bin? Drive backups are kept. This action cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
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
          backgroundColor: Theme.of(context).colorScheme.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Icon(Icons.delete_sweep, color: Theme.of(context).colorScheme.error),
              const SizedBox(width: 10),
              const Expanded(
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
                      color: Theme.of(context).colorScheme.error,
                      backgroundColor: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Permanently deleting $processed of $total item(s)...',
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
            SnackBar(content: Text(friendly(e))),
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
    final scope = await _deleteScope('${folder.name} • including all contents');
    if (scope != null && mounted) {

      if (!await _perform(() => widget.vaultService.deleteFolderPermanently(folder, driveService: scope ? widget.driveService : null))) return;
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
    final scope = await _deleteScope(file.originalName);
    if (scope != null && mounted) {

      if (!await _perform(() => widget.vaultService.deletePermanently(file, driveService: scope ? widget.driveService : null))) return;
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
                  icon: Icon(Icons.restore, color: Theme.of(context).colorScheme.primary),
                  tooltip: 'Restore Selected',
                  onPressed: _batchRestore,
                ),
                IconButton(
                  icon: Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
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
                    icon: Icon(Icons.delete_sweep, color: Theme.of(context).colorScheme.error),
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
          ? Center(child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary))
          : (_trashFolders.isEmpty && _trashFiles.isEmpty)
              ? Center(
                  child: Text(
                    'Recycle Bin is empty.',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    if (_trashFolders.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8.0),
                        child: Text(
                          'Deleted Folders',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.primary),
                        ),
                      ),
                      ..._trashFolders.map((folder) {
                        return Card(
                          color: Theme.of(context).colorScheme.surfaceContainerHighest,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: BorderSide(color: Theme.of(context).colorScheme.primary, width: 1),
                          ),
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: Icon(Icons.folder, color: Theme.of(context).colorScheme.primary, size: 36),
                            title: Text(folder.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                            subtitle: Text(_expiry(folder.deletedAt), style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: Icon(Icons.restore, color: Theme.of(context).colorScheme.primary),
                                  tooltip: 'Restore Folder & Contents',
                                  onPressed: () => _restoreFolder(folder),
                                ),
                                IconButton(
                                  icon: Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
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
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8.0),
                          child: Text(
                            'Deleted Files',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ..._trashFiles.map((file) {
                        final isSelected = _selectedIds.contains(file.id);

                        return Card(
                          color: isSelected ? Theme.of(context).colorScheme.surfaceContainerHighest : Theme.of(context).colorScheme.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                            side: BorderSide(
                              color: isSelected ? Theme.of(context).colorScheme.primary : Colors.transparent,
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
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            title: Text(file.originalName),
                            subtitle: Text(
                              _expiry(file.deletedAt),
                              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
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
                                        icon: Icon(Icons.restore, color: Theme.of(context).colorScheme.primary),
                                        tooltip: 'Restore to Vault',
                                        onPressed: () => _restoreFile(file),
                                      ),
                                      IconButton(
                                        icon: Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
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
