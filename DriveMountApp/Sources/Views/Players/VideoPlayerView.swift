import AVFoundation
import AVKit
import SwiftUI

struct VideoPlaybackItem: Identifiable {
    let id = UUID()
    let remoteName: String
    let playlist: [RemoteFile]
    let initialIndex: Int

    var initialFile: RemoteFile {
        playlist.indices.contains(initialIndex) ? playlist[initialIndex] : playlist[0]
    }
}

@MainActor
private final class VideoPlaybackSession: ObservableObject {
    @Published var currentIndex: Int = 0
    @Published var autoPlayNext: Bool = true
    var lastSavedSeconds: Double = 0
    var loadTask: Task<Void, Never>?
}

struct VideoPlayerView: View {
    let item: VideoPlaybackItem
    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var securityPrefs: SecurityPreferences
    @Environment(\.dismiss) private var dismiss

    @StateObject private var session = VideoPlaybackSession()
    @State private var player: AVPlayer?
    @State private var playbackRate: Float = 1.0
    @State private var isLoadingTrack: Bool = false
    @State private var errorMessage: String?

    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?

    private static let availableRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    private var currentFile: RemoteFile? {
        item.playlist.indices.contains(session.currentIndex) ? item.playlist[session.currentIndex] : nil
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            if let errorMessage {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("閉じる") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if let player, !isLoadingTrack {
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

            // Compact top overlay toolbar
            HStack(spacing: 10) {
                if let file = currentFile {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if item.playlist.count > 1 {
                            Text("\(session.currentIndex + 1) / \(item.playlist.count)")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                }

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    if item.playlist.count > 1 {
                        Button {
                            playVideo(at: session.currentIndex - 1)
                        } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                        }
                        .disabled(session.currentIndex <= 0)
                        .opacity(session.currentIndex <= 0 ? 0.35 : 1)

                        Button {
                            playVideo(at: session.currentIndex + 1)
                        } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                        }
                        .disabled(session.currentIndex + 1 >= item.playlist.count)
                        .opacity(session.currentIndex + 1 >= item.playlist.count ? 0.35 : 1)
                    }

                    Button {
                        skip(by: -10)
                    } label: {
                        Image(systemName: "gobackward.10")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                    }

                    Button {
                        skip(by: 10)
                    } label: {
                        Image(systemName: "goforward.10")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                    }

                    Menu {
                        Section("再生速度") {
                            ForEach(Self.availableRates, id: \.self) { rate in
                                Button {
                                    setRate(rate)
                                } label: {
                                    HStack {
                                        Text(formatRate(rate))
                                        if playbackRate == rate {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                        if item.playlist.count > 1 {
                            Section("連続再生") {
                                Button {
                                    session.autoPlayNext.toggle()
                                } label: {
                                    HStack {
                                        Text("次の動画を自動再生")
                                        if session.autoPlayNext {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(formatRate(playbackRate))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .frame(height: 32)
                    }
                }
                .padding(.horizontal, 6)
                .background(.ultraThinMaterial, in: Capsule())

                Button {
                    saveCurrentProgress()
                    cleanupPlayer()
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial, in: Circle())
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
        }
        .onAppear {
            bridge.isVideoPlaying = true
            session.currentIndex = item.initialIndex
            playVideo(at: item.initialIndex)
        }
        .onDisappear {
            saveCurrentProgress()
            cleanupPlayer()
            bridge.isVideoPlaying = false
        }
    }

    private func playVideo(at index: Int) {
        guard item.playlist.indices.contains(index) else { return }
        saveCurrentProgress()
        cleanupPlayer()

        session.currentIndex = index
        let targetFile = item.playlist[index]
        isLoadingTrack = true
        errorMessage = nil
        session.lastSavedSeconds = 0

        let playbackSession = session
        playbackSession.loadTask?.cancel()
        playbackSession.loadTask = Task {
            do {
                let url = try await bridge.ensureStreamURL(for: targetFile)
                if Task.isCancelled { return }
                configureAudioSessionForVideo()

                let asset = AVURLAsset(url: url)
                let playerItem = AVPlayerItem(asset: asset)
                playerItem.audioTimePitchAlgorithm = .timeDomain
                playerItem.preferredForwardBufferDuration = 15.0
                let avPlayer = AVPlayer(playerItem: playerItem)
                avPlayer.automaticallyWaitsToMinimizeStalling = true

                if let saved = SecureStateStore.shared.playbackProgress(remoteName: item.remoteName, path: targetFile.path),
                   saved.position >= 3.0 {
                    let resumeCM = CMTime(seconds: saved.position, preferredTimescale: 600)
                    await avPlayer.seek(to: resumeCM, toleranceBefore: .zero, toleranceAfter: .zero)
                    if Task.isCancelled { return }
                    playbackSession.lastSavedSeconds = saved.position
                }

                if Task.isCancelled { return }

                let interval = CMTime(seconds: 2.0, preferredTimescale: 600)
                let observer = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
                    let secs = time.seconds
                    Task { @MainActor in
                        if secs.isFinite && abs(secs - playbackSession.lastSavedSeconds) >= 10.0 {
                            if let dur = avPlayer.currentItem?.duration.seconds, dur.isFinite, dur > 5 {
                                SecureStateStore.shared.savePlaybackProgress(
                                    remoteName: item.remoteName,
                                    path: targetFile.path,
                                    position: secs,
                                    duration: dur
                                )
                                playbackSession.lastSavedSeconds = secs
                            }
                        }
                    }
                }

                let endObs = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: playerItem,
                    queue: .main
                ) { _ in
                    Task { @MainActor in
                        SecureStateStore.shared.clearPlaybackProgress(remoteName: item.remoteName, path: targetFile.path)
                        if playbackSession.autoPlayNext && playbackSession.currentIndex + 1 < item.playlist.count {
                            playVideo(at: playbackSession.currentIndex + 1)
                        }
                    }
                }

                self.timeObserver = observer
                self.endObserver = endObs
                self.player = avPlayer
                self.isLoadingTrack = false
                avPlayer.playImmediately(atRate: playbackRate)
            } catch {
                if Task.isCancelled { return }
                self.errorMessage = error.localizedDescription
                self.isLoadingTrack = false
            }
        }
    }

    private func setRate(_ rate: Float) {
        playbackRate = rate
        if let player, player.timeControlStatus == .playing {
            player.rate = rate
        }
    }

    private func skip(by seconds: Double) {
        guard let player else { return }
        let current = player.currentTime().seconds
        guard current.isFinite else { return }
        let dur = player.currentItem?.duration.seconds ?? .infinity
        let upper = dur.isFinite ? dur : max(current + seconds, 0)
        let target = max(0, min(current + seconds, upper))
        let cmTime = CMTime(seconds: target, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func saveCurrentProgress() {
        guard let player, let file = currentFile else { return }
        let pos = player.currentTime().seconds
        let dur = player.currentItem?.duration.seconds ?? 0
        guard pos.isFinite, dur.isFinite, dur > 5 else { return }
        SecureStateStore.shared.savePlaybackProgress(
            remoteName: item.remoteName,
            path: file.path,
            position: pos,
            duration: dur
        )
    }

    private func cleanupPlayer() {
        session.loadTask?.cancel()
        session.loadTask = nil
        if let observer = timeObserver, let player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player = nil
    }

    private func configureAudioSessionForVideo() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    private func formatRate(_ rate: Float) -> String {
        rate == floor(rate) ? String(format: "%.1fx", rate) : String(format: "%.2gx", rate)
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
