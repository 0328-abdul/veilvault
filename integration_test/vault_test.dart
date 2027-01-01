import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';
import 'package:sqflite/sqflite.dart';
import 'package:veilvault/features/cloud_sync/drive_service.dart';
import 'package:veilvault/features/cloud_sync/portable_backup.dart';
import 'package:veilvault/features/auth/auth_service.dart';
import 'package:veilvault/features/cryptography/file_encryptor.dart';
import 'package:veilvault/features/vault/vault_repository.dart';
import 'package:veilvault/features/vault/vault_db.dart';
import 'package:veilvault/features/vault/vault_service.dart';

class MemoryDrive extends Fake implements DriveService {
  final payloads = <String, List<int>>{};
  final entries = <drive.File>[];

  @override
  Future<List<drive.File>> listEncryptedBackups() async => entries.toList();

  @override
  Future<drive.File> uploadEncryptedFile(File file, {String? name, String? replaceId}) async {
    final bytes = await file.readAsBytes();
    final id = replaceId ?? entries.length.toString();
    payloads[id] = bytes;
    final item = drive.File()
      ..name = name ?? p.basename(file.path)
      ..id = id
      ..size = bytes.length.toString()
      ..modifiedTime = DateTime.now()
      ..sha256Checksum = sha256.convert(bytes).toString();
    entries.removeWhere((entry) => entry.id == id);
    entries.add(item);
    return item;
  }

  @override
  Future<void> downloadListed(drive.File entry, File destination) =>
      downloadEncryptedFile(fileId: entry.id!, destinationFile: destination);

