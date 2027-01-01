import 'dart:io';
import 'package:uuid/uuid.dart';
import '../cloud_sync/backup_controller.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import 'package:googleapis/drive/v3.dart' as drive;
import '../../models/vault_file.dart';
import '../../models/vault_folder.dart';
import '../cloud_sync/drive_service.dart';
import '../cryptography/file_encryptor.dart';
import 'vault_repository.dart';
import 'password_rotation.dart';
import 'gallery_controller.dart';
import 'legacy_archive.dart';

import '../settings/security_settings_service.dart';

class VaultService {
  final FileEncryptor _encryptor;
  final VaultRepository _repository;
  final SecuritySettingsService? securitySettingsService;
  static const _securityChannel = MethodChannel('com.example.veilvault/security');

  VaultService(this._encryptor, this._repository, {this.securitySettingsService});

  Future<LegacyArchive?> legacyArchive() =>
      LegacyArchive.locate(_repository.database, _encryptor);

  Future<Directory> createImportDirectory() async =>
      Directory(await _repository.tempDecryptedDirectoryPath).createTemp('import-');

  Future<VaultFile> encryptAndStoreFile({
    required File inputFile,
    required String password,
    bool deleteOriginal = false,
    String? displayName,
    String? checkpoint,
    void Function(File)? onWriting,
    ImportTimings? timings,
    String? sourceDigest,
    void Function(int size)? verifiedMove,
    bool Function()? cancelled,
    void Function()? onOriginalRetained,
    String? contentUri,
    int? folderId,
  }) async {
    final watch = timings == null ? null : (Stopwatch()..start());
    if (rotation.busy) throw StateError('Password change in progress');
    final encryptedFile = await _repository.createEmptyEncryptedFile();
    final staged = File(p.join(await _repository.tempDecryptedDirectoryPath,
        '${p.basename(encryptedFile.path)}.writing'));
    bool committed = false;
    try {
      final inputSize = await inputFile.length();
      if (inputSize <= 0) throw const FormatException('Empty input');
      if (Platform.isAndroid) {
        final free = await _securityChannel.invokeMethod<int>('freeSpace');
        if (free != null && free < inputSize + inputSize ~/ 100 + 1048576) {
          throw const FileSystemException('Insufficient free space');
        }
      }
      final originalName = p.basename(displayName ?? inputFile.path);
      if (originalName.isEmpty || originalName == '.' || originalName == '..') {
        throw const FormatException('Invalid file name');
      }

      onWriting?.call(staged);
      timings?.add('setup', watch!.elapsedMicroseconds);
      await _encryptor.encryptFile(
        timings: timings,
        mediaKey: _encryptor.contentKey,
        inputFile: inputFile,
        outputFile: staged,
        password: _encryptor.mediaPassword(password),
        verify: deleteOriginal,
        expectedDigest: deleteOriginal || inputSize < 63 * 1024 ? sourceDigest : null,
      );

      watch?.reset();
      final size = await staged.length();
      final ext = p.extension(originalName).toLowerCase();
      final isVideo = ['.mp4', '.mov', '.avi', '.mkv', '.flv', '.wmv', '.3gp', '.webm'].contains(ext);


      if (cancelled?.call() == true) throw StateError('Import cancelled');
      await _encryptor.publishImport(staged, encryptedFile);
      timings?.add('publish', watch!.elapsedMicroseconds);
      watch?.reset();
      final vaultFile = await _repository.saveEncryptedMetadata(
        originalName: originalName,
        checkpoint: checkpoint,
        encryptedFileName: p.basename(encryptedFile.path),
        size: size,
        isVideo: isVideo,
        folderId: folderId,
      );

      committed = true;
      timings?.add('database', watch!.elapsedMicroseconds);
      if (deleteOriginal && verifiedMove != null && sourceDigest != null) {
        verifiedMove(inputSize);
      } else if (deleteOriginal) {
        bool removed = false;
        if (sourceDigest != null && contentUri != null && contentUri.startsWith('content://')) {
          try {
            removed = await _securityChannel.invokeMethod<bool>('deleteFromGallery', {
              'contentUri': contentUri, 'fileSize': inputSize, 'digest': sourceDigest,
            }) ?? false;
          } catch (_) {
            removed = false;
          }
        }
        if (!removed) onOriginalRetained?.call();
      }

      return vaultFile;
    } catch (e) {
      await secureCleanup(staged);
      if (!committed && await encryptedFile.exists()) {
        await encryptedFile.delete();
      }
      rethrow;
    }
  }

