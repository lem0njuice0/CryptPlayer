<div align="center">
  <img src="DriveMountApp/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="CryptPlayer App Icon" width="128" height="128" />
  <h1>CryptPlayer</h1>
  <p><strong>iPhone 単体で完結する、高セキュリティ・省電力・マルチクラウド対応 <code>rclone crypt</code> メディアプレイヤー＆ファイルマネージャー</strong></p>

  <p>
    <img src="https://img.shields.io/badge/iOS-16.0%2B-blue?style=flat-square&logo=apple" alt="iOS 16.0+" />
    <img src="https://img.shields.io/badge/Android-8.0%2B-3DDC84?style=flat-square&logo=android" alt="Android 8.0+" />
    <img src="https://img.shields.io/badge/Engine-Go%20%2F%20rclone-00ADD8?style=flat-square&logo=go" alt="Go rclone" />
    <img src="https://img.shields.io/badge/Security-Zero--Disk%20Config-10B981?style=flat-square" alt="Zero-Disk Config" />
    <img src="https://img.shields.io/badge/Build-GitHub%20Actions-2088FF?style=flat-square&logo=githubactions" alt="GitHub Actions" />
  </p>
</div>

---

## 概要

**CryptPlayer** は、PC サーバーや中継サーバーを一切使わず、iPhone 単体から Google Drive・OneDrive・Dropbox・S3・WebDAV・SMB・SFTP などの主要クラウドに直接接続し、**`rclone crypt` で暗号化された動画・音声・画像・PDF・テキストをリアルタイム復号してストリーミング再生・閲覧・管理できる** SwiftUI iOS アプリです。

機密ファイルを扱う用途を前提に、**「ディスクに平文を残さないセキュリティ設計」**と**「バッテリー・メモリ消費を徹底的に抑える省電力アーキテクチャ」**を両立しています。

---

## アーキテクチャ

```mermaid
flowchart TD
    Cloud["クラウドストレージ (Google Drive / OneDrive / Dropbox / S3 / WebDAV / SMB / SFTP)"]
    Core["組み込み Go / rclone エンジン (完全インメモリ設定 / 2MiB LRU チャンクキャッシュ)"]
    Local["ローカル HTTP サーバー (127.0.0.1 固定 / 256-bit トークン認証)"]
    iOS["iOS アプリ (SwiftUI / AVPlayer / Keychain / Face ID)"]
    Android["Android アプリ (Jetpack Compose / Media3 ExoPlayer / Keystore / FLAG_SECURE)"]

    Cloud <-->|HTTPS / Native| Core
    Core <-->|HTTP 206 Range| Local
    Local <--> iOS
    Local <--> Android
```

---

## セキュリティ＆プライバシー設計

| 保護領域 | 実装内容 |
| :--- | :--- |
| **設定ファイルのゼロディスク露出** | インポートした `rclone.conf` は iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) に暗号化保存。実行時も Go 側のカスタムインメモリ `config.Storage` で処理するため、**平文設定ファイルをディスクに一切書き出しません**。 |
| **ローカルサーバー認証** | ストリーミングサーバーは `127.0.0.1` のみにバインドし、起動ごとに生成する **256-bit ランダムトークン**を定数時間比較で検証。パストラバーサル（`..` / NULL バイト）も拒否します。 |
| **OAuth トークン自動同期** | rclone が更新した OAuth トークンを自動検知し、ディスクを経由せず直接 Keychain に書き戻します。 |
| **アプリロック＆画面保護** | Face ID / Touch ID / パスコードロックに対応。マルチタスク画面切替時（`.inactive`）に即座にプライバシーシールドで画面を覆い、スナップショットへの映り込みを防ぎます。 |
| **ロック画面プライバシーモード** | デフォルト ON。ロック画面やコントロールセンターに復号後のファイル名を表示せず、汎用ラベルに置き換えます。 |
| **履歴・お気に入りの暗号化** | お気に入りや動画・音声の再生位置（レジューム）もすべて Keychain に暗号化保存。設定削除時に一括完全消去されます。 |
| **完全 ephemeral 通信** | すべての HTTP 通信に `URLSessionConfiguration.ephemeral` を使用し、URLCache・Cookie・通信キャッシュをディスクに残しません。 |

---

## 省電力・低リソース設計

- **2MiB インメモリ LRU チャンクキャッシュ（非同期 2 チャンク先読み・Singleflight 対応）**: `AVPlayer` / `ExoPlayer` が再生開始やシーク時に発行する Range リクエストを 2MiB ブロックに統合し、裏で次の 2 チャンク（最大 4MiB）を先行取得。重複するクラウド API 通信と復号処理を削減しつつ、カクツキのない高速シークと省電力を両立します（上限 24MiB・停止時に解放）。
- **バックグラウンド自動サーバー停止**: 音声・動画の再生中でない状態でバックグラウンドへ移行すると、ローカル復号サーバーとキャッシュを自動停止して待機電力をゼロにします（復帰時に自動再開）。
- **Go ランタイム最適化**: `debug.SetMemoryLimit(128 MiB)` により iOS / Android のメモリ制限を回避しつつ滑らかなストリーミングを維持。
- **インメモリ軽量サムネイル＆ダウンサンプリング**: 画像プレビュー・グリッドサムネイルは `ImageIO` で必要解像度に 1 回だけダウンサンプリング（同時取得 3 本制限・上限 24MiB・ディスク書き出しゼロ）。
- **イベント駆動 Now Playing 更新**: 音声再生中の `MPNowPlayingInfoCenter` 更新を状態変化時のみに抑え、IPC オーバーヘッドを削減しています。

