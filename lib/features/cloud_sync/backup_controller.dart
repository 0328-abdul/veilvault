import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../models/vault_file.dart';
import '../../models/vault_folder.dart';
import '../cryptography/file_encryptor.dart';
import '../vault/vault_repository.dart';
import 'drive_service.dart';
import 'portable_backup.dart';

class BackupIndex {
  final List<VaultFolder> folders;
  final List<VaultFile> files;
  final Map<String, String> checksums = {};

  BackupIndex(this.folders, this.files) {
    final ids = <int>{};
    for (final folder in folders) {
      if (folder.id == null || !ids.add(folder.id!)) {
        throw const FormatException('Invalid folder ID');
      }
    }
    final names = <String>{};
    for (final file in files) {
      if (!safeName(file.originalName) || !safeName(file.encryptedFileName) ||
          !file.encryptedFileName.endsWith('.enc') || file.size <= 0 ||
          !names.add(file.encryptedFileName) ||
          (file.folderId != null && !ids.contains(file.folderId))) {
        throw const FormatException('Invalid backup entry');
      }
    }
  }

  static bool safeName(String name) => name.isNotEmpty && name != '.' &&
      name != '..' && !name.contains(RegExp(r'[/\\\x00]'));

  static Future<BackupIndex> read(DatabaseExecutor db) async {
    final folders = await db.query('vault_folders', where: 'isDeleted = 0');
    final files = await db.query('vault_files', where: 'isDeleted = 0');
    return BackupIndex(folders.map(VaultFolder.fromMap).toList(),
        files.map(VaultFile.fromMap).toList());
  }

  String encode() => jsonEncode({
    'version': 2,
    'sha256': checksums,
    'folders': folders.map((f) => f.toMap()).toList(),
    'files': files.map((f) => f.toMap()).toList(),
  });

  factory BackupIndex.decode(String data) {
    final map = jsonDecode(data) as Map<String, dynamic>;
    if (map['version'] != 2) throw const FormatException('Unknown backup version');
    final index = BackupIndex(
      (map['folders'] as List).cast<Map<String, dynamic>>().map(VaultFolder.fromMap).toList(),
      (map['files'] as List).cast<Map<String, dynamic>>().map(VaultFile.fromMap).toList(),
    );
    if (map['sha256'] != null) {
      index.checksums.addAll((map['sha256'] as Map).cast<String, String>());
      if (index.checksums.isNotEmpty && index.files.any((file) =>
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(index.checksums[file.encryptedFileName] ?? ''))) {
        throw const FormatException('Incomplete checksum list');
      }
    }
    return index;
  }

  Future<void> merge(Transaction tx) async {
    final existing = (await tx.query('vault_files', columns: ['encryptedFileName']))
        .map((row) => row['encryptedFileName']).toSet();
    final ids = <int, int>{};
    final pending = folders.toList();
    while (pending.isNotEmpty) {
      final ready = pending.where((f) => f.parentId == null || ids.containsKey(f.parentId)).toList();
      if (ready.isEmpty) throw const FormatException('Invalid folder hierarchy');
      for (final folder in ready) {
        final parent = ids[folder.parentId];
        final matches = await tx.query('vault_folders',
            where: parent == null ? 'name = ? AND parentId IS NULL AND isDeleted = 0'
                : 'name = ? AND parentId = ? AND isDeleted = 0',
            whereArgs: [folder.name, if (parent != null) parent], limit: 1);
        ids[folder.id!] = matches.isEmpty
            ? await tx.insert('vault_folders', folder.toMap()..remove('id')..['parentId'] = parent)
            : matches.first['id'] as int;
        pending.remove(folder);
      }
    }
    for (final file in files) {
      if (existing.add(file.encryptedFileName)) {
        await tx.insert('vault_files', file.toMap()..remove('id')..['folderId'] = ids[file.folderId]);
      }
    }
  }
}

class BackupController {
  final VaultRepository repo;
  final FileEncryptor cipher;
  BackupController(this.repo, this.cipher);

  bool _busy = false;
  bool _cancelled = false;
  Completer<void>? _resume;
  bool get paused => _resume != null;
  bool get busy => _busy;

  void togglePause() {
    if (_resume == null) {
      _resume = Completer<void>();
    } else {
      _resume!.complete();
      _resume = null;
    }
  }

  void cancel() {
    _cancelled = true;
    if (paused) togglePause();
  }

  Future<void> _run(Future<void> Function(Directory) work) async {
    if (_busy) throw StateError('Backup or restore already in progress');
    _busy = true;
    _cancelled = false;
    try {
      final dir = await Directory(await repo.tempDecryptedDirectoryPath).createTemp('sync-');
      try {
        await work(dir);
      } finally {
        await dir.delete(recursive: true);
      }
    } finally {
      if (paused) togglePause();
      _busy = false;
    }
  }

