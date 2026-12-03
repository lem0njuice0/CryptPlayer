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

    init(prefs: SecurityPreferences? = nil) {
        let resolved = prefs ?? .shared
        self.prefs = resolved
        self.isLocked = resolved.appLockEnabled
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isPrivacyShieldVisible = false
            if isLocked && !isAuthenticating {
                Task { await authenticate() }
            }
        case .inactive:
            // Immediately cover sensitive decrypted content before iOS captures
            // the app-switcher snapshot.
            isPrivacyShieldVisible = true
        case .background:
            isPrivacyShieldVisible = true
            if prefs.appLockEnabled {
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

    func authenticate() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        authErrorMessage = nil
        defer { isAuthenticating = false }

        let context = LAContext()
        context.localizedCancelTitle = "キャンセル"

        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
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
                authErrorMessage = nil
            }
        } catch {
            authErrorMessage = "認証に失敗しました。もう一度お試しください。"
        }
    }
}
