import Foundation

enum StreamRole: String, Codable, Sendable, CaseIterable {
    /// Picture only, combined with `audio` after downloading.
    case video
    case audio
    /// One file with picture and sound.
    case single
}

/// One byte range of one stream, fetched as its own download task and kept as its own file until
/// the stream is complete. A failed or cancelled download keeps every finished segment, so it
/// resumes with HTTP range requests for the missing ones only.
struct Segment: Sendable, Hashable {
    let job: UUID
    let role: StreamRole
    let index: Int
    let range: ClosedRange<Int64>

    var length: Int64 { range.upperBound - range.lowerBound + 1 }
    var fileName: String { "\(role.rawValue)-\(String(format: "%06d", index)).part" }

    /// Travels with the task, so a task that finishes after Trice was suspended or relaunched can
    /// still be filed into its download's folder.
    var taskDescription: String {
        "\(job.uuidString.lowercased())/\(role.rawValue)/\(index)/\(range.lowerBound)-\(range.upperBound)"
    }

    init(job: UUID, role: StreamRole, index: Int, range: ClosedRange<Int64>) {
        self.job = job
        self.role = role
        self.index = index
        self.range = range
    }

    init?(taskDescription: String) {
        let parts = taskDescription.split(separator: "/").map(String.init)
        guard parts.count == 4, let job = UUID(uuidString: parts[0]), job.uuidString.lowercased() == parts[0],
              let role = StreamRole(rawValue: parts[1]), let index = Int(parts[2]), index >= 0 else { return nil }
        let bounds = parts[3].split(separator: "-").compactMap { Int64($0) }
        guard bounds.count == 2, bounds[0] >= 0, bounds[0] <= bounds[1] else { return nil }
        self.init(job: job, role: role, index: index, range: bounds[0]...bounds[1])
    }

    /// The segments of a stream of `length` bytes.
    static func plan(job: UUID, role: StreamRole, length: Int64, segmentSize: Int64) -> [Segment] {
        guard length > 0, segmentSize > 0 else { return [] }
        var segments: [Segment] = []
        var start: Int64 = 0
        while start < length {
            let end = min(start + segmentSize, length) - 1
            segments.append(Segment(job: job, role: role, index: segments.count, range: start...end))
            start = end + 1
        }
        return segments
    }
}

enum SegmentFailure: Error, Sendable, Equatable {
    /// 403 or 410: the address expired or YouTube refused it.
    case refused
    case notFound
    /// The server did not send the bytes that were asked for.
    case wrongRange
    case rateLimited
    case server(status: Int)
    case network(code: Int)
    case disk
}

