import SwiftUI

struct AudioPlayerSheet: View {
    @EnvironmentObject private var audioPlayer: AudioPlayerManager
    @EnvironmentObject private var bridge: RcloneBridgeService
    @EnvironmentObject private var stateStore: SecureStateStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var lang

    @State private var isDraggingSlider = false
    @State private var dragValue: Double = 0

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientBackground()

                VStack(spacing: 22) {
                    Spacer(minLength: 8)

                    GlassCard(cornerRadius: 28) {
                        ZStack {
                            LinearGradient(
                                colors: [Color.pink.opacity(0.35), Color.purple.opacity(0.35)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: "music.note")
                                .font(.system(size: 76, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                        }
                        .frame(width: 210, height: 210)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }

                    VStack(spacing: 6) {
                        Text(audioPlayer.currentTrack?.name ?? lang.t("No track playing", "再生中のトラックなし"))
                            .font(.title3.weight(.bold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        HStack(spacing: 10) {
                            if !audioPlayer.queue.isEmpty {
                                Text(lang.t("Track \(audioPlayer.currentIndex + 1) / \(audioPlayer.queue.count)", "トラック \(audioPlayer.currentIndex + 1) / \(audioPlayer.queue.count)"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let remaining = audioPlayer.sleepTimerRemainingSeconds {
                                Label(formatTime(Double(remaining)), systemImage: "moon.zzz.fill")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.indigo)
                            } else if audioPlayer.sleepTimerOption == .endOfTrack {
                                Label(lang.t("Stop after track", "曲終了後停止"), systemImage: "moon.zzz.fill")
                                    .font(.caption)
                                    .foregroundStyle(.indigo)
                            }
                        }
                    }
                    .padding(.horizontal, 24)

                    VStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { isDraggingSlider ? dragValue : audioPlayer.currentTime },
                                set: { newVal in
                                    dragValue = newVal
                                    isDraggingSlider = true
                                }
                            ),
                            in: 0...max(audioPlayer.duration, 1),
                            onEditingChanged: { editing in
                                if editing {
                                    dragValue = audioPlayer.currentTime
                                    isDraggingSlider = true
                                } else {
                                    if isDraggingSlider {
                                        audioPlayer.seek(to: dragValue)
                                    }
                                    isDraggingSlider = false
                                }
                            }
                        )
                        .tint(.pink)

                        HStack {
                            Text(formatTime(isDraggingSlider ? dragValue : audioPlayer.currentTime))
                            Spacer()
                            Text(formatTime(audioPlayer.duration))
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 28)

                    // Primary playback controls
                    HStack(spacing: 26) {
                        Button {
                            audioPlayer.previousTrack()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.title2)
                        }
                        .buttonStyle(.plain)

                        Button {
                            audioPlayer.skip(by: -15)
                        } label: {
                            Image(systemName: "gobackward.15")
                                .font(.title2)
                        }
                        .buttonStyle(.plain)

                        Button {
                            audioPlayer.togglePlayPause()
                        } label: {
                            Image(systemName: audioPlayer.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 64))
                                .foregroundStyle(.pink)
                        }
                        .buttonStyle(.plain)

                        Button {
                            audioPlayer.skip(by: 15)
                        } label: {
                            Image(systemName: "goforward.15")
                                .font(.title2)
                        }
                        .buttonStyle(.plain)

                        Button {
                            audioPlayer.nextTrack(userInitiated: true)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.title2)
                        }
                        .buttonStyle(.plain)
                    }

                    // Secondary controls: Shuffle, Rate, Sleep Timer, Repeat, Favorite
                    GlassCard(cornerRadius: 16) {
                        HStack(spacing: 0) {
                            Button {
                                audioPlayer.toggleShuffle()
                            } label: {
                                Image(systemName: "shuffle")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(audioPlayer.isShuffleEnabled ? .pink : .secondary)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }
                            .buttonStyle(.plain)

                            Menu {
                                ForEach(AudioPlayerManager.availableRates, id: \.self) { rate in
                                    Button {
                                        audioPlayer.setPlaybackRate(rate)
                                    } label: {
                                        HStack {
                                            Text(formatRate(rate))
                                            if audioPlayer.playbackRate == rate {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Text(formatRate(audioPlayer.playbackRate))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(audioPlayer.playbackRate != 1.0 ? .pink : .secondary)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }

                            Menu {
                                Button(lang.t("Off", "オフ")) { audioPlayer.setSleepTimer(.off) }
                                Button(lang.t("In 15 min", "15分後")) { audioPlayer.setSleepTimer(.minutes(15)) }
                                Button(lang.t("In 30 min", "30分後")) { audioPlayer.setSleepTimer(.minutes(30)) }
                                Button(lang.t("In 45 min", "45分後")) { audioPlayer.setSleepTimer(.minutes(45)) }
                                Button(lang.t("In 60 min", "60分後")) { audioPlayer.setSleepTimer(.minutes(60)) }
                                Button(lang.t("End of track", "この曲の終了後")) { audioPlayer.setSleepTimer(.endOfTrack) }
                            } label: {
                                Image(systemName: "moon.zzz")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(audioPlayer.sleepTimerOption != .off ? .indigo : .secondary)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }

                            Button {
                                audioPlayer.cycleRepeatMode()
                            } label: {
                                Image(systemName: audioPlayer.repeatMode.symbolName)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(audioPlayer.repeatMode != .off ? .pink : .secondary)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                            }
                            .buttonStyle(.plain)

                            if let track = audioPlayer.currentTrack, let remoteName = bridge.selectedRemote?.name {
                                let isFav = stateStore.isFavorite(remoteName: remoteName, path: track.path)
                                Button {
                                    stateStore.toggleFavorite(remoteName: remoteName, file: track)
                                } label: {
                                    Image(systemName: isFav ? "star.fill" : "star")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(isFav ? .yellow : .secondary)
                                        .frame(maxWidth: .infinity, minHeight: 40)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .padding(.horizontal, 24)

                    if let errorMessage = audioPlayer.errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }

                    Spacer()
                }
            }
            .navigationTitle(lang.t("Audio Player", "オーディオ再生"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(lang.t("Close", "閉じる")) {
                        dismiss()
                    }
                }
            }
        }
    }

    private func formatRate(_ rate: Float) -> String {
        rate == floor(rate) ? String(format: "%.1fx", rate) : String(format: "%.2gx", rate)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
