import AVFoundation
import CoreMedia
import Foundation
import UniformTypeIdentifiers
@testable import TriceCore

/// Two-second media generated on the machine running the tests; nothing is downloaded.
/// `video` and `audio` are fragmented MP4 like YouTube's separate streams (an initialization
/// segment followed by movie fragments); `movie` is an ordinary MP4 with picture and sound.
enum SampleMedia {
    static let seconds = 2

    struct Files: Sendable {
        let video: Data
        let audio: Data
        let movie: Data
    }

    /// Made once for the whole test run, one writer at a time.
    static let files = Task { () throws -> Files in
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("video.mp4")
        let audio = folder.appendingPathComponent("audio.m4a")
        let movie = folder.appendingPathComponent("movie.mp4")
        try await SampleMedia.video(at: video)
        try await SampleMedia.audio(at: audio)
        try await SampleMedia.movie(at: movie)
        return Files(video: try Data(contentsOf: video), audio: try Data(contentsOf: audio),
                     movie: try Data(contentsOf: movie))
    }

    /// Writes the full length into the declared durations of a fragmented sample, the way YouTube's
    /// streams state it: `mvhd` and `tkhd` in the movie's timescale, `mdhd` in the track's.
    static func declareFullLength(of url: URL, seconds: Double) throws {
        let structure = try FragmentedMP4.read(url)
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        for field in structure.fields {
            let value = UInt64((seconds * Double(field.timescale)).rounded())
            let bytes = field.width == 8 ? withUnsafeBytes(of: value.bigEndian) { Data($0) }
                : withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
            try handle.seek(toOffset: field.offset)
            try handle.write(contentsOf: bytes)
        }
    }

    static func video(at url: URL) async throws {
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        let collector = try await fragmented(writer)
        let input = videoInput()
        writer.add(input.input)
        try start(writer)
        let frame = try pixelBuffer()
        try await appendFrames(0..<(30 * seconds), from: frame, to: input, writer: writer)
        input.input.markAsFinished()
        try await finish(writer)
        try collector.data.write(to: url)
    }

    static func audio(at url: URL) async throws {
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        let collector = try await fragmented(writer)
        let input = audioInput()
        writer.add(input)
        try start(writer)
        let format = try soundFormat()
        try await appendSound(0..<(10 * seconds), format: format, to: input, writer: writer)
        input.markAsFinished()
        try await finish(writer)
        try collector.data.write(to: url)
    }

    static func movie(at url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let picture = videoInput()
        let sound = audioInput()
        writer.add(picture.input)
        writer.add(sound)
        try start(writer)
        let frame = try pixelBuffer()
        let format = try soundFormat()
        // A writer with two inputs interleaves them and stops accepting one while it waits for the
        // other, so feed whichever input is ready.
        var nextFrame = 0, nextChunk = 0
        let deadline = Date().addingTimeInterval(20)
        while nextFrame < 30 * seconds || nextChunk < 10 * seconds {
            if nextFrame < 30 * seconds, picture.input.isReadyForMoreMediaData {
                try await appendFrames(nextFrame..<(nextFrame + 1), from: frame, to: picture, writer: writer)
                nextFrame += 1
                if nextFrame == 30 * seconds { picture.input.markAsFinished() }
            } else if nextChunk < 10 * seconds, sound.isReadyForMoreMediaData {
                try await appendSound(nextChunk..<(nextChunk + 1), format: format, to: sound, writer: writer)
                nextChunk += 1
                if nextChunk == 10 * seconds { sound.markAsFinished() }
            } else {
                guard writer.status == .writing, Date() < deadline else {
                    writer.cancelWriting()
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        try await finish(writer)
    }

    private final class Collector: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var collected = Data()
        var data: Data { lock.withLock { collected } }

        func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData segmentData: Data, segmentType: AVAssetSegmentType) {
            lock.withLock { collected.append(segmentData) }
        }
    }

    private static func fragmented(_ writer: AVAssetWriter) async throws -> Collector {
        let collector = Collector()
        writer.outputFileTypeProfile = .mpeg4CMAFCompliant
        writer.preferredOutputSegmentInterval = CMTime(seconds: 1, preferredTimescale: 1)
        writer.initialSegmentStartTime = .zero
        writer.delegate = collector
        return collector
    }

    private struct PictureInput {
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
    }

    private static func videoInput() -> PictureInput {
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        return PictureInput(input: input, adaptor: adaptor)
    }

    private static func audioInput() -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ])
        input.expectsMediaDataInRealTime = false
        return input
    }

    private static func start(_ writer: AVAssetWriter) throws {
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
    }

    private static func finish(_ writer: AVAssetWriter) async throws {
        // Not `await writer.finishWriting()`: on macOS 15 a writer that delivers segments calls its
        // completion handler twice, and the second call would resume a finished continuation.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = Once()
            writer.finishWriting { if once.claim() { continuation.resume() } }
        }
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func waitUntilReady(_ input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date() < deadline else {
                writer.cancelWriting()
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func pixelBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let frame = buffer else { throw CocoaError(.fileWriteUnknown) }
        return frame
    }

    /// Frames at thirty a second, each a different shade, so the encoder writes real frames.
    private static func appendFrames(_ indexes: Range<Int>, from frame: CVPixelBuffer, to picture: PictureInput,
                                     writer: AVAssetWriter) async throws {
        for index in indexes {
            try await waitUntilReady(picture.input, writer: writer)
            CVPixelBufferLockBaseAddress(frame, [])
            if let base = CVPixelBufferGetBaseAddress(frame) {
                memset(base, Int32(index * 4 % 256), CVPixelBufferGetBytesPerRow(frame) * CVPixelBufferGetHeight(frame))
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            guard picture.adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 30)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
    }

    private static func soundFormat() throws -> CMAudioFormatDescription {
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
        return format
    }

    /// A 440 Hz tone in 0.1-second buffers of 16-bit stereo PCM, encoded to AAC by the writer.
    private static func appendSound(_ chunks: Range<Int>, format: CMAudioFormatDescription, to input: AVAssetWriterInput,
                                    writer: AVAssetWriter) async throws {
        let frames = 4_410
        for chunk in chunks {
            try await waitUntilReady(input, writer: writer)
            var samples = [Int16](repeating: 0, count: frames * 2)
            for index in 0..<frames {
                let value = Int16(sin(Double(chunk * frames + index) * 2 * .pi * 440 / 44_100) * 8_000)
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
    }
}