  @override
  Future<void> downloadEncryptedFile({required String fileId, required File destinationFile}) async {
    await destinationFile.writeAsBytes(payloads[fileId]!);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Authenticated multi-chunk backup, failed recovery and safe merge', (tester) async {
    expect(await getDatabasesPath(), contains('com.example.veilvault.integration'));
    final store = await VaultDatabase.inMemory();
    addTearDown(store.close);
    final repo = VaultRepository(db: store);
    final db = await store.database;
    expect(await repo.getAllActiveFiles(), isEmpty);
    final cipher = FileEncryptor(await SodiumSumoInit.init());
    final service = VaultService(cipher, repo);
    final cloud = MemoryDrive();
    const password = 'integration test only';
    final auth = AuthService(sodium: cipher.sodium, database: store);
    final slot = 'fixture_${DateTime.now().microsecondsSinceEpoch}';
    await db.insert('vault_state', {'name': 'credentials', 'value': slot});
    await auth.prepareCredential(password, slot);
    addTearDown(() async {
      final active = await store.credentialSlot();
      if (active == slot || active.startsWith('credential_')) await auth.removeCredential(active);
    });
    expect(await auth.verifyPassword(password), isTrue);
    final dir = await service.createImportDirectory();
    final input = File(p.join(dir.path, 'private-example.jpg'));
    final bytes = List.generate(1048700, (i) => i % 251);
    await input.writeAsBytes(bytes);
    final folder = await repo.createFolder('Backup folder');
    final file = await service.encryptAndStoreFile(
        inputFile: input, password: password, folderId: folder.id);
    await service.backups.sync(cloud, password, cancelled: () => false, progress: (_, __, ___) {});
    expect(cloud.entries.length, 2);
    await service.rotation.unlock(password);
    expect(cipher.contentKey, isNull);
    expect(cloud.entries.last.name, DriveService.indexName);
    expect(utf8.decode(cloud.payloads['1']!, allowMalformed: true), isNot(contains('private-example')));
    // The previous release uploaded a raw SQLite index. Build that layout
    // independently of the current JSON serializer and exercise the fallback.
    final legacyPath = p.join(dir.path, 'legacy.db');
    final legacy = await openDatabase(legacyPath, singleInstance: false);
    await legacy.execute('CREATE TABLE vault_folders(id INTEGER, name TEXT, parentId INTEGER, createdAt TEXT, isDeleted INTEGER)');
    await legacy.execute('CREATE TABLE vault_files(id INTEGER, originalName TEXT, encryptedFileName TEXT, size INTEGER, isVideo INTEGER, createdAt TEXT, isSyncedToCloud INTEGER, isDeleted INTEGER, deletedAt TEXT, folderId INTEGER)');
    await legacy.insert('vault_folders', folder.toMap());
    await legacy.insert('vault_files', file.toMap()..remove('favorite'));
    await legacy.close();
    final legacyRecord = await cloud.uploadEncryptedFile(File(legacyPath), name: 'vault.db');
    await repo.deleteFilePermanently(file);
    await service.backups.restore(driveService: cloud, password: password, indexId: legacyRecord.id);
    expect((await repo.getAllActiveFiles()).single.originalName, file.originalName);
    await repo.deleteFilePermanently((await repo.getAllActiveFiles()).single);
    final other = await service.encryptAndStoreFile(inputFile: input, password: password);
    Future<void> recover(String key) => service.backups.restore(driveService: cloud, password: key);
    await expectLater(recover('different'), throwsA(anything));
    expect((await repo.getAllActiveFiles()).single.id, other.id);
    final payload = cloud.payloads['0']!;
    payload[80] ^= 1;
    await expectLater(recover(password), throwsA(anything));
    expect((await repo.getAllActiveFiles()).single.id, other.id);
    payload[80] ^= 1;
    await recover(password);
    await recover(password);
    final restored = await repo.getAllActiveFiles();
    expect(restored.length, 2);
    final recovered = restored.singleWhere((entry) => entry.encryptedFileName == file.encryptedFileName);
    expect(recovered.folderId, folder.id);
    final output = await service.decryptForViewing(vaultFile: recovered, password: password);
    expect(sha256.convert(await output.readAsBytes()), sha256.convert(bytes));
    await service.secureCleanup(output);
    final damaged = (await repo.getLocalEncryptedFile(recovered))!;
    await damaged.writeAsBytes([1, 2, 3]);
    payload[80] ^= 1;
    await expectLater(recover(password), throwsA(anything));
    expect(await damaged.readAsBytes(), [1, 2, 3]);
    payload[80] ^= 1;
    await recover(password);
    expect(await damaged.readAsBytes(), orderedEquals(payload));
    final matches = await service.gallery.duplicates(password, () => false);
    expect(matches, hasLength(2));
    await service.gallery.favorite(recovered);
    expect((await service.gallery.page(folder: null, global: true, favorites: true,
        query: 'private', sort: 'Name', limit: 5)).single.id, recovered.id);

    final saved = File(p.join(dir.path, 'portable.vvpk'));
    await service.backups.exportPortable(password, () => false, (archive) async {
      await archive.copy(saved.path);
    });
    final portable = PortableBackup(saved);
    expect(await portable.listEncryptedBackups(), hasLength(3));
    const next = 'replacement passphrase';
    await expectLater(service.rotation.change(auth, password, next, () => true, (_, __) {}),
        throwsStateError);
    expect(await auth.verifyPassword(password), isTrue);
    await service.rotation.change(auth, password, next, () => false, (_, __) {});
    expect(await auth.verifyPassword(next), isTrue);
    expect(await auth.verifyPassword(password), isFalse);
    final newFiles = await repo.getAllActiveFiles();
    for (final item in newFiles) {
      final rotated = (await repo.getLocalEncryptedFile(item))!;
      expect(await rotated.openRead(0, 1).first, [FileEncryptor.mediaVersion]);
      final plain = await service.decryptForViewing(vaultFile: item, password: next);
      expect(sha256.convert(await plain.readAsBytes()), sha256.convert(bytes));
      await service.secureCleanup(plain);
      await repo.deleteFilePermanently(item);
    }
    await service.backups.restore(driveService: portable, password: next, backupPassword: password);
    expect(await repo.getAllActiveFiles(), hasLength(2));
    final before = await repo.getAllActiveFiles();
    final snapshot = File(p.join(dir.path, 'version3.vvpk'));
    await service.backups.exportPortable(next, () => false, (archive) async {
      await archive.copy(snapshot.path);
    });
    const updated = 'another test password';
    await service.rotation.change(auth, next, updated, () => false, (_, __) {},
        rotateMedia: false);
    expect(await auth.verifyPassword(updated), isTrue);
    expect(await auth.verifyPassword(next), isFalse);
    final reopened = VaultService(FileEncryptor(cipher.sodium), repo);
    await reopened.rotation.unlock(updated);
    expect((await repo.getAllActiveFiles()).map((e) => e.encryptedFileName),
        unorderedEquals(before.map((e) => e.encryptedFileName)));
    for (final item in before) {
      final plain = await reopened.decryptForViewing(vaultFile: item, password: updated);
      expect(sha256.convert(await plain.readAsBytes()), sha256.convert(bytes));
      await reopened.secureCleanup(plain);
      await repo.deleteFilePermanently(item);
    }
    await reopened.backups.restore(driveService: PortableBackup(snapshot),
        password: updated, backupPassword: next);
    expect(await repo.getAllActiveFiles(), hasLength(2));
    for (final item in await repo.getAllActiveFiles()) {
      await repo.deleteFilePermanently(item);
    }
    await repo.deleteFolder(folder.id!);
    await repo.deleteFolderPermanently(folder);
    await dir.delete(recursive: true);
  });
}