  // --- Folder Management Methods ---

  Future<VaultFolder> createFolder(String name, {int? parentId, String? checkpoint}) async {
    return await _repository.createFolder(name, parentId: parentId, checkpoint: checkpoint);
  }

  Future<List<VaultFolder>> getFolders({int? parentId}) async {
    return await _repository.getFolders(parentId: parentId);
  }

  Future<List<VaultFolder>> getTrashFolders() async {
    return await _repository.getTrashFolders();
  }

  Future<void> renameFolder(int id, String newName) async {
    await _repository.renameFolder(id, newName);
  }

  Future<void> deleteFolder(int id) async {
    await _repository.deleteFolder(id);
  }

  Future<void> restoreFolderFromTrash(VaultFolder folder) async {
    await _repository.restoreFolderFromTrash(folder);
  }

  Future<void> deleteFolderPermanently(VaultFolder folder, {DriveService? driveService}) async {
    final names = (await _repository.deleteFolderPermanently(folder)).toSet();
    if (names.isNotEmpty && driveService != null && driveService.isSignedIn) {
      for (final item in await driveService.listEncryptedBackups()) {
        if (names.contains(item.name) && item.id != null) {
          await driveService.deleteBackup(item.id!);
        }
      }
    }
  }

  Future<void> moveFilesToFolder(List<int> fileIds, int? targetFolderId) =>
      _updateSelected(fileIds, {'folderId': targetFolderId});

  Future<void> trashSelected(List<int> ids) =>
      _updateSelected(ids, {'isDeleted': 1, 'deletedAt': DateTime.now().toIso8601String()});

  Future<void> _updateSelected(List<int> fileIds, Map<String, Object?> fields) async {
    final db = await _repository.database.database;
    await db.transaction((tx) async {
      for (int offset = 0; offset < fileIds.length; offset += 400) {
        final ids = fileIds.sublist(offset, (offset + 400).clamp(0, fileIds.length));
        await tx.update('vault_files', fields,
          where: 'isDeleted = 0 AND id IN (${List.filled(ids.length, '?').join(',')})',
          whereArgs: ids);
      }
    });
  }

  Future<List<VaultFile>> getFilesByFolder({int? folderId}) async {
    return await _repository.getFilesByFolder(folderId: folderId);
  }

  Future<int> activeCount() async {
    final db = await _repository.database.database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS total FROM vault_files WHERE isDeleted = 0');
    return rows.single['total'] as int;
  }

  Stream<List<Map<String, Object?>>> _activePages(List<String> columns) async* {
    final db = await _repository.database.database;
    int? cursor;
    while (true) {
      final page = await db.query('vault_files', columns: ['id', ...columns],
          where: cursor == null ? 'isDeleted = 0' : 'isDeleted = 0 AND id > ?',
          whereArgs: cursor == null ? null : [cursor], orderBy: 'id', limit: 300);
      if (page.isEmpty) return;
      cursor = page.last['id'] as int;
      yield page;
      if (page.length < 300) return;
    }
  }

  Future<Set<String>> activeNames() async {
    final names = <String>{};
    await for (final page in _activePages(['encryptedFileName'])) {
      names.addAll(page.map((row) => row['encryptedFileName'] as String));
    }
    return names;
  }

