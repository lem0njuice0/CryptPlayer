import SwiftUI

struct FileRowView: View {
    let file: RemoteFile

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
                Text(file.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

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
