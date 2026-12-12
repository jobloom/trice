import AVFoundation
import Foundation
import Testing
import TriceCore
@testable import Trice

/// A film's own subtitles in the player, on iPhone, iPad and Mac: an SRT file imported with its film
/// goes with it, the player lays it over the video, shows it and reads its cues, and a choice in
/// the player's subtitle menu is remembered.
@MainActor
@Suite(.serialized)
final class SubtitlePlaybackTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @Test func subtitlesImportedWithAFilmAreShownInThePlayer() async throws {
        let film = root.appendingPathComponent("Test film.mp4")
        try await makeTestMovie(at: film, seconds: 4)
        let subtitles = root.appendingPathComponent("Test film.en.srt")
        try Data("1\n00:00:00,200 --> 00:00:03,500\nHello from the subtitles.\n".utf8).write(to: subtitles)
        let model = LibraryModel(directory: root.appendingPathComponent("Library"))
        await model.load()
        // Picked or dropped together: the subtitles go with the film they are named for.
        await model.importFiles([film, subtitles])
        #expect(model.problem == nil, "\(model.problem ?? "")")
        let video = try #require(model.videos.first)
        let subtitle = try #require(video.subtitles.first)
        #expect(model.videos.count == 1 && video.subtitles.count == 1)
        #expect(subtitle.language == "en" && video.shownSubtitle == subtitle.id)

        model.play(video.id, in: .all, visible: model.items(in: .all))
        let collector = CueCollector()
        try await until("the film is ready") { model.playback.isReady }
        let item = try #require(model.playback.player.currentItem)
        let output = AVPlayerItemLegibleOutput()
        output.setDelegate(collector, queue: .main)
        item.add(output)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible), "the menu offers subtitles")
        let selected = try #require(item.currentMediaSelection.selectedMediaOption(in: group), "and shows one")
        #expect(await SubtitleMovie.subtitleID(in: selected.metadata(forFormat: AVMetadataFormat.quickTimeMetadata.rawValue))
                == subtitle.id)
        try await until("its cue shows on the video") { collector.texts.contains { $0.contains("Hello from the subtitles.") } }

        // Off in the player's menu: the film shows none of its own the next time.
        item.select(nil, in: group)
        try await until("the choice is remembered") { model.videos.first?.shownSubtitle == nil }
        item.select(selected, in: group)
        try await until("and so is choosing them again") { model.videos.first?.shownSubtitle == subtitle.id }
        model.stop()
    }

    private func until(_ what: Comment, within seconds: Double = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < deadline, what)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// The text of each cue the player shows.
private final class CueCollector: NSObject, AVPlayerItemLegibleOutputPushDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [String] = []

    var texts: [String] { lock.withLock { collected } }

    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers nativeSamples: [Any], forItemTime itemTime: CMTime) {
        let text = strings.map(\.string).joined(separator: "\n")
        lock.withLock { collected.append(text) }
    }
}
