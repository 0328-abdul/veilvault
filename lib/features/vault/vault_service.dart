import 'dart:io';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import '../../models/vault_file.dart';
import '../cloud_sync/drive_service.dart';
import '../cryptography/file_encryptor.dart';
import 'vault_repository.dart';

class VaultService {
  final FileEncryptor _encryptor;
  final VaultRepository _repository;
  static const _securityChannel = MethodChannel('com.example.veilvault/security');

  VaultService(this._encryptor, this._repository);

  /// Takes an unencrypted file, encrypts it, stores it in the local vault,
  /// saves the metadata to SQLite DB, and optionally deletes the original unencrypted file if deleteOriginal is true.
  Future<VaultFile> encryptAndStoreFile({
    required File inputFile,
    required String password,
    bool deleteOriginal = false,
    String? contentUri,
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
      final isVideo = ['.mp4', '.mov', '.avi', '.mkv'].contains(ext);

      final vaultFile = await _repository.saveEncryptedMetadata(
        originalName: originalName,
        encryptedFileName: p.basename(encryptedFile.path),
        size: size,
        isVideo: isVideo,
      );

      // If Move mode was chosen, delete the original unencrypted photo from phone gallery
      if (deleteOriginal) {
        // 1. Delete temp cache file if created by file_picker
        try {
          if (await inputFile.exists()) {
            await inputFile.delete();
          }
        } catch (_) {}

        // 2. Delete original media from Android MediaStore using SAF contentUri / fileName / fileSize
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

  /// Exports/Decrypts a file back to the device's public Gallery (Pictures/Videos).
  Future<void> exportToGallery({
    required VaultFile vaultFile,
    required String password,
  }) async {
    final tempFile = await decryptForViewing(vaultFile: vaultFile, password: password);
    try {
      if (vaultFile.isVideo) {
        await Gal.putVideo(tempFile.path);
      } else {
        await Gal.putImage(tempFile.path);
      }
    } finally {
      await secureCleanup(tempFile);
    }
  }

  /// Downloads an encrypted backup from Google Drive and restores it to local vault storage & SQLite DB.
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
      final isVideo = ['.mp4', '.mov', '.avi', '.mkv'].contains(ext);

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

  Future<List<VaultFile>> getLocalGallery() async {
    return await _repository.getAllFiles();
  }

  Future<List<VaultFile>> getTrashGallery() async {
    return await _repository.getTrashFiles();
  }

  Future<void> softDeleteFile(VaultFile vaultFile) async {
    await _repository.softDeleteFile(vaultFile);
  }

  Future<void> restoreFromTrash(VaultFile vaultFile) async {
    await _repository.restoreFromTrash(vaultFile);
  }

  Future<void> deletePermanently(VaultFile vaultFile) async {
    await _repository.deleteFilePermanently(vaultFile);
  }
}
