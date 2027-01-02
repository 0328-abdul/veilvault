import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../vault/vault_repository.dart';

/// Android only receives fixed operation identifiers and numeric progress.
/// Tying notices to the unlocked repository also rejects late callbacks.
class VaultNotifications {
  static const _channel = MethodChannel('com.example.veilvault/notices');
  static VaultRepository? _owner;
  static final _active = <String, TransferNotice>{};

  static Future<Map<String, dynamic>> call(String method, [Map<String, Object>? args]) async {
    if (!Platform.isAndroid) return {};
    try {
      return await _channel.invokeMapMethod<String, dynamic>(method, args) ?? {};
    } on PlatformException {
      return {};
    } on MissingPluginException {
      return {};
    }
  }

  static void unlock(VaultRepository repo, void Function() lockVault) {
    if (!Platform.isAndroid || repo.database.space.isNotEmpty) return;
    _owner = repo;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'command') {
        final args = call.arguments as Map;
        if (args['action'] == 'Open') {
          if (_active.isEmpty) lockVault();
          return;
        }
        _active[args['token']]?.command?.call(args['action'] as String);
      }
    });
    for (final notice in _active.values) {
      if (notice._drive) notice._send(notice._paused ? 'paused' : 'active');
    }
    unawaited(reminders(repo));
  }

  static void lock({bool keepDrive = false}) {
    _owner = null;
    _active.removeWhere((_, notice) => !keepDrive || !notice._drive);
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler(null);
    unawaited(call('lock', {'keepDrive': keepDrive}));
    for (final notice in _active.values) {
      notice._send(notice._paused ? 'paused' : 'active');
    }
  }

  static TransferNotice? start(VaultRepository repo, String kind, {void Function(String)? command}) {
    if (repo != _owner) return null;
    final notice = TransferNotice._(kind, command);
    _active[notice.token] = notice;
    notice.update(0, 0, force: true);
    return notice;
  }

  static Future<List<String>> reminders(VaultRepository repo) async {
    if (_owner != repo) return [];
    try {
      final options = await call('status');
      final last = options['lastBackup'] as int? ?? 0;
      final now = DateTime.now();
      final db = await repo.database.database;
      final row = (await db.rawQuery('''
        SELECT EXISTS(SELECT 1 FROM vault_files WHERE isDeleted=0) AS files,
          EXISTS(SELECT 1 FROM vault_files WHERE isDeleted=0 AND createdAt > ?) AS pending,
          EXISTS(SELECT 1 FROM vault_state WHERE name='pending_import') AS interrupted,
          (SELECT MIN(deletedAt) FROM (
            SELECT MIN(deletedAt) AS deletedAt FROM vault_files WHERE isDeleted=1
            UNION ALL SELECT MIN(deletedAt) FROM vault_folders WHERE isDeleted=1
          )) AS oldest
      ''', [DateTime.fromMillisecondsSinceEpoch(last).toIso8601String()])).single;
      final files = row['files'] == 1;
      final pending = row['pending'] == 1;
      final interrupted = row['interrupted'] == 1;
      final due = DateTime.tryParse(row['oldest'] as String? ?? '')?.add(const Duration(days: 30));
      final low = (await const MethodChannel('com.example.veilvault/security')
              .invokeMethod<int>('freeSpace') ?? (1 << 40)) < 512 * 1024 * 1024;
      if (_owner != repo) return [];
      await call('snapshot', {'files': files, 'pending': pending, 'interrupted': interrupted,
        'trashDue': due?.millisecondsSinceEpoch ?? 0});
      return [
        if (interrupted) 'Check the unfinished import in your library.',
        if (low) 'Less than 512 MB of free storage remains.',
        if (due != null && due.isBefore(now.add(const Duration(days: 3))))
          'Some recycle bin items are near the 30-day limit.',
        if (files && last == 0) 'Check your Drive backup. No successful upload recorded here yet.'
        else if (pending) 'Files added since the last recorded Drive backup may need a backup.'
        else if (files && now.millisecondsSinceEpoch - last >= Duration(days: options['days'] as int? ?? 7).inMilliseconds)
          'Review your last Drive backup.',
      ];
    } catch (_) {
      return ['Unable to check reminders. Try again later.'];
    }
  }
}

class TransferNotice {
  TransferNotice._(this.kind, this.command);
  final String kind;
  final void Function(String)? command;
  final token = const Uuid().v4();
  final _clock = Stopwatch()..start();
  int _done = 0, _total = 0;
  bool _paused = false;
  bool _drive = false;

  void beginDriveRestore(int total) {
    _drive = true;
    update(0, total, force: true);
  }

  void pause(bool paused) {
    _paused = paused;
    update(_done, _total, force: true);
  }

  void update(int done, int total, {bool force = false}) {
    if (!VaultNotifications._active.containsKey(token)) return;
    if (!force && done == _done && total == _total) return;
    if (!force && total == _total && done != total && _clock.elapsedMilliseconds < 600) return;
    _clock.reset();
    _done = done;
    _total = total;
    _send(_paused ? 'paused' : 'active');
  }

  void _send(String state) {
    unawaited(VaultNotifications.call('show', {
      'kind': kind, 'token': token, 'state': state, 'done': _done,
      'total': _total, 'controls': command != null && VaultNotifications._owner != null,
      'drive': _drive, 'locked': VaultNotifications._owner == null,
    }));
  }

  void finish({required bool success, bool cancelled = false}) {
    if (VaultNotifications._active.remove(token) == null) return;
    _send(cancelled ? 'cancelled' : success ? 'done' : 'failed');
    final owner = VaultNotifications._owner;
    if (owner != null) unawaited(VaultNotifications.reminders(owner));
  }
}
