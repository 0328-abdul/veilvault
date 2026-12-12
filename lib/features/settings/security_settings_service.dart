import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SecuritySettingsService {
  static const _channel = MethodChannel('com.example.veilvault/security');
  static const String _keyFlagSecureEnabled = 'flag_secure_enabled';

  final FlutterSecureStorage _storage;

  SecuritySettingsService({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  /// Reads user preference (defaults to true for maximum privacy) and applies FLAG_SECURE.
  Future<bool> isFlagSecureEnabled() async {
    final value = await _storage.read(key: _keyFlagSecureEnabled);
    if (value == null) return true; // Default to enabled
    return value == 'true';
  }

  /// Sets FLAG_SECURE on Android and saves the user setting.
  Future<void> setFlagSecure(bool enable) async {
    try {
      if (enable) {
        await _channel.invokeMethod('enableFlagSecure');
      } else {
        await _channel.invokeMethod('disableFlagSecure');
      }
      await _storage.write(key: _keyFlagSecureEnabled, value: enable ? 'true' : 'false');
    } catch (e) {
      // Platform channel error handling
    }
  }

  /// Initializes FLAG_SECURE on app launch.
  Future<void> applyInitialSecuritySettings() async {
    final enabled = await isFlagSecureEnabled();
    await setFlagSecure(enabled);
  }
}
