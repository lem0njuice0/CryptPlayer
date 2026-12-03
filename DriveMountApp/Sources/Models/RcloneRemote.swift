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
        case "crypt":
            return "CRYPT"
        case "drive":
            return "GDRIVE"
        default:
            return type.uppercased()
        }
    }
}
