<div align="center">
  <img src="DriveMountApp/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="CryptPlayer App Icon" width="128" height="128" />
  <h1>CryptPlayer</h1>
  <p><strong>スマホ単体で完結する、高セキュリティ・省電力・マルチクラウド対応 <code>rclone crypt</code> メディアプレイヤー＆ファイルマネージャー（iOS / Android）</strong></p>

  <p>
    <a href="README.md">English</a> &nbsp;|&nbsp; <strong>日本語</strong>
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

## 概要

**CryptPlayer** は、PC サーバーや中継サーバーを一切使わず、iPhone / Android 単体から Google Drive・OneDrive・Dropbox・S3/R2・WebDAV・SMB・SFTP などの主要クラウドに直接接続し、**`rclone crypt` で暗号化された動画・音声・画像・PDF・テキストをリアルタイム復号してストリーミング再生・閲覧・管理できる**ネイティブアプリです。

機密ファイルや暗号化バックアップを扱う用途を前提に、**「ディスクに平文設定を残さないセキュリティ設計」**と**「バッテリー・通信量・メモリ消費を抑える省電力アーキテクチャ」**を両立しています。

---

## アーキテクチャ

```text
+-----------------------------------------------------------------------------+
|  クラウド / セルフホストストレージ（17 種のピュア Go rclone バックエンド）      |
|  Google Drive | OneDrive | Dropbox | S3 / R2 | B2 | WebDAV | SMB | SFTP ... |
+-------------------------------------+---------------------------------------+
                                      |
                                      | HTTPS Range Request / Native Protocol
                                      v
+-----------------------------------------------------------------------------+
|  組み込み Go / rclone コア  (Librclone.xcframework / librclone.aar)          |
|  - 完全インメモリ rclone.conf ストレージ（平文設定ファイルをディスクに書かない） |
|  - RCLONE_ENCRYPT_V0 暗号化設定ファイルのメモリ内復号                         |
|  - 2MiB LRU チャンクキャッシュ（上限 24MiB）＋ 非同期先読み ＋ 重複排除        |
|  - Go ランタイム ヒープ上限 128MiB（モバイルメモリ保護）                       |
+-------------------------------------+---------------------------------------+
                                      |
                                      | HTTP 206 Partial Content
                                      | http://127.0.0.1:<port>/s/<256-bit token>/...
                                      v
+-------------------------------------+---------------------------------------+
|                           ネイティブアプリ層                                  |
+-------------------------------------+---------------------------------------+
|  iOS (SwiftUI)                      |  Android (Jetpack Compose / M3)       |
|  - AVPlayer + MobileVLCKit ハイブリッド |  - Media3 ExoPlayer + MediaSessionSvc |
|  - Keychain + CryptoKit OfflineVault|  - Keystore + EncryptedFile Vault     |
|  - Face ID / Touch ID + プライバシー画面 |  - BiometricPrompt + FLAG_SECURE      |
|  - ImageIO / PDFKit / QuickLook     |  - インメモリ Coil / PdfRenderer       |
+-------------------------------------+---------------------------------------+
```

---

## セキュリティ＆プライバシー設計