  Future<LibraryStats> libraryStats() async {
    final result = LibraryStats(backups.health.value);
    await for (final page in _activePages(['originalName', 'encryptedFileName', 'isVideo', 'size'])) {
      for (final row in page) {
        final category = VaultFile.categoryFor(row['originalName'] as String, row['isVideo'] == 1);
        final size = row['size'] as int, name = row['encryptedFileName'] as String;
        result.count++;
        result.total += size;
        result.sizes[category] = (result.sizes[category] ?? 0) + size;
        result.counts[category] = (result.counts[category] ?? 0) + 1;
        if (result.health.failed.contains(name)) {
          result.failed++;
        } else if (!result.health.verified.contains(name)) {
          result.pending++;
        }
      }
    }
    final db = await _repository.database.database;
    final trash = (await db.rawQuery(
        'SELECT COUNT(*) AS items, COALESCE(SUM(size),0) AS bytes FROM vault_files WHERE isDeleted = 1')).single;
    result.trashCount = trash['items'] as int;
    result.trashBytes = trash['bytes'] as int;
    for (final row in await db.query('vault_files', columns: ['originalName', 'size'],
        where: 'isDeleted = 0', orderBy: 'size DESC, id DESC', limit: 5)) {
      result.largest.add((row['originalName'] as String, row['size'] as int));
    }
    return result;
  }

  Future<List<VaultFile>> getAllActiveFiles() async {
    return await _repository.getAllActiveFiles();
  }

  Future<void> autoPurgeOldTrash() async {
    await _repository.autoPurgeOldTrash();
  }

  Future<void> exportToGallery({
    required VaultFile vaultFile,
    required String password,
  }) async {
    if (Platform.isAndroid) {
      final free = await _securityChannel.invokeMethod<int>('freeSpace');
      if (free != null && free < vaultFile.size * 2) {
        throw const FileSystemException('Insufficient free space');
      }
    }
    final tempFile = await decryptForViewing(vaultFile: vaultFile, password: password);
    try {
      if (vaultFile.category == VaultFileCategory.video) {
        await Gal.putVideo(tempFile.path);
      } else if (vaultFile.category == VaultFileCategory.image) {
        await Gal.putImage(tempFile.path);
      } else {
        final downloadsDir = Directory('/storage/emulated/0/Download');
        if (!await downloadsDir.exists()) {
          await downloadsDir.create(recursive: true);
        }

        String exportName = p.basename(vaultFile.originalName);
        File dest = File(p.join(downloadsDir.path, exportName));

        // Duplicate filename safeguard: Append (1), (2) index if file already exists in Downloads
        if (await dest.exists()) {
          final ext = p.extension(exportName);
          final nameWithoutExt = p.basenameWithoutExtension(exportName);
          int counter = 1;
          while (await dest.exists()) {
            exportName = '$nameWithoutExt($counter)$ext';
            dest = File(p.join(downloadsDir.path, exportName));
            counter++;
          }
        }

        await tempFile.copy(dest.path);
      }
    } finally {
      await secureCleanup(tempFile);
    }
  }

  late final gallery = GalleryController(_repository, _encryptor);
  late final rotation = PasswordRotation(_repository, _encryptor);
  late final backups = BackupController(_repository, _encryptor);

  Future<VaultFile> restoreEncryptedBackup({
    required String password,
    required String driveFileId,
    required String fileName,
    required DriveService driveService,
  }) async {
    final encryptedFile = await _repository.createEmptyEncryptedFile();
    final staged = File(p.join(await _repository.tempDecryptedDirectoryPath,
        '${p.basename(encryptedFile.path)}.restoring'));
    try {
      await driveService.downloadEncryptedFile(
        fileId: driveFileId,
        destinationFile: staged,
      );
      await _encryptor.decryptFile(encryptedFile: staged, password: _encryptor.mediaPassword(password));
      final size = await staged.length();
      await staged.rename(encryptedFile.path);
      final ext = p.extension(fileName).toLowerCase();
      final isVideo = ['.mp4', '.mov', '.avi', '.mkv', '.flv', '.wmv', '.3gp', '.webm'].contains(ext);

      return await _repository.saveEncryptedMetadata(
        originalName: fileName,
        encryptedFileName: p.basename(encryptedFile.path),
        size: size,
        isVideo: isVideo,
      );
    } catch (e) {
      await secureCleanup(staged);
      if (await encryptedFile.exists()) {
        await encryptedFile.delete();
      }
      rethrow;
    }
  }

  Future<File?> getEncryptedFile(VaultFile vaultFile) async {
    return await _repository.getLocalEncryptedFile(vaultFile);
  }

