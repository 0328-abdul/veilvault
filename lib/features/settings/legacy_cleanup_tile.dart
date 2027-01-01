import 'package:flutter/material.dart';
import '../auth/auth_service.dart';
import '../vault/vault_service.dart';
import '../vault/legacy_archive.dart';

class LegacyCleanupTile extends StatefulWidget {
  final VaultService vault;
  final AuthService auth;
  const LegacyCleanupTile(this.vault, this.auth, {super.key});

  @override
  State<LegacyCleanupTile> createState() => _LegacyCleanupTileState();
}

class _LegacyCleanupTileState extends State<LegacyCleanupTile> {
  late final Future<LegacyArchive?> _legacy = widget.vault.legacyArchive();
  bool _busy = false;
  String? _status;

  Future<void> _run(LegacyArchive archive) async {
    setState(() => _busy = true);
    try {
      if (!await archive.original.exists()) {
        _status = await archive.archive.exists()
            ? 'Encrypted archive retained. No old plaintext database found.'
            : 'No old plaintext database found.';
        return;
      }
      if (!mounted) return;
      var input = '';
      final password = await showDialog<String>(context: context, builder: (ctx) =>
        AlertDialog(title: const Text('Archive old metadata'), scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Keep this password. The local archive uses it even after a password change. It contains metadata only and is not a backup of your files.'),
            TextField(obscureText: true, enableSuggestions: false, autocorrect: false,
              decoration: const InputDecoration(labelText: 'Master password'),
              onChanged: (value) => input = value),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, input), child: const Text('Verify and archive')),
          ]));
      if (!mounted || password == null) return;
      if (!await widget.auth.verifyPassword(password)) {
        _status = 'Incorrect password. No changes made.';
        return;
      }
      bool ready() => mounted && !widget.vault.rotation.busy && !widget.vault.backups.busy;
      if (!ready()) {
        _status = 'Wait for other operations to finish.';
        return;
      }
      final removed = await archive.cleanup(password, () async {
        if (!mounted) return false;
        return await showDialog<bool>(context: context, builder: (ctx) =>
          AlertDialog(title: const Text('Remove old plaintext database?'),
            scrollable: true,
            content: const Text('The encrypted archive matches the original. Removing the old plaintext copy is permanent. Your active vault and encrypted archive will stay on this device.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep both')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove plaintext')),
            ])) ?? false;
      }, ready);
      _status = removed ? 'Plaintext removed. Encrypted archive retained.' : 'Plaintext retained.';
    } catch (_) {
      _status = 'Cleanup stopped. Could not verify both copies or complete removal.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<LegacyArchive?>(
    future: _legacy, builder: (_, snapshot) {
      final archive = snapshot.data;
      if (snapshot.hasError) return const ListTile(title: Text('Could not check old metadata'));
      if (archive == null) return const SizedBox.shrink();
      return ListTile(leading: const Icon(Icons.archive_outlined),
        title: const Text('Check old plaintext metadata'),
        subtitle: Text(_busy ? 'Checking…' : _status ?? 'Review and encrypt a pre-migration database if present.'),
        onTap: _busy ? null : () => _run(archive));
    });
}
