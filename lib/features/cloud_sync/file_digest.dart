import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

Future<String> fileDigest(File file) async {
  if (await file.length() <= 64 * 1024) return _digest(file);
  return Isolate.run(() => _digest(file));
}

Future<String> _digest(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();
