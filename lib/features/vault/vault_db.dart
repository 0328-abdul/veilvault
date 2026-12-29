import 'dart:io';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import '../../models/vault_file.dart';
import '../../models/vault_folder.dart';

class VaultDatabase {
  static final VaultDatabase instance = VaultDatabase._init();
  static Database? _database;

  VaultDatabase._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('vault.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);

    return await openDatabase(
      path,
      version: 6,
      onCreate: _createDB,
      onUpgrade: _onUpgrade,
    );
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

  Future<void> recordSync(String name, String event) async {
    final db = await database;
    await db.transaction((tx) async {
      await tx.insert('sync_log', {
        'blob': name, 'action': event, 'at': DateTime.now().toUtc().toIso8601String(),
      });
      await tx.rawDelete('DELETE FROM sync_log WHERE id <= (SELECT max(id) - 10000 FROM sync_log)');
    });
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

  Future<VaultFolder> createFolder(VaultFolder folder) async {
    final db = await instance.database;
    final id = await db.insert('vault_folders', folder.toMap());
    return folder.copyWith(id: id);
  }

  Future<List<VaultFolder>> readActiveFolders({int? parentId}) async {
    final db = await instance.database;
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
    final db = await instance.database;
    final result = await db.query(
      'vault_folders',
      where: 'isDeleted = 1',
      orderBy: 'name ASC',
    );
    return result.map((json) => VaultFolder.fromMap(json)).toList();
  }

  Future<int> renameFolder(int id, String newName) async {
    final db = await instance.database;
    return await db.update(
      'vault_folders',
      {'name': newName},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<VaultFile>> getAllFilesByFolderRecursive(int folderId) async {
    final db = await instance.database;
    final List<VaultFile> result = [];

    final fileRows = await db.query(
      'vault_files',
      where: 'folderId = ?',
      whereArgs: [folderId],
    );
    result.addAll(fileRows.map((json) => VaultFile.fromMap(json)));

    final subfolderRows = await db.query(
      'vault_folders',
      where: 'parentId = ?',
      whereArgs: [folderId],
    );
    for (var sub in subfolderRows) {
      final subId = sub['id'] as int;
      result.addAll(await getAllFilesByFolderRecursive(subId));
    }

    return result;
  }

  Future<int> softDeleteFolder(int id) async {
    final db = await instance.database;
    final now = DateTime.now().toIso8601String();

    await db.update(
      'vault_folders',
      {'isDeleted': 1, 'deletedAt': now},
      where: 'id = ?',
      whereArgs: [id],
    );

    await db.update(
      'vault_files',
      {
        'isDeleted': 1,
        'deletedAt': now,
      },
      where: 'folderId = ?',
      whereArgs: [id],
    );

    final subfolders = await db.query(
      'vault_folders',
      columns: ['id'],
      where: 'parentId = ? AND isDeleted = 0',
      whereArgs: [id],
    );

    for (var sub in subfolders) {
      final subId = sub['id'] as int;
      await softDeleteFolder(subId);
    }

    return 1;
  }

  Future<void> restoreFolderFromTrash(int folderId) async {
    final db = await instance.database;
    await db.update(
      'vault_folders',
      {'isDeleted': 0, 'deletedAt': null},
      where: 'id = ?',
      whereArgs: [folderId],
    );

    await db.update(
      'vault_files',
      {
        'isDeleted': 0,
        'deletedAt': null,
      },
      where: 'folderId = ?',
      whereArgs: [folderId],
    );

    final subfolders = await db.query(
      'vault_folders',
      columns: ['id'],
      where: 'parentId = ? AND isDeleted = 1',
      whereArgs: [folderId],
    );

    for (var sub in subfolders) {
      final subId = sub['id'] as int;
      await restoreFolderFromTrash(subId);
    }
  }

  // --- File Operations ---

  Future<VaultFile> create(VaultFile file) async {
    final db = await instance.database;
    final id = await db.insert('vault_files', file.toMap());
    return file.copyWith(id: id);
  }

  Future<List<VaultFile>> readActiveFiles({int? folderId}) async {
    final db = await instance.database;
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
    final db = await instance.database;
    final result = await db.query(
      'vault_files',
      where: 'isDeleted = 0',
      orderBy: 'createdAt DESC',
    );
    return result.map((json) => VaultFile.fromMap(json)).toList();
  }

  Future<int> moveFileToFolder(int fileId, int? folderId) async {
    final db = await instance.database;
    return await db.update(
      'vault_files',
      {'folderId': folderId},
      where: 'id = ?',
      whereArgs: [fileId],
    );
  }

  Future<List<VaultFile>> readTrashFiles() async {
    final db = await instance.database;
    final result = await db.query(
      'vault_files',
      where: 'isDeleted = 1',
      orderBy: 'deletedAt DESC',
    );
    return result.map((json) => VaultFile.fromMap(json)).toList();
  }

  Future<List<VaultFile>> readOldTrashFiles(Duration maxAge) async {
    final db = await instance.database;
    final cutoff = DateTime.now().subtract(maxAge).toIso8601String();
    final result = await db.query(
      'vault_files',
      where: 'isDeleted = 1 AND deletedAt <= ?',
      whereArgs: [cutoff],
    );
    return result.map((json) => VaultFile.fromMap(json)).toList();
  }

  Future<int> autoPurgeOldFolders(Duration maxAge) async {
    final db = await instance.database;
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
    final db = await instance.database;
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
    final db = await instance.database;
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
    final db = await instance.database;
    return await db.delete(
      'vault_files',
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<int> deleteFolderPermanently(int folderId) async {
    final db = await instance.database;
    final files = await db.query('vault_files', columns: ['id'], where: 'folderId = ?', whereArgs: [folderId]);
    for (var f in files) {
      await deletePermanently(f['id'] as int);
    }
    final subs = await db.query('vault_folders', columns: ['id'], where: 'parentId = ?', whereArgs: [folderId]);
    for (var s in subs) {
      await deleteFolderPermanently(s['id'] as int);
    }
    return await db.delete('vault_folders', where: 'id = ?', whereArgs: [folderId]);
  }

  Future<void> close() async {
    final db = await instance.database;
    await db.close();
    _database = null;
  }

  Future<String> getDbPath() async {
    final dbPath = await getDatabasesPath();
    return join(dbPath, 'vault.db');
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
