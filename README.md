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
flowchart TB
    Cloud["Multi-Cloud APIs<br/>(Google Drive / OneDrive / Dropbox / S3 / WebDAV / SMB / SFTP / ...)"]
    Go["組み込み Librclone.xcframework (Go / rclone)<br/>• 完全インメモリ rclone.conf ストレージ<br/>• 512KiB LRU チャンクキャッシュ (上限 12MiB / 重複排除)<br/>• Go ヒープ上限 96MiB (iOS Jetsam 対策)"]
    HTTP["127.0.0.1:&lt;ephemeral port&gt;<br/>/s/&lt;256-bit random token&gt;/...<br/>(ループバック固定・定数時間トークン認証)"]
    UI["SwiftUI + ネイティブフレームワーク<br/>• AVPlayer (PiP / 倍速 / レジューム / バックグラウンド再生)<br/>• ImageIO ダウンサンプリング / PDFKit / QuickLook<br/>• iOS Keychain 暗号化ストア & Face ID ロック"]

    Cloud <-->|"HTTPS Range Request / Native Protocol"| Go
    Go <-->|"HTTP 206 Partial Content"| HTTP
    HTTP <-->|"URLSession (ephemeral)"| UI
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

- **512KiB インメモリ LRU チャンクキャッシュ（Singleflight 対応）**: `AVPlayer` が再生開始やシーク時に発行する細かな Range リクエストを 512KiB ブロックに統合。重複するクラウド API 通信と復号処理を劇的に削減し、シーク高速化とバッテリー節約を両立します（上限 12MiB・停止時にゼロクリア＆解放）。
- **バックグラウンド自動サーバー停止**: 音声・動画の再生中でない状態でバックグラウンドへ移行すると、ローカル復号サーバーとキャッシュを自動停止して待機電力をゼロにします（復帰時に自動再開）。
- **Go ランタイム最適化**: `debug.SetMemoryLimit(96 MiB)` と `GOGC=50` により iOS のメモリ制限（Jetsam）を回避。
- **インメモリ軽量サムネイル＆ダウンサンプリング**: 画像プレビュー・グリッドサムネイルは `ImageIO` で必要解像度に 1 回だけダウンサンプリング（同時取得 3 本制限・上限 24MiB・ディスク書き出しゼロ）。
- **イベント駆動 Now Playing 更新**: 音声再生中の `MPNowPlayingInfoCenter` 更新を状態変化時のみに抑え、IPC オーバーヘッドを削減しています。

---

## 主な機能

### メディアプレイヤー
- **動画プレイヤー**: PiP（ピクチャ・イン・ピクチャ）、倍速再生（0.5x〜2.0x）、前後 10 秒スキップ、レジューム記憶、同一フォルダ内の連続再生（自動次動画遷移＋前/次切替）
- **音声プレイヤー**: バックグラウンド再生、ミニプレイヤーバー、倍速再生（0.5x〜2.0x・ピッチ保持）、レジューム記憶、前後 15 秒スキップ（ロック画面対応）、リピート（オフ / 全曲 / 1曲）、シャッフル、スリープタイマー（15〜60分 / 曲終了後）、着信割り込み＆イヤホン抜去時の自動一時停止

### ブラウジング＆ビューア
- **表示・並び替え**: リスト ⇄ グリッド表示切替、軽量サムネイル、ソート（名前 / サイズ / 更新日時 / 種類・昇順/降順）、レジューム進捗バー表示
- **お気に入りタブ**: フォルダ・ファイルをワンタップで登録し、専用タブから即アクセス
- **検索**: フォルダ内インクリメンタル検索に加え、配下フォルダを横断する**再帰検索**に対応
- **ビューア**:
  - **画像**: 同一フォルダ内の左右スワイプギャラリー、ピンチ＆ダブルタップズーム
  - **テキスト**: コード・Markdown・ログ等の閲覧に加え、**アプリ内直接編集＆暗号化上書き保存**に対応
  - **PDF / その他**: `PDFKit` 連続スクロール閲覧、`QuickLook` 一時復号プレビュー（サイズ上限保護付き）
  - **詳細情報シート**: パス・正確なバイト数・MIME・更新日時・レジューム位置確認＆リセット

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

## ビルド＆インストール方法（macOS / Android Studio 不要）

GitHub Actions を使ってクラウド上で iOS IPA と Android APK の両方を自動ビルドできます。

### iOS (`Build CryptPlayer iOS IPA`)
1. GitHub の **Actions** タブから **`Build CryptPlayer iOS IPA`** ワークフローを実行します。
2. 完了後、Artifacts から **`CryptPlayer-unsigned-ipa`** をダウンロードし、**AltStore / SideStore / Sideloadly / TrollStore** 等で iPhone へインストールしてください。

### Android (`Build CryptPlayer Android APK`)
1. GitHub の **Actions** タブから **`Build CryptPlayer Android APK`** ワークフローを実行します。
   - `ubuntu-latest` 上で Go + `gomobile bind` により `librclone.aar` (`arm64-v8a`) を生成し、Media3 (ExoPlayer) + Jetpack Compose アプリをビルドします。
2. 完了後、Artifacts から **`CryptPlayer-android-apk`**（`CryptPlayer-android.apk`）をダウンロードし、そのまま Android 端末にインストールしてください。
   - Android 版は Media3 (ExoPlayer) 採用により **MKV / WebM / FLAC / OGG / Opus** もネイティブ再生に対応し、`FLAG_SECURE` と Android Keystore (`EncryptedSharedPreferences`) で保護されます。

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

## プライバシーと免責事項

- 詳細は [PRIVACY.md](PRIVACY.md) を参照してください。CryptPlayer は分析ツール・トラッキング SDK・外部中継サーバーを一切含みません。
- 本アプリは `rclone` ライブラリをアプリ内に組み込んで動作します。暗号化パスワードや `rclone.conf` のバックアップは各自の責任で安全に管理してください。
