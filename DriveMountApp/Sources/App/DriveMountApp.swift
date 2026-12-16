import SwiftUI

@main
struct DriveMountApp: App {
    @StateObject private var bridge = RcloneBridgeService()
    @StateObject private var audioPlayer = AudioPlayerManager()
    @StateObject private var lockManager = AppLockManager()
    @StateObject private var securityPrefs = SecurityPreferences.shared
    @StateObject private var stateStore = SecureStateStore.shared
    @StateObject private var networkMonitor = NetworkMonitor.shared
    @StateObject private var offlineVault = OfflineVaultManager.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()
                    .environmentObject(bridge)
                    .environmentObject(audioPlayer)
                    .environmentObject(lockManager)
                    .environmentObject(securityPrefs)
                    .environmentObject(stateStore)
                    .environmentObject(networkMonitor)
                    .environmentObject(offlineVault)
                    .environment(\.appLanguage, securityPrefs.appLanguage)
                    .environment(\.locale, securityPrefs.appLanguage.locale)
                    .blur(radius: (lockManager.isLocked || lockManager.isPrivacyShieldVisible) ? 20 : 0)
                    .allowsHitTesting(!lockManager.isLocked && !lockManager.isPrivacyShieldVisible)

                if lockManager.isLocked || lockManager.isPrivacyShieldVisible {
                    PrivacyLockOverlayView(
                        isLocked: lockManager.isLocked,
                        isAuthenticating: lockManager.isAuthenticating,
                        errorMessage: lockManager.authErrorMessage,
                        lang: securityPrefs.appLanguage,
                        onUnlock: {
                            Task { await lockManager.authenticate() }
                        }
                    )
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: lockManager.isLocked)
            .animation(.easeInOut(duration: 0.15), value: lockManager.isPrivacyShieldVisible)
            .task {
                bridge.applyPrefetchPolicy(saveData: networkMonitor.shouldSaveData)
                await bridge.bootstrap()
                if lockManager.isLocked {
                    await lockManager.authenticate()
                }
            }
            .onChange(of: networkMonitor.isCellularOrConstrained) { _ in
                bridge.applyPrefetchPolicy(saveData: networkMonitor.shouldSaveData)
            }
            .onChange(of: securityPrefs.cellularDataSaverEnabled) { _ in
                bridge.applyPrefetchPolicy(saveData: networkMonitor.shouldSaveData)
            }
            .onChange(of: scenePhase) { newPhase in
                lockManager.handleScenePhaseChange(newPhase)

                switch newPhase {
                case .active:
                    Task {
                        await bridge.handleSceneDidBecomeActive()
                    }
                case .background:
                    bridge.handleSceneDidEnterBackground(isAudioActive: audioPlayer.isPlaying)
                case .inactive:
                    break
                @unknown default:
                    break
                }
            }
        }
    }
}

private struct PrivacyLockOverlayView: View {
    let isLocked: Bool
    let isAuthenticating: Bool
    let errorMessage: String?
    let lang: AppLanguage
    let onUnlock: () -> Void

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.blue)

                Text("CryptPlayer")
                    .font(.title2.weight(.bold))

                if isLocked {
                    Text(lang.t("Locked to protect your encrypted files", "機密ファイルを保護するためロックされています"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    Button {
                        onUnlock()
                    } label: {
                        if isAuthenticating {
                            ProgressView()
                                .frame(minWidth: 160)
                        } else {
                            Label(lang.t("Unlock", "ロックを解除"), systemImage: "faceid")
                                .frame(minWidth: 160)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isAuthenticating)
                }
            }
            .padding(32)
        }
    }
}
