import Foundation
import Testing
@testable import TriceCore

/// Paste several links and walk away (#9, P1-6): downloads wait in a queue, one runs at a time, and
/// the queue can be reordered, cancelled and kept between launches.
@Suite struct DownloadQueueTests {
    private func entry(_ videoID: String, _ choice: DownloadQueue.Entry.Choice = .video(quality: nil)) -> DownloadQueue.Entry {
        DownloadQueue.Entry(videoID: videoID, title: videoID, choice: choice)
    }

    @Test func oneRunsAtATimeInTheOrderAdded() {
        var queue = DownloadQueue()
        let (one, two, three) = (entry("AAAAAAAAAAA"), entry("BBBBBBBBBBB"), entry("CCCCCCCCCCC"))
        queue.add(one)
        queue.add(two)
        queue.add(three)
        #expect(queue.pendingCount == 3)

        #expect(queue.startNext()?.id == one.id)
        #expect(queue.startNext() == nil, "one runs at a time")
        #expect(queue.running?.id == one.id && queue.running?.startedAt != nil)
        #expect(queue.waiting.map(\.id) == [two.id, three.id])
        #expect(queue.pendingCount == 3)
        #expect(queue.contains(videoID: "AAAAAAAAAAA") && queue.contains(videoID: "CCCCCCCCCCC"))

        queue.finishRunning()
        #expect(queue.pendingCount == 2)
        #expect(queue.startNext()?.id == two.id)
    }

    @Test func waitingDownloadsCanBeReorderedAndTakenOut() {
        var queue = DownloadQueue()
        let (one, two, three) = (entry("AAAAAAAAAAA"), entry("BBBBBBBBBBB"), entry("CCCCCCCCCCC"))
        [one, two, three].forEach { queue.add($0) }

        queue.move(three.id, by: -1)
        #expect(queue.entries.map(\.id) == [one.id, three.id, two.id])
        queue.move(three.id, by: -5)
        #expect(queue.entries.map(\.id) == [three.id, one.id, two.id], "as far as the top")
        #expect(!queue.canMove(three.id, by: -1) && queue.canMove(three.id, by: 1))
        queue.moveToFront(two.id)
        #expect(queue.entries.map(\.id) == [two.id, three.id, one.id])
        queue.move(two.id, by: 1)
        #expect(queue.entries.map(\.id) == [three.id, two.id, one.id])

        queue.remove(two.id)
        #expect(queue.entries.map(\.id) == [three.id, one.id])
        #expect(!queue.contains(videoID: "BBBBBBBBBBB"))
        #expect(queue.startNext()?.id == three.id)
    }

    @Test func aDownloadThatCannotStartWaitsForRetryWhileTheOthersGoOn() {
        var queue = DownloadQueue()
        let (one, two) = (entry("AAAAAAAAAAA"), entry("BBBBBBBBBBB"))
        queue.add(one)
        queue.add(two)
        _ = queue.startNext()
        queue.failRunning("There isn't enough free space.")

        #expect(queue.running == nil)
        #expect(queue.entries.first?.id == one.id && queue.entries.first?.problem == "There isn't enough free space.")
        #expect(queue.waiting.map(\.id) == [two.id])
        #expect(queue.pendingCount == 1, "a failed download is not counted as still to do")
        #expect(queue.startNext()?.id == two.id, "the next one goes on")
        queue.finishRunning()
        #expect(queue.startNext() == nil)

        queue.retry(one.id)
        #expect(queue.startNext()?.id == one.id)
    }

    @Test func theQueueIsKeptBetweenLaunchesWithTheDownloadThatWasRunning() throws {
        var queue = DownloadQueue()
        let stopped = UUID()
        let song = DownloadQueue.Entry(videoID: "AAAAAAAAAAA", title: "Song", artist: "Artist", keepsTitle: true,
                                       choice: .audioOnly, folderID: UUID())
        queue.add(song)
        queue.add(DownloadQueue.Entry(videoID: "BBBBBBBBBBB", title: "Film", choice: .video(quality: "1080p"),
                                      resuming: stopped))
        _ = queue.startNext()

        let saved = try JSONEncoder().encode(queue)
        var restored = try JSONDecoder().decode(DownloadQueue.self, from: saved)
        #expect(restored == queue)
        #expect(restored.resumes(stopped))
        let taken = restored.takeInterrupted()
        let cut = try #require(taken)
        #expect(cut.id == song.id && cut.choice == .audioOnly && cut.keepsTitle && cut.artist == "Artist")
        #expect(restored.running == nil)
        restored.addFirst(cut)
        #expect(restored.entries.map(\.videoID) == ["AAAAAAAAAAA", "BBBBBBBBBBB"])
    }

    @Test func choicesAreNamedAsTheBarShowsThem() {
        #expect(DownloadQueue.Entry.Choice.video(quality: "1080p").label == "1080p")
        #expect(DownloadQueue.Entry.Choice.video(quality: nil).label == "Best quality")
        #expect(DownloadQueue.Entry.Choice.audioOnly.label == "Audio only")
        #expect(entry("SkVqJ1SGeL0").link.absoluteString == "https://www.youtube.com/watch?v=SkVqJ1SGeL0")
    }
}
