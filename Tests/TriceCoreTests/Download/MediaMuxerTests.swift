import AVFoundation
import Foundation
import Testing
@testable import TriceCore

@Suite final class MediaMuxerTests {
    private let temporary: URL

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    @Test func combinesFragmentedPictureAndSoundIntoOnePlayableMP4() async throws {
        let samples = try await SampleMedia.files.value
        let video = temporary.appendingPathComponent("video.mp4")
        let audio = temporary.appendingPathComponent("audio.m4a")
        try samples.video.write(to: video)
        try samples.audio.write(to: audio)

        let output = try await MediaMuxer.combine(video: video, audio: audio,
                                                  into: temporary.appendingPathComponent("combining"))
        #expect(output.lastPathComponent == "combining.mp4")
        let inspection = try await MediaMuxer.inspect(output)
        #expect(inspection.hasVideo && inspection.isPlayable)
        #expect(abs(inspection.duration - 2) < 0.1)

        // Passthrough: the H.264 picture and AAC sound are copied as they are.
        let asset = AVURLAsset(url: output)
        let pictureFormats = try await asset.loadTracks(withMediaType: .video).first?.load(.formatDescriptions) ?? []
        let soundFormats = try await asset.loadTracks(withMediaType: .audio).first?.load(.formatDescriptions) ?? []
        #expect(pictureFormats.map(CMFormatDescriptionGetMediaSubType) == [kCMVideoCodecType_H264])
        #expect(soundFormats.map(CMFormatDescriptionGetMediaSubType) == [kAudioFormatMPEG4AAC])
        #expect(VideoLibrary.fileSize(output) < VideoLibrary.fileSize(video) + VideoLibrary.fileSize(audio) + 16_384)
    }

    @Test func aStreamWithoutTheExpectedTrackIsReported() async throws {
        let video = temporary.appendingPathComponent("video.mp4")
        try await SampleMedia.files.value.video.write(to: video)
        await #expect(throws: DownloadError.couldNotCombine(detail: "The sound stream has no audio track.")) {
            try await MediaMuxer.combine(video: video, audio: video, into: self.temporary.appendingPathComponent("out"))
        }
        let notMedia = temporary.appendingPathComponent("audio.m4a")
        try Data("not a movie".utf8).write(to: notMedia)
        await #expect(throws: DownloadError.self) {
            try await MediaMuxer.combine(video: video, audio: notMedia, into: self.temporary.appendingPathComponent("out"))
        }
        #expect(!FileManager.default.fileExists(atPath: temporary.appendingPathComponent("out.mp4").path))
    }
}
