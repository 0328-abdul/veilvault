import 'dart:io';
import 'encrypted_database.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import '../../models/vault_file.dart';
import '../../models/vault_folder.dart';

class VaultDatabase {
  static final VaultDatabase instance = VaultDatabase._init();
  static final spaces = [instance, VaultDatabase._init('work'), VaultDatabase._init('decoy')];
  final String space;
  Database? _database;
  String get filename => space.isEmpty ? 'vault.db' : 'vault_$space.db';

  VaultDatabase._init([this.space = '']);

  static Future<VaultDatabase> inMemory() async {
    final store = VaultDatabase._init();
    store._database = await openDatabase(inMemoryDatabasePath,
        version: 6, singleInstance: false, onCreate: store._createDB);
    return store;
  }

  Future<Database>? _opening;

  Future<Database> get database async {
    if (_database != null) return _database!;
    final pending = _opening ??= _initDB();
    try {
      return _database = await pending;
    } finally {
      if (identical(_opening, pending)) _opening = null;
    }
  }

  Future<Database> _initDB() async {
    final path = join(await getDatabasesPath(), filename);
    return openVaultDatabase(path, filename, _createDB, _onUpgrade, (db) async {
      await _trackRemovals(db);
      await db.rawUpdate('UPDATE vault_folders SET parentId = NULL WHERE isDeleted = 0 '
          'AND parentId NOT IN (SELECT id FROM vault_folders WHERE isDeleted = 0)');
    });
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute('''
CREATE TABLE vault_folders (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  parentId INTEGER,
  createdAt TEXT NOT NULL,
  isDeleted INTEGER NOT NULL DEFAULT 0,
  deletedAt TEXT
)
''');

    await db.execute('''
CREATE TABLE vault_files (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  originalName TEXT NOT NULL,
  encryptedFileName TEXT NOT NULL,
  size INTEGER NOT NULL,
  isVideo INTEGER NOT NULL,
  createdAt TEXT NOT NULL,
  isSyncedToCloud INTEGER NOT NULL,
  isDeleted INTEGER NOT NULL DEFAULT 0,
  deletedAt TEXT,
  favorite INTEGER NOT NULL DEFAULT 0,
  folderId INTEGER
)
''');

    await _createIndexes(db);
    await _createLibraryTables(db);
    await _trackRemovals(db);
  }

  // Retain opaque IDs only. Never treat an unexplained missing row as a deletion.
  Future<void> _trackRemovals(Database db) async {
    await db.execute('''CREATE TRIGGER IF NOT EXISTS forget_file_tags
      AFTER DELETE ON vault_files BEGIN
        DELETE FROM vault_state WHERE name = 'gallery_tags_' || OLD.id;
      END''');
    await db.execute('''CREATE TRIGGER IF NOT EXISTS forget_folder_preferences
      AFTER DELETE ON vault_folders BEGIN
        DELETE FROM vault_state WHERE name IN ('gallery_style_' || OLD.id, 'gallery_sort_' || OLD.id);
      END''');
    await db.execute('''CREATE TRIGGER IF NOT EXISTS remember_purged_file
      AFTER DELETE ON vault_files WHEN OLD.isDeleted = 1
      BEGIN
        INSERT OR REPLACE INTO vault_state(name, value)
        VALUES ('purged_' || OLD.encryptedFileName, '1');
      END''');
    await db.execute('''CREATE TRIGGER IF NOT EXISTS forget_purged_file
      AFTER INSERT ON vault_files BEGIN
        DELETE FROM vault_state WHERE name = 'purged_' || NEW.encryptedFileName;
      END''');
  }

  Future<bool> accountedFor(Set<String> missing) async {
    if (missing.isEmpty) return true;
    final db = await database;
    final remaining = Set.of(missing);
    for (final row in await db.rawQuery("""
        SELECT encryptedFileName AS blob FROM vault_files WHERE isDeleted = 1
        UNION ALL SELECT substr(name, 8) FROM vault_state WHERE name GLOB 'purged_*'
        """)) {
      remaining.remove(row['blob']);
    }
    return remaining.isEmpty;
  }

