import Foundation
import SwiftUI

enum MediaKind: String, Hashable {
    case folder
    case video
    case audio
    case image
    case pdf
    case text
    case other

    var symbolName: String {
        switch self {
        case .folder: return "folder.fill"
        case .video: return "film.fill"
        case .audio: return "music.note"
        case .image: return "photo.fill"
        case .pdf: return "doc.richtext.fill"
        case .text: return "doc.text.fill"
        case .other: return "doc.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .folder: return .blue
        case .video: return .purple
        case .audio: return .pink
        case .image: return .orange
        case .pdf: return .red
        case .text: return .teal
        case .other: return .secondary
        }
    }
}

struct RemoteFile: Identifiable, Hashable, Decodable {
    let path: String
    let name: String
    let size: Int64
    let mimeType: String
    let modTime: String
    let isDir: Bool

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case path = "Path"
        case name = "Name"
        case size = "Size"
        case mimeType = "MimeType"
        case modTime = "ModTime"
        case isDir = "IsDir"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.size = try container.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        self.mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType) ?? ""
        self.modTime = try container.decodeIfPresent(String.self, forKey: .modTime) ?? ""
        self.isDir = try container.decodeIfPresent(Bool.self, forKey: .isDir) ?? false
    }

    init(path: String, name: String, size: Int64, mimeType: String, modTime: String, isDir: Bool) {
        self.path = path
        self.name = name
        self.size = size
        self.mimeType = mimeType
        self.modTime = modTime
        self.isDir = isDir
    }

    var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    var mediaKind: MediaKind {
        if isDir { return .folder }

        let ext = fileExtension
        let mime = mimeType.lowercased()

        if ["mp4", "mov", "m4v", "mkv", "webm", "avi", "m2ts", "flv", "wmv"].contains(ext) || mime.hasPrefix("video/") {
            return .video
        }
        if ["mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "alac", "aiff", "wma"].contains(ext) || mime.hasPrefix("audio/") {
            return .audio
        }
        if ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tiff"].contains(ext) || mime.hasPrefix("image/") {
            return .image
        }
        if ext == "pdf" || mime == "application/pdf" {
            return .pdf
        }
        if ["txt", "md", "markdown", "json", "xml", "csv", "log", "yaml", "yml", "ini", "conf", "swift", "go", "py", "js", "ts", "html", "css"].contains(ext) || mime.hasPrefix("text/") {
            return .text
        }
        return .other
    }

    var requiresVLCFallback: Bool {
        ["mkv", "webm", "avi", "m2ts", "flv", "wmv", "ogg", "opus", "wma"].contains(fileExtension)
    }

    var formattedSize: String {
        if isDir { return L10n.t("Folder", "フォルダ") }
        return ByteCountFormatter.string(fromByteCount: max(0, size), countStyle: .file)
    }

    var formattedModTime: String {
        guard !modTime.isEmpty else { return "" }
        if let date = RemoteFile.parseISO8601(modTime) {
            return RemoteFile.displayDateFormatter.string(from: date)
        }
        return String(modTime.prefix(10))
    }

    private static let isoFormatterWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoFormatterStandard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    private static func parseISO8601(_ string: String) -> Date? {
        if let date = isoFormatterWithFraction.date(from: string) {
            return date
        }
        return isoFormatterStandard.date(from: string)
    }
}

struct RcloneListResponse: Decodable {
    let list: [RemoteFile]
}
