import AVFoundation
import Foundation
import Testing
import TriceCore
@testable import Trice

/// What happens when an item ends, with real movies in the app's one player: a Video folder counts
/// down to its next video and plays it, a Music folder goes straight on, "Play next automatically"
/// off only offers the next item, and Previous restarts an item more than 3 seconds in. The rules
/// themselves are tested in TriceCore's PlaybackQueueTests.
@MainActor
@Suite(.serialized)
final class PlaybackFlowTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @Test func aVideoFolderCountsDownThenPlaysTheNextVideo() async throws {
        let (model, scope, first, second) = try await folder(of: .video)
        model.play(first, in: scope, visible: model.items(in: scope))
        try await until("Up Next counts down") { model.upNext?.startsAt != nil }
        #expect(model.upNext?.video.id == second)
        #expect(model.nowPlaying == first, "the finished video stays until the countdown ends")
        try await until("the next video plays", within: 10) { model.nowPlaying == second && model.playback.isPlaying }
        #expect(model.upNext == nil)
    }

    @Test func aMusicFolderGoesStraightOn() async throws {
        let (model, scope, first, second) = try await folder(of: .music)
        model.play(first, in: scope, visible: model.items(in: scope))
        try await until("the next song plays") { model.nowPlaying == second }
        #expect(model.upNext == nil, "no countdown for music")
    }

    @Test func withPlayNextAutomaticallyOffTheNextItemIsOnlyOffered() async throws {
        let (model, scope, first, second) = try await folder(of: .video)
        model.play(first, in: scope, visible: model.items(in: scope))
        model.setPlaysNextAutomatically(false)
        try await until("the next video is offered") { model.upNext != nil }
        #expect(model.upNext?.video.id == second && model.upNext?.startsAt == nil)
        try await Task.sleep(for: .seconds(6))
        #expect(model.nowPlaying == first, "nothing starts on its own")
        model.playUpNext()
        #expect(model.nowPlaying == second)
        model.setPlaysNextAutomatically(true)
    }

    @Test func previousRestartsAfterThreeSecondsAndGoesBackBefore() async throws {
        let (model, scope, first, second) = try await folder(of: .video, seconds: 8)
        model.play(second, in: scope, visible: model.items(in: scope))
        try await until("the video is ready") { model.playback.isReady }
        model.playback.seek(to: 5)
        try await until("it is 5 seconds in") { model.playback.currentTime > 4.5 }
        model.previous()
        try await until("it starts again") { model.playback.currentTime < 1 }
        #expect(model.nowPlaying == second)
        model.previous()
        #expect(model.nowPlaying == first, "within 3 seconds, Previous goes to the item before")
        model.next()
        #expect(model.nowPlaying == second)
        model.playback.pause()
    }

    /// A folder of `kind` holding two movies of `seconds`, "One" and "Two" in title order.
    private func folder(of kind: Folder.Kind, seconds: Double = 1.5) async throws
        -> (LibraryModel, LibraryScope, UUID, UUID) {
        let files = [root.appendingPathComponent("One.mp4"), root.appendingPathComponent("Two.mp4")]
        for file in files { try await makeTestMovie(at: file, seconds: seconds) }
        let model = LibraryModel(directory: root.appendingPathComponent("Library"))
        await model.load()
        let folder = try #require(try? await model.createFolder(named: "Tests", kind: kind).get())
        await model.importFiles(files, into: folder.id)
        #expect(model.problem == nil)
        let scope = LibraryScope.folder(folder.id)
        // Title order in a Video folder, the order added in a Music folder: One, then Two.
        let ids = model.items(in: scope).map(\.id)
        let one = try #require(model.videos.first { $0.title == "One" }?.id)
        let two = try #require(model.videos.first { $0.title == "Two" }?.id)
        #expect(ids == [one, two])
        return (model, scope, one, two)
    }

    private func until(_ what: Comment, within seconds: Double = 8, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < deadline, what)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
