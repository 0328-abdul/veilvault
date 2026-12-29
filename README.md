# VeilVault

An Android-focused Flutter vault with encrypted file storage, folders, a recycle bin, password and biometric unlock, and optional Google Drive backups.

## Development

1. Install Flutter with Dart 3.14 or later, Android Studio and the Android NDK. Sodium 4 builds native assets. On Windows include Git for Windows' bin folder and the NDK prebuilt windows-x86_64/bin folder on PATH for bash and make. The host test runner additionally needs Visual Studio C++ Build Tools. Then run `flutter pub get`. On Windows Flutter may require Developer Mode for plugin symlinks.
2. Configure the Android Google OAuth client for the application ID `com.example.veilvault` and the signing certificate SHA-1.
3. Run `flutter run`. New installations should use the original password when recovering a backup.
4. Run `flutter analyze` and `flutter test`.

The device test uses an isolated package and synthetic files with an in-memory Drive adapter. In PowerShell set `$env:VEILVAULT_INTEGRATION_TEST='1'`, then run `flutter test integration_test/regression_test.dart -d DEVICE_ID`. Unset the variable before regular builds.

## Backup and recovery

Open Cloud Backups, connect Google Drive and select Sync Vault. The app checks transferred files and records a versioned encrypted index after the files finish uploading. Daily backup is optional, scoped to the selected account, and runs while unlocked in the foreground. It may use mobile data. Restore Vault lets you choose a snapshot. It merges records with local data. The same password is required on a new installation.

For an offline copy, use Export .vvpk and choose a destination. The archive contains an encrypted index and encrypted files. Restore archive accepts an older backup password and re-encrypts recovered files for the current vault. An interrupted export can leave a partial archive. Keep at least one verified copy elsewhere.

To change passwords, open Settings and choose Change master password. Have enough free storage for an additional encrypted copy and the largest decrypted file. Keep the old password for historical archives and Drive backups. Sign in again, verify the new vault, re-enable biometrics if desired, and make a fresh backup.

Queue backup prepares an encrypted snapshot while unlocked. Android WorkManager can finish uploading it after locking. Keep the application installed and the same account connected. Clear the queue before changing passwords or deleting files. Account sign-out cancels queued work. Manage backup history removes selected indexes only. Underlying media can be referenced by multiple snapshots.

The library supports a persistent grid or list layout, favorite items, per-file details, and an on-demand duplicate scan. A scan does not delete files. It compares hashes of decrypted files with matching lengths, and it needs temporary storage.

Read [SECURITY.md](SECURITY.md) for metadata, legacy backup and temporary-file limitations.

## Release signing

Set VEILVAULT_KEYSTORE to the signing keystore path and provide VEILVAULT_STORE_PASSWORD, VEILVAULT_KEY_ALIAS and VEILVAULT_KEY_PASSWORD through the build environment. Keep the same signing identity for updates. Release builds no longer fall back to a debug certificate. Without production credentials a release artifact is unsigned. Verify the certificate, test an upgrade and complete the checks in [PLAN.md](PLAN.md) before distribution.
