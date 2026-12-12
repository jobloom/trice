import Foundation
import TriceCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The download the library shows at the bottom of the list.
struct ActiveDownload: Equatable {
    var title: String
    var qualityLabel: String
    /// The folder it goes into, or nil for Unfiled.
    var folderID: UUID? = nil
    var progress: DownloadProgress?
}

/// Where the notice's acceptance, the cellular choice, what a download saves by default and the
/// queue are kept: the app's preferences, or only memory while UI tests run, so that every test
/// starts like a first launch.
final class DownloadSettings: @unchecked Sendable {
    static let cellularKey = "downloadOverCellular"
    static let queueKey = "downloadQueue"
    /// The video quality chosen last in the download sheet or in Settings, as its label ("1080p").
    static let qualityKey = "downloadQuality"
    static let musicAudioOnlyKey = "musicFoldersDownloadAudioOnly"
    static let videoAudioOnlyKey = "videoFoldersDownloadAudioOnly"
    private let isPersistent: Bool
    private let lock = NSLock()
    private var noticeAccepted = false
    private var cellular = false
    private var savedQueue = DownloadQueue()
    private var savedDefaults = DownloadDefaults()

    init(persistent: Bool) { isPersistent = persistent }

    var isNoticeAccepted: Bool {
        isPersistent ? DownloadNotice.isAccepted() : lock.withLock { noticeAccepted }
    }

    func acceptNotice() {
        if isPersistent { DownloadNotice.accept() } else { lock.withLock { noticeAccepted = true } }
    }

    /// Off unless the person turns it on.
    var allowsCellular: Bool {
        get { isPersistent ? UserDefaults.standard.bool(forKey: Self.cellularKey) : lock.withLock { cellular } }
        set {
            if isPersistent { UserDefaults.standard.set(newValue, forKey: Self.cellularKey) }
            else { lock.withLock { cellular = newValue } }
        }
    }

    /// What a download saves unless the sheet changes it: Settings' choice for each kind of folder,
    /// and the video quality chosen last, there or in the sheet.
    var defaults: DownloadDefaults {
        get {
            guard isPersistent else { return lock.withLock { savedDefaults } }
            let stored = UserDefaults.standard
            return DownloadDefaults(musicAudioOnly: stored.object(forKey: Self.musicAudioOnlyKey) as? Bool ?? true,
                                    videoAudioOnly: stored.object(forKey: Self.videoAudioOnlyKey) as? Bool ?? false,
                                    quality: stored.string(forKey: Self.qualityKey))
        }
        set {
            guard isPersistent else { return lock.withLock { savedDefaults = newValue } }
            let stored = UserDefaults.standard
            stored.set(newValue.musicAudioOnly, forKey: Self.musicAudioOnlyKey)
            stored.set(newValue.videoAudioOnly, forKey: Self.videoAudioOnlyKey)
            if let quality = newValue.quality { stored.set(quality, forKey: Self.qualityKey) }
            else { stored.removeObject(forKey: Self.qualityKey) }
        }
    }

    /// The downloads still to do, with the one running, as the queue was last changed. A queue that
    /// can't be read starts empty.
    var queue: DownloadQueue {
        get {
            guard isPersistent else { return lock.withLock { savedQueue } }
            guard let data = UserDefaults.standard.data(forKey: Self.queueKey) else { return DownloadQueue() }
            return (try? JSONDecoder().decode(DownloadQueue.self, from: data)) ?? DownloadQueue()
        }
        set {
            guard isPersistent else { return lock.withLock { savedQueue = newValue } }
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.queueKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: Self.queueKey)
            }
        }
    }
}

/// What the downloads need of the library: folder names and kinds, and what is in it already.
struct DownloadsLibrary {
    /// The name of a library folder, for the downloads bar; nil once the folder is gone.
    var folderName: (UUID) -> String?
    var folderKind: (UUID) -> Folder.Kind? = { _ in nil }
    /// The items downloaded from a YouTube video before, by its video ID.
    var downloads: (String) -> [Video] = { _ in [] }
}

