import AVFoundation
import AVKit
import SwiftUI

struct VideoPlaybackItem: Identifiable {
    let id = UUID()
    let file: RemoteFile
    let streamURL: URL
}

struct VideoPlayerView: View {
    let item: VideoPlaybackItem
    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var securityPrefs: SecurityPreferences
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            if let player {
                AVPlayerControllerRepresentable(
                    player: player,
                    updatesNowPlayingInfoCenter: !securityPrefs.hideLockScreenMetadata
                )
                .ignoresSafeArea()
            } else {
                ProgressView("ストリームを準備中...")
                    .tint(.white)
                    .foregroundStyle(.white)
            }

            Button {
                player?.pause()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(.top, 16)
            .padding(.trailing, 16)
        }
        .onAppear {
            bridge.isVideoPlaying = true
            configureAudioSessionForVideo()
            let asset = AVURLAsset(url: item.streamURL)
            let playerItem = AVPlayerItem(asset: asset)
            let avPlayer = AVPlayer(playerItem: playerItem)
            avPlayer.automaticallyWaitsToMinimizeStalling = true
            self.player = avPlayer
            avPlayer.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
            bridge.isVideoPlaying = false
        }
    }

    private func configureAudioSessionForVideo() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }
}

private struct AVPlayerControllerRepresentable: UIViewControllerRepresentable {
    let player: AVPlayer
    let updatesNowPlayingInfoCenter: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
        controller.updatesNowPlayingInfoCenter = updatesNowPlayingInfoCenter
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        if uiViewController.updatesNowPlayingInfoCenter != updatesNowPlayingInfoCenter {
            uiViewController.updatesNowPlayingInfoCenter = updatesNowPlayingInfoCenter
        }
    }
}
