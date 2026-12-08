import AVFoundation
import Foundation
import Testing
@testable import Trice

/// ⌘Q saves the position of the video that is actually playing. That video is the library
/// model's playback, never a player view's: switching videos ends the previous playback before
/// the next player view appears, so the previous view's late `onDisappear` reaches only its own,
/// already ended playback.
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

    @Test func lateDisappearOfThePreviousVideoLeavesTheNextOnePlaying() async throws {
        let (model, first, second) = try await libraryWithTwoVideos()
        model.nowPlaying = first
        let firstPlayback = try #require(model.playback)
        firstPlayback.screenAppeared()
        try await waitUntilReady(firstPlayback)

        model.nowPlaying = second
        let secondPlayback = try #require(model.playback)
        #expect(secondPlayback !== firstPlayback)
        #expect(secondPlayback.videoID == second)
        secondPlayback.screenAppeared()
        try await waitUntilReady(secondPlayback)
        secondPlayback.player.play()

        // SwiftUI may tell the first video's player view that it went away only now.
        firstPlayback.screenDisappeared()
        #expect(model.playback === secondPlayback)
        #expect(secondPlayback.player.rate > 0)
        secondPlayback.player.pause()
    }

    @Test func quittingAfterSwitchingVideosSavesTheVideoThatIsPlaying() async throws {
        let (model, first, second) = try await libraryWithTwoVideos()
        model.nowPlaying = first
        let firstPlayback = try #require(model.playback)
        firstPlayback.screenAppeared()
        try await waitUntilReady(firstPlayback)
        try await seek(firstPlayback, to: 1.0)

        model.nowPlaying = second
        let secondPlayback = try #require(model.playback)
        secondPlayback.screenAppeared()
        try await waitUntilReady(secondPlayback)
        try await seek(secondPlayback, to: 0.5)
        firstPlayback.screenDisappeared()

        await model.prepareToQuit()
        let saved = try await reopenedPositions()
        let firstPosition = try #require(saved[first])
        let secondPosition = try #require(saved[second])
        #expect(abs(firstPosition - 1.0) < 0.05, "saved when the first video was switched away from")
        #expect(abs(secondPosition - 0.5) < 0.05, "saved when quitting")
    }

    @Test func quittingSavesAVideoInPictureInPictureWithNothingSelected() async throws {
        let (model, first, _) = try await libraryWithTwoVideos()
        model.nowPlaying = first
        let playback = try #require(model.playback)
        playback.screenAppeared()
        try await waitUntilReady(playback)
        playback.playerViewWillStartPicture(inPicture: playback.playerView)

        model.nowPlaying = nil
        playback.screenDisappeared()
        #expect(model.playback === playback, "Picture in Picture keeps playing without a player view")
        try await seek(playback, to: 1.2)

        await model.prepareToQuit()
        let position = try #require(try await reopenedPositions()[first])
        #expect(abs(position - 1.2) < 0.05)
        playback.playerViewDidStopPicture(inPicture: playback.playerView)
        #expect(model.playback == nil)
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
        #expect(model.problem == nil)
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

    private func waitUntilReady(_ playback: Playback) async throws {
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
