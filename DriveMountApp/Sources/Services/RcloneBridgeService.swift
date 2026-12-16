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
            case .stopped: return L10n.t("Stopped", "停止中")
            case .starting: return L10n.t("Starting...", "起動中...")
            case .running(let addr): return L10n.t("Running (\(addr))", "稼働中 (\(addr))")
            case .error(let msg): return L10n.t("Error: \(msg)", "エラー: \(msg)")
            }
        }
    }

    @Published private(set) var hasConfig: Bool = false
    @Published private(set) var remotes: [RcloneRemote] = []
    @Published private(set) var selectedRemote: RcloneRemote?
    @Published private(set) var serverState: ServerState = .stopped
    @Published private(set) var serverAddress: String = ""
    @Published var isVideoPlaying: Bool = false
    @Published var lastErrorMessage: String?

    private var serverToken: String = ""
    private var lastSyncedConfigRevision: Int64 = 0
    private var activeEnsureServerTask: Task<Void, Never>?

    private struct DirectoryCacheEntry {
        let files: [RemoteFile]
        let fetchedAt: Date
    }
    private var directoryCache: [String: DirectoryCacheEntry] = [:]
    private let directoryCacheTTL: TimeInterval = 60
    private let maxDirectoryCacheEntries = 32

    private let keychain = KeychainManager.shared
    private let ephemeralSession: URLSession

    #if canImport(Librclone)
    private let engine: LibrcloneEngine? = LibrcloneNewEngine()
    #endif

    private static let pathSegmentAllowed: CharacterSet = {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/+;#?")
        return allowed
    }()

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 3.0
        self.ephemeralSession = URLSession(configuration: config)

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

    func isConfigEncrypted(_ rawContent: String) -> Bool {
        #if canImport(Librclone)
        return engine?.isConfigEncrypted(rawContent) ?? false
        #else
        return rawContent.contains("RCLONE_ENCRYPT_V0:")
        #endif
    }

    func decryptConfig(_ rawContent: String, password: String) async throws -> String {
        #if canImport(Librclone)
        guard let engine else { throw AppError.engineUnavailable }
        return try await Task.detached(priority: .userInitiated) { () throws -> String in
            guard let res = engine.decryptConfig(rawContent, password: password) else {
                throw AppError.rpcFailed(L10n.t("Empty decryption response.", "復号応答が空でした。"))
            }
            if res.status < 200 || res.status >= 300 || !res.errorMessage.isEmpty {
                throw AppError.rpcFailed(res.errorMessage.isEmpty ? L10n.t("Decryption failed.", "復号に失敗しました。") : res.errorMessage)
            }
            return res.output
        }.value
        #else
        throw AppError.engineUnavailable
        #endif
    }

    func applyPrefetchPolicy(saveData: Bool) {
        #if canImport(Librclone)
        engine?.setPrefetchChunks(saveData ? 1 : 2)
        #endif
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
        #if canImport(Librclone)
        engine?.wipeConfig()
        #endif
        try? keychain.deleteRcloneConfig()
        keychain.deleteSelectedRemote()
        TempCacheManager.shared.purgeAll()
        ThumbnailCacheManager.shared.purgeAll()
        SecureStateStore.shared.wipeAll()
        OfflineVaultManager.shared.wipeAll()
        directoryCache.removeAll()
        hasConfig = false
        remotes = []
        selectedRemote = nil
        serverAddress = ""
        serverToken = ""
        lastSyncedConfigRevision = 0
        serverState = .stopped
        lastErrorMessage = nil
    }

    func selectRemote(_ remote: RcloneRemote) async {
        selectedRemote = remote
        directoryCache.removeAll()
        try? keychain.saveSelectedRemote(remote.name)
        await startLocalServer(for: remote)
    }

    func invalidateDirectoryCache() {
        directoryCache.removeAll()
    }

    /// Persists any refreshed OAuth tokens to Keychain and optionally stops the
    /// local HTTP server when entering background with no active media playback.
    func handleSceneDidEnterBackground(isAudioActive: Bool) {
        syncRefreshedConfigIfNeeded()
        SecureStateStore.shared.flushNow()
        TempCacheManager.shared.purgeAll()
        ThumbnailCacheManager.shared.purgeAll()
        directoryCache.removeAll()

        if SecurityPreferences.shared.autoStopServerInBackground && !isAudioActive && !isVideoPlaying {
            stopServer()
        }
    }

    /// Verifies that the local loopback server is still responsive after returning
    /// from background or screen lock, and restarts it automatically if needed.
    /// Coalesces concurrent calls so we never spawn overlapping server restarts.
    func handleSceneDidBecomeActive() async {
        guard hasConfig, let remote = selectedRemote else { return }

        if let existingTask = activeEnsureServerTask {
            await existingTask.value
            return
        }

        let task = Task { @MainActor in
            defer { self.activeEnsureServerTask = nil }

            if await self.isLocalServerHealthy() {
                self.syncRefreshedConfigIfNeeded()
                return
            }

            // Only reload from Keychain if in-memory config was somehow cleared;
            // otherwise preserve the in-memory config (which may hold newer OAuth tokens).
            #if canImport(Librclone)
            let currentExport = self.engine?.exportConfig() ?? ""
            if currentExport.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let savedConfig = try? self.keychain.loadRcloneConfig(), !savedConfig.isEmpty {
                try? await self.setEngineConfig(savedConfig)
            }
            #endif

            await self.startLocalServer(for: remote)
        }
        activeEnsureServerTask = task
        await task.value
    }

    func restartServer() async {
        guard let remote = selectedRemote else { return }
        syncRefreshedConfigIfNeeded()
        directoryCache.removeAll()
        await startLocalServer(for: remote)
    }

    func stopServer() {
        #if canImport(Librclone)
        engine?.stopServer()
        #endif
        serverAddress = ""
        serverToken = ""
        serverState = .stopped
    }

    func listDirectory(path: String, forceRefresh: Bool = false) async throws -> [RemoteFile] {
        guard let remote = selectedRemote else {
            throw AppError.noRemotesFound
        }

        let cacheKey = "\(remote.name)|\(path)"
        if !forceRefresh, let cached = directoryCache[cacheKey],
           Date().timeIntervalSince(cached.fetchedAt) < directoryCacheTTL {
            return cached.files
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
            throw AppError.rpcFailed(L10n.t("Failed to encode request JSON.", "リクエスト JSON の生成に失敗しました。"))
        }

        let outputJSON = try await callRPC(method: "operations/list", inputJSON: inputJSON)
        syncRefreshedConfigIfNeeded()

        guard let outData = outputJSON.data(using: .utf8) else {
            throw AppError.rpcFailed(L10n.t("Failed to decode response.", "レスポンスのデコードに失敗しました。"))
        }

        let decoded = try JSONDecoder().decode(RcloneListResponse.self, from: outData)
        let sorted = decoded.list.sorted { lhs, rhs in
            if lhs.isDir != rhs.isDir {
                return lhs.isDir && !rhs.isDir
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        if directoryCache.count >= maxDirectoryCacheEntries {
            let now = Date()
            directoryCache = directoryCache.filter { now.timeIntervalSince($0.value.fetchedAt) < directoryCacheTTL }
            if directoryCache.count >= maxDirectoryCacheEntries {
                directoryCache.removeAll()
            }
        }
        directoryCache[cacheKey] = DirectoryCacheEntry(files: sorted, fetchedAt: Date())

        return sorted
    }

    /// Recursively searches files and folders under basePath matching query.
    func searchRecursive(query: String, basePath: String = "") async throws -> [RemoteFile] {
        guard let remote = selectedRemote else {
            throw AppError.noRemotesFound
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let payload: [String: Any] = [
            "fs": remote.remoteSpec,
            "remote": basePath,
            "opt": [
                "recurse": true,
                "noModTime": false,
                "showEncrypted": false,
                "noMimeType": false
            ]
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
        guard let inputJSON = String(data: jsonData, encoding: .utf8) else {
            throw AppError.rpcFailed(L10n.t("Failed to encode request JSON.", "リクエスト JSON の生成に失敗しました。"))
        }

        let outputJSON = try await callRPC(method: "operations/list", inputJSON: inputJSON)
        syncRefreshedConfigIfNeeded()

        guard let outData = outputJSON.data(using: .utf8) else {
            throw AppError.rpcFailed(L10n.t("Failed to decode response.", "レスポンスのデコードに失敗しました。"))
        }
        let decoded = try JSONDecoder().decode(RcloneListResponse.self, from: outData)
        return decoded.list.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    // MARK: - File Management Operations

    func createDirectory(at path: String) async throws {
        guard let remote = selectedRemote else {
            throw AppError.noRemotesFound
        }
        let cleanPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !cleanPath.isEmpty else {
            throw AppError.rpcFailed(L10n.t("Please enter a folder name.", "フォルダ名を入力してください。"))
        }

        let payload: [String: Any] = [
            "fs": remote.remoteSpec,
            "remote": cleanPath
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
        guard let inputJSON = String(data: jsonData, encoding: .utf8) else {
            throw AppError.rpcFailed(L10n.t("Failed to encode request JSON.", "リクエスト JSON の生成に失敗しました。"))
        }

        _ = try await callRPC(method: "operations/mkdir", inputJSON: inputJSON)
        afterMutation()
    }

    func deleteItem(_ file: RemoteFile) async throws {
        guard let remote = selectedRemote else {
            throw AppError.noRemotesFound
        }
        let method = file.isDir ? "operations/purge" : "operations/deletefile"
        let payload: [String: Any] = [
            "fs": remote.remoteSpec,
            "remote": file.path
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
        guard let inputJSON = String(data: jsonData, encoding: .utf8) else {
            throw AppError.rpcFailed(L10n.t("Failed to encode request JSON.", "リクエスト JSON の生成に失敗しました。"))
        }

        _ = try await callRPC(method: method, inputJSON: inputJSON)
        afterMutation()
    }

    func renameOrMoveItem(_ file: RemoteFile, to newPath: String) async throws {
        guard let remote = selectedRemote else {
            throw AppError.noRemotesFound
        }
        let cleanDest = newPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !cleanDest.isEmpty, cleanDest != file.path else { return }

        if file.isDir {
            let payload: [String: Any] = [
                "srcFs": "\(remote.remoteSpec)\(file.path)",
                "dstFs": "\(remote.remoteSpec)\(cleanDest)",
                "deleteEmptySrcDirs": true
            ]
            let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
            guard let inputJSON = String(data: jsonData, encoding: .utf8) else {
                throw AppError.rpcFailed(L10n.t("Failed to encode request JSON.", "リクエスト JSON の生成に失敗しました。"))
            }
            _ = try await callRPC(method: "sync/move", inputJSON: inputJSON)
        } else {
            let payload: [String: Any] = [
                "srcFs": remote.remoteSpec,
                "srcRemote": file.path,
                "dstFs": remote.remoteSpec,
                "dstRemote": cleanDest
            ]
            let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
            guard let inputJSON = String(data: jsonData, encoding: .utf8) else {
                throw AppError.rpcFailed(L10n.t("Failed to encode request JSON.", "リクエスト JSON の生成に失敗しました。"))
            }
            _ = try await callRPC(method: "operations/movefile", inputJSON: inputJSON)
        }
        afterMutation()
    }

    func uploadFile(from localURL: URL, toRemotePath remotePath: String) async throws {
        guard let remote = selectedRemote else {
            throw AppError.noRemotesFound
        }
        #if canImport(Librclone)
        guard let engine else { throw AppError.engineUnavailable }
        let remoteSpec = remote.remoteSpec
        let localPath = localURL.path
        try await Task.detached(priority: .userInitiated) {
            try engine.uploadFile(remoteSpec, remotePath: remotePath, localPath: localPath)
        }.value
        afterMutation()
        #else
        throw AppError.engineUnavailable
        #endif
    }

    private func afterMutation() {
        syncRefreshedConfigIfNeeded()
        directoryCache.removeAll()
        ThumbnailCacheManager.shared.purgeAll()
        #if canImport(Librclone)
        engine?.invalidateCache()
        #endif
    }

    func streamURL(for file: RemoteFile) -> URL? {
        guard !serverAddress.isEmpty, !serverToken.isEmpty else { return nil }
        let normalizedPath = file.path.hasPrefix("/") ? String(file.path.dropFirst()) : file.path
        let encodedSegments = normalizedPath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { segment -> String in
                String(segment).addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? String(segment)
            }
            .joined(separator: "/")

        return URL(string: "http://\(serverAddress)/s/\(serverToken)/\(encodedSegments)")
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

    private func syncRefreshedConfigIfNeeded() {
        #if canImport(Librclone)
        guard hasConfig, let engine else { return }
        let currentRev = engine.configRevision()
        guard currentRev != lastSyncedConfigRevision else { return }
        let updated = engine.exportConfig().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updated.isEmpty else { return }
        if (try? keychain.saveRcloneConfig(updated)) != nil {
            lastSyncedConfigRevision = currentRev
        }
        #endif
    }

    private func applyConfig(_ content: String, persistToKeychain: Bool) async throws {
        let parsed = RcloneConfigParser.parseRemotes(from: content)
        guard !parsed.isEmpty else {
            throw AppError.noRemotesFound
        }

        try await setEngineConfig(content)

        if persistToKeychain {
            try keychain.saveRcloneConfig(content)
        }

        #if canImport(Librclone)
        if let engine {
            lastSyncedConfigRevision = engine.configRevision()
        }
        #endif

        self.directoryCache.removeAll()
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
                throw AppError.rpcFailed(L10n.t("Empty RPC response.", "RPC 応答が空でした。"))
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
            let (boundAddr, token) = try await Task.detached(priority: .userInitiated) { () throws -> (String, String) in
                try engine.startServer(remoteSpec, addr: "127.0.0.1:0")
                return (engine.serverAddr(), engine.serverToken())
            }.value

            guard !boundAddr.isEmpty, !token.isEmpty else {
                throw AppError.serverStartFailed(L10n.t("Failed to initialize local server.", "ローカルサーバーの初期化に失敗しました。"))
            }
            self.serverAddress = boundAddr
            self.serverToken = token
            self.serverState = .running(boundAddr)
            self.lastErrorMessage = nil
            syncRefreshedConfigIfNeeded()
        } catch {
            self.serverAddress = ""
            self.serverToken = ""
            self.serverState = .error(error.localizedDescription)
            self.lastErrorMessage = error.localizedDescription
        }
        #else
        serverState = .error(AppError.engineUnavailable.localizedDescription)
        #endif
    }

    private func isLocalServerHealthy() async -> Bool {
        guard !serverAddress.isEmpty, !serverToken.isEmpty,
              let url = URL(string: "http://\(serverAddress)/health/\(serverToken)") else {
            return false
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2.0
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (_, response) = try await ephemeralSession.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }
}
