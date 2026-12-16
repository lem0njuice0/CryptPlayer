import Foundation

enum AppError: LocalizedError {
    case keychainFailure(OSStatus)
    case emptyConfig
    case noRemotesFound
    case engineUnavailable
    case serverNotRunning
    case invalidStreamURL
    case rpcFailed(String)
    case serverStartFailed(String)
    case previewLoadFailed(String)

    var errorDescription: String? {
        switch self {
        case .keychainFailure(let status):
            return L10n.t("Keychain operation failed (status: \(status)).", "Keychain の読み書きに失敗しました (status: \(status))。")
        case .emptyConfig:
            return L10n.t("rclone.conf is empty.", "rclone.conf の内容が空です。")
        case .noRemotesFound:
            return L10n.t("No valid remote section ([remote_name]) was found.", "有効なリモート設定（[remote_name]）が見つかりませんでした。")
        case .engineUnavailable:
            return L10n.t("Embedded librclone engine is unavailable.", "組み込み librclone エンジンが利用できません。")
        case .serverNotRunning:
            return L10n.t("Local streaming server is not running.", "ローカルストリーミングサーバーが起動していません。")
        case .invalidStreamURL:
            return L10n.t("Failed to build streaming URL.", "ストリーミング URL の生成に失敗しました。")
        case .rpcFailed(let message):
            return L10n.t("rclone RPC error: \(message)", "rclone RPC エラー: \(message)")
        case .serverStartFailed(let message):
            return L10n.t("Failed to start local server: \(message)", "ローカルサーバーの起動に失敗しました: \(message)")
        case .previewLoadFailed(let message):
            return L10n.t("Failed to load preview: \(message)", "プレビューの読み込みに失敗しました: \(message)")
        }
    }
}
