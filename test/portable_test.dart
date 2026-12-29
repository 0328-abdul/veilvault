import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:veilvault/features/cloud_sync/drive_service.dart';
import 'package:veilvault/features/cloud_sync/portable_backup.dart';

void main() {
  late Directory dir;
  late File output;
  late File data;
  late PortableBackup bundle;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('vvpk-test-');
    output = File('${dir.path}/test.vvpk');
    data = await File('${dir.path}/data').writeAsBytes(List.generate(70000, (i) => i % 256));
    bundle = PortableBackup(output);
  });
  tearDown(() async => dir.delete(recursive: true));

  test('Archive streams the requested entry exactly', () async {
    await PortableBackup.write(output, {'a.enc': data, DriveService.indexName: data}, () => false);
    final list = await bundle.listEncryptedBackups();
    expect(list, hasLength(2));
    final dest = File('${dir.path}/unpacked');
    await bundle.downloadEncryptedFile(fileId: list.last.id!, destinationFile: dest);
    expect(await dest.readAsBytes(), await data.readAsBytes());
  });

  test('Reject a truncated archive', () async {
    await PortableBackup.write(output, {DriveService.indexName: data}, () => false);
    final handle = await output.open(mode: FileMode.append);
    await handle.truncate(32);
    await handle.close();
    await expectLater(bundle.listEncryptedBackups(), throwsFormatException);
  });

  test('Reject paths outside the vault', () async {
    await PortableBackup.write(output, {'../x.enc': data, DriveService.indexName: data}, () => false);
    await expectLater(bundle.listEncryptedBackups(), throwsFormatException);
  });

  test('Reject a missing encrypted index', () async {
    await PortableBackup.write(output, {'a.enc': data}, () => false);
    await expectLater(bundle.listEncryptedBackups(), throwsFormatException);
  });
}
