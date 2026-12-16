import Foundation

final class TempCacheManager {
    static let shared = TempCacheManager()

    enum PreviewLimit {
        static let imageBytes: Int64 = 50 * 1024 * 1024    // 50 MB
        static let pdfBytes: Int64 = 80 * 1024 * 1024      // 80 MB
        static let textBytes: Int64 = 5 * 1024 * 1024      // 5 MB
        static let quickLookBytes: Int64 = 100 * 1024 * 1024 // 100 MB
    }

    private let cacheDirectory: URL
    private let ephemeralSession: URLSession

    private init() {
        self.cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CryptPlayerPreviewCache", isDirectory: true)

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        self.ephemeralSession = URLSession(configuration: config)
    }

    func fetchPreviewData(from url: URL, maxBytes: Int64) async throws -> Data {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await ephemeralSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AppError.previewLoadFailed(L10n.t("Failed to fetch data from the local server.", "ローカルサーバーからデータを取得できませんでした。"))
        }
        if Int64(data.count) > maxBytes {
            let limitStr = ByteCountFormatter.string(fromByteCount: maxBytes, countStyle: .file)
            throw AppError.previewLoadFailed(L10n.t("File size exceeds the preview limit (\(limitStr)).", "ファイルサイズがプレビュー上限（\(limitStr)）を超えています。"))
        }
        return data
    }

    func downloadToEphemeralFile(from url: URL, fileName: String, maxBytes: Int64 = PreviewLimit.quickLookBytes) async throws -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: cacheDirectory.path) {
            try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        }

        let safeName = "\(UUID().uuidString)_\((fileName as NSString).lastPathComponent)"
        let destURL = cacheDirectory.appendingPathComponent(safeName)

        let data = try await fetchPreviewData(from: url, maxBytes: maxBytes)
        try data.write(to: destURL, options: [.atomic, .completeFileProtection])
        return destURL
    }

    func removeFile(at url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func purgeAll() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cacheDirectory.path) else { return }
        try? fm.removeItem(at: cacheDirectory)
    }
}
