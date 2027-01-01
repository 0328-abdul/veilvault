import 'package:file_picker/file_picker.dart';
import 'security_settings_service.dart';
import '../auth/portable_recovery.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../experience.dart';
import '../auth/auth_service.dart';
import '../vault/vault_db.dart';

enum SettingsPage {
  setup('Setup checklist', Icons.checklist_outlined),
  security('Security', Icons.shield_outlined),
  recovery('Recovery & vaults', Icons.key_outlined),
  storage('Backups & storage', Icons.storage_outlined),
  appearance('Appearance', Icons.palette_outlined),
  about('About & updates', Icons.info_outline);

  const SettingsPage(this.label, this.icon);
  final String label;
  final IconData icon;
}

class PreferencesPanel extends StatefulWidget {
  final AuthService auth;
  final SecuritySettingsService? settings;
  final VoidCallback? onVerified;
  final SettingsPage page;
  const PreferencesPanel(this.auth, {super.key, this.settings, this.onVerified,
    required this.page});
  @override
  State<PreferencesPanel> createState() => _PreferencesPanelState();
}

class _PreferencesPanelState extends State<PreferencesPanel> {
  bool busy = false;
  String? result;
  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() { busy = true; result = null; });
    try { await action(); }
    catch (e) {
      if (mounted) setState(() => result = friendly(e));
    } finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> _update() async {
    final response = await http.get(Uri.https('api.github.com','/repos/0328-abdul/veilvault/releases/latest'))
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200 || preferences.version.isEmpty) throw StateError('Release not available');
    final tag = jsonDecode(response.body)['tag_name'] as String;
    List<int> numbers(String version) {
      if (!RegExp(r'^v?\d+\.\d+\.\d+$').hasMatch(version)) throw const FormatException();
      return version.replaceFirst('v', '').split('.').map(int.parse).toList();
    }
    final local = numbers(preferences.version), remote = numbers(tag);
    if (!mounted) return;
    for (int i = 0; i < 3; i++) {
      if (local[i] == remote[i]) continue;
      if (local[i] > remote[i]) break;
      if (await ask(context, 'Update available', 'VeilVault $tag', 'View on GitHub')) {
        await platform.invokeMethod<bool>('openReleases');
      }
      return;
    }
    setState(() => result = 'No newer release found.');
  }

  Future<void> _portableKey() async {
    var password = '';
    final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('Create portable recovery key'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Save the encrypted .vvkey file outside this phone. Store the code separately. Anyone with both can recover this password, even after you change it. You still need a backup.'),
        TextField(obscureText: true, enableSuggestions: false, autocorrect: false,
          onChanged: (s) => password = s,
          decoration: const InputDecoration(labelText: 'Current password')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save file')),
      ],
    ));
    if (confirmed != true || !mounted) return;
    final (bytes, code) = await widget.auth.createPortableRecovery(password);
    if (!mounted) return;
    try {
      widget.settings?.isIntentionalBackground = true;
      final path = await FilePicker.platform.saveFile(
        fileName: 'VeilVault-${DateTime.now().millisecondsSinceEpoch}.vvkey', bytes: bytes,
      );
      if (path == null) return;
    } finally {
      widget.settings?.isIntentionalBackground = false;
    }
    if (!mounted) return;
    await showDialog<void>(context: context, barrierDismissible: false, builder: (ctx) => AlertDialog(
      scrollable: true, title: const Text('Save this code separately'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Shown once. During restore choose Use recovery file, select the matching .vvkey file and enter this code. Create a new pair after a password change.'),
        const SizedBox(height: 16),
        SelectableText(code, style: const TextStyle(fontFamily: 'monospace')),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
    ));
  }

  Future<void> _configure(int space) async {
    final recovery = space == 0;
    if (!recovery && await widget.auth.forSpace(VaultDatabase.spaces[space]).isVaultInitialized()) {
      if (mounted) setState(() => result = 'Already set up. Lock and enter its password to switch.');
      return;
    }
    if (!mounted) return;
    String current = '', next = '', repeat = '';
    final choice = await showDialog<int>(context: context, builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(recovery ? 'Device recovery key' : space == 1 ? 'Work vault' : 'Decoy vault'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(recovery
          ? 'Works only on this installation. Changing your password or creating another key invalidates the old key. Keep your backup password separately.'
          : 'Enter a different password at the normal lock screen to open this separate local vault. Back it up to a file. Drive, biometrics and device recovery keys are for the main vault. This does not hide the existence of other vaults.'),
        for (final item in ['Current password', if (!recovery) ...['New password (12+)','Repeat password']].indexed)
          TextField(obscureText: true, enableSuggestions: false, autocorrect: false,
            decoration: InputDecoration(labelText: item.$2), onChanged: (s) {
              if (item.$1 == 0) { current = s; } else if (item.$1 == 1) { next = s; } else { repeat = s; }
            }),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        if (recovery) TextButton(onPressed: () => Navigator.pop(ctx, 2), child: const Text('Revoke')),
        FilledButton(onPressed: () => Navigator.pop(ctx, 1), child: const Text('Create')),
      ],
    ));
    if (choice == null || !mounted) return;
    if (!await widget.auth.verifyPassword(current)) {
      if (mounted) setState(() => result = 'Incorrect password.');
      return;
    }
    if (!mounted) return;
    if (choice == 2) {
      await widget.auth.revokeRecovery();
      result = 'Key revoked.';
    } else if (recovery) {
      final code = await widget.auth.createRecovery(current);
      if (!mounted) return;
      await showDialog<void>(context: context, barrierDismissible: false, builder: (ctx) => AlertDialog(
        scrollable: true, title: const Text('Save this key offline'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Anyone with this code and your phone can unlock the vault. Shown only once.'),
          const SizedBox(height: 16), SelectableText(code, style: const TextStyle(fontFamily: 'monospace')),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
      ));
    } else {
      if (next != repeat || next.trim() != next || next.length < 12 || await widget.auth.match(next) != null) {
        result = 'Use a unique 12+ character password and repeat it exactly.';
        return;
      }
      if (!mounted) return;
      await widget.auth.createSpace(space, next);
      result = 'Vault created. Lock and use the new password to open it.';
    }
  }

  @override
  Widget build(BuildContext context) => Card(child: Column(children: [

    if (widget.page == SettingsPage.appearance) ...[
    ListTile(leading: const Icon(Icons.palette_outlined), title: const Text('Appearance'),
      subtitle: DropdownButton<ThemeMode>(isExpanded: true, value: preferences.mode, items: [
        for (final m in ThemeMode.values) DropdownMenuItem(value: m, child: Text(switch (m) {
          ThemeMode.system => 'System', ThemeMode.dark => 'Dark', ThemeMode.light => 'Light',
        })),
      ], onChanged: (m) => m == null ? null : preferences.change('appearance', m.name))),
    SwitchListTile(title: const Text('Pure black in dark mode'),
      value: preferences.pureBlack, onChanged: (v) => preferences.change('pure_black', v.toString())),
    ],
    if (widget.page == SettingsPage.storage)
    SwitchListTile(title: const Text('Backup reminders in vault'),
        value: preferences.reminders, onChanged: (v) => preferences.change('reminders', v.toString())),
    if (widget.page == SettingsPage.recovery) ...[
    ListTile(leading: const Icon(Icons.key_outlined), title: const Text('Portable recovery key'),
      subtitle: const Text('Save a recovery file and code for restoring backups on another device.'),
      onTap: busy ? null : () => _run(_portableKey)),
    ListTile(leading: const Icon(Icons.verified_user_outlined),
      title: const Text('Verify recovery key'),
      subtitle: const Text('Check your file and code against this vault without restoring any data.'),
      onTap: busy ? null : () => _run(() async {
        final password = await PortableRecovery.pick(context, widget.settings);
        if (password == null || !mounted) return;
        final matches = await widget.auth.verifyPassword(password);
        if (mounted && matches) widget.onVerified?.call();
        if (mounted) {
          setState(() => result = matches
              ? 'Recovery key verified for this vault and its current password.'
              : 'This pair is valid but belongs to another vault or an earlier password.');
        }
      })),
    const Divider(),
    if (widget.auth.primary) for (final item in ['Device recovery key','Work vault','Decoy vault'].indexed)
      ListTile(leading: Icon(item.$1 == 0 ? Icons.key : Icons.lock_outline), title: Text(item.$2),
        onTap: busy ? null : () => _run(() => _configure(item.$1))),
    ],
    if (widget.page == SettingsPage.about)
    ListTile(leading: const Icon(Icons.system_update), title: const Text('Check for updates'),
        subtitle: Text('GitHub • VeilVault ${preferences.version}'), onTap: busy ? null : () => _run(_update)),
    if (busy) const LinearProgressIndicator(),
    if (result != null) Padding(padding: const EdgeInsets.all(12), child: Text(result!)),
  ]));
}
