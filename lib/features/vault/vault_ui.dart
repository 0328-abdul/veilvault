import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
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
  final VaultService vaultService;
  final String masterPassword;
  final List<SharedMediaFile>? pendingSharedMedia;
  final VoidCallback? onClearSharedMedia;
  final DriveService? driveService;

  const VaultGalleryScreen({
    super.key,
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
  List<VaultFolder> _folders = [];
  List<VaultFile> _files = [];
  List<VaultFile> _allFiles = [];
  final List<VaultFolder> _folderBreadcrumbs = [];
  final Set<int> _selectedIds = {};
  bool _isLoading = true;
  String _searchQuery = '';
  VaultMediaTypeFilter _mediaFilter = VaultMediaTypeFilter.all;
  bool _isSearching = false;
  bool _isSelectionMode = false;
  StreamSubscription? _intentDataStreamSubscription;
  static const _securityChannel = MethodChannel('com.example.veilvault/security');

  VaultFolder? get _currentFolder => _folderBreadcrumbs.isNotEmpty ? _folderBreadcrumbs.last : null;

  @override
  void initState() {
    super.initState();
    loadFiles();
    _initSharingIntent();
  }

  void _initSharingIntent() {
    if (widget.pendingSharedMedia != null && widget.pendingSharedMedia!.isNotEmpty) {
      final shared = List<SharedMediaFile>.from(widget.pendingSharedMedia!);
      widget.onClearSharedMedia?.call();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _handleSharedMedia(shared);
      });
    }

    _intentDataStreamSubscription = ReceiveSharingIntent.instance.getMediaStream().listen((List<SharedMediaFile> value) {
      if (value.isNotEmpty) {
        _handleSharedMedia(value);
      }
    });

    ReceiveSharingIntent.instance.getInitialMedia().then((List<SharedMediaFile> value) {
      if (value.isNotEmpty) {
        _handleSharedMedia(value);
      }
    });
  }

  Future<void> _handleSharedMedia(List<SharedMediaFile> mediaFiles) async {
    final mode = await _showImportModeDialog('Import Shared Files');
    if (mode == null) return;

    setState(() => _isLoading = true);
    final isMoveMode = mode == 'move';

    try {
      for (var sharedFile in mediaFiles) {
        final file = File(sharedFile.path);
        await widget.vaultService.encryptAndStoreFile(
          inputFile: file,
          password: widget.masterPassword,
          deleteOriginal: isMoveMode,
          folderId: _currentFolder?.id,
        );
      }
      await loadFiles();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error importing shared media: $e')),
        );
      }
    } finally {
      setState(() => _isLoading = false);
    }
  }

  @override
  void dispose() {
    _intentDataStreamSubscription?.cancel();
    super.dispose();
  }

  Future<void> loadFiles() async {
    if (!mounted) return;
    setState(() => _isLoading = true);
    final currentFolderId = _currentFolder?.id;
    final folders = await widget.vaultService.getFolders(parentId: currentFolderId);
    final files = await widget.vaultService.getFilesByFolder(folderId: currentFolderId);
    final allFiles = await widget.vaultService.getAllActiveFiles();
    if (mounted) {
      setState(() {
        _folders = folders;
        _files = files;
        _allFiles = allFiles;
        _isLoading = false;
        _selectedIds.clear();
        _isSelectionMode = false;
      });
    }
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
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.create_new_folder_outlined, color: Color(0xFFFFD700)),
            SizedBox(width: 10),
            Text('Create New Folder'),
          ],
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'Folder Name (e.g. Documents)',
            hintStyle: TextStyle(color: Colors.white38),
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFFFFD700))),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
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
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Rename Folder'),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFFFFD700))),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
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
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Delete "${folder.name}"?'),
        content: const Text(
          'This folder and all encrypted files inside it will be moved to Recycle Bin.',
          style: TextStyle(color: Colors.white70),
        ),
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

    if (confirm == true && folder.id != null) {
      await widget.vaultService.deleteFolder(folder.id!);
      await loadFiles();
    }
  }

  Future<String?> _showImportModeDialog(String title) {
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.drive_file_move_outlined, color: Color(0xFFFFD700)),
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
              const Text(
                'How would you like to import selected item(s) into VeilVault?',
                style: TextStyle(color: Colors.white70),
              ),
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
                  onPressed: () => Navigator.pop(ctx, 'copy'),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.drive_file_move, color: Colors.white),
                  label: const Text('Move to Vault'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () => Navigator.pop(ctx, 'move'),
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
      backgroundColor: const Color(0xFF1E1E1E),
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
                color: Colors.white30,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Add to Vault',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFFFFD700)),
            ),
            const SizedBox(height: 16),
            ListTile(
              leading: const Icon(Icons.create_new_folder_outlined, color: Color(0xFFFFD700)),
              title: const Text('Create New Folder'),
              subtitle: const Text('Create an empty folder inside Vault'),
              onTap: () {
                Navigator.pop(ctx);
                _createNewFolderDialog();
              },
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined, color: Color(0xFFFFD700)),
              title: const Text('Select Files (Photos, Videos, Audio, Docs)'),
              subtitle: const Text('Pick any document, audio or media file'),
              onTap: () {
                Navigator.pop(ctx);
                _importFiles();
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder_zip_outlined, color: Color(0xFFFFD700)),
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

  Future<void> _importFolder() async {
    final mode = await _showImportModeDialog('Import Entire Folder');
    if (mode == null) return;

    final secSettings = widget.vaultService.securitySettingsService;
    if (secSettings != null) secSettings.isIntentionalBackground = true;

    Map<String, dynamic> nativeResult = {};
    List<Map<String, dynamic>> folderFiles = [];
    try {
      final Map<dynamic, dynamic>? res = await _securityChannel.invokeMethod('pickFolderAndListFiles');
      if (res != null) {
        nativeResult = Map<String, dynamic>.from(res);
        final filesList = nativeResult['files'] as List<dynamic>?;
        if (filesList != null) {
          folderFiles = filesList.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
      }
    } catch (_) {}

    if (folderFiles.isEmpty) {
      final selectedDirectory = await FilePicker.platform.getDirectoryPath();
      if (selectedDirectory != null) {
        try {
          final Map<dynamic, dynamic>? fallbackRes = await _securityChannel.invokeMethod('listFilesInFolder', {
            'folderPath': selectedDirectory,
          });
          if (fallbackRes != null) {
            nativeResult = Map<String, dynamic>.from(fallbackRes);
            final filesList = nativeResult['files'] as List<dynamic>?;
            if (filesList != null) {
              folderFiles = filesList.map((e) => Map<String, dynamic>.from(e as Map)).toList();
            }
          }
        } catch (_) {}
      }
    }

    if (secSettings != null) secSettings.isIntentionalBackground = false;

    final List<File> validFiles = [];
    final List<String?> contentUris = [];

    if (folderFiles.isNotEmpty) {
      for (var item in folderFiles) {
        final path = item['path'] as String?;
        if (path != null) {
          validFiles.add(File(path));
          contentUris.add(item['contentUri'] as String? ?? item['path'] as String?);
        }
      }
    }

    if (validFiles.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No files found in the selected folder.')),
        );
      }
      return;
    }

    String importedFolderName = nativeResult['folderName'] as String? ?? 'Imported Folder';
    if (importedFolderName.isEmpty || importedFolderName == 'document' || importedFolderName == '/') {
      if (validFiles.isNotEmpty) {
        final firstPath = validFiles.first.path;
        if (!firstPath.startsWith('content:')) {
          importedFolderName = p.basename(p.dirname(firstPath));
        }
      }
    }
    if (importedFolderName.isEmpty || importedFolderName == 'document' || importedFolderName == '/') {
      importedFolderName = 'Imported Folder';
    }

    final createdVaultFolder = await widget.vaultService.createFolder(importedFolderName, parentId: _currentFolder?.id);

    int currentProgress = 0;
    final isMoveMode = mode == 'move';

    final progressStream = StreamController<double>();

    if (!mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.folder_zip, color: Color(0xFFFFD700)),
            const SizedBox(width: 10),
            Expanded(child: Text('Encrypting Into "$importedFolderName"...', overflow: TextOverflow.ellipsis)),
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
                  'Encrypting $currentProgress of ${validFiles.length} file(s)...',
                  style: const TextStyle(color: Colors.white70),
                ),
              ],
            );
          },
        ),
      ),
    );

    try {
      final tempDir = await Directory.systemTemp.createTemp('vault_import_');
      for (int i = 0; i < validFiles.length; i++) {
        var fileToEncrypt = validFiles[i];
        final uri = i < contentUris.length ? contentUris[i] : null;
        final originalPathOrUri = uri ?? fileToEncrypt.path;

        if (fileToEncrypt.path.startsWith('content://')) {
          final fileName = (i < folderFiles.length) ? (folderFiles[i]['name'] as String? ?? 'file_$i') : 'file_$i';
          final tempFile = File(p.join(tempDir.path, fileName));
          final copied = await _securityChannel.invokeMethod('copyContentUriToTemp', {
            'uri': fileToEncrypt.path,
            'destPath': tempFile.path,
          });
          if (copied == true && await tempFile.exists()) {
            fileToEncrypt = tempFile;
          }
        }

        await Future.delayed(const Duration(milliseconds: 10));

        await widget.vaultService.encryptAndStoreFile(
          inputFile: fileToEncrypt,
          password: widget.masterPassword,
          deleteOriginal: false,
          contentUri: uri,
          folderId: createdVaultFolder.id,
        );

        if (isMoveMode) {
          try {
            await _securityChannel.invokeMethod('deleteOriginalFile', {
              'pathOrUri': originalPathOrUri,
              'fileName': p.basename(fileToEncrypt.path),
            });
          } catch (_) {}
        }

        currentProgress++;
        progressStream.add(currentProgress / validFiles.length);
      }
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    } finally {
      progressStream.close();
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }

    await loadFiles();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Successfully imported folder "$importedFolderName" with ${validFiles.length} file(s)!')),
      );
    }
  }

  Future<void> _importFiles() async {
    final mode = await _showImportModeDialog('Import Mode');
    if (mode == null) return;

    final secSettings = widget.vaultService.securitySettingsService;
    if (secSettings != null) secSettings.isIntentionalBackground = true;

    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.any,
      );

      if (secSettings != null) secSettings.isIntentionalBackground = false;

      if (result != null && result.files.isNotEmpty) {
        final totalFiles = result.files.length;
        final isMoveMode = mode == 'move';
        int currentProgress = 0;

        final progressStream = StreamController<double>();

        if (!mounted) return;

        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            backgroundColor: const Color(0xFF1E1E1E),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Row(
              children: [
                Icon(Icons.lock, color: Color(0xFFFFD700)),
                SizedBox(width: 10),
                Text('Encrypting Files...'),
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
                      'Encrypting $currentProgress of $totalFiles file(s)...',
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ],
                );
              },
            ),
          ),
        );

        try {
          for (PlatformFile platformFile in result.files) {
            if (platformFile.path != null) {
              final file = File(platformFile.path!);

              await Future.delayed(const Duration(milliseconds: 10));

              await widget.vaultService.encryptAndStoreFile(
                inputFile: file,
                password: widget.masterPassword,
                deleteOriginal: isMoveMode,
                contentUri: platformFile.identifier,
                folderId: _currentFolder?.id,
              );

              currentProgress++;
              progressStream.add(currentProgress / totalFiles);
            }
          }
        } finally {
          progressStream.close();
          if (mounted) Navigator.of(context, rootNavigator: true).pop();
        }

        await loadFiles();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Successfully encrypted $totalFiles file(s)!')),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        final errStr = e.toString().toLowerCase();
        final isDiskFull = errStr.contains('no space left') || errStr.contains('enospc') || errStr.contains('errno = 28');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isDiskFull
                  ? 'Insufficient phone storage space to encrypt files. Please free up device space.'
                  : 'Error importing files: $e',
            ),
          ),
        );
      }
    }
  }

  void _viewFile(VaultFile vaultFile) async {
    if (_isSelectionMode) {
      _toggleSelection(vaultFile.id);
      return;
    }

    final filtered = _filteredFiles;
    final initialIndex = filtered.indexOf(vaultFile);

    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => FileViewerScreen(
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

  void _toggleSelectAll() {
    setState(() {
      final filtered = _filteredFiles;
      final areAllFilteredSelected = filtered.isNotEmpty && filtered.every((file) => file.id != null && _selectedIds.contains(file.id));

      if (areAllFilteredSelected) {
        for (var file in filtered) {
          if (file.id != null) _selectedIds.remove(file.id!);
        }
        if (_selectedIds.isEmpty) _isSelectionMode = false;
      } else {
        for (var file in filtered) {
          if (file.id != null) _selectedIds.add(file.id!);
        }
        _isSelectionMode = true;
      }
    });
  }

  Future<void> _moveSelectedToFolder() async {
    final allFolders = await widget.vaultService.getFolders(parentId: null);
    if (!mounted) return;

    final chosenFolder = await showDialog<VaultFolder?>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Move to Folder'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.folder_outlined, color: Colors.white70),
                title: const Text('Root Vault (No Folder)'),
                onTap: () => Navigator.pop(ctx, VaultFolder(name: 'Root', createdAt: DateTime.now())),
              ),
              ...allFolders.map((f) => ListTile(
                    leading: const Icon(Icons.folder, color: Color(0xFFFFD700)),
                    title: Text(f.name),
                    onTap: () => Navigator.pop(ctx, f),
                  )),
            ],
          ),
        ),
      ),
    );

    if (chosenFolder != null) {
      final targetFolderId = chosenFolder.name == 'Root' ? null : chosenFolder.id;
      await widget.vaultService.moveFilesToFolder(_selectedIds.toList(), targetFolderId);
      await loadFiles();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Moved ${_selectedIds.length} item(s) to "${chosenFolder.name}"')),
        );
      }
    }
  }

  Future<void> _batchMoveToTrash() async {
    final allActive = await widget.vaultService.getAllActiveFiles();
    for (var file in allActive) {
      if (file.id != null && _selectedIds.contains(file.id)) {
        await widget.vaultService.softDeleteFile(file);
      }
    }
    await loadFiles();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Moved selected items to Recycle Bin')),
      );
    }
  }

  Future<void> _batchExportToGallery() async {
    int exportedCount = 0;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700))),
    );

    try {
      final allActive = await widget.vaultService.getAllActiveFiles();
      for (var file in allActive) {
        if (file.id != null && _selectedIds.contains(file.id)) {
          await widget.vaultService.exportToGallery(
            vaultFile: file,
            password: widget.masterPassword,
          );
          exportedCount++;
        }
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
                  : 'Failed to export: $e',
            ),
          ),
        );
      }
    } finally {
      if (mounted) Navigator.pop(context);
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Exported $exportedCount file(s) to phone Downloads/Gallery')),
      );
    }
    await loadFiles();
  }

  List<VaultFile> get _filteredFiles {
    final sourceFiles = _isSearching ? _allFiles : _files;
    return sourceFiles.where((file) {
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
                      onChanged: (val) => setState(() => _searchQuery = val),
                      decoration: const InputDecoration(
                        hintText: 'Search encrypted files...',
                        border: InputBorder.none,
                      ),
                    )
                  : Text(_currentFolder != null ? _currentFolder!.name : 'My Secure Vault'),
          actions: _isSelectionMode
              ? [
                  IconButton(
                    icon: Icon(isAllSelected ? Icons.select_all : Icons.deselect),
                    tooltip: isAllSelected ? 'Deselect All' : 'Select All',
                    onPressed: _toggleSelectAll,
                  ),
                  IconButton(
                    icon: const Icon(Icons.drive_file_move_outlined, color: Color(0xFFFFD700)),
                    tooltip: 'Move to Folder',
                    onPressed: _moveSelectedToFolder,
                  ),
                  IconButton(
                    icon: const Icon(Icons.download_outlined, color: Color(0xFFFFD700)),
                    tooltip: 'Export Selected',
                    onPressed: _batchExportToGallery,
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete, color: Colors.redAccent),
                    tooltip: 'Move Selected to Trash',
                    onPressed: _batchMoveToTrash,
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
                    icon: const Icon(Icons.create_new_folder_outlined, color: Color(0xFFFFD700)),
                    tooltip: 'New Folder',
                    onPressed: _createNewFolderDialog,
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, color: Colors.amber),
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
            if (_folderBreadcrumbs.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
                color: Colors.white10,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      InkWell(
                        onTap: () {
                          setState(() => _folderBreadcrumbs.clear());
                          loadFiles();
                        },
                        child: const Row(
                          children: [
                            Icon(Icons.home, size: 18, color: Color(0xFFFFD700)),
                            SizedBox(width: 4),
                            Text('Vault', style: TextStyle(color: Color(0xFFFFD700), fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                      ..._folderBreadcrumbs.map((f) {
                        return Row(
                          children: [
                            const Text(' / ', style: TextStyle(color: Colors.white38)),
                            Text(f.name, style: const TextStyle(color: Colors.white70)),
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
                    label: const Text('All'),
                    selected: _mediaFilter == VaultMediaTypeFilter.all,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.all ? Colors.black : Colors.white,
                    ),
                    onSelected: (_) => setState(() => _mediaFilter = VaultMediaTypeFilter.all),
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Photos'),
                    selected: _mediaFilter == VaultMediaTypeFilter.photos,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.photos ? Colors.black : Colors.white,
                    ),
                    onSelected: (_) => setState(() => _mediaFilter = VaultMediaTypeFilter.photos),
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Videos'),
                    selected: _mediaFilter == VaultMediaTypeFilter.videos,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.videos ? Colors.black : Colors.white,
                    ),
                    onSelected: (_) => setState(() => _mediaFilter = VaultMediaTypeFilter.videos),
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Documents'),
                    selected: _mediaFilter == VaultMediaTypeFilter.documents,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.documents ? Colors.black : Colors.white,
                    ),
                    onSelected: (_) => setState(() => _mediaFilter = VaultMediaTypeFilter.documents),
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Audio'),
                    selected: _mediaFilter == VaultMediaTypeFilter.audio,
                    selectedColor: const Color(0xFFFFD700),
                    labelStyle: TextStyle(
                      color: _mediaFilter == VaultMediaTypeFilter.audio ? Colors.black : Colors.white,
                    ),
                    onSelected: (_) => setState(() => _mediaFilter = VaultMediaTypeFilter.audio),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)))
                  : (_folders.isEmpty && filtered.isEmpty)
                      ? ListView(
                          children: [
                            const SizedBox(height: 100),
                            Center(
                              child: Text(
                                _files.isEmpty && _folders.isEmpty
                                    ? 'This folder is empty.\nTap + to add files or create folders.'
                                    : 'No matching items found.',
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.white54),
                              ),
                            ),
                          ],
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.all(8),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8,
                          ),
                          itemCount: _folders.length + filtered.length,
                          itemBuilder: (context, index) {
                            if (index < _folders.length) {
                              final folder = _folders[index];
                              return InkWell(
                                onTap: () => _navigateToFolder(folder),
                                onLongPress: () {
                                  showModalBottomSheet(
                                    context: context,
                                    backgroundColor: const Color(0xFF1E1E1E),
                                    builder: (ctx) => SafeArea(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          ListTile(
                                            leading: const Icon(Icons.edit, color: Color(0xFFFFD700)),
                                            title: const Text('Rename Folder'),
                                            onTap: () {
                                              Navigator.pop(ctx);
                                              _renameFolderDialog(folder);
                                            },
                                          ),
                                          ListTile(
                                            leading: const Icon(Icons.delete, color: Colors.redAccent),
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
                                    color: const Color(0xFF2A2A2A),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: const Color(0xFFFFD700).withOpacity(0.5), width: 1.5),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      const Icon(Icons.folder, color: Color(0xFFFFD700), size: 42),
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

                            final file = filtered[index - _folders.length];
                            final isSelected = _selectedIds.contains(file.id);

                            return InkWell(
                              onTap: () => _viewFile(file),
                              onLongPress: () => _toggleSelection(file.id),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Theme.of(context).colorScheme.surface,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: isSelected ? const Color(0xFFFFD700) : Colors.white12,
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
                                          Icon(
                                            _getCategoryIcon(file.category),
                                            color: const Color(0xFFFFD700),
                                            size: 38,
                                          ),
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
                                    if (isSelected)
                                      const Positioned(
                                        top: 6,
                                        right: 6,
                                        child: Icon(Icons.check_circle, color: Color(0xFFFFD700), size: 20),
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
  final List<VaultFile> files;
  final int initialIndex;
  final VaultService vaultService;
  final String masterPassword;

  const FileViewerScreen({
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
    final cachedFiles = List<File>.from(_decryptedCache.values);
    _decryptedCache.clear();
    _loadingIndices.clear();
    for (var file in cachedFiles) {
      await widget.vaultService.secureCleanup(file);
    }
  }

  Future<void> _loadSingleFile(int index) async {
    if (index < 0 || index >= _currentFiles.length) return;
    final vaultFile = _currentFiles[index];

    // Evict old cache items outside 3-item active window [index-1, index, index+1]
    final activeWindow = {index - 1, index, index + 1};
    final cachedKeys = List<int>.from(_decryptedCache.keys);
    for (var k in cachedKeys) {
      if (!activeWindow.contains(k)) {
        final fileToEvict = _decryptedCache.remove(k);
        _loadingIndices.remove(k);
        if (fileToEvict != null) {
          await widget.vaultService.secureCleanup(fileToEvict);
        }
      }
    }

    if (!_decryptedCache.containsKey(index) && !_loadingIndices.contains(index)) {
      _loadingIndices.add(index);
      if (mounted) setState(() {});

      try {
        final tempFile = await widget.vaultService.decryptForViewing(
          vaultFile: vaultFile,
          password: widget.masterPassword,
        );

        if (mounted && (_currentIndex - index).abs() <= 1) {
          setState(() {
            _decryptedCache[index] = tempFile;
          });
        } else {
          await widget.vaultService.secureCleanup(tempFile);
        }
      } catch (_) {
      } finally {
        _loadingIndices.remove(index);
        if (mounted) setState(() {});
      }
    }

    // Pre-fetch both adjacent neighbors [index+1, index-1] for instant 2-way swiping
    final neighbors = [index + 1, index - 1];
    for (var nIdx in neighbors) {
      if (nIdx >= 0 && nIdx < _currentFiles.length) {
        if (!_decryptedCache.containsKey(nIdx) && !_loadingIndices.contains(nIdx)) {
          _loadNeighborQuietly(nIdx);
        }
      }
    }
  }

  Future<void> _loadNeighborQuietly(int nIdx) async {
    if (nIdx < 0 || nIdx >= _currentFiles.length) return;
    if (_decryptedCache.containsKey(nIdx) || _loadingIndices.contains(nIdx)) return;

    _loadingIndices.add(nIdx);
    try {
      final tempFile = await widget.vaultService.decryptForViewing(
        vaultFile: _currentFiles[nIdx],
        password: widget.masterPassword,
      );
      if (mounted && (_currentIndex - nIdx).abs() <= 1) {
        setState(() {
          _decryptedCache[nIdx] = tempFile;
        });
      } else {
        await widget.vaultService.secureCleanup(tempFile);
      }
    } catch (_) {
    } finally {
      _loadingIndices.remove(nIdx);
      if (mounted) setState(() {});
    }
  }

  Future<void> _exportCurrentToPublicGallery() async {
    if (_currentFiles.isEmpty) return;
    final vaultFile = _currentFiles[_currentIndex];
    try {
      final secSettings = widget.vaultService.securitySettingsService;
      if (secSettings != null) secSettings.isIntentionalBackground = true;

      await widget.vaultService.exportToGallery(
        vaultFile: vaultFile,
        password: widget.masterPassword,
      );

      if (secSettings != null) secSettings.isIntentionalBackground = false;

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
                  : 'Failed to export: $e',
            ),
          ),
        );
      }
    }
  }

  Future<void> _moveCurrentToTrash() async {
    if (_currentFiles.isEmpty) return;
    final vaultFile = _currentFiles[_currentIndex];

    final fileToWipe = _decryptedCache.remove(_currentIndex);
    if (fileToWipe != null) {
      await widget.vaultService.secureCleanup(fileToWipe);
    }

    await widget.vaultService.softDeleteFile(vaultFile);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Moved to Recycle Bin')),
      );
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
          _loadSingleFile(index);
        },
        itemCount: _currentFiles.length,
        itemBuilder: (context, index) {
          final file = _currentFiles[index];
          final tempFile = _decryptedCache[index];
          final isLoading = _loadingIndices.contains(index);

          return _FileViewerItem(
            key: ValueKey(file.encryptedFileName),
            vaultFile: file,
            tempFile: tempFile,
            isLoading: isLoading,
            vaultService: widget.vaultService,
            masterPassword: widget.masterPassword,
          );
        },
      ),
    );
  }
}

class _FileViewerItem extends StatefulWidget {
  final VaultFile vaultFile;
  final File? tempFile;
  final bool isLoading;
  final VaultService vaultService;
  final String masterPassword;

  const _FileViewerItem({
    super.key,
    required this.vaultFile,
    required this.tempFile,
    required this.isLoading,
    required this.vaultService,
    required this.masterPassword,
  });

  @override
  State<_FileViewerItem> createState() => _FileViewerItemState();
}

class _FileViewerItemState extends State<_FileViewerItem> with WidgetsBindingObserver {
  File? _selfDecryptedFile;
  VideoPlayerController? _videoController;
  bool _isVideoInitialized = false;
  bool _isError = false;

  File? get _activeFile => widget.tempFile ?? _selfDecryptedFile;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.tempFile != null) {
      if (widget.vaultFile.category == VaultFileCategory.video) {
        _initVideoPlayer();
      }
    } else {
      _decryptSelf();
    }
  }

  Future<void> _decryptSelf() async {
    try {
      final temp = await widget.vaultService.decryptForViewing(
        vaultFile: widget.vaultFile,
        password: widget.masterPassword,
      );
      if (mounted) {
        setState(() {
          _selfDecryptedFile = temp;
        });
        if (widget.vaultFile.category == VaultFileCategory.video) {
          _initVideoPlayer();
        }
      } else {
        await widget.vaultService.secureCleanup(temp);
      }
    } catch (_) {
      if (mounted) setState(() => _isError = true);
    }
  }

  @override
  void didUpdateWidget(_FileViewerItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    final active = _activeFile;
    if (active != null && _videoController == null && widget.vaultFile.category == VaultFileCategory.video) {
      _initVideoPlayer();
    }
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
    if (active == null) return;
    _videoController = VideoPlayerController.file(active);
    await _videoController!.initialize();
    if (mounted) {
      setState(() => _isVideoInitialized = true);
      _videoController!.play();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _videoController?.dispose();
    _videoController = null;
    if (_selfDecryptedFile != null) {
      final fileToClean = _selfDecryptedFile!;
      _selfDecryptedFile = null;
      Future.delayed(const Duration(milliseconds: 50), () async {
        await widget.vaultService.secureCleanup(fileToClean);
      });
    }
    super.dispose();
  }

  Future<void> _openWithSystemApp() async {
    final active = _activeFile;
    if (active == null) return;
    try {
      final secSettings = widget.vaultService.securitySettingsService;
      if (secSettings != null) secSettings.isIntentionalBackground = true;

      await OpenFilex.open(active.path);

      if (secSettings != null) secSettings.isIntentionalBackground = false;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error opening file: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = _activeFile;

    if (_isError) {
      return const Center(
        child: Text('Failed to decrypt file', style: TextStyle(color: Colors.redAccent)),
      );
    }

    if (active == null) {
      return const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)));
    }

    final category = widget.vaultFile.category;

    if (category == VaultFileCategory.image) {
      return InteractiveViewer(
        child: Center(
          child: Image.file(
            active,
            gaplessPlayback: true,
            fit: BoxFit.contain,
          ),
        ),
      );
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
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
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
              label: const Text('Open / Preview File'),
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