/// Runs segment downloads on one `URLSession`. On iOS that session is a background session, so
/// transfers continue while Trice is suspended and are filed when the system wakes Trice up.
final class SegmentDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// `<library>/Downloads`: each download has a folder named after its id.
    let root: URL
    private let lock = NSLock()
    private var session: URLSession?
    private var waiters: [String: [CheckedContinuation<Void, any Error>]] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var outcomes: [Int: Result<Void, SegmentFailure>] = [:]
    private var written: [String: Int64] = [:]
    private var observers: [UUID: @Sendable () -> Void] = [:]
    private var eventsFinished: (@Sendable () -> Void)?
    private var restored = false

    init(root: URL, configuration: URLSessionConfiguration) {
        self.root = root
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "Trice segment downloads"
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    /// Adopts tasks a background session kept running while Trice was not, so they are joined
    /// instead of being requested twice.
    func restoreRunningTasks() async {
        guard let session, !lock.withLock({ restored }) else { return }
        let running = await session.allTasks
        lock.withLock {
            restored = true
            for case let task as URLSessionDownloadTask in running {
                guard let key = task.taskDescription, Segment(taskDescription: key) != nil, tasks[key] == nil else { continue }
                tasks[key] = task
            }
        }
    }

    /// Downloads one segment into its download's folder. Throws `SegmentFailure`, or
    /// `CancellationError` when the calling task is cancelled.
    func fetch(_ segment: Segment, from url: URL, userAgent: String) async throws {
        let key = segment.taskDescription
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let started: URLSessionDownloadTask? = lock.withLock {
                    guard let session else {
                        continuation.resume(throwing: CancellationError())
                        return nil
                    }
                    waiters[key, default: []].append(continuation)
                    if tasks[key] != nil { return nil }
                    var request = URLRequest(url: url, timeoutInterval: 60)
                    request.setValue("bytes=\(segment.range.lowerBound)-\(segment.range.upperBound)",
                                     forHTTPHeaderField: "Range")
                    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                    request.httpShouldHandleCookies = false
                    let task = session.downloadTask(with: request)
                    task.taskDescription = key
                    tasks[key] = task
                    return task
                }
                started?.resume()
                // A cancellation that arrived before the task existed found nothing to cancel.
                if Task.isCancelled { started?.cancel() }
            }
        } onCancel: {
            lock.withLock { tasks[key] }?.cancel()
        }
    }

    /// Bytes received so far by the unfinished segments of one download.
    func bytesInFlight(job: UUID) -> Int64 {
        let prefix = job.uuidString.lowercased() + "/"
        return lock.withLock { written.filter { $0.key.hasPrefix(prefix) }.values.reduce(0, +) }
    }

    func observe(job: UUID, _ observer: (@Sendable () -> Void)?) {
        lock.withLock { observers[job] = observer }
    }

    /// Cancels every running segment of one download; finished segments stay.
    func cancel(job: UUID) {
        let prefix = job.uuidString.lowercased() + "/"
        lock.withLock { tasks.filter { $0.key.hasPrefix(prefix) }.map(\.value) }.forEach { $0.cancel() }
    }

    /// Hands over the completion handler iOS passes when it wakes Trice for finished transfers.
    func setEventsFinishedHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { eventsFinished = handler }
    }

    func invalidate() {
        lock.withLock {
            let current = session
            session = nil
            return current
        }?.invalidateAndCancel()
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription, let segment = Segment(taskDescription: key) else { return }
        let outcome = file(location, as: segment, response: downloadTask.response)
        lock.withLock { outcomes[downloadTask.taskIdentifier] = outcome }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription, let segment = Segment(taskDescription: key) else { return }
        let observer = lock.withLock {
            written[key] = min(totalBytesWritten, segment.length)
            return observers[segment.job]
        }
        observer?()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let key = task.taskDescription else { return }
        let (continuations, outcome, observer) = lock.withLock {
            if tasks[key] === task { tasks[key] = nil }
            written[key] = nil
            let job = Segment(taskDescription: key)?.job
            return (waiters.removeValue(forKey: key) ?? [], outcomes.removeValue(forKey: task.taskIdentifier),
                    job.flatMap { observers[$0] })
        }
        let result: Result<Void, any Error>
        if let error {
            let code = (error as? URLError)?.code ?? .unknown
            result = .failure(code == .cancelled ? CancellationError() : SegmentFailure.network(code: code.rawValue))
        } else if let outcome {
            result = outcome.mapError { $0 }
        } else {
            result = .failure(SegmentFailure.network(code: URLError.Code.badServerResponse.rawValue))
        }
        continuations.forEach { $0.resume(with: result) }
        observer?()
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = lock.withLock {
            defer { eventsFinished = nil }
            return eventsFinished
        }
        if let handler { DispatchQueue.main.async { handler() } }
    }

    /// Checks that the server sent exactly the requested bytes and moves them into place. Runs
    /// before the delegate method returns, as the system deletes `location` afterwards.
    private func file(_ location: URL, as segment: Segment, response: URLResponse?) -> Result<Void, SegmentFailure> {
        guard let http = response as? HTTPURLResponse else { return .failure(.network(code: URLError.Code.badServerResponse.rawValue)) }
        switch http.statusCode {
        case 200, 206: break
        case 403, 410: return .failure(.refused)
        case 404: return .failure(.notFound)
        case 416: return .failure(.wrongRange)
        case 429: return .failure(.rateLimited)
        default: return .failure(.server(status: http.statusCode))
        }
        if http.statusCode == 206 {
            guard let header = http.value(forHTTPHeaderField: "Content-Range"),
                  Self.contentRange(header) == segment.range else { return .failure(.wrongRange) }
        } else if segment.range.lowerBound != 0 {
            // A 200 carries the whole file, which is only right for a single-segment stream.
            return .failure(.wrongRange)
        }
        guard VideoLibrary.fileSize(location) == segment.length else { return .failure(.wrongRange) }
        let folder = root.appendingPathComponent(segment.job.uuidString.lowercased(), isDirectory: true)
        // The download was discarded while this segment was on its way.
        guard FileManager.default.fileExists(atPath: folder.path) else { return .failure(.disk) }
        let destination = folder.appendingPathComponent(segment.fileName)
        try? FileManager.default.removeItem(at: destination)
        do { try FileManager.default.moveItem(at: location, to: destination) } catch { return .failure(.disk) }
        return .success(())
    }

    /// The byte range in `bytes 100-199/1000`.
    static func contentRange(_ header: String) -> ClosedRange<Int64>? {
        let value = header.trimmingCharacters(in: .whitespaces)
        guard value.lowercased().hasPrefix("bytes ") else { return nil }
        let span = value.dropFirst(6).split(separator: "/").first ?? ""
        let bounds = span.split(separator: "-").compactMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
        guard bounds.count == 2, bounds[0] <= bounds[1] else { return nil }
        return bounds[0]...bounds[1]
    }
}
