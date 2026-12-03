import Foundation

enum RcloneConfigParser {
    /// Parses an rclone.conf INI string and returns detected remotes.
    /// `crypt` remotes are sorted first so they are automatically prioritized.
    static func parseRemotes(from content: String) -> [RcloneRemote] {
        let cleanedContent = content.hasPrefix("\u{FEFF}") ? String(content.dropFirst()) : content
        var sections: [(name: String, values: [String: String])] = []
        var currentName: String?
        var currentValues: [String: String] = [:]

        let lines = cleanedContent.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") {
                continue
            }

            if line.hasPrefix("[") && line.hasSuffix("]") {
                if let name = currentName {
                    sections.append((name: name, values: currentValues))
                }
                let inner = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                currentName = inner.isEmpty ? nil : inner
                currentValues = [:]
                continue
            }

            if currentName != nil, let eqIndex = line.firstIndex(of: "=") {
                let key = line[..<eqIndex].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
                currentValues[key] = value
            }
        }

        if let name = currentName {
            sections.append((name: name, values: currentValues))
        }

        let remotes = sections.compactMap { section -> RcloneRemote? in
            guard let type = section.values["type"], !type.isEmpty else {
                return nil
            }
            return RcloneRemote(
                name: section.name,
                type: type,
                targetRemote: section.values["remote"]
            )
        }

        return remotes.sorted { lhs, rhs in
            if lhs.isCrypt != rhs.isCrypt {
                return lhs.isCrypt && !rhs.isCrypt
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}
