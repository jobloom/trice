import CoreMedia
import Foundation
import VideoToolbox

/// What this device can decode. Only MP4 streams are considered: AVFoundation does not read
/// WebM, so YouTube's VP9 and Opus streams are never offered.
public struct PlaybackSupport: Sendable, Hashable {
    /// AV1 needs a hardware decoder: iPhone 15 Pro and later, iPads and Macs with M3 or later.
    public var av1: Bool
    /// Every device that runs iOS 17 or macOS 14 decodes HEVC.
    public var hevc: Bool

    public init(av1: Bool, hevc: Bool = true) {
        self.av1 = av1
        self.hevc = hevc
    }

    public static var current: PlaybackSupport {
        PlaybackSupport(av1: VTIsHardwareDecodeSupported(CMVideoCodecType(0x6176_3031))) // 'av01'
    }

    func canPlay(_ format: MediaFormat) -> Bool {
        guard format.isMP4 else { return false }
        if format.kind != .audio {
            switch format.videoCodec {
            case .h264: break
            case .hevc: guard hevc else { return false }
            case .av1: guard av1 else { return false }
            default: return false
            }
        }
        if format.kind != .video {
            switch format.audioCodec {
            case .aac, .ac3, .eac3: break
            default: return false
            }
        }
        return true
    }
}

/// One choice offered to the person downloading: a resolution, frame rate and dynamic range,
/// with the streams that deliver it. Picture and sound arrive as separate streams for most
/// qualities and are combined into one MP4 after downloading.
public struct DownloadQuality: Sendable, Hashable, Identifiable {
    public let id: String
    /// For example "2160p60 HDR", "1080p" or "360p".
    public let label: String
    /// The shorter side in pixels.
    public let resolution: Int
    public let fps: Int?
    public let isHDR: Bool
    public let videoCodec: VideoCodec
    public let audioCodec: AudioCodec?
    /// Download size: exact when YouTube states it, else estimated from the bitrate.
    public let estimatedBytes: Int64?
    /// Picture, or picture and sound when `audio` is nil.
    public let video: MediaFormat
    public let audio: MediaFormat?

    init(video: MediaFormat, audio: MediaFormat?, duration: Double) {
        let resolution = video.resolution ?? 0
        let fps = video.fps
        self.id = "v\(video.itag)" + (audio.map { "+a\($0.itag)" } ?? "")
        self.label = "\(resolution)p" + (fps.map { $0 > 30 ? "\($0)" : "" } ?? "") + (video.isHDR ? " HDR" : "")
        self.resolution = resolution
        self.fps = fps
        self.isHDR = video.isHDR
        self.videoCodec = video.videoCodec ?? .other
        self.audioCodec = audio?.audioCodec ?? video.audioCodec
        let parts = [video.estimatedBytes(duration: duration)] + (audio.map { [$0.estimatedBytes(duration: duration)] } ?? [])
        self.estimatedBytes = parts.contains { $0 == nil } ? nil : parts.compactMap { $0 }.reduce(0, +)
        self.video = video
        self.audio = audio
    }

    /// The qualities this device can play, best first: higher resolution, then higher frame rate,
    /// then HDR before SDR. Each pairs the best picture stream for that quality (AV1 over HEVC
    /// over H.264 where the device decodes it, then the higher bitrate) with the best sound.
    /// A single-file stream is offered only for a resolution no separate streams cover.
    static func menu(for formats: [MediaFormat], duration: Double, support: PlaybackSupport) -> [DownloadQuality] {
        let playable = formats.filter(support.canPlay)
        guard let audio = bestAudio(playable.filter { $0.kind == .audio }) else {
            return sorted(bestPerQuality(playable.filter { $0.kind == .muxed }).map {
                DownloadQuality(video: $0, audio: nil, duration: duration)
            })
        }
        let separate = bestPerQuality(playable.filter { $0.kind == .video }).map {
            DownloadQuality(video: $0, audio: audio, duration: duration)
        }
        let covered = Set(separate.map(\.resolution))
        let single = bestPerQuality(playable.filter { $0.kind == .muxed })
            .filter { !covered.contains($0.resolution ?? 0) }
            .map { DownloadQuality(video: $0, audio: nil, duration: duration) }
        return sorted(separate + single)
    }

    private struct Key: Hashable {
        let resolution: Int
        let highFrameRate: Bool
        let isHDR: Bool
    }

    private static func bestPerQuality(_ formats: [MediaFormat]) -> [MediaFormat] {
        let groups = Dictionary(grouping: formats.filter { ($0.resolution ?? 0) > 0 }) {
            Key(resolution: $0.resolution ?? 0, highFrameRate: ($0.fps ?? 30) > 30, isHDR: $0.isHDR)
        }
        return groups.values.compactMap { group in
            group.max { lhs, rhs in
                (rank(lhs.videoCodec), lhs.bitrate ?? 0) < (rank(rhs.videoCodec), rhs.bitrate ?? 0)
            }
        }
    }

    private static func rank(_ codec: VideoCodec?) -> Int {
        switch codec {
        case .av1: 3
        case .hevc: 2
        case .h264: 1
        default: 0
        }
    }

