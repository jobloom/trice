import AppKit
import AVFoundation
import Foundation
import Testing
import TriceCore
@testable import Trice

/// Settings (#9, P1-9) with real media in the app's one player and the stand-in YouTube of debug
/// builds: "Play next video automatically", the skip interval, and what a download saves for each
/// kind of folder and the quality it starts with. Each choice is kept, and the menus and keys
/// follow it.
@MainActor
@Suite(.serialized)
final class SettingsTests {
    private let root: URL
    private let suite = "trice.tests.settings." + UUID().uuidString
    private let preferences: UserDefaults

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        preferences = try #require(UserDefaults(suiteName: suite))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    /// The choices start as Trice always played, are kept as they are made, and are read again at
    /// the next launch; a skip interval Settings doesn't offer reads as the default.
    @Test func choicesAreKeptForTheNextLaunch() {
        let model = LibraryModel(directory: root.appendingPathComponent("Library"), preferences: preferences)
        #expect(model.playsNextVideoAutomatically && model.skipInterval == 10)
        model.setPlaysNextVideoAutomatically(false)
        model.setSkipInterval(30)
        let relaunched = LibraryModel(directory: root.appendingPathComponent("Library"), preferences: preferences)
        #expect(!relaunched.playsNextVideoAutomatically && relaunched.skipInterval == 30)
        preferences.set(7, forKey: LibraryModel.skipIntervalKey)
        #expect(LibraryModel(directory: root, preferences: preferences).skipInterval == 10)
    }

    /// ← and →, the Controls menu and a song's buttons skip as far as Settings says.
    @Test func skipsGoAsFarAsSettingsSays() async throws {
        let (model, films, _) = try await library(filmSeconds: 40)
        let film = try #require(model.items(in: films).first).id
        model.play(film, in: films, visible: model.items(in: films))
        try await until("the film plays") { model.playback.isReady && model.playback.isPlaying }
        model.pause()
        let start = model.playback.currentTime
        model.setSkipInterval(30)
        model.skipForward()
        try await until("it skipped 30 seconds") { abs(model.playback.currentTime - (start + 30)) < 0.5 }
        model.setSkipInterval(5)
        model.skipBack()
        try await until("and 5 back") { abs(model.playback.currentTime - (start + 25)) < 0.5 }
        model.stop()
    }

    /// Off in Settings, a finished video only offers the next one, in every list of videos without a
    /// choice of its own; music still plays on. A list's own choice, made in the player, outlasts it.
    @Test func playNextVideoAutomaticallyIsEveryVideoListsDefault() async throws {
        let (model, films, songs) = try await library(filmSeconds: 2, films: 2)
        model.setPlaysNextVideoAutomatically(false)
        let items = model.items(in: films)
        model.play(items[0].id, in: films, visible: items)
        #expect(!model.playbackSettings.playsNextAutomatically, "the list follows Settings")
        try await until("the next video is offered") { model.upNext != nil }
        #expect(model.upNext?.video.id == items[1].id && model.upNext?.startsAt == nil, "with no countdown")

        // Turned on for this list in the player: its own choice, kept, whatever Settings says.
        model.setPlaysNextAutomatically(true)
        #expect(PlaybackSettings.saved(for: films, in: preferences).ownPlaysNextAutomatically == true)
        model.stop()
        model.play(items[0].id, in: films, visible: items)
        #expect(model.playbackSettings.playsNextAutomatically)
        try await until("Up Next counts down") { model.upNext?.startsAt != nil }
        model.stop()

        // Music plays on whatever the video setting says.
        let tracks = model.items(in: songs)
        model.play(tracks[0].id, in: songs, visible: tracks)
        #expect(model.playbackSettings.playsNextAutomatically)
        try await until("the next song plays at once") { model.nowPlaying == tracks[1].id }
        #expect(model.upNext == nil)
        model.stop()
    }

