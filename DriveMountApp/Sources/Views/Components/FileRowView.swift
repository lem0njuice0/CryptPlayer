import SwiftUI

struct FileRowView: View {
    let file: RemoteFile
    var isFavorite: Bool = false
    var isOfflineSaved: Bool = false
    var resumeFraction: Double? = nil
    var showParentPath: Bool = false

    private var parentPath: String {
        let ns = file.path as NSString
        let dir = ns.deletingLastPathComponent
        return dir.isEmpty ? "/" : dir
    }

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(file.mediaKind.tintColor.opacity(0.16))
                    .frame(width: 44, height: 44)

                Image(systemName: file.mediaKind.symbolName)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(file.mediaKind.tintColor)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(file.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                    }

                    if isOfflineSaved {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                }

                if showParentPath {
                    Text(parentPath)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {
                    Text(file.formattedSize)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !file.formattedModTime.isEmpty {
                        Text("•")
                            .font(.caption)
                            .foregroundStyle(.tertiary)

                        Text(file.formattedModTime)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let fraction = resumeFraction, fraction > 0.01 {
                    ProgressView(value: fraction)
                        .tint(file.mediaKind == .video ? .purple : .pink)
                        .frame(maxWidth: 140)
                }
            }

            Spacer(minLength: 4)

            if file.isDir {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}
