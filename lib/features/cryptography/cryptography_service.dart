import 'dart:typed_data';
import 'package:sodium_libs/sodium_libs_sumo.dart';

class CryptographyService {
  final SodiumSumo sodium;

  CryptographyService(this.sodium);

  /// Derives a 32-byte master key from a password and salt using Argon2id.
  SecureKey deriveMasterKey(String password, Uint8List salt) {
    return sodium.crypto.pwhash(
      outLen: 32, // 256 bits
      password: Int8List.fromList(password.codeUnits),
      salt: salt,
      opsLimit: sodium.crypto.pwhash.opsLimitInteractive,
      memLimit: sodium.crypto.pwhash.memLimitInteractive,
    );
  }

  /// Note: `sodium_libs` provides `pwhash` which defaults to Argon2id if available.
  SecureKey deriveMasterKeyArgon2id(String password, Uint8List salt) {
    return sodium.crypto.pwhash(
      outLen: 32,
      password: Int8List.fromList(password.codeUnits),
      salt: salt,
      opsLimit: sodium.crypto.pwhash.opsLimitInteractive,
      memLimit: sodium.crypto.pwhash.memLimitInteractive,
      alg: CryptoPwhashAlgorithm.argon2id13,
    );
  }

  /// Encrypts data using XChaCha20-Poly1305.
  Uint8List encryptData(Uint8List plaintext, SecureKey key) {
    final aead = sodium.crypto.aeadXChaCha20Poly1305IETF;
    final nonce = sodium.randombytes.buf(aead.nonceBytes);

    final ciphertext = aead.encrypt(
      message: plaintext,
      nonce: nonce,
      key: key,
    );

    // Combine nonce + ciphertext
    final result = Uint8List(nonce.length + ciphertext.length);
    result.setAll(0, nonce);
    result.setAll(nonce.length, ciphertext);
    return result;
  }

  /// Decrypts data using XChaCha20-Poly1305.
  Uint8List decryptData(Uint8List encryptedData, SecureKey key) {
    final aead = sodium.crypto.aeadXChaCha20Poly1305IETF;
    final nonceBytes = aead.nonceBytes;
    if (encryptedData.length < nonceBytes) {
      throw Exception("Invalid encrypted data length.");
    }

    final nonce = encryptedData.sublist(0, nonceBytes);
    final ciphertext = encryptedData.sublist(nonceBytes);

    return aead.decrypt(
      cipherText: ciphertext,
      nonce: nonce,
      key: key,
    );
  }
}
