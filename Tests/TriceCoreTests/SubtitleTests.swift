import AVFoundation
import Foundation
import Testing
@testable import TriceCore

/// A video's own subtitles: SRT and WebVTT files read whatever their encoding and shape, their
/// language from their name or their text, and kept in the library as subtitle movies that go
/// with their video, come back with Undo and lay over it for the player's subtitle menu.
@Suite final class SubtitleTests {
    private let temporary: URL
    private var directory: URL { temporary.appendingPathComponent("Library") }

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    // MARK: Reading cues

    @Test func anSRTFileIsReadIntoCues() throws {
        let srt = """
            1
            00:00:01,000 --> 00:00:02,500
            Hello there.
            How are you?

            2
            00:00:03,000 --> 00:00:04,000 X1:100 X2:200 Y1:10 Y2:20
            <i>Fine</i>, <font color="#ffff00">thanks</font> {\\an8}& you?
            """
        let cues = try SubtitleFile.cues(in: Data(srt.utf8))
        #expect(cues == [
            SubtitleCue(start: 1, end: 2.5, text: "Hello there.\nHow are you?"),
            SubtitleCue(start: 3, end: 4, text: "<i>Fine</i>, thanks &amp; you?"),
        ])
    }

    @Test func untidySRTIsReadToo() throws {
        // A byte-order mark, Windows line endings, no blank line before the second cue, a cue out
        // of order, one that ends before it starts and one that says nothing.
        let srt = "\u{FEFF}1\r\n00:00:05,000 --> 00:00:06,000\r\nLater\r\n2\r\n00:00:01,000 --> 00:00:02,000\r\n"
            + "Sooner < later\r\n\r\n3\r\n00:00:09,000 --> 00:00:08,000\r\nBackwards\r\n\r\n4\r\n00:00:10,000 --> 00:00:11,000\r\n\r\n"
        let cues = try SubtitleFile.cues(in: Data(srt.utf8))
        #expect(cues.map(\.text) == ["Sooner &lt; later", "Later"])
        #expect(cues.map(\.start) == [1, 5])
    }

    @Test func aWebVTTFileKeepsItsTagsAndSettings() throws {
        let vtt = """
            WEBVTT - a title

            NOTE Made by hand.

            STYLE
            ::cue { color: yellow }

            intro
            00:01.000 --> 00:02.000 line:0 position:50%
            <v Narrator>It begins &amp; ends</v>

            01:00:00.250 --> 01:00:01.000
            An hour in
            """
        let cues = try SubtitleFile.cues(in: Data(vtt.utf8))
        #expect(cues == [
            SubtitleCue(start: 1, end: 2, text: "<v Narrator>It begins &amp; ends</v>", settings: "line:0 position:50%"),
            SubtitleCue(start: 3600.25, end: 3601, text: "An hour in"),
        ])
    }

    @Test func aFileWithoutCuesIsRefused() {
        #expect(throws: LibraryError.invalidSubtitles) { try SubtitleFile.cues(in: Data("WEBVTT\n\nNOTE nothing".utf8)) }
        #expect(throws: LibraryError.invalidSubtitles) { try SubtitleFile.cues(in: Data([0x00, 0xFF, 0x10])) }
        #expect(throws: LibraryError.invalidSubtitles) { try SubtitleFile.cues(in: Data("just some text".utf8)) }
    }

    @Test func cuesAreWrittenAsWebVTT() {
        let cues = [SubtitleCue(start: 1.5, end: 3, text: "One"),
                    SubtitleCue(start: 3725.042, end: 3726, text: "Two\nlines", settings: "align:start")]
        #expect(SubtitleFile.webVTT(cues) == """
            WEBVTT

            00:00:01.500 --> 00:00:03.000
            One

            01:02:05.042 --> 01:02:06.000 align:start
            Two
            lines

            """)
    }

    // MARK: Encodings

    @Test func textInOlderEncodingsIsRead() throws {
        let russian = "1\n00:00:01,000 --> 00:00:02,000\nПривет, как дела? Всё хорошо.\n"
        let cp1251 = try #require(russian.data(using: .windowsCP1251))
        #expect(SubtitleFile.decodeText(cp1251) == russian)
        let french = "1\n00:00:01,000 --> 00:00:02,000\nÇa va très bien, merci à vous.\n"
        let cp1252 = try #require(french.data(using: .windowsCP1252))
        #expect(SubtitleFile.decodeText(cp1252) == french)
        let utf16 = try #require(russian.data(using: .utf16))
        #expect(SubtitleFile.decodeText(utf16) == russian)
        #expect(SubtitleFile.decodeText(Data([0xEF, 0xBB, 0xBF]) + Data(french.utf8)) == french)
    }

    // MARK: Language

    @Test func theLanguageComesFromTheFileName() {
        let names: [String: String?] = [
            "Film.en.srt": "en", "Film.eng.srt": "en", "Film.English.srt": "en", "Film.EN.srt": "en",
            "Film.pt-BR.srt": "pt-BR", "Film.pt_br.vtt": "pt-BR", "Film.zh-Hans.srt": "zh-Hans",
            "Film.ru.forced.srt": "ru", "Film.en.sdh.srt": "en", "Film.en.hi.srt": "en", "Film.hi.srt": "hi",
            "Фильм.Русский.srt": "ru", "Film.az.srt": "az",
            "Film.srt": nil, "Film.2019.srt": nil, "Stephen.King.It.srt": nil, "A.New.Hope.srt": nil,
        ]
        for (name, language) in names {
            #expect(SubtitleFile.language(fromFileName: name) == language, "\(name)")
        }
    }

    @Test func orFromTheText() {
        let english = [SubtitleCue(start: 0, end: 1, text: "Where are you going tonight?"),
                       SubtitleCue(start: 1, end: 2, text: "I think we should stay at home and watch a film.")]
        #expect(SubtitleFile.language(of: english) == "en")
        let russian = [SubtitleCue(start: 0, end: 1, text: "Куда ты идёшь сегодня вечером?"),
                       SubtitleCue(start: 1, end: 2, text: "Я думаю, нам лучше остаться дома и посмотреть фильм.")]
        #expect(SubtitleFile.language(of: russian) == "ru")
        #expect(SubtitleFile.language(of: [SubtitleCue(start: 0, end: 1, text: "Ok")]) == nil, "too little to tell")
    }

    @Test func aSubtitleBelongsToTheFilmItIsNamedFor() {
        let film = URL(fileURLWithPath: "/tmp/My Film.mp4")
        #expect(SubtitleFile.belongs(URL(fileURLWithPath: "/tmp/My Film.srt"), to: film))
        #expect(SubtitleFile.belongs(URL(fileURLWithPath: "/tmp/my film.en.vtt"), to: film))
        #expect(!SubtitleFile.belongs(URL(fileURLWithPath: "/tmp/My Film 2.srt"), to: film))
        #expect(!SubtitleFile.belongs(URL(fileURLWithPath: "/tmp/Other.srt"), to: film))
    }

    // MARK: In the library

    private func writeSubtitles(_ name: String, _ text: String = "1\n00:00:00,500 --> 00:00:01,500\nHello there, how are you today?\n")
        throws -> URL {
        let url = temporary.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func importMovie(into library: VideoLibrary) async throws -> Video {
        let movie = temporary.appendingPathComponent("Film.mp4")
        try await SampleMedia.files.value.movie.write(to: movie)
        return try await library.importVideo(from: movie, duration: 2)
    }

    @Test func addedSubtitlesAreKeptWithTheirVideoAndShown() async throws {
        let library = try VideoLibrary(directory: directory)
        let film = try await importMovie(into: library)
        let saved = try await library.addSubtitles(from: writeSubtitles("Film.en.srt"), to: film.id)
        let subtitle = try #require(saved.subtitles.first)
        #expect(saved.subtitles.count == 1 && subtitle.language == "en" && subtitle.name == "Film.en")
        #expect(saved.shownSubtitle == subtitle.id, "what was just added is shown")
        let file = library.subtitleURL(for: subtitle)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.subtitlesDirectory.path) == [file.lastPathComponent],
                "no staging file is left")
        // The subtitle movie holds the cue as text.
        let text = try #require(try await AVURLAsset(url: file).loadTracks(withMediaType: .text).first)
        #expect(try await text.load(.timeRange).duration.seconds >= 1.4)

        // A second one, named for no language, takes it from its text.
        let second = try await library.addSubtitles(from: writeSubtitles("Untitled.vtt", """
            WEBVTT

            00:00.500 --> 00:01.500
            Где ты был вчера вечером? Мы тебя ждали весь вечер.
            """), to: film.id)
        #expect(second.subtitles.map(\.language) == ["en", "ru"] && second.shownSubtitle == second.subtitles.last?.id)

        // Written to the catalog, which the next launch reads as it was.
        let reopened = try VideoLibrary(directory: directory)
        #expect(await reopened.allVideos().first == second)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func soundFilesAndOtherFilesTakeNoSubtitles() async throws {
        let library = try VideoLibrary(directory: directory)
        let film = try await importMovie(into: library)
        let song = temporary.appendingPathComponent("Song.m4a")
        try await SampleMedia.files.value.audio.write(to: song)
        let sound = try await library.importVideo(from: song, duration: 2)
        await #expect(throws: LibraryError.subtitlesNeedAPicture) {
            try await library.addSubtitles(from: self.writeSubtitles("Song.srt"), to: sound.id)
        }
        await #expect(throws: LibraryError.unsupportedSubtitleType) {
            try await library.addSubtitles(from: self.writeSubtitles("Film.txt"), to: film.id)
        }
        await #expect(throws: LibraryError.invalidSubtitles) {
            try await library.addSubtitles(from: self.writeSubtitles("Film.srt", "not subtitles"), to: film.id)
        }
        #expect(await library.allVideos().allSatisfy { $0.subtitles.isEmpty })
        let left = (try? FileManager.default.contentsOfDirectory(atPath: library.subtitlesDirectory.path)) ?? []
        #expect(left.isEmpty, "nothing is left behind")
    }

    @Test func subtitlesTakenOffStayUntilTheNextLaunchForUndo() async throws {
        let library = try VideoLibrary(directory: directory)
        let film = try await importMovie(into: library)
        let added = try await library.addSubtitles(from: writeSubtitles("Film.en.srt"), to: film.id)
        let subtitle = try #require(added.subtitles.first)
        let removed = try await library.setSubtitles([], shown: nil, for: film.id)
        #expect(removed.subtitles.isEmpty && removed.shownSubtitle == nil)
        #expect(FileManager.default.fileExists(atPath: library.subtitleURL(for: subtitle).path), "kept for Undo")
        // Undo puts it back, shown again.
        let back = try await library.setSubtitles([subtitle], shown: subtitle.id, for: film.id)
        #expect(back == added)
        // Taken off again, the next launch deletes its file.
        try await library.setSubtitles([], shown: nil, for: film.id)
        _ = try VideoLibrary(directory: directory)
        #expect(!FileManager.default.fileExists(atPath: library.subtitleURL(for: subtitle).path))
    }

    @Test func subtitlesGoWithTheirVideoAndComeBackWithIt() async throws {
        let library = try VideoLibrary(directory: directory)
        let film = try await importMovie(into: library)
        let added = try await library.addSubtitles(from: writeSubtitles("Film.en.srt"), to: film.id)
        let file = library.subtitleURL(for: try #require(added.subtitles.first))
        let removed = try await library.removeKeepingCopies([film.id])
        #expect(FileManager.default.fileExists(atPath: file.path), "kept while Undo can bring the video back")
        try await library.restore(removed)
        #expect(await library.allVideos().first?.subtitles == added.subtitles)
        let again = try await library.removeKeepingCopies([film.id])
        await library.discard(again)
        #expect(!FileManager.default.fileExists(atPath: file.path), "deleted once Undo is over")
    }

    @Test func aReimportedVideoKeepsItsSubtitles() async throws {
        let library = try VideoLibrary(directory: directory)
        let film = try await importMovie(into: library)
        let added = try await library.addSubtitles(from: writeSubtitles("Film.en.srt"), to: film.id)
        let copy = temporary.appendingPathComponent("Film again.mp4")
        try await SampleMedia.files.value.movie.write(to: copy)
        let staged = try await library.stageImport(from: copy)
        let replaced = try await library.commitImport(staged, duration: 2, replacing: film.id)
        #expect(replaced.subtitles == added.subtitles && replaced.shownSubtitle == added.shownSubtitle)
        _ = try VideoLibrary(directory: directory)
        #expect(FileManager.default.fileExists(atPath: library.subtitleURL(for: try #require(added.subtitles.first)).path))
    }

    @Test func theSubtitleChosenInThePlayerIsRemembered() async throws {
        let library = try VideoLibrary(directory: directory)
        let film = try await importMovie(into: library)
        let added = try await library.addSubtitles(from: writeSubtitles("Film.en.srt"), to: film.id)
        #expect(try await library.showSubtitle(added.shownSubtitle, for: film.id) == nil, "unchanged")
        let off = try #require(try await library.showSubtitle(nil, for: film.id))
        #expect(off.shownSubtitle == nil)
        #expect(try await library.showSubtitle(UUID(), for: film.id) == nil, "a subtitle it doesn't have is none")
        try await library.saveProgress()
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth())
        #expect(await reopened.allVideos().first?.shownSubtitle == nil)
    }

    // MARK: The upgrade from version 4

    /// A catalog exactly as Trice wrote version 4: keys sorted, dates in seconds since 2001, a
    /// watched video, one half watched and a download in the Music folder.
    private static let versionFourCatalog = """
        {"folders":[\
        {"createdAt":786940000.5,"id":"FC0E574D-1111-4A2B-8C3D-4E5F60718293","kind":"music","name":"Music"},\
        {"createdAt":786940000.5,"id":"71D97670-2222-4B3C-9D4E-5F6071829304","kind":"video","name":"Videos"}],\
        "version":4,"videos":[\
        {"byteCount":36310008,"duration":238.4,"fileName":"0053e217-f090-40c2-bafa-07a8de8e33c1.mp4",\
        "folderID":"71D97670-2222-4B3C-9D4E-5F6071829304","id":"0053E217-F090-40C2-BAFA-07A8DE8E33C1",\
        "importedAt":786942856.5,"lastPlayedAt":818439537.882631,"position":0,"title":"Watched",\
        "watchedAt":818439537.882631},\
        {"byteCount":51438528,"duration":323.1,"fileName":"982e5152-351e-4b9c-b442-7a7fcbe421e6.mp4",\
        "folderID":"71D97670-2222-4B3C-9D4E-5F6071829304","id":"982E5152-351E-4B9C-B442-7A7FCBE421E6",\
        "importedAt":786942540.25,"lastPlayedAt":818690323.044845,"position":293.32824066,"title":"Half watched"},\
        {"byteCount":25426679,"channel":"A channel","duration":219,"fileName":"90814da4-7509-4bfa-91da-8cd5639e6d6d.mp4",\
        "folderID":"FC0E574D-1111-4A2B-8C3D-4E5F60718293","id":"90814DA4-7509-4BFA-91DA-8CD5639E6D6D",\
        "importedAt":787023000,"position":0,"sourceURL":"https:\\/\\/www.youtube.com\\/watch?v=Fx7_q2Lr9aZ",\
        "title":"A download"}]}
        """

    private var catalogFile: URL { directory.appendingPathComponent("library.json") }

    private func writeCatalog(_ text: String) throws -> Data {
        let media = directory.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for name in ["0053e217-f090-40c2-bafa-07a8de8e33c1.mp4", "982e5152-351e-4b9c-b442-7a7fcbe421e6.mp4",
                     "90814da4-7509-4bfa-91da-8cd5639e6d6d.mp4"] {
            try Data([1, 2, 3, 4]).write(to: media.appendingPathComponent(name))
        }
        let data = Data(text.utf8)
        try data.write(to: catalogFile)
        return data
    }

    @Test func aVersionFourCatalogIsUpgradedWithEverythingKept() async throws {
        let original = try writeCatalog(Self.versionFourCatalog)
        let before = try JSONSerialization.jsonObject(with: original) as? [String: Any]
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.upgradedFromVersion == 4)
        #expect(!library.health.isReadOnly && library.health.droppedEntries == 0 && library.health.repairedEntries == 0)
        #expect(library.health.preservedCatalog == nil && library.health.createdFolders.isEmpty)
        let backup = try #require(library.health.upgradeBackup)
        #expect(backup.lastPathComponent.hasPrefix("library-v4-"))
        #expect(try Data(contentsOf: backup) == original, "the catalog as version 4 left it is kept")

        let videos = await library.allVideos()
        #expect(videos.count == 3)
        #expect(videos.allSatisfy { $0.loudness == nil && $0.subtitles.isEmpty && $0.shownSubtitle == nil })
        let watched = try #require(videos.first { $0.title == "Watched" })
        #expect(watched.watchedAt == Date(timeIntervalSinceReferenceDate: 818_439_537.882631))
        #expect(videos.first { $0.title == "Half watched" }?.position == 293.32824066)
        #expect(videos.first { $0.title == "A download" }?.channel == "A channel")

        // Written as the current version. Each item is as it was: nothing is added for an item
        // without subtitles or loudness.
        let after = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: catalogFile)) as? [String: Any])
        #expect(after["version"] as? Int == VideoLibrary.catalogVersion)
        let entries = { (catalog: [String: Any]?) in
            ((catalog?["videos"] as? [[String: Any]]) ?? []).map { NSDictionary(dictionary: $0) }
        }
        #expect(Set(entries(after)) == Set(entries(before)))
        let reopened = try VideoLibrary(directory: directory)
        #expect(reopened.health == LibraryHealth(), "the next launch has nothing to upgrade")
        #expect(await reopened.allVideos() == videos)
    }

    @Test func whatVersionFiveAddsIsReadLeniently() async throws {
        let id = "0053E217-F090-40C2-BAFA-07A8DE8E33C1"
        let other = "982E5152-351E-4B9C-B442-7A7FCBE421E6"
        let subtitle = UUID()
        try _ = writeCatalog("""
            {"folders":[],"version":5,"videos":[\
            {"byteCount":4,"duration":10,"fileName":"0053e217-f090-40c2-bafa-07a8de8e33c1.mp4","id":"\(id)",\
            "importedAt":786942856.5,"position":0,"title":"Kept","subtitles":"not a list","loudness":"loud",\
            "shownSubtitle":"\(subtitle.uuidString)"},\
            {"byteCount":4,"duration":10,"fileName":"982e5152-351e-4b9c-b442-7a7fcbe421e6.mp4","id":"\(other)",\
            "importedAt":786942856.5,"position":0,"title":"Also kept","loudness":-300,\
            "subtitles":[{"id":"\(subtitle.uuidString)","name":"Film.en","language":"en","addedAt":786942856.5},{"broken":true}],\
            "shownSubtitle":"\(subtitle.uuidString)"}]}
            """)
        let library = try VideoLibrary(directory: directory)
        #expect(library.health.droppedEntries == 0, "no item is lost over what version 5 added")
        let videos = await library.allVideos()
        let kept = try #require(videos.first { $0.title == "Kept" })
        #expect(kept.subtitles.isEmpty && kept.loudness == nil && kept.shownSubtitle == nil)
        let alsoKept = try #require(videos.first { $0.title == "Also kept" })
        #expect(alsoKept.subtitles.map(\.id) == [subtitle] && alsoKept.shownSubtitle == subtitle)
        #expect(alsoKept.loudness == nil, "an impossible loudness is dropped")
        #expect(library.health.repairedEntries == 2)
    }

    // MARK: Laid over the video

    @Test func subtitlesAreLaidOverTheVideoForThePlayersMenu() async throws {
        let library = try VideoLibrary(directory: directory)
        let film = try await importMovie(into: library)
        _ = try await library.addSubtitles(from: writeSubtitles("Film.en.srt"), to: film.id)
        _ = try await library.addSubtitles(from: writeSubtitles("Film.English SDH.srt"), to: film.id)
        let saved = try await library.addSubtitles(from: writeSubtitles("Notes.srt", "1\n00:00:00,100 --> 00:00:00,900\nok\n"),
                                                   to: film.id)
        let tracks = saved.subtitles.map {
            SubtitleMovie.Track(id: $0.id, url: library.subtitleURL(for: $0), language: $0.language, name: $0.name)
        }
        let movie = try #require(SubtitleMovie.playable(library.mediaURL(for: saved), duration: saved.duration, subtitles: tracks))
        #expect(abs(try await movie.load(.duration).seconds - 2) < 0.05, "the video lasts as long as before")
        let group = try #require(try await movie.loadMediaSelectionGroup(for: .legible))
        #expect(group.allowsEmptySelection, "Off is a choice")
        // Each of them is an option, marked with its subtitle's id. (The system may offer more, such
        // as a translation into the person's language, which carry no mark.)
        var found: [UUID] = []
        var names: [String] = []
        for option in group.options {
            guard let id = await SubtitleMovie.subtitleID(in: option.metadata(forFormat: AVMetadataFormat.quickTimeMetadata.rawValue))
            else { continue }
            found.append(id)
            names.append(option.displayName(with: Locale(identifier: "en")))
        }
        #expect(found == saved.subtitles.map(\.id))
        #expect(names.first?.contains("English") == true, "\(names)")
        // Two subtitles in one language, and one of no known language, carry their file's name too,
        // for the menu to show where it can.
        let titled = movie.tracks(withMediaType: .text).filter { !$0.metadata.filter { $0.identifier == .quickTimeMetadataTitle }.isEmpty }
        #expect(titled.count == 3)

        // A video without subtitles of its own plays as it is.
        #expect(SubtitleMovie.playable(library.mediaURL(for: saved), duration: 2, subtitles: []) == nil)
    }
}