| 保護領域 | 実装内容 |
| :--- | :--- |
| **設定ファイルのゼロディスク露出** | `rclone.conf` は iOS Keychain / Android Keystore (`EncryptedSharedPreferences`) に暗号化保存。実行時も Go 側のカスタムインメモリ `config.Storage` で処理し、**平文設定ファイルをディスクに一切書き出しません**。 |
| **暗号化 `rclone.conf` 対応** | rclone 自体でパスワード暗号化された設定ファイル（`RCLONE_ENCRYPT_V0` / `RCLONE_CONFIG_PASS`）をメモリ上のみで復号してインポート可能。 |
| **認証付きループバックサーバー** | `127.0.0.1` のみにバインドし、起動ごとに生成する **256-bit ランダムトークン**を定数時間比較で検証。パストラバーサル（`..` / `\` / NULL バイト）も拒否します。 |
| **バックアップ保護（デフォルト読み取り専用）** | アップロード・フォルダ作成・テキスト編集・名前変更・移動・削除などのファイル変更機能は**デフォルトで完全オフ**。バックアップ先の暗号化ファイルを誤って改変・削除する事故を防ぎます（必要な時のみ設定の「高度な機能」から有効化可能）。 |
| **AES-256-GCM 暗号化 Offline Vault** | オフライン保存したファイルは端末内で AES-256-GCM 再暗号化（iOS CryptoKit / Android `EncryptedFile`）、クラウドバックアップから完全除外し、有効期限（24h / 7日 / 無期限）で自動削除します。 |
| **アプリロック＆画面保護** | Face ID / Touch ID / 指紋認証ロック（待機時間：即時 / 1分 / 5分）、iOS アプリ切替時ぼかしシールド、Android `FLAG_SECURE`（スクショ＆履歴画面ブロック）、ロック画面・通知バーのファイル名非表示モード（デフォルト ON）。 |
| **完全 ephemeral 通信＆安全コピー** | HTTP ディスクキャッシュ無効、インメモリ限定サムネイル、iOS 詳細画面のローカル限定・60 秒後自動消去クリップボードに対応。 |

---

## 省電力・低リソース設計

- **2MiB LRU チャンクキャッシュ＋非同期先読み（Singleflight 重複排除）**: 再生・シーク時の細かな Range リクエストを 2MiB ブロックに統合し、裏で次のチャンクを先行取得（同時 2 本上限）。カクツキを抑えつつクラウド API 通信とモデム電力を削減します。
- **スマート省通信・省電力モード（デフォルト ON）**: モバイル回線（従量課金）を自動検知し、グリッドサムネイルの自動取得をオフ＆先読みチャンク数を 2 → 1 に自動縮小します。
- **バックグラウンド自動サーバー停止**: 音声・動画が再生中でない状態でバックグラウンドへ移行すると、ローカル復号サーバーとキャッシュを自動停止して待機電力をゼロにします。
- **オンデマンド省メモリ描画**: 画像は `ImageIO` / Coil で必要解像度へダウンサンプリング（インメモリ限定）、Android の PDF は表示中ページのみ描画して即 `Bitmap.recycle()` します。

---

## 主な機能

### メディアプレイヤー
- **動画プレイヤー**: PiP（iOS）、倍速再生（0.5x〜2.0x）、前後 10 秒スキップ、レジューム記憶、フォルダ内連続再生、**外部字幕（`.srt` / `.vtt`）自動検出＆表示**、純正 UI 連動フェードアウト。
  - **iOS**: 最省電力の `AVPlayer` ＋ **`MobileVLCKit` ハイブリッド再生**（MP4 / MOV / MKV / WebM / AVI / FLV / WMV / M2TS 対応）
  - **Android**: **Media3 (ExoPlayer)** による幅広いフォーマットのネイティブ再生
- **音声プレイヤー**: バックグラウンド再生（Android は `MediaSessionService` による長時間再生＆通知・ロック画面操作対応）、ミニプレイヤーバー、倍速再生、レジューム記憶、前後 15 秒スキップ、リピート（オフ / 全曲 / 1曲）、シャッフル、スリープタイマー（iOS）、イヤホン抜去自動一時停止。FLAC / MP3 / M4A / WAV / OGG / Opus / WMA 対応。
- **続きから再生シェルフ**: ルート画面上部に途中まで再生した動画・音声を横スクロール表示し、ワンタップで再開。

### ブラウジング・オフライン・ファイル管理
- **表示・検索**: リスト ⇄ グリッド表示、軽量サムネイル、ソート（名前 / サイズ / 更新日時 / 種類）、お気に入りタブ、サブフォルダ再帰検索。
- **ビューア**: 画像左右スワイプギャラリー＆ピンチズーム、PDF 閲覧、テキスト閲覧（高度な機能 ON で直接編集＆暗号化保存可）、詳細情報インスペクタ。
- **Offline Vault**: 機密ファイルを AES-256-GCM 再暗号化してオフライン閲覧（自動有効期限付き）。
- **ファイル操作（高度な機能 ON 時）**: ストリーミング暗号化アップロード、フォルダ作成、名前変更、移動、削除。

---

## 対応クラウド＆仮想バックエンド

100% ピュア Go バックエンドを採用しているため、iOS / Android 単体で以下すべてが動作します。

| カテゴリ | 対応バックエンド |
| :--- | :--- |
| **クラウドストレージ** | Google Drive (`drive`), Microsoft OneDrive (`onedrive`), Dropbox (`dropbox`), Amazon S3 / Cloudflare R2 / Wasabi / MinIO (`s3`), Backblaze B2 (`b2`), pCloud (`pcloud`), Box (`box`), MEGA (`mega`) |
| **セルフホスト / NAS** | WebDAV / Nextcloud / ownCloud (`webdav`), SMB / CIFS (`smb`), SFTP / SSH (`sftp`) |
| **暗号化・仮想レイヤー** | `crypt`, `alias`, `union`, `combine`, `chunker`, `compress` |

---

## インストール方法

[**GitHub Releases**](https://github.com/lem0njuice0/CryptPlayer/releases) からビルド済みバイナリを直接ダウンロードできます。

### iOS
1. [Releases](https://github.com/lem0njuice0/CryptPlayer/releases) から最新の **`CryptPlayer-unsigned.ipa`** をダウンロード。
2. **AltStore / SideStore / Sideloadly / TrollStore** 等で iPhone / iPad へサイドロードしてください。

### Android
1. [Releases](https://github.com/lem0njuice0/CryptPlayer/releases) から最新の **`CryptPlayer-android.apk`** をダウンロード。
2. 端末で APK を開いてインストールしてください（初回のみ「提供元不明のアプリ」の許可が必要です）。

### 改ざん検証（任意）
各リリースに同梱の **`SHA256SUMS.txt`** で SHA-256 ハッシュを照合できます。

### ソースからビルドする場合（GitHub Actions）
リポジトリを Fork し、**Actions** タブから各ワークフローを実行することで macOS / Android Studio なしでビルド可能です。
- `Build CryptPlayer iOS IPA` / `Build CryptPlayer Android APK` / `Release CryptPlayer`（`v*` タグプッシュで自動公開）

---

## 使い方

1. PC 等で `rclone.conf` を用意します（通常形式・`RCLONE_ENCRYPT_V0` 暗号化形式の両方に対応）。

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

2. アプリを起動し、**設定**タブから **ファイル選択** / **QR コード読込**（iOS）/ **テキスト貼り付け** でインポートします。
3. `crypt` リモートが自動検出され、`127.0.0.1` の認証付きローカル復号サーバーが起動します。

---

## プロジェクト構成

```text
CryptPlayer/
├── .github/workflows/
│   ├── build.yml                 # iOS IPA ビルド CI (macOS)
│   ├── build-android.yml         # Android APK ビルド CI (Ubuntu)
│   └── release.yml               # iOS + Android 自動リリース CI
├── project.yml                   # XcodeGen プロジェクト定義 (iOS)
├── PRIVACY.md                    # プライバシーポリシー
├── go-rclone-bridge/             # 共通 Go / rclone コア (iOS + Android)
│   ├── bridge.go                 # エンジン制御・17 バックエンド・暗号化アップロード
│   ├── configcrypt.go            # RCLONE_ENCRYPT_V0 暗号化 conf のメモリ内復号
│   ├── memconfig.go              # 完全インメモリ config.Storage 実装
│   └── server.go                 # 256-bit トークン認証サーバー & 2MiB LRU 先読みキャッシュ
├── DriveMountApp/                # iOS SwiftUI アプリ本体
│   ├── Resources/                # Info.plist & AppIcon
│   └── Sources/                  # App / Models / Services / Views (AVPlayer + VLCKit)
└── android/                      # Android Jetpack Compose アプリ本体
    └── app/src/main/java/com/cryptplayer/android/
        ├── data/                 # SecureStorage, RcloneRepository, OfflineVault
        ├── model/                # RemoteFile, RcloneRemote, PlaybackProgress
        ├── service/              # AudioPlaybackService (MediaSessionService)
        ├── ui/                   # Material 3 画面 & Media3 オーバーレイ
        └── viewmodel/            # CryptPlayerViewModel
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

### 商標について
- Apple、iPhone、iPad、iOS、Face ID、Touch ID、SwiftUI は Apple Inc. の商標です。
- Android、Google Drive は Google LLC の商標です。
- Microsoft OneDrive、Dropbox、Amazon S3、Backblaze B2、pCloud、Box、MEGA は各社の商標または登録商標です。
- **CryptPlayer は上記の各企業および rclone プロジェクトとは一切関係のない独立した非公式オープンソースプロジェクトです。**

### 免責事項
- 暗号化パスワードや `rclone.conf` のバックアップは各自の責任で安全に管理してください。本アプリの利用により生じたデータ損失その他の損害について、開発者は一切の責任を負いません。
- バックアップ保護のため、ファイルのアップロード・編集・移動・削除機能はデフォルトでオフ（読み取り専用）になっています。高度な機能を有効化する際は十分にご注意ください。
