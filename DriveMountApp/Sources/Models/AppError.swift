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
            return "Keychain の読み書きに失敗しました (status: \(status))。"
        case .emptyConfig:
            return "rclone.conf の内容が空です。"
        case .noRemotesFound:
            return "有効なリモート設定（[remote_name]）が見つかりませんでした。"
        case .engineUnavailable:
            return "組み込み librclone エンジンが利用できません。"
        case .serverNotRunning:
            return "ローカルストリーミングサーバーが起動していません。"
        case .invalidStreamURL:
            return "ストリーミング URL の生成に失敗しました。"
        case .rpcFailed(let message):
            return "rclone RPC エラー: \(message)"
        case .serverStartFailed(let message):
            return "ローカルサーバーの起動に失敗しました: \(message)"
        case .previewLoadFailed(let message):
            return "プレビューの読み込みに失敗しました: \(message)"
        }
    }
}
