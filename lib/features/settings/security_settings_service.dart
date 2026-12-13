import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SecuritySettingsService {
  static const _channel = MethodChannel('com.example.veilvault/security');
  static const String _keyFlagSecureEnabled = 'flag_secure_enabled';
  static const String _keyAutoLockEnabled = 'auto_lock_enabled';
  static const String _keyShowWipeCloudData = 'show_wipe_cloud_data';
  static const String _keyShowCacheStats = 'show_cache_stats';

  final FlutterSecureStorage _storage;

  bool isIntentionalBackground = false;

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
    } catch (_) {}
  }

  /// Initializes FLAG_SECURE on app launch.
  Future<void> applyInitialSecuritySettings() async {
    final enabled = await isFlagSecureEnabled();
    await setFlagSecure(enabled);
  }

  Future<bool> isAutoLockEnabled() async {
    final value = await _storage.read(key: _keyAutoLockEnabled);
    if (value == null) return false;
    return value == 'true';
  }

  Future<void> setAutoLock(bool enable) async {
    await _storage.write(key: _keyAutoLockEnabled, value: enable ? 'true' : 'false');
  }

  Future<bool> isWipeCloudDataVisible() async {
    final value = await _storage.read(key: _keyShowWipeCloudData);
    if (value == null) return true; // Default to visible
    return value == 'true';
  }

  Future<void> setWipeCloudDataVisible(bool enable) async {
    await _storage.write(key: _keyShowWipeCloudData, value: enable ? 'true' : 'false');
  }

  Future<bool> isCacheStatsVisible() async {
    final value = await _storage.read(key: _keyShowCacheStats);
    if (value == null) return true; // Default to visible
    return value == 'true';
  }

  Future<void> setCacheStatsVisible(bool enable) async {
    await _storage.write(key: _keyShowCacheStats, value: enable ? 'true' : 'false');
  }
}
