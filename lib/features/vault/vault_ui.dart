import 'dart:async';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:gal/gal.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:video_player/video_player.dart';
import 'dart:io';

import '../../models/vault_file.dart';
import 'recycle_bin_ui.dart';
import 'vault_service.dart';

enum VaultMediaTypeFilter { all, photos, videos }

class VaultGalleryScreen extends StatefulWidget {
  final VaultService vaultService;
  final String masterPassword;

  const VaultGalleryScreen({
    super.key,
    required this.vaultService,
    required this.masterPassword,
  });

  @override
  State<VaultGalleryScreen> createState() => VaultGalleryScreenState();
}

class VaultGalleryScreenState extends State<VaultGalleryScreen> {
  List<VaultFile> _files = [];
  final Set<int> _selectedIds = {};
  bool _isLoading = true;
  String _searchQuery = '';
  VaultMediaTypeFilter _mediaFilter = VaultMediaTypeFilter.all;
  bool _isSearching = false;
  bool _isSelectionMode = false;
  StreamSubscription? _intentDataStreamSubscription;

  @override
  void initState() {
    super.initState();
    loadFiles();
    _initSharingIntent();
  }

  void _initSharingIntent() {
    // Listen for shared media while app is open
    _intentDataStreamSubscription = ReceiveSharingIntent.instance.getMediaStream().listen((List<SharedMediaFile> value) {
      if (value.isNotEmpty) {
        _handleSharedMedia(value);
      }
    });

    // Handle shared media when app is launched from closed state
    ReceiveSharingIntent.instance.getInitialMedia().then((List<SharedMediaFile> value) {
      if (value.isNotEmpty) {
        _handleSharedMedia(value);
      }
    });
  }

