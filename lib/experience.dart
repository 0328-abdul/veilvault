import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const platform = MethodChannel('com.example.veilvault/security');
final preferences = Preferences();
class Preferences extends ChangeNotifier {
  final store = const FlutterSecureStorage();
  ThemeMode mode = ThemeMode.dark;

  bool reminders = true;
  bool pureBlack = false;
  String version = '';
  Future<void> load() async {
    final saved = await store.read(key: 'appearance');
    mode = ThemeMode.values.where((m) => m.name == saved).firstOrNull ?? ThemeMode.dark;

    pureBlack = await store.read(key: 'pure_black') == 'true';
    reminders = await store.read(key: 'reminders') != 'false';
    try { version = await platform.invokeMethod<String>('appVersion') ?? ''; } catch (_) {}
    notifyListeners();
  }
  Future<void> change(String key, String value) async {
    await store.write(key: key, value: value);
    await load();
  }
}



String friendly(Object error) {
  final issue = error.toString().toLowerCase();
  if (issue.contains('sign_in_failed') && issue.contains('10:')) {
    return 'Google sign-in is not configured for this version. Contact support with code 10.';
  }
  if (issue.contains('cancel')) return 'Operation cancelled.';
  if (issue.contains('backup incomplete') || issue.contains('file does not match')) {
    return 'This backup is missing a valid copy of a file. Try another snapshot or backup file.';
  }
  if (issue.contains('vault or drive changed')) return 'The vault or Drive changed during backup. Retry after transfers finish.';
  if (issue.contains('missing local file') || issue.contains('missing or incomplete file')) {
    return 'Some local files need repair. Run Check vault integrity in Backups.';
  }
  if (issue.contains('invalid password') || issue.contains('incorrect current password')) return 'Incorrect current password.';
  if (issue.contains('selection expired')) return 'Select the same files again to resume the import.';
  if (issue.contains('quota')) return 'Drive is full. Free some space and retry.';
  if (issue.contains('space') || issue.contains('errno = 28')) return 'Free up phone storage and retry.';
  if (issue.contains('socket') || issue.contains('network') || issue.contains('timeout') || issue.contains('7:')) {
    return 'Check your internet connection and retry.';
  }
  if (issue.contains('password') || issue.contains('sodium') || issue.contains('decrypt')) {
    return 'Check the password and the integrity of the backup.';
  }
  if (issue.contains('incomplete') || issue.contains('corrupt') || issue.contains('format') || issue.contains('missing')) {
    return 'This copy is incomplete or unreadable. Try another backup.';
  }
  return 'Could not finish. Check access and try again.';
}

Future<bool> ask(BuildContext context, String title, String message, String action) async =>
    await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      scrollable: true, title: Text(title), content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
      ],
    )) ?? false;

Future<bool> confirmExport(BuildContext context, int count) => ask(context,
    'Export outside VeilVault?',
    '$count file(s) will be copied to Gallery or Downloads without encryption. Other apps may see them.',
    'Export');

String storageSize(int bytes) => bytes >= 1073741824
    ? '${(bytes / 1073741824).toStringAsFixed(2)} GB'
    : bytes >= 1048576 ? '${(bytes / 1048576).toStringAsFixed(1)} MB'
    : '${(bytes / 1024).ceil()} KB';
