import 'dart:convert';
import 'dart:typed_data';
import 'package:sodium/sodium_sumo.dart';
import 'cryptography_service.dart';

/// The password protects a stable media credential. Only the sealed form is
/// persisted, including in the encrypted backup index.
class ContentKey {
  final String secret;
  final String envelope;
  const ContentKey._(this.secret, this.envelope);

  static Future<ContentKey> wrap(SodiumSumo sodium, String password,
      {String? existing}) => sodium.runIsolated<ContentKey>((keys, pairs) {
    final salt = sodium.randombytes.buf(16);
    final key = _derive(sodium, password, salt);
    final data = existing == null ? sodium.randombytes.buf(32) : base64Url.decode(existing);
    try {
      final sealed = CryptographyService(sodium).encryptData(data, key);
      return ContentKey._(base64UrlEncode(data), base64Encode([...salt, ...sealed]));
    } finally {
      data.fillRange(0, data.length, 0);
      key.dispose();
    }
  });

  static Future<ContentKey> open(SodiumSumo sodium, String password, String envelope) =>
      sodium.runIsolated<ContentKey>((keys, pairs) {
    final bytes = base64Decode(envelope);
    if (bytes.length != 16 + 24 + 32 + 16) throw const FormatException('Invalid media key');
    final key = _derive(sodium, password, bytes.sublist(0, 16));
    try {
      final data = CryptographyService(sodium).decryptData(bytes.sublist(16), key);
      try {
        return ContentKey._(base64UrlEncode(data), envelope);
      } finally {
        data.fillRange(0, data.length, 0);
      }
    } finally {
      key.dispose();
    }
  });

  /// Domain-separated, keyed BLAKE2b over the v2 file salt.
  SecureKey fileKey(SodiumSumo sodium, Uint8List salt) {
    if (salt.length != 16) throw const FormatException('Invalid media salt');
    final raw = base64Url.decode(secret);
    try {
      if (raw.length != 32) throw const FormatException('Invalid media key');
      final root = sodium.secureCopy(raw);
      try {
        final bytes = sodium.crypto.genericHash(
          message: Uint8List.fromList([...utf8.encode('VeilVault/media/v2'), ...salt]),
          key: root,
          outLen: sodium.crypto.secretStream.keyBytes,
        );
        try {
          return sodium.secureCopy(bytes);
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
      } finally {
        root.dispose();
      }
    } finally {
      raw.fillRange(0, raw.length, 0);
    }
  }

  static SecureKey _derive(SodiumSumo sodium, String password, Uint8List salt) {
    final input = Int8List.fromList(utf8.encode(password));
    try {
      return sodium.crypto.pwhash(outLen: 32, password: input, salt: salt,
          opsLimit: sodium.crypto.pwhash.opsLimitInteractive,
          memLimit: sodium.crypto.pwhash.memLimitInteractive,
          alg: CryptoPwhashAlgorithm.argon2id13);
    } finally {
      input.fillRange(0, input.length, 0);
    }
  }
}