  Future<void> _handleSharedMedia(List<SharedMediaFile> mediaFiles) async {
    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.share, color: Color(0xFFFFD700)),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Import Shared Media',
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
                'How would you like to import ${mediaFiles.length} shared item(s) into VeilVault?',
                style: const TextStyle(color: Colors.white70),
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
    final files = await widget.vaultService.getLocalGallery();
    if (mounted) {
      setState(() {
        _files = files;
        _isLoading = false;
        _selectedIds.clear();
        _isSelectionMode = false;
      });
    }
  }

  Future<void> _importFiles() async {
    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.drive_file_move_outlined, color: Color(0xFFFFD700)),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Import Mode',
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
                'How would you like to import selected photos/videos into VeilVault?',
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

    if (mode == null) return;

    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.media,
      );

      if (result != null && result.files.isNotEmpty) {
        setState(() => _isLoading = true);
        final isMoveMode = mode == 'move';

        for (PlatformFile platformFile in result.files) {
          if (platformFile.path != null) {
            final file = File(platformFile.path!);
            await widget.vaultService.encryptAndStoreFile(
              inputFile: file,
              password: widget.masterPassword,
              deleteOriginal: isMoveMode,
              contentUri: platformFile.identifier,
            );
          }
        }

        await loadFiles();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error importing files: $e')),
        );
      }
      setState(() => _isLoading = false);
    }
  }

  void _viewFile(VaultFile vaultFile) async {
    if (_isSelectionMode) {
      _toggleSelection(vaultFile.id);
      return;
    }

    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700))),
      );

      final tempFile = await widget.vaultService.decryptForViewing(
        vaultFile: vaultFile,
        password: widget.masterPassword,
      );

      if (mounted) {
        Navigator.of(context).pop();

        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => FileViewerScreen(
            tempFile: tempFile,
            vaultFile: vaultFile,
            vaultService: widget.vaultService,
            masterPassword: widget.masterPassword,
          ),
        ));

        // IMMEDIATE ZERO-CLEANUP
        await widget.vaultService.secureCleanup(tempFile);
        await loadFiles();
      }
    } catch (e) {
      if (mounted) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to decrypt: $e')),
        );
      }
    }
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
      if (_selectedIds.length == filtered.length) {
        _selectedIds.clear();
        _isSelectionMode = false;
      } else {
        _selectedIds.clear();
        for (var file in filtered) {
          if (file.id != null) _selectedIds.add(file.id!);
        }
        _isSelectionMode = true;
      }
    });
  }

  Future<void> _batchMoveToTrash() async {
    for (var file in _files) {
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
      for (var file in _files) {
        if (file.id != null && _selectedIds.contains(file.id)) {
          await widget.vaultService.exportToGallery(
            vaultFile: file,
            password: widget.masterPassword,
          );
          exportedCount++;
        }
      }
    } finally {
      if (mounted) Navigator.pop(context);
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Exported $exportedCount file(s) to phone Gallery')),
      );
    }
    await loadFiles();
  }

  List<VaultFile> get _filteredFiles {
    return _files.where((file) {
      final matchesSearch = file.originalName.toLowerCase().contains(_searchQuery.toLowerCase());
      bool matchesFilter = true;
      if (_mediaFilter == VaultMediaTypeFilter.photos) {
        matchesFilter = !file.isVideo;
      } else if (_mediaFilter == VaultMediaTypeFilter.videos) {
        matchesFilter = file.isVideo;
      }
      return matchesSearch && matchesFilter;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredFiles;
    final isAllSelected = filtered.isNotEmpty && _selectedIds.length == filtered.length;

    return Scaffold(
      appBar: AppBar(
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
                : const Text('My Secure Vault'),
        actions: _isSelectionMode
            ? [
                IconButton(
                  icon: Icon(isAllSelected ? Icons.select_all : Icons.deselect),
                  tooltip: isAllSelected ? 'Deselect All' : 'Select All',
                  onPressed: _toggleSelectAll,
                ),
                IconButton(
                  icon: const Icon(Icons.download_outlined, color: Color(0xFFFFD700)),
                  tooltip: 'Export Selected to Gallery',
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
                  icon: const Icon(Icons.delete_outline, color: Colors.amber),
                  tooltip: 'Recycle Bin',
                  onPressed: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => RecycleBinScreen(vaultService: widget.vaultService),
                      ),
                    );
                    await loadFiles();
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.refresh),
                  onPressed: loadFiles,
                  tooltip: 'Refresh Vault',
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
                  onPressed: _importFiles,
                  tooltip: 'Encrypt Photos/Videos',
                )
              ],
      ),
      body: Column(
        children: [
          // Filter Chips
          Padding(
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
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)))
                : RefreshIndicator(
                    onRefresh: loadFiles,
                    color: const Color(0xFFFFD700),
                    child: filtered.isEmpty
                        ? ListView(
                            children: [
                              const SizedBox(height: 100),
                              Center(
                                child: Text(
                                  _files.isEmpty
                                      ? 'Your vault is empty.\nTap + to encrypt files.'
                                      : 'No matching files found.',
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
                            itemCount: filtered.length,
                            itemBuilder: (context, index) {
                              final file = filtered[index];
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
                                          mainAxisAlignment: MainAxisAlignment.center,
                                          children: [
                                            Icon(
                                              file.isVideo ? Icons.videocam : Icons.image,
                                              color: const Color(0xFFFFD700),
                                              size: 40,
                                            ),
                                            const SizedBox(height: 8),
                                            Padding(
                                              padding: const EdgeInsets.symmetric(horizontal: 4),
                                              child: Text(
                                                file.originalName,
                                                textAlign: TextAlign.center,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(fontSize: 12),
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
          ),
        ],
      ),
    );
  }
}

class FileViewerScreen extends StatefulWidget {
  final File tempFile;
  final VaultFile vaultFile;
  final VaultService vaultService;
  final String masterPassword;

  const FileViewerScreen({
    super.key,
    required this.tempFile,
    required this.vaultFile,
    required this.vaultService,
    required this.masterPassword,
  });

  @override
  State<FileViewerScreen> createState() => _FileViewerScreenState();
}

class _FileViewerScreenState extends State<FileViewerScreen> {
  VideoPlayerController? _videoController;
  bool _isVideoInitialized = false;

  @override
  void initState() {
    super.initState();
    if (widget.vaultFile.isVideo) {
      _initVideoPlayer();
    }
  }

  Future<void> _initVideoPlayer() async {
    _videoController = VideoPlayerController.file(widget.tempFile);
    await _videoController!.initialize();
    setState(() => _isVideoInitialized = true);
    _videoController!.play();
  }

  @override
  void dispose() {
    _videoController?.dispose();
    super.dispose();
  }

  Future<void> _exportToPublicGallery() async {
    try {
      if (widget.vaultFile.isVideo) {
        await Gal.putVideo(widget.tempFile.path);
      } else {
        await Gal.putImage(widget.tempFile.path);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Exported unencrypted file to device Gallery!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to export: $e')),
        );
      }
    }
  }

  Future<void> _moveToTrash() async {
    await widget.vaultService.softDeleteFile(widget.vaultFile);
    if (mounted) {
      Navigator.pop(context); // Close viewer
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Moved to Recycle Bin')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(widget.vaultFile.originalName),
        actions: [
          IconButton(
            icon: const Icon(Icons.download_outlined, color: Color(0xFFFFD700)),
            tooltip: 'Export to Device Gallery',
            onPressed: _exportToPublicGallery,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
            tooltip: 'Move to Trash',
            onPressed: _moveToTrash,
          ),
        ],
      ),
      body: Center(
        child: widget.vaultFile.isVideo
            ? _isVideoInitialized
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
                                _videoController!.value.isPlaying
                                    ? _videoController!.pause()
                                    : _videoController!.play();
                              });
                            },
                          ),
                        ),
                      ],
                    ),
                  )
                : const CircularProgressIndicator(color: Color(0xFFFFD700))
            : Image.file(widget.tempFile),
      ),
    );
  }
}
