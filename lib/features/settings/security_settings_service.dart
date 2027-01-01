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

  // A picker may defer immediate locking once, never indefinitely.
  int takeBackgroundDelay() {
    final picker = isIntentionalBackground;
    isIntentionalBackground = false;
    if (!picker) return lockDelay;
    return lockDelay == 0 || lockDelay > 60 ? 60 : lockDelay;
  }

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
    if (value == null) return true;
    return value == 'true';
  }

  Future<void> setAutoLock(bool enable) async {
    await _storage.write(key: _keyAutoLockEnabled, value: enable ? 'true' : 'false');
    autoLock = enable;
  }

  int lockDelay = 0;
  bool autoLock = true;

  Future<void> loadLockSettings() async {
    autoLock = await isAutoLockEnabled();
    final saved = int.tryParse(await _storage.read(key: 'lock_delay') ?? '');
    lockDelay = const [0, 15, 60, 300].contains(saved) ? saved! : 0;
  }

  Future<void> setLockDelay(int seconds) async {
    await _storage.write(key: 'lock_delay', value: seconds.toString());
    lockDelay = seconds;
  }

  Future<bool> condition(String name) async =>
      await _storage.read(key: 'schedule_$name') == 'true';

  Future<void> setCondition(String name, bool enabled) =>
      _storage.write(key: 'schedule_$name', value: enabled.toString());

  Future<bool> conditionsMet() async {
    final wifi = await condition('wifi');
    final charging = await condition('charging');
    if (!wifi && !charging) return true;
    final state = await _channel.invokeMapMethod<String, bool>('backupConditions');
    return (!wifi || state?['wifi'] == true) && (!charging || state?['charging'] == true);
  }

  Future<bool> dailyBackup(String account) async =>
      await _storage.read(key: 'daily_$account') == 'true';

  Future<void> setDailyBackup(String account, bool enabled) =>
      _storage.write(key: 'daily_$account', value: enabled.toString());

  Future<bool> backupDue(String account) async {
    final raw = await _storage.read(key: 'last_sync_$account');
    final last = DateTime.tryParse(raw ?? '');
    return last == null || DateTime.now().difference(last).inHours >= 24;
  }

  Future<void> recordBackup(String account) =>
      _storage.write(key: 'last_sync_$account', value: DateTime.now().toUtc().toIso8601String());

  Future<bool> isWipeCloudDataVisible() async {
    final value = await _storage.read(key: _keyShowWipeCloudData);
    if (value == null) return false; // Cloud wipe is opt-in.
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
