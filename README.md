<div align="center">
  <img src="DriveMountApp/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="CryptPlayer App Icon" width="128" height="128" />
  <h1>CryptPlayer</h1>
  <p><strong>Zero-disk-exposure, power-efficient, multi-cloud <code>rclone crypt</code> media player &amp; file manager for iOS and Android</strong></p>

  <p>
    <strong>English</strong> &nbsp;|&nbsp; <a href="README.ja.md">日本語</a>
  </p>

  <p>
    <a href="https://github.com/lem0njuice0/CryptPlayer/releases"><img src="https://img.shields.io/github/v/release/lem0njuice0/CryptPlayer?style=flat-square&label=Release" alt="Latest Release" /></a>
    <img src="https://img.shields.io/badge/iOS-16.0%2B-007AFF?style=flat-square&logo=apple" alt="iOS 16.0+" />
    <img src="https://img.shields.io/badge/Android-8.0%2B-3DDC84?style=flat-square&logo=android" alt="Android 8.0+" />
    <img src="https://img.shields.io/badge/Engine-Go%20%2F%20rclone-00ADD8?style=flat-square&logo=go" alt="Go rclone" />
    <img src="https://img.shields.io/badge/Security-Zero--Disk%20Config-10B981?style=flat-square" alt="Zero-Disk Config" />
  </p>
</div>

---

## Overview

**CryptPlayer** connects your iPhone or Android device directly to major cloud storage providers (Google Drive, OneDrive, Dropbox, S3/R2, WebDAV, SMB, SFTP, pCloud, Box, MEGA, Backblaze B2) and decrypts **`rclone crypt`** encrypted videos, audio, images, PDFs, and text files **on-the-fly** — with **no relay server, no PC required, and no plaintext config on disk**.

Built from the ground up for handling sensitive encrypted backups, CryptPlayer combines **zero-trust privacy engineering** with **low-power, low-memory streaming performance**.

---

## Architecture

```text
+-----------------------------------------------------------------------------+
|  Cloud & Self-Hosted Storage (17 Pure-Go rclone Backends)                   |
|  Google Drive | OneDrive | Dropbox | S3 / R2 | B2 | WebDAV | SMB | SFTP ... |
+-------------------------------------+---------------------------------------+
                                      |
                                      | HTTPS Range Request / Native Protocol
                                      v
+-----------------------------------------------------------------------------+
|  Embedded Go / rclone Core  (Librclone.xcframework / librclone.aar)         |
|  - 100% In-Memory rclone.conf Storage (zero plaintext config on disk)       |
|  - RCLONE_ENCRYPT_V0 In-Memory Decryption (RCLONE_CONFIG_PASS support)      |
|  - 2 MiB LRU Chunk Cache (24 MiB cap) + Async Prefetch + Singleflight       |
|  - Go Runtime Heap Cap (128 MiB) for Mobile Memory Safety                   |
+-------------------------------------+---------------------------------------+
                                      |
                                      | HTTP 206 Partial Content
                                      | http://127.0.0.1:<ephemeral>/s/<256-bit token>/...
                                      v
+-------------------------------------+---------------------------------------+
|                           Native Client Layer                               |
+-------------------------------------+---------------------------------------+
|  iOS (SwiftUI)                      |  Android (Jetpack Compose / M3)       |
|  - AVPlayer + MobileVLCKit Hybrid   |  - Media3 ExoPlayer + MediaSessionSvc |
|  - Keychain + CryptoKit OfflineVault|  - Keystore + EncryptedFile Vault     |
|  - Face ID / Touch ID + Shield      |  - BiometricPrompt + FLAG_SECURE      |
|  - ImageIO / PDFKit / QuickLook     |  - Memory-only Coil / PdfRenderer     |
+-------------------------------------+---------------------------------------+
```

---

## Security & Privacy Design

