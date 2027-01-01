import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' as cipher;

Future<Database> openVaultDatabase(String path, String name,
    OnDatabaseCreateFn create, OnDatabaseVersionChangeFn upgrade,
    OnDatabaseOpenFn ready) async {
  if (!Platform.isAndroid) {
    return openDatabase(path, version: 6, onCreate: create,
        onUpgrade: upgrade, onOpen: ready);
  }
  const storage = FlutterSecureStorage();
  final slot = 'metadata_key_$name';
  final target = File('$path.cipher');
  final legacy = File(path);
  var key = await storage.read(key: slot);
  final exists = await target.exists();
  final activated = await storage.read(key: '${slot}_active') == 'yes';
  if (activated && !exists) throw StateError('Encrypted vault database is missing');
  if (exists && await target.length() == 0) throw StateError('Empty encrypted database');
  if (!exists && await legacy.exists() && await legacy.length() == 0) {
    throw StateError('Empty legacy database');
  }
  if (key == null) {
    if (exists) throw StateError('Missing vault database key');
    final random = Random.secure();
    key = base64UrlEncode(List.generate(32, (_) => random.nextInt(256)));
    await storage.write(key: slot, value: key);
    if (await storage.read(key: slot) != key) {
      throw StateError('Could not persist vault database key');
    }
  }
  if (key.isEmpty) throw StateError('Invalid vault database key');
  Future<void> rejectEmpty(Database db, int version) async {
    throw StateError('Refusing to initialize an existing vault database');
  }

  Future<Database> open(String file, {bool initialize = false}) => cipher.openDatabase(file,
      password: key, singleInstance: false, version: 6,
      onCreate: initialize ? create : rejectEmpty, onUpgrade: upgrade, onConfigure: (db) async {
        if ((await db.rawQuery('PRAGMA cipher_version')).isEmpty) {
          throw StateError('SQLCipher unavailable');
        }
        await db.rawQuery('PRAGMA journal_mode = DELETE');
      });

  final staging = '${target.path}.staging';
  if (!exists) {
    if (await File(staging).exists()) await deleteDatabase(staging);
    final destination = await open(staging, initialize: true);
    try {
      if (await legacy.exists()) {
        final source = await openDatabase(path, version: 6, singleInstance: false,
            onCreate: rejectEmpty, onUpgrade: upgrade, onOpen: ready);
        try {
          await source.transaction((src) => destination.transaction((dst) async {
            const tables = ['vault_folders', 'vault_files', 'rotation_cleanup',
              'sync_log', 'vault_state', 'sqlite_sequence'];
            final schema = await src.rawQuery(
                "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name != 'android_metadata'");
            if (schema.any((r) => !tables.contains(r['name']))) {
              throw StateError('Unexpected vault table');
            }
            for (final table in tables) {
              await dst.delete(table);
              int? cursor;
              while (true) {
                final rows = await src.rawQuery('SELECT rowid AS _cursor, * FROM $table '
                    '${cursor == null ? "" : "WHERE rowid > ?"} ORDER BY rowid LIMIT 128',
                    cursor == null ? [] : [cursor]);
                if (rows.isEmpty) break;
                cursor = rows.last['_cursor'] as int;
                final batch = dst.batch();
                for (final row in rows) {
                  batch.insert(table, Map.of(row)..remove('_cursor'));
                }
                await batch.commit(noResult: true);
              }
            }
          }));
        } finally {
          await source.close();
        }
      }
    } finally {
      await destination.close();
    }
    final check = await open(staging);
    try {
      if ((await check.rawQuery('PRAGMA integrity_check')).single.values.single != 'ok') {
        throw StateError('Vault database verification failed');
      }
      if (await legacy.exists()) await _compare(legacy.path, check);
    } finally {
      await check.close();
    }
    await File(staging).rename(target.path);
  }
  final result = await open(target.path);
  try {
    // Once published, only the encrypted database is authoritative.
    final requiredTables = await result.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name IN "
        "('vault_files','vault_folders','vault_state','sync_log','rotation_cleanup')");
    if (requiredTables.length != 5) throw StateError('Incomplete vault schema');
    await ready(result);
    if (!activated) {
      await storage.write(key: '${slot}_active', value: 'yes');
    }
    return result;
  } catch (_) {
    await result.close();
    rethrow;
  }
}

Future<void> _compare(String source, Database target) async {
  final original = await openDatabase(source, readOnly: true, singleInstance: false);
  try {
    for (final table in ['vault_files', 'vault_folders', 'vault_state',
        'sync_log', 'rotation_cleanup', 'sqlite_sequence']) {
      final order = switch (table) {
        'vault_state' || 'rotation_cleanup' || 'sqlite_sequence' => 'name',
        _ => 'id',
      };
      Object? last;
      while (true) {
        Future<List<Map<String, Object?>>> page(Database db) => db.query(table,
            where: last == null ? null : '$order > ?',
            whereArgs: last == null ? null : [last], orderBy: order, limit: 128);
        final before = await page(original);
        final after = await page(target);
        if (before.length != after.length) throw StateError('Vault row count mismatch');
        for (var i = 0; i < before.length; i++) {
          if (before[i].length != after[i].length ||
              before[i].keys.any((k) => !after[i].containsKey(k) || before[i][k] != after[i][k])) {
            throw StateError('Vault metadata mismatch');
          }
        }
        if (before.isEmpty) break;
        last = before.last[order];
      }
    }
  } finally {
    await original.close();
  }
}
