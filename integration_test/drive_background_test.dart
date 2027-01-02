import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';
import 'package:sqflite/sqflite.dart';
import 'package:veilvault/app.dart';
import 'package:veilvault/features/auth/auth_service.dart';
import 'package:veilvault/features/auth/auth_ui.dart';
import 'package:veilvault/features/navigation/main_navigation_screen.dart';
import 'package:veilvault/features/vault/vault_db.dart';

import 'vault_test.dart' show MemoryDrive;

class _DelayedDrive extends MemoryDrive {
  final started = Completer<void>();
  final proceed = Completer<void>();

  @override
  Future<void> downloadListed(drive.File entry, File destination) async {
    if (!started.isCompleted) started.complete();
    await proceed.future;
    await super.downloadListed(entry, destination);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Confirmed Drive restore survives auto-lock and re-entry', (tester) async {
    expect(await getDatabasesPath(), contains('com.example.veilvault.integration/'));
    final db = await VaultDatabase.inMemory();
    addTearDown(db.close);
    const password = 'synthetic background restore';
    final auth = AuthService(sodium: await SodiumSumoInit.init(), database: db);
    await tester.pumpWidget(const VeilVaultApp());
    for (var i = 0; i < 150 && find.byType(AuthScreen).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    Future<void> enter() async {
      await tester.widget<AuthScreen>(find.byType(AuthScreen)).onUnlocked(password, auth, 0);
      await tester.pump();
    }

    const physical = bool.fromEnvironment('VV_PHYSICAL_HOME');
    if (!physical) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await enter();
    final screen = tester.widget<MainNavigationScreen>(find.byType(MainNavigationScreen));
    screen.securitySettingsService.autoLock = true;
    screen.securitySettingsService.lockDelay = 0;
    final service = screen.vaultService;
    final backups = service.backups;
    final repo = backups.repo;
    final cloud = _DelayedDrive();
    final dir = await service.createImportDirectory();
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
      for (final item in await repo.getAllActiveFiles()) {
        await repo.deleteFilePermanently(item);
      }
    });
    final input = await File(p.join(dir.path, 'sample.txt')).writeAsString('test content');
    final item = await service.encryptAndStoreFile(inputFile: input, password: password);
    await backups.sync(cloud, password, cancelled: () => false, progress: (_, __, ___) {});
    await repo.deleteFilePermanently(item);
    final future = backups.restore(driveService: cloud, password: password,
        preview: (_, _, _) async => true);
    await cloud.started.future.timeout(const Duration(seconds: 15));
    expect(backups.restoringDrive, isTrue);
    if (physical) {
      debugPrint('VVRESTORE ready for Home');
      for (var i = 0; i < 90 && tester.binding.lifecycleState != AppLifecycleState.paused; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      expect(tester.binding.lifecycleState, AppLifecycleState.paused);
      await Future<void>.delayed(const Duration(seconds: 8));
      expect(backups.stopped, isFalse);
      cloud.proceed.complete();
      await future.timeout(const Duration(seconds: 30));
      debugPrint('VVRESTORE committed while ${tester.binding.lifecycleState}');
      expect(tester.binding.lifecycleState, AppLifecycleState.paused);
      for (var i = 0; i < 90 && tester.binding.lifecycleState != AppLifecycleState.resumed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    } else {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await tester.pumpAndSettle();
    expect(find.byType(AuthScreen), findsOneWidget);
    await enter();
    if (!physical) {
      expect(find.text('Restoring from Drive'), findsOneWidget);
      cloud.proceed.complete();
      await future;
    }
    await tester.pumpAndSettle();
    expect(backups.restoringDrive, isFalse);
    expect(find.byType(MainNavigationScreen), findsOneWidget);
    final saved = (await repo.getAllActiveFiles()).single;
    final plain = await service.decryptForViewing(vaultFile: saved, password: password);
    expect(await plain.readAsString(), 'test content');
    await service.secureCleanup(plain);

    if (!physical) {
      final current = tester.widget<MainNavigationScreen>(find.byType(MainNavigationScreen));
      final recovery = current.vaultService.backups;
      final recovered = <String>[];
      final next = Completer<void>();
      final batch = recovery.recoverDriveFiles(
        [drive.File()..id = 'first', drive.File()..id = 'second'],
        (file) async {
          await next.future;
          recovered.add(file.id!);
        },
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byType(AuthScreen), findsOneWidget);
      next.complete();
      await batch;
      expect(recovered, ['first', 'second']);
      expect(recovery.restoringDrive, isFalse);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(minutes: 3)));
}
