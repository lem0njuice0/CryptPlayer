import Combine
import Foundation

@MainActor
final class SecurityPreferences: ObservableObject {
    static let shared = SecurityPreferences()

    private enum Keys {
        static let appLanguage = L10n.storageKey
        static let appLockEnabled = "security.appLockEnabled"
        static let lockGracePeriodSeconds = "security.lockGracePeriodSeconds"
        static let hideLockScreenMetadata = "security.hideLockScreenMetadata"
        static let autoStopServerInBackground = "security.autoStopServerInBackground"
        static let cellularDataSaverEnabled = "security.cellularDataSaverEnabled"
        static let allowFileMutations = "security.allowFileMutations"
    }

    private let defaults = UserDefaults.standard

    /// UI display language. Defaults to English (.en); can be switched to Japanese (.ja) in Settings.
    @Published var appLanguage: AppLanguage {
        didSet { defaults.set(appLanguage.rawValue, forKey: Keys.appLanguage) }
    }

    @Published var appLockEnabled: Bool {
        didSet { defaults.set(appLockEnabled, forKey: Keys.appLockEnabled) }
    }

    /// Grace period in seconds before re-locking after entering background (0 = immediate, 60 = 1m, 300 = 5m).
    @Published var lockGracePeriodSeconds: Int {
        didSet { defaults.set(lockGracePeriodSeconds, forKey: Keys.lockGracePeriodSeconds) }
    }

    /// When true, replaces real decrypted filenames on iOS Lock Screen / Control Center
    /// with a generic label so sensitive titles are never exposed.
    @Published var hideLockScreenMetadata: Bool {
        didSet { defaults.set(hideLockScreenMetadata, forKey: Keys.hideLockScreenMetadata) }
    }

    /// When true, stops the local loopback HTTP server and releases streaming buffers
    /// when entering background while no audio/video playback is active.
    @Published var autoStopServerInBackground: Bool {
        didSet { defaults.set(autoStopServerInBackground, forKey: Keys.autoStopServerInBackground) }
    }

    /// Smart data & power saver: on cellular/Low Data Mode, skips auto-loading grid
    /// thumbnails and reduces streaming prefetch depth from 2 chunks to 1 chunk.
    @Published var cellularDataSaverEnabled: Bool {
        didSet { defaults.set(cellularDataSaverEnabled, forKey: Keys.cellularDataSaverEnabled) }
    }

    /// Advanced setting (OFF by default) to protect encrypted backup files from
    /// accidental uploads, edits, renames, moves, or deletions.
    @Published var allowFileMutations: Bool {
        didSet { defaults.set(allowFileMutations, forKey: Keys.allowFileMutations) }
    }

    private init() {
        self.appLanguage = AppLanguage(rawValue: defaults.string(forKey: Keys.appLanguage) ?? "") ?? .en
        self.appLockEnabled = defaults.object(forKey: Keys.appLockEnabled) as? Bool ?? false
        self.lockGracePeriodSeconds = defaults.object(forKey: Keys.lockGracePeriodSeconds) as? Int ?? 0
        self.hideLockScreenMetadata = defaults.object(forKey: Keys.hideLockScreenMetadata) as? Bool ?? true
        self.autoStopServerInBackground = defaults.object(forKey: Keys.autoStopServerInBackground) as? Bool ?? true
        self.cellularDataSaverEnabled = defaults.object(forKey: Keys.cellularDataSaverEnabled) as? Bool ?? true
        self.allowFileMutations = defaults.object(forKey: Keys.allowFileMutations) as? Bool ?? false
    }
}
