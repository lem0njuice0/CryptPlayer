import Foundation
import SwiftUI
#if canImport(Librclone)
import Librclone
#endif

@MainActor
final class RcloneBridgeService: ObservableObject {
    enum ServerState: Equatable {
        case stopped
        case starting
        case running(String)
        case error(String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }

        var statusLabel: String {
            switch self {
            case .stopped: return "停止中"
            case .starting: return "起動中..."
            case .running(let addr): return "稼働中 (\(addr))"
            case .error(let msg): return "エラー: \(msg)"
            }
        }
    }

    @Published private(set) var hasConfig: Bool = false
    @Published private(set) var remotes: [RcloneRemote] = []
    @Published private(set) var selectedRemote: RcloneRemote?
    @Published private(set) var serverState: ServerState = .stopped
    @Published private(set) var serverAddress: String = ""
    @Published var lastErrorMessage: String?

    private let keychain = KeychainManager.shared
    #if canImport(Librclone)
    private let engine: LibrcloneEngine? = LibrcloneNewEngine()
    #endif

    private static let pathSegmentAllowed: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/+;")
        return allowed
    }()

    init() {
        #if canImport(Librclone)
        engine?.bootEngine()
        #endif
    }

    func bootstrap() async {
        TempCacheManager.shared.purgeAll()
        do {
            guard let savedConfig = try keychain.loadRcloneConfig(),
                  !savedConfig.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                hasConfig = false
                remotes = []
                selectedRemote = nil
                serverState = .stopped
                return
            }
            try await applyConfig(savedConfig, persistToKeychain: false)
        } catch {
            lastErrorMessage = error.localizedDescription
            serverState = .error(error.localizedDescription)
        }
    }

    func importConfig(_ rawContent: String) async throws {
        let trimmed = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppError.emptyConfig
        }
        try await applyConfig(trimmed, persistToKeychain: true)
    }

    func clearConfig() {
        stopServer()
        try? keychain.deleteRcloneConfig()
        keychain.deleteSelectedRemote()
        TempCacheManager.shared.purgeAll()
        hasConfig = false
        remotes = []
        selectedRemote = nil
        serverAddress = ""
        serverState = .stopped
        lastErrorMessage = nil
    }

    func selectRemote(_ remote: RcloneRemote) async {
        selectedRemote = remote
        try? keychain.saveSelectedRemote(remote.name)
        await startLocalServer(for: remote)
    }

    /// Verifies that the local loopback server is still responsive after returning
    /// from background or screen lock, and restarts it automatically if needed.
    func handleSceneDidBecomeActive() async {
        guard hasConfig, let remote = selectedRemote else { return }

        if await isLocalServerHealthy() {
            return
        }

        // Re-apply config from Keychain in case iOS purged tmp/ while suspended.
        if let savedConfig = try? keychain.loadRcloneConfig(), !savedConfig.isEmpty {
            try? await setEngineConfig(savedConfig)
        }
        await startLocalServer(for: remote)
    }

    func restartServer() async {
        guard let remote = selectedRemote else { return }
        if let savedConfig = try? keychain.loadRcloneConfig(), !savedConfig.isEmpty {
            try? await setEngineConfig(savedConfig)
        }
        await startLocalServer(for: remote)
    }

    func stopServer() {
        #if canImport(Librclone)
        engine?.stopServer()
        #endif
        serverAddress = ""
        serverState = .stopped
    }

    func listDirectory(path: String) async throws -> [RemoteFile] {
        guard let remote = selectedRemote else {
            throw AppError.noRemotesFound
        }

        let payload: [String: Any] = [
            "fs": remote.remoteSpec,
            "remote": path,
            "opt": [
                "recurse": false,
                "noModTime": false,
                "showEncrypted": false,
                "noMimeType": false
            ]
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
        guard let inputJSON = String(data: jsonData, encoding: .utf8) else {
            throw AppError.rpcFailed("リクエスト JSON の生成に失敗しました。")
        }

        let outputJSON = try await callRPC(method: "operations/list", inputJSON: inputJSON)
        guard let outData = outputJSON.data(using: .utf8) else {
            throw AppError.rpcFailed("レスポンスのデコードに失敗しました。")
        }

        let decoded = try JSONDecoder().decode(RcloneListResponse.self, from: outData)
        return decoded.list.sorted { lhs, rhs in
            if lhs.isDir != rhs.isDir {
                return lhs.isDir && !rhs.isDir
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func streamURL(for file: RemoteFile) -> URL? {
        guard !serverAddress.isEmpty else { return nil }
        let normalizedPath = file.path.hasPrefix("/") ? String(file.path.dropFirst()) : file.path
        let encodedSegments = normalizedPath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { segment -> String in
                String(segment).addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? String(segment)
            }
            .joined(separator: "/")

        return URL(string: "http://\(serverAddress)/\(encodedSegments)")
    }

    func ensureStreamURL(for file: RemoteFile) async throws -> URL {
        if !(await isLocalServerHealthy()) {
            await handleSceneDidBecomeActive()
        }
        guard let url = streamURL(for: file) else {
            throw AppError.invalidStreamURL
        }
        return url
    }

    // MARK: - Private

    private func applyConfig(_ content: String, persistToKeychain: Bool) async throws {
        let parsed = RcloneConfigParser.parseRemotes(from: content)
        guard !parsed.isEmpty else {
            throw AppError.noRemotesFound
        }

        try await setEngineConfig(content)

        if persistToKeychain {
            try keychain.saveRcloneConfig(content)
        }

        self.hasConfig = true
        self.remotes = parsed
        self.lastErrorMessage = nil

        let savedName = keychain.loadSelectedRemote()
        let chosen = parsed.first(where: { $0.name == savedName })
            ?? parsed.first(where: { $0.isCrypt })
            ?? parsed.first

        self.selectedRemote = chosen
        if let chosen {
            try? keychain.saveSelectedRemote(chosen.name)
            await startLocalServer(for: chosen)
        }
    }

    private func setEngineConfig(_ content: String) async throws {
        #if canImport(Librclone)
        guard let engine else { throw AppError.engineUnavailable }
        try await Task.detached(priority: .userInitiated) {
            try engine.loadConfig(content)
        }.value
        #else
        throw AppError.engineUnavailable
        #endif
    }

    private func callRPC(method: String, inputJSON: String) async throws -> String {
        #if canImport(Librclone)
        guard let engine else { throw AppError.engineUnavailable }
        return try await Task.detached(priority: .userInitiated) { () throws -> String in
            guard let res = engine.invokeRPC(method, inputJSON: inputJSON) else {
                throw AppError.rpcFailed("RPC 応答が空でした。")
            }
            if res.status < 200 || res.status >= 300 || !res.errorMessage.isEmpty {
                let message = res.errorMessage.isEmpty ? "status \(res.status)" : res.errorMessage
                throw AppError.rpcFailed(message)
            }
            return res.output
        }.value
        #else
        throw AppError.engineUnavailable
        #endif
    }

    private func startLocalServer(for remote: RcloneRemote) async {
        serverState = .starting
        #if canImport(Librclone)
        guard let engine else {
            serverState = .error(AppError.engineUnavailable.localizedDescription)
            return
        }
        do {
            let remoteSpec = remote.remoteSpec
            let boundAddr = try await Task.detached(priority: .userInitiated) { () throws -> String in
                try engine.startServer(remoteSpec, addr: "127.0.0.1:0")
                return engine.serverAddr()
            }.value

            guard !boundAddr.isEmpty else {
                throw AppError.serverStartFailed("ローカルポートの取得に失敗しました。")
            }
            self.serverAddress = boundAddr
            self.serverState = .running(boundAddr)
            self.lastErrorMessage = nil
        } catch {
            self.serverAddress = ""
            self.serverState = .error(error.localizedDescription)
            self.lastErrorMessage = error.localizedDescription
        }
        #else
        serverState = .error(AppError.engineUnavailable.localizedDescription)
        #endif
    }

    private func isLocalServerHealthy() async -> Bool {
        guard !serverAddress.isEmpty,
              let url = URL(string: "http://\(serverAddress)/health") else {
            return false
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2.0
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }
}
