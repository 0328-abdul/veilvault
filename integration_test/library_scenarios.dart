import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';
import 'package:veilvault/features/cryptography/file_encryptor.dart';
import 'package:veilvault/models/vault_file.dart';
import 'package:veilvault/features/vault/vault_repository.dart';
import 'package:veilvault/features/vault/vault_service.dart';

void main() {
  testWidgets('Paged library, encrypted thumbnail, retained source and interrupted import', (_) async {
    final repo = VaultRepository();
    final db = await repo.database.database;
    expect(db.path, contains('com.example.veilvault.integration'));
    final service = VaultService(FileEncryptor(await SodiumSumoInit.init()), repo);
    final dir = await service.createImportDirectory();
    final original = File(p.join(dir.path, 'same-name.png'));
    await original.writeAsBytes(image.encodePng(image.Image(width: 60, height: 45)));
    const password = 'test media passphrase';
    bool retained = false;
    final item = await service.encryptAndStoreFile(
      inputFile: original, password: password, deleteOriginal: true,
      onOriginalRetained: () => retained = true,
    );
    expect(retained, isTrue);
    expect(await original.exists(), isTrue);
    final thumb = await service.gallery.thumbnail(item, password, () => true);
    expect(thumb, isNotNull);
    expect(image.decodeJpg(thumb!)!.width, 192);
    final onDisk = File(p.join(await repo.vaultDirectoryPath, 'thumbs', item.encryptedFileName));
    expect(await onDisk.readAsBytes(), isNot(equals(thumb)));
    expect(await service.gallery.thumbnail(item, password, () => true), orderedEquals(thumb));
    await repo.deleteFilePermanently(item);
    expect(await onDisk.exists(), isFalse);

    await expectLater(service.encryptAndStoreFile(
        inputFile: File(p.join(dir.path, 'missing.png')), password: password), throwsA(isA<FileSystemException>()));
    expect(await repo.getAllActiveFiles(), isEmpty);
    final before = ProcessInfo.currentRss;
    final watch = Stopwatch()..start();
    final batch = db.batch();
    for (int i = 0; i < 10000; i++) {
      batch.insert('vault_files', {
        'originalName': 'synthetic-$i.jpg', 'encryptedFileName': 'bench-$i.enc',
        'size': i + 1, 'createdAt': DateTime.utc(2025).toIso8601String(),
        'isVideo': 0, 'isSyncedToCloud': 0,
      });
    }
    await batch.commit(noResult: true);
    final insert = watch.elapsedMilliseconds;
    watch.reset();
    final page = await service.gallery.page(folder: null, global: false, favorites: false,
        query: '', sort: 'Recent', limit: 60);
    final elapsed = watch.elapsedMilliseconds;
    expect(page.length, 60);
    expect(page.first.originalName, 'synthetic-9999.jpg');
    final next = await service.gallery.page(folder: null, global: false, favorites: false,
        query: '', sort: 'Recent', limit: 60, after: page.last, category: VaultFileCategory.image);
    expect(next.first.originalName, 'synthetic-9939.jpg');
    expect(page.map((e) => e.id).toSet().intersection(next.map((e) => e.id).toSet()), isEmpty);
    // ignore: avoid_print
    print('10k synthetic records: insert ${insert}ms, 60-item page ${elapsed}ms, RSS change ${ProcessInfo.currentRss - before} bytes, peak ${ProcessInfo.maxRss} bytes');
    await db.delete('vault_files', where: 'encryptedFileName LIKE ?', whereArgs: ['bench-%.enc']);
    await dir.delete(recursive: true);
  });
}
