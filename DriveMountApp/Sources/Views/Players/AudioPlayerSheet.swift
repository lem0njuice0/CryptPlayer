import SwiftUI

struct AudioPlayerSheet: View {
    @EnvironmentObject private var audioPlayer: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    @State private var isDraggingSlider = false
    @State private var dragValue: Double = 0

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientBackground()

                VStack(spacing: 28) {
                    Spacer(minLength: 12)

                    GlassCard(cornerRadius: 28) {
                        ZStack {
                            LinearGradient(
                                colors: [Color.pink.opacity(0.35), Color.purple.opacity(0.35)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: "music.note")
                                .font(.system(size: 84, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.9))
                        }
                        .frame(width: 240, height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }

                    VStack(spacing: 6) {
                        Text(audioPlayer.currentTrack?.name ?? "再生中のトラックなし")
                            .font(.title3.weight(.bold))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        if !audioPlayer.queue.isEmpty {
                            Text("トラック \(audioPlayer.currentIndex + 1) / \(audioPlayer.queue.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                                if !editing {
                                    audioPlayer.seek(to: dragValue)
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

                    HStack(spacing: 42) {
                        Button {
                            audioPlayer.previousTrack()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.title)
                        }
                        .buttonStyle(.plain)

                        Button {
                            audioPlayer.togglePlayPause()
                        } label: {
                            Image(systemName: audioPlayer.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 68))
                                .foregroundStyle(.pink)
                        }
                        .buttonStyle(.plain)

                        Button {
                            audioPlayer.nextTrack()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.title)
                        }
                        .buttonStyle(.plain)
                    }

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
            .navigationTitle("オーディオ再生")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("閉じる") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
