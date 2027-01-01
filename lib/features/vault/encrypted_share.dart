import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../experience.dart';
import '../../models/vault_file.dart';
import 'vault_service.dart';

Future<void> saveEncryptedSelection(BuildContext context, VaultService service,
    String password, List<VaultFile> selection) async {
  final backups = service.backups;
  if (selection.isEmpty || backups.busy || service.rotation.busy) return;
  final random = Random.secure();
  final code = base64UrlEncode(List.generate(18, (_) => random.nextInt(256)));
  final confirmed = await showDialog<bool>(context: context, builder: (dialog) =>
      AlertDialog(title: Text('Share ${selection.length} encrypted files'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Save this share password before continuing.'),
            const SizedBox(height: 12),
            SelectableText(code, style: const TextStyle(fontFamily: 'monospace')),
            const SizedBox(height: 12),
            const Text('Send the .vvpk file and password separately. The recipient can restore it in VeilVault using this password. Anyone with both can open these files.'),
          ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Saved password')),
        ]));
  if (confirmed != true || !context.mounted || backups.busy || service.rotation.busy) return;
  final settings = service.securitySettingsService;
  final navigator = Navigator.of(context, rootNavigator: true);
  final progress = DialogRoute<void>(context: context, barrierDismissible: false,
      builder: (_) => PopScope(canPop: false, child: AlertDialog(
        title: const Text('Preparing encrypted share'),
        content: ValueListenableBuilder<String>(valueListenable: backups.activity,
            builder: (_, value, _) => Text(value)),
        actions: [TextButton(onPressed: backups.cancel, child: const Text('Cancel'))],
      )));
  navigator.push(progress);
  var message = 'Encrypted share saved';
  try {
    await backups.exportSelection(password, code, selection, () => !context.mounted, (file) async {
      if (settings != null) settings.isIntentionalBackground = true;
      const channel = MethodChannel('com.example.veilvault/security');
      if (await channel.invokeMethod<bool>('saveBackup', {'path': file.path}) != true) {
        throw StateError('Export cancelled');
      }
    });
  } catch (e) {
    message = friendly(e);
  } finally {
    if (settings != null) settings.isIntentionalBackground = false;
    if (progress.isActive) navigator.removeRoute(progress);
  }
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
