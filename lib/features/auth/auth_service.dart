import 'portable_recovery.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import '../cryptography/cryptography_service.dart';
import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:sodium/sodium_sumo.dart';

import '../vault/vault_db.dart';

class AuthService {
  final FlutterSecureStorage _secureStorage;
  final LocalAuthentication _localAuth;
  final SodiumSumo _sodium;
  final VaultDatabase db;
  bool get primary => db.space.isEmpty;
  AuthService forSpace(VaultDatabase space) => AuthService(sodium: _sodium, database: space, secureStorage: _secureStorage);
  String _slot(String slot) => primary ? slot : '${db.space}_$slot';


  static const String _keyBiometricsEnabled = 'biometrics_enabled';
  static const String _keyEncryptedMasterKey = 'encrypted_master_key';

  AuthService({
    VaultDatabase? database,
    FlutterSecureStorage? secureStorage,
    LocalAuthentication? localAuth,
    required this._sodium,
  })  : db = database ?? VaultDatabase.instance,
        _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _localAuth = localAuth ?? LocalAuthentication();

  /// Checks if a master password has already been set up for this vault.
  Future<bool> isVaultInitialized() async {
    final slot = await db.credentialSlot();
    final hash = await _secureStorage.read(key: _slot(slot));
    if (hash == null && (slot != 'master_key_hash' ||
        (await (await db.database).query('vault_files', columns: ['id'], limit: 1)).isNotEmpty)) {
      throw StateError('Secure credential unavailable. Existing vault preserved.');
    }
    return hash != null;
  }

  /// Sets up the initial master password for a new vault.
  Future<void> setupMasterPassword(String password) async {
    if (await isVaultInitialized()) throw StateError('Vault already initialized');
    await prepareCredential(password, await db.credentialSlot());
  }

  Future<void> prepareCredential(String password, String slot) async {
    final salt = _sodium.randombytes.buf(16);
    final payload = {
      'salt': base64Encode(salt),
      'hash': await _verifier(password, salt),
    };
    final encoded = jsonEncode(payload);
    await _secureStorage.write(key: _slot(slot), value: encoded);
    if (await _secureStorage.read(key: _slot(slot)) != encoded) {
      throw StateError('Could not persist the new credential. Retry before locking.');
    }
  }

  Future<void> removeCredential(String slot) => _secureStorage.delete(key: _slot(slot));

  /// Verifies if the entered password matches the vault master password.
  Future<bool> verifyPassword(String password) async {
    final rawData = await _secureStorage.read(key: _slot(await db.credentialSlot()));
    if (rawData == null) return false;

    final data = jsonDecode(rawData) as Map<String, dynamic>;
    final salt = base64Decode(data['salt'] as String);
    final storedHash = data['hash'] as String;
    return storedHash == await _verifier(password, salt);
  }