  Future<void> _createLibraryTables(Database db) async {
    await db.execute('CREATE TABLE vault_state (name TEXT PRIMARY KEY, value TEXT NOT NULL)');
    await db.execute('CREATE TABLE rotation_cleanup (name TEXT PRIMARY KEY)');
    await db.execute('CREATE TABLE sync_log (id INTEGER PRIMARY KEY, blob TEXT NOT NULL, action TEXT NOT NULL, at TEXT NOT NULL)');
    await db.execute('CREATE INDEX files_by_date ON vault_files(isDeleted, createdAt DESC, id DESC)');
    await db.execute('CREATE INDEX sync_by_blob ON sync_log(blob, id DESC)');
  }

  Future<String> credentialSlot() async {
    final rows = await (await database).query('vault_state',
        where: 'name = ?', whereArgs: ['credentials']);
    return rows.isEmpty ? 'master_key_hash' : rows.single['value'] as String;
  }

  Future<void> recordSync(String name, String event) => recordSyncBatch([(name, event)]);

  Future<void> recordSyncBatch(List<(String, String)> entries) async {
    if (entries.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    final now = DateTime.now().toUtc().toIso8601String();
    for (final (name, event) in entries) {
      batch.insert('sync_log', {'blob': name, 'action': event, 'at': now});
    }
    batch.rawDelete('DELETE FROM sync_log WHERE id <= (SELECT max(id) - 10000 FROM sync_log)');
    await batch.commit(noResult: true);
  }

  Future<void> _createIndexes(Database db) async {
    await db.execute('CREATE INDEX IF NOT EXISTS idx_vault_folders_parent_deleted ON vault_folders(parentId, isDeleted)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_vault_files_folder_deleted ON vault_files(folderId, isDeleted)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_vault_files_deleted_at ON vault_files(isDeleted, deletedAt)');
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE vault_files ADD COLUMN isDeleted INTEGER NOT NULL DEFAULT 0');
      await db.execute('ALTER TABLE vault_files ADD COLUMN deletedAt TEXT');
    }
    if (oldVersion < 3) {
      await db.execute('''
CREATE TABLE IF NOT EXISTS vault_folders (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  parentId INTEGER,
  createdAt TEXT NOT NULL,
  isDeleted INTEGER NOT NULL DEFAULT 0
)
''');
      try {
        await db.execute('ALTER TABLE vault_files ADD COLUMN folderId INTEGER');
      } catch (_) {}
    }
    if (oldVersion < 6) {
      await db.execute('ALTER TABLE vault_files ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0');
      await _createLibraryTables(db);
    }
    if (oldVersion < 5) {
      await db.execute('ALTER TABLE vault_folders ADD COLUMN deletedAt TEXT');
      await db.update('vault_folders', {'deletedAt': DateTime.now().toIso8601String()},
          where: 'isDeleted = 1');
      await db.execute('UPDATE vault_files SET folderId = NULL WHERE folderId IS NOT NULL AND folderId NOT IN (SELECT id FROM vault_folders)');
    }
    if (oldVersion < 4) {
      await _createIndexes(db);
    }
  }

  // --- Folder Operations ---

  Future<int> _insertEntry(String table, Map<String, Object?> values, String? checkpoint) async {
    final db = await database;
    if (checkpoint == null) return db.insert(table, values);
    // Commit the item and its resume marker together.
    return db.transaction((tx) async {
      final id = await tx.insert(table, values);
      await tx.insert('vault_state', {'name': checkpoint, 'value': id.toString()},
          conflictAlgorithm: ConflictAlgorithm.replace);
      return id;
    });
  }

  Future<VaultFolder> createFolder(VaultFolder folder, {String? checkpoint}) async {
    final id = await _insertEntry('vault_folders', folder.toMap(), checkpoint);
    return folder.copyWith(id: id);
  }

  Future<List<VaultFolder>> readActiveFolders({int? parentId}) async {
    final db = await database;
    String where;
    List<dynamic> whereArgs;

    if (parentId == null) {
      where = 'isDeleted = 0 AND parentId IS NULL';
      whereArgs = [];
    } else {
      where = 'isDeleted = 0 AND parentId = ?';
      whereArgs = [parentId];
    }

    final result = await db.query(
      'vault_folders',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'name ASC',
    );
    return result.map((json) => VaultFolder.fromMap(json)).toList();
  }

