import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:veilvault/features/cloud_sync/backup_controller.dart';
import 'package:veilvault/models/vault_file.dart';
import 'package:veilvault/models/vault_folder.dart';

class MemoryBatch extends Fake implements Batch {
  final MemoryTransaction tx;
  MemoryBatch(this.tx);
  final pending = <(String, Map<String, Object?>)>[];

  @override
  int get length => pending.length;

  @override
  void insert(String table, Map<String, Object?> values,
      {String? nullColumnHack, ConflictAlgorithm? conflictAlgorithm}) {
    pending.add((table, values));
  }

  @override
  Future<List<Object?>> commit({bool? exclusive, bool? noResult, bool? continueOnError}) async {
    for (final (table, values) in pending) {
      await tx.insert(table, values);
    }
    pending.clear();
    return [];
  }
}

class MemoryTransaction extends Fake implements Transaction {
  @override
  Batch batch() => MemoryBatch(this);

  final tables = <String, List<Map<String, Object?>>>{
    'vault_files': [],
    'vault_folders': [],
  };

  @override
  Future<List<Map<String, Object?>>> query(String table, {
    bool? distinct, List<String>? columns, String? where, List<Object?>? whereArgs,
    String? groupBy, String? having, String? orderBy, int? limit, int? offset,
  }) async {
    if (whereArgs == null) return tables[table]!;
    return tables[table]!.where((row) =>
        row['name'] == whereArgs[0] && row['parentId'] == (whereArgs.length > 1 ? whereArgs[1] : null) &&
        row['isDeleted'] == 0).toList();
  }

  @override
  Future<int> insert(String table, Map<String, Object?> values, {
    String? nullColumnHack, ConflictAlgorithm? conflictAlgorithm,
  }) async {
    final id = 100 + tables[table]!.length;
    tables[table]!.add({...values, 'id': id});
    return id;
  }
}

void main() {
  final time = DateTime.utc(2026);
  final parent = VaultFolder(id: 1, name: 'Parent', createdAt: time);
  final child = VaultFolder(id: 2, name: 'Child', createdAt: time, parentId: 1);
  final file = VaultFile(id: 4, originalName: 'a.jpg', encryptedFileName: 'a.enc',
      size: 1234, isVideo: false, folderId: 2, createdAt: time);

  test('Restore remaps IDs and preserves local entries on repeated merges', () async {
    final tx = MemoryTransaction();
    await tx.insert('vault_files', {'encryptedFileName': 'local.enc'});
    final snapshot = BackupIndex([child, parent], [file]);
    await snapshot.merge(tx);
    await snapshot.merge(tx);
    expect(tx.tables['vault_folders'], hasLength(2));
    expect(tx.tables['vault_folders']!.last['parentId'], 100);
    expect(tx.tables['vault_files'], hasLength(2));
    expect(tx.tables['vault_files']!.first['encryptedFileName'], 'local.enc');
    expect(tx.tables['vault_files']!.last['folderId'], 101);
  });

  test('A cyclic folder graph cannot be restored', () async {
    final snapshot = BackupIndex([child, parent.copyWith(parentId: 2)], [file]);
    await expectLater(snapshot.merge(MemoryTransaction()), throwsFormatException);
  });
}