/// YouTube downloads for the library screens: the personal-use notice, looking up a link and
/// choosing what to save, the queue of downloads, the one that runs and the ones that stopped.
/// `DownloadEngine` does the work.
///
/// One download runs at a time. Download stays available: another download waits its turn in the
/// queue, which can be reordered and cancelled and goes on after a relaunch. A download that fails
/// says so in its row of the downloads bar, never in an alert over what plays, with Retry or Resume.
@MainActor
final class DownloadsModel: ObservableObject {
    @Published private(set) var isNoticeAccepted: Bool
    /// The link field: one link to look up, or several, which are queued at once.
    @Published var link = "" {
        didSet { if YouTubeLink.all(in: link).count > 1 { clearFound() } }
    }
    @Published private(set) var isLookingUp = false
    @Published private(set) var found: YouTubeVideo?
    @Published var chosenQualityID: DownloadQuality.ID?
    @Published private(set) var lookupProblem: String?
    /// The folder the next download goes into, nil for Unfiled: the folder on screen when the sheet
    /// opens, or another one chosen in it.
    @Published var destination: UUID? {
        didSet { suggestNames() }
    }
    /// Download the sound alone, as M4A. A Music folder starts with it on.
    @Published var audioOnly = false {
        didSet { suggestNames() }
    }
    /// The title and artist the download is saved with: YouTube's, or for music the cleaned ones
    /// Trice suggests, as the person confirms or changes them in the sheet.
    @Published var title = ""
    @Published var artist = ""
    /// The items the video found was downloaded as before: the sheet says so, with Show and
    /// Download Again.
    @Published private(set) var alreadyInLibrary: [Video] = []
    /// The video found downloads now, waits its turn or stopped.
    @Published private(set) var alreadyInDownloads = false
    /// The downloads still to do: those waiting, those that couldn't start, and the one running.
    @Published private(set) var queue: DownloadQueue {
        didSet {
            settings.queue = queue
            notices.setCount(queue.pendingCount)
        }
    }
    @Published private(set) var active: ActiveDownload?
    /// Downloads that stopped after they started, each with Resume and Remove.
    @Published private(set) var interrupted: [InterruptedDownload] = []
    /// Why a stopped download stopped, when it failed in this run, by its id.
    @Published private(set) var failures: [UUID: String] = [:]
    /// iPhone and iPad only: without it, downloads wait for Wi-Fi.
    @Published var allowsCellular: Bool {
        didSet {
            settings.allowsCellular = allowsCellular
            engine.setAllowsCellular(allowsCellular)
        }
    }
    /// What a download saves unless the sheet changes it, as Settings shows it: the sound alone or the
    /// video for each kind of folder, and the video quality chosen last, in the sheet or in Settings.
    @Published var defaults: DownloadDefaults {
        didSet { settings.defaults = defaults }
    }

    let engine: DownloadEngine
    let notices: DownloadNotices
    private let library: DownloadsLibrary
    private let settings: DownloadSettings
    private let finished: (Video) async -> Void
    private var lookup: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var backgroundTime: BackgroundTime?
    /// Videos looked up in the sheet, with the title confirmed there, by queue entry: they need no
    /// second look-up when their turn comes.
    private var looked: [UUID: (video: YouTubeVideo, quality: DownloadQuality?)] = [:]
    /// The names `suggestNames` last filled in, so that it never replaces what the person typed.
    private var suggested = (title: "", artist: "")

    /// `notices` defaults to the app's own.
    init(engine: DownloadEngine, settings: DownloadSettings, library: DownloadsLibrary,
         notices: DownloadNotices? = nil, finished: @escaping (Video) async -> Void) {
        self.engine = engine
        self.settings = settings
        self.library = library
        self.notices = notices ?? .shared
        self.finished = finished
        isNoticeAccepted = settings.isNoticeAccepted
        allowsCellular = settings.allowsCellular
        defaults = settings.defaults
        queue = settings.queue
        engine.setAllowsCellular(settings.allowsCellular)
    }

