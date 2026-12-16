import AVFoundation
import AVKit
import SwiftUI

struct VideoPlaybackItem: Identifiable {
    let id = UUID()
    let remoteName: String
    let playlist: [RemoteFile]
    let initialIndex: Int
    var folderFiles: [RemoteFile] = []

    var initialFile: RemoteFile {
        playlist.indices.contains(initialIndex) ? playlist[initialIndex] : playlist[0]
    }
}

@MainActor
private final class VideoPlaybackSession: ObservableObject {
    @Published var currentIndex: Int = 0
    @Published var autoPlayNext: Bool = true
    @Published var subtitlesEnabled: Bool = true
    @Published var subtitleCues: [SubtitleCue] = []
    @Published var activeSubtitleText: String?
    var lastSavedSeconds: Double = 0
    var loadTask: Task<Void, Never>?
    var hideChromeTask: Task<Void, Never>?
}

struct VideoPlayerView: View {
    let item: VideoPlaybackItem
    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var securityPrefs: SecurityPreferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var lang

    @StateObject private var session = VideoPlaybackSession()
    @State private var player: AVPlayer?
    @State private var vlcStreamURL: URL?
    @State private var vlcSubtitleURL: URL?
    @State private var isLoadingTrack: Bool = false
    @State private var errorMessage: String?
    @State private var showOverlayChrome: Bool = true

    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?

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
                    Button(lang.t("Close", "閉じる")) {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let vlcURL = vlcStreamURL, let file = currentFile, !isLoadingTrack {
                VLCFallbackPlayerView(
                    file: file,
                    remoteName: item.remoteName,
                    streamURL: vlcURL,
                    subtitleURL: vlcSubtitleURL,
                    onPlaybackEnded: {
                        if session.autoPlayNext && session.currentIndex + 1 < item.playlist.count {
                            playVideo(at: session.currentIndex + 1)
                        }
                    },
                    onTapCanvas: {
                        revealChromeTemporarily()
                    }
                )
                .id(file.id)
            } else if let player, !isLoadingTrack {
                AVPlayerControllerRepresentable(
                    player: player,
                    updatesNowPlayingInfoCenter: !securityPrefs.hideLockScreenMetadata
                )
                .ignoresSafeArea()
                .simultaneousGesture(
                    TapGesture().onEnded {
                        revealChromeTemporarily()
                    }
                )
            } else {
                ProgressView(lang.t("Preparing stream...", "ストリームを準備中..."))
                    .tint(.white)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // External SRT/VTT subtitle overlay
            if session.subtitlesEnabled, let subText = session.activeSubtitleText, !subText.isEmpty {
                VStack {
                    Spacer()
                    Text(subText)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(.horizontal, 24)
                        .padding(.bottom, 76)
                }
                .allowsHitTesting(false)
            }

            // Minimal, non-overlapping top chrome that auto-fades out alongside native controls.
            // Native AVPlayerViewController handles play/pause, ±10s skip, PiP, and playback speeds.
            if showOverlayChrome || errorMessage != nil || isLoadingTrack {
                HStack(spacing: 10) {
                    Button {
                        saveCurrentProgress()
                        cleanupPlayer()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.ultraThinMaterial, in: Circle())
                    }

                    if let file = currentFile {
                        HStack(spacing: 6) {
                            Text(file.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if item.playlist.count > 1 {
                                Text("(\(session.currentIndex + 1)/\(item.playlist.count))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                    }

                    Spacer(minLength: 4)

                    if !session.subtitleCues.isEmpty {
                        Button {
                            session.subtitlesEnabled.toggle()
                            revealChromeTemporarily()
                        } label: {
                            Image(systemName: session.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(session.subtitlesEnabled ? Color.yellow : Color.white.opacity(0.75))
                                .frame(width: 34, height: 34)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                    }

                    if item.playlist.count > 1 {
                        HStack(spacing: 2) {
                            Button {
                                revealChromeTemporarily()
                                playVideo(at: session.currentIndex - 1)
                            } label: {
                                Image(systemName: "backward.end.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 32, height: 32)
                            }
                            .disabled(session.currentIndex <= 0)
                            .opacity(session.currentIndex <= 0 ? 0.35 : 1)

                            Button {
                                revealChromeTemporarily()
                                playVideo(at: session.currentIndex + 1)
                            } label: {
                                Image(systemName: "forward.end.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 32, height: 32)
                            }
                            .disabled(session.currentIndex + 1 >= item.playlist.count)
                            .opacity(session.currentIndex + 1 >= item.playlist.count ? 0.35 : 1)

                            Button {
                                session.autoPlayNext.toggle()
                                revealChromeTemporarily()
                            } label: {
                                Image(systemName: session.autoPlayNext ? "repeat.circle.fill" : "repeat.circle")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(session.autoPlayNext ? Color.blue : Color.white.opacity(0.7))
                                    .frame(width: 32, height: 32)
                            }
                        }
                        .padding(.horizontal, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 52) // Below AVPlayerViewController's top control buttons so they never overlap
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showOverlayChrome)
        .onAppear {
            bridge.isVideoPlaying = true
            session.currentIndex = item.initialIndex
            playVideo(at: item.initialIndex)
            revealChromeTemporarily()
        }
        .onDisappear {
            session.hideChromeTask?.cancel()
            saveCurrentProgress()
            cleanupPlayer()
            bridge.isVideoPlaying = false
        }
    }

    private func revealChromeTemporarily() {
        showOverlayChrome = true
        session.hideChromeTask?.cancel()
        session.hideChromeTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            showOverlayChrome = false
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
        vlcStreamURL = nil
        vlcSubtitleURL = nil
        session.lastSavedSeconds = 0
        session.subtitleCues = []
        session.activeSubtitleText = nil

        let playbackSession = session
        playbackSession.loadTask?.cancel()
        playbackSession.loadTask = Task {
            do {
                let url = try await bridge.ensureStreamURL(for: targetFile)
                if Task.isCancelled { return }
                configureAudioSessionForVideo()

                // Hybrid routing: use MobileVLCKit for MKV / WebM / AVI / FLV / WMV / OGG / Opus / WMA
                if targetFile.requiresVLCFallback {
                    let subFile = SubtitleParser.findMatchingSubtitle(for: targetFile, in: item.folderFiles)
                    self.vlcSubtitleURL = subFile.flatMap { bridge.streamURL(for: $0) }
                    self.vlcStreamURL = url
                    self.isLoadingTrack = false
                    revealChromeTemporarily()
                    return
                }

                // Auto-detect matching external .srt / .vtt subtitle in the same folder.
                if let subFile = SubtitleParser.findMatchingSubtitle(for: targetFile, in: item.folderFiles),
                   let subURL = bridge.streamURL(for: subFile),
                   let subData = try? await TempCacheManager.shared.fetchPreviewData(from: subURL, maxBytes: 2 * 1024 * 1024),
                   let subRaw = String(data: subData, encoding: .utf8) ?? String(data: subData, encoding: .shiftJIS) {
                    let parsedCues = await Task.detached(priority: .utility) {
                        SubtitleParser.parse(subRaw)
                    }.value
                    if !Task.isCancelled {
                        playbackSession.subtitleCues = parsedCues
                    }
                }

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

                let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
                let observer = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
                    let secs = time.seconds
                    Task { @MainActor in
                        guard secs.isFinite else { return }
                        if !playbackSession.subtitleCues.isEmpty {
                            let nextText = SubtitleParser.activeCueText(at: secs, in: playbackSession.subtitleCues)
                            if playbackSession.activeSubtitleText != nextText {
                                playbackSession.activeSubtitleText = nextText
                            }
                        }
                        if abs(secs - playbackSession.lastSavedSeconds) >= 10.0 {
                            if let dur = avPlayer.currentItem?.duration.seconds, dur.isFinite, dur > 5 {
                                SecureStateStore.shared.savePlaybackProgress(
                                    remoteName: item.remoteName,
                                    path: targetFile.path,
                                    position: secs,
                                    duration: dur,
                                    fileName: targetFile.name,
                                    mediaKind: .video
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
                avPlayer.play()
                revealChromeTemporarily()
            } catch {
                if Task.isCancelled { return }
                self.errorMessage = error.localizedDescription
                self.isLoadingTrack = false
            }
        }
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
        controller.speeds = [
            AVPlaybackSpeed(rate: 0.5, localizedName: "0.5x"),
            AVPlaybackSpeed(rate: 0.75, localizedName: "0.75x"),
            AVPlaybackSpeed(rate: 1.0, localizedName: "1.0x"),
            AVPlaybackSpeed(rate: 1.25, localizedName: "1.25x"),
            AVPlaybackSpeed(rate: 1.5, localizedName: "1.5x"),
            AVPlaybackSpeed(rate: 2.0, localizedName: "2.0x")
        ]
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
