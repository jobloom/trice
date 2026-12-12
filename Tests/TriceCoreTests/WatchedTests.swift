import Foundation
import Testing
@testable import TriceCore

/// Watched videos, the upgrade to catalog version 4 that records them, and progress kept in memory
/// between writes of the catalog.
@Suite final class WatchedTests {
    private let temporary: URL
    private var directory: URL { temporary.appendingPathComponent("Library") }
    private var catalogFile: URL { directory.appendingPathComponent("library.json") }

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    private func source(_ name: String = "Clip.mp4") throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try Data([1, 2, 3, 4]).write(to: url)
        return url
    }

    private func catalogObject() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalogFile)) as? [String: Any])
    }

    // MARK: The upgrade from version 3

    /// A catalog exactly as Trice wrote version 3: keys sorted, dates in seconds since 2001, a Music
    /// and a Videos folder from the version 1 upgrade, items played to the end (position 0 with a
    /// last-played date), one half watched, one download with its source and channel.
    private static let versionThreeCatalog = """
        {"folders":[\
        {"createdAt":786940000.5,"id":"FC0E574D-1111-4A2B-8C3D-4E5F60718293","kind":"music","name":"Music"},\
        {"createdAt":786940000.5,"id":"71D97670-2222-4B3C-9D4E-5F6071829304","kind":"video","name":"Videos"}],\
        "version":3,"videos":[\
        {"byteCount":36310008,"duration":238.4,"fileName":"0053e217-f090-40c2-bafa-07a8de8e33c1.mp4",\
        "folderID":"71D97670-2222-4B3C-9D4E-5F6071829304","id":"0053E217-F090-40C2-BAFA-07A8DE8E33C1",\
        "importedAt":786942856.5,"lastPlayedAt":818439537.882631,"position":0,"title":"Played to the end"},\
        {"byteCount":51438528,"duration":323.1,"fileName":"982e5152-351e-4b9c-b442-7a7fcbe421e6.mp4",\
        "folderID":"71D97670-2222-4B3C-9D4E-5F6071829304","id":"982E5152-351E-4B9C-B442-7A7FCBE421E6",\
        "importedAt":786942540.25,"lastPlayedAt":818690323.044845,"position":293.32824066,"title":"Half watched"},\
        {"byteCount":25426679,"channel":"A channel","duration":219,"fileName":"90814da4-7509-4bfa-91da-8cd5639e6d6d.mp4",\
        "folderID":"FC0E574D-1111-4A2B-8C3D-4E5F60718293","id":"90814DA4-7509-4BFA-91DA-8CD5639E6D6D",\
        "importedAt":787023000,"position":0,"sourceURL":"https:\\/\\/www.youtube.com\\/watch?v=Fx7_q2Lr9aZ",\
        "title":"A download"}]}
        """

    private func writeVersionThree() throws -> Data {
        let media = directory.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for name in ["0053e217-f090-40c2-bafa-07a8de8e33c1.mp4", "982e5152-351e-4b9c-b442-7a7fcbe421e6.mp4",
                     "90814da4-7509-4bfa-91da-8cd5639e6d6d.mp4"] {
            try Data([1, 2, 3, 4]).write(to: media.appendingPathComponent(name))
        }
        let data = Data(Self.versionThreeCatalog.utf8)
        try data.write(to: catalogFile)
        return data
    }

    @Test func aVersionThreeCatalogIsUpgradedWithEverythingKeptAndNothingMarkedWatched() async throws {
        let original = try writeVersionThree()
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.upgradedFromVersion == 3)
        #expect(!library.health.isReadOnly && !library.health.catalogWasUnreadable)
        #expect(library.health.droppedEntries == 0 && library.health.repairedEntries == 0)
        #expect(library.health.droppedFolders == 0 && library.health.renamedFolders == 0)
        #expect(library.health.unfiledEntries == 0 && library.health.preservedCatalog == nil)
        #expect(library.health.createdFolders.isEmpty)
        let backup = try #require(library.health.upgradeBackup)
        #expect(backup.lastPathComponent.hasPrefix("library-v3-"))
        #expect(try Data(contentsOf: backup) == original, "the catalog as version 3 left it is kept")

        // Every field of every item and folder is as it was. Nothing is marked watched: a position
        // of 0 with a last-played date may only mean the item was opened.
        let folders = await library.allFolders()
        #expect(folders.map(\.name) == ["Music", "Videos"] && folders.map(\.kind) == [.music, .video])
        #expect(folders.allSatisfy { $0.createdAt == Date(timeIntervalSinceReferenceDate: 786_940_000.5) })
        let videos = await library.allVideos()
        #expect(videos.count == 3)
        #expect(videos.allSatisfy { !$0.isWatched })
        let ended = try #require(videos.first { $0.title == "Played to the end" })
        #expect(ended.id == UUID(uuidString: "0053E217-F090-40C2-BAFA-07A8DE8E33C1"))
        #expect(ended.fileName == "0053e217-f090-40c2-bafa-07a8de8e33c1.mp4" && ended.byteCount == 36_310_008)
        #expect(ended.duration == 238.4 && ended.position == 0)
        #expect(ended.importedAt == Date(timeIntervalSinceReferenceDate: 786_942_856.5))
        #expect(ended.lastPlayedAt == Date(timeIntervalSinceReferenceDate: 818_439_537.882631))
        #expect(ended.folderID == folders.last?.id)
        let half = try #require(videos.first { $0.title == "Half watched" })
        #expect(half.position == 293.32824066 && half.lastPlayedAt == Date(timeIntervalSinceReferenceDate: 818_690_323.044845))
        let download = try #require(videos.first { $0.title == "A download" })
        #expect(download.channel == "A channel" && download.folderID == folders.first?.id && download.lastPlayedAt == nil)
        #expect(download.sourceURL?.absoluteString == "https://www.youtube.com/watch?v=Fx7_q2Lr9aZ")
        #expect(await library.missingVideoIDs().isEmpty)

        // Written as the current version, which a Trice that knows only version 3 opens read-only, so
        // it can't drop the watched dates.
        #expect(try catalogObject()["version"] as? Int == VideoLibrary.catalogVersion)
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth(), "the next launch has nothing to upgrade")
        #expect(await reopened.allVideos() == videos)
        #expect(await reopened.allFolders() == folders)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.filter { $0.hasPrefix("library-v") }.count == 1, "one backup, from the one upgrade")
    }

    @Test func aWatchedDateIsKeptAndAnOlderVersionOpensTheCatalogReadOnly() async throws {
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        try await library.setWatched([video.id], true)
        let watchedAt = try #require(await library.allVideos().first?.watchedAt)
        #expect(try catalogObject()["version"] as? Int == VideoLibrary.catalogVersion)
        let reopened = try VideoLibrary(directory: directory)
        #expect(await reopened.allVideos().first?.watchedAt == watchedAt)

        // An older Trice knows catalogs up to its own version: it opens a newer one read-only.
        var catalog = try catalogObject()
        catalog["version"] = VideoLibrary.catalogVersion + 1
        try JSONSerialization.data(withJSONObject: catalog).write(to: catalogFile)
        let newer = try VideoLibrary(directory: directory)
        #expect(newer.health.isReadOnly)
        #expect(await newer.allVideos().first?.watchedAt == watchedAt)
    }

    // MARK: Watching

    @Test func aVideoPlayedPast95PercentIsWatchedAndStartsOver() async throws {
        let library = try VideoLibrary(directory: directory)
        let film = try await library.importVideo(from: source(), duration: 100)
        let stopped = try #require(try await library.recordPlayback(film.id, at: 94))
        #expect(stopped.position == 94 && !stopped.isWatched)
        let credits = try #require(try await library.recordPlayback(film.id, at: 95.5))
        #expect(credits.position == 0 && credits.isWatched, "the credits needn't play")
        #expect(credits.startPosition(among: []) == 0)

        // Played again and stopped half way, it stays watched and resumes there.
        let again = try #require(try await library.recordPlayback(film.id, at: 50))
        #expect(again.position == 50 && again.watchedAt == credits.watchedAt)
        #expect(again.startPosition(among: []) == 50)
    }

    @Test func musicIsNeverWatched() async throws {
        let library = try VideoLibrary(directory: directory)
        let music = try await library.createFolder(named: "Songs", kind: .music)
        let song = try await library.importVideo(from: source(), duration: 200, into: music.id)
        let sound = try await library.importVideo(from: source("Song.m4a"), duration: 200)
        for id in [song.id, sound.id] {
            let saved = try #require(try await library.recordPlayback(id, at: 199))
            #expect(saved.position == 0 && !saved.isWatched)
        }
    }

    @Test func markAsWatchedAndUnwatchedAndPutBack() async throws {
        let library = try VideoLibrary(directory: directory)
        let one = try await library.importVideo(from: source("One.mp4"), duration: 100)
        let two = try await library.importVideo(from: source("Two.mp4"), duration: 100)
        try await library.recordPlayback(one.id, at: 40)

        let before = try await library.setWatched([one.id, two.id], true)
        #expect(Set(before) == [PlayState(id: one.id, position: 40, watchedAt: nil),
                                PlayState(id: two.id, position: 0, watchedAt: nil)])
        var videos = await library.allVideos()
        #expect(videos.allSatisfy { $0.isWatched && $0.position == 0 })
        let date = try #require(videos.first { $0.id == one.id }?.watchedAt)
        // Marking again keeps the date it was watched.
        try await Task.sleep(for: .milliseconds(20))
        try await library.setWatched([one.id], true)
        #expect(await library.allVideos().first { $0.id == one.id }?.watchedAt == date)

        // Undo puts back the position the film was left at.
        try await library.restore(before)
        videos = await library.allVideos()
        #expect(videos.first { $0.id == one.id }?.position == 40)
        #expect(videos.allSatisfy { !$0.isWatched })

        try await library.setWatched([one.id], true)
        try await library.setWatched([one.id], false)
        let unwatched = try #require(await library.allVideos().first { $0.id == one.id })
        #expect(!unwatched.isWatched && unwatched.position == 0)
        await #expect(throws: LibraryError.missingVideo) { try await library.setWatched([UUID()], true) }
    }

    @Test func continueWatchingAndUnwatchedLeaveOutWatchedVideosAndMusic() async throws {
        let library = try VideoLibrary(directory: directory)
        let music = try await library.createFolder(named: "Songs", kind: .music)
        let started = try await library.importVideo(from: source("Started.mp4"), duration: 100)
        let watched = try await library.importVideo(from: source("Watched.mp4"), duration: 100)
        let fresh = try await library.importVideo(from: source("Fresh.mp4"), duration: 100)
        let song = try await library.importVideo(from: source("Song.mp4"), duration: 100, into: music.id)
        try await library.recordPlayback(started.id, at: 30)
        try await library.recordPlayback(watched.id, at: 30)
        try await library.setWatched([watched.id], true)
        try await library.recordPlayback(watched.id, at: 20)
        let videos = await library.allVideos()
        let folders = await library.allFolders()
        #expect(LibraryScope.continueWatching.items(videos, folders: folders, order: .lastPlayed).map(\.id) == [started.id])
        #expect(Set(LibraryScope.unwatched.items(videos, folders: folders, order: .newestFirst).map(\.id))
                == [started.id, fresh.id])
        #expect(!LibraryScope.unwatched.contains(try #require(videos.first { $0.id == song.id }), folders: folders))
    }

    // MARK: Progress kept in memory

    /// Saves every few seconds of playback stay in memory; a pause, a switch or quitting writes them,
    /// and so does any other change.
    @Test func progressKeptInMemoryIsWrittenBySaveProgressOrTheNextChange() async throws {
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        let written = try Data(contentsOf: catalogFile)
        let saved = try #require(try await library.recordPlayback(video.id, at: 12, saving: false))
        #expect(saved.position == 12)
        #expect(await library.allVideos().first?.position == 12, "the library has it")
        #expect(try Data(contentsOf: catalogFile) == written, "the catalog isn't written yet")

        try await library.saveProgress()
        #expect(try await VideoLibrary(directory: directory).allVideos().first?.position == 12)

        try await library.recordPlayback(video.id, at: 30, saving: false)
        try await library.rename(video.id, to: "Renamed")
        let reopened = try await VideoLibrary(directory: directory).allVideos().first
        #expect(reopened?.position == 30 && reopened?.title == "Renamed")

        // Nothing to write: the catalog is left as it is.
        let unchanged = try FileManager.default.attributesOfItem(atPath: catalogFile.path)[.modificationDate] as? Date
        try await Task.sleep(for: .milliseconds(20))
        try await library.saveProgress()
        #expect(try FileManager.default.attributesOfItem(atPath: catalogFile.path)[.modificationDate] as? Date == unchanged)
    }

    @Test func aReadOnlyLibraryKeepsNoProgress() async throws {
        let library = try VideoLibrary(directory: directory)
        let video = try await library.importVideo(from: source(), duration: 100)
        var catalog = try catalogObject()
        catalog["version"] = VideoLibrary.catalogVersion + 1
        try JSONSerialization.data(withJSONObject: catalog).write(to: catalogFile)
        let newer = try VideoLibrary(directory: directory)
        #expect(try await newer.recordPlayback(video.id, at: 50, saving: false) == nil)
        try await newer.saveProgress()
        #expect(await newer.allVideos().first?.position == 0)
        await #expect(throws: LibraryError.newerLibrary) { try await newer.setWatched([video.id], true) }
    }
}
