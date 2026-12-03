import Foundation

final class TempCacheManager {
    static let shared = TempCacheManager()

    private let cacheDirectory: URL

    private init() {
        self.cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DriveMountPreviewCache", isDirectory: true)
    }

    func fetchPreviewData(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AppError.previewLoadFailed("ローカルサーバーからデータを取得できませんでした。")
        }
        return data
    }

    func downloadToEphemeralFile(from url: URL, fileName: String) async throws -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: cacheDirectory.path) {
            try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        }

        let safeName = "\(UUID().uuidString)_\((fileName as NSString).lastPathComponent)"
        let destURL = cacheDirectory.appendingPathComponent(safeName)

        let data = try await fetchPreviewData(from: url)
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
