import SwiftUI

struct MiniAudioPlayerBar: View {
    @EnvironmentObject private var audioPlayer: AudioPlayerManager

    var body: some View {
        if let track = audioPlayer.currentTrack {
            GlassCard(cornerRadius: 18) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.pink.opacity(0.18))
                            .frame(width: 40, height: 40)
                        Image(systemName: "music.note")
                            .foregroundStyle(.pink)
                            .font(.system(size: 17, weight: .semibold))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)

                        ProgressView(value: audioPlayer.duration > 0 ? min(max(audioPlayer.currentTime / audioPlayer.duration, 0), 1) : 0)
                            .tint(.pink)
                    }

                    Button {
                        audioPlayer.togglePlayPause()
                    } label: {
                        Image(systemName: audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)

                    Button {
                        audioPlayer.nextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.body)
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(.plain)

                    Button {
                        audioPlayer.stop()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 34)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .onTapGesture {
                audioPlayer.isShowingFullPlayer = true
            }
        }
    }
}
