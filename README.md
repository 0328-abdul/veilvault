# VeilVault

An Android-focused Flutter vault with encrypted file storage, folders, a recycle bin, password and biometric unlock, and optional Google Drive backups.

## Development

1. Install Flutter with Dart 3.14 or later, Android Studio and the Android NDK. Sodium 4 builds native assets. On Windows include Git for Windows' bin folder and the NDK prebuilt windows-x86_64/bin folder on PATH for bash and make. The host test runner additionally needs Visual Studio C++ Build Tools. Then run `flutter pub get`. On Windows Flutter may require Developer Mode for plugin symlinks.
2. Configure the Android Google OAuth client for the application ID `com.example.veilvault` and the signing certificate SHA-1.
3. Run `flutter run`. On a new installation, choose a restore option and set a local password. Enter the backup password during restore if it differs.
4. Run `flutter analyze` and `flutter test`.

Device QA uses synthetic files and an in-memory Drive adapter. Use a dedicated device or emulator. Flutter test cleanup may resolve the production package ID before the test build exists. Avoid automatic install and cleanup on devices containing real vaults.

For the standalone Android debug suite, set `$env:VEILVAULT_INTEGRATION_TEST='1'` in a separate PowerShell session and run `flutter build apk --debug --target=integration_test/regression_test.dart --dart-define=VEILVAULT_BENCHMARKS=true`. Verify the APK with `apkanalyzer manifest application-id build/app/outputs/flutter-apk/app-debug.apk`. Proceed only for `com.example.veilvault.integration`. Use `adb install -r build/app/outputs/flutter-apk/app-debug.apk`, then `adb shell am start -n com.example.veilvault.integration/com.example.veilvault.MainActivity`. Inspect the test process logs for failures and timing. Close that shell before normal builds.

The benchmark covers 1,000 metadata rows and 338 synthetic 4 KiB inputs. The import phase uses a temporary input and a verified-copy callback. It excludes Android picker access and physical source removal. Sync and repair use a simulated remote, so these measurements exclude real network latency.

## Notifications in 3.2.0

Open **Settings → Notifications** in the primary vault. Android alerts are opt-in. The notification center shows reminders, queue status and a link to recent activity even if system alerts are off. Pull down to refresh. Android settings control channel sounds and vibration.

Progress is silent. Hide details is on by default. Turn it off to see operation names and counts. File names, previews and vault names are excluded. Pause and cancel take effect at safe transfer boundaries. Tapping an alert while idle in the primary vault returns to unlock. Opening a running transfer keeps its current authenticated session and follows the normal lock policy.

**Keep transfers running** enables an Android data sync foreground service for library imports and exports. Auto-lock still interrupts imports and exports. The encrypted backup queue runs separately through WorkManager. Reminder intervals are approximate and use a snapshot of the last unlocked vault state.

## Import and restore safety

Folder imports preserve nested and empty folders. Dot-prefixed entries are skipped unless you choose Include hidden files and folders. Review skipped entries and retained originals in the transfer report. A move can leave the original folder structure on the device.

Restoring a child folder while its parent remains in the recycle bin places the child at the vault root. During backup restore, damaged local files can be repaired from verified backup copies. Settings → Verify recovery key checks the selected file and code against the current vault password without changing files.

## Resuming imports and managing storage

After an interrupted import, choose the same destination and reselect the same folder or ordered file selection. Choose Resume to reuse matching folders and completed items. VeilVault rereads source data to compare its content. Skipped originals remain on the device even in Move mode. A changed selection, file content or provider identifier can require a new import. Check vault integrity before removing retained originals.

Select files → All matches includes remaining pages in the current search or folder. Move here supports nested destinations. Sorting is saved per folder. Long-press a folder to choose an icon and color. File details lets you add comma-separated tags, which match normal vault searches. Tags and appearance are local preferences. Library view → Recently opened lists up to 30 active files from the current unlocked session. Locking clears this history. Open the storage summary for the five largest active files and recycle bin usage. Settings includes a security overview and a pure black option for dark mode.

## Backup and recovery

Open Cloud Backups, connect Google Drive and select Back up now. The app checks transferred files and records a versioned encrypted index after the files finish uploading. Daily backup is optional, scoped to the selected account, and runs while unlocked in the foreground. It may use mobile data. Restore files lets you choose a snapshot and search original filenames or folder paths. Clear all before selecting a subset. Use Check vault integrity in Backups to authenticate active files locally and select a backup for repair. It merges records with local data. You need the password used when that backup was created.

Once you confirm a Google Drive restore, you can minimize the app. Android runs a data sync service with a private notification even when optional alerts are off. Auto-lock still protects the vault. Unlock to see progress or cancel. If Android kills the app or you force-stop it, reopen the app and retry the restore.

For an offline copy, use Save encrypted backup and choose a destination. The archive contains an encrypted index and encrypted files. Restore from file accepts an older backup password and re-encrypts recovered files for the current vault. An interrupted export can leave a partial archive. Keep at least one verified copy elsewhere.

