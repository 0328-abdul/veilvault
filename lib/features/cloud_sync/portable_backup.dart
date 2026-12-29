import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:googleapis/drive/v3.dart' as drive;
import 'package:path/path.dart' as p;

import 'drive_service.dart';

/// A portable file consists of an 8-byte magic followed by records of
/// u32 name length, u64 payload length, UTF-8 opaque name and ciphertext.
class PortableBackup implements BackupSource {
  static const magic = 'VVPK0001';
  final File archive;
  final _records = <String, (int, int)>{};

  PortableBackup(this.archive);

  static Future<void> write(File target, Map<String, File> entries,
      bool Function() cancelled) async {
    final sink = target.openWrite();
    try {
      sink.add(ascii.encode(magic));
      for (final entry in entries.entries) {
        if (cancelled()) throw StateError('Export cancelled');
        final name = utf8.encode(entry.key);
        final size = await entry.value.length();
        final header = ByteData(12)..setUint32(0, name.length)..setUint64(4, size);
        sink.add(header.buffer.asUint8List());
        sink.add(name);
        await sink.addStream(entry.value.openRead());
        if (size != await entry.value.length()) throw StateError('Vault changed during export');
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  @override
  Future<List<drive.File>> listEncryptedBackups() async {
    _records.clear();
    final input = await archive.open();
    try {
      if (ascii.decode(await input.read(8)) != magic) throw const FormatException('Unknown archive');
      final end = await input.length();
      while (await input.position() < end) {
        final bytes = await input.read(12);
        if (bytes.length != 12) throw const FormatException('Truncated header');
        final header = ByteData.sublistView(bytes);
        final n = header.getUint32(0);
        final size = header.getUint64(4);
        if (n < 1 || n > 255 || size <= 0) throw const FormatException('Invalid record length');
        final name = utf8.decode(await input.read(n));
        final offset = await input.position();
        if (size > end - offset || _records.containsKey(name) ||
            _records.length >= 1000000 || (name != DriveService.indexName &&
            !RegExp(r'^[a-zA-Z0-9_-]+\.enc$').hasMatch(name))) {
          throw const FormatException('Invalid backup record');
        }
        _records[name] = (offset, size);
        await input.setPosition(offset + size);
      }
      if (!_records.containsKey(DriveService.indexName)) throw const FormatException('Missing index');
      return [for (final name in _records.keys)
        drive.File()..name = name..id = name..size = _records[name]!.$2.toString()];
    } finally {
      await input.close();
    }
  }

  @override
  Future<void> downloadEncryptedFile({required String fileId, required File destinationFile}) async {
    final record = _records[fileId];
    if (record == null || p.basename(fileId) != fileId) throw const FormatException('Unknown record');
    await archive.openRead(record.$1, record.$1 + record.$2).pipe(destinationFile.openWrite());
    if (await destinationFile.length() != record.$2) throw const FormatException('Incomplete archive');
  }
}
