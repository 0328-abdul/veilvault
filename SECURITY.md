# VeilVault Security Model

## Threat Model & Assumptions
VeilVault is designed to protect personal photos and videos against the following threats:
1. **Cloud Compromise:** If the user's Google Drive account is compromised, the attacker only sees unreadable encrypted binary blobs.
2. **Device Loss (Powered Off):** Without the master password or biometric authentication, files stored on the device cannot be decrypted.
3. **Data Interception:** Files are encrypted *before* they touch the network. TLS secures the transport, but the underlying data is already encrypted.

### Out of Scope Threats
- **Compromised Host Device (Rooted/Malware):** If the device itself has malware with root access, it may capture keystrokes, memory, or decrypted files when the app is actively unlocked.
- **Shoulder Surfing / Coercion:** Physical coercion to unlock the vault.

## Cryptographic Design
- **Library:** `sodium_libs` (Libsodium standard cryptographic library).
- **Key Derivation (KDF):** `Argon2id` is used to derive a 256-bit (32-byte) master encryption key from the user's master password.
- **Symmetric Encryption:** `XChaCha20-Poly1305` is used for authenticated encryption.
- **Large File Handling:** Videos and large files use Libsodium's `secretstream` API (`crypto_secretstream_xchacha20poly1305`) to encrypt data in memory-safe chunks, preventing Out-Of-Memory (OOM) errors on mobile devices.
- **Uniqueness:** A new random 128-bit Salt is generated per file. A new random Nonce (or Secretstream header) is generated per file. 

## Key Management
- The plaintext Master Password is **never** saved to disk.
- The derived Master Key is kept in RAM only while the app is unlocked.
- For biometric unlock, a random high-entropy "App Key" is generated. This App Key encrypts the derived Master Key. The App Key is then safely stored in the hardware-backed **Android Keystore** (via `flutter_secure_storage`).
- Access to the Keystore requires biometric authentication. Thus, the OS unlocks the App Key, which unlocks the Master Key, which decrypts the files.

## Privacy Guarantees
- No Firebase, no analytics, no crashlytics, no ad SDKs.
- No network requests are made outside of the Google Drive API.
- All temporary files created during decryption for viewing are placed in a secure cache directory and are securely overwritten (zero-filled) and deleted when the view is closed.
