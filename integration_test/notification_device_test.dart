import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:veilvault/features/notifications/notifications.dart';
import 'package:veilvault/features/vault/vault_db.dart';
import 'package:veilvault/features/vault/vault_repository.dart';

// Standalone, interactive test. Use only with the isolated Android package.
// Allow notifications when prompted, then exercise Pause, Resume and Cancel.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Private notification controls and session cleanup', (tester) async {
    expect(await getDatabasesPath(), contains('com.example.veilvault.integration/'));
    final store = await VaultDatabase.inMemory();
    final repo = VaultRepository(db: store);
    addTearDown(store.close);
    final original = await VaultNotifications.call('status');
    expect(original, contains('enabled'));
    Future<void> set(String name, Object value) async {
      final result = await VaultNotifications.call('save', {'key': name, 'value': value});
      expect(result[name], value);
    }
    addTearDown(() async {
      VaultNotifications.lock();
      for (final key in ['transfers', 'background', 'private', 'silent', 'days']) {
        await set(key, original[key] as Object);
      }
      if (original['enabled'] == false) await set('enabled', false);
    });
    var locked = false;
    VaultNotifications.unlock(repo, () => locked = true);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: Text(
        'VeilVault test\nAllow notifications, then use Pause, Resume and Cancel in the notification.',
        textAlign: TextAlign.center)))));
    final enabled = await VaultNotifications.call('enable', {'confirmed': true});
    expect(enabled['allowed'], true, reason: 'Allow notifications in the test app');
    expect(enabled['enabled'], true);
    for (final key in ['transfers', 'background', 'private', 'silent']) {
      await set(key, true);
    }
    await set('days', 3);
    final db = await store.database;
    await db.insert('vault_state', {'name': 'pending_import', 'value': '{}'});
    expect(await VaultNotifications.reminders(repo), contains('Check the unfinished import in your library.'));
    final completed = Completer<void>();
    final commands = <String>[];
    late final TransferNotice notice;
    notice = VaultNotifications.start(repo, 'import', command: (action) {
      debugPrint('VVTEST action $action');
      commands.add(action);
      if (action == 'Cancel') {
        if (!completed.isCompleted) completed.complete();
      } else {
        notice.pause(action == 'Pause');
      }
    })!;
    notice.update(12, 338, force: true);
    debugPrint('VVTEST private progress ready');
    await completed.future.timeout(const Duration(minutes: 3));
    notice.finish(success: false, cancelled: true);
    expect(commands, ['Pause', 'Resume', 'Cancel']);
    expect(locked, isFalse);
    await set('private', false);
    final restore = VaultNotifications.start(repo, 'restore')!;
    restore.update(7, 10, force: true);
    debugPrint('VVTEST restore progress ready');
    await Future<void>.delayed(const Duration(seconds: 15));
    restore.finish(success: false);
    debugPrint('VVTEST failure ready');
    await Future<void>.delayed(const Duration(seconds: 15));
    VaultNotifications.lock();
    expect(VaultNotifications.start(repo, 'import'), isNull);
    debugPrint('VVTEST finished');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
