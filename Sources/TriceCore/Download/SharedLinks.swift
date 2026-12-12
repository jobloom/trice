import Foundation
import UniformTypeIdentifiers

/// Links to YouTube videos shared to Trice from another app's Share button (#9, P2-13): a page's
/// address in Safari, a video's link in YouTube, or text with links in it.
///
/// Trice's share extension (Share/ShareViewController.swift) finds them in what was shared and
/// hands them to the app as a URL of Trice's own scheme, `com.jobloom.trice://download?v=<video
/// ID>&v=…`, which App/Info.plist declares and which opens the download sheet with them. The sheet
/// downloads nothing until Download is chosen in it, so a web page that opens such a URL can only
/// fill it in.
public enum SharedLinks {
    /// Trice's URL scheme (App/Info.plist).
    public static let scheme = "com.jobloom.trice"
    /// The host of the URLs that open the download sheet.
    public static let downloadHost = "download"
    /// One URL holds at most this many videos: a page of links, in a short URL.
    public static let limit = 50
    private static let videoKey = "v"

    /// The URL that opens Trice's download sheet with `links`, in their order; nil without any.
    public static func url(for links: [YouTubeLink]) -> URL? {
        guard !links.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = downloadHost
        components.queryItems = links.prefix(limit).map { URLQueryItem(name: videoKey, value: $0.videoID) }
        return components.url
    }

    /// The videos a URL made by `url(for:)` holds, in their order and each once; nil for any other
    /// URL, and for one without a video.
    public static func links(in url: URL) -> [YouTubeLink]? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == downloadHost,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        var links: [YouTubeLink] = []
        var seen = Set<String>()
        for item in items where item.name == videoKey {
            guard let id = item.value, YouTubeLink.isVideoID(id), let link = YouTubeLink(id),
                  seen.insert(link.videoID).inserted else { continue }
            links.append(link)
            if links.count == limit { break }
        }
        return links.isEmpty ? nil : links
    }

    /// The links to YouTube videos among what another app shared, in their order and each video
    /// once: web addresses, and links in text such as "Watch this: https://youtu.be/…". Text counts
    /// only for the links in it, so a word of eleven letters is never taken for a video ID, as it
    /// would be alone in the link field. Files are not links.
    public static func links(urls: [URL], texts: [String]) -> [YouTubeLink] {
        let texts = texts.filter { $0.range(of: "youtu", options: .caseInsensitive) != nil }
        return Intake(urls: urls.filter { !$0.isFileURL }, texts: texts).links
    }

    /// The links to YouTube videos in `items`, as a share extension receives them from the app that
    /// shared: each item's attachments, addresses or text, and the text that came with them.
    public static func links(in items: [NSExtensionItem]) async -> [YouTubeLink] {
        var urls: [URL] = []
        var texts: [String] = []
        for item in items {
            if let text = item.attributedContentText?.string, !text.isEmpty { texts.append(text) }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = Self.url(from: try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier)) {
                    urls.append(url)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let text = Self.text(from: try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier)) {
                    texts.append(text)
                }
            }
        }
        return links(urls: urls, texts: texts)
    }

    /// An attachment's address, which apps hand over as a URL, its data or its text.
    private static func url(from item: (any NSSecureCoding)?) -> URL? {
        switch item {
        case let url as URL: url
        case let data as Data: URL(dataRepresentation: data, relativeTo: nil)
        case let text as String: URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
        default: nil
        }
    }

    /// An attachment's text, which apps hand over as a string, attributed or not, or its data.
    private static func text(from item: (any NSSecureCoding)?) -> String? {
        switch item {
        case let text as String: text
        case let text as NSAttributedString: text.string
        case let data as Data: String(data: data, encoding: .utf8)
        default: nil
        }
    }
}