  Future<List<VaultFolder>> readTrashFolders() async {
    final db = await database;
    final result = await db.query(
      'vault_folders',
      where: 'isDeleted = 1',
      orderBy: 'name ASC',
    );
    return result.map((json) => VaultFolder.fromMap(json)).toList();
  }

  Future<int> renameFolder(int id, String newName) async {
    final db = await database;
    return await db.update(
      'vault_folders',
      {'name': newName},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // Traverse only nodes in the requested state. An active child is never
  // part of a purged subtree, even in a database created by an older build.
  static String _tree(int deleted, {bool sameDeletion = false}) => '''
    WITH RECURSIVE tree(id) AS (
      SELECT id FROM vault_folders WHERE id = ? AND isDeleted = $deleted
      UNION
      SELECT child.id FROM vault_folders child JOIN tree ON child.parentId = tree.id
      WHERE child.isDeleted = $deleted
      ${sameDeletion ? 'AND child.deletedAt IS (SELECT deletedAt FROM vault_folders WHERE id = child.parentId)' : ''}
    )
  ''';

  Future<int> softDeleteFolder(int id) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();
    return db.transaction((tx) async {
      final tree = _tree(0);
      await tx.execute('$tree UPDATE vault_files SET isDeleted = 1, deletedAt = ? '
          'WHERE isDeleted = 0 AND folderId IN (SELECT id FROM tree)', [id, now]);
      await tx.execute('$tree UPDATE vault_folders SET isDeleted = 1, deletedAt = ? '
          'WHERE id IN (SELECT id FROM tree)', [id, now]);
      return 1;
    });
  }

  Future<void> restoreFolderFromTrash(int folderId) async {
    final db = await database;
    await db.transaction((tx) async {
      await tx.rawUpdate('UPDATE vault_folders SET parentId = NULL '
          'WHERE id = ? AND isDeleted = 1 AND parentId NOT IN '
          '(SELECT id FROM vault_folders WHERE isDeleted = 0)', [folderId]);
      final tree = _tree(1, sameDeletion: true);
      await tx.execute('$tree UPDATE vault_files SET isDeleted = 0, deletedAt = NULL '
          'WHERE isDeleted = 1 AND folderId IN (SELECT id FROM tree) AND deletedAt IS '
          '(SELECT deletedAt FROM vault_folders WHERE id = vault_files.folderId)', [folderId]);
      await tx.execute('$tree UPDATE vault_folders SET isDeleted = 0, deletedAt = NULL '
          'WHERE id IN (SELECT id FROM tree)', [folderId]);
    });
  }

  // --- File Operations ---

  Future<VaultFile> create(VaultFile file, {String? checkpoint}) async {
    final id = await _insertEntry('vault_files', file.toMap(), checkpoint);
    return file.copyWith(id: id);
  }

  Future<List<VaultFile>> readActiveFiles({int? folderId}) async {
    final db = await database;
    String where;
    List<dynamic> whereArgs;

    if (folderId == null) {
      where = 'isDeleted = 0 AND folderId IS NULL';
      whereArgs = [];
    } else {
      where = 'isDeleted = 0 AND folderId = ?';
      whereArgs = [folderId];
    }

    final result = await db.query(
      'vault_files',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'createdAt DESC',
    );
    return result.map((json) => VaultFile.fromMap(json)).toList();
  }

  Future<List<VaultFile>> readAllActiveFiles() async {
    final db = await database;
    final result = await db.query(
      'vault_files',
      where: 'isDeleted = 0',
      orderBy: 'createdAt DESC',
    );
    return result.map((json) => VaultFile.fromMap(json)).toList();
  }

  Future<int> moveFileToFolder(int fileId, int? folderId) async {
    final db = await database;
    return await db.update(
      'vault_files',
      {'folderId': folderId},
      where: 'id = ?',
      whereArgs: [fileId],
    );
  }

  Future<List<VaultFile>> readTrashFiles() async {
    final db = await database;
    final result = await db.query(
      'vault_files',
      where: 'isDeleted = 1',
      orderBy: 'deletedAt DESC',
    );
    return result.map((json) => VaultFile.fromMap(json)).toList();
  }

  Future<List<VaultFile>> readOldTrashFiles(Duration maxAge) async {
    final db = await database;
    final cutoff = DateTime.now().subtract(maxAge).toIso8601String();
    final result = await db.query(
      'vault_files',
      where: 'isDeleted = 1 AND deletedAt <= ?',
      whereArgs: [cutoff],
    );
    return result.map((json) => VaultFile.fromMap(json)).toList();
  }

  Future<int> autoPurgeOldFolders(Duration maxAge) async {
    final db = await database;
    final cutoff = DateTime.now().subtract(maxAge).toIso8601String();
    return await db.delete(
      'vault_folders',
      where: 'isDeleted = 1 AND deletedAt <= ? '
          'AND NOT EXISTS (SELECT 1 FROM vault_files WHERE folderId = vault_folders.id) '
          'AND NOT EXISTS (SELECT 1 FROM vault_folders child WHERE child.parentId = vault_folders.id)',
      whereArgs: [cutoff],
    );
  }

  Future<int> softDelete(int id) async {
    final db = await database;
    return await db.update(
      'vault_files',
      {
        'isDeleted': 1,
        'deletedAt': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<int> restoreFromTrash(int id) async {
    final db = await database;
    final fileRows = await db.query('vault_files', columns: ['folderId'], where: 'id = ?', whereArgs: [id]);
    int? folderId;
    if (fileRows.isNotEmpty) {
      folderId = fileRows.first['folderId'] as int?;
    }

    if (folderId != null) {
      final folderRows = await db.query('vault_folders', columns: ['isDeleted'], where: 'id = ?', whereArgs: [folderId]);
      if (folderRows.isEmpty || folderRows.first['isDeleted'] == 1) {
        folderId = null; // Parent folder is in Trash -> Restore to Root Vault
      }
    }

    return await db.update(
      'vault_files',
      {
        'isDeleted': 0,
        'deletedAt': null,
        'folderId': folderId,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<int> deletePermanently(int id) async {
    final db = await database;
    return await db.delete(
      'vault_files',
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<String>> deleteFolderPermanently(int folderId) async {
    final db = await database;
    return db.transaction((tx) async {
      final tree = _tree(1);
      // Also repair stale links left by older builds before removing parents.
      await tx.rawUpdate('$tree UPDATE vault_folders SET parentId = NULL '
          'WHERE isDeleted = 0 AND parentId IN (SELECT id FROM tree)', [folderId]);
      await tx.rawUpdate('$tree UPDATE vault_files SET folderId = NULL '
          'WHERE isDeleted = 0 AND folderId IN (SELECT id FROM tree)', [folderId]);
      final rows = await tx.rawQuery('$tree SELECT encryptedFileName FROM vault_files '
          'WHERE isDeleted = 1 AND folderId IN (SELECT id FROM tree)', [folderId]);
      final names = rows.map((r) => r['encryptedFileName'] as String).toList();
      // Startup cleanup retries unlinks if the process stops after commit.
      await tx.execute('$tree INSERT OR IGNORE INTO rotation_cleanup(name) '
          'SELECT encryptedFileName FROM vault_files WHERE isDeleted = 1 '
          'AND folderId IN (SELECT id FROM tree)', [folderId]);
      await tx.execute('$tree DELETE FROM vault_files WHERE isDeleted = 1 '
          'AND folderId IN (SELECT id FROM tree)', [folderId]);
      await tx.execute('$tree DELETE FROM vault_folders WHERE id IN (SELECT id FROM tree)', [folderId]);
      return names;
    });
  }

  Future<void> close() async {
    final db = await database;
    await db.close();
    _database = null;
  }

  Future<String> getDbPath() async {
    final dbPath = await getDatabasesPath();
    return join(dbPath, Platform.isAndroid ? '$filename.cipher' : filename);
  }

  Future<File?> getDatabaseFile() async {
    final path = await getDbPath();
    final file = File(path);
    if (await file.exists()) {
      return file;
    }
    return null;
  }
}
