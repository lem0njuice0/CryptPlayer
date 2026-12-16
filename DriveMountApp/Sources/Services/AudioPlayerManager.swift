import AVFoundation
import Combine
import Foundation
import MediaPlayer

enum RepeatMode: String, CaseIterable {
    case off
    case all
    case one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    var symbolName: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var label: String {
        switch self {
        case .off: return L10n.t("Repeat Off", "リピートオフ")
        case .all: return L10n.t("Repeat All", "全曲リピート")
        case .one: return L10n.t("Repeat One", "1曲リピート")
        }
    }
}

enum SleepTimerOption: Equatable, Hashable {
    case off
    case minutes(Int)
    case endOfTrack

    var label: String {
        switch self {
        case .off: return L10n.t("Off", "オフ")
        case .minutes(let m): return L10n.t("In \(m) min", "\(m)分後")
        case .endOfTrack: return L10n.t("End of track", "この曲の終了後")
        }
    }
}

@MainActor
final class AudioPlayerManager: ObservableObject {
    static let availableRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    @Published private(set) var currentTrack: RemoteFile?
    @Published private(set) var queue: [RemoteFile] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published var isShowingFullPlayer: Bool = false
    @Published var errorMessage: String?

    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var isShuffleEnabled: Bool = false
    @Published private(set) var playbackRate: Float = 1.0
    @Published private(set) var sleepTimerOption: SleepTimerOption = .off
    @Published private(set) var sleepTimerRemainingSeconds: Int?

    private var originalQueue: [RemoteFile] = []
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var prefsCancellable: AnyCancellable?
    private var sleepTimerTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var activeStreamURL: URL?
    private var lastSavedProgressTime: Double = 0
    private var activeRemoteName: String = ""
    private weak var bridge: RcloneBridgeService?

