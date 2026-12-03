import SwiftUI

@main
struct DriveMountApp: App {
    @StateObject private var bridge = RcloneBridgeService()
    @StateObject private var audioPlayer = AudioPlayerManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(bridge)
                .environmentObject(audioPlayer)
                .task {
                    await bridge.bootstrap()
                }
                .onChange(of: scenePhase) { newPhase in
                    switch newPhase {
                    case .active:
                        Task {
                            await bridge.handleSceneDidBecomeActive()
                        }
                    case .background:
                        // Clear ephemeral preview cache when leaving the app,
                        // while keeping the audio session & loopback server alive if playing.
                        TempCacheManager.shared.purgeAll()
                    case .inactive:
                        break
                    @unknown default:
                        break
                    }
                }
        }
    }
}
