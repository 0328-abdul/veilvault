# VeilVault security model

## Local data

Media is stored under random names in private application storage. Version 1 files contain a version byte, a 16-byte random salt, and a libsodium XChaCha20-Poly1305 secretstream. Version 1 derives each file key with Argon2id at the interactive limits.

Version 2 keeps the header length and secretstream framing. New vaults generate a random 32-byte media key and store only its password-protected envelope in vault_state. Unlock opens the envelope with Argon2id and XChaCha20-Poly1305. Each new media file has a fresh 16-byte random salt. Its 32-byte secretstream key is keyed BLAKE2b with the media key over the UTF-8 bytes of `VeilVault/media/v2` followed by the raw salt. Version 2 requires the media credential. Authentication failures never trigger a retry under a different format. Losing the envelope prevents recovery even with the password. Keep a verified backup including the encrypted index.

Android stores the active SQLite database in SQLCipher with a random per-vault key in flutter_secure_storage. This is device-bound protection and the app opens the database before password entry. A migration stages and checks a copy before publishing it. By default, upgraded installations retain the old plaintext database in private storage, including historical filenames, tags and folder names. It is stale after migration. The optional manual cleanup verifies the current password, checks the active database and compares the decrypted local archive against the old database before requesting final confirmation. It checks both files again before removal. The .legacy.vv archive uses the password at archive creation, stays in private storage and does not rotate with the vault. There is no in-app legacy archive restore. Do not downgrade or treat it as a backup. Other platforms use plain SQLite. Android app backup is disabled. A compromised OS or unlocked process is outside this protection.

The master password is used during an unlocked session. Dart strings cannot be reliably erased from memory. The local verifier and user settings use flutter_secure_storage. New biometric enrollment is opt-in and wraps the password using an Android Keystore AES-GCM key requiring authentication for each use. Successful legacy biometric migration replaces the earlier secure-storage password entry. Users with a legacy entry can disable biometrics to remove it. Keep a separate copy of the password. Enrollment changes or device changes may require password login.

## Drive backups

Password changes use a separate secure-storage verifier slot. A full rotation creates a random 32-byte media credential, protects it with a password-derived Argon2id key and XChaCha20-Poly1305, and authenticates replacement files before committing the new filenames, envelope and slot together. Cleanup of unused encrypted copies is retried on startup. When a media credential exists, an optional faster change rewraps it. An older backup and its password can expose that same credential and grant access to later ciphertext. Use full rotation after suspected exposure. Neither option revokes older backups.

Backups use an encrypted JSON index. Version 2 uses the backup password directly for file encryption. For vaults with a media key, index version 3 carries its sealed envelope. Snapshots can contain both file versions. A reader must support the index and all included file versions. Password-protected indexes and share-code exports continue using file version 1. Keep the index with the encrypted files. Drive can observe object counts, sizes and times. Legacy vault.db backups can contain readable metadata. Updating the app does not remove those backups.

A backup index references shared blobs. Removing one blob can prevent recovery from multiple snapshots. A successful new snapshot does not imply that all older snapshots remain recoverable. The restore process authenticates referenced files and merges their metadata in a transaction. A failed restore can leave verified, unindexed encrypted files for a retry.

## Queued transfers and local metadata

The optional queue keeps its encrypted index, opaque blob IDs, hashes and resumable upload URLs in app-private storage. The worker requests authorization from the connected Google account. It does not store the vault password in work input. Android can delay jobs. Vault changes during an upload can invalidate a snapshot. Cancel pending work before removing files or rotating credentials. Partial encrypted downloads may remain in the private cache for a retry.

The database holds favorite flags, recent sync events and up to 50 activity summaries per vault. The Android upload worker operates on encrypted files and its queue without opening the local database. Check its status separately. Image previews are cached encrypted on disk. The duplicate scanner hashes plaintext in a stream and keeps a bounded session cache. Portable archives expose random object names and lengths and require the password used at export.

Encrypted shares are standalone archives containing only selected files, their names and basic file properties. Export creates an independent random password and fresh encrypted copies. The password cannot be revoked. Decrypted working files are staged in the private cache during export and removed on completion. A crash may leave temporary files until startup cleanup.

