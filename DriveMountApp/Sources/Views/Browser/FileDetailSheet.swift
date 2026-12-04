import SwiftUI

struct FileDetailSheet: View {
    let file: RemoteFile
    let remoteName: String

    @EnvironmentObject private var stateStore: SecureStateStore
    @Environment(\.dismiss) private var dismiss
    @State private var copiedNotice: Bool = false

    private var isFavorite: Bool {
        stateStore.isFavorite(remoteName: remoteName, path: file.path)
    }

    private var progress: PlaybackProgress? {
        stateStore.playbackProgress(remoteName: remoteName, path: file.path)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientBackground()

                List {
                    Section {
                        HStack(spacing: 16) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(file.mediaKind.tintColor.opacity(0.18))
                                    .frame(width: 58, height: 58)
                                Image(systemName: file.mediaKind.symbolName)
                                    .font(.system(size: 26, weight: .semibold))
                                    .foregroundStyle(file.mediaKind.tintColor)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text(file.name)
                                    .font(.headline)
                                    .textSelection(.enabled)
                                Text(file.isDir ? "フォルダ" : "\(file.fileExtension.isEmpty ? "ファイル" : file.fileExtension.uppercased()) • \(file.formattedSize)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }

                    Section("メタデータ") {
                        detailRow("リモート", value: "\(remoteName):")
                        detailRow("パス", value: file.path.isEmpty ? "/" : file.path)
                        if !file.isDir {
                            detailRow("サイズ", value: "\(file.formattedSize) (\(formatBytes(file.size)))")
                        }
                        if !file.mimeType.isEmpty {
                            detailRow("MIME タイプ", value: file.mimeType)
                        }
                        if !file.formattedModTime.isEmpty {
                            detailRow("更新日時", value: file.formattedModTime)
                        }
                    }

                    Section("クイックアクション") {
                        Button {
                            UIPasteboard.general.setItems(
                                [["public.utf8-plain-text": file.path]],
                                options: [
                                    .expirationDate: Date().addingTimeInterval(60),
                                    .localOnly: true
                                ]
                            )
                            copiedNotice = true
                        } label: {
                            Label(
                                copiedNotice ? "パスをコピーしました（60秒後自動消去）" : "パスを安全コピー（60秒後自動消去）",
                                systemImage: copiedNotice ? "checkmark.circle.fill" : "doc.on.doc"
                            )
                        }

                        Button {
                            stateStore.toggleFavorite(remoteName: remoteName, file: file)
                        } label: {
                            Label(
                                isFavorite ? "お気に入りから削除" : "お気に入りに追加",
                                systemImage: isFavorite ? "star.slash" : "star.fill"
                            )
                            .foregroundStyle(isFavorite ? Color.secondary : Color.yellow)
                        }

                        if let progress {
                            HStack {
                                Label("前回の再生位置", systemImage: "play.circle")
                                Spacer()
                                Text("\(formatDuration(progress.position)) / \(formatDuration(progress.duration))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            Button(role: .destructive) {
                                stateStore.clearPlaybackProgress(remoteName: remoteName, path: file.path)
                            } label: {
                                Label("再生位置をリセット", systemImage: "arrow.counterclockwise")
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("詳細情報")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func detailRow(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let num = formatter.string(from: NSNumber(value: max(0, bytes))) ?? "\(bytes)"
        return "\(num) bytes"
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
