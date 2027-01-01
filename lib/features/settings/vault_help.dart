import 'package:flutter/material.dart';
import '../cloud_sync/backup_controller.dart';

class VaultHelp extends StatelessWidget {
  const VaultHelp({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Help and setup')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      Text('Protect your first files', style: Theme.of(context).textTheme.titleLarge),
      const ListTile(leading: Icon(Icons.lock_outline), title: Text('1. Check auto-lock'),
          subtitle: Text('In Settings, choose a lock delay and enable screen protection. Add biometrics if your phone supports them.')),
      const ListTile(leading: Icon(Icons.key), title: Text('2. Prepare recovery'),
          subtitle: Text('Save a portable recovery file and keep its code separately. Verify the pair in Settings.')),
      const ListTile(leading: Icon(Icons.backup_outlined), title: Text('3. Make a backup'),
          subtitle: Text('Copy a few files first. Save an encrypted backup off this phone or use Drive. Review the backup contents before moving originals.')),
      const Divider(),
      for (final item in const [
        ('Can I restore with just a recovery file?', 'You need the backup too. Choose Restore from file or Drive, then supply the original password or the matching recovery file and code. A device recovery code only works on its original installation.'),
        ('How do I resume an import?', 'Choose the same folder and operation again. Allow access and choose Resume when prompted. Check retained originals before deleting anything manually.'),
        ('What happens when I move files?', 'VeilVault verifies each encrypted copy before requesting removal of the original. Some providers keep the original. Check the final transfer summary.'),
        ('How do I send selected files?', 'Select files, open Export and choose Save encrypted share. Send the .vvpk and the generated password separately. The recipient chooses Restore from file and enters the share password.'),
        ('Does locking stop a backup?', 'A prepared Android background upload can continue while locked. Keep the account connected. Check the background queue for its final status.'),
        ('Why is biometric unlock unavailable?', 'Use your master password and check biometric enrollment on the phone. Enable biometric unlock in the main vault again after a password change.'),
      ]) ExpansionTile(title: Text(item.$1), children: [
        Padding(padding: const EdgeInsets.all(16), child: Text(item.$2)),
      ]),
    ]),
  );
}

class TransferHistory extends StatefulWidget {
  final BackupController backups;
  const TransferHistory(this.backups, {super.key});
  @override
  State<TransferHistory> createState() => _TransferHistoryState();
}

class _TransferHistoryState extends State<TransferHistory> {
  late final entries = widget.backups.history();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Recent activity')),
    body: FutureBuilder<List<(DateTime, String)>>(future: entries, builder: (context, state) {
      if (state.hasError) return const Center(child: Text('Activity unavailable'));
      if (!state.hasData) return const Center(child: CircularProgressIndicator());
      final rows = state.requireData;
      if (rows.isEmpty) return const Center(child: Text('No recent activity'));
      final local = MaterialLocalizations.of(context);
      return ListView(children: [
        const ListTile(title: Text('Last 50 operations in this vault'),
            subtitle: Text('For background uploads, check the queue for final delivery.')),
        for (final (date, result) in rows) ListTile(title: Text(result),
          subtitle: Text('${local.formatMediumDate(date)} • ${local.formatTimeOfDay(TimeOfDay.fromDateTime(date))}')),
      ]);
    }),
  );
}
