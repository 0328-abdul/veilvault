import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:veilvault/features/auth/portable_recovery.dart';
import 'package:veilvault/features/settings/security_settings_service.dart';
import 'package:veilvault/features/vault/vault_db.dart';
import 'package:veilvault/models/vault_folder.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('A system picker can defer an immediate lock only once', () {
    final settings = SecuritySettingsService()..isIntentionalBackground = true;
    expect(settings.takeBackgroundDelay(), 60);
    expect(settings.takeBackgroundDelay(), 0);
    settings.lockDelay = 15;
    settings.isIntentionalBackground = true;
    expect(settings.takeBackgroundDelay(), 15);
  });

  test('Portable key accepts only a matching pair', () async {
    final sodium = await SodiumSumoInit.init();
    const password = 'synthetic password 123';
    final (file, code) = PortableRecovery.seal(sodium, password);
    final (_, otherCode) = PortableRecovery.seal(sodium, password);
    expect(PortableRecovery.open(sodium, file, code), password);
    expect(() => PortableRecovery.open(sodium, file, otherCode), throwsA(anything));
    file.last ^= 1;
    expect(() => PortableRecovery.open(sodium, file, code), throwsA(anything));
  });

  test('338 restored entries survive purging their former parent', () async {
    final store = await VaultDatabase.inMemory();
    addTearDown(store.close);
    final db = await store.database;
    final now = DateTime.utc(2026);
    final parent = await store.createFolder(VaultFolder(name: 'Parent', createdAt: now));
    final child = await store.createFolder(VaultFolder(name: 'Child',
        parentId: parent.id, createdAt: now));
    final batch = db.batch();
    for (var i = 0; i < 338; i++) {
      batch.insert('vault_files', {
        'originalName': 'sample-$i.txt', 'encryptedFileName': 'sample-$i.enc',
        'folderId': child.id, 'size': 100, 'isVideo': 0, 'isSyncedToCloud': 0,
        'createdAt': now.toIso8601String(),
      });
    }
    await batch.commit(noResult: true);
    await store.softDeleteFolder(parent.id!);
    expect(await store.readTrashFiles(), hasLength(338));
    await store.restoreFolderFromTrash(child.id!);
    expect((await store.readActiveFolders()).single.id, child.id);
    expect(await store.deleteFolderPermanently(parent.id!), isEmpty);
    expect(await store.readActiveFiles(folderId: child.id), hasLength(338));
    expect(await store.deleteFolderPermanently(child.id!), isEmpty);
    expect(await store.readAllActiveFiles(), hasLength(338));
    await store.softDeleteFolder(child.id!);
    expect(await store.deleteFolderPermanently(child.id!), hasLength(338));
    expect(await store.readTrashFiles(), isEmpty);
  });
}
