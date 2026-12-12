import AVFoundation
import Combine
import Foundation
import TriceCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ImportStatus: Equatable {
    var name: String
    var index: Int
    var count: Int
    var fraction: Double
    /// The folder the files go into, or nil for Unfiled.
    var folderName: String? = nil
    /// Files of later imports, waiting for this one to finish.
    var waiting = 0
}

/// What a finished video offers: its queue's next item, counting down until it plays on its own, or
/// waiting to be played.
struct UpNext: Equatable {
    let video: Video
    /// When the next item starts on its own; nil when it waits for Play.
    var startsAt: Date?
}

/// Playback of one kind set aside while the other kind plays: a song paused when a video started,
/// or a video paused when a song started. It keeps its queue, with its list's Shuffle and Repeat,
/// the item and where it was, until it is resumed or closed.
struct SetAsidePlayback: Equatable {
    var queue: PlaybackQueue
    var settings: PlaybackSettings
    /// Where the item was, in seconds.
    var position: Double

    var item: UUID { queue.current }
    var kind: Folder.Kind { queue.kind }
}

/// When the sleep timer stops playback.
enum SleepTimer: Equatable {
    /// Playback fades out and pauses at this time.
    case at(Date)
    /// Playback stops when the item playing ends.
    case endOfItem

    /// The timer's choices in the menus, in minutes.
    static let minutes = [5, 10, 15, 30, 45, 60, 90, 120]
    /// How long the sound fades out before the timer pauses it.
    static let fade: Double = 5
}

/// What playback changes of an item, as it was when playback started: while something plays, the
/// lists place the item by these.
struct HeldPlayState: Equatable {
    var position: Double
    var lastPlayedAt: Date?
    var watchedAt: Date?

    init(_ video: Video) {
        position = video.position
        lastPlayedAt = video.lastPlayedAt
        watchedAt = video.watchedAt
    }
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published var videos: [Video] = []
    /// The folders, by name.
    @Published private(set) var folders: [Folder] = []
    /// The playlists, by name.
    @Published private(set) var playlists: [Playlist] = []
    /// The pictures of the rows and the grid's cells: artwork or a frame, read at the size shown and
    /// kept in memory (#9, P1-4). Nil until the library is open.
    private(set) var thumbnails: ThumbnailCache?
    /// Videos whose copy is not on this device, for example after restoring a backup.
    @Published private(set) var missing: Set<UUID> = []
    /// The app's one player.
    let playback = Playback()
    /// The item in the player, playing or paused. Choosing items in a list only selects them; an
    /// item comes here when it is played, and stays while the lists are browsed.
    @Published private(set) var nowPlaying: UUID? {
        didSet { if nowPlaying != oldValue { scheduleQueueWrite() } }
    }
    /// What plays after it: the list playback started in, fixed as it was then, with the items Play
    /// Next and Add to Queue put before the list goes on. Kept between launches (`queue.json`).
    @Published private(set) var queue: PlaybackQueue? {
        didSet { if queue != oldValue { scheduleQueueWrite() } }
    }
    /// Playing Next, the queue's popover on the Mac and sheet on iPhone and iPad, is open.
    @Published var showsQueue = false
    /// The player was opened at launch, paused, with the queue the last run left: an iPhone stays on
    /// the lists for it, with the mini player.
    @Published private(set) var queueRestoredAtLaunch = false
    /// Repeat, shuffle and "Play next automatically" of the queue's list.
    @Published private(set) var playbackSettings = PlaybackSettings()
    /// A finished video's next item: counting down, or waiting to be played.
    @Published private(set) var upNext: UpNext?
    /// The queue played to its end with Repeat off.
    @Published private(set) var reachedEnd = false
    /// Music set aside while a video plays, or a video while music plays: Resume Music or Resume
    /// Video plays it on where it stopped.
    @Published private(set) var setAside: SetAsidePlayback? {
        didSet { if setAside != oldValue { scheduleQueueWrite() } }
    }
    /// The sleep timer, while it is set.
    @Published private(set) var sleepTimer: SleepTimer?
    /// Even Loudness: songs and videos play at about one loudness, YouTube's: loud ones are turned
    /// down. On at first; kept between launches.
    @Published private(set) var evenLoudness: Bool
    /// Settings' "Play next video automatically": what a list of videos does when an item ends,
    /// unless "Play Next Automatically" was chosen for that list in Controls. On at first; music
    /// always plays on.
    @Published private(set) var playsNextVideoAutomatically: Bool
    /// How far Trice's own skips go, in seconds, as Settings chooses: ← and →, the Controls menu
    /// and the buttons of an item without a picture. 10 at first (`SkipInterval`).
    @Published private(set) var skipInterval: Int
    /// The volume and mute of every item played, kept between launches.
    @Published private(set) var volume: Float
    @Published private(set) var isMuted: Bool
    /// The Videos folder the upgrade put the existing items in, until its hint about the Music
    /// folder is dismissed.
    @Published private(set) var sortingHintFolder: UUID?
    @Published var isLoading = true
    @Published var importing: ImportStatus?
    /// A problem with what the person just did, shown in an alert.
    @Published var problem: String?
    /// A problem with work that went on in the background, such as an import or saving progress:
    /// a banner below the list says it, never an alert over what plays (LibraryIntake.swift).
    @Published var backgroundProblem: BackgroundProblem?
    /// Files about to be imported that are in the library already, for the person to decide on.
    @Published var duplicateImport: DuplicateImport?
    /// An item to show in its list, asked for from outside it, such as a download's notification.
    @Published var revealRequest: UUID?
    /// Links shared to Trice from another app's Share button (#9, P2-13), which the download sheet
    /// opens with (LibraryIntake.swift).
    @Published var downloadRequest: DownloadRequest?
    @Published var isAvailable = false
    /// The library was saved by a newer version of Trice: watch only, nothing is written.
    @Published private(set) var isReadOnly = false
    /// YouTube downloads, available once the library is open and can be written.
    @Published var downloads: DownloadsModel?
    /// While something plays, the lists place each item playback changed as it was when playback
    /// started, so rows neither reorder nor come and go under the pointer: the item playing doesn't
    /// jump to the top of Last Played, join Continue Watching or leave Unwatched until it stops.
    @Published private var heldForLists: [UUID: HeldPlayState] = [:]
    /// Set while something plays; the lists settle when it is paused or stopped.
    private var listsHeld = false
    private var wasPlaying = false
    /// The write of the progress kept in memory, at most 30 seconds after the first save.
    private var progressWrite: Task<Void, Never>?
    #if os(iOS)
    /// Writes the progress kept in memory when Trice goes to the background, where iOS may end it.
    private var backgroundObserver: NSObjectProtocol?
    #endif
    /// Where changes are registered for Undo: the library window's on the Mac (Edit > Undo, ⌘Z),
    /// the model's own on iPhone and iPad, for the Undo banner.
    var undoManager: UndoManager?
    /// The change the iPhone and iPad's Undo banner offers to take back (LibraryUndo.swift).
    @Published var undoBanner: LibraryChange?
    /// The undo and redo running, each after the one before.
    var lastChange: Task<Void, Never>?
    /// Changes whose removed copies are kept for Undo, until their time is up.
    var changesKeepingCopies: [LibraryChange] = []
    private var library: VideoLibrary?
    private var opening: Task<Void, Never>?
    private var countdown: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    /// Measures the loudness of songs that have none yet, one at a time.
    private var loudnessTask: Task<Void, Never>?
    /// Items whose loudness was measured, or tried, this run.
    private var loudnessAsked: Set<UUID> = []
    /// The song to measure next, as it is about to play.
    private var loudnessPriority: UUID?
    /// Loudness measured and not written yet, which the lists show all the same.
    private var unsavedLoudness: [UUID: Double] = [:]
    private var nowPlayingCenter: NowPlaying?
    /// Items whose frame Now Playing is waiting for, so each is asked for once.
    private var framesAsked: Set<UUID> = []
    /// Imports one request after another; a second import waits in `importQueue` (LibraryIntake.swift).
    var importTask: Task<Void, Never>?
    var importQueue: [ImportRequest] = []
    /// The newest position save. Each save waits for the one before it.
    private var lastSave: Task<Void, Never>?
    /// The write of what plays to `queue.json`, a moment after it changed.
    private var queueWrite: Task<Void, Never>?
    /// Set while the queue the last run left is opened, which needs no writing back.
    private var isRestoringQueue = false
    private let suppliedDirectory: URL?
    /// Where each list's order, Settings' playback choices, the volume and the hint are kept. UI tests
    /// start with none.
    let preferences: UserDefaults

