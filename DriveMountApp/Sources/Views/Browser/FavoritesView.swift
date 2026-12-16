import SwiftUI

struct FavoritesView: View {
    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var audioPlayer: AudioPlayerManager
    @EnvironmentObject private var securityPrefs: SecurityPreferences
    @EnvironmentObject private var stateStore: SecureStateStore
    @Environment(\.appLanguage) private var lang

    @State private var activeVideoItem: VideoPlaybackItem?
    @State private var activePreviewFile: RemoteFile?
    @State private var errorMessage: String?

    private var currentRemoteFavorites: [FavoriteEntry] {
        guard let remoteName = bridge.selectedRemote?.name else { return [] }
        return stateStore.favorites(for: remoteName)
    }

    var body: some View {
        ZStack {
            AmbientBackground()

            if !bridge.hasConfig {
                emptyCard(
                    icon: "lock.shield.fill",
                    title: lang.t("rclone.conf Not Configured", "rclone.conf が未設定です"),
                    subtitle: lang.t("Import your configuration from the Settings tab to quickly access favorite folders and files.", "「設定」タブから接続設定を行うと、お気に入りのフォルダやファイルにすぐアクセスできます。")
                )
            } else if currentRemoteFavorites.isEmpty {
                emptyCard(
                    icon: "star",
                    title: lang.t("No Favorites Yet", "お気に入りはまだありません"),
                    subtitle: lang.t("Long-press any file or folder and choose \"Add to Favorites\" to save it encrypted in Keychain.", "ファイルやフォルダを長押しして「お気に入りに追加」すると、Keychain に暗号化保存されます。")
                )
            } else {
                List {
                    Section {
                        ForEach(currentRemoteFavorites) { entry in
                            let file = entry.toRemoteFile()
                            let progress = stateStore.playbackProgress(remoteName: entry.remoteName, path: entry.path)?.fraction
                            if entry.isDir {
                                NavigationLink {
                                    FileBrowserView(currentPath: entry.path, title: entry.name)
                                } label: {
                                    FileRowView(file: file, isFavorite: true, showParentPath: true)
                                }
                            } else {
                                Button {
                                    handleFileTap(entry: entry, file: file)
                                } label: {
                                    FileRowView(file: file, isFavorite: true, resumeFraction: progress, showParentPath: true)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                stateStore.removeFavorite(currentRemoteFavorites[idx])
                            }
                        }
                    } header: {
                        if let remote = bridge.selectedRemote {
                            Text(lang.t("\(remote.name) • \(currentRemoteFavorites.count) items (Keychain Encrypted)", "\(remote.name) • \(currentRemoteFavorites.count) 件（Keychain 暗号化保護）"))
                                .font(.caption.weight(.medium))
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .safeAreaInset(edge: .bottom) {
                    if audioPlayer.currentTrack != nil {
                        Color.clear.frame(height: 76)
                    }
                }
            }
        }
        .navigationTitle(lang.t("Favorites", "お気に入り"))
        .fullScreenCover(item: $activeVideoItem) { item in
            VideoPlayerView(item: item)
                .environmentObject(bridge)
                .environmentObject(securityPrefs)
        }
        .sheet(item: $activePreviewFile) { file in
            FilePreviewView(
                file: file,
                siblingImages: currentRemoteFavorites.map { $0.toRemoteFile() }.filter { $0.mediaKind == .image }
            )
            .environmentObject(bridge)
            .environmentObject(stateStore)
            .environmentObject(securityPrefs)
        }
        .alert(lang.t("Error", "エラー"), isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func handleFileTap(entry: FavoriteEntry, file: RemoteFile) {
        switch file.mediaKind {
        case .folder:
            break
        case .video:
            Task {
                do {
                    _ = try await bridge.ensureStreamURL(for: file)
                    if audioPlayer.isPlaying {
                        audioPlayer.pause()
                    }
                    let videos = currentRemoteFavorites.map { $0.toRemoteFile() }.filter { $0.mediaKind == .video }
                    let idx = videos.firstIndex(of: file) ?? 0
                    activeVideoItem = VideoPlaybackItem(
                        remoteName: entry.remoteName,
                        playlist: videos.isEmpty ? [file] : videos,
                        initialIndex: idx
                    )
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        case .audio:
            if file.requiresVLCFallback {
                Task {
                    do {
                        _ = try await bridge.ensureStreamURL(for: file)
                        if audioPlayer.isPlaying {
                            audioPlayer.pause()
                        }
                        let vlcAudios = currentRemoteFavorites.map { $0.toRemoteFile() }.filter { $0.mediaKind == .audio && $0.requiresVLCFallback }
                        let idx = vlcAudios.firstIndex(of: file) ?? 0
                        activeVideoItem = VideoPlaybackItem(
                            remoteName: entry.remoteName,
                            playlist: vlcAudios.isEmpty ? [file] : vlcAudios,
                            initialIndex: idx
                        )
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } else {
                let audios = currentRemoteFavorites.map { $0.toRemoteFile() }.filter { $0.mediaKind == .audio && !$0.requiresVLCFallback }
                audioPlayer.play(track: file, in: audios.isEmpty ? [file] : audios, bridge: bridge)
            }
        case .image, .pdf, .text, .other:
            activePreviewFile = file
        }
    }

    private func emptyCard(icon: String, title: String, subtitle: String) -> some View {
        GlassCard {
            VStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 42))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(28)
        }
        .padding(24)
    }
}
