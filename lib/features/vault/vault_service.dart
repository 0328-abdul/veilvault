import 'dart:io';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import 'package:googleapis/drive/v3.dart' as drive;
import '../../models/vault_file.dart';
import '../../models/vault_folder.dart';
import '../cloud_sync/drive_service.dart';
import '../cryptography/file_encryptor.dart';
import 'vault_repository.dart';

import '../settings/security_settings_service.dart';

class VaultService {
  final FileEncryptor _encryptor;
  final VaultRepository _repository;
  final SecuritySettingsService? securitySettingsService;
  static const _securityChannel = MethodChannel('com.example.veilvault/security');

  VaultService(this._encryptor, this._repository, {this.securitySettingsService});

  Future<VaultFile> encryptAndStoreFile({
    required File inputFile,
    required String password,
    bool deleteOriginal = false,
    String? contentUri,
    int? folderId,
  }) async {
    final encryptedFile = await _repository.createEmptyEncryptedFile();

    try {
      final inputSize = await inputFile.length();
      final originalName = p.basename(inputFile.path);

      await _encryptor.encryptFile(
        inputFile: inputFile,
        outputFile: encryptedFile,
        password: password,
      );

      final size = await encryptedFile.length();
      final ext = p.extension(originalName).toLowerCase();
      final isVideo = ['.mp4', '.mov', '.avi', '.mkv', '.flv', '.wmv', '.3gp', '.webm'].contains(ext);

      final vaultFile = await _repository.saveEncryptedMetadata(
        originalName: originalName,
        encryptedFileName: p.basename(encryptedFile.path),
        size: size,
        isVideo: isVideo,
        folderId: folderId,
      );

      if (deleteOriginal) {
        try {
          if (await inputFile.exists()) {
            await inputFile.delete();
          }
        } catch (_) {}

        try {
          await _securityChannel.invokeMethod('deleteFromGallery', {
            'contentUri': contentUri,
            'fileName': originalName,
            'fileSize': inputSize,
          });
        } catch (_) {}
      }

      return vaultFile;
    } catch (e) {
      if (await encryptedFile.exists()) {
        await encryptedFile.delete();
      }
      rethrow;
    }
  }

  // --- Folder Management Methods ---

  Future<VaultFolder> createFolder(String name, {int? parentId}) async {
    return await _repository.createFolder(name, parentId: parentId);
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
    if (folder.id != null && driveService != null && driveService.isSignedIn) {
      try {
        final trashFiles = await _repository.getTrashFiles();
        final folderFiles = trashFiles.where((f) => f.folderId == folder.id).toList();
        for (var f in folderFiles) {
          await _tryDeleteCloudBackup(f, driveService);
        }
      } catch (_) {}
    }
    await _repository.deleteFolderPermanently(folder);
  }

  Future<void> moveFilesToFolder(List<int> fileIds, int? targetFolderId) async {
    for (var id in fileIds) {
      await _repository.moveFileToFolder(id, targetFolderId);
    }
  }