    /// The original-language track of a dubbed video (else YouTube's default track), in AAC when
    /// offered, at the highest bitrate. `AudioOnlyQuality` picks its stream the same way.
    static func bestAudio(_ formats: [MediaFormat]) -> MediaFormat? {
        let tracks = formats.compactMap(\.audioTrack)
        let chosenTrack = tracks.first(where: \.isOriginal) ?? tracks.first(where: \.isDefault) ?? tracks.first
        let candidates = chosenTrack.map { track in formats.filter { $0.audioTrack?.id == track.id } } ?? formats
        return candidates.max { lhs, rhs in
            (lhs.audioCodec == .aac ? 1 : 0, lhs.bitrate ?? 0) < (rhs.audioCodec == .aac ? 1 : 0, rhs.bitrate ?? 0)
        }
    }

    private static func sorted(_ qualities: [DownloadQuality]) -> [DownloadQuality] {
        qualities.sorted { lhs, rhs in
            if lhs.resolution != rhs.resolution { return lhs.resolution > rhs.resolution }
            if (lhs.fps ?? 30) != (rhs.fps ?? 30) { return (lhs.fps ?? 30) > (rhs.fps ?? 30) }
            if lhs.isHDR != rhs.isHDR { return lhs.isHDR }
            return lhs.id < rhs.id
        }
    }
}

/// The choice to save only a video's sound, as an M4A file with no picture. It is YouTube's AAC
/// stream (`audio/mp4`, `mp4a`), from the original-language track of a dubbed video, else the
/// default track, at the highest bitrate offered. For most videos that is itag 140, about
/// 128 kbit/s, so about 1 MB a minute: YouTube offers Opus only in WebM, which AVFoundation
/// doesn't read.
public struct AudioOnlyQuality: Sendable, Hashable, Identifiable {
    public let id: String
    /// "Audio only".
    public let label: String
    public let codec: AudioCodec
    /// Bits per second, as YouTube states it for the stream.
    public let bitrate: Int?
    /// Download size: exact when YouTube states it, else estimated from the bitrate.
    public let estimatedBytes: Int64?
    public let format: MediaFormat

    init(format: MediaFormat, duration: Double) {
        id = "a\(format.itag)"
        label = "Audio only"
        codec = format.audioCodec ?? .aac
        bitrate = format.bitrate
        estimatedBytes = format.estimatedBytes(duration: duration)
        self.format = format
    }

    /// The sound-only choice among `formats`, or nil when YouTube offers no AAC stream in MP4.
    static func best(in formats: [MediaFormat], duration: Double) -> AudioOnlyQuality? {
        DownloadQuality.bestAudio(formats.filter { $0.kind == .audio && $0.isMP4 && $0.audioCodec == .aac })
            .map { AudioOnlyQuality(format: $0, duration: duration) }
    }
}

extension DownloadQuality {
    /// The resolutions Settings offers as the video quality a download starts with, best first.
    public static let resolutionChoices = [2160, 1440, 1080, 720, 480, 360]

    /// The resolution, the shorter side, that a label such as "1080p60 HDR" names: 1080. Nil for a
    /// label that names none.
    public static func resolution(ofLabel label: String) -> Int? {
        let digits = label.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, label.dropFirst(digits.count).first == "p" else { return nil }
        return Int(digits)
    }

    /// The quality a download starts with among `qualities`, best first as YouTube's video lists
    /// them: the one labelled `label`, the quality chosen last or in Settings; else the best one not
    /// above its resolution, so that a video without it never starts higher; else, when every one is
    /// higher, the lowest. With no label, the best.
    public static func preferred(in qualities: [DownloadQuality], label: String?) -> DownloadQuality? {
        guard let label else { return qualities.first }
        if let exact = qualities.first(where: { $0.label == label }) { return exact }
        guard let limit = resolution(ofLabel: label) else { return qualities.first }
        return qualities.first { $0.resolution <= limit } ?? qualities.last
    }
}

/// What a download saves unless it is changed in the download sheet, as Settings chooses: the sound
/// alone or the video for each kind of folder, and the video quality it starts with.
public struct DownloadDefaults: Equatable, Sendable {
    /// Into a Music folder: the sound alone, at first.
    public var musicAudioOnly: Bool
    /// Into a Video folder or Unfiled: the video, at first.
    public var videoAudioOnly: Bool
    /// The video quality a download starts with, as its label ("1080p"): the one chosen last in the
    /// download sheet, or in Settings. Nil, at first, for the best (`DownloadQuality.preferred`).
    public var quality: String?

    public init(musicAudioOnly: Bool = true, videoAudioOnly: Bool = false, quality: String? = nil) {
        self.musicAudioOnly = musicAudioOnly
        self.videoAudioOnly = videoAudioOnly
        self.quality = quality
    }

    /// Whether a download into a folder of `kind`, or with nil into Unfiled, starts as the sound alone.
    public func audioOnly(for kind: Folder.Kind?) -> Bool {
        kind == .music ? musicAudioOnly : videoAudioOnly
    }
}
