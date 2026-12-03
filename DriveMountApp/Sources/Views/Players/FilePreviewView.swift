import ImageIO
import PDFKit
import QuickLook
import SwiftUI

struct FilePreviewView: View {
    let file: RemoteFile

    @EnvironmentObject private var bridge: RcloneBridgeService
    @Environment(\.dismiss) private var dismiss

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var decodedImage: UIImage?
    @State private var pdfDocument: PDFDocument?
    @State private var textContent: String?
    @State private var ephemeralFileURL: URL?

    @State private var baseImageScale: CGFloat = 1.0
    @State private var gestureImageScale: CGFloat = 1.0

    private var currentImageScale: CGFloat {
        max(1.0, min(baseImageScale * gestureImageScale, 5.0))
    }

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
            decodedImage = nil
            pdfDocument = nil
            textContent = nil
        }
    }

    @ViewBuilder
    private var contentView: some View {
        switch file.mediaKind {
        case .image:
            if let decodedImage {
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    Image(uiImage: decodedImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(currentImageScale)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    gestureImageScale = value
                                }
                                .onEnded { value in
                                    baseImageScale = max(1.0, min(baseImageScale * value, 5.0))
                                    gestureImageScale = 1.0
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                baseImageScale = baseImageScale > 1.0 ? 1.0 : 2.5
                                gestureImageScale = 1.0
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
            try validatePreviewSize(for: file)
            let streamURL = try await bridge.ensureStreamURL(for: file)

            switch file.mediaKind {
            case .image:
                let data = try await TempCacheManager.shared.fetchPreviewData(
                    from: streamURL,
                    maxBytes: TempCacheManager.PreviewLimit.imageBytes
                )
                let maxDimension = await MainActor.run {
                    max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * UIScreen.main.scale * 2.0
                }
                let image = await Task.detached(priority: .userInitiated) {
                    Self.downsampleImage(data: data, maxPixelSize: maxDimension)
                }.value
                guard let image else {
                    throw AppError.previewLoadFailed("画像のデコードに失敗しました。")
                }
                self.decodedImage = image

            case .pdf:
                let data = try await TempCacheManager.shared.fetchPreviewData(
                    from: streamURL,
                    maxBytes: TempCacheManager.PreviewLimit.pdfBytes
                )
                let doc = await Task.detached(priority: .userInitiated) {
                    PDFDocument(data: data)
                }.value
                guard let doc else {
                    throw AppError.previewLoadFailed("PDF の解析に失敗しました。")
                }
                self.pdfDocument = doc

            case .text:
                let data = try await TempCacheManager.shared.fetchPreviewData(
                    from: streamURL,
                    maxBytes: TempCacheManager.PreviewLimit.textBytes
                )
                let text = await Task.detached(priority: .userInitiated) { () -> String in
                    if let utf8 = String(data: data, encoding: .utf8) {
                        return utf8
                    } else if let sjis = String(data: data, encoding: .shiftJIS) {
                        return sjis
                    } else {
                        return String(decoding: data, as: UTF8.self)
                    }
                }.value
                self.textContent = text

            default:
                let tempURL = try await TempCacheManager.shared.downloadToEphemeralFile(
                    from: streamURL,
                    fileName: file.name,
                    maxBytes: TempCacheManager.PreviewLimit.quickLookBytes
                )
                self.ephemeralFileURL = tempURL
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    private func validatePreviewSize(for file: RemoteFile) throws {
        guard file.size > 0 else { return }
        let limit: Int64
        switch file.mediaKind {
        case .image: limit = TempCacheManager.PreviewLimit.imageBytes
        case .pdf: limit = TempCacheManager.PreviewLimit.pdfBytes
        case .text: limit = TempCacheManager.PreviewLimit.textBytes
        default: limit = TempCacheManager.PreviewLimit.quickLookBytes
        }
        if file.size > limit {
            let limitStr = ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)
            throw AppError.previewLoadFailed("ファイルサイズ（\(file.formattedSize)）がプレビュー上限（\(limitStr)）を超えています。")
        }
    }

    private nonisolated static func downsampleImage(data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1024, Int(maxPixelSize))
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        return UIImage(data: data)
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
