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
}
