#if DEBUG
import AVFoundation
import Foundation

/// Stands in for YouTube while the UI tests run with `TRICE_UI_TEST_YOUTUBE=1`, in debug builds
/// only, so that no test ever reaches the real site. It answers the player API for any invented
/// video in two qualities, and serves picture and sound generated in the background when the app
/// starts, each after a short wait so that the download's progress stays on screen long enough to
/// check. A request that arrives before the media is ready waits for it.
///
/// `videoID` is "Sunrise over the bay"; `songID` a music video named the way YouTube names them,
/// on a VEVO channel; `removedID` a video its uploader removed, which is refused. Any other video ID
/// is "Stand-in video <ID>". The Mac app's unit tests use it too.
final class UITestYouTube: URLProtocol {
    static let environmentKey = "TRICE_UI_TEST_YOUTUBE"
    static let videoID = "UiTestVideo"
    static let title = "Sunrise over the bay"
    static let songID = "UiTestSong1"
    static let songTitle = "Trice Band - Morning Song (Official Video) [4K]"
    static let songChannel = "TriceBandVEVO"
    static let removedID = "UiTestGone1"

    static var isEnabled: Bool { ProcessInfo.processInfo.environment[environmentKey] == "1" }

    private enum Media {
        case idle, preparing
        /// The generated files, by itag: 136 and 134 are the 720p and 360p picture, 140 the sound.
        case ready([Int: Data])
        case failed(String)
    }

    private static let lock = NSLock()
    private static var media = Media.idle
    private var timer: Timer?

    /// Starts generating two seconds of picture (H.264) and sound (AAC) in the background, trying
    /// again if a busy simulator makes the writers fail.
    static func startPreparing() {
        let start: Bool = lock.withLock {
            guard case .idle = media else { return false }
            media = .preparing
            return true
        }
        guard start else { return }
        Task.detached(priority: .userInitiated) {
            var problem = ""
            for _ in 1...3 {
                do {
                    let streams = try await makeStreams()
                    lock.withLock { media = .ready(streams) }
                    return
                } catch {
                    problem = String(describing: error)
                }
            }
            lock.withLock { media = .failed(problem) }
        }
    }

    private static func makeStreams() async throws -> [Int: Data] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("UITestYouTube-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("picture.mp4")
        let sound = folder.appendingPathComponent("sound.m4a")
        try await writePicture(to: picture)
        try await writeSound(to: sound)
        let video = try Data(contentsOf: picture)
        return [136: video, 134: video, 140: try Data(contentsOf: sound)]
    }

    private static var streams: [Int: Data]? {
        lock.withLock {
            if case let .ready(streams) = media { return streams }
            return nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() { respond() }

    /// Answers once the media is ready; until then it checks again every fifth of a second. Replies
    /// are delivered on this protocol's own thread, and never after the request was cancelled.
    private func respond() {
        let reply: Reply
        switch Self.lock.withLock({ Self.media }) {
        case .ready:
            reply = Self.reply(to: request)
        case let .failed(problem):
            reply = Reply(status: 500, body: Data("The stand-in YouTube has no media: \(problem)".utf8))
        case .idle, .preparing:
            return schedule(after: 0.2) { [weak self] in self?.respond() }
        }
        guard reply.delay > 0 else { return deliver(reply) }
        schedule(after: reply.delay) { [weak self] in self?.deliver(reply) }
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in action() }
        RunLoop.current.add(timer, forMode: .common)
        self.timer = timer
    }

    override func stopLoading() {
        timer?.invalidate()
        timer = nil
    }

    private struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var delay: TimeInterval = 0
    }

