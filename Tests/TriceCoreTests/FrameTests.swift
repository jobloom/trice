import Foundation
import Testing
@testable import TriceCore

/// Frames for items without artwork: made once from the item's copy, which is only read, kept in
/// the library out of backups, and gone with their item.
@Suite final class FrameTests {
    private let temporary: URL
    private var directory: URL { temporary.appendingPathComponent("Library") }

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    /// Imports the sample movie, or with `sound` the sample sound, under a name of its own.
    private func importSample(into library: VideoLibrary, sound: Bool = false) async throws -> Video {
        let files = try await SampleMedia.files.value
        let source = temporary.appendingPathComponent(UUID().uuidString + (sound ? ".m4a" : ".mp4"))
        try (sound ? files.audio : files.movie).write(to: source)
        return try await library.importVideo(from: source, duration: Double(SampleMedia.seconds))
    }

    /// What would change if a file were written to: its bytes, modification date and inode.
    private func fingerprint(_ url: URL) throws -> [String] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return [try Data(contentsOf: url).base64EncodedString(), "\(attributes[.modificationDate] ?? "")",
                "\(attributes[.systemFileNumber] ?? "")"]
    }

    private func excluded(_ url: URL) throws -> Bool {
        try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
    }

    @Test func aVideoWithoutArtworkGetsAFrameMadeOnceAndItsCopyIsOnlyRead() async throws {
        let library = try VideoLibrary(directory: directory)
        let video = try await importSample(into: library)
        let copy = library.mediaURL(for: video)
        let before = try fingerprint(copy)
        #expect(library.cachedFrame(for: video) == nil && library.artworkURL(for: video) == nil)

        // Asked for twice at once, as the mini player and Now Playing may: one frame.
        async let first = library.frame(for: video)
        async let second = library.frame(for: video)
        let frames = await [first, second]
        let frame = try #require(frames[0])
        #expect(frames[1] == frame)
        #expect(frame.deletingLastPathComponent().standardizedFileURL.path == library.framesDirectory.standardizedFileURL.path)
        #expect(VideoLibrary.isArtwork(frame), "a JPEG")
        #expect(try excluded(frame), "kept out of backups")
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.framesDirectory.path) == [frame.lastPathComponent])

        let made = try fingerprint(frame)
        #expect(await library.frame(for: video) == frame && library.cachedFrame(for: video) == frame)
        #expect(try fingerprint(frame) == made, "made once")
        #expect(try fingerprint(copy) == before, "the copy is only read")
    }

    @Test func soundFilesMissingCopiesAndReadOnlyLibrariesGetNoFrame() async throws {
        let library = try VideoLibrary(directory: directory)
        let song = try await importSample(into: library, sound: true)
        #expect(await library.frame(for: song) == nil, "a sound file has no picture to take")

        let video = try await importSample(into: library)
        try FileManager.default.removeItem(at: library.mediaURL(for: video))
        #expect(await library.frame(for: video) == nil, "its copy is not on this device")

        // Saved by a newer Trice: nothing is written, frames included.
        let other = try await importSample(into: library)
        let catalogFile = directory.appendingPathComponent("library.json")
        var catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalogFile)) as? [String: Any])
        catalog["version"] = VideoLibrary.catalogVersion + 1
        try JSONSerialization.data(withJSONObject: catalog).write(to: catalogFile)
        let readOnly = try VideoLibrary(directory: directory)
        #expect(readOnly.health.isReadOnly)
        #expect(await readOnly.frame(for: other) == nil)
        #expect(!FileManager.default.fileExists(atPath: readOnly.framesDirectory.path))
    }

    @Test func aFrameGoesWithItsItemAndALaunchSweepsTheRest() async throws {
        let library = try VideoLibrary(directory: directory)
        let kept = try await importSample(into: library)
        let removed = try await importSample(into: library)
        let keptFrame = try #require(await library.frame(for: kept))
        let removedFrame = try #require(await library.frame(for: removed))
        try await library.remove(removed.id)
        #expect(!FileManager.default.fileExists(atPath: removedFrame.path), "removed with its item")

        // A frame of an item no longer listed and a half-written one, as an interruption leaves them.
        let stray = library.framesDirectory.appendingPathComponent(VideoLibrary.artworkName(UUID()))
        let staged = library.framesDirectory.appendingPathComponent(VideoLibrary.importingPrefix + "0123.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: stray)
        try Data([0xFF, 0xD8]).write(to: staged)
        let reopened = try VideoLibrary(directory: directory)
        #expect(!FileManager.default.fileExists(atPath: stray.path) && !FileManager.default.fileExists(atPath: staged.path))
        #expect(reopened.cachedFrame(for: kept) == keptFrame, "a listed item keeps its frame")
    }
}
