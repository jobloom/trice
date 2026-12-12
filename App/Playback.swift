import AVFoundation
import AVKit
import SwiftUI
import TriceCore
#if os(iOS)
import UIKit
#endif

/// The app's one player. `LibraryModel` gives it one item after another from its queue; the player
/// and its view live as long as the app, so full screen, Picture in Picture, the volume and the
/// speed carry over from one item to the next. It reports where the item is, so its position is
/// saved, and when the item ends.
@MainActor
final class Playback: NSObject, ObservableObject {
    let player = AVPlayer()
    /// The item loaded in the player.
    @Published private(set) var videoID: UUID?
    @Published private(set) var problem: String?
    @Published private(set) var isInPictureInPicture = false
    @Published private(set) var isPlaying = false
    /// Where the item is, twice a second, for the sliders; apart, so that views which only need to
    /// know what plays aren't redrawn as often.
    let clock = PlaybackClock()
    @Published private(set) var duration: Double = 0
    /// The speed playback runs at, kept from one item to the next.
    @Published private(set) var speed: Float = 1
    /// Set once the item's start position is restored. Positions are saved, and skips work, only
    /// after that.
    private(set) var isReady = false
    /// Music plays on while its view is gone (a closed window, the iPhone's lists, the background);
    /// a video pauses.
    var keepsPlayingOffScreen = false
    /// Asked to show the player again, when Picture in Picture restores.
    var onRestore: (() -> Void)?
    /// Called after Picture in Picture closes.
    var onPictureInPictureEnded: (() -> Void)?
    /// Called when the volume or mute changes in the player's own controls.
    var onVolumeChange: ((Float, Bool) -> Void)?
    /// Called with the item, the position to keep and whether it is a checkpoint, to be written at
    /// once (see `persist(checkpoint:)`). It must not wait for the write.
    var onSave: ((UUID, Double, Bool) -> Void)?
    /// Called when the item plays to its end.
    var onFinished: ((UUID) -> Void)?
    /// Called when playing starts or stops, or the position jumps, for Now Playing.
    var onStateChange: (() -> Void)?
    /// Called after the position jumped: a seek from Trice's controls, Now Playing or the player's
    /// own controls. Playing on does not call it.
    var onTimeJump: (() -> Void)?
    /// Called with the item and the subtitle of its own chosen in the player's subtitle menu, nil
    /// for none of them, so the item shows it the next time too.
    var onSubtitleChoice: ((UUID, UUID?) -> Void)?

    private var itemObservation: NSKeyValueObservation?
    private var observations: [NSKeyValueObservation] = []
    private var timeObservers: [Any] = []
    private var notifications: [NSObjectProtocol] = []
    private var playsWhenReady = false
    /// The volume Even Loudness gives the item, from 0 to 1, applied through its audio mix so the
    /// person's own volume stays as they set it.
    private(set) var gain: Float = 1
    /// The item's own subtitle to show once it is ready; nil for none.
    private var subtitleToShow: UUID?
    /// Whether the item has subtitles of its own laid over it, so a choice in the menu is reported.
    private var hasOwnSubtitles = false
    /// Set while the sound fades out before the sleep timer pauses.
    private var fading = false
    /// How many views show the player. The Mac window shows it in a new view when it goes full
    /// screen, and that view appears before the old one goes, so this counts rather than flags.
    private var screens = 0
    private var pendingRestore: ((Bool) -> Void)?
    #if os(iOS)
    private var loadedController: AVPlayerViewController?
    #else
    private var loadedView: AVPlayerView?
    #endif

