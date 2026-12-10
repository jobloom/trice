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

/// Where the notice's acceptance and the cellular choice are kept: the app's preferences, or only
/// memory while UI tests run, so that every test starts like a first launch.
final class DownloadSettings: @unchecked Sendable {
    static let cellularKey = "downloadOverCellular"
    private let isPersistent: Bool
    private let lock = NSLock()
    private var noticeAccepted = false
    private var cellular = false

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
}

/// YouTube downloads for the library screens: the personal-use notice, looking up a link and
/// choosing a quality, the download that runs, and the ones that stopped. `DownloadEngine` does
/// the work. One download runs at a time.
@MainActor
final class DownloadsModel: ObservableObject {
    @Published private(set) var isNoticeAccepted: Bool
    @Published var link = ""
    @Published private(set) var isLookingUp = false
    @Published private(set) var found: YouTubeVideo?
    @Published var chosenQualityID: DownloadQuality.ID?
    @Published private(set) var lookupProblem: String?
    /// The folder the next download goes into, nil for Unfiled: the folder on screen when the sheet
    /// opens, or another one chosen in it.
    @Published var destination: UUID?
    /// Download the sound alone, as M4A. A Music folder starts with it on.
    @Published var audioOnly = false
    @Published private(set) var active: ActiveDownload?
    @Published private(set) var interrupted: [InterruptedDownload] = []
    /// iPhone and iPad only: without it, downloads wait for Wi-Fi.
    @Published var allowsCellular: Bool {
        didSet {
            settings.allowsCellular = allowsCellular
            engine.setAllowsCellular(allowsCellular)
        }
    }

    let engine: DownloadEngine
    /// The name of a library folder, for the downloads bar; nil once the folder is gone.
    private let folderName: (UUID) -> String?
    private let settings: DownloadSettings
    private let finished: (Video) async -> Void
    private let report: (String) -> Void
    private var lookup: Task<Void, Never>?
    private var running: Task<Void, Never>?
    private var backgroundTime: BackgroundTime?

    init(engine: DownloadEngine, settings: DownloadSettings, folderName: @escaping (UUID) -> String?,
         finished: @escaping (Video) async -> Void, report: @escaping (String) -> Void) {
        self.engine = engine
        self.settings = settings
        self.folderName = folderName
        self.finished = finished
        self.report = report
        isNoticeAccepted = settings.isNoticeAccepted
        allowsCellular = settings.allowsCellular
        engine.setAllowsCellular(settings.allowsCellular)
    }

    /// The engine for `library`, created when the library opens. `folderName` names the library's
    /// folders for the downloads bar. While UI tests run with the stand-in YouTube (debug builds
    /// only), every request goes to it instead of the network.
    static func make(library: VideoLibrary, folderName: @escaping (UUID) -> String?, finished: @escaping (Video) async -> Void,
                     report: @escaping (String) -> Void) async throws -> DownloadsModel {
        #if DEBUG
        if UITestYouTube.isEnabled {
            UITestYouTube.startPreparing()
            let settings = DownloadSettings(persistent: false)
            let engine = try DownloadEngine(library: library, routingRequestsThrough: UITestYouTube.self,
                                            noticeAccepted: { settings.isNoticeAccepted })
            return DownloadsModel(engine: engine, settings: settings, folderName: folderName, finished: finished, report: report)
        }
        #endif
        let engine = try DownloadEngine(library: library)
        return DownloadsModel(engine: engine, settings: DownloadSettings(persistent: true), folderName: folderName,
                              finished: finished, report: report)
    }

    var isDownloading: Bool { active != nil }

    /// Where a download goes, as the downloads bar says it: its folder's name in quotes, or Unfiled
    /// when it has none or its folder was deleted meanwhile, as the library then files it there.
    func destinationName(of folderID: UUID?) -> String {
        folderID.flatMap(folderName).map { "“\($0)”" } ?? "Unfiled"
    }
    var chosenQuality: DownloadQuality? { found?.qualities.first { $0.id == chosenQualityID } }
    /// Whether Download has something to download: the chosen quality, or the sound alone.
    var canStart: Bool { audioOnly ? found?.audioOnly != nil : chosenQuality != nil }

