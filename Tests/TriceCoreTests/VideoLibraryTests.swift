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

    private func source(_ name: String = "My trip.MP4", bytes: [UInt8] = [1, 2, 3, 4]) throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    private func mediaContents(_ directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Media").path).sorted()
    }

    @Test func importRenameResumeAndReopen() async throws {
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
        #expect(try mediaContents(directory) == [video.fileName])
    }

    @Test func sameSourceCanBeImportedTwiceWithoutNameCollisions() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let url = try source()
        let first = try await library.importVideo(from: url, duration: 100)
        let second = try await library.importVideo(from: url, duration: 100)
        #expect(first.fileName != second.fileName)
        let saved = await library.allVideos()
        #expect(saved.count == 2)
        #expect(try mediaContents(directory) == [first.fileName, second.fileName].sorted())
    }

    @Test func deleteOnlyRemovesOwnedCopy() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let original = try source()
        let video = try await library.importVideo(from: original, duration: 100)
        try await library.remove(video.id)
        #expect(try Data(contentsOf: original) == Data([1, 2, 3, 4]))
        #expect(try mediaContents(directory).isEmpty)
        let reopened = try VideoLibrary(directory: directory)
        let saved = await reopened.allVideos()
        #expect(saved.isEmpty)
    }

    @Test func failedImportCommitRemovesCopyAndKeepsSource() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("library.json"), withIntermediateDirectories: false)
        let original = try source()
        await #expect(throws: (any Error).self) { try await library.importVideo(from: original, duration: 100) }
        let saved = await library.allVideos()
        #expect(saved.isEmpty)
        #expect(try mediaContents(directory).isEmpty)
        #expect(try Data(contentsOf: original) == Data([1, 2, 3, 4]))
    }

    @Test func failedDeleteCommitRestoresCopy() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("library.json"))
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("library.json"), withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await library.remove(video.id) }
        let saved = await library.allVideos()
        #expect(saved.count == 1)
        #expect(try mediaContents(directory) == [video.fileName])
    }

    @Test func invalidTimesAreIgnoredAndCompletionRestarts() async throws {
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

    @Test func invalidDurationLeavesNoCopy() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let url = try source()
        for duration in [0, -1, Double.nan, .infinity] {
            await #expect(throws: LibraryError.invalidVideo) { try await library.importVideo(from: url, duration: duration) }
            let staged = try await library.stageImport(from: url)
            await #expect(throws: LibraryError.invalidVideo) { try await library.commitImport(staged, duration: duration) }
            library.discard(staged)
        }
        let saved = await library.allVideos()
        #expect(saved.isEmpty)
        #expect(try mediaContents(directory).isEmpty)
    }

    @Test func unsupportedTypeIsRejectedBeforeCopying() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        for name in ["clip.mkv", "clip", "notes.txt"] {
            let url = try source(name)
            await #expect(throws: LibraryError.unsupportedFileType) { try await library.stageImport(from: url) }
        }
        #expect(try mediaContents(directory).isEmpty)
    }

    @Test func stagedImportStaysOutOfTheLibraryUntilCommitted() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let staged = try await library.stageImport(from: source())
        #expect(staged.url.lastPathComponent == ".importing-" + staged.fileName)
        #expect(try mediaContents(directory) == [".importing-" + staged.fileName])
        var saved = await library.allVideos()
        #expect(saved.isEmpty)
        let video = try await library.commitImport(staged, duration: 60)
        #expect(try mediaContents(directory) == [video.fileName])
        saved = await library.allVideos()
        #expect(saved == [video])
    }

    @Test func launchCompletesAnImportCommittedBeforeItsRename() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        let media = directory.appendingPathComponent("Media")
        // Simulate a crash after the catalog commit but before the copy's rename.
        try FileManager.default.moveItem(at: media.appendingPathComponent(video.fileName),
                                         to: media.appendingPathComponent(".importing-" + video.fileName))
        let reopened = try VideoLibrary(directory: directory)
        let saved = await reopened.allVideos()
        #expect(saved == [video])
        #expect(try mediaContents(directory) == [video.fileName])
    }

    @Test func corruptCatalogIsNotReplaced() throws {
        let directory = temporary.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("library.json")
        let corrupt = Data("broken catalog".utf8)
        try corrupt.write(to: file)
        #expect(throws: (any Error).self) { try VideoLibrary(directory: directory) }
        #expect(try Data(contentsOf: file) == corrupt)
    }

    @Test func reopenRecoversInterruptedRemoval() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        let media = directory.appendingPathComponent("Media")
        let file = media.appendingPathComponent(video.fileName)
        try FileManager.default.moveItem(at: file, to: media.appendingPathComponent(".removing-" + video.id.uuidString))
        let reopened = try VideoLibrary(directory: directory)
        let saved = await reopened.allVideos()
        #expect(saved == [video])
        #expect(try mediaContents(directory) == [video.fileName])
    }

    @Test func catalogCannotPointOutsideOwnedMedia() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        // A real file where a path-traversing entry would point: <temporary>/outside.mp4.
        let outside = try source("outside.mp4", bytes: [9, 9, 9])
        let file = directory.appendingPathComponent("library.json")
        let data = try String(contentsOf: file, encoding: .utf8)
        try data.replacingOccurrences(of: video.fileName, with: "../../outside.mp4").write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try VideoLibrary(directory: directory) }
        #expect(try Data(contentsOf: outside) == Data([9, 9, 9]))
        #expect(try mediaContents(directory) == [video.fileName])
    }
}
