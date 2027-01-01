import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../models/vault_file.dart';
import '../../models/vault_folder.dart';
import 'vault_db.dart';
import 'cache_maintenance.dart';

class VaultRepository {
  final VaultDatabase _db;
  VaultDatabase get database => _db;
  final Uuid _uuid = const Uuid();

  VaultRepository({VaultDatabase? db}) : _db = db ?? VaultDatabase.instance;

  Directory? _documents;
  Directory? _temporary;

  Future<String> get vaultDirectoryPath async {
    final dir = _documents ??= await getApplicationDocumentsDirectory();
    final vaultDir = Directory(p.join(dir.path, 'encrypted_vault${_db.space}'));
    if (!await vaultDir.exists()) {
      await vaultDir.create(recursive: true);
    }
    return vaultDir.path;
  }

  Future<String> get tempDecryptedDirectoryPath async {
    final dir = _temporary ??= await getTemporaryDirectory();
    final tempDir = Directory(p.join(dir.path, 'vault_temp${_db.space}'));
    if (!await tempDir.exists()) {
      await tempDir.create(recursive: true);
    }
    return tempDir.path;
  }

  Future<File> createEmptyEncryptedFile() async {
    final vaultPath = await vaultDirectoryPath;
    final filename = '${_uuid.v4()}.enc';
    return File(p.join(vaultPath, filename));
  }

  Future<VaultFile> saveEncryptedMetadata({
    required String originalName,
    required String encryptedFileName,
    required int size,
    required bool isVideo,
    String? checkpoint,
    int? folderId,
  }) async {
    final file = VaultFile(
      originalName: originalName,
      encryptedFileName: encryptedFileName,
      size: size,
      isVideo: isVideo,
      createdAt: DateTime.now(),
      isSyncedToCloud: false,
      isDeleted: false,
      folderId: folderId,
    );

    return await _db.create(file, checkpoint: checkpoint);
  }

  // --- Folder Operations ---

  Future<VaultFolder> createFolder(String name, {int? parentId, String? checkpoint}) async {
    final folder = VaultFolder(
      name: name,
      parentId: parentId,
      createdAt: DateTime.now(),
    );
    return await _db.createFolder(folder, checkpoint: checkpoint);
  }

  Future<List<VaultFolder>> getFolders({int? parentId}) async {
    return await _db.readActiveFolders(parentId: parentId);
  }

  Future<List<VaultFolder>> getTrashFolders() async {
    return await _db.readTrashFolders();
  }

  Future<void> renameFolder(int id, String newName) async {
    await _db.renameFolder(id, newName);
  }

  Future<void> deleteFolder(int id) async {
    await _db.softDeleteFolder(id);
  }

  Future<void> restoreFolderFromTrash(VaultFolder folder) async {
    if (folder.id != null) {
      await _db.restoreFolderFromTrash(folder.id!);
    }
  }

  Future<List<String>> deleteFolderPermanently(VaultFolder folder) async {
    if (folder.id == null) return [];
    final names = await _db.deleteFolderPermanently(folder.id!);
    final root = await vaultDirectoryPath;
    final db = await _db.database;
    final cleared = db.batch();
    for (final name in names) {
      if (p.basename(name) != name || !name.endsWith('.enc')) continue;
      try {
        for (final path in [p.join(root, name), p.join(root, 'thumbs', name)]) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
        cleared.delete('rotation_cleanup', where: 'name = ?', whereArgs: [name]);
      } on FileSystemException {
        // Retain the cleanup record for startup.
      }
    }
    if (cleared.length > 0) await cleared.commit(noResult: true);
    return names;
  }

  Future<void> moveFileToFolder(int fileId, int? folderId) async {
    await _db.moveFileToFolder(fileId, folderId);
  }

  Future<List<VaultFile>> getFilesByFolder({int? folderId}) async {
    return await _db.readActiveFiles(folderId: folderId);
  }

  Future<List<VaultFile>> getAllActiveFiles() async {
    return await _db.readAllActiveFiles();
  }

  Future<List<VaultFile>> getAllFiles() async {
    return await _db.readActiveFiles();
  }

  Future<List<VaultFile>> getTrashFiles() async {
    return await _db.readTrashFiles();
  }

  Future<void> autoPurgeOldTrash({Duration maxAge = const Duration(days: 30)}) async {
    final oldFiles = await _db.readOldTrashFiles(maxAge);
    for (var file in oldFiles) {
      await deleteFilePermanently(file);
    }
    await _db.autoPurgeOldFolders(maxAge);
  }


  Future<void> softDeleteFile(VaultFile vaultFile) async {
    if (vaultFile.id != null) {
      await _db.softDelete(vaultFile.id!);
    }
  }

  Future<void> restoreFromTrash(VaultFile vaultFile) async {
    if (vaultFile.id != null) {
      await _db.restoreFromTrash(vaultFile.id!);
    }
  }

  Future<File?> getLocalEncryptedFile(VaultFile vaultFile) async {
    final vaultPath = await vaultDirectoryPath;
    final file = File(p.join(vaultPath, vaultFile.encryptedFileName));

    if (await file.exists()) {
      return file;
    }
    return null;
  }

  Future<void> deleteFilePermanently(VaultFile vaultFile) async {
    final localFile = await getLocalEncryptedFile(vaultFile);
    if (localFile != null && await localFile.exists()) {
      final thumb = File(p.join(localFile.parent.path, 'thumbs', vaultFile.encryptedFileName));
      if (await thumb.exists()) await thumb.delete();
      await localFile.delete();
    }


    if (vaultFile.id != null) {
      await _db.deletePermanently(vaultFile.id!);
    }
  }

  Future<void> emptyAllTrashPermanently() async {
    final trashFolders = await getTrashFolders();
    for (var folder in trashFolders) {
      await deleteFolderPermanently(folder);
    }

    final trashFiles = await getTrashFiles();
    for (var file in trashFiles) {
      await deleteFilePermanently(file);
    }
  }

  Future<Map<String, dynamic>> getDecryptedCacheStats() async {
    final tempPath = await tempDecryptedDirectoryPath;
    final tempDir = Directory(tempPath);
    int fileCount = 0;
    int totalBytes = 0;

    if (await tempDir.exists()) {
      try {
        await for (final file in tempDir.list(recursive: true, followLinks: false)) {
          if (file is File) {
            try {
              totalBytes += await file.length();
              fileCount++;
            } on FileSystemException {
              // The operation finished while its files were being counted.
            }
          }
        }
      } catch (_) {}
    }

    return {
      'count': fileCount,
      'bytes': totalBytes,
    };
  }

  Future<void> wipeAllTempDecryptedFiles() async {
    final tempPath = await tempDecryptedDirectoryPath;
    final tempDir = Directory(tempPath);
    if (await tempDir.exists()) {
      try {
        await for (final file in tempDir.list(followLinks: false)) {
          await CacheMaintenance.bestEffort(() async {
            if (file is File) {
              await secureDeleteTempFile(file);
            } else if (file is Directory) {
              await file.delete(recursive: true);
            }
          });
        }
      } catch (_) {}
    }
  }

  Future<void> secureDeleteTempFile(File tempFile) =>
      CacheMaintenance.releaseScratch(tempFile);

  Future<File?> getDatabaseFile() async {
    return await _db.getDatabaseFile();
  }
}
