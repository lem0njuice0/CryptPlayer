import SwiftUI
import UniformTypeIdentifiers

struct FileBrowserView: View {
    let currentPath: String
    let title: String

    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var audioPlayer: AudioPlayerManager
    @EnvironmentObject private var securityPrefs: SecurityPreferences
    @EnvironmentObject private var stateStore: SecureStateStore
    @EnvironmentObject private var offlineVault: OfflineVaultManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var lang

    @State private var files: [RemoteFile] = []
    @State private var searchText: String = ""
    @State private var isRecursiveSearchActive: Bool = false
    @State private var recursiveResults: [RemoteFile] = []
    @State private var isSearchingRecursively: Bool = false

    @State private var isLoading: Bool = false
    @State private var operationStatusText: String?
    @State private var errorMessage: String?

    @State private var activeVideoItem: VideoPlaybackItem?
    @State private var activePreviewFile: RemoteFile?
    @State private var detailTargetFile: RemoteFile?

    // File management dialogs
    @State private var isShowingUploadPicker: Bool = false
    @State private var isShowingNewFolderAlert: Bool = false
    @State private var newFolderName: String = ""

    @State private var renameTarget: RemoteFile?
    @State private var renameText: String = ""

    @State private var moveTarget: RemoteFile?
    @State private var moveDestinationPath: String = ""

    @State private var deleteTarget: RemoteFile?

    private var remoteName: String {
        bridge.selectedRemote?.name ?? ""
    }

    private var displayedFiles: [RemoteFile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let source: [RemoteFile]
        if isRecursiveSearchActive && !query.isEmpty {
            source = recursiveResults
        } else if !query.isEmpty {
            source = files.filter { $0.name.localizedCaseInsensitiveContains(query) }
        } else {
            source = files
        }
        return stateStore.sortFiles(source)
    }

    private let gridColumns = [
        GridItem(.adaptive(minimum: 112, maximum: 170), spacing: 12)
    ]

