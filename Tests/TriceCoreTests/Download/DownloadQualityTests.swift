import Foundation
import Testing
@testable import TriceCore

@Suite struct DownloadQualityTests {
    private func menu(_ name: String, videoID: String, av1: Bool, client: InnerTubeClient = .visionOS) throws -> [DownloadQuality] {
        let answer = try Fixture.answer(name, videoID: videoID, client: client)
        return DownloadQuality.menu(for: answer.formats, duration: answer.duration, support: PlaybackSupport(av1: av1))
    }

    @Test func withoutAV1TheBestIs1080pH264() throws {
        let qualities = try menu("player-ok", videoID: Fixture.okVideo, av1: false)
        #expect(qualities.map(\.label) == ["1080p", "720p", "480p", "360p", "240p", "144p"])
        #expect(qualities.allSatisfy { $0.videoCodec == .h264 && $0.audio?.itag == 140 && $0.audioCodec == .aac })
        let best = try #require(qualities.first)
        #expect(best.video.itag == 137 && best.id == "v137+a140")
        // Sizes as stated: 3.3 Mbit/s of picture and 129.5 kbit/s of sound for 150.066 s.
        #expect(best.estimatedBytes == Int64(61_902_225 + 2_429_193))
    }

    @Test func withAV1ItReaches2160pAndPrefersAV1() throws {
        let qualities = try menu("player-ok", videoID: Fixture.okVideo, av1: true)
        #expect(qualities.map(\.label) == ["2160p", "1440p", "1080p", "720p", "480p", "360p", "240p", "144p"])
        #expect(qualities.map(\.video.itag) == [401, 400, 399, 398, 397, 396, 395, 394])
        // VP9 and Opus in WebM are never offered: AVFoundation can't read WebM.
        #expect(qualities.allSatisfy { $0.video.mimeType == "video/mp4" && $0.audio?.mimeType == "audio/mp4" })
    }

    @Test func hdrAndHighFrameRateAreSeparateChoicesAndTheOriginalSoundIsKept() throws {
        let qualities = try menu("player-hdr-dubbed", videoID: Fixture.hdrVideo, av1: true)
        #expect(qualities.map(\.label) == ["2160p60 HDR", "2160p60", "1080p60 HDR", "1080p60", "720p60"])
        #expect(qualities.allSatisfy { $0.audio?.audioTrack?.id == "en-US.4" })
        let withoutAV1 = try menu("player-hdr-dubbed", videoID: Fixture.hdrVideo, av1: false)
        #expect(withoutAV1.map(\.label) == ["1080p60", "720p60"])
        #expect(withoutAV1.first?.video.itag == 299)
    }

    @Test func singleFileStreamsFillOnlyMissingResolutions() throws {
        let answer = try Fixture.answer("player-ok", videoID: Fixture.okVideo)
        let withoutSeparate360p = answer.formats.filter { ![396, 134].contains($0.itag) }
        let qualities = DownloadQuality.menu(for: withoutSeparate360p, duration: answer.duration,
                                             support: PlaybackSupport(av1: false))
        let single = try #require(qualities.first { $0.label == "360p" })
        #expect(single.audio == nil && single.video.itag == 18 && single.id == "v18")
        // Without any playable sound stream, only single-file streams remain.
        let silent = answer.formats.filter { $0.kind != .audio }
        #expect(DownloadQuality.menu(for: silent, duration: answer.duration, support: PlaybackSupport(av1: true))
            .map(\.id) == ["v18"])
    }

    @Test func madeForKidsVideosComeInH264FromTheProducerClient() throws {
        let qualities = try menu("player-kids-producer", videoID: Fixture.kidsVideo, av1: true, client: .iOSProducer)
        #expect(qualities.map(\.label) == ["1080p", "720p", "360p"])
        #expect(qualities.last?.audio == nil)
    }

    @Test func verticalVideosAreLabelledByTheirShortSide() throws {
        let answer = try Fixture.answer("player-ok", videoID: Fixture.okVideo)
        let vertical = answer.formats.map { format -> MediaFormat in
            guard format.itag == 137 else { return format }
            return MediaFormat(itag: 137, kind: .video, mimeType: "video/mp4", codecs: ["avc1.640028"], videoCodec: .h264,
                               audioCodec: nil, width: 1080, height: 1920, fps: 30, bitrate: 3_000_000,
                               contentLength: 1000, duration: 150, isHDR: false, audioTrack: nil, url: format.url)
        }
        let qualities = DownloadQuality.menu(for: vertical, duration: 150, support: PlaybackSupport(av1: false))
        #expect(qualities.first?.label == "1080p" && qualities.first?.resolution == 1080)
    }

    @Test func theSoundAloneIsAACFromTheOriginalTrackAtTheHighestBitrate() throws {
        let ok = try Fixture.answer("player-ok", videoID: Fixture.okVideo)
        let audio = try #require(AudioOnlyQuality.best(in: ok.formats, duration: ok.duration))
        // Itag 140: not the lower 139, nor Opus in WebM (251), however high its bitrate.
        #expect(audio.format.itag == 140 && audio.id == "a140" && audio.label == "Audio only")
        #expect(audio.codec == .aac && audio.format.mimeType == "audio/mp4")
        // About 128 kbit/s, so about 1 MB a minute: 129.5 kbit/s for 150 s, as stated.
        #expect(audio.bitrate == 129_500 && audio.estimatedBytes == 2_429_193)
        // A dubbed video's sound is its original language.
        let dubbed = try Fixture.answer("player-hdr-dubbed", videoID: Fixture.hdrVideo)
        let original = try #require(AudioOnlyQuality.best(in: dubbed.formats, duration: dubbed.duration))
        #expect(original.format.audioTrack?.id == "en-US.4" && original.format.itag == 140)
        // Without an AAC stream there is no sound-only choice, even when Opus is offered, and a
        // single-file stream's sound doesn't count: it comes with a picture.
        let withoutAAC = ok.formats.filter { $0.kind != .audio || $0.audioCodec != .aac }
        #expect(withoutAAC.contains { $0.audioCodec == .opus } && withoutAAC.contains { $0.itag == 18 })
        #expect(AudioOnlyQuality.best(in: withoutAAC, duration: ok.duration) == nil)
    }

    @Test func playbackSupportFollowsTheDevice() {
        let support = PlaybackSupport.current
        #expect(support.hevc)
        let format = MediaFormat(itag: 399, kind: .video, mimeType: "video/mp4", codecs: ["av01.0.08M.08"], videoCodec: .av1,
                                 audioCodec: nil, width: 1920, height: 1080, fps: 30, bitrate: nil, contentLength: 1,
                                 duration: nil, isHDR: false, audioTrack: nil, url: URL(string: "https://example.invalid")!)
        #expect(PlaybackSupport(av1: true).canPlay(format))
        #expect(!PlaybackSupport(av1: false).canPlay(format))
    }
}

