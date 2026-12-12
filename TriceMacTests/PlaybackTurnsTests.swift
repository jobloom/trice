import AppKit
import AVFoundation
import AVKit
import Foundation
import Testing
import TriceCore
@testable import Trice

/// The Playback stream of #9 with real media in the app's one player: music and video take turns
/// without losing anything, the sleep timer and Stop After Current Item, Even Loudness, a film's
/// own subtitles with Undo and Get Info, and the keys and clicks the player takes.
@MainActor
@Suite(.serialized)
final class PlaybackTurnsTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    // MARK: Music and video take turns

    /// A video started while a song plays pauses the song and keeps it, with its queue, its list's
    /// Repeat and where it was; Resume Music plays it on from there, and sets the video aside in turn.
    @Test func aVideoSetsTheMusicAsideAndResumeMusicPlaysItOn() async throws {
        let (model, songs, films) = try await library()
        let songA = try #require(model.items(in: songs).first).id
        let film = try #require(model.items(in: films).first).id
        model.play(songA, in: songs, visible: model.items(in: songs))
        model.setRepeat(.all)
        try await until("the song plays a while") { model.playback.isPlaying && model.playback.currentTime > 1.2 }
        let stopped = model.playback.currentTime

        model.play(film, in: films, visible: model.items(in: films))
        #expect(model.nowPlaying == film && model.queue?.kind == .video)
        let aside = try #require(model.setAside, "the song is set aside")
        #expect(aside.item == songA && aside.kind == .music && aside.queue.scope == songs)
        #expect(abs(aside.position - stopped) < 0.6, "at \(aside.position), stopped at \(stopped)")
        #expect(aside.settings.repeatMode == .all && model.playbackSettings.repeatMode == .off, "each list keeps its own")
        try await until("the film plays") { model.playback.isPlaying && model.playback.videoID == film }

        model.resumeSetAside()
        #expect(model.nowPlaying == songA && model.queue?.scope == songs && model.playbackSettings.repeatMode == .all)
        try await until("the song plays on") {
            model.playback.isReady && model.playback.isPlaying && model.playback.videoID == songA
        }
        #expect(abs(model.playback.currentTime - aside.position) < 0.8, "from where it stopped")
        let film2 = try #require(model.setAside, "the film is set aside in turn")
        #expect(film2.item == film && film2.kind == .video)
        #expect(model.queue?.items.count == 2, "the same queue: both songs")

        model.closeSetAside()
        #expect(model.setAside == nil)
        model.setRepeat(.off)
        model.stop()
    }

    /// The music waits while the video plays to its end and after the player is closed; choosing
    /// another song is choosing another item in the music, which replaces what was set aside.
    @Test func theMusicWaitsUntilItIsResumedOrAnotherSongIsChosen() async throws {
        let (model, songs, films) = try await library(filmSeconds: 1.5)
        let items = model.items(in: songs)
        model.play(items[0].id, in: songs, visible: items)
        try await until("the song plays") { model.playback.isPlaying }
        let film = try #require(model.items(in: films).first).id
        model.play(film, in: films, visible: model.items(in: films))
        try await until("the film ends: the end of its list") { model.reachedEnd }
        #expect(model.setAside?.item == items[0].id, "the song still waits")
        model.stop()
        #expect(model.setAside?.item == items[0].id, "also once the player is closed")
        #expect(model.nowPlaying == nil)

        model.play(items[1].id, in: songs, visible: items)
        #expect(model.setAside == nil && model.nowPlaying == items[1].id)
        model.stop()
    }

    /// Music started while a video plays keeps the video's place the same way, and in the catalog.
    @Test func musicSetsTheVideoAsideAtItsPlace() async throws {
        let (model, songs, films) = try await library(filmSeconds: 6)
        let film = try #require(model.items(in: films).first).id
        model.play(film, in: films, visible: model.items(in: films))
        try await until("the film plays a while") { model.playback.isPlaying && model.playback.currentTime > 1.5 }
        let song = try #require(model.items(in: songs).first).id
        model.play(song, in: songs, visible: model.items(in: songs))
        let aside = try #require(model.setAside)
        #expect(aside.item == film && aside.kind == .video && aside.position > 1.4)
        try await until("its place is saved as at a pause") { (model.videos.first { $0.id == film }?.position ?? 0) > 1.4 }

        model.resumeSetAside()
        try await until("Resume Video plays it on") {
            model.playback.isReady && model.playback.isPlaying && model.playback.videoID == film
        }
        #expect(abs(model.playback.currentTime - aside.position) < 0.8)
        #expect(model.setAside?.item == song)
        model.stop()
        model.closeSetAside()
    }

    /// An item set aside that leaves the library leaves the mini player too.
    @Test func whatWasSetAsideGoesWithItsItem() async throws {
        let (model, songs, films) = try await library()
        let song = try #require(model.items(in: songs).first).id
        model.play(song, in: songs, visible: model.items(in: songs))
        let film = try #require(model.items(in: films).first).id
        model.play(film, in: films, visible: model.items(in: films))
        #expect(model.setAside?.item == song)
        await model.remove([song])
        #expect(model.setAside == nil)
        #expect(model.nowPlaying == film, "what plays plays on")
        model.stop()
    }

    // MARK: Sleep timer

    @Test func theSleepTimerFadesOutAndPauses() async throws {
        let (model, songs, _) = try await library(songSeconds: 8)
        let song = try #require(model.items(in: songs).first).id
        model.play(song, in: songs, visible: model.items(in: songs))
        try await until("the song plays") { model.playback.isPlaying }
        model.setSleepTimer(after: .milliseconds(1500))
        guard case .at = model.sleepTimer else { Issue.record("the timer is set"); return }
        #expect(model.sleepTimerDescription?.hasPrefix("Stops at") == true)
        try await until("it pauses", within: 6) { !model.playback.isPlaying }
        #expect(model.sleepTimer == nil && model.nowPlaying == song, "paused, not closed")
        #expect(model.playback.player.volume == model.volume, "the person's volume is untouched")

        model.setSleepTimer(after: .seconds(600))
        model.setSleepTimer(after: nil)
        #expect(model.sleepTimer == nil, "Off")
        model.stop()
    }

    /// Stop After Current Item: the song ends and playback stops there, offering the next one.
    @Test func stopAfterCurrentItemStopsAndOffersTheNext() async throws {
        let (model, songs, _) = try await library(songSeconds: 1.5)
        let items = model.items(in: songs)
        model.play(items[0].id, in: songs, visible: items)
        model.setStopsAfterCurrentItem(true)
        #expect(model.sleepTimer == .endOfItem && model.sleepTimerDescription == "Stops after this item")
        try await until("the song ends and the next is offered") { model.upNext != nil }
        #expect(model.upNext?.video.id == items[1].id && model.upNext?.startsAt == nil)
        #expect(model.sleepTimer == nil, "it acts once")
        try await Task.sleep(for: .seconds(2))
        #expect(model.nowPlaying == items[0].id, "nothing starts on its own")
        model.playUpNext()
        #expect(model.nowPlaying == items[1].id)
        // Closing the player ends a Stop After Current Item that is still waiting.
        model.setStopsAfterCurrentItem(true)
        model.stop()
        #expect(model.sleepTimer == nil)
    }

    // MARK: Even Loudness

    /// A loud song is measured once and turned down to YouTube's loudness, wherever it is filed;
    /// a film without sound has no loudness and plays as it is, and Even Loudness off plays
    /// everything as it is.
    @Test func evenLoudnessTurnsLoudSongsDown() async throws {
        let (model, songs, films) = try await library(amplitude: 0.9)
        defer { model.setEvenLoudness(true) }
        model.setEvenLoudness(true)
        let song = try #require(model.items(in: songs).first)
        try await until("its loudness is measured") { model.videos.first { $0.id == song.id }?.loudness != nil }
        // A refresh of the lists, as an import makes, keeps a loudness not written yet.
        await model.refresh()
        let loudness = try #require(model.videos.first { $0.id == song.id }?.loudness)
        // A 997 Hz sine at 0.9 of full scale in both channels: 20 log10(0.9) = -0.92 LUFS.
        #expect(abs(loudness - -0.92) < 0.6, "\(loudness)")
        await model.loudnessSettled()
        let reopened = LibraryModel(directory: root.appendingPathComponent("Library"))
        await reopened.load()
        #expect(reopened.videos.first { $0.id == song.id }?.loudness == loudness, "kept in the catalog")

        model.play(song.id, in: songs, visible: model.items(in: songs))
        try await until("the song is ready") { model.playback.isReady }
        let expected = Loudness.gain(for: loudness)
        #expect(expected < 0.3)
        try await until("its volume is turned down") { self.mixVolume(model) == expected }
        model.setEvenLoudness(false)
        try await until("off, it plays as it is") { model.playback.player.currentItem?.audioMix == nil }
        model.setEvenLoudness(true)
        try await until("on again") { self.mixVolume(model) == expected }

        let film = try #require(model.items(in: films).first).id
        model.play(film, in: films, visible: model.items(in: films))
        try await until("the film is ready") { model.playback.isReady && model.playback.videoID == film }
        #expect(model.playback.player.currentItem?.audioMix == nil, "a film without sound plays as it is")
        #expect(model.videos.first { $0.id == film }?.loudness == nil)

        // A music video in a Video folder is evened out too.
        guard case let .folder(filmsFolder) = films else { return }
        await model.move([song.id], to: filmsFolder)
        model.play(song.id, in: films, visible: model.items(in: films))
        try await until("it plays as a video") { model.playback.isReady && model.playback.videoID == song.id }
        try await until("turned down all the same") { self.mixVolume(model) == expected }
        model.stop()
        model.closeSetAside()
    }

    private func mixVolume(_ model: LibraryModel) -> Float? {
        guard let parameters = model.playback.player.currentItem?.audioMix?.inputParameters.first else { return nil }
        var start: Float = -1, end: Float = -1
        var range = CMTimeRange()
        _ = parameters.getVolumeRamp(for: .zero, startVolume: &start, endVolume: &end, timeRange: &range)
        return start
    }

    // MARK: A film's own subtitles

    /// Add Subtitles… is one change, which Edit > Undo takes back and Redo puts back; Get Info's
    /// Remove too.
    @Test func addingAndRemovingSubtitlesIsUndone() async throws {
        let (model, _, films) = try await library()
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let film = try #require(model.items(in: films).first)
        let file = root.appendingPathComponent("Film.fr.srt")
        try Data("1\n00:00:00,100 --> 00:00:00,900\nBonjour tout le monde, comment allez-vous ?\n".utf8).write(to: file)
        #expect(await model.addSubtitles([file], to: film.id) == nil)
        let added = try #require(model.videos.first { $0.id == film.id })
        #expect(added.subtitles.map(\.language) == ["fr"])
        try await Task.sleep(for: .milliseconds(50))
        #expect(undo.undoActionName == "Add Subtitles")
        undo.undo()
        await model.changesSettled()
        #expect(model.videos.first { $0.id == film.id }?.subtitles.isEmpty == true)
        try await Task.sleep(for: .milliseconds(50))
        undo.redo()
        await model.changesSettled()
        #expect(model.videos.first { $0.id == film.id }?.subtitles == added.subtitles)

        // Get Info's Remove, saved with the sheet, and undone with it.
        try await Task.sleep(for: .milliseconds(50))
        #expect(await model.editDetails(of: added, title: added.title, artist: "", folderID: added.folderID, subtitles: []) == nil)
        #expect(model.videos.first { $0.id == film.id }?.subtitles.isEmpty == true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(undo.undoActionName == "Info Changes")
        undo.undo()
        await model.changesSettled()
        #expect(model.videos.first { $0.id == film.id }?.subtitles == added.subtitles)
        #expect(model.videos.first { $0.id == film.id }?.shownSubtitle == added.shownSubtitle)
    }

    /// A file that isn't subtitles, or subtitles for a song, are refused with the reason.
    @Test func subtitlesThatCantBeAddedSayWhy() async throws {
        let (model, songs, films) = try await library()
        let film = try #require(model.items(in: films).first)
        let song = try #require(model.items(in: songs).first)
        let broken = root.appendingPathComponent("Broken.srt")
        try Data("not subtitles".utf8).write(to: broken)
        #expect(await model.addSubtitles([broken], to: film.id)?.contains("could not be read") == true)
        let good = root.appendingPathComponent("Song.srt")
        try Data("1\n00:00:00,100 --> 00:00:00,900\nla la la\n".utf8).write(to: good)
        #expect(await model.addSubtitles([good], to: song.id)?.contains("videos, not to sound files") == true)
        model.problem = nil
    }

    // MARK: Keys and clicks

    /// ⌥⌘← and ⌥⌘→ reach the menus as ← and →, and ↑ and ↓ on the video as ⌘↑ and ⌘↓.
    @Test func keysThatDoWhatAShortcutDoesReachItsMenuItem() async throws {
        #expect(TextEditingKeys.isOnPlayer(AVPlayerView()))
        let player = AVPlayerView()
        let inside = NSView()
        player.addSubview(inside)
        #expect(TextEditingKeys.isOnPlayer(inside), "a view inside the player")
        #expect(!TextEditingKeys.isOnPlayer(NSTextView()) && !TextEditingKeys.isOnPlayer(nil))

        let menu = NSMenu(title: "Test")
        let target = MenuTarget()
        for shortcut in [Shortcuts.volumeUp, Shortcuts.skipBack] {
            let item = NSMenuItem(title: shortcut.title, action: #selector(MenuTarget.run(_:)),
                                  keyEquivalent: String(shortcut.press.menuCharacter))
            item.keyEquivalentModifierMask = shortcut.press.modifiers.contains(.command) ? .command : []
            item.target = target
            menu.addItem(item)
        }
        let up = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                                               timestamp: 0, windowNumber: 0, context: nil, characters: "\u{F700}",
                                               charactersIgnoringModifiers: "\u{F700}", isARepeat: false, keyCode: 126))
        let volumeUp = try #require(up.pressing(Shortcuts.volumeUp.press))
        #expect(volumeUp.modifierFlags.contains(.command) && volumeUp.keyCode == 126)
        #expect(menu.performKeyEquivalent(with: volumeUp))
        let back = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                                                 modifierFlags: [.option, .command, .numericPad, .function], timestamp: 0,
                                                 windowNumber: 0, context: nil, characters: "\u{F702}",
                                                 charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123))
        #expect(!menu.performKeyEquivalent(with: back), "⌥⌘← itself is no menu item's")
        #expect(menu.performKeyEquivalent(with: try #require(back.pressing(Shortcuts.skipBack.press))))
        // A menu runs its action a moment after claiming a key.
        try await Task.sleep(for: .milliseconds(300))
        #expect(target.performed == [Shortcuts.volumeUp.title, Shortcuts.skipBack.title])
    }

    /// A double-click on the video goes full screen; on the player's control bar it is the
    /// player's own. The player gets one such recognizer, however often it is shown.
    @Test func aDoubleClickOnTheVideoGoesFullScreen() {
        let view = AVPlayerView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        FullScreenOnDoubleClick.attach(to: view)
        FullScreenOnDoubleClick.attach(to: view)
        let recognizers = view.gestureRecognizers.compactMap { $0 as? FullScreenOnDoubleClick }
        #expect(recognizers.count == 1 && recognizers.first?.numberOfClicksRequired == 2)
        #expect(recognizers.first?.delaysPrimaryMouseButtonEvents == false, "single clicks reach the player at once")
        let bottom = view.isFlipped ? 350.0 : 10.0
        let middle = 180.0
        #expect(!FullScreenOnDoubleClick.isOnVideo(CGPoint(x: 320, y: bottom), in: view), "the control bar")
        #expect(FullScreenOnDoubleClick.isOnVideo(CGPoint(x: 320, y: middle), in: view))
    }

    // MARK: Helpers

    /// A Music folder with two songs, A and B, tones of `songSeconds` at `amplitude`, and a Video
    /// folder with a silent film of `filmSeconds`.
    private func library(songSeconds: Double = 4, filmSeconds: Double = 4, amplitude: Double = 0.25) async throws
        -> (LibraryModel, LibraryScope, LibraryScope) {
        let model = LibraryModel(directory: root.appendingPathComponent("Library"))
        await model.load()
        let music = try #require(try? await model.createFolder(named: "Songs", kind: .music).get())
        let videos = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        var songs: [URL] = []
        for name in ["Song A", "Song B"] {
            let file = root.appendingPathComponent(name + ".m4a")
            try writeTone(to: file, seconds: songSeconds, amplitude: amplitude)
            songs.append(file)
        }
        await model.importFiles(songs, into: music.id)
        let film = root.appendingPathComponent("Film.mp4")
        try await makeTestMovie(at: film, seconds: filmSeconds)
        await model.importFiles([film], into: videos.id)
        #expect(model.problem == nil, "\(model.problem ?? "")")
        return (model, .folder(music.id), .folder(videos.id))
    }

    /// A 997 Hz tone in both channels, encoded to AAC.
    private func writeTone(to url: URL, seconds: Double, amplitude: Double) throws {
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
            for index in 0..<Int(frames) { data[index] = Float(amplitude * sin(2 * .pi * 997 * Double(index) / rate)) }
        }
        try file.write(from: buffer)
    }

    private func until(_ what: Comment, within seconds: Double = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < deadline, what)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// Records which menu items run.
private final class MenuTarget: NSObject {
    private(set) var performed: [String] = []

    @objc func run(_ sender: NSMenuItem) { performed.append(sender.title) }
}
