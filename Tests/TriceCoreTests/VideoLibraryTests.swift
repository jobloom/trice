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

    @Test func dataCopyReportsProgressAndCancellingRemovesThePartialCopy() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory,
                                       options: .init(allowsCloning: false, availableCapacity: { _ in .max }))
        let big = try source("Big.mov", bytes: Array(repeating: 7, count: 48 * 1024 * 1024))
        let log = ProgressLog()
        let staged = try await library.stageImport(from: big) { log.add($0) }
        #expect(log.values.count > 2)
        #expect(log.values == log.values.sorted())
        #expect(log.values.last == 1)
        #expect(staged.byteCount == 48 * 1024 * 1024)
        library.discard(staged)
        #expect(try mediaContents(directory).isEmpty)

        let cancel = CancelOnProgress()
        let task = Task { try await library.stageImport(from: big) { fraction in if fraction > 0 { cancel.fire() } } }
        cancel.arm(task)
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try mediaContents(directory).isEmpty)
        #expect(try Data(contentsOf: big).count == 48 * 1024 * 1024)
    }

    @Test func realCopyChecksFreeSpaceBeforeWriting() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory,
                                       options: .init(allowsCloning: false, availableCapacity: { _ in 10 }))
        await #expect(throws: LibraryError.notEnoughSpace(needed: 4, available: 10)) {
            try await library.stageImport(from: source())
        }
        #expect(try mediaContents(directory).isEmpty)
    }

    @Test func cloneOnTheSameVolumeNeedsNoFreeSpace() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory,
                                       options: .init(allowsCloning: true, availableCapacity: { _ in 0 }))
        let video = try await library.importVideo(from: source(), duration: 10)
        #expect(video.byteCount == 4)
        #expect(try mediaContents(directory) == [video.fileName])
    }

    @Test func launchSweepsInterruptedWorkOnlyInsideMediaAndOnlyItsOwnNames() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        let media = directory.appendingPathComponent("Media")
        func write(_ name: String, in folder: URL? = nil) throws {
            try Data([5, 5]).write(to: (folder ?? media).appendingPathComponent(name))
        }
        let uncommitted = ".importing-" + UUID().uuidString.lowercased() + ".mp4"
        let committedRemoval = ".removing-" + UUID().uuidString
        let unlistedFinal = UUID().uuidString.lowercased() + ".mov"
        try write(uncommitted)                         // copy interrupted before its catalog commit
        try write(".importing-" + video.fileName)      // duplicate of a completed import
        try write(committedRemoval)                    // removal committed, delete interrupted
        try write(unlistedFinal)                       // final name the catalog does not list
        try write("notes.txt")
        try write(".DS_Store")
        try write(".importing-notes.txt")
        try write(".removing-not-a-uuid")
        try FileManager.default.createDirectory(at: media.appendingPathComponent(".importing-" + UUID().uuidString.lowercased() + ".m4v"),
                                                withIntermediateDirectories: false)
        let outsideName = ".importing-" + UUID().uuidString.lowercased() + ".mp4"
        try write(outsideName, in: directory)          // same pattern, but outside Media/

        _ = try VideoLibrary(directory: directory)
        let remaining = Set(try mediaContents(directory))
        #expect(!remaining.contains(uncommitted))
        #expect(!remaining.contains(".importing-" + video.fileName))
        #expect(!remaining.contains(committedRemoval))
        #expect(remaining.isSuperset(of: [video.fileName, unlistedFinal, "notes.txt", ".DS_Store",
                                          ".importing-notes.txt", ".removing-not-a-uuid"]))
        #expect(remaining.contains { $0.hasPrefix(".importing-") && $0.hasSuffix(".m4v") })
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(outsideName).path))
    }

    @Test func mediaIsExcludedFromBackupsAndTheCatalogIsNot() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let media = directory.appendingPathComponent("Media")
        func excluded(_ url: URL) throws -> Bool {
            try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
        }
        func setExcluded(_ url: URL, _ value: Bool) throws {
            var url = URL(fileURLWithPath: url.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = value
            try url.setResourceValues(values)
        }
        #expect(try excluded(media))
        let staged = try await library.stageImport(from: source())
        #expect(try excluded(staged.url))
        let video = try await library.commitImport(staged, duration: 30)
        let file = media.appendingPathComponent(video.fileName)
        #expect(try excluded(file))
        #expect(try !excluded(directory.appendingPathComponent("library.json")))

        // A restore or a move can drop the flag; the next launch puts it back. The system can still
        // apply a flag set a moment ago after it was cleared, so it is cleared until it stays so.
        let deadline = Date().addingTimeInterval(10)
        repeat {
            try setExcluded(media, false)
            try setExcluded(file, false)
            try await Task.sleep(for: .milliseconds(200))
        } while try (excluded(media) || excluded(file)) && Date() < deadline
        #expect(try !excluded(file))
        _ = try VideoLibrary(directory: directory)
        #expect(try excluded(media))
        #expect(try excluded(file))
        #expect(try !excluded(directory.appendingPathComponent("library.json")))
    }

    /// The flag that keeps copies out of backups is set only where it is missing: setting it again
    /// at every launch, on every copy, posted about 20,000 notifications a second.
    @Test func aLaunchSetsTheBackupFlagOnlyWhereItIsMissing() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        let copy = library.mediaURL(for: video)
        #expect(VideoLibrary.isExcludedFromBackup(copy))
        #expect(try VideoLibrary(directory: directory).backupFlagsSet == 0, "a launch touches no copy already kept out")

        // A restore or a move can drop the flag; the next launch puts back only that one.
        #expect(removexattr(copy.path, "com.apple.metadata:com_apple_backup_excludeItem", 0) == 0)
        #expect(!VideoLibrary.isExcludedFromBackup(copy))
        #expect(try VideoLibrary(directory: directory).backupFlagsSet == 1)
        #expect(VideoLibrary.isExcludedFromBackup(copy))
        #expect(!VideoLibrary.isExcludedFromBackup(directory.appendingPathComponent("library.json")))
    }

    @Test func missingCopiesAreReportedAndCanBeReimportedOrRemoved() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let kept = try await library.importVideo(from: source("Kept.mp4"), duration: 100)
        let lost = try await library.importVideo(from: source("Lost.mp4"), duration: 100)
        let gone = try await library.importVideo(from: source("Gone.mp4"), duration: 100)
        try await library.rename(lost.id, to: "Holiday")
        try await library.recordPlayback(lost.id, at: 40)
        // As after restoring a backup: the catalog comes back, the copies do not.
        try FileManager.default.removeItem(at: library.mediaURL(for: lost))
        try FileManager.default.removeItem(at: library.mediaURL(for: gone))

        let reopened = try VideoLibrary(directory: directory)
        var missing = await reopened.missingVideoIDs()
        #expect(missing == [lost.id, gone.id])
        try await reopened.remove(gone.id)

        let staged = try await reopened.stageImport(from: source("Holiday again.mov"))
        let replacement = try await reopened.commitImport(staged, duration: 90, replacing: lost.id)
        #expect(replacement.id != lost.id)
        #expect(replacement.title == "Holiday")
        #expect(replacement.position == 40)
        #expect(replacement.lastPlayedAt != nil)
        #expect(abs(replacement.importedAt.timeIntervalSince(lost.importedAt)) < 0.001)
        missing = await reopened.missingVideoIDs()
        #expect(missing.isEmpty)
        var saved = await reopened.allVideos()
        #expect(Set(saved.map(\.id)) == [kept.id, replacement.id])
        #expect(Set(try mediaContents(directory)) == [kept.fileName, replacement.fileName])

        // Replacing a video whose copy is present removes the old copy in the same commit.
        let newer = try await reopened.stageImport(from: source("Kept v2.mp4"))
        let swapped = try await reopened.commitImport(newer, duration: 20, replacing: kept.id)
        saved = await reopened.allVideos()
        #expect(Set(saved.map(\.id)) == [swapped.id, replacement.id])
        #expect(Set(try mediaContents(directory)) == [swapped.fileName, replacement.fileName])

        let orphan = try await reopened.stageImport(from: source())
        await #expect(throws: LibraryError.missingVideo) { try await reopened.commitImport(orphan, duration: 10, replacing: UUID()) }
        reopened.discard(orphan)
        #expect(Set(try mediaContents(directory)) == [swapped.fileName, replacement.fileName])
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


    private func catalogObject(_ directory: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent("library.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func unreadableCatalogIsMovedAsideAndItsCopiesCanBeAdoptedBack() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let first = try await library.importVideo(from: source("One.mp4"), duration: 100)
        let second = try await library.importVideo(from: source("Two.mov"), duration: 50)
        let corrupt = Data("broken catalog".utf8)
        try corrupt.write(to: directory.appendingPathComponent("library.json"))
        let leftover = ".importing-" + UUID().uuidString.lowercased() + ".mp4"
        try Data([1]).write(to: directory.appendingPathComponent("Media").appendingPathComponent(leftover))

        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health.catalogWasUnreadable)
        let preserved = try #require(reopened.health.preservedCatalog)
        #expect(preserved.deletingLastPathComponent().path == directory.path)
        #expect(try Data(contentsOf: preserved) == corrupt)
        var saved = await reopened.allVideos()
        #expect(saved.isEmpty)
        // Nothing is deleted while it is unknown what the lost catalog listed.
        #expect(Set(try mediaContents(directory)) == [first.fileName, second.fileName, leftover])
        let unlisted = await reopened.unlistedMedia()
        #expect(Set(unlisted.map(\.lastPathComponent)) == [first.fileName, second.fileName])
        for url in unlisted { _ = try await reopened.adopt(url, duration: 10, title: "Recovered video") }
        saved = await reopened.allVideos()
        #expect(Set(saved.map(\.id)) == [first.id, second.id])
        #expect(saved.allSatisfy { $0.title == "Recovered video" && $0.position == 0 && $0.byteCount == 4 })

        // The rebuilt catalog opens cleanly, and that launch sweeps the leftover.
        let again = try VideoLibrary(directory: directory)
        #expect(again.health == LibraryHealth())
        #expect(Set(try mediaContents(directory)) == [first.fileName, second.fileName])
        let reopenedAgain = await again.allVideos()
        #expect(reopenedAgain.count == 2)
    }

    @Test func invalidEntriesAreDroppedOrRepairedAndTheRestKept() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let keep = try await library.importVideo(from: source("Keep.mp4"), duration: 100)
        let repair = try await library.importVideo(from: source("Repair.mp4"), duration: 100)
        let drop = try await library.importVideo(from: source("Drop.mp4"), duration: 100)
        var catalog = try catalogObject(directory)
        var entries = try #require(catalog["videos"] as? [[String: Any]])
        for index in entries.indices {
            let id = entries[index]["id"] as? String
            if id == repair.id.uuidString {
                entries[index]["title"] = "   "
                entries[index]["position"] = 500
            } else if id == drop.id.uuidString {
                entries[index]["fileName"] = "../../outside.mp4"
            }
        }
        entries.append(["id": "not-a-uuid"])
        catalog["videos"] = entries
        let damaged = try JSONSerialization.data(withJSONObject: catalog)
        try damaged.write(to: directory.appendingPathComponent("library.json"))

        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health.droppedEntries == 2)
        #expect(reopened.health.repairedEntries == 1)
        #expect(!reopened.health.catalogWasUnreadable && !reopened.health.isReadOnly)
        #expect(try Data(contentsOf: #require(reopened.health.preservedCatalog)) == damaged)
        let saved = await reopened.allVideos()
        #expect(Set(saved.map(\.id)) == [keep.id, repair.id])
        let repaired = try #require(saved.first { $0.id == repair.id })
        #expect(repaired.title == "Untitled video" && repaired.position == 0)
        // The dropped entry's copy is kept and can be added back.
        let unlisted = await reopened.unlistedMedia()
        #expect(unlisted.map(\.lastPathComponent) == [drop.fileName])
        #expect(try VideoLibrary(directory: directory).health == LibraryHealth())
    }

    @Test func catalogCannotPointOutsideOwnedMedia() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        // A real file where a path-traversing entry would point: <temporary>/outside.mp4.
        let outside = try source("outside.mp4", bytes: [9, 9, 9])
        let file = directory.appendingPathComponent("library.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        try text.replacingOccurrences(of: video.fileName, with: "../../outside.mp4")
            .write(to: file, atomically: true, encoding: .utf8)
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health.droppedEntries == 1)
        let saved = await reopened.allVideos()
        #expect(saved.isEmpty)
        await #expect(throws: LibraryError.missingVideo) { try await reopened.remove(video.id) }
        #expect(try Data(contentsOf: outside) == Data([9, 9, 9]))
        #expect(try mediaContents(directory) == [video.fileName])
        let unlisted = await reopened.unlistedMedia()
        #expect(unlisted.map(\.lastPathComponent) == [video.fileName])
    }

    @Test func newerCatalogOpensReadOnlyAndIsNeverRewritten() async throws {
        let directory = temporary.appendingPathComponent("Library")
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        var catalog = try catalogObject(directory)
        catalog["version"] = VideoLibrary.catalogVersion + 1
        catalog["playlists"] = [["name": "Later"]]
        let newer = try JSONSerialization.data(withJSONObject: catalog)
        let file = directory.appendingPathComponent("library.json")
        try newer.write(to: file)
        let staging = ".importing-" + UUID().uuidString.lowercased() + ".mp4"
        try Data([1]).write(to: directory.appendingPathComponent("Media").appendingPathComponent(staging))

        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health.isReadOnly)
        let saved = await reopened.allVideos()
        #expect(saved.map(\.id) == [video.id])
        try await reopened.recordPlayback(video.id, at: 30)
        await #expect(throws: LibraryError.newerLibrary) { try await reopened.rename(video.id, to: "New name") }
        await #expect(throws: LibraryError.newerLibrary) { try await reopened.remove(video.id) }
        let other = try source("Other.mp4")
        await #expect(throws: LibraryError.newerLibrary) { try await reopened.stageImport(from: other) }
        let unlisted = await reopened.unlistedMedia()
        #expect(unlisted.isEmpty)
        #expect(try Data(contentsOf: file) == newer)
        #expect(Set(try mediaContents(directory)) == [video.fileName, staging])
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Double] = []
    func add(_ value: Double) { lock.withLock { recorded.append(value) } }
    var values: [Double] { lock.withLock { recorded } }
}

/// Cancels a task from its own progress callback, even if progress arrives before the task is stored.
private final class CancelOnProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<StagedImport, any Error>?
    private var fired = false
    func arm(_ task: Task<StagedImport, any Error>) {
        let cancelNow: Bool = lock.withLock { self.task = task; return fired }
        if cancelNow { task.cancel() }
    }
    func fire() {
        let task: Task<StagedImport, any Error>? = lock.withLock { fired = true; return self.task }
        task?.cancel()
    }
}
