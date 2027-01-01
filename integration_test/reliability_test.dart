import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';
import 'package:sqflite/sqflite.dart';
import 'package:veilvault/features/cryptography/file_encryptor.dart';
import 'package:veilvault/features/vault/encrypted_database.dart';
import 'package:veilvault/features/vault/vault_db.dart';
import 'package:veilvault/features/vault/vault_repository.dart';
import 'package:veilvault/features/vault/vault_service.dart';
import 'vault_test.dart' show MemoryDrive;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const platform = MethodChannel('com.example.veilvault/security');
  setUpAll(() async {
    expect(await getDatabasesPath(), contains('com.example.veilvault.integration'));
    await platform.invokeMethod<void>('keepTestScreenOn', true);
  });
  tearDownAll(() => platform.invokeMethod<void>('keepTestScreenOn', false));

  test('1000 synthetic rows migrate and survive a SQLCipher reopen', () async {
    final root = await getDatabasesPath();
    expect(root, contains('com.example.veilvault.integration'));
    final dir = await Directory(root).createTemp('migration-');
    addTearDown(() => dir.delete(recursive: true));
    final path = p.join(dir.path, 'sample.db');
    final schema = await VaultDatabase.inMemory();
    addTearDown(schema.close);
    final tables = await (await schema.database).rawQuery(
        "SELECT sql FROM sqlite_master WHERE type='table' "
        "AND name NOT LIKE 'sqlite_%' AND name != 'android_metadata'");
    Future<void> create(Database db, int version) async {
      for (final table in tables) {
        await db.execute(table['sql'] as String);
      }
    }

    final source = await openDatabase(path, singleInstance: false, version: 6, onCreate: create);
    final batch = source.batch();
    for (int i = 0; i < 1000; i++) {
      batch.insert('vault_files', {
        'originalName': 'migration sample $i', 'encryptedFileName': '$i.enc',
        'size': 100, 'isVideo': 0, 'isSyncedToCloud': 0,
        'createdAt': DateTime.utc(2026).toIso8601String(),
      });
    }
    await batch.commit(noResult: true);
    await source.close();
    final name = 'synthetic_${p.basename(dir.path)}';
    const storage = FlutterSecureStorage();
    addTearDown(() async {
      await storage.delete(key: 'metadata_key_$name');
      await storage.delete(key: 'metadata_key_${name}_active');
    });
    Future<Database> migrate() => openVaultDatabase(path, name,
        create, (_, old, next) async => fail('Unexpected upgrade'), (_) async {});
    final watch = Stopwatch()..start();
    final first = await migrate();
    watch.stop();
    debugPrint('Migration of 1000 records took ${watch.elapsedMilliseconds} ms');
    await first.insert('vault_state', {'name': 'after', 'value': 'new'});
    await first.close();
    expect(await File(path).exists(), isTrue);
    final header = await File('$path.cipher').openRead(0, 16).expand((b) => b).toList();
    expect(header, isNot(orderedEquals(utf8.encode('SQLite format 3\x00'))));
    final again = await migrate();

    expect((await again.query('vault_state')).single['value'], 'new');
    expect((await again.query('vault_files')).length, 1000);
    await again.close();
    final target = File('$path.cipher');
    await target.rename('$path.cipher.saved');
    await expectLater(migrate(), throwsStateError);
    expect(await target.exists(), isFalse);
    await target.create();
    await expectLater(migrate(), throwsStateError);
    expect(await target.length(), 0);
  });

  test('128 MiB synthetic video streams through import and authenticated export', () async {
    final path = await getDatabasesPath();
    expect(path, contains('com.example.veilvault.integration'));
    final dir = await Directory.systemTemp.createTemp('vv-stream-');
    addTearDown(() => dir.delete(recursive: true));
    final input = File(p.join(dir.path, 'synthetic.mp4'));
    final output = File(p.join(dir.path, 'roundtrip.mp4'));
    final encrypted = File(p.join(dir.path, 'staged.enc'));
    const mib = 1024 * 1024;
    final free = await const MethodChannel('com.example.veilvault/security')
        .invokeMethod<int>('freeSpace');
    if (free == null || free < 768 * mib) {
      markTestSkipped('Insufficient scratch space for video test');
      return;
    }
    final sink = await input.open(mode: FileMode.write);
    try {
      final block = Uint8List(mib);
      for (var i = 0; i < mib; i++) {
        block[i] = i % 251;
      }
      for (var i = 0; i < 128; i++) {
        block[0] = i;
        await sink.writeFrom(block);
      }
    } finally {
      await sink.close();
    }
    final digest = await sha256.bind(input.openRead()).first;
    final cipher = FileEncryptor(await SodiumSumoInit.init());
    final timer = Stopwatch()..start();
    await cipher.encryptFile(inputFile: input, outputFile: encrypted, password: 'synthetic',
        expectedDigest: base64Encode(digest.bytes));
    final elapsed = timer.elapsedMilliseconds;
    timer.reset();
    await cipher.decryptFile(encryptedFile: encrypted, outputFile: output, password: 'synthetic');
    final decryptMs = timer.elapsedMilliseconds;
    expect(await output.length(), 128 * mib);
    expect(await sha256.bind(output.openRead()).first, digest);
    debugPrint('128 MiB verified encryption ${elapsed}ms, decryption ${decryptMs}ms');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('Verified move rejects changed bytes and benchmarks 338 small files', () async {
    expect(await getDatabasesPath(), contains('com.example.veilvault.integration'));
    final store = await VaultDatabase.inMemory();
    addTearDown(store.close);
    final repo = VaultRepository(db: store);
    final cipher = FileEncryptor(await SodiumSumoInit.init());
    final service = VaultService(cipher, repo);
    final dir = await service.createImportDirectory();
    addTearDown(() => dir.delete(recursive: true));
    const password = 'only for synthetic samples';
    final setup = Stopwatch()..start();
    await service.rotation.unlock(password);
    expect(cipher.contentKey, isNotNull);
    final media = cipher.mediaPassword(password);
    debugPrint('New vault media key setup took ${setup.elapsedMilliseconds} ms');
    final file = File(p.join(dir.path, 'input'));
    await file.writeAsString('BBBB');
    var removalRequested = false;
    await expectLater(service.encryptAndStoreFile(inputFile: file, password: password,
        sourceDigest: base64Encode(sha256.convert(utf8.encode('AAAA')).bytes),
        deleteOriginal: true, verifiedMove: (_) => removalRequested = true), throwsFormatException);
    expect(removalRequested, isFalse);
    expect(await file.readAsString(), 'BBBB');
    expect(await repo.getAllActiveFiles(), isEmpty);
    final elapsed = Stopwatch()..start();
    final cloud = MemoryDrive();
    final created = <File>[];
    final timings = ImportTimings();
    final sources = <String>[];
    addTearDown(() async {
      for (final item in created) {
        if (await item.exists()) await item.delete();
      }
    });
    for (var i = 0; i < 338; i++) {
      final bytes = List<int>.filled(4096, i % 256);
      await file.writeAsBytes(bytes);
      sources.add(base64Encode(sha256.convert(bytes).bytes));
      final item = await service.encryptAndStoreFile(inputFile: file,
          timings: timings,
          displayName: 'sample-$i.bin', password: password, deleteOriginal: true,
          sourceDigest: sources.last,
          verifiedMove: (_) {});
      created.add((await repo.getLocalEncryptedFile(item))!);
      expect(item.id, isNotNull);
    }
    debugPrint('338 verified 4 KiB imports took ${elapsed.elapsedMilliseconds} ms');
    final total = timings.phases.values.reduce((a, b) => a + b);
    expect(total, greaterThan(0));
    for (final phase in timings.phases.entries) {
      debugPrint('Import ${phase.key}: ${phase.value ~/ 1000} ms '
          '(${(100 * phase.value / total).toStringAsFixed(1)}% of measured work)');
    }
    elapsed.reset();
    for (var i = 0; i < created.length; i++) {
      expect(await cipher.matchesImport(created[i], media, sources[i]), isTrue);
    }
    debugPrint('338 same-session resume checks took ${elapsed.elapsedMilliseconds} ms');
    final sample = created.first;
    final original = await sample.readAsBytes();
    expect(original.first, FileEncryptor.mediaVersion);
    final modified = original.toList();
    modified[modified.length - 1] ^= 1;
    await sample.writeAsBytes(modified);
    await expectLater(cipher.verifiedChecksum(sample, media), throwsA(anything));
    await sample.writeAsBytes(original);
    await expectLater(cipher.verifiedChecksum(sample, 'wrong password'), throwsA(anything));
    elapsed.reset();
    await service.backups.sync(cloud, password, cancelled: () => false, progress: (_, __, ___) {});
    expect(cloud.entries.length, 339);
    debugPrint('338 simulated Drive uploads took ${elapsed.elapsedMilliseconds} ms');
    for (final file in created) {
      await file.rename(p.join(dir.path, p.basename(file.path)));
    }
    elapsed.reset();
    await service.backups.restore(driveService: cloud, password: password);
    expect(await repo.getAllActiveFiles(), hasLength(338));
    for (final file in created) {
      expect(await file.exists(), isTrue);
    }
    debugPrint('338 simulated Drive file repairs took ${elapsed.elapsedMilliseconds} ms');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
