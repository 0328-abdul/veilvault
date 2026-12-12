import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import '../../models/vault_file.dart';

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
      version: 2,
      onCreate: _createDB,
      onUpgrade: _onUpgrade,
    );
  }

  Future<void> _createDB(Database db, int version) async {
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
  deletedAt TEXT
)
''');
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE vault_files ADD COLUMN isDeleted INTEGER NOT NULL DEFAULT 0');
      await db.execute('ALTER TABLE vault_files ADD COLUMN deletedAt TEXT');
    }
  }

  Future<VaultFile> create(VaultFile file) async {
    final db = await instance.database;
    final id = await db.insert('vault_files', file.toMap());
    return file.copyWith(id: id);
  }

  Future<List<VaultFile>> readActiveFiles() async {
    final db = await instance.database;
    final result = await db.query(
      'vault_files',
      where: 'isDeleted = 0',
      orderBy: 'createdAt DESC',
    );
    return result.map((json) => VaultFile.fromMap(json)).toList();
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
  }
}