    var body: some View {
        ZStack(alignment: .top) {
            AmbientBackground()

            if !bridge.hasConfig {
                unconfiguredStateView
            } else if (isLoading && files.isEmpty) || isSearchingRecursively {
                VStack(spacing: 14) {
                    ProgressView()
                        .scaleEffect(1.2)
                    Text(isSearchingRecursively ? lang.t("Searching subfolders...", "サブフォルダを含めて検索中...") : lang.t("Decrypting and loading...", "復号して読み込み中..."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, files.isEmpty {
                errorStateView(message: errorMessage)
            } else if displayedFiles.isEmpty {
                emptyStateView
            } else {
                if stateStore.viewMode == .grid {
                    gridContentView
                } else {
                    listContentView
                }
            }

            if let operationStatusText {
                HStack(spacing: 10) {
                    ProgressView()
                        .scaleEffect(0.85)
                    Text(operationStatusText)
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .navigationTitle(currentPath.isEmpty ? (bridge.selectedRemote?.name ?? title) : title)
        .navigationBarTitleDisplayMode(currentPath.isEmpty ? .large : .inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: lang.t("Search by filename", "ファイル名で検索"))
        .onChange(of: searchText) { newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isRecursiveSearchActive = false
                recursiveResults = []
            }
        }
        .onSubmit(of: .search) {
            if isRecursiveSearchActive {
                Task { await runRecursiveSearch() }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if bridge.hasConfig {
                    // Add / Upload menu (only enabled when advanced file mutations are ON)
                    if securityPrefs.allowFileMutations {
                        Menu {
                            Button {
                                isShowingUploadPicker = true
                            } label: {
                                Label(lang.t("Upload Files", "ファイルをアップロード"), systemImage: "arrow.up.doc")
                            }

                            Button {
                                newFolderName = ""
                                isShowingNewFolderAlert = true
                            } label: {
                                Label(lang.t("New Folder", "新規フォルダを作成"), systemImage: "folder.badge.plus")
                            }
                        } label: {
                            Image(systemName: "plus")
                        }
                    }

                    // View & Sort menu
                    Menu {
                        Section(lang.t("View", "表示切替")) {
                            Button {
                                stateStore.viewMode = stateStore.viewMode == .list ? .grid : .list
                            } label: {
                                Label(
                                    stateStore.viewMode == .list ? lang.t("Switch to Grid View", "グリッド表示に切替") : lang.t("Switch to List View", "リスト表示に切替"),
                                    systemImage: stateStore.viewMode == .list ? "square.grid.2x2" : "list.bullet"
                                )
                            }
                        }

                        Section(lang.t("Sort By", "並び替え")) {
                            ForEach(FileSortField.allCases) { field in
                                Button {
                                    if stateStore.sortField == field {
                                        stateStore.sortAscending.toggle()
                                    } else {
                                        stateStore.sortField = field
                                        stateStore.sortAscending = true
                                    }
                                } label: {
                                    HStack {
                                        Text(field.label)
                                        if stateStore.sortField == field {
                                            Image(systemName: stateStore.sortAscending ? "arrow.up" : "arrow.down")
                                        }
                                    }
                                }
                            }
                        }

                        if currentPath.isEmpty && bridge.remotes.count > 1 {
                            Section(lang.t("Switch Remote", "リモート切替")) {
                                ForEach(bridge.remotes) { remote in
                                    Button {
                                        Task {
                                            await bridge.selectRemote(remote)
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
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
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
        .fileImporter(
            isPresented: $isShowingUploadPicker,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleUploadSelection(result)
        }
        .alert(lang.t("New Folder", "新規フォルダ作成"), isPresented: $isShowingNewFolderAlert) {
            TextField(lang.t("Folder name", "フォルダ名"), text: $newFolderName)
                .autocorrectionDisabled(true)
            Button(lang.t("Create", "作成")) {
                let name = newFolderName
                Task { await createNewFolder(named: name) }
            }
            Button(lang.t("Cancel", "キャンセル"), role: .cancel) {}
        } message: {
            Text(lang.t("Create a new encrypted folder in the current directory.", "現在のフォルダ内に暗号化フォルダを作成します。"))
        }
        .alert(lang.t("Rename", "名前の変更"), isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField(lang.t("New name", "新しい名前"), text: $renameText)
                .autocorrectionDisabled(true)
            Button(lang.t("Rename", "変更")) {
                if let target = renameTarget {
                    let newName = renameText
                    renameTarget = nil
                    Task { await performRename(target, newName: newName) }
                }
            }
            Button(lang.t("Cancel", "キャンセル"), role: .cancel) { renameTarget = nil }
        }
        .alert(lang.t("Destination Path", "移動先パス"), isPresented: Binding(
            get: { moveTarget != nil },
            set: { if !$0 { moveTarget = nil } }
        )) {
            TextField(lang.t("e.g. Archive/2026", "例: Archive/2026"), text: $moveDestinationPath)
                .autocorrectionDisabled(true)
            Button(lang.t("Move", "移動")) {
                if let target = moveTarget {
                    let destDir = moveDestinationPath
                    moveTarget = nil
                    Task { await performMove(target, toDirectory: destDir) }
                }
            }
            Button(lang.t("Cancel", "キャンセル"), role: .cancel) { moveTarget = nil }
        } message: {
            Text(lang.t("Enter the relative destination folder path (leave blank to move to root).", "移動先フォルダの相対パスを入力してください（ルートへ移動する場合は空欄）。"))
        }
        .confirmationDialog(
            lang.t("Delete \"\(deleteTarget?.name ?? "")\"?", "「\(deleteTarget?.name ?? "")」を削除しますか？"),
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(lang.t("Delete Permanently", "完全に削除"), role: .destructive) {
                if let target = deleteTarget {
                    deleteTarget = nil
                    Task { await performDelete(target) }
                }
            }
            Button(lang.t("Cancel", "キャンセル"), role: .cancel) { deleteTarget = nil }
        } message: {
            if deleteTarget?.isDir == true {
                Text(lang.t("All files inside this folder will also be permanently deleted.", "フォルダ内のすべてのファイルも完全に削除されます。"))
            } else {
                Text(lang.t("The encrypted file on the remote will be permanently deleted.", "リモート上の暗号化ファイルが削除されます。"))
            }
        }
        .fullScreenCover(item: $activeVideoItem) { item in
            VideoPlayerView(item: item)
                .environmentObject(bridge)
                .environmentObject(securityPrefs)
        }
        .sheet(item: $activePreviewFile) { file in
            FilePreviewView(
                file: file,
                siblingImages: displayedFiles.filter { $0.mediaKind == .image },
                onDidModifyFile: {
                    Task { await loadDirectory(forceRefresh: true) }
                }
            )
            .environmentObject(bridge)
            .environmentObject(stateStore)
            .environmentObject(securityPrefs)
        }
        .sheet(item: $detailTargetFile) { file in
            FileDetailSheet(file: file, remoteName: remoteName)
                .environmentObject(stateStore)
        }
        .alert(lang.t("Error", "エラー"), isPresented: Binding(
            get: { errorMessage != nil && !files.isEmpty },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - List & Grid Views

    private var continueItems: [ContinuePlaybackItem] {
        guard currentPath.isEmpty, searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !remoteName.isEmpty else {
            return []
        }
        return stateStore.continueItems(for: remoteName, limit: 8)
    }

    private var listContentView: some View {
        List {
            if !continueItems.isEmpty {
                Section(lang.t("Continue Watching / Listening", "続きから再生")) {
                    continueShelfView
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                }
            }

            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section {
                    recursiveSearchBanner
                }
            }

            Section {
                ForEach(displayedFiles) { file in
                    let isFav = stateStore.isFavorite(remoteName: remoteName, path: file.path)
                    let isOffline = !file.isDir && offlineVault.isSavedOffline(remoteName: remoteName, path: file.path)
                    let resume = stateStore.playbackProgress(remoteName: remoteName, path: file.path)?.fraction

                    Group {
                        if file.isDir {
                            NavigationLink {
                                FileBrowserView(currentPath: file.path, title: file.name)
                            } label: {
                                FileRowView(
                                    file: file,
                                    isFavorite: isFav,
                                    showParentPath: isRecursiveSearchActive
                                )
                            }
                        } else {
                            Button {
                                handleFileTap(file)
                            } label: {
                                FileRowView(
                                    file: file,
                                    isFavorite: isFav,
                                    isOfflineSaved: isOffline,
                                    resumeFraction: resume,
                                    showParentPath: isRecursiveSearchActive
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .contextMenu {
                        fileContextMenu(for: file)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            stateStore.toggleFavorite(remoteName: remoteName, file: file)
                        } label: {
                            Label(isFav ? lang.t("Unfavorite", "解除") : lang.t("Favorite", "お気に入り"), systemImage: isFav ? "star.slash" : "star.fill")
                        }
                        .tint(.yellow)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if securityPrefs.allowFileMutations {
                            Button(role: .destructive) {
                                deleteTarget = file
                            } label: {
                                Label(lang.t("Delete", "削除"), systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                sectionHeaderView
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

    private var gridContentView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !continueItems.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(lang.t("Continue Watching / Listening", "続きから再生"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 18)
                        continueShelfView
                            .padding(.horizontal, 14)
                    }
                }

                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    recursiveSearchBanner
                        .padding(.horizontal, 16)
                }

                sectionHeaderView
                    .padding(.horizontal, 18)

                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(displayedFiles) { file in
                        let isFav = stateStore.isFavorite(remoteName: remoteName, path: file.path)
                        let resume = stateStore.playbackProgress(remoteName: remoteName, path: file.path)?.fraction

                        Group {
                            if file.isDir {
                                NavigationLink {
                                    FileBrowserView(currentPath: file.path, title: file.name)
                                } label: {
                                    FileGridItemView(
                                        file: file,
                                        remoteName: remoteName,
                                        isFavorite: isFav,
                                        resumeFraction: nil
                                    )
                                }
                                .buttonStyle(.plain)
                            } else {
                                Button {
                                    handleFileTap(file)
                                } label: {
                                    FileGridItemView(
                                        file: file,
                                        remoteName: remoteName,
                                        isFavorite: isFav,
                                        resumeFraction: resume
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .contextMenu {
                            fileContextMenu(for: file)
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
            .padding(.vertical, 10)
            .padding(.bottom, audioPlayer.currentTrack != nil ? 80 : 12)
        }
        .refreshable {
            await loadDirectory(forceRefresh: true)
        }
    }

    private var continueShelfView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(continueItems) { entry in
                    Button {
                        handleFileTap(entry.file)
                    } label: {
                        GlassCard(cornerRadius: 14) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: entry.file.mediaKind.symbolName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(entry.file.mediaKind.tintColor)
                                    Text(entry.file.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }

                                ProgressView(value: entry.progress.fraction)
                                    .tint(entry.file.mediaKind == .video ? .purple : .pink)

                                HStack {
                                    Text(formatShortTime(entry.progress.position))
                                    Spacer()
                                    Text(formatShortTime(entry.progress.duration))
                                }
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .frame(width: 175, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            stateStore.clearPlaybackProgress(remoteName: entry.remoteName, path: entry.path)
                        } label: {
                            Label(lang.t("Remove from Continue", "続きから再生から削除"), systemImage: "xmark.circle")
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func formatShortTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    @ViewBuilder
    private var sectionHeaderView: some View {
        if currentPath.isEmpty, let remote = bridge.selectedRemote {
            HStack(spacing: 6) {
                Circle()
                    .fill(bridge.serverState.isRunning ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(lang.t("\(remote.name) (\(remote.displayBadge)) • \(displayedFiles.count) items", "\(remote.name) (\(remote.displayBadge)) • \(displayedFiles.count) 件"))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        } else {
            Text(lang.t("\(displayedFiles.count) items", "\(displayedFiles.count) 件"))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    private var recursiveSearchBanner: some View {
        HStack {
            Label(
                isRecursiveSearchActive ? lang.t("Searching across subfolders", "サブフォルダ横断検索中") : lang.t("Searching current folder only", "現在のフォルダ内のみ検索中"),
                systemImage: isRecursiveSearchActive ? "folder.badge.questionmark" : "magnifyingglass"
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            Spacer()

            Button(isRecursiveSearchActive ? lang.t("This folder only", "このフォルダのみ") : lang.t("Include subfolders", "サブフォルダも検索")) {
                if isRecursiveSearchActive {
                    isRecursiveSearchActive = false
                    recursiveResults = []
                } else {
                    Task { await runRecursiveSearch() }
                }
            }
            .font(.caption.weight(.semibold))
        }
    }

    @ViewBuilder
    private func fileContextMenu(for file: RemoteFile) -> some View {
        let isFav = stateStore.isFavorite(remoteName: remoteName, path: file.path)
        Button {
            detailTargetFile = file
        } label: {
            Label(lang.t("Details", "詳細情報"), systemImage: "info.circle")
        }

        Button {
            stateStore.toggleFavorite(remoteName: remoteName, file: file)
        } label: {
            Label(isFav ? lang.t("Remove from Favorites", "お気に入りから削除") : lang.t("Add to Favorites", "お気に入りに追加"), systemImage: isFav ? "star.slash" : "star")
        }

        if !file.isDir {
            let isOffline = offlineVault.isSavedOffline(remoteName: remoteName, path: file.path)
            Button {
                if isOffline {
                    offlineVault.removeItem(remoteName: remoteName, path: file.path)
                } else {
                    Task { await saveToOfflineVault(file) }
                }
            } label: {
                Label(
                    isOffline ? lang.t("Remove Offline Copy", "オフライン保存を削除") : lang.t("Save Offline (AES Encrypted)", "オフライン保存（AES暗号化）"),
                    systemImage: isOffline ? "trash.circle" : "arrow.down.circle"
                )
            }
        }

        if securityPrefs.allowFileMutations {
            Button {
                renameText = file.name
                renameTarget = file
            } label: {
                Label(lang.t("Rename", "名前を変更"), systemImage: "pencil")
            }

            Button {
                moveDestinationPath = (file.path as NSString).deletingLastPathComponent
                moveTarget = file
            } label: {
                Label(lang.t("Move...", "移動..."), systemImage: "folder")
            }

            Divider()

            Button(role: .destructive) {
                deleteTarget = file
            } label: {
                Label(lang.t("Delete", "削除"), systemImage: "trash")
            }
        }
    }

    // MARK: - Actions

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

    private func runRecursiveSearch() async {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        isSearchingRecursively = true
        errorMessage = nil
        do {
            let found = try await bridge.searchRecursive(query: query, basePath: currentPath)
            self.recursiveResults = found
            self.isRecursiveSearchActive = true
        } catch {
            self.errorMessage = error.localizedDescription
        }
        isSearchingRecursively = false
    }

    private func handleFileTap(_ file: RemoteFile) {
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
                    let videos = displayedFiles.filter { $0.mediaKind == .video }
                    let idx = videos.firstIndex(of: file) ?? 0
                    activeVideoItem = VideoPlaybackItem(
                        remoteName: remoteName,
                        playlist: videos.isEmpty ? [file] : videos,
                        initialIndex: idx,
                        folderFiles: files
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
                        let fallbackTracks = displayedFiles.filter { $0.mediaKind == .audio && $0.requiresVLCFallback }
                        let idx = fallbackTracks.firstIndex(of: file) ?? 0
                        activeVideoItem = VideoPlaybackItem(
                            remoteName: remoteName,
                            playlist: fallbackTracks.isEmpty ? [file] : fallbackTracks,
                            initialIndex: idx,
                            folderFiles: files
                        )
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } else {
                audioPlayer.play(track: file, in: displayedFiles, bridge: bridge)
            }
        case .image, .pdf, .text, .other:
            activePreviewFile = file
        }
    }

    private func saveToOfflineVault(_ file: RemoteFile) async {
        operationStatusText = lang.t("Encrypting & saving with AES-256-GCM...", "AES-256-GCM で暗号化保存中...")
        defer { operationStatusText = nil }
        do {
            let url = try await bridge.ensureStreamURL(for: file)
            try await offlineVault.saveOffline(file: file, remoteName: remoteName, streamURL: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createNewFolder(named rawName: String) async {
        let cleanName = rawName.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !cleanName.isEmpty else { return }
        let fullPath = currentPath.isEmpty ? cleanName : "\(currentPath)/\(cleanName)"

        operationStatusText = lang.t("Creating folder...", "フォルダを作成中...")
        defer { operationStatusText = nil }

        do {
            try await bridge.createDirectory(at: fullPath)
            await loadDirectory(forceRefresh: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func performRename(_ file: RemoteFile, newName rawName: String) async {
        let cleanName = rawName.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !cleanName.isEmpty, cleanName != file.name else { return }
        let parent = (file.path as NSString).deletingLastPathComponent
        let newPath = parent.isEmpty ? cleanName : "\(parent)/\(cleanName)"

        operationStatusText = lang.t("Renaming...", "名前を変更中...")
        defer { operationStatusText = nil }

        do {
            try await bridge.renameOrMoveItem(file, to: newPath)
            stateStore.handleItemMoved(remoteName: remoteName, oldPath: file.path, newPath: newPath, isDir: file.isDir)
            await loadDirectory(forceRefresh: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func performMove(_ file: RemoteFile, toDirectory rawDir: String) async {
        let cleanDir = rawDir.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let newPath = cleanDir.isEmpty ? file.name : "\(cleanDir)/\(file.name)"
        guard newPath != file.path else { return }

        operationStatusText = lang.t("Moving...", "移動中...")
        defer { operationStatusText = nil }

        do {
            try await bridge.renameOrMoveItem(file, to: newPath)
            stateStore.handleItemMoved(remoteName: remoteName, oldPath: file.path, newPath: newPath, isDir: file.isDir)
            await loadDirectory(forceRefresh: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func performDelete(_ file: RemoteFile) async {
        operationStatusText = lang.t("Deleting...", "削除中...")
        defer { operationStatusText = nil }

        do {
            try await bridge.deleteItem(file)
            stateStore.handleItemDeleted(remoteName: remoteName, path: file.path, isDir: file.isDir)
            await loadDirectory(forceRefresh: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleUploadSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            Task {
                operationStatusText = lang.t("Encrypting & uploading (0/\(urls.count))...", "暗号化アップロード中 (0/\(urls.count))...")
                defer { operationStatusText = nil }

                for (index, url) in urls.enumerated() {
                    operationStatusText = lang.t("Encrypting & uploading (\(index + 1)/\(urls.count))...", "暗号化アップロード中 (\(index + 1)/\(urls.count))...")
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed { url.stopAccessingSecurityScopedResource() }
                    }
                    let fileName = url.lastPathComponent
                    let remotePath = currentPath.isEmpty ? fileName : "\(currentPath)/\(fileName)"
                    do {
                        try await bridge.uploadFile(from: url, toRemotePath: remotePath)
                    } catch {
                        errorMessage = lang.t("Failed to upload \(fileName): \(error.localizedDescription)", "\(fileName) のアップロードに失敗: \(error.localizedDescription)")
                        break
                    }
                }
                await loadDirectory(forceRefresh: true)
            }
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Empty & Error States

    private var unconfiguredStateView: some View {
        GlassCard {
            VStack(spacing: 16) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(.blue)

                Text(lang.t("rclone.conf Not Configured", "rclone.conf が未設定です"))
                    .font(.title3.weight(.semibold))

                Text(lang.t("Paste or import your rclone.conf from the Settings tab to stream and browse encrypted cloud files directly.", "「設定」タブから rclone.conf を貼り付けるかインポートすると、クラウド上の crypt 暗号化ファイルを直接復号して閲覧・再生できます。"))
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

                Text(searchText.isEmpty ? lang.t("No files here", "ファイルがありません") : lang.t("No matching files", "一致するファイルがありません"))
                    .font(.headline)

                if !searchText.isEmpty && !isRecursiveSearchActive {
                    Button {
                        Task { await runRecursiveSearch() }
                    } label: {
                        Label(lang.t("Search Subfolders Too", "サブフォルダも含めて検索"), systemImage: "folder.badge.questionmark")
                    }
                    .buttonStyle(.borderedProminent)
                } else if searchText.isEmpty {
                    HStack(spacing: 12) {
                        Button(lang.t("Reload", "再読み込み")) {
                            Task { await loadDirectory(forceRefresh: true) }
                        }
                        .buttonStyle(.bordered)

                        if securityPrefs.allowFileMutations {
                            Button {
                                isShowingUploadPicker = true
                            } label: {
                                Label(lang.t("Upload", "アップロード"), systemImage: "arrow.up.doc")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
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

                Text(lang.t("Failed to Load", "読み込みに失敗しました"))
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
                    Label(lang.t("Retry", "再試行"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(28)
        }
        .padding(24)
    }
}
