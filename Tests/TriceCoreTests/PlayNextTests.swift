import Foundation
import Testing
@testable import TriceCore

/// Playlists' queues, Play Next and Add to Queue, and the queue kept between launches (#9, P2-1):
/// a playlist plays the started item's kind, music never rolling into a film; items put in with Play
/// Next and Add to Queue play after the item playing and before the list goes on, as in Music; and a
/// queue reads back as it was written.
@Suite struct PlayNextTests {
    private func item(_ title: String, _ fileExtension: String = "mp4", in folder: Folder? = nil,
                      added: TimeInterval = 0) -> Video {
        let id = UUID()
        return Video(id: id, title: title, fileName: id.uuidString.lowercased() + "." + fileExtension, duration: 100,
                     byteCount: 1, importedAt: Date(timeIntervalSince1970: added), position: 0, lastPlayedAt: nil,
                     folderID: folder?.id)
    }

    private func makeQueue(_ start: Video, in scope: LibraryScope, _ visible: [Video], library: [Video]? = nil,
                           folders: [Folder] = [], playlists: [Playlist] = [], shuffled: Bool = false) throws -> PlaybackQueue {
        var generator = SeededGenerator(seed: 7)
        return try #require(PlaybackQueue(starting: start.id, in: scope, visible: visible, library: library ?? visible,
                                          folders: folders, playlists: playlists, shuffled: shuffled, using: &generator))
    }

    // MARK: Playlists

    @Test func aPlaylistPlaysTheStartedItemsKindInItsOrder() throws {
        let music = Folder(name: "Music", kind: .music)
        let films = Folder(name: "Films", kind: .video)
        let song = item("Song", in: music), film = item("Film", in: films), other = item("Other song", "m4a")
        let clip = item("Clip")
        let playlist = Playlist(name: "Mix", items: [song.id, film.id, other.id, clip.id])
        let library = [song, film, other, clip]
        let scope = LibraryScope.playlist(playlist.id)
        let visible = scope.items(library, folders: [music, films], playlists: [playlist], order: .title)
        #expect(visible.map(\.id) == playlist.items)

        // A song plays the playlist's songs, music video and sound file alike, and never the film.
        var songs = try makeQueue(song, in: scope, visible, folders: [music, films], playlists: [playlist])
        #expect(songs.kind == .music && songs.items == [song.id, other.id])
        #expect(songs.advance(repeat: .off) == other.id)
        #expect(songs.whenFinished(settings: PlaybackSettings()) == .stop, "the end of the songs: no film")

        // A film plays its videos.
        let videos = try makeQueue(film, in: scope, visible, folders: [music, films], playlists: [playlist])
        #expect(videos.kind == .video && videos.items == [film.id, clip.id])

        // Taken out of the playlist, an item leaves the queue; one added to it joins at the end.
        let late = item("Late song", "mp3", added: 100)
        var changed = playlist
        changed.items = [song.id, film.id, late.id]
        songs = try makeQueue(song, in: scope, visible, folders: [music, films], playlists: [playlist])
        songs.update(library: library + [late], folders: [music, films], playlists: [changed])
        #expect(songs.items == [song.id, late.id])
    }

    // MARK: Play Next and Add to Queue

    @Test func playNextAndAddToQueuePlayBeforeTheListGoesOn() throws {
        let films = Folder(name: "Films", kind: .video)
        let a = item("A", in: films), b = item("B", in: films), c = item("C", in: films)
        let x = item("X"), y = item("Y")
        let library = [a, b, c, x, y]
        var queue = try makeQueue(a, in: .folder(films.id), [a, b, c], library: library, folders: [films])
        #expect(queue.addToQueue([x.id], library: library, folders: [films]) == [x.id])
        #expect(queue.playNext([y.id], library: library, folders: [films]) == [y.id])
        #expect(queue.added == [y.id, x.id], "Play Next goes first, Add to Queue last")
        #expect(queue.nextItem(repeat: .off) == y.id)
        #expect(queue.upcoming(repeat: .off).added == [y.id, x.id] && queue.upcoming(repeat: .off).list == [b.id, c.id])

        #expect(queue.advance(repeat: .off) == y.id)
        #expect(queue.added == [x.id] && queue.items == [a.id, y.id, b.id, c.id])
        #expect(queue.advance(repeat: .off) == x.id)
        // Previous goes back to the item before, which is now part of the queue.
        var back = queue
        #expect(back.goBack(at: 0, repeat: .off) == .play(y.id))
        // Then the list goes on where it was.
        #expect(queue.advance(repeat: .off) == b.id)
        #expect(queue.advance(repeat: .off) == c.id)
        #expect(queue.advance(repeat: .off) == nil)
        #expect(queue.items == [a.id, y.id, x.id, b.id, c.id])
    }

    @Test func onlyItemsOfTheQueuesKindJoinAndNotTheOnePlaying() throws {
        let music = Folder(name: "Music", kind: .music)
        let song = item("Song", in: music), other = item("Other", in: music)
        let film = item("Film"), sound = item("Sound", "m4a")
        let library = [song, other, film, sound]
        var queue = try makeQueue(song, in: .folder(music.id), [song, other], library: library, folders: [music])
        #expect(queue.joinable([film.id, song.id, sound.id, UUID(), sound.id], library: library, folders: [music]) == [sound.id])
        #expect(queue.playNext([film.id, song.id, sound.id], library: library, folders: [music]) == [sound.id],
                "a film never joins music, and the song playing isn't added again")
        #expect(queue.added == [sound.id])
    }

    @Test func addingAnItemAgainMovesIt() throws {
        let a = item("A"), b = item("B"), x = item("X"), y = item("Y")
        let library = [a, b, x, y]
        var queue = try makeQueue(a, in: .all, [a, b], library: library)
        queue.addToQueue([x.id, y.id], library: library, folders: [])
        queue.playNext([y.id], library: library, folders: [])
        #expect(queue.added == [y.id, x.id])
        queue.addToQueue([y.id], library: library, folders: [])
        #expect(queue.added == [x.id, y.id])
        queue.moveAdded(fromOffsets: [1], toOffset: 0)
        #expect(queue.added == [y.id, x.id])
        queue.removeAdded([y.id])
        #expect(queue.added == [x.id])
        queue.clearAdded()
        #expect(queue.added.isEmpty && queue.nextItem(repeat: .off) == b.id)
    }

    @Test func anItemLaterInTheListPlaysNowAndNotAgain() throws {
        let a = item("A"), b = item("B"), c = item("C")
        var queue = try makeQueue(a, in: .all, [a, b, c])
        queue.playNext([c.id], library: [a, b, c], folders: [])
        #expect(queue.upcoming(repeat: .off).added == [c.id] && queue.upcoming(repeat: .off).list == [b.id],
                "Playing Next shows it once")
        #expect(queue.advance(repeat: .off) == c.id)
        #expect(queue.items == [a.id, c.id, b.id])
        #expect(queue.advance(repeat: .off) == b.id)
        #expect(queue.advance(repeat: .off) == nil)
    }

    @Test func shuffleLeavesTheAddedItemsInTheirOrder() throws {
        let items = (1...8).map { item("Item \($0)") }
        let x = item("X"), y = item("Y")
        let library = items + [x, y]
        var queue = try makeQueue(items[0], in: .all, items, library: library)
        queue.addToQueue([x.id, y.id], library: library, folders: [])
        var generator = SeededGenerator(seed: 11)
        queue.setShuffled(true, using: &generator)
        #expect(queue.added == [x.id, y.id] && queue.nextItem(repeat: .off) == x.id)
        #expect(queue.advance(repeat: .off) == x.id)
        queue.setShuffled(false, using: &generator)
        #expect(queue.current == x.id && queue.items[queue.currentIndex - 1] == items[0].id,
                "in the list's order an added item stays after the one it followed")
        #expect(queue.nextItem(repeat: .off) == y.id)
    }

    @Test func addedItemsStayWhileTheyAreInTheLibraryAndOfTheQueuesKind() throws {
        let music = Folder(name: "Music", kind: .music)
        let films = Folder(name: "Films", kind: .video)
        let a = item("A", in: films), b = item("B", in: films)
        var x = item("X"), y = item("Y")
        var library = [a, b, x, y]
        var queue = try makeQueue(a, in: .folder(films.id), [a, b], library: library, folders: [music, films])
        queue.addToQueue([x.id, y.id], library: library, folders: [music, films])
        #expect(queue.advance(repeat: .off) == x.id)
        queue.update(library: library, folders: [music, films])
        #expect(queue.items == [a.id, x.id, b.id], "an item from elsewhere stays once it has played")
        #expect(!queue.currentHasLeft)

        // Moved to Music it is a song now: it leaves, the one waiting as well.
        y.folderID = music.id
        library = [a, b, x, y]
        queue.update(library: library, folders: [music, films])
        #expect(queue.added.isEmpty)
        x.folderID = music.id
        queue.update(library: [a, b, x, y], folders: [music, films])
        #expect(queue.currentHasLeft, "the item playing plays on in its place")
        #expect(queue.advance(repeat: .off) == b.id)
        #expect(queue.items == [a.id, b.id])
    }

    @Test func jumpPlaysAnAddedItemOrOneStillToCome() throws {
        let a = item("A"), b = item("B"), c = item("C"), d = item("D"), x = item("X")
        let library = [a, b, c, d, x]
        var queue = try makeQueue(a, in: .all, [a, b, c, d], library: library)
        queue.addToQueue([x.id], library: library, folders: [])
        #expect(queue.jump(to: c.id) == c.id)
        #expect(queue.nextItem(repeat: .off) == x.id, "what was added still comes next")
        #expect(queue.jump(to: x.id) == x.id && queue.added.isEmpty)
        #expect(queue.nextItem(repeat: .off) == d.id)
        #expect(queue.jump(to: UUID()) == nil && queue.jump(to: x.id) == nil)
        #expect(queue.upcoming(repeat: .all).list == [d.id, a.id, b.id, c.id], "round to the start with Repeat All")
    }

    @Test func theEndOfAnItemGoesToWhatWasAdded() throws {
        let music = Folder(name: "Music", kind: .music)
        let song = item("Song", in: music), extra = item("Extra", "m4a")
        var songs = try makeQueue(song, in: .folder(music.id), [song], library: [song, extra], folders: [music])
        #expect(songs.whenFinished(settings: PlaybackSettings()) == .stop)
        songs.addToQueue([extra.id], library: [song, extra], folders: [music])
        #expect(songs.whenFinished(settings: PlaybackSettings()) == .playNext(extra.id), "music goes straight on to it")

        let film = item("Film"), next = item("Next film")
        var films = try makeQueue(film, in: .all, [film], library: [film, next])
        films.playNext([next.id], library: [film, next], folders: [])
        #expect(films.whenFinished(settings: PlaybackSettings()) == .countdown(next.id, seconds: 5))
        #expect(films.whenFinished(settings: PlaybackSettings(playsNextAutomatically: false)) == .offerNext(next.id))
    }

    // MARK: Kept between launches

    @Test func aQueueReadsBackAsItWasWritten() throws {
        let music = Folder(name: "Music", kind: .music)
        let songs = (1...5).map { item("Song \($0)", in: music) }
        let extra = item("Extra", "m4a")
        var queue = try makeQueue(songs[1], in: .folder(music.id), songs, library: songs + [extra], folders: [music],
                                  shuffled: true)
        queue.addToQueue([extra.id], library: songs + [extra], folders: [music])
        let data = try JSONEncoder().encode(queue)
        let read = try JSONDecoder().decode(PlaybackQueue.self, from: data)
        #expect(read == queue)
        var original = queue, copy = read
        #expect(original.advance(repeat: .all) == copy.advance(repeat: .all))
        #expect(original.advance(repeat: .all) == copy.advance(repeat: .all))
        #expect(original == copy, "and goes on the same way")
    }

    @Test func aQueueWithoutItsItemCantBeRead() throws {
        let broken = Data("""
            {"scope":"all","kind":"video","items":[],"currentIndex":0}
            """.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PlaybackQueue.self, from: broken) }
        let unknown = Data("""
            {"scope":"somewhere","kind":"video","items":["\(UUID().uuidString)"],"currentIndex":0}
            """.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PlaybackQueue.self, from: unknown) }
    }

    @Test func whatPlaysIsWrittenNextToTheCatalogAndReadBack() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(SavedPlayback.read(from: directory) == nil, "nothing played yet")

        let film = item("Film"), song = item("Song", "m4a")
        let playing = try makeQueue(film, in: .all, [film, song])
        let aside = try makeQueue(song, in: .all, [film, song])
        let saved = SavedPlayback(playing: .init(queue: playing, position: 42.5), setAside: .init(queue: aside, position: .nan))
        try saved.write(to: directory)
        let read = try #require(SavedPlayback.read(from: directory))
        #expect(read == saved && read.playing?.position == 42.5 && read.setAside?.position == 0)

        // Nothing playing any more: the file goes.
        try SavedPlayback(playing: nil, setAside: nil).write(to: directory)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(SavedPlayback.fileName).path))

        // A file that can't be read, or one a newer Trice wrote, is left out.
        let file = directory.appendingPathComponent(SavedPlayback.fileName)
        try Data("not json".utf8).write(to: file)
        #expect(SavedPlayback.read(from: directory) == nil)
        var newer = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        newer["version"] = SavedPlayback.currentVersion + 1
        try JSONSerialization.data(withJSONObject: newer).write(to: file)
        #expect(SavedPlayback.read(from: directory) == nil)
    }
}
