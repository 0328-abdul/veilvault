import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../experience.dart';
import '../../models/vault_file.dart';
import 'vault_service.dart';
import '../notifications/notifications.dart';
import 'import_checkpoint.dart';
import 'cache_maintenance.dart';

class TransferDialog extends StatefulWidget {
  final VaultService service;
  final String password;
  final bool folder, move, includeHidden, resumeOnUnlock, autoResuming;
  final String? resumePrefix;
  final int? parentId;
  final List<VaultFile>? exports;
  final List<String>? shared;

  const TransferDialog({super.key, required this.service, required this.password,
    this.resumeOnUnlock = false, this.autoResuming = false,
    this.resumePrefix, this.includeHidden = false, this.folder = false, this.move = false,
    this.parentId, this.exports, this.shared});

  @override
  State<TransferDialog> createState() => _TransferDialogState();
}

class _TransferDialogState extends State<TransferDialog> {
  final _pending = <Map<String, Object>>[];
  final _failures = <String>[];
  final _elapsed = Stopwatch();
  bool _stopped = false, _finished = false, _polling = false, _picked = false;
  bool _pause = false, _waiting = false, _canRetry = false;
  bool _scanning = false, _copying = false;
  String? _resumeCopy;
  bool _temporaryOnly = false;

  Future<void> _forget(String prefix) async {
    try {
      await platform.invokeMethod<bool>('forgetCopyResume', {'prefix': prefix});
    } catch (_) {
      // The native grant also expires on a subsequent app launch.
    }
  }
  bool _interrupted = false;
  int _total = 0, _processed = 0, _failed = 0, _saved = 0, _retained = 0;
  int _found = 0, _folders = 0, _unreadable = 0, _bytes = 0, _size = 0;
  final _foldersByIndex = <int, int>{};
  int _skippedHidden = 0;
  late final ImportCheckpoint _checkpoint;
  int _resumed = 0, _totalBytes = -1, _completedBytes = 0;
  final _working = Stopwatch();
  int? _destination;
  String _stage = 'Opening file picker…', _name = '', _error = '';
  Directory? _dir;
  Timer? _timer;
  Completer<bool>? _decision;
  File? _writing;
  bool get _cancelled => _stopped || !mounted;
  bool get _exporting => widget.exports != null;

