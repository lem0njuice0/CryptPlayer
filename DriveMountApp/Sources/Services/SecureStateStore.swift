import Foundation
import SwiftUI

enum FileSortField: String, CaseIterable, Codable, Identifiable {
    case name
    case size
    case modTime
    case kind

    var id: String { rawValue }

    var label: String {
        switch self {
        case .name: return L10n.t("Name", "名前")
        case .size: return L10n.t("Size", "サイズ")
        case .modTime: return L10n.t("Date Modified", "更新日時")
        case .kind: return L10n.t("Kind", "種類")
        }
    }
}

enum BrowserViewMode: String, Codable {
    case list
    case grid
}

struct FavoriteEntry: Identifiable, Codable, Hashable {
    let remoteName: String
    let path: String
    let name: String
    let isDir: Bool
    let size: Int64
    let mimeType: String
    let modTime: String
    let addedAt: Date

    var id: String { "\(remoteName)|\(path)" }

    func toRemoteFile() -> RemoteFile {
        RemoteFile(path: path, name: name, size: size, mimeType: mimeType, modTime: modTime, isDir: isDir)
    }
}

struct PlaybackProgress: Codable, Hashable {
    let position: Double
    let duration: Double
    let updatedAt: Date
    var fileName: String? = nil
    var mediaKindRaw: String? = nil

    var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }
}

struct ContinuePlaybackItem: Identifiable, Hashable {
    let remoteName: String
    let path: String
    let file: RemoteFile
    let progress: PlaybackProgress

    var id: String { "\(remoteName)|\(path)" }
}

/// Persists sensitive browsing state (favorites, playback resume positions, sort
/// preferences) encrypted inside iOS Keychain so decrypted filenames and paths
/// are never stored in plaintext UserDefaults or plists.
@MainActor
final class SecureStateStore: ObservableObject {
    static let shared = SecureStateStore()

    private struct PersistedPayload: Codable {
        var favorites: [FavoriteEntry] = []
        var playbackPositions: [String: PlaybackProgress] = [:]
        var sortField: FileSortField = .name
        var sortAscending: Bool = true
        var viewMode: BrowserViewMode = .list
    }

    private let keychainAccount = "encrypted_user_state_v1"
    private let maxPlaybackEntries = 200
    private var saveWorkItem: DispatchWorkItem?

    @Published private(set) var favorites: [FavoriteEntry] = []
    @Published private(set) var playbackPositions: [String: PlaybackProgress] = [:]
    @Published var sortField: FileSortField = .name {
        didSet { scheduleSave() }
    }
    @Published var sortAscending: Bool = true {
        didSet { scheduleSave() }
    }
    @Published var viewMode: BrowserViewMode = .list {
        didSet { scheduleSave() }
    }

    private init() {
        loadFromKeychain()
    }

    // MARK: - Favorites

    func isFavorite(remoteName: String, path: String) -> Bool {
        let key = "\(remoteName)|\(path)"
        return favorites.contains { $0.id == key }
    }

    func toggleFavorite(remoteName: String, file: RemoteFile) {
        let key = "\(remoteName)|\(file.path)"
        if let idx = favorites.firstIndex(where: { $0.id == key }) {
            favorites.remove(at: idx)
        } else {
            let entry = FavoriteEntry(
                remoteName: remoteName,
                path: file.path,
                name: file.name,
                isDir: file.isDir,
                size: file.size,
                mimeType: file.mimeType,
                modTime: file.modTime,
                addedAt: Date()
            )
            favorites.insert(entry, at: 0)
        }
        saveImmediately()
    }

    func removeFavorite(_ entry: FavoriteEntry) {
        favorites.removeAll { $0.id == entry.id }
        saveImmediately()
    }

    func favorites(for remoteName: String) -> [FavoriteEntry] {
        favorites.filter { $0.remoteName == remoteName }
    }

    // MARK: - Playback Resume

    func progressKey(remoteName: String, path: String) -> String {
        "\(remoteName)|\(path)"
    }

    func playbackProgress(remoteName: String, path: String) -> PlaybackProgress? {
        playbackPositions[progressKey(remoteName: remoteName, path: path)]
    }

    func savePlaybackProgress(
        remoteName: String,
        path: String,
        position: Double,
        duration: Double,
        fileName: String? = nil,
        mediaKind: MediaKind? = nil
    ) {
        guard position.isFinite, duration.isFinite, duration > 5 else { return }
        let key = progressKey(remoteName: remoteName, path: path)

        // Reset progress if the user finished >= 95% or is within the last 5 seconds.
        if position >= duration * 0.95 || (duration - position) <= 5.0 {
            if playbackPositions.removeValue(forKey: key) != nil {
                scheduleSave()
            }
            return
        }

        // Ignore very beginning (< 3s) so accidental taps don't pollute resume state.
        guard position >= 3.0 else { return }

        let resolvedName = fileName ?? (path as NSString).lastPathComponent
        playbackPositions[key] = PlaybackProgress(
            position: position,
            duration: duration,
            updatedAt: Date(),
            fileName: resolvedName,
            mediaKindRaw: mediaKind?.rawValue
        )

        if playbackPositions.count > maxPlaybackEntries {
            let sortedKeys = playbackPositions
                .sorted { $0.value.updatedAt < $1.value.updatedAt }
                .prefix(playbackPositions.count - maxPlaybackEntries)
                .map(\.key)
            for oldKey in sortedKeys {
                playbackPositions.removeValue(forKey: oldKey)
            }
        }
        scheduleSave()
    }

