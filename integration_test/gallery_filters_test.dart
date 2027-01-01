import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:veilvault/features/cryptography/file_encryptor.dart';
import 'package:veilvault/features/vault/gallery_controller.dart';
import 'package:veilvault/features/vault/vault_db.dart';
import 'package:veilvault/features/vault/vault_repository.dart';
import 'package:veilvault/features/vault/vault_service.dart';
import 'package:veilvault/features/vault/vault_ui.dart';
import 'package:veilvault/models/vault_file.dart';

class _Gallery extends GalleryController {
  _Gallery(super.repo, super.cipher);
  bool failStyles = false;
  bool failPage = false;

  @override
  Future<Map<int, int>> folderStyles(int? parent) async {
    if (failStyles) throw StateError('Unavailable appearance preferences');
    return super.folderStyles(parent);
  }

  @override
  Future<List<VaultFile>> page({
    required int? folder, required bool global, required bool favorites,
    required String query, required String sort, required int limit,
    VaultFile? after, VaultFileCategory? category,
  }) async {
    if (failPage) throw StateError('Unavailable file page');
    return super.page(folder: folder, global: global, favorites: favorites,
        query: query, sort: sort, limit: limit, after: after, category: category);
  }
}

class _Vault extends VaultService {
  _Vault(this.controller) : super(controller.cipher, controller.repo);
  final _Gallery controller;
  @override
  GalleryController get gallery => controller;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Search and Favorites restore folders after a 239-item import', (tester) async {
    final db = await VaultDatabase.inMemory();
    addTearDown(db.close);
    final repo = VaultRepository(db: db);
    final gallery = _Gallery(repo, FileEncryptor(await SodiumSumoInit.init()));
    final service = _Vault(gallery);
    final folder = await repo.createFolder('Imported folder');
    final child = await repo.createFolder('Nested folder', parentId: folder.id);
    await gallery.save('style_${folder.id}', '1');
    expect((await gallery.folderStyles(null))[folder.id], 1);
    expect(await gallery.folderStyles(folder.id), isEmpty);
    final batch = (await db.database).batch();
    for (var i = 0; i < 239; i++) {
      batch.insert('vault_files', VaultFile(
        originalName: 'item-$i.txt', encryptedFileName: 'fixture-$i.enc',
        size: 64, isVideo: false, createdAt: DateTime.utc(2026),
        folderId: child.id, favorite: i == 0,
      ).toMap());
    }
    await batch.commit(noResult: true);
    await tester.pumpWidget(MaterialApp(home: VaultGalleryScreen(
      vaultService: service, masterPassword: 'synthetic input', onLock: () {},
    )));
    await tester.pumpAndSettle();
    final root = find.text('Imported folder');
    final favorite = find.text('★ Favorites');
    Future<void> toggle() async {
      await tester.tap(favorite);
      await tester.pumpAndSettle();
    }

    expect(root, findsOneWidget);
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'item-0');
    await tester.pumpAndSettle();
    expect(root, findsNothing);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(root, findsOneWidget);
    await toggle();
    expect(root, findsNothing);
    await toggle();
    expect(root, findsOneWidget);
    await toggle();
    gallery.failStyles = true;
    await toggle();
    expect(root, findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    gallery.failStyles = false;
    await tester.tap(root);
    await tester.pumpAndSettle();
    await toggle();
    gallery.failPage = true;
    await toggle();
    expect(find.text('Nested folder'), findsOneWidget);
    expect(find.text('Could not load files.'), findsOneWidget);
    gallery.failPage = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Nested folder'), findsOneWidget);
    expect(await service.activeCount(), 239);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
