import 'dart:io';
import '../notifications/notifications.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../auth/auth_service.dart';
import '../cryptography/content_key.dart';
import '../cryptography/file_encryptor.dart';
import 'vault_repository.dart';
import 'cache_maintenance.dart';

/// The active verifier slot and file references change in a single SQLite
/// commit. A crash before it leaves the old credentials and files usable.
class PasswordRotation {
  PasswordRotation(this.repo, this.cipher);
  final VaultRepository repo;
  final FileEncryptor cipher;
  bool busy = false;

  Future<void> unlock(String password) async {
    final db = await repo.database.database;
    final rows = await db.query('vault_state', where: "name = 'content_key_v1'");
    if (rows.isNotEmpty) {
      cipher.contentKey = await ContentKey.open(cipher.sodium, password, rows.single['value'] as String);
      return;
    }
    // Existing password-only files (including trash) must stay readable
    // until an explicit full rotation replaces them in one transaction.
    if ((await db.query('vault_files', columns: ['id'], limit: 1)).isNotEmpty) return;
    final candidate = await ContentKey.wrap(cipher.sodium, password);
    final verified = await ContentKey.open(cipher.sodium, password, candidate.envelope);
    if (verified.secret != candidate.secret) throw StateError('Media key verification failed');
    final envelope = await db.transaction<String?>((tx) async {
      final current = await tx.query('vault_state', where: "name = 'content_key_v1'");
      if (current.isNotEmpty) return current.single['value'] as String;
      if ((await tx.query('vault_files', columns: ['id'], limit: 1)).isNotEmpty) return null;
      await tx.insert('vault_state', {'name': 'content_key_v1', 'value': candidate.envelope});
      return candidate.envelope;
    });
    if (envelope != null) {
      cipher.contentKey = envelope == candidate.envelope
          ? verified
          : await ContentKey.open(cipher.sodium, password, envelope);
    }
  }

  Future<void> cleanup() async {
    final db = await repo.database.database;
    final root = await repo.vaultDirectoryPath;
    final pending = await db.rawQuery(
      'SELECT name FROM rotation_cleanup WHERE NOT EXISTS '
      '(SELECT 1 FROM vault_files WHERE encryptedFileName = rotation_cleanup.name)');
    for (final row in pending) {
      final name = row['name'] as String;
      if (name != p.basename(name) || !name.endsWith('.enc')) continue;
      try {
        for (final path in [p.join(root, name), p.join(root, 'thumbs', name)]) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
        await db.delete('rotation_cleanup', where: 'name = ?', whereArgs: [name]);
      } on FileSystemException {
        // Retry at startup.
      }
    }
  }

