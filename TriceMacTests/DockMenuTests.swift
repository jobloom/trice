import AppKit
import AVFoundation
import Foundation
import Testing
import TriceCore
@testable import Trice

/// The Dock icon's menu (#9, P2-9), with real songs and a film in the app's one player: it names
/// what plays, and its Play or Pause, Next and Previous act on it, as Music's do; Resume Music is there
/// while a film plays; with nothing playing, Play plays the item selected in the window.
@MainActor
@Suite(.serialized)
final class DockMenuTests {
    private let root: URL
    private let suite = "trice.tests.dock." + UUID().uuidString

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    @Test func itNamesWhatPlaysAndPlaysPausesAndChangesTheItem() async throws {
        let (model, songs, _) = try await library()
        let tracks = model.items(in: songs)
        #expect(DockMenu.make(model: model, playSelected: nil) == nil, "nothing to play: macOS's own items only")

        model.play(tracks[0].id, in: songs, visible: tracks)
        try await until("the song plays") { model.playback.isPlaying }
        var menu = try #require(DockMenu.make(model: model, playSelected: nil))
        #expect(titles(menu) == ["Now Playing", "Song A", "Songs", "", "Pause", "Next", "Previous"])
        #expect(!item("Song A", in: menu).isEnabled && item("Next", in: menu).isEnabled)

        try perform("Pause", in: menu)
        try await until("it pauses") { !model.playback.isPlaying }
        menu = try #require(DockMenu.make(model: model, playSelected: nil))
        #expect(titles(menu).contains("Play"), "Pause becomes Play")
        try perform("Play", in: menu)
        try await until("it plays again") { model.playback.isPlaying }

        try perform("Next", in: menu)
        #expect(model.nowPlaying == tracks[1].id, "Next plays the next song")
        menu = try #require(DockMenu.make(model: model, playSelected: nil))
        #expect(titles(menu).contains("Song B") && !item("Next", in: menu).isEnabled, "the last song: nothing next")
        try perform("Previous", in: menu)
        #expect(model.nowPlaying == tracks[0].id, "Previous goes back within the first 3 seconds")
        model.stop()
    }

    /// A film played while a song plays sets the song aside: the Dock menu names the film and offers
    /// Resume Music, which plays the song on.
    @Test func itOffersTheMusicSetAside() async throws {
        let (model, songs, films) = try await library()
        let tracks = model.items(in: songs)
        model.play(tracks[0].id, in: songs, visible: tracks)
        try await until("the song plays") { model.playback.isPlaying }
        let film = try #require(model.items(in: films).first)
        model.play(film.id, in: films, visible: model.items(in: films))
        let menu = try #require(DockMenu.make(model: model, playSelected: nil))
        #expect(titles(menu).contains("Film") && titles(menu).last == "Resume Music: Song A")
        try perform("Resume Music: Song A", in: menu)
        #expect(model.nowPlaying == tracks[0].id && model.setAside?.item == film.id)
        model.closeSetAside()
        model.stop()
    }

    /// With nothing in the player, Play plays what is selected; the app's delegate gives the Dock the
    /// menu.
    @Test func withNothingPlayingPlayPlaysTheSelection() async throws {
        let (model, songs, _) = try await library()
        var played = false
        let menu = try #require(DockMenu.make(model: model, playSelected: { played = true }))
        #expect(titles(menu) == ["Play"])
        try perform("Play", in: menu)
        #expect(played)
        #expect(model.items(in: songs).count == 2)
        // The app's own delegate: nothing plays in the test host, and nothing is selected.
        #expect(AppDelegate().applicationDockMenu(NSApp) == nil)
    }

    // MARK: Helpers

    private func titles(_ menu: NSMenu) -> [String] { menu.items.map(\.title) }

    private func item(_ title: String, in menu: NSMenu) -> NSMenuItem {
        menu.items.first { $0.title == title } ?? NSMenuItem()
    }

    private func perform(_ title: String, in menu: NSMenu) throws {
        let index = try #require(menu.items.firstIndex { $0.title == title }, "\(title) is in \(titles(menu))")
        menu.performActionForItem(at: index)
    }

    /// A library with a Music folder of two songs, long enough to keep playing, and a Video folder
    /// with a film.
    private func library() async throws -> (LibraryModel, LibraryScope, LibraryScope) {
        let preferences = try #require(UserDefaults(suiteName: suite))
        let model = LibraryModel(directory: root.appendingPathComponent("Library"), preferences: preferences)
        await model.load()
        let music = try #require(try? await model.createFolder(named: "Songs", kind: .music).get())
        let videos = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        var songs: [URL] = []
        for name in ["Song A", "Song B"] {
            let file = root.appendingPathComponent(name + ".m4a")
            try writeTone(to: file, seconds: 20)
            songs.append(file)
        }
        await model.importFiles(songs, into: music.id)
        let film = root.appendingPathComponent("Film.mp4")
        try await makeTestMovie(at: film, seconds: 4)
        await model.importFiles([film], into: videos.id)
        return (model, .folder(music.id), .folder(videos.id))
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
