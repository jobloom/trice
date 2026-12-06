import Foundation

public struct Video: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public let fileName: String
    public let duration: Double
    public let byteCount: Int64
    public let importedAt: Date
    public var position: Double
    public var lastPlayedAt: Date?
    /// Where a downloaded video came from, such as its YouTube watch page. Nil for imported files.
    public var sourceURL: URL? = nil

    public var progress: Double { min(1, max(0, position / duration)) }
}

public enum LibraryError: LocalizedError, Equatable {
    case invalidCatalog, invalidVideo, unsupportedFileType, missingVideo, emptyTitle, newerLibrary
    case notEnoughSpace(needed: Int64, available: Int64)

    public var errorDescription: String? {
        switch self {
        case .invalidCatalog: "The library could not be read. Your videos have been kept."
        case .invalidVideo: "This file could not be played. It may be damaged or use an unsupported codec."
        case .unsupportedFileType: "Trice can import MP4, MOV and M4V videos."
        case .missingVideo: "This video is no longer in the library."
        case .emptyTitle: "Enter a name for this video."
        case .newerLibrary:
            "This library was saved by a newer version of Trice. Update Trice to import, rename or remove videos."
        case let .notEnoughSpace(needed, available):
            "There isn't enough free space to import this video. It needs \(Self.size(needed)) and "
                + "\(Self.size(available)) is free."
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// What opening the library had to do. Nothing is deleted to get a library open: a catalog that
/// had to change is kept next to `library.json`, and copies whose entries were lost stay in
/// `Media/` until they are added back with `VideoLibrary.adopt`.
public struct LibraryHealth: Sendable, Equatable {
    /// The catalog was saved by a newer version of Trice. Videos can be watched, but nothing is
    /// written (not even progress), so the newer version finds its catalog as it left it.
    public var isReadOnly = false
    /// The catalog could not be decoded at all. It was moved aside and the library starts empty;
    /// its copies are still in `Media/`.
    public var catalogWasUnreadable = false
    /// Where the original catalog was kept, when it had to be moved aside or rewritten.
    public var preservedCatalog: URL?
    /// Entries that could not be used. Their copies stay in `Media/`.
    public var droppedEntries = 0
    /// Entries whose title or saved position was invalid and has been reset.
    public var repairedEntries = 0

    public init() {}
}

/// A copy that has been written to `Media/` under a staging name but is not part of the library yet.
public struct StagedImport: Sendable, Equatable {
    public let id: UUID
    /// The name the copy gets once its catalog entry is committed.
    public let fileName: String
    public let url: URL
    public let title: String
    public let byteCount: Int64
    public var sourceURL: URL? = nil
}

/// Owns imported copies only. A failed catalog write leaves the previous library intact.
///
/// Imports are copied to `Media/.importing-<file name>` outside the actor, then committed:
/// the catalog is written first and the copy is renamed afterwards. A launch completes any
/// import whose catalog entry was written but whose rename was interrupted.
///
/// Copies are read through `NSFileCoordinator`, so files from iCloud Drive and other file
/// providers are downloaded before they are read. A copy on the same volume is an APFS clone,
/// which is instant and uses no extra space; any other copy first checks free space and then
/// reports progress and can be cancelled.
///
/// Imported copies are kept out of iCloud and computer backups: they duplicate files the user
/// already has and can be very large. `library.json` (titles and progress) is backed up, so after
/// a restore the library lists videos whose copy is not on the device until they are re-imported.
///
/// Opening a library sweeps leftovers of interrupted work from `Media/`, so a process must keep
/// one `VideoLibrary` per directory and not open a second one while an import is running.
public actor VideoLibrary {
    private struct Catalog: Encodable {
        let version: Int
        var videos: [Video]
    }

    private struct CatalogHeader: Decodable { let version: Int }

    private struct StoredCatalog: Decodable {
        let version: Int
        let videos: [Lossy<Video>]
    }

    /// Decodes one entry without failing the whole catalog.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }

    private enum LoadedCatalog {
        case current([Video], dropped: Int, repaired: Int)
        case newer([Video])
        case unreadable
    }

    static let catalogVersion = 1

    /// Test seams. The defaults are what the app uses.
    struct Options: Sendable {
        var allowsCloning = true
        var availableCapacity: @Sendable (URL) throws -> Int64? = VideoLibrary.importantCapacity
        /// Space left free after a real copy, so an import never fills the device.
        var spaceMargin: Int64 = 200 * 1024 * 1024
    }

    static let mediaExtensions: Set<String> = ["mp4", "mov", "m4v"]
    static let importingPrefix = ".importing-"
    static let removingPrefix = ".removing-"

    public nonisolated let directory: URL
    public nonisolated let health: LibraryHealth
    private nonisolated let options: Options
    private var videos: [Video]
    private nonisolated var catalogURL: URL { directory.appendingPathComponent("library.json") }
    public nonisolated var mediaDirectory: URL { directory.appendingPathComponent("Media", isDirectory: true) }

    public init(directory: URL) throws {
        try self.init(directory: directory, options: Options())
    }

    init(directory: URL, options: Options) throws {
        self.directory = directory
        self.options = options
        let fileManager = FileManager.default
        let catalog = directory.appendingPathComponent("library.json")
        let media = directory.appendingPathComponent("Media", isDirectory: true)
        try fileManager.createDirectory(at: media, withIntermediateDirectories: true)
        var health = LibraryHealth()
        var videos: [Video] = []
        var needsWrite = false
        if fileManager.fileExists(atPath: catalog.path) {
            let data: Data
            do { data = try Data(contentsOf: catalog) } catch { throw LibraryError.invalidCatalog }
            switch Self.decodeCatalog(data) {
            case .unreadable:
                health.catalogWasUnreadable = true
                health.preservedCatalog = try Self.preserve(catalog, in: directory, moving: true)
                needsWrite = true
            case let .current(list, dropped, repaired):
                videos = list
                health.droppedEntries = dropped
                health.repairedEntries = repaired
                if dropped + repaired > 0 {
                    health.preservedCatalog = try Self.preserve(catalog, in: directory, moving: false)
                    needsWrite = true
                }
            case let .newer(list):
                videos = list
                health.isReadOnly = true
            }
        }
        if !health.isReadOnly {
            Self.finishInterruptedWork(for: videos, in: media)
            // With an unreadable catalog it is unknown which leftovers were committed, so nothing
            // is deleted on this launch; the next launch sweeps against the rebuilt catalog.
            if !health.catalogWasUnreadable { Self.sweep(media, listing: videos) }
        }
        // Re-applied at every launch: the flag can be lost when files are restored or moved.
        Self.excludeFromBackup(media)
        for video in videos {
            let file = media.appendingPathComponent(video.fileName)
            if fileManager.fileExists(atPath: file.path) { Self.excludeFromBackup(file) }
        }
        if needsWrite { try Self.write(videos, to: catalog) }
        self.health = health
        self.videos = videos
    }

    public func allVideos() -> [Video] { videos.sorted { $0.importedAt > $1.importedAt } }

    public nonisolated func mediaURL(for video: Video) -> URL { mediaDirectory.appendingPathComponent(video.fileName) }

    /// Videos whose copy is not on this device, for example after restoring a backup (copies are
    /// not backed up). Re-import one with `commitImport(_:duration:replacing:)` or remove it.
    public func missingVideoIDs() -> Set<UUID> {
        Set(videos.filter { !FileManager.default.fileExists(atPath: mediaURL(for: $0).path) }.map(\.id))
    }

    /// Copies `source` into `Media/` under a staging name. Runs outside the actor, so playback
    /// saves and other library calls are not held up by a long copy. `progress` is called with
    /// the copied fraction, from a background thread. Cancelling the calling task stops the copy
    /// and removes what was written.
    ///
    /// The video is named after the file unless `title` is given; `sourceURL` is kept with it.
    public nonisolated func stageImport(from source: URL, title: String? = nil, sourceURL: URL? = nil,
                                        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> StagedImport {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, Self.mediaExtensions.contains(ext) else { throw LibraryError.unsupportedFileType }
        let id = UUID()
        let fileName = id.uuidString.lowercased() + "." + ext
        let staging = mediaDirectory.appendingPathComponent(Self.importingPrefix + fileName)
        let name = (title ?? source.deletingPathExtension().lastPathComponent).trimmingCharacters(in: .whitespacesAndNewlines)
        let control = CopyControl(progress: progress)
        let options = options
        do {
            let bytes = try await withTaskCancellationHandler {
                try await Self.coordinatedRead(source, control: control) { readable in
                    try Self.copy(readable, to: staging, control: control, options: options)
                }
            } onCancel: {
                control.cancel()
            }
            return StagedImport(id: id, fileName: fileName, url: staging,
                                title: name.isEmpty ? "Untitled video" : String(name.prefix(200)), byteCount: bytes,
                                sourceURL: sourceURL)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            if control.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// Adds a staged copy to the library. The catalog is written before the copy gets its final
    /// name, so an interrupted import is either completed or cleaned up at the next launch.
    ///
    /// With `replacing`, the copy takes over that video's title, import date, saved position and
    /// last-played date: this is how a video whose copy is missing is re-imported. The old entry,
    /// and its old copy if there is one, go in the same commit.
    public func commitImport(_ staged: StagedImport, duration: Double, replacing replaced: UUID? = nil) throws -> Video {
        guard duration.isFinite, duration > 0, isOwnStaging(staged),
              FileManager.default.fileExists(atPath: staged.url.path) else { throw LibraryError.invalidVideo }
        var video = Video(id: staged.id, title: staged.title, fileName: staged.fileName, duration: duration,
                          byteCount: staged.byteCount, importedAt: Date(), position: 0, sourceURL: staged.sourceURL)
        var oldCopy: (file: URL, staging: URL)?
        if let replaced {
            guard let old = videos.first(where: { $0.id == replaced }) else { throw LibraryError.missingVideo }
            video = Video(id: staged.id, title: old.title, fileName: staged.fileName, duration: duration,
                          byteCount: staged.byteCount, importedAt: old.importedAt,
                          position: old.position < duration ? old.position : 0, lastPlayedAt: old.lastPlayedAt,
                          sourceURL: staged.sourceURL ?? old.sourceURL)
            let file = mediaURL(for: old)
            if FileManager.default.fileExists(atPath: file.path) {
                let staging = mediaDirectory.appendingPathComponent(Self.removingPrefix + old.id.uuidString)
                try FileManager.default.moveItem(at: file, to: staging)
                oldCopy = (file, staging)
            }
        }
        do { try commit(videos.filter { $0.id != replaced } + [video]) }
        catch {
            if let oldCopy { try? FileManager.default.moveItem(at: oldCopy.staging, to: oldCopy.file) }
            throw error
        }
        if let oldCopy { try? FileManager.default.removeItem(at: oldCopy.staging) }
        try? FileManager.default.moveItem(at: staged.url, to: mediaURL(for: video))
        Self.excludeFromBackup(mediaURL(for: video))
        return video
    }

    /// Deletes a staged copy that will not be committed.
    public nonisolated func discard(_ staged: StagedImport) {
        guard isOwnStaging(staged) else { return }
        try? FileManager.default.removeItem(at: staged.url)
    }

    /// Stages and commits in one call; the copy is discarded if the commit fails.
    public func importVideo(from source: URL, duration: Double) async throws -> Video {
        guard duration.isFinite, duration > 0 else { throw LibraryError.invalidVideo }
        let staged = try await stageImport(from: source)
        do { return try commitImport(staged, duration: duration) }
        catch { discard(staged); throw error }
    }

    public func rename(_ id: UUID, to name: String) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200 else { throw LibraryError.emptyTitle }
        guard let index = videos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        var next = videos
        next[index].title = title
        try commit(next)
    }

    /// Does nothing in a read-only library, so playback never fails over a newer catalog.
    public func recordPlayback(_ id: UUID, at seconds: Double) throws {
        guard !health.isReadOnly, seconds.isFinite, seconds >= 0 else { return }
        guard let index = videos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        var next = videos
        // A finished video starts from the beginning next time.
        next[index].position = seconds >= next[index].duration - min(2, next[index].duration / 10)
            ? 0 : min(seconds, next[index].duration)
        next[index].lastPlayedAt = Date()
        try commit(next)
    }

    public func remove(_ id: UUID) throws {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let video = videos.first(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        let file = mediaURL(for: video)
        let staged = mediaDirectory.appendingPathComponent(Self.removingPrefix + id.uuidString)
        let exists = FileManager.default.fileExists(atPath: file.path)
        if exists { try FileManager.default.moveItem(at: file, to: staged) }
        do { try commit(videos.filter { $0.id != id }) }
        catch {
            if exists { try? FileManager.default.moveItem(at: staged, to: file) }
            throw error
        }
        // Only this library's copy is removed; the imported source is never touched.
        if exists { try? FileManager.default.removeItem(at: staged) }
    }

    /// Complete copies in `Media/` that no catalog entry lists. They exist only when a damaged
    /// catalog lost entries; `adopt` adds them back. Always empty for a read-only library.
    public func unlistedMedia() -> [URL] {
        guard !health.isReadOnly else { return [] }
        let listed = Set(videos.map(\.fileName))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: mediaDirectory.path)) ?? []
        return names.sorted()
            .filter { Self.mediaID(fromFileName: $0) != nil && !listed.contains($0) }
            .map { mediaDirectory.appendingPathComponent($0) }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
    }

    /// Lists an unlisted copy again under `title`, starting from the beginning.
    public func adopt(_ file: URL, duration: Double, title: String) throws -> Video {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        let name = file.lastPathComponent
        let url = mediaDirectory.appendingPathComponent(name)
        guard let id = Self.mediaID(fromFileName: name), !videos.contains(where: { $0.id == id }),
              duration.isFinite, duration > 0 else { throw LibraryError.invalidVideo }
        let bytes = Self.fileSize(url)
        guard bytes > 0 else { throw LibraryError.invalidVideo }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let video = Video(id: id, title: trimmed.isEmpty ? "Recovered video" : String(trimmed.prefix(200)),
                          fileName: name, duration: duration, byteCount: bytes, importedAt: Date(), position: 0)
        try commit(videos + [video])
        Self.excludeFromBackup(url)
        return video
    }

    private func commit(_ next: [Video]) throws {
        guard !health.isReadOnly else { throw LibraryError.newerLibrary }
        try Self.write(next, to: catalogURL)
        videos = next
    }

    private static func write(_ videos: [Video], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(Catalog(version: catalogVersion, videos: videos)).write(to: url, options: .atomic)
    }

    /// Reads as much of a catalog as is usable. A newer version is read but never written back.
    private static func decodeCatalog(_ data: Data) -> LoadedCatalog {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(CatalogHeader.self, from: data), header.version >= 1 else {
            return .unreadable
        }
        if header.version > catalogVersion {
            let entries = (try? decoder.decode(StoredCatalog.self, from: data))?.videos ?? []
            return .newer(sanitize(entries).videos)
        }
        guard let stored = try? decoder.decode(StoredCatalog.self, from: data) else { return .unreadable }
        let result = sanitize(stored.videos)
        return .current(result.videos, dropped: result.dropped, repaired: result.repaired)
    }

    /// Keeps every usable entry. An entry whose identity, file name, duration or size is wrong is
    /// dropped (its copy stays in `Media/`); an empty title or an impossible position is reset.
    private static func sanitize(_ entries: [Lossy<Video>]) -> (videos: [Video], dropped: Int, repaired: Int) {
        var videos: [Video] = []
        var ids = Set<UUID>()
        var dropped = 0
        var repaired = 0
        for entry in entries {
            guard var video = entry.value, mediaID(fromFileName: video.fileName) == video.id,
                  video.duration.isFinite, video.duration > 0, video.byteCount > 0,
                  ids.insert(video.id).inserted else { dropped += 1; continue }
            var fixed = false
            if video.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                video.title = "Untitled video"
                fixed = true
            }
            if !video.position.isFinite || video.position < 0 || video.position > video.duration {
                video.position = 0
                fixed = true
            }
            if let source = video.sourceURL, !["https", "http"].contains(source.scheme?.lowercased() ?? "") {
                video.sourceURL = nil
                fixed = true
            }
            if fixed { repaired += 1 }
            videos.append(video)
        }
        return (videos, dropped, repaired)
    }

    /// Keeps the original catalog next to `library.json` before it is moved aside or rewritten.
    private static func preserve(_ catalog: URL, in directory: URL, moving: Bool) throws -> URL {
        let stamp = Int(Date().timeIntervalSince1970)
        let destination = directory.appendingPathComponent(
            "library-damaged-\(stamp)-\(UUID().uuidString.prefix(8).lowercased()).json")
        if moving {
            try FileManager.default.moveItem(at: catalog, to: destination)
        } else {
            try FileManager.default.copyItem(at: catalog, to: destination)
        }
        return destination
    }

    private nonisolated func isOwnStaging(_ staged: StagedImport) -> Bool {
        Self.mediaID(fromFileName: staged.fileName) == staged.id
            && staged.url.standardizedFileURL.path
                == mediaDirectory.appendingPathComponent(Self.importingPrefix + staged.fileName).standardizedFileURL.path
    }

    /// Restores a removal interrupted before its catalog commit, and completes an import whose
    /// catalog entry was written before its copy was renamed.
    private static func finishInterruptedWork(for videos: [Video], in media: URL) {
        let fileManager = FileManager.default
        for video in videos {
            let destination = media.appendingPathComponent(video.fileName)
            guard !fileManager.fileExists(atPath: destination.path) else { continue }
            let removing = media.appendingPathComponent(removingPrefix + video.id.uuidString)
            let importing = media.appendingPathComponent(importingPrefix + video.fileName)
            if fileManager.fileExists(atPath: removing.path) {
                try? fileManager.moveItem(at: removing, to: destination)
            } else if fileManager.fileExists(atPath: importing.path) {
                try? fileManager.moveItem(at: importing, to: destination)
            }
        }
    }

    /// Deletes what interrupted work left in `Media/`: copies whose import was never committed
    /// (or was already completed) and copies whose removal was committed. Only names this library
    /// writes are considered, and only directly inside `Media/`. Final copies (`<uuid>.<ext>`) are
    /// never deleted here: a copy gets its final name only after its catalog entry is written, so
    /// an unlisted final copy means the catalog lost its entry and it may be the only copy left.
    private static func sweep(_ media: URL, listing videos: [Video]) {
        let fileManager = FileManager.default
        let listedNames = Set(videos.map(\.fileName))
        guard let names = try? fileManager.contentsOfDirectory(atPath: media.path) else { return }
        for name in names {
            let leftover: Bool
            if name.hasPrefix(importingPrefix) {
                let finalName = String(name.dropFirst(importingPrefix.count))
                guard mediaID(fromFileName: finalName) != nil else { continue }
                leftover = !listedNames.contains(finalName)
                    || fileManager.fileExists(atPath: media.appendingPathComponent(finalName).path)
            } else if name.hasPrefix(removingPrefix) {
                let idText = String(name.dropFirst(removingPrefix.count))
                guard let id = UUID(uuidString: idText), id.uuidString == idText else { continue }
                if let video = videos.first(where: { $0.id == id }) {
                    // Still listed: the copy was put back already, so this one is a duplicate.
                    leftover = fileManager.fileExists(atPath: media.appendingPathComponent(video.fileName).path)
                } else {
                    leftover = true
                }
            } else {
                continue
            }
            let url = media.appendingPathComponent(name)
            guard leftover, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    /// The id encoded in a media file name Trice writes: `<lowercase uuid>.<mp4|mov|m4v>`.
    static func mediaID(fromFileName name: String) -> UUID? {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        guard mediaExtensions.contains(ext), let id = UUID(uuidString: stem),
              id.uuidString.lowercased() == stem else { return nil }
        return id
    }

    static func fileSize(_ url: URL) -> Int64 {
        // A fresh URL, so no cached resource value from before the file existed is used.
        Int64((try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    @discardableResult
    static func excludeFromBackup(_ url: URL) -> Bool {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        return (try? url.setResourceValues(values)) != nil
    }

    static func importantCapacity(_ url: URL) throws -> Int64? {
        try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    /// Runs `body` while holding coordinated read access, which makes file providers such as
    /// iCloud Drive download the file first. `body` runs on a background queue.
    private static func coordinatedRead<T: Sendable>(_ url: URL, control: CopyControl,
                                                     _ body: @escaping @Sendable (URL) throws -> T) async throws -> T {
        let coordinator = NSFileCoordinator()
        control.whenCancelled { coordinator.cancel() }
        // Read only inside the coordinated block. Older SDKs do not mark the intent Sendable.
        let intent = Unchecked(NSFileAccessIntent.readingIntent(with: url, options: [.withoutChanges]))
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return try await withCheckedThrowingContinuation { continuation in
            coordinator.coordinate(with: [intent.value], queue: queue) { error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(with: Result { try body(intent.value.url) })
            }
        }
    }

    private static func copy(_ source: URL, to destination: URL, control: CopyControl, options: Options) throws -> Int64 {
        try control.checkCancellation()
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize.map(Int64.init), size > 0 else {
            throw LibraryError.invalidVideo
        }
        control.setTotal(size)
        if !(options.allowsCloning && clone(source, to: destination)) {
            // Only a real copy needs space: check before writing anything.
            if let available = try? options.availableCapacity(destination.deletingLastPathComponent()),
               available < size + options.spaceMargin {
                throw LibraryError.notEnoughSpace(needed: size, available: available)
            }
            try copyData(source, to: destination, control: control)
        }
        // A clone keeps the source's permissions; the library must be able to change its copy.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
        guard excludeFromBackup(destination) else { throw CocoaError(.fileWriteUnknown) }
        let copied = fileSize(destination)
        guard copied == size else { throw CocoaError(.fileWriteUnknown) }
        control.report(copied)
        return copied
    }

    private static func clone(_ source: URL, to destination: URL) -> Bool {
        if copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0 { return true }
        try? FileManager.default.removeItem(at: destination)
        return false
    }

    private static func copyData(_ source: URL, to destination: URL, control: CopyControl) throws {
        guard let state = copyfile_state_alloc() else { throw CocoaError(.fileWriteUnknown) }
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, _, _, context in
            guard let context else { return COPYFILE_CONTINUE }
            let control = Unmanaged<CopyControl>.fromOpaque(context).takeUnretainedValue()
            if control.isCancelled { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 { control.report(Int64(copied)) }
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(control).toOpaque())
        let result = withExtendedLifetime(control) {
            copyfile(source.path, destination.path, state, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL))
        }
        guard result == 0 else {
            let code = errno
            try control.checkCancellation()
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

}

/// Carries a value whose SDK lacks a Sendable annotation into a closure that only reads it.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Shared between an import's task, its coordinated read and the `copyfile` callback.
final class CopyControl: @unchecked Sendable {
    private let lock = NSLock()
    private let progress: @Sendable (Double) -> Void
    private var cancelled = false
    private var cancelHandlers: [() -> Void] = []
    private var total: Int64 = 0
    private var reported = -1.0

    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func checkCancellation() throws { if isCancelled { throw CancellationError() } }

    func cancel() {
        let handlers: [() -> Void] = lock.withLock {
            guard !cancelled else { return [] }
            cancelled = true
            defer { cancelHandlers = [] }
            return cancelHandlers
        }
        handlers.forEach { $0() }
    }

    /// Runs `handler` on cancellation, or right away if the import was already cancelled.
    func whenCancelled(_ handler: @escaping () -> Void) {
        let runNow: Bool = lock.withLock {
            if cancelled { return true }
            cancelHandlers.append(handler)
            return false
        }
        if runNow { handler() }
    }

    func setTotal(_ bytes: Int64) { lock.withLock { total = bytes } }

    /// Reports the copied fraction in steps of at least one percent.
    func report(_ copied: Int64) {
        let fraction: Double? = lock.withLock {
            guard total > 0 else { return nil }
            let value = min(1, Double(copied) / Double(total))
            guard value > reported, value >= 1 || value - reported >= 0.01 else { return nil }
            reported = value
            return value
        }
        if let fraction { progress(fraction) }
    }
}
