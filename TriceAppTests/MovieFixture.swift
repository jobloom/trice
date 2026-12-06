import AVFoundation
import CoreVideo
import Foundation

/// Writes a two-second, silent 64×64 H.264 movie to `url`. It is generated where the tests run;
/// nothing is downloaded.
func makeTestMovie(at url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? fixtureError(1) }
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    guard CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
          let frame = buffer else { throw fixtureError(5) }
    CVPixelBufferLockBaseAddress(frame, [])
    if let base = CVPixelBufferGetBaseAddress(frame) {
        memset(base, 255, CVPixelBufferGetBytesPerRow(frame) * CVPixelBufferGetHeight(frame))
    }
    CVPixelBufferUnlockBaseAddress(frame, [])
    for index in 0..<60 {
        let deadline = Date().addingTimeInterval(10)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date() < deadline else {
                writer.cancelWriting()
                throw writer.error ?? fixtureError(2)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 30)) else {
            throw writer.error ?? fixtureError(3)
        }
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? fixtureError(4) }
}

private func fixtureError(_ code: Int) -> NSError { NSError(domain: "fixture", code: code) }
