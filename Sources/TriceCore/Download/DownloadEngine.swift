import Foundation

/// A YouTube video that can be downloaded, as `DownloadEngine.resolve` found it.
public struct YouTubeVideo: Sendable, Identifiable {
    public var id: String { videoID }
    public let videoID: String
    /// The title the item is saved with: YouTube's, or one the person chose before downloading.
    public var title: String
    /// The channel's name, which the library keeps as the item's channel, also its artist; or the
    /// artist the person chose before downloading.
    public var author: String?
    /// Seconds, as YouTube states it. The library stores the length read from the finished file.
    public let duration: Double
    /// The watch page, which the library keeps as the video's source.
    public let sourceURL: URL
    /// The thumbnail a download keeps as the item's artwork: the largest JPEG on YouTube's image
    /// hosts, up to 1280 pixels wide. Nil when YouTube's answer has none.
    public let thumbnailURL: URL?
    /// What this device can play, best first. The first is the default choice.
    public let qualities: [DownloadQuality]
    /// The sound on its own, for `DownloadEngine.downloadAudio`. Nil when YouTube offers no AAC
    /// stream of it.
    public let audioOnly: AudioOnlyQuality?
    /// Every stream YouTube offered, including those this device can't play.
    public let formats: [MediaFormat]
    let answer: PlayerAnswer
}

public struct DownloadProgress: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// YouTube serves the streams once the time of its preroll ad has passed.
        case waiting(until: Date)
        case downloading
        case combining
        case importing
    }

    public let phase: Phase
    public let receivedBytes: Int64
    public let totalBytes: Int64

    public var fraction: Double { totalBytes > 0 ? min(1, Double(receivedBytes) / Double(totalBytes)) : 0 }
}

/// A download that stopped before it reached the library: cancelled, failed, or cut off when
/// Trice quit. Its finished segments are kept until it is resumed or discarded.
public struct InterruptedDownload: Sendable, Identifiable, Hashable {
    public let id: UUID
    public let videoID: String
    public let title: String
    public let sourceURL: URL
    public let qualityLabel: String
    public let receivedBytes: Int64
    public let totalBytes: Int64
    public let startedAt: Date
    /// The library folder it goes into; nil for Unfiled.
    public var folderID: UUID? = nil
    /// It saves the sound only, as an M4A file.
    public var isAudioOnly = false
}

