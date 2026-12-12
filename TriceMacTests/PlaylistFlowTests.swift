import AVFoundation
import Foundation
import Testing
import TriceCore
@testable import Trice

/// Wave 2's Library stream (#9: P2-1, P2-11, P1-4) with real media in the app's one player:
/// playlists that play their songs and never roll into a film, their changes undone and redone,
/// Play Next and Add to Queue, the queue opened again after a relaunch, each list's layout, and the
/// rows' pictures from the thumbnail cache.
@MainActor
@Suite(.serialized)
final class PlaylistFlowTests {
    private let root: URL
    private var directory: URL { root.appendingPathComponent("Library") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    // MARK: Playlists

    /// A playlist of two songs and a film between them: a song plays the playlist's songs one after
    /// the other and stops at their end, never rolling into the film; the film plays on its own.
    @Test func aPlaylistPlaysItsSongsAndNeverRollsIntoAFilm() async throws {
        let (model, _, songs, films) = try await library()
        let songA = try #require(model.items(in: songs).first { $0.title == "Song A" }).id
        let songB = try #require(model.items(in: songs).first { $0.title == "Song B" }).id
        let film = try #require(model.items(in: films).first).id
        let mix = try #require(try? await model.createPlaylist(named: "Mix", adding: [songA, film, songB]).get())
        let scope = LibraryScope.playlist(mix.id)
        #expect(model.items(in: scope).map(\.id) == [songA, film, songB], "the playlist's order")
        #expect(model.count(in: scope) == 3 && model.title(of: scope) == "Mix")
        #expect(model.videos.first { $0.id == film }?.folderID != nil, "each item stays in its folder")

        model.play(songA, in: scope, visible: model.items(in: scope))
        #expect(model.queue?.kind == .music && model.queue?.items == [songA, songB])
        try await until("the next song plays at once", within: 15) { model.nowPlaying == songB }
        try await until("and at their end playback stops", within: 15) { model.reachedEnd }
        #expect(model.nowPlaying == songB, "the film never plays after the songs")

        model.play(film, in: scope, visible: model.items(in: scope))
        #expect(model.queue?.items == [film], "a film plays the playlist's videos")
        model.stop()
    }

    /// Adding to a playlist, taking out, reordering, renaming, making and deleting one are each one
    /// change, which Undo takes back and Redo puts back.
    @Test func playlistChangesAreUndoneAndRedone() async throws {
        let (model, undo, songs, films) = try await library()
        let songA = try #require(model.items(in: songs).first { $0.title == "Song A" }).id
        let songB = try #require(model.items(in: songs).first { $0.title == "Song B" }).id
        let film = try #require(model.items(in: films).first).id

        let mix = try #require(try? await model.createPlaylist(named: "Mix", adding: [songA]).get())
        try await settle()
        #expect(undo.undoActionName == "New Playlist “Mix”")
        await model.addToPlaylist([film, songB, songA], playlist: mix.id)
        try await settle()
        #expect(model.playlist(mix.id)?.items == [songA, film, songB], "one already there isn't added twice")
        #expect(undo.undoActionName == "Add to Playlist “Mix”")
        await model.movePlaylistItems(mix.id, fromOffsets: [2], toOffset: 0)
        try await settle()
        #expect(model.playlist(mix.id)?.items == [songB, songA, film])
        // Move Up and Move Down, as the item's menu and the Item menu have them.
        #expect(!model.canShift([songB], in: mix.id, by: -1) && model.canShift([songB], in: mix.id, by: 1))
        await model.shiftPlaylistItems([film], in: mix.id, by: -1)
        try await settle()
        #expect(model.playlist(mix.id)?.items == [songB, film, songA])
        #expect(undo.undoActionName == "Reorder Playlist “Mix”")
        undo.undo()
        await model.changesSettled()
        #expect(model.playlist(mix.id)?.items == [songB, songA, film])
        await model.removeFromPlaylist([songA], playlist: mix.id)
        try await settle()
        #expect(model.playlist(mix.id)?.items == [songB, film])
        #expect(model.videos.contains { $0.id == songA }, "it stays in the library")

        undo.undo()
        await model.changesSettled()
        #expect(model.playlist(mix.id)?.items == [songB, songA, film], "Undo puts it back in its place")
        undo.undo()
        await model.changesSettled()
        #expect(model.playlist(mix.id)?.items == [songA, film, songB])
        undo.redo()
        await model.changesSettled()
        #expect(model.playlist(mix.id)?.items == [songB, songA, film])

        #expect(await model.renamePlaylist(try #require(model.playlist(mix.id)), to: "Evening") == nil)
        try await settle()
        await model.deletePlaylist(try #require(model.playlist(mix.id)))
        try await settle()
        #expect(model.playlists.isEmpty)
        undo.undo()
        await model.changesSettled()
        #expect(model.playlist(mix.id)?.name == "Evening" && model.playlist(mix.id)?.items == [songB, songA, film],
                "the playlist comes back with its items")
        undo.undo()
        await model.changesSettled()
        #expect(model.playlist(mix.id)?.name == "Mix")
    }

    /// Removing an item from the library takes it out of every playlist; Undo puts it back where it
    /// was in each.
    @Test func removingAnItemTakesItOutOfItsPlaylistsUntilUndo() async throws {
        let (model, undo, songs, films) = try await library()
        let songA = try #require(model.items(in: songs).first { $0.title == "Song A" }).id
        let songB = try #require(model.items(in: songs).first { $0.title == "Song B" }).id
        let film = try #require(model.items(in: films).first).id
        let mix = try #require(try? await model.createPlaylist(named: "Mix", adding: [songA, film, songB]).get())
        let evening = try #require(try? await model.createPlaylist(named: "Evening", adding: [film]).get())
        try await settle()
        await model.remove([film])
        try await settle()
        #expect(model.playlist(mix.id)?.items == [songA, songB] && model.playlist(evening.id)?.items == [])
        undo.undo()
        await model.changesSettled()
        #expect(model.playlist(mix.id)?.items == [songA, film, songB] && model.playlist(evening.id)?.items == [film])
    }

    // MARK: Play Next and Add to Queue

    /// With a song playing, Play Next and Add to Queue put songs from any list before the rest of the
    /// folder, in Music's order, and Next plays them; a film doesn't join a song's queue.
    @Test func playNextAndAddToQueuePlayBeforeTheListGoesOn() async throws {
        let (model, _, songs, films) = try await library(songSeconds: 8, extraSong: true)
        let songA = try #require(model.items(in: songs).first { $0.title == "Song A" }).id
        let songB = try #require(model.items(in: songs).first { $0.title == "Song B" }).id
        let extra = try #require(model.items(in: .unfiled).first { $0.title == "Extra" }).id
        let film = try #require(model.items(in: films).first).id
        #expect(model.queueTarget(for: [extra]) == nil, "nothing plays: no queue takes it, as in Music")

        model.play(songA, in: songs, visible: model.items(in: songs))
        #expect(model.queueTarget(for: [film]) == nil, "a film never joins music")
        model.addToQueue([extra])
        model.playNext([songB, film])
        #expect(model.upcoming.added == [songB, extra], "Play Next first, then Add to Queue, and no film")
        #expect(model.queuePosition?.contains("2 next") == true, "\(model.queuePosition ?? "")")
        model.next()
        #expect(model.nowPlaying == songB)
        model.next()
        #expect(model.nowPlaying == extra, "a song from Unfiled plays in the Music folder's queue")
        model.previous()
        #expect(model.nowPlaying == songB, "Previous goes back to the item before it")
        model.removeFromQueue([extra])
        #expect(model.upcoming.added.isEmpty)
        model.stop()
    }

    /// A song chosen Play Next while a film plays waits in the music set aside, and plays next when
    /// Resume Music plays the music on.
    @Test func playNextOfTheOtherKindGoesToTheQueueSetAside() async throws {
        let (model, _, songs, films) = try await library(songSeconds: 8, extraSong: true)
        let songA = try #require(model.items(in: songs).first { $0.title == "Song A" }).id
        let extra = try #require(model.items(in: .unfiled).first { $0.title == "Extra" }).id
        let film = try #require(model.items(in: films).first).id
        model.play(songA, in: songs, visible: model.items(in: songs))
        model.play(film, in: films, visible: model.items(in: films))
        #expect(model.setAside?.item == songA)
        #expect(model.queueTarget(for: [extra]) == .setAside)
        model.playNext([extra])
        #expect(model.setAside?.queue.added == [extra] && model.queue?.added.isEmpty == true)
        model.resumeSetAside()
        #expect(model.nowPlaying == songA)
        model.next()
        #expect(model.nowPlaying == extra)
        model.closeSetAside()
        model.stop()
    }

    // MARK: The queue kept between launches

    /// Quit with a song paused part of the way in and a song added: the next launch opens the player
    /// with them, paused at the same place, as Music does; the film set aside waits again too.
    @Test func theQueueIsOpenedAgainAfterARelaunch() async throws {
        let (songA, extra, film, songs, position) = try await quitWithASongQueued()
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(SavedPlayback.fileName).path))