  Future<String> _verifier(String password, Uint8List salt) {
    final worker = _sodium;
    return worker.runIsolated<String>((keys, pairs) {
        final bytes = Int8List.fromList(utf8.encode(password));
        try {
          final key = worker.crypto.pwhash(
            outLen: 32,
            password: bytes,
            salt: salt,
            opsLimit: worker.crypto.pwhash.opsLimitInteractive,
            memLimit: worker.crypto.pwhash.memLimitInteractive,
            alg: CryptoPwhashAlgorithm.argon2id13,
          );
          try {
            final raw = key.extractBytes();
            try {
              return base64Encode(worker.crypto.genericHash(message: raw));
            } finally {
              raw.fillRange(0, raw.length, 0);
            }
          } finally {
            key.dispose();
          }
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
      });
  }

  Future<AuthService?> match(String password) async {
    if (await verifyPassword(password)) return this;
    for (final other in VaultDatabase.spaces) {
      if (other == db) continue;
      final candidate = forSpace(other);
      if (await candidate.verifyPassword(password)) return candidate;
    }
    return null;
  }

  Future<void> createSpace(int index, String password) async {
    if (!primary || index < 1 || password.length < 12 || password != password.trim() ||
        await match(password) != null) {
      throw const FormatException('Choose a different password of 12+ characters.');
    }
    await forSpace(VaultDatabase.spaces[index]).setupMasterPassword(password);
  }

  Future<(Uint8List, String)> createPortableRecovery(String password) async {
    if (!await verifyPassword(password)) throw StateError('Invalid password');
    return PortableRecovery.seal(_sodium, password);
  }

  // The random code is held by the user. Only authenticated ciphertext is
  // retained on this installation, scoped to the current credential slot.
  Future<String> createRecovery(String password) async {
    if (!await verifyPassword(password)) throw StateError('Invalid password');
    final slot = await db.credentialSlot();
    final bytes = _sodium.randombytes.buf(32);
    final key = _sodium.secureCopy(bytes);
    try {
      final sealed = CryptographyService(_sodium).encryptData(utf8.encode(password), key);
      await _secureStorage.write(key: _slot('recovery_$slot'), value: base64Encode(sealed));
      return base64UrlEncode(bytes);
    } finally {
      key.dispose();
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<void> revokeRecovery() async =>
      _secureStorage.delete(key: _slot('recovery_${await db.credentialSlot()}'));

  Future<String?> recover(String code) async {
    final data = await _secureStorage.read(key: _slot('recovery_${await db.credentialSlot()}'));
    if (data == null) return null;
    final bytes = base64Url.decode(code.trim());
    if (bytes.length != 32) return null;
    final key = _sodium.secureCopy(bytes);
    bytes.fillRange(0, bytes.length, 0);
    try {
      final plain = CryptographyService(_sodium).decryptData(base64Decode(data), key);
      try {
        final password = utf8.decode(plain);
        return await verifyPassword(password) ? password : null;
      } finally { plain.fillRange(0, plain.length, 0); }
    } finally { key.dispose(); }
  }

  /// Checks if biometric hardware is available on the device.
  Future<bool> isBiometricsAvailable() async {
    if (!primary) return false;
    if (defaultTargetPlatform == TargetPlatform.android) {
      return await _channel.invokeMethod<bool>('strongBiometrics') ?? false;
    }
    return _localAuth.canCheckBiometrics;
  }

  Future<bool> isBiometricsEnabled() async {
    if (!primary) return false;
    final enabled = await _secureStorage.read(key: _keyBiometricsEnabled);
    return enabled == 'true';
  }

  static const _channel = MethodChannel('com.example.veilvault/security');
  static const _wrapped = 'biometric_wrapped_v1';

  Future<void> enableBiometrics(String currentPassword) async {
    final sealed = await _channel.invokeMethod<String>('wrap', {'password': currentPassword});
    if (sealed == null) throw StateError('Biometric enrollment cancelled');
    await _secureStorage.write(key: _wrapped, value: sealed);
    await _secureStorage.write(key: _keyBiometricsEnabled, value: 'true');
    await _secureStorage.delete(key: _keyEncryptedMasterKey);
  }

  Future<String?> authenticateWithBiometrics() async {
    if (!await isBiometricsEnabled()) return null;
    final wrapped = await _secureStorage.read(key: _wrapped);
    String? password;
    if (wrapped != null) {
      password = await _channel.invokeMethod<String>('unwrap', {'wrapped': wrapped});
    } else {
      // Support existing users until a successful migration or manual unlock.
      if (!await _localAuth.authenticate(localizedReason: 'Migrate biometric unlock',
          options: const AuthenticationOptions(biometricOnly: true))) {
        return null;
      }
      password = await _secureStorage.read(key: _keyEncryptedMasterKey);
      if (password == null || !await verifyPassword(password)) return null;
      await enableBiometrics(password);
      return password;
    }
    if (password != null && !await verifyPassword(password)) {
      throw StateError('Biometric credential expired');
    }
    return password;
  }

  Future<void> disableBiometrics() async {
    await _secureStorage.delete(key: _keyBiometricsEnabled);
    await _secureStorage.delete(key: _keyEncryptedMasterKey);
    await _secureStorage.delete(key: _wrapped);
    await _channel.invokeMethod<bool>('forget');
  }
}