With automatic locking enabled, a system picker or sign-in may defer immediate locking for up to 60 seconds. A shorter positive lock delay still applies. Opening an external viewer uses the regular lock delay.

Interrupted picker imports retain hashed selection and item identifiers plus database row IDs in vault_state. These records let the app recognize completed files after you grant access again. The checkpoint does not include source paths or passwords. Only opt-in folder copies request a persistent read grant from the Android picker. Android stores the URI. App preferences store hashes and a timestamp. A restart can resume only after unlocking the corresponding vault, within 24 hours of the selection. The app requests release at completion, cancellation, dismissal and replacement, and checks for expired grants on launch and access. Android may retain the grant while the app is closed. Unsupported providers use temporary access. Resume decrypts each saved file and compares its digest with the newly read source before skipping it. Failed checks retain the original and report a failure. Successful completion clears that selection's checkpoints. Opaque IDs of intentionally purged objects are kept for daily backup checks.

Picker moves compare the authenticated copy to the staged source digest. Before requesting removal, Android reads the target MediaStore item again and checks its length and SHA-256. Missing access, cancellation or a mismatch retains the original. Another app could still change a file between this check and system confirmation.

During an unlocked session the backup path remembers up to 2,048 authenticated ciphertext checksums. For files up to 64 KiB it can reuse verification after hashing the complete current ciphertext and matching the credential. Lock discards this cache. The explicit integrity scan independently authenticates every file.

## Notification privacy

Only the primary unlocked session can register interactive transfer controls. Android uses immutable explicit intents and a non-exported receiver. The queued backup worker may report its own status after lock. Live Flutter controls are cleared on lock. A confirmed primary Google Drive restore continues through auto-lock. The running operation retains the credentials and keys it needs in memory until it finishes or is cancelled. Its notification hides details and controls while locked. Unlock the primary vault to regain control. The data sync service receives no vault credentials, URIs or file paths.

System alerts request secret lock-screen visibility. Android and notification listeners can still observe the app identity, timing, progress and any details the user enables. App-private preferences store alert options, the last recorded backup time and, for enabled reminders, coarse flags for outstanding work and a recycle-bin deadline. Reminder workers do not open the vault database.

## Viewing and export

Viewing uses temporary plaintext files. Cleanup unlinks files and retries cache cleanup on launch. Flash storage, filesystem caches and external viewers prevent a guarantee of secure erasure. Gallery exports, source originals and copies made by other apps remain outside the vault. Use Copy until you have verified recovery on another installation.

Private working directories are released when an operation ends. Android picker copies of archives and recovery files are removed separately from their source files. The next cold start retries cleanup after crashes. New imports and restores use temporary staging before publication. A crash during publication can leave recoverable encrypted files. No general sweep deletes unindexed vault media.

Encrypted thumbnail caches are trimmed to 64 MiB per vault. Inactive resumable Drive downloads share a 256 MiB budget and expire on cleanup after 24 hours. Cleanup skips active transfers and keeps the durable Android upload queue. The recycle bin, user exports, historical backups and retained migration databases have separate lifecycles.

## Additional vaults and recovery

Each additional vault has its own SQLite database, private file directory, preview directory and credential namespace. This is separation within one app installation. Device settings and the OS sandbox are shared. A decoy does not conceal the existence of other vaults. Google Drive transfers and biometric access are limited to the main vault.

When enabled, the main vault's recovery code is a random 256-bit key. Its encrypted password envelope uses authenticated encryption and is stored in secure storage under the active credential slot. A password change switches slots. Recovery is local and depends on that installation's secure storage. Keep the code offline and treat it like a password. Revoking a key cannot recall copies of credentials already obtained.

Opening a document in another app or exporting to public storage can leave copies outside the vault. The built-in PDF and UTF-8 viewers use the temporary file already prepared for viewing. The optional update check contacts GitHub only when requested.

Portable recovery is separate from device recovery. The VVKEY01 file contains a nonce and authenticated ciphertext of the vault password. Its independent random 256-bit code is shown once and must be stored separately. Anyone with both can obtain that password. Copies remain usable for backups with that password after local revocation, password changes or uninstall. A recovery file contains no vault files. Restore verifies the backup before merging it into the current vault.
