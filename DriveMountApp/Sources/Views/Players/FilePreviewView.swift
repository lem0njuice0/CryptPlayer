import ImageIO
import PDFKit
import QuickLook
import SwiftUI

struct FilePreviewView: View {
    let file: RemoteFile
    var siblingImages: [RemoteFile] = []
    var onDidModifyFile: (() -> Void)? = nil

    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var stateStore: SecureStateStore
    @EnvironmentObject private var securityPrefs: SecurityPreferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var lang

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var pdfDocument: PDFDocument?
    @State private var textContent: String = ""
    @State private var isEditingText: Bool = false
    @State private var isSavingText: Bool = false
    @State private var saveNoticeMessage: String?
    @State private var ephemeralFileURL: URL?

    // Image gallery paging state
    @State private var selectedImageIndex: Int

    init(file: RemoteFile, siblingImages: [RemoteFile] = [], onDidModifyFile: (() -> Void)? = nil) {
        self.file = file
        self.siblingImages = siblingImages
        self.onDidModifyFile = onDidModifyFile
        if file.mediaKind == .image, let idx = siblingImages.firstIndex(of: file) {
            self._selectedImageIndex = State(initialValue: idx)
        } else {
            self._selectedImageIndex = State(initialValue: 0)
        }
    }

    private var galleryImages: [RemoteFile] {
        guard file.mediaKind == .image else { return [] }
        return siblingImages.contains(file) ? siblingImages : [file]
    }

    private var activeFile: RemoteFile {
        if file.mediaKind == .image, galleryImages.indices.contains(selectedImageIndex) {
            return galleryImages[selectedImageIndex]
        }
        return file
    }

    private var remoteName: String {
        bridge.selectedRemote?.name ?? ""
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientBackground()

                if file.mediaKind == .image {
                    imageGalleryView
                } else if isLoading {
                    VStack(spacing: 14) {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text(lang.t("Decrypting and loading...", "復号して読み込み中..."))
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
                            Button(lang.t("Retry", "再読み込み")) {
                                Task { await loadNonImageContent() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(24)
                    }
                    .padding(24)
                } else {
                    nonImageContentView
                }
            }
            .navigationTitle(activeFile.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    if file.mediaKind == .image && galleryImages.count > 1 {
                        Text("\(selectedImageIndex + 1) / \(galleryImages.count)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !remoteName.isEmpty {
                        let isFav = stateStore.isFavorite(remoteName: remoteName, path: activeFile.path)
                        Button {
                            stateStore.toggleFavorite(remoteName: remoteName, file: activeFile)
                        } label: {
                            Image(systemName: isFav ? "star.fill" : "star")
                                .foregroundStyle(isFav ? .yellow : .secondary)
                        }
                    }

                    if securityPrefs.allowFileMutations && file.mediaKind == .text && !isLoading && errorMessage == nil {
                        if isEditingText {
                            Button {
                                Task { await saveEditedText() }
                            } label: {
                                if isSavingText {
                                    ProgressView()
                                } else {
                                    Text(lang.t("Save", "保存"))
                                        .fontWeight(.semibold)
                                }
                            }
                            .disabled(isSavingText)
                        } else {
                            Button(lang.t("Edit", "編集")) {
                                isEditingText = true
                            }
                        }
                    }

                    Button(lang.t("Close", "閉じる")) {
                        dismiss()
                    }
                }
            }
            .alert(lang.t("Saved", "保存完了"), isPresented: Binding(
                get: { saveNoticeMessage != nil },
                set: { if !$0 { saveNoticeMessage = nil } }
            )) {
                Button("OK", role: .cancel) { saveNoticeMessage = nil }
            } message: {
                Text(saveNoticeMessage ?? "")
            }
        }
        .task {
            if file.mediaKind != .image {
                await loadNonImageContent()
            }
        }
        .onDisappear {
            TempCacheManager.shared.removeFile(at: ephemeralFileURL)
            ephemeralFileURL = nil
            pdfDocument = nil
            textContent = ""
        }
    }

