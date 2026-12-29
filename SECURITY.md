# VeilVault security model

## Local data

Media is stored under random names in private application storage. Version 1 files contain a version byte, a 16-byte random salt, and a libsodium XChaCha20-Poly1305 secretstream. File keys use Argon2id with the interactive limits. Changing these parameters requires a versioned migration.

SQLite stores filenames, folder names, timestamps and sizes in plaintext inside the app sandbox. Android app backup is disabled. The app does not protect data against a compromised OS or an attacker with access to the unlocked process.

The master password is used during an unlocked session. Dart strings cannot be reliably erased from memory. The local verifier and user settings use flutter_secure_storage. New biometric enrollment is opt-in and wraps the password using an Android Keystore AES-GCM key requiring authentication for each use. Successful legacy biometric migration replaces the earlier secure-storage password entry. Users with a legacy entry can disable biometrics to remove it. Keep a separate copy of the password. Enrollment changes or device changes may require password login.

## Drive backups

The vault uses a separate secure-storage verifier slot during password changes. Replacement files are authenticated before committing new filenames and the verifier slot together in SQLite. If the process stops before the commit, the previous credentials and references remain active. Cleanup of unused encrypted copies is retried on startup. Rotation does not revoke access to previously exported backups.

New backups contain encrypted files and an encrypted version 2 JSON index. Drive can observe object counts, sizes and times. Existing vault.db backups can contain readable metadata. Updating the app does not remove those backups. Review legacy backups before deciding to remove cloud data.

A backup index references shared blobs. Removing one blob can prevent recovery from multiple snapshots. A successful new snapshot does not imply that all older snapshots remain recoverable. The restore process authenticates referenced files and merges their metadata in a transaction. A failed restore can leave verified, unindexed encrypted files for a retry.

## Queued transfers and local metadata

The optional queue keeps its encrypted index, opaque blob IDs, hashes and resumable upload URLs in app-private storage. The worker requests authorization from the connected Google account. It does not store the vault password in work input. Android can delay jobs. Vault changes during an upload can invalidate a snapshot. Cancel pending work before removing files or rotating credentials. Partial encrypted downloads may remain in the private cache for a retry.

The SQLite database also holds favorite flags and recent sync events. Image previews are cached encrypted on disk. The duplicate scanner temporarily decrypts one candidate at a time. Portable archives expose random object names and lengths and require the password used at export.

## Viewing and export

Viewing uses temporary plaintext files. Cleanup unlinks files and retries cache cleanup on launch. Flash storage, filesystem caches and external viewers prevent a guarantee of secure erasure. Gallery exports, source originals and copies made by other apps remain outside the vault. Use Copy until you have verified recovery on another installation.