        let reopened = LibraryModel(directory: directory)
        await reopened.load()
        #expect(reopened.nowPlaying == songA && reopened.queueRestoredAtLaunch)
        #expect(reopened.queue?.scope == songs && reopened.queue?.added == [extra])
        #expect(reopened.setAside?.item == film, "the film waits with Resume Video")
        try await until("the song is in the player, paused") { reopened.playback.isReady }
        #expect(!reopened.playback.isPlaying)
        #expect(abs(reopened.playback.currentTime - position) < 0.6, "at \(reopened.playback.currentTime), not \(position)")
        reopened.next()
        #expect(reopened.nowPlaying == extra && !reopened.queueRestoredAtLaunch)
        reopened.stop()
        reopened.closeSetAside()
        await reopened.prepareToQuit()
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(SavedPlayback.fileName).path),
                "with nothing playing, nothing is kept")
    }

    /// The first run: a film set aside for a song, which pauses part of the way in with a song added
    /// to its queue, then ⌘Q. Its model is gone once this returns, as the app is.
    private func quitWithASongQueued() async throws -> (UUID, UUID, UUID, LibraryScope, Double) {
        let (model, _, songs, films) = try await library(songSeconds: 8, extraSong: true)
        let songA = try #require(model.items(in: songs).first { $0.title == "Song A" }).id
        let extra = try #require(model.items(in: .unfiled).first { $0.title == "Extra" }).id
        let film = try #require(model.items(in: films).first).id
        model.play(film, in: films, visible: model.items(in: films))
        model.play(songA, in: songs, visible: model.items(in: songs))
        model.addToQueue([extra])
        try await until("the song plays a while") { model.playback.isPlaying && model.playback.currentTime > 1.5 }
        model.pause()
        try await until("it is paused") { !model.playback.isPlaying }
        let position = model.playback.currentTime
        await model.prepareToQuit()
        model.playback.unload()
        return (songA, extra, film, songs, position)
    }

    // MARK: Layout and pictures

    /// Each list keeps its own layout, rows or grid, as it keeps its order.
    @Test func eachListKeepsItsOwnLayout() async throws {
        let (model, _, songs, films) = try await library()
        #expect(model.layout(for: films) == .list, "rows at first")
        model.setLayout(.grid, for: films)
        #expect(model.layout(for: films) == .grid && model.layout(for: songs) == .list)
        let reopened = LibraryModel(directory: directory)
        await reopened.load()
        #expect(reopened.layout(for: films) == .grid)
        model.preferences.removeObject(forKey: LibraryModel.layoutKey(films))
    }

    /// The rows' pictures: a film without artwork has a frame made once, then every row and cell reads
    /// it from memory.
    @Test func theRowsPicturesComeFromTheThumbnailCache() async throws {
        let (model, _, _, films) = try await library()
        let film = try #require(model.items(in: films).first)
        let thumbnails = try #require(model.thumbnails)
        #expect(thumbnails.cached(film, maxPixels: ItemThumbnail.rowPixels) == nil)
        #expect(await thumbnails.image(for: film, maxPixels: ItemThumbnail.rowPixels) != nil)
        #expect(thumbnails.cached(film, maxPixels: ItemThumbnail.rowPixels) != nil, "kept in memory")
        #expect(model.artworkURL(for: film) != nil, "the frame is on disk, for Now Playing too")
        #expect(thumbnails.counts.framesMade == 1)
    }

    // MARK: Helpers

    /// A Music folder with two songs, A and B, a Video folder with a film, and with `extraSong` a song
    /// in Unfiled, with an undo manager such as the window's.
    private func library(songSeconds: Double = 1.5, extraSong: Bool = false) async throws
        -> (LibraryModel, UndoManager, LibraryScope, LibraryScope) {
        let model = LibraryModel(directory: directory)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        await model.load()
        let music = try #require(try? await model.createFolder(named: "Songs", kind: .music).get())
        let videos = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        var songs: [URL] = []
        for name in ["Song A", "Song B"] {
            let file = root.appendingPathComponent(name + ".m4a")
            try writeTone(to: file, seconds: songSeconds)
            songs.append(file)
        }
        await model.importFiles(songs, into: music.id)
        let film = root.appendingPathComponent("Film.mp4")
        try await makeTestMovie(at: film, seconds: 4)
        await model.importFiles([film], into: videos.id)
        if extraSong {
            let file = root.appendingPathComponent("Extra.m4a")
            try writeTone(to: file, seconds: songSeconds)
            await model.importFiles([file])
        }
        #expect(model.problem == nil && model.backgroundProblem == nil, "\(model.problem ?? "")")
        try await settle()
        undo.removeAllActions()
        return (model, undo, .folder(music.id), .folder(videos.id))
    }

    /// A quiet 440 Hz tone in both channels, encoded to AAC.
    private func writeTone(to url: URL, seconds: Double) throws {
        let rate = 44_100.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                                               AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000],
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<2 {
            let data = try #require(buffer.floatChannelData?[channel])
            for index in 0..<Int(frames) { data[index] = Float(0.1 * sin(2 * .pi * 440 * Double(index) / rate)) }
        }
        try file.write(from: buffer)
    }

    /// Lets the run loop end the undo group of what was just done, as a pass of the event loop does.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    private func until(_ what: Comment, within seconds: Double = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < deadline, what)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
