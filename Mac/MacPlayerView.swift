import AVKit
import SwiftUI
import TriceCore

/// The detail of the window while an item plays: AVKit's player view with its Picture in Picture
/// and full-screen buttons, plus 10-second skips and Close in the toolbar.
struct MacPlayerView: View {
    let video: Video
    @ObservedObject var playback: Playback
    /// Closes the player, as Controls > Stop does.
    let close: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        PlayerViewHost(playback: playback)
            .background(.black)
            .overlay(alignment: .bottom) {
                if let problem = playback.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding()
                }
            }
            .navigationTitle(video.title)
            .toolbar {
                ToolbarItemGroup {
                    Button("Back 10 Seconds", systemImage: "gobackward.10") { playback.skip(-10) }
                        .help("Back 10 seconds (\(Shortcuts.skipBack.press.symbols))")
                    Button("Forward 10 Seconds", systemImage: "goforward.10") { playback.skip(10) }
                        .help("Forward 10 seconds (\(Shortcuts.skipForward.press.symbols))")
                    Button("Close Player", systemImage: "xmark.circle", action: close)
                        .help("Close the player (\(Shortcuts.stop.press.symbols))")
                }
            }
            .onChange(of: scenePhase) { _, phase in if phase != .active { playback.persist() } }
            .onAppear { playback.screenAppeared() }
            .onDisappear { playback.screenDisappeared() }
    }
}

/// Shows the playback's own `AVPlayerView`, which outlives this view so that Picture in Picture
/// can return to it.
private struct PlayerViewHost: NSViewRepresentable {
    let playback: Playback

    func makeNSView(context: Context) -> AVPlayerView { playback.playerView }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}
