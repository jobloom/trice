import Foundation
import Testing
import TriceCore
@testable import Trice

/// The downloads of #9's Downloads and import stream, in the app, against the stand-in YouTube of
/// debug builds (`UITestYouTube`), which never reaches the network:
/// - P1-6: downloads wait their turn, one at a time, in a queue that can be reordered and cancelled
///   and goes on after a relaunch;
/// - P1-8: one that can't start says why in its row, never in an alert, and the next one goes on;
/// - P1-5: a video downloaded before is flagged, with Show and Download Again;
/// - P2-6: music is saved with a cleaned title the person confirms;
/// - P2-14: each finished download is announced, and the Dock counts the downloads still to do.
@MainActor
@Suite(.serialized)
final class DownloadQueueFlowTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// A library and its downloads, as the app opens them, but with the stand-in YouTube and
    /// notices that only record what they would post.
    private func open(settings: DownloadSettings = DownloadSettings(persistent: false))
        async throws -> (LibraryModel, DownloadsModel, DownloadNotices) {
        UITestYouTube.startPreparing()
        settings.acceptNotice()
        let model = LibraryModel(directory: root.appendingPathComponent("Library"))
        await model.load()
        let downloads = try await attachDownloads(to: model, settings: settings)
        return (model, downloads, downloads.notices)
    }

    private func attachDownloads(to model: LibraryModel, settings: DownloadSettings) async throws -> DownloadsModel {
        let library = try #require(model.openLibrary)
        let engine = try DownloadEngine(library: library, routingRequestsThrough: UITestYouTube.self,
                                        noticeAccepted: { settings.isNoticeAccepted })
        let downloads = DownloadsModel(engine: engine, settings: settings, library: model.downloadsLibrary,
                                       notices: DownloadNotices(enabled: false),
                                       finished: { [weak model] _ in await model?.refresh(checkingFiles: true) })
        model.downloads = downloads
        await downloads.start()
        return downloads
    }

    private func link(_ videoID: String) throws -> YouTubeLink {
        try #require(YouTubeLink(videoID))
    }

    @Test func downloadsWaitTheirTurnAndCanBeReorderedCancelledAndResumed() async throws {
        let (model, downloads, notices) = try await open()
        downloads.prepare(destination: nil, kind: nil,
                          links: [try link("UiTestVid01"), try link("UiTestVid02"), try link("UiTestVid03")])
        #expect(downloads.links.count == 3 && downloads.canStart)
        downloads.startDownload()

        // One runs; the others wait in their order, and the Dock counts all three.
        #expect(downloads.active != nil)
        #expect(downloads.queue.running?.videoID == "UiTestVid01")
        #expect(downloads.queue.waiting.map(\.videoID) == ["UiTestVid02", "UiTestVid03"])
        #expect(notices.count == 3)

        // The last one goes next, and the middle one is taken out.
        let third = try #require(downloads.queue.entries.last)
        downloads.downloadNext(third.id)
        #expect(downloads.queue.waiting.map(\.videoID) == ["UiTestVid03", "UiTestVid02"])
        let second = try #require(downloads.queue.entries.last)
        downloads.removeFromQueue(second.id)
        #expect(downloads.queue.waiting.map(\.videoID) == ["UiTestVid03"])
        #expect(notices.count == 2)

        // Cancelling the running one keeps what it downloaded, and the next one starts.
        try await until("the first one is downloading") { downloads.active?.progress != nil }
        downloads.cancel()
        try await until("the third one runs") { downloads.queue.running?.videoID == "UiTestVid03" }
        try await until("the first one is listed as stopped") { downloads.interrupted.map(\.videoID) == ["UiTestVid01"] }
        try await until("the third one is in the library", within: 60) { model.videos.count == 1 }
        #expect(model.videos.first?.title == "Stand-in video UiTestVid03")

        // Resume goes through the queue too.
        let stopped = try #require(downloads.interrupted.first)
        downloads.resume(stopped)
        #expect(downloads.interrupted.isEmpty)
        try await until("the first one is in the library too", within: 60) { model.videos.count == 2 }
        try await until("nothing is left to do") { downloads.active == nil && downloads.queue.isEmpty }
        #expect(downloads.interrupted.isEmpty)
        #expect(notices.count == 0)
        #expect(notices.posted.filter { $0.title == "Download finished" }.count == 2)
        #expect(notices.posted.contains { $0.body == "“Stand-in video UiTestVid03” is in Unfiled." })
        #expect(model.problem == nil && model.backgroundProblem == nil)
    }

    @Test func aDownloadThatCannotStartSaysWhyInItsRowAndTheNextOneGoesOn() async throws {
        let (model, downloads, notices) = try await open()
        downloads.prepare(destination: nil, kind: nil,
                          links: [try link(UITestYouTube.removedID), try link(UITestYouTube.videoID)])
        downloads.startDownload()
        try await until("the second one is in the library", within: 60) { model.videos.count == 1 }
        #expect(model.videos.first?.title == UITestYouTube.title)

        let failed = try #require(downloads.queue.entries.first)
        #expect(failed.videoID == UITestYouTube.removedID)
        #expect(failed.problem?.contains("removed by the uploader") == true, "\(failed.problem ?? "")")
        #expect(model.problem == nil, "no alert over what plays")
        #expect(notices.posted.contains { $0.title == "Download stopped" })
        #expect(notices.count == 0, "a download that couldn't start isn't counted as still to do")

        // Retry runs it again; it is refused again and stays, until it is removed.
        downloads.retry(failed.id)
        try await until("it was tried again") { downloads.active == nil && downloads.queue.entries.first?.problem != nil }
        downloads.removeFromQueue(failed.id)
        #expect(downloads.queue.isEmpty)
    }

    @Test func musicIsSavedWithACleanTitleAndDownloadingItAgainIsFlagged() async throws {
        let (model, downloads, _) = try await open()
        let music = try #require(try? await model.createFolder(named: "Music videos", kind: .music).get())
        downloads.prepare(destination: music.id, kind: .music, links: [try link(UITestYouTube.songID)])
        try await until("the video is found") { downloads.found != nil }
        #expect(downloads.audioOnly, "a Music folder starts with the sound alone")
        #expect(downloads.title == "Morning Song" && downloads.artist == "Trice Band", "cleaned, for the person to confirm")
        #expect(downloads.youTubeTitle == UITestYouTube.songTitle)
        #expect(downloads.alreadyInLibrary.isEmpty && !downloads.alreadyInDownloads)

        // A change the person makes is kept when the choice changes.
        downloads.title = "Morning Song (Acoustic)"
        downloads.audioOnly = false
        downloads.audioOnly = true
        #expect(downloads.title == "Morning Song (Acoustic)" && downloads.artist == "Trice Band")
        downloads.startDownload()
        try await until("the song is in the library", within: 60) { model.videos.count == 1 }
        let song = try #require(model.videos.first)
        #expect(song.title == "Morning Song (Acoustic)" && song.channel == "Trice Band")
        #expect(song.folderID == music.id && song.isAudio)
        #expect(song.youTubeVideoID == UITestYouTube.songID)
        downloads.clearLookup()

        // The same video again: the sheet says where it is, and as a video suggests YouTube's names.
        downloads.prepare(destination: nil, kind: nil, links: [try link(UITestYouTube.songID)])
        try await until("the video is found again") { downloads.found != nil }
        #expect(downloads.alreadyInLibrary.map(\.id) == [song.id])
        #expect(downloads.title == UITestYouTube.songTitle && downloads.artist == UITestYouTube.songChannel)
        #expect(downloads.youTubeTitle == nil)
        downloads.clearLookup()

        // Several links leave out those already here.
        downloads.prepare(destination: nil, kind: nil, links: [try link(UITestYouTube.songID), try link("UiTestVid04")])
        #expect(downloads.linksAlreadyHere.map(\.videoID) == [UITestYouTube.songID])
        #expect(downloads.canStart)
        downloads.clearLookup()
    }

    @Test func theQueueGoesOnAfterARelaunch() async throws {
        let settings = DownloadSettings(persistent: false)
        let (model, downloads, _) = try await open(settings: settings)
        downloads.prepare(destination: nil, kind: nil, links: [try link("UiTestRel01"), try link("UiTestRel02")])
        downloads.startDownload()
        try await until("the first one is downloading") { downloads.active?.progress != nil }

        // Trice quits here: the queue is kept as it is, with the download that was running. (The
        // test stops this run's downloads first, so that only the relaunched one downloads.)
        let atQuit = settings.queue
        #expect(atQuit.running?.videoID == "UiTestRel01" && atQuit.waiting.map(\.videoID) == ["UiTestRel02"])
        downloads.removeFromQueue(try #require(downloads.queue.entries.first).id)
        downloads.cancel()
        try await until("this run stopped") { downloads.active == nil }
        settings.queue = atQuit

        // Opened again: the cut-off download resumes with what it had, then the next one runs.
        let reopened = try await attachDownloads(to: model, settings: settings)
        #expect(reopened.queue.running?.videoID == "UiTestRel01" && reopened.queue.running?.resuming != nil)
        #expect(reopened.queue.waiting.map(\.videoID) == ["UiTestRel02"])
        try await until("both are in the library", within: 90) { model.videos.count == 2 }
        try await until("nothing is left to do") { reopened.active == nil && reopened.queue.isEmpty }
        #expect(reopened.interrupted.isEmpty)
    }

    private func until(_ what: Comment, within seconds: Double = 30, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < deadline, what)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
