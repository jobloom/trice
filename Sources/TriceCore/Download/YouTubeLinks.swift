import Foundation

extension YouTubeLink {
    /// The links to YouTube videos in `text`, such as several links pasted or dropped at once, in
    /// their order and each video once. Text that is one word may also be a bare video ID, as the
    /// link field accepts; among other words only links count, so an eleven-letter word is never
    /// taken for a video.
    public static func all(in text: String) -> [YouTubeLink] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'(),;|"))
        let words = text.components(separatedBy: separators).filter { !$0.isEmpty }
        if words.count == 1, let link = YouTubeLink(words[0]) { return [link] }
        var seen = Set<String>()
        return words.compactMap { word -> YouTubeLink? in
            guard word.contains("/") || word.lowercased().contains("youtu"), let link = YouTubeLink(word),
                  seen.insert(link.videoID).inserted else { return nil }
            return link
        }
    }

    /// The canonical watch page of `videoID`, as a link to paste or show.
    public static func watchPage(of videoID: String) -> URL { watchURL(videoID) }

    /// "youtu.be/<id>": short enough for a row that waits for its title.
    public var shortText: String { "youtu.be/" + videoID }
}

/// What a drop or a paste brings to the library: links to YouTube videos to download, files to
/// import, and anything else, which Trice can't add. A browser hands a dragged link over both as
/// an address and as text: each video counts once.
public struct Intake: Equatable, Sendable {
    public private(set) var links: [YouTubeLink] = []
    public private(set) var files: [URL] = []
    /// Addresses that aren't YouTube videos, and text without a link to one.
    public private(set) var unusable = 0

    public init(urls: [URL] = [], texts: [String] = []) {
        var seen = Set<String>()
        func add(_ found: [YouTubeLink]) -> Bool {
            for link in found where seen.insert(link.videoID).inserted { links.append(link) }
            return !found.isEmpty
        }
        for url in urls {
            if url.isFileURL {
                files.append(url)
            } else if !add(YouTubeLink(url.absoluteString).map { [$0] } ?? []) {
                unusable += 1
            }
        }
        for text in texts where !add(YouTubeLink.all(in: text)) {
            unusable += 1
        }
    }

    public var isEmpty: Bool { links.isEmpty && files.isEmpty }
}
