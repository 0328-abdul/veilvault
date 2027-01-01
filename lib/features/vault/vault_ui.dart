import 'dart:typed_data';
import 'document_reader.dart';
import 'import_checkpoint.dart';
import 'encrypted_share.dart';
import 'library_summary.dart';
import 'library_tools.dart';
import '../../experience.dart';
import 'package:flutter/material.dart';

import 'import_dialog.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:video_player/video_player.dart';
import 'dart:io';

import '../../models/vault_file.dart';
import '../../models/vault_folder.dart';
import '../cloud_sync/drive_service.dart';
import 'recycle_bin_ui.dart';
import 'vault_service.dart';

enum VaultMediaTypeFilter { all, photos, videos, documents, audio }

class VaultGalleryScreen extends StatefulWidget {
  final VoidCallback onLock;
  final VaultService vaultService;
  final String masterPassword;
  final List<SharedMediaFile>? pendingSharedMedia;
  final VoidCallback? onClearSharedMedia;
  final DriveService? driveService;

  const VaultGalleryScreen({
    super.key,
    required this.onLock,
    required this.vaultService,
    required this.masterPassword,
    this.pendingSharedMedia,
    this.onClearSharedMedia,
    this.driveService,
  });

  @override
  State<VaultGalleryScreen> createState() => VaultGalleryScreenState();
}

class VaultGalleryScreenState extends State<VaultGalleryScreen> {
  String _sort = 'Recent';
  bool _compact = false;
  List<VaultFolder> _folders = [];
  Map<int, int> _folderStyles = {};
  final List<int> _recentIds = [];
  List<VaultFile> _files = [];
  bool _favorites = false;
  bool _list = false;
  bool _duplicates = false;
  static const _limit = 60;
  int _request = 0;
  bool _more = false;
  final List<VaultFolder> _folderBreadcrumbs = [];
  final Set<int> _selectedIds = {};
  bool _isLoading = true;
  String _searchQuery = '';
  VaultMediaTypeFilter _mediaFilter = VaultMediaTypeFilter.all;
  bool _isSearching = false;
  bool _isSelectionMode = false;