  Future<List<VaultFile>> getFilesByFolder({int? folderId}) async {
    return await _repository.getFilesByFolder(folderId: folderId);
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

        String exportName = vaultFile.originalName;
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

  Future<void> restoreFullVaultFromCloud({
    required DriveService driveService,
    void Function(int processed, int total, String statusText)? onProgress,
  }) async {
    final tempDirPath = await _repository.tempDecryptedDirectoryPath;
    final tempDbFile = File(p.join(tempDirPath, 'temp_vault.db'));

    try {
      onProgress?.call(0, 1, 'Downloading vault database metadata...');

      try {
        await driveService.restoreDatabaseBackup(tempDbFile);
        await _repository.replaceDatabaseWithFile(tempDbFile);
      } catch (_) {}

      onProgress?.call(0, 1, 'Listing files from Google Drive...');
      final restoredFiles = await _repository.getAllActiveFiles();
      final cloudFiles = await driveService.listEncryptedBackups();

      final Set<String> knownEncryptedNames = restoredFiles.map((f) => f.encryptedFileName).toSet();
      int processedCount = 0;
      int downloadedCount = 0;

      // Identify orphaned .enc blobs on Google Drive (blobs not listed in vault.db)
      final orphanedDriveFiles = cloudFiles.where((f) {
        final name = (f.name ?? '').trim();
        return name != 'vault.db' && !knownEncryptedNames.contains(name);
      }).toList();

      final totalItemsToProcess = restoredFiles.length + orphanedDriveFiles.length;
      const int batchSize = 4;

      // Phase 1: Download files defined in vault.db
      for (int i = 0; i < restoredFiles.length; i += batchSize) {
        final end = (i + batchSize < restoredFiles.length) ? i + batchSize : restoredFiles.length;
        final batch = restoredFiles.sublist(i, end);

        await Future.wait(batch.map((vaultFile) async {
          bool wasDownloaded = false;
          try {
            final localEncrypted = await _repository.getLocalEncryptedFile(vaultFile);
            if (localEncrypted == null || !await localEncrypted.exists()) {
              final matchingDriveFiles = cloudFiles.where((f) => f.name == vaultFile.encryptedFileName).toList();
              
              if (matchingDriveFiles.isNotEmpty) {
                matchingDriveFiles.sort((a, b) => (b.createdTime ?? DateTime.now()).compareTo(a.createdTime ?? DateTime.now()));
                final driveFile = matchingDriveFiles.first;

                if (driveFile.id != null) {
                  final vaultPath = await _repository.vaultDirectoryPath;
                  final destFile = File(p.join(vaultPath, vaultFile.encryptedFileName));
                  
                  await driveService.downloadEncryptedFile(
                    fileId: driveFile.id!,
                    destinationFile: destFile,
                  );
                  wasDownloaded = true;
                }
              }
            }
          } catch (_) {}
          
          processedCount++;
          if (wasDownloaded) downloadedCount++;
          
          onProgress?.call(
            processedCount,
            totalItemsToProcess == 0 ? 1 : totalItemsToProcess,
            totalItemsToProcess == 0
                ? 'Database restored! No missing files to download.'
                : 'Processed $processedCount of $totalItemsToProcess | Downloaded $downloadedCount',
          );
        }));
      }

      // Phase 2: Auto-adopt & restore orphaned .enc blobs on Google Drive
      for (int i = 0; i < orphanedDriveFiles.length; i += batchSize) {
        final end = (i + batchSize < orphanedDriveFiles.length) ? i + batchSize : orphanedDriveFiles.length;
        final batch = orphanedDriveFiles.sublist(i, end);

        await Future.wait(batch.map((orphanedFile) async {
          if (orphanedFile.id != null && orphanedFile.name != null) {
            try {
              final newEncrypted = await _repository.createEmptyEncryptedFile();
              await driveService.downloadEncryptedFile(
                fileId: orphanedFile.id!,
                destinationFile: newEncrypted,
              );

              final size = await newEncrypted.length();
              final ext = p.extension(orphanedFile.name!).toLowerCase();
              final isVideo = ['.mp4', '.mov', '.avi', '.mkv', '.flv', '.wmv', '.3gp', '.webm'].contains(ext);

              await _repository.saveEncryptedMetadata(
                originalName: orphanedFile.name!,
                encryptedFileName: p.basename(newEncrypted.path),
                size: size,
                isVideo: isVideo,
              );
              downloadedCount++;
            } catch (_) {}
          }
          processedCount++;
          onProgress?.call(
            processedCount,
            totalItemsToProcess == 0 ? 1 : totalItemsToProcess,
            'Adopting orphaned blobs... Processed $processedCount of $totalItemsToProcess | Downloaded $downloadedCount',
          );
        }));
      }
    } finally {
      if (await tempDbFile.exists()) {
        try {
          await tempDbFile.delete();
        } catch (_) {}
      }
    }
  }

  Future<VaultFile> restoreEncryptedBackup({
    required String driveFileId,
    required String fileName,
    required DriveService driveService,
  }) async {
    final encryptedFile = await _repository.createEmptyEncryptedFile();

    try {
      await driveService.downloadEncryptedFile(
        fileId: driveFileId,
        destinationFile: encryptedFile,
      );

      final size = await encryptedFile.length();
      final ext = p.extension(fileName).toLowerCase();
      final isVideo = ['.mp4', '.mov', '.avi', '.mkv', '.flv', '.wmv', '.3gp', '.webm'].contains(ext);

      return await _repository.saveEncryptedMetadata(
        originalName: fileName,
        encryptedFileName: p.basename(encryptedFile.path),
        size: size,
        isVideo: isVideo,
      );
    } catch (e) {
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
    final tempFile = File(p.join(tempDirPath, 'temp_${vaultFile.originalName}'));

    await _encryptor.decryptFile(
      encryptedFile: localEncryptedFile,
      outputFile: tempFile,
      password: password,
    );

    return tempFile;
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
      try {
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
      } catch (_) {}
    }
    await _repository.restoreFromTrash(vaultFile);
  }

  Future<void> _tryDeleteCloudBackup(VaultFile vaultFile, DriveService? driveService) async {
    if (driveService != null && driveService.isSignedIn) {
      try {
        final cloudFiles = await driveService.listEncryptedBackups();
        final driveFile = cloudFiles.firstWhere(
          (f) => f.name == vaultFile.encryptedFileName,
          orElse: () => drive.File(),
        );
        if (driveFile.id != null) {
          await driveService.deleteBackup(driveFile.id!);
        }
      } catch (_) {}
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
