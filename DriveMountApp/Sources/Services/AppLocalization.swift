import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case en = "en"
    case ja = "ja"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .en: return "English"
        case .ja: return "日本語"
        }
    }

    var locale: Locale {
        Locale(identifier: rawValue)
    }

    @inline(__always)
    func t(_ en: String, _ ja: String) -> String {
        self == .ja ? ja : en
    }
}

/// Thread-safe localization helper for non-View contexts (Models, Services, LocalizedError).
/// Always defaults to English unless the user explicitly switches to Japanese in Settings.
enum L10n {
    static let storageKey = "app.language"

    static var current: AppLanguage {
        let raw = UserDefaults.standard.string(forKey: storageKey)
        return AppLanguage(rawValue: raw ?? "") ?? .en
    }

    @inline(__always)
    static func t(_ en: String, _ ja: String) -> String {
        current.t(en, ja)
    }
}

private struct AppLanguageEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppLanguage = .en
}

extension EnvironmentValues {
    var appLanguage: AppLanguage {
        get { self[AppLanguageEnvironmentKey.self] }
        set { self[AppLanguageEnvironmentKey.self] = newValue }
    }
}
