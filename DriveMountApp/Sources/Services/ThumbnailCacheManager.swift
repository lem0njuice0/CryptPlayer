import Foundation
import ImageIO
import UIKit

/// Memory-only, concurrency-limited thumbnail loader for grid browsing.
/// Never writes decrypted thumbnails to disk and automatically purges on background.
final class ThumbnailCacheManager {
    static let shared = ThumbnailCacheManager()

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 120
        c.totalCostLimit = 24 * 1024 * 1024 // 24 MiB cap
        return c
    }()

    private let maxSourceBytes: Int64 = 12 * 1024 * 1024 // Skip huge images > 12 MB
    private let maxPixelSize: Int = 280
    private let session: URLSession
    private let gate = AsyncSemaphore(limit: 3)

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: config)
    }

    func cachedThumbnail(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func loadThumbnail(for file: RemoteFile, cacheKey: String, url: URL) async -> UIImage? {
        guard file.mediaKind == .image else { return nil }
        if file.size > maxSourceBytes { return nil }

        if let hit = cachedThumbnail(for: cacheKey) {
            return hit
        }

        await gate.wait()
        defer { Task { await gate.signal() } }

        if Task.isCancelled { return nil }
        if let hit = cachedThumbnail(for: cacheKey) {
            return hit
        }

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              Int64(data.count) <= maxSourceBytes else {
            return nil
        }

        let maxPx = maxPixelSize
        let thumb: UIImage? = await Task.detached(priority: .utility) {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPx
            ]
            guard let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: cgImg)
        }.value

        if let thumb {
            let cost = Int(thumb.size.width * thumb.size.height * thumb.scale * thumb.scale * 4)
            cache.setObject(thumb, forKey: cacheKey as NSString, cost: max(1, cost))
        }
        return thumb
    }

    func purgeAll() {
        cache.removeAllObjects()
    }
}

private actor AsyncSemaphore {
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.permits = max(1, limit)
    }

    func wait() async {
        if permits > 0 {
            permits -= 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func signal() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            permits += 1
        }
    }
}
