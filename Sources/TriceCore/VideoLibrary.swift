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

    public var progress: Double { min(1, max(0, position / duration)) }
}

public enum LibraryError: LocalizedError, Equatable {
    case invalidCatalog, invalidVideo, unsupportedFileType, missingVideo, emptyTitle

    public var errorDescription: String? {
        switch self {
        case .invalidCatalog: "The library could not be read. Your videos have been kept."
        case .invalidVideo: "This file could not be played. It may be damaged or use an unsupported codec."
        case .unsupportedFileType: "Trice can import MP4, MOV and M4V videos."
        case .missingVideo: "This video is no longer in the library."
        case .emptyTitle: "Enter a name for this video."
        }
    }
}

/// A copy that has been written to `Media/` under a staging name but is not part of the library yet.
public struct StagedImport: Sendable, Equatable {
    public let id: UUID
    /// The name the copy gets once its catalog entry is committed.
    public let fileName: String
    public let url: URL
    public let title: String
    public let byteCount: Int64
}

/// Owns imported copies only. A failed catalog write leaves the previous library intact.
///
/// Imports are copied to `Media/.importing-<file name>` outside the actor, then committed:
/// the catalog is written first and the copy is renamed afterwards. A launch completes any
/// import whose catalog entry was written but whose rename was interrupted.
public actor VideoLibrary {
    private struct Catalog: Codable {
        let version: Int
        var videos: [Video]
    }

    static let mediaExtensions: Set<String> = ["mp4", "mov", "m4v"]
    static let importingPrefix = ".importing-"
    static let removingPrefix = ".removing-"

    public nonisolated let directory: URL
    private var videos: [Video]
    private nonisolated var catalogURL: URL { directory.appendingPathComponent("library.json") }
    public nonisolated var mediaDirectory: URL { directory.appendingPathComponent("Media", isDirectory: true) }

    public init(directory: URL) throws {
        self.directory = directory
        let file = directory.appendingPathComponent("library.json")
        let fileManager = FileManager.default
        var videos: [Video] = []
        if fileManager.fileExists(atPath: file.path) {
            do {
                let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
                guard catalog.version == 1,
                      Set(catalog.videos.map(\.id)).count == catalog.videos.count,
                      catalog.videos.allSatisfy(Self.isValid) else { throw LibraryError.invalidCatalog }
                videos = catalog.videos
            } catch { throw LibraryError.invalidCatalog }
        }
        let media = directory.appendingPathComponent("Media", isDirectory: true)
        try fileManager.createDirectory(at: media, withIntermediateDirectories: true)
        Self.finishInterruptedWork(for: videos, in: media)
        self.videos = videos
    }

    public func allVideos() -> [Video] { videos.sorted { $0.importedAt > $1.importedAt } }

    public nonisolated func mediaURL(for video: Video) -> URL { mediaDirectory.appendingPathComponent(video.fileName) }

    /// Copies `source` into `Media/` under a staging name. Runs outside the actor, so playback
    /// saves and other library calls are not held up by a long copy.
    public nonisolated func stageImport(from source: URL) async throws -> StagedImport {
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, Self.mediaExtensions.contains(ext) else { throw LibraryError.unsupportedFileType }
        let id = UUID()
        let fileName = id.uuidString.lowercased() + "." + ext
        let staging = mediaDirectory.appendingPathComponent(Self.importingPrefix + fileName)
        let name = source.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let values = try source.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { throw LibraryError.invalidVideo }
            try FileManager.default.copyItem(at: source, to: staging)
            let bytes = Self.fileSize(staging)
            guard bytes > 0 else { throw LibraryError.invalidVideo }
            return StagedImport(id: id, fileName: fileName, url: staging,
                                title: name.isEmpty ? "Untitled video" : String(name.prefix(200)), byteCount: bytes)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Adds a staged copy to the library. The catalog is written before the copy gets its final
    /// name, so an interrupted import is either completed or cleaned up at the next launch.
    public func commitImport(_ staged: StagedImport, duration: Double) throws -> Video {
        guard duration.isFinite, duration > 0, isOwnStaging(staged),
              FileManager.default.fileExists(atPath: staged.url.path) else { throw LibraryError.invalidVideo }
        let video = Video(id: staged.id, title: staged.title, fileName: staged.fileName, duration: duration,
                          byteCount: staged.byteCount, importedAt: Date(), position: 0)
        try commit(videos + [video])
        try? FileManager.default.moveItem(at: staged.url, to: mediaURL(for: video))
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

    public func recordPlayback(_ id: UUID, at seconds: Double) throws {
        guard seconds.isFinite, seconds >= 0 else { return }
        guard let index = videos.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingVideo }
        var next = videos
        // A finished video starts from the beginning next time.
        next[index].position = seconds >= next[index].duration - min(2, next[index].duration / 10)
            ? 0 : min(seconds, next[index].duration)
        next[index].lastPlayedAt = Date()
        try commit(next)
    }

    public func remove(_ id: UUID) throws {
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

    private func commit(_ next: [Video]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(Catalog(version: 1, videos: next)).write(to: catalogURL, options: .atomic)
        videos = next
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

    /// The id encoded in a media file name Trice writes: `<lowercase uuid>.<mp4|mov|m4v>`.
    static func mediaID(fromFileName name: String) -> UUID? {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        guard mediaExtensions.contains(ext), let id = UUID(uuidString: stem),
              id.uuidString.lowercased() == stem else { return nil }
        return id
    }

    static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    private static func isValid(_ video: Video) -> Bool {
        mediaID(fromFileName: video.fileName) == video.id
            && !video.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && video.duration.isFinite && video.duration > 0 && video.byteCount > 0
            && video.position.isFinite && video.position >= 0 && video.position <= video.duration
    }
}
