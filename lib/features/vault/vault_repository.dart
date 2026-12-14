import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../models/vault_file.dart';
import '../../models/vault_folder.dart';
import 'vault_db.dart';

class VaultRepository {
  final VaultDatabase _db;
  final Uuid _uuid = const Uuid();

  VaultRepository({VaultDatabase? db}) : _db = db ?? VaultDatabase.instance;

  Future<String> get vaultDirectoryPath async {
    final dir = await getApplicationDocumentsDirectory();
    final vaultDir = Directory(p.join(dir.path, 'encrypted_vault'));
    if (!await vaultDir.exists()) {
      await vaultDir.create(recursive: true);
    }
    return vaultDir.path;
  }

  Future<String> get tempDecryptedDirectoryPath async {
    final dir = await getTemporaryDirectory();
    final tempDir = Directory(p.join(dir.path, 'vault_temp'));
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

    return await _db.create(file);
  }

  // --- Folder Operations ---

  Future<VaultFolder> createFolder(String name, {int? parentId}) async {
    final folder = VaultFolder(
      name: name,
      parentId: parentId,
      createdAt: DateTime.now(),
    );
    return await _db.createFolder(folder);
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

  Future<void> deleteFolderPermanently(VaultFolder folder) async {
    if (folder.id != null) {
      final files = await _db.getAllFilesByFolderRecursive(folder.id!);
      for (var f in files) {
        await deleteFilePermanently(f);
      }
      await _db.deleteFolderPermanently(folder.id!);
    }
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

  Future<void> replaceDatabaseWithFile(File newDbFile) async {
    final dbPath = await _db.getDbPath();
    await _db.close();

    final currentDbFile = File(dbPath);
    final walFile = File('$dbPath-wal');
    final shmFile = File('$dbPath-shm');

    if (await currentDbFile.exists()) {
      try {
        await currentDbFile.delete();
      } catch (_) {}
    }
    if (await walFile.exists()) {
      try {
        await walFile.delete();
      } catch (_) {}
    }
    if (await shmFile.exists()) {
      try {
        await shmFile.delete();
      } catch (_) {}
    }

    await newDbFile.copy(dbPath);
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
      try {
        await localFile.delete();
      } catch (_) {}
    }

    final tempPath = await tempDecryptedDirectoryPath;
    final tempFile = File(p.join(tempPath, 'temp_${vaultFile.originalName}'));
    if (await tempFile.exists()) {
      await secureDeleteTempFile(tempFile);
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
        final files = tempDir.listSync();
        for (var file in files) {
          if (file is File) {
            fileCount++;
            totalBytes += file.lengthSync();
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
        final files = tempDir.listSync();
        for (var file in files) {
          if (file is File) {
            await secureDeleteTempFile(file);
          }
        }
      } catch (_) {}
    }
  }

  Future<void> secureDeleteTempFile(File tempFile) async {
    if (await tempFile.exists()) {
      try {
        final randAccess = await tempFile.open(mode: FileMode.write);
        await randAccess.writeFrom(List.filled(1024, 0));
        await randAccess.close();
      } catch (_) {}
      try {
        await tempFile.delete();
      } catch (_) {}
    }
  }

  Future<File?> getDatabaseFile() async {
    return await _db.getDatabaseFile();
  }
}