    override init() {
        super.init()
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in self?.timeControlStatusChanged(status) }
        })
        // The player's own volume slider and mute button, so the next item and launch keep them.
        observations.append(player.observe(\.volume, options: [.new]) { [weak self] player, _ in
            let volume = player.volume, muted = player.isMuted
            Task { @MainActor in self?.onVolumeChange?(volume, muted) }
        })
        observations.append(player.observe(\.isMuted, options: [.new]) { [weak self] player, _ in
            let volume = player.volume, muted = player.isMuted
            Task { @MainActor in self?.onVolumeChange?(volume, muted) }
        })
        // Every five seconds of playback the position is kept, in memory: the library writes it at
        // the next checkpoint or within 30 seconds.
        timeObservers.append(player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 600),
                                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.persist(checkpoint: false) }
        })
        timeObservers.append(player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
                                                            queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.isReady, time.seconds.isFinite else { return }
                self.clock.elapsed = time.seconds
            }
        })
        notifications.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                                    object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.itemDidPlayToEnd(item) }
        })
        notifications.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.mediaSelectionDidChangeNotification,
                                                                    object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.mediaSelectionChanged(item) }
        })
        notifications.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification,
                                                                    object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, let item, item === self.player.currentItem, self.isReady else { return }
                self.onTimeJump?()
            }
        })
        #if os(iOS)
        // A video player in the background is paused by iOS unless it is taken off its view, so
        // music, music videos included, is taken off while Trice is in the background.
        notifications.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.keepsPlayingOffScreen, !self.isInPictureInPicture else { return }
                self.loadedController?.player = nil
            }
        })
        notifications.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let controller = self.loadedController, controller.player == nil else { return }
                controller.player = self.player
            }
        })
        #endif
    }

    #if os(iOS)
    /// Kept for the life of the app, so Picture in Picture returns to the same controller and the
    /// next item plays in it. Trice publishes Now Playing itself.
    var controller: AVPlayerViewController {
        if let loadedController { return loadedController }
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.updatesNowPlayingInfoCenter = false
        controller.delegate = self
        loadedController = controller
        return controller
    }
    #else
    /// Kept for the life of the app, so Picture in Picture returns to the same view and the next
    /// item plays in it. Trice publishes Now Playing itself, and full screen is the window's: View
    /// > Enter Full Screen (⌃⌘F) shows the player alone.
    ///
    /// The controls are AVKit's inline bar: play or pause, skips that show their seconds, the
    /// position with the time, the speed, Picture in Picture, AirPlay, the volume, and subtitles and
    /// audio tracks when the item has them. The floating style's ◀◀ and ▶▶ look like Previous and
    /// Next but only scan, and its frame-step buttons look like them too; Previous and Next are the
    /// transport bar's.
    var playerView: AVPlayerView {
        if let loadedView { return loadedView }
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = true
        view.updatesNowPlayingInfoCenter = false
        view.pictureInPictureDelegate = self
        loadedView = view
        return view
    }
    #endif

    var currentTime: Double {
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? seconds : 0
    }

    /// Seconds from the position to the item's end, as the item itself states its length; infinite
    /// while that length is unknown.
    var secondsLeft: Double {
        guard let length = player.currentItem?.duration.seconds, length.isFinite, length > 0 else { return .infinity }
        return max(0, length - currentTime)
    }

    /// Loads `video` from `url`, at `position`, and plays it once that position is restored when
    /// `autoplay`. The position of the item before is saved first.
    ///
    /// A video's own `subtitles` are laid over it, in the group of subtitles the player's menu
    /// offers, and `shownSubtitle` is chosen there once the item is ready. `gain` is Even
    /// Loudness's volume for it.
    func load(_ video: Video, url: URL, subtitles: [SubtitleMovie.Track] = [], shownSubtitle: UUID? = nil,
              gain: Float = 1, at position: Double, autoplay: Bool) {
        persist()
        isReady = false
        problem = nil
        playsWhenReady = autoplay
        fading = false
        clock.elapsed = position
        duration = video.duration
        videoID = video.id
        self.gain = gain
        let movie = SubtitleMovie.playable(url, duration: video.duration, subtitles: subtitles)
        hasOwnSubtitles = movie != nil
        subtitleToShow = movie != nil ? shownSubtitle : nil
        let item = movie.map { AVPlayerItem(asset: $0) } ?? AVPlayerItem(url: url)
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor in self?.statusChanged(status, of: item, resumeAt: position) }
        }
        #if os(iOS)
        // Music keeps the session's default mode, which lets it play on in the background; video
        // uses the movie mode. Choosing it does not interrupt other audio: the session is only
        // activated once playback starts.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: keepsPlayingOffScreen ? .default : .moviePlayback)
        if let controller = loadedController, controller.player == nil, UIApplication.shared.applicationState != .background {
            controller.player = player
        }
        #endif
        player.replaceCurrentItem(with: item)
        onStateChange?()
    }

    /// Empties the player, saving where the item was, and on iPhone and iPad lets other apps'
    /// audio resume.
    func unload() {
        persist()
        player.pause()
        itemObservation = nil
        player.replaceCurrentItem(with: nil)
        videoID = nil
        isReady = false
        isPlaying = false
        problem = nil
        hasOwnSubtitles = false
        subtitleToShow = nil
        fading = false
        clock.elapsed = 0
        duration = 0
        if let pendingRestore {
            self.pendingRestore = nil
            pendingRestore(false)
        }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        onStateChange?()
    }

    /// Saves the current position. Does nothing before the start position is restored. A
    /// checkpoint (a pause, a switch to another item, its end, the app leaving the screen) is
    /// written at once; the saves during playback are not.
    func persist(checkpoint: Bool = true) {
        guard isReady, let id = videoID else { return }
        let time = player.currentTime().seconds
        guard time.isFinite else { return }
        onSave?(id, time, checkpoint)
    }

    /// Starts playing, at once or as soon as the start position is restored. An item that is at its
    /// end plays again from the beginning, as in QuickTime Player.
    func play() {
        guard videoID != nil else { return }
        guard isReady else {
            playsWhenReady = true
            return
        }
        if secondsLeft < 0.25 { seek(to: 0) }
        player.play()
    }

    func pause() {
        playsWhenReady = false
        player.pause()
        persist()
    }

    func togglePlayback() {
        guard videoID != nil else { return }
        if player.timeControlStatus == .paused { play() } else { pause() }
    }

    func setVolume(_ volume: Float, muted: Bool) {
        player.volume = volume
        player.isMuted = muted
    }

    /// Sets the speed for this item and the next ones; a paused player stays paused.
    func setSpeed(_ value: Float) {
        speed = min(2, max(0.5, value))
        player.defaultRate = speed
        if player.timeControlStatus != .paused { player.rate = speed }
        onStateChange?()
    }

    func skip(_ seconds: Double) {
        guard isReady, let duration = player.currentItem?.duration.seconds, duration.isFinite else { return }
        seek(to: max(0, min(duration, player.currentTime().seconds + seconds)))
    }

    func seek(to seconds: Double) {
        guard isReady else { return }
        clock.elapsed = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] _ in Task { @MainActor in self?.onStateChange?() }
        }
    }

    /// Plays the item again from the beginning.
    func restart() {
        seek(to: 0)
        play()
    }

    func screenAppeared() {
        screens += 1
        if let pendingRestore {
            self.pendingRestore = nil
            pendingRestore(true)
        }
    }

    /// A view of the player went away. Once none is left, a video pauses where it is, unless it is in
    /// Picture in Picture; music plays on. Checked a moment later, so a view that takes over in the
    /// same update, as when the Mac window goes full screen, keeps it playing.
    func screenDisappeared() {
        screens = max(0, screens - 1)
        Task { @MainActor [weak self] in
            guard let self, self.screens == 0, !self.isInPictureInPicture, !self.keepsPlayingOffScreen else { return }
            self.pause()
        }
    }

    // MARK: Even Loudness and the sleep timer's fade

    /// Sets Even Loudness's volume for the item playing, from 0 to 1.
    func setGain(_ value: Float) {
        gain = min(1, max(0, value))
        guard let item = player.currentItem, !fading else { return }
        Task { await applyGain(gain, to: item) }
    }

    /// Fades the sound out over `seconds` of the item, before the sleep timer pauses it. The
    /// person's volume is not touched; `endFade()` brings the sound back.
    func fadeOut(over seconds: Double) {
        guard let item = player.currentItem else { return }
        fading = true
        let start = player.currentTime()
        let from = gain
        Task {
            guard let tracks = try? await Self.soundTracks(of: item), !tracks.isEmpty,
                  item === player.currentItem, fading else { return }
            let mix = AVMutableAudioMix()
            mix.inputParameters = tracks.map { track in
                let parameters = AVMutableAudioMixInputParameters(track: track)
                parameters.setVolume(from, at: .zero)
                parameters.setVolumeRamp(fromStartVolume: from, toEndVolume: 0,
                                         timeRange: CMTimeRange(start: start, duration: CMTime(seconds: seconds, preferredTimescale: 600)))
                return parameters
            }
            item.audioMix = mix
        }
    }

    /// The sound comes back after a fade, at Even Loudness's volume.
    func endFade() {
        guard fading else { return }
        fading = false
        guard let item = player.currentItem else { return }
        Task { await applyGain(gain, to: item) }
    }

    /// Gives every sound track of `item` the volume `gain` through its audio mix; at full volume
    /// the item has none. A fade that started meanwhile is left alone.
    private func applyGain(_ gain: Float, to item: AVPlayerItem) async {
        guard gain < 1 else {
            if !fading, item.audioMix != nil { item.audioMix = nil }
            return
        }
        guard let tracks = try? await Self.soundTracks(of: item), !tracks.isEmpty, !fading else { return }
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(gain, at: .zero)
            return parameters
        }
        item.audioMix = mix
    }

    /// The item's sound tracks, through AVFoundation's own `load(.tracks)` (see Loudness.measureHere).
    private static func soundTracks(of item: AVPlayerItem) async throws -> [AVAssetTrack] {
        try await item.asset.load(.tracks).filter { $0.mediaType == .audio }
    }

    // MARK: Own subtitles

    /// Shows the item's own subtitle `id` in the player, or none of them with nil.
    private func showOwnSubtitle(_ id: UUID?, in item: AVPlayerItem) async {
        guard hasOwnSubtitles, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
        for option in group.options {
            let marked = await SubtitleMovie.subtitleID(in: option.metadata(forFormat: AVMetadataFormat.quickTimeMetadata.rawValue))
            if let marked, marked == id {
                item.select(option, in: group)
                return
            }
        }
        if id == nil, group.allowsEmptySelection, let selected = item.currentMediaSelection.selectedMediaOption(in: group),
           await SubtitleMovie.subtitleID(in: selected.metadata(forFormat: AVMetadataFormat.quickTimeMetadata.rawValue)) != nil {
            item.select(nil, in: group)
        }
    }

    /// The person chose in the player's subtitle menu: one of the item's own subtitles, which it
    /// shows from now on, or any other choice, after which none of its own is shown.
    private func mediaSelectionChanged(_ item: AVPlayerItem?) {
        guard let item, item === player.currentItem, hasOwnSubtitles, isReady, let id = videoID else { return }
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  item === player.currentItem else { return }
            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            let chosen = if let selected {
                await SubtitleMovie.subtitleID(in: selected.metadata(forFormat: AVMetadataFormat.quickTimeMetadata.rawValue))
            } else {
                UUID?.none
            }
            guard item === player.currentItem else { return }
            onSubtitleChoice?(id, chosen)
        }
    }

    private func statusChanged(_ status: AVPlayerItem.Status, of item: AVPlayerItem, resumeAt position: Double) {
        guard item === player.currentItem else { return }
        if status == .failed {
            problem = "This item could not be played. It may use an unsupported codec or be damaged."
        } else if status == .readyToPlay, !isReady {
            Task {
                // Before the first sound: Even Loudness's volume and the subtitle to show.
                await applyGain(gain, to: item)
                await showOwnSubtitle(subtitleToShow, in: item)
                await player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                                  toleranceBefore: .zero, toleranceAfter: .zero)
                guard item === player.currentItem else { return }
                isReady = true
                clock.elapsed = position
                if playsWhenReady {
                    playsWhenReady = false
                    player.play()
                }
                onStateChange?()
            }
        }
    }

    private func itemDidPlayToEnd(_ item: AVPlayerItem?) {
        guard let item, item === player.currentItem, let id = videoID else { return }
        persist()
        onFinished?(id)
    }

    private func timeControlStatusChanged(_ status: AVPlayer.TimeControlStatus) {
        isPlaying = status != .paused
        #if os(iOS)
        // Activated only when something plays, so opening the library does not stop other audio.
        if status == .playing { try? AVAudioSession.sharedInstance().setActive(true) }
        #endif
        onStateChange?()
    }

    private func willStartPictureInPicture() {
        isInPictureInPicture = true
    }

    private func didStopPictureInPicture() {
        isInPictureInPicture = false
        onPictureInPictureEnded?()
    }

    private func restoreForPictureInPictureStop(_ completionHandler: @escaping (Bool) -> Void) {
        guard screens == 0 else { return completionHandler(true) }
        pendingRestore = completionHandler
        onRestore?()
        // If the player does not come back (say the item was removed), let Picture in Picture close.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, let pending = self.pendingRestore else { return }
            self.pendingRestore = nil
            pending(false)
        }
    }
}

/// Where the item playing is, in seconds.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var elapsed: Double = 0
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