| Layer | Protection |
| :--- | :--- |
| **Zero-Disk Config Exposure** | Imported `rclone.conf` is encrypted in iOS Keychain / Android Keystore (`EncryptedSharedPreferences`). At runtime, a custom Go in-memory `config.Storage` handles all remotes and OAuth token refreshes without ever writing plaintext config to disk. |
| **Encrypted `rclone.conf` Support** | Supports rclone-encrypted configs (`RCLONE_ENCRYPT_V0` / `RCLONE_CONFIG_PASS`), decrypting them strictly in memory during import. |
| **Authenticated Loopback Server** | The embedded HTTP server binds exclusively to `127.0.0.1` on an ephemeral port and enforces a per-session **256-bit random token** verified in constant time, rejecting path traversal (`..`, `\`, NUL). |
| **Backup Protection (Read-Only Default)** | File-mutating operations (upload, create folder, text edit, rename, move, delete) are **disabled by default** so encrypted backups can never be modified or deleted by accident. Power users can explicitly unlock them in Settings. |
| **AES-256-GCM Offline Vault** | Files saved for offline access are re-encrypted locally with hardware-backed AES-256-GCM (iOS CryptoKit / Android `EncryptedFile`), excluded from cloud backups, and automatically purged after TTL expiration (24h / 7d / Never). |
| **App Lock & Screen Protection** | Biometric / passcode lock with configurable grace period (Immediate / 1 min / 5 min), iOS app-switcher privacy blur shield, Android `FLAG_SECURE` screenshot/recents blocking, and Lock Screen filename hiding (ON by default). |
| **Ephemeral Networking & Clipboard** | Zero HTTP disk caching (`URLSessionConfiguration.ephemeral` / `useCaches = false`), memory-only thumbnails, and local-only 60-second auto-expiring clipboard copy on iOS. |

---

## Power & Resource Efficiency

- **2 MiB LRU Chunk Cache with Async Prefetch & Singleflight**: Coalesces small media player range probes into 2 MiB upstream reads and prefetches ahead asynchronously (concurrency capped at 2), eliminating playback stutter while minimizing cloud API calls and modem power.
- **Smart Cellular Data & Power Saver (ON by default)**: Automatically detects cellular / metered networks to pause grid thumbnail fetching and reduce prefetch depth from 2 chunks to 1 chunk.
- **Automatic Background Server Shutdown**: When no audio or video is actively playing in the background, the local decryption server and caches automatically shut down for zero idle battery drain.
- **On-Demand Memory Hygiene**: Images are downsampled to display resolution via `ImageIO` / Coil (memory-only), and Android PDFs render one visible page at a time with immediate `Bitmap.recycle()`.

---

## Features

### Media Playback
- **Broad Format Support on Both Platforms**:
  - **iOS (Hybrid Engine)**: Hardware-accelerated Apple `AVPlayer` (MP4, MOV, M4V, MP3, M4A, FLAC, WAV, AAC, ALAC) + automatic `MobileVLCKit` fallback (**MKV, WebM, AVI, FLV, WMV, M2TS, OGG, Opus, WMA**).
  - **Android (Media3 / ExoPlayer)**: Native playback for MP4, MKV, WebM, AVI, MOV, FLAC, MP3, M4A, OGG, Opus, WAV, and more.
- **Video Player**: PiP (iOS), playback speed (`0.5x`–`2.0x`), ±10s skip, encrypted resume playback, folder playlist auto-advance, **external `.srt` / `.vtt` subtitle auto-detection**, and auto-fading controls synced with native UI.
- **Audio Player**: Background playback (with Android `MediaSessionService` notification & lock-screen controls), mini player bar, speed control, ±15s skip, repeat (Off / All / One), shuffle, sleep timer (iOS), and headset-unplug auto-pause.
- **Continue Watching / Listening Shelf**: Quick horizontal cards on the home screen to jump right back into unfinished media.

### Browsing, Offline Vault & File Management
- **Views & Search**: List / Grid toggle, memory-only thumbnails, sorting (Name / Size / Modified / Type), Favorites tab, and recursive subfolder search.
- **Built-in Viewers**: Swipeable image gallery with pinch & double-tap zoom, PDF viewer, text/code viewer (with in-app encrypted editing when Advanced Mode is enabled), and file metadata inspector.
- **Offline Vault**: Save encrypted files locally for offline viewing on flights or commutes with automatic expiration.
- **File Management (Advanced Mode)**: Streaming encrypted upload, create folder, rename, move, and delete.

---

## Supported Cloud & Virtual Backends

All 17 backends are 100% pure-Go and run directly on-device:

| Category | Supported rclone Backends |
| :--- | :--- |
| **Cloud Storage** | Google Drive (`drive`), Microsoft OneDrive (`onedrive`), Dropbox (`dropbox`), Amazon S3 / Cloudflare R2 / Wasabi / MinIO (`s3`), Backblaze B2 (`b2`), pCloud (`pcloud`), Box (`box`), MEGA (`mega`) |
| **Self-Hosted / NAS** | WebDAV / Nextcloud / ownCloud (`webdav`), SMB / CIFS (`smb`), SFTP / SSH (`sftp`) |
| **Encryption & Virtual** | `crypt`, `alias`, `union`, `combine`, `chunker`, `compress` |

---

## Installation

Download prebuilt binaries directly from [**GitHub Releases**](https://github.com/lem0njuice0/CryptPlayer/releases).

### iOS
1. Download **`CryptPlayer-unsigned.ipa`** from the latest release.
2. Sideload onto your iPhone/iPad using **AltStore**, **SideStore**, **Sideloadly**, or **TrollStore**.

### Android
1. Download **`CryptPlayer-android.apk`** from the latest release.
2. Open the APK on your Android device to install (allow "Install unknown apps" when prompted).

### Verify Downloads (Optional)
Each release includes **`SHA256SUMS.txt`** so you can verify file integrity before installing.

### Building from Source (GitHub Actions)
Fork this repository and run the workflows under the **Actions** tab (no local macOS or Android Studio required):
- `Build CryptPlayer iOS IPA` — builds `Librclone.xcframework` + `CryptPlayer-unsigned.ipa`
- `Build CryptPlayer Android APK` — builds `librclone.aar` + `CryptPlayer-android.apk`
- `Release CryptPlayer` — triggered automatically on `v*` tags to publish IPA, APK, and `SHA256SUMS.txt`

---

## Quick Start

1. Prepare an `rclone.conf` on your PC (both standard and `RCLONE_ENCRYPT_V0` password-encrypted configs are supported):

   ```ini
   [mycloud]
   type = drive
   token = {"access_token":"...","refresh_token":"..."}

   [mycloud-crypt]
   type = crypt
   remote = mycloud:encrypted_vault
   password = <rclone-obscured-password>
   password2 = <rclone-obscured-salt>
   ```

2. Open **CryptPlayer** → **Settings** and import `rclone.conf` via **File Picker**, **QR Code** (iOS), or **Paste**.
3. Your `crypt` remote is automatically prioritized and mounted on `127.0.0.1` with a 256-bit session token.
4. Enable **Biometric / Passcode Lock** in Settings for additional protection.

---

## Project Structure

```text
CryptPlayer/
├── .github/workflows/
│   ├── build.yml                 # iOS IPA CI (macOS)
│   ├── build-android.yml         # Android APK CI (Ubuntu)
│   └── release.yml               # Dual-platform GitHub Release CI
├── project.yml                   # XcodeGen project definition (iOS)
├── PRIVACY.md                    # Privacy Policy
├── go-rclone-bridge/             # Shared Go / rclone core (iOS + Android)
│   ├── bridge.go                 # Engine facade, 17 backends, streaming upload
│   ├── configcrypt.go            # RCLONE_ENCRYPT_V0 in-memory config decryption
│   ├── memconfig.go              # Zero-disk in-memory config.Storage
│   └── server.go                 # 256-bit auth loopback server & 2MiB LRU prefetch cache
├── DriveMountApp/                # iOS SwiftUI app
│   ├── Resources/                # Info.plist & AppIcon
│   └── Sources/                  # App / Models / Services / Views (AVPlayer + VLCKit)
└── android/                      # Android Jetpack Compose app
    └── app/src/main/java/com/cryptplayer/android/
        ├── data/                 # SecureStorage, RcloneRepository, OfflineVault
        ├── model/                # RemoteFile, RcloneRemote, PlaybackProgress
        ├── service/              # AudioPlaybackService (MediaSessionService)
        ├── ui/                   # Material 3 screens & Media3 overlays
        └── viewmodel/            # CryptPlayerViewModel
```

---

## Privacy, Third-Party Licenses & Disclaimers

### Privacy
- See [PRIVACY.md](PRIVACY.md). CryptPlayer contains **zero analytics, zero tracking SDKs, zero ads, and zero relay servers**.

### Third-Party Open Source Licenses
CryptPlayer incorporates the following open source software. Copyrights belong to their respective authors:

| Library / Tool | License | Attribution |
| :--- | :--- | :--- |
| **[rclone](https://github.com/rclone/rclone)** | MIT License | Copyright (c) 2012-2026 Nick Craig-Wood & rclone contributors |
| **[MobileVLCKit / libVLC](https://code.videolan.org/videolan/VLCKit)** | LGPL-2.1-or-later | Copyright (c) VideoLAN and VLC authors |
| **[Go](https://go.dev/) / [gomobile](https://pkg.go.dev/golang.org/x/mobile)** | BSD-3-Clause License | Copyright (c) The Go Authors |
| **[AndroidX / Jetpack Compose / Media3 (ExoPlayer) / Security Crypto / Biometric](https://developer.android.com/jetpack)** | Apache License 2.0 | Copyright (c) The Android Open Source Project |
| **[Coil](https://github.com/coil-kt/coil)** | Apache License 2.0 | Copyright (c) Coil Contributors |
| **[Kotlin](https://kotlinlang.org/)** | Apache License 2.0 | Copyright (c) JetBrains s.r.o. and Kotlin Programming Language contributors |

### Trademarks
- Apple, iPhone, iPad, iOS, Face ID, Touch ID, and SwiftUI are trademarks of Apple Inc.
- Android and Google Drive are trademarks of Google LLC.
- Microsoft OneDrive, Dropbox, Amazon S3, Backblaze B2, pCloud, Box, and MEGA are trademarks or registered trademarks of their respective owners.
- **CryptPlayer is an independent, unofficial open source project and is not affiliated with any of the above companies or the rclone project.**

### Disclaimer
- You are solely responsible for securely backing up your encryption passwords and `rclone.conf`. The developers accept no liability for data loss or damages arising from use of this software.
- To protect encrypted backups, write/edit/delete operations are disabled by default (read-only mode). Exercise caution when enabling Advanced Mode.
