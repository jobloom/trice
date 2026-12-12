import Foundation
import Testing
@testable import TriceCore

/// Trice transfers (#9, P2-12): items packed with what the library knows of them, as a package that
/// AirDrop and Files carry to another device, and read there, file by file, only from inside it.
@Suite final class TransferTests {
    private let temporary: URL

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    private func file(_ name: String, _ text: String = "media bytes") throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func item(_ title: String, _ fileExtension: String, in folder: Folder? = nil, position: Double = 0) -> Video {
        let id = UUID()
        return Video(id: id, title: title, fileName: id.uuidString.lowercased() + "." + fileExtension, duration: 100,
                     byteCount: 11, importedAt: Date(timeIntervalSince1970: 1_000), position: position, lastPlayedAt: nil,
                     folderID: folder?.id)
    }

    @Test func itemsArePackedWithWhatTheLibraryKnowsAndReadBack() throws {
        let songs = Folder(name: "Songs", kind: .music)
        let films = Folder(name: "Films", kind: .video)
        var song = item("Morning: Song/Live", "m4a", in: songs, position: 12)
        song.channel = "Trice Band"
        song.sourceURL = URL(string: "https://www.youtube.com/watch?v=UiTestSong1")
        song.loudness = -9.5
        var film = item("Film", "mp4", in: films, position: 42)
        film.watchedAt = Date(timeIntervalSince1970: 2_000)
        let subtitle = Subtitle(language: "en", name: "Film.en")
        film.subtitles = [subtitle]
        film.shownSubtitle = subtitle.id
        let other = item("Film", "mp4")
        let sources = [
            Transfer.Source(video: song, media: try file("song.m4a", "song"), folder: songs,
                            artwork: try file("song.jpg", "artwork"), subtitles: []),
            Transfer.Source(video: film, media: try file("film.mp4", "film"), folder: films, artwork: nil,
                            subtitles: [(subtitle: subtitle, url: try file("subtitle.mov", "subtitle"))]),
            Transfer.Source(video: other, media: try file("other.mp4", "other"), folder: nil, artwork: nil, subtitles: []),
        ]
        let package = try Transfer.write(sources, named: "My: films", in: temporary)
        #expect(package.lastPathComponent == "My- films.trice" && Transfer.isTransfer(package))
        #expect(try Transfer.write(sources, named: "My: films", in: temporary).lastPathComponent == "My- films 2.trice",
                "a second one of the same name has its own")

        let opened = try Transfer.open(package)
        #expect(opened.items.count == 3 && opened.skipped == 0)
        // Named after the items, each name once, without the characters a file name can't have.
        #expect(opened.items.map(\.media.lastPathComponent) == ["Morning- Song-Live.m4a", "Film.mp4", "Film 2.mp4"])
        #expect(try opened.items.map { try String(contentsOf: $0.media, encoding: .utf8) } == ["song", "film", "other"])

        let sentSong = opened.items[0]
        #expect(sentSong.item.title == "Morning: Song/Live" && sentSong.item.artist == "Trice Band")
        #expect(sentSong.item.source == song.sourceURL && sentSong.item.loudness == -9.5)
        #expect(sentSong.item.folder == Transfer.FolderInfo(name: "Songs", kind: .music))
        #expect(sentSong.item.position == nil, "a song starts from the top: no place is sent")
        #expect(try sentSong.artwork.map { try String(contentsOf: $0, encoding: .utf8) } == "artwork")

