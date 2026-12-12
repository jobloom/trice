import Foundation
import Testing
@testable import TriceCore

/// The engine from link to library against `FakeYouTube`. Serialized: they share the stub server.
@Suite(.serialized) final class DownloadEngineTests {
    private let temporary: URL
    private let fake = FakeYouTube()
    private let accepted = Locked(true)
    private let capacity = Locked<Int64?>(.max)
    private let slept = Locked<[TimeInterval]>([])
    private let now = Date(timeIntervalSince1970: 1_765_034_460)
    private let segmentSize: Int64 = 1024

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        StubServer.shared.install(fake.handle)
    }

    // The stub is not reset here: a test instance may be released after the next test installed its handler.
    deinit { try? FileManager.default.removeItem(at: temporary) }

    private func makeEngine(_ library: VideoLibrary, retries: [TimeInterval] = [0, 0], av1: Bool = false) throws -> DownloadEngine {
        var options = DownloadEngine.Options()
        options.apiConfiguration = { StubProtocol.configuration() }
        options.mediaConfiguration = { _ in StubProtocol.configuration() }
        options.support = PlaybackSupport(av1: av1)
        options.segmentSize = segmentSize
        let capacity = capacity, accepted = accepted, slept = slept, now = now
        options.availableCapacity = { _ in capacity.value }
        options.noticeAccepted = { accepted.value }
        options.now = { now }
        options.sleep = { seconds in slept.update { $0.append(seconds) } }
        options.retryDelays = retries
        return try DownloadEngine(library: library, sessionIdentifier: "tests.\(UUID().uuidString)", options: options)
    }

    private func library() throws -> VideoLibrary {
        try VideoLibrary(directory: temporary.appendingPathComponent("Library"))
    }

    private func contents(_ library: VideoLibrary, _ folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: library.directory.appendingPathComponent(folder).path).sorted()
    }

    private func serveOK(_ samples: SampleMedia.Files, token: String = "a",
                         adjust: (inout [String: Any]) -> Void = { _ in }) throws {
        let files = [137: samples.video, 140: samples.audio, 18: samples.movie]
        fake.answers.value = ["101": [try FakeYouTube.answer("player-ok", files: files, token: token, adjust: adjust)]]
        fake.media.value = files
    }

    private func segments(_ bytes: Data) -> Int { (bytes.count + Int(segmentSize) - 1) / Int(segmentSize) }

    private func finishedSegments(in engine: DownloadEngine, role: String) throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: engine.directory.path).reduce(0) { count, folder in
            let names = (try? FileManager.default.contentsOfDirectory(
                atPath: engine.directory.appendingPathComponent(folder).path)) ?? []
            return count + names.filter { $0.hasPrefix(role + "-") && $0.hasSuffix(".part") }.count
        }
    }

    @Test func downloadsTheBestQualityThroughTheImportPipeline() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }

        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ?si=share")
        #expect(video.title == "Llamas at dawn (fixture)" && video.author == "Trice fixtures")
        #expect(video.sourceURL.absoluteString == "https://www.youtube.com/watch?v=Fx7_q2Lr9aZ")
        let best = try #require(video.qualities.first)
        #expect(best.label == "1080p" && best.id == "v137+a140")
        #expect(best.estimatedBytes == Int64(samples.video.count + samples.audio.count))

        let reports = Locked<[DownloadProgress]>([])
        let saved = try await engine.download(video, quality: best) { progress in reports.update { $0.append(progress) } }
        #expect(saved.title == "Llamas at dawn (fixture)")
        #expect(saved.sourceURL == video.sourceURL)
        // YouTube states the sound 3.2 dB under its reference of -14 LUFS.
        #expect(saved.loudness.map { abs($0 - -17.2) < 1e-9 } == true, "\(String(describing: saved.loudness))")
        #expect(abs(saved.duration - 2) < 0.1)
        #expect(await library.allVideos() == [saved])
        #expect(try contents(library, "Media") == [saved.fileName])
        #expect(try contents(library, "Downloads").isEmpty)
        let inspection = try await MediaMuxer.inspect(library.mediaURL(for: saved))
        #expect(inspection.hasVideo && inspection.isPlayable)
        let excluded = try URL(fileURLWithPath: engine.directory.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(excluded.isExcludedFromBackup == true)

        // Every media request is a byte range; nothing else was fetched and no cookie was sent.
        let media = StubServer.shared.mediaRequests
        #expect(media.count == segments(samples.video) + segments(samples.audio))
        #expect(media.allSatisfy { $0.value(forHTTPHeaderField: "Range") != nil })
        // Cellular data is off unless the app turns it on.
        #expect(media.allSatisfy { !$0.allowsCellularAccess })
        #expect(Set(media.compactMap { $0.url?.query?.components(separatedBy: "&").first }) == ["itag=137", "itag=140"])
        #expect(StubServer.shared.log.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
        #expect(StubServer.shared.playerRequests.count == 1)

        let phases = reports.value.map(\.phase)
        #expect(phases.first == .downloading && phases.suffix(2) == [.combining, .importing])
        #expect(reports.value.last { $0.phase == .downloading }?.fraction == 1)
    }

    @Test func nothingIsAskedOfYouTubeBeforeTheNoticeIsAccepted() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        let engine = try makeEngine(try library())
        defer { engine.shutDown() }
        accepted.value = false
        await #expect(throws: DownloadError.noticeNotAccepted) { try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ") }
        #expect(StubServer.shared.log.isEmpty)

        accepted.value = true
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        accepted.value = false
        await #expect(throws: DownloadError.noticeNotAccepted) {
            try await engine.download(video, quality: video.qualities[0])
        }
        #expect(StubServer.shared.mediaRequests.isEmpty)
        await #expect(throws: DownloadError.notAVideoLink) {
            accepted.value = true
            return try await engine.resolve("https://www.youtube.com/playlist?list=PL0000000000")
        }
    }

    @Test func refusalsAreFinalAndFetchNoMedia() async throws {
        let engine = try makeEngine(try library())
        defer { engine.shutDown() }
        // Each of these answers also issues a visitor ID; only a bot check is ever asked again.
        let cases: [(String, String, DownloadError)] = [
            ("player-drm", "Drm_Movie_0", .drmProtected),
            ("player-payment", "Paid_Film_0", .drmProtected),
            ("player-age", "Age_Gated_0", .ageRestricted),
            ("player-private", "Private_000", .privateVideo),
            ("player-members", "Members_000", .membersOnly),
            ("player-region", "Region_0000", .regionBlocked),
            ("player-content-check", "Warning_000", .contentWarning),
        ]
        for (fixture, videoID, expected) in cases {
            StubServer.shared.install(fake.handle)
            #expect(PlayerAnswer.visitorData(in: try Fixture.data(fixture)) != nil, "\(fixture)")
            fake.answers.value = ["101": [try Fixture.data(fixture)], "92": [try Fixture.data("player-kids-producer")]]
            await #expect(throws: expected) { try await engine.resolve("https://www.youtube.com/watch?v=\(videoID)") }
            // Asked once, of one client: a refusal is never retried another way.
            #expect(StubServer.shared.playerRequests.map { $0.value(forHTTPHeaderField: "X-YouTube-Client-Name") } == ["101"],
                    "\(fixture)")
            #expect(StubServer.shared.playerRequests.allSatisfy { $0.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == nil })
            #expect(StubServer.shared.mediaRequests.isEmpty)
        }
    }

    private func visitorHeaders() -> [String?] {
        StubServer.shared.playerRequests.map { $0.value(forHTTPHeaderField: "X-Goog-Visitor-Id") }
    }

    @Test func aBotCheckThatIssuesAVisitorIDIsAskedOnceMoreWithItAndTheIDIsKeptForTheRun() async throws {
        let samples = try await SampleMedia.files.value
        let files = [137: samples.video, 140: samples.audio, 18: samples.movie]
        fake.answers.value = ["101": [try Fixture.data("player-bot-check"),
                                      try FakeYouTube.answer("player-ok", files: files)]]
        fake.media.value = files
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        #expect(video.title == "Llamas at dawn (fixture)")
        #expect(visitorHeaders() == [nil, "FIXTURE_VISITOR"])
        #expect(StubServer.shared.playerRequests.allSatisfy { $0.httpShouldHandleCookies == false })

        // Later requests in the same run carry it from the start.
        _ = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        #expect(visitorHeaders() == [nil, "FIXTURE_VISITOR", "FIXTURE_VISITOR"])
        let saved = try await engine.download(video, quality: video.qualities[0])
        #expect(await library.allVideos() == [saved])
        #expect(StubServer.shared.mediaRequests.allSatisfy { $0.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == nil })

        // A new run starts without one: nothing was stored.
        let nextRun = try makeEngine(library)
        defer { nextRun.shutDown() }
        StubServer.shared.install(fake.handle)
        _ = try await nextRun.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        #expect(visitorHeaders() == [nil])
    }

    @Test func aBotCheckAfterTheRetryIsFinal() async throws {
        let engine = try makeEngine(try library())
        defer { engine.shutDown() }
        fake.answers.value = ["101": [try Fixture.data("player-bot-check")], "92": [try Fixture.data("player-kids-producer")]]
        await #expect(throws: DownloadError.botCheck) { try await engine.resolve("https://youtu.be/SkVqJ1SGeL0") }
        #expect(visitorHeaders() == [nil, "FIXTURE_VISITOR"])
        #expect(StubServer.shared.playerRequests.allSatisfy { $0.value(forHTTPHeaderField: "X-YouTube-Client-Name") == "101" })
        #expect(DownloadError.botCheck.errorDescription?.contains("confirm this isn't a bot") == true)

        // With that ID already sent, a bot check that issues the same ID again is final at once.
        StubServer.shared.install(fake.handle)
        await #expect(throws: DownloadError.botCheck) { try await engine.resolve("https://youtu.be/SkVqJ1SGeL0") }
        #expect(visitorHeaders() == ["FIXTURE_VISITOR"])
    }

    @Test func aBotCheckWithoutAVisitorIDIsFinalAtOnce() async throws {
        let engine = try makeEngine(try library())
        defer { engine.shutDown() }
        var object = try Fixture.object("player-bot-check")
        object["responseContext"] = ["maxAgeSeconds": 0]
        fake.answers.value = ["101": [try JSONSerialization.data(withJSONObject: object)],
                              "92": [try Fixture.data("player-kids-producer")]]
        await #expect(throws: DownloadError.botCheck) { try await engine.resolve("https://youtu.be/SkVqJ1SGeL0") }
        #expect(visitorHeaders() == [nil])
    }

    @Test func madeForKidsVideosAreAskedOfTheProducerClient() async throws {
        let engine = try makeEngine(try library(), av1: true)
        defer { engine.shutDown() }
        fake.answers.value = ["101": [try Fixture.data("player-kids-visionos")], "92": [try Fixture.data("player-kids-producer")]]
        let video = try await engine.resolve("https://www.youtube.com/watch?v=Kids_Song_7")
        #expect(video.qualities.map(\.label) == ["1080p", "720p", "360p"])
        #expect(video.answer.client == .iOSProducer)
        #expect(StubServer.shared.playerRequests.map { $0.value(forHTTPHeaderField: "X-YouTube-Client-Name") } == ["101", "92"])

        // When the second client refuses too, the first refusal is reported.
        StubServer.shared.install(fake.handle)
        fake.answers.value = ["101": [try Fixture.data("player-kids-visionos")], "92": [try Fixture.data("player-kids-visionos")]]
        await #expect(throws: DownloadError.unavailable(reason: "Video unavailable")) {
            try await engine.resolve("https://www.youtube.com/watch?v=Kids_Song_7")
        }
        #expect(StubServer.shared.playerRequests.count == 2)

        // A refusal with a reason is final.
        StubServer.shared.install(fake.handle)
        fake.answers.value = ["101": [try Fixture.data("player-removed")], "92": [try Fixture.data("player-kids-producer")]]
        await #expect(throws: DownloadError.unavailable(reason: "This video has been removed by the uploader")) {
            try await engine.resolve("https://www.youtube.com/watch?v=Removed_000")
        }
        #expect(StubServer.shared.playerRequests.count == 1)
    }

    @Test func notEnoughSpaceStopsBeforeAnythingIsWritten() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        capacity.value = 50_000
        let total = Int64(samples.video.count + samples.audio.count)
        await #expect(throws: DownloadError.notEnoughSpace(needed: 2 * total + 200 * 1024 * 1024, available: 50_000)) {
            try await engine.download(video, quality: video.qualities[0])
        }
        #expect(try contents(library, "Downloads").isEmpty)
        #expect(StubServer.shared.mediaRequests.isEmpty)
    }

    @Test func aFailedDownloadResumesWithRangeRequestsForTheMissingSegmentsOnly() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        let library = try library()
        let engine = try makeEngine(library, retries: [])
        defer { engine.shutDown() }
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        let cut = Int64(3 * segmentSize)
        fake.rule.value = { itag, range, _ in
            itag == 140 && (range?.lowerBound ?? 0) >= cut ? StubServer.Reply(failure: .networkConnectionLost) : nil
        }
        await #expect(throws: DownloadError.network(code: URLError.Code.networkConnectionLost.rawValue)) {
            try await engine.download(video, quality: video.qualities[0])
        }
        let interrupted = await engine.interruptedDownloads()
        let pending = try #require(interrupted.first)
        #expect(interrupted.count == 1)
        #expect(pending.videoID == "Fx7_q2Lr9aZ" && pending.title == video.title && pending.qualityLabel == "1080p")
        #expect(pending.receivedBytes == Int64(samples.video.count) + cut)
        #expect(pending.totalBytes == Int64(samples.video.count + samples.audio.count))
        #expect(await library.allVideos().isEmpty)

        fake.rule.value = nil
        let before = StubServer.shared.log.count
        let saved = try await engine.resume(pending)
        let resumed = StubServer.shared.log.dropFirst(before).filter { $0.url?.path == "/videoplayback" }
        let expected = Segment.plan(job: pending.id, role: .audio, length: Int64(samples.audio.count), segmentSize: segmentSize)
            .filter { $0.range.lowerBound >= cut }.map { "bytes=\($0.range.lowerBound)-\($0.range.upperBound)" }
        #expect(Set(resumed.compactMap { $0.value(forHTTPHeaderField: "Range") }) == Set(expected))
        #expect(resumed.count == expected.count)
        #expect(resumed.allSatisfy { $0.url?.query?.hasPrefix("itag=140") == true })
        #expect(await library.allVideos() == [saved])
        #expect(try contents(library, "Downloads").isEmpty)
        #expect(await engine.interruptedDownloads().isEmpty)
    }

    /// The destination folder is part of the download's record: after Trice is relaunched the
    /// stopped download still lists it and its video lands there, or in Unfiled once it is gone.
    @Test func aDownloadKeepsItsFolderThroughARelaunch() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        var library = try library()
        let music = try await library.createFolder(named: "Music", kind: .music)
        let films = try await library.createFolder(named: "Films", kind: .video)
        var engine = try makeEngine(library, retries: [])
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        let cut = 2 * segmentSize
        fake.rule.value = { itag, range, _ in
            itag == 140 && (range?.lowerBound ?? 0) >= cut ? StubServer.Reply(failure: .networkConnectionLost) : nil
        }
        await #expect(throws: DownloadError.network(code: URLError.Code.networkConnectionLost.rawValue)) {
            try await engine.download(video, quality: video.qualities[0], into: music.id)
        }
        await #expect(throws: DownloadError.network(code: URLError.Code.networkConnectionLost.rawValue)) {
            try await engine.download(video, quality: video.qualities[0], into: films.id)
        }
        engine.shutDown()

        // A relaunch: a new library and engine on the same folders.
        library = try self.library()
        engine = try makeEngine(library, retries: [])
        defer { engine.shutDown() }
        let stopped = await engine.interruptedDownloads()
        #expect(Set(stopped.map(\.folderID)) == [music.id, films.id])
        fake.rule.value = nil
        let song = try await engine.resume(try #require(stopped.first { $0.folderID == music.id }))
        #expect(song.folderID == music.id)
        try await library.deleteFolder(films.id, deletingItems: false)
        let film = try await engine.resume(try #require(stopped.first { $0.folderID == films.id }))
        #expect(film.folderID == nil, "its folder was deleted, so it is Unfiled")
        #expect(await library.allVideos().count == 2)
    }

    @Test func cancellingKeepsFinishedSegmentsUntilDiscarded() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        fake.rule.value = { itag, _, _ in
            itag == 140 ? StubServer.Reply(status: 503, delay: 30) : nil
        }
        let task = Task { try await engine.download(video, quality: video.qualities[0]) }
        // Cancel once every picture segment is on disk; the stub holds the sound segments back.
        let deadline = Date().addingTimeInterval(30)
        while try finishedSegments(in: engine, role: "video") < segments(samples.video) {
            guard Date() < deadline else {
                Issue.record("The picture segments never arrived.")
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        // The same download can't run twice.
        let running = try #require(try FileManager.default.contentsOfDirectory(atPath: engine.directory.path).first)
        let twice = InterruptedDownload(id: try #require(UUID(uuidString: running)), videoID: video.videoID,
                                        title: video.title, sourceURL: video.sourceURL, qualityLabel: "1080p",
                                        receivedBytes: 0, totalBytes: 0, startedAt: now)
        await #expect(throws: DownloadError.alreadyDownloading) { try await engine.resume(twice) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let videoBytes = Int64(samples.video.count)

        let pending = try #require(await engine.interruptedDownloads().first)
        #expect(pending.receivedBytes == videoBytes)
        await engine.discard(pending)
        #expect(await engine.interruptedDownloads().isEmpty)
        #expect(try contents(library, "Downloads").isEmpty)
        #expect(await library.allVideos().isEmpty)
    }

    @Test func aStreamThatChangesSizeStopsTheDownload() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        // The server now states a longer sound stream than the answer did.
        fake.media.update { $0[140] = samples.audio + Data(count: 100) }
        await #expect(throws: DownloadError.streamChanged) { try await engine.download(video, quality: video.qualities[0]) }
        #expect(await library.allVideos().isEmpty)
    }

    @Test func streamsThatStateTheirFullLengthAreSavedAtTheirRealLength() async throws {
        let samples = try await SampleMedia.files.value
        let folder = temporary.appendingPathComponent("youtube-shaped")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let video = folder.appendingPathComponent("video.mp4"), audio = folder.appendingPathComponent("audio.m4a")
        try samples.video.write(to: video)
        try samples.audio.write(to: audio)
        try SampleMedia.declareFullLength(of: video, seconds: 2)
        try SampleMedia.declareFullLength(of: audio, seconds: 2)
        let files = [137: try Data(contentsOf: video), 140: try Data(contentsOf: audio), 18: samples.movie]
        fake.answers.value = ["101": [try FakeYouTube.answer("player-ok", files: files)]]
        fake.media.value = files
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let found = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        let saved = try await engine.download(found, quality: found.qualities[0])
        #expect(abs(saved.duration - 2) < 0.1, "\(saved.duration) s")
    }

    @Test func aFileLongerThanTheVideoIsNotAdded() async throws {
        let samples = try await SampleMedia.files.value
        let files = [137: samples.video, 140: samples.audio, 18: samples.movie]
        // YouTube states half a second, for the video and every stream; the streams last two.
        fake.answers.value = ["101": [try FakeYouTube.answer("player-ok", files: files, milliseconds: 500) { object in
            var streaming = object["streamingData"] as? [String: Any] ?? [:]
            for key in ["formats", "adaptiveFormats"] {
                streaming[key] = (streaming[key] as? [[String: Any]] ?? []).map { $0.merging(["approxDurationMs": "500"]) { $1 } }
            }
            object["streamingData"] = streaming
        }]]
        fake.media.value = files
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let found = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        do {
            _ = try await engine.download(found, quality: found.qualities[0])
            Issue.record("A file four times longer than the video was added")
        } catch let DownloadError.combinedTooLong(seconds, expected, detail) {
            #expect(abs(seconds - 2) < 0.1 && expected == 0.5)
            #expect(detail.contains("YouTube states 0.5 s"))
            #expect(DownloadError.combinedTooLong(seconds: seconds, expected: expected, detail: detail)
                .errorDescription?.hasPrefix("The combined file is longer than the video (2 s instead of") == true)
        }
        #expect(await library.allVideos().isEmpty)
        #expect(try contents(library, "Media").isEmpty)
    }

    @Test func expiredAddressesAreAskedForAgain() async throws {
        let samples = try await SampleMedia.files.value
        let files = [137: samples.video, 140: samples.audio, 18: samples.movie]
        fake.answers.value = ["101": [try FakeYouTube.answer("player-ok", files: files, token: "old"),
                                      try FakeYouTube.answer("player-ok", files: files, token: "new")]]
        fake.media.value = files
        fake.rule.value = { _, _, token in token == "old" ? StubServer.Reply(status: 403) : nil }
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        let saved = try await engine.download(video, quality: video.qualities[0])
        #expect(await library.allVideos() == [saved])
        #expect(StubServer.shared.playerRequests.count == 2)

        // Addresses refused even after asking again twice: YouTube changed something.
        StubServer.shared.install(fake.handle)
        fake.answers.value = ["101": [try FakeYouTube.answer("player-ok", files: files, token: "old")]]
        let again = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        await #expect(throws: DownloadError.extractionChanged(detail: "YouTube refused the stream addresses (HTTP 403).")) {
            try await engine.download(again, quality: again.qualities[0])
        }
        #expect(StubServer.shared.playerRequests.count == 3)
    }

    @Test func aSingleFileQualityIsImportedWithoutCombiningAndAfterThePrerollWait() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples) { object in
            var streaming = object["streamingData"] as? [String: Any] ?? [:]
            streaming["adaptiveFormats"] = []
            object["streamingData"] = streaming
            object["adPlacements"] = [["adPlacementRenderer": [
                "config": ["adPlacementConfig": ["kind": "AD_PLACEMENT_KIND_START"]],
                "renderer": ["instreamVideoAdRenderer": ["playerVars": "length_seconds=15"]],
            ]]]
        }
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        engine.setAllowsCellular(true)
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        #expect(video.qualities.map(\.id) == ["v18"])
        let reports = Locked<[DownloadProgress]>([])
        let saved = try await engine.download(video, quality: video.qualities[0]) { progress in
            reports.update { $0.append(progress) }
        }
        #expect(abs(saved.duration - 2) < 0.1)
        #expect(slept.value == [15])
        #expect(reports.value.first?.phase == .waiting(until: now.addingTimeInterval(15)))
        #expect(StubServer.shared.mediaRequests.count == segments(samples.movie))
        #expect(StubServer.shared.mediaRequests.allSatisfy { $0.url?.query?.hasPrefix("itag=18") == true })
        #expect(StubServer.shared.mediaRequests.allSatisfy { $0.allowsCellularAccess })
    }

    @Test func leftoversAreCleanedUpAndOnlyRealInterruptionsListed() async throws {
        let library = try library()
        let local = temporary.appendingPathComponent("Clip.mp4")
        try Data([1, 2, 3]).write(to: local)
        let finished = try await library.importVideo(from: local, duration: 5)
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func folder(_ name: String) throws -> URL {
            let url = engine.directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func job(_ id: UUID, staged: UUID? = nil) -> DownloadJob {
            DownloadJob(id: id, videoID: "Fx7_q2Lr9aZ", title: "Llamas", client: "VISIONOS", qualityLabel: "720p",
                        createdAt: now, streams: [.init(role: .single, itag: 18, contentLength: 3000, audioTrackID: nil)],
                        stagedID: staged)
        }
        let done = UUID(), unreadable = UUID(), pending = UUID(), newer = UUID()
        try encoder.encode(job(done, staged: finished.id)).write(to: folder(done.uuidString.lowercased()).appendingPathComponent("job.json"))
        _ = try folder(unreadable.uuidString.lowercased())
        let pendingFolder = try folder(pending.uuidString.lowercased())
        try encoder.encode(job(pending)).write(to: pendingFolder.appendingPathComponent("job.json"))
        try Data(count: Int(segmentSize)).write(to: pendingFolder.appendingPathComponent("single-0-1023.part"))
        try Data(count: 10).write(to: pendingFolder.appendingPathComponent("single-1024-2047.part"))
        try Data(#"{"version":99}"#.utf8).write(to: folder(newer.uuidString.lowercased()).appendingPathComponent("job.json"))
        _ = try folder("Notes")

        let listed = await engine.interruptedDownloads()
        #expect(listed.map(\.id) == [pending])
        #expect(listed.first?.receivedBytes == segmentSize)
        #expect(listed.first?.sourceURL.absoluteString == "https://www.youtube.com/watch?v=Fx7_q2Lr9aZ")
        #expect(Set(try contents(library, "Downloads"))
            == [pending.uuidString.lowercased(), newer.uuidString.lowercased(), "Notes"])
    }

    // MARK: The sound alone, the channel and the thumbnail

    @Test func theSoundAloneIsSavedAsM4AAtItsRealLengthWithItsChannelAndArtwork() async throws {
        let samples = try await SampleMedia.files.value
        // YouTube's shape: the sound stream states its whole length on top of its fragments' own.
        let shaped = temporary.appendingPathComponent("audio.m4a")
        try samples.audio.write(to: shaped)
        try SampleMedia.declareFullLength(of: shaped, seconds: 2)
        let sound = try Data(contentsOf: shaped)
        let files = [137: samples.video, 140: sound, 18: samples.movie]
        fake.answers.value = ["101": [try FakeYouTube.answer("player-ok", files: files)]]
        fake.media.value = files
        fake.serveThumbnail()
        let library = try library()
        let music = try await library.createFolder(named: "Music", kind: .music)
        let engine = try makeEngine(library)
        defer { engine.shutDown() }

        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        #expect(video.thumbnailURL?.absoluteString == "https://i.ytimg.com/vi/Fx7_q2Lr9aZ/maxresdefault.jpg")
        let audio = try #require(video.audioOnly)
        #expect(audio.label == "Audio only" && audio.codec == .aac && audio.format.itag == 140)
        #expect(audio.bitrate == 129_500 && audio.estimatedBytes == Int64(sound.count))

        let reports = Locked<[DownloadProgress]>([])
        let saved = try await engine.downloadAudio(video, into: music.id) { progress in reports.update { $0.append(progress) } }
        #expect(saved.fileName.hasSuffix(".m4a") && saved.isAudio)
        #expect(saved.title == "Llamas at dawn (fixture)" && saved.sourceURL == video.sourceURL)
        #expect(saved.channel == "Trice fixtures" && saved.folderID == music.id)
        #expect(saved.loudness.map { abs($0 - -17.2) < 1e-9 } == true, "the loudness YouTube states")
        // Without the repair of the stated length it would last four seconds and not be added.
        #expect(abs(saved.duration - 2) < 0.1, "\(saved.duration) s")
        #expect(try Data(contentsOf: #require(library.artworkURL(for: saved))) == FakeYouTube.thumbnail)
        #expect(await library.allVideos() == [saved])
        #expect(try contents(library, "Media") == [saved.fileName])
        #expect(try contents(library, "Downloads").isEmpty)
        let inspection = try await MediaMuxer.inspect(library.mediaURL(for: saved))
        #expect(inspection.hasAudio && !inspection.hasVideo && inspection.isPlayable)

        // Only the sound was fetched, and the thumbnail once, without a cookie or the visitor ID.
        let media = StubServer.shared.mediaRequests
        #expect(media.count == segments(sound))
        #expect(media.allSatisfy { $0.url?.query?.hasPrefix("itag=140") == true })
        let images = StubServer.shared.imageRequests
        #expect(images.map { $0.url?.absoluteString } == ["https://i.ytimg.com/vi/Fx7_q2Lr9aZ/maxresdefault.jpg"])
        #expect(images.allSatisfy {
            $0.value(forHTTPHeaderField: "Cookie") == nil && $0.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == nil
        })
        // Nothing is combined.
        let phases = reports.value.map(\.phase)
        #expect(phases.first == .downloading && phases.last == .importing && !phases.contains(.combining))
    }

    /// What a download saves, its folder, its channel and its thumbnail are part of its record, so
    /// a sound-only download stopped before a relaunch still lands as sound, in its folder.
    @Test func aSoundOnlyDownloadResumesAfterARelaunchAsSoundInItsFolder() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        fake.serveThumbnail()
        var library = try library()
        let music = try await library.createFolder(named: "Music", kind: .music)
        var engine = try makeEngine(library, retries: [])
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        let cut = 2 * segmentSize
        fake.rule.value = { itag, range, _ in
            itag == 140 && (range?.lowerBound ?? 0) >= cut ? StubServer.Reply(failure: .networkConnectionLost) : nil
        }
        await #expect(throws: DownloadError.network(code: URLError.Code.networkConnectionLost.rawValue)) {
            try await engine.downloadAudio(video, into: music.id)
        }
        engine.shutDown()
        let folder = try #require(try FileManager.default.contentsOfDirectory(at: engine.directory,
                                                                              includingPropertiesForKeys: nil).first)
        let record = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: folder.appendingPathComponent("job.json"))) as? [String: Any])
        #expect(record["version"] as? Int == 2 && record["kind"] as? String == "audio")
        #expect(record["channel"] as? String == "Trice fixtures")
        #expect(record["thumbnailURL"] as? String == "https://i.ytimg.com/vi/Fx7_q2Lr9aZ/maxresdefault.jpg")
        #expect((record["loudness"] as? Double).map { abs($0 - -17.2) < 1e-9 } == true)
        #expect(try Data(contentsOf: folder.appendingPathComponent("thumbnail.jpg")) == FakeYouTube.thumbnail)

        // A relaunch: a new library and engine on the same folders. The thumbnail fetched before
        // is used, so it isn't asked for again.
        library = try self.library()
        engine = try makeEngine(library, retries: [])
        defer { engine.shutDown() }
        let stopped = try #require(await engine.interruptedDownloads().first)
        #expect(stopped.isAudioOnly && stopped.folderID == music.id && stopped.qualityLabel == "Audio only")
        #expect(stopped.receivedBytes == cut && stopped.totalBytes == Int64(samples.audio.count))
        fake.rule.value = nil
        let saved = try await engine.resume(stopped)
        #expect(saved.fileName.hasSuffix(".m4a") && saved.folderID == music.id && saved.channel == "Trice fixtures")
        #expect(saved.loudness.map { abs($0 - -17.2) < 1e-9 } == true, "kept through the relaunch")
        #expect(library.artworkURL(for: saved) != nil)
        #expect(await library.allVideos() == [saved])
        #expect(try contents(library, "Downloads").isEmpty)
        #expect(StubServer.shared.mediaRequests.allSatisfy { $0.url?.query?.hasPrefix("itag=140") == true })
        #expect(StubServer.shared.imageRequests.count == 1)
    }

    @Test func aThumbnailThatCantBeFetchedNeverFailsADownload() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        let quality = try #require(video.qualities.first)

        // Fetched, the thumbnail becomes a video's artwork too, next to its channel.
        fake.serveThumbnail()
        let withArtwork = try await engine.download(video, quality: quality)
        #expect(withArtwork.channel == "Trice fixtures" && !withArtwork.isAudio)
        #expect(try Data(contentsOf: #require(library.artworkURL(for: withArtwork))) == FakeYouTube.thumbnail)

        // Not found, cut off, not a JPEG or too large: the video arrives without artwork.
        let failures: [StubServer.Reply] = [
            StubServer.Reply(status: 404),
            StubServer.Reply(failure: .cannotFindHost),
            StubServer.Reply(headers: ["Content-Type": "image/webp"], body: Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)),
            StubServer.Reply(body: FakeYouTube.thumbnail + Data(count: VideoLibrary.maximumArtworkBytes)),
        ]
        for failure in failures {
            fake.images.value["/vi/Fx7_q2Lr9aZ/maxresdefault.jpg"] = failure
            let saved = try await engine.download(video, quality: quality)
            #expect(library.artworkURL(for: saved) == nil && saved.channel == "Trice fixtures")
        }
        #expect(await library.allVideos().count == 1 + failures.count)
        #expect(try contents(library, "Downloads").isEmpty)
        #expect(StubServer.shared.imageRequests.count == 1 + failures.count)
    }

    @Test func anAnswerWithoutAACOffersNoSoundOnlyChoice() async throws {
        let samples = try await SampleMedia.files.value
        // Besides the single-file stream, the only sound is Opus in WebM, which AVFoundation can't read.
        try serveOK(samples) { object in
            var streaming = object["streamingData"] as? [String: Any] ?? [:]
            streaming["adaptiveFormats"] = (streaming["adaptiveFormats"] as? [[String: Any]] ?? []).filter {
                ($0["mimeType"] as? String)?.hasPrefix("audio/mp4") != true
            }
            object["streamingData"] = streaming
        }
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let video = try await engine.resolve("https://youtu.be/Fx7_q2Lr9aZ")
        #expect(video.audioOnly == nil && video.qualities.map(\.id) == ["v18"])
        await #expect(throws: DownloadError.audioOnlyUnavailable) { try await engine.downloadAudio(video) }
        #expect(DownloadError.audioOnlyUnavailable.errorDescription
            == "YouTube doesn't offer this video's sound on its own as AAC, so Trice can't save it as audio only. "
                + "Download the video instead.")
        #expect(StubServer.shared.mediaRequests.isEmpty && StubServer.shared.imageRequests.isEmpty)
        #expect(try contents(library, "Downloads").isEmpty)
    }

    /// A download stopped by an older Trice, whose record is version 1, still resumes as a video.
    @Test func aRecordFromBeforeSoundOnlyDownloadsStillResumesAsAVideo() async throws {
        let samples = try await SampleMedia.files.value
        try serveOK(samples)
        let library = try library()
        let engine = try makeEngine(library)
        defer { engine.shutDown() }
        let id = UUID()
        let folder = engine.directory.appendingPathComponent(id.uuidString.lowercased())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // As version 1 wrote it: keys sorted, dates in ISO 8601, and no kind, channel or thumbnail.
        let record = """
            {"client":"VISIONOS","createdAt":"2026-12-06T15:21:00Z","id":"\(id.uuidString)","qualityLabel":"360p",\
            "statedDuration":2,"streams":[{"contentLength":\(samples.movie.count),"itag":18,"role":"single"}],\
            "title":"Llamas at dawn (fixture)","version":1,"videoID":"Fx7_q2Lr9aZ"}
            """
        try Data(record.utf8).write(to: folder.appendingPathComponent("job.json"))
        let stopped = try #require(await engine.interruptedDownloads().first)
        #expect(!stopped.isAudioOnly && stopped.qualityLabel == "360p" && stopped.folderID == nil)
        let saved = try await engine.resume(stopped)
        #expect(!saved.isAudio && saved.fileName.hasSuffix(".mp4") && saved.channel == nil)
        #expect(abs(saved.duration - 2) < 0.1)
        #expect(library.artworkURL(for: saved) == nil && StubServer.shared.imageRequests.isEmpty)
    }
}
