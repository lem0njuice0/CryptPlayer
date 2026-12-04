import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var audioPlayer: AudioPlayerManager
    @EnvironmentObject private var lockManager: AppLockManager
    @EnvironmentObject private var securityPrefs: SecurityPreferences
    @EnvironmentObject private var offlineVault: OfflineVaultManager

    @State private var configInputText: String = ""
    @FocusState private var isConfigEditorFocused: Bool
    @State private var isShowingFileImporter: Bool = false
    @State private var isShowingQRScanner: Bool = false
    @State private var isImporting: Bool = false
    @State private var alertTitle: String = ""
    @State private var alertMessage: String = ""
    @State private var isShowingAlert: Bool = false
    @State private var isShowingClearConfirmation: Bool = false
    @State private var isShowingMutationWarning: Bool = false
    @State private var pendingEncryptedConfig: String?
    @State private var pendingClearInputOnSuccess: Bool = false
    @State private var configDecryptPassword: String = ""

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
                    advancedCard
                    importCard
                    if bridge.hasConfig {
                        maintenanceCard
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("設定")
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完了") {
                    isConfigEditorFocused = false
                }
                .fontWeight(.semibold)
            }
        }
        .fileImporter(
            isPresented: $isShowingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .sheet(isPresented: $isShowingQRScanner) {
            QRScannerSheet { scanned in
                Task { await importConfigContent(scanned, clearInputOnSuccess: false) }
            }
        }
        .alert(alertTitle, isPresented: $isShowingAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .alert("高度な機能を有効にしますか？", isPresented: $isShowingMutationWarning) {
            Button("有効にする", role: .destructive) {
                securityPrefs.allowFileMutations = true
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("オンにすると、リモート上の暗号化ファイルに対してアップロード・フォルダ作成・テキスト編集・名前変更・移動・削除が行えるようになります。バックアップ先の誤操作にご注意ください。")
        }
        .alert("暗号化された rclone.conf", isPresented: Binding(
            get: { pendingEncryptedConfig != nil },
            set: { if !$0 { pendingEncryptedConfig = nil; configDecryptPassword = "" } }
        )) {
            SecureField("復号パスワード (RCLONE_CONFIG_PASS)", text: $configDecryptPassword)
            Button("復号して接続") {
                if let enc = pendingEncryptedConfig {
                    let pass = configDecryptPassword
                    let shouldClear = pendingClearInputOnSuccess
                    pendingEncryptedConfig = nil
                    configDecryptPassword = ""
                    Task { await decryptAndImport(enc, password: pass, clearInputOnSuccess: shouldClear) }
                }
            }
            Button("キャンセル", role: .cancel) {
                pendingEncryptedConfig = nil
                configDecryptPassword = ""
            }
        } message: {
            Text("この rclone.conf は rclone により暗号化されています。パスワードを入力するとメモリ上のみで復号して Keychain に保存します。")
        }
        .confirmationDialog(
            "保存済みの rclone.conf を削除しますか？",
            isPresented: $isShowingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Keychain から削除", role: .destructive) {
                isConfigEditorFocused = false
                audioPlayer.stop()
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
                        isConfigEditorFocused = false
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
                        isConfigEditorFocused = false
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
                                        .foregroundStyle(remote.isCrypt ? Color.purple : Color.blue)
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

                if securityPrefs.appLockEnabled {
                    HStack {
                        Text("ロックまでの待機時間")
                            .font(.subheadline)
                        Spacer()
                        Picker("ロック待機時間", selection: $securityPrefs.lockGracePeriodSeconds) {
                            Text("即時").tag(0)
                            Text("1分後").tag(60)
                            Text("5分後").tag(300)
                        }
                        .pickerStyle(.menu)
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

                Divider()

                Toggle(isOn: $securityPrefs.cellularDataSaverEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("スマート省通信・省電力モード")
                            .font(.subheadline.weight(.medium))
                        Text("モバイル回線時はサムネイル自動取得をオフにし、先読みを縮小して通信量と電力を節約")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
    }

    private var advancedCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("高度な機能（バックアップ保護）", systemImage: "exclamationmark.shield.fill")
                    .font(.headline)

                Toggle(isOn: Binding(
                    get: { securityPrefs.allowFileMutations },
                    set: { newValue in
                        if newValue {
                            isShowingMutationWarning = true
                        } else {
                            securityPrefs.allowFileMutations = false
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ファイルの変更・編集・削除を許可")
                            .font(.subheadline.weight(.medium))
                        Text("通常はオフ（読み取り専用）を推奨。オンにするとアップロード・フォルダ作成・テキスト編集・名前変更・移動・削除が使えます。")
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
                HStack {
                    Label("rclone.conf インポート", systemImage: "key.fill")
                        .font(.headline)
                    Spacer()
                    if isConfigEditorFocused {
                        Button("キーボードを閉じる") {
                            isConfigEditorFocused = false
                        }
                        .font(.caption.weight(.semibold))
                    }
                }

                Text("設定内容は iOS Keychain に暗号化保存され、外部サーバーには一切送信されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        isConfigEditorFocused = false
                        isShowingFileImporter = true
                    } label: {
                        Label("ファイル選択", systemImage: "doc.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isImporting)

                    Button {
                        isConfigEditorFocused = false
                        isShowingQRScanner = true
                    } label: {
                        Label("QR 読込", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isImporting)
                }

                TextEditor(text: $configInputText)
                    .font(.system(.caption, design: .monospaced))
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .focused($isConfigEditorFocused)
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
                    isConfigEditorFocused = false
                    Task { await importConfigContent(configInputText, clearInputOnSuccess: true) }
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

                HStack {
                    Text("オフライン Vault 有効期限")
                        .font(.subheadline)
                    Spacer()
                    Picker("有効期限", selection: $offlineVault.defaultTTLHours) {
                        Text("24時間").tag(24)
                        Text("7日間").tag(168)
                        Text("無期限").tag(0)
                    }
                    .pickerStyle(.menu)
                }

                if !offlineVault.entries.isEmpty {
                    Button {
                        offlineVault.wipeAll()
                        showAlert(title: "完了", message: "暗号化オフライン Vault のデータをすべて削除しました。")
                    } label: {
                        Label("オフライン Vault を空にする (\(offlineVault.entries.count)件 • \(offlineVault.formattedTotalSize))", systemImage: "externaldrive.badge.xmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    isConfigEditorFocused = false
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
                    isConfigEditorFocused = false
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

    private func importConfigContent(_ content: String, clearInputOnSuccess: Bool) async {
        if bridge.isConfigEncrypted(content) {
            pendingEncryptedConfig = content
            pendingClearInputOnSuccess = clearInputOnSuccess
            configDecryptPassword = ""
            return
        }

        isImporting = true
        defer { isImporting = false }

        do {
            try await bridge.importConfig(content)
            if clearInputOnSuccess {
                configInputText = ""
            }
            showAlert(
                title: "保存完了",
                message: "rclone.conf を Keychain に暗号化保存し、ローカル復号サーバーを起動しました。"
            )
        } catch {
            showAlert(title: "インポート失敗", message: error.localizedDescription)
        }
    }

    private func decryptAndImport(_ encrypted: String, password: String, clearInputOnSuccess: Bool) async {
        isImporting = true
        defer { isImporting = false }

        do {
            let decrypted = try await bridge.decryptConfig(encrypted, password: password)
            try await bridge.importConfig(decrypted)
            if clearInputOnSuccess {
                configInputText = ""
            }
            showAlert(
                title: "復号・保存完了",
                message: "暗号化 rclone.conf をメモリ上で復号し、Keychain に暗号化保存しました。"
            )
        } catch {
            showAlert(title: "復号・インポート失敗", message: error.localizedDescription)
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
                let data = try Data(contentsOf: url)
                guard let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                    showAlert(title: "読み込み失敗", message: "テキスト形式（UTF-8）の rclone.conf として読み込めませんでした。")
                    return
                }
                // Import directly without exposing raw secrets in the visible TextEditor.
                Task { await importConfigContent(content, clearInputOnSuccess: false) }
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
