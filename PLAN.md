# VeilVault implementation and release checklist

## 1. Data protection

- [x] Encrypt new metadata snapshots, validate checksums and stage downloads.
- [x] Require an exact content URI and size for source deletion. Keep the original on failure.
- [x] Invalidate protected routes when locking. Disable debug signing for release.
- [ ] Verify Move with duplicate filenames, revoked permissions and canceled system prompts on Android.

## 2. Backup and recovery

- [x] Keep versioned indexes, merge verified records transactionally and remap folder IDs.
- [x] Preserve access to older SQLite metadata backups and show their format.
- [ ] Validate restore with old and new backups on a separate installation using real Google Drive.
- [x] Manage index retention, stream offline archives, resume queued uploads and retry ranged downloads.
- [ ] Test queued upload status and range recovery with an isolated Google account.
- [ ] Verify interrupted backup, storage exhaustion and concurrent account changes.

## 3. Authentication

- [x] Opt-in authentication-bound biometric wrapping, legacy migration, password retry delay and timed locking.
- [ ] Test enrollment changes, invalidated keys and legacy credential migration on hardware.
- [x] Test staged password changes, pre-commit cancellation and historical portable archive recovery with synthetic data on Android.
- [ ] Validate process termination during rotation and recovery with production-sized backups.

## 4. Architecture and performance

- [x] Separate backup controller, serialize cryptographic work on isolates, reduce repeated cloud listings and remove duplicate viewer decryption.
- [x] Use asynchronous cache traversal and move Android folder scans and copies off the main thread.
- [ ] Profile large libraries, bulk imports, large video playback and peak memory.
- [x] Extract gallery queries, previews and scanning. Load ordinary library results in 60-item increments.
- [x] Use cursor paging for library and category queries.

## 5. Gallery and storage

- [x] Add size totals, sorting, flexible grid sizing, manual lock and import summaries.
- [x] Use deletion dates for folder retention. Preserve older trashed folders through migration.
- [x] Add encrypted thumbnail caching, favorites, duplicate detection, persistent list/grid preferences and richer details.
- [ ] Test accessibility and tablet layouts.

## 6. Automation

- [x] Add account-specific daily foreground backups with optional Wi-Fi and charging checks at startup of each scheduled job.
- [x] Design a background upload queue for already encrypted snapshots. Keep plaintext credentials out of background jobs.
- [x] Pause, resume or cancel full backup and restore between files.
- [x] Store foreground sync events per item with a bounded local history.
- [x] Include individual background job events in that history.

## Notification device checks for 3.2.0+9

Use the isolated debug app with synthetic data. The standalone interactive test is `integration_test/notification_device_test.dart`. Allow notifications when prompted, then expand the progress notification and tap Pause, Resume and Cancel in order. Only use this test with a disposable integration profile. It restores app preferences but leaves the Android permission as chosen.

Verified on Android API 37 on 2027-01-02 with synthetic events and Android notification and service inspection.

- [x] Grant notification permission and verify a pending-import reminder in the unlocked session.
- [x] Verify private progress with generic text, secret visibility, silent delivery and two controls.
- [x] Receive Pause, Resume and Cancel in order. Confirm the foreground data sync service stops on cancellation.
- [x] With details enabled, verify restore progress at 7 of 10, a silent failure alert, and no remaining test notifications after cleanup.

Remaining checks

- [ ] Check opt-in, denial, rationale, Android settings, permission revocation, channel muting and silent updates on Android 13+ and a pre-13 device.
- [ ] Check private progress, pause, resume and cancel with multi-file imports, exports, Drive sync and restore. Verify stale actions cannot affect a later job.
- [ ] Tap a result while idle and verify authentication. Tap progress during a transfer and check that the configured lock deadline still applies.
- [ ] Confirm the lock screen hides content and secondary vaults never publish operation details or expose primary notification settings.
- [ ] Minimize an import with background support enabled, then test immediate lock, timed lock, cancellation, low storage and process death. Verify original files and scratch cleanup.
- [ ] Check reminders after changing frequency, completing a backup, dismissing a pending import, and emptying the recycle bin. Check delivery after reboot.
- [ ] Verify WorkManager offline retry, account change, cancellation, final verification and cleanup with a disposable Drive account.
- [ ] Review dataSync service declaration and distribution requirements before publishing.

## 7. Release

- [x] Add host regression tests and a separate Android integration test package.
- [x] Migrate from sodium_libs to sodium 4.1.5+1 and run the Android round-trip scenario.
- [ ] Verify against a frozen archive produced by an earlier app build.
- [ ] Run integration tests, lifecycle checks and upgrade tests with synthetic data before using a live vault.
- [x] Set candidate version to 3.1.0+8 without changing production application ID.
- [x] Require signing configuration and isolate integration targets.
- [ ] Verify folder copy after process death with a persistent picker grant, revoked access, cancellation and a provider with temporary access only.
- [ ] Test signed candidate upgrade from 3.0.0 using disposable data and the production signing certificate.
- [ ] Supply existing release signing credentials, verify the certificate and OAuth client, validate the signed bundle.
- [ ] Review remaining Android permissions and privacy disclosures before publishing.
