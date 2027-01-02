import 'dart:isolate';
import '../notifications/notifications.dart';
import '../cryptography/content_key.dart';
import 'package:uuid/uuid.dart';
import 'file_digest.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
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
import '../vault/cache_maintenance.dart';
import 'drive_service.dart';
import 'portable_backup.dart';

class BackupIndex {
  final List<VaultFolder> folders;
  final List<VaultFile> files;
  String? envelope;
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

  BackupIndex subset(Set<String> names) {
    final chosen = files.where((file) => names.contains(file.encryptedFileName)).toList();
    if (chosen.isEmpty || chosen.length != names.length) {
      throw const FormatException('Selection not in this backup');
    }
    if (chosen.length == files.length) return this;
    final parents = {for (final folder in folders) folder.id!: folder.parentId};
    final needed = <int>{};
    for (final file in chosen) {
      var id = file.folderId;
      while (id != null && needed.add(id)) {
        id = parents[id];
      }
    }
    final result = BackupIndex(folders.where((f) => needed.contains(f.id)).toList(), chosen);
    result.envelope = envelope;
    for (final name in names) {
      final hash = checksums[name];
      if (hash != null) result.checksums[name] = hash;
    }
    return result;
  }

  static bool safeName(String name) => name.isNotEmpty && name != '.' &&
      name != '..' && !name.contains(RegExp(r'[/\\\x00]'));

  static Future<BackupIndex> read(DatabaseExecutor db) async {
    Future<List<T>> page<T>(String table, T Function(Map<String, dynamic>) convert) async {
      final result = <T>[];
      int? cursor;
      while (true) {
        final rows = await db.query(table, where: cursor == null ? 'isDeleted = 0' : 'isDeleted = 0 AND id > ?',
            whereArgs: cursor == null ? null : [cursor], orderBy: 'id', limit: 300);
        result.addAll(rows.map(convert));
        if (rows.length < 300) return result;
        cursor = rows.last['id'] as int;
      }
    }
    return BackupIndex(await page('vault_folders', VaultFolder.fromMap),
        await page('vault_files', VaultFile.fromMap));
  }

  // Compare a compact digest instead of keeping a second serialized index alive.
  Future<String> fingerprint() => Isolate.run(() => sha256.convert(utf8.encode(encode())).toString());

  Future<void> writeTo(File destination) => Isolate.run(() async {
    await destination.writeAsString(encode(), flush: true);
  });

  static Future<BackupIndex> readFrom(File source) => Isolate.run(() async =>
      BackupIndex.decode(await source.readAsString()));

  String encode() => jsonEncode({
    'version': envelope == null ? 2 : 3,
    if (envelope != null) 'contentKey': envelope,
    'sha256': checksums,
    'folders': folders.map((f) => f.toMap()).toList(),
    'files': files.map((f) => f.toMap()).toList(),
  });

  factory BackupIndex.decode(String data) {
    final map = jsonDecode(data) as Map<String, dynamic>;
    if (map['version'] != 2 && map['version'] != 3) throw const FormatException('Unknown backup version');
    final index = BackupIndex(
      (map['folders'] as List).cast<Map<String, dynamic>>().map(VaultFolder.fromMap).toList(),
      (map['files'] as List).cast<Map<String, dynamic>>().map(VaultFile.fromMap).toList(),
    );
    if (map['version'] == 3) index.envelope = map['contentKey'] as String;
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
    final children = <int?, List<VaultFolder>>{};
    for (final folder in folders) {
      (children[folder.parentId] ??= []).add(folder);
    }
    final ready = [...?children[null]];
    final known = <(int?, String), int>{};
    for (final row in await tx.query('vault_folders', columns: ['id', 'parentId', 'name'], where: 'isDeleted = 0')) {
      known[(row['parentId'] as int?, row['name'] as String)] = row['id'] as int;
    }
    for (int i = 0; i < ready.length; i++) {
      final folder = ready[i];
      final parent = ids[folder.parentId];
      final key = (parent, folder.name);
      final target = known[key] ?? await tx.insert('vault_folders',
          folder.toMap()..remove('id')..['parentId'] = parent);
      known[key] = target;
      ids[folder.id!] = target;
      ready.addAll(children[folder.id] ?? const []);
    }
    if (ids.length != folders.length) throw const FormatException('Invalid folder hierarchy');
    var batch = tx.batch();
    for (final file in files) {
      if (existing.add(file.encryptedFileName)) {
        batch.insert('vault_files', file.toMap()..remove('id')..['folderId'] = ids[file.folderId]);
        if (batch.length >= 200) {
          await batch.commit(noResult: true);
          batch = tx.batch();
        }
      }
    }
    if (batch.length > 0) await batch.commit(noResult: true);
  }
}

