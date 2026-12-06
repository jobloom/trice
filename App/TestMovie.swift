#if DEBUG
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// Writes a silent H.264 movie to `url`. It is generated where it runs; nothing is downloaded.
///
/// By default it is two seconds of white 64×64 frames. `draw` paints each frame instead: it gets
/// the frame's context and time in seconds, and each frame lasts `1 / framesPerSecond` seconds.
/// Only Debug builds have it. Tests reach it through `@testable import`, and UI tests ask the app
/// for sample videos made with it (`SampleVideos.swift`).
func makeTestMovie(at url: URL, width: Int = 64, height: Int = 64, seconds: Double = 2, framesPerSecond: Double = 30,
                   draw: @Sendable (CGContext, Double) -> Void = { context, _ in
                       context.setFillColor(gray: 1, alpha: 1)
                       context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
                   }) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? fixtureError(1) }
    writer.startSession(atSourceTime: .zero)
    for index in 0..<max(1, Int((seconds * framesPerSecond).rounded(.up))) {
        let time = Double(index) / framesPerSecond
        let frame = try makeFrame(width: width, height: height, pool: adaptor.pixelBufferPool) { draw($0, time) }
        let deadline = Date().addingTimeInterval(10)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date() < deadline else {
                writer.cancelWriting()
                throw writer.error ?? fixtureError(2)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard adaptor.append(frame, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600)) else {
            throw writer.error ?? fixtureError(3)
        }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? fixtureError(4) }
}

/// A new buffer for each frame, because the encoder may still be reading the one before.
private func makeFrame(width: Int, height: Int, pool: CVPixelBufferPool?,
                       draw: (CGContext) -> Void) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let status = if let pool {
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
    } else {
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
    }
    guard status == kCVReturnSuccess, let frame = buffer, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
        throw fixtureError(5)
    }
    CVPixelBufferLockBaseAddress(frame, [])
    defer { CVPixelBufferUnlockBaseAddress(frame, []) }
    // BGRA in memory is alpha first in a little-endian 32-bit pixel.
    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(frame), width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(frame), space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { throw fixtureError(6) }
    draw(context)
    return frame
}

private func fixtureError(_ code: Int) -> NSError { NSError(domain: "fixture", code: code) }
#endif
