import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:veilvault/features/vault/import_checkpoint.dart';
import 'package:veilvault/features/vault/legacy_archive.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:veilvault/features/vault/cache_maintenance.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:veilvault/features/cryptography/file_encryptor.dart';
import 'package:veilvault/features/vault/vault_db.dart';
import 'package:veilvault/features/vault/vault_repository.dart';
import 'package:veilvault/features/vault/vault_service.dart';
import 'vault_test.dart' show MemoryDrive;

class _CountingCipher extends FileEncryptor {
  _CountingCipher(super.sodium);
  int fullChecks = 0;

  @override
  Future<String> fingerprint(File input, String password) {
    fullChecks++;
    return super.fingerprint(input, password);
  }
}

class _ScratchRepo extends VaultRepository {
  _ScratchRepo(this.root, VaultDatabase db) : super(db: db);
  final Directory root;

  @override
  Future<String> get vaultDirectoryPath async =>
      (await Directory(p.join(root.path, 'encrypted_vault')).create()).path;
  @override
  Future<String> get tempDecryptedDirectoryPath async =>
      (await Directory(p.join(root.path, 'vault_temp')).create()).path;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('vv-storage-');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<File> seed(String relative, {int bytes = 8, int days = 0}) async {
    final file = File(p.join(root.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List.filled(bytes, 7));
    await file.setLastModified(DateTime.now().subtract(Duration(days: days)));
    return file;
  }

  test('Legacy cleanup requires matching archive, confirmation and unchanged source', () async {
    final file = await File(p.join(root.path, 'old.db')).writeAsString('synthetic metadata');
    final cipher = FileEncryptor(await SodiumSumoInit.init());
    final legacy = LegacyArchive(file, cipher, () async => true);
    const password = 'test-archive-password';
    expect(await legacy.cleanup(password, () async => false, () => true), isFalse);
    expect(await file.exists(), isTrue);
    expect(await legacy.archive.exists(), isTrue);
    await expectLater(legacy.cleanup(password, () async {
      await file.writeAsString('changed');
      return true;
    }, () => true), throwsStateError);
    expect(await file.readAsString(), 'changed');
    await file.writeAsString('synthetic metadata');
    await expectLater(legacy.cleanup('wrong', () async => true, () => true), throwsA(anything));
    expect(await file.exists(), isTrue);
    expect(await legacy.cleanup(password, () async => true, () => true), isTrue);
    expect(await file.exists(), isFalse);
    expect(await legacy.archive.exists(), isTrue);
  });

  test('Restore verification rejects different bytes and different credentials', () async {
    final cipher = FileEncryptor(await SodiumSumoInit.init());
    final plain = await File(p.join(root.path, 'plain')).writeAsString('synthetic');
    final target = File(p.join(root.path, 'target'));
    await cipher.encryptFile(inputFile: plain, outputFile: target, password: 'test');
    await cipher.verifiedChecksum(target, 'test');
    final copy = await target.copy(p.join(root.path, 'download'));
    await cipher.verifyRestore(copy, target, 'test');
    await expectLater(cipher.verifyRestore(copy, target, 'wrong'), throwsA(anything));
    final bytes = await copy.readAsBytes();
    bytes.last ^= 1;
    await copy.writeAsBytes(bytes);
    await expectLater(cipher.verifyRestore(copy, target, 'test'), throwsA(anything));
  });

  test('Mixed media versions reopen and reject tampered headers and unrelated keys', () async {
    final db = await VaultDatabase.inMemory();
    addTearDown(db.close);
    final repo = _ScratchRepo(root, db);
    final cipher = FileEncryptor(await SodiumSumoInit.init());
    final service = VaultService(cipher, repo);
    const password = 'test-only password';
    await service.rotation.unlock(password);
    final media = cipher.mediaPassword(password);
    final input = await seed('source', bytes: 4096);
    final old = File(p.join(root.path, 'v1'));
    await cipher.encryptFile(inputFile: input, outputFile: old, password: media);
    expect((await old.readAsBytes()).first, FileEncryptor.version);
    final item = await service.encryptAndStoreFile(inputFile: input, password: password);
    final saved = (await repo.getLocalEncryptedFile(item))!;
    final bytes = await saved.readAsBytes();
    expect(bytes.first, FileEncryptor.mediaVersion);
    final reopened = FileEncryptor(cipher.sodium);
    await VaultService(reopened, repo).rotation.unlock(password);
    expect(reopened.mediaPassword(password), media);
    final expected = (await sha256.bind(input.openRead()).first).toString();
    for (final file in [old, saved]) {
      expect(await reopened.fingerprint(file, media), expected);
      expect(await reopened.verifiedChecksum(file, media),
          (await sha256.bind(file.openRead()).first).toString());
    }
    final cloud = MemoryDrive();
    await service.backups.sync(cloud, password, cancelled: () => false, progress: (_, __, ___) {});
    final otherDb = await VaultDatabase.inMemory();
    addTearDown(otherDb.close);
    final otherRoot = await root.createTemp('other-');
    final otherRepo = _ScratchRepo(otherRoot, otherDb);
    final otherCipher = FileEncryptor(cipher.sodium);
    final other = VaultService(otherCipher, otherRepo);
    await other.rotation.unlock(password);
    final otherMedia = otherCipher.mediaPassword(password);
    expect(otherMedia, isNot(media));
    await expectLater(otherCipher.fingerprint(saved, otherMedia), throwsA(anything));
    await other.backups.restore(driveService: cloud, password: password);
    final copy = (await otherRepo.getLocalEncryptedFile((await otherRepo.getAllActiveFiles()).single))!;
    expect(await otherCipher.fingerprint(copy, otherMedia), expected);
    for (final position in [0, 1, bytes.length - 1]) {
      final bad = bytes.toList();
      bad[position] ^= 1;
      await saved.writeAsBytes(bad);
      await expectLater(reopened.fingerprint(saved, media), throwsA(anything));
    }
    await saved.writeAsBytes([FileEncryptor.version, ...bytes.skip(1)]);
    await expectLater(reopened.fingerprint(saved, media), throwsA(anything));
  });

  test('Resume authenticates saved bytes and detects same-size damage', () async {
    final db = await VaultDatabase.inMemory();
    addTearDown(db.close);
    final repo = _ScratchRepo(root, db);
    final cipher = _CountingCipher(await SodiumSumoInit.init());
    final service = VaultService(cipher, repo);
    final input = await seed('original', bytes: 2048);
    final digest = base64Encode((await sha256.bind(input.openRead()).first).bytes);
    final checkpoint = ImportCheckpoint(repo, 'test', null);
    for (final (folder, move) in [(true, true), (false, false), (true, false)]) {
      await checkpoint.remember(parent: null, folder: folder, move: move,
          hidden: false, autoResume: true);
      final pending = await ImportCheckpoint.pending(repo);
      expect(pending!['autoResume'], folder && !move);
      await ImportCheckpoint.dismiss(repo, pending);
      expect(await ImportCheckpoint.pending(repo), isNull);
    }
    final folderMarker = checkpoint.marker(['root']);
    final folder = await service.createFolder('Resumed', checkpoint: folderMarker);
    await checkpoint.load();
    expect(await checkpoint.folder(folderMarker, null), folder.id);
    expect(await checkpoint.folder(folderMarker, folder.id), isNull);
    final marker = checkpoint.marker(['file', digest]);
    final item = await service.encryptAndStoreFile(inputFile: input, password: 'test',
        checkpoint: marker, sourceDigest: digest);
    await checkpoint.load();
    Future<bool> saved(String hash) => checkpoint.alreadySaved(marker, null, cipher, 'test', hash);
    expect(await saved(digest), isTrue);
    expect(cipher.fullChecks, 0);
    await expectLater(checkpoint.alreadySaved(marker, null, cipher, 'wrong', digest),
        throwsA(anything));
    expect(cipher.fullChecks, 1);
    await expectLater(saved(base64Encode(sha256.convert([1]).bytes)), throwsFormatException);
    final target = (await repo.getLocalEncryptedFile(item))!;
    final bytes = await target.readAsBytes();
    bytes.last ^= 1;
    await target.writeAsBytes(bytes);
    await expectLater(saved(digest), throwsA(anything));
    bytes.last ^= 1;
    await target.writeAsBytes(bytes);
    cipher.endSession();
    final checks = cipher.fullChecks;
    expect(await saved(digest), isTrue);
    expect(cipher.fullChecks, checks + 1);
    expect(await input.length(), 2048);
  });

  test('Cancelled import, failed restore and viewing release only scratch files', () async {
    final db = await VaultDatabase.inMemory();
    addTearDown(db.close);
    final repo = _ScratchRepo(root, db);
    final service = VaultService(FileEncryptor(await SodiumSumoInit.init()), repo);
    const password = 'synthetic cache test';
    final input = await seed('input.txt', bytes: 500);
    final vault = Directory(await repo.vaultDirectoryPath);
    final scratch = Directory(await repo.tempDecryptedDirectoryPath);
    await expectLater(service.encryptAndStoreFile(inputFile: input, password: password,
        cancelled: () => true), throwsStateError);
    expect(await input.exists(), isTrue);
    expect(await vault.list().isEmpty, isTrue);
    expect(await scratch.list().isEmpty, isTrue);
    final item = await service.encryptAndStoreFile(inputFile: input, password: password);
    final plain = await service.decryptForViewing(vaultFile: item, password: password);
    expect(await plain.length(), 500);
    await service.secureCleanup(plain);
    expect(await plain.exists(), isFalse);
    final live = await seed('vault_temp/import-live/sub/input', bytes: 16);
    final remote = MemoryDrive();
    await service.backups.sync(remote, password, cancelled: () => false, progress: (_, __, ___) {});
    await repo.deleteFilePermanently(item);
    await expectLater(service.backups.restore(driveService: remote, password: password,
        onProgress: (done, total, _) {
          if (done == 1) service.backups.cancel();
        }), throwsStateError);
    expect(await vault.list().isEmpty, isTrue);
    expect(await repo.getAllActiveFiles(), isEmpty);
    expect(await live.exists(), isTrue);
    expect(await repo.getDecryptedCacheStats(), {'count': 1, 'bytes': 16});
    // A conflicting destination must not leave metadata pointing to a missing file.
    final conflict = Directory(p.join(vault.path, item.encryptedFileName));
    await conflict.create();
    await expectLater(service.backups.restore(driveService: remote, password: password),
        throwsA(isA<FileSystemException>()));
    expect(await repo.getAllActiveFiles(), isEmpty);
    expect(await conflict.exists(), isTrue);
    expect(await repo.getDecryptedCacheStats(), {'count': 1, 'bytes': 16});
    await conflict.delete();
    await service.backups.restore(driveService: remote, password: password);
    expect(await repo.getAllActiveFiles(), hasLength(1));
    expect(await vault.list().length, 1);
    expect(await repo.getDecryptedCacheStats(), {'count': 1, 'bytes': 16});
  });

  test('Picker release leaves originals and other selections alone', () async {
    final original = await seed('downloads/backup.vvpk');
    final copy = await seed('file_picker/1760000000000/backup.vvpk');
    final next = await seed('file_picker/1760000000001/recovery.vvkey');
    final other = await seed('file_picker/manual/backup.vvpk');
    await CacheMaintenance.removePickerCopy(root, original);
    await CacheMaintenance.removePickerCopy(root, copy);
    expect(await copy.parent.exists(), isFalse);
    expect(await next.exists(), isTrue);
    await CacheMaintenance.clearPickerCopies(root);
    expect(await next.exists(), isFalse);
    expect(await other.exists(), isTrue);
    expect(await original.exists(), isTrue);
  });

  test('Drive scratch retains active downloads and recent resumable parts', () async {
    final stale = await seed('${"a" * 64}.vvpart', days: 2);
    final active = await seed('${"b" * 64}.vvpart', days: 3);
    final recent = await seed('${"c" * 64}.vvpart');
    final other = await seed('user.vvpart', days: 5);
    expect(CacheMaintenance.beginDownload(active), isTrue);
    await CacheMaintenance.trimDownloads(root, budget: 8);
    expect(await active.exists(), isTrue);
    expect(await recent.exists(), isTrue);
    expect(await stale.exists(), isFalse);
    await CacheMaintenance.finishDownload(active, resumable: false);
    expect(await active.exists(), isFalse);
    await CacheMaintenance.trimDownloads(root, budget: 0);
    expect(await recent.exists(), isFalse);
    expect(await other.exists(), isTrue);
  });

  test('Preview budget removes derived images only', () async {
    final original = await seed('vault/a.enc');
    final second = await seed('vault/b.enc');
    final old = await seed('vault/thumbs/a.enc', days: 2);
    final recent = await seed('vault/thumbs/b.enc');
    final orphan = await seed('vault/thumbs/missing.enc');
    final unknown = await seed('vault/thumbs/other.bin');
    await CacheMaintenance.trimPreviews(original.parent, budget: 8);
    expect(await old.exists(), isFalse);
    expect(await orphan.exists(), isFalse);
    expect(await recent.exists(), isTrue);
    expect(await unknown.exists(), isTrue);
    expect(await original.exists(), isTrue);
    expect(await second.exists(), isTrue);
  });

  test('Finishing one operation leaves another operation intact', () async {
    final live = await seed('vault_temp/import-live/input0');
    final original = await seed('encrypted_vault/original.enc');
    for (final prefix in ['sync', 'import', 'rotate', 'preview', 'health']) {
      final temp = await seed('vault_temp/$prefix-done/sub/file');
      await CacheMaintenance.releaseScratch(temp.parent.parent);
      expect(await temp.exists(), isFalse);
    }
    await CacheMaintenance.releaseScratch(original);
    expect(await original.exists(), isTrue);
    expect(await live.exists(), isTrue);
    final view = await seed('vault_tempwork/view.pdf');
    await CacheMaintenance.releaseScratch(view);
    expect(await view.exists(), isFalse);
  });
}