class BackupController {
  final activity = ValueNotifier<String>('');
  final health = ValueNotifier<BackupHealth>(const BackupHealth());
  final failures = <String>{};
  String? _account;
  String? _lastHealth;
  void clearHealth() {
    _account = null;
    _lastHealth = null;
    failures.clear();
    health.value = const BackupHealth();
  }

  Future<void> refreshHealth(List<drive.File> remote, String account, String password, DriveService driveServiceForHealth) async {
    if (_account != account) clearHealth();
    _account = account;
    final latest = indexes(remote).firstOrNull;
    final found = <String>{};
    bool readable = latest == null;
    if (latest != null && latest.name == DriveService.indexName) {
      final dir = await Directory(await repo.tempDecryptedDirectoryPath).createTemp('health-');
      try {
        final source = File(p.join(dir.path, 'index.enc'));
        final plain = File(p.join(dir.path, 'index.json'));
        await driveServiceForHealth.downloadEncryptedFile(fileId: latest.id!, destinationFile: source);
        await cipher.decryptFile(encryptedFile: source, outputFile: plain, password: password);
        final index = await BackupIndex.readFrom(plain);
        final byName = {for (final item in remote) item.name: item};
        for (final file in index.files) {
          final name = file.encryptedFileName;
          if (index.checksums[name] != null && byName[name]?.sha256Checksum == index.checksums[name]) found.add(name);
        }
        readable = found.length == index.files.length;
        if (!readable) found.clear();
      } catch (_) {
        readable = false;
      } finally {
        await CacheMaintenance.releaseScratch(dir);
      }
    }
    if (_account != account) return;
    failures.removeAll(found);
    health.value = BackupHealth(verified: found, checked: readable, connected: true,
        latest: latest?.modifiedTime ?? latest?.createdTime, failed: Set.of(failures));
    if (latest != null) {
      final summary = readable ? 'Verified ${found.length} remote checksums' : 'Snapshot needs review';
      final marker = '${latest.id}/$summary';
      if (_lastHealth != marker) {
        _lastHealth = marker;
        await recordActivity('Drive health', summary);
      }
    }
  }

  final VaultRepository repo;
  final FileEncryptor cipher;
  BackupController(this.repo, this.cipher);

  bool _busy = false;
  bool _cancelled = false;
  Completer<void>? _resume;
  bool get paused => _resume != null;
  bool get busy => _busy;
  bool get stopped => _cancelled;

  TransferNotice? _notice;
  // A Drive restore may outlive its screen only after the merge is approved.
  final driveProgress = ValueNotifier<(int, int)?>(null);
  bool get restoringDrive => driveProgress.value != null;

  void _beginDriveRestore(int total) {
    if (repo.database.space.isNotEmpty) return;
    driveProgress.value = (0, total);
    _notice?.beginDriveRestore(total);
  }

  Future<void> recoverDriveFiles(List<drive.File> files,
      Future<void> Function(drive.File) recover) =>
      _run('Restore', (_) async {
        var done = 0;
        for (final file in files) {
          if (paused) await _resume!.future;
          if (_cancelled) throw StateError('Restore cancelled');
          await recover(file);
          _restored(++done, files.length);
        }
      }, recoveryCount: files.length);

  void _restored(int count, int total) {
    if (restoringDrive) driveProgress.value = (count, total);
    _notice?.update(count, total);
  }
  final controls = ValueNotifier<int>(0);

  void _command(String action) {
    if (!_busy || _cancelled) return;
    if (action == 'Cancel') {
      cancel();
    } else if ((action == 'Pause') != paused) {
      togglePause();
    }
  }

  void togglePause() {
    if (_resume == null) {
      _resume = Completer<void>();
    } else {
      _resume!.complete();
      _resume = null;
    }
    _notice?.pause(paused);
    controls.value++;
  }

