import 'content_key.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:sodium/sodium_sumo.dart';

class _DigestResult implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Aggregate microseconds. No file names, contents or credentials.
class ImportTimings {
  final phases = <String, int>{};

  void add(String phase, int micros) {
    phases[phase] = (phases[phase] ?? 0) + micros;
  }
}

class FileEncryptor {
  final SodiumSumo sodium;

  FileEncryptor(this.sodium);
  ContentKey? contentKey;
  String mediaPassword(String password) => contentKey?.secret ?? password;

  static const int version = 1;
  static const int mediaVersion = 2;

  // v1 accepts passwords and historical media credentials. v2 accepts only
  // a random media key from an authenticated envelope, never a user password.
  SecureKey _fileKey(int format, Uint8List salt, String password, ContentKey? media) {
    if (format == mediaVersion) {
      if (media == null || media.secret != password) {
        throw const FormatException('Missing or incorrect media credential');
      }
      return media.fileKey(sodium, salt);
    }
    if (format != version) throw const FormatException('Unknown file version');
    final input = Int8List.fromList(utf8.encode(password));
    try {
      return sodium.crypto.pwhash(
        outLen: sodium.crypto.secretStream.keyBytes,
        password: input,
        salt: salt,
        opsLimit: sodium.crypto.pwhash.opsLimitInteractive,
        memLimit: sodium.crypto.pwhash.memLimitInteractive,
        alg: CryptoPwhashAlgorithm.argon2id13,
      );
    } finally {
      input.fillRange(0, input.length, 0);
    }
  }
  static const int saltBytes = 16;
  static const int _cacheLimit = 64 * 1024;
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
    bool verify = false,
    String? expectedDigest,
    ImportTimings? timings,
    ContentKey? mediaKey,
  }) async {
    final measure = timings != null;
    final elapsed = measure ? (Stopwatch()..start()) : null;
    final worker = sodium;
    final job = _tail.then((_) => worker.runIsolated<(String, int, int, int)>((keys, pairs) =>
        FileEncryptor(worker)._encrypt(inputFile: inputFile, outputFile: outputFile,
            password: password, verify: verify, expectedDigest: expectedDigest,
            mediaKey: mediaKey, measure: measure)));
    _tail = job.then<void>((_) {}, onError: (Object _) {});
    final (digest, derive, stream, check) = await job;
    if (timings != null) {
      timings.add(mediaKey == null ? 'Argon2id' : 'BLAKE2b subkey', derive);
      timings.add('read/encrypt/write', stream);
      timings.add('verify', check);
      timings.add('worker/queue', elapsed!.elapsedMicroseconds - derive - stream - check);
    }
    if (digest.isNotEmpty) _remember(outputFile, password, digest, source: expectedDigest);
  }

  // Publish a completed import without losing its session verification.
  Future<void> publishImport(File staged, File destination) async {
    final entry = _verified.remove(staged.path);
    final credential = _credential;
    await staged.rename(destination.path);
    if (entry != null && !_locked && credential == _credential) {
      _verified[destination.path] = entry;
    }
  }

  Future<void> decryptFile({
    required File encryptedFile,
    File? outputFile,
    required String password,
    ContentKey? sourceKey,
  }) {
    final media = sourceKey ?? contentKey;
    return _schedule((worker, keys, pairs) async {
      await FileEncryptor(worker)._decrypt(
          encryptedFile: encryptedFile, outputFile: outputFile, password: password,
          mediaKey: media);
    });
  }

  // Only reuse authentication for byte-identical small ciphertext in this
  // unlocked session. The explicit integrity scan always decrypts every file.
  final _verified = <String, ({String ciphertext, String? source})>{};
  String? _credential;
  bool _locked = false;

  void endSession() {
    _locked = true;
    _credential = null;
    _verified.clear();
  }

  void _remember(File file, String password, String digest, {String? source}) {
    if (_locked) return;
    if (_credential != password) {
      _verified.clear();
      _credential = password;
    }
    if (_verified.length >= 2048) _verified.remove(_verified.keys.first);
    _verified[file.path] = (ciphertext: digest, source: source);
  }

  /// The source digest is only recorded after decrypting the staged copy and
  /// comparing it with the selected bytes. Always re-read the saved file.
  Future<bool> matchesImport(File file, String password, String sourceDigest) async {
    final entry = _credential == password ? _verified[file.path] : null;
    if (entry != null && entry.source == sourceDigest && await file.length() <= _cacheLimit) {
      final actual = (await sha256.bind(file.openRead()).first).toString();
      if (!_locked && _credential == password && actual == entry.ciphertext) return true;
    }
    final expected = base64Decode(sourceDigest)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return await fingerprint(file, password) == expected;
  }

  // A restored file is staged under a different path. Only reuse a prior
  // authentication after hashing the actual downloaded bytes again.
  Future<void> verifyRestore(File input, File target, String password) async {
    final cached = _credential == password ? _verified[target.path]?.ciphertext : null;
    if (cached != null && await input.length() <= _cacheLimit &&
        (await sha256.bind(input.openRead()).first).toString() == cached) {
      return;
    }
    final digest = await _hash(input, password, encrypted: true);
    _remember(target, password, digest);
  }

  Future<String> verifiedChecksum(File input, String password) async {
    final cached = _credential == password ? _verified[input.path]?.ciphertext : null;
    if (cached != null && await input.length() <= _cacheLimit) {
      final actual = (await sha256.bind(input.openRead()).first).toString();
      if (cached == actual) return actual;
    }
    final digest = await _hash(input, password, encrypted: true);
    _remember(input, password, digest);
    return digest;
  }

  Future<String> fingerprint(File input, String password) =>
      _hash(input, password, encrypted: false);

  Future<String> _hash(File input, String password, {required bool encrypted}) {
    final worker = sodium;
    final media = contentKey;
    final job = _tail.then((_) => worker.runIsolated<String>((keys, pairs) async =>
        (await FileEncryptor(worker)._decrypt(encryptedFile: input,
            password: password, mediaKey: media, fingerprint: !encrypted, hashEncrypted: encrypted))!));
    _tail = job.then<void>((_) {}, onError: (Object _) {});
    return job;
  }

  Future<(String, int, int, int)> _encrypt({
    required bool measure,
    required ContentKey? mediaKey,
    required File inputFile,
    required File outputFile,
    required String password,
    required bool verify,
    String? expectedDigest,
  }) async {
    final watch = measure ? (Stopwatch()..start()) : null;
    // 1. Generate a secure random salt
    final salt = sodium.randombytes.buf(saltBytes);

    final format = mediaKey == null ? version : mediaVersion;
    final key = _fileKey(format, salt, password, mediaKey);

    final derive = watch?.elapsedMicroseconds ?? 0;
    try {
      final outSink = outputFile.openWrite();
      try {
        outSink.add([format]); // Version (1 byte)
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
        await outSink.close();
      }
      final written = watch?.elapsedMicroseconds ?? 0;
      var digest = '';
      if (verify || expectedDigest != null) {
        // Authenticate the closed file with the live key. Also verify the
        // on-disk salt, which is outside the authenticated stream.
        const offset = 1 + saltBytes;
        // Only small ciphertexts qualify for session caching. Verify their
        // header and payload from the same read, then hash those exact bytes.
        final small = expectedDigest != null && await outputFile.length() <= _cacheLimit
            ? await outputFile.readAsBytes()
            : null;
        final header = small == null
            ? await outputFile.openRead(0, offset).expand((b) => b).toList()
            : small.take(offset).toList();
        if (header.length != 1 + saltBytes || header.first != format ||
            !listEquals(header.sublist(1), salt)) {
          throw const FormatException('Encrypted header verification failed');
        }
        final verified = sodium.crypto.secretStream.pullChunked(
          cipherStream: small == null
              ? outputFile.openRead(offset)
              : Stream.value(Uint8List.sublistView(small, offset)),
          key: key,
          chunkSize: chunkSize,
        );
        if (expectedDigest == null) {
          await verified.drain<void>();
        } else if (base64Encode((await sha256.bind(verified).first).bytes) != expectedDigest) {
          throw const FormatException('Encrypted copy differs from selected file');
        }
        if (small != null) digest = sha256.convert(small).toString();
      }
      return (digest, derive, written - derive, (watch?.elapsedMicroseconds ?? 0) - written);
    } finally {
      key.dispose();
    }
  }

  Future<String?> _decrypt({
    required File encryptedFile,
    File? outputFile,
    required String password,
    required ContentKey? mediaKey,
    bool fingerprint = false,
    bool hashEncrypted = false,
  }) async {
    final randAccess = await encryptedFile.open(mode: FileMode.read);
    Uint8List salt;
    final int format;
    try {
      // 1. Read Version
      final versionByte = await randAccess.read(1);
      if (versionByte.isEmpty) throw const FormatException('Missing file version');
      format = versionByte.first;

      // 2. Read Salt
      salt = await randAccess.read(saltBytes);
      if (salt.length != saltBytes) throw Exception('Corrupted file: missing salt');
    } finally {
      await randAccess.close();
    }

    final key = _fileKey(format, salt, password, mediaKey);

    try {
      final result = _DigestResult();
      final collector = hashEncrypted ? sha256.startChunkedConversion(result) : null;
      collector?.add([format, ...salt]);
      final data = encryptedFile.openRead(1 + saltBytes);
      final cipherStream = collector == null ? data : data.map((chunk) {
        collector.add(chunk);
        return chunk;
      });
      final plainStream = sodium.crypto.secretStream.pullChunked(
        cipherStream: cipherStream,
        key: key,
        chunkSize: chunkSize,
      );

      if (fingerprint) {
        return (await sha256.bind(plainStream).first).toString();
      } else if (outputFile == null) {
        await plainStream.drain<void>();
      } else {
        try {
          await plainStream.pipe(outputFile.openWrite());
        } catch (_) {
          if (await outputFile.exists()) await outputFile.delete();
          rethrow;
        }
      }
      if (collector != null) {
        collector.close();
        return result.value.toString();
      }
      return null;
    } finally {
      key.dispose();
    }
  }
}
