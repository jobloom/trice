import AVKit
import SwiftUI
import TriceCore

/// The detail of the window while an item is in the player: the video in AVKit's view with its
/// inline controls, or for an item without a picture its artwork and position, with the transport
/// bar below, Up Next over it, and Full Screen and Close in the toolbar. It stays on screen from one
/// item to the next, so full screen and Picture in Picture carry over.
struct MacPlayerView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var playback: Playback
    let video: Video
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                PlayerViewHost(playback: playback)
                    .background(.black)
                    // An item without a picture keeps the player's view, which plays it, out of sight.
                    .opacity(video.isAudio ? 0 : 1)
                if video.isAudio { MusicPanel(model: model, playback: playback, video: video) }
            }
            .overlay(alignment: .bottomTrailing) {
                if let upNext = model.upNext {
                    UpNextCard(model: model, upNext: upNext)
                } else if model.reachedEnd {
                    EndOfQueueCard(model: model)
                }
            }
            .overlay(alignment: .bottom) {
                if let problem = playback.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding()
                }
            }
            TransportBar(model: model, playback: playback, video: video)
        }
        .navigationTitle(video.title)
        .toolbar {
            ToolbarItemGroup {
                // AVKit's own full screen button is off: the window goes full screen, with the
                // player alone in it, as with View > Enter Full Screen.
                Button("Enter Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { toggleFullScreen() }
                    .help("Full screen (⌃⌘F)")
                    .accessibilityIdentifier("enter-full-screen")
                Button("Close Player", systemImage: "xmark.circle") { model.stop() }
                    .help("Close the player (\(Shortcuts.stop.press.symbols))")
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { playback.persist() } }
        .onAppear { playback.screenAppeared() }
        .onDisappear { playback.screenDisappeared() }
    }

    private func toggleFullScreen() {
        NSApp.windows.first { $0.identifier == LibraryWindowState.windowIdentifier }?.toggleFullScreen(nil)
    }
}

/// Shows the playback's own `AVPlayerView`, which outlives this view so that Picture in Picture
/// can return to it.
private struct PlayerViewHost: NSViewRepresentable {
    let playback: Playback

    func makeNSView(context: Context) -> AVPlayerView { playback.playerView }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}
