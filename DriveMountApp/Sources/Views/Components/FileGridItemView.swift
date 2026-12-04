import SwiftUI

struct FileGridItemView: View {
    let file: RemoteFile
    let remoteName: String
    let isFavorite: Bool
    let resumeFraction: Double?

    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var networkMonitor: NetworkMonitor
    @EnvironmentObject private var securityPrefs: SecurityPreferences
    @State private var thumbnail: UIImage?

    private var cacheKey: String {
        "\(remoteName)|\(file.path)|\(file.modTime)|\(file.size)"
    }

    var body: some View {
        GlassCard(cornerRadius: 16) {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(file.mediaKind.tintColor.opacity(0.14))

                        if let thumbnail {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else {
                            VStack(spacing: 6) {
                                Image(systemName: file.mediaKind.symbolName)
                                    .font(.system(size: 32, weight: .semibold))
                                    .foregroundStyle(file.mediaKind.tintColor)

                                if !file.isDir && !file.fileExtension.isEmpty {
                                    Text(file.fileExtension.uppercased())
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(file.mediaKind.tintColor.opacity(0.85))
                                }
                            }
                        }
                    }
                    .frame(height: 108)

                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .padding(6)
                            .background(.ultraThinMaterial, in: Circle())
                            .padding(6)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text(file.formattedSize)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if let fraction = resumeFraction, fraction > 0.01 {
                        ProgressView(value: fraction)
                            .tint(file.mediaKind == .video ? .purple : .pink)
                    }
                }
                .padding(.horizontal, 4)
            }
            .padding(8)
        }
        .task(id: "\(cacheKey)|\(bridge.serverAddress)|\(networkMonitor.isCellularOrConstrained)|\(securityPrefs.cellularDataSaverEnabled)") {
            guard file.mediaKind == .image else { return }
            if let cached = ThumbnailCacheManager.shared.cachedThumbnail(for: cacheKey) {
                self.thumbnail = cached
                return
            }
            // Skip automatic thumbnail downloads on cellular when smart data saver is active.
            guard !(securityPrefs.cellularDataSaverEnabled && networkMonitor.isCellularOrConstrained) else { return }
            guard let url = bridge.streamURL(for: file) else { return }
            self.thumbnail = await ThumbnailCacheManager.shared.loadThumbnail(
                for: file,
                cacheKey: cacheKey,
                url: url
            )
        }
    }
}
