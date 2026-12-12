# VeilVault 🛡️

VeilVault is a personal Android application built with Flutter and Dart, focused on providing secure, zero-knowledge encrypted photo and video storage. It encrypts files locally before uploading them to your private Google Drive account.

## Core Features
- **Local Encryption:** Uses XChaCha20-Poly1305 and Argon2id (via Libsodium) to encrypt files completely offline.
- **Zero-Knowledge Cloud Backup:** Uploads ONLY encrypted blobs to Google Drive. The app does not upload keys, passwords, or plaintext files.
- **No Third-Parties:** Works without Firebase, custom backends, analytics, or ad SDKs.
- **Biometric Convenience:** Securely wraps your derived keys using the Android Keystore to allow biometric unlocks without compromising the master key.

## Architecture
- **Framework:** Flutter SDK
- **Language:** Dart
- **State Management:** Riverpod (`flutter_riverpod`)
- **Navigation:** GoRouter (`go_router`)
- **Cryptography:** Libsodium (`sodium_libs`)
- **Local Database:** SQLite (`sqflite`)
- **Secure Storage:** Android Keystore (`flutter_secure_storage`)
- **Cloud Storage:** Google Drive API (`googleapis`, `google_sign_in`)

## Folder Structure (Proposed)
```
veilvault/
├── android/                   # Native Android configuration
├── lib/
│   ├── main.dart              # Application entry point
│   ├── app.dart               # Theme and routing setup
│   ├── features/              # Feature-based modular structure
│   │   ├── auth/              # Master password, biometrics, keystore
│   │   ├── cryptography/      # Libsodium, streaming encryption, Argon2id
│   │   ├── vault/             # Local SQLite metadata, file viewing, selection
│   │   ├── cloud_sync/        # Google Drive API, OAuth, upload/download queue
│   │   └── settings/          # User preferences
│   ├── core/                  # Core utilities
│   │   ├── theme/             # Dark theme, typography
│   │   ├── errors/            # Custom exception classes
│   │   └── widgets/           # Shared UI components
│   └── models/                # Shared data models
```

## Setup & Building
1. **Prerequisites:** Flutter SDK (latest stable), Android Studio, Google Cloud Console account (for OAuth Client ID).
2. **Install Dependencies:** `flutter pub get`
3. **Configure Google OAuth:**
   - Create an OAuth 2.0 Client ID for Android in Google Cloud Console.
   - Enter your SHA-1 certificate fingerprint and application package name (`com.example.veilvault`).
4. **Run:** `flutter run`
