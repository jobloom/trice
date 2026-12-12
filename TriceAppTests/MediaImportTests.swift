import AVFoundation
import Foundation
import Testing
@testable import Trice

/// A real movie, generated here: imported, decoded, played, resumed, renamed, imported again after
/// its copy is lost, and removed.
@MainActor
@Suite(.serialized)
struct MediaImportTests {
    @Test func realVideoImportFramePlaybackAndResume() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Test video.mp4")
        try await makeTestMovie(at: source)
        let directory = root.appendingPathComponent("Library")
        let model = LibraryModel(directory: directory)
        await model.load()
        #expect(model.isAvailable, "\(model.problem ?? "library unavailable")")
        await model.importFiles([source])
        #expect(model.problem == nil && model.backgroundProblem == nil)
        let video = try #require(model.videos.first)
        #expect(video.title == "Test video")
        #expect(video.duration > 1.9)
        let local = try #require(model.localURL(for: video))
        #expect(local != source)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: local))
        let frame = try await generator.image(at: .zero)
        #expect(frame.image.width == 64)

        let player = AVPlayer(url: local)
        defer { player.pause() }
        let deadline = Date().addingTimeInterval(15)
        while player.currentItem?.status == .unknown {
            try #require(Date() < deadline, "the imported video became ready to play")
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(player.currentItem?.status == .readyToPlay)
        let sought = await player.seek(to: CMTime(seconds: 0.5, preferredTimescale: 600),
                                       toleranceBefore: .zero, toleranceAfter: .zero)
        #expect(sought)
        await model.saveProgress(video, seconds: player.currentTime().seconds)
        let reopened = LibraryModel(directory: directory)
        await reopened.load()
        let resumed = try #require(reopened.videos.first)
        #expect(abs(resumed.position - 0.5) < 0.05)
        let renameError = await reopened.rename(video, to: "Renamed video")
        #expect(renameError == nil)
        #expect(reopened.videos.first?.title == "Renamed video")
        #expect(try isExcludedFromBackup(local), "imported copies stay out of backups")

        // After restoring a backup the catalog is back but the copy is not.
        try FileManager.default.removeItem(at: local)
        let restored = LibraryModel(directory: directory)
        await restored.load()
        #expect(restored.missing == [video.id])
        let lost = try #require(restored.videos.first)
        await restored.importFiles([source], replacing: lost)
        #expect(restored.problem == nil && restored.backgroundProblem == nil)
        #expect(restored.missing.isEmpty)
        #expect(restored.videos.count == 1)
        let relinked = try #require(restored.videos.first)
        #expect(relinked.title == "Renamed video")
        #expect(abs(relinked.position - 0.5) < 0.05)
        let relinkedLocal = try #require(restored.localURL(for: relinked))

        let invalid = root.appendingPathComponent("Broken.mp4")
        try Data("not a movie".utf8).write(to: invalid)
        await restored.importFiles([invalid])
        // A failed import says so in the banner below the list, not in an alert over what plays.
        #expect(restored.backgroundProblem != nil)
        #expect(restored.problem == nil)
        #expect(restored.videos.count == 1)
        let media = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Media").path)
        #expect(media == [relinkedLocal.lastPathComponent])
        await restored.remove(relinked)
        #expect(restored.videos.isEmpty)
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(!FileManager.default.fileExists(atPath: relinkedLocal.path))
    }
}
