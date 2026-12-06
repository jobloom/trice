import AVFoundation
import CoreMedia
import Foundation
import UniformTypeIdentifiers

/// Two-second media generated on the machine running the tests; nothing is downloaded.
/// `video` and `audio` are fragmented MP4 like YouTube's separate streams (an initialization
/// segment followed by movie fragments); `movie` is an ordinary MP4 with picture and sound.
enum SampleMedia {
    static let seconds = 2

    static func video(at url: URL) async throws {
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        let collector = try await fragmented(writer)
        let input = videoInput()
        writer.add(input.input)
        try start(writer)
        try await appendFrames(to: input, writer: writer)
        try await finish(writer)
        try collector.data.write(to: url)
    }

    static func audio(at url: URL) async throws {
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        let collector = try await fragmented(writer)
        let input = audioInput()
        writer.add(input)
        try start(writer)
        try await appendSound(to: input, writer: writer)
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
        try await appendFrames(to: picture, writer: writer)
        try await appendSound(to: sound, writer: writer)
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
        await writer.finishWriting()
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

    /// Thirty frames a second, each a different shade, so the encoder writes real frames.
    private static func appendFrames(to picture: PictureInput, writer: AVAssetWriter) async throws {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let frame = buffer else { throw CocoaError(.fileWriteUnknown) }
        for index in 0..<(30 * seconds) {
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
        picture.input.markAsFinished()
    }

    /// A 440 Hz tone in 0.1-second buffers of 16-bit stereo PCM, encoded to AAC by the writer.
    private static func appendSound(to input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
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
        for chunk in 0..<(10 * seconds) {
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
        input.markAsFinished()
    }
}