  @override
  void initState() {
    super.initState();
    _destination = widget.parentId;
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _run(); });
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (!_finished) {
      _interrupted = !_stopped && !_canRetry && !_pause && _error.isEmpty;
      _stop();
    }
    super.dispose();
  }

  TransferNotice? _notice;

  void _command(String action) {
    if (_cancelled || _finished) return;
    if (action == 'Cancel') {
      _stop();
    } else if (!_canRetry) {
      _pause = action == 'Pause';
      _notice?.pause(_pause);
    }
    _refresh();
  }

  void _stop() {
    _stopped = true;
    _notice?.finish(success: false, cancelled: true);
    _notice = null;
    final prefix = _resumeCopy;
    if (!_interrupted && prefix != null) unawaited(_forget(prefix));
    if (_picked) unawaited(platform.invokeMethod<void>('cancelImport').catchError((_) {}));
    if (_decision?.isCompleted == false) _decision!.complete(false);
  }

  void _refresh() { if (mounted) setState(() {}); }

  Future<void> _tick() async {
    if (_polling || !mounted) return;
    _polling = true;
    if (!_stopped) _notice?.update(_processed, _total);
    try {
      if (_scanning || _copying) {
        final stats = await platform.invokeMapMethod<String, dynamic>('importProgress');
        if (stats != null) {
          _found = stats['count'] as int;
          _folders = stats['folders'] as int;
          if (_copying) _bytes = stats['bytes'] as int;
        }
      } else if (_writing != null) {
        _bytes = await _writing!.length();
      }
    } catch (_) {
      // The output may already have been closed or moved to the next phase.
    } finally {
      _polling = false;
      _refresh();
    }
  }

  Future<void> _run() async {
    final settings = widget.service.securitySettingsService;
    final service = widget.service;
    final moving = widget.move;
    final exports = widget.exports;
    final shared = widget.shared;
    try {
      if (exports == null && shared == null) {
        if (widget.autoResuming && widget.folder && !moving && widget.resumePrefix != null) {
          _resumeCopy = '${service.backups.repo.database.space}/${widget.resumePrefix}';
          _picked = await platform.invokeMethod<bool>('resumeCopy', {'prefix': _resumeCopy}) == true;
        } else {
          if (settings != null) settings.isIntentionalBackground = true;
          try {
            _picked = await platform.invokeMethod<bool>('pickImport', {
              'tree': widget.folder, 'remember': widget.resumeOnUnlock && widget.folder && !moving,
            }) == true;
          } finally {
            if (settings != null) settings.isIntentionalBackground = false;
          }
        }
        if (!_picked || !mounted) {
          if (mounted) Navigator.pop(context);
          return;
        }
      }
      _notice = VaultNotifications.start(service.backups.repo,
          _exporting ? 'export' : 'import', command: _command);
      _elapsed.start();
      _timer = Timer.periodic(const Duration(milliseconds: 350), (_) => _tick());
      if (shared != null) {
        _total = shared.length;
        for (final path in shared) {
          if (!await _ready()) break;
          final file = File(path);
          _name = p.basename(path);
          _stage = 'Encrypting shared file';
          _refresh();
          try {
            if (!p.isAbsolute(path) || !await file.exists() ||
                !const ['.jpg','.jpeg','.png','.gif','.webp','.heic','.bmp','.mp4','.mov','.avi','.mkv','.webm','.3gp','.m4v']
                    .contains(p.extension(path).toLowerCase())) {
              throw const FormatException('Unsupported shared media');
            }
            _size = await file.length();
            _bytes = 0;
            await service.encryptAndStoreFile(inputFile: file, password: widget.password,
                folderId: _destination, cancelled: () => _cancelled, onWriting: (file) => _writing = file);
            _saved++;
          } catch (e) {
            if (!_cancelled) _failure(_name, e);
          } finally { _writing = null; }
          _processed++;
        }
      } else if (exports != null) {
        _total = exports.length;
        for (final file in exports) {
          if (!await _ready()) break;
          _name = file.originalName;
          _stage = 'Exporting';
          _refresh();
          try {
            await service.exportToGallery(vaultFile: file, password: widget.password);
            _saved++;
          } catch (e) { _failure(_name, e); }
          _processed++;
        }
      } else {
        _scanning = true;
        _stage = 'Scanning selection';
        _refresh();
        _dir = await service.createImportDirectory();
        if (_cancelled) return;
        final scan = await platform.invokeMapMethod<String, dynamic>('scanImport',
            {'tree': widget.folder, 'directory': _dir!.path, 'includeHidden': widget.includeHidden});
        _scanning = false;
        if (_cancelled || scan == null) return;
        _total = scan['count'] as int;
        _unreadable = scan['unreadable'] as int;
        _skippedHidden = scan['skippedHidden'] as int;
        if (_total == 0 && (!widget.folder || _unreadable > 0)) { _error = 'No readable files found in this selection.'; return; }
        _totalBytes = scan['totalBytes'] as int;
        _checkpoint = ImportCheckpoint(service.backups.repo, scan['selection'] as String, _destination);
        if (widget.resumePrefix != null && widget.resumePrefix != _checkpoint.prefix) {
          _error = 'Different selection. Choose the original folder or files in the same order.';
          return;
        }
        await _checkpoint.load();
        if (!mounted || _cancelled) return;
        if (_checkpoint.previous.isNotEmpty && widget.resumePrefix == null) {
          final resume = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
            title: const Text('Resume interrupted import?'),
            scrollable: true,
            content: const Text('Resume checks the selected files and skips matching completed copies. Skipped originals stay on the device. Starting over may create duplicates.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Start over')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Resume')),
            ],
          ));
          if (resume == null || _cancelled) { _stopped = true; return; }
          if (!resume) await _checkpoint.clear();
        }
        if (_cancelled) return;
        await _checkpoint.remember(parent: widget.parentId, folder: widget.folder,
            move: moving, hidden: widget.includeHidden, autoResume: widget.resumeOnUnlock);
        unawaited(VaultNotifications.reminders(service.backups.repo));
        final prefix = '${service.backups.repo.database.space}/${_checkpoint.prefix}';
        final remember = widget.resumeOnUnlock && widget.folder && !moving;
        if (remember) _resumeCopy = prefix;
        if (!widget.autoResuming) {
          try {
            final granted = await platform.invokeMethod<bool>('prepareCopyResume',
                {'prefix': prefix, 'remember': remember});
            _temporaryOnly = remember && granted != true;
          } catch (_) {
            _temporaryOnly = remember;
          }
        }
        if (_cancelled) return;
        _working.start();
        if (widget.folder) {
          final marker = _checkpoint.marker(['root']);
          _destination = await _checkpoint.folder(marker, _destination) ??
              (await service.createFolder(scan['name'] as String, parentId: _destination,
                  checkpoint: marker)).id;
          _foldersByIndex[0] = _destination!;
        }
        var input = File(p.join(_dir!.path, 'selection.jsonl'));
        int pass = 0;
        while (!_cancelled) {
          final retry = File(p.join(_dir!.path, 'retry-${pass++}'));
          await _importPass(input, retry);
          if (_cancelled || _error.isNotEmpty || _failed == 0) break;
          _decision = Completer<bool>();
          _notice?.finish(success: false);
          _notice = null;
          _canRetry = true;
          _stage = 'Import report';
          _name = '';
          _refresh();
          final again = await _decision!.future;
          _canRetry = false;
          if (!again || !mounted) {
            if (mounted) Navigator.pop(context);
            break;
          }
          _notice = VaultNotifications.start(service.backups.repo, 'import', command: _command);
          input = retry;
          _total = _failed;
          _processed = _failed = 0;
          _failures.clear();
        }
        if (!_cancelled && _failed == 0 && _unreadable == 0 && _error.isEmpty) {
          await _checkpoint.clear();
          if (_resumeCopy != null) await _forget(_resumeCopy!);
          _resumeCopy = null;
        }
      }
    } catch (e) {
      if (!_cancelled) _error = friendly(e);
    } finally {
      _timer?.cancel();
      _notice?.finish(success: _error.isEmpty && _failed == 0 && _unreadable == 0 && _retained == 0,
          cancelled: _cancelled);
      if (_total > 0) {
        final action = exports != null ? 'Export' : moving ? 'Move' : 'Copy';
        final outcome = _cancelled ? 'Stopped' : _error.isNotEmpty ? 'Interrupted'
            : _failed > 0 || _unreadable > 0 ? 'Partial' : 'Finished';
        unawaited(service.backups.recordActivity(action,
            '$outcome • $_saved saved, $_resumed verified, $_failed failed, $_unreadable unreadable, $_retained originals retained'));
      }
      _elapsed.stop();
      if (_picked) {
        if (!_interrupted && _resumeCopy != null) await _forget(_resumeCopy!);
        try { await platform.invokeMethod<void>('finishImport', {'resumeCopy': _interrupted ? _resumeCopy : null}); } catch (_) {}
      }
      await CacheMaintenance.releaseScratch(_dir);
      _finished = true;
      _name = '';
      _scanning = _copying = _waiting = false;
      _stage = _stopped ? 'Stopped' : _exporting ? 'Export report' : 'Import report';
      _refresh();
    }
  }

  Future<bool> _ready() async {
    final timing = _working.isRunning;
    if (timing && _pause) _working.stop();
    while (_pause && !_cancelled) {
      _waiting = true;
      await Future<void>.delayed(const Duration(milliseconds: 160));
    }
    _waiting = false;
    if (timing && !_cancelled) _working.start();
    return !_cancelled;
  }

  void _failure(String name, Object error) {
    _failed++;
    if (_failures.length < 50) _failures.add('$name — ${friendly(error)}');
  }

  Future<void> _importPass(File manifest, File retry) async {
    final sink = retry.openWrite();
    final lines = StreamIterator(manifest.openRead().transform(utf8.decoder).transform(const LineSplitter()));
    Future<(int, Object?, String)> stage(Map<String, dynamic> item, int slot) async {
      try {
        final result = await platform.invokeMapMethod<String, dynamic>('stageImport', {...item, 'slot': slot});
        return (result!['length'] as int, null, base64Encode(result['digest'] as List<int>));
      } catch (e) {
        return (0, e, '');
      }
    }

    Future<(int, Object?, String)>? pending;
    var nextSlot = 0;
    try {
      var more = await lines.moveNext();
      while (more && await _ready()) {
        final line = lines.current;
        more = await lines.moveNext();
        final item = jsonDecode(line) as Map<String, dynamic>;
        final parent = widget.folder ? _foldersByIndex[item['parent']] : _destination;
        if (widget.folder && parent == null) throw const FormatException('Unknown parent folder');
        if (item['folder'] case final int index) {
          _stage = 'Creating folders';
          _name = item['name'] as String;
          final marker = _checkpoint.marker(['folder', parent, item['document']]);
          _foldersByIndex[index] = await _checkpoint.folder(marker, parent) ??
              (await widget.service.createFolder(_name, parentId: parent, checkpoint: marker)).id!;
          continue;
        }
        final slot = nextSlot;
        nextSlot = 1 - slot;
        final staged = File(p.join(_dir!.path, 'input$slot'));
        _name = item['name'] as String;
        _size = item['size'] as int;
        _bytes = 0;
        _stage = 'Reading file';
        _copying = true;
        _refresh();
        try {
          final read = await (pending ?? stage(item, slot));
          pending = null;
          if (read.$2 != null) throw read.$2!;
          _size = read.$1;
          final marker = _checkpoint.marker(['file', parent, item['uri'], _name, read.$3]);
          if (_checkpoint.previous.containsKey(marker)) {
            _copying = false;
            _stage = 'Verifying previous copy';
            _refresh();
            try {
              if (await _checkpoint.alreadySaved(marker, parent,
                  widget.service.backups.cipher, widget.password, read.$3)) {
                _resumed++;
                _processed++;
                _completedBytes += _size;
                continue;
              }
            } catch (_) {
              if (_cancelled) break;
              _failed++;
              if (_failures.length < 50) {
                _failures.add('$_name — Could not verify the saved copy. Keep the original and run Check vault integrity in Backups.');
              }
              sink.writeln(line);
              _processed++;
              continue;
            }
          }
          // Only prefetch small inputs to bound extra storage. The other
          // slot is never reused until its previous encryption has finished.
          if (!_pause && !_cancelled && more && _size <= 8 * 1024 * 1024) {
            final next = jsonDecode(lines.current) as Map<String, dynamic>;
            final length = next['size'] as int? ?? 0;
            if (length > 0 && length <= 8 * 1024 * 1024) {
              pending = stage(next, 1 - slot);
            }
          }
          _copying = false;
          if (_cancelled) break;
          _stage = widget.move ? 'Encrypting and verifying' : 'Encrypting';
          _bytes = 0;
          _refresh();
          await widget.service.encryptAndStoreFile(
            checkpoint: marker,
            onWriting: (output) => _writing = output,
            inputFile: staged, displayName: _name, password: widget.password, folderId: parent,
            cancelled: () => _cancelled, deleteOriginal: widget.move,
            sourceDigest: read.$3,
            verifiedMove: (size) {
              _retained++;
              _pending.add({'contentUri': item['uri'] as String, 'fileSize': size, 'digest': read.$3});
            },
          );
          _saved++;
          _completedBytes += _size;
        } catch (e) {
          if (_cancelled) break;
          _failure(_name, e);
          sink.writeln(line);
          if (_failed % 32 == 0) await sink.flush();
          if (e.toString().toLowerCase().contains('space')) {
            _error = 'Not enough free space. Free storage and import the remaining files.';
            break;
          }
        } finally {
          _copying = false;
          _writing = null;
          if (await staged.exists()) await staged.delete();
        }
        _processed++;
        if (_pending.length >= 32) await _removeOriginals();
      }
      if (_error.isEmpty) await _removeOriginals();
    } finally {
      await pending;
      await lines.cancel();
      await sink.close();
    }
  }

  Future<void> _removeOriginals() async {
    if (_pending.isEmpty || _cancelled) return;
    final settings = widget.service.securitySettingsService;
    _stage = 'Checking originals for removal';
    _name = '';
    _refresh();
    try {
      if (settings != null) settings.isIntentionalBackground = true;
      final count = await platform.invokeMethod<int>('deleteVerified', {'entries': _pending});
      _retained -= count ?? 0;
    } catch (_) {
      // Keep originals when Android cannot confirm removal.
    } finally {
      if (settings != null) settings.isIntentionalBackground = false;
      _pending.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _finished || _canRetry;
    final seconds = _working.elapsedMilliseconds / 1000;
    final speed = seconds >= 3 && _completedBytes > 0 ? _completedBytes / seconds : 0.0;
    final estimate = speed > 0 && _totalBytes > _completedBytes
        ? Duration(seconds: ((_totalBytes - _completedBytes) / speed).ceil()).toString().split('.').first : null;
    final progress = _total == 0 ? null : _processed / _total;
    final title = _waiting ? 'Paused' : _stopped && !_finished ? 'Stopping safely…' : _stage;
    return PopScope(canPop: _finished, child: AlertDialog(
      scrollable: true,
      title: Text(title),
      content: SizedBox(width: 370, child: Column(mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (!report) ...[
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 12),
          if (_temporaryOnly) const Text('Temporary access only. Select the folder again after a restart.'),
          if (_scanning) Text('$_found files found • $_folders folders scanned'),
          if (_name.isNotEmpty) Text(_name, maxLines: 2, overflow: TextOverflow.ellipsis),
          if (_total > 0) Text('$_processed of $_total processed'),
          if (_copying || _writing != null) Text('${storageSize(_bytes)}${_size > 0 ? " / ${storageSize(_size)}" : ""}'),
          if (_elapsed.isRunning) Text('Elapsed: ${_elapsed.elapsed.toString().split(".").first}'),
          if (_totalBytes > 0) Text('${storageSize(_completedBytes)} of ${storageSize(_totalBytes)} completed'),
          if (speed > 0 && !_waiting) Text('${storageSize(speed.round())}/s'
              '${estimate == null ? "" : " • about $estimate left"}'),
          if (_pause && !_waiting) const Text('Pausing after this file…'),
        ],
        if (_total > 0) Text('${_exporting ? "Exported" : "Imported"} $_saved • Failed $_failed'),
        if (widget.move && _retained > 0) Text('Originals still on device: $_retained'),
        if (_resumed > 0) Text('Previously imported: $_resumed • Originals kept'),
        if (_foldersByIndex.isNotEmpty) Text('Folders processed: ${_foldersByIndex.length}'),
        if (_skippedHidden > 0) Text('Hidden entries skipped: $_skippedHidden (including any nested contents)'),
        if (_unreadable > 0) Text('$_unreadable entries could not be fully scanned. Check the source folder.'),
        if (_error.isNotEmpty) Text(_error),
        if (report) ...[
          if (_stopped || _error.isNotEmpty) const Text('Completed files are kept. Unprocessed originals have not been removed.'),
          if (_picked && (_stopped || _failed > 0 || _error.isNotEmpty))
            const Text('Select the same folder or file list in the same vault location to resume.'),
          if (_failed > 50) const Text('First 50 failures shown.'),
          for (final failure in _failures) Text(failure),
        ],
      ])),
      actions: [
        if (_finished) FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))
        else if (_canRetry) ...[
          TextButton(onPressed: () { if (!_decision!.isCompleted) _decision!.complete(false); }, child: const Text('Keep results')),
          FilledButton(onPressed: () { if (!_decision!.isCompleted) _decision!.complete(true); }, child: const Text('Retry failed')),
        ] else if (_elapsed.isRunning) ...[
          if (!_scanning) TextButton(onPressed: _stopped ? null : () => _command(_pause ? 'Resume' : 'Pause'),
            child: Text(_pause ? 'Resume' : 'Pause after file')),
          TextButton(onPressed: _stopped ? null : () { _stop(); _refresh(); }, child: const Text('Cancel')),
        ],
      ],
    ));
  }
}
