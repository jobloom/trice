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

public enum LibraryError: LocalizedError {
    case invalidCatalog, invalidVideo, missingVideo, emptyTitle

    public var errorDescription: String? {
        switch self {
        case .invalidCatalog: "The library could not be read. Your videos have been kept."
        case .invalidVideo: "This file is not a playable video. Try an MP4, MOV or M4V file."
        case .missingVideo: "This video is no longer in the library."
        case .emptyTitle: "Enter a name for this video."
        }
    }
}

/// Owns imported copies only. A failed catalog write leaves the previous library intact.
public actor VideoLibrary {
    private struct Catalog: Codable {
        let version: Int
        var videos: [Video]
    }

    public nonisolated let directory: URL
    private var videos: [Video]
    private var catalogURL: URL { directory.appendingPathComponent("library.json") }
    private var mediaDirectory: URL { directory.appendingPathComponent("Media", isDirectory: true) }

    public init(directory: URL) throws {
        self.directory = directory
        let file = directory.appendingPathComponent("library.json")
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
                guard catalog.version == 1,
                      Set(catalog.videos.map(\.id)).count == catalog.videos.count,
                      catalog.videos.allSatisfy(Self.isValid) else { throw LibraryError.invalidCatalog }
                videos = catalog.videos
            } catch { throw LibraryError.invalidCatalog }
        } else {
            videos = []
        }
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("Media", isDirectory: true),
            withIntermediateDirectories: true
        )
        // Recover a removal interrupted before its catalog commit.
        for video in videos {
            let media = directory.appendingPathComponent("Media", isDirectory: true)
            let staged = media.appendingPathComponent(".removing-" + video.id.uuidString)
            let destination = media.appendingPathComponent(video.fileName)
            if FileManager.default.fileExists(atPath: staged.path),
               !FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.moveItem(at: staged, to: destination)
            }
        }
    }

    public func allVideos() -> [Video] { videos.sorted { $0.importedAt > $1.importedAt } }

    public func importVideo(from source: URL, duration: Double) throws -> Video {
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, duration.isFinite, duration > 0,
              ["mp4", "mov", "m4v"].contains(ext),
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw LibraryError.invalidVideo }
        let id = UUID()
        let fileName = id.uuidString.lowercased() + "." + ext
        let destination = mediaDirectory.appendingPathComponent(fileName)
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
            let bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard bytes > 0 else { throw LibraryError.invalidVideo }
            let title = source.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            let video = Video(id: id, title: title.isEmpty ? "Untitled video" : title,
                              fileName: fileName, duration: duration, byteCount: bytes,
                              importedAt: Date(), position: 0)
            try commit(videos + [video])
            return video
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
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
        let file = mediaDirectory.appendingPathComponent(video.fileName)
        let staged = mediaDirectory.appendingPathComponent(".removing-" + id.uuidString)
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

    private static func isValid(_ video: Video) -> Bool {
        let ext = (video.fileName as NSString).pathExtension
        return ["mp4", "mov", "m4v"].contains(ext)
            && video.fileName == video.id.uuidString.lowercased() + "." + ext
            && !video.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && video.duration.isFinite && video.duration > 0 && video.byteCount > 0
            && video.position.isFinite && video.position >= 0 && video.position <= video.duration
    }
}
