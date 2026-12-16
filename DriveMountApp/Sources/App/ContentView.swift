import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var audioPlayer: AudioPlayerManager
    @EnvironmentObject private var stateStore: SecureStateStore
    @Environment(\.appLanguage) private var lang
    @State private var selectedTab: AppTab = .files

    enum AppTab: Hashable {
        case files
        case favorites
        case settings
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                NavigationStack {
                    FileBrowserView(currentPath: "", title: bridge.selectedRemote?.name ?? "CryptPlayer")
                }
                .tabItem {
                    Label(lang.t("Files", "ファイル"), systemImage: "folder.fill")
                }
                .tag(AppTab.files)

                NavigationStack {
                    FavoritesView()
                }
                .tabItem {
                    Label(lang.t("Favorites", "お気に入り"), systemImage: "star.fill")
                }
                .tag(AppTab.favorites)

                NavigationStack {
                    SettingsView()
                }
                .tabItem {
                    Label(lang.t("Settings", "設定"), systemImage: "gearshape.fill")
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
                .environmentObject(bridge)
                .environmentObject(stateStore)
        }
        .onChange(of: bridge.hasConfig) { hasConfig in
            if !hasConfig {
                selectedTab = .settings
            }
        }
    }
}
