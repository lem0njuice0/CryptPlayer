import PDFKit
import QuickLook
import SwiftUI

struct FilePreviewView: View {
    let file: RemoteFile

    @EnvironmentObject private var bridge: RcloneBridgeService
    @Environment(\.dismiss) private var dismiss

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var imageData: Data?
    @State private var pdfDocument: PDFDocument?
    @State private var textContent: String?
    @State private var ephemeralFileURL: URL?

    @State private var imageScale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientBackground()

                if isLoading {
                    VStack(spacing: 14) {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text("復号して読み込み中...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let errorMessage {
                    GlassCard {
                        VStack(spacing: 14) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 38))
                                .foregroundStyle(.orange)
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("再読み込み") {
                                Task { await loadContent() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(24)
                    }
                    .padding(24)
                } else {
                    contentView
                }
            }
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") {
                        dismiss()
                    }
                }
            }
        }
        .task {
            await loadContent()
        }
        .onDisappear {
            // Always clean up any ephemeral preview file and in-memory buffers on exit.
            TempCacheManager.shared.removeFile(at: ephemeralFileURL)
            ephemeralFileURL = nil
            imageData = nil
            pdfDocument = nil
            textContent = nil
        }
    }

    @ViewBuilder
    private var contentView: some View {
        switch file.mediaKind {
        case .image:
            if let imageData, let uiImage = UIImage(data: imageData) {
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(imageScale)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    imageScale = max(1.0, min(value, 5.0))
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation {
                                imageScale = imageScale > 1.0 ? 1.0 : 2.5
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding()
                }
            } else {
                Text("画像を表示できませんでした。")
                    .foregroundStyle(.secondary)
            }

        case .pdf:
            if let pdfDocument {
                PDFKitRepresentable(document: pdfDocument)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                Text("PDF を表示できませんでした。")
                    .foregroundStyle(.secondary)
            }

        case .text:
            ScrollView {
                Text(textContent ?? "")
                    .font(.system(.footnote, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .textSelection(.enabled)
            }

        default:
            if let ephemeralFileURL {
                QuickLookRepresentable(url: ephemeralFileURL)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                Text("このファイル形式はプレビューに対応していません。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadContent() async {
        isLoading = true
        errorMessage = nil

        do {
            let streamURL = try await bridge.ensureStreamURL(for: file)

            switch file.mediaKind {
            case .image:
                let data = try await TempCacheManager.shared.fetchPreviewData(from: streamURL)
                self.imageData = data

            case .pdf:
                let data = try await TempCacheManager.shared.fetchPreviewData(from: streamURL)
                guard let doc = PDFDocument(data: data) else {
                    throw AppError.previewLoadFailed("PDF の解析に失敗しました。")
                }
                self.pdfDocument = doc

            case .text:
                let data = try await TempCacheManager.shared.fetchPreviewData(from: streamURL)
                if let utf8 = String(data: data, encoding: .utf8) {
                    self.textContent = utf8
                } else if let sjis = String(data: data, encoding: .shiftJIS) {
                    self.textContent = sjis
                } else {
                    self.textContent = String(decoding: data, as: UTF8.self)
                }

            default:
                let tempURL = try await TempCacheManager.shared.downloadToEphemeralFile(
                    from: streamURL,
                    fileName: file.name
                )
                self.ephemeralFileURL = tempURL
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }

        isLoading = false
    }
}

private struct PDFKitRepresentable: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document !== document {
            uiView.document = document
        }
    }
}

private struct QuickLookRepresentable: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
