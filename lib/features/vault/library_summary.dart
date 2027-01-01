import '../cloud_sync/backup_controller.dart';
import 'package:flutter/material.dart';
import '../../experience.dart';
import '../../models/vault_file.dart';

import 'vault_service.dart';

class LibrarySummary extends StatefulWidget {
  final VaultService service;
  final Object? revision;
  final bool expanded;
  final VoidCallback? retry;
  const LibrarySummary({super.key, required this.service, this.revision, this.expanded = false, this.retry});
  @override
  State<LibrarySummary> createState() => _LibrarySummaryState();
}

class _LibrarySummaryState extends State<LibrarySummary> {
  late Future<LibraryStats> items = widget.service.libraryStats();
  @override
  void initState() {
    super.initState();
    widget.service.backups.health.addListener(_reload);
  }

  void _reload() {
    if (mounted) setState(() => items = widget.service.libraryStats());
  }

  @override
  void dispose() {
    widget.service.backups.health.removeListener(_reload);
    super.dispose();
  }

  @override
  void didUpdateWidget(LibrarySummary old) {
    super.didUpdateWidget(old);
    if (old.service != widget.service) {
      old.service.backups.health.removeListener(_reload);
      widget.service.backups.health.addListener(_reload);
    }
    if (old.revision != widget.revision || old.service != widget.service) {
      items = widget.service.libraryStats();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<LibraryStats>(future: items, builder: (context,snapshot) {
    final data = snapshot.data;
    if (data == null || (data.count == 0 && data.trashCount == 0)) return const SizedBox.shrink();
    final counts = data.counts, totals = data.sizes;
    final total = data.total, failed = data.failed, pending = data.pending;
    final health = data.health;
        final latest = health.latest?.toLocal().toString().split('.').first;
        final status = !health.connected ? 'Drive not connected'
          : !health.checked ? 'Latest backup could not be verified'
          : '$pending pending • $failed failed';
        final reminder = data.count > 0 && preferences.reminders && (pending + failed > 0 || !health.checked);
        final detail = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(status, style: Theme.of(context).textTheme.titleMedium),
          if (latest != null) Text('Latest backup: $latest'),
          if (reminder) const Text('Keep a recent backup on Drive or save an encrypted copy separately.'),
          const Divider(),
          for (final c in counts.keys)
            Text('${["Photos","Videos","Documents","Audio","Other"][c.index]}  ·  ${counts[c]}  ·  ${storageSize(totals[c]!)}'),
          if (data.trashCount > 0)
        Text('Recycle bin  ·  ${data.trashCount}  ·  ${storageSize(data.trashBytes)}'),
      if (data.largest.isNotEmpty) ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('Largest files'),
        children: [
          for (final (name, size) in data.largest) ListTile(
            dense: true, contentPadding: EdgeInsets.zero,
            title: Text(name, overflow: TextOverflow.ellipsis, maxLines: 2),
            subtitle: Text(storageSize(size))),
        ]),
      if (widget.expanded && health.connected && (pending > 0 || failed > 0))
            TextButton(onPressed: widget.retry, child: const Text('Back up now')),
        ]);
        if (widget.expanded) return Card(child: Padding(padding: const EdgeInsets.all(16),child: detail));
        return ListTile(dense: true, leading: Icon(reminder ? Icons.cloud_queue : Icons.storage),
          title: Text('${data.count} files • ${storageSize(total + data.trashBytes)} including trash'),
          subtitle: Text(reminder && !health.connected ? 'Save a backup • Tap for details' : status),
          trailing: const Icon(Icons.info_outline),
          onTap: () => showDialog<void>(context: context, builder: (ctx) => AlertDialog(
            scrollable: true, title: const Text('Vault storage'), content: detail,
            actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))])));
  });
}

class FileStatus extends StatelessWidget {
  final VaultService service;
  final VaultFile file;
  const FileStatus(this.service, this.file, {super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<BackupHealth>(
    valueListenable: service.backups.health, builder: (context, state, _) {
      final name = file.encryptedFileName;
      final verified = state.verified.contains(name), failed = state.failed.contains(name);
      final message = failed ? 'Upload failed' : verified ? 'In latest Drive backup'
        : !state.connected ? 'Drive offline' : !state.checked ? 'Backup unknown' : 'Pending backup';
      return Tooltip(message: message, child: Icon(failed ? Icons.cloud_off : verified ? Icons.cloud_done : Icons.cloud_queue,
        size: 17, color: failed ? Theme.of(context).colorScheme.error : verified ? Colors.teal : null, semanticLabel: message));
    });
}
