import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var audioPlayer: AudioPlayerManager
    @State private var selectedTab: AppTab = .files

    enum AppTab: Hashable {
        case files
        case settings
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                NavigationStack {
                    FileBrowserView(currentPath: "", title: bridge.selectedRemote?.name ?? "DriveMount")
                }
                .tabItem {
                    Label("ファイル", systemImage: "folder.fill")
                }
                .tag(AppTab.files)

                NavigationStack {
                    SettingsView()
                }
                .tabItem {
                    Label("設定", systemImage: "gearshape.fill")
                }
                .tag(AppTab.settings)
            }

            if audioPlayer.currentTrack != nil {
                MiniAudioPlayerBar()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 58)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: audioPlayer.currentTrack != nil)
        .sheet(isPresented: $audioPlayer.isShowingFullPlayer) {
            AudioPlayerSheet()
                .environmentObject(audioPlayer)
        }
        .onChange(of: bridge.hasConfig) { hasConfig in
            if !hasConfig {
                selectedTab = .settings
            }
        }
    }
}
