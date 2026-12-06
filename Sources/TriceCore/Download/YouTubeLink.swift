import Foundation

/// A link to one YouTube video, reduced to its video ID.
///
/// Accepts watch, short, embed and live links from youtube.com, m.youtube.com, music.youtube.com,
/// youtu.be and youtube-nocookie.com, with or without a scheme, and a bare video ID. Playlists,
/// channels, clips and other sites are not videos and are rejected.
public struct YouTubeLink: Sendable, Hashable {
    public let videoID: String

    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.isVideoID(trimmed) {
            videoID = trimmed
            return
        }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased() else { return nil }
        let path = components.path.split(separator: "/").map(String.init)
        let candidate: String?
        switch host {
        case "youtu.be", "www.youtu.be":
            candidate = path.first
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com",
             "youtube-nocookie.com", "www.youtube-nocookie.com":
            if path == ["watch"] {
                candidate = components.queryItems?.first { $0.name == "v" }?.value
            } else if path.count >= 2, ["shorts", "embed", "live", "v", "e"].contains(path[0]) {
                candidate = path[1]
            } else {
                candidate = nil
            }
        default:
            candidate = nil
        }
        guard let candidate, Self.isVideoID(candidate) else { return nil }
        videoID = candidate
    }

    /// The canonical watch page, which is what a downloaded video keeps as its source.
    public var watchURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/watch"
        components.queryItems = [URLQueryItem(name: "v", value: videoID)]
        return components.url!
    }

    /// YouTube video IDs are 11 characters from the URL-safe base64 alphabet.
    static func isVideoID(_ text: String) -> Bool {
        text.utf8.count == 11 && text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F
        }
    }
}
