# DriveMountApp

iPhone 単体から Google Drive API に直接接続し、`rclone crypt` 形式で暗号化されたファイルをリアルタイム復号・ストリーミング再生できる SwiftUI iOS アプリです。

## アーキテクチャ

```
[Google Drive API]
   ▲  (OAuth2 / HTTPS Range Request)
   ▼
[アプリ内組み込み Librclone.xcframework (Go / rclone)]
   ▲  (127.0.0.1:<ephemeral port> HTTP Range Streaming)
   ▼
[SwiftUI / AVPlayer (PiP・バックグラウンド再生) / PDFKit / QuickLook]
```

- **外部サーバー不要**: すべての暗号復号と Google Drive API 通信は iPhone 内の `Librclone.xcframework` で完結します。
- **ループバック固定**: ローカル HTTP サーバーは `127.0.0.1` のみにバインドし、LAN や外部ネットワークへ公開しません。
- **Keychain 保護**: インポートした `rclone.conf` は iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) に暗号化保存されます。

## GitHub Actions でのビルド方法（macOS 不要）

1. このリポジトリを GitHub にプッシュします。
2. GitHub の **Actions** タブから `Build DriveMountApp iOS IPA` ワークフローが自動実行（または手動 `workflow_dispatch` 実行）されます。
   - **`build-librclone`**: `macos-latest` 上で Go 1.23 + `gomobile bind` を実行し、`Librclone.xcframework` (`ios` / `iossimulator`) をビルド。
   - **`build-ipa`**: XcodeGen (`project.yml`) でプロジェクトを生成し、`CODE_SIGNING_ALLOWED=NO` で Release ビルド後、未署名 IPA (`DriveMountApp-unsigned.ipa`) を Artifact として出力。
3. 完了後、Artifacts から `DriveMountApp-unsigned-ipa` をダウンロードし、AltStore / SideStore / Sideloadly / TrollStore 等でサイドロードしてください。

## 使い方

1. PC 等で作成した Google Drive + `crypt` リモートを含む `rclone.conf` を用意します。
2. アプリを起動し、**設定**タブから `rclone.conf` をファイル選択または貼り付けて保存します。
3. `crypt` リモートが自動検出・選択され、`127.0.0.1` のローカル復号サーバーが起動します。
4. **ファイル**タブからフォルダ移動・検索・動画（PiP / シーク対応）・音声（ミニプレイヤー・連続再生・バックグラウンド対応）・画像 / PDF / テキストの閲覧が行えます。