  void cancel() {
    _cancelled = true;
    if (paused) togglePause();
    controls.value++;
  }

  Future<void> recordActivity(String operation, String result) async {
    try {
      final db = await repo.database.database;
      await db.transaction((tx) async {
        await tx.insert('vault_state', {
          'name': 'activity_${DateTime.now().microsecondsSinceEpoch}',
          'value': '$operation • $result',
        });
        await tx.execute("DELETE FROM vault_state WHERE name IN "
            "(SELECT name FROM vault_state WHERE name GLOB 'activity_*' "
            "ORDER BY name DESC LIMIT -1 OFFSET 50)");
      });
    } catch (_) {
      // History must never change the outcome of a transfer.
    }
  }

  Future<List<(DateTime, String)>> history() async {
    final db = await repo.database.database;
    final rows = await db.query('vault_state', where: "name GLOB 'activity_*'",
        orderBy: 'name DESC', limit: 50);
    return [for (final row in rows)
      (DateTime.fromMicrosecondsSinceEpoch(int.parse((row['name'] as String).substring(9))),
       row['value'] as String)];
  }

  Future<void> _run(String operation, Future<void> Function(Directory) work,
      {int? recoveryCount}) async {
    if (_busy) throw StateError('Backup or restore already in progress');
    _busy = true;
    var status = 'Interrupted';
    activity.value = 'Preparing file list…';
    _cancelled = false;
    final kind = switch (operation) {
      'Drive sync' => 'backup',
      'Restore' => 'restore',
      'Backup snapshot' => 'snapshot',
      'Encrypted share' => 'share',
      _ => null,
    };
    if (kind != null) {
      _notice = VaultNotifications.start(repo, kind, command: _command);
      controls.value++;
    }
    try {
      if (recoveryCount != null) _beginDriveRestore(recoveryCount);
      final dir = await Directory(await repo.tempDecryptedDirectoryPath).createTemp('sync-');
      try {
        await work(dir);
      } finally {
        await CacheMaintenance.releaseScratch(dir);
      }
      status = 'Finished';
    } finally {
      _notice?.finish(success: status == 'Finished', cancelled: _cancelled);
      _notice = null;
      driveProgress.value = null;
      await recordActivity(operation, _cancelled ? 'Cancelled' : status);
      if (paused) togglePause();
      _busy = false;
      activity.value = '';
    }
  }

  Future<String> _digest(File f) => fileDigest(f);

  // Overlap Drive I/O while FileEncryptor serializes memory-heavy work.
  // On failure, drain in-flight jobs before cleaning the staging directory.
  Future<void> _transfer(List<VaultFile> files, int limit, Future<void> Function(VaultFile) action) async {
    var next = 0;
    var stopped = false;
    Future<void> worker() async {
      try {
        while (!stopped && next < files.length) {
          if (paused) await _resume!.future;
          if (stopped || next >= files.length) break;
          await action(files[next++]);
        }
      } catch (_) {
        stopped = true;
        if (paused) togglePause();
        rethrow;
      }
    }
    final workers = Platform.numberOfProcessors <= 2 ? 1 : limit;
    await Future.wait(List.generate(workers, (_) => worker()));
  }

  static List<drive.File> indexes(List<drive.File> cloud) =>
      cloud.where((item) => DriveService.isIndex(item.name)).toList()
        ..sort((a, b) {
          if (a.name != b.name) return a.name == DriveService.indexName ? -1 : 1;
          return (b.modifiedTime ?? b.createdTime)!.compareTo((a.modifiedTime ?? a.createdTime)!);
        });

