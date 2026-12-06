import AVFoundation
import CoreVideo
import Darwin
import XCTest
@testable import Trice

@MainActor
final class MediaImportTests: XCTestCase {
    func testRealVideoImportFramePlaybackAndResume() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Test video.mp4")
        try await makeMovie(at: source)
        let directory = root.appendingPathComponent("Library")
        let model = LibraryModel(directory: directory)
        await model.load()
        XCTAssertTrue(model.isAvailable, model.problem ?? "library unavailable")
        await model.importFiles([source])
        XCTAssertNil(model.problem)
        let video = try XCTUnwrap(model.videos.first)
        XCTAssertEqual(video.title, "Test video")
        XCTAssertGreaterThan(video.duration, 1.9)
        let local = try XCTUnwrap(model.localURL(for: video))
        XCTAssertNotEqual(local, source)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: local))
        let frame = try await generator.image(at: .zero)
        XCTAssertEqual(frame.image.width, 64)

        let player = AVPlayer(url: local)
        let ready = expectation(description: "imported video is ready to play")
        let observation = player.currentItem?.observe(\.status, options: [.initial, .new]) { item, _ in
            if item.status != .unknown { ready.fulfill() }
        }
        defer { observation?.invalidate(); player.pause() }
        await fulfillment(of: [ready], timeout: 15)
        XCTAssertEqual(player.currentItem?.status, .readyToPlay)
        let sought = await player.seek(to: CMTime(seconds: 0.5, preferredTimescale: 600),
                                       toleranceBefore: .zero, toleranceAfter: .zero)
        XCTAssertTrue(sought)
        await model.saveProgress(video, seconds: player.currentTime().seconds)
        let reopened = LibraryModel(directory: directory)
        await reopened.load()
        XCTAssertEqual(try XCTUnwrap(reopened.videos.first).position, 0.5, accuracy: 0.05)
        let renameError = await reopened.rename(video, to: "Renamed video")
        XCTAssertNil(renameError)
        XCTAssertEqual(reopened.videos.first?.title, "Renamed video")
        let excluded = try URL(fileURLWithPath: local.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(excluded, true, "imported copies stay out of backups")

        // After restoring a backup the catalog is back but the copy is not.
        try FileManager.default.removeItem(at: local)
        let restored = LibraryModel(directory: directory)
        await restored.load()
        XCTAssertEqual(restored.missing, [video.id])
        await restored.importFiles([source], replacing: try XCTUnwrap(restored.videos.first))
        XCTAssertNil(restored.problem)
        XCTAssertTrue(restored.missing.isEmpty)
        XCTAssertEqual(restored.videos.count, 1)
        let relinked = try XCTUnwrap(restored.videos.first)
        XCTAssertEqual(relinked.title, "Renamed video")
        XCTAssertEqual(relinked.position, 0.5, accuracy: 0.05)
        let relinkedLocal = try XCTUnwrap(restored.localURL(for: relinked))

        let invalid = root.appendingPathComponent("Broken.mp4")
        try Data("not a movie".utf8).write(to: invalid)
        await restored.importFiles([invalid])
        XCTAssertNotNil(restored.problem)
        XCTAssertEqual(restored.videos.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Media").path),
                       [relinkedLocal.lastPathComponent])
        await restored.remove(relinked)
        XCTAssertTrue(restored.videos.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: relinkedLocal.path))
    }

    /// A two-second, silent H.264 fixture generated locally on the simulator; no download.
    private func makeMovie(at url: URL) async throws {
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
        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "fixture", code: 1) }
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        let frame = try XCTUnwrap(buffer)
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
                    throw writer.error ?? NSError(domain: "fixture", code: 2)
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 30)) else {
                throw writer.error ?? NSError(domain: "fixture", code: 3)
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? NSError(domain: "fixture", code: 4) }
    }
}