  Future<String> _digest(File f) async => (await sha256.bind(f.openRead()).first).toString();

  static List<drive.File> indexes(List<drive.File> cloud) =>
      cloud.where((item) => DriveService.isIndex(item.name)).toList()
        ..sort((a, b) {
          if (a.name != b.name) return a.name == DriveService.indexName ? -1 : 1;
          return (b.modifiedTime ?? b.createdTime)!.compareTo((a.modifiedTime ?? a.createdTime)!);
        });

  Future<void> sync(DriveService driveService, String password, {
    required bool Function() cancelled,
    required void Function(int, int, int) progress,
  }) => _run((dir) async {
    final db = await repo.database.database;
    final index = await db.transaction(BackupIndex.read);
    final initial = index.encode();
    if (index.files.isEmpty) throw StateError('No active files');
    final cloud = await driveService.listEncryptedBackups();
    final remote = {for (final item in cloud) item.name: item};
    int uploaded = 0, skipped = 0;
    for (final file in index.files) {
      if (paused) await _resume!.future;
      if (_cancelled || cancelled()) throw StateError('Backup cancelled');
      final local = await repo.getLocalEncryptedFile(file);
      if (local == null || await local.length() != file.size) {
        throw StateError('Missing or incomplete file. Previous backup retained.');
      }
      final hash = await _digest(local);
      index.checksums[file.encryptedFileName] = hash;
      final previous = remote[file.encryptedFileName];
      if (previous?.sha256Checksum == hash) {
        skipped++;
      } else {
        await cipher.decryptFile(encryptedFile: local, password: password);
        final sent = await driveService.uploadEncryptedFile(local, replaceId: previous?.id);
        if (sent.sha256Checksum != hash) throw StateError('Drive verification failed');
        uploaded++;
      }
      await repo.database.recordSync(file.encryptedFileName,
          previous?.sha256Checksum == hash ? 'Verified on Drive' : 'Uploaded to Drive');
      progress(uploaded, skipped, index.files.length);
    }
    final plain = File(p.join(dir.path, 'index.json'));
    final encrypted = File(p.join(dir.path, 'index.enc'));
    await plain.writeAsString(index.encode(), flush: true);
    await cipher.encryptFile(inputFile: plain, outputFile: encrypted, password: password);
    await plain.delete();
    final current = await driveService.listEncryptedBackups();
    final available = {for (final item in current) item.name: item};
    if (index.files.any((file) => available[file.encryptedFileName]?.size != file.size.toString() ||
            available[file.encryptedFileName]?.sha256Checksum != index.checksums[file.encryptedFileName]) ||
        indexes(current).firstOrNull?.id != indexes(cloud).firstOrNull?.id ||
        (await db.transaction(BackupIndex.read)).encode() != initial) {
      throw StateError('Vault or Drive changed during backup. Please retry.');
    }
    if (paused) await _resume!.future;
    if (_cancelled || cancelled()) throw StateError('Backup cancelled');
    final sent = await driveService.uploadEncryptedFile(encrypted, name: DriveService.indexName);
    if (sent.sha256Checksum != await _digest(encrypted)) {
      if (sent.id != null) await driveService.deleteBackup(sent.id!);
      throw StateError('Index verification failed');
    }
  });

  Future<void> prepareSnapshot(String password, bool Function() cancelled,
      Future<void> Function(Map<String, File>) consume) => _run((dir) async {
    final db = await repo.database.database;
    final index = await db.transaction(BackupIndex.read);
    final initial = index.encode();
    if (index.files.isEmpty) throw StateError('No files to export');
    final entries = <String, File>{};
    for (final file in index.files) {
      if (_cancelled || cancelled()) throw StateError('Cancelled');
      final local = await repo.getLocalEncryptedFile(file);
      if (local == null || await local.length() != file.size) throw StateError('Missing local file');
      await cipher.decryptFile(encryptedFile: local, password: password);
      index.checksums[file.encryptedFileName] = await _digest(local);
      entries[file.encryptedFileName] = local;
    }
    if ((await db.transaction(BackupIndex.read)).encode() != initial) throw StateError('Vault changed');
    final plain = File(p.join(dir.path, 'index.json'));
    final sealed = File(p.join(dir.path, DriveService.indexName));
    await plain.writeAsString(index.encode(), flush: true);
    await cipher.encryptFile(inputFile: plain, outputFile: sealed, password: password);
    await plain.delete();
    if (_cancelled || cancelled()) throw StateError('Cancelled');
    entries[DriveService.indexName] = sealed;
    await consume(entries);
  });

