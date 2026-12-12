import Foundation
import Testing
@testable import TriceCore

/// Folders: the rules for their names, moving items between them, deleting them, and the upgrade
/// of a catalog saved before folders existed.
@Suite final class FolderTests {
    private let temporary: URL
    private var directory: URL { temporary.appendingPathComponent("Library") }
    private var catalogFile: URL { directory.appendingPathComponent("library.json") }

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

    private func mediaContents() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Media").path))
    }

    private func catalogObject() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalogFile)) as? [String: Any])
    }

    // MARK: The upgrade from version 1

    /// A catalog exactly as Trice wrote it before folders: version 1, keys sorted, dates in seconds
    /// since 2001, and no `sourceURL` or `lastPlayedAt` for an item that has none.
    private static let versionOneCatalog = """
        {"version":1,"videos":[\
        {"byteCount":4,"duration":5400.5,"fileName":"0f1e2d3c-4b5a-4978-8a1b-2c3d4e5f6a7b.mp4",\
        "id":"0F1E2D3C-4B5A-4978-8A1B-2C3D4E5F6A7B","importedAt":786000000.25,"lastPlayedAt":786100000,\
        "position":1234.5,"title":"A long film"},\
        {"byteCount":4,"duration":212,"fileName":"1a2b3c4d-5e6f-4a1b-9c2d-3e4f5a6b7c8d.mp4",\
        "id":"1A2B3C4D-5E6F-4A1B-9C2D-3E4F5A6B7C8D","importedAt":786200000,"position":0,\
        "sourceURL":"https:\\/\\/www.youtube.com\\/watch?v=Fx7_q2Lr9aZ","title":"A music video"},\
        {"byteCount":4,"duration":61,"fileName":"2b3c4d5e-6f7a-4b2c-8d3e-4f5a6b7c8d9e.mov",\
        "id":"2B3C4D5E-6F7A-4B2C-8D3E-4F5A6B7C8D9E","importedAt":786300000,"position":12,"title":"Clip"}\
        ]}
        """

    private func writeVersionOne(_ text: String = FolderTests.versionOneCatalog) throws -> Data {
        let media = directory.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for name in ["0f1e2d3c-4b5a-4978-8a1b-2c3d4e5f6a7b.mp4", "1a2b3c4d-5e6f-4a1b-9c2d-3e4f5a6b7c8d.mp4",
                     "2b3c4d5e-6f7a-4b2c-8d3e-4f5a6b7c8d9e.mov"] {
            try Data([1, 2, 3, 4]).write(to: media.appendingPathComponent(name))
        }
        let data = Data(text.utf8)
        try data.write(to: catalogFile)
        return data
    }

    @Test func aVersionOneCatalogIsFiledIntoVideosNextToAnEmptyMusicFolderWithACopyKept() async throws {
        let original = try writeVersionOne()
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.upgradedFromVersion == 1)
        #expect(!library.health.isReadOnly && !library.health.catalogWasUnreadable)
        #expect(library.health.droppedEntries == 0 && library.health.repairedEntries == 0)
        #expect(library.health.unfiledEntries == 0 && library.health.preservedCatalog == nil)
        let backup = try #require(library.health.upgradeBackup)
        #expect(backup.lastPathComponent.hasPrefix("library-v1-"))
        #expect(try Data(contentsOf: backup) == original)

        // Nothing is lost: every field of every item is as it was, and each item is in Videos,
        // next to an empty Music folder.
        let folders = await library.allFolders()
        #expect(folders.map(\.name) == ["Music", "Videos"] && folders.map(\.kind) == [.music, .video])
        let created: Set<UUID> = Set(library.health.createdFolders.map(\.id))
        #expect(created == Set(folders.map(\.id)))
        let videosFolder = try #require(folders.last)
        let videos = await library.allVideos()
        #expect(videos.count == 3)
        let film = try #require(videos.first { $0.title == "A long film" })
        #expect(film.id == UUID(uuidString: "0F1E2D3C-4B5A-4978-8A1B-2C3D4E5F6A7B"))
        #expect(film.fileName == "0f1e2d3c-4b5a-4978-8a1b-2c3d4e5f6a7b.mp4")
        #expect(film.duration == 5400.5 && film.position == 1234.5 && film.byteCount == 4)
        #expect(film.importedAt == Date(timeIntervalSinceReferenceDate: 786_000_000.25))
        #expect(film.lastPlayedAt == Date(timeIntervalSinceReferenceDate: 786_100_000))
        #expect(film.sourceURL == nil)
        let music = try #require(videos.first { $0.title == "A music video" })
        #expect(music.sourceURL?.absoluteString == "https://www.youtube.com/watch?v=Fx7_q2Lr9aZ")
        #expect(music.lastPlayedAt == nil && music.position == 0)
        #expect(videos.allSatisfy { $0.folderID == videosFolder.id })
        #expect(await library.missingVideoIDs().isEmpty)

        // The catalog is now the current version, which an older Trice opens read-only.
        let catalog = try catalogObject()
        #expect(catalog["version"] as? Int == VideoLibrary.catalogVersion)
        #expect((catalog["folders"] as? [Any])?.count == 2)
        #expect((catalog["videos"] as? [Any])?.count == 3)

        // The next launch has nothing to upgrade and makes no second pair of folders.
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth())
        #expect(await reopened.allVideos() == videos)
        #expect(await reopened.allFolders() == folders)
        // Folders work on the upgraded library: the music video moves to Music.
        let musicFolder = try #require(folders.first)
        try await reopened.move([music.id], to: musicFolder.id)
        let inMusic = await reopened.allVideos().filter { $0.folderID == musicFolder.id }
        #expect(inMusic.map(\.id) == [music.id])
    }

    @Test func aLibraryWhoseFoldersWereAllDeletedGetsNoNewOnes() async throws {
        _ = try writeVersionOne()
        let library = try VideoLibrary(directory: directory)
        for folder in await library.allFolders() { try await library.deleteFolder(folder.id, deletingItems: false) }
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth())
        #expect(await reopened.allFolders().isEmpty)
        #expect(await reopened.allVideos().allSatisfy { $0.folderID == nil })
    }

    @Test func aNewLibraryStartsWithoutFolders() async throws {
        let library = try VideoLibrary(directory: directory)
        #expect(library.health == LibraryHealth())
        #expect(await library.allFolders().isEmpty)
        _ = try await library.importVideo(from: source("Clip.mp4"), duration: 10)
        #expect(try VideoLibrary(directory: directory).health == LibraryHealth())
        #expect(try await VideoLibrary(directory: directory).allFolders().isEmpty)
    }

    @Test func aDamagedVersionOneEntryIsDroppedAndTheRestUpgraded() async throws {
        // The third entry lost its duration; the second has an empty title.
        let damaged = Self.versionOneCatalog
            .replacingOccurrences(of: "\"duration\":61,", with: "")
            .replacingOccurrences(of: "\"title\":\"A music video\"", with: "\"title\":\"  \"")
        let original = try writeVersionOne(damaged)
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.upgradedFromVersion == 1)
        #expect(library.health.droppedEntries == 1 && library.health.repairedEntries == 1)
        let preserved = try #require(library.health.preservedCatalog)
        #expect(library.health.upgradeBackup == preserved)
        #expect(try Data(contentsOf: preserved) == original)
        let videos = await library.allVideos()
        #expect(Set(videos.map(\.title)) == ["A long film", "Untitled video"])
        let videosFolder = try #require(await library.allFolders().first { $0.name == "Videos" })
        #expect(videos.allSatisfy { $0.folderID == videosFolder.id })
        // The dropped entry's copy stays and can be added back.
        let unlisted = await library.unlistedMedia()
        #expect(unlisted.map(\.lastPathComponent) == ["2b3c4d5e-6f7a-4b2c-8d3e-4f5a6b7c8d9e.mov"])
        #expect(try catalogObject()["version"] as? Int == VideoLibrary.catalogVersion)
    }

    @Test func aVersionTwoCatalogWithDamagedFoldersKeepsEveryItem() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let music = try await library.createFolder(named: "Music", kind: .music)
        let film = try await library.importVideo(from: source("Film.mp4"), duration: 100, into: films.id)
        let song = try await library.importVideo(from: source("Song.mp4"), duration: 100, into: music.id)
        var catalog = try catalogObject()
        var folders = try #require(catalog["folders"] as? [[String: Any]])
        folders[1]["kind"] = "podcasts"                                       // unknown kind: dropped
        folders.append(["id": UUID().uuidString, "name": "Films", "kind": "video", "createdAt": 0])  // a second "Films"
        folders.append(["id": UUID().uuidString, "name": "  ", "kind": "music", "createdAt": 0])    // no name
        folders.append(["id": UUID().uuidString, "name": "unfiled", "kind": "video", "createdAt": 0]) // reserved
        folders.append(folders[0])                                            // the same folder twice
        catalog["folders"] = folders
        let damaged = try JSONSerialization.data(withJSONObject: catalog)
        try damaged.write(to: catalogFile)

        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health.droppedFolders == 2)
        #expect(reopened.health.renamedFolders == 3)
        #expect(reopened.health.unfiledEntries == 1)
        #expect(reopened.health.droppedEntries == 0 && reopened.health.upgradedFromVersion == nil)
        #expect(try Data(contentsOf: #require(reopened.health.preservedCatalog)) == damaged)
        let names = await reopened.allFolders().map(\.name)
        #expect(names == ["Films", "Films 2", "unfiled 2", "Untitled folder"])
        let videos = await reopened.allVideos()
        #expect(videos.first { $0.id == film.id }?.folderID == films.id)
        #expect(videos.first { $0.id == song.id }?.folderID == nil, "its folder was dropped")
        #expect(try VideoLibrary(directory: directory).health == LibraryHealth())
    }

    @Test func aFolderListThatCantBeReadLeavesTheItemsUnfiled() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let film = try await library.importVideo(from: source("Film.mp4"), duration: 100, into: films.id)
        var catalog = try catalogObject()
        catalog["folders"] = "not a list"
        try JSONSerialization.data(withJSONObject: catalog).write(to: catalogFile)
        let reopened = try VideoLibrary(directory: directory)
        #expect(!reopened.health.catalogWasUnreadable)
        #expect(reopened.health.droppedFolders == 1 && reopened.health.unfiledEntries == 1)
        let videos = await reopened.allVideos()
        #expect(videos.map(\.id) == [film.id] && videos[0].folderID == nil && videos[0].title == "Film")
    }

    @Test func aNewerCatalogShowsItsFoldersButChangesNothing() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let film = try await library.importVideo(from: source("Film.mp4"), duration: 100, into: films.id)
        var catalog = try catalogObject()
        catalog["version"] = VideoLibrary.catalogVersion + 1
        let newer = try JSONSerialization.data(withJSONObject: catalog)
        try newer.write(to: catalogFile)

        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health.isReadOnly)
        #expect(await reopened.allFolders() == [films])
        #expect(await reopened.allVideos().first?.folderID == films.id)
        await #expect(throws: LibraryError.newerLibrary) { try await reopened.createFolder(named: "Music", kind: .music) }
        await #expect(throws: LibraryError.newerLibrary) {
            try await reopened.updateFolder(films.id, name: "Movies", kind: .video)
        }
        await #expect(throws: LibraryError.newerLibrary) { try await reopened.deleteFolder(films.id, deletingItems: false) }
        await #expect(throws: LibraryError.newerLibrary) { try await reopened.move([film.id], to: nil) }
        await #expect(throws: LibraryError.newerLibrary) { try await reopened.remove([film.id]) }
        #expect(try Data(contentsOf: catalogFile) == newer)
    }

    // MARK: Names

    @Test func folderNamesAreTrimmedUniqueAndExplained() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "  Films \n", kind: .video)
        #expect(films.name == "Films" && films.kind == .video)
        await #expect(throws: LibraryError.emptyFolderName) { try await library.createFolder(named: " \t ", kind: .music) }
        await #expect(throws: LibraryError.folderNameTooLong) {
            try await library.createFolder(named: String(repeating: "a", count: 101), kind: .music)
        }
        let longest = try await library.createFolder(named: String(repeating: "b", count: 100), kind: .music)
        #expect(longest.name.count == 100)
        await #expect(throws: LibraryError.duplicateFolderName("Films")) {
            try await library.createFolder(named: "FILMS", kind: .music)
        }
        await #expect(throws: LibraryError.reservedFolderName("Unfiled")) {
            try await library.createFolder(named: "unfiled", kind: .video)
        }
        await #expect(throws: LibraryError.reservedFolderName("All")) { try await library.createFolder(named: "all", kind: .video) }
        await #expect(throws: LibraryError.reservedFolderName("Continue Watching")) {
            try await library.createFolder(named: "Continue watching", kind: .video)
        }

        let music = try await library.createFolder(named: "Music", kind: .music)
        // Renaming may change only the case of the folder's own name, and can change its kind.
        let renamed = try await library.updateFolder(films.id, name: "films ", kind: .music)
        #expect(renamed.name == "films" && renamed.kind == .music && renamed.createdAt == films.createdAt)
        await #expect(throws: LibraryError.duplicateFolderName("Music")) {
            try await library.updateFolder(films.id, name: "music", kind: .video)
        }
        await #expect(throws: LibraryError.missingFolder) { try await library.updateFolder(UUID(), name: "X", kind: .video) }
        #expect(LibraryError.duplicateFolderName("Music").errorDescription
            == "There's already a folder named “Music”. Choose another name.")

        // Folders are listed by name, as Finder sorts names, and are kept.
        _ = try await library.createFolder(named: "Album 10", kind: .music)
        _ = try await library.createFolder(named: "Album 9", kind: .music)
        let reopened = try VideoLibrary(directory: directory)
        #expect(await reopened.allFolders().map(\.name) == ["Album 9", "Album 10", longest.name, "films", "Music"])
        #expect(await reopened.allFolders().first { $0.id == music.id } == music)
    }

    // MARK: Moving and deleting

    @Test func itemsMoveToAFolderAndBackToUnfiledTogetherOrNotAtAll() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let one = try await library.importVideo(from: source("One.mp4"), duration: 10)
        let two = try await library.importVideo(from: source("Two.mp4"), duration: 10)
        let three = try await library.importVideo(from: source("Three.mp4"), duration: 10)
        try await library.move([one.id, two.id], to: films.id)
        func folders() async -> [UUID: UUID?] {
            Dictionary(uniqueKeysWithValues: await library.allVideos().map { ($0.id, $0.folderID) })
        }
        #expect(await folders() == [one.id: films.id, two.id: films.id, three.id: nil])
        await #expect(throws: LibraryError.missingFolder) { try await library.move([three.id], to: UUID()) }
        await #expect(throws: LibraryError.missingVideo) { try await library.move([three.id, UUID()], to: films.id) }
        #expect(await folders() == [one.id: films.id, two.id: films.id, three.id: nil])
        try await library.move([two.id], to: nil)
        #expect(await folders() == [one.id: films.id, two.id: nil, three.id: nil])
        let reopened = try VideoLibrary(directory: directory)
        #expect(Dictionary(uniqueKeysWithValues: await reopened.allVideos().map { ($0.id, $0.folderID) })
            == [one.id: films.id, two.id: nil, three.id: nil])
    }

    @Test func deletingAFolderKeepsItsItemsUnfiledByDefault() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let music = try await library.createFolder(named: "Music", kind: .music)
        let film = try await library.importVideo(from: source("Film.mp4"), duration: 10, into: films.id)
        let song = try await library.importVideo(from: source("Song.mp4"), duration: 10, into: music.id)
        try await library.deleteFolder(films.id, deletingItems: false)
        #expect(await library.allFolders() == [music])
        let videos = await library.allVideos()
        #expect(videos.count == 2)
        #expect(videos.first { $0.id == film.id }?.folderID == nil)
        #expect(videos.first { $0.id == song.id }?.folderID == music.id)
        #expect(try mediaContents() == [film.fileName, song.fileName])
        await #expect(throws: LibraryError.missingFolder) { try await library.deleteFolder(films.id, deletingItems: false) }
    }

    @Test func deletingAFolderWithItsItemsRemovesTheirCopiesOnly() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let originalA = try source("A.mp4")
        let originalB = try source("B.mp4")
        _ = try await library.importVideo(from: originalA, duration: 10, into: films.id)
        _ = try await library.importVideo(from: originalB, duration: 10, into: films.id)
        let kept = try await library.importVideo(from: source("Kept.mp4"), duration: 10)
        try await library.deleteFolder(films.id, deletingItems: true)
        #expect(await library.allFolders().isEmpty)
        #expect(await library.allVideos() == [kept])
        #expect(try mediaContents() == [kept.fileName])
        #expect(FileManager.default.fileExists(atPath: originalA.path))
        #expect(FileManager.default.fileExists(atPath: originalB.path))
        #expect(try await VideoLibrary(directory: directory).allVideos() == [kept])
    }

    @Test func aFailedFolderDeleteLeavesEverythingAsItWas() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let film = try await library.importVideo(from: source("Film.mp4"), duration: 10, into: films.id)
        // The catalog can't be written: a folder stands where library.json goes.
        try FileManager.default.removeItem(at: catalogFile)
        try FileManager.default.createDirectory(at: catalogFile, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await library.deleteFolder(films.id, deletingItems: true) }
        #expect(await library.allFolders() == [films])
        #expect(await library.allVideos() == [film])
        #expect(try mediaContents() == [film.fileName])
    }

    @Test func severalItemsAreRemovedInOneCommit() async throws {
        let library = try VideoLibrary(directory: directory)
        let one = try await library.importVideo(from: source("One.mp4"), duration: 10)
        let two = try await library.importVideo(from: source("Two.mp4"), duration: 10)
        let three = try await library.importVideo(from: source("Three.mp4"), duration: 10)
        await #expect(throws: LibraryError.missingVideo) { try await library.remove([one.id, UUID()]) }
        #expect(await library.allVideos().count == 3)
        try await library.remove([one.id, two.id])
        #expect(await library.allVideos() == [three])
        #expect(try mediaContents() == [three.fileName])
    }

    // MARK: Importing into a folder

    @Test func importsGoIntoTheirFolderOrUnfiledIfItWasDeletedMeanwhile() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let music = try await library.createFolder(named: "Music", kind: .music)
        let film = try await library.importVideo(from: source("Film.mp4"), duration: 10, into: films.id)
        #expect(film.folderID == films.id)

        // A long copy runs while its folder is deleted: the item lands in Unfiled, not lost.
        let staged = try await library.stageImport(from: source("Song.mp4"), folderID: music.id)
        #expect(staged.folderID == music.id)
        try await library.deleteFolder(music.id, deletingItems: false)
        let song = try await library.commitImport(staged, duration: 10)
        #expect(song.folderID == nil)

        // A re-imported copy stays in the folder of the video it replaces.
        try FileManager.default.removeItem(at: library.mediaURL(for: film))
        let again = try await library.stageImport(from: source("Film again.mp4"))
        let replacement = try await library.commitImport(again, duration: 10, replacing: film.id)
        #expect(replacement.folderID == films.id && replacement.title == "Film")
    }

    // MARK: Lists

    private func video(_ title: String, added: TimeInterval, played: TimeInterval? = nil, position: Double = 0,
                       folder: UUID? = nil) -> Video {
        let id = UUID()
        return Video(id: id, title: title, fileName: id.uuidString.lowercased() + ".mp4", duration: 100, byteCount: 1,
                     importedAt: Date(timeIntervalSince1970: added), position: position,
                     lastPlayedAt: played.map(Date.init(timeIntervalSince1970:)), folderID: folder)
    }

    @Test func eachScopeListsItsOwnItems() {
        let films = Folder(name: "Films", kind: .video)
        let music = Folder(name: "Music", kind: .music)
        let film = video("Film", added: 1, position: 30, folder: films.id)
        let song = video("Song", added: 2, position: 30, folder: music.id)
        let loose = video("Loose clip", added: 3, position: 10)
        let fresh = video("Fresh", added: 4)
        let all = [film, song, loose, fresh]
        func ids(_ scope: LibraryScope, _ search: String = "") -> [UUID] {
            scope.items(all, folders: [films, music], search: search, order: .newestFirst).map(\.id)
        }
        #expect(ids(.all) == [fresh.id, loose.id, song.id, film.id])
        #expect(ids(.unfiled) == [fresh.id, loose.id])
        #expect(ids(.folder(films.id)) == [film.id])
        #expect(ids(.folder(music.id)) == [song.id])
        // Started and not finished, and not music.
        #expect(ids(.continueWatching) == [loose.id, film.id])
        #expect(ids(.all, " clip ") == [loose.id])
        #expect(ids(.folder(UUID())).isEmpty)
        #expect(LibraryScope.folder(films.id).folderID == films.id && LibraryScope.unfiled.folderID == nil)
    }

    @Test func listsSortByDateAddedTitleOrLastPlayed() {
        let a = video("b clip 10", added: 1, played: 50)
        let b = video("B clip 9", added: 3)
        let c = video("a clip", added: 2, played: 70)
        let d = video("Same", added: 2)
        let all = [a, b, c, d]
        let sameDay = [c.id, d.id].sorted { $0.uuidString < $1.uuidString }
        #expect(ItemOrder.newestFirst.sorted(all).map(\.id) == [b.id] + sameDay + [a.id])
        // Items added at the same moment keep one fixed order in both directions.
        #expect(ItemOrder.oldestFirst.sorted(all).map(\.id) == [a.id] + sameDay + [b.id])
        // Numbers in titles sort as numbers, so a series plays 1, 2, … 9, 10.
        #expect(ItemOrder.title.sorted(all).map(\.title) == ["a clip", "B clip 9", "b clip 10", "Same"])
        // Played most recently first, then the rest newest first.
        #expect(ItemOrder.lastPlayed.sorted(all).first?.id == c.id)
        #expect(ItemOrder.lastPlayed.sorted(all)[1].id == a.id)
        #expect(ItemOrder.lastPlayed.sorted(all)[2].id == b.id)
        #expect(ItemOrder.lastPlayed.sorted(all) == ItemOrder.lastPlayed.sorted(all.reversed()))
    }

    @Test func aDragCarriesTheWholeSelectionAndIsToldApartFromFiles() throws {
        let ids = [UUID(), UUID(), UUID()]
        let url = ItemDrag.url(for: ids)
        #expect(url.scheme == "trice-items")
        #expect(ItemDrag.ids(in: url) == ids)
        #expect(ItemDrag.ids(in: URL(fileURLWithPath: "/tmp/Film.mp4")) == nil)
        #expect(ItemDrag.ids(in: URL(string: "https://www.youtube.com/watch?v=Fx7_q2Lr9aZ")!) == nil)
        #expect(ItemDrag.ids(in: URL(string: "trice-items:")!) == nil)
        #expect(ItemDrag.ids(in: URL(string: "trice-items:\(ids[0].uuidString),nope")!) == nil)
    }

    @Test func eachListKeepsItsOwnOrder() throws {
        let suite = "trice.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let videos = Folder(name: "Series", kind: .video)
        let songs = Folder(name: "Songs", kind: .music)
        let folders = [videos, songs]
        let films = LibraryScope.folder(videos.id)
        // Until a list's order is chosen: Video folders by title, Music folders oldest first.
        #expect(ItemOrder.saved(for: films, among: folders, in: defaults) == .title)
        #expect(ItemOrder.saved(for: .folder(songs.id), among: folders, in: defaults) == .oldestFirst)
        #expect(ItemOrder.saved(for: .all, among: folders, in: defaults) == .newestFirst)
        #expect(ItemOrder.saved(for: .unfiled, among: folders, in: defaults) == .newestFirst)
        #expect(ItemOrder.saved(for: .continueWatching, among: folders, in: defaults) == .lastPlayed)
        ItemOrder.lastPlayed.save(for: films, in: defaults)
        #expect(ItemOrder.saved(for: films, among: folders, in: defaults) == .lastPlayed)
        #expect(ItemOrder.saved(for: .folder(songs.id), among: folders, in: defaults) == .oldestFirst)
        for scope in [LibraryScope.all, .continueWatching, .unfiled, films] {
            #expect(LibraryScope(key: scope.key) == scope)
        }
        #expect(LibraryScope(key: "folder:nope") == nil && LibraryScope(key: "") == nil)
    }
}
