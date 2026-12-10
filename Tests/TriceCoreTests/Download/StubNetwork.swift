import Foundation
@testable import TriceCore

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func update<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&stored) } }
}

/// Stands in for YouTube in the engine tests: the player API answers from fixtures and a media
/// server serves generated files by byte range. Sessions reach it through `StubProtocol`, so no
/// request leaves the machine. One test at a time uses it.
final class StubServer: @unchecked Sendable {
    static let shared = StubServer()

    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var failure: URLError.Code?
        var delay: TimeInterval = 0
    }

    private let handler = Locked<(@Sendable (URLRequest) -> Reply)?>(nil)
    private let requests = Locked<[URLRequest]>([])

    func install(_ handler: @escaping @Sendable (URLRequest) -> Reply) {
        requests.value = []
        self.handler.value = handler
    }

    var log: [URLRequest] { requests.value }
    var playerRequests: [URLRequest] { log.filter { $0.url?.path == "/youtubei/v1/player" } }
    var mediaRequests: [URLRequest] { log.filter { $0.url?.path == "/videoplayback" } }
    var imageRequests: [URLRequest] { log.filter { $0.url?.host?.hasSuffix("ytimg.com") == true } }

    func reply(to request: URLRequest) -> Reply {
        requests.update { $0.append(request) }
        return handler.value?(request) ?? Reply(status: 599)
    }

    /// `bytes` as a server that honours `Range`, the way googlevideo.com does.
    static func serve(_ bytes: Data, for request: URLRequest) -> Reply {
        var headers = ["Content-Type": "application/octet-stream", "Accept-Ranges": "bytes"]
        guard let range = requestedRange(request) else {
            headers["Content-Length"] = String(bytes.count)
            return Reply(headers: headers, body: bytes)
        }
        guard range.lowerBound < Int64(bytes.count) else {
            return Reply(status: 416, headers: ["Content-Range": "bytes */\(bytes.count)"])
        }
        let upper = min(range.upperBound, Int64(bytes.count) - 1)
        headers["Content-Range"] = "bytes \(range.lowerBound)-\(upper)/\(bytes.count)"
        headers["Content-Length"] = String(upper - range.lowerBound + 1)
        return Reply(status: 206, headers: headers, body: bytes.subdata(in: Int(range.lowerBound)..<Int(upper + 1)))
    }

    static func requestedRange(_ request: URLRequest) -> ClosedRange<Int64>? {
        guard let header = request.value(forHTTPHeaderField: "Range"), header.hasPrefix("bytes=") else { return nil }
        let bounds = header.dropFirst(6).split(separator: "-").compactMap { Int64($0) }
        return bounds.count == 2 ? bounds[0]...bounds[1] : nil
    }
}

final class StubProtocol: URLProtocol, @unchecked Sendable {
    private var timer: Timer?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = StubServer.shared.reply(to: request)
        guard reply.delay > 0 else { return deliver(reply) }
        // Delivered on this protocol's own thread, and never after the task was cancelled.
        let timer = Timer(timeInterval: reply.delay, repeats: false) { [weak self] _ in self?.deliver(reply) }
        RunLoop.current.add(timer, forMode: .common)
        self.timer = timer
    }

    override func stopLoading() {
        timer?.invalidate()
        timer = nil
    }

    private func deliver(_ reply: StubServer.Reply) {
        if let failure = reply.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = DownloadEngine.withoutCookies(.ephemeral)
        configuration.protocolClasses = [StubProtocol.self]
        return configuration
    }
}

/// A YouTube for one test: player answers per client, media files per itag, and thumbnails.
final class FakeYouTube: @unchecked Sendable {
    /// Answers by `X-YouTube-Client-Name`; the last one repeats.
    let answers = Locked<[String: [Data]]>([:])
    let media = Locked<[Int: Data]>([:])
    /// Replies of the image hosts, by path, such as `/vi/<video ID>/maxresdefault.jpg`. Any other
    /// image is not found.
    let images = Locked<[String: StubServer.Reply]>([:])
    /// Overrides the media server for some requests, for failures and delays.
    let rule = Locked<(@Sendable (_ itag: Int, _ range: ClosedRange<Int64>?, _ token: String?) -> StubServer.Reply?)?>(nil)

    func handle(_ request: URLRequest) -> StubServer.Reply {
        let url = request.url!
        if url.path == "/youtubei/v1/player" {
            let client = request.value(forHTTPHeaderField: "X-YouTube-Client-Name") ?? ""
            let body: Data? = answers.update { answers in
                guard var queue = answers[client], !queue.isEmpty else { return nil }
                let next = queue.count > 1 ? queue.removeFirst() : queue[0]
                answers[client] = queue
                return next
            }
            return body.map { StubServer.Reply(headers: ["Content-Type": "application/json"], body: $0) }
                ?? StubServer.Reply(status: 500)
        }
        if url.host?.hasSuffix("ytimg.com") == true { return images.value[url.path] ?? StubServer.Reply(status: 404) }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let itag = items.first(where: { $0.name == "itag" })?.value.flatMap(Int.init) else {
            return StubServer.Reply(status: 404)
        }
        let token = items.first { $0.name == "token" }?.value
        if let override = rule.value?(itag, StubServer.requestedRange(request), token) { return override }
        guard let bytes = media.value[itag] else { return StubServer.Reply(status: 404) }
        return StubServer.serve(bytes, for: request)
    }

    /// The start of a JPEG, which is all Trice checks of a thumbnail.
    static let thumbnail = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 0x5A, count: 200)

    /// Serves `bytes` as the largest thumbnail of the `player-ok` fixture.
    func serveThumbnail(_ bytes: Data = FakeYouTube.thumbnail, status: Int = 200) {
        images.value["/vi/Fx7_q2Lr9aZ/maxresdefault.jpg"] = StubServer.Reply(
            status: status, headers: ["Content-Type": "image/jpeg"], body: bytes)
    }

    /// A fixture answer whose streams for `files` point at this fake and have the files' sizes.
    static func answer(_ fixture: String, files: [Int: Data], token: String = "a", milliseconds: Int = 2000,
                       adjust: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = try Fixture.object(fixture)
        var streaming = object["streamingData"] as? [String: Any] ?? [:]
        for key in ["formats", "adaptiveFormats"] {
            guard var entries = streaming[key] as? [[String: Any]] else { continue }
            for index in entries.indices {
                guard let itag = entries[index]["itag"] as? Int, let data = files[itag] else { continue }
                entries[index]["url"] = "https://rr3---sn-stub.googlevideo.com/videoplayback?itag=\(itag)&token=\(token)"
                entries[index]["contentLength"] = String(data.count)
                entries[index]["approxDurationMs"] = String(milliseconds)
            }
            streaming[key] = entries
        }
        object["streamingData"] = streaming
        if var details = object["videoDetails"] as? [String: Any] {
            details["lengthSeconds"] = String(milliseconds / 1000)
            object["videoDetails"] = details
        }
        adjust(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }
}
