import Foundation

/// Why a YouTube video can't be downloaded. Every case has a plain message for the person using
/// Trice; `extractionChanged` also carries a technical detail for bug reports.
public enum DownloadError: LocalizedError, Equatable, Sendable {
    case notAVideoLink
    case unavailable(reason: String?)
    case privateVideo
    case ageRestricted
    case membersOnly
    case signInRequired
    /// Widevine, FairPlay or PlayReady streams, purchases, rentals and Premium-only content.
    case drmProtected
    case regionBlocked
    case liveStream
    case contentWarning
    case botCheck
    case rateLimited
    case noPlayableFormat
    /// YouTube offers no AAC stream of the video's sound on its own (`YouTubeVideo.audioOnly` is nil).
    case audioOnlyUnavailable
    case network(code: Int)
    case notEnoughSpace(needed: Int64, available: Int64)
    case couldNotCombine(detail: String)
    /// The stream being downloaded changed on YouTube, so the parts already downloaded don't fit.
    case streamChanged
    /// The finished file is longer than YouTube says the video is, so it was not added.
    case combinedTooLong(seconds: Double, expected: Double, detail: String)
    case alreadyDownloading
    case downloadNotFound
    /// YouTube answered in a way this version of Trice doesn't understand. Nothing is retried in
    /// another way: the fix is an update to Trice.
    case extractionChanged(detail: String)
    case noticeNotAccepted

    public var errorDescription: String? {
        switch self {
        case .notAVideoLink:
            "This isn't a link to a YouTube video. Paste a link to a single video."
        case let .unavailable(reason):
            "This video isn't available on YouTube." + (reason.map { " YouTube says: \($0)" } ?? "")
        case .privateVideo:
            "This video is private. Trice only downloads public videos."
        case .ageRestricted:
            "YouTube only shows this video to signed-in adults. Trice never signs in, so it can't download it."
        case .membersOnly:
            "This video is for channel members only. Trice only downloads public videos."
        case .signInRequired:
            "YouTube only shows this video to signed-in viewers. Trice never signs in, so it can't download it."
        case .drmProtected:
            "This video is protected (DRM), or it's a purchase, a rental or YouTube Premium content. "
                + "Trice only downloads ordinary public videos."
        case .regionBlocked:
            "This video isn't available in your country."
        case .liveStream:
            "This is a live stream or a premiere that hasn't finished. Try again once it has ended."
        case .contentWarning:
            "YouTube shows a content warning before this video. Trice doesn't skip warnings; watch it on YouTube."
        case .botCheck:
            "YouTube asked to sign in to confirm this isn't a bot. Trice never signs in, so it can't download "
                + "this video right now. Try again later or on another network."
        case .rateLimited:
            "YouTube is receiving too many requests from this network. Try again later."
        case .noPlayableFormat:
            "YouTube doesn't offer this video in a format this device can play."
        case .audioOnlyUnavailable:
            "YouTube doesn't offer this video's sound on its own as AAC, so Trice can't save it as audio only. "
                + "Download the video instead."
        case .network:
            "The connection to YouTube failed. Check your network and try again; the download continues "
                + "where it stopped."
        case let .notEnoughSpace(needed, available):
            "There isn't enough free space to download this video. It needs \(Self.size(needed)) and "
                + "\(Self.size(available)) is free."
        case .couldNotCombine:
            "The downloaded picture and sound couldn't be combined into one video."
        case .streamChanged:
            "This video changed on YouTube while it was downloading. Remove the download and start it again."
        case let .combinedTooLong(seconds, expected, _):
            "The combined file is longer than the video (\(Int(seconds.rounded())) s instead of "
                + "\(Int(expected.rounded())) s), so it wasn't added to the library. An update to Trice is needed."
        case .alreadyDownloading:
            "This video is already downloading."
        case .downloadNotFound:
            "This download can't be continued. Remove it and download the video again."
        case .extractionChanged:
            "YouTube changed how it delivers videos, so this version of Trice can't download them. "
                + "An update to Trice is needed."
        case .noticeNotAccepted:
            "Read and accept the personal-use notice before downloading from YouTube."
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