    /// The engine for `library`, created when the library opens. While UI tests run with the
    /// stand-in YouTube (debug builds only), every request goes to it instead of the network.
    static func make(library: VideoLibrary, using lookup: DownloadsLibrary,
                     finished: @escaping (Video) async -> Void) async throws -> DownloadsModel {
        #if DEBUG
        if UITestYouTube.isEnabled {
            UITestYouTube.startPreparing()
            let settings = DownloadSettings(persistent: false)
            let engine = try DownloadEngine(library: library, routingRequestsThrough: UITestYouTube.self,
                                            noticeAccepted: { settings.isNoticeAccepted })
            return DownloadsModel(engine: engine, settings: settings, library: lookup, finished: finished)
        }
        #endif
        let engine = try DownloadEngine(library: library)
        return DownloadsModel(engine: engine, settings: DownloadSettings(persistent: true), library: lookup,
                              finished: finished)
    }

    var isDownloading: Bool { active != nil }

    /// Where a download goes, as the downloads bar says it: its folder's name in quotes, or Unfiled
    /// when it has none or its folder was deleted meanwhile, as the library then files it there.
    func destinationName(of folderID: UUID?) -> String {
        folderID.flatMap(library.folderName).map { "“\($0)”" } ?? "Unfiled"
    }
    var chosenQuality: DownloadQuality? { found?.qualities.first { $0.id == chosenQualityID } }
    /// The videos the link field holds when it has more than one link: Download queues them all.
    var links: [YouTubeLink] {
        let all = YouTubeLink.all(in: link)
        return all.count > 1 ? all : []
    }
    /// Of `links`, those already in the library or the downloads, which Download leaves out.
    var linksAlreadyHere: [YouTubeLink] { links.filter(isHere) }
    /// Whether Download has something to download: the chosen quality, or the sound alone, with a
    /// title; or several links that aren't all here already.
    var canStart: Bool {
        if !links.isEmpty { return linksAlreadyHere.count < links.count }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return audioOnly ? found?.audioOnly != nil : chosenQuality != nil
    }
    /// Whether what is being downloaded is music: the sound alone, or into a Music folder.
    var isMusic: Bool { audioOnly || destination.flatMap(library.folderKind) == .music }

    /// Sets the sheet up for a folder: where the download goes, and the sound alone or the video as
    /// Settings has it for the folder's kind, at first the sound alone for a Music folder. With
    /// `links`, from a drop or a paste, the link field is filled in, and one link is looked up.
    func prepare(destination folderID: UUID?, kind: Folder.Kind?, links: [YouTubeLink] = []) {
        destination = folderID
        audioOnly = defaults.audioOnly(for: kind)
        guard !links.isEmpty else { return }
        clearLookup()
        link = links.map { $0.watchURL.absoluteString }.joined(separator: "\n")
        if links.count == 1, isNoticeAccepted { lookUp() }
    }

    func acceptNotice() {
        settings.acceptNotice()
        isNoticeAccepted = settings.isNoticeAccepted
        // A link dropped or pasted before the notice was accepted is looked up now.
        if isNoticeAccepted, found == nil, !isLookingUp, YouTubeLink.all(in: link).count == 1 { lookUp() }
    }