  Future<void> exportPortable(String password, bool Function() cancelled,
      Future<void> Function(File) save) => prepareSnapshot(password, cancelled, (entries) async {
    final file = File(p.join(entries.values.last.parent.path, 'vault.vvpk'));
    await PortableBackup.write(file, entries, () => _cancelled || cancelled());
    if (!_cancelled && !cancelled()) await save(file);
  });

  Future<void> restore({
    required BackupSource driveService,
    required String password,
    String? backupPassword,
    String? indexId,
    void Function(int, int, String)? onProgress,
  }) => _run((dir) async {
    final cloud = await driveService.listEncryptedBackups();
    final item = indexes(cloud).where((f) => indexId == null || f.id == indexId).firstOrNull;
    if (item == null) throw StateError('Missing backup index');
    final sourcePassword = backupPassword ?? password;
    final payload = File(p.join(dir.path, 'payload'));
    await driveService.downloadEncryptedFile(fileId: item.id!, destinationFile: payload);
    final BackupIndex index;
    if (item.name == DriveService.indexName) {
      final plain = File(p.join(dir.path, 'index.json'));
      await cipher.decryptFile(encryptedFile: payload, outputFile: plain, password: sourcePassword);
      index = BackupIndex.decode(await plain.readAsString());
      await plain.delete();
    } else {
      final legacy = await openDatabase(payload.path, readOnly: true, singleInstance: false);
      try {
        if ((await legacy.rawQuery('PRAGMA integrity_check')).first.values.first != 'ok') {
          throw const FormatException('Damaged legacy index');
        }
        index = await BackupIndex.read(legacy);
      } finally {
        await legacy.close();
      }
    }
    final remote = {for (final f in cloud) f.name: f};
    final root = await repo.vaultDirectoryPath;
    if (Platform.isAndroid) {
      int requiredBytes = 1048576;
      for (final file in index.files) {
        if (!await File(p.join(root, file.encryptedFileName)).exists()) {
          requiredBytes += file.size;
        }
      }
      const channel = MethodChannel('com.example.veilvault/security');
      final free = await channel.invokeMethod<int>('freeSpace');
      if (free != null && free < requiredBytes) {
        throw const FileSystemException('Insufficient space to restore this backup');
      }
    }
    final recovered = <VaultFile>[];
    final aliases = <String, String>{};
    final database = await repo.database.database;
    int done = 0;
    for (final file in index.files) {
      final key = 'import_${file.encryptedFileName}';
      final rows = await database.rawQuery(
          'SELECT value FROM vault_state JOIN vault_files ON encryptedFileName = value WHERE name = ?', [key]);
      if (rows.isNotEmpty && await File(p.join(root, rows.single['value'] as String)).exists()) {
        done++;
        continue;
      }
      if (paused) await _resume!.future;
      if (_cancelled) throw StateError('Restore cancelled');
      final target = File(p.join(root, file.encryptedFileName));
      final exists = await target.exists();
      final source = exists ? target : File(p.join(dir.path, file.encryptedFileName));
      if (!exists) {
        final id = remote[file.encryptedFileName]?.id;
        if (id == null) throw StateError('Backup incomplete. Local index unchanged.');
        await driveService.downloadEncryptedFile(fileId: id, destinationFile: source);
      }
      if (await source.length() != file.size) throw const FormatException('Incomplete file');
      final expected = index.checksums[file.encryptedFileName];
      if (expected != null && await _digest(source) != expected) {
        throw const FormatException('File does not match the selected snapshot');
      }
      if (sourcePassword == password) {
        await cipher.decryptFile(encryptedFile: source, password: password);
        if (!exists) await source.rename(target.path);
        recovered.add(file);
      } else {
        final plain = File(p.join(dir.path, 'rekey'));
        final output = await repo.createEmptyEncryptedFile();
        try {
          await cipher.decryptFile(encryptedFile: source, password: sourcePassword, outputFile: plain);
          await cipher.encryptFile(inputFile: plain, outputFile: output, password: password);
          await cipher.decryptFile(encryptedFile: output, password: password);
          aliases[key] = p.basename(output.path);
          recovered.add(file.copyWith(encryptedFileName: aliases[key], size: await output.length(), isSyncedToCloud: false));
        } finally {
          if (await plain.exists()) await plain.delete();
          if (!exists && await source.exists()) await source.delete();
        }
      }
      done++;
      onProgress?.call(done, index.files.length, 'Verified $done of ${index.files.length}');
    }
    if (paused) await _resume!.future;
    if (_cancelled) throw StateError('Restore cancelled');
    await database.transaction((tx) async {
      await BackupIndex(index.folders, recovered).merge(tx);
      for (final entry in aliases.entries) {
        await tx.insert('vault_state', {'name': entry.key, 'value': entry.value},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  });
}
