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
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published var videos: [Video] = []
    /// Videos whose copy is not on this device, for example after restoring a backup.
    @Published private(set) var missing: Set<UUID> = []
    @Published var selected: UUID? { didSet { if selected != oldValue { syncPlayback() } } }
    /// The selected video's playback, or a video still playing in Picture in Picture.
    @Published private(set) var playback: Playback?
    @Published var isLoading = true
    @Published private(set) var importing: ImportStatus?
    @Published var problem: String?
    @Published var isAvailable = false
    /// The library was saved by a newer version of Trice: watch only, nothing is written.
    @Published private(set) var isReadOnly = false
    /// YouTube downloads, available once the library is open and can be written.
    @Published private(set) var downloads: DownloadsModel?
    private var library: VideoLibrary?
    private var opening: Task<Void, Never>?
    private var importTask: Task<Void, Never>?
    /// The newest position save. Each save waits for the one before it.
    private var lastSave: Task<Void, Never>?
    private let suppliedDirectory: URL?

    init(directory: URL? = nil) { suppliedDirectory = directory }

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
            self.library = library
            isReadOnly = library.health.isReadOnly
            await refresh()
            isAvailable = true
            let recovered = await adoptUnlistedMedia(of: library)
            if let summary = Self.summary(of: library.health, recovered: recovered) { problem = summary }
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
            let downloads = try await DownloadsModel.make(
                library: library,
                finished: { [weak self] _ in await self?.refresh() },
                report: { [weak self] message in self?.problem = message })
            self.downloads = downloads
            await downloads.refreshInterrupted()
        } catch {
            problem = "YouTube downloads are unavailable. \(error.localizedDescription)"
        }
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

    /// The videos a list shows for a search, either all of them or only the ones to continue,
    /// most recently played first.
    func videos(matching search: String, continueOnly: Bool) -> [Video] {
        let filtered = videos.filter {
            (!continueOnly || $0.position > 0) && (search.isEmpty || $0.title.localizedStandardContains(search))
        }
        return continueOnly ? filtered.sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) } : filtered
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

    /// Starts importing in the background of the app; `cancelImport()` stops it. With `target`,
    /// the first file becomes that video's new copy and keeps its name and progress.
    func startImport(_ urls: [URL], replacing target: Video? = nil) {
        guard importTask == nil, !urls.isEmpty else { return }
        importTask = Task { [weak self] in
            await self?.importFiles(target == nil ? urls : Array(urls.prefix(1)), replacing: target)
            self?.importTask = nil
        }
    }

    func cancelImport() { importTask?.cancel() }

    func importFiles(_ urls: [URL], replacing target: Video? = nil) async {
        guard let library, importing == nil else { return }
        // iOS gives a backgrounded import a little more time; if that runs out the import is
        // cancelled and its partial copy removed (or swept at the next launch). On the Mac this
        // keeps App Nap from slowing the copy down.
        let activity = BackgroundActivity(name: "Import videos") { [weak self] in self?.cancelImport() }
        defer { activity.end() }
        var failures: [String] = []
        var imported = 0
        var cancelled = false
        for (offset, url) in urls.enumerated() {
            if Task.isCancelled { cancelled = true; break }
            let index = offset + 1
            importing = ImportStatus(name: url.lastPathComponent, index: index, count: urls.count, fraction: 0)
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let staged = try await library.stageImport(from: url) { [weak self] fraction in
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
                    if let target, selected == target.id { selected = video.id }
                } catch {
                    library.discard(staged)
                    throw error
                }
                imported += 1
                await refresh()
            } catch is CancellationError {
                cancelled = true
                break
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        importing = nil
        announce(imported: imported, of: urls.count, cancelled: cancelled)
        if !failures.isEmpty { problem = failures.joined(separator: "\n\n") }
    }

    /// Returns a message to show next to the name field, or nil once the name is saved.
    func rename(_ video: Video, to title: String) async -> String? {
        do {
            try await library?.rename(video.id, to: title)
            await refresh()
            return nil
        } catch { return error.localizedDescription }
    }

    func remove(_ video: Video) async {
        do {
            try await library?.remove(video.id)
            // Otherwise an iPhone stays on an empty page for the removed video.
            if selected == video.id { selected = nil }
            await refresh()
        } catch { problem = error.localizedDescription }
    }

    func saveProgress(_ video: Video, seconds: Double) async { await queueSave(id: video.id, seconds: seconds).value }

    /// Before the app quits: pauses the video that is playing, in the window or in Picture in
    /// Picture, saves where it is, cancels a running import and waits for all of it.
    ///
    /// The video comes from `playback`, which the model owns, not from a player view. Choosing
    /// another video ends the previous playback (saving its position) before the next player view
    /// appears, and a view that goes away only reaches its own playback, which by then has ended.
    func prepareToQuit() async {
        if let playback {
            playback.player.pause()
            playback.persist()
        }
        cancelImport()
        await lastSave?.value
        await importTask?.value
    }

    /// Saves run one after another in the order they were asked for, so an older position never
    /// replaces a newer one and quitting can wait for all of them.
    @discardableResult
    func queueSave(id: UUID, seconds: Double) -> Task<Void, Never> {
        let previous = lastSave
        let save = Task { [weak self] in
            await previous?.value
            await self?.writeProgress(id: id, seconds: seconds)
        }
        lastSave = save
        return save
    }

    private func writeProgress(id: UUID, seconds: Double) async {
        do { try await library?.recordPlayback(id, at: seconds); await refresh() }
        catch LibraryError.missingVideo { /* The user may have just removed the playing item. */ }
        catch { problem = "Playback progress could not be saved. \(error.localizedDescription)" }
    }

    /// Keeps one playback for the selected video. Choosing another video ends the old one;
    /// leaving the player ends it too, unless it is in Picture in Picture.
    private func syncPlayback() {
        if let current = playback {
            let gone = !videos.contains { $0.id == current.videoID } || missing.contains(current.videoID)
            let keptInPictureInPicture = selected == nil && current.isInPictureInPicture
            if gone || (current.videoID != selected && !keptInPictureInPicture) { end(current) }
        }
        guard playback == nil, let id = selected, !missing.contains(id),
              let video = videos.first(where: { $0.id == id }), let library else { return }
        let session = Playback(video: video, url: library.mediaURL(for: video)) { [weak self] seconds in
            self?.queueSave(id: id, seconds: seconds)
        }
        session.onRestore = { [weak self] in self?.selected = id }
        session.onPictureInPictureEnded = { [weak self, weak session] in
            guard let self, let session, self.playback === session, self.selected != id else { return }
            self.end(session)
        }
        playback = session
    }

    private func end(_ session: Playback) {
        session.end()
        if playback === session { playback = nil }
    }

    private func refresh() async {
        videos = await library?.allVideos() ?? []
        missing = await library?.missingVideoIDs() ?? []
        syncPlayback()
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
        if recovered > 0 { await refresh() }
        return recovered
    }

    private static func summary(of health: LibraryHealth, recovered: Int) -> String? {
        var parts: [String] = []
        if health.catalogWasUnreadable {
            parts.append("Trice's list of videos could not be read, so it was rebuilt from the videos on this device.")
        } else if health.droppedEntries + health.repairedEntries > 0 {
            parts.append("Trice repaired its list of videos.")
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
        let text = cancelled ? "Import cancelled. \(imported) of \(count) imported."
            : imported == count ? "Import finished." : "Imported \(imported) of \(count) videos."
        #if os(macOS)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        #else
        UIAccessibility.post(notification: .announcement, argument: text)
        #endif
    }

    /// Checks the library's own copy, which is complete and local, rather than the picked file.
    private static func playableDuration(of url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        do {
            guard try await asset.load(.isPlayable),
                  !(try await asset.loadTracks(withMediaType: .video)).isEmpty else { throw LibraryError.invalidVideo }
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