  VaultFolder? get _currentFolder => _folderBreadcrumbs.isNotEmpty ? _folderBreadcrumbs.last : null;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
    _initSharingIntent();
    _refreshPending(afterUnlock: true);
  }

  void _initSharingIntent() {
    if (widget.pendingSharedMedia != null && widget.pendingSharedMedia!.isNotEmpty) {
      final shared = List<SharedMediaFile>.from(widget.pendingSharedMedia!);

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.onClearSharedMedia?.call();
        _handleSharedMedia(shared);
      });
    }

  }

  @override
  void didUpdateWidget(VaultGalleryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pendingSharedMedia != oldWidget.pendingSharedMedia) _initSharingIntent();
  }

  Future<void> _handleSharedMedia(List<SharedMediaFile> mediaFiles) async {
    if (!mounted) return;
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text('Copy ${mediaFiles.length} shared item(s)?'),
      content: const Text('Shared originals will remain in their source app.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Copy to vault')),
      ],
    ));
    if (!mounted || confirmed != true) return;
    await showDialog<void>(context: context, barrierDismissible: false,
      builder: (_) => TransferDialog(service: widget.vaultService, password: widget.masterPassword,
          shared: mediaFiles.map((item) => item.path).toList(), parentId: _currentFolder?.id));
    await loadFiles();
  }


  Future<void> _loadPreferences() async {
    final gallery = widget.vaultService.gallery;
    final mode = await gallery.preference('mode', 'grid');
    final sort = await gallery.preference('sort', 'Recent');
    if (!mounted) return;
    _list = mode == 'list';
    _compact = mode == 'compact';
    _sort = sort;
    await loadFiles();
  }

  int _revision = 0;
  int? _sortFolder;
  String _sortKey(int? id) => id == null ? 'sort' : 'sort_$id';

  bool get _global => _favorites || (_isSearching && _searchQuery.isNotEmpty);

  Future<List<VaultFile>> _page(VaultFile? after, int limit) =>
      widget.vaultService.gallery.page(
        folder: _currentFolder?.id, global: _global,
        favorites: _favorites, query: _searchQuery, sort: _sort,
        after: after, limit: limit,
        category: switch (_mediaFilter) {
          VaultMediaTypeFilter.photos => VaultFileCategory.image,
          VaultMediaTypeFilter.videos => VaultFileCategory.video,
          VaultMediaTypeFilter.documents => VaultFileCategory.document,
          VaultMediaTypeFilter.audio => VaultFileCategory.audio,
          _ => null,
        },
      );

  String? _listingError;

  Future<void> loadFiles({bool more = false}) async {
    if (!mounted || (more && (_isLoading || !_more))) return;
    final request = ++_request;
    bool current() => mounted && request == _request;
    final gallery = widget.vaultService.gallery;
    final id = _currentFolder?.id;
    final showFolders = !_global && !_duplicates;
    if (!more && showFolders && id == null) _revision++;
    setState(() {
      if (!more) _isLoading = true;
      _listingError = null;
    });

    var folders = more ? _folders : <VaultFolder>[];
    var styles = more ? _folderStyles : <int, int>{};
    String? problem;
    if (!more && showFolders) {
      try {
        folders = await widget.vaultService.getFolders(parentId: id);
      } catch (_) {
        problem = 'Could not load folders.';
      }
      if (!current()) return;
      if (folders.isNotEmpty) {
        // A missing appearance preference must never hide a folder.
        try {
          styles = await gallery.folderStyles(id);
        } catch (_) {
          styles = <int, int>{};
        }
        if (!current()) return;
      }
    }

    if (!more && id != _sortFolder) {
      final order = await gallery.preference(_sortKey(id), 'Recent')
          .catchError((Object _) => 'Recent');
      if (!current()) return;
      _sort = order;
      _sortFolder = id;
    }
    var files = <VaultFile>[];
    try {
      files = _duplicates
          ? await gallery.duplicates(widget.masterPassword, () => !current())
          : await _page(more ? _files.lastOrNull : null, _limit + 1);
    } catch (_) {
      problem = problem == null ? 'Could not load files.' : 'Could not load this folder.';
    }
    if (!current()) return;
    setState(() {
      _folders = folders;
      _folderStyles = styles;
      _more = !_duplicates && files.length > _limit;
      _files = [if (more) ..._files, ...(_more ? files.take(_limit) : files)];
      _listingError = problem;
      _isLoading = false;
      if (!more) {
        _selectedIds.clear();
        _isSelectionMode = false;
      }
    });
  }

  Future<void> _details(VaultFile file) async {
    final gallery = widget.vaultService.gallery;
    final history = await gallery.history(file);
    final tags = await gallery.preference('tags_${file.id}', '');
    if (!mounted) return;
    await showModalBottomSheet<void>(context: context, showDragHandle: true,
      builder: (ctx) => SafeArea(child: ListView(shrinkWrap: true, children: [
        ListTile(title: Text(file.originalName), subtitle: Text(
          '${file.category.name} • ${file.size} encrypted bytes\nImported ${file.createdAt.toLocal()}')),
        ListTile(leading: const Icon(Icons.label_outline), title: const Text('File tags'),
          subtitle: Text(tags.isEmpty ? 'Add tags' : tags),
          onTap: () async {
            Navigator.pop(ctx);
            final updated = await editFileTags(context, tags);
            if (!mounted || updated == null) return;
            await gallery.save('tags_${file.id}', updated);
            if (_isSearching && mounted) await loadFiles();
          }),
        ListTile(leading: Icon(file.favorite ? Icons.star : Icons.star_border),
          title: Text(file.favorite ? 'Remove from favorites' : 'Add to favorites'),
          onTap: () async {
            await gallery.favorite(file);
            if (ctx.mounted) Navigator.pop(ctx);
            await loadFiles();
          }),
        const Divider(),
        const ListTile(title: Text('Backup activity')),
        if (history.isEmpty) const ListTile(title: Text('No activity recorded')),
        for (final line in history) ListTile(title: Text(line)),
      ])));
  }

  void _navigateToFolder(VaultFolder folder) {
    setState(() {
      _folderBreadcrumbs.add(folder);
      _selectedIds.clear();
      _isSelectionMode = false;
    });
    loadFiles();
  }

  void _navigateUp() {
    if (_folderBreadcrumbs.isNotEmpty) {
      setState(() {
        _folderBreadcrumbs.removeLast();
        _selectedIds.clear();
        _isSelectionMode = false;
      });
      loadFiles();
    }
  }

  Future<void> _createNewFolderDialog() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.create_new_folder_outlined, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            const Text('Create New Folder'),
          ],
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
          decoration: InputDecoration(
            hintText: 'Folder Name (e.g. Documents)',
            hintStyle: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: Theme.of(context).colorScheme.primary)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFFD700), foregroundColor: Colors.black),
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Create'),
          ),
        ],
      ),
    );

    if (name != null && name.isNotEmpty) {
      final isDuplicate = _folders.any((f) => f.name.toLowerCase() == name.toLowerCase());
      if (isDuplicate) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('A folder named "$name" already exists in this directory.')),
          );
        }
        return;
      }
      await widget.vaultService.createFolder(name, parentId: _currentFolder?.id);
      await loadFiles();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Created folder "$name"')),
        );
      }
    }
  }

  Future<void> _renameFolderDialog(VaultFolder folder) async {
    final controller = TextEditingController(text: folder.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Rename Folder'),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
          decoration: InputDecoration(
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: Theme.of(context).colorScheme.primary)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFFD700), foregroundColor: Colors.black),
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Rename'),
          ),
        ],
      ),
    );

    if (name != null && name.isNotEmpty && folder.id != null) {
      final isDuplicate = _folders.any((f) => f.id != folder.id && f.name.toLowerCase() == name.toLowerCase());
      if (isDuplicate) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('A folder named "$name" already exists in this directory.')),
          );
        }
        return;
      }
      await widget.vaultService.renameFolder(folder.id!, name);
      await loadFiles();
    }
  }

  Future<void> _deleteFolderConfirm(VaultFolder folder) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Delete "${folder.name}"?'),
        content: Text(
          'This folder and all encrypted files inside it will be moved to Recycle Bin.',
          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, foregroundColor: Theme.of(context).colorScheme.onError),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirm == true && folder.id != null) {
      await widget.vaultService.deleteFolder(folder.id!);
      await loadFiles();
      if (mounted) _undo(() => widget.vaultService.restoreFolderFromTrash(folder));
    }
  }

  Future<(String, bool, bool)?> _showImportModeDialog(String title, bool folder) {
    var includeHidden = false;
    var autoResume = false;
    return showDialog<(String, bool, bool)>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.drive_file_move_outlined, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Copy keeps originals. Move requests deletion after verification. If deletion is unavailable or cancelled, originals remain.',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              if (folder) StatefulBuilder(builder: (_, refresh) => CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: includeHidden,
                onChanged: (value) => refresh(() => includeHidden = value ?? false),
                title: const Text('Include hidden files and folders'),
                subtitle: const Text('Subfolders and empty folders are preserved.'),
              )),
              if (folder) StatefulBuilder(builder: (_, refresh) => CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: autoResume,
                onChanged: (value) => refresh(() => autoResume = value ?? false),
                title: const Text('Resume copy after vault unlock'),
                subtitle: const Text('Allow read access to this folder for up to 24 hours of automatic copy resumption, including after restart. New files may be copied. Cancel or dismiss to stop. Moves require confirmation.'),
              )),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.copy, color: Colors.black),
                  label: const Text('Copy to Vault'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFFD700),
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () => Navigator.pop(ctx, ('copy', includeHidden, autoResume)),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  icon: Icon(Icons.drive_file_move, color: Theme.of(context).colorScheme.onError),
                  label: const Text('Move to Vault'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.error,
                    foregroundColor: Theme.of(context).colorScheme.onError,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () => Navigator.pop(ctx, ('move', includeHidden, false)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showImportOptionsModal() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.outline,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Add to Vault',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.primary),
            ),
            const SizedBox(height: 16),
            ListTile(
              leading: Icon(Icons.create_new_folder_outlined, color: Theme.of(context).colorScheme.primary),
              title: const Text('Create New Folder'),
              subtitle: const Text('Create an empty folder inside Vault'),
              onTap: () {
                Navigator.pop(ctx);
                _createNewFolderDialog();
              },
            ),
            ListTile(
              leading: Icon(Icons.insert_drive_file_outlined, color: Theme.of(context).colorScheme.primary),
              title: const Text('Select Files (Photos, Videos, Audio, Docs)'),
              subtitle: const Text('Pick any document, audio or media file'),
              onTap: () {
                Navigator.pop(ctx);
                _importFiles();
              },
            ),
            ListTile(
              leading: Icon(Icons.folder_zip_outlined, color: Theme.of(context).colorScheme.primary),
              title: const Text('Import Entire Folder from Phone'),
              subtitle: const Text('Encrypt a folder and create matching Vault Folder'),
              onTap: () {
                Navigator.pop(ctx);
                _importFolder();
              },
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Map<String, dynamic>? _pendingImport;

  Future<void> _refreshPending({bool afterUnlock = false}) async {
    final task = await ImportCheckpoint.pending(widget.vaultService.backups.repo);
    if (!mounted) return;
    setState(() => _pendingImport = task);
    if (!afterUnlock || task == null || task['autoResume'] != true ||
        task['folder'] != true || task['move'] != false ||
        widget.pendingSharedMedia?.isNotEmpty == true) {
      return;
    }
    try {
      if (await platform.invokeMethod<bool>('canResumeCopy', {'prefix': "${widget.vaultService.backups.repo.database.space}/${task['prefix']}"}) != true) return;
    } catch (_) { return; }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    await showDialog<void>(context: context, barrierDismissible: false,
      builder: (_) => TransferDialog(service: widget.vaultService, password: widget.masterPassword,
        autoResuming: true, resumeOnUnlock: true, folder: true, includeHidden: task['hidden'] as bool,
        parentId: task['parent'] as int?, resumePrefix: task['prefix'] as String));
    if (mounted) await _refreshPending();
    if (mounted) await loadFiles();
  }

  Future<void> _resumeImport() async {
    final task = _pendingImport!;
    final move = task['move'] as bool;
    final folder = task['folder'] as bool;
    if (!await ask(context, move ? 'Resume move?' : 'Resume copy?',
        'Select the same ${folder ? "folder" : "files in the same order"}. '
        'Completed copies will be skipped. The original vault destination will be used. '
        '${move ? "Newly copied originals will be removed after verification." : "Originals will stay in place."}',
        'Choose again') || !mounted) {
      return;
    }
    await showDialog<void>(context: context, barrierDismissible: false,
        builder: (_) => TransferDialog(service: widget.vaultService, password: widget.masterPassword,
            folder: folder, includeHidden: task['hidden'] as bool, move: move,
            parentId: task['parent'] as int?, resumePrefix: task['prefix'] as String));
    if (mounted) await _refreshPending();
    if (mounted) await loadFiles();
  }

  Future<void> _importFolder() => _pickItems(true);
  Future<void> _importFiles() => _pickItems(false);

  Future<void> _pickItems(bool folder) async {
    final mode = await _showImportModeDialog(folder ? 'Import entire folder' : 'Import files', folder);
    if (mode == null || !mounted) return;
    await showDialog<void>(context: context, barrierDismissible: false,
      builder: (_) => TransferDialog(service: widget.vaultService, password: widget.masterPassword,
          resumeOnUnlock: mode.$3, folder: folder, includeHidden: mode.$2, move: mode.$1 == 'move', parentId: _currentFolder?.id));
    if (mounted) await _refreshPending();
    if (mounted) await loadFiles();
  }

  Future<void> _showRecentFiles() async {
    final files = await widget.vaultService.gallery.recent(List.of(_recentIds));
    if (!mounted) return;
    final file = await pickRecentFile(context, files, _recentIds.clear);
    if (file != null && mounted) _viewFile(file, recent: files);
  }

  void _viewFile(VaultFile vaultFile, {List<VaultFile>? recent}) async {
    if (_isSelectionMode) {
      _toggleSelection(vaultFile.id);
      return;
    }

    final filtered = recent ?? _filteredFiles;
    final initialIndex = filtered.indexOf(vaultFile);

    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => FileViewerScreen(
        refresh: () => loadFiles(),
        onViewed: (file) {
          if (!mounted || file.id == null) return;
          _recentIds.remove(file.id);
          _recentIds.insert(0, file.id!);
          if (_recentIds.length > 30) _recentIds.removeLast();
        },
        files: filtered,
        initialIndex: initialIndex >= 0 ? initialIndex : 0,
        vaultService: widget.vaultService,
        masterPassword: widget.masterPassword,
      ),
    ));
    await loadFiles();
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

  Future<void> _toggleSelectAll() async {
    if (_filteredFiles.every((f) => _selectedIds.contains(f.id))) {
      setState(() { _selectedIds.clear(); _isSelectionMode = false; });
      return;
    }
    if (_more) {
      final all = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Select files'),
        content: const Text('Select the files already shown or include all remaining matches?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Shown (${_files.length})')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('All matches')),
        ],
      ));
      if (!mounted || all == null) return;
      if (all) {
        final request = ++_request;
        final selected = [..._files];
        setState(() => _isLoading = true);
        try {
          while (mounted && _isSelectionMode && request == _request) {
            final page = await _page(selected.lastOrNull, 300);
            if (page.isEmpty) break;
            selected.addAll(page);
            if (page.length < 300) break;
          }
          if (!mounted || !_isSelectionMode || request != _request) return;
          _files = selected;
          _more = false;
        } catch (error) {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendly(error))));
          return;
        } finally {
          if (mounted && request == _request) setState(() => _isLoading = false);
        }
      }
    }
    setState(() {
      _selectedIds.addAll(_filteredFiles.map((f) => f.id).whereType<int>());
      _isSelectionMode = _selectedIds.isNotEmpty;
    });
  }

  Future<void> _moveSelectedToFolder() async {
    final root = VaultFolder(name: 'Vault', createdAt: DateTime.now());
    final trail = [root];
    var children = widget.vaultService.getFolders();
    final chosenFolder = await showDialog<VaultFolder>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, refresh) {
        void navigate(VaultFolder? folder) {
          refresh(() {
            if (folder == null) {
              trail.removeLast();
            } else {
              trail.add(folder);
            }
            children = widget.vaultService.getFolders(parentId: trail.last.id);
          });
        }

        return AlertDialog(
          title: Text('Move to ${trail.last.name}', maxLines: 2, overflow: TextOverflow.ellipsis),
          content: SizedBox(
            width: double.maxFinite,
            height: 320,
            child: FutureBuilder<List<VaultFolder>>(
              future: children,
              builder: (_, snapshot) {
                if (snapshot.hasError) return const Text('Could not load folders.');
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                final items = snapshot.data!;
                return ListView.builder(itemCount: items.length + 1, itemBuilder: (_, i) {
                  if (i == 0) {
                    return trail.length == 1
                        ? const ListTile(title: Text('Vault root'))
                        : ListTile(leading: const Icon(Icons.arrow_upward),
                            title: Text(trail[trail.length - 2].name), onTap: () => navigate(null));
                  }
                  final item = items[i - 1];
                  return ListTile(leading: const Icon(Icons.folder_outlined), title: Text(item.name),
                      trailing: const Icon(Icons.chevron_right), onTap: () => navigate(item));
                });
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, trail.last), child: const Text('Move here')),
          ],
        );
      }),
    );

    if (chosenFolder != null && mounted) {
      final targetFolderId = chosenFolder.id;
      final count = _selectedIds.length;
      await widget.vaultService.moveFilesToFolder(_selectedIds.toList(), targetFolderId);
      await loadFiles();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Moved $count item(s) to "${chosenFolder.name}"')),
        );
      }
    }
  }

  Future<void> _batchMoveToTrash() async {
    final moved = _files.where((f) => _selectedIds.contains(f.id)).toList();
    await widget.vaultService.trashSelected(_selectedIds.toList());
    await loadFiles();
    if (mounted) {
      _undo(() async {
        for (final file in moved) { await widget.vaultService.restoreFromTrash(file); }
      });
    }
  }

  void _undo(Future<void> Function() restore) {
    ScaffoldMessenger.of(context)..clearSnackBars()..showSnackBar(SnackBar(
      content: const Text('Moved to recycle bin'),
      action: SnackBarAction(label: 'Undo', onPressed: () async {
        try { await restore(); await loadFiles(); }
        catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendly(e)))); }
      })));
  }


  Future<void> _batchExportToGallery() async {
    final selected = _files.where((file) => _selectedIds.contains(file.id)).toList();
    if (!await confirmExport(context, selected.length) || !mounted) return;
    await showDialog<void>(context: context, barrierDismissible: false,
      builder: (_) => TransferDialog(service: widget.vaultService, password: widget.masterPassword,
        exports: selected));
    await loadFiles();
  }

  List<VaultFile> get _filteredFiles {
    if (!_duplicates) return _files;
    final sourceFiles = _files;
    final result = sourceFiles.where((file) {
      final matchesSearch = file.originalName.toLowerCase().contains(_searchQuery.toLowerCase());
      bool matchesFilter = true;
      if (_mediaFilter == VaultMediaTypeFilter.photos) {
        matchesFilter = file.category == VaultFileCategory.image;
      } else if (_mediaFilter == VaultMediaTypeFilter.videos) {
        matchesFilter = file.category == VaultFileCategory.video;
      } else if (_mediaFilter == VaultMediaTypeFilter.documents) {
        matchesFilter = file.category == VaultFileCategory.document;
      } else if (_mediaFilter == VaultMediaTypeFilter.audio) {
        matchesFilter = file.category == VaultFileCategory.audio;
      }
      return matchesSearch && matchesFilter;
    }).toList();
    result.sort((a, b) => switch (_sort) {
      'Name' => a.originalName.toLowerCase().compareTo(b.originalName.toLowerCase()),
      'Largest' => b.size.compareTo(a.size),
      'Oldest' => a.createdAt.compareTo(b.createdAt),
      _ => b.createdAt.compareTo(a.createdAt),
    });
    return result;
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
    final filtered = _filteredFiles;
    final isAllSelected = filtered.isNotEmpty && _selectedIds.length == filtered.length;

    return PopScope(
      canPop: !_isSelectionMode && !_isSearching && _folderBreadcrumbs.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_isSelectionMode) {
          setState(() {
            _selectedIds.clear();
            _isSelectionMode = false;
          });
        } else if (_isSearching) {
          setState(() {
            _isSearching = false;
            _searchQuery = '';
          });
          loadFiles();
        } else if (_folderBreadcrumbs.isNotEmpty) {
          _navigateUp();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: _folderBreadcrumbs.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: _navigateUp,
                )
              : null,
          title: _isSelectionMode
              ? Text('${_selectedIds.length} Selected')
              : _isSearching
                  ? TextField(
                      autofocus: true,
                      onChanged: (val) { _searchQuery = val; loadFiles(); },
                      decoration: InputDecoration(
                        hintText: _duplicates ? 'Search filenames' : 'Search names or tags',
                        border: InputBorder.none,
                      ),
                    )
                  : Text(_currentFolder != null ? _currentFolder!.name : 'My Secure Vault'),
          actions: _isSelectionMode
              ? [
                  IconButton(
                    icon: Icon(isAllSelected ? Icons.select_all : Icons.deselect),
                    tooltip: isAllSelected ? 'Deselect all' : 'Select files',
                    onPressed: _isLoading ? null : _toggleSelectAll,
                  ),
                  IconButton(
                    icon: Icon(Icons.drive_file_move_outlined, color: Theme.of(context).colorScheme.primary),
                    tooltip: 'Move to Folder',
                    onPressed: _isLoading ? null : _moveSelectedToFolder,
                  ),
                PopupMenuButton<bool>(
                  enabled: !_isLoading,
                  icon: const Icon(Icons.ios_share),
                  tooltip: 'Export selected files',
                  onSelected: (encrypted) async {
                    if (!encrypted) return _batchExportToGallery();
                    final selected = _files.where((f) => _selectedIds.contains(f.id)).toList();
                    await saveEncryptedSelection(context, widget.vaultService, widget.masterPassword, selected);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: true, child: Text('Save encrypted share')),
                    PopupMenuItem(value: false, child: Text('Export unencrypted')),
                  ],
                ),
                  IconButton(
                    icon: Icon(Icons.delete, color: Theme.of(context).colorScheme.error),
                    tooltip: 'Move Selected to Trash',
                    onPressed: _isLoading ? null : _batchMoveToTrash,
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
                    icon: Icon(Icons.create_new_folder_outlined, color: Theme.of(context).colorScheme.primary),
                    tooltip: 'New Folder',
                    onPressed: _createNewFolderDialog,
                  ),
                  IconButton(
                    icon: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.primary),
                    tooltip: 'Recycle Bin',
                    onPressed: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => RecycleBinScreen(
                            vaultService: widget.vaultService,
                            driveService: widget.driveService,
                          ),
                        ),
                      );
                      await loadFiles();
                    },
                  ),
                  IconButton(
                    icon: Icon(_isSearching ? Icons.close : Icons.search),
                    onPressed: () {
                      setState(() {
                        _isSearching = !_isSearching;
                        if (!_isSearching) _searchQuery = '';
                      });
                      loadFiles();
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.add),
                    onPressed: _showImportOptionsModal,
                    tooltip: 'Add Items',
                  )
                ],
        ),
        body: Column(
          children: [
            if (_currentFolder == null && !_isSearching && !_isSelectionMode && !_duplicates && !_favorites &&
                MediaQuery.sizeOf(context).height > 560)
              LibrarySummary(service: widget.vaultService, revision: _revision),
            if (_pendingImport != null && !_isSelectionMode && !_isSearching)
              Row(children: [
                Expanded(child: TextButton.icon(onPressed: _isLoading ? null : _resumeImport,
                    icon: const Icon(Icons.restore),
                    label: Text(_pendingImport!['move'] == true
                        ? 'Resume interrupted move' : 'Resume interrupted copy'))),
                IconButton(tooltip: 'Dismiss reminder', icon: const Icon(Icons.close),
                    onPressed: () async {
                      final task = _pendingImport;
                      if (task == null) return;
                      final repo = widget.vaultService.backups.repo;
                      await ImportCheckpoint.dismiss(repo, task);
                      try {
                        await platform.invokeMethod<bool>('forgetCopyResume',
                            {'prefix': "${repo.database.space}/${task['prefix']}"});
                      } catch (_) {}
                      if (mounted && identical(task, _pendingImport)) setState(() => _pendingImport = null);
                    }),
              ]),
            Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Row(children: [
                Expanded(child: Text(
                '${_folders.length + filtered.length} shown • $_sort',
                  maxLines: 1, overflow: TextOverflow.ellipsis)),
                PopupMenuButton<String>(
                  tooltip: 'Sort this folder by $_sort',
                  icon: const Icon(Icons.sort),
                  initialValue: _sort,
                  onSelected: (value) {
                    _sort = value;
                    widget.vaultService.gallery.save(_sortKey(_currentFolder?.id), value);
                    loadFiles();
                  },
                  itemBuilder: (_) => [
                    for (final name in ['Recent', 'Oldest', 'Name', 'Largest'])
                      PopupMenuItem(value: name, child: Text(name)),
                  ],
                ),
                PopupMenuButton<String>(
                  tooltip: 'Library view',
                  icon: Icon(_list ? Icons.view_list : Icons.grid_view),
                  onSelected: (mode) {
                    if (mode == 'opened') {
                      _showRecentFiles();
                      return;
                    }
                    if (mode == 'duplicates') {
                      _duplicates = !_duplicates;
                      _favorites = false;
                      loadFiles();
                      return;
                    }
                    widget.vaultService.gallery.save('mode', mode);
                    setState(() { _list = mode == 'list'; _compact = mode == 'compact'; });
                  },
                  itemBuilder: (_) => [
                      const PopupMenuItem(value: 'opened', child: Text('Recently opened')),
                      const PopupMenuItem(value: 'grid', child: Text('Grid')),
                    const PopupMenuItem(value: 'compact', child: Text('Compact grid')),
                    const PopupMenuItem(value: 'list', child: Text('List')),
                    PopupMenuItem(value: 'duplicates', child: Text(_duplicates ? 'End duplicate scan' : 'Find identical files')),
                  ],
                ),
                IconButton(tooltip: 'Lock now', onPressed: widget.onLock,
                    icon: const Icon(Icons.lock_outline)),
              ]),
            ),
            if (_folderBreadcrumbs.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
                color: Theme.of(context).colorScheme.outlineVariant,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      InkWell(
                        onTap: () {
                          setState(() => _folderBreadcrumbs.clear());
                          loadFiles();
                        },
                        child: Row(
                          children: [
                            Icon(Icons.home, size: 18, color: Theme.of(context).colorScheme.primary),
                            const SizedBox(width: 4),
                            Text('Vault', style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                      ..._folderBreadcrumbs.map((f) {
                        return Row(
                          children: [
                            Text(' / ', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                            Text(f.name, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                          ],
                        );
                      }),
                    ],
                  ),
                ),
              ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
              child: Row(
                children: [
                  FilterChip(
                    label: const Text('★ Favorites'), selected: _favorites,
                    onSelected: (value) { _favorites = value; _duplicates = false; loadFiles(); }),
                  if (_duplicates) InputChip(label: const Text('Identical files'),
                      onDeleted: () { _duplicates = false; loadFiles(); }),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('All'),
                    selected: _mediaFilter == VaultMediaTypeFilter.all,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.all ? Colors.black : Theme.of(context).colorScheme.onSurface,
                    ),
                    onSelected: (_) { _mediaFilter = VaultMediaTypeFilter.all; loadFiles(); },
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Photos'),
                    selected: _mediaFilter == VaultMediaTypeFilter.photos,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.photos ? Colors.black : Theme.of(context).colorScheme.onSurface,
                    ),
                    onSelected: (_) { _mediaFilter = VaultMediaTypeFilter.photos; loadFiles(); },
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Videos'),
                    selected: _mediaFilter == VaultMediaTypeFilter.videos,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.videos ? Colors.black : Theme.of(context).colorScheme.onSurface,
                    ),
                    onSelected: (_) { _mediaFilter = VaultMediaTypeFilter.videos; loadFiles(); },
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Documents'),
                    selected: _mediaFilter == VaultMediaTypeFilter.documents,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.documents ? Colors.black : Theme.of(context).colorScheme.onSurface,
                    ),
                    onSelected: (_) { _mediaFilter = VaultMediaTypeFilter.documents; loadFiles(); },
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Audio'),
                    selected: _mediaFilter == VaultMediaTypeFilter.audio,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.audio ? Colors.black : Theme.of(context).colorScheme.onSurface,
                    ),
                    onSelected: (_) { _mediaFilter = VaultMediaTypeFilter.audio; loadFiles(); },
                  ),
                ],
              ),
            ),
            if (!_isLoading && _listingError != null)
              Row(children: [
                const SizedBox(width: 16),
                Expanded(child: Text(_listingError!)),
                TextButton(onPressed: () => loadFiles(), child: const Text('Retry')),
              ]),
            Expanded(
              child: _isLoading
                  ? Center(child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary))
                  : (_folders.isEmpty && filtered.isEmpty)
                      ? _listingError != null ? const SizedBox.shrink() : ListView(
                          children: [
                            const SizedBox(height: 100),
                            Center(
                              child: Text(
                                !_isSearching && !_favorites && !_duplicates && _mediaFilter == VaultMediaTypeFilter.all
                                    ? 'This folder is empty.\nTap + to add files or create folders.'
                                    : 'No matching items found.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                              ),
                            ),
                          ],
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.all(8),
                          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: _list ? MediaQuery.sizeOf(context).width : (_compact ? 150 : 218),
                            mainAxisExtent: _list ? 96 : (_compact ? 158 : 190),
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8,
                          ),
                          itemCount: _folders.length + filtered.length + (_more ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index < _folders.length) {
                              final folder = _folders[index];
                              return InkWell(
                                onTap: () => _navigateToFolder(folder),
                                onLongPress: () {
                                  showModalBottomSheet(
                                    context: context,
                                    backgroundColor: Theme.of(context).colorScheme.surface,
                                    builder: (ctx) => SafeArea(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          ListTile(
                                            leading: Icon(Icons.edit, color: Theme.of(context).colorScheme.primary),
                                            title: const Text('Rename Folder'),
                                            onTap: () {
                                              Navigator.pop(ctx);
                                              _renameFolderDialog(folder);
                                            },
                                          ),
                            ListTile(
                              leading: const Icon(Icons.palette_outlined),
                              title: const Text('Folder appearance'),
                              onTap: () async {
                                Navigator.pop(ctx);
                                final style = await pickFolderStyle(context);
                                if (style == null || !mounted) return;
                                await widget.vaultService.gallery.save('style_${folder.id}', style.toString());
                                if (mounted) setState(() => _folderStyles[folder.id!] = style);
                              },
                            ),
                            ListTile(
                                            leading: Icon(Icons.delete, color: Theme.of(context).colorScheme.error),
                                            title: const Text('Delete Folder'),
                                            onTap: () {
                                              Navigator.pop(ctx);
                                              _deleteFolderConfirm(folder);
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: Theme.of(context).colorScheme.primary.withOpacity(0.5), width: 1.5),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                        folderIcon(context, _folderStyles[folder.id] ?? 0),
                                      const SizedBox(height: 6),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 4),
                                        child: Text(
                                          folder.name,
                                          textAlign: TextAlign.center,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            }

                            if (index == filtered.length + _folders.length) {
                              return Center(child: TextButton(onPressed: () {

                                loadFiles(more: true);
                              }, child: const Text('Load more')));
                            }
                            final file = filtered[index - _folders.length];
                            final isSelected = _selectedIds.contains(file.id);
                            final icon = _Preview(key: ValueKey(file.encryptedFileName),
                                file: file, service: widget.vaultService, password: widget.masterPassword,
                                fallback: _getCategoryIcon(file.category));
                            if (_list) {
                              return ListTile(
                                leading: SizedBox.square(dimension: 48, child: icon),
                  subtitle: Row(children: [FileStatus(widget.vaultService,file), const SizedBox(width: 4),
                    Flexible(child: Text('${file.favorite ? "★ " : ""}${storageSize(file.size)}'))]),
                  title: Text(file.originalName, maxLines: 1, overflow: TextOverflow.ellipsis),
                                selected: isSelected,
                                onTap: () => _viewFile(file),
                                onLongPress: () => _toggleSelection(file.id),
                                trailing: IconButton(tooltip: 'File details', icon: const Icon(Icons.more_vert),
                                    onPressed: () => _details(file)),
                              );
                            }

                            return InkWell(
                              onTap: () => _viewFile(file),
                              onLongPress: () => _toggleSelection(file.id),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Theme.of(context).colorScheme.surface,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: isSelected ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.outlineVariant,
                                    width: isSelected ? 2 : 1,
                                  ),
                                ),
                                child: Stack(
                                  children: [
                                    Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          SizedBox.square(dimension: _compact ? 62 : 88, child: icon),
                                          const SizedBox(height: 6),
                                          Padding(
                                            padding: const EdgeInsets.symmetric(horizontal: 4),
                                            child: Text(
                                              file.originalName,
                                              textAlign: TextAlign.center,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(fontSize: 11),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                  if (!_isSelectionMode) Positioned(top: 10, left: 8, child: FileStatus(widget.vaultService,file)),
                                    if (!_isSelectionMode)
                                      Positioned(right: 0, top: 0, child: IconButton(
                                        onPressed: () => _details(file), tooltip: 'File details and favorites',
                                        icon: Icon(file.favorite ? Icons.star : Icons.more_vert, color: Theme.of(context).colorScheme.primary))),
                                    if (isSelected)
                                      Positioned(
                                        top: 6,
                                        right: 6,
                                        child: Icon(Icons.check_circle, color: Theme.of(context).colorScheme.primary, size: 20),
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

class FileViewerScreen extends StatefulWidget {
  final Future<void> Function()? refresh;
  final List<VaultFile> files;
  final int initialIndex;
  final VaultService vaultService;
  final String masterPassword;

  final ValueChanged<VaultFile>? onViewed;
  const FileViewerScreen({this.refresh, this.onViewed,
    super.key,
    required this.files,
    required this.initialIndex,
    required this.vaultService,
    required this.masterPassword,
  });

  @override
  State<FileViewerScreen> createState() => _FileViewerScreenState();
}

class _FileViewerScreenState extends State<FileViewerScreen> with WidgetsBindingObserver {
  late PageController _pageController;
  late int _currentIndex;
  late List<VaultFile> _currentFiles;

  // Cache: index -> decrypted File
  final Map<int, File> _decryptedCache = {};
  final Set<int> _loadingIndices = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _currentFiles = List.from(widget.files);
    _currentIndex = widget.initialIndex;
    _pageController = PageController(initialPage: _currentIndex);
    _loadSingleFile(_currentIndex);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive || state == AppLifecycleState.hidden) {
      _wipeEntireCache();
      if (mounted) setState(() {});
    } else if (state == AppLifecycleState.resumed) {
      _loadSingleFile(_currentIndex);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    _wipeEntireCache();
    super.dispose();
  }

  Future<void> _wipeEntireCache() async {
    _generation++;
    _failed.clear();
    final service = widget.vaultService;
    final cachedFiles = List<File>.from(_decryptedCache.values);
    _decryptedCache.clear();
    _loadingIndices.clear();
    for (var file in cachedFiles) {
      await service.secureCleanup(file);
    }
  }

  int _generation = 0;
  final _failed = <int>{};

  Future<void> _loadSingleFile(int index) async {
    if (!mounted || index < 0 || index >= _currentFiles.length) return;
    final generation = _generation;
    for (final key in _decryptedCache.keys.toList()) {
      if ((index - key).abs() > 1) {
        await widget.vaultService.secureCleanup(_decryptedCache.remove(key)!);
      }
    }
    for (final position in [index, index + 1, index - 1]) {
      if (!mounted || generation != _generation || index != _currentIndex) return;
      if (position < 0 || position >= _currentFiles.length ||
          _decryptedCache.containsKey(position) || !_loadingIndices.add(position)) {
        continue;
      }
      _failed.remove(position);
      setState(() {});
      final service = widget.vaultService;
      try {
        final temp = await service.decryptForViewing(
          vaultFile: _currentFiles[position],
          password: widget.masterPassword,
        );
        if (!mounted || generation != _generation || (_currentIndex - position).abs() > 1) {
          await service.secureCleanup(temp);
        } else {
          _decryptedCache[position] = temp;
          if (position == _currentIndex) widget.onViewed?.call(_currentFiles[position]);
        }
      } catch (_) {
        if (generation == _generation) _failed.add(position);
      } finally {
        if (generation == _generation) _loadingIndices.remove(position);
        if (mounted) setState(() {});
      }
    }
  }

  Future<void> _exportCurrentToPublicGallery() async {
    if (_currentFiles.isEmpty) return;
    if (!await confirmExport(context, 1) || !mounted) return;
    final vaultFile = _currentFiles[_currentIndex];
    try {


      await widget.vaultService.exportToGallery(
        vaultFile: vaultFile,
        password: widget.masterPassword,
      );



      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Exported file to device Downloads/Gallery!')),
        );
      }
    } catch (e) {
      if (mounted) {
        final errStr = e.toString().toLowerCase();
        final isDiskFull = errStr.contains('no space left') || errStr.contains('enospc') || errStr.contains('space');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isDiskFull
                  ? 'Insufficient phone storage space to export files.'
                  : friendly(e),
            ),
          ),
        );
      }
    }
  }

  Future<void> _moveCurrentToTrash() async {
    if (_currentFiles.isEmpty) return;
    final vaultFile = _currentFiles[_currentIndex];
    final service = widget.vaultService;
    final refresh = widget.refresh;
    await _wipeEntireCache();
    if (!mounted) return;
    await widget.vaultService.softDeleteFile(vaultFile);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: const Text('Moved to recycle bin'),
            action: SnackBarAction(label: 'Undo', onPressed: () async {
              await service.restoreFromTrash(vaultFile);
              await refresh?.call();
            })));

      setState(() {
        _currentFiles.removeAt(_currentIndex);
        if (_currentFiles.isEmpty) {
          Navigator.pop(context);
        } else {
          if (_currentIndex >= _currentFiles.length) {
            _currentIndex = _currentFiles.length - 1;
          }
          _pageController.jumpToPage(_currentIndex);
          _loadSingleFile(_currentIndex);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_currentFiles.isEmpty) return const Scaffold(backgroundColor: Colors.black);
    final vaultFile = _currentFiles[_currentIndex];

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: Colors.white,
        title: Text(vaultFile.originalName, style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            icon: const Icon(Icons.download_outlined, color: Color(0xFFFFD700)),
            tooltip: 'Export to Device',
            onPressed: _exportCurrentToPublicGallery,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
            tooltip: 'Move to Trash',
            onPressed: _moveCurrentToTrash,
          ),
        ],
      ),
      body: PageView.builder(
        controller: _pageController,
        onPageChanged: (index) {
          setState(() {
            _currentIndex = index;
          });
                if (_decryptedCache.containsKey(index)) widget.onViewed?.call(_currentFiles[index]);
                _loadSingleFile(index);
        },
        itemCount: _currentFiles.length,
        itemBuilder: (context, index) {
          final file = _currentFiles[index];
          final tempFile = _decryptedCache[index];
          if (_failed.contains(index)) {
            return Center(child: TextButton(onPressed: () => _loadSingleFile(index),
                child: const Text('Unable to open file. Retry')));
          }
          if (tempFile == null) return const Center(child: CircularProgressIndicator());

          return _FileViewerItem(
            key: ValueKey(tempFile.path),
            current: index == _currentIndex,
            vaultFile: file,
            tempFile: tempFile,
            vaultService: widget.vaultService,
          );
        },
      ),
    );
  }
}

class _FileViewerItem extends StatefulWidget {
  final bool current;
  final VaultFile vaultFile;
  final File tempFile;
  final VaultService vaultService;

  const _FileViewerItem({
    super.key,
    required this.current,
    required this.vaultFile,
    required this.tempFile,
    required this.vaultService,
  });

  @override
  State<_FileViewerItem> createState() => _FileViewerItemState();
}

class _FileViewerItemState extends State<_FileViewerItem> with WidgetsBindingObserver {

  VideoPlayerController? _videoController;
  bool _isVideoInitialized = false;
  bool _isError = false;

  File get _activeFile => widget.tempFile;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.vaultFile.category == VaultFileCategory.video ||
        widget.vaultFile.category == VaultFileCategory.audio) {
      _initVideoPlayer();
    }
  }

  @override
  void didUpdateWidget(_FileViewerItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.current && oldWidget.current) _videoController?.pause();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive || state == AppLifecycleState.hidden) {
      if (_videoController != null && _videoController!.value.isPlaying) {
        _videoController!.pause();
      }
    }
  }

  Future<void> _initVideoPlayer() async {
    final active = _activeFile;

    _videoController = VideoPlayerController.file(active);
    try {
      await _videoController!.initialize();
      if (mounted) {
        setState(() => _isVideoInitialized = true);
      }
    } catch (_) {
      if (mounted) setState(() => _isError = true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _videoController?.dispose();
    _videoController = null;
    super.dispose();
  }

  Future<void> _openWithSystemApp() async {
    if (!await ask(context, 'Open in another app?',
        'That app may keep an unencrypted copy.',
        'Open') || !mounted) {
      return;
    }
    final active = _activeFile;

    try {
      await OpenFilex.open(active.path);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendly(e))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = _activeFile;

    if (_isError) {
      return const Center(
        child: Text('Unable to play this media format', style: TextStyle(color: Colors.redAccent)),
      );
    }



    final category = widget.vaultFile.category;
    final ext = p.extension(widget.vaultFile.originalName).toLowerCase();
    if (['.pdf','.txt','.csv','.json','.md','.log'].contains(ext)) {
      return DocumentReader(active, key: ValueKey(active.path), pdf: ext == '.pdf');
    }

    if (category == VaultFileCategory.image) {
      return InteractiveViewer(
        child: Center(
          child: Image.file(
            active,
            cacheWidth: (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context) * 1.5).round().clamp(640, 3072),
            gaplessPlayback: true,
            fit: BoxFit.contain,
          ),
        ),
      );
    } else if (category == VaultFileCategory.audio) {
      if (!_isVideoInitialized) return const Center(child: CircularProgressIndicator());
      final player = _videoController!;
      String time(Duration d) => d.toString().split('.').first;
      return Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24),
        child: ValueListenableBuilder<VideoPlayerValue>(valueListenable: player,
          builder: (context, value, _) => Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.audiotrack, size: 80, color: Colors.white),
            const SizedBox(height: 24),
            Text(widget.vaultFile.originalName, textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 18)),
            const SizedBox(height: 16),
            VideoProgressIndicator(player, allowScrubbing: true,
                padding: const EdgeInsets.symmetric(vertical: 18)),
            Text('${time(value.position)} / ${time(value.duration)}',
                style: const TextStyle(color: Colors.white)),
            IconButton(iconSize: 60, color: Colors.white,
              tooltip: value.isPlaying ? 'Pause' : 'Play',
              icon: Icon(value.isPlaying ? Icons.pause_circle : Icons.play_circle),
              onPressed: !widget.current ? null : () async {
                if (value.isPlaying) {
                  await player.pause();
                } else {
                  if (value.isCompleted) await player.seekTo(Duration.zero);
                  if (mounted && widget.current) await player.play();
                }
              }),
          ]))));
    } else if (category == VaultFileCategory.video) {
      return Center(
        child: _isVideoInitialized
            ? AspectRatio(
                aspectRatio: _videoController!.value.aspectRatio,
                child: Stack(
                  alignment: Alignment.bottomCenter,
                  children: [
                    VideoPlayer(_videoController!),
                    VideoProgressIndicator(_videoController!, allowScrubbing: true),
                    Align(
                      alignment: Alignment.center,
                      child: IconButton(
                        iconSize: 64,
                        icon: Icon(
                          _videoController!.value.isPlaying ? Icons.pause_circle : Icons.play_circle,
                          color: Colors.white70,
                        ),
                        onPressed: () {
                          setState(() {
                            _videoController!.value.isPlaying ? _videoController!.pause() : _videoController!.play();
                          });
                        },
                      ),
                    ),
                  ],
                ),
              )
            : const CircularProgressIndicator(color: Color(0xFFFFD700)),
      );
    } else {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              category == VaultFileCategory.document ? Icons.description : (category == VaultFileCategory.audio ? Icons.audiotrack : Icons.insert_drive_file),
              size: 96,
              color: const Color(0xFFFFD700),
            ),
            const SizedBox(height: 16),
            Text(
              widget.vaultFile.originalName,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Size: ${(widget.vaultFile.size / 1024).toStringAsFixed(1)} KB',
              style: const TextStyle(color: Colors.white60),
            ),
            const SizedBox(height: 32),
            ElevatedButton.icon(
              icon: const Icon(Icons.open_in_new, color: Colors.black),
              label: const Text('Open file'),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFFD700),
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: _openWithSystemApp,
            ),
          ],
        ),
      );
    }
  }
}

class _Preview extends StatefulWidget {
  const _Preview({super.key, required this.file, required this.service, required this.password, required this.fallback});
  final VaultFile file;
  final VaultService service;
  final String password;
  final IconData fallback;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  late final _bytes = widget.service.gallery.thumbnail(widget.file, widget.password, () => mounted);

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
    future: _bytes,
    builder: (_, snapshot) => snapshot.hasData
        ? ClipRRect(borderRadius: BorderRadius.circular(8),
            child: Image.memory(snapshot.data!, fit: BoxFit.cover, excludeFromSemantics: true))
        : Icon(widget.fallback, color: Colors.amber, size: 36),
  );
}