---

## 主な機能

### メディアプレイヤー
- **動画プレイヤー**: PiP（iOS）、倍速再生（0.5x〜2.0x）、前後 10 秒スキップ、レジューム記憶、同一フォルダ内の連続再生、**外部字幕（`.srt` / `.vtt`）自動検出＆表示**、**iOS（AVPlayer ＋ MobileVLCKit ハイブリッド）＆ Android（Media3 ExoPlayer）両方で MKV / WebM / AVI / FLV / WMV / MP4 / MOV 再生に対応**
- **音声プレイヤー**: バックグラウンド再生（Android は `MediaSessionService` による長時間再生＆通知バー操作対応）、ミニプレイヤーバー、倍速再生（0.5x〜2.0x）、レジューム記憶、前後 15 秒スキップ、リピート（オフ / 全曲 / 1曲）、シャッフル、スリープタイマー、FLAC / MP3 / M4A / WAV / OGG / Opus / WMA 対応
- **続きから再生シェルフ**: ルート画面上部に途中まで視聴した動画・音声を横スクロール表示し、ワンタップで再開

### ブラウジング・オフライン・ビューア
- **暗号化オフラインキャッシュ（Offline Vault）**: 機密ファイルを端末内で **AES-256-GCM 再暗号化保存**（自動有効期限 24h / 7日 / 無期限、iCloud / Android バックアップ完全除外）
- **スマート省通信・省電力モード**: モバイル回線時はサムネイル自動取得をオフ＆先読みチャンクを自動縮小
- **暗号化 `rclone.conf` 対応＆QR 読込**: `RCLONE_ENCRYPT_V0`（`RCLONE_CONFIG_PASS`）のメモリ内復号インポート、および iOS カメラでの QR コード読み込みに対応
- **表示・並び替え・検索**: リスト ⇄ グリッド表示切替、軽量サムネイル、ソート、お気に入りタブ、再帰検索、画像スワイプギャラリー、テキスト閲覧（高度な機能 ON で編集可）、PDF 閲覧、詳細情報＆60 秒自動消去コピー

### ファイル管理
- **ストリーミング暗号化アップロード**: ファイルアプリから複数選択して直接暗号化アップロード（低メモリ）
- **フォルダ作成 / 名前変更 / 移動 / 削除**: ファイル・フォルダ両対応（長押しコンテキストメニュー＆スワイプ操作）

---

## 対応クラウド＆仮想バックエンド

100% ピュア Go バックエンドを採用しているため、iOS 単体で以下すべてのリモート構成が動作します。

| カテゴリ | 対応バックエンド |
| :--- | :--- |
| **クラウドストレージ** | Google Drive (`drive`), Microsoft OneDrive (`onedrive`), Dropbox (`dropbox`), Amazon S3 / Cloudflare R2 / Wasabi / MinIO (`s3`), Backblaze B2 (`b2`), pCloud (`pcloud`), Box (`box`), MEGA (`mega`) |
| **セルフホスト / NAS** | WebDAV / Nextcloud / ownCloud (`webdav`), SMB / CIFS (`smb`), SFTP / SSH (`sftp`) |
| **暗号化・仮想レイヤー** | `crypt`, `alias`, `union`, `combine`, `chunker`, `compress` |

---

## インストール方法

