import Foundation
import Testing
@testable import TriceCore

@Suite final class VideoLibraryTests {
    private let temporary: URL

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    private func source() throws -> URL {
        let url = temporary.appendingPathComponent("My trip.MP4")
        try Data([1, 2, 3, 4]).write(to: url)
        return url
    }

    @Test func testImportRenameResumeAndReopen() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 120)
        try await library.rename(video.id, to: "  Summer trip  ")
        try await library.recordPlayback(video.id, at: 42)
        let reopened = try VideoLibrary(directory: directory)
        let saved = await reopened.allVideos()
        #expect(saved.count == 1)
        #expect(saved.first?.title == "Summer trip")
        #expect(saved.first?.position == 42)
        #expect(saved.first?.byteCount == 4)
        #expect(saved.first?.lastPlayedAt != nil)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Media/" + video.fileName).path))
    }

    @Test func testSameSourceCanBeImportedTwiceWithoutNameCollisions() async throws {
        let library = try VideoLibrary(directory: temporary.appendingPathComponent("Library"))
        let url = try source()
        let first = try await library.importVideo(from: url, duration: 100)
        let second = try await library.importVideo(from: url, duration: 100)
        #expect(first.fileName != second.fileName)
        let saved = await library.allVideos()
        #expect(saved.count == 2)
    }

    @Test func testDeleteOnlyRemovesOwnedCopy() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let original = try source()
        let video = try await library.importVideo(from: original, duration: 100)
        try await library.remove(video.id)
        #expect(try Data(contentsOf: original) == Data([1, 2, 3, 4]))
        #expect(!(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Media/" + video.fileName).path)))
        let reopened = try VideoLibrary(directory: directory)
        let saved = await reopened.allVideos()
        #expect(saved.isEmpty)
    }

    @Test func testFailedImportCommitRemovesCopyAndKeepsSource() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("library.json"), withIntermediateDirectories: false)
        let original = try source()
        do {
            _ = try await library.importVideo(from: original, duration: 100)
            Issue.record("catalog write should fail")
        } catch {}
        let saved = await library.allVideos()
        #expect(saved.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Media").path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func testFailedDeleteCommitRestoresCopy() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("library.json"))
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("library.json"), withIntermediateDirectories: false)
        do { try await library.remove(video.id); Issue.record("catalog write should fail") } catch {}
        let saved = await library.allVideos()
        #expect(saved.count == 1)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Media/" + video.fileName).path))
    }

    @Test func testInvalidTimesAreIgnoredAndCompletionRestarts() async throws {
        let library = try VideoLibrary(directory: temporary.appendingPathComponent("Library"))
        let video = try await library.importVideo(from: source(), duration: 100)
        try await library.recordPlayback(video.id, at: 30)
        for time in [Double.nan, .infinity, -1] { try await library.recordPlayback(video.id, at: time) }
        var saved = await library.allVideos()
        #expect(saved.first?.position == 30)
        try await library.recordPlayback(video.id, at: 105)
        saved = await library.allVideos()
        #expect(saved.first?.position == 0)
    }

    @Test func testInvalidDurationDoesNotCopyAnything() async throws {
        let library = try VideoLibrary(directory: temporary.appendingPathComponent("Library"))
        let url = try source()
        for duration in [0, -1, Double.nan, .infinity] {
            do { _ = try await library.importVideo(from: url, duration: duration); Issue.record("invalid duration") } catch {}
        }
        let saved = await library.allVideos()
        #expect(saved.isEmpty)
    }

    @Test func testCorruptCatalogIsNotReplaced() throws {
        let directory = temporary.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("library.json")
        let corrupt = Data("broken catalog".utf8)
        try corrupt.write(to: file)
        #expect(throws: (any Error).self) { try VideoLibrary(directory: directory) }
        #expect(try Data(contentsOf: file) == corrupt)
    }

    @Test func testReopenRecoversInterruptedRemoval() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        let media = directory.appendingPathComponent("Media")
        let file = media.appendingPathComponent(video.fileName)
        try FileManager.default.moveItem(at: file, to: media.appendingPathComponent(".removing-" + video.id.uuidString))
        let reopened = try VideoLibrary(directory: directory)
        let saved = await reopened.allVideos()
        #expect(saved == [video])
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func testCatalogCannotPointOutsideOwnedMedia() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        let file = directory.appendingPathComponent("library.json")
        let data = try String(contentsOf: file, encoding: .utf8)
        try data.replacingOccurrences(of: video.fileName, with: "../../original.mp4").write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try VideoLibrary(directory: directory) }
        #expect(FileManager.default.fileExists(atPath: try source().path))
    }
}
