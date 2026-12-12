import Foundation

/// What a download needs to continue after Trice quits: the video, what is saved of it, the chosen
/// streams and their sizes, and the channel and thumbnail. Stored as `job.json` in the download's
/// folder; the streams' addresses are not stored, as they expire, and are asked for again when a
/// download resumes.
struct DownloadJob: Codable, Sendable, Equatable {
    /// 1: video downloads. 2: sound-only downloads, and the channel and thumbnail of every
    /// download. An older Trice leaves a newer record alone.
    static let currentVersion = 2
    /// The thumbnail, once fetched, in the download's folder.
    static let thumbnailFileName = "thumbnail.jpg"

    /// What the download saves: a video, or its sound on its own as an M4A file.
    enum Kind: String, Codable, Sendable {
        case video, audio
    }

    struct Stream: Codable, Sendable, Hashable {
        let role: StreamRole
        let itag: Int
        let contentLength: Int64
        let audioTrackID: String?

        var fileName: String { role.rawValue + (role == .audio ? ".m4a" : ".mp4") }
    }

    var version = DownloadJob.currentVersion
    let id: UUID
    let videoID: String
    let title: String
    /// The client whose streams were chosen; resuming asks it first.
    let client: String
    let qualityLabel: String
    let createdAt: Date
    let streams: [Stream]
    /// Set just before the library commit, so a download interrupted after it is recognised as done.
    var stagedID: UUID?
    /// The video's length as YouTube states it, the longest of `lengthSeconds` and the chosen
    /// streams' `approxDurationMs`. The finished file may not be more than a second longer.
    var statedDuration: Double? = nil
    /// The library folder the video goes into; nil for Unfiled. Kept with the job, so a download
    /// that resumes after Trice was relaunched still lands there.
    var folderID: UUID? = nil
    var kind = Kind.video
    /// The channel's name, which the library keeps as the item's channel.
    var channel: String? = nil
    /// The thumbnail to fetch into `thumbnail.jpg`, which becomes the item's artwork. Nil when
    /// YouTube's answer had none.
    var thumbnailURL: URL? = nil
    /// The loudness YouTube states for the chosen sound, in LUFS, which the library keeps.
    var loudness: Double? = nil

    var totalBytes: Int64 { streams.reduce(0) { $0 + $1.contentLength } }
}

extension DownloadJob {
    /// Reads version 1 records too, which have no kind, channel or thumbnail: they are video
    /// downloads. A record from before the loudness was kept has none.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        id = try container.decode(UUID.self, forKey: .id)
        videoID = try container.decode(String.self, forKey: .videoID)
        title = try container.decode(String.self, forKey: .title)
        client = try container.decode(String.self, forKey: .client)
        qualityLabel = try container.decode(String.self, forKey: .qualityLabel)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        streams = try container.decode([Stream].self, forKey: .streams)
        stagedID = try container.decodeIfPresent(UUID.self, forKey: .stagedID)
        statedDuration = try container.decodeIfPresent(Double.self, forKey: .statedDuration)
        folderID = try container.decodeIfPresent(UUID.self, forKey: .folderID)
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .video
        channel = try container.decodeIfPresent(String.self, forKey: .channel)
        thumbnailURL = try container.decodeIfPresent(URL.self, forKey: .thumbnailURL)
        loudness = try? container.decodeIfPresent(Double.self, forKey: .loudness)
    }
}

/// Collects byte counts from segment tasks and reports them at most once per half percent.
final class ProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int64
    private let handler: @Sendable (DownloadProgress) -> Void
    private var completed: Int64
    private var inFlight: Int64 = 0
    private var phase: DownloadProgress.Phase = .downloading
    private var reported: DownloadProgress?

    init(total: Int64, completed: Int64, handler: @escaping @Sendable (DownloadProgress) -> Void) {
        self.total = total
        self.completed = completed
        self.handler = handler
    }

    func setPhase(_ phase: DownloadProgress.Phase) {
        lock.withLock { self.phase = phase }
        emit()
    }

    func add(completed bytes: Int64) {
        lock.withLock { completed += bytes }
        emit()
    }

    func setInFlight(_ bytes: Int64) {
        lock.withLock { inFlight = bytes }
        emit()
    }

    private func emit() {
        let progress: DownloadProgress? = lock.withLock {
            var received = min(total, completed + inFlight)
            // A finished task leaves the in-flight count just before it is added as completed.
            if let reported, reported.phase == phase { received = max(received, reported.receivedBytes) }
            let next = DownloadProgress(phase: phase, receivedBytes: received, totalBytes: total)
            if let reported, reported.phase == next.phase, reported.receivedBytes == next.receivedBytes
                || (next.fraction < 1 && abs(next.fraction - reported.fraction) < 0.005) { return nil }
            reported = next
            return next
        }
        if let progress { handler(progress) }
    }
}
