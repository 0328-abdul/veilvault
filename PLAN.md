# VeilVault Implementation Plan

## Phase 1 – Project Foundation
1. **Flutter Project Initialization:** Setup the `veilvault` flutter application.
2. **Android Configuration:** Configure minimum SDK (min 23 for Android Keystore support), permissions (`INTERNET` for Drive, local storage access), and standard build properties.
3. **Architecture:** Use Feature-First folder structure. Implement state management using `flutter_riverpod` and routing using `go_router`.
4. **Theme & UI:** Implement Dark theme with charcoal backgrounds and gold accents using Material 3 `ThemeData`.
5. **Basic Screens:** Scaffold Home, Encrypt, Vault, Cloud Backups, and Settings screens with placeholder content.

## Phase 2 – Encryption Engine
1. **Libsodium Integration:** Integrate the `sodium_libs` package to access standard cryptographic primitives.
2. **Key Derivation:** Implement `Argon2id` to derive a 256-bit encryption key from the user's master password + a random 128-bit salt.
3. **Encryption (XChaCha20-Poly1305):** 
   - Small files: direct encryption using `crypto_aead_xchacha20poly1305_ietf`.
   - Large files/Videos: streaming encryption using `crypto_secretstream_xchacha20poly1305` (pushing chunks to prevent OOM errors).
4. **Decryption Logic:** Reverse the process using the generated parameters (salt, nonce/header) appended to the file.
5. **Versioned File Format:**
   - Byte 0: Version number (0x01)
   - Bytes 1-16: Salt (16 bytes)
   - Bytes 17-40: Nonce (24 bytes) OR Secretstream Header (24 bytes)
   - Bytes 41+: Ciphertext (with authentication tags included by Libsodium)
6. **Testing:** Write Dart unit tests for the cryptography service ensuring perfect round-trip data retention and failure on bit-flips/wrong passwords.

## Phase 3 – Local Vault
1. **File Selection:** Integrate `image_picker` or `file_picker` for selecting photos and videos.
2. **Local Storage:** Use `path_provider` to get `getApplicationDocumentsDirectory` for safe local app-only storage of encrypted files.
3. **SQLite Metadata:** Implement `sqflite` database (`vault.db`) to map original filenames/metadata to encrypted local files.
4. **Vault Gallery UI:** Display available encrypted files. 
5. **Decryption & Viewing:** Implement temporary decryption strictly in memory (or a highly volatile secure temp file) to view the image/video within the app.

## Phase 4 – Security
1. **Master Password & Android Keystore:** Implement `flutter_secure_storage` which wraps the Android Keystore.
2. **Biometric Unlock:** Integrate `local_auth` to unlock the app via fingerprint/face recognition. 
   - Flow: Password -> Derive Key -> Encrypt Key with Keystore -> Unlock with Biometrics -> Decrypt Key -> Keep in memory while app is open.
3. **Recovery Workflow:** Educate the user on password retention. No password = no recovery.
4. **Temporary Decrypted Files:** Ensure any temporary viewing file is zeroed out or securely deleted immediately after the view is closed.

## Phase 5 – Google Drive
1. **Google OAuth:** Use `google_sign_in` with `drive.appdata` or `drive.file` scope.
2. **Drive API Integration:** Use `googleapis` (Drive v3) to connect authenticated clients.
3. **Uploads:** Stream locally encrypted files to the Google Drive cloud using `Media` uploads.
4. **Cloud Backups UI:** List Google Drive files from the app folder, show sync status, download functionality, and delete functionality.
5. **Resilience:** Add retry policies for uploads/downloads to handle interrupted network connections.

## Phase 6 – Testing & Refinement
1. Complete system tests for correct/incorrect passwords.
2. Verify large video streaming encryption memory usage.
3. Test Cloud Sync resilience (turn off Wi-Fi mid-upload).
4. Verify Android permissions and release configuration.
