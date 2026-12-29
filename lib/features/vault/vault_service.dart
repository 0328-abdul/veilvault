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

import '../settings/security_settings_service.dart';

class VaultService {
  final FileEncryptor _encryptor;
  final VaultRepository _repository;
  final SecuritySettingsService? securitySettingsService;
  static const _securityChannel = MethodChannel('com.example.veilvault/security');

  VaultService(this._encryptor, this._repository, {this.securitySettingsService});

  Future<Directory> createImportDirectory() async =>
      Directory(await _repository.tempDecryptedDirectoryPath).createTemp('import-');

  Future<VaultFile> encryptAndStoreFile({
    required File inputFile,
    required String password,
    bool deleteOriginal = false,
    void Function()? onOriginalRetained,
    String? contentUri,
    int? folderId,
  }) async {
    if (rotation.busy) throw StateError('Password change in progress');
    final encryptedFile = await _repository.createEmptyEncryptedFile();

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
      final originalName = p.basename(inputFile.path);

      await _encryptor.encryptFile(
        inputFile: inputFile,
        outputFile: encryptedFile,
        password: password,
      );

      final size = await encryptedFile.length();
      final ext = p.extension(originalName).toLowerCase();
      final isVideo = ['.mp4', '.mov', '.avi', '.mkv', '.flv', '.wmv', '.3gp', '.webm'].contains(ext);

      if (deleteOriginal) {
        await _encryptor.decryptFile(encryptedFile: encryptedFile, password: password);
      }
      final vaultFile = await _repository.saveEncryptedMetadata(
        originalName: originalName,
        encryptedFileName: p.basename(encryptedFile.path),
        size: size,
        isVideo: isVideo,
        folderId: folderId,
      );

      committed = true;
      if (deleteOriginal) {
        bool removed = false;
        if (contentUri != null && contentUri.startsWith('content://')) {
          try {
            removed = await _securityChannel.invokeMethod<bool>('deleteFromGallery', {
              'contentUri': contentUri, 'fileSize': inputSize,
            }) ?? false;
          } catch (_) {
            removed = false;
          }
        }
        if (!removed) onOriginalRetained?.call();
      }

      return vaultFile;
    } catch (e) {
      if (!committed && await encryptedFile.exists()) {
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
      final folderFiles = await _repository.database.getAllFilesByFolderRecursive(folder.id!);
      final names = folderFiles.map((file) => file.encryptedFileName).toSet();
      for (final item in await driveService.listEncryptedBackups()) {
        if (names.contains(item.name) && item.id != null) {
          await driveService.deleteBackup(item.id!);
        }
      }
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

    try {
      await driveService.downloadEncryptedFile(
        fileId: driveFileId,
        destinationFile: encryptedFile,
      );

      await _encryptor.decryptFile(encryptedFile: encryptedFile, password: password);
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
    final tempFile = File(p.join(tempDirPath, '${const Uuid().v4()}${p.extension(p.basename(vaultFile.originalName))}'));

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
