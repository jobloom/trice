import Foundation

/// Library items dragged onto a folder inside Trice. A drag carries one value, so the ids of the
/// whole selection travel in one `trice-items:` URL, which a drop also tells apart from files.
public enum ItemDrag {
    public static let scheme = "trice-items"

    public static func url(for ids: [UUID]) -> URL {
        URL(string: scheme + ":" + ids.map { $0.uuidString.lowercased() }.joined(separator: ","))!
    }

    /// The ids a dragged URL carries, or nil when it is anything else, such as a file.
    public static func ids(in url: URL) -> [UUID]? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let list = url.absoluteString.dropFirst(scheme.count + 1)
        let ids = list.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        guard !ids.isEmpty, ids.count == list.split(separator: ",", omittingEmptySubsequences: false).count else {
            return nil
        }
        return ids
    }
}
