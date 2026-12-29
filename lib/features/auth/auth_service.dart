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


  static const String _keyBiometricsEnabled = 'biometrics_enabled';
  static const String _keyEncryptedMasterKey = 'encrypted_master_key';

  AuthService({
    FlutterSecureStorage? secureStorage,
    LocalAuthentication? localAuth,
    required this._sodium,
  })  : _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _localAuth = localAuth ?? LocalAuthentication();

  /// Checks if a master password has already been set up for this vault.
  Future<bool> isVaultInitialized() async {
    final slot = await VaultDatabase.instance.credentialSlot();
    final hash = await _secureStorage.read(key: slot);
    if (hash == null && (slot != 'master_key_hash' ||
        (await (await VaultDatabase.instance.database).query('vault_files', columns: ['id'], limit: 1)).isNotEmpty)) {
      throw StateError('Secure credential unavailable. Existing vault preserved.');
    }
    return hash != null;
  }

  /// Sets up the initial master password for a new vault.
  Future<void> setupMasterPassword(String password) async {
    if (await isVaultInitialized()) throw StateError('Vault already initialized');
    await prepareCredential(password, await VaultDatabase.instance.credentialSlot());
  }

  Future<void> prepareCredential(String password, String slot) async {
    final salt = _sodium.randombytes.buf(16);
    final payload = {
      'salt': base64Encode(salt),
      'hash': await _verifier(password, salt),
    };
    await _secureStorage.write(
      key: slot,
      value: jsonEncode(payload),
    );

  }

  Future<void> removeCredential(String slot) => _secureStorage.delete(key: slot);

  /// Verifies if the entered password matches the vault master password.
  Future<bool> verifyPassword(String password) async {
    final rawData = await _secureStorage.read(key: await VaultDatabase.instance.credentialSlot());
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

  /// Checks if biometric hardware is available on the device.
  Future<bool> isBiometricsAvailable() async {
    final canAuthenticateWithBiometrics = await _localAuth.canCheckBiometrics;
    final canAuthenticate = canAuthenticateWithBiometrics || await _localAuth.isDeviceSupported();
    return canAuthenticate;
  }

  Future<bool> isBiometricsEnabled() async {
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
    return password != null && await verifyPassword(password) ? password : null;
  }

  Future<void> disableBiometrics() async {
    await _secureStorage.delete(key: _keyBiometricsEnabled);
    await _secureStorage.delete(key: _keyEncryptedMasterKey);
    await _secureStorage.delete(key: _wrapped);
    await _channel.invokeMethod<void>('forget');
  }
}