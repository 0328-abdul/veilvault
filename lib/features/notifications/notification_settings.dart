import 'package:flutter/material.dart';
import '../cloud_sync/backup_controller.dart';
import '../settings/vault_help.dart';
import 'notifications.dart';

class NotificationSettings extends StatefulWidget {
  const NotificationSettings(this.backups, {super.key});
  final BackupController backups;

  @override
  State<NotificationSettings> createState() => _NotificationSettingsState();
}

class _NotificationSettingsState extends State<NotificationSettings> {
  Map<String, dynamic>? data;
  List<String> reminders = [];
  late final AppLifecycleListener listener;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    listener = AppLifecycleListener(onResume: _refresh);
    _refresh();
  }

  @override
  void dispose() {
    listener.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final options = await VaultNotifications.call('status');
    final next = await VaultNotifications.reminders(widget.backups.repo);
    if (mounted) setState(() { data = options; reminders = next; });
  }

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(title), content: Text(body), actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
        ],
      )) ?? false;

  Future<void> _save(String key, Object value) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      if (key == 'enabled' && value == true) {
        var result = await VaultNotifications.call('enable');
        if (!mounted) return;
        if (result['rationale'] == true && await _confirm('Allow notifications?',
            'Android permission lets VeilVault show transfer progress and reminders. You can keep using the app without alerts.',
            'Continue')) {
          if (!mounted) return;
          result = await VaultNotifications.call('enable', {'confirmed': true});
        }
        if (!mounted) return;
        if (result['settings'] == true && await _confirm('Notifications blocked',
            'Allow notifications in Android settings, then return and enable them here.', 'Settings')) {
          await VaultNotifications.call('settings');
        }
      } else {
        await VaultNotifications.call('save', {'key': key, 'value': value});
      }
      if (mounted) await _refresh();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final options = data;
    final enabled = options?['enabled'] == true && options?['allowed'] == true;
    Widget toggle(String key, String label, String text, {bool available = true}) =>
        SwitchListTile(title: Text(label), subtitle: Text(text),
          value: key == 'enabled' ? enabled : options?[key] == true,
          onChanged: busy || !available ? null : (value) => _save(key, value));
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications')),
      body: options == null ? const Center(child: CircularProgressIndicator()) :
        RefreshIndicator(onRefresh: _refresh, child: ListView(
          physics: const AlwaysScrollableScrollPhysics(), children: [
          if (options.isEmpty) const ListTile(title: Text('Android notifications unavailable'))
          else ...[
            toggle('enabled', 'Allow notifications', 'For this vault only. File names and previews always stay hidden.'),
            if (options['enabled'] == true && !enabled)
              ListTile(title: const Text('Android is blocking alerts'),
                trailing: TextButton(onPressed: () => _save('enabled', false), child: const Text('Turn off'))),
            if (enabled) ...[
              toggle('private', 'Hide details', 'Hide operation names and file counts.'),
              toggle('silent', 'Silent updates', 'Mute result and reminder sounds. Progress is always silent.'),
              ListTile(leading: const Icon(Icons.tune), title: const Text('Android sound and vibration'),
                onTap: () => VaultNotifications.call('settings')),
              const Divider(),
              toggle('transfers', 'Imports and exports', 'Progress and completion alerts.'),
              toggle('background', 'Keep transfers running', 'Auto-lock still stops imports and exports. Confirmed Drive restores continue regardless of this setting.',
                  available: options['transfers'] == true),
              toggle('backups', 'Backups and restores', 'Include queued uploads, retries and failures.'),
              toggle('security', 'Security alerts', 'Password change progress and results.'),
              toggle('reminders', 'Review reminders', 'Periodic check-ins based on the last unlocked vault state.'),
              if (options['reminders'] == true)
                ListTile(title: const Text('Reminder frequency'),
                  trailing: DropdownButton<int>(value: options['days'] as int?,
                    items: [for (final n in [1, 3, 7]) DropdownMenuItem(value: n,
                      child: Text(n == 1 ? 'Daily' : 'Every $n days'))],
                    onChanged: busy ? null : (n) { if (n != null) _save('days', n); })),
            ],
          ],
          const Divider(),
          const ListTile(title: Text('Notification center'), subtitle: Text('Pull down to refresh')),
          for (final item in reminders)
            ListTile(leading: const Icon(Icons.info_outline), title: Text(item)),
          if (reminders.isEmpty) const ListTile(title: Text('No reminders right now')),
          if ((options['queue'] as String? ?? '').isNotEmpty)
            ListTile(leading: const Icon(Icons.cloud_outlined), title: const Text('Background backup'),
              subtitle: Text(options['queue'] as String)),
          ListTile(leading: const Icon(Icons.history), title: const Text('Recent activity'),
            trailing: const Icon(Icons.chevron_right), onTap: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => TransferHistory(widget.backups)))),
        ])),
    );
  }
}
