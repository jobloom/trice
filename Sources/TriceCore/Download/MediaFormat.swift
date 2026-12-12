import Foundation

public enum VideoCodec: String, Sendable, Hashable {
    case h264, hevc, av1, vp9, other
}

public enum AudioCodec: String, Sendable, Hashable {
    case aac, ac3, eac3, opus, vorbis, other
}

/// One stream YouTube offers for a video: a single file with picture and sound (`muxed`), or a
/// picture-only (`video`) or sound-only (`audio`) stream that is combined with its partner.
public struct MediaFormat: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case muxed, video, audio
    }

    public struct AudioTrack: Sendable, Hashable {
        public let id: String
        public let name: String
        public let isDefault: Bool

        /// YouTube names the original language of a dubbed video "… original".
        public var isOriginal: Bool { name.localizedCaseInsensitiveContains("original") }
    }

    public let itag: Int
    public let kind: Kind
    /// The container, such as `video/mp4`, `audio/mp4` or `video/webm`.
    public let mimeType: String
    public let codecs: [String]
    public let videoCodec: VideoCodec?
    public let audioCodec: AudioCodec?
    public let width: Int?
    public let height: Int?
    public let fps: Int?
    public let bitrate: Int?
    public let contentLength: Int64?
    public let duration: Double?
    public let isHDR: Bool
    public let audioTrack: AudioTrack?
    let url: URL
    /// How many decibels the sound is above YouTube's reference loudness, as YouTube states it
    /// (`loudnessDb`); Even Loudness turns it down by that much.
    public var loudnessDb: Double? = nil

    /// The shorter side, which is what YouTube's quality labels count: a vertical 1080×1920 video is 1080p.
    public var resolution: Int? {
        guard let width, let height else { return height }
        return min(width, height)
    }

    var isMP4: Bool { mimeType == "video/mp4" || mimeType == "audio/mp4" }

    /// Bytes to download: the exact size when YouTube states it, else an estimate from the bitrate.
    func estimatedBytes(duration fallback: Double) -> Int64? {
        if let contentLength, contentLength > 0 { return contentLength }
        guard let bitrate, bitrate > 0 else { return nil }
        let seconds = duration ?? fallback
        guard seconds.isFinite, seconds > 0 else { return nil }
        return Int64(Double(bitrate) * seconds / 8)
    }

    /// Splits `video/mp4; codecs="avc1.640028, mp4a.40.2"` into its container and codecs.
    static func parseMimeType(_ value: String) -> (container: String, codecs: [String]) {
        let parts = value.split(separator: ";", maxSplits: 1)
        let container = parts.first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        guard parts.count == 2 else { return (container, []) }
        let parameters = parts[1].trimmingCharacters(in: .whitespaces)
        guard let range = parameters.range(of: "codecs=", options: .caseInsensitive) else { return (container, []) }
        let list = parameters[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        let codecs = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (container, codecs)
    }

    static func videoCodec(_ codec: String) -> VideoCodec? {
        let name = codec.lowercased()
        if name.hasPrefix("avc1") || name.hasPrefix("avc3") { return .h264 }
        if name.hasPrefix("hvc1") || name.hasPrefix("hev1") { return .hevc }
        if name.hasPrefix("av01") { return .av1 }
        if name == "vp9" || name.hasPrefix("vp09") || name.hasPrefix("vp9.") { return .vp9 }
        if name.hasPrefix("vp8") || name.hasPrefix("mp4v") || name.hasPrefix("dvh") || name.hasPrefix("dvav") { return .other }
        return nil
    }

    static func audioCodec(_ codec: String) -> AudioCodec? {
        let name = codec.lowercased()
        if name == "mp4a.a5" || name == "ac-3" { return .ac3 }
        if name == "mp4a.a6" || name == "ec-3" { return .eac3 }
        if name.hasPrefix("mp4a") { return .aac }
        if name == "opus" { return .opus }
        if name == "vorbis" { return .vorbis }
        if name.hasPrefix("flac") || name.hasPrefix("alac") { return .other }
        return nil
    }
}
