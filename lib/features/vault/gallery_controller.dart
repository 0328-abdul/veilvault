import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';


import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

import '../../models/vault_file.dart';
import '../cryptography/file_encryptor.dart';
import 'vault_repository.dart';
import 'cache_maintenance.dart';

class GalleryController {
  GalleryController(this.repo, this.cipher);
  final VaultRepository repo;
  final FileEncryptor cipher;
  static const pageSize = 60;

  Future<List<VaultFile>> page({
    required int? folder,
    required bool global,
    required bool favorites,
    required String query,
    required String sort,
    required int limit,
    VaultFile? after,
    VaultFileCategory? category,
  }) async {
    final order = switch (sort) {
      'Name' => 'originalName COLLATE NOCASE',
      'Oldest' => 'createdAt',
      'Largest' => 'size DESC',
      _ => 'createdAt DESC',
    };
    final (field, op, cursor) = switch (sort) {
      'Name' => ('originalName COLLATE NOCASE', '>', after?.originalName),
      'Oldest' => ('createdAt', '>', after?.createdAt.toIso8601String()),
      'Largest' => ('size', '<', after?.size),
      _ => ('createdAt', '<', after?.createdAt.toIso8601String()),
    };
    final extensions = switch (category) {
      VaultFileCategory.image => ['jpg','jpeg','png','gif','webp','bmp','heic','svg'],
      VaultFileCategory.video => ['mp4','mov','avi','mkv','flv','wmv','3gp','webm'],
      VaultFileCategory.document => ['pdf','doc','docx','xls','xlsx','ppt','pptx','txt','csv','rtf','pages','numbers','json'],
      VaultFileCategory.audio => ['mp3','wav','aac','ogg','flac','m4a','amr'],
      _ => <String>[],
    };
    final kinds = [
      if (category == VaultFileCategory.video) 'isVideo = 1',
      for (final _ in extensions) 'originalName LIKE ?',
    ];
    final db = await repo.database.database;
    final rows = await db.query('vault_files',
        where: [
          'isDeleted = 0',
          if (!global) folder == null ? 'folderId IS NULL' : 'folderId = ?',
          if (favorites) 'favorite = 1',
          if (query.isNotEmpty) """(instr(lower(originalName), lower(?)) > 0 OR EXISTS (
          SELECT 1 FROM vault_state WHERE name = 'gallery_tags_' || vault_files.id
          AND instr(lower(value), lower(?)) > 0))""",
          if (kinds.isNotEmpty) "(${kinds.join(' OR ')})",
          if (after != null) '($field $op ? OR ($field = ? AND id < ?))',
        ].join(' AND '),
        whereArgs: [if (!global && folder != null) folder, if (query.isNotEmpty) ...[query, query],
          for (final ext in extensions) '%.$ext',
          if (after != null) ...[cursor, cursor, after.id],
        ],
        orderBy: '$order, id DESC', limit: limit);
    return rows.map(VaultFile.fromMap).toList();
  }

  Future<List<VaultFile>> recent(List<int> ids) async {
    if (ids.isEmpty) return [];
    final db = await repo.database.database;
    final rows = await db.query('vault_files',
        where: 'isDeleted = 0 AND id IN (${List.filled(ids.length, '?').join(',')})',
        whereArgs: ids);
    final files = {for (final row in rows) row['id']: VaultFile.fromMap(row)};
    return [for (final id in ids) if (files.containsKey(id)) files[id]!];
  }

  Future<Map<int, int>> folderStyles(int? parent) async {
    final db = await repo.database.database;
    final rows = await db.rawQuery("""
      SELECT f.id, s.value FROM vault_folders AS f
      JOIN vault_state AS s ON s.name = 'gallery_style_' || f.id
      WHERE f.isDeleted = 0 AND ${parent == null ? 'f.parentId IS NULL' : 'f.parentId = ?'}
    """, parent == null ? null : [parent]);
    return {for (final row in rows)
      row['id'] as int: int.tryParse(row['value'].toString()) ?? 0};
  }

  Future<void> favorite(VaultFile file) async {
    final db = await repo.database.database;
    await db.update('vault_files', {'favorite': file.favorite ? 0 : 1},
        where: 'id = ?', whereArgs: [file.id]);
  }

  Future<List<String>> history(VaultFile file) async {
    final db = await repo.database.database;
    final rows = await db.query('sync_log', where: 'blob = ?',
        whereArgs: [file.encryptedFileName], orderBy: 'id DESC', limit: 10);
    return [for (final row in rows)
      "${row['action']} • ${DateTime.parse(row['at'] as String).toLocal().toString().split('.').first}"];
  }