    private var imageGalleryView: some View {
        TabView(selection: $selectedImageIndex) {
            ForEach(Array(galleryImages.enumerated()), id: \.element.id) { index, imgFile in
                ZoomableRemoteImagePage(file: imgFile)
                    .environmentObject(bridge)
                    .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    @ViewBuilder
    private var nonImageContentView: some View {
        switch file.mediaKind {
        case .pdf:
            if let pdfDocument {
                PDFKitRepresentable(document: pdfDocument)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                Text(lang.t("Unable to display PDF.", "PDF を表示できませんでした。"))
                    .foregroundStyle(.secondary)
            }

        case .text:
            if isEditingText {
                TextEditor(text: $textContent)
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .padding(12)
                    .scrollContentBackground(.hidden)
            } else {
                ScrollView {
                    Text(textContent)
                        .font(.system(.footnote, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
            }

        default:
            if let ephemeralFileURL {
                QuickLookRepresentable(url: ephemeralFileURL)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                Text(lang.t("Preview is not supported for this file type.", "このファイル形式はプレビューに対応していません。"))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadNonImageContent() async {
        isLoading = true
        errorMessage = nil

        do {
            let data: Data
            if let offlineData = try? await OfflineVaultManager.shared.decryptData(remoteName: remoteName, path: file.path) {
                data = offlineData
            } else {
                try validatePreviewSize(for: file)
                let streamURL = try await bridge.ensureStreamURL(for: file)
                let limit: Int64
                switch file.mediaKind {
                case .pdf: limit = TempCacheManager.PreviewLimit.pdfBytes
                case .text: limit = TempCacheManager.PreviewLimit.textBytes
                default: limit = TempCacheManager.PreviewLimit.quickLookBytes
                }
                data = try await TempCacheManager.shared.fetchPreviewData(from: streamURL, maxBytes: limit)
            }

            switch file.mediaKind {
            case .pdf:
                let doc = await Task.detached(priority: .userInitiated) {
                    PDFDocument(data: data)
                }.value
                guard let doc else {
                    throw AppError.previewLoadFailed(L10n.t("Failed to parse PDF.", "PDF の解析に失敗しました。"))
                }
                self.pdfDocument = doc

            case .text:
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
                let fm = FileManager.default
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CryptPlayerPreviewCache", isDirectory: true)
                if !fm.fileExists(atPath: dir.path) {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                let destURL = dir.appendingPathComponent("\(UUID().uuidString)_\((file.name as NSString).lastPathComponent)")
                try data.write(to: destURL, options: [.atomic, .completeFileProtection])
                self.ephemeralFileURL = destURL
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    private func saveEditedText() async {
        isSavingText = true
        defer { isSavingText = false }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("edit_\(UUID().uuidString).tmp")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        do {
            let data = Data(textContent.utf8)
            try data.write(to: tempURL, options: [.atomic, .completeFileProtection])
            try await bridge.uploadFile(from: tempURL, toRemotePath: file.path)
            isEditingText = false
            onDidModifyFile?()
            saveNoticeMessage = lang.t("Changes were encrypted and saved to the remote.", "変更を暗号化してリモートに保存しました。")
        } catch {
            errorMessage = lang.t("Failed to save: \(error.localizedDescription)", "保存に失敗しました: \(error.localizedDescription)")
        }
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
            throw AppError.previewLoadFailed(L10n.t("File size (\(file.formattedSize)) exceeds the preview limit (\(limitStr)).", "ファイルサイズ（\(file.formattedSize)）がプレビュー上限（\(limitStr)）を超えています。"))
        }
    }
}

private struct ZoomableRemoteImagePage: View {
    let file: RemoteFile
    @EnvironmentObject private var bridge: RcloneBridgeService
    @Environment(\.appLanguage) private var lang

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var decodedImage: UIImage?
    @State private var baseImageScale: CGFloat = 1.0
    @State private var gestureImageScale: CGFloat = 1.0

    private var currentScale: CGFloat {
        max(1.0, min(baseImageScale * gestureImageScale, 5.0))
    }

    var body: some View {
        ZStack {
            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                        .scaleEffect(1.1)
                    Text(lang.t("Decrypting and loading...", "復号して読み込み中..."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button(lang.t("Retry", "再試行")) {
                        Task { await loadImage() }
                    }
                    .buttonStyle(.bordered)
                }
            } else if let decodedImage {
                Group {
                    if currentScale > 1.01 {
                        ScrollView([.horizontal, .vertical], showsIndicators: false) {
                            imageView(decodedImage)
                        }
                    } else {
                        imageView(decodedImage)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: file.id) {
            await loadImage()
        }
        .onDisappear {
            decodedImage = nil
            baseImageScale = 1.0
            gestureImageScale = 1.0
        }
    }

    private func imageView(_ uiImage: UIImage) -> some View {
        Image(uiImage: uiImage)
            .resizable()
            .scaledToFit()
            .scaleEffect(currentScale)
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

    private func loadImage() async {
        isLoading = true
        errorMessage = nil

        do {
            let data: Data
            if let remoteName = bridge.selectedRemote?.name,
               let offlineData = try? await OfflineVaultManager.shared.decryptData(remoteName: remoteName, path: file.path) {
                data = offlineData
            } else {
                if file.size > TempCacheManager.PreviewLimit.imageBytes {
                    let limitStr = ByteCountFormatter.string(fromByteCount: TempCacheManager.PreviewLimit.imageBytes, countStyle: .file)
                    throw AppError.previewLoadFailed(L10n.t("File size (\(file.formattedSize)) exceeds the preview limit (\(limitStr)).", "ファイルサイズ（\(file.formattedSize)）がプレビュー上限（\(limitStr)）を超えています。"))
                }
                let streamURL = try await bridge.ensureStreamURL(for: file)
                if Task.isCancelled { return }
                data = try await TempCacheManager.shared.fetchPreviewData(
                    from: streamURL,
                    maxBytes: TempCacheManager.PreviewLimit.imageBytes
                )
            }
            if Task.isCancelled { return }
            let maxDimension = await MainActor.run {
                max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * UIScreen.main.scale * 2.0
            }
            let image = await Task.detached(priority: .userInitiated) {
                Self.downsampleImage(data: data, maxPixelSize: maxDimension)
            }.value
            if Task.isCancelled { return }
            guard let image else {
                throw AppError.previewLoadFailed(L10n.t("Failed to decode image.", "画像のデコードに失敗しました。"))
            }
            self.decodedImage = image
        } catch {
            if Task.isCancelled { return }
            self.errorMessage = error.localizedDescription
        }

        isLoading = false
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
