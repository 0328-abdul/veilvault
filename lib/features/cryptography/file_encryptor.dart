import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:sodium/sodium_sumo.dart';

class FileEncryptor {
  final SodiumSumo sodium;

  FileEncryptor(this.sodium);

  static const int version = 1;
  static const int saltBytes = 16;
  static const int chunkSize = 1024 * 1024; // 1MB chunks

  // Serialize memory-intensive jobs so a fast swipe cannot start several
  // Argon2 allocations simultaneously. Keep the actual work off the UI isolate.
  Future<void> _tail = Future.value();

  Future<void> _schedule(Future<void> Function(SodiumSumo, List<SecureKey>, List<KeyPair>) work) {
    final worker = sodium;
    final job = _tail.then((_) => worker.runIsolated<void>(
        (keys, pairs) => work(worker, keys, pairs)));
    _tail = job.catchError((Object _) {});
    return job;
  }

  Future<void> encryptFile({
    required File inputFile,
    required File outputFile,
    required String password,
  }) => _schedule((worker, keys, pairs) => FileEncryptor(worker)._encrypt(
      inputFile: inputFile, outputFile: outputFile, password: password));

  Future<void> decryptFile({
    required File encryptedFile,
    File? outputFile,
    required String password,
  }) => _schedule((worker, keys, pairs) => FileEncryptor(worker)._decrypt(
      encryptedFile: encryptedFile, outputFile: outputFile, password: password));

  Future<void> _encrypt({
    required File inputFile,
    required File outputFile,
    required String password,
  }) async {
    // 1. Generate a secure random salt
    final salt = sodium.randombytes.buf(saltBytes);

    // 2. Derive encryption key using Argon2id with UTF-8 byte encoding
    final passwordBytes = utf8.encode(password);
    final key = sodium.crypto.pwhash(
      outLen: sodium.crypto.secretStream.keyBytes,
      password: Int8List.fromList(passwordBytes),
      salt: salt,
      opsLimit: sodium.crypto.pwhash.opsLimitInteractive,
      memLimit: sodium.crypto.pwhash.memLimitInteractive,
      alg: CryptoPwhashAlgorithm.argon2id13,
    );

    final outSink = outputFile.openWrite();
    try {
      outSink.add([version]); // Version (1 byte)
      outSink.add(salt);      // Salt (16 bytes)

      // 3. Encrypt file stream
      final cipherStream = sodium.crypto.secretStream.pushChunked(
        messageStream: inputFile.openRead(),
        key: key,
        chunkSize: chunkSize,
      );

      await outSink.addStream(cipherStream);
      await outSink.flush();
    } finally {
      try { await outSink.close(); } finally { key.dispose(); }
    }
  }

  Future<void> _decrypt({
    required File encryptedFile,
    File? outputFile,
    required String password,
  }) async {
    final randAccess = await encryptedFile.open(mode: FileMode.read);
    Uint8List salt;
    try {
      // 1. Read Version
      final versionByte = await randAccess.read(1);
      if (versionByte.isEmpty || versionByte[0] != version) {
        throw Exception('Unsupported or corrupted encrypted file version.');
      }

      // 2. Read Salt
      salt = await randAccess.read(saltBytes);
      if (salt.length != saltBytes) throw Exception('Corrupted file: missing salt');
    } finally {
      await randAccess.close();
    }

    // 3. Derive Key with UTF-8 byte encoding
    final passwordBytes = utf8.encode(password);
    final key = sodium.crypto.pwhash(
      outLen: sodium.crypto.secretStream.keyBytes,
      password: Int8List.fromList(passwordBytes),
      salt: salt,
      opsLimit: sodium.crypto.pwhash.opsLimitInteractive,
      memLimit: sodium.crypto.pwhash.memLimitInteractive,
      alg: CryptoPwhashAlgorithm.argon2id13,
    );

    try {
      final cipherStream = encryptedFile.openRead(1 + saltBytes);
      final plainStream = sodium.crypto.secretStream.pullChunked(
        cipherStream: cipherStream,
        key: key,
        chunkSize: chunkSize,
      );

      if (outputFile == null) {
        await plainStream.drain<void>();
      } else {
        try {
          await plainStream.pipe(outputFile.openWrite());
        } catch (_) {
          if (await outputFile.exists()) await outputFile.delete();
          rethrow;
        }
      }
    } finally {
      key.dispose();
    }
  }
}
