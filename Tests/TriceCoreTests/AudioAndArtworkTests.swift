import Foundation
import Testing
@testable import TriceCore

/// Sound files, channels and artwork in the library, and the catalog version that holds them.
@Suite final class AudioAndArtworkTests {
    private let temporary: URL
    private var directory: URL { temporary.appendingPathComponent("Library") }
    private var catalogFile: URL { directory.appendingPathComponent("library.json") }
    private var artwork: URL { directory.appendingPathComponent("Artwork") }
    /// The start of a JPEG, which is all the library looks at.
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 0x42, count: 60)

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    private func source(_ name: String, bytes: Data = Data([1, 2, 3, 4])) throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }

    private func artworkContents() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: artwork.path))
    }

    private func catalogObject() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalogFile)) as? [String: Any])
    }

    private func excluded(_ url: URL) throws -> Bool {
        try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
    }

    /// Writes `catalog` as `library.json`, with a four-byte copy for each of `media`.
    private func write(_ catalog: String, media: [String]) throws -> Data {
        let folder = directory.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in media { try Data([1, 2, 3, 4]).write(to: folder.appendingPathComponent(name)) }
        let data = Data(catalog.utf8)
        try data.write(to: catalogFile)
        return data
    }

    // MARK: The upgrade from version 2

    /// A catalog exactly as Trice wrote it with folders, before sound files and channels: version
    /// 2, keys sorted, dates in seconds since 2001.
    private static let versionTwoCatalog = """
        {"folders":[\
        {"createdAt":786000000,"id":"5D6E7F80-91A2-4B3C-8D4E-5F60718293A4","kind":"music","name":"Songs"},\
        {"createdAt":786000001.5,"id":"6E7F8091-A2B3-4C4D-9E5F-60718293A4B5","kind":"video","name":"Films"}],\
        "version":2,"videos":[\
        {"byteCount":4,"duration":212,"fileName":"1a2b3c4d-5e6f-4a1b-9c2d-3e4f5a6b7c8d.mp4",\
        "folderID":"5D6E7F80-91A2-4B3C-8D4E-5F60718293A4","id":"1A2B3C4D-5E6F-4A1B-9C2D-3E4F5A6B7C8D",\
        "importedAt":786200000,"position":0,"sourceURL":"https:\\/\\/www.youtube.com\\/watch?v=Fx7_q2Lr9aZ",\
        "title":"A music video"},\
        {"byteCount":4,"duration":5400.5,"fileName":"0f1e2d3c-4b5a-4978-8a1b-2c3d4e5f6a7b.mp4",\
        "folderID":"6E7F8091-A2B3-4C4D-9E5F-60718293A4B5","id":"0F1E2D3C-4B5A-4978-8A1B-2C3D4E5F6A7B",\
        "importedAt":786000000.25,"lastPlayedAt":786100000,"position":1234.5,"title":"A long film"},\
        {"byteCount":4,"duration":61,"fileName":"2b3c4d5e-6f7a-4b2c-8d3e-4f5a6b7c8d9e.mov",\
        "id":"2B3C4D5E-6F7A-4B2C-8D3E-4F5A6B7C8D9E","importedAt":786300000,"position":12,"title":"Clip"}\
        ]}
        """

    @Test func aVersionTwoCatalogIsUpgradedWithEverythingKeptAndNoNewFolders() async throws {
        let original = try write(Self.versionTwoCatalog, media: ["1a2b3c4d-5e6f-4a1b-9c2d-3e4f5a6b7c8d.mp4",
                                                                  "0f1e2d3c-4b5a-4978-8a1b-2c3d4e5f6a7b.mp4",
                                                                  "2b3c4d5e-6f7a-4b2c-8d3e-4f5a6b7c8d9e.mov"])
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.upgradedFromVersion == 2)
        #expect(library.health.createdFolders.isEmpty)
        #expect(!library.health.isReadOnly && !library.health.catalogWasUnreadable)
        #expect(library.health.droppedEntries == 0 && library.health.repairedEntries == 0)
        #expect(library.health.droppedFolders == 0 && library.health.renamedFolders == 0)
        #expect(library.health.unfiledEntries == 0 && library.health.preservedCatalog == nil)
        let backup = try #require(library.health.upgradeBackup)
        #expect(backup.lastPathComponent.hasPrefix("library-v2-"))
        #expect(try Data(contentsOf: backup) == original)

        // Every folder, and every field of every item, is as it was; nothing has a channel yet.
        let songs = Folder(id: try #require(UUID(uuidString: "5D6E7F80-91A2-4B3C-8D4E-5F60718293A4")), name: "Songs",
                           kind: .music, createdAt: Date(timeIntervalSinceReferenceDate: 786_000_000))
        let films = Folder(id: try #require(UUID(uuidString: "6E7F8091-A2B3-4C4D-9E5F-60718293A4B5")), name: "Films",
                           kind: .video, createdAt: Date(timeIntervalSinceReferenceDate: 786_000_001.5))
        #expect(await library.allFolders() == [films, songs])
        let videos = await library.allVideos()
        #expect(videos.map(\.title) == ["Clip", "A music video", "A long film"])
        let film = try #require(videos.first { $0.title == "A long film" })
        #expect(film.id == UUID(uuidString: "0F1E2D3C-4B5A-4978-8A1B-2C3D4E5F6A7B") && film.folderID == films.id)
        #expect(film.fileName == "0f1e2d3c-4b5a-4978-8a1b-2c3d4e5f6a7b.mp4")
        #expect(film.duration == 5400.5 && film.position == 1234.5 && film.byteCount == 4)
        #expect(film.importedAt == Date(timeIntervalSinceReferenceDate: 786_000_000.25))
        #expect(film.lastPlayedAt == Date(timeIntervalSinceReferenceDate: 786_100_000))
        let musicVideo = try #require(videos.first { $0.title == "A music video" })
        #expect(musicVideo.folderID == songs.id && musicVideo.lastPlayedAt == nil)
        #expect(musicVideo.sourceURL?.absoluteString == "https://www.youtube.com/watch?v=Fx7_q2Lr9aZ")
        let clip = try #require(videos.first { $0.title == "Clip" })
        #expect(clip.folderID == nil && clip.position == 12 && clip.duration == 61)
        #expect(videos.allSatisfy { $0.channel == nil })
        #expect(await library.missingVideoIDs().isEmpty)

        // Written as version 3, which a Trice that knows only version 2 opens read-only.
        let catalog = try catalogObject()
        #expect(catalog["version"] as? Int == 3)
        #expect((catalog["folders"] as? [Any])?.count == 2 && (catalog["videos"] as? [Any])?.count == 3)
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth())
        #expect(await reopened.allVideos() == videos)
        #expect(await reopened.allFolders() == [films, songs])
    }

    @Test func aSoundFileInACatalogFromBeforeFoldersGoesIntoMusic() async throws {
        // No version 1 library can hold a sound file; this one is made up to check the rule.
        _ = try write("""
            {"version":1,"videos":[\
            {"byteCount":4,"duration":212,"fileName":"1a2b3c4d-5e6f-4a1b-9c2d-3e4f5a6b7c8d.m4a",\
            "id":"1A2B3C4D-5E6F-4A1B-9C2D-3E4F5A6B7C8D","importedAt":786200000,"position":0,"title":"A song"},\
            {"byteCount":4,"duration":61,"fileName":"2b3c4d5e-6f7a-4b2c-8d3e-4f5a6b7c8d9e.mov",\
            "id":"2B3C4D5E-6F7A-4B2C-8D3E-4F5A6B7C8D9E","importedAt":786300000,"position":12,"title":"Clip"}\
            ]}
            """, media: ["1a2b3c4d-5e6f-4a1b-9c2d-3e4f5a6b7c8d.m4a", "2b3c4d5e-6f7a-4b2c-8d3e-4f5a6b7c8d9e.mov"])
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.upgradedFromVersion == 1)
        let folders = await library.allFolders()
        #expect(folders.map(\.name) == ["Music", "Videos"] && library.health.createdFolders.count == 2)
        let videos = await library.allVideos()
        #expect(videos.first { $0.title == "A song" }?.folderID == folders.first?.id)
        #expect(videos.first { $0.title == "Clip" }?.folderID == folders.last?.id)
    }

    // MARK: Sound files

    @Test func soundFilesAreImportedAndPlayAsMusicOutsideFolders() async throws {
        let library = try VideoLibrary(directory: directory)
        var imported: [Video] = []
        for name in ["Song.m4a", "Song.MP3", "Song.aac", "Song.wav", "Song.aif", "Song.aiff", "Song.flac"] {
            imported.append(try await library.importVideo(from: source(name), duration: 180))
        }
        #expect(imported.map { ($0.fileName as NSString).pathExtension } == ["m4a", "mp3", "aac", "wav", "aif", "aiff", "flac"])
        #expect(imported.allSatisfy { $0.isAudio && $0.playbackKind(among: []) == .music && $0.title == "Song" })
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth())
        #expect(await reopened.allVideos().count == imported.count)
        #expect(await reopened.missingVideoIDs().isEmpty)

        for name in ["Song.ogg", "Song.opus", "Film.mkv", "Film.webm"] {
            let url = try source(name)
            await #expect(throws: LibraryError.unsupportedFileType) { try await library.stageImport(from: url) }
        }
        #expect(LibraryError.unsupportedFileType.errorDescription
            == "Trice can import MP4, MOV and M4V videos, and M4A, MP3, AAC, WAV, AIFF and FLAC audio files.")

        // A sound file whose entry was lost is found and added back like a video's copy.
        let lost = UUID().uuidString.lowercased() + ".mp3"
        try Data([7, 7]).write(to: directory.appendingPathComponent("Media").appendingPathComponent(lost))
        let again = try VideoLibrary(directory: directory)
        let unlisted = await again.unlistedMedia()
        #expect(unlisted.map(\.lastPathComponent) == [lost])
        let adopted = try await again.adopt(try #require(unlisted.first), duration: 30, title: "Recovered song")
        #expect(adopted.isAudio && adopted.fileName == lost)
    }

    // MARK: Channels

    @Test func aChannelIsKeptTrimmedAndSurvivesReopeningAndReimporting() async throws {
        let library = try VideoLibrary(directory: directory)
        let staged = try await library.stageImport(from: source("output.m4a"), title: "Llamigos", channel: "  Blender \n")
        #expect(staged.channel == "Blender")
        let song = try await library.commitImport(staged, duration: 150)
        #expect(song.channel == "Blender")
        let blank = try await library.stageImport(from: source("Clip.mp4"), channel: "   ")
        #expect(blank.channel == nil)
        library.discard(blank)
        let long = try await library.stageImport(from: source("Clip.mp4"), channel: String(repeating: "x", count: 300))
        #expect(long.channel?.count == 200)
        library.discard(long)
        let imported = try await library.importVideo(from: source("Holiday.mov"), duration: 10)
        #expect(imported.channel == nil)

        let reopened = try VideoLibrary(directory: directory)
        #expect(await reopened.allVideos().first { $0.id == song.id }?.channel == "Blender")
        // A re-import keeps the channel of the item it replaces.
        try FileManager.default.removeItem(at: reopened.mediaURL(for: song))
        let again = try await reopened.stageImport(from: source("copy.m4a"))
        let replaced = try await reopened.commitImport(again, duration: 150, replacing: song.id)
        #expect(replaced.channel == "Blender" && replaced.title == "Llamigos")

        // A channel of nothing but spaces in the catalog is dropped as a repair.
        var catalog = try catalogObject()
        var entries = try #require(catalog["videos"] as? [[String: Any]])
        for index in entries.indices where entries[index]["title"] as? String == "Holiday" { entries[index]["channel"] = "  " }
        catalog["videos"] = entries
        try JSONSerialization.data(withJSONObject: catalog).write(to: catalogFile)
        let repaired = try VideoLibrary(directory: directory)
        #expect(repaired.health.repairedEntries == 1)
        #expect(await repaired.allVideos().first { $0.id == imported.id }?.channel == nil)
        #expect(await repaired.allVideos().first { $0.id == replaced.id }?.channel == "Blender")
    }

    // MARK: Artwork

    @Test func artworkIsCommittedWithItsItemAndKeptOutOfBackups() async throws {
        let library = try VideoLibrary(directory: directory)
        let thumbnail = try source("thumbnail.jpg", bytes: jpeg)
        let staged = try await library.stageImport(from: source("output.m4a"), title: "Song", artwork: thumbnail)
        #expect(staged.hasArtwork)
        #expect(try artworkContents() == [".importing-" + staged.id.uuidString.lowercased() + ".jpg"])
        let song = try await library.commitImport(staged, duration: 150)
        let picture = try #require(library.artworkURL(for: song))
        #expect(picture.lastPathComponent == song.id.uuidString.lowercased() + ".jpg")
        #expect(picture.deletingLastPathComponent().standardizedFileURL == library.artworkDirectory.standardizedFileURL)
        #expect(try Data(contentsOf: picture) == jpeg)
        #expect(try artworkContents() == [picture.lastPathComponent])
        #expect(try Data(contentsOf: thumbnail) == jpeg, "the original stays where it was")
        #expect(try excluded(artwork) && excluded(picture))
        #expect(try !excluded(catalogFile))

        // Anything that isn't a JPEG of up to 5 MB is left out, and the import goes on without it.
        let notAPicture = try source("notes.jpg", bytes: Data("not a picture".utf8))
        let tooLarge = try source("huge.jpg", bytes: jpeg + Data(count: VideoLibrary.maximumArtworkBytes))
        for bad in [notAPicture, tooLarge, temporary.appendingPathComponent("absent.jpg")] {
            let plain = try await library.stageImport(from: source("Clip.mp4"), artwork: bad)
            #expect(!plain.hasArtwork, "\(bad.lastPathComponent)")
            let clip = try await library.commitImport(plain, duration: 10)
            #expect(library.artworkURL(for: clip) == nil)
        }
        // A staged import that is discarded leaves no artwork behind.
        let discarded = try await library.stageImport(from: source("Other.m4a"), artwork: thumbnail)
        library.discard(discarded)
        #expect(try artworkContents() == [picture.lastPathComponent])

        // A restore or a move can drop the backup flag; the next launch puts it back.
        for url in [artwork, picture] {
            var unflagged = URL(fileURLWithPath: url.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = false
            try unflagged.setResourceValues(values)
        }
        #expect(try !excluded(picture))
        _ = try VideoLibrary(directory: directory)
        #expect(try excluded(artwork) && excluded(picture))
    }

    @Test func removingAnItemOrDeletingItsFolderWithItDeletesItsArtwork() async throws {
        let library = try VideoLibrary(directory: directory)
        let music = try await library.createFolder(named: "Music", kind: .music)
        let thumbnail = try source("thumbnail.jpg", bytes: jpeg)
        func download(_ name: String, into folder: UUID?) async throws -> Video {
            let staged = try await library.stageImport(from: source(name), artwork: thumbnail, folderID: folder)
            return try await library.commitImport(staged, duration: 100)
        }
        let loose = try await download("Loose.m4a", into: nil)
        let kept = try await download("Kept.m4a", into: music.id)
        let gone = try await download("Gone.m4a", into: music.id)
        try await library.remove(loose.id)
        #expect(library.artworkURL(for: loose) == nil)
        // Deleting a folder but keeping its items keeps their artwork.
        try await library.deleteFolder(music.id, deletingItems: false)
        #expect(library.artworkURL(for: kept) != nil && library.artworkURL(for: gone) != nil)
        let films = try await library.createFolder(named: "Films", kind: .video)
        try await library.move([gone.id], to: films.id)
        try await library.deleteFolder(films.id, deletingItems: true)
        #expect(library.artworkURL(for: gone) == nil)
        #expect(try artworkContents() == [kept.id.uuidString.lowercased() + ".jpg"])

        // A removal that can't be written keeps the artwork.
        try FileManager.default.removeItem(at: catalogFile)
        try FileManager.default.createDirectory(at: catalogFile, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await library.remove(kept.id) }
        #expect(library.artworkURL(for: kept) != nil)
    }

    @Test func aReimportKeepsTheArtworkOfTheItemItReplacesUnlessItBringsItsOwn() async throws {
        let library = try VideoLibrary(directory: directory)
        let first = try source("first.jpg", bytes: jpeg)
        let second = try source("second.jpg", bytes: jpeg + Data([1]))
        let song = try await library.commitImport(try await library.stageImport(from: source("Song.m4a"), artwork: first),
                                                  duration: 100)
        try FileManager.default.removeItem(at: library.mediaURL(for: song))
        let again = try await library.stageImport(from: source("Song again.m4a"))
        let replaced = try await library.commitImport(again, duration: 100, replacing: song.id)
        #expect(try Data(contentsOf: #require(library.artworkURL(for: replaced))) == jpeg)
        #expect(library.artworkURL(for: song) == nil)
        let newer = try await library.stageImport(from: source("Song v2.m4a"), artwork: second)
        let swapped = try await library.commitImport(newer, duration: 100, replacing: replaced.id)
        #expect(try Data(contentsOf: #require(library.artworkURL(for: swapped))) == jpeg + Data([1]))
        #expect(try artworkContents() == [swapped.id.uuidString.lowercased() + ".jpg"])
    }

    @Test func launchCompletesArtworkAndSweepsOnlyWhatNothingNeeds() async throws {
        let library = try VideoLibrary(directory: directory)
        let thumbnail = try source("thumbnail.jpg", bytes: jpeg)
        let song = try await library.commitImport(try await library.stageImport(from: source("Song.m4a"), artwork: thumbnail),
                                                  duration: 100)
        let name = song.id.uuidString.lowercased() + ".jpg"
        // As if Trice quit between the commit and the artwork's rename.
        try FileManager.default.moveItem(at: artwork.appendingPathComponent(name),
                                         to: artwork.appendingPathComponent(".importing-" + name))
        let uncommitted = ".importing-" + UUID().uuidString.lowercased() + ".jpg"   // staged, never committed
        let orphan = UUID().uuidString.lowercased() + ".jpg"                         // its item was removed
        let recoverable = UUID()                                                      // its entry was lost, not its copy
        let foreign = [UUID().uuidString + ".jpg", UUID().uuidString.lowercased() + ".png", "notes.txt", ".DS_Store"]
        for file in [uncommitted, orphan, recoverable.uuidString.lowercased() + ".jpg"] + foreign {
            try jpeg.write(to: artwork.appendingPathComponent(file))
        }
        try Data([1]).write(to: directory.appendingPathComponent("Media")
            .appendingPathComponent(recoverable.uuidString.lowercased() + ".mp3"))

        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.artworkURL(for: song) != nil)
        #expect(try artworkContents() == Set([name, recoverable.uuidString.lowercased() + ".jpg"] + foreign))
        // The copy whose entry was lost comes back with its artwork.
        let unlisted = try #require(await reopened.unlistedMedia().first)
        let adopted = try await reopened.adopt(unlisted, duration: 30, title: "Recovered song")
        #expect(adopted.id == recoverable && reopened.artworkURL(for: adopted) != nil)
    }

    @Test func nothingInArtworkIsDeletedWhileTheCatalogIsNewerOrUnreadable() async throws {
        let library = try VideoLibrary(directory: directory)
        _ = try await library.importVideo(from: source("Clip.mp4"), duration: 10)
        let orphan = UUID().uuidString.lowercased() + ".jpg"
        try jpeg.write(to: artwork.appendingPathComponent(orphan))
        var catalog = try catalogObject()
        catalog["version"] = VideoLibrary.catalogVersion + 1
        try JSONSerialization.data(withJSONObject: catalog).write(to: catalogFile)
        #expect(try VideoLibrary(directory: directory).health.isReadOnly)
        #expect(try artworkContents() == [orphan])
        try Data("broken".utf8).write(to: catalogFile)
        #expect(try VideoLibrary(directory: directory).health.catalogWasUnreadable)
        #expect(try artworkContents() == [orphan])
        // The next launch sweeps against the rebuilt catalog.
        _ = try VideoLibrary(directory: directory)
        #expect(try artworkContents().isEmpty)
    }
}
