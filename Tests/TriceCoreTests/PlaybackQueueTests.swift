import Foundation
import Testing
@testable import TriceCore

/// The playback queue: what plays after what, previous and next at the edges, what happens when an
/// item ends, shuffle, repeat, and the queue staying put while the library changes.
@Suite struct PlaybackQueueTests {
    private func item(_ title: String, _ fileExtension: String = "mp4", in folder: Folder? = nil, position: Double = 0,
                      added: TimeInterval = 0, duration: Double = 100) -> Video {
        let id = UUID()
        return Video(id: id, title: title, fileName: id.uuidString.lowercased() + "." + fileExtension, duration: duration,
                     byteCount: 1, importedAt: Date(timeIntervalSince1970: added), position: position, lastPlayedAt: nil,
                     folderID: folder?.id)
    }

    /// A queue started at `start` from `visible`, with a generator that always draws the same numbers.
    private func makeQueue(_ start: Video, in scope: LibraryScope, _ visible: [Video], library: [Video]? = nil,
                           folders: [Folder] = [], missing: Set<UUID> = [], shuffled: Bool = false,
                           seed: UInt64 = 1) throws -> PlaybackQueue {
        var generator = SeededGenerator(seed: seed)
        return try #require(PlaybackQueue(starting: start.id, in: scope, visible: visible, library: library ?? visible,
                                          folders: folders, missing: missing, shuffled: shuffled, using: &generator))
    }

    // MARK: Kinds

    @Test func anItemPlaysAsItsFoldersKindOrByItsFileTypeWhenUnfiled() {
        let music = Folder(name: "Music", kind: .music)
        let films = Folder(name: "Films", kind: .video)
        let folders = [music, films]
        for fileExtension in ["m4a", "mp3", "aac", "wav", "aif", "aiff", "flac"] {
            #expect(item("Song", fileExtension).isAudio, "\(fileExtension)")
        }
        for fileExtension in ["mp4", "mov", "m4v"] { #expect(!item("Clip", fileExtension).isAudio, "\(fileExtension)") }
        #expect(item("Song", "mp3").playbackKind(among: folders) == .music)
        #expect(item("Clip").playbackKind(among: folders) == .video)
        // The folder's kind comes first: a music video in Music is music, a sound file in Films a video.
        #expect(item("Music video", in: music).playbackKind(among: folders) == .music)
        #expect(item("Commentary", "m4a", in: films).playbackKind(among: folders) == .video)
        // An item whose folder is gone counts as Unfiled.
        #expect(item("Song", "flac", in: films).playbackKind(among: [music]) == .music)
    }

    @Test func continueWatchingHoldsOnlyUnfinishedVideos() {
        let music = Folder(name: "Music", kind: .music)
        let films = Folder(name: "Films", kind: .video)
        let film = item("Film", in: films, position: 30)
        let clip = item("Clip", position: 5)
        let song = item("Song", "mp3", position: 30)
        let musicVideo = item("Music video", in: music, position: 30)
        let commentary = item("Commentary", "m4a", in: films, position: 30)
        let fresh = item("Fresh")
        let list = LibraryScope.continueWatching.items([film, clip, song, musicVideo, commentary, fresh],
                                                       folders: [music, films], order: .newestFirst)
        #expect(Set(list.map(\.id)) == [film.id, clip.id, commentary.id])
    }

    // MARK: What a queue holds

    @Test func aFolderPlaysExactlyItsItemsInTheOrderShown() throws {
        let series = Folder(name: "Series", kind: .video)
        let other = Folder(name: "Other", kind: .video)
        let one = item("Part 1", in: series), two = item("Part 2", in: series), three = item("Part 3", "m4a", in: series)
        let stray = item("Another film", in: other)
        // As the folder shows it, with an item of another folder that slipped into the list.
        let queue = try makeQueue(two, in: .folder(series.id), [one, stray, two, three], folders: [series, other])
        #expect(queue.items == [one.id, two.id, three.id])
        #expect(queue.current == two.id && queue.currentIndex == 1)
        #expect(queue.kind == .video && !queue.isShuffled && !queue.currentHasLeft)
        // Nothing starts from an item the list doesn't show.
        #expect(PlaybackQueue(starting: stray.id, in: .folder(series.id), visible: [one, two], library: [one, two, stray],
                              folders: [series, other]) == nil)
    }

    @Test func allNeverRollsMusicIntoAFilmOrAFilmIntoMusic() throws {
        let music = Folder(name: "Music", kind: .music)
        let jazz = Folder(name: "Jazz", kind: .music)
        let films = Folder(name: "Films", kind: .video)
        let folders = [music, jazz, films]
        let film1 = item("Film 1", in: films), song1 = item("Song 1", in: music), film2 = item("Film 2")
        let song2 = item("Song 2", "mp3"), song3 = item("Song 3", in: jazz), film3 = item("Film 3", "mov", in: films)
        let all = [film1, song1, film2, song2, song3, film3]
        var songs = try makeQueue(song2, in: .all, all, folders: folders)
        #expect(songs.items == [song1.id, song2.id, song3.id] && songs.current == song2.id && songs.kind == .music)
        let filmQueue = try makeQueue(film1, in: .all, all, folders: folders)
        #expect(filmQueue.items == [film1.id, film2.id, film3.id] && filmQueue.kind == .video)
        // Played to the end, a song is followed only by songs.
        #expect(songs.whenFinished(settings: PlaybackSettings()) == .playNext(song3.id))
        #expect(songs.advance(repeat: .off) == song3.id)
        #expect(songs.whenFinished(settings: PlaybackSettings()) == .stop)
        #expect(songs.nextItem(repeat: .all) == song1.id)
    }

    @Test func unfiledAndContinueWatchingNeverCrossKindsEither() throws {
        let clip = item("Clip"), song = item("Song", "m4a"), film = item("Film", "mov"), tune = item("Tune", "flac")
        let unfiled = [clip, song, film, tune]
        #expect(try makeQueue(song, in: .unfiled, unfiled).items == [song.id, tune.id])
        #expect(try makeQueue(film, in: .unfiled, unfiled).items == [clip.id, film.id])
        // Continue Watching holds videos; a song that slipped into the list is never queued.
        let halfFilm = item("Half a film", position: 30), halfSong = item("Half a song", "mp3", position: 30)
        let halfClip = item("Half a clip", "m4v", position: 5)
        let continuing = try makeQueue(halfClip, in: .continueWatching, [halfFilm, halfSong, halfClip])
        #expect(continuing.items == [halfFilm.id, halfClip.id] && continuing.kind == .video)
    }

    // MARK: Next and previous

    @Test func nextAtTheEndStopsOrGoesRoundWithRepeat() throws {
        let a = item("A"), b = item("B"), c = item("C")
        var queue = try makeQueue(b, in: .all, [a, b, c])
        #expect(queue.nextItem(repeat: .off) == c.id)
        #expect(queue.advance(repeat: .off) == c.id && queue.current == c.id)
        // At the last item: nothing with Repeat off, so Next is disabled; the first with Repeat All,
        // and with Repeat One too, since Next always changes the item.
        #expect(queue.nextItem(repeat: .off) == nil)
        #expect(queue.advance(repeat: .off) == nil && queue.current == c.id)
        #expect(queue.nextItem(repeat: .all) == a.id)
        #expect(queue.nextItem(repeat: .one) == a.id)
        #expect(queue.advance(repeat: .one) == a.id && queue.currentIndex == 0)
        // One item alone: Repeat All plays it again, Repeat off has nothing next.
        let solo = item("Solo")
        let alone = try makeQueue(solo, in: .all, [solo])
        #expect(alone.nextItem(repeat: .off) == nil && alone.nextItem(repeat: .all) == solo.id)
        #expect(alone.whenFinished(settings: PlaybackSettings(repeatMode: .all)) == .restart)
    }

    @Test func previousRestartsAfterThreeSecondsAndGoesBackBefore() throws {
        let a = item("A"), b = item("B"), c = item("C")
        var queue = try makeQueue(b, in: .all, [a, b, c])
        #expect(queue.goBack(at: 3.5, repeat: .off) == .restart && queue.current == b.id)
        #expect(queue.goBack(at: 3, repeat: .off) == .play(a.id) && queue.current == a.id)
        // At the first item: start it again with Repeat off; go round to the last with Repeat All or One.
        #expect(queue.goBack(at: 0.5, repeat: .off) == .restart && queue.current == a.id)
        #expect(queue.goBack(at: 0.5, repeat: .all) == .play(c.id) && queue.current == c.id)
        #expect(queue.goBack(at: 1, repeat: .one) == .play(b.id))
        var first = try makeQueue(a, in: .all, [a, b, c])
        #expect(first.goBack(at: 0, repeat: .one) == .play(c.id))
        var alone = try makeQueue(a, in: .all, [a])
        #expect(alone.goBack(at: 0, repeat: .all) == .restart)
    }

    @Test func whenAnItemEndsMusicGoesOnAndAVideoCountsDown() throws {
        let music = Folder(name: "Music", kind: .music)
        let films = Folder(name: "Films", kind: .video)
        let folders = [music, films]
        let song1 = item("Song 1", in: music), song2 = item("Song 2", in: music)
        let film1 = item("Film 1", in: films), film2 = item("Film 2", in: films)
        var songs = try makeQueue(song1, in: .folder(music.id), [song1, song2], folders: folders)
        var filmQueue = try makeQueue(film1, in: .folder(films.id), [film1, film2], folders: folders)
        let automatic = PlaybackSettings()
        let manual = PlaybackSettings(playsNextAutomatically: false)
        #expect(automatic.playsNextAutomatically && automatic.repeatMode == .off && !automatic.shuffle)
        #expect(songs.whenFinished(settings: automatic) == .playNext(song2.id))
        #expect(filmQueue.whenFinished(settings: automatic) == .countdown(film2.id, seconds: 5))
        #expect(songs.whenFinished(settings: manual) == .offerNext(song2.id))
        #expect(filmQueue.whenFinished(settings: manual) == .offerNext(film2.id))
        // Repeat One plays the same item again, whatever its kind.
        #expect(songs.whenFinished(settings: PlaybackSettings(repeatMode: .one)) == .restart)
        #expect(filmQueue.whenFinished(settings: PlaybackSettings(repeatMode: .one)) == .restart)
        // At the end of the queue, Repeat off stops music and video alike; Repeat All goes round.
        _ = songs.advance(repeat: .off)
        _ = filmQueue.advance(repeat: .off)
        for settings in [automatic, manual] {
            #expect(songs.whenFinished(settings: settings) == .stop)
            #expect(filmQueue.whenFinished(settings: settings) == .stop)
        }
        #expect(songs.whenFinished(settings: PlaybackSettings(repeatMode: .all)) == .playNext(song1.id))
        #expect(filmQueue.whenFinished(settings: PlaybackSettings(repeatMode: .all)) == .countdown(film1.id, seconds: 5))
    }

    @Test func itemsWhoseCopyIsMissingAreSkippedAndNeverPlayed() throws {
        let a = item("A"), b = item("B"), c = item("C"), d = item("D")
        let list = [a, b, c, d]
        let missing: Set<UUID> = [b.id, d.id]
        #expect(PlaybackQueue(starting: b.id, in: .all, visible: list, library: list, folders: [], missing: missing) == nil)
        var queue = try makeQueue(a, in: .all, list, missing: missing)
        #expect(queue.nextItem(repeat: .off, missing: missing) == c.id)
        #expect(queue.whenFinished(settings: PlaybackSettings(), missing: missing) == .countdown(c.id, seconds: 5))
        #expect(queue.advance(repeat: .off, missing: missing) == c.id)
        // After the last item that can play there is nothing with Repeat off; Repeat All goes round to A.
        #expect(queue.nextItem(repeat: .off, missing: missing) == nil)
        #expect(queue.whenFinished(settings: PlaybackSettings(), missing: missing) == .stop)
        #expect(queue.nextItem(repeat: .all, missing: missing) == a.id)
        #expect(queue.goBack(at: 0, repeat: .off, missing: missing) == .play(a.id))
        // Once a copy is back, its item plays again.
        #expect(queue.nextItem(repeat: .off, missing: [d.id]) == b.id)
    }

    // MARK: Shuffle

    @Test func shuffleKeepsTheStartedItemFirstAndFollowsTheGenerator() throws {
        let list = (1...12).map { item("Song \($0)", "mp3") }
        let start = list[5]
        let shuffled = try makeQueue(start, in: .unfiled, list, shuffled: true, seed: 42)
        #expect(shuffled.items.first == start.id && shuffled.current == start.id && shuffled.currentIndex == 0)
        #expect(shuffled.isShuffled && shuffled.items.count == list.count && Set(shuffled.items) == Set(list.map(\.id)))
        #expect(shuffled.items != list.map(\.id))
        #expect(try makeQueue(start, in: .unfiled, list, shuffled: true, seed: 42).items == shuffled.items)
        #expect(try makeQueue(start, in: .unfiled, list, shuffled: true, seed: 7).items != shuffled.items)
        // The first item of a shuffled queue is its start, so Previous restarts it with Repeat off.
        var playing = shuffled
        #expect(playing.goBack(at: 0, repeat: .off) == .restart)
        #expect(playing.advance(repeat: .off) == shuffled.items[1])
    }

    @Test func turningShuffleOnOrOffKeepsTheItemPlaying() throws {
        let list = (1...8).map { item("Part \($0)") }
        var queue = try makeQueue(list[2], in: .all, list)
        var generator = SeededGenerator(seed: 3)
        queue.setShuffled(true, using: &generator)
        #expect(queue.isShuffled && queue.current == list[2].id && queue.currentIndex == 0)
        #expect(Set(queue.items) == Set(list.map(\.id)) && queue.items.count == list.count)
        _ = queue.advance(repeat: .off)
        let playing = queue.current
        queue.setShuffled(false)
        #expect(!queue.isShuffled && queue.items == list.map(\.id) && queue.current == playing)
        #expect(queue.currentIndex == list.firstIndex { $0.id == playing })
    }

    // MARK: Settings

    @Test func playbackSettingsAreRememberedForEachList() throws {
        let suite = "trice.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let music = LibraryScope.folder(UUID())
        let films = LibraryScope.folder(UUID())
        // Until changed: no repeat, no shuffle, and the next item plays automatically, as Settings has it.
        let fresh = PlaybackSettings.saved(for: music, in: defaults)
        #expect(fresh == PlaybackSettings(repeatMode: .off, shuffle: false))
        #expect(fresh.playsNextAutomatically && fresh.ownPlaysNextAutomatically == nil)
        let chosen = PlaybackSettings(repeatMode: .all, shuffle: true, playsNextAutomatically: false)
        chosen.save(for: music, in: defaults)
        PlaybackSettings(repeatMode: .one).save(for: .all, in: defaults)
        #expect(PlaybackSettings.saved(for: music, in: defaults) == chosen)
        #expect(PlaybackSettings.saved(for: films, in: defaults) == PlaybackSettings())
        #expect(PlaybackSettings.saved(for: .all, in: defaults) == PlaybackSettings(repeatMode: .one))
        #expect(PlaybackSettings.saved(for: .unfiled, in: defaults) == PlaybackSettings())
        // A choice that can't be read keeps its default and the others are kept; anything else is ignored.
        defaults.set(Data(#"{"repeatMode":"forever","shuffle":true}"#.utf8), forKey: "playback." + films.key)
        #expect(PlaybackSettings.saved(for: films, in: defaults) == PlaybackSettings(shuffle: true))
        defaults.set("not settings", forKey: "playback." + films.key)
        #expect(PlaybackSettings.saved(for: films, in: defaults) == PlaybackSettings())
    }

    /// "Play next automatically" follows Settings until it is chosen for the list: Settings'
    /// "Play next video automatically" for videos, on for music. A choice made is the list's own,
    /// saved with it; the default never is.
    @Test func playNextAutomaticallyFollowsSettingsUntilTheListChoosesItsOwn() throws {
        let suite = "trice.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let films = LibraryScope.folder(UUID())
        var settings = PlaybackSettings.saved(for: films, in: defaults)
        settings.playsNextByDefault = false
        #expect(!settings.playsNextAutomatically, "Settings turned it off for videos")
        settings.save(for: films, in: defaults)
        #expect(PlaybackSettings.saved(for: films, in: defaults).ownPlaysNextAutomatically == nil,
                "the default isn't saved as the list's choice")
        settings.playsNextAutomatically = true
        #expect(settings.ownPlaysNextAutomatically == true && settings.playsNextAutomatically)
        settings.save(for: films, in: defaults)
        var read = PlaybackSettings.saved(for: films, in: defaults)
        read.playsNextByDefault = false
        #expect(read.playsNextAutomatically, "the list's own choice outlasts Settings")
        let data = try #require(defaults.data(forKey: "playback." + films.key))
        #expect(String(decoding: data, as: UTF8.self).contains(#""playsNext":true"#))
    }

    /// Lists saved before Settings had "Play next automatically" with every change to Repeat or
    /// Shuffle, on unless it was turned off. Off stays the list's own choice; on follows Settings,
    /// which is on until it is changed, so each list plays on as it did.
    @Test func listsSavedBeforeSettingsReadAsBefore() throws {
        let suite = "trice.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let off = LibraryScope.folder(UUID()), on = LibraryScope.folder(UUID())
        defaults.set(Data(#"{"repeatMode":"all","shuffle":true,"playsNextAutomatically":false}"#.utf8),
                     forKey: "playback." + off.key)
        defaults.set(Data(#"{"repeatMode":"one","shuffle":false,"playsNextAutomatically":true}"#.utf8),
                     forKey: "playback." + on.key)
        let turnedOff = PlaybackSettings.saved(for: off, in: defaults)
        #expect(turnedOff.repeatMode == .all && turnedOff.shuffle)
        #expect(turnedOff.ownPlaysNextAutomatically == false && !turnedOff.playsNextAutomatically)
        var followed = PlaybackSettings.saved(for: on, in: defaults)
        #expect(followed.repeatMode == .one && !followed.shuffle)
        #expect(followed.ownPlaysNextAutomatically == nil && followed.playsNextAutomatically, "as before")
        followed.playsNextByDefault = false
        #expect(!followed.playsNextAutomatically, "and from now on as Settings says")
    }

    // MARK: Changes while playing

    @Test func updatingDropsWhatLeftAndAddsWhatJoinedAtTheEndWithoutReordering() throws {
        let rock = Folder(name: "Rock", kind: .music)
        let jazz = Folder(name: "Jazz", kind: .music)
        let folders = [rock, jazz]
        let a = item("A", in: rock, added: 1), b = item("B", in: rock, added: 2), c = item("C", in: rock, added: 3)
        let d = item("D", in: rock, added: 4), hidden = item("Hidden by the search", in: rock, added: 5)
        let library = [a, b, c, d, hidden]
        var queue = try makeQueue(b, in: .folder(rock.id), [a, b, c, d], library: library, folders: folders)
        #expect(queue.items == [a.id, b.id, c.id, d.id])

        // Sorting or searching the list again changes nothing, and the song the search hid stays out.
        queue.update(library: library.reversed(), folders: folders)
        #expect(queue.items == [a.id, b.id, c.id, d.id] && queue.current == b.id && queue.currentIndex == 1)

        // C is removed from the library and D moves to Jazz: both leave. Two songs arrive in Rock and
        // join at the end, in the order they were added; a song in Jazz stays out until it moves in.
        var movedOut = d
        movedOut.folderID = jazz.id
        let newest = item("Newest", in: rock, added: 9), newer = item("Newer", in: rock, added: 8)
        var fromJazz = item("From Jazz", in: jazz, added: 0)
        queue.update(library: [a, b, movedOut, hidden, newest, newer, fromJazz], folders: folders)
        #expect(queue.items == [a.id, b.id, newer.id, newest.id] && queue.current == b.id)
        fromJazz.folderID = rock.id
        queue.update(library: [a, b, movedOut, hidden, newest, newer, fromJazz], folders: folders)
        #expect(queue.items == [a.id, b.id, newer.id, newest.id, fromJazz.id])

        // Shuffled, new items join at the end too.
        var shuffled = try makeQueue(a, in: .folder(rock.id), [a, b, c, d], folders: folders, shuffled: true)
        let order = shuffled.items
        shuffled.update(library: [a, b, c, d, newest], folders: folders)
        #expect(shuffled.items == order + [newest.id])

        // From All, a song moved into a folder of the other kind leaves a music queue.
        let films = Folder(name: "Films", kind: .video)
        let song1 = item("Song 1", "mp3"), song2 = item("Song 2", "mp3")
        var all = try makeQueue(song1, in: .all, [song1, song2], folders: [films])
        var filed = song2
        filed.folderID = films.id
        all.update(library: [song1, filed], folders: [films])
        #expect(all.items == [song1.id])

        // A folder's queue follows the folder's kind: changed to Video, its items count down.
        var renamed = rock
        renamed.kind = .video
        queue.update(library: [a, b, newest, newer, fromJazz], folders: [renamed, jazz])
        #expect(queue.kind == .video && queue.whenFinished(settings: PlaybackSettings()) == .countdown(newer.id, seconds: 5))
    }

    @Test func theItemPlayingPlaysOnWhenItLeavesAndLeavesTheQueueAfterwards() throws {
        let rock = Folder(name: "Rock", kind: .music)
        let jazz = Folder(name: "Jazz", kind: .music)
        let folders = [rock, jazz]
        let a = item("A", in: rock), b = item("B", in: rock), c = item("C", in: rock)
        var queue = try makeQueue(b, in: .folder(rock.id), [a, b, c], folders: folders)
        var movedOut = b
        movedOut.folderID = jazz.id
        queue.update(library: [a, movedOut, c], folders: folders)
        // B still plays, in its place between A and C.
        #expect(queue.current == b.id && queue.currentHasLeft && queue.items == [a.id, b.id, c.id])
        #expect(queue.nextItem(repeat: .off) == c.id)
        #expect(queue.advance(repeat: .off) == c.id)
        #expect(queue.items == [a.id, c.id] && queue.current == c.id && !queue.currentHasLeft)

        // Going back from an item that left goes to the one before it.
        var removed = try makeQueue(b, in: .folder(rock.id), [a, b, c], folders: folders)
        removed.update(library: [a, c], folders: folders)
        #expect(removed.goBack(at: 1, repeat: .off) == .play(a.id) && removed.items == [a.id, c.id])

        // An item that left never plays again: alone, it has no next item even with Repeat All.
        var alone = try makeQueue(b, in: .folder(rock.id), [b], folders: folders)
        alone.update(library: [], folders: folders)
        #expect(alone.nextItem(repeat: .all) == nil)
        #expect(alone.whenFinished(settings: PlaybackSettings(repeatMode: .all)) == .stop)

        // Moved back before another item played, it simply stays.
        var back = try makeQueue(b, in: .folder(rock.id), [a, b, c], folders: folders)
        back.update(library: [a, movedOut, c], folders: folders)
        back.update(library: [a, b, c], folders: folders)
        #expect(!back.currentHasLeft && back.items == [a.id, b.id, c.id])
        back.setShuffled(true)
        back.setShuffled(false)
        #expect(back.items == [a.id, b.id, c.id] && back.current == b.id)
    }

    // MARK: Where an item starts

    @Test func songsStartFromTheBeginningAndVideosResumeUntilFinished() {
        let music = Folder(name: "Music", kind: .music)
        let folders = [music]
        #expect(item("Film", position: 40).startPosition(among: folders) == 40)
        #expect(item("Song", "mp3", position: 40).startPosition(among: folders) == 0)
        #expect(item("Music video", in: music, position: 40).startPosition(among: folders) == 0)
        // Played past 95%, a video is finished: its credits needn't play.
        #expect(item("Film", position: 94.5).startPosition(among: folders) == 94.5)
        #expect(item("Film", position: 95).startPosition(among: folders) == 0)
        #expect(item("Clip", position: 9.4, duration: 10).startPosition(among: folders) == 9.4)
        #expect(item("Clip", position: 9.5, duration: 10).startPosition(among: folders) == 0)
        #expect(item("Film", position: .nan).startPosition(among: folders) == 0)
    }

    @Test func songsNeverKeepAPositionAndFilmsDo() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let source = temporary.appendingPathComponent("Clip.mp4")
        try Data([1, 2, 3, 4]).write(to: source)
        let library = try VideoLibrary(directory: temporary.appendingPathComponent("Library"))
        let music = try await library.createFolder(named: "Music", kind: .music)
        let song = try await library.importVideo(from: source, duration: 200, into: music.id)
        let film = try await library.importVideo(from: source, duration: 200)
        try await library.recordPlayback(song.id, at: 42)
        try await library.recordPlayback(film.id, at: 42)
        let saved = await library.allVideos()
        let playedSong = try #require(saved.first { $0.id == song.id })
        #expect(playedSong.position == 0 && playedSong.lastPlayedAt != nil)
        #expect(saved.first { $0.id == film.id }?.position == 42)
        // So a song never shows progress and never turns up in Continue Watching.
        #expect(LibraryScope.continueWatching.items(saved, folders: [music], order: .lastPlayed).map(\.id) == [film.id])
    }
}

/// Draws the same numbers for the same seed (SplitMix64), so a shuffle can be checked.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