[**GitHub Releases**](https://github.com/lem0njuice0/CryptPlayer/releases) ページからビルド済みのバイナリを直接ダウンロードできます。

### iOS
1. [Releases](https://github.com/lem0njuice0/CryptPlayer/releases) から最新の **`CryptPlayer-unsigned.ipa`** をダウンロードします。
2. **AltStore / SideStore / Sideloadly / TrollStore** 等を使用して iPhone / iPad へサイドロードしてください。

### Android
1. [Releases](https://github.com/lem0njuice0/CryptPlayer/releases) から最新の **`CryptPlayer-android.apk`** をダウンロードします。
2. Android 端末で APK を開きインストールしてください（初回のみ「提供元不明のアプリ」のインストール許可が必要です）。
   - Android 版は Media3 (ExoPlayer) 採用により **MKV / WebM / FLAC / OGG / Opus** もネイティブ再生に対応し、`FLAG_SECURE` と Android Keystore (`EncryptedSharedPreferences`) で保護されます。

### 改ざん検証（任意）
各リリースには **`SHA256SUMS.txt`** を同梱しています。ダウンロードした IPA / APK の SHA-256 ハッシュが一致することを確認できます。

### ソースから自分でビルドする場合（GitHub Actions）
リポジトリを Fork し、GitHub の **Actions** タブから以下のワークフローを手動実行（`Run workflow`）またはコード変更時に自動実行することで、macOS / Android Studio なしでビルドできます。
- iOS: `Build CryptPlayer iOS IPA`
- Android: `Build CryptPlayer Android APK`
- リリース公開: `v*` タグ（例: `v1.0.0`）をプッシュすると `Release CryptPlayer` が自動で IPA / APK / `SHA256SUMS.txt` を公開します。

---

## 使い方

1. PC 等で `rclone config` を使い、クラウド＋`crypt` リモートを含む `rclone.conf` を用意します。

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

2. CryptPlayer を起動し、**設定**タブから `rclone.conf` をファイル選択または貼り付けて **Keychain に保存して接続** をタップします。
3. `crypt` リモートが自動検出・選択され、`127.0.0.1` の認証付き復号サーバーが起動します。
4. 必要に応じて設定タブの **プライバシー・省電力** から Face ID ロック等を有効にしてください。

---

## プロジェクト構成

```text
CryptPlayer/
├── .github/workflows/build.yml        # GitHub Actions (Librclone + Unsigned IPA CI)
├── project.yml                        # XcodeGen プロジェクト定義
├── PRIVACY.md                         # プライバシーポリシー
├── go-rclone-bridge/                  # 組み込み Go / rclone ブリッジ
│   ├── bridge.go                      # エンジン制御・バックエンド登録・暗号化アップロード
│   ├── memconfig.go                   # 完全インメモリ rclone config.Storage 実装
│   ├── server.go                      # 256-bit トークン認証ループバック HTTP サーバー & LRU キャッシュ
│   └── go.mod
└── DriveMountApp/                     # SwiftUI iOS アプリ本体
    ├── Resources/
    │   ├── Info.plist
    │   └── Assets.xcassets/AppIcon.appiconset/AppIcon.png
    └── Sources/
        ├── App/                       # エントリポイント・プライバシーロック・タブ構成
        ├── Models/                    # RemoteFile / RcloneRemote / AppError
        ├── Services/                  # RcloneBridge / Keychain / SecureState / AudioPlayer / Thumbnail / AppLock
        └── Views/                     # Browser / Favorites / Players / Settings / Components
```

---

## プライバシー・著作権・ライセンス・免責事項

### プライバシー
- 詳細は [PRIVACY.md](PRIVACY.md) を参照してください。CryptPlayer は分析ツール・トラッキング SDK・広告・外部中継サーバーを一切含みません。

### サードパーティ著作物・オープンソースライセンス
本アプリは以下のオープンソースソフトウェアを使用しています。各ソフトウェアの著作権はそれぞれの著作者に帰属します。

| ライブラリ / ツール | ライセンス | 著作権・配布元 |
| :--- | :--- | :--- |
| **[rclone](https://github.com/rclone/rclone)** | MIT License | Copyright (c) 2012-2026 Nick Craig-Wood & rclone contributors |
| **[MobileVLCKit / libVLC](https://code.videolan.org/videolan/VLCKit)** | LGPL-2.1-or-later | Copyright (c) VideoLAN and VLC authors |
| **[Go](https://go.dev/) / [gomobile](https://pkg.go.dev/golang.org/x/mobile)** | BSD-3-Clause License | Copyright (c) The Go Authors |
| **[AndroidX / Jetpack Compose / Media3 (ExoPlayer) / Security Crypto / Biometric](https://developer.android.com/jetpack)** | Apache License 2.0 | Copyright (c) The Android Open Source Project |
| **[Coil](https://github.com/coil-kt/coil)** | Apache License 2.0 | Copyright (c) Coil Contributors |
| **[Kotlin](https://kotlinlang.org/)** | Apache License 2.0 | Copyright (c) JetBrains s.r.o. and Kotlin Programming Language contributors |

*(iOS アプリ本体は Apple 標準フレームワークおよび組み込み `Librclone.xcframework` のみで構成されています。)*

### 商標について
- Apple、iPhone、iPad、iOS、Face ID、Touch ID、SwiftUI は Apple Inc. の商標です。
- Android、Google Drive は Google LLC の商標です。
- Microsoft OneDrive は Microsoft Corporation、Dropbox は Dropbox, Inc.、Amazon S3 は Amazon.com, Inc.、Backblaze B2 は Backblaze, Inc.、pCloud は pCloud AG、Box は Box, Inc.、MEGA は Mega Limited の商標または登録商標です。
- **CryptPlayer は上記の各企業および rclone プロジェクトとは一切関係のない独立した非公式オープンソースプロジェクトです。**

### 免責事項
- 暗号化パスワードや `rclone.conf` のバックアップは各自の責任で安全に管理してください。本アプリの利用により生じたデータ損失その他の損害について、開発者は一切の責任を負いません。
- バックアップ保護のため、ファイルのアップロード・編集・移動・削除機能はデフォルトでオフ（読み取り専用）になっています。高度な機能を有効化する際は十分にご注意ください。
