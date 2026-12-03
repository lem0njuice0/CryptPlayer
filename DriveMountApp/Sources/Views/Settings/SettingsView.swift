import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var lockManager: AppLockManager
    @EnvironmentObject private var securityPrefs: SecurityPreferences

    @State private var configInputText: String = ""
    @State private var isShowingFileImporter: Bool = false
    @State private var isImporting: Bool = false
    @State private var alertTitle: String = ""
    @State private var alertMessage: String = ""
    @State private var isShowingAlert: Bool = false
    @State private var isShowingClearConfirmation: Bool = false

    private var allowedConfigTypes: [UTType] {
        var types: [UTType] = [.plainText, .text, .data]
        if let confType = UTType(filenameExtension: "conf") {
            types.insert(confType, at: 0)
        }
        return types
    }

    var body: some View {
        ZStack {
            AmbientBackground()

            ScrollView {
                VStack(spacing: 18) {
                    statusCard
                    if !bridge.remotes.isEmpty {
                        remoteSelectorCard
                    }
                    securityCard
                    importCard
                    if bridge.hasConfig {
                        maintenanceCard
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle("設定")
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: allowedConfigTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .alert(alertTitle, isPresented: $isShowingAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .confirmationDialog(
            "保存済みの rclone.conf を削除しますか？",
            isPresented: $isShowingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Keychain から削除", role: .destructive) {
                bridge.clearConfig()
                configInputText = ""
            }
            Button("キャンセル", role: .cancel) {}
        }
    }

    private var statusCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("組み込みエンジン状態", systemImage: "cpu.fill")
                        .font(.headline)
                    Spacer()
                    statusBadge
                }

                Divider()

                HStack {
                    Text("ローカルサーバー")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(bridge.serverState.statusLabel)
                        .font(.subheadline.monospaced())
                }

                if let remote = bridge.selectedRemote {
                    HStack {
                        Text("接続先リモート")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(remote.name): (\(remote.displayBadge))")
                            .font(.subheadline.weight(.semibold))
                    }
                }

                if let err = bridge.lastErrorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if bridge.hasConfig {
                    Button {
                        Task { await bridge.restartServer() }
                    } label: {
                        Label("ローカルサーバーを再起動", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(bridge.serverState.isRunning ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(bridge.serverState.isRunning ? "127.0.0.1 稼働中" : "待機中")
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background((bridge.serverState.isRunning ? Color.green : Color.orange).opacity(0.15), in: Capsule())
    }

    private var remoteSelectorCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("検出されたリモート", systemImage: "externaldrive.fill.badge.checkmark")
                    .font(.headline)

                Text("crypt タイプのリモートを自動検出し優先表示しています。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(bridge.remotes) { remote in
                    Button {
                        Task { await bridge.selectRemote(remote) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(remote.name)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)

                                    Text(remote.displayBadge)
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            (remote.isCrypt ? Color.purple : Color.blue).opacity(0.18),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(remote.isCrypt ? .purple : .blue)
                                }

                                if let target = remote.targetRemote {
                                    Text("→ \(target)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer()

                            if bridge.selectedRemote == remote {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.blue)
                                    .font(.title3)
                            }
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(bridge.selectedRemote == remote ? Color.blue.opacity(0.10) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
    }

    private var securityCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                Label("プライバシー・省電力", systemImage: "lock.shield.fill")
                    .font(.headline)

                Toggle(isOn: Binding(
                    get: { securityPrefs.appLockEnabled },
                    set: { newValue in
                        Task {
                            let ok = await lockManager.updateLockSetting(enabled: newValue)
                            if !ok, let err = lockManager.authErrorMessage {
                                showAlert(title: "ロック設定エラー", message: err)
                            }
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Face ID / パスコードロック")
                            .font(.subheadline.weight(.medium))
                        Text("アプリ復帰時に生体認証またはパスコードを要求")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                Toggle(isOn: $securityPrefs.hideLockScreenMetadata) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ロック画面のファイル名を隠す")
                            .font(.subheadline.weight(.medium))
                        Text("コントロールセンターやロック画面に復号ファイル名を表示しない")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                Toggle(isOn: $securityPrefs.autoStopServerInBackground) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("バックグラウンド時にサーバー自動停止")
                            .font(.subheadline.weight(.medium))
                        Text("再生中でない場合は復号サーバーを停止しメモリ・電力を節約")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
    }

    private var importCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                Label("rclone.conf インポート", systemImage: "key.fill")
                    .font(.headline)

                Text("設定内容は iOS Keychain に暗号化保存され、外部サーバーには一切送信されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    isShowingFileImporter = true
                } label: {
                    Label("ファイルから読み込む (.conf / .txt)", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                TextEditor(text: $configInputText)
                    .font(.system(.caption, design: .monospaced))
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .frame(minHeight: 150)
                    .padding(8)
                    .scrollContentBackground(.hidden)
                    .background(Color(uiColor: .secondarySystemBackground).opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        if configInputText.isEmpty {
                            Text("[gdrive]\ntype = drive\n...\n\n[gdrive-crypt]\ntype = crypt\nremote = gdrive:encrypted")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .padding(14)
                                .allowsHitTesting(false)
                        }
                    }

                Button {
                    Task { await savePastedConfig() }
                } label: {
                    if isImporting {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("Keychain に保存して接続", systemImage: "checkmark.shield.fill")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isImporting || configInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
    }

    private var maintenanceCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("セキュリティ・メンテナンス", systemImage: "shield.lefthalf.filled")
                    .font(.headline)

                Button {
                    TempCacheManager.shared.purgeAll()
                    ThumbnailCacheManager.shared.purgeAll()
                    bridge.invalidateDirectoryCache()
                    showAlert(title: "完了", message: "一時プレビュー・サムネイル・ディレクトリキャッシュを削除しました。")
                } label: {
                    Label("すべてのキャッシュを削除", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    isShowingClearConfirmation = true
                } label: {
                    Label("rclone.conf を Keychain から削除", systemImage: "xmark.shield")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(16)
        }
    }

    private func savePastedConfig() async {
        isImporting = true
        defer { isImporting = false }

        do {
            try await bridge.importConfig(configInputText)
            configInputText = ""
            showAlert(
                title: "保存完了",
                message: "rclone.conf を Keychain に暗号化保存し、ローカル復号サーバーを起動しました。"
            )
        } catch {
            showAlert(title: "インポート失敗", message: error.localizedDescription)
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let content = try String(contentsOf: url, encoding: .utf8)
                configInputText = content
                Task { await savePastedConfig() }
            } catch {
                showAlert(title: "読み込み失敗", message: error.localizedDescription)
            }
        case .failure(let error):
            showAlert(title: "ファイル選択エラー", message: error.localizedDescription)
        }
    }

    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        isShowingAlert = true
    }
}
