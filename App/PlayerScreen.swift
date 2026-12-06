import AVFoundation
import AVKit
import SwiftUI
import TriceCore

/// One video's playback. It belongs to `LibraryModel` rather than to the player screen, so a video
/// in Picture in Picture keeps playing after the screen is left and can come back to it.
@MainActor
final class Playback: NSObject, ObservableObject {
    let videoID: UUID
    let player: AVPlayer
    @Published private(set) var problem: String?
    @Published private(set) var isInPictureInPicture = false
    /// Asked to show this video's player screen again, when Picture in Picture restores.
    var onRestore: (() -> Void)?
    /// Called after Picture in Picture closes.
    var onPictureInPictureEnded: (() -> Void)?

    private let save: (Double) async -> Void
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var ready = false
    private var preparing = false
    private var ended = false
    private var isOnScreen = false
    private var pendingRestore: ((Bool) -> Void)?
    private var loadedController: AVPlayerViewController?

    init(video: Video, url: URL, save: @escaping (Double) async -> Void) {
        videoID = video.id
        self.save = save
        player = AVPlayer(url: url)
        super.init()
        // Choosing the category does not interrupt other audio; the session is only activated
        // once playback starts.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let resumeAt = video.position
        if let item = player.currentItem {
            observations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                let status = item.status
                Task { @MainActor in self?.statusChanged(status, resumeAt: resumeAt) }
            })
        }
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in self?.timeControlStatusChanged(status) }
        })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 600),
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.persist() }
        }
    }

    /// Kept with the session, so Picture in Picture returns to the same controller.
    var controller: AVPlayerViewController {
        if let loadedController { return loadedController }
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.delegate = self
        loadedController = controller
        return controller
    }

    func persist() {
        guard ready, !ended else { return }
        let time = player.currentTime().seconds
        guard time.isFinite else { return }
        let save = save
        Task { await save(time) }
    }

    func skip(_ seconds: Double) {
        guard ready, let duration = player.currentItem?.duration.seconds, duration.isFinite else { return }
        let target = max(0, min(duration, player.currentTime().seconds + seconds))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func screenAppeared() {
        isOnScreen = true
        if let pendingRestore {
            self.pendingRestore = nil
            pendingRestore(true)
        }
    }

    /// Leaving the player screen pauses, except while the video is in Picture in Picture.
    func screenDisappeared() {
        isOnScreen = false
        guard !isInPictureInPicture, !ended else { return }
        player.pause()
        persist()
    }

    /// Ends the session for good: saves the position, closes Picture in Picture and lets other
    /// apps' audio resume.
    func end() {
        guard !ended else { return }
        player.pause()
        persist()
        ended = true
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observations.forEach { $0.invalidate() }
        observations = []
        if let pendingRestore {
            self.pendingRestore = nil
            pendingRestore(false)
        }
        loadedController?.player = nil
        player.replaceCurrentItem(with: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func statusChanged(_ status: AVPlayerItem.Status, resumeAt position: Double) {
        guard !ended else { return }
        if status == .failed {
            problem = "This video could not be played. It may use an unsupported codec or be damaged."
        } else if status == .readyToPlay, !preparing {
            preparing = true
            Task {
                await player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                                  toleranceBefore: .zero, toleranceAfter: .zero)
                ready = true
            }
        }
    }

    private func timeControlStatusChanged(_ status: AVPlayer.TimeControlStatus) {
        // Activated only when something plays, so opening a video does not stop other audio.
        guard status == .playing, !ended else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
    }
}

// AVKit calls these on the main thread; @preconcurrency checks that at run time.
extension Playback: @preconcurrency AVPlayerViewControllerDelegate {
    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isInPictureInPicture = true
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isInPictureInPicture = false
        onPictureInPictureEnded?()
    }

    func playerViewController(
        _ playerViewController: AVPlayerViewController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        guard !isOnScreen else { return completionHandler(true) }
        pendingRestore = completionHandler
        onRestore?()
        // If the screen does not come back (say the video was removed), let Picture in Picture close.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, let pending = self.pendingRestore else { return }
            self.pendingRestore = nil
            pending(false)
        }
    }
}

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
