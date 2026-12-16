import CryptoKit
import Foundation

struct OfflineVaultEntry: Identifiable, Codable, Hashable {
    let remoteName: String
    let path: String
    let name: String
    let size: Int64
    let localFileName: String
    let savedAt: Date
    let expiresAt: Date?

    var id: String { "\(remoteName)|\(path)" }

    var isExpired: Bool {
        guard let expiresAt else { return false }
        return Date() >= expiresAt
    }
}

/// Hardware-backed AES-256-GCM encrypted offline cache (Offline Vault).
/// Re-encrypts downloaded files with a Keychain-stored 256-bit key, marks them
/// excluded from iCloud backup, and enforces automatic TTL expiration.
@MainActor
final class OfflineVaultManager: ObservableObject {
    static let shared = OfflineVaultManager()

    static let maxOfflineFileBytes: Int64 = 200 * 1024 * 1024 // 200 MB per file

    private let keyAccount = "offline_vault_master_key_v1"
    private let indexAccount = "offline_vault_index_v1"
    private let ttlDefaultsKey = "vault.defaultTTLHours"

    private let vaultDirectory: URL
    private let ephemeralSession: URLSession

    @Published private(set) var entries: [OfflineVaultEntry] = []
    @Published var defaultTTLHours: Int {
        didSet { UserDefaults.standard.set(defaultTTLHours, forKey: ttlDefaultsKey) }
    }

    var totalBytes: Int64 {
        entries.reduce(0) { $0 + max(0, $1.size) }
    }

    var formattedTotalSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.vaultDirectory = appSupport.appendingPathComponent("CryptPlayerOfflineVault", isDirectory: true)
        self.defaultTTLHours = UserDefaults.standard.object(forKey: ttlDefaultsKey) as? Int ?? 168 // 7 days default

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        self.ephemeralSession = URLSession(configuration: config)

        loadIndex()
        purgeExpired()
    }

    func isSavedOffline(remoteName: String, path: String) -> Bool {
        let key = "\(remoteName)|\(path)"
        return entries.contains { $0.id == key && !$0.isExpired }
    }

    func saveOffline(file: RemoteFile, remoteName: String, streamURL: URL) async throws {
        guard !file.isDir else { return }
        if file.size > Self.maxOfflineFileBytes {
            let limitStr = ByteCountFormatter.string(fromByteCount: Self.maxOfflineFileBytes, countStyle: .file)
            throw AppError.previewLoadFailed(L10n.t("File size exceeds the offline vault limit (\(limitStr)).", "オフライン保存の上限（\(limitStr)）を超えています。"))
        }

        var request = URLRequest(url: streamURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (plainData, response) = try await ephemeralSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AppError.previewLoadFailed(L10n.t("Failed to fetch data for offline storage.", "オフライン保存用のデータ取得に失敗しました。"))
        }
        if Int64(plainData.count) > Self.maxOfflineFileBytes {
            throw AppError.previewLoadFailed(L10n.t("File size exceeds the offline vault limit.", "オフライン保存の上限サイズを超えています。"))
        }

        let masterKey = try loadOrCreateMasterKey()
        let dir = vaultDirectory
        let fileName = "\(UUID().uuidString).enc"
        let destURL = dir.appendingPathComponent(fileName)

        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            var dirURL = dir
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try? dirURL.setResourceValues(resourceValues)

            let sealed = try AES.GCM.seal(plainData, using: masterKey)
            guard let combined = sealed.combined else {
                throw AppError.previewLoadFailed(L10n.t("AES-GCM encryption failed.", "AES-GCM 暗号化に失敗しました。"))
            }
            try combined.write(to: destURL, options: [.atomic, .completeFileProtection])
            var fileURL = destURL
            try? fileURL.setResourceValues(resourceValues)
        }.value

        // Remove any older offline copy of the same file
        removeItem(remoteName: remoteName, path: file.path)

        let now = Date()
        let expiry: Date? = defaultTTLHours > 0 ? now.addingTimeInterval(TimeInterval(defaultTTLHours * 3600)) : nil
        let entry = OfflineVaultEntry(
            remoteName: remoteName,
            path: file.path,
            name: file.name,
            size: Int64(plainData.count),
            localFileName: fileName,
            savedAt: now,
            expiresAt: expiry
        )
        entries.insert(entry, at: 0)
        saveIndex()
    }

    func decryptData(remoteName: String, path: String) async throws -> Data? {
        let key = "\(remoteName)|\(path)"
        guard let entry = entries.first(where: { $0.id == key }) else { return nil }
        if entry.isExpired {
            removeItem(remoteName: remoteName, path: path)
            return nil
        }

        let fileURL = vaultDirectory.appendingPathComponent(entry.localFileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            removeItem(remoteName: remoteName, path: path)
            return nil
        }

        let masterKey = try loadOrCreateMasterKey()
        return try await Task.detached(priority: .userInitiated) {
            let combined = try Data(contentsOf: fileURL)
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(sealedBox, using: masterKey)
        }.value
    }

    func removeItem(remoteName: String, path: String) {
        let key = "\(remoteName)|\(path)"
        let matching = entries.filter { $0.id == key }
        for item in matching {
            let url = vaultDirectory.appendingPathComponent(item.localFileName)
            try? FileManager.default.removeItem(at: url)
        }
        entries.removeAll { $0.id == key }
        saveIndex()
    }

    func purgeExpired() {
        let expired = entries.filter { $0.isExpired }
        guard !expired.isEmpty else { return }
        for item in expired {
            let url = vaultDirectory.appendingPathComponent(item.localFileName)
            try? FileManager.default.removeItem(at: url)
        }
        entries.removeAll { $0.isExpired }
        saveIndex()
    }

    func wipeAll() {
        entries = []
        try? FileManager.default.removeItem(at: vaultDirectory)
        KeychainManager.shared.deleteSecureData(account: indexAccount)
        KeychainManager.shared.deleteSecureData(account: keyAccount)
    }

    // MARK: - Private

    private func loadOrCreateMasterKey() throws -> SymmetricKey {
        if let existing = try KeychainManager.shared.loadSecureData(account: keyAccount), existing.count == 32 {
            return SymmetricKey(data: existing)
        }
        let newKey = SymmetricKey(size: .bits256)
        let rawData = newKey.withUnsafeBytes { Data($0) }
        try KeychainManager.shared.saveSecureData(rawData, account: keyAccount)
        return newKey
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? KeychainManager.shared.saveSecureData(data, account: indexAccount)
    }

    private func loadIndex() {
        guard let data = try? KeychainManager.shared.loadSecureData(account: indexAccount),
              let decoded = try? JSONDecoder().decode([OfflineVaultEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded
    }
}
