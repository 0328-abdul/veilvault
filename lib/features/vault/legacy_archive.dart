import 'dart:io';
import 'package:crypto/crypto.dart';
import '../cryptography/file_encryptor.dart';
import 'vault_db.dart';

class LegacyArchive {
  final File original;
  final FileEncryptor cipher;
  final Future<bool> Function() active;
  LegacyArchive(this.original, this.cipher, this.active);

  static Future<LegacyArchive?> locate(VaultDatabase db, FileEncryptor cipher) async {
    if (!Platform.isAndroid) return null;
    final path = await db.getDbPath();
    if (!path.endsWith('.cipher')) return null;
    return LegacyArchive(File(path.substring(0, path.length - 7)), cipher, () async {
      final current = await db.database;
      return current.path == path && await File(path).exists() &&
          (await current.rawQuery('PRAGMA quick_check')).single.values.single == 'ok';
    });
  }

  File get archive => File('${original.path}.legacy.vv');

  Future<String> _digest() async {
    if (!await active() || await original.length() == 0) {
      throw StateError('Check the active encrypted database');
    }
    for (final suffix in ['-wal', '-journal', '-shm']) {
      if (await File('${original.path}$suffix').exists()) {
        throw StateError('Database sidecar present');
      }
    }
    return (await sha256.bind(original.openRead()).first).toString();
  }

  static final _busy = <String>{};

  Future<bool> cleanup(String password, Future<bool> Function() confirm,
      bool Function() stillUnlocked) async {
    if (!_busy.add(original.path)) throw StateError('Archive in progress');
    final part = File('${archive.path}.part');
    try {
      final before = await _digest();
      if (!stillUnlocked()) return false;
      if (await part.exists()) await part.delete();
      if (!await archive.exists()) {
        await cipher.encryptFile(inputFile: original, outputFile: part, password: password);
        if (await cipher.fingerprint(part, password) != before) {
          throw StateError('Archive verification failed');
        }
        await part.rename(archive.path);
      }
      if (await cipher.fingerprint(archive, password) != before) {
        throw StateError('Archive does not match');
      }
      if (!stillUnlocked() || !await confirm() || !stillUnlocked()) return false;
      if (await cipher.fingerprint(archive, password) != before ||
          await _digest() != before || !stillUnlocked()) {
        throw StateError('Database changed');
      }
      await original.delete();
      return true;
    } finally {
      _busy.remove(original.path);
      if (await part.exists()) await part.delete();
    }
  }
}
