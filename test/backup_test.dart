import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:veilvault/features/cloud_sync/backup_controller.dart';
import 'package:veilvault/features/cloud_sync/drive_service.dart';
import 'package:veilvault/models/vault_file.dart';

void main() {
  final item = VaultFile(originalName: '私の写真.jpg', encryptedFileName: 'x.enc',
      size: 1500, isVideo: false, createdAt: DateTime.utc(2026));
  test('Round trip retains Unicode metadata', () {
    final encoded = BackupIndex([], [item]).encode();
    expect(BackupIndex.decode(encoded).files.single.toMap(), item.toMap());
  });
  test('Reject a malformed file checksum before restoring', () {
    final index = BackupIndex([], [item]);
    index.checksums[item.encryptedFileName] = 'short';
    expect(() => BackupIndex.decode(index.encode()), throwsFormatException);
  });
  test('Reject duplicate blob names', () {
    expect(() => BackupIndex([], [item, item]), throwsFormatException);
  });
  test('Reject missing parent folders', () {
    expect(() => BackupIndex([], [item.copyWith(folderId: 99)]), throwsFormatException);
  });
  test('Reject unknown versions', () {
    expect(() => BackupIndex.decode('{"version":999}'), throwsFormatException);
  });
  for (final name in ['../a.enc', r'..\a.enc', '/a.enc', 'a.db', '']) {
    test('Reject unsafe blob name "$name"', () {
      expect(() => BackupIndex([], [item.copyWith(encryptedFileName: name)]), throwsFormatException);
    });
  }
  test('Prefer latest encrypted index and filter non-index objects', () {
    final versions = BackupController.indexes([
      drive.File()..name = 'vault.db',
      drive.File()..name = 'file.enc',
      for (final year in [2025, 2026])
        drive.File()..name = DriveService.indexName..modifiedTime = DateTime.utc(year),
    ]);
    expect(versions.length, 3);
    expect(versions.first.modifiedTime?.year, 2026);
    expect(versions.last.name, 'vault.db');
  });
}
