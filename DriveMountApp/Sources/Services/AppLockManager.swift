import Foundation
import LocalAuthentication
import SwiftUI

@MainActor
final class AppLockManager: ObservableObject {
    @Published private(set) var isLocked: Bool = false
    @Published private(set) var isPrivacyShieldVisible: Bool = false
    @Published private(set) var isAuthenticating: Bool = false
    @Published var authErrorMessage: String?

    private let prefs: SecurityPreferences
    /// Prevents infinite Face ID re-prompt loops when the user cancels auth
    /// (canceling LAContext transitions scenePhase .inactive -> .active).
    private var suppressAutoPromptUntilBackground: Bool = false
    private var backgroundedAt: Date?

    init(prefs: SecurityPreferences? = nil) {
        let resolved = prefs ?? .shared
        self.prefs = resolved
        self.isLocked = resolved.appLockEnabled
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isPrivacyShieldVisible = false
            if prefs.appLockEnabled, !isLocked, let bgTime = backgroundedAt {
                let elapsed = Date().timeIntervalSince(bgTime)
                if elapsed >= Double(prefs.lockGracePeriodSeconds) {
                    isLocked = true
                }
            }
            backgroundedAt = nil
            if isLocked && !isAuthenticating && !suppressAutoPromptUntilBackground {
                Task { await authenticate(userInitiated: false) }
            }
        case .inactive:
            // Immediately cover sensitive decrypted content before iOS captures
            // the app-switcher snapshot.
            isPrivacyShieldVisible = true
        case .background:
            isPrivacyShieldVisible = true
            suppressAutoPromptUntilBackground = false
            backgroundedAt = Date()
            if prefs.appLockEnabled && prefs.lockGracePeriodSeconds == 0 {
                isLocked = true
            }
        @unknown default:
            break
        }
    }

    func updateLockSetting(enabled: Bool) async -> Bool {
        if !enabled {
            prefs.appLockEnabled = false
            isLocked = false
            authErrorMessage = nil
            return true
        }

        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authErrorMessage = error?.localizedDescription ?? "このデバイスでは生体認証またはパスコードが利用できません。"
            return false
        }

        prefs.appLockEnabled = true
        authErrorMessage = nil
        return true
    }

    func authenticate(userInitiated: Bool = true) async {
        guard isLocked, !isAuthenticating else { return }
        if userInitiated {
            suppressAutoPromptUntilBackground = false
        }
        isAuthenticating = true
        authErrorMessage = nil
        defer { isAuthenticating = false }

        let context = LAContext()
        context.localizedCancelTitle = "キャンセル"

        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            suppressAutoPromptUntilBackground = true
            authErrorMessage = error?.localizedDescription ?? "認証を開始できませんでした。"
            return
        }

        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "暗号化ドライブのロックを解除します"
            )
            if success {
                isLocked = false
                suppressAutoPromptUntilBackground = false
                authErrorMessage = nil
            } else {
                suppressAutoPromptUntilBackground = true
            }
        } catch {
            suppressAutoPromptUntilBackground = true
            authErrorMessage = "認証に失敗しました。「ロックを解除」からもう一度お試しください。"
        }
    }
}