  Future<void> change(AuthService auth, String previous, String next,
      bool Function() cancelled, void Function(int, int) progress, {bool rotateMedia = true}) async {
    if (busy) throw StateError('Password change in progress');
    if (next.trim() != next || next.length < 12 || previous == next) {
      throw const FormatException('Use a different password of at least 12 characters.');
    }
    busy = true;
    final notice = VaultNotifications.start(repo, 'security');
    var committed = false;
    try {
      if (!await auth.verifyPassword(previous)) throw StateError('Incorrect current password');
      if (await auth.match(next) != null) throw const FormatException('Use a different password.');
      final db = await repo.database.database;
      final slot = await repo.database.credentialSlot();
      await unlock(previous);
      final nextSlot = 'credential_${const Uuid().v4()}';
      final quick = !rotateMedia && cipher.contentKey != null;
      final wrapped = await ContentKey.wrap(cipher.sodium, next,
          existing: quick ? cipher.contentKey!.secret : null);
      if ((await ContentKey.open(cipher.sodium, next, wrapped.envelope)).secret != wrapped.secret) {
        throw StateError('Media key verification failed');
      }
      final rows = quick ? <Map<String, Object?>>[] : await db.query('vault_files', orderBy: 'id');
      final root = await repo.vaultDirectoryPath;
      final replacements = <String, String>{};
      if (Platform.isAndroid) {
        final available = await const MethodChannel('com.example.veilvault/security').invokeMethod<int>('freeSpace');
        final sizes = rows.map((row) => row['size'] as int);
        final total = sizes.fold<int>(0, (n, v) => n + v);
        final peak = sizes.fold<int>(0, (n, v) => n > v ? n : v);
        if (available != null && available < total + peak + 1048576) {
          throw const FileSystemException('Free space for a second encrypted copy is required.');
        }
      }
      final dir = await Directory(await repo.tempDecryptedDirectoryPath).createTemp('rotate-');
      try {
        final plain = File(p.join(dir.path, 'item'));
        for (final row in rows) {
          if (cancelled()) throw StateError('Password change cancelled');
          final old = row['encryptedFileName'] as String;
          if (p.basename(old) != old) throw const FormatException('Invalid file reference');
          final input = File(p.join(root, old));
          if (await input.length() != row['size']) throw StateError('Restore missing files first');
          final output = await repo.createEmptyEncryptedFile();
          final name = p.basename(output.path);
          await db.insert('rotation_cleanup', {'name': name});
          await cipher.decryptFile(encryptedFile: input, outputFile: plain, password: cipher.mediaPassword(previous));
          await cipher.encryptFile(inputFile: plain, outputFile: output,
              password: wrapped.secret, mediaKey: wrapped, verify: true);
          await plain.delete();
          if (await output.length() != row['size']) throw StateError('Verification failed');
          replacements[old] = name;
          notice?.update(replacements.length, rows.length);
          progress(replacements.length, rows.length);
        }
        if (cancelled()) throw StateError('Password change cancelled');
        await auth.prepareCredential(next, nextSlot);
        if (cancelled()) throw StateError('Password change cancelled');
        if (await auth.isBiometricsEnabled()) await auth.disableBiometrics();
        await db.transaction((tx) async {
          final active = await tx.query('vault_state', where: "name = 'credentials'");
          final current = active.isEmpty ? 'master_key_hash' : active.single['value'];
          if (current != slot || cancelled() || (!quick &&
              Sqflite.firstIntValue(await tx.rawQuery('SELECT COUNT(*) FROM vault_files')) != rows.length)) {
            throw StateError('Vault changed or locked. Retry.');
          }
          for (final entry in replacements.entries) {
            final count = await tx.update('vault_files', {
              'encryptedFileName': entry.value, 'isSyncedToCloud': 0,
            }, where: 'encryptedFileName = ?', whereArgs: [entry.key]);
            if (count != 1) throw StateError('Vault changed. Retry.');
            await tx.update('vault_state', {'value': entry.value},
                where: "name GLOB 'import_*' AND value = ?", whereArgs: [entry.key]);
            await tx.insert('vault_state', {'name': 'import_${entry.key}', 'value': entry.value},
                conflictAlgorithm: ConflictAlgorithm.replace);
            await tx.update('rotation_cleanup', {'name': entry.key},
                where: 'name = ?', whereArgs: [entry.value]);
          }
          await tx.insert('vault_state', {'name': 'content_key_v1', 'value': wrapped.envelope},
              conflictAlgorithm: ConflictAlgorithm.replace);
          await tx.insert('vault_state', {'name': 'credentials', 'value': nextSlot},
              conflictAlgorithm: ConflictAlgorithm.replace);
        });
        cipher.contentKey = wrapped;
        committed = true;
      } finally {
        try {
          await CacheMaintenance.releaseScratch(dir);
          await cleanup();
          final active = await repo.database.credentialSlot();
          await auth.removeCredential(active == nextSlot ? slot : nextSlot);
        } catch (_) {
          // The committed slot remains authoritative even if cleanup fails.
        }
      }
    } finally {
      busy = false;
      notice?.finish(success: committed, cancelled: !committed && cancelled());
    }
  }
}