    func continueItems(for remoteName: String, limit: Int = 10) -> [ContinuePlaybackItem] {
        let prefix = "\(remoteName)|"
        return playbackPositions
            .filter { $0.key.hasPrefix(prefix) }
            .sorted { $0.value.updatedAt > $1.value.updatedAt }
            .prefix(limit)
            .map { key, progress in
                let path = String(key.dropFirst(prefix.count))
                let name = progress.fileName ?? (path as NSString).lastPathComponent
                let file = RemoteFile(path: path, name: name, size: 0, mimeType: "", modTime: "", isDir: false)
                return ContinuePlaybackItem(remoteName: remoteName, path: path, file: file, progress: progress)
            }
    }

    func clearPlaybackProgress(remoteName: String, path: String) {
        let key = progressKey(remoteName: remoteName, path: path)
        if playbackPositions.removeValue(forKey: key) != nil {
            saveImmediately()
        }
    }

    /// Keeps encrypted favorites and resume positions in sync after a delete.
    func handleItemDeleted(remoteName: String, path: String, isDir: Bool) {
        let prefix = isDir ? "\(path)/" : ""
        favorites.removeAll { entry in
            guard entry.remoteName == remoteName else { return false }
            return entry.path == path || (isDir && entry.path.hasPrefix(prefix))
        }

        let exactKey = progressKey(remoteName: remoteName, path: path)
        let dirKeyPrefix = isDir ? "\(remoteName)|\(path)/" : ""
        playbackPositions = playbackPositions.filter { key, _ in
            key != exactKey && !(isDir && key.hasPrefix(dirKeyPrefix))
        }
        saveImmediately()
    }

    /// Keeps encrypted favorites and resume positions in sync after a rename or move.
    func handleItemMoved(remoteName: String, oldPath: String, newPath: String, isDir: Bool) {
        let oldPrefix = "\(oldPath)/"
        favorites = favorites.map { entry in
            guard entry.remoteName == remoteName else { return entry }
            if entry.path == oldPath {
                let newName = (newPath as NSString).lastPathComponent
                return FavoriteEntry(
                    remoteName: entry.remoteName,
                    path: newPath,
                    name: newName,
                    isDir: entry.isDir,
                    size: entry.size,
                    mimeType: entry.mimeType,
                    modTime: entry.modTime,
                    addedAt: entry.addedAt
                )
            } else if isDir && entry.path.hasPrefix(oldPrefix) {
                let suffix = String(entry.path.dropFirst(oldPrefix.count))
                let updatedPath = "\(newPath)/\(suffix)"
                return FavoriteEntry(
                    remoteName: entry.remoteName,
                    path: updatedPath,
                    name: entry.name,
                    isDir: entry.isDir,
                    size: entry.size,
                    mimeType: entry.mimeType,
                    modTime: entry.modTime,
                    addedAt: entry.addedAt
                )
            }
            return entry
        }

        var updatedPositions: [String: PlaybackProgress] = [:]
        let exactOldKey = progressKey(remoteName: remoteName, path: oldPath)
        let oldDirKeyPrefix = "\(remoteName)|\(oldPath)/"
        for (key, value) in playbackPositions {
            if key == exactOldKey {
                updatedPositions[progressKey(remoteName: remoteName, path: newPath)] = value
            } else if isDir && key.hasPrefix(oldDirKeyPrefix) {
                let suffix = String(key.dropFirst(oldDirKeyPrefix.count))
                updatedPositions[progressKey(remoteName: remoteName, path: "\(newPath)/\(suffix)")] = value
            } else {
                updatedPositions[key] = value
            }
        }
        playbackPositions = updatedPositions
        saveImmediately()
    }

    // MARK: - Sorting Helper

    func sortFiles(_ files: [RemoteFile]) -> [RemoteFile] {
        files.sorted { lhs, rhs in
            if lhs.isDir != rhs.isDir {
                return lhs.isDir && !rhs.isDir
            }
            let ascendingResult: Bool
            switch sortField {
            case .name:
                ascendingResult = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .size:
                if lhs.size == rhs.size {
                    ascendingResult = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                } else {
                    ascendingResult = lhs.size < rhs.size
                }
            case .modTime:
                if lhs.modTime == rhs.modTime {
                    ascendingResult = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                } else {
                    ascendingResult = lhs.modTime < rhs.modTime
                }
            case .kind:
                if lhs.fileExtension == rhs.fileExtension {
                    ascendingResult = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                } else {
                    ascendingResult = lhs.fileExtension < rhs.fileExtension
                }
            }
            return sortAscending ? ascendingResult : !ascendingResult
        }
    }

    // MARK: - Wipe & Persistence

    func wipeAll() {
        saveWorkItem?.cancel()
        favorites = []
        playbackPositions = [:]
        sortField = .name
        sortAscending = true
        viewMode = .list
        KeychainManager.shared.deleteSecureData(account: keychainAccount)
    }

    func flushNow() {
        saveWorkItem?.cancel()
        saveImmediately()
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.saveImmediately()
            }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }

    private func saveImmediately() {
        let payload = PersistedPayload(
            favorites: favorites,
            playbackPositions: playbackPositions,
            sortField: sortField,
            sortAscending: sortAscending,
            viewMode: viewMode
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? KeychainManager.shared.saveSecureData(data, account: keychainAccount)
    }

    private func loadFromKeychain() {
        guard let data = try? KeychainManager.shared.loadSecureData(account: keychainAccount),
              let payload = try? JSONDecoder().decode(PersistedPayload.self, from: data) else {
            return
        }
        self.favorites = payload.favorites
        self.playbackPositions = payload.playbackPositions
        self.sortField = payload.sortField
        self.sortAscending = payload.sortAscending
        self.viewMode = payload.viewMode
    }
}
