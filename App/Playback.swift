import AVFoundation
import AVKit
import SwiftUI
import TriceCore

/// One video's playback. It belongs to `LibraryModel` rather than to a player view, so a video in
/// Picture in Picture keeps playing after its view is gone and can come back to it, and a view that
/// goes away can only ever affect its own video.
@MainActor
final class Playback: NSObject, ObservableObject {
    let videoID: UUID
    let player: AVPlayer
    @Published private(set) var problem: String?
    @Published private(set) var isInPictureInPicture = false
    @Published private(set) var isPlaying = false
    /// Set once the saved position is restored. Positions are saved, and skips work, only after that.
    private(set) var isReady = false
    /// Asked to show this video's player again, when Picture in Picture restores.
    var onRestore: (() -> Void)?
    /// Called after Picture in Picture closes.
    var onPictureInPictureEnded: (() -> Void)?
    /// Called when the volume or mute changes in the player's own controls.
    var onVolumeChange: ((Float, Bool) -> Void)?

    private let save: @MainActor (Double) -> Void
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var preparing = false
    /// Play once the saved position is restored.
    private var playsWhenReady = false
    private var ended = false
    private var isOnScreen = false
    private var pendingRestore: ((Bool) -> Void)?
    #if os(iOS)
    private var loadedController: AVPlayerViewController?
    #else
    private var loadedView: AVPlayerView?
    #endif

    /// `save` is called on the main actor with the position to keep; it must not wait for the write.
    init(video: Video, url: URL, volume: Float = 1, isMuted: Bool = false, save: @escaping @MainActor (Double) -> Void) {
        videoID = video.id
        self.save = save
        player = AVPlayer(url: url)
        player.volume = volume
        player.isMuted = isMuted
        super.init()
        #if os(iOS)
        // Choosing the category does not interrupt other audio; the session is only activated
        // once playback starts.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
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
        // The player's own volume slider and mute button, so the next item and launch keep them.
        observations.append(player.observe(\.volume, options: [.new]) { [weak self] player, _ in
            let volume = player.volume, muted = player.isMuted
            Task { @MainActor in self?.volumeChanged(volume, muted: muted) }
        })
        observations.append(player.observe(\.isMuted, options: [.new]) { [weak self] player, _ in
            let volume = player.volume, muted = player.isMuted
            Task { @MainActor in self?.volumeChanged(volume, muted: muted) }
        })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 600),
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.persist() }
        }
    }

    #if os(iOS)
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
    #else
    /// Kept with the session, so Picture in Picture returns to the same view. Its own keyboard
    /// controls work while it has focus: click the video first.
    var playerView: AVPlayerView {
        if let loadedView { return loadedView }
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.pictureInPictureDelegate = self
        loadedView = view
        return view
    }
    #endif

    /// Saves the current position. Does nothing before the saved position is restored or after the
    /// session ended.
    func persist() {
        guard isReady, !ended else { return }
        let time = player.currentTime().seconds
        guard time.isFinite else { return }
        save(time)
    }

    /// Starts playing, at once or as soon as the saved position is restored.
    func play() {
        guard !ended else { return }
        if isReady { player.play() } else { playsWhenReady = true }
    }

    func setVolume(_ volume: Float, muted: Bool) {
        player.volume = volume
        player.isMuted = muted
    }

    func skip(_ seconds: Double) {
        guard isReady, !ended, let duration = player.currentItem?.duration.seconds, duration.isFinite else { return }
        let target = max(0, min(duration, player.currentTime().seconds + seconds))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlayback() {
        guard !ended else { return }
        if player.timeControlStatus == .paused { player.play() } else { player.pause() }
    }

    func screenAppeared() {
        isOnScreen = true
        if let pendingRestore {
            self.pendingRestore = nil
            pendingRestore(true)
        }
    }

    /// Leaving the player pauses, except while the video is in Picture in Picture. An ended
    /// session ignores this: by then the library has moved on to another video.
    func screenDisappeared() {
        isOnScreen = false
        guard !isInPictureInPicture, !ended else { return }
        player.pause()
        persist()
    }

    /// Ends the session for good: saves the position, closes Picture in Picture and, on iPhone and
    /// iPad, lets other apps' audio resume.
    func end() {
        guard !ended else { return }
        player.pause()
        persist()
        ended = true
        isPlaying = false
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observations.forEach { $0.invalidate() }
        observations = []
        if let pendingRestore {
            self.pendingRestore = nil
            pendingRestore(false)
        }
        #if os(iOS)
        loadedController?.player = nil
        #else
        loadedView?.player = nil
        #endif
        player.replaceCurrentItem(with: nil)
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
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
                isReady = true
                if playsWhenReady, !ended { player.play() }
            }
        }
    }

    private func timeControlStatusChanged(_ status: AVPlayer.TimeControlStatus) {
        guard !ended else { return }
        isPlaying = status != .paused
        #if os(iOS)
        // Activated only when something plays, so opening a video does not stop other audio.
        if status == .playing { try? AVAudioSession.sharedInstance().setActive(true) }
        #endif
    }

    private func volumeChanged(_ volume: Float, muted: Bool) {
        guard !ended else { return }
        onVolumeChange?(volume, muted)
    }

    private func willStartPictureInPicture() {
        isInPictureInPicture = true
    }

    private func didStopPictureInPicture() {
        isInPictureInPicture = false
        onPictureInPictureEnded?()
    }

    private func restoreForPictureInPictureStop(_ completionHandler: @escaping (Bool) -> Void) {
        guard !isOnScreen else { return completionHandler(true) }
        pendingRestore = completionHandler
        onRestore?()
        // If the player does not come back (say the video was removed), let Picture in Picture close.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, let pending = self.pendingRestore else { return }
            self.pendingRestore = nil
            pending(false)
        }
    }
}

#if os(iOS)
// AVKit calls these on the main thread; @preconcurrency checks that at run time.
extension Playback: @preconcurrency AVPlayerViewControllerDelegate {
    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        willStartPictureInPicture()
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        didStopPictureInPicture()
    }

    func playerViewController(
        _ playerViewController: AVPlayerViewController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        restoreForPictureInPictureStop(completionHandler)
    }
}
#else
// AVKit calls these on the main thread; @preconcurrency checks that at run time.
extension Playback: @preconcurrency AVPlayerViewPictureInPictureDelegate {
    func playerViewWillStartPicture(inPicture playerView: AVPlayerView) {
        willStartPictureInPicture()
    }

    func playerViewDidStopPicture(inPicture playerView: AVPlayerView) {
        didStopPictureInPicture()
    }

    func playerView(_ playerView: AVPlayerView,
                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        // Bring Trice forward so the restored video has a window to return to.
        NSApp.activate()
        playerView.window?.makeKeyAndOrderFront(nil)
        restoreForPictureInPictureStop(completionHandler)
    }
}
#endif
