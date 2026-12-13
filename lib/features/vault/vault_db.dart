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
      version: 3,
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
  isDeleted INTEGER NOT NULL DEFAULT 0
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
  folderId INTEGER
)
''');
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

  Future<int> renameFolder(int id, String newName) async {
    final db = await instance.database;
    return await db.update(
      'vault_folders',
      {'name': newName},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<int> softDeleteFolder(int id) async {
    final db = await instance.database;
    final now = DateTime.now().toIso8601String();

    await db.update(
      'vault_folders',
      {'isDeleted': 1},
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
    return await db.update(
      'vault_files',
      {
        'isDeleted': 0,
        'deletedAt': null,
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

  Future<void> close() async {
    final db = await instance.database;
    db.close();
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
