import 'package:flutter/material.dart';
import '../../models/vault_file.dart';
import 'vault_service.dart';

class RecycleBinScreen extends StatefulWidget {
  final VaultService vaultService;

  const RecycleBinScreen({
    super.key,
    required this.vaultService,
  });

  @override
  State<RecycleBinScreen> createState() => _RecycleBinScreenState();
}

class _RecycleBinScreenState extends State<RecycleBinScreen> {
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
    final files = await widget.vaultService.getTrashGallery();
    setState(() {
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

  Future<void> _batchRestore() async {
    for (var file in _trashFiles) {
      if (file.id != null && _selectedIds.contains(file.id)) {
        await widget.vaultService.restoreFromTrash(file);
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
        title: const Text('Delete Permanently?'),
        content: Text('Are you sure you want to permanently delete ${_selectedIds.length} file(s)? This action cannot be undone.'),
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
      for (var file in _trashFiles) {
        if (file.id != null && _selectedIds.contains(file.id)) {
          await widget.vaultService.deletePermanently(file);
        }
      }
      await _loadTrash();
    }
  }

  Future<void> _restoreFile(VaultFile file) async {
    await widget.vaultService.restoreFromTrash(file);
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
        title: const Text('Delete Permanently?'),
        content: Text('Are you sure you want to permanently delete "${file.originalName}"? This action cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await widget.vaultService.deletePermanently(file);
      await _loadTrash();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAllSelected = _trashFiles.isNotEmpty && _selectedIds.length == _trashFiles.length;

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
                IconButton(
                  icon: const Icon(Icons.refresh),
                  onPressed: _loadTrash,
                ),
              ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)))
          : _trashFiles.isEmpty
              ? const Center(
                  child: Text(
                    'Recycle Bin is empty.',
                    style: TextStyle(color: Colors.white54),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: _trashFiles.length,
                  itemBuilder: (context, index) {
                    final file = _trashFiles[index];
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
                          file.isVideo ? Icons.videocam : Icons.image,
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
                  },
                ),
    );
  }
}