  Future<String> preference(String key, String fallback) async {
    final db = await repo.database.database;
    final result = await db.query('vault_state', where: 'name = ?', whereArgs: ['gallery_$key']);
    return result.isEmpty ? fallback : result.single['value'] as String;
  }

  Future<void> save(String key, String value) async {
    final db = await repo.database.database;
    await db.rawInsert('INSERT OR REPLACE INTO vault_state (name, value) VALUES (?, ?)', ['gallery_$key', value]);
  }

  // Cache only for this unlocked session. Never use these hints for deletion.
  final _fingerprints = <String, (DateTime, DateTime, int, String)>{};

  Future<List<VaultFile>> duplicates(String password, bool Function() cancelled) async {
    final db = await repo.database.database;
    final rows = await db.rawQuery('SELECT * FROM vault_files WHERE isDeleted = 0 '
        'AND size IN (SELECT size FROM vault_files WHERE isDeleted = 0 GROUP BY size HAVING count(*) > 1)');
    final matches = <String, List<VaultFile>>{};
    for (final row in rows) {
      if (cancelled()) return [];
      final item = VaultFile.fromMap(row);
      final input = await repo.getLocalEncryptedFile(item);
      if (input == null) continue;
      final stat = await input.stat();
      final cached = _fingerprints[input.path];
      final digest = cached != null && cached.$1 == stat.modified &&
          cached.$2 == stat.changed && cached.$3 == stat.size
          ? cached.$4 : await cipher.fingerprint(input, cipher.mediaPassword(password));
      if (cancelled()) return [];
      if (_fingerprints.length >= 4096) _fingerprints.remove(_fingerprints.keys.first);
      _fingerprints[input.path] = (stat.modified, stat.changed, stat.size, digest);
      (matches[digest] ??= []).add(item);
    }
    return matches.values.where((group) => group.length > 1).expand((group) => group).toList();
  }

  Future<void> _queue = Future.value();

  Future<Uint8List?> thumbnail(VaultFile item, String password, bool Function() active) {
    final job = _queue.then((_) => active() ? _preview(item, password, active) : null);
    _queue = job.then<void>((_) {}, onError: (Object _) {});
    return job;
  }

  Future<Uint8List?> _preview(VaultFile item, String password, bool Function() active) async {
    if (item.category != VaultFileCategory.image || item.size > 24 * 1024 * 1024) return null;
    final file = await repo.getLocalEncryptedFile(item);
    if (file == null) return null;
    final root = await Directory(p.join(file.parent.path, 'thumbs')).create(recursive: true);
    final cached = File(p.join(root.path, item.encryptedFileName));
    final dir = await Directory(await repo.tempDecryptedDirectoryPath).createTemp('preview-');
    final plain = File(p.join(dir.path, 'image'));
    try {
      if (await cached.exists()) {
        try {
          await cipher.decryptFile(encryptedFile: cached, outputFile: plain, password: cipher.mediaPassword(password));
          return await plain.readAsBytes();
        } catch (_) {
          // A discarded or damaged thumbnail can be regenerated from the media.
          if (!active()) return null;
        }
      }
      await cipher.decryptFile(encryptedFile: file, outputFile: plain, password: cipher.mediaPassword(password));
      if (!active()) return null;
      final path = plain.path;
      final bytes = await Isolate.run(() => _resize(path));
      if (bytes == null || !active()) return null;
      await plain.writeAsBytes(bytes, flush: true);
      final part = File(p.join(dir.path, 'preview.enc'));
      await cipher.encryptFile(inputFile: plain, outputFile: part, password: cipher.mediaPassword(password));
      if (active() && await file.exists()) {
        await part.rename(cached.path);
        CacheMaintenance.previewWritten(file.parent);
      }
      return bytes;
    } finally {
      await CacheMaintenance.releaseScratch(dir);
    }
  }

  static Uint8List? _resize(String path) {
    final bytes = File(path).readAsBytesSync();
    final decoder = image.findDecoderForData(bytes);
    final info = decoder?.startDecode(bytes);
    if (info == null || info.width * info.height > 20000000) return null;
    final decoded = decoder!.decodeFrame(0);
    if (decoded == null) return null;
    final resized = image.copyResize(image.bakeOrientation(decoded), width: 192,
        height: 192, maintainAspect: true, interpolation: image.Interpolation.average);
    return image.encodeJpg(resized, quality: 80);
  }
}
