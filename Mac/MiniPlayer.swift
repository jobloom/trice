import SwiftUI
import TriceCore

/// The mini player, a small window of its own (Window > Mini Player, ⇧⌘M), as in Music: what plays,
/// with its artwork, previous, play or pause and next, its position and the sleep timer. Music set
/// aside while a video plays, or a video while music plays, waits below it with Resume. It keeps
/// the controls at hand while the library window is small, behind other windows or closed.
struct MiniPlayerView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var playback: Playback
    let state: LibraryWindowState

    var body: some View {
        VStack(spacing: 0) {
            if let video = model.videos.first(where: { $0.id == model.nowPlaying }) {
                HStack(spacing: 14) {
                    ItemPicture(model: model, video: video, placeholder: video.isAudio ? "music.note" : "film")
                        .frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.title).font(.headline).lineLimit(1)
                        Text(video.channel ?? model.folder(video.folderID)?.name ?? "Unfiled")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        TimeSlider(model: model, playback: playback)
                    }
                    HStack(spacing: 14) {
                        Button("Previous", systemImage: "backward.end.fill") { model.previous() }
                        Button(playback.isPlaying ? "Pause" : "Play",
                               systemImage: playback.isPlaying ? "pause.fill" : "play.fill") { model.playPause() }
                            .font(.title2)
                        Button("Next", systemImage: "forward.end.fill") { model.next() }
                            .disabled(!model.canGoNext)
                        SleepTimerMenu(model: model)
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).font(.title3)
                }
                .padding(14)
                if let timer = model.sleepTimerDescription {
                    Text(timer)
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 14).padding(.top, -8).padding(.bottom, 8)
                        .accessibilityIdentifier("sleep-timer-status")
                }
            } else if model.setAside == nil {
                Label("Nothing playing", systemImage: "music.note")
                    .foregroundStyle(.secondary)
                    .padding(24)
            }
            if model.setAside != nil {
                if model.nowPlaying != nil { Divider() }
                SetAsideRow(model: model)
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
        .frame(width: 460)
        .onAppear { state.isMiniPlayerOpen = true }
        .onDisappear { state.isMiniPlayerOpen = false }
    }
}
