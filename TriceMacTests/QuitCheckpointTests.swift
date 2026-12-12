import AVFoundation
import Foundation
import Testing
@testable import Trice

/// ⌘Q saves the position of the item that is actually playing. The app has one player for every
/// item: playing another item saves where the one before was, and the queue moves on in it.
@MainActor
@Suite(.serialized)
final class QuitCheckpointTests {
    private let root: URL
    private var directory: URL { root.appendingPathComponent("Library") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @Test func theNextItemPlaysInTheSamePlayerAndTheOneBeforeIsSaved() async throws {
        let (model, first, second) = try await libraryWithTwoVideos()
        let player = model.playback.player
        model.play(first, in: .all, visible: model.items(in: .all))
        try await waitUntilReady(model.playback)
        try await seek(model.playback, to: 1.0)
        model.play(second, in: .all, visible: model.items(in: .all))
        #expect(model.playback.player === player, "one player for every item")
        #expect(model.playback.videoID == second && model.nowPlaying == second)
        try await waitUntilReady(model.playback)
        #expect(model.playback.player.rate > 0, "it plays")
        model.playback.pause()
        await model.prepareToQuit()
        let firstPosition = try #require(try await reopenedPositions()[first])
        #expect(abs(firstPosition - 1.0) < 0.05, "saved when the next item started")
    }

    @Test func quittingAfterSwitchingVideosSavesTheVideoThatIsPlaying() async throws {
        let (model, first, second) = try await libraryWithTwoVideos()
        model.open(first)
        try await waitUntilReady(model.playback)
        try await seek(model.playback, to: 1.0)

        model.open(second)
        try await waitUntilReady(model.playback)
        try await seek(model.playback, to: 0.5)

        await model.prepareToQuit()
        let saved = try await reopenedPositions()
        let firstPosition = try #require(saved[first])
        let secondPosition = try #require(saved[second])
        #expect(abs(firstPosition - 1.0) < 0.05, "saved when the first video was switched away from")
        #expect(abs(secondPosition - 0.5) < 0.05, "saved when quitting")
    }

    @Test func quittingSavesAVideoInPictureInPictureWithThePlayerClosed() async throws {
        let (model, first, _) = try await libraryWithTwoVideos()
        model.open(first)
        let playback = model.playback
        playback.screenAppeared()
        try await waitUntilReady(playback)
        playback.playerViewWillStartPicture(inPicture: playback.playerView)

        model.stop()
        playback.screenDisappeared()
        #expect(playback.videoID == first, "Picture in Picture keeps playing without the player")
        try await seek(playback, to: 1.2)

        await model.prepareToQuit()
        let position = try #require(try await reopenedPositions()[first])
        #expect(abs(position - 1.2) < 0.05)
        playback.playerViewDidStopPicture(inPicture: playback.playerView)
        #expect(playback.videoID == nil)
    }

    @Test func quittingWaitsForEarlierSavesAndKeepsTheirOrder() async throws {
        let (model, first, _) = try await libraryWithTwoVideos()
        for seconds in [0.2, 0.4, 0.6, 0.8] { model.queueSave(id: first, seconds: seconds) }
        await model.prepareToQuit()
        let position = try #require(try await reopenedPositions()[first])
        #expect(abs(position - 0.8) < 0.01)
    }

    /// A library with two imported two-second videos, and their ids.
    private func libraryWithTwoVideos() async throws -> (LibraryModel, UUID, UUID) {
        let firstFile = root.appendingPathComponent("First.mp4")
        let secondFile = root.appendingPathComponent("Second.mp4")
        try await makeTestMovie(at: firstFile)
        try await makeTestMovie(at: secondFile)
        let model = LibraryModel(directory: directory)
        await model.load()
        #expect(model.isAvailable, "\(model.problem ?? "library unavailable")")
        await model.importFiles([firstFile, secondFile])
        #expect(model.problem == nil && model.backgroundProblem == nil)
        let first = try #require(model.videos.first { $0.title == "First" })
        let second = try #require(model.videos.first { $0.title == "Second" })
        return (model, first.id, second.id)
    }

    /// The saved positions, read back from disk by a new model.
    private func reopenedPositions() async throws -> [UUID: Double] {
        let reopened = LibraryModel(directory: directory)
        await reopened.load()
        return Dictionary(uniqueKeysWithValues: reopened.videos.map { ($0.id, $0.position) })
    }

    func waitUntilReady(_ playback: Playback) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !playback.isReady {
            try #require(Date() < deadline, "the video became ready to play")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func seek(_ playback: Playback, to seconds: Double) async throws {
        let finished = await playback.player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                                                  toleranceBefore: .zero, toleranceAfter: .zero)
        try #require(finished)
    }
}
