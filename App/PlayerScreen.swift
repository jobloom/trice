import AVKit
import SwiftUI
import TriceCore

/// The player on iPhone and iPad: the video in AVKit's controller, or for an item without a picture
/// its artwork and position, with Up Next over it and the transport bar below, which names the item.
/// The controller is the same for every item, so Picture in Picture carries over to the next one.
///
/// With `fillsScreen`, on an iPhone in landscape, the video fills the screen with AVKit's own
/// controls, as in TV and Photos: the navigation bar, the status bar and the transport bar make way,
/// Up Next still counts down over the video, and turning back to portrait brings the bars back.
struct PlayerScreen: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var playback: Playback
    let video: Video
    var fillsScreen = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                NativePlayer(controller: playback.controller)
                    .background(.black)
                    // Edge to edge while it fills the screen: AVKit keeps its own controls clear of
                    // the screen's corners and the Dynamic Island.
                    .ignoresSafeArea(edges: fillsScreen ? .all : [])
                    // An item without a picture keeps the controller, which plays it, out of sight.
                    .opacity(video.isAudio ? 0 : 1)
                if video.isAudio { MusicPanel(model: model, playback: playback, video: video) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if let upNext = model.upNext {
                    UpNextCard(model: model, upNext: upNext)
                } else if model.reachedEnd {
                    EndOfQueueCard(model: model)
                }
            }
            .overlay(alignment: .top) {
                if fillsScreen, let problem = playback.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding(20)
                }
            }
            if !fillsScreen {
                if let problem = playback.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout).padding()
                }
                TransportBar(model: model, playback: playback, video: video)
            }
        }
        // The transport bar names the item, so the navigation bar holds only Back and the item's menu.
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        // A video's black runs up under the status bar, so the bar is drawn for a dark background:
        // in light mode its clock and battery were black on black.
        .toolbarBackground(video.isAudio ? Color.clear : Color.black, for: .navigationBar)
        .toolbarColorScheme(video.isAudio ? nil : .dark, for: .navigationBar)
        .toolbar(fillsScreen ? .hidden : .automatic, for: .navigationBar)
        .statusBarHidden(fillsScreen)
        .persistentSystemOverlays(fillsScreen ? .hidden : .automatic)
        .onChange(of: scenePhase) { _, phase in if phase != .active { playback.persist() } }
        .onAppear { playback.screenAppeared() }
        .onDisappear { playback.screenDisappeared() }
    }
}

/// What plays, at the bottom of the lists while the player is not on screen: tap it for the player.
struct MiniPlayerBar: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var playback: Playback
    let video: Video
    let open: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            // Music set aside while a video plays, or a video while music plays.
            if model.setAside != nil {
                SetAsideRow(model: model, compact: true)
                Divider()
            }
            row
        }
        .padding(.horizontal).padding(.vertical, 10)
        .background(.bar)
    }

    private var row: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    ItemPicture(model: model, video: video, placeholder: video.isAudio ? "music.note" : "film")
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(video.channel ?? model.folder(video.folderID)?.name ?? "Unfiled")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the player")
            .accessibilityIdentifier("mini-player")
            Button(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill") {
                model.playPause()
            }
            Button("Next", systemImage: "forward.end.fill") { model.next() }
                .disabled(!model.canGoNext)
            SleepTimerMenu(model: model)
            Button("Close", systemImage: "xmark") { model.stop() }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
    }
}

private struct NativePlayer: UIViewControllerRepresentable {
    let controller: AVPlayerViewController

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        // Where UI tests find the video, to see it fill the screen.
        controller.view.accessibilityIdentifier = "video-player"
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}