  Future<void> sync(DriveService driveService, String password, {
    required bool Function() cancelled,
    required void Function(int, int, int) progress,
  }) => _run('Drive sync', (dir) async {
    final db = await repo.database.database;
    final index = await db.transaction(BackupIndex.read);
    final initial = await index.fingerprint();
    index.envelope = cipher.contentKey?.envelope;
    if (index.files.isEmpty) throw StateError('No active files');
    final cloud = await driveService.listEncryptedBackups();
    final remote = {for (final item in cloud) item.name: item};
    int uploaded = 0, skipped = 0;
    var events = <(String, String)>[];
    try {
      await _transfer(index.files, 3, (file) async {
        if (_cancelled || cancelled()) throw StateError('Backup cancelled');
        try {
          final local = await repo.getLocalEncryptedFile(file);
          if (local == null || await local.length() != file.size) {
            throw StateError('Missing or incomplete file. Previous backup retained.');
          }
          activity.value = 'Checking ${uploaded + skipped + 1} of ${index.files.length} • ${file.originalName}';
          final previous = remote[file.encryptedFileName];
          final hash = previous?.sha256Checksum == null
              ? await cipher.verifiedChecksum(local, cipher.mediaPassword(password))
              : await _digest(local);
          index.checksums[file.encryptedFileName] = hash;
          if (previous?.sha256Checksum == hash) {
            skipped++;
          } else {
            if (previous?.sha256Checksum != null) {
              await cipher.decryptFile(encryptedFile: local, password: cipher.mediaPassword(password));
            }
            activity.value = 'Uploading ${file.originalName}';
            final sent = await driveService.uploadEncryptedFile(local, replaceId: previous?.id);
            if (sent.sha256Checksum != hash) throw StateError('Drive verification failed');
            uploaded++;
          }
          events.add((file.encryptedFileName,
              previous?.sha256Checksum == hash ? 'Verified on Drive' : 'Uploaded to Drive'));
          if (events.length >= 64) {
            final batch = events;
            events = [];
            await repo.database.recordSyncBatch(batch);
          }
          failures.remove(file.encryptedFileName);
          _notice?.update(uploaded + skipped, index.files.length);
          progress(uploaded, skipped, index.files.length);
        } catch (_) {
          failures.add(file.encryptedFileName);
          final previous = health.value;
          health.value = BackupHealth(verified: previous.verified.difference(failures), checked: previous.checked,
            latest: previous.latest, connected: previous.connected, failed: Set.of(failures));
          rethrow;
        }
      });
    } finally {
      await repo.database.recordSyncBatch(events);
    }
    final plain = File(p.join(dir.path, 'index.json'));
    final encrypted = File(p.join(dir.path, 'index.enc'));
    await index.writeTo(plain);
    await cipher.encryptFile(inputFile: plain, outputFile: encrypted, password: password);
    await plain.delete();
    activity.value = 'Verifying backup and saving the file list…';
    final current = await driveService.listEncryptedBackups();
    final available = {for (final item in current) item.name: item};
    if (index.files.any((file) => available[file.encryptedFileName]?.size != file.size.toString() ||
            available[file.encryptedFileName]?.sha256Checksum != index.checksums[file.encryptedFileName]) ||
        indexes(current).firstOrNull?.id != indexes(cloud).firstOrNull?.id ||
        await (await db.transaction(BackupIndex.read)).fingerprint() != initial) {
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

  Future<Map<String, String>> checkIntegrity(String password, void Function(int, int) progress) async {
    final damaged = <String, String>{};
    await _run('Integrity scan', (_) async {
      final db = await repo.database.database;
      final index = await db.transaction(BackupIndex.read);
      var done = 0;
      progress(0, index.files.length);
      for (final file in index.files) {
        if (paused) await _resume!.future;
        if (_cancelled) throw StateError('Check cancelled');
        activity.value = 'Checking ${file.originalName}';
        try {
          final local = await repo.getLocalEncryptedFile(file);
          if (local == null || await local.length() != file.size) {
            damaged[file.encryptedFileName] = file.originalName;
          } else {
            await cipher.decryptFile(encryptedFile: local, password: cipher.mediaPassword(password));
          }
        } catch (_) {
          damaged[file.encryptedFileName] = file.originalName;
        }
        progress(++done, index.files.length);
      }
      if (_cancelled) throw StateError('Check cancelled');
    });
    return damaged;
  }

  Future<void> prepareSnapshot(String password, bool Function() cancelled,
      Future<void> Function(Map<String, File>) consume, {Map<String, String>? digests}) => _run('Backup snapshot', (dir) async {
    final db = await repo.database.database;
    final index = await db.transaction(BackupIndex.read);
    final initial = await index.fingerprint();
    index.envelope = cipher.contentKey?.envelope;
    if (index.files.isEmpty) throw StateError('No files to export');
    final entries = <String, File>{};
    for (final file in index.files) {
      if (paused) await _resume!.future;
      activity.value = 'Preparing ${entries.length + 1} of ${index.files.length} • ${file.originalName}';
      if (_cancelled || cancelled()) throw StateError('Cancelled');
      final local = await repo.getLocalEncryptedFile(file);
      if (local == null || await local.length() != file.size) throw StateError('Missing local file');
        index.checksums[file.encryptedFileName] = await cipher.verifiedChecksum(
            local, cipher.mediaPassword(password));
      entries[file.encryptedFileName] = local;
      _notice?.update(entries.length, index.files.length);
    }
    if (await (await db.transaction(BackupIndex.read)).fingerprint() != initial) throw StateError('Vault changed');
    final plain = File(p.join(dir.path, 'index.json'));
    final sealed = File(p.join(dir.path, DriveService.indexName));
    await index.writeTo(plain);
    await cipher.encryptFile(inputFile: plain, outputFile: sealed, password: password);
    await plain.delete();
    if (_cancelled || cancelled()) throw StateError('Cancelled');
    entries[DriveService.indexName] = sealed;
    digests?.addAll(index.checksums);
    activity.value = 'Saving encrypted backup…';
    await consume(entries);
  });

  Future<void> exportSelection(String password, String code, List<VaultFile> selection,
      bool Function() cancelled, Future<void> Function(File) save) =>
      _run('Encrypted share', (dir) async {
    if (selection.isEmpty || code == password || code.length < 16) {
      throw const FormatException('Invalid share');
    }
    bool stopped() => _cancelled || cancelled();
    final entries = <String, File>{};
    final copies = <VaultFile>[];
    final plain = File(p.join(dir.path, 'item'));
    for (final file in selection) {
      if (paused) await _resume!.future;
      if (stopped()) throw StateError('Export cancelled');
      activity.value = 'Encrypting ${copies.length + 1} of ${selection.length}';
      final source = await repo.getLocalEncryptedFile(file);
      if (source == null || file.isDeleted) throw StateError('File unavailable');
      final name = '${const Uuid().v4()}.enc';
      final output = File(p.join(dir.path, name));
      await cipher.decryptFile(encryptedFile: source, outputFile: plain, password: cipher.mediaPassword(password));
      if (stopped()) throw StateError('Export cancelled');
      await cipher.encryptFile(inputFile: plain, outputFile: output, password: code, verify: true);
      await plain.delete();
      entries[name] = output;
      copies.add(VaultFile(originalName: file.originalName, encryptedFileName: name,
          size: await output.length(), isVideo: file.isVideo, createdAt: DateTime.now()));
      _notice?.update(copies.length, selection.length);
    }
    final index = BackupIndex([], copies);
    for (final entry in entries.entries) {
      if (paused) await _resume!.future;
      if (stopped()) throw StateError('Export cancelled');
      index.checksums[entry.key] = await _digest(entry.value);
    }
    await index.writeTo(plain);
    final sealed = File(p.join(dir.path, DriveService.indexName));
    await cipher.encryptFile(inputFile: plain, outputFile: sealed, password: code, verify: true);
    await plain.delete();
    entries[DriveService.indexName] = sealed;
    activity.value = 'Saving encrypted share…';
    final archive = File(p.join(dir.path, 'vault.vvpk'));
    await PortableBackup.write(archive, entries, stopped);
    if (stopped()) throw StateError('Export cancelled');
    await save(archive);
  });

  Future<void> exportPortable(String password, bool Function() cancelled,
      Future<void> Function(File) save) => prepareSnapshot(password, cancelled, (entries) async {
    final file = File(p.join(entries.values.last.parent.path, 'vault.vvpk'));
    await PortableBackup.write(file, entries, () => _cancelled || cancelled());
    if (_cancelled || cancelled()) throw StateError('Export cancelled');
    await save(file);
  });

  Future<void> restore({
    required BackupSource driveService,
    required String password,
    String? backupPassword,
    String? indexId,
    Future<Set<String>?> Function(BackupIndex)? selectFiles,
    Future<bool> Function(BackupIndex, int, DateTime?)? preview,
    void Function(int, int, String)? onProgress,
  }) => _run('Restore', (dir) async {
    final cloud = await driveService.listEncryptedBackups();
    final item = indexes(cloud).where((f) => indexId == null || f.id == indexId).firstOrNull;
    if (item == null) throw StateError('Missing backup index');
    final sourcePassword = backupPassword ?? password;
    final payload = File(p.join(dir.path, 'payload'));
    await driveService.downloadEncryptedFile(fileId: item.id!, destinationFile: payload);
    BackupIndex index;
    if (item.name == DriveService.indexName) {
      final plain = File(p.join(dir.path, 'index.json'));
      await cipher.decryptFile(encryptedFile: payload, outputFile: plain, password: sourcePassword);
      index = await BackupIndex.readFrom(plain);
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
    if (selectFiles != null && index.files.isNotEmpty) {
      final selection = await selectFiles(index);
      if (selection == null || selection.isEmpty || _cancelled) throw StateError('Restore cancelled');
      index = index.subset(selection);
    }
    final sourceKey = index.envelope == null ? null :
        await ContentKey.open(cipher.sodium, sourcePassword, index.envelope!);
    final sourceMedia = sourceKey?.secret ?? sourcePassword;
    final localMedia = cipher.mediaPassword(password);
    final remote = {for (final f in cloud) f.name: f};
    _notice?.update(0, index.files.length);
    onProgress?.call(0, index.files.length, 'Checking free space…');
    final root = await repo.vaultDirectoryPath;
    final database = await repo.database.database;
    final mapped = <String, String>{};
    for (final row in await database.rawQuery(
        "SELECT name, value FROM vault_state JOIN vault_files ON encryptedFileName = value WHERE name GLOB 'import_*'")) {
      mapped[row['name'] as String] = row['value'] as String;
    }
    int requiredBytes = 1048576;
    int scratch = 0;
    if (Platform.isAndroid) {
      int checked = 0;
      for (final file in index.files) {
        if (paused) await _resume!.future;
        if (_cancelled) throw StateError('Restore cancelled');
        if (++checked % 100 == 0) {
          onProgress?.call(0, index.files.length, 'Checking storage • $checked of ${index.files.length}');
        }
        final alias = mapped['import_${file.encryptedFileName}'];
        if (alias != null && await File(p.join(root, alias)).exists()) continue;
        final exists = await File(p.join(root, file.encryptedFileName)).exists();
        if (sourceMedia != localMedia) {
          requiredBytes += file.size;
          final extra = file.size * (exists ? 1 : 2);
          if (extra > scratch) scratch = extra;
        } else if (!exists) {
          requiredBytes += file.size;
        }
      }
      requiredBytes += scratch;
      const channel = MethodChannel('com.example.veilvault/security');
      final free = await channel.invokeMethod<int>('freeSpace');
      if (free != null && free < requiredBytes) {
        throw const FileSystemException('Insufficient space to restore this backup');
      }
    }
    if (preview != null && !await preview(index, requiredBytes, item.modifiedTime ?? item.createdTime)) {
      throw StateError('Restore cancelled');
    }
    if (_cancelled) throw StateError('Restore cancelled');
    if (driveService is DriveService) _beginDriveRestore(index.files.length);
    final recovered = <VaultFile>[];
    final aliases = <String, String>{};
    int done = 0;
    final created = <File>[];
    final stagedFiles = <(File, File)>[];
    try {
      await _transfer(index.files, sourceMedia == localMedia && driveService is DriveService ? 3 : 1, (file) async {
        if (paused) await _resume!.future;
        if (_cancelled) throw StateError('Restore cancelled');
        final name = file.encryptedFileName;
        final key = 'import_$name';
        final alias = mapped[key];
        final target = File(p.join(root, alias ?? name));
        final expected = index.checksums[name];
        final exists = await target.exists();
        final mustRekey = sourceMedia != localMedia;
        final plain = File(p.join(dir.path, 'rekey-$name'));
        // Re-keyed copies have different ciphertext. Authenticate those using
        // the current password, and originals using the snapshot password.
        var valid = false;
        if (exists && await target.length() == file.size) {
          try {
            if (alias != null || expected == null || await _digest(target) == expected) {
              await cipher.decryptFile(encryptedFile: target,
                  password: alias == null ? sourceMedia : localMedia,
                  sourceKey: alias == null ? sourceKey : cipher.contentKey,
                  outputFile: alias == null && mustRekey ? plain : null);
              valid = true;
            }
          } on FileSystemException {
            rethrow;
          } catch (_) {
            // A damaged stream can be repaired from the selected snapshot.
          }
        }
        if (valid && alias != null) {
          done++;
          _restored(done, index.files.length);
          onProgress?.call(done, index.files.length, 'Already restored $done of ${index.files.length}');
          return;
        }
        final source = File(p.join(dir.path, name));
        if (!valid) {
          if (_cancelled) throw StateError('Restore cancelled');
          final entry = remote[name];
          if (entry?.id == null) throw StateError('Backup incomplete. Local file preserved.');
          onProgress?.call(done, index.files.length,
              '${exists ? "Repairing" : "Restoring"} • ${file.originalName}');
          String? verifiedDigest;
          if (driveService is DriveService) {
            await driveService.downloadListed(entry!, source);
            if (entry.size != null) verifiedDigest = entry.sha256Checksum;
          } else {
            await driveService.downloadEncryptedFile(fileId: entry!.id!, destinationFile: source);
          }
          if (await source.length() != file.size ||
              (expected != null && (verifiedDigest ?? await _digest(source)) != expected)) {
            throw const FormatException('File does not match the selected snapshot');
          }
          if (mustRekey) {
            await cipher.decryptFile(encryptedFile: source, password: sourceMedia,
                sourceKey: sourceKey, outputFile: plain);
          } else {
            await cipher.verifyRestore(source, target, sourceMedia);
          }
          if (_cancelled) throw StateError('Restore cancelled');
        }
        if (!mustRekey) {
          if (!valid) {
            if (exists || alias != null) {
              await source.rename(target.path);
            } else {
              stagedFiles.add((source, target));
            }
          }
          if (alias == null) recovered.add(file);
        } else {
          final output = File(p.join(dir.path, 'replacement-$name'));
          try {
            await cipher.encryptFile(inputFile: plain, outputFile: output,
                password: localMedia, mediaKey: cipher.contentKey, verify: true);
            if (_cancelled) throw StateError('Restore cancelled');
            if (alias != null) {
              await output.rename(target.path);
            } else {
              final destination = await repo.createEmptyEncryptedFile();
              stagedFiles.add((output, destination));
              aliases[key] = p.basename(destination.path);
              recovered.add(file.copyWith(encryptedFileName: aliases[key],
                  size: await output.length(), isSyncedToCloud: false));
            }
          } finally {
            if (await plain.exists()) await plain.delete();
            if (await source.exists()) await source.delete();
          }
        }
        done++;
        _restored(done, index.files.length);
        onProgress?.call(done, index.files.length, 'Verified $done of ${index.files.length}');
      });
      if (paused) await _resume!.future;
      if (_cancelled) throw StateError('Restore cancelled');
      // Do not even open a metadata transaction until all staged files
      // have been authenticated and published. Existing repairs stay intact.
      for (final (source, target) in stagedFiles) {
        if (await target.exists()) throw StateError('Vault changed during restore');
        if (_cancelled) throw StateError('Restore cancelled');
        await source.rename(target.path);
        if (sourceMedia != localMedia) created.add(target);
      }
      if (_cancelled) throw StateError('Restore cancelled');
      await database.transaction((tx) async {
        onProgress?.call(done, index.files.length, 'Saving restored folders and files…');
        await BackupIndex(index.folders, recovered).merge(tx);
        var batch = tx.batch();
        for (final entry in aliases.entries) {
          batch.insert('vault_state', {'name': entry.key, 'value': entry.value},
              conflictAlgorithm: ConflictAlgorithm.replace);
          if (batch.length >= 200) {
            await batch.commit(noResult: true);
            batch = tx.batch();
          }
        }
        if (batch.length > 0) await batch.commit(noResult: true);
      });
    } catch (_) {
      // Only remove newly re-keyed outputs that never made it into a committed vault.
      for (final file in created) {
        try {
          if (await file.exists()) await file.delete();
        } on FileSystemException { /* Preserve the original restore error. */ }
      }
      rethrow;
    }
  });
}

class BackupHealth {
  final bool checked, connected;
  final Set<String> verified, failed;
  final DateTime? latest;
  const BackupHealth({this.checked = false, this.connected = false, this.latest,
      this.verified = const {}, this.failed = const {}});
}
