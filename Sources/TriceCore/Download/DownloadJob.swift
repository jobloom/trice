import Foundation

/// What a download needs to continue after Trice quits: the video, the chosen streams and their
/// sizes. Stored as `job.json` in the download's folder; the streams' addresses are not stored,
/// as they expire, and are asked for again when a download resumes.
struct DownloadJob: Codable, Sendable, Equatable {
    static let currentVersion = 1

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

    var totalBytes: Int64 { streams.reduce(0) { $0 + $1.contentLength } }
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
