import SwiftUI

struct FileBrowserView: View {
    let currentPath: String
    let title: String

    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var audioPlayer: AudioPlayerManager
    @EnvironmentObject private var securityPrefs: SecurityPreferences
    @Environment(\.dismiss) private var dismiss

    @State private var files: [RemoteFile] = []
    @State private var searchText: String = ""
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

    @State private var activeVideoItem: VideoPlaybackItem?
    @State private var activePreviewFile: RemoteFile?

    private var filteredFiles: [RemoteFile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return files }
        return files.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        ZStack {
            AmbientBackground()

            if !bridge.hasConfig {
                unconfiguredStateView
            } else if isLoading && files.isEmpty {
                VStack(spacing: 14) {
                    ProgressView()
                        .scaleEffect(1.2)
                    Text("復号して読み込み中...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if let errorMessage, files.isEmpty {
                errorStateView(message: errorMessage)
            } else if filteredFiles.isEmpty {
                emptyStateView
            } else {
                List {
                    Section {
                        ForEach(filteredFiles) { file in
                            if file.isDir {
                                NavigationLink {
                                    FileBrowserView(currentPath: file.path, title: file.name)
                                } label: {
                                    FileRowView(file: file)
                                }
                            } else {
                                Button {
                                    handleFileTap(file)
                                } label: {
                                    FileRowView(file: file)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } header: {
                        if currentPath.isEmpty, let remote = bridge.selectedRemote {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(bridge.serverState.isRunning ? Color.green : Color.orange)
                                    .frame(width: 8, height: 8)
                                Text("\(remote.name) (\(remote.displayBadge)) • \(filteredFiles.count) 件")
                            }
                            .font(.caption.weight(.medium))
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .refreshable {
                    await loadDirectory(forceRefresh: true)
                }
                .safeAreaInset(edge: .bottom) {
                    if audioPlayer.currentTrack != nil {
                        Color.clear.frame(height: 76)
                    }
                }
            }
        }
        .navigationTitle(currentPath.isEmpty ? (bridge.selectedRemote?.name ?? title) : title)
        .navigationBarTitleDisplayMode(currentPath.isEmpty ? .large : .inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "ファイル名で検索")
        .toolbar {
            if currentPath.isEmpty && bridge.remotes.count > 1 {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        ForEach(bridge.remotes) { remote in
                            Button {
                                Task {
                                    await bridge.selectRemote(remote)
                                    await loadDirectory()
                                }
                            } label: {
                                HStack {
                                    Text("\(remote.name) (\(remote.displayBadge))")
                                    if bridge.selectedRemote == remote {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("リモート切替", systemImage: "externaldrive.connected.to.line.below")
                    }
                }
            }
        }
        .onChange(of: bridge.selectedRemote?.name) { _ in
            if !currentPath.isEmpty {
                dismiss()
            }
        }
        .task(id: "\(bridge.selectedRemote?.name ?? "")|\(currentPath)") {
            guard bridge.hasConfig else { return }
            await loadDirectory(forceRefresh: false)
        }
        .fullScreenCover(item: $activeVideoItem) { item in
            VideoPlayerView(item: item)
                .environmentObject(bridge)
                .environmentObject(securityPrefs)
        }
        .sheet(item: $activePreviewFile) { file in
            FilePreviewView(file: file)
                .environmentObject(bridge)
        }
        .alert("エラー", isPresented: Binding(
            get: { errorMessage != nil && !files.isEmpty },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func loadDirectory(forceRefresh: Bool = false) async {
        guard bridge.hasConfig else { return }
        isLoading = true
        errorMessage = nil
        do {
            let items = try await bridge.listDirectory(path: currentPath, forceRefresh: forceRefresh)
            self.files = items
        } catch {
            self.errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func handleFileTap(_ file: RemoteFile) {
        switch file.mediaKind {
        case .folder:
            break
        case .video:
            Task {
                do {
                    let url = try await bridge.ensureStreamURL(for: file)
                    // Pause audio player if a video is starting
                    if audioPlayer.isPlaying {
                        audioPlayer.togglePlayPause()
                    }
                    activeVideoItem = VideoPlaybackItem(file: file, streamURL: url)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        case .audio:
            audioPlayer.play(track: file, in: filteredFiles, bridge: bridge)
        case .image, .pdf, .text, .other:
            activePreviewFile = file
        }
    }

    private var unconfiguredStateView: some View {
        GlassCard {
            VStack(spacing: 16) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(.blue)

                Text("rclone.conf が未設定です")
                    .font(.title3.weight(.semibold))

                Text("「設定」タブから rclone.conf を貼り付けるかインポートすると、Google Drive 上の crypt 暗号化ファイルを直接復号して閲覧・再生できます。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(28)
        }
        .padding(24)
    }

    private var emptyStateView: some View {
        GlassCard {
            VStack(spacing: 12) {
                Image(systemName: searchText.isEmpty ? "folder" : "magnifyingglass")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)

                Text(searchText.isEmpty ? "ファイルがありません" : "一致するファイルがありません")
                    .font(.headline)

                if searchText.isEmpty {
                    Button("再読み込み") {
                        Task { await loadDirectory(forceRefresh: true) }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(28)
        }
        .padding(24)
    }

    private func errorStateView(message: String) -> some View {
        GlassCard {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)

                Text("読み込みに失敗しました")
                    .font(.headline)

                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    Task {
                        await bridge.handleSceneDidBecomeActive()
                        await loadDirectory(forceRefresh: true)
                    }
                } label: {
                    Label("再試行", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(28)
        }
        .padding(24)
    }
}