    init() {
        setupRemoteCommandCenter()
        setupAudioSessionObservers()
        prefsCancellable = SecurityPreferences.shared.$hideLockScreenMetadata
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.updateNowPlayingInfo()
                }
            }
    }

    deinit {
        sleepTimerTask?.cancel()
        loadTask?.cancel()
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    func play(track: RemoteFile, in tracks: [RemoteFile], bridge: RcloneBridgeService) {
        persistCurrentProgress()
        self.bridge = bridge
        self.activeRemoteName = bridge.selectedRemote?.name ?? ""

        let audioQueue = tracks.filter { $0.mediaKind == .audio && !$0.requiresVLCFallback }
        let baseQueue = audioQueue.contains(track) ? audioQueue : [track]
        self.originalQueue = baseQueue

        if isShuffleEnabled {
            var shuffled = baseQueue.filter { $0.id != track.id }.shuffled()
            shuffled.insert(track, at: 0)
            self.queue = shuffled
            self.currentIndex = 0
        } else {
            self.queue = baseQueue
            self.currentIndex = baseQueue.firstIndex(of: track) ?? 0
        }

        scheduleTrackLoad()
    }

    private func scheduleTrackLoad(resumeOverride: Double? = nil) {
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            await self?.loadAndPlayCurrentTrack(resumeOverride: resumeOverride)
        }
    }

    func togglePlayPause() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            persistCurrentProgress()
            updateNowPlayingInfo()
            return
        }

        // If the loopback server restarted while paused (new ephemeral port/token),
        // seamlessly reload the current track at the exact paused timestamp.
        if let track = currentTrack, let bridge {
            let latestURL = bridge.streamURL(for: track)
            if latestURL == nil || latestURL != activeStreamURL {
                scheduleTrackLoad(resumeOverride: currentTime)
                return
            }
        }

        configureAudioSession()
        player.playImmediately(atRate: playbackRate)
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        guard let player, isPlaying else { return }
        player.pause()
        isPlaying = false
        persistCurrentProgress()
        updateNowPlayingInfo()
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if let player, isPlaying {
            player.rate = rate
        }
        updateNowPlayingInfo()
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    func toggleShuffle() {
        isShuffleEnabled.toggle()
        guard let current = currentTrack else { return }

        if isShuffleEnabled {
            var shuffled = originalQueue.filter { $0.id != current.id }.shuffled()
            shuffled.insert(current, at: 0)
            self.queue = shuffled
            self.currentIndex = 0
        } else {
            self.queue = originalQueue
            self.currentIndex = originalQueue.firstIndex(of: current) ?? 0
        }
    }

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerOption = option
        sleepTimerRemainingSeconds = nil

        switch option {
        case .off, .endOfTrack:
            break
        case .minutes(let mins):
            let totalSeconds = mins * 60
            sleepTimerRemainingSeconds = totalSeconds
            sleepTimerTask = Task { [weak self] in
                var remaining = totalSeconds
                while remaining > 0 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { return }
                    remaining -= 1
                    self?.sleepTimerRemainingSeconds = remaining
                }
                guard !Task.isCancelled else { return }
                self?.pause()
                self?.sleepTimerOption = .off
                self?.sleepTimerRemainingSeconds = nil
            }
        }
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func nextTrack(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }
        persistCurrentProgress()

        if !userInitiated && sleepTimerOption == .endOfTrack {
            pause()
            sleepTimerOption = .off
            return
        }

        if !userInitiated && repeatMode == .one {
            seek(to: 0)
            player?.playImmediately(atRate: playbackRate)
            isPlaying = true
            updateNowPlayingInfo()
            return
        }

        if currentIndex + 1 < queue.count {
            currentIndex += 1
            scheduleTrackLoad()
        } else if repeatMode == .all {
            currentIndex = 0
            scheduleTrackLoad()
        } else {
            stop()
        }
    }

    func previousTrack() {
        guard !queue.isEmpty else { return }
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        persistCurrentProgress()
        if currentIndex > 0 {
            currentIndex -= 1
            scheduleTrackLoad()
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
            scheduleTrackLoad()
        } else {
            seek(to: 0)
        }
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let upperBound = duration > 0 ? duration : max(seconds, 0)
        let clamped = max(0, min(seconds, upperBound))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.currentTime = clamped
                self?.updateNowPlayingInfo()
            }
        }
    }

    func stop() {
        persistCurrentProgress()
        loadTask?.cancel()
        loadTask = nil
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerOption = .off
        sleepTimerRemainingSeconds = nil

        cleanupPlayer()
        activeStreamURL = nil
        currentTrack = nil
        queue = []
        originalQueue = []
        currentIndex = 0
        isPlaying = false
        currentTime = 0
        duration = 0
        isShowingFullPlayer = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Private

    private func loadAndPlayCurrentTrack(resumeOverride: Double? = nil) async {
        guard queue.indices.contains(currentIndex), let bridge else { return }
        let track = queue[currentIndex]
        errorMessage = nil
        lastSavedProgressTime = 0

        do {
            let url = try await bridge.ensureStreamURL(for: track)
            if Task.isCancelled { return }
            configureAudioSession()
            cleanupPlayer()

            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            item.audioTimePitchAlgorithm = .timeDomain
            item.preferredForwardBufferDuration = 10.0
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.automaticallyWaitsToMinimizeStalling = true

            self.activeStreamURL = url
            self.player = newPlayer
            self.currentTrack = track
            self.currentTime = 0
            self.duration = 0

            // Resume from explicit paused position (after server restart) or encrypted saved position.
            let targetResume: Double?
            if let override = resumeOverride, override > 0.5 {
                targetResume = override
            } else if !activeRemoteName.isEmpty,
                      let saved = SecureStateStore.shared.playbackProgress(remoteName: activeRemoteName, path: track.path),
                      saved.position >= 3.0 {
                targetResume = saved.position
            } else {
                targetResume = nil
            }

            if let targetResume {
                let resumeTime = CMTime(seconds: targetResume, preferredTimescale: 600)
                await newPlayer.seek(to: resumeTime, toleranceBefore: .zero, toleranceAfter: .zero)
                if Task.isCancelled {
                    cleanupPlayer()
                    return
                }
                self.currentTime = targetResume
                self.lastSavedProgressTime = targetResume
            }

            // Update UI at 1 Hz to reduce main-thread wakeups; do NOT hammer
            // MPNowPlayingInfoCenter periodically (iOS extrapolates elapsed time).
            let interval = CMTime(seconds: 1.0, preferredTimescale: 600)
            self.timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                Task { @MainActor in
                    guard let self else { return }
                    let secs = time.seconds
                    if secs.isFinite {
                        self.currentTime = secs
                        if abs(secs - self.lastSavedProgressTime) >= 10.0 {
                            self.persistCurrentProgress()
                            self.lastSavedProgressTime = secs
                        }
                    }
                    if let itemDuration = self.player?.currentItem?.duration.seconds,
                       itemDuration.isFinite, itemDuration > 0,
                       abs(self.duration - itemDuration) > 0.5 {
                        self.duration = itemDuration
                        self.updateNowPlayingInfo()
                    }
                }
            }

            self.endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if let finishedTrack = self.currentTrack, !self.activeRemoteName.isEmpty {
                        SecureStateStore.shared.clearPlaybackProgress(remoteName: self.activeRemoteName, path: finishedTrack.path)
                    }
                    self.nextTrack(userInitiated: false)
                }
            }

            newPlayer.playImmediately(atRate: playbackRate)
            self.isPlaying = true
            updateNowPlayingInfo()
        } catch {
            self.errorMessage = error.localizedDescription
            self.isPlaying = false
        }
    }

    private func persistCurrentProgress() {
        guard let track = currentTrack, !activeRemoteName.isEmpty, duration > 5 else { return }
        SecureStateStore.shared.savePlaybackProgress(
            remoteName: activeRemoteName,
            path: track.path,
            position: currentTime,
            duration: duration
        )
    }

    private func cleanupPlayer() {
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

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            errorMessage = L10n.t("Failed to initialize audio session: \(error.localizedDescription)", "オーディオセッションの初期化に失敗しました: \(error.localizedDescription)")
        }
    }

    private func setupAudioSessionObservers() {
        let nc = NotificationCenter.default

        interruptionObserver = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    self.pause()
                case .ended:
                    if let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt {
                        let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                        if options.contains(.shouldResume), let player = self.player {
                            self.configureAudioSession()
                            player.playImmediately(atRate: self.playbackRate)
                            self.isPlaying = true
                            self.updateNowPlayingInfo()
                        }
                    }
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let reasonValue = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue),
                  reason == .oldDeviceUnavailable else { return }

            Task { @MainActor in
                self?.pause()
            }
        }
    }

    private func setupRemoteCommandCenter() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == false {
                    self?.togglePlayPause()
                }
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == true {
                    self?.togglePlayPause()
                }
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.nextTrack(userInitiated: true)
            }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.previousTrack()
            }
            return .success
        }

        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.skip(by: 15)
            }
            return .success
        }

        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.skip(by: -15)
            }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in
                self?.seek(to: posEvent.positionTime)
            }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else { return }
        let title = SecurityPreferences.shared.hideLockScreenMetadata ? L10n.t("Audio Playing", "オーディオ再生中") : track.name
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
