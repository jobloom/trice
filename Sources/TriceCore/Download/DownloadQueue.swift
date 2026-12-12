import Foundation

/// The YouTube downloads still to do, in the order they run: one runs at a time and the others
/// wait their turn, where they can be reordered or taken out. The app keeps it between launches,
/// so a queue left running goes on after Trice is opened again.
///
/// A download that can't start, because YouTube refuses the video or there isn't enough space,
/// stays in its place with the reason and waits for Retry; the ones after it go on. A download
/// that stops once it has started (cancelled, failed or cut off) is `DownloadEngine`'s to resume,
/// with what it downloaded so far, and leaves the queue unless it is resumed through it.
public struct DownloadQueue: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        /// What is saved of the video.
        public enum Choice: Codable, Equatable, Hashable, Sendable {
            /// The video, in the quality with this label, such as "1080p", or the best one when the
            /// label is nil or the video doesn't have it.
            case video(quality: String?)
            /// The sound alone, as M4A.
            case audioOnly

            /// How the downloads bar names it.
            public var label: String {
                switch self {
                case let .video(quality): quality ?? "Best quality"
                case .audioOnly: "Audio only"
                }
            }
        }

        public let id: UUID
        public let videoID: String
        /// The title the queue shows, and the item is saved with when `keepsTitle` is on: chosen in
        /// the download sheet, or, until the video is looked up, its link.
        public var title: String
        public var artist: String?
        /// The title and artist were confirmed in the download sheet, so the download keeps them.
        /// Otherwise it takes YouTube's once it looks the video up.
        public var keepsTitle: Bool
        public var choice: Choice
        /// The library folder the item goes into; nil for Unfiled.
        public var folderID: UUID?
        /// The stopped download this entry resumes, by its id; nil for a new download.
        public var resuming: UUID?
        /// Why it couldn't start the last time it was its turn. It then waits for Retry.
        public var problem: String?
        public let addedAt: Date
        /// When its turn last came; set while it runs.
        public var startedAt: Date?

        public init(id: UUID = UUID(), videoID: String, title: String, artist: String? = nil, keepsTitle: Bool = false,
                    choice: Choice, folderID: UUID? = nil, resuming: UUID? = nil, addedAt: Date = Date()) {
            self.id = id
            self.videoID = videoID
            self.title = title
            self.artist = artist
            self.keepsTitle = keepsTitle
            self.choice = choice
            self.folderID = folderID
            self.resuming = resuming
            self.addedAt = addedAt
        }

        /// The video's watch page.
        public var link: URL { YouTubeLink.watchURL(videoID) }
    }

    /// The downloads waiting, and those that couldn't start, in their order. The one running is not
    /// among them.
    public private(set) var entries: [Entry] = []
    /// The download running now, taken from the front of the queue.
    public private(set) var running: Entry?

    public init() {}

    /// The downloads waiting for their turn, in order: the entries that didn't fail.
    public var waiting: [Entry] { entries.filter { $0.problem == nil } }
    /// The downloads still to do: the one running and those waiting. The Dock icon shows the count.
    public var pendingCount: Int { (running == nil ? 0 : 1) + waiting.count }
    public var isEmpty: Bool { running == nil && entries.isEmpty }

    /// Adds a download at the end of the queue.
    public mutating func add(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        entries.append(entry)
    }

    /// Takes the first waiting download from the queue and makes it the running one. Nil while one
    /// runs, or when none waits.
    public mutating func startNext(at now: Date = Date()) -> Entry? {
        guard running == nil, let index = entries.firstIndex(where: { $0.problem == nil }) else { return nil }
        var entry = entries.remove(at: index)
        entry.startedAt = now
        running = entry
        return entry
    }

    /// The running download finished, or stopped where the engine keeps it to resume.
    public mutating func finishRunning() {
        running = nil
    }

    /// The running download couldn't start: it goes back to the front of the queue with `problem`,
    /// and waits for Retry while the others run.
    public mutating func failRunning(_ problem: String) {
        guard var entry = running else { return }
        running = nil
        entry.problem = problem
        entry.startedAt = nil
        entries.insert(entry, at: 0)
    }

    /// Lets a download that couldn't start wait for its turn again, where it is.
    public mutating func retry(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].problem = nil
    }

    /// Takes a waiting download out of the queue. The running one is stopped by cancelling it.
    public mutating func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    /// Moves a download up (negative `offset`) or down the queue, as far as its ends.
    public mutating func move(_ id: UUID, by offset: Int) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let target = min(max(0, index + offset), entries.count - 1)
        guard target != index else { return }
        entries.insert(entries.remove(at: index), at: target)
    }

    /// Makes a download the next to run.
    public mutating func moveToFront(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries.insert(entries.remove(at: index), at: 0)
    }

    /// Whether `id` can move up or down.
    public func canMove(_ id: UUID, by offset: Int) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        return entries.indices.contains(index + offset)
    }

    /// Whether the video is downloading or waits to.
    public func contains(videoID: String) -> Bool {
        running?.videoID == videoID || entries.contains { $0.videoID == videoID }
    }

    /// Whether the stopped download `id` is being resumed through the queue, or waits to be.
    public func resumes(_ id: UUID) -> Bool {
        running?.resuming == id || entries.contains { $0.resuming == id }
    }

    /// After a relaunch: takes the download that was running when Trice quit, for the app to resume
    /// or start again. Nil when none was.
    public mutating func takeInterrupted() -> Entry? {
        defer { running = nil }
        return running
    }

    /// Puts a download first in the queue, as the next to run.
    public mutating func addFirst(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
    }

    /// Changes a waiting download, such as its title once the video was looked up.
    public mutating func update(_ id: UUID, _ change: (inout Entry) -> Void) {
        if running?.id == id { change(&running!) }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
    }
}
