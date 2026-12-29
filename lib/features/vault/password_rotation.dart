import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../auth/auth_service.dart';
import '../cryptography/file_encryptor.dart';
import 'vault_repository.dart';

/// The active verifier slot and file references change in a single SQLite
/// commit. A crash before it leaves the old credentials and files usable.
class PasswordRotation {
  PasswordRotation(this.repo, this.cipher);
  final VaultRepository repo;
  final FileEncryptor cipher;
  bool busy = false;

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
      bool Function() cancelled, void Function(int, int) progress) async {
    if (busy) throw StateError('Password change in progress');
    if (next.trim() != next || next.length < 12 || previous == next) {
      throw const FormatException('Use a different password of at least 12 characters.');
    }
    busy = true;
    try {
      if (!await auth.verifyPassword(previous)) throw StateError('Incorrect current password');
      final db = await repo.database.database;
      final slot = await repo.database.credentialSlot();
      final nextSlot = 'credential_${const Uuid().v4()}';
      final rows = await db.query('vault_files', orderBy: 'id');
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
          await cipher.decryptFile(encryptedFile: input, outputFile: plain, password: previous);
          await cipher.encryptFile(inputFile: plain, outputFile: output, password: next);
          await plain.delete();
          await cipher.decryptFile(encryptedFile: output, password: next);
          if (await output.length() != row['size']) throw StateError('Verification failed');
          replacements[old] = name;
          progress(replacements.length, rows.length);
        }
        await auth.prepareCredential(next, nextSlot);
        if (await auth.isBiometricsEnabled()) await auth.disableBiometrics();
        await db.transaction((tx) async {
          if (cancelled() || Sqflite.firstIntValue(await tx.rawQuery('SELECT COUNT(*) FROM vault_files')) != rows.length) {
            throw StateError('Vault changed or locked. Retry.');
          }
          for (final entry in replacements.entries) {
            final count = await tx.update('vault_files', {
              'encryptedFileName': entry.value, 'isSyncedToCloud': 0,
            }, where: 'encryptedFileName = ?', whereArgs: [entry.key]);
            if (count != 1) throw StateError('Vault changed. Retry.');
            await tx.update('vault_state', {'value': entry.value}, where: 'value = ?', whereArgs: [entry.key]);
            await tx.insert('vault_state', {'name': 'import_${entry.key}', 'value': entry.value},
                conflictAlgorithm: ConflictAlgorithm.replace);
            await tx.update('rotation_cleanup', {'name': entry.key},
                where: 'name = ?', whereArgs: [entry.value]);
          }
          await tx.insert('vault_state', {'name': 'credentials', 'value': nextSlot},
              conflictAlgorithm: ConflictAlgorithm.replace);
        });
      } finally {
        try {
          await dir.delete(recursive: true);
          await cleanup();
          final active = await repo.database.credentialSlot();
          await auth.removeCredential(active == nextSlot ? slot : nextSlot);
        } catch (_) {
          // The committed slot remains authoritative even if cleanup fails.
        }
      }
    } finally {
      busy = false;
    }
  }
}