    /// The video quality chosen last, kept as its label ("1080p"): the next video starts with it,
    /// or with the best one when it doesn't have it.
    static let lastQualityKey = "downloadQuality"

    /// Sets the sheet up for a folder: where the download goes, and sound only for a Music folder.
    func prepare(destination folderID: UUID?, kind: Folder.Kind?) {
        destination = folderID
        audioOnly = kind == .music
    }

    func acceptNotice() {
        settings.acceptNotice()
        isNoticeAccepted = settings.isNoticeAccepted
    }

    /// Asks YouTube about the link; the qualities this device can play appear in `found`.
    func lookUp() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lookup?.cancel()
        found = nil
        chosenQualityID = nil
        lookupProblem = nil
        isLookingUp = true
        lookup = Task { [weak self, engine] in
            do {
                let video = try await engine.resolve(text)
                guard !Task.isCancelled else { return }
                self?.found = video
                let last = UserDefaults.standard.string(forKey: Self.lastQualityKey)
                self?.chosenQualityID = (video.qualities.first { $0.label == last } ?? video.qualities.first)?.id
                // Without an AAC stream there is no sound-only choice.
                if video.audioOnly == nil { self?.audioOnly = false }
            } catch {
                guard !Task.isCancelled else { return }
                self?.lookupProblem = error.localizedDescription
            }
            self?.isLookingUp = false
        }
    }

    /// Forgets the link and what it found, when the download sheet closes.
    func clearLookup() {
        lookup?.cancel()
        lookup = nil
        isLookingUp = false
        link = ""
        found = nil
        chosenQualityID = nil
        lookupProblem = nil
    }

    /// Downloads the chosen quality into `destination`.
    func startDownload() {
        guard running == nil, let video = found else { return }
        let folderID = destination
        if audioOnly {
            guard let sound = video.audioOnly else { return }
            active = ActiveDownload(title: video.title, qualityLabel: sound.label, folderID: folderID)
            running = Task { [weak self] in
                await self?.run { engine, progress in try await engine.downloadAudio(video, into: folderID, progress: progress) }
            }
        } else {
            guard let quality = chosenQuality else { return }
            UserDefaults.standard.set(quality.label, forKey: Self.lastQualityKey)
            active = ActiveDownload(title: video.title, qualityLabel: quality.label, folderID: folderID)
            running = Task { [weak self] in
                await self?.run { engine, progress in
                    try await engine.download(video, quality: quality, into: folderID, progress: progress)
                }
            }
        }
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

    /// Stops the running download; what it downloaded is kept for Resume.
    func cancel() { running?.cancel() }

    func resume(_ download: InterruptedDownload) {
        guard running == nil else { return }
        interrupted.removeAll { $0.id == download.id }
        active = ActiveDownload(title: download.title, qualityLabel: download.qualityLabel, folderID: download.folderID)
        running = Task { [weak self] in
            await self?.run { engine, progress in try await engine.resume(download, progress: progress) }
        }
    }

    /// Deletes a stopped download and what it downloaded.
    func remove(_ download: InterruptedDownload) async {
        await engine.discard(download)
        await refreshInterrupted()
    }

    func refreshInterrupted() async {
        interrupted = await engine.interruptedDownloads()
    }

    private func run(_ work: (DownloadEngine, @escaping @Sendable (DownloadProgress) -> Void) async throws -> Video) async {
        let progress: @Sendable (DownloadProgress) -> Void = { [weak self] value in
            Task { @MainActor in self?.update(value) }
        }
        do {
            let video = try await work(engine, progress)
            await finished(video)
            announce("Download finished: \(video.title)")
        } catch is CancellationError {
            // Kept with its finished segments; it is listed with Resume and Remove.
        } catch {
            report(error.localizedDescription)
        }
        backgroundTime?.end()
        backgroundTime = nil
        active = nil
        running = nil
        await refreshInterrupted()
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
