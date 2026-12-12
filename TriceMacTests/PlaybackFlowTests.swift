import AVFoundation
import Foundation
import MediaPlayer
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

    /// Skipping to the end ends the video just as playing to the end does: the countdown starts,
    /// runs on, and the next video plays. (The player still reports playing for a moment after the
    /// skip ended the video, which used to stop the countdown at once.)
    @Test func skippingToTheEndStillCountsDownAndPlaysTheNextVideo() async throws {
        let (model, scope, first, second) = try await folder(of: .video, seconds: 8)
        model.play(first, in: scope, visible: model.items(in: scope))
        try await until("the video plays") { model.playback.isReady && model.playback.isPlaying }
        // Near the end, then → past it, as when skipping the credits.
        model.seek(to: 6)
        try await Task.sleep(for: .milliseconds(500))
        model.skip(10)
        try await until("Up Next counts down") { model.upNext?.startsAt != nil }
        try await Task.sleep(for: .seconds(1))
        #expect(model.upNext?.startsAt != nil, "the countdown runs on")
        try await until("the next video plays", within: 10) { model.nowPlaying == second && model.playback.isPlaying }
        #expect(model.upNext == nil)
        model.playback.pause()
    }

    /// Play or Pause while Up Next counts down stops the countdown, and Up Next stays as a button.
    /// Playing again starts the finished video over.
    @Test func playOrPauseDuringTheCountdownStopsIt() async throws {
        let (model, scope, first, _) = try await folder(of: .video, seconds: 3)
        model.play(first, in: scope, visible: model.items(in: scope))
        try await until("Up Next counts down") { model.upNext?.startsAt != nil }
        model.playPause()
        #expect(model.upNext != nil && model.upNext?.startsAt == nil, "the countdown stops; Up Next stays")
        try await Task.sleep(for: .seconds(6))
        #expect(model.nowPlaying == first, "nothing starts on its own")
        model.playPause()
        try await until("the video plays again from the start") {
            model.playback.isPlaying && model.playback.currentTime < 2
        }
        #expect(model.upNext == nil && model.nowPlaying == first)
        model.playback.pause()
    }

    /// A move back before the end, with a position slider, ← or the player's own controls, takes Up
    /// Next away: the video is being watched again.
    @Test func movingBackBeforeTheEndTakesUpNextAway() async throws {
        let (model, scope, first, _) = try await folder(of: .video, seconds: 3)
        model.play(first, in: scope, visible: model.items(in: scope))
        try await until("Up Next counts down") { model.upNext?.startsAt != nil }
        model.seek(to: 0.5)
        #expect(model.upNext == nil, "a position slider moved back")

        model.play()
        try await until("Up Next counts down again") { model.upNext?.startsAt != nil }
        model.skip(-10)
        #expect(model.upNext == nil, "← skipped back")

        model.play()
        try await until("Up Next counts down a third time") { model.upNext?.startsAt != nil }
        // The player's own position slider moves the player itself.
        await model.playback.player.seek(to: CMTime(seconds: 0.5, preferredTimescale: 600))
        try await until("Up Next goes") { model.upNext == nil }
        try await Task.sleep(for: .seconds(6))
        #expect(model.nowPlaying == first, "nothing starts on its own")
    }

    /// After a relaunch the item comes back with its list's queue: shuffled when Shuffle is on, so
    /// the toggle and the order agree.
    @Test func aRelaunchRestoresShuffleWithTheQueue() async throws {
        let (model, scope, first, _) = try await folder(of: .music)
        PlaybackSettings(shuffle: true).save(for: scope, in: model.preferences)
        model.open(first, in: scope)
        #expect(model.playbackSettings.shuffle)
        #expect(model.queue?.isShuffled == true, "the queue is shuffled, as the toggle shows")
        #expect(model.queue?.current == first && model.nowPlaying == first)

        PlaybackSettings(shuffle: false).save(for: scope, in: model.preferences)
        model.open(first, in: scope)
        #expect(!model.playbackSettings.shuffle && model.queue?.isShuffled == false)
        model.playback.pause()
    }

    /// An item without artwork shows a frame from its video, in Up Next, the mini players and Now
    /// Playing. It is made once, kept in the library, and the copy it comes from is not changed.
    @Test func anItemWithoutArtworkShowsAFrameFromItsVideo() async throws {
        let (model, scope, first, second) = try await folder(of: .video)
        let video = try #require(model.videos.first { $0.id == first })
        let copy = try #require(model.localURL(for: video))
        let copyBefore = try Data(contentsOf: copy)
        #expect(model.artworkURL(for: video) == nil)
        let picture = try #require(await model.picture(for: video))
        #expect(picture.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path), "kept in the library")
        #expect(model.artworkURL(for: video) == picture, "and found again without being made again")
        #expect(try Data(contentsOf: copy) == copyBefore, "the copy is only read")

        // The other video has no frame yet: playing it has one made for Now Playing.
        model.play(second, in: scope, visible: model.items(in: scope))
        let other = try #require(model.videos.first { $0.id == second })
        try await until("the frame is made for Now Playing") { model.artworkURL(for: other) != nil }
        // Now Playing is shared by the whole process: read it right after the model publishes it.
        model.setSpeed(1)
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        #expect(info?[MPMediaItemPropertyTitle] as? String == "Two")
        #expect(info?[MPMediaItemPropertyArtwork] != nil, "Now Playing shows the item's picture")
        model.stop()
    }

    /// Full screen shows the player in a new view, which appears before the old one goes: the video
    /// plays on. Once no view is left, as when the window closes, it pauses.
    @Test func aPlayerViewTakingOverKeepsTheVideoPlaying() async throws {
        let (model, scope, first, _) = try await folder(of: .video, seconds: 8)
        model.play(first, in: scope, visible: model.items(in: scope))
        model.playback.screenAppeared()
        try await until("the video plays") { model.playback.isReady && model.playback.isPlaying }
        model.playback.screenAppeared()
        model.playback.screenDisappeared()
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.playback.player.timeControlStatus != .paused, "it plays on in the new view")
        model.playback.screenDisappeared()
        try await until("with no view left it pauses") { model.playback.player.timeControlStatus == .paused }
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
        #expect(model.problem == nil && model.backgroundProblem == nil)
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