To change passwords, use Settings → Security → Change master password. Full rotation requires space for an additional encrypted copy and the largest decrypted file. When a vault has a media key, you can turn off Replace the file encryption key for faster changes. Keep it enabled if access to the old password or backup may have been compromised. Keep the previous password for old archives. Sign in again, verify the vault, re-enable biometrics and set up recovery again. Make a fresh backup. New vaults and vaults with a media key use version 2 for new media files. Existing password-only vaults with files stay on version 1 until a full rotation. Make and verify a backup before rotating. Restoring new snapshots requires a reader that supports both the version 3 index and version 2 media files. Keep the encrypted index with the files and avoid downgrading the app.

Back up in background prepares an encrypted snapshot while unlocked. Android WorkManager can finish uploading it after locking. Keep the application installed and the same account connected. Clear the queue before changing passwords or deleting files. Account sign-out cancels queued work. New background jobs check remote sizes and checksums for all snapshot entries before publishing the index and again after upload. Daily backup recognizes items in the recycle bin and records of items purged by this version. Unexplained missing entries still pause automatic backup. Manage backup history removes selected indexes only. Underlying media can be referenced by multiple snapshots.

The duplicate scan compares equal-size candidates by streaming their decrypted contents. It caches recent fingerprints until lock. Confirm matches before deleting files. Supported audio can play directly in the viewer.

## Sharing and activity

Select files, open Export and choose Save encrypted share. Save the generated password separately. Send the .vvpk archive and its password through separate channels. Recipients choose Restore from file and enter the share password. Use Settings → Recent activity for the last 50 operation summaries. Background delivery is shown in the backup queue.

New vaults open a setup checklist. Revisit Settings → Setup checklist to review screen protection and verify a portable recovery key. Test biometric unlock under Security. Under Backups & storage, Check old plaintext metadata can archive an old database and ask you to remove the plaintext copy. Keep the original archive password. This local metadata archive has no in-app restore and cannot replace a full backup.

Enable Resume copy after vault unlock to allow read access to the selected folder across a restart. Unlock the same vault within 24 hours. The app rescans the folder, including new files, and checks the contents of each previously saved copy before skipping it. Cancel or dismiss the reminder to stop. Moves require manual action. If the provider does not support persistent access, select the folder again after a restart.

After an interrupted picker import, use the library reminder to select the same folder or the same ordered files. Resume uses the original destination and skips matching completed copies. The latest task gets a reminder. Earlier checkpoints still work by selecting the original items manually.

Android uses an encrypted local index. Existing installations retain their historical plaintext database for rollback safety. The old database becomes stale. Keep an independent verified encrypted backup and avoid downgrades.

Temporary storage usage includes files inside operation folders. VeilVault releases private scratch files after viewing and transfers, and checks for leftovers at startup. Android picker copies are disposable. Originals and saved backups stay in the locations you chose. Thumbnail caches are capped at 64 MiB per vault. Inactive partial downloads may be retained for resume for up to 24 hours between cleanups, within a shared 256 MiB budget. Clear the background upload queue from Backups only if you no longer need it.

Read [SECURITY.md](SECURITY.md) for metadata, legacy backup and temporary-file limitations.

## Vault access and backups

The main vault can have a separate Work vault and Decoy vault. In Settings, confirm the main password and set a unique password for each. Lock, then enter the corresponding password at the same unlock screen. Secondary vaults have separate local files and databases. Back them up with Save encrypted backup. Google Drive, device recovery keys and biometrics are for the main vault only.

**Portable recovery key** — In Settings, confirm your vault password, save the encrypted .vvkey file off-device and keep the code shown once separately. To restore on a new phone, set up a vault, choose your Drive snapshot or encrypted backup file, then select Use recovery file. Choose the matching .vvkey file and enter its code. You can also select Use recovery file at unlock or in Change master password for a matching local vault. The backup must use the password in effect when the pair was created. Create a new pair after changing passwords. Keep earlier pairs only if you still need them for older backups.

A device recovery key is optional and works only with the original app data on the original device. Store it separately. To use it, select Use device recovery key at unlock, then use the same key in Change master password. Generate a replacement after changing your password. Keep backup passwords separately for prior backups.

The dashboard shows whether local files appear in the latest readable Drive backup with matching stored checksums. It cannot guarantee that an older backup will restore. In-app reminders depend on opening the vault. Use the manual GitHub update check in Settings to compare the installed version with the latest stable release.

The recycle bin removes local items after 30 days at startup. Emptying it keeps Drive copies. Explicitly deleting shared files from Drive may make multiple historical backups incomplete.

## Release signing

Set VEILVAULT_KEYSTORE to the signing keystore path and provide VEILVAULT_STORE_PASSWORD, VEILVAULT_KEY_ALIAS and VEILVAULT_KEY_PASSWORD through the build environment. Keep the same signing identity for updates. Release builds no longer fall back to a debug certificate. Release builds stop if a signing variable or the keystore file is missing. Run the Gradle task :app:checkReleaseIdentity to check the environment without building. Integration test targets require the isolated package flag. Clear that flag for release. Verify the certificate, test an upgrade and complete the checks in [PLAN.md](PLAN.md) before distribution.
