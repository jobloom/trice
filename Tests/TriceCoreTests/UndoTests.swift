import Foundation
import Testing
@testable import TriceCore

/// What Undo needs from the library: removed items kept aside until they can no longer come back,
/// a deleted folder put back, items put back in their folders, and the Info sheet's edits.
@Suite final class UndoTests {
    private let temporary: URL
    private var directory: URL { temporary.appendingPathComponent("Library") }
    private var media: URL { directory.appendingPathComponent("Media") }

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    private func source(_ name: String, bytes: [UInt8] = [1, 2, 3, 4]) throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// A JPEG as far as the library checks: it starts as one does.
    private func artwork() throws -> URL {
        try source("thumbnail.jpg", bytes: [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
    }

    // MARK: Removing

    @Test func aRemovedItemComesBackExactlyAsItWasWithItsCopyAndArtwork() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let staged = try await library.stageImport(from: source("Film.mp4", bytes: [9, 8, 7, 6, 5]), sourceURL: nil,
                                                   channel: "A channel", artwork: artwork(), folderID: films.id)
        let film = try await library.commitImport(staged, duration: 100)
        try await library.recordPlayback(film.id, at: 42)
        let before = try #require(await library.allVideos().first)
        let copy = library.mediaURL(for: before)
        let picture = try #require(library.artworkURL(for: before))

        let removed = try await library.removeKeepingCopies([film.id])
        #expect(removed.ids == [film.id])
        #expect(await library.allVideos().isEmpty)
        #expect(!exists(copy), "the copy has left the library")
        #expect(exists(media.appendingPathComponent(".removing-" + film.id.uuidString)), "and waits for Undo")
        #expect(exists(picture))

        let restored = try await library.restore(removed)
        #expect(restored == [before])
        #expect(await library.allVideos() == [before], "title, progress, dates, channel and folder")
        #expect(try Data(contentsOf: copy) == Data([9, 8, 7, 6, 5]))
        #expect(library.artworkURL(for: before) == picture)
        #expect(try await library.restore(removed).isEmpty, "restoring twice changes nothing")
        // Discarding what was kept for an item that is back deletes nothing of it.
        await library.discard(removed)
        #expect(exists(copy) && exists(picture))

        // Once Undo is over, the copy, artwork and frame go.
        let again = try await library.removeKeepingCopies([film.id])
        await library.discard(again)
        #expect(try FileManager.default.contentsOfDirectory(atPath: media.path).isEmpty)
        #expect(!exists(picture))
        #expect(try await library.restore(again).count == 1, "the entry can still come back, without its copy")
        #expect(await library.missingVideoIDs() == [film.id])
    }

    @Test func aRemovedItemWhoseFolderWentComesBackUnfiled() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let film = try await library.importVideo(from: source("Film.mp4"), duration: 100, into: films.id)
        let removed = try await library.removeKeepingCopies([film.id])
        try await library.deleteFolder(films.id, deletingItems: false)
        try await library.restore(removed)
        #expect(await library.allVideos().map(\.folderID) == [nil])
    }

    @Test func aLaunchDeletesWhatARemovalKeptForUndo() async throws {
        let library = try VideoLibrary(directory: directory)
        let kept = try await library.importVideo(from: source("Kept.mp4"), duration: 100)
        let gone = try await library.importVideo(from: source("Gone.mp4"), duration: 100)
        _ = try await library.removeKeepingCopies([gone.id])
        let reopened = try VideoLibrary(directory: directory)
        #expect(await reopened.allVideos().map(\.id) == [kept.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: media.path) == [kept.fileName])
    }

    /// A restore cut off after the catalog was written but before the copy was back: the launch
    /// puts the copy in place.
    @Test func aLaunchCompletesARestoreThatWasCutOff() async throws {
        let library = try VideoLibrary(directory: directory)
        let film = try await library.importVideo(from: source("Film.mp4"), duration: 100)
        let catalog = try Data(contentsOf: directory.appendingPathComponent("library.json"))
        _ = try await library.removeKeepingCopies([film.id])
        // The catalog as the restore wrote it, the copy still kept aside.
        try catalog.write(to: directory.appendingPathComponent("library.json"))
        let reopened = try VideoLibrary(directory: directory)
        #expect(await reopened.missingVideoIDs().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: media.path) == [film.fileName])
    }

