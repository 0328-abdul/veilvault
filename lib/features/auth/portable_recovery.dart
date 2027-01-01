import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:sodium/sodium_sumo.dart';

import '../cryptography/cryptography_service.dart';
import '../vault/cache_maintenance.dart';
import '../settings/security_settings_service.dart';

class PortableRecovery {
  static const _magic = 'VVKEY01';
  static const _limit = 64 * 1024;

  static (Uint8List, String) seal(SodiumSumo sodium, String password) {
    final bytes = sodium.randombytes.buf(32);
    final key = sodium.secureCopy(bytes);
    final plain = utf8.encode(password);
    try {
      final encrypted = CryptographyService(sodium).encryptData(plain, key);
      final file = Uint8List.fromList([...ascii.encode(_magic), ...encrypted]);
      if (file.length > _limit) throw StateError('Recovery file too large');
      return (file, base64UrlEncode(bytes));
    } finally {
      plain.fillRange(0, plain.length, 0);
      bytes.fillRange(0, bytes.length, 0);
      key.dispose();
    }
  }

  static String open(SodiumSumo sodium, Uint8List file, String code) {
    if (file.length > _limit || file.length <= _magic.length ||
        ascii.decode(file.sublist(0, _magic.length)) != _magic) {
      throw const FormatException('Invalid recovery file');
    }
    final bytes = base64Url.decode(code.trim());
    if (bytes.length != 32) throw const FormatException('Invalid recovery code');
    final key = sodium.secureCopy(bytes);
    bytes.fillRange(0, bytes.length, 0);
    try {
      final plain = CryptographyService(sodium).decryptData(file.sublist(_magic.length), key);
      try {
        return utf8.decode(plain);
      } finally {
        plain.fillRange(0, plain.length, 0);
      }
    } finally {
      key.dispose();
    }
  }

  static Future<String?> pick(BuildContext context, SecuritySettingsService? settings, [SodiumSumo? sodium]) async {
    String? pickerCopy;
    try {
      final FilePickerResult? selection;
      try {
        settings?.isIntentionalBackground = true;
        selection = await FilePicker.platform.pickFiles(dialogTitle: 'Choose your .vvkey file');
        pickerCopy = selection?.files.single.path;
      } finally {
        settings?.isIntentionalBackground = false;
      }
      if (!context.mounted || selection == null) return null;
      final file = File(selection.files.single.path!);
      if (await file.length() > _limit) throw const FormatException();
      final payload = await file.readAsBytes();
      if (!context.mounted) return null;
      var code = '';
      final accepted = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Portable recovery'),
        scrollable: true,
        content: TextField(
          obscureText: true, autocorrect: false, enableSuggestions: false,
          onChanged: (value) => code = value,
          decoration: const InputDecoration(labelText: 'Recovery code'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Continue')),
        ],
      ));
      if (accepted != true || !context.mounted) return null;
      return open(sodium ?? await SodiumSumoInit.init(), payload, code);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Cannot open recovery file. Check the .vvkey file and matching code.'),
        ));
      }
      return null;
    } finally {
      await CacheMaintenance.releasePickerCopy(pickerCopy);
    }
  }
}
