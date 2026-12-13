import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:sodium_libs/sodium_libs_sumo.dart';

class AuthService {
  final FlutterSecureStorage _secureStorage;
  final LocalAuthentication _localAuth;
  final SodiumSumo _sodium;

  static const String _keyMasterKeyHash = 'master_key_hash';
  static const String _keyBiometricsEnabled = 'biometrics_enabled';
  static const String _keyEncryptedMasterKey = 'encrypted_master_key';

  AuthService({
    FlutterSecureStorage? secureStorage,
    LocalAuthentication? localAuth,
    required SodiumSumo sodium,
  })  : _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _localAuth = localAuth ?? LocalAuthentication(),
        _sodium = sodium;

  /// Checks if a master password has already been set up for this vault.
  Future<bool> isVaultInitialized() async {
    final hash = await _secureStorage.read(key: _keyMasterKeyHash);
    return hash != null;
  }

  /// Sets up the initial master password for a new vault.
  Future<void> setupMasterPassword(String password) async {
    final salt = _sodium.randombytes.buf(16);
    final passwordBytes = utf8.encode(password);

    // Derive key using Argon2id with UTF-8 byte encoding
    final masterKey = _sodium.crypto.pwhash(
      outLen: 32,
      password: Int8List.fromList(passwordBytes),
      salt: salt,
      opsLimit: _sodium.crypto.pwhash.opsLimitInteractive,
      memLimit: _sodium.crypto.pwhash.memLimitInteractive,
      alg: CryptoPwhashAlgorithm.argon2id13,
    );

    // Save salt + hash in Android Keystore for verification
    final hashBytes = _sodium.crypto.genericHash(
      message: masterKey.extractBytes(),
    );

    final payload = {
      'salt': base64Encode(salt),
      'hash': base64Encode(hashBytes),
    };

    await _secureStorage.write(
      key: _keyMasterKeyHash,
      value: jsonEncode(payload),
    );

    // Automatically enable biometrics upon setup if hardware is available
    if (await isBiometricsAvailable()) {
      await enableBiometrics(password);
    }

    masterKey.dispose();
  }

  /// Verifies if the entered password matches the vault master password.
  Future<bool> verifyPassword(String password) async {
    final rawData = await _secureStorage.read(key: _keyMasterKeyHash);
    if (rawData == null) return false;

    final data = jsonDecode(rawData) as Map<String, dynamic>;
    final salt = base64Decode(data['salt'] as String);
    final storedHash = data['hash'] as String;
    final passwordBytes = utf8.encode(password);

    final derivedKey = _sodium.crypto.pwhash(
      outLen: 32,
      password: Int8List.fromList(passwordBytes),
      salt: salt,
      opsLimit: _sodium.crypto.pwhash.opsLimitInteractive,
      memLimit: _sodium.crypto.pwhash.memLimitInteractive,
      alg: CryptoPwhashAlgorithm.argon2id13,
    );

    final computedHashBytes = _sodium.crypto.genericHash(
      message: derivedKey.extractBytes(),
    );
    final computedHash = base64Encode(computedHashBytes);

    derivedKey.dispose();
    return storedHash == computedHash;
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

  /// Enables biometric unlock by wrapping the password in Keystore protected storage.
  Future<void> enableBiometrics(String currentPassword) async {
    await _secureStorage.write(key: _keyBiometricsEnabled, value: 'true');
    await _secureStorage.write(key: _keyEncryptedMasterKey, value: currentPassword);
  }

  /// Authenticates using biometrics and returns the master password if successful.
  Future<String?> authenticateWithBiometrics() async {
    final enabled = await isBiometricsEnabled();
    if (!enabled) {
      throw Exception('Biometric authentication is not enabled. Please unlock with your password first.');
    }

    final authenticated = await _localAuth.authenticate(
      localizedReason: 'Scan your fingerprint to unlock VeilVault',
      options: const AuthenticationOptions(
        biometricOnly: false, // Allows in-display sensors + fallback
        stickyAuth: true,
        useErrorDialogs: true,
      ),
    );

    if (authenticated) {
      return await _secureStorage.read(key: _keyEncryptedMasterKey);
    }
    return null;
  }

  Future<void> disableBiometrics() async {
    await _secureStorage.delete(key: _keyBiometricsEnabled);
    await _secureStorage.delete(key: _keyEncryptedMasterKey);
  }
}