    /// Asks YouTube about the link; the qualities this device can play appear in `found`.
    func lookUp() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, links.isEmpty else { return }
        lookup?.cancel()
        clearFound()
        isLookingUp = true
        lookup = Task { [weak self, engine] in
            do {
                let video = try await engine.resolve(text)
                guard !Task.isCancelled, let self else { return }
                self.found = video
                // The quality chosen last, or in Settings, else the best below it (#9, P1-9).
                self.chosenQualityID = DownloadQuality.preferred(in: video.qualities, label: self.defaults.quality)?.id
                // Without an AAC stream there is no sound-only choice.
                if video.audioOnly == nil { self.audioOnly = false }
                self.alreadyInLibrary = self.library.downloads(video.videoID)
                self.alreadyInDownloads = self.isInDownloads(video.videoID)
                self.suggestNames()
            } catch {
                guard !Task.isCancelled else { return }
                self?.lookupProblem = error.localizedDescription
            }
            self?.isLookingUp = false
        }
    }

    /// Fills in the title and artist for what is found: YouTube's for a video, cleaned for music
    /// ("Artist - Song (Official Video)" becomes "Song" by "Artist"). What the person typed stays.
    private func suggestNames() {
        guard let video = found else { return }
        let names: (title: String, artist: String)
        if isMusic {
            let cleaned = MusicTitle(cleaning: video.title, channel: video.author)
            names = (cleaned.title, cleaned.artist ?? "")
        } else {
            names = (video.title, video.author ?? "")
        }
        if title == suggested.title { title = names.title }
        if artist == suggested.artist { artist = names.artist }
        suggested = names
    }

    /// YouTube's own title, when the sheet suggests another one for music.
    var youTubeTitle: String? {
        guard let found, isMusic, title != found.title || artist != (found.author ?? "") else { return nil }
        return found.title
    }

    /// Puts YouTube's title and channel back in place of the suggestion.
    func useYouTubeNames() {
        guard let found else { return }
        title = found.title
        artist = found.author ?? ""
    }

    /// Forgets the link and what it found, when the download sheet closes.
    func clearLookup() {
        lookup?.cancel()
        lookup = nil
        isLookingUp = false
        link = ""
        clearFound()
    }

    private func clearFound() {
        found = nil
        chosenQualityID = nil
        lookupProblem = nil
        alreadyInLibrary = []
        alreadyInDownloads = false
        title = ""
        artist = ""
        suggested = ("", "")
    }

    /// Queues the download the sheet set up: the chosen quality or the sound alone, into
    /// `destination`, with the title and artist confirmed there; or each of several links. It runs
    /// at once unless another runs; then it waits its turn.
    func startDownload() {
        notices.askPermission()
        if !links.isEmpty { return queueLinks() }
        guard let video = found, canStart else { return }
        var named = video
        named.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        named.author = artist.isEmpty ? nil : artist
        let quality = audioOnly ? nil : chosenQuality
        // The next video starts with it, and Settings shows it.
        if let quality, defaults.quality != quality.label { defaults.quality = quality.label }
        let entry = DownloadQueue.Entry(videoID: video.videoID, title: named.title, artist: named.author, keepsTitle: true,
                                        choice: audioOnly ? .audioOnly : .video(quality: quality?.label),
                                        folderID: destination)
        looked[entry.id] = (named, quality)
        queue.add(entry)
        runNext()
    }

    /// Queues each of the field's links that isn't here already, as the sound alone or in the
    /// quality chosen last. Each is looked up when its turn comes; music gets a cleaned title.
    private func queueLinks() {
        let choice: DownloadQueue.Entry.Choice = audioOnly ? .audioOnly : .video(quality: defaults.quality)
        for link in links where !isHere(link) {
            queue.add(DownloadQueue.Entry(videoID: link.videoID, title: link.shortText, choice: choice, folderID: destination))
        }
        runNext()
    }

    private func isHere(_ link: YouTubeLink) -> Bool {
        !library.downloads(link.videoID).isEmpty || isInDownloads(link.videoID)
    }

    private func isInDownloads(_ videoID: String) -> Bool {
        queue.contains(videoID: videoID) || interrupted.contains { $0.videoID == videoID }
    }

    #if os(macOS)
    /// Fills in a YouTube link that is on the clipboard when the sheet opens. From macOS 15.4 a
    /// program that reads the clipboard makes macOS ask first, unless the person allowed Trice in
    /// System Settings; then the sheet's Paste button does it instead, which never asks.
    func fillInLinkFromClipboard() {
        guard link.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        if #available(macOS 15.4, *), pasteboard.accessBehavior != .alwaysAllow { return }
        guard let text = pasteboard.string(forType: .string), YouTubeLink(text) != nil else { return }
        link = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif

    // MARK: The queue

    /// Opens the queue as Trice left it, once the library is open: the downloads still waiting
    /// go on, and the one that was running when Trice quit is resumed, or started again if it had
    /// downloaded nothing.
    func start() async {
        interrupted = await engine.interruptedDownloads()
        var restored = queue
        if let cut = restored.takeInterrupted() {
            var entry = cut
            entry.startedAt = nil
            if entry.resuming == nil, let started = cut.startedAt {
                // Its record, if it got far enough to write one: resume what it downloaded.
                entry.resuming = interrupted.first { $0.videoID == cut.videoID && $0.startedAt >= started.addingTimeInterval(-1) }?.id
            }
            let arrived = library.downloads(cut.videoID).contains { $0.importedAt >= (cut.startedAt ?? cut.addedAt) }
            if !arrived, entry.resuming.map({ id in interrupted.contains { $0.id == id } }) ?? true {
                restored.addFirst(entry)
            }
        }
        // A stopped download resumed through the queue must still be there.
        for entry in restored.entries {
            if let id = entry.resuming, !interrupted.contains(where: { $0.id == id }) { restored.remove(entry.id) }
        }
        queue = restored
        await refreshInterrupted()
        runNext()
    }

    /// Starts the next waiting download, unless one runs.
    private func runNext() {
        guard running == nil, let entry = queue.startNext() else { return }
        active = ActiveDownload(title: entry.title, qualityLabel: entry.choice.label, folderID: entry.folderID)
        running = Task { [weak self] in await self?.run(entry) }
    }

    /// Runs one download of the queue: looks it up if it wasn't, downloads or resumes it, and then
    /// goes on with the next. A failure shows in the downloads bar.
    private func run(_ entry: DownloadQueue.Entry) async {
        let progress: @Sendable (DownloadProgress) -> Void = { [weak self] value in
            Task { @MainActor in self?.update(value) }
        }
        // Every stopped download before this one starts, those the queue resumes included, so that a
        // failure is told apart from them by the record it leaves, if any.
        let stoppedBefore = Set(await engine.interruptedDownloads().map(\.id))
        var title = entry.title
        do {
            let video: Video
            if let id = entry.resuming {
                guard let stopped = await engine.interruptedDownloads().first(where: { $0.id == id }) else {
                    throw DownloadError.downloadNotFound
                }
                video = try await engine.resume(stopped, progress: progress)
            } else {
                let (answer, quality) = try await lookedUp(entry)
                var found = answer
                if !entry.keepsTitle { rename(entry, to: &found) }
                title = found.title
                switch entry.choice {
                case .audioOnly:
                    video = try await engine.downloadAudio(found, into: entry.folderID, progress: progress)
                case let .video(label):
                    let chosen = quality ?? DownloadQuality.preferred(in: found.qualities, label: label)
                    guard let chosen else { throw DownloadError.noPlayableFormat }
                    // The bar names the quality the video has, once it is known.
                    active?.qualityLabel = chosen.label
                    video = try await engine.download(found, quality: chosen, into: entry.folderID, progress: progress)
                }
            }
            queue.finishRunning()
            await finished(video)
            notices.finished(video, in: destinationName(of: video.folderID))
            announce("Download finished: \(video.title)")
        } catch is CancellationError {
            // Kept with its finished segments; it is listed with Resume and Remove.
            queue.finishRunning()
        } catch {
            let message = error.localizedDescription
            let stopped = await engine.interruptedDownloads()
            if let id = entry.resuming ?? stopped.first(where: { $0.videoID == entry.videoID && !stoppedBefore.contains($0.id) })?.id {
                // It had started: it stays below the list with Resume, saying why it stopped.
                failures[id] = message
                queue.finishRunning()
            } else {
                // It couldn't start: it waits in its place for Retry, and the next one goes on.
                queue.failRunning(message)
            }
            notices.failed(title, problem: message)
            announce("Download stopped: \(title). \(message)")
        }
        looked[entry.id] = nil
        backgroundTime?.end()
        backgroundTime = nil
        active = nil
        running = nil
        await refreshInterrupted()
        runNext()
    }

    /// The entry's video as the sheet found it, or as YouTube answers now.
    private func lookedUp(_ entry: DownloadQueue.Entry) async throws -> (YouTubeVideo, DownloadQuality?) {
        if let looked = looked[entry.id] { return (looked.video, looked.quality) }
        var video = try await engine.resolve(entry.videoID)
        if entry.keepsTitle {
            video.title = entry.title
            video.author = entry.artist
        }
        return (video, nil)
    }

    /// A link queued without a title takes YouTube's once it is looked up, cleaned for music.
    private func rename(_ entry: DownloadQueue.Entry, to video: inout YouTubeVideo) {
        if entry.choice == .audioOnly || entry.folderID.flatMap(library.folderKind) == .music {
            let cleaned = MusicTitle(cleaning: video.title, channel: video.author)
            video.title = cleaned.title
            video.author = cleaned.artist
        }
        let named = video
        queue.update(entry.id) {
            $0.title = named.title
            $0.artist = named.author
        }
        active?.title = named.title
    }

    /// Stops the running download; what it downloaded is kept for Resume, and the next one starts.
    func cancel() { running?.cancel() }

    /// Takes a waiting download out of the queue.
    func removeFromQueue(_ id: UUID) {
        queue.remove(id)
        looked[id] = nil
    }

    func move(_ id: UUID, by offset: Int) { queue.move(id, by: offset) }

    /// Makes a waiting download the next to run.
    func downloadNext(_ id: UUID) { queue.moveToFront(id) }

    /// Tries a download that couldn't start again, when its turn comes.
    func retry(_ id: UUID) {
        queue.retry(id)
        runNext()
    }

    /// Resumes a stopped download: at once, or next, after the one running.
    func resume(_ download: InterruptedDownload) {
        failures[download.id] = nil
        interrupted.removeAll { $0.id == download.id }
        queue.addFirst(DownloadQueue.Entry(videoID: download.videoID, title: download.title, keepsTitle: true,
                                           choice: download.isAudioOnly ? .audioOnly : .video(quality: download.qualityLabel),
                                           folderID: download.folderID, resuming: download.id))
        runNext()
    }

    /// Deletes a stopped download and what it downloaded.
    func remove(_ download: InterruptedDownload) async {
        await engine.discard(download)
        failures[download.id] = nil
        await refreshInterrupted()
    }

    /// The stopped downloads, without those the queue resumes.
    func refreshInterrupted() async {
        let stopped = await engine.interruptedDownloads()
        interrupted = stopped.filter { !queue.resumes($0.id) }
        failures = failures.filter { id, _ in stopped.contains { $0.id == id } }
    }

    private func update(_ progress: DownloadProgress) {
        guard active != nil else { return }
        active?.progress = progress
        // Joining and combining happen in the app, not in the system's transfer service, so a
        // download that finished in the background asks for a little time to complete them.
        if progress.phase == .combining || progress.phase == .importing, backgroundTime == nil {
            backgroundTime = BackgroundTime(name: "Finish a download")
        }
    }

    private func announce(_ text: String) {
        #if os(macOS)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        #else
        UIAccessibility.post(notification: .announcement, argument: text)
        #endif
    }
}

#if os(macOS)
/// A Mac keeps running in the background; nothing to ask for.
@MainActor
private final class BackgroundTime {
    init(name: String) {}
    func end() {}
}
#else
/// Asks iOS for time to finish combining and importing. When it runs out the work is suspended,
/// not cancelled: a download interrupted there resumes from its last finished step.
@MainActor
private final class BackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
#endif