/// Downloads ordinary public YouTube videos into a `VideoLibrary`: resolve a link, pick one of
/// its qualities or the sound only, download.
///
/// A download fetches its streams in byte-range segments (on iOS through a background
/// `URLSession`, so it continues while Trice is suspended), joins them, combines picture and
/// sound into one MP4 without re-encoding, or keeps the sound alone as an M4A file, and adds the
/// result through the library's import pipeline: staged in `Media/`, committed to the catalog,
/// kept out of backups. The item keeps the video's channel, and its thumbnail as artwork. Work in
/// progress lives in `Downloads/<id>/` next to `Media/`, also out of backups. A download that
/// stops keeps its finished segments: `interruptedDownloads()` lists it and `resume` continues it.
///
/// Nothing here signs in, sends cookies or tokens, runs YouTube's JavaScript or deciphers stream
/// addresses. Like a browser, it uses the anonymous visitor ID YouTube issues on its first
/// answer: when YouTube answers with its bot check and issues one, that request is made once more
/// with it, and the ID is kept in memory for the rest of the run, never on disk. A second bot
/// check is final. DRM-protected, paid, Premium-only, private, members-only and age-restricted
/// videos are refused with a plain message, and so is any video behind a content warning; none of
/// those is ever asked again. Keep one engine per library, for the life of the process.
public actor DownloadEngine {
    struct Options: Sendable {
        var apiConfiguration: @Sendable () -> URLSessionConfiguration = {
            DownloadEngine.withoutCookies(.ephemeral)
        }
        var mediaConfiguration: @Sendable (String) -> URLSessionConfiguration = DownloadEngine.mediaConfiguration
        var clients: [InnerTubeClient] = InnerTubeClient.preferred
        var support: PlaybackSupport = .current
        /// YouTube serves 10 MB ranges at full speed; yt-dlp uses the same size.
        var segmentSize: Int64 = 10 * 1024 * 1024
        var availableCapacity: @Sendable (URL) throws -> Int64? = VideoLibrary.importantCapacity
        /// Space left free after a download, so it never fills the device.
        var spaceMargin: Int64 = 200 * 1024 * 1024
        var noticeAccepted: @Sendable () -> Bool = { DownloadNotice.isAccepted() }
        var now: @Sendable () -> Date = { Date() }
        var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
        /// Waits before retrying after network or server errors; one retry per entry. The count
        /// starts again whenever a round of segments makes progress.
        var retryDelays: [TimeInterval] = [2, 8, 20]
        /// Segments requested at once. A background session gets every segment up front, so the
        /// system keeps downloading while Trice is suspended; an in-process session takes a few at
        /// a time, as tasks waiting for a connection would time out.
        var parallelSegments: Int? = DownloadEngine.usesBackgroundSession ? nil : 4
    }

    public static let defaultSessionIdentifier = (Bundle.main.bundleIdentifier ?? "Trice") + ".downloads"

    public nonisolated let library: VideoLibrary
    /// `Downloads/` next to the library's `Media/`.
    public nonisolated let directory: URL
    nonisolated let options: Options
    private nonisolated let api: URLSession
    private nonisolated let downloader: SegmentDownloader
    private nonisolated let visitor = VisitorSession()
    private var running: Set<UUID> = []

    /// `sessionIdentifier` names the background session on iOS. Use the default unless the app
    /// runs more than one engine, which it should not.
    public init(library: VideoLibrary, sessionIdentifier: String = DownloadEngine.defaultSessionIdentifier) throws {
        try self.init(library: library, sessionIdentifier: sessionIdentifier, options: Options())
    }

    init(library: VideoLibrary, sessionIdentifier: String, options: Options) throws {
        self.library = library
        self.options = options
        directory = library.directory.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        VideoLibrary.excludeFromBackup(directory)
        api = URLSession(configuration: options.apiConfiguration())
        downloader = SegmentDownloader(root: directory, configuration: options.mediaConfiguration(sessionIdentifier))
        // Adopts what a background session kept running while Trice was not, and stops transfers
        // of downloads that were discarded.
        Task { [downloader] in await downloader.restoreRunningTasks() }
    }

    #if DEBUG
    /// For UI tests, and only in debug builds: every request, to the player API and for streams,
    /// goes through `protocolClass` instead of the network, and the notice counts as accepted
    /// when `noticeAccepted` says so.
    public init(library: VideoLibrary, routingRequestsThrough protocolClass: AnyClass,
                noticeAccepted: @escaping @Sendable () -> Bool) throws {
        var options = Options()
        let configuration: @Sendable () -> URLSessionConfiguration = {
            let configuration = DownloadEngine.withoutCookies(.ephemeral)
            configuration.protocolClasses = [protocolClass]
            return configuration
        }
        options.apiConfiguration = configuration
        options.mediaConfiguration = { _ in configuration() }
        options.parallelSegments = 4
        options.segmentSize = 4096
        options.noticeAccepted = noticeAccepted
        try self.init(library: library, sessionIdentifier: "ui-tests", options: options)
    }
    #endif

    /// Whether downloads may use cellular data. Off unless the app turns it on; segments then wait
    /// for Wi-Fi. Applies to segments requested after the change, so to downloads started or
    /// resumed from then on.
    public nonisolated func setAllowsCellular(_ allowed: Bool) {
        downloader.setAllowsCellular(allowed)
    }

    /// Passes on the completion handler iOS gives `application(_:handleEventsForBackgroundURLSession:
    /// completionHandler:)` for this engine's session; it is called once the finished transfers are filed.
    public nonisolated func handleBackgroundEvents(completion: @escaping @Sendable () -> Void) {
        downloader.setEventsFinishedHandler(completion)
    }

    /// Asks YouTube about a link and lists the qualities this device can play.
    public func resolve(_ link: String) async throws -> YouTubeVideo {
        guard options.noticeAccepted() else { throw DownloadError.noticeNotAccepted }
        guard let parsed = YouTubeLink(link) else { throw DownloadError.notAVideoLink }
        let answer = try await playerAnswer(videoID: parsed.videoID, preferring: nil)
        let qualities = DownloadQuality.menu(for: answer.formats, duration: answer.duration, support: options.support)
        guard !qualities.isEmpty else { throw DownloadError.noPlayableFormat }
        return YouTubeVideo(videoID: answer.videoID, title: answer.title, author: answer.author,
                            duration: answer.duration, sourceURL: parsed.watchURL, thumbnailURL: answer.thumbnail,
                            qualities: qualities,
                            audioOnly: AudioOnlyQuality.best(in: answer.formats, duration: answer.duration),
                            formats: answer.formats, answer: answer)
    }

    /// Downloads one of `video`'s qualities into the library, in the folder `folderID` (nil for
    /// Unfiled), and returns the new library entry, with the video's channel and its thumbnail as
    /// artwork. Cancelling the calling task stops the transfer and keeps what was downloaded for
    /// `resume`, which still puts it in that folder.
    public func download(_ video: YouTubeVideo, quality: DownloadQuality, into folderID: UUID? = nil,
                         progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }) async throws -> Video {
        guard options.noticeAccepted() else { throw DownloadError.noticeNotAccepted }
        guard !library.health.isReadOnly else { throw LibraryError.newerLibrary }
        guard video.qualities.contains(quality) else { throw DownloadError.noPlayableFormat }
        let parts = [(quality.audio == nil ? StreamRole.single : .video, quality.video)]
            + (quality.audio.map { [(StreamRole.audio, $0)] } ?? [])
        return try await start(video, kind: .video, label: quality.label, parts: parts, into: folderID, progress: progress)
    }

    /// Downloads only the sound of `video` (`video.audioOnly`) into the library as an M4A file, in
    /// the folder `folderID` (nil for Unfiled), and returns the new library entry, with the
    /// video's channel and its thumbnail as artwork. Nothing is combined: the AAC stream is kept as
    /// it is, after the same repair of its stated length a video's streams get. Cancelling and
    /// resuming work as for `download`.
    public func downloadAudio(_ video: YouTubeVideo, into folderID: UUID? = nil,
                              progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }) async throws -> Video {
        guard options.noticeAccepted() else { throw DownloadError.noticeNotAccepted }
        guard !library.health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let audio = video.audioOnly else { throw DownloadError.audioOnlyUnavailable }
        return try await start(video, kind: .audio, label: audio.label, parts: [(.audio, audio.format)],
                               into: folderID, progress: progress)
    }

    /// Records a new download of `parts`, the chosen streams and what each is, and runs it.
    private func start(_ video: YouTubeVideo, kind: DownloadJob.Kind, label: String, parts: [(StreamRole, MediaFormat)],
                       into folderID: UUID?, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> Video {
        var answer = video.answer
        if answer.expiresAt.timeIntervalSince(options.now()) < 600 {
            answer = try await playerAnswer(videoID: video.videoID, preferring: answer.client.name)
        }
        var streams: [DownloadJob.Stream] = []
        for (role, chosen) in parts {
            guard let format = answer.formats.first(where: { $0.itag == chosen.itag && $0.audioTrack?.id == chosen.audioTrack?.id }) else {
                throw DownloadError.streamChanged
            }
            var length = format.contentLength ?? 0
            if length == 0 { length = try await probeLength(format.url, userAgent: answer.client.userAgent) }
            streams.append(DownloadJob.Stream(role: role, itag: format.itag, contentLength: length,
                                              audioTrackID: format.audioTrack?.id))
        }
        let stated = ([answer.duration] + parts.compactMap { $0.1.duration }).max() ?? 0
        // The sound's own loudness, else any stream's: YouTube states the same for each.
        let loudnessDb = parts.first { $0.0 != .video }?.1.loudnessDb ?? answer.formats.lazy.compactMap(\.loudnessDb).first
        let job = DownloadJob(id: UUID(), videoID: video.videoID, title: video.title, client: answer.client.name,
                              qualityLabel: label, createdAt: options.now(), streams: streams,
                              statedDuration: stated > 0 ? stated : nil, folderID: folderID, kind: kind,
                              channel: video.author, thumbnailURL: video.thumbnailURL,
                              loudness: loudnessDb.map(Loudness.fromYouTube))
        try checkSpace(for: job)
        try FileManager.default.createDirectory(at: folder(for: job.id), withIntermediateDirectories: false)
        try save(job)
        return try await run(job, answer: answer, progress: progress)
    }

    /// Downloads that stopped before reaching the library, oldest first. Finished leftovers and
    /// folders without a readable record are deleted.
    public func interruptedDownloads() async -> [InterruptedDownload] {
        let inLibrary = Set(await library.allVideos().map(\.id))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var found: [InterruptedDownload] = []
        for name in names {
            guard let id = UUID(uuidString: name), id.uuidString.lowercased() == name, !running.contains(id) else { continue }
            let folder = folder(for: id)
            guard let job = loadJob(id) else {
                if !hasNewerRecord(id) {
                    try? FileManager.default.removeItem(at: folder)
                    await downloader.cancel(job: id)
                }
                continue
            }
            if let staged = job.stagedID, inLibrary.contains(staged) {
                try? FileManager.default.removeItem(at: folder)
                await downloader.cancel(job: id)
                continue
            }
            found.append(InterruptedDownload(
                id: id, videoID: job.videoID, title: job.title, sourceURL: YouTubeLink.watchURL(job.videoID),
                qualityLabel: job.qualityLabel, receivedBytes: receivedBytes(job), totalBytes: job.totalBytes,
                startedAt: job.createdAt, folderID: job.folderID, isAudioOnly: job.kind == .audio))
        }
        return found.sorted { $0.startedAt < $1.startedAt }
    }

    /// Continues an interrupted download from its last finished segment.
    public func resume(_ interrupted: InterruptedDownload,
                       progress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }) async throws -> Video {
        guard options.noticeAccepted() else { throw DownloadError.noticeNotAccepted }
        guard !library.health.isReadOnly else { throw LibraryError.newerLibrary }
        guard let job = loadJob(interrupted.id) else { throw DownloadError.downloadNotFound }
        return try await run(job, answer: nil, progress: progress)
    }

    /// Deletes an interrupted download and everything it downloaded, and stops any of its transfers
    /// a background session still runs. Does nothing while it runs here; cancel it first.
    public func discard(_ interrupted: InterruptedDownload) async {
        guard !running.contains(interrupted.id) else { return }
        try? FileManager.default.removeItem(at: folder(for: interrupted.id))
        await downloader.cancel(job: interrupted.id)
    }

    // MARK: Steps

    /// Runs the steps a job still needs, skipping those already done: thumbnail, transfer, join,
    /// combine (not for the sound alone), import.
    private func run(_ job: DownloadJob, answer: PlayerAnswer?,
                     progress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> Video {
        guard running.insert(job.id).inserted else { throw DownloadError.alreadyDownloading }
        defer { running.remove(job.id) }
        let folder = folder(for: job.id)
        if let staged = job.stagedID, let video = await library.allVideos().first(where: { $0.id == staged }) {
            try? FileManager.default.removeItem(at: folder)
            return video
        }
        // Best effort, before the streams: a thumbnail that can't be fetched never fails the download.
        await fetchThumbnail(of: job)
        let reporter = ProgressReporter(total: job.totalBytes, completed: receivedBytes(job), handler: progress)
        let downloader = downloader
        downloader.observe(job: job.id) { [weak reporter] in
            reporter?.setInFlight(downloader.bytesInFlight(job: job.id))
        }
        defer { downloader.observe(job: job.id, nil) }

        var output = finishedOutput(job)
        var notes: [String] = []
        if output == nil {
            let pending = job.streams.filter { VideoLibrary.fileSize(folder.appendingPathComponent($0.fileName)) != $0.contentLength }
            if !pending.isEmpty {
                try checkSpace(for: job)
                var current = answer
                if current == nil || current!.expiresAt.timeIntervalSince(options.now()) < 600 {
                    current = try await playerAnswer(videoID: job.videoID, preferring: job.client)
                }
                try await transfer(job, streams: pending, answer: current!, reporter: reporter)
                for stream in pending { try await join(stream, of: job) }
            }
            if job.kind == .video { reporter.setPhase(.combining) }
            (output, notes) = try await combine(job)
        }
        reporter.setPhase(.importing)
        return try await importOutput(output!, of: job, notes: notes)
    }

    /// Fetches the missing segments of `streams`, asking YouTube for fresh addresses when they
    /// expire and retrying network and server errors a few times.
    private func transfer(_ job: DownloadJob, streams: [DownloadJob.Stream], answer initial: PlayerAnswer,
                          reporter: ProgressReporter) async throws {
        await downloader.restoreRunningTasks()
        var answer = initial
        var refreshes = 0
        var retries = 0
        var waited = false
        while true {
            try Task.checkCancellation()
            let missing = streams.flatMap { stream in
                Segment.plan(job: job.id, role: stream.role, length: stream.contentLength, segmentSize: options.segmentSize)
                    .filter { !isFinished($0) }
            }
            if missing.isEmpty { return }
            let sources = try addresses(of: streams, in: answer)
            if !waited {
                waited = true
                let wait = answer.availableAt.timeIntervalSince(options.now())
                if wait > 0 {
                    reporter.setPhase(.waiting(until: answer.availableAt))
                    try await options.sleep(wait)
                }
            }
            reporter.setPhase(.downloading)
            let failures = await fetch(missing, from: sources, userAgent: answer.client.userAgent, reporter: reporter)
            try Task.checkCancellation()
            if missing.contains(where: isFinished) {
                retries = 0
                refreshes = 0
            } else if failures.isEmpty {
                throw DownloadError.extractionChanged(detail: "Segments were requested but none arrived.")
            }
            guard let failure = failures.min(by: { Self.severity($0) > Self.severity($1) }) else { continue }
            switch failure {
            case .refused:
                refreshes += 1
                guard refreshes <= 2 else {
                    throw DownloadError.extractionChanged(detail: "YouTube refused the stream addresses (HTTP 403).")
                }
                answer = try await playerAnswer(videoID: job.videoID, preferring: answer.client.name)
                waited = false
            case .notFound:
                throw DownloadError.unavailable(reason: nil)
            case .wrongRange:
                throw DownloadError.extractionChanged(detail: "YouTube sent other bytes than were asked for.")
            case .changed:
                throw DownloadError.streamChanged
            case .disk:
                try checkSpace(for: job)
                throw CocoaError(.fileWriteUnknown)
            case .rateLimited, .server, .network:
                retries += 1
                guard retries <= options.retryDelays.count else {
                    switch failure {
                    case .rateLimited: throw DownloadError.rateLimited
                    case let .network(code): throw DownloadError.network(code: code)
                    case let .server(status):
                        throw DownloadError.extractionChanged(detail: "YouTube's servers answered HTTP \(status).")
                    default: throw DownloadError.network(code: URLError.Code.unknown.rawValue)
                    }
                }
                try await options.sleep(options.retryDelays[retries - 1])
            }
        }
    }

    /// Final failures first: a refused address is handled before a retry for a network error.
    private static func severity(_ failure: SegmentFailure) -> Int {
        switch failure {
        case .disk: 7
        case .changed: 6
        case .wrongRange: 5
        case .notFound: 4
        case .refused: 3
        case .rateLimited: 2
        case .server: 1
        case .network: 0
        }
    }

    /// Fetches segments, at most `parallelSegments` at a time, and stops starting new ones after
    /// the first failure; the caller decides how to continue.
    private nonisolated func fetch(_ segments: [Segment], from sources: [StreamRole: URL], userAgent: String,
                                   reporter: ProgressReporter) async -> [SegmentFailure] {
        let downloader = downloader
        let window = max(1, options.parallelSegments ?? segments.count)
        return await withTaskGroup(of: SegmentFailure?.self) { group in
            var queue = segments.filter { sources[$0.role] != nil }[...]
            var failures: [SegmentFailure] = []
            func start(_ segment: Segment) {
                let url = sources[segment.role]!
                group.addTask {
                    do {
                        try await downloader.fetch(segment, from: url, userAgent: userAgent)
                        reporter.add(completed: segment.length)
                        return nil
                    } catch let failure as SegmentFailure {
                        return failure
                    } catch {
                        // Cancelled: by the caller (which checks for it), or because the session ended.
                        return Task.isCancelled ? nil : .network(code: URLError.Code.cancelled.rawValue)
                    }
                }
            }
            for _ in 0..<window {
                guard let segment = queue.popFirst() else { break }
                start(segment)
            }
            while let result = await group.next() {
                if let result { failures.append(result) }
                if failures.isEmpty, !Task.isCancelled, let segment = queue.popFirst() { start(segment) }
            }
            return failures
        }
    }

    /// The current address of each stream. A stream YouTube no longer offers, or that changed size,
    /// can't be continued.
    private nonisolated func addresses(of streams: [DownloadJob.Stream], in answer: PlayerAnswer) throws -> [StreamRole: URL] {
        var sources: [StreamRole: URL] = [:]
        for stream in streams {
            guard let format = answer.formats.first(where: { $0.itag == stream.itag && $0.audioTrack?.id == stream.audioTrackID }) else {
                throw DownloadError.streamChanged
            }
            if let length = format.contentLength, length != stream.contentLength { throw DownloadError.streamChanged }
            sources[stream.role] = format.url
        }
        return sources
    }

    /// Joins a stream's segments into one file, away from the actor. The segments are deleted only
    /// once the whole file is written, so an interruption or a cancel here loses nothing.
    @concurrent
    private nonisolated func join(_ stream: DownloadJob.Stream, of job: DownloadJob) async throws {
        let folder = folder(for: job.id)
        let target = folder.appendingPathComponent(stream.fileName)
        let partial = folder.appendingPathComponent(stream.fileName + ".joining")
        let segments = Segment.plan(job: job.id, role: stream.role, length: stream.contentLength,
                                    segmentSize: options.segmentSize)
        try? FileManager.default.removeItem(at: partial)
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: partial)
        do {
            for segment in segments {
                let input = try FileHandle(forReadingFrom: folder.appendingPathComponent(segment.fileName))
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try output.write(contentsOf: chunk)
                }
            }
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        guard VideoLibrary.fileSize(partial) == stream.contentLength else {
            try? FileManager.default.removeItem(at: partial)
            throw DownloadError.extractionChanged(detail: "The joined stream has the wrong size.")
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partial, to: target)
        for segment in segments { try? FileManager.default.removeItem(at: folder.appendingPathComponent(segment.fileName)) }
    }

    /// Produces the finished file: for the sound alone `output.m4a`, the sound stream as it is;
    /// otherwise `output.mp4` (or `.mov`), the single-file stream as it is, or picture and sound
    /// combined without re-encoding. A fragmented stream first has its stated durations cleared
    /// (`FragmentedMP4`). Also returns what could not be read while checking them.
    private nonisolated func combine(_ job: DownloadJob) async throws -> (URL, [String]) {
        let folder = folder(for: job.id)
        let finished: URL
        var notes: [String] = []
        if job.kind == .audio {
            guard let audio = job.streams.first(where: { $0.role == .audio }) else {
                throw DownloadError.extractionChanged(detail: "The download's record lists no sound.")
            }
            let file = folder.appendingPathComponent(audio.fileName)
            if case let .unreadable(reason) = FragmentedMP4.clearDeclaredDurations(in: file) {
                notes.append("The sound stream's structure was left as it was: \(reason)")
            }
            finished = folder.appendingPathComponent("output.m4a")
            try FileManager.default.moveItem(at: file, to: finished)
        } else if let single = job.streams.first(where: { $0.role == .single }) {
            let file = folder.appendingPathComponent(single.fileName)
            // An ordinary movie is left as it is; a fragmented one gets the same repair as below.
            if case let .unreadable(reason) = FragmentedMP4.clearDeclaredDurations(in: file) {
                notes.append("The stream's structure was left as it was: \(reason)")
            }
            finished = folder.appendingPathComponent("output.mp4")
            try FileManager.default.moveItem(at: file, to: finished)
        } else {
            guard let video = job.streams.first(where: { $0.role == .video }),
                  let audio = job.streams.first(where: { $0.role == .audio }) else {
                throw DownloadError.extractionChanged(detail: "The download's record lists no picture or sound.")
            }
            let videoFile = folder.appendingPathComponent(video.fileName)
            let audioFile = folder.appendingPathComponent(audio.fileName)
            let combined = try await MediaMuxer.combine(video: videoFile, audio: audioFile,
                                                        into: folder.appendingPathComponent("combining"))
            notes = combined.notes
            finished = folder.appendingPathComponent("output").appendingPathExtension(combined.file.pathExtension)
            try FileManager.default.moveItem(at: combined.file, to: finished)
            try? FileManager.default.removeItem(at: videoFile)
            try? FileManager.default.removeItem(at: audioFile)
        }
        return (finished, notes)
    }

    /// Adds the finished file through the library's import pipeline, with the channel and the
    /// thumbnail as artwork, and deletes the download's folder. The file must have a picture, or
    /// sound for a sound-only download. A file more than a second longer than YouTube says the
    /// video is, as a stream with a doubled length would make it, is not added.
    private func importOutput(_ output: URL, of job: DownloadJob, notes: [String]) async throws -> Video {
        let inspection = try await MediaMuxer.inspect(output)
        switch job.kind {
        case .video:
            guard inspection.hasVideo, inspection.duration > 0 else {
                throw DownloadError.couldNotCombine(detail: "The finished file has no picture.")
            }
        case .audio:
            guard inspection.hasAudio, inspection.duration > 0 else {
                throw DownloadError.extractionChanged(detail: "The finished file has no sound.")
            }
        }
        if let stated = job.statedDuration, inspection.duration > stated + 1 {
            let detail = (["The finished file lasts \(inspection.duration) s; YouTube states \(stated) s."] + notes)
                .joined(separator: " ")
            throw DownloadError.combinedTooLong(seconds: inspection.duration, expected: stated, detail: detail)
        }
        guard inspection.isPlayable else { throw DownloadError.noPlayableFormat }
        let thumbnail = folder(for: job.id).appendingPathComponent(DownloadJob.thumbnailFileName)
        let staged = try await library.stageImport(
            from: output, title: job.title, sourceURL: YouTubeLink.watchURL(job.videoID), channel: job.channel,
            artwork: FileManager.default.fileExists(atPath: thumbnail.path) ? thumbnail : nil, folderID: job.folderID,
            loudness: job.loudness)
        var committing = job
        committing.stagedID = staged.id
        do {
            try save(committing)
            let video = try await library.commitImport(staged, duration: inspection.duration)
            try? FileManager.default.removeItem(at: folder(for: job.id))
            return video
        } catch {
            library.discard(staged)
            throw error
        }
    }

    // MARK: Helpers

    private nonisolated func playerAnswer(videoID: String, preferring preferred: String?) async throws -> PlayerAnswer {
        var clients = options.clients
        if let preferred, let index = clients.firstIndex(where: { $0.name == preferred }) {
            clients.insert(clients.remove(at: index), at: 0)
        }
        var refusal: DownloadError?
        for client in clients {
            switch try await ask(client, videoID: videoID) {
            case let .playable(answer): return answer
            case let .refused(error): throw error
            case let .clientRefused(error): refusal = refusal ?? error
            }
        }
        throw refusal ?? DownloadError.extractionChanged(detail: "No player client is configured.")
    }

    /// One player request, with this run's visitor ID if YouTube has issued one. When YouTube
    /// answers with its bot check and issues a new visitor ID, the same client is asked once more
    /// with it; whatever that answer is, it is final. Nothing else is ever asked again.
    private nonisolated func ask(_ client: InnerTubeClient, videoID: String) async throws -> PlayerVerdict {
        let sent = visitor.current
        let data = try await send(client.playerRequest(videoID: videoID, visitorData: sent))
        let verdict = PlayerAnswer.read(data, videoID: videoID, client: client, receivedAt: options.now())
        guard case .refused(.botCheck) = verdict, let issued = PlayerAnswer.visitorData(in: data), issued != sent else {
            return verdict
        }
        visitor.adopt(issued)
        let retried = try await send(client.playerRequest(videoID: videoID, visitorData: issued))
        return PlayerAnswer.read(retried, videoID: videoID, client: client, receivedAt: options.now())
    }

    private nonisolated func send(_ request: URLRequest) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await api.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw DownloadError.network(code: error.code.rawValue)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200: return data
        case 429: throw DownloadError.rateLimited
        default: throw DownloadError.extractionChanged(detail: "YouTube's player API answered HTTP \(status).")
        }
    }

    /// Fetches the job's thumbnail into its folder, for the item's artwork, unless it is there
    /// already: once each time the download runs, best effort, so a failure only leaves the item
    /// without artwork. Like every request here it sends no cookies, and it goes only over HTTPS to
    /// YouTube's image hosts, redirects included. Only a JPEG of up to 5 MB is kept.
    private nonisolated func fetchThumbnail(of job: DownloadJob) async {
        let file = folder(for: job.id).appendingPathComponent(DownloadJob.thumbnailFileName)
        guard let url = job.thumbnailURL, PlayerAnswer.isThumbnailAddress(url),
              !FileManager.default.fileExists(atPath: file.path) else { return }
        // A short wait: the download starts once this is done.
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        let fetched = try? await api.data(for: request, delegate: ThumbnailRedirects())
        guard let data = fetched?.0, (fetched?.1 as? HTTPURLResponse)?.statusCode == 200,
              data.count <= VideoLibrary.maximumArtworkBytes, data.starts(with: [0xFF, 0xD8, 0xFF]) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// The size of a stream whose answer did not state it, from a one-byte range request.
    private nonisolated func probeLength(_ url: URL, userAgent: String) async throws -> Int64 {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let response: URLResponse
        do {
            (_, response) = try await api.data(for: request)
        } catch let error as URLError {
            throw DownloadError.network(code: error.code.rawValue)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              let total = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int64($0) }),
              total > 0 else {
            throw DownloadError.extractionChanged(detail: "YouTube did not state the size of the chosen stream.")
        }
        return total
    }

    /// Room for the rest of the download plus one more copy of it (joining and combining each
    /// write a second copy before the first is deleted), plus a margin.
    private nonisolated func checkSpace(for job: DownloadJob) throws {
        let needed = job.totalBytes - receivedBytes(job) + job.totalBytes + options.spaceMargin
        guard let available = try? options.availableCapacity(directory), available < needed else { return }
        throw DownloadError.notEnoughSpace(needed: needed, available: available)
    }

    private nonisolated func folder(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    private nonisolated func isFinished(_ segment: Segment) -> Bool {
        VideoLibrary.fileSize(folder(for: segment.job).appendingPathComponent(segment.fileName)) == segment.length
    }

    /// Bytes already on disk: finished segments and joined streams.
    private nonisolated func receivedBytes(_ job: DownloadJob) -> Int64 {
        if finishedOutput(job) != nil { return job.totalBytes }
        let folder = folder(for: job.id)
        return job.streams.reduce(0) { total, stream in
            if VideoLibrary.fileSize(folder.appendingPathComponent(stream.fileName)) == stream.contentLength {
                return total + stream.contentLength
            }
            return total + Segment.plan(job: job.id, role: stream.role, length: stream.contentLength,
                                        segmentSize: options.segmentSize)
                .filter(isFinished).reduce(0) { $0 + $1.length }
        }
    }

    private nonisolated func finishedOutput(_ job: DownloadJob) -> URL? {
        (job.kind == .audio ? ["m4a"] : ["mp4", "mov"])
            .map { folder(for: job.id).appendingPathComponent("output").appendingPathExtension($0) }
            .first { VideoLibrary.fileSize($0) > 0 }
    }

    private nonisolated func save(_ job: DownloadJob) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(job).write(to: folder(for: job.id).appendingPathComponent("job.json"), options: .atomic)
    }

    private nonisolated func loadJob(_ id: UUID) -> DownloadJob? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: folder(for: id).appendingPathComponent("job.json")),
              let job = try? decoder.decode(DownloadJob.self, from: data),
              job.version <= DownloadJob.currentVersion, job.id == id, YouTubeLink.isVideoID(job.videoID),
              !job.streams.isEmpty, job.streams.allSatisfy({ $0.contentLength > 0 }) else { return nil }
        return job
    }

    /// A record written by a newer version of Trice is left alone.
    private nonisolated func hasNewerRecord(_ id: UUID) -> Bool {
        struct Header: Decodable { let version: Int }
        guard let data = try? Data(contentsOf: folder(for: id).appendingPathComponent("job.json")),
              let header = try? JSONDecoder().decode(Header.self, from: data) else { return false }
        return header.version > DownloadJob.currentVersion
    }

    static func withoutCookies(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    #if os(iOS)
    static let usesBackgroundSession = true
    #else
    static let usesBackgroundSession = false
    #endif

    /// A background session on iOS, so transfers continue while Trice is suspended.
    static func mediaConfiguration(identifier: String) -> URLSessionConfiguration {
        #if os(iOS)
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        #else
        let configuration = URLSessionConfiguration.ephemeral
        #endif
        configuration.httpMaximumConnectionsPerHost = 4
        return withoutCookies(configuration)
    }

    /// Stops the engine's sessions. Only for tests: the app keeps one engine for its whole life.
    nonisolated func shutDown() {
        downloader.invalidate()
        api.invalidateAndCancel()
    }
}

/// Lets a thumbnail request follow a redirect only to another address on YouTube's image hosts.
final class ThumbnailRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url.map(PlayerAnswer.isThumbnailAddress) == true ? request : nil
    }
}

/// The anonymous visitor ID YouTube issued during this run, as a browser keeps it for its session.
/// Only in memory: each launch starts without one, and it is never written anywhere.
final class VisitorSession: @unchecked Sendable {
    private let lock = NSLock()
    private var id: String?

    var current: String? { lock.withLock { id } }

    func adopt(_ value: String) { lock.withLock { id = value } }
}

extension YouTubeLink {
    static func watchURL(_ videoID: String) -> URL {
        YouTubeLink(videoID).map(\.watchURL) ?? URL(string: "https://www.youtube.com")!
    }
}
