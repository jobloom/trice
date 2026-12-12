import Foundation
import Testing
@testable import TriceCore

/// Playlists (#9, P2-1): items from any folder in an order of their own, each item in as many
/// playlists as the person likes, kept in the catalog (version 6), and leaving and coming back with
/// their items.
@Suite final class PlaylistTests {
    private let temporary: URL
    private var directory: URL { temporary.appendingPathComponent("Library") }
    private var catalogFile: URL { directory.appendingPathComponent("library.json") }

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    /// Imports a stand-in file as an item called `title`, into `folder`.
    private func add(_ title: String, _ fileExtension: String = "mp4", to library: VideoLibrary,
                     in folder: Folder? = nil) async throws -> Video {
        let source = temporary.appendingPathComponent(title + "." + fileExtension)
        try Data([1, 2, 3, 4]).write(to: source)
        let staged = try await library.stageImport(from: source, folderID: folder?.id)
        return try await library.commitImport(staged, duration: 100)
    }

    // MARK: Making and changing playlists

    @Test func anItemCanBeInSeveralPlaylistsAndStaysInItsFolder() async throws {
        let library = try VideoLibrary(directory: directory)
        let music = try await library.createFolder(named: "Music", kind: .music)
        let song = try await add("Song", "m4a", to: library, in: music)
        let film = try await add("Film", to: library)
        let road = try await library.createPlaylist(named: "  Road trip ", items: [song.id, film.id, song.id, UUID()])
        #expect(road.name == "Road trip", "trimmed")
        #expect(road.items == [song.id, film.id], "only the library's items, each once")
        let evening = try await library.createPlaylist(named: "Evening", items: [song.id])
        #expect(await library.allPlaylists().map(\.name) == ["Evening", "Road trip"], "by name")
        #expect(await library.allVideos().first { $0.id == song.id }?.folderID == music.id, "the song stays in Music")

        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth())
        let playlists = await reopened.allPlaylists()
        #expect(playlists.first { $0.id == road.id }?.items == [song.id, film.id])
        #expect(playlists.first { $0.id == evening.id }?.items == [song.id])
    }

    @Test func playlistNamesAreUniqueIgnoringCase() async throws {
        let library = try VideoLibrary(directory: directory)
        _ = try await library.createPlaylist(named: "Favourites")
        await #expect(throws: LibraryError.duplicatePlaylistName("Favourites")) {
            try await library.createPlaylist(named: "favourites")
        }
        await #expect(throws: LibraryError.emptyPlaylistName) { try await library.createPlaylist(named: "   ") }
        await #expect(throws: LibraryError.playlistNameTooLong) {
            try await library.createPlaylist(named: String(repeating: "x", count: 101))
        }
        // A folder's name is no obstacle: playlists have a section of their own.
        _ = try await library.createFolder(named: "Films", kind: .video)
        let films = try await library.createPlaylist(named: "Films")
        let renamed = try await library.renamePlaylist(films.id, to: "Films to see")
        #expect(renamed.name == "Films to see" && renamed.id == films.id)
        #expect(try await library.renamePlaylist(films.id, to: "FILMS TO SEE").name == "FILMS TO SEE", "its own name doesn't count")
    }

    @Test func itemsAreAddedRemovedAndReordered() async throws {
        let library = try VideoLibrary(directory: directory)
        let a = try await add("A", to: library), b = try await add("B", to: library), c = try await add("C", to: library)
        var playlist = try await library.createPlaylist(named: "Mix", items: [a.id])
        #expect(playlist.adding([b.id, a.id, c.id]) == [a.id, b.id, c.id], "one already there isn't added twice")
        playlist = try await library.setPlaylistItems(playlist.id, playlist.adding([b.id, a.id, c.id]))
        #expect(playlist.moving(fromOffsets: [2], toOffset: 0) == [c.id, a.id, b.id])
        #expect(playlist.moving(fromOffsets: [0, 1], toOffset: 3) == [c.id, a.id, b.id])
        #expect(playlist.moving(fromOffsets: [0], toOffset: 2) == [b.id, a.id, c.id])
        #expect(playlist.shifting([c.id], by: -1) == [a.id, c.id, b.id])
        #expect(playlist.shifting([a.id], by: -1) == [a.id, b.id, c.id], "the first stays first")
        #expect(playlist.shifting([a.id, b.id], by: 1) == [c.id, a.id, b.id])
        #expect(playlist.removing([b.id]) == [a.id, c.id])
        playlist = try await library.setPlaylistItems(playlist.id, [c.id, a.id, c.id, UUID()])
        #expect(playlist.items == [c.id, a.id])
        await #expect(throws: LibraryError.missingPlaylist) { try await library.setPlaylistItems(UUID(), [a.id]) }
    }

    @Test func aDeletedPlaylistComesBackWithItsItems() async throws {
        let library = try VideoLibrary(directory: directory)
        let a = try await add("A", to: library), b = try await add("B", to: library)
        let playlist = try await library.createPlaylist(named: "Mix", items: [b.id, a.id])
        let deleted = try await library.deletePlaylist(playlist.id)
        #expect(await library.allPlaylists().isEmpty)
        #expect(await library.allVideos().count == 2, "its items stay in the library")
        // Meanwhile another playlist took the name, and one item left the library.
        _ = try await library.createPlaylist(named: "Mix")
        try await library.remove(a.id)
        let restored = try await library.restorePlaylist(deleted)
        #expect(restored.id == playlist.id && restored.name == "Mix 2" && restored.items == [b.id])
        #expect(try await library.restorePlaylist(deleted) == restored, "restoring twice changes nothing")
    }

    // MARK: Leaving and coming back with their items

    @Test func aRemovedItemLeavesItsPlaylistsAndUndoPutsItBackInPlace() async throws {
        let library = try VideoLibrary(directory: directory)
        let a = try await add("A", to: library), b = try await add("B", to: library)
        let c = try await add("C", to: library), d = try await add("D", to: library)
        let first = try await library.createPlaylist(named: "First", items: [a.id, b.id, c.id, d.id])
        let second = try await library.createPlaylist(named: "Second", items: [c.id, a.id])
        let removed = try await library.removeKeepingCopies([b.id, c.id])
        var playlists = await library.allPlaylists()
        #expect(playlists.first { $0.id == first.id }?.items == [a.id, d.id])
        #expect(playlists.first { $0.id == second.id }?.items == [a.id])
        #expect(Set(removed.places) == [PlaylistPlace(playlist: first.id, item: b.id, index: 1),
                                        PlaylistPlace(playlist: first.id, item: c.id, index: 2),
                                        PlaylistPlace(playlist: second.id, item: c.id, index: 0)])
        try await library.restore(removed)
        playlists = await library.allPlaylists()
        #expect(playlists.first { $0.id == first.id }?.items == [a.id, b.id, c.id, d.id], "back in their places")
        #expect(playlists.first { $0.id == second.id }?.items == [c.id, a.id])
    }

    @Test func aFolderDeletedWithItsItemsTakesThemOutOfPlaylistsUntilUndo() async throws {
        let library = try VideoLibrary(directory: directory)
        let films = try await library.createFolder(named: "Films", kind: .video)
        let film = try await add("Film", to: library, in: films)
        let clip = try await add("Clip", to: library)
        let playlist = try await library.createPlaylist(named: "Mix", items: [film.id, clip.id])
        let deleted = try await library.deleteFolderKeepingCopies(films.id, deletingItems: true)
        #expect(await library.allPlaylists().first?.items == [clip.id])
        try await library.restore(deleted)
        #expect(await library.allPlaylists().first { $0.id == playlist.id }?.items == [film.id, clip.id])
    }

    @Test func aReimportedCopyKeepsItsPlacesInPlaylists() async throws {
        let library = try VideoLibrary(directory: directory)
        let a = try await add("A", to: library), b = try await add("B", to: library)
        let playlist = try await library.createPlaylist(named: "Mix", items: [a.id, b.id])
        let source = temporary.appendingPathComponent("A again.mp4")
        try Data([5, 6, 7, 8]).write(to: source)
        let staged = try await library.stageImport(from: source)
        let again = try await library.commitImport(staged, duration: 100, replacing: a.id)
        #expect(await library.allPlaylists().first { $0.id == playlist.id }?.items == [again.id, b.id])
    }

    // MARK: Lists

    @Test func aPlaylistListsItsItemsInItsOwnOrderAndItsSearch() async throws {
        let library = try VideoLibrary(directory: directory)
        let a = try await add("Alpha", to: library), b = try await add("Beta", to: library)
        let c = try await add("Gamma", to: library)
        let playlist = try await library.createPlaylist(named: "Mix", items: [c.id, a.id, b.id])
        let videos = await library.allVideos(), playlists = await library.allPlaylists()
        let scope = LibraryScope.playlist(playlist.id)
        #expect(scope.items(videos, folders: [], playlists: playlists, order: .title).map(\.title) == ["Gamma", "Alpha", "Beta"],
                "its own order, whatever the sort")
        #expect(scope.items(videos, folders: [], playlists: playlists, search: "a", order: .title).map(\.title)
                == ["Gamma", "Alpha", "Beta"])
        #expect(scope.items(videos, folders: [], playlists: playlists, search: "et", order: .title).map(\.title) == ["Beta"])
        #expect(scope.contains(b, folders: [], playlists: playlists) && !LibraryScope.playlist(UUID()).contains(b, folders: []))
        #expect(scope.summary(videos, folders: [], playlists: playlists).count == 3)
        #expect(!scope.isSortable && !scope.isSmart && LibraryScope.all.isSortable)
        #expect(LibraryScope(key: scope.key) == scope && scope.key.hasPrefix("playlist:"))
        #expect(LibraryScope(key: "playlist:nonsense") == nil)
    }

    // MARK: The catalog: version 6

    /// A catalog exactly as Trice wrote version 5: keys sorted, two folders, a song with its loudness
    /// and a film with subtitles.
    private static let versionFiveCatalog = """
        {"folders":[\
        {"createdAt":786940000.5,"id":"FC0E574D-1111-4A2B-8C3D-4E5F60718293","kind":"music","name":"Music"},\
        {"createdAt":786940000.5,"id":"71D97670-2222-4B3C-9D4E-5F6071829304","kind":"video","name":"Videos"}],\
        "version":5,"videos":[\
        {"byteCount":36310008,"duration":238.4,"fileName":"0053e217-f090-40c2-bafa-07a8de8e33c1.mp4",\
        "folderID":"71D97670-2222-4B3C-9D4E-5F6071829304","id":"0053E217-F090-40C2-BAFA-07A8DE8E33C1",\
        "importedAt":786942856.5,"lastPlayedAt":818439537.882631,"loudness":-12.5,"position":0,\
        "shownSubtitle":"5D6E7F80-3333-4C5D-8E9F-A0B1C2D3E4F5",\
        "subtitles":[{"addedAt":818439000.25,"id":"5D6E7F80-3333-4C5D-8E9F-A0B1C2D3E4F5","language":"en","name":"Film.en"}],\
        "title":"Watched","watchedAt":818439537.882631},\
        {"byteCount":25426679,"channel":"A channel","duration":219,"fileName":"90814da4-7509-4bfa-91da-8cd5639e6d6d.mp4",\
        "folderID":"FC0E574D-1111-4A2B-8C3D-4E5F60718293","id":"90814DA4-7509-4BFA-91DA-8CD5639E6D6D",\
        "importedAt":787023000,"loudness":-8.25,"position":0,"sourceURL":"https:\\/\\/www.youtube.com\\/watch?v=Fx7_q2Lr9aZ",\
        "title":"A download"}]}
        """

    private func writeCatalog(_ text: String) throws -> Data {
        let media = directory.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for name in ["0053e217-f090-40c2-bafa-07a8de8e33c1.mp4", "90814da4-7509-4bfa-91da-8cd5639e6d6d.mp4"] {
            try Data([1, 2, 3, 4]).write(to: media.appendingPathComponent(name))
        }
        let data = Data(text.utf8)
        try data.write(to: catalogFile)
        return data
    }

    @Test func aVersionFiveCatalogIsUpgradedWithEverythingKept() async throws {
        let original = try writeCatalog(Self.versionFiveCatalog)
        let before = try #require(try JSONSerialization.jsonObject(with: original) as? [String: Any])
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.upgradedFromVersion == 5)
        #expect(!library.health.isReadOnly && !library.health.needsRepair && library.health.preservedCatalog == nil)
        let backup = try #require(library.health.upgradeBackup)
        #expect(backup.lastPathComponent.hasPrefix("library-v5-"))
        #expect(try Data(contentsOf: backup) == original, "the catalog as version 5 left it is kept")
        #expect(await library.allPlaylists().isEmpty)

        let after = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalogFile)) as? [String: Any])
        #expect(after["version"] as? Int == 6)
        #expect((after["playlists"] as? [Any])?.isEmpty == true)
        let entries = { (catalog: [String: Any], key: String) in
            ((catalog[key] as? [[String: Any]]) ?? []).map { NSDictionary(dictionary: $0) }
        }
        #expect(Set(entries(after, "videos")) == Set(entries(before, "videos")), "every field of every item is as it was")
        #expect(Set(entries(after, "folders")) == Set(entries(before, "folders")))
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth(), "the next launch has nothing to upgrade")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("library-v") }.count == 1)
    }

    @Test func aVersionSixCatalogOpensAsItIsAndANewerOneReadOnly() async throws {
        _ = try writeCatalog(Self.versionFiveCatalog.replacingOccurrences(of: "\"version\":5", with: "\"version\":6"))
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.upgradedFromVersion == nil && !library.health.isReadOnly)
        var catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalogFile)) as? [String: Any])
        catalog["version"] = VideoLibrary.catalogVersion + 1
        let newer = try JSONSerialization.data(withJSONObject: catalog)
        try newer.write(to: catalogFile)
        let readOnly = try VideoLibrary(directory: directory)
        #expect(readOnly.health.isReadOnly)
        await #expect(throws: LibraryError.newerLibrary) { try await readOnly.createPlaylist(named: "Mix") }
        #expect(try Data(contentsOf: catalogFile) == newer, "never rewritten")
    }

    @Test func playlistsAreReadLeniently() async throws {
        let film = "0053E217-F090-40C2-BAFA-07A8DE8E33C1", song = "90814DA4-7509-4BFA-91DA-8CD5639E6D6D"
        let first = UUID().uuidString, second = UUID().uuidString, third = UUID().uuidString
        let catalog = Self.versionFiveCatalog
            .replacingOccurrences(of: "\"version\":5,", with: """
                "playlists":[\
                {"createdAt":818000000,"id":"\(first)","items":["\(song)","\(film)","\(song)","\(UUID().uuidString)"],"name":"Mix"},\
                {"createdAt":818000001,"id":"\(second)","items":["\(film)","not an id"],"name":"mix"},\
                {"id":"\(third)","items":[],"name":"   "},\
                {"broken":true},\
                {"createdAt":818000002,"id":"\(first)","items":[],"name":"Same id"}],\
                "version":6,
                """)
        _ = try writeCatalog(catalog)
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.droppedEntries == 0, "no item is lost over a playlist")
        #expect(library.health.droppedPlaylists == 2, "the unreadable one and the second with the same id")
        #expect(library.health.repairedPlaylists == 3)
        #expect(library.health.preservedCatalog != nil, "the catalog as it was is kept before it is written again")
        let playlists = await library.allPlaylists()
        #expect(playlists.first { $0.id.uuidString == first }?.items.map(\.uuidString) == [song, film])
        #expect(playlists.first { $0.id.uuidString == second }?.name == "mix 2", "names stay unique")
        #expect(playlists.first { $0.id.uuidString == second }?.items.map(\.uuidString) == [film])
        #expect(playlists.first { $0.id.uuidString == third }?.name == "Untitled playlist")
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth())
    }
}