/// The quality a download starts with, and what Settings chooses for downloads.
@Suite struct DownloadDefaultsTests {
    private func qualities(_ labels: [String]) -> [DownloadQuality] {
        labels.enumerated().map { index, label in
            let resolution = DownloadQuality.resolution(ofLabel: label) ?? 0
            let fps = label.contains("p60") ? 60 : 30
            let format = MediaFormat(itag: 100 + index, kind: .muxed, mimeType: "video/mp4", codecs: ["avc1.640028"],
                                     videoCodec: .h264, audioCodec: .aac, width: resolution * 16 / 9, height: resolution,
                                     fps: fps, bitrate: 1_000_000, contentLength: 1000, duration: 10,
                                     isHDR: label.hasSuffix("HDR"), audioTrack: nil, url: URL(string: "https://example.invalid")!)
            return DownloadQuality(video: format, audio: nil, duration: 10)
        }
    }

    @Test func labelsNameTheirResolution() {
        #expect(DownloadQuality.resolution(ofLabel: "1080p") == 1080)
        #expect(DownloadQuality.resolution(ofLabel: "2160p60 HDR") == 2160)
        #expect(DownloadQuality.resolution(ofLabel: "720p60") == 720)
        #expect(DownloadQuality.resolution(ofLabel: "Audio only") == nil)
        #expect(DownloadQuality.resolution(ofLabel: "1080") == nil)
        #expect(DownloadQuality.resolutionChoices == [2160, 1440, 1080, 720, 480, 360])
    }

    /// The quality chosen last, or in Settings, when the video has it; else the best one below it,
    /// never a higher one unless there is nothing else; with none chosen, the best.
    @Test func aDownloadStartsWithTheChosenQualityOrTheBestBelowIt() {
        let menu = qualities(["2160p60 HDR", "2160p", "1080p60", "1080p", "720p", "360p"])
        #expect(menu.map(\.label) == ["2160p60 HDR", "2160p", "1080p60", "1080p", "720p", "360p"])
        #expect(DownloadQuality.preferred(in: menu, label: nil)?.label == "2160p60 HDR", "the best")
        #expect(DownloadQuality.preferred(in: menu, label: "1080p")?.label == "1080p", "the one chosen")
        #expect(DownloadQuality.preferred(in: menu, label: "1440p")?.label == "1080p60", "the best below it")
        #expect(DownloadQuality.preferred(in: menu, label: "720p60")?.label == "720p")
        #expect(DownloadQuality.preferred(in: menu, label: "240p")?.label == "360p", "only higher ones: the lowest")
        #expect(DownloadQuality.preferred(in: menu, label: "best")?.label == "2160p60 HDR", "no resolution: the best")
        #expect(DownloadQuality.preferred(in: [], label: "1080p") == nil)
    }

    /// A Music folder starts with the sound alone and a Video folder or Unfiled with the video, until
    /// Settings says otherwise; the video quality starts as the best.
    @Test func eachKindOfFolderHasItsDefault() {
        let defaults = DownloadDefaults()
        #expect(defaults.audioOnly(for: .music) && !defaults.audioOnly(for: .video) && !defaults.audioOnly(for: nil))
        #expect(defaults.quality == nil)
        let changed = DownloadDefaults(musicAudioOnly: false, videoAudioOnly: true, quality: "720p")
        #expect(!changed.audioOnly(for: .music) && changed.audioOnly(for: .video) && changed.audioOnly(for: nil))
    }
}
