import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../models/vault_file.dart';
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
  }) async {
    final file = VaultFile(
      originalName: originalName,
      encryptedFileName: encryptedFileName,
      size: size,
      isVideo: isVideo,
      createdAt: DateTime.now(),
      isSyncedToCloud: false,
      isDeleted: false,
    );

    return await _db.create(file);
  }

  Future<List<VaultFile>> getAllFiles() async {
    return await _db.readActiveFiles();
  }

  Future<List<VaultFile>> getTrashFiles() async {
    return await _db.readTrashFiles();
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
    // 1. Delete local encrypted file if it exists
    final localFile = await getLocalEncryptedFile(vaultFile);
    if (localFile != null && await localFile.exists()) {
      await localFile.delete();
    }

    // 2. Delete metadata from SQLite DB
    if (vaultFile.id != null) {
      await _db.deletePermanently(vaultFile.id!);
    }
  }

  Future<void> secureDeleteTempFile(File tempFile) async {
    if (await tempFile.exists()) {
      final randAccess = await tempFile.open(mode: FileMode.write);
      await randAccess.writeFrom(List.filled(1024, 0));
      await randAccess.close();
      await tempFile.delete();
    }
  }
}
