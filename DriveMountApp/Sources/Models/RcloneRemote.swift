import Foundation

struct RcloneRemote: Identifiable, Hashable, Codable {
    var id: String { name }
    let name: String
    let type: String
    let targetRemote: String?

    var isCrypt: Bool {
        type.lowercased() == "crypt"
    }

    var remoteSpec: String {
        "\(name):"
    }

    var displayBadge: String {
        switch type.lowercased() {
        case "crypt": return "CRYPT"
        case "drive": return "GDRIVE"
        case "onedrive": return "ONEDRIVE"
        case "dropbox": return "DROPBOX"
        case "s3": return "S3"
        case "webdav": return "WEBDAV"
        case "smb": return "SMB"
        case "sftp": return "SFTP"
        case "pcloud": return "PCLOUD"
        case "box": return "BOX"
        case "mega": return "MEGA"
        case "b2": return "B2"
        case "union": return "UNION"
        case "combine": return "COMBINE"
        case "chunker": return "CHUNKER"
        case "compress": return "COMPRESS"
        case "alias": return "ALIAS"
        default: return type.uppercased()
        }
    }

    var symbolName: String {
        switch type.lowercased() {
        case "crypt": return "lock.shield.fill"
        case "smb", "sftp", "webdav": return "server.rack"
        case "union", "combine": return "square.stack.3d.up.fill"
        default: return "icloud.fill"
        }
    }
}