  Future<File> decryptForViewing({
    required VaultFile vaultFile,
    required String password,
  }) async {
    final localEncryptedFile = await _repository.getLocalEncryptedFile(vaultFile);

    if (localEncryptedFile == null) {
      throw Exception('File not found on local device. Needs to be downloaded from Cloud.');
    }

    final tempDirPath = await _repository.tempDecryptedDirectoryPath;
    final tempFile = File(p.join(tempDirPath, '${const Uuid().v4()}${p.extension(p.basename(vaultFile.originalName))}'));

    try {
      await _encryptor.decryptFile(
        encryptedFile: localEncryptedFile,
        outputFile: tempFile,
        password: _encryptor.mediaPassword(password),
      );
      return tempFile;
    } catch (_) {
      await secureCleanup(tempFile);
      rethrow;
    }
  }

  Future<void> secureCleanup(File tempFile) async {
    await _repository.secureDeleteTempFile(tempFile);
  }

  Future<Map<String, dynamic>> getDecryptedCacheStats() async {
    return await _repository.getDecryptedCacheStats();
  }

  Future<List<VaultFile>> getLocalGallery() async {
    return await _repository.getAllFiles();
  }

  Future<List<VaultFile>> getTrashGallery() async {
    return await _repository.getTrashFiles();
  }

  Future<void> softDeleteFile(VaultFile vaultFile) async {
    if (vaultFile.id != null) {
      await _repository.softDeleteFile(vaultFile);
    }
  }

  Future<void> restoreFromTrash(VaultFile vaultFile, {DriveService? driveService}) async {
    final localEncrypted = await _repository.getLocalEncryptedFile(vaultFile);
    if ((localEncrypted == null || !await localEncrypted.exists()) && driveService != null && driveService.isSignedIn) {
      {
        final cloudFiles = await driveService.listEncryptedBackups();
        final driveFile = cloudFiles.firstWhere(
          (f) => f.name == vaultFile.encryptedFileName,
          orElse: () => drive.File(),
        );
        if (driveFile.id != null) {
          final vaultPath = await _repository.vaultDirectoryPath;
          final destFile = File(p.join(vaultPath, vaultFile.encryptedFileName));
          
          await driveService.downloadEncryptedFile(
            fileId: driveFile.id!,
            destinationFile: destFile,
          );
        }
      }
    }
    final restored = await _repository.getLocalEncryptedFile(vaultFile);
    if (restored == null || await restored.length() != vaultFile.size) {
      throw StateError('Missing or incomplete file. Item remains in trash.');
    }
    await _repository.restoreFromTrash(vaultFile);
  }

  Future<void> _tryDeleteCloudBackup(VaultFile vaultFile, DriveService? driveService) async {
    if (driveService != null && driveService.isSignedIn) {
      {
        final cloudFiles = await driveService.listEncryptedBackups();
        final driveFile = cloudFiles.firstWhere(
          (f) => f.name == vaultFile.encryptedFileName,
          orElse: () => drive.File(),
        );
        if (driveFile.id != null) {
          await driveService.deleteBackup(driveFile.id!);
        }
      }
    }
  }

  Future<void> deletePermanently(VaultFile vaultFile, {DriveService? driveService}) async {
    await _tryDeleteCloudBackup(vaultFile, driveService);
    await _repository.deleteFilePermanently(vaultFile);
  }

  Future<void> emptyAllTrashPermanently({
    void Function(int processed, int total)? onProgress,
  }) async {
    final trashFiles = await _repository.getTrashFiles();
    final trashFolders = await _repository.getTrashFolders();
    
    final totalItems = trashFiles.length + trashFolders.length;
    int processedCount = 0;
    
    onProgress?.call(0, totalItems == 0 ? 1 : totalItems);

    await _repository.emptyAllTrashPermanently();
    
    processedCount += totalItems;
    onProgress?.call(processedCount, totalItems == 0 ? 1 : totalItems);
  }

  Future<File?> getDatabaseFile() async {
    return await _repository.getDatabaseFile();
  }
}

class LibraryStats {
  LibraryStats(this.health);
  final BackupHealth health;
  final counts = <VaultFileCategory, int>{};
  final sizes = <VaultFileCategory, int>{};
  final largest = <(String, int)>[];
  int trashBytes = 0, trashCount = 0;
  int count = 0, total = 0, failed = 0, pending = 0;
}
