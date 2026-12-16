import AVFoundation
import SwiftUI
#if canImport(MobileVLCKit)
import MobileVLCKit
#endif

/// Embedded MobileVLCKit playback container used automatically for formats not
/// natively supported by AVPlayer (MKV, WebM, AVI, FLV, WMV, OGG, Opus, WMA).
struct VLCFallbackPlayerView: View {
    let file: RemoteFile
    let remoteName: String
    let streamURL: URL
    let subtitleURL: URL?
    let onPlaybackEnded: () -> Void
    let onTapCanvas: () -> Void

    #if canImport(MobileVLCKit)
    @StateObject private var controller = VLCMediaController()
    @State private var isDraggingSlider = false
    @State private var dragSeconds: Double = 0
    @State private var showControls = true
    @State private var hideControlsTask: Task<Void, Never>?

    private static let availableRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VLCVideoSurfaceRepresentable(player: controller.player)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    onTapCanvas()
                    revealControls()
                }

            if showControls {
                VStack {
                    Spacer()

                    VStack(spacing: 12) {
                        HStack(spacing: 10) {
                            Text(formatTime(isDraggingSlider ? dragSeconds : controller.currentSeconds))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white)

                            Slider(
                                value: Binding(
                                    get: { isDraggingSlider ? dragSeconds : controller.currentSeconds },
                                    set: { val in
                                        dragSeconds = val
                                        isDraggingSlider = true
                                    }
                                ),
                                in: 0...max(controller.durationSeconds, 1),
                                onEditingChanged: { editing in
                                    if editing {
                                        dragSeconds = controller.currentSeconds
                                        isDraggingSlider = true
                                        hideControlsTask?.cancel()
                                    } else {
                                        if isDraggingSlider {
                                            controller.seek(toSeconds: dragSeconds)
                                        }
                                        isDraggingSlider = false
                                        revealControls()
                                    }
                                }
                            )
                            .tint(.white)

                            Text(formatTime(controller.durationSeconds))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white)
                        }

                        HStack(spacing: 28) {
                            Button {
                                controller.skip(by: -10)
                                revealControls()
                            } label: {
                                Image(systemName: "gobackward.10")
                                    .font(.title2)
                                    .foregroundStyle(.white)
                            }

                            Button {
                                controller.togglePlayPause()
                                revealControls()
                            } label: {
                                Image(systemName: controller.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                    .font(.system(size: 46))
                                    .foregroundStyle(.white)
                            }

                            Button {
                                controller.skip(by: 10)
                                revealControls()
                            } label: {
                                Image(systemName: "goforward.10")
                                    .font(.title2)
                                    .foregroundStyle(.white)
                            }

                            Menu {
                                ForEach(Self.availableRates, id: \.self) { rate in
                                    Button {
                                        controller.setRate(rate)
                                        revealControls()
                                    } label: {
                                        HStack {
                                            Text(String(format: "%.2gx", rate))
                                            if controller.rate == rate {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Text(String(format: "%.2gx", controller.rate))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showControls)
        .onAppear {
            controller.start(
                url: streamURL,
                subtitleURL: subtitleURL,
                remoteName: remoteName,
                file: file,
                onEnded: onPlaybackEnded
            )
            revealControls()
        }
        .onDisappear {
            hideControlsTask?.cancel()
            controller.stopAndSave()
        }
    }

    private func revealControls() {
        showControls = true
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            showControls = false
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
    #else
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(L10n.t("MobileVLCKit is not included in this build.", "このビルドには MobileVLCKit が含まれていません。"))
                .foregroundStyle(.white)
                .font(.subheadline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }
    #endif
}

#if canImport(MobileVLCKit)
@MainActor
private final class VLCMediaController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    let player = VLCMediaPlayer()

    @Published var isPlaying: Bool = false
    @Published var currentSeconds: Double = 0
    @Published var durationSeconds: Double = 0
    @Published var rate: Float = 1.0

    private var remoteName: String = ""
    private var file: RemoteFile?
    private var onEnded: (() -> Void)?
    private var lastSavedSeconds: Double = 0
    private var pendingResumeSeconds: Double?
    private var didNotifyEnded: Bool = false

    override init() {
        super.init()
        player.delegate = self
    }

    func start(url: URL, subtitleURL: URL?, remoteName: String, file: RemoteFile, onEnded: @escaping () -> Void) {
        self.remoteName = remoteName
        self.file = file
        self.onEnded = onEnded
        self.lastSavedSeconds = 0
        self.didNotifyEnded = false

        if let saved = SecureStateStore.shared.playbackProgress(remoteName: remoteName, path: file.path),
           saved.position >= 3.0 {
            self.pendingResumeSeconds = saved.position
        } else {
            self.pendingResumeSeconds = nil
        }

        let media = VLCMedia(url: url)
        media.addOptions([
            "network-caching": 1500,
            "avcodec-hw": "any"
        ])
        player.media = media
        if let subtitleURL {
            player.addPlaybackSlave(subtitleURL, type: .subtitle, enforce: true)
        }
        player.play()
        isPlaying = true
    }

    func togglePlayPause() {
        if player.isPlaying {
            player.pause()
            isPlaying = false
            persistProgress()
        } else {
            player.play()
            player.rate = rate
            isPlaying = true
        }
    }

    func seek(toSeconds seconds: Double) {
        let clamped = max(0, min(seconds, max(durationSeconds, seconds)))
        player.time = VLCTime(int: Int32(clamped * 1000))
        currentSeconds = clamped
    }

    func skip(by delta: Double) {
        seek(toSeconds: currentSeconds + delta)
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        player.rate = newRate
    }

    func stopAndSave() {
        persistProgress()
        player.stop()
        player.delegate = nil
        isPlaying = false
    }

    private func persistProgress() {
        guard let file, durationSeconds > 5 else { return }
        SecureStateStore.shared.savePlaybackProgress(
            remoteName: remoteName,
            path: file.path,
            position: currentSeconds,
            duration: durationSeconds,
            fileName: file.name,
            mediaKind: file.mediaKind
        )
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let cur = Double(self.player.time.intValue) / 1000.0
            let dur = Double(self.player.media?.length.intValue ?? 0) / 1000.0
            if cur.isFinite && cur >= 0 {
                self.currentSeconds = cur
            }
            if dur.isFinite && dur > 0 {
                self.durationSeconds = dur
                if let resume = self.pendingResumeSeconds, resume < dur - 5.0 {
                    self.pendingResumeSeconds = nil
                    self.seek(toSeconds: resume)
                    self.lastSavedSeconds = resume
                }
            }
            if abs(self.currentSeconds - self.lastSavedSeconds) >= 10.0 {
                self.persistProgress()
                self.lastSavedSeconds = self.currentSeconds
            }
        }
    }

    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPlaying = self.player.isPlaying
            if self.player.state == .ended && !self.didNotifyEnded {
                self.didNotifyEnded = true
                if let file = self.file {
                    SecureStateStore.shared.clearPlaybackProgress(remoteName: self.remoteName, path: file.path)
                }
                self.onEnded?()
            }
        }
    }
}

private struct VLCVideoSurfaceRepresentable: UIViewRepresentable {
    let player: VLCMediaPlayer

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        player.drawable = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if (player.drawable as? UIView) !== uiView {
            player.drawable = uiView
        }
    }
}
#endif