        let sentFilm = opened.items[1]
        #expect(sentFilm.item.position == 42 && sentFilm.item.watchedAt == film.watchedAt)
        #expect(sentFilm.item.folder == Transfer.FolderInfo(name: "Films", kind: .video) && sentFilm.artwork == nil)
        #expect(sentFilm.subtitles.map { $0.info } == [Transfer.SubtitleInfo(file: "Subtitles/Film 1.mov", language: "en",
                                                                         name: "Film.en", shown: true)])
        #expect(opened.items[2].item.folder == nil, "Unfiled stays Unfiled")
    }

    @Test func itemsWithoutTheirCopyAreLeftOut() throws {
        let present = item("Here", "mp4")
        let gone = item("Gone", "mp4")
        let sources = [Transfer.Source(video: present, media: try file("here.mp4"), folder: nil, artwork: nil, subtitles: []),
                       Transfer.Source(video: gone, media: temporary.appendingPathComponent("gone.mp4"), folder: nil,
                                       artwork: nil, subtitles: [])]
        let opened = try Transfer.open(try Transfer.write(sources, named: "Two", in: temporary))
        #expect(opened.items.map(\.item.title) == ["Here"])
        #expect(throws: TransferError.nothingToSend) {
            try Transfer.write(Array(sources.suffix(1)), named: "None", in: self.temporary)
        }
    }

    /// A transfer comes from another device: only regular files inside the package are read, and an
    /// item whose media isn't one, or isn't media Trice imports, is left out on its own.
    @Test func onlyFilesInsideThePackageAreRead() throws {
        let package = temporary.appendingPathComponent("Sent.trice")
        let media = package.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for name in ["Good.mp4", "Notes.txt"] { try Data("x".utf8).write(to: media.appendingPathComponent(name)) }
        try FileManager.default.createDirectory(at: media.appendingPathComponent("Folder.mp4"), withIntermediateDirectories: true)
        let outside = try file("Outside.mp4")
        try FileManager.default.createSymbolicLink(at: media.appendingPathComponent("Link.mp4"), withDestinationURL: outside)
        let manifest = """
            {"version": 1, "items": [
              {"media": "Media/Good.mp4", "title": "Good", "subtitles": [], "artwork": "../Outside.mp4"},
              {"media": "../Outside.mp4", "title": "Up", "subtitles": []},
              {"media": "/etc/hosts.mp4", "title": "Absolute", "subtitles": []},
              {"media": "Media/Link.mp4", "title": "Link", "subtitles": []},
              {"media": "Media/Folder.mp4", "title": "Folder", "subtitles": []},
              {"media": "Media/Notes.txt", "title": "Notes", "subtitles": []},
              {"media": "Media/./Good.mp4", "title": "Dot", "subtitles": []},
              {"media": "Media/Good.mp4", "title": "   ", "subtitles": []},
              {"media": "Media/Good.mp4", "subtitles": []}
            ]}
            """
        try Data(manifest.utf8).write(to: package.appendingPathComponent("Contents.json"))
        let opened = try Transfer.open(package)
        #expect(opened.items.map(\.item.title) == ["Good"])
        #expect(opened.items.first?.artwork == nil, "artwork outside the package isn't read")
        #expect(opened.skipped == 8)
    }

    /// Where an item came from is a web page, or nothing: another link a transfer brings is dropped.
    @Test func onlyAWebPageIsKeptAsWhereAnItemCameFrom() throws {
        var web = item("Web", "mp4")
        web.sourceURL = URL(string: "https://www.youtube.com/watch?v=UiTestVideo")
        var other = item("Other", "mp4")
        other.sourceURL = URL(string: "file:///etc/hosts")
        let package = try Transfer.write([
            Transfer.Source(video: web, media: try file("web.mp4"), folder: nil, artwork: nil, subtitles: []),
            Transfer.Source(video: other, media: try file("other.mp4"), folder: nil, artwork: nil, subtitles: []),
        ], named: "Links", in: temporary)
        let opened = try Transfer.open(package)
        #expect(opened.items.map(\.item.source) == [web.sourceURL, nil])
    }

    @Test func aNewerDamagedOrEmptyTransferIsRefused() throws {
        let package = temporary.appendingPathComponent("Sent.trice")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let manifest = package.appendingPathComponent("Contents.json")
        #expect(throws: TransferError.unreadable) { try Transfer.open(package) }
        try Data(#"{"version": 2, "items": []}"#.utf8).write(to: manifest)
        #expect(throws: TransferError.newerVersion) { try Transfer.open(package) }
        try Data("not json".utf8).write(to: manifest)
        #expect(throws: TransferError.unreadable) { try Transfer.open(package) }
        try Data(#"{"version": 1, "items": []}"#.utf8).write(to: manifest)
        #expect(throws: TransferError.nothingToImport) { try Transfer.open(package) }
        #expect(!Transfer.isTransfer(temporary.appendingPathComponent("Film.mp4")))
    }

    /// The subtitles a transfer brings are subtitle movies: each is kept under an id of its own, with
    /// its language and name; a file that is no subtitle movie is left out, and a sound file takes none.
    @Test func subtitleMoviesAreAdoptedUnderIdsOfTheirOwn() async throws {
        let library = try VideoLibrary(directory: temporary.appendingPathComponent("Library"))
        let movie = temporary.appendingPathComponent("Film.mp4")
        try await SampleMedia.files.value.movie.write(to: movie)
        let film = try await library.importVideo(from: movie, duration: 2)
        let cues = try file("cues.vtt", "WEBVTT\n\n00:00.500 --> 00:01.500\nHello there.\n")
        let sent = temporary.appendingPathComponent("Film 1.mov")
        try await SubtitleMovie.write(from: cues, to: sent)
        let junk = try file("Film 2.mov", "not a movie")
        let saved = try await library.adoptSubtitles([(url: sent, language: "en", name: "Film.en", shown: true),
                                                      (url: junk, language: "fr", name: "Film.fr", shown: false)], to: film.id)
        let subtitle = try #require(saved.subtitles.first)
        #expect(saved.subtitles.count == 1 && subtitle.language == "en" && subtitle.name == "Film.en")
        #expect(saved.shownSubtitle == subtitle.id)
        #expect(FileManager.default.fileExists(atPath: library.subtitleURL(for: subtitle).path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.subtitlesDirectory.path)
            == [library.subtitleURL(for: subtitle).lastPathComponent], "no staging file is left")
        #expect(FileManager.default.fileExists(atPath: sent.path), "the transfer's own file stays where it is")

        let song = try await library.importVideo(from: try file("Song.m4a"), duration: 2)
        await #expect(throws: LibraryError.subtitlesNeedAPicture) {
            try await library.adoptSubtitles([(url: sent, language: "en", name: "x", shown: true)], to: song.id)
        }
    }
}
