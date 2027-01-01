import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Only derived caches are eligible. Never sweep the encrypted media directory.
class CacheMaintenance {
  static const maxPartBytes = 256 * 1024 * 1024;
  static const maxPreviewBytes = 64 * 1024 * 1024;
  static const resumeWindow = Duration(hours: 24);
  static final _partName = RegExp(r'^[a-f0-9]{64}\.vvpart$');
  static final _pickerId = RegExp(r'^\d{13}$');
  static final _active = <String>{};
  static final _previewTimers = <String, Timer>{};

  static Future<void> bestEffort(Future<void> Function() work) async {
    try {
      await work();
    } catch (_) {
      // Cache cleanup is retried on the next cold start.
    }
  }

  // Only release the operation's own private path after all writers finish.
  static Future<void> releaseScratch(FileSystemEntity? item) async {
    if (item == null) return;
    final parent = p.basename(item.parent.path);
    if (!const {'vault_temp', 'vault_tempwork', 'vault_tempdecoy'}.contains(parent)) return;
    if (item is Directory &&
        !RegExp(r'^(preview|import|rotate|health|sync)-').hasMatch(p.basename(item.path))) {
      return;
    }
    for (final delay in [0, 100, 500]) {
      if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
      try {
        if (await item.exists()) await item.delete(recursive: item is Directory);
        return;
      } on FileSystemException {
        // The native reader may still be closing the file.
      }
    }
  }

  static Future<void> coldStart() => bestEffort(() async {
    final cache = await getTemporaryDirectory();
    if (Platform.isAndroid) await clearPickerCopies(cache);
    await trimDownloads(cache);
  });

  static Future<bool> _directory(Directory dir) async =>
      await FileSystemEntity.type(dir.path, followLinks: false) == FileSystemEntityType.directory;

  // Android file_picker creates a timestamped directory for each selection.
  // Never delete the path returned by a picker outside this specific layout.
  static Future<void> releasePickerCopy(String? path) => bestEffort(() async {
    if (path == null || !Platform.isAndroid) return;
    await removePickerCopy(await getTemporaryDirectory(), File(path));
  });

  static Future<void> removePickerCopy(Directory cache, File copy) async {
    final root = Directory(p.join(cache.path, 'file_picker'));
    final dir = copy.parent;
    if (p.normalize(copy.path) != copy.path || !_pickerId.hasMatch(p.basename(dir.path)) ||
        !p.equals(dir.parent.path, root.path) ||
        !await _directory(root) || !await _directory(dir) ||
        await FileSystemEntity.type(copy.path, followLinks: false) != FileSystemEntityType.file) {
      return;
    }
    if (!p.isWithin(await root.resolveSymbolicLinks(), await copy.resolveSymbolicLinks())) return;
    await copy.delete();
    await bestEffort(() => dir.delete());
  }

  static Future<void> clearPickerCopies(Directory cache) => bestEffort(() async {
    final root = Directory(p.join(cache.path, 'file_picker'));
    if (!await _directory(root)) return;
    await for (final entry in root.list(followLinks: false)) {
      if (entry is Directory && _pickerId.hasMatch(p.basename(entry.path))) {
        await bestEffort(() async {
          await for (final item in entry.list(followLinks: false)) {
            if (item is File) await bestEffort(() => item.delete());
          }
          await entry.delete();
        });
      }
    }
  });

  static bool beginDownload(File part) => _active.add(part.path);

  static Future<void> finishDownload(File part, {required bool resumable}) async {
    try {
      if (!resumable) await bestEffort(() => part.delete());
    } finally {
      _active.remove(part.path);
    }
    await bestEffort(() async {
      if (await part.exists()) await trimDownloads(part.parent);
    });
  }

  static Future<void> trimDownloads(Directory cache, {int budget = maxPartBytes}) =>
      _trim(cache, budget, downloads: true);

  static Future<void> trimPreviews(Directory vault, {int budget = maxPreviewBytes}) =>
      _trim(Directory(p.join(vault.path, 'thumbs')), budget, downloads: false);

  static void previewWritten(Directory vault) {
    _previewTimers.putIfAbsent(vault.path, () => Timer(const Duration(seconds: 5), () {
      _previewTimers.remove(vault.path);
      unawaited(trimPreviews(vault));
    }));
  }

  static Future<void> _trim(Directory folder, int budget, {required bool downloads}) =>
      bestEffort(() async {
    if (!await _directory(folder) || (!downloads && !await _directory(folder.parent))) return;
    final candidates = <(File, FileStat)>[];
    final cutoff = DateTime.now().subtract(resumeWindow);
    await for (final entry in folder.list(followLinks: false)) {
      if (entry is! File || _active.contains(entry.path)) continue;
      final name = p.basename(entry.path);
      if (downloads ? !_partName.hasMatch(name) : !name.endsWith('.enc')) continue;
      final stat = await entry.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      final expired = downloads ? stat.modified.isBefore(cutoff)
          : !await File(p.join(folder.parent.path, name)).exists();
      if (expired || stat.size == 0) {
        if (!_active.contains(entry.path)) await bestEffort(() => entry.delete());
      } else {
        candidates.add((entry, stat));
      }
    }
    candidates.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
    var remaining = budget;
    for (final (file, stat) in candidates) {
      if (_active.contains(file.path)) continue;
      if (stat.size <= remaining) {
        remaining -= stat.size;
      } else {
        await bestEffort(() => file.delete());
      }
    }
  });
}
