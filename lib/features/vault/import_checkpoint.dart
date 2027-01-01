import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../cryptography/file_encryptor.dart';
import 'vault_repository.dart';

/// Resume only with picker access. Never persist source paths,
/// file contents or passwords in checkpoint records.
class ImportCheckpoint {
  final VaultRepository repo;
  final String prefix;
  final Map<String, int> previous = {};

  ImportCheckpoint(this.repo, String selection, int? destination)
      : prefix = 'transfer_${sha256.convert(utf8.encode('$selection/$destination'))}_';

  Future<void> remember({required int? parent, required bool folder,
      required bool move, required bool hidden, bool autoResume = false}) async {
    final db = await repo.database.database;
    await db.rawInsert('INSERT OR REPLACE INTO vault_state(name,value) VALUES (?,?)',
        ['pending_import', jsonEncode({'prefix': prefix, 'parent': parent,
          'folder': folder, 'move': move, 'hidden': hidden,
          'autoResume': autoResume && folder && !move})]);
  }

  static Future<Map<String, dynamic>?> pending(VaultRepository repo) async {
    final db = await repo.database.database;
    final rows = await db.query('vault_state', where: "name = 'pending_import'");
    if (rows.isEmpty) return null;
    final data = jsonDecode(rows.single['value'] as String) as Map<String, dynamic>;
    if (data['parent'] != null && (await db.query('vault_folders', columns: ['id'],
        where: 'id = ? AND isDeleted = 0', whereArgs: [data['parent']])).isEmpty) {
      return null;
    }
    return data;
  }

  static Future<void> dismiss(VaultRepository repo, Map<String, dynamic> data) async {
    await (await repo.database.database).delete('vault_state',
        where: "name = 'pending_import' AND value = ?", whereArgs: [jsonEncode(data)]);
  }

  Future<void> load() async {
    final db = await repo.database.database;
    final rows = await db.query('vault_state', where: 'name GLOB ?', whereArgs: ['$prefix*']);
    for (final row in rows) {
      previous[row['name'] as String] = int.parse(row['value'] as String);
    }
  }

  Future<void> clear() async {
    final db = await repo.database.database;
    await db.delete('vault_state', where: 'name GLOB ?', whereArgs: ['$prefix*']);
    final task = await pending(repo);
    if (task?['prefix'] == prefix) await dismiss(repo, task!);
    previous.clear();
  }

  String marker(List<Object?> parts) =>
      '$prefix${sha256.convert(utf8.encode(jsonEncode(parts)))}';

  Future<int?> folder(String marker, int? parent) async {
    final id = previous[marker];
    if (id == null) return null;
    final db = await repo.database.database;
    final rows = await db.query('vault_folders', columns: ['id'],
        where: parent == null
            ? 'id = ? AND parentId IS NULL AND isDeleted = 0'
            : 'id = ? AND parentId = ? AND isDeleted = 0',
        whereArgs: [id, if (parent != null) parent]);
    return rows.isEmpty ? null : id;
  }

  Future<bool> alreadySaved(String marker, int? parent, FileEncryptor cipher,
      String password, String sourceDigest) async {
    final id = previous[marker];
    if (id == null) return false;
    final db = await repo.database.database;
    final rows = await db.query('vault_files', columns: ['encryptedFileName', 'size'],
        where: parent == null
            ? 'id = ? AND folderId IS NULL AND isDeleted = 0'
            : 'id = ? AND folderId = ? AND isDeleted = 0',
        whereArgs: [id, if (parent != null) parent]);
    if (rows.isEmpty) return false;
    final file = File(p.join(await repo.vaultDirectoryPath, rows.first['encryptedFileName'] as String));
    if (!await file.exists()) return false;
    if (await file.length() != rows.first['size']) {
      throw const FormatException('Saved file length changed. Original retained.');
    }
    if (!await cipher.matchesImport(file, cipher.mediaPassword(password), sourceDigest)) {
      throw const FormatException('Saved file differs from source. Original retained.');
    }
    return true;
  }
}