    private func deliver(_ reply: Reply) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                             headerFields: reply.headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func reply(to request: URLRequest) -> Reply {
        guard let url = request.url else { return Reply(status: 400) }
        if url.path == "/youtubei/v1/player" {
            return Reply(headers: ["Content-Type": "application/json"], body: playerAnswer(for: requestedVideoID(request)))
        }
        let itag = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "itag" }?.value.flatMap(Int.init)
        guard let itag, let bytes = streams?[itag] else { return Reply(status: 404) }
        guard let header = request.value(forHTTPHeaderField: "Range"), header.hasPrefix("bytes=") else {
            return Reply(headers: ["Content-Length": String(bytes.count)], body: bytes, delay: 1.5)
        }
        let bounds = header.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        guard bounds.count == 2, bounds[0] <= bounds[1], bounds[0] < bytes.count else {
            return Reply(status: 416, headers: ["Content-Range": "bytes */\(bytes.count)"])
        }
        let upper = min(bounds[1], bytes.count - 1)
        return Reply(status: 206,
                     headers: ["Content-Range": "bytes \(bounds[0])-\(upper)/\(bytes.count)",
                               "Content-Length": String(upper - bounds[0] + 1)],
                     body: bytes.subdata(in: bounds[0]..<(upper + 1)), delay: 1.5)
    }

    /// The video a player request asks about: the `videoId` of its JSON body, which URLSession hands
    /// a protocol as a stream.
    private static func requestedVideoID(_ request: URLRequest) -> String {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
        }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return json?["videoId"] as? String ?? videoID
    }

    /// A player answer in YouTube's shape for an invented video. Its addresses are on a domain
    /// that can never resolve, in case anything ever bypassed this stand-in.
    private static func playerAnswer(for id: String) -> Data {
        if id == removedID {
            let refusal: [String: Any] = ["playabilityStatus": ["status": "ERROR",
                                                                "reason": "This video has been removed by the uploader"]]
            return (try? JSONSerialization.data(withJSONObject: refusal)) ?? Data()
        }
        let (name, channel) = switch id {
        case videoID: (title, "Trice UI tests")
        case songID: (songTitle, songChannel)
        default: ("Stand-in video \(id)", "Trice UI tests")
        }
        let sizes = (streams ?? [:]).mapValues(\.count)
        func stream(_ itag: Int, _ mime: String, extra: [String: Any]) -> [String: Any] {
            ["itag": itag, "mimeType": mime, "url": "https://media.uitest.invalid/videoplayback?itag=\(itag)",
             "contentLength": String(sizes[itag] ?? 0), "approxDurationMs": "2000"].merging(extra) { $1 }
        }
        let answer: [String: Any] = [
            "playabilityStatus": ["status": "OK"],
            "videoDetails": ["videoId": id, "title": name, "lengthSeconds": "2", "author": channel,
                             "isLiveContent": false],
            "streamingData": [
                "expiresInSeconds": "21540",
                "adaptiveFormats": [
                    stream(136, "video/mp4; codecs=\"avc1.4d401f\"", extra: [
                        "width": 1280, "height": 720, "fps": 30, "qualityLabel": "720p", "bitrate": 1_500_000]),
                    stream(134, "video/mp4; codecs=\"avc1.4d401e\"", extra: [
                        "width": 640, "height": 360, "fps": 30, "qualityLabel": "360p", "bitrate": 600_000]),
                    stream(140, "audio/mp4; codecs=\"mp4a.40.2\"", extra: [
                        "bitrate": 128_000, "audioQuality": "AUDIO_QUALITY_MEDIUM", "audioSampleRate": "44100",
                        "audioChannels": 2]),
                ],
            ],
        ]
        return (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()
    }

    private static func writePicture(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let frame = buffer else { throw CocoaError(.fileWriteUnknown) }
        for index in 0..<60 {
            try await waitUntilReady(input, writer: writer)
            CVPixelBufferLockBaseAddress(frame, [])
            if let base = CVPixelBufferGetBaseAddress(frame) {
                // A sky that brightens towards sunrise.
                memset(base, Int32(60 + index * 3), CVPixelBufferGetBytesPerRow(frame) * CVPixelBufferGetHeight(frame))
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            guard adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 30)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        input.markAsFinished()
        try await finish(writer)
    }

    /// A quiet 440 Hz tone in 0.1-second buffers, encoded to AAC by the writer.
    private static func writeSound(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        var description = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16,
            mReserved: 0)
        var format: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                                             magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                             formatDescriptionOut: &format) == noErr, let format else {
            throw CocoaError(.fileWriteUnknown)
        }
        let frames = 4_410
        for chunk in 0..<20 {
            try await waitUntilReady(input, writer: writer)
            var samples = [Int16](repeating: 0, count: frames * 2)
            for index in 0..<frames {
                let value = Int16(sin(Double(chunk * frames + index) * 2 * .pi * 440 / 44_100) * 4_000)
                samples[2 * index] = value
                samples[2 * index + 1] = value
            }
            let length = samples.count * MemoryLayout<Int16>.size
            var block: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length,
                                                     blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                     dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                     blockBufferOut: &block) == noErr, let block else {
                throw CocoaError(.fileWriteUnknown)
            }
            let copied = samples.withUnsafeBytes { raw in
                CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                              dataLength: length)
            }
            var sample: CMSampleBuffer?
            guard copied == noErr,
                  CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                    allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: frames,
                    presentationTimeStamp: CMTime(value: Int64(chunk * frames), timescale: 44_100),
                    packetDescriptions: nil, sampleBufferOut: &sample) == noErr, let sample,
                  input.append(sample) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        try await finish(writer)
    }

    private static func waitUntilReady(_ input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        // Generous: a simulator that has just booted can be slow to start its encoders.
        let deadline = Date().addingTimeInterval(60)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date() < deadline else {
                writer.cancelWriting()
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Resumes once even if the writer calls its handler twice, as macOS 15 does for some writers.
    private static func finish(_ writer: AVAssetWriter) async throws {
        let once = Once()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { if once.claim() { continuation.resume() } }
        }
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false

        func claim() -> Bool {
            lock.lock()
            defer { claimed = true; lock.unlock() }
            return !claimed
        }
    }
}
#endif
