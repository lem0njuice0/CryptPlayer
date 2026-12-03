import Combine
import Foundation

@MainActor
final class SecurityPreferences: ObservableObject {
    static let shared = SecurityPreferences()

    private enum Keys {
        static let appLockEnabled = "security.appLockEnabled"
        static let hideLockScreenMetadata = "security.hideLockScreenMetadata"
        static let autoStopServerInBackground = "security.autoStopServerInBackground"
    }

    private let defaults = UserDefaults.standard

    @Published var appLockEnabled: Bool {
        didSet { defaults.set(appLockEnabled, forKey: Keys.appLockEnabled) }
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

    private init() {
        self.appLockEnabled = defaults.object(forKey: Keys.appLockEnabled) as? Bool ?? false
        self.hideLockScreenMetadata = defaults.object(forKey: Keys.hideLockScreenMetadata) as? Bool ?? true
        self.autoStopServerInBackground = defaults.object(forKey: Keys.autoStopServerInBackground) as? Bool ?? true
    }
}
