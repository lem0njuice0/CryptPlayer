import Foundation

struct SubtitleCue: Identifiable, Hashable {
    let id = UUID()
    let startTime: Double
    let endTime: Double
    let text: String
}

enum SubtitleParser {
    /// Finds a matching `.srt` or `.vtt` subtitle file for the given video in the same folder.
    static func findMatchingSubtitle(for video: RemoteFile, in files: [RemoteFile]) -> RemoteFile? {
        let baseName = ((video.name as NSString).deletingPathExtension).lowercased()
        let videoDir = (video.path as NSString).deletingLastPathComponent
        guard !baseName.isEmpty else { return nil }

        let candidates = files.filter { file in
            guard !file.isDir else { return false }
            let ext = file.fileExtension
            guard ext == "srt" || ext == "vtt" else { return false }
            let dir = (file.path as NSString).deletingLastPathComponent
            guard dir == videoDir else { return false }
            let candidateBase = ((file.name as NSString).deletingPathExtension).lowercased()
            return candidateBase == baseName || candidateBase.hasPrefix("\(baseName).")
        }

        // Prefer exact match first, then Japanese, then any matching prefix.
        return candidates.first(where: { ((($0.name as NSString).deletingPathExtension).lowercased()) == baseName })
            ?? candidates.first(where: { $0.name.lowercased().contains(".ja.") || $0.name.lowercased().contains(".jp.") })
            ?? candidates.first
    }

    /// Parses standard SubRip (.srt) and WebVTT (.vtt) text into sorted SubtitleCues.
    static func parse(_ raw: String) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []

        for block in blocks {
            let lines = block
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }

            guard let timeLineIndex = lines.firstIndex(where: { $0.contains("-->") }) else {
                continue
            }

            let timeLine = lines[timeLineIndex]
            let parts = timeLine.components(separatedBy: "-->")
            guard parts.count >= 2 else { continue }

            let startStr = parts[0].trimmingCharacters(in: .whitespaces)
            let endStr = parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: .whitespaces).first ?? ""

            guard let start = parseTimestamp(startStr), let end = parseTimestamp(endStr), end > start else {
                continue
            }

            let textLines = lines.dropFirst(timeLineIndex + 1)
            let rawText = textLines.joined(separator: "\n")
            let cleanedText = stripHTMLTags(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedText.isEmpty {
                cues.append(SubtitleCue(startTime: start, endTime: end, text: cleanedText))
            }
        }

        return cues.sorted { $0.startTime < $1.startTime }
    }

    static func activeCueText(at seconds: Double, in cues: [SubtitleCue]) -> String? {
        guard !cues.isEmpty else { return nil }
        // Binary search for efficiency during 4Hz playback updates.
        var low = 0
        var high = cues.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let cue = cues[mid]
            if seconds < cue.startTime {
                high = mid - 1
            } else if seconds > cue.endTime {
                low = mid + 1
            } else {
                return cue.text
            }
        }
        return nil
    }

    private static func parseTimestamp(_ str: String) -> Double? {
        let fixed = str.replacingOccurrences(of: ",", with: ".")
        let parts = fixed.components(separatedBy: ":")
        if parts.count == 3 {
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600.0 + m * 60.0 + s
        } else if parts.count == 2 {
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60.0 + s
        }
        return nil
    }

    private static func stripHTMLTags(_ input: String) -> String {
        guard input.contains("<") else { return input }
        return input.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }
}
