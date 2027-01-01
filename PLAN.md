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