    /// Turned off while a video plays, the setting stops its list from counting down; turned on,
    /// the list counts down again.
    @Test func changingTheSettingReachesTheListPlaying() async throws {
        let (model, films, _) = try await library(filmSeconds: 3, films: 2)
        let items = model.items(in: films)
        model.play(items[0].id, in: films, visible: items)
        #expect(model.playbackSettings.playsNextAutomatically)
        model.setPlaysNextVideoAutomatically(false)
        #expect(!model.playbackSettings.playsNextAutomatically)
        #expect(PlaybackSettings.saved(for: films, in: preferences).ownPlaysNextAutomatically == nil,
                "Settings' choice isn't saved as the list's own")
        model.setPlaysNextVideoAutomatically(true)
        #expect(model.playbackSettings.playsNextAutomatically)
        model.stop()
    }

    /// Settings' download choices: a Music folder starts with the video once Settings says so, a
    /// Video folder with the sound alone, and the video quality is the one Settings chose, or the
    /// best below it, until another is chosen when downloading. Kept for the next launch.
    @Test func downloadsStartAsSettingsSays() async throws {
        UITestYouTube.startPreparing()
        let settings = DownloadSettings(persistent: false)
        settings.acceptNotice()
        let model = LibraryModel(directory: root.appendingPathComponent("Library"), preferences: preferences)
        await model.load()
        let library = try #require(model.openLibrary)
        let engine = try DownloadEngine(library: library, routingRequestsThrough: UITestYouTube.self,
                                        noticeAccepted: { settings.isNoticeAccepted })
        let downloads = DownloadsModel(engine: engine, settings: settings, library: model.downloadsLibrary,
                                       notices: DownloadNotices(enabled: false), finished: { _ in })
        model.downloads = downloads
        let music = try #require(try? await model.createFolder(named: "Music", kind: .music).get())
        let films = try #require(try? await model.createFolder(named: "Films", kind: .video).get())

        // At first: the sound alone into Music, the video elsewhere, in the best quality.
        downloads.prepare(destination: music.id, kind: .music)
        #expect(downloads.audioOnly)
        downloads.prepare(destination: films.id, kind: .video)
        #expect(!downloads.audioOnly)
        downloads.prepare(destination: nil, kind: nil, links: [try #require(YouTubeLink(UITestYouTube.videoID))])
        try await until("the video is found") { downloads.found != nil }
        #expect(downloads.chosenQuality?.label == "720p", "the best")
        downloads.clearLookup()

        downloads.defaults.musicAudioOnly = false
        downloads.defaults.videoAudioOnly = true
        downloads.defaults.quality = "480p"
        downloads.prepare(destination: music.id, kind: .music)
        #expect(!downloads.audioOnly, "Music folders: Video")
        downloads.prepare(destination: films.id, kind: .video)
        #expect(downloads.audioOnly, "Video folders: Audio only")
        downloads.prepare(destination: music.id, kind: .music, links: [try #require(YouTubeLink(UITestYouTube.videoID))])
        try await until("the video is found again") { downloads.found != nil }
        #expect(downloads.chosenQuality?.label == "360p", "the best one below 480p")
        // Another quality chosen when downloading becomes the one Settings shows.
        downloads.chosenQualityID = try #require(downloads.found?.qualities.first { $0.label == "720p" }).id
        downloads.startDownload()
        #expect(downloads.defaults.quality == "720p")
        downloads.cancel()
        downloads.clearLookup()

        let kept = settings.defaults
        #expect(kept == DownloadDefaults(musicAudioOnly: false, videoAudioOnly: true, quality: "720p"))
        let reopened = DownloadsModel(engine: engine, settings: settings, library: model.downloadsLibrary,
                                      notices: DownloadNotices(enabled: false), finished: { _ in })
        #expect(reopened.defaults == kept, "and read again at the next launch")
        try await until("the download stopped") { downloads.active == nil }
        model.downloads = nil
    }

    /// In the Settings window a control with the focus takes Space and the arrows, as with Full
    /// Keyboard Access in any Mac app; elsewhere Space still goes to Controls > Play/Pause.
    @Test func aFocusedControlInSettingsTakesSpace() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            SettingsWindow.mark(nil)
            window.close()
        }
        let checkbox = FocusableCheckbox(checkboxWithTitle: "Play next video automatically", target: nil, action: nil)
        checkbox.frame = NSRect(x: 10, y: 10, width: 260, height: 24)
        window.contentView?.addSubview(checkbox)
        window.makeKeyAndOrderFront(nil)
        #expect(window.makeFirstResponder(checkbox))
        SettingsWindow.mark(window)
        for (characters, code) in [(" ", UInt16(49)), ("\u{F701}", UInt16(125))] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil,
                                                      characters: characters, charactersIgnoringModifiers: characters,
                                                      isARepeat: false, keyCode: code))
            #expect(TextEditingKeys.handle(event), "the focused control takes it")
        }
        #expect(checkbox.keys == [" ", "\u{F701}"])

        // Any other window: Space is Controls > Play/Pause's, and never reaches the control.
        SettingsWindow.mark(nil)
        let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, characters: " ",
                                                  charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        _ = TextEditingKeys.handle(space)
        #expect(checkbox.keys.count == 2)
    }

    // MARK: Helpers

    /// A library with a Video folder of `films` generated films and a Music folder of two songs.
    private func library(filmSeconds: Double, films count: Int = 1) async throws -> (LibraryModel, LibraryScope, LibraryScope) {
        let model = LibraryModel(directory: root.appendingPathComponent("Library"), preferences: preferences)
        await model.load()
        let videos = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        let music = try #require(try? await model.createFolder(named: "Songs", kind: .music).get())
        var films: [URL] = []
        for index in 1...count {
            let file = root.appendingPathComponent("Film \(index).mp4")
            try await makeTestMovie(at: file, seconds: filmSeconds)
            films.append(file)
        }
        await model.importFiles(films, into: videos.id)
        var songs: [URL] = []
        for name in ["Song A", "Song B"] {
            let file = root.appendingPathComponent(name + ".m4a")
            try writeTone(to: file, seconds: 1.5)
            songs.append(file)
        }
        await model.importFiles(songs, into: music.id)
        return (model, .folder(videos.id), .folder(music.id))
    }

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
            for index in 0..<Int(frames) { data[index] = Float(0.2 * sin(2 * .pi * 440 * Double(index) / rate)) }
        }
        try file.write(from: buffer)
    }

    private func until(_ what: Comment, within seconds: Double = 15, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < deadline, what)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// A checkbox that takes the keyboard focus, as one does with Full Keyboard Access, and records the
/// keys it gets.
private final class FocusableCheckbox: NSButton {
    private(set) var keys: [String] = []

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) { keys.append(event.characters ?? "") }
}