    /// `preferences`, for tests: where the model keeps its choices instead of the app's own.
    init(directory: URL? = nil, preferences supplied: UserDefaults? = nil) {
        suppliedDirectory = directory
        #if os(iOS)
        // The banner's: each change is a group of its own (LibraryUndo.swift).
        let banner = UndoManager()
        banner.groupsByEvent = false
        undoManager = banner
        #endif
        if let supplied {
            preferences = supplied
        } else if directory == nil, ProcessInfo.processInfo.environment[Self.uiTestLibraryKey] == "1" {
            let suite = "TriceUITests"
            UserDefaults.standard.removePersistentDomain(forName: suite)
            preferences = UserDefaults(suiteName: suite) ?? .standard
        } else {
            preferences = .standard
        }
        playsNextVideoAutomatically = preferences.object(forKey: Self.playsNextVideoKey) as? Bool ?? true
        skipInterval = SkipInterval.validated(preferences.object(forKey: Self.skipIntervalKey) as? Int ?? SkipInterval.defaultSeconds)
        let saved = preferences.object(forKey: Self.volumeKey) as? Float
        volume = saved.map { min(1, max(0, $0)) } ?? 1
        isMuted = preferences.bool(forKey: Self.mutedKey)
        evenLoudness = preferences.object(forKey: Self.evenLoudnessKey) as? Bool ?? true
        sortingHintFolder = preferences.string(forKey: Self.sortingHintKey).flatMap(UUID.init(uuidString:))
        playback.setVolume(volume, muted: isMuted)
        playback.onSave = { [weak self] id, seconds, checkpoint in self?.queueSave(id: id, seconds: seconds, checkpoint: checkpoint) }
        playback.onFinished = { [weak self] id in self?.itemFinished(id) }
        playback.onVolumeChange = { [weak self] volume, muted in self?.remember(volume: volume, muted: muted) }
        playback.onStateChange = { [weak self] in self?.playbackChanged() }
        // Also the player's own position slider: back before the end, Up Next goes.
        playback.onTimeJump = { [weak self] in
            guard let self else { return }
            self.moved(to: self.playback.currentTime)
        }
        // Picture in Picture restored: show its item in the player again.
        playback.onRestore = { [weak self] in
            guard let self, let id = self.playback.videoID else { return }
            self.nowPlaying = id
        }
        playback.onPictureInPictureEnded = { [weak self] in
            guard let self, self.nowPlaying == nil else { return }
            self.playback.unload()
        }
        playback.onSubtitleChoice = { [weak self] id, subtitle in self?.subtitleChosen(subtitle, for: id) }
        #if os(iOS)
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.writeProgressNow()
                self?.writeQueueNow()
            }
        }
        #endif
    }

    static let volumeKey = "volume"
    static let mutedKey = "muted"
    static let playsNextVideoKey = "playNextVideoAutomatically"
    static let skipIntervalKey = "skipSeconds"
    static let evenLoudnessKey = "evenLoudness"
    static let sortingHintKey = "sortingHintFolder"

    /// Opens the library once, also when iOS launches Trice in the background for finished
    /// downloads while the window opens it too.
    func load() async {
        if let opening { return await opening.value }
        guard library == nil else { return }
        let task = Task { await open() }
        opening = task
        await task.value
        opening = nil
    }

    private func open() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let folder = try suppliedDirectory ?? Self.defaultDirectory()
            // Opening reads, repairs and sweeps files, so it runs off the main actor.
            let library = try await Task.detached { try VideoLibrary(directory: folder) }.value
            // What the last run packed to send is gone with it (LibraryTransfer.swift).
            if suppliedDirectory == nil { Self.sweepTransfers() }
            self.library = library
            thumbnails = ThumbnailCache(library: library, costLimit: Self.thumbnailMemory)
            isReadOnly = library.health.isReadOnly
            if let videos = library.health.createdFolders.first(where: { $0.kind == .video }) {
                // Shown once, in the folder the upgrade filed everything into.
                sortingHintFolder = videos.id
                preferences.set(videos.id.uuidString, forKey: Self.sortingHintKey)
            }
            await refresh(checkingFiles: true)
            restoreQueue(from: library)
            isAvailable = true
            let recovered = await adoptUnlistedMedia(of: library)
            if let summary = Self.summary(of: library.health, recovered: recovered) {
                backgroundProblem = BackgroundProblem(message: summary)
            }
            await openDownloads(for: library)
            #if DEBUG
            // The README screenshots start from a few generated videos (SampleVideos.swift).
            if suppliedDirectory == nil, Self.wantsSampleVideos { await importSampleVideos() }
            #endif
        } catch { problem = error.localizedDescription }
    }

    /// Creates the download engine next to the library, at launch, so that on iOS its background
    /// session picks up transfers that finished while Trice was not running. Not while the app
    /// only hosts unit tests, which make libraries of their own.
    private func openDownloads(for library: VideoLibrary) async {
        guard downloads == nil, !library.health.isReadOnly, !Self.isHostingUnitTests else { return }
        do {
            let downloads = try await DownloadsModel.make(library: library, using: downloadsLibrary,
                                                          finished: { [weak self] _ in await self?.refresh(checkingFiles: true) })
            self.downloads = downloads
            await downloads.start()
        } catch {
            backgroundProblem = BackgroundProblem(message: "YouTube downloads are unavailable. \(error.localizedDescription)")
        }
    }

    /// What the downloads need of the library: its folders, and what was downloaded before.
    var downloadsLibrary: DownloadsLibrary {
        DownloadsLibrary(folderName: { [weak self] id in self?.folder(id)?.name },
                         folderKind: { [weak self] id in self?.folder(id)?.kind },
                         downloads: { [weak self] videoID in LibraryDuplicates.downloads(of: videoID, in: self?.videos ?? []) })
    }

    /// iOS wakes or launches Trice when transfers it handed to the system have finished. The
    /// engine files them and then calls `completion`.
    func handleBackgroundDownloadEvents(identifier: String, completion: @escaping @Sendable () -> Void) {
        guard identifier == DownloadEngine.defaultSessionIdentifier else { return completion() }
        Task {
            await load()
            guard let downloads else { return completion() }
            downloads.engine.handleBackgroundEvents(completion: completion)
        }
    }

    func localURL(for video: Video) -> URL? { library?.mediaURL(for: video) }

    /// The library, for the Undo changes in LibraryUndo.swift.
    var openLibrary: VideoLibrary? { library }

    /// The item's picture as it is now: its artwork, such as a download's thumbnail, or else the
    /// frame made from its video earlier. Nil until there is one; `picture(for:)` makes the frame.
    func artworkURL(for video: Video) -> URL? {
        library?.artworkURL(for: video) ?? library?.cachedFrame(for: video)
    }

    /// The item's picture: its artwork, or else a frame from about a tenth of the way into its video,
    /// made once in the background from Trice's copy, which is only read, and kept in the library.
    /// Nil for a sound file without artwork.
    func picture(for video: Video) async -> URL? {
        if let artwork = library?.artworkURL(for: video) { return artwork }
        return await library?.frame(for: video)
    }

    #if os(macOS)
    /// How many bytes of decoded pictures stay in memory: every row of a list of 500 items several
    /// times over, and most of a grid of them.
    static let thumbnailMemory = 320 * 1024 * 1024
    #else
    static let thumbnailMemory = 160 * 1024 * 1024
    #endif

    // MARK: Lists

    /// The items a list shows for `scope` and `search`, in the list's order. While something plays,
    /// each item playback changed keeps its place (see `heldForLists`); the rows show it as it is.
    func items(in scope: LibraryScope, search: String = "") -> [Video] {
        let order = order(for: scope)
        guard !heldForLists.isEmpty else {
            return scope.items(videos, folders: folders, playlists: playlists, search: search, order: order)
        }
        let live = Dictionary(uniqueKeysWithValues: videos.map { ($0.id, $0) })
        return scope.items(videos.map(listed), folders: folders, playlists: playlists, search: search, order: order)
            .compactMap { live[$0.id] }
    }

    func count(in scope: LibraryScope) -> Int {
        if let id = scope.playlistID { return playlist(id)?.items.count ?? 0 }
        return videos.reduce(0) { $0 + (scope.contains(listed($1), folders: folders) ? 1 : 0) }
    }

    /// How many items `scope` holds, the space their copies take and its watched videos.
    func summary(of scope: LibraryScope) -> ListSummary {
        scope.summary(videos.map(listed), folders: folders, playlists: playlists, missing: missing)
    }

    /// `video` as the lists place it: while something plays, with the position, last-played date
    /// and watched mark it had when playback started.
    private func listed(_ video: Video) -> Video {
        guard let held = heldForLists[video.id] else { return video }
        var placed = video
        placed.position = held.position
        placed.lastPlayedAt = held.lastPlayedAt
        placed.watchedAt = held.watchedAt
        return placed
    }

    /// The lists show every item as it is now.
    private func settleLists() {
        listsHeld = false
        if !heldForLists.isEmpty { heldForLists = [:] }
    }

    /// An item the person changed is shown as it is at once, also while something plays.
    func showAsItIs(_ ids: Set<UUID>) {
        guard !heldForLists.isEmpty, !ids.isDisjoint(with: heldForLists.keys) else { return }
        for id in ids { heldForLists[id] = nil }
    }

    func folder(_ id: UUID?) -> Folder? { folders.first { $0.id == id } }

    func playlist(_ id: UUID?) -> Playlist? { playlists.first { $0.id == id } }

    /// A scope's order: chosen for that list, or its default (title for a Video folder, oldest
    /// first for a Music folder, newest first for All and Unfiled).
    func order(for scope: LibraryScope) -> ItemOrder {
        ItemOrder.saved(for: scope, among: folders, in: preferences)
    }

    func setOrder(_ order: ItemOrder, for scope: LibraryScope) {
        objectWillChange.send()
        order.save(for: scope, in: preferences)
    }

    func dismissSortingHint() {
        sortingHintFolder = nil
        preferences.removeObject(forKey: Self.sortingHintKey)
    }

    // MARK: Playing

    /// Plays `id`, started from the list on screen: `scope` and its items as `visible` shows them.
    /// The queue is that folder, or in All, Unfiled and Continue Watching that list's items of the
    /// same kind, in that order (`PlaybackQueue` has the rules). A video starts where it stopped,
    /// music from the top.
    ///
    /// Music playing, or paused in the player, when a video starts is set aside with its queue and
    /// where it was, and a video when music starts: Resume Music or Resume Video plays it on.
    func play(_ id: UUID, in scope: LibraryScope, visible: [Video]) {
        let settings = PlaybackSettings.saved(for: scope, in: preferences)
        let next = PlaybackQueue(starting: id, in: scope, visible: visible, library: videos, folders: folders,
                                 playlists: playlists, missing: missing, shuffled: settings.shuffle)
        let playing = next?.kind ?? kind(of: id)
        setAsideWhatPlays(for: playing)
        playbackSettings = following(settings, for: playing)
        queue = next
        start(id, autoplay: true)
    }

    /// Opens `id` in the player, paused where it stopped, as when macOS restores the window. With
    /// Shuffle on for the list, the queue is shuffled again after `id`, so the toggle and the order
    /// agree.
    func open(_ id: UUID, in scope: LibraryScope = .all) {
        let settings = PlaybackSettings.saved(for: scope, in: preferences)
        let next = PlaybackQueue(starting: id, in: scope, visible: items(in: scope), library: videos, folders: folders,
                                 playlists: playlists, missing: missing, shuffled: settings.shuffle)
        let playing = next?.kind ?? kind(of: id)
        if nowPlaying != id { setAsideWhatPlays(for: playing) }
        playbackSettings = following(settings, for: playing)
        queue = next
        start(id, autoplay: false)
    }

    /// A list's choices as a queue of `kind` plays them: where the list has no "Play Next
    /// Automatically" of its own, Settings' "Play next video automatically" for videos, and on for
    /// music.
    func following(_ settings: PlaybackSettings, for kind: Folder.Kind) -> PlaybackSettings {
        var settings = settings
        settings.playsNextByDefault = kind == .music || playsNextVideoAutomatically
        return settings
    }

    // MARK: Music and video take turns

    /// Music or video, as `id` plays.
    private func kind(of id: UUID) -> Folder.Kind {
        videos.first { $0.id == id }?.playbackKind(among: folders) ?? .video
    }

    /// Before something of `kind` plays: what plays now, if it is of the other kind, is set aside
    /// with its queue, its list's Shuffle and Repeat, its item and where it is, and a video's place
    /// is saved as at a pause. A finished video waiting on Up Next is set aside at the next item; a
    /// queue played to its end is not kept. Starting something of the kind already set aside
    /// replaces it: the person chose another item of that kind.
    private func setAsideWhatPlays(for kind: Folder.Kind) {
        if setAside?.kind == kind { setAside = nil }
        guard var kept = queue, let id = nowPlaying, kept.kind != kind, !reachedEnd else { return }
        let position: Double
        var advanced = kept
        if let upNext, advanced.advance(repeat: playbackSettings.repeatMode, missing: missing) == upNext.video.id {
            kept = advanced
            position = upNext.video.startPosition(among: folders)
        } else if playback.videoID == id, playback.isReady {
            position = playback.currentTime
        } else {
            guard let video = videos.first(where: { $0.id == id }) else { return }
            position = video.startPosition(among: folders)
        }
        setAside = SetAsidePlayback(queue: kept, settings: playbackSettings, position: position)
        playback.pause()
    }

    /// Resume Music or Resume Video: plays what was set aside on from where it stopped, in its
    /// queue with its Shuffle and Repeat. What plays now is set aside in turn.
    func resumeSetAside() {
        guard let aside = setAside else { return }
        setAside = nil
        setAsideWhatPlays(for: aside.kind)
        playbackSettings = aside.settings
        queue = aside.queue
        start(aside.item, autoplay: true, at: aside.position)
    }

    /// Closes what was set aside, without playing it.
    func closeSetAside() {
        setAside = nil
    }

    /// Plays or pauses the item in the player; with none, `orPlay` plays something.
    func togglePlayback(orPlay: (() -> Void)?) {
        if playback.videoID != nil { playPause() } else { orPlay?() }
    }

    // MARK: The player's controls
    //
    // Trice's buttons, the keyboard and Now Playing act through these, so that only something the
    // person does stops Up Next's countdown: Play or Pause, a move to before the end, Previous, Next
    // or Esc. Skipping or seeking to the end, which ends the item, starts the countdown and leaves it
    // running.

    /// Play or Pause. While Up Next counts down it stops the countdown, and Up Next stays as a button.
    func playPause() {
        if playback.player.timeControlStatus == .paused { play() } else { pause() }
    }

    /// Plays the item in the player. While Up Next counts down it only stops the countdown; a
    /// finished item plays again from its beginning, and Up Next goes.
    func play() {
        guard playback.videoID != nil else { return }
        if upNext?.startsAt != nil {
            cancelUpNext()
            return
        }
        if upNext != nil || reachedEnd { clearUpNext() }
        listsHeld = true
        playback.play()
    }

    /// Pauses the item in the player. While Up Next counts down it stops the countdown instead.
    func pause() {
        if upNext?.startsAt != nil {
            cancelUpNext()
            return
        }
        playback.pause()
        settleLists()
    }

    /// Moves the item playing to `seconds`: a position slider or Now Playing.
    func seek(to seconds: Double) {
        moved(to: seconds)
        playback.seek(to: seconds)
    }

    /// Skips back or forward `seconds`.
    func skip(_ seconds: Double) {
        moved(to: playback.currentTime + seconds)
        playback.skip(seconds)
    }

    /// Skips back or forward by Settings' skip interval: ← and →, the Controls menu and the buttons of
    /// an item without a picture.
    func skipBack() { skip(-Double(skipInterval)) }

    func skipForward() { skip(Double(skipInterval)) }

    /// The item was moved to `seconds`. Before its end it is being watched again, so Up Next, or the
    /// end of the list, goes; at its end a countdown runs on.
    private func moved(to seconds: Double) {
        guard upNext != nil || reachedEnd, playback.videoID != nil, playback.duration > 0,
              seconds < playback.duration - 1 else { return }
        clearUpNext()
    }

    /// Whether Next has an item to go to.
    var canGoNext: Bool {
        nowPlaying != nil && queue?.nextItem(repeat: playbackSettings.repeatMode, missing: missing) != nil
    }

    /// Next: the queue's next item, which plays at once.
    func next() {
        guard var queue, let id = queue.advance(repeat: playbackSettings.repeatMode, missing: missing) else { return }
        self.queue = queue
        start(id, autoplay: true)
    }

    /// Previous: more than 3 seconds in, the item starts again; otherwise the item before plays.
    func previous() {
        guard nowPlaying != nil, var queue else { return }
        switch queue.goBack(at: playback.currentTime, repeat: playbackSettings.repeatMode, missing: missing) {
        case .restart:
            clearUpNext()
            playback.restart()
        case let .play(id):
            self.queue = queue
            start(id, autoplay: true)
        }
    }

    /// Plays the item Up Next shows, at once.
    func playUpNext() {
        guard upNext != nil else { return }
        next()
    }

    /// Stops Up Next's countdown; it stays as a button for the next item.
    func cancelUpNext() {
        countdown?.cancel()
        countdown = nil
        if let upNext, upNext.startsAt != nil {
            self.upNext = UpNext(video: upNext.video, startsAt: nil)
            settleLists()
        }
    }

    /// Closes the player. An item in Picture in Picture keeps playing there until it is closed.
    func stop() {
        clearUpNext()
        settleLists()
        if sleepTimer == .endOfItem { setSleepTimer(nil) }
        nowPlaying = nil
        guard !playback.isInPictureInPicture else { return }
        queue = nil
        playback.unload()
    }

    /// Repeat for the queue's list: off, then the whole list, then the item playing.
    func cycleRepeat() {
        let modes = RepeatMode.allCases
        let next = modes[((modes.firstIndex(of: playbackSettings.repeatMode) ?? 0) + 1) % modes.count]
        changeSettings { $0.repeatMode = next }
    }

    func setRepeat(_ mode: RepeatMode) { changeSettings { $0.repeatMode = mode } }

    /// Shuffle for the queue's list: on, the item playing stays and the others follow in a new
    /// order; off, the list's order comes back.
    func setShuffle(_ on: Bool) {
        changeSettings { $0.shuffle = on }
        queue?.setShuffled(on)
    }

    func setPlaysNextAutomatically(_ on: Bool) {
        changeSettings { $0.playsNextAutomatically = on }
        if !on { cancelUpNext() }
    }

    // MARK: Settings

    /// Settings' "Play next video automatically", for every list of videos without a choice of its
    /// own, the one playing and the one set aside too. Off, a countdown running stops.
    func setPlaysNextVideoAutomatically(_ on: Bool) {
        playsNextVideoAutomatically = on
        preferences.set(on, forKey: Self.playsNextVideoKey)
        if let kind = queue?.kind { playbackSettings = following(playbackSettings, for: kind) }
        if var aside = setAside {
            aside.settings = following(aside.settings, for: aside.kind)
            setAside = aside
        }
        if !playbackSettings.playsNextAutomatically { cancelUpNext() }
        playbackChanged()
    }

    /// Settings' skip interval, one of `SkipInterval.choices`.
    func setSkipInterval(_ seconds: Int) {
        skipInterval = SkipInterval.validated(seconds)
        preferences.set(skipInterval, forKey: Self.skipIntervalKey)
    }

    func setSpeed(_ speed: Float) { playback.setSpeed(speed) }

    /// The list a setting belongs to is the queue's; each list keeps its own.
    private func changeSettings(_ change: (inout PlaybackSettings) -> Void) {
        change(&playbackSettings)
        if let scope = queue?.scope { playbackSettings.save(for: scope, in: preferences) }
        playbackChanged()
    }

    /// Loads the queue's item `id` into the player, at `position` or where it starts. One whose
    /// copy is missing shows Re-import and Remove instead.
    private func start(_ id: UUID, autoplay: Bool, at position: Double? = nil) {
        if !isRestoringQueue { queueRestoredAtLaunch = false }
        clearUpNext()
        // Held from the start, before the first save can move the item.
        if autoplay { listsHeld = true }
        nowPlaying = id
        guard let video = videos.first(where: { $0.id == id }), !missing.contains(id), let library else {
            playback.unload()
            return
        }
        playback.keepsPlayingOffScreen = video.playbackKind(among: folders) == .music
        let start = position.map { min(max(0, $0), video.duration) } ?? video.startPosition(among: folders)
        playback.load(video, url: library.mediaURL(for: video), subtitles: subtitleTracks(of: video),
                      shownSubtitle: video.shownSubtitle, gain: gain(for: video), at: start, autoplay: autoplay)
        // A song or a music video not measured yet is measured first: it takes a moment.
        if video.loudness == nil { measureLoudness(first: video.duration <= Self.promptMeasuringLength ? id : nil) }
    }

    /// Items up to this long are measured before the others when they start to play.
    static let promptMeasuringLength: Double = 15 * 60

    /// The video's own subtitles, as the player lays them over it.
    private func subtitleTracks(of video: Video) -> [SubtitleMovie.Track] {
        guard let library, !video.isAudio else { return [] }
        return video.subtitles.map {
            SubtitleMovie.Track(id: $0.id, url: library.subtitleURL(for: $0), language: $0.language, name: $0.name)
        }
    }

    /// Plays the item in the player again from where it is, as it was, so a change to its
    /// subtitles shows.
    private func reloadPlaying() {
        guard let id = nowPlaying, playback.videoID == id, playback.isReady else { return }
        let wasPlaying = playback.isPlaying
        start(id, autoplay: wasPlaying, at: playback.currentTime)
    }

    /// The item playing ended: Repeat One plays it again, music goes on, a video counts down to
    /// the next item, or playback stops where "Play next automatically" is off or the queue ends.
    private func itemFinished(_ id: UUID) {
        guard id == nowPlaying, let queue else { return }
        if sleepTimer == .endOfItem {
            // Stop After Current Item: playback stops here, and offers the next item.
            setSleepTimer(nil)
            if let next = queue.nextItem(repeat: playbackSettings.repeatMode, missing: missing),
               let video = videos.first(where: { $0.id == next }), next != id {
                upNext = UpNext(video: video, startsAt: nil)
            } else {
                reachedEnd = true
            }
            settleLists()
            announce("Stopped after “\(videos.first { $0.id == id }?.title ?? "the item")”")
            return
        }
        switch queue.whenFinished(settings: playbackSettings, missing: missing) {
        case .restart:
            playback.restart()
        case .playNext:
            next()
        case let .countdown(next, seconds):
            guard let video = videos.first(where: { $0.id == next }) else { return }
            upNext = UpNext(video: video, startsAt: Date().addingTimeInterval(Double(seconds)))
            announce("Up next in \(seconds) seconds: \(video.title)")
            countdown = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                self?.playUpNext()
            }
        case let .offerNext(next):
            upNext = videos.first { $0.id == next }.map { UpNext(video: $0, startsAt: nil) }
            settleLists()
        case .stop:
            reachedEnd = true
            settleLists()
        }
    }

    private func clearUpNext() {
        countdown?.cancel()
        countdown = nil
        upNext = nil
        reachedEnd = false
    }

    /// Keeps Now Playing up to date. Up Next's countdown is not touched here: the player reports
    /// playing a moment after an item ended, so only the person's own actions stop it.
    ///
    /// While something plays the lists are held. Paused before its end, also with the player's own
    /// controls, they settle and the position is written.
    private func playbackChanged() {
        let playing = playback.isPlaying
        if playing {
            listsHeld = true
        } else if wasPlaying, playback.isReady, upNext == nil, !reachedEnd, playback.secondsLeft > 1 {
            settleLists()
            writeProgressNow()
            scheduleQueueWrite()
        }
        wasPlaying = playing
        if nowPlayingCenter == nil {
            nowPlayingCenter = NowPlaying(commands: .init(
                play: { [weak self] in self?.play() },
                pause: { [weak self] in self?.pause() },
                toggle: { [weak self] in self?.playPause() },
                next: { [weak self] in self?.next() },
                previous: { [weak self] in self?.previous() },
                seek: { [weak self] seconds in self?.seek(to: seconds) }))
        }
        let video = videos.first { $0.id == playback.videoID }
        let artwork = video.flatMap(artworkURL(for:))
        if let video, artwork == nil, !video.isAudio, framesAsked.insert(video.id).inserted {
            // Now Playing gets the item's frame once it is made.
            Task { [weak self] in
                guard let self, await self.picture(for: video) != nil, self.playback.videoID == video.id else { return }
                self.playbackChanged()
            }
        }
        nowPlayingCenter?.update(video, artworkURL: artwork,
                                 isMusic: video?.playbackKind(among: folders) == .music, isPlaying: playback.isPlaying,
                                 elapsed: playback.currentTime, duration: playback.duration, speed: playback.speed,
                                 hasNext: canGoNext)
    }

    /// Raises or lowers the volume in steps of a tenth, and unmutes.
    func changeVolume(by step: Float) {
        setVolume(volume + step, muted: false)
    }

    func toggleMute() { setVolume(volume, muted: !isMuted) }

    private func setVolume(_ value: Float, muted: Bool) {
        volume = min(1, max(0, (value * 10).rounded() / 10))
        isMuted = muted
        playback.setVolume(volume, muted: isMuted)
        remember(volume: volume, muted: isMuted)
    }

    /// Keeps the volume the player's own controls or the keyboard set, for the next item and launch.
    private func remember(volume: Float, muted: Bool) {
        self.volume = volume
        isMuted = muted
        preferences.set(volume, forKey: Self.volumeKey)
        preferences.set(muted, forKey: Self.mutedKey)
    }

    // MARK: Sleep timer

    /// Sets the sleep timer to pause playback after `duration`, or turns it off with nil. It is a
    /// time on the clock: it carries on from one item to the next, and over a pause.
    func setSleepTimer(after duration: Duration?) {
        guard let duration else { return setSleepTimer(nil) }
        let fires = Date().addingTimeInterval(Double(duration.components.seconds)
                                              + Double(duration.components.attoseconds) / 1e18)
        setSleepTimer(.at(fires))
    }

    /// Stop After Current Item: playback stops when the item playing ends, and offers the next.
    func setStopsAfterCurrentItem(_ on: Bool) {
        setSleepTimer(on ? .endOfItem : nil)
    }

    private func setSleepTimer(_ timer: SleepTimer?) {
        sleepTask?.cancel()
        sleepTask = nil
        playback.endFade()
        sleepTimer = timer
        guard case let .at(date) = timer else { return }
        sleepTask = Task { [weak self] in
            let fadeStart = date.addingTimeInterval(-SleepTimer.fade)
            try? await Task.sleep(for: .seconds(max(0, fadeStart.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            if self.playback.isPlaying { self.playback.fadeOut(over: SleepTimer.fade) }
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self.sleepTimerEnded()
        }
    }

    /// The sleep timer's time came: playback pauses where it is, and Up Next's countdown stops.
    private func sleepTimerEnded() {
        sleepTask = nil
        sleepTimer = nil
        cancelUpNext()
        if playback.player.timeControlStatus != .paused { pause() }
        playback.endFade()
        announce("Sleep timer: playback paused")
    }

    // MARK: Even Loudness

    /// Turns Even Loudness on or off, for the item playing too.
    func setEvenLoudness(_ on: Bool) {
        evenLoudness = on
        preferences.set(on, forKey: Self.evenLoudnessKey)
        if let video = videos.first(where: { $0.id == playback.videoID }) { playback.setGain(gain(for: video)) }
    }

    /// Even Loudness's volume for `video`: one louder than YouTube's loudness is turned down to it,
    /// as YouTube does; a quieter one, as most films are, and one not measured yet play as they are.
    func gain(for video: Video) -> Float {
        guard evenLoudness else { return 1 }
        return Loudness.gain(for: video.loudness)
    }

    /// Measures, in the background and one at a time, shortest first, the loudness of the items
    /// that have none: imports and downloads from before Trice kept it. `first` is measured before
    /// the others, as it is about to play. Each loudness is measured once, from Trice's copy, which
    /// is only read, and saved in the catalog. An item playing gets its volume when its loudness
    /// comes in its first seconds; later, from its next start, so a film never drops in volume
    /// halfway.
    func measureLoudness(first: UUID? = nil) {
        guard let library, !library.health.isReadOnly else { return }
        if let first { loudnessAsked.remove(first) }
        guard loudnessTask == nil else {
            if let first { loudnessPriority = first }
            return
        }
        loudnessPriority = first
        loudnessTask = Task { [weak self] in
            // Written together, every ten items or seconds and at the end, not once per item.
            var lastWrite = Date()
            while let self, let video = self.nextToMeasure() {
                self.loudnessAsked.insert(video.id)
                if let value = try? await Loudness.measure(library.mediaURL(for: video)).flatMap(Loudness.validated),
                   let index = self.videos.firstIndex(where: { $0.id == video.id }) {
                    self.unsavedLoudness[video.id] = value
                    self.videos[index].loudness = value
                    if self.playback.videoID == video.id, self.playback.currentTime < 15 {
                        self.playback.setGain(self.gain(for: self.videos[index]))
                    }
                }
                if !self.unsavedLoudness.isEmpty,
                   self.unsavedLoudness.count >= 10 || Date().timeIntervalSince(lastWrite) >= 10 || !self.hasWaitingToMeasure {
                    await self.writeLoudness(to: library)
                    lastWrite = Date()
                }
            }
            await self?.writeLoudness(to: library)
            self?.loudnessTask = nil
        }
    }

    /// Writes the loudness measured since the last write.
    private func writeLoudness(to library: VideoLibrary) async {
        let values = unsavedLoudness
        guard !values.isEmpty, (try? await library.setLoudness(values)) != nil else { return }
        for id in values.keys where unsavedLoudness[id] == values[id] { unsavedLoudness[id] = nil }
    }

    /// Waits until the items waiting are measured and their loudness is written.
    func loudnessSettled() async { await loudnessTask?.value }

    /// Whether `video` still waits to be measured.
    private func waitsToBeMeasured(_ video: Video) -> Bool {
        video.loudness == nil && !loudnessAsked.contains(video.id) && !missing.contains(video.id)
    }

    private var hasWaitingToMeasure: Bool { videos.contains(where: waitsToBeMeasured) }

    /// The item measured next: one about to play, else the shortest without a loudness.
    private func nextToMeasure() -> Video? {
        if let id = loudnessPriority {
            loudnessPriority = nil
            if let video = videos.first(where: { $0.id == id }), waitsToBeMeasured(video) { return video }
        }
        return videos.filter(waitsToBeMeasured).min { ($0.duration, $0.id.uuidString) < ($1.duration, $1.id.uuidString) }
    }

    // MARK: Own subtitles

    /// Adds subtitle files, SRT or WebVTT, to the video `id`, which shows the last of them from now
    /// on; one change that Undo takes back. Returns why any could not be added, or nil.
    @discardableResult
    func addSubtitles(_ urls: [URL], to id: UUID, reporting: Bool = true) async -> String? {
        guard let library, let before = videos.first(where: { $0.id == id }) else { return nil }
        var failures: [String] = []
        var after = before
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do { after = try await library.addSubtitles(from: url, to: id) }
            catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if after != before {
            await refresh()
            record(.subtitles(before: before, after: after))
            announce("Subtitles added to “\(after.title)”.")
            if nowPlaying == id { reloadPlaying() }
        }
        guard !failures.isEmpty else { return nil }
        let message = failures.joined(separator: "\n\n")
        if reporting { problem = message }
        return message
    }

    /// Puts the video's subtitles as `subtitles` and `shown` say, for Undo and Redo.
    func placeSubtitles(_ subtitles: [Subtitle], shown: UUID?, for id: UUID) async throws {
        guard let library else { return }
        try await library.setSubtitles(subtitles, shown: shown, for: id)
        await refresh()
        if nowPlaying == id { reloadPlaying() }
    }

    /// The person chose a subtitle in the player's menu: the video shows it the next time too.
    private func subtitleChosen(_ subtitle: UUID?, for id: UUID) {
        Task {
            guard let saved = try? await library?.showSubtitle(subtitle, for: id),
                  let index = videos.firstIndex(where: { $0.id == id }) else { return }
            videos[index].shownSubtitle = saved.shownSubtitle
        }
    }

    // MARK: Play Next and Add to Queue

    /// The queue Play Next and Add to Queue put items in: the one playing, for items of its kind, or
    /// else the one set aside, for items of its kind, so that music never rolls into a film.
    enum QueueTarget: Equatable { case playing, setAside }

    /// Where Play Next and Add to Queue would put `ids`; nil when no queue takes any of them, as when
    /// nothing is in the player (in Music too, something must play first).
    func queueTarget(for ids: [UUID]) -> QueueTarget? {
        if let queue, nowPlaying != nil, !queue.joinable(ids, library: videos, folders: folders).isEmpty { return .playing }
        if let aside = setAside, !aside.queue.joinable(ids, library: videos, folders: folders).isEmpty { return .setAside }
        return nil
    }

    /// Play Next: the items of `ids` that can join play after the item playing, before those added
    /// earlier and before the list goes on.
    func playNext(_ ids: [UUID]) { enqueue(ids, next: true) }

    /// Add to Queue: the items of `ids` that can join play after those added earlier, before the list
    /// goes on.
    func addToQueue(_ ids: [UUID]) { enqueue(ids, next: false) }

    private func enqueue(_ ids: [UUID], next: Bool) {
        guard let target = queueTarget(for: ids) else { return }
        var joined: [UUID] = []
        switch target {
        case .playing:
            guard var queue else { return }
            joined = next ? queue.playNext(ids, library: videos, folders: folders)
                : queue.addToQueue(ids, library: videos, folders: folders)
            self.queue = queue
            queueChanged()
        case .setAside:
            guard var aside = setAside else { return }
            joined = next ? aside.queue.playNext(ids, library: videos, folders: folders)
                : aside.queue.addToQueue(ids, library: videos, folders: folders)
            setAside = aside
        }
        let what = joined.count == 1 ? "“\(videos.first { $0.id == joined[0] }?.title ?? "The item")”" : "\(joined.count) items"
        let waiting = target == .setAside ? " The \(setAside?.kind == .video ? "video" : "music") set aside plays them when it is resumed." : ""
        announce("\(what) \(next ? "will play next" : "added to the queue").\(waiting)")
    }

    /// The items of the queue playing: those added with Play Next and Add to Queue, then the rest of
    /// the list, as Playing Next shows them.
    var upcoming: (added: [UUID], list: [UUID]) {
        queue?.upcoming(repeat: playbackSettings.repeatMode, missing: missing) ?? ([], [])
    }

    /// Takes items added with Play Next and Add to Queue out of the queue before they play.
    func removeFromQueue(_ ids: Set<UUID>) {
        guard var queue, !ids.isEmpty else { return }
        queue.removeAdded(ids)
        self.queue = queue
        queueChanged()
    }

    /// Reorders the items added with Play Next and Add to Queue.
    func moveInQueue(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard var queue else { return }
        queue.moveAdded(fromOffsets: offsets, toOffset: destination)
        self.queue = queue
        queueChanged()
    }

    /// Clear: takes out every item added with Play Next and Add to Queue.
    func clearQueue() {
        guard var queue, !queue.added.isEmpty else { return }
        queue.clearAdded()
        self.queue = queue
        queueChanged()
    }

    /// Plays an item of the queue now, as a double-click in Playing Next does: one added, or one of the
    /// list's still to come, skipping those before it.
    func playFromQueue(_ id: UUID) {
        guard var queue, let next = queue.jump(to: id, missing: missing) else { return }
        self.queue = queue
        start(next, autoplay: true)
    }

    /// After the queue playing changed: Up Next shows the item that comes next now, and at the end of
    /// the list an item added is offered.
    private func queueChanged() {
        guard let queue else { return }
        let next = queue.nextItem(repeat: playbackSettings.repeatMode, missing: missing)
        if let upNext {
            if let next, let video = videos.first(where: { $0.id == next }) {
                if next != upNext.video.id { self.upNext = UpNext(video: video, startsAt: upNext.startsAt) }
            } else {
                clearUpNext()
                reachedEnd = true
                settleLists()
            }
        } else if reachedEnd, let next, let video = videos.first(where: { $0.id == next }) {
            reachedEnd = false
            upNext = UpNext(video: video, startsAt: nil)
        }
        playbackChanged()
    }

    // MARK: The queue kept between launches

    /// Writes what plays to `queue.json` a moment after it changed, so a quick run of changes is
    /// written once.
    private func scheduleQueueWrite() {
        guard !isRestoringQueue, library != nil else { return }
        queueWrite?.cancel()
        queueWrite = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.writeQueueNow()
        }
    }

    /// Writes what plays now, the queue with its item and where it is and the queue set aside, next to
    /// the catalog. Nothing in a library opened read-only.
    func writeQueueNow() {
        queueWrite?.cancel()
        queueWrite = nil
        guard let library, !library.health.isReadOnly, !isRestoringQueue else { return }
        let aside = setAside.map { SavedPlayback.Kept(queue: $0.queue, position: $0.position) }
        try? SavedPlayback(playing: playingNow, setAside: aside).write(to: library.directory)
    }

    /// The queue playing and where its item is, as it is to be opened again; a finished video waiting
    /// on Up Next at its next item, and nothing once the queue played to its end.
    private var playingNow: SavedPlayback.Kept? {
        guard var kept = queue, let id = nowPlaying, kept.current == id, !reachedEnd else { return nil }
        if let upNext, kept.advance(repeat: playbackSettings.repeatMode, missing: missing) == upNext.video.id {
            return SavedPlayback.Kept(queue: kept, position: upNext.video.startPosition(among: folders))
        }
        if let queue, playback.videoID == id, playback.isReady {
            return SavedPlayback.Kept(queue: queue, position: playback.currentTime)
        }
        guard let queue, let video = videos.first(where: { $0.id == id }) else { return nil }
        return SavedPlayback.Kept(queue: queue, position: video.startPosition(among: folders))
    }

    /// Opens what the last run left playing, paused at its item, as Music does at launch, and what it
    /// had set aside. A video starts where the catalog says it stopped, a song where it was; an item
    /// no longer in the library, or not on this device, isn't opened.
    private func restoreQueue(from library: VideoLibrary) {
        guard nowPlaying == nil, let saved = SavedPlayback.read(from: library.directory) else { return }
        isRestoringQueue = true
        defer { isRestoringQueue = false }
        if let kept = saved.setAside {
            var queue = kept.queue
            queue.update(library: videos, folders: folders, playlists: playlists)
            if videos.contains(where: { $0.id == queue.current }) {
                setAside = SetAsidePlayback(queue: queue,
                                            settings: following(PlaybackSettings.saved(for: queue.scope, in: preferences),
                                                                for: queue.kind),
                                            position: kept.position)
            }
        }
        guard let kept = saved.playing else { return }
        var queue = kept.queue
        queue.update(library: videos, folders: folders, playlists: playlists)
        guard let video = videos.first(where: { $0.id == queue.current }), !missing.contains(video.id) else { return }
        playbackSettings = following(PlaybackSettings.saved(for: queue.scope, in: preferences), for: queue.kind)
        self.queue = queue
        let position = video.playbackKind(among: folders) == .music ? kept.position : video.startPosition(among: folders)
        start(video.id, autoplay: false, at: position)
        queueRestoredAtLaunch = true
    }

    // MARK: Playlists

    /// Makes a playlist holding `items`, those the library has, in their order; Undo takes it away
    /// again. Returns it, or why it couldn't be made.
    func createPlaylist(named name: String, adding items: [UUID] = []) async -> Result<Playlist, any Error> {
        guard let library else { return .failure(LibraryError.invalidCatalog) }
        do {
            let playlist = try await library.createPlaylist(named: name, items: items)
            await refresh()
            record(.createPlaylist(playlist))
            return .success(playlist)
        } catch {
            return .failure(error)
        }
    }

    /// Renames a playlist, which Undo takes back. Returns a message to show next to the name, or nil.
    func renamePlaylist(_ playlist: Playlist, to name: String) async -> String? {
        do {
            guard let renamed = try await library?.renamePlaylist(playlist.id, to: name) else { return nil }
            await refresh()
            if renamed.name != playlist.name { record(.renamePlaylist(before: playlist, after: renamed)) }
            return nil
        } catch { return error.localizedDescription }
    }

    /// Deletes a playlist; its items stay in the library. Undo brings it back with them.
    func deletePlaylist(_ playlist: Playlist) async {
        guard let library else { return }
        do {
            let deleted = try await library.deletePlaylist(playlist.id)
            await refresh()
            record(.deletePlaylist(deleted))
        } catch { problem = error.localizedDescription }
    }

    /// Adds items to the end of a playlist, leaving out those it has already; Undo takes them out.
    func addToPlaylist(_ ids: [UUID], playlist id: UUID) async {
        guard let playlist = playlist(id) else { return }
        await changePlaylist(playlist, .add, to: playlist.adding(ids))
    }

    /// Takes items out of a playlist; they stay in the library. Undo puts them back in their places.
    func removeFromPlaylist(_ ids: Set<UUID>, playlist id: UUID) async {
        guard let playlist = playlist(id) else { return }
        await changePlaylist(playlist, .remove, to: playlist.removing(ids))
    }

    /// Moves a playlist's items, as a drag in the list does; Undo puts them back.
    func movePlaylistItems(_ id: UUID, fromOffsets offsets: IndexSet, toOffset destination: Int) async {
        guard let playlist = playlist(id) else { return }
        await changePlaylist(playlist, .reorder, to: playlist.moving(fromOffsets: offsets, toOffset: destination))
    }

    /// Moves items up (negative `offset`) or down one place in a playlist, as Move Up and Move Down do.
    func shiftPlaylistItems(_ ids: Set<UUID>, in id: UUID, by offset: Int) async {
        guard let playlist = playlist(id) else { return }
        await changePlaylist(playlist, .reorder, to: playlist.shifting(ids, by: offset))
    }

    /// Whether Move Up or Move Down can move any of `ids` in the playlist.
    func canShift(_ ids: Set<UUID>, in id: UUID, by offset: Int) -> Bool {
        guard let playlist = playlist(id) else { return false }
        return playlist.shifting(ids, by: offset) != playlist.items
    }

    private func changePlaylist(_ playlist: Playlist, _ edit: LibraryChange.PlaylistEdit, to items: [UUID]) async {
        guard let library, items != playlist.items else { return }
        do {
            let saved = try await library.setPlaylistItems(playlist.id, items)
            await refresh()
            if saved.items != playlist.items {
                record(.playlistItems(saved, edit, before: playlist.items, after: saved.items))
            }
        } catch { problem = error.localizedDescription }
    }

    /// Puts a playlist's items as `items` say, for Undo and Redo, and a deleted or new playlist back
    /// or away.
    func placePlaylistItems(_ id: UUID, _ items: [UUID]) async throws {
        guard let library else { return }
        try await library.setPlaylistItems(id, items)
        await refresh()
    }

    // MARK: Folders

    /// Makes a folder and moves `items` into it. Returns the folder, or why it could not be made.
    func createFolder(named name: String, kind: Folder.Kind, moving items: Set<UUID> = []) async -> Result<Folder, any Error> {
        guard let library else { return .failure(LibraryError.invalidCatalog) }
        do {
            let folder = try await library.createFolder(named: name, kind: kind)
            if !items.isEmpty { try? await library.move(items, to: folder.id) }
            await refresh()
            return .success(folder)
        } catch {
            return .failure(error)
        }
    }

    /// Renames a folder or changes its kind, which Undo takes back. Returns a message to show next
    /// to the name, or nil.
    func updateFolder(_ folder: Folder, name: String, kind: Folder.Kind) async -> String? {
        do {
            guard let updated = try await library?.updateFolder(folder.id, name: name, kind: kind) else { return nil }
            await refresh()
            if updated != folder { record(.editFolder(before: folder, after: updated)) }
            return nil
        } catch { return error.localizedDescription }
    }

    /// Deletes a folder; its items become Unfiled, or with `deletingItems` leave the library. Undo
    /// brings it back with its items.
    func deleteFolder(_ folder: Folder, deletingItems: Bool) async {
        guard let library else { return }
        do {
            let deleted = try await library.deleteFolderKeepingCopies(folder.id, deletingItems: deletingItems)
            if let nowPlaying, deleted.removed.ids.contains(nowPlaying) { stop() }
            await refresh(checkingFiles: !deleted.removed.isEmpty)
            record(.deleteFolder(deleted, deletingItems: deletingItems))
        } catch { problem = error.localizedDescription }
    }

    /// Moves items into a folder, or with nil to Unfiled. Undo puts each back where it was.
    func move(_ ids: Set<UUID>, to folderID: UUID?) async {
        guard !ids.isEmpty, let library else { return }
        let before = Dictionary(uniqueKeysWithValues: videos.filter { ids.contains($0.id) }.map { ($0.id, $0.folderID) })
        do {
            try await library.move(ids, to: folderID)
            await refresh()
            record(.move(before: before, to: folderID))
        } catch { problem = error.localizedDescription }
    }

    static let uiTestLibraryKey = "TRICE_UI_TEST_LIBRARY"

    /// True when the app only hosts unit tests. Those tests make their own libraries, and the host
    /// must not open the real one (opening sweeps and repairs files).
    static var isHostingUnitTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil && environment[uiTestLibraryKey] == nil
    }

    static func defaultDirectory() throws -> URL {
        if ProcessInfo.processInfo.environment[uiTestLibraryKey] == "1" {
            // UI tests start from an empty library of their own.
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("UITestLibrary-" + UUID().uuidString, isDirectory: true)
        }
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                  in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent("Trice", isDirectory: true)
    }

    /// Imports one request of the import queue (LibraryIntake.swift), into a folder or with nil into
    /// Unfiled. With a target, the first file becomes that video's new copy and keeps its name,
    /// progress and folder. Subtitle files among the files go with the video they are named for, or
    /// the one video imported with them, else with the request's `subtitlesFor`. Files that fail are
    /// listed in the problem banner, with Retry for those that might import another time. A
    /// transfer's items go into their own folders, with what the transfer says of them. Returns the
    /// items imported.
    @discardableResult
    func runImport(_ request: ImportRequest) async -> [Video] {
        guard let library else { return [] }
        let target = request.target
        let folderID = request.folderID
        let files = target == nil ? request.urls : Array(request.urls.prefix(1))
        let subtitleFiles = target == nil ? files.filter(SubtitleFile.isSubtitle) : []
        let urls = files.filter { !SubtitleFile.isSubtitle($0) }
        var importedFrom: [(file: URL, video: Video)] = []
        let folderName = target == nil ? folder(folderID)?.name : nil
        // iOS gives a backgrounded import a little more time; if that runs out the import is
        // cancelled and its partial copy removed (or swept at the next launch). On the Mac this
        // keeps App Nap from slowing the copy down.
        let activity = BackgroundActivity(name: "Import videos") { [weak self] in self?.cancelImport() }
        defer { activity.end() }
        var failures: [ImportFailure] = []
        var imported = 0
        var cancelled = false
        // A transfer's folders, found or made by name for its items.
        var transferFolders: [String: UUID] = [:]
        for (offset, url) in urls.enumerated() {
            if Task.isCancelled { cancelled = true; break }
            let index = offset + 1
            let sent = target == nil ? request.transfer?.item(for: url) : nil
            var destination = target == nil ? folderID : nil
            if let sent { destination = await folder(for: sent.item.folder, in: library, made: &transferFolders) }
            // A folder the transfer just made isn't listed yet: its name is the transfer's.
            let destinationName = sent == nil ? folderName
                : destination.flatMap { folder($0)?.name ?? sent?.item.folder?.name }
            importing = ImportStatus(name: sent?.item.title ?? url.lastPathComponent, index: index, count: urls.count,
                                     fraction: 0, folderName: destinationName, waiting: waitingImportFiles)
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let staged = try await library.stageImport(from: url, title: sent?.item.title, sourceURL: sent?.item.source,
                                                           channel: sent?.item.artist, artwork: sent?.artwork,
                                                           folderID: destination, loudness: sent?.item.loudness) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.importing?.index == index else { return }
                        self.importing?.fraction = fraction
                    }
                }
                do {
                    try Task.checkCancellation()
                    let duration = try await Self.playableDuration(of: staged.url)
                    try Task.checkCancellation()
                    let video = try await library.commitImport(staged, duration: duration, replacing: target?.id)
                    if let sent { await applyTransfer(sent, to: video, in: library) }
                    importedFrom.append((url, video))
                    if let target, nowPlaying == target.id { open(video.id) }
                } catch {
                    library.discard(staged)
                    throw error
                }
                imported += 1
                await refresh(checkingFiles: true)
            } catch is CancellationError {
                cancelled = true
                break
            } catch {
                failures.append(ImportFailure(file: url, error: error))
            }
        }
        importing = nil
        if let id = request.playlistID, let playlist = playlist(id), !importedFrom.isEmpty {
            // Dropped, pasted or picked on a playlist: the items join it, at its end.
            _ = try? await library.setPlaylistItems(id, playlist.adding(importedFrom.map(\.video.id)))
            await refresh()
        }
        if !urls.isEmpty { announce(imported: imported, of: urls.count, cancelled: cancelled) }
        var subtitleProblems: [String] = []
        if !subtitleFiles.isEmpty, !cancelled {
            subtitleProblems = await addSubtitles(subtitleFiles, importedWith: importedFrom, fallback: request.subtitlesFor)
        }
        if !failures.isEmpty || !subtitleProblems.isEmpty {
            reportImportFailures(failures, of: urls.count, request: request, subtitleProblems: subtitleProblems)
        }
        return importedFrom.map(\.video)
    }

    /// Adds subtitle files that came with an import to the video each is named for ("Film.en.srt"
    /// for "Film.mp4"), else to the one video imported with them, else to `fallback`. Returns what
    /// went wrong, one line per file.
    private func addSubtitles(_ files: [URL], importedWith imported: [(file: URL, video: Video)],
                              fallback: UUID?) async -> [String] {
        var failures: [String] = []
        var byVideo: [(UUID, [URL])] = []
        for file in files {
            let named = imported.first { SubtitleFile.belongs(file, to: $0.file) }?.video.id
            let only = imported.count == 1 ? imported.first?.video.id : nil
            guard let id = named ?? only ?? fallback else {
                failures.append("\(file.lastPathComponent): Trice couldn’t tell which video these subtitles are for. "
                                + "Select the video and choose Add Subtitles…")
                continue
            }
            if let index = byVideo.firstIndex(where: { $0.0 == id }) { byVideo[index].1.append(file) } else { byVideo.append((id, [file])) }
        }
        for (id, files) in byVideo {
            if let message = await addSubtitles(files, to: id, reporting: false) { failures.append(message) }
        }
        return failures
    }

    /// Returns a message to show next to the name field, or nil once the name is saved.
    func rename(_ video: Video, to title: String) async -> String? {
        await editDetails(of: video, title: title, artist: video.channel ?? "", folderID: video.folderID)
    }

    /// The Info sheet's edits: the title, the artist or channel, the folder and, when given, the
    /// video's own subtitles that are left, in one change that Undo takes back. Returns a message to
    /// show in the sheet, or nil once they are saved.
    func editDetails(of video: Video, title: String, artist: String, folderID: UUID?,
                     subtitles: [Subtitle]? = nil) async -> String? {
        guard let library else { return LibraryError.invalidCatalog.localizedDescription }
        let before = videos.first { $0.id == video.id } ?? video
        do {
            var after = try await library.editDetails(video.id, title: title, channel: artist, folderID: folderID)
            let subtitlesChanged = subtitles.map { $0 != before.subtitles } ?? false
            if subtitlesChanged, let subtitles {
                after = try await library.setSubtitles(subtitles, shown: before.shownSubtitle, for: video.id)
            }
            await refresh()
            if subtitlesChanged, nowPlaying == video.id { reloadPlaying() }
            if after.title != before.title || after.channel != before.channel || after.folderID != before.folderID
                || after.subtitles != before.subtitles {
                record(.editDetails(before: before, after: after))
            }
            return nil
        } catch { return error.localizedDescription }
    }

    func remove(_ video: Video) async { await remove([video.id]) }

    /// Removes items with Trice's copies and their progress, all or none. Undo brings them back;
    /// their copies are deleted once it no longer can.
    func remove(_ ids: Set<UUID>, removingWatched: Bool = false) async {
        guard !ids.isEmpty, let library else { return }
        do {
            let removed = try await library.removeKeepingCopies(ids)
            // Otherwise an iPhone stays on an empty page for the removed video.
            if let nowPlaying, ids.contains(nowPlaying) { stop() }
            await refresh(checkingFiles: true)
            record(.remove(removed, watched: removingWatched))
        } catch { problem = error.localizedDescription }
    }

    // MARK: Watched

    /// Whether `video`'s row has the watched check mark: a video watched to the end or marked so.
    func showsWatched(_ video: Video) -> Bool {
        video.isWatched && video.playbackKind(among: folders) == .video
    }

    /// The videos among `ids`: only videos are watched, music never.
    func videosToMark(_ ids: Set<UUID>) -> [Video] {
        videos.filter { ids.contains($0.id) && $0.playbackKind(among: folders) == .video }
    }

    /// Marks videos as watched or unwatched; either way each starts from the beginning next time.
    /// Undo puts back where they were.
    func setWatched(_ ids: Set<UUID>, _ watched: Bool) async {
        let marked = Set(videosToMark(ids).filter { $0.isWatched != watched }.map(\.id))
        guard !marked.isEmpty, let library else { return }
        do {
            let before = try await library.setWatched(marked, watched)
            showAsItIs(marked)
            await refresh()
            record(.setWatched(marked, watched, before: before))
        } catch { problem = error.localizedDescription }
    }

    /// Removes the watched videos `scope` shows, after the person confirmed; Undo brings them back.
    func removeWatched(in scope: LibraryScope) async {
        await remove(summary(of: scope).watched, removingWatched: true)
    }

    func saveProgress(_ video: Video, seconds: Double) async { await queueSave(id: video.id, seconds: seconds).value }

    /// Before the app quits: pauses the video that is playing, in the window or in Picture in
    /// Picture, saves where it is, cancels a running import and waits for all of it. Copies kept
    /// for Undo are deleted: Undo ends with the app.
    ///
    /// The video comes from `playback`, which the model owns, not from a player view. Choosing
    /// another video ends the previous playback (saving its position) before the next player view
    /// appears, and a view that goes away only reaches its own playback, which by then has ended.
    func prepareToQuit() async {
        playback.pause()
        writeQueueNow()
        cancelImport()
        await lastSave?.value
        await writeKeptProgress()
        await importTask?.value
        await lastChange?.value
        await endUndoForRemovals()
    }

    /// How long progress saved while something plays stays in memory before the catalog is written.
    static let progressWriteDelay: Duration = .seconds(30)

    /// Saves run one after another in the order they were asked for, so an older position never
    /// replaces a newer one and quitting can wait for all of them. A `checkpoint` (a pause, a switch
    /// to another item, the end of one, the app leaving the screen) writes the catalog; the saves
    /// every five seconds of playback stay in memory, and the catalog is written within 30 seconds.
    @discardableResult
    func queueSave(id: UUID, seconds: Double, checkpoint: Bool = true) -> Task<Void, Never> {
        let previous = lastSave
        let save = Task { [weak self] in
            await previous?.value
            await self?.writeProgress(id: id, seconds: seconds, checkpoint: checkpoint)
        }
        lastSave = save
        return save
    }

    /// A save changes the one item in memory, in place: the lists aren't reloaded, and no file is
    /// checked.
    private func writeProgress(id: UUID, seconds: Double, checkpoint: Bool) async {
        do {
            guard let saved = try await library?.recordPlayback(id, at: seconds, saving: checkpoint) else { return }
            replaceAfterPlayback(saved)
            if checkpoint {
                progressWrite?.cancel()
                progressWrite = nil
            } else if progressWrite == nil {
                progressWrite = Task { [weak self] in
                    try? await Task.sleep(for: Self.progressWriteDelay)
                    guard !Task.isCancelled, let self else { return }
                    self.progressWrite = nil
                    await self.writeKeptProgress()
                }
            }
        }
        catch LibraryError.missingVideo { /* The user may have just removed the playing item. */ }
        catch { reportProgressNotSaved(error) }
    }

    /// Writes the progress kept in memory once the saves asked for so far are done.
    private func writeProgressNow() {
        let previous = lastSave
        lastSave = Task { [weak self] in
            await previous?.value
            await self?.writeKeptProgress()
        }
    }

    func writeKeptProgress() async {
        progressWrite?.cancel()
        progressWrite = nil
        do { try await library?.saveProgress() }
        catch { reportProgressNotSaved(error) }
    }

    /// Puts the item as a save left it in its place in `videos`. While the lists are held, they
    /// keep placing it as it was.
    private func replaceAfterPlayback(_ video: Video) {
        guard let index = videos.firstIndex(where: { $0.id == video.id }) else { return }
        if listsHeld, heldForLists[video.id] == nil { heldForLists[video.id] = HeldPlayState(videos[index]) }
        videos[index] = video
    }

    /// Reloads the lists from the library. Whether each copy is on this device is checked only
    /// with `checkingFiles`: at launch and after imports, removals and restores.
    func refresh(checkingFiles: Bool = false) async {
        videos = await library?.allVideos() ?? []
        // Loudness measured a moment ago and not written yet.
        for index in videos.indices where videos[index].loudness == nil {
            if let value = unsavedLoudness[videos[index].id] { videos[index].loudness = value }
        }
        folders = await library?.allFolders() ?? []
        playlists = await library?.allPlaylists() ?? []
        if checkingFiles {
            missing = await library?.missingVideoIDs() ?? []
        } else {
            let listed = Set(videos.map(\.id))
            if !missing.isSubset(of: listed) { missing.formIntersection(listed) }
        }
        if let hint = sortingHintFolder, library != nil, !folders.contains(where: { $0.id == hint }) { dismissSortingHint() }
        if var queue {
            queue.update(library: videos, folders: folders, playlists: playlists)
            self.queue = queue
            // A folder's kind changed: its queue follows Settings for that kind now.
            let settings = following(playbackSettings, for: queue.kind)
            if settings != playbackSettings { playbackSettings = settings }
        }
        if var aside = setAside {
            // What was set aside goes when its item leaves the library.
            if videos.contains(where: { $0.id == aside.item }) {
                aside.queue.update(library: videos, folders: folders, playlists: playlists)
                if aside != setAside { setAside = aside }
            } else {
                setAside = nil
            }
        }
        measureLoudness()
        if let id = nowPlaying, !videos.contains(where: { $0.id == id }) {
            stop()
        } else if let id = playback.videoID, missing.contains(id) || !videos.contains(where: { $0.id == id }) {
            playback.unload()
        }
    }

    /// Adds back copies whose catalog entries were lost, as "Recovered video". A copy that cannot
    /// be played stays where it is.
    private func adoptUnlistedMedia(of library: VideoLibrary) async -> Int {
        var recovered = 0
        for file in await library.unlistedMedia() {
            guard let duration = try? await Self.playableDuration(of: file),
                  (try? await library.adopt(file, duration: duration, title: "Recovered video")) != nil else { continue }
            recovered += 1
        }
        if recovered > 0 { await refresh(checkingFiles: true) }
        return recovered
    }

    private static func summary(of health: LibraryHealth, recovered: Int) -> String? {
        var parts: [String] = []
        if health.catalogWasUnreadable {
            parts.append("Trice's list of videos could not be read, so it was rebuilt from the videos on this device.")
        } else if health.droppedEntries + health.repairedEntries + health.droppedFolders + health.renamedFolders
                    + health.unfiledEntries > 0 {
            parts.append("Trice repaired its list of videos.")
        }
        if health.droppedFolders > 0 {
            parts.append(health.droppedFolders == 1 ? "1 folder could not be read."
                                                    : "\(health.droppedFolders) folders could not be read.")
        }
        if health.unfiledEntries > 0 {
            parts.append(health.unfiledEntries == 1 ? "1 item whose folder was lost is in Unfiled now."
                                                    : "\(health.unfiledEntries) items whose folder was lost are in Unfiled now.")
        }
        if health.renamedFolders > 0 {
            parts.append(health.renamedFolders == 1 ? "1 folder was renamed to keep folder names unique."
                                                    : "\(health.renamedFolders) folders were renamed to keep folder names unique.")
        }
        if recovered > 0 {
            parts.append(recovered == 1 ? "1 video was added back as “Recovered video”."
                                        : "\(recovered) videos were added back as “Recovered video”.")
        }
        if health.repairedEntries > 0 {
            parts.append(health.repairedEntries == 1 ? "1 name or saved position was reset."
                                                     : "\(health.repairedEntries) names or saved positions were reset.")
        }
        if health.preservedCatalog != nil { parts.append("A copy of the original list is kept with Trice's files.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func announce(imported: Int, of count: Int, cancelled: Bool) {
        announce(cancelled ? "Import cancelled. \(imported) of \(count) imported."
                 : imported == count ? "Import finished." : "Imported \(imported) of \(count) items.")
    }

    /// Says `text` with VoiceOver.
    func announce(_ text: String) {
        #if os(macOS)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        #else
        UIAccessibility.post(notification: .announcement, argument: text)
        #endif
    }

    /// Checks the library's own copy, which is complete and local, rather than the picked file: it
    /// must play and have a picture or sound.
    static func playableDuration(of url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        do {
            guard try await asset.load(.isPlayable) else { throw LibraryError.invalidVideo }
            // AVFoundation's own `load(.tracks)`, not the imported `loadTracks(withMediaType:)`, whose
            // continuation crashed the Mac test host on macOS 15 (see Loudness.measureHere).
            let tracks = try await asset.load(.tracks)
            guard tracks.contains(where: { $0.mediaType == .video || $0.mediaType == .audio }) else {
                throw LibraryError.invalidVideo
            }
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite, seconds > 0 else { throw LibraryError.invalidVideo }
            return seconds
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LibraryError.invalidVideo
        }
    }
}

#if os(macOS)
/// Keeps App Nap from slowing an import down while Trice is in the background, and ends that
/// exactly once. A Mac does not stop an import early, so `onExpiry` is never called.
@MainActor
private final class BackgroundActivity {
    private var activity: NSObjectProtocol?

    init(name: String, onExpiry: @escaping @MainActor @Sendable () -> Void) {
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: name)
    }

    func end() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
    }
}
#else
/// Asks iOS for extra time while an import runs, and ends that request exactly once.
@MainActor
private final class BackgroundActivity {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(name: String, onExpiry: @escaping @MainActor @Sendable () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                onExpiry()
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
#endif