    @Test func removeStillDeletesAtOnceAndNothingIfAnItemIsGone() async throws {
        let library = try VideoLibrary(directory: directory)
        let one = try await library.importVideo(from: source("One.mp4"), duration: 100)
        await #expect(throws: LibraryError.missingVideo) { try await library.removeKeepingCopies([one.id, UUID()]) }
        #expect(await library.allVideos().count == 1)
        try await library.remove([one.id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: media.path).isEmpty)
    }

    // MARK: Folders

    @Test func aDeletedFolderComesBackWithItsItems() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let one = try await library.importVideo(from: source("One.mp4"), duration: 100, into: films.id)
        let two = try await library.importVideo(from: source("Two.mp4"), duration: 100, into: films.id)
        let loose = try await library.importVideo(from: source("Loose.mp4"), duration: 100)

        let deleted = try await library.deleteFolderKeepingCopies(films.id, deletingItems: false)
        #expect(deleted.folder == films && deleted.unfiled == [one.id, two.id] && deleted.removed.isEmpty)
        // Moved elsewhere meanwhile, an item stays where it was put.
        let other = try await library.createFolder(named: "Other", kind: .video)
        try await library.move([two.id], to: other.id)
        try await library.restore(deleted)
        #expect(await library.allFolders().contains(films))
        let videos = await library.allVideos()
        #expect(videos.first { $0.id == one.id }?.folderID == films.id)
        #expect(videos.first { $0.id == two.id }?.folderID == other.id)
        #expect(videos.first { $0.id == loose.id }?.folderID == nil)

        let withItems = try await library.deleteFolderKeepingCopies(films.id, deletingItems: true)
        #expect(withItems.removed.ids == [one.id])
        #expect(!(await library.allVideos().contains { $0.id == one.id }))
        // Another folder took the name meanwhile: the folder comes back numbered.
        _ = try await library.createFolder(named: "films", kind: .music)
        try await library.restore(withItems)
        let restored = try #require(await library.allFolders().first { $0.id == films.id })
        #expect(restored.name == "Films 2" && restored.kind == .video)
        #expect(await library.allVideos().first { $0.id == one.id }?.folderID == films.id)
        #expect(await library.missingVideoIDs().isEmpty)
    }

    // MARK: Moving and editing

    @Test func placePutsEachItemBackInItsOwnFolder() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let songs = try await library.createFolder(named: "Songs", kind: .music)
        let film = try await library.importVideo(from: source("Film.mp4"), duration: 100, into: films.id)
        let song = try await library.importVideo(from: source("Song.mp4"), duration: 100, into: songs.id)
        let loose = try await library.importVideo(from: source("Loose.mp4"), duration: 100)
        try await library.move([film.id, song.id, loose.id], to: films.id)
        try await library.deleteFolder(songs.id, deletingItems: false)
        try await library.place([film.id: films.id, song.id: songs.id, loose.id: nil, UUID(): films.id])
        let videos = await library.allVideos()
        #expect(videos.first { $0.id == film.id }?.folderID == films.id)
        #expect(videos.first { $0.id == song.id }?.folderID == nil, "its folder is gone: Unfiled")
        #expect(videos.first { $0.id == loose.id }?.folderID == nil)
    }

    @Test func theInfoSheetEditsTitleArtistAndFolderInOneChange() async throws {
        let library = try VideoLibrary(directory: directory)
        let songs = try await library.createFolder(named: "Songs", kind: .music)
        let video = try await library.importVideo(from: source("Track 01.mp4"), duration: 100)
        let edited = try await library.editDetails(video.id, title: "  A song  ", channel: "  An artist ", folderID: songs.id)
        #expect(edited.title == "A song" && edited.channel == "An artist" && edited.folderID == songs.id)
        #expect(try await VideoLibrary(directory: directory).allVideos() == [edited])
        let cleared = try await library.editDetails(video.id, title: "A song", channel: "   ", folderID: nil)
        #expect(cleared.channel == nil && cleared.folderID == nil)
        await #expect(throws: LibraryError.emptyTitle) {
            try await library.editDetails(video.id, title: " ", channel: nil, folderID: nil)
        }
        await #expect(throws: LibraryError.missingFolder) {
            try await library.editDetails(video.id, title: "A song", channel: nil, folderID: UUID())
        }
        await #expect(throws: LibraryError.missingVideo) {
            try await library.editDetails(UUID(), title: "A song", channel: nil, folderID: nil)
        }
        #expect(await library.allVideos() == [cleared], "a failed edit changes nothing")
    }
}
