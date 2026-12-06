import AVKit
import SwiftUI
import TriceCore

struct PlayerScreen: View {
    let video: Video
    @ObservedObject var playback: Playback
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            NativePlayer(controller: playback.controller)
                .background(.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let problem = playback.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout).padding()
            }
            HStack(spacing: 28) {
                Button("Back 10 seconds", systemImage: "gobackward.10") { playback.skip(-10) }
                    .labelStyle(.iconOnly)
                Button("Forward 10 seconds", systemImage: "goforward.10") { playback.skip(10) }
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered).controlSize(.large).padding()
            Text("Playback speed, audio tracks, subtitles and Picture in Picture are in the player controls.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal).padding(.bottom)
        }
        .navigationTitle(video.title).navigationBarTitleDisplayMode(.inline)
        // The player's black runs up under the status bar, so the bar is drawn for a dark
        // background: in light mode its clock and battery were black on black.
        .toolbarBackground(.black, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onChange(of: scenePhase) { _, phase in if phase != .active { playback.persist() } }
        .onAppear { playback.screenAppeared() }
        .onDisappear { playback.screenDisappeared() }
    }
}

private struct NativePlayer: UIViewControllerRepresentable {
    let controller: AVPlayerViewController

    func makeUIViewController(context: Context) -> AVPlayerViewController { controller }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}
