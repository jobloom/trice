import Foundation

/// What the library's list shows: every item, a smart view, the items in no folder, one folder or
/// one playlist. The sidebar lists them in the order of `lists`, then the folders, then the
/// playlists.
public enum LibraryScope: Hashable, Sendable {
    case all
    /// Videos started and not watched to the end. Music never shows here: it keeps no position.
    case continueWatching
    /// Items added in the last 30 days.
    case recentlyAdded
    /// Items played in the last 30 days, music and video.
    case recentlyPlayed
    /// Videos not watched yet, started or not. Music never shows here: it is never watched.
    case unwatched
    /// Items in no folder.
    case unfiled
    case folder(UUID)
    /// The items of a playlist, in the playlist's order.
    case playlist(UUID)

    /// The lists above the folders in the sidebar, in its order.
    public static let lists: [LibraryScope] = [.all, .continueWatching, .recentlyAdded, .recentlyPlayed, .unwatched, .unfiled]

    /// How far back Recently Added and Recently Played look.
    public static let recentDays = 30

    /// The folder this scope shows, if it is one.
    public var folderID: UUID? {
        if case let .folder(id) = self { return id }
        return nil
    }

    /// The playlist this scope shows, if it is one.
    public var playlistID: UUID? {
        if case let .playlist(id) = self { return id }
        return nil
    }

    /// Whether the list is chosen by what items are or what happened to them, rather than by where
    /// they are filed: Continue Watching, Recently Added, Recently Played and Unwatched.
    public var isSmart: Bool {
        switch self {
        case .continueWatching, .recentlyAdded, .recentlyPlayed, .unwatched: true
        case .all, .unfiled, .folder, .playlist: false
        }
    }

    /// Whether `video` belongs in this scope. `folders` are the library's folders, for the kind of
    /// the folder an item is in; `playlists` the library's playlists; `now` is when Recently Added
    /// and Recently Played look back from.
    public func contains(_ video: Video, folders: [Folder], playlists: [Playlist] = [], now: Date = Date()) -> Bool {
        switch self {
        case .all: true
        case .continueWatching:
            video.position > 0 && !video.isWatched && video.playbackKind(among: folders) == .video
        case .recentlyAdded: video.importedAt > Self.recentStart(before: now)
        case .recentlyPlayed: video.lastPlayedAt.map { $0 > Self.recentStart(before: now) } ?? false
        case .unwatched: !video.isWatched && video.playbackKind(among: folders) == .video
        case .unfiled: video.folderID == nil
        case let .folder(id): video.folderID == id
        case let .playlist(id): playlists.first { $0.id == id }?.items.contains(video.id) == true
        }
    }

    /// The items of this scope that match `search`, in `order`; a playlist's in its own order. The
    /// search finds titles and artists or channels.
    public func items(_ videos: [Video], folders: [Folder], playlists: [Playlist] = [], search: String = "",
                      order: ItemOrder, now: Date = Date()) -> [Video] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = playlistID {
            guard let playlist = playlists.first(where: { $0.id == id }) else { return [] }
            let byID = Dictionary(videos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return playlist.items.compactMap { byID[$0] }.filter { $0.matches(query) }
        }
        return order.sorted(videos.filter { contains($0, folders: folders, now: now) && $0.matches(query) })
    }

    /// Whether the person sorts this list: a playlist keeps the order it is given instead.
    public var isSortable: Bool { playlistID == nil }

    /// How a list is sorted until its order is changed. A Video folder goes by title, so a series
    /// plays 1, 2, 3; a Music folder keeps the order its items were added; Continue Watching and
    /// Recently Played start with what was played last; the other lists show the newest first.
    public func defaultOrder(among folders: [Folder]) -> ItemOrder {
        switch self {
        case .all, .unfiled, .recentlyAdded, .unwatched, .playlist: .newestFirst
        case .continueWatching, .recentlyPlayed: .lastPlayed
        case let .folder(id): folders.first { $0.id == id }?.kind == .music ? .oldestFirst : .title
        }
    }

    /// A stable text form, for remembering the scope a window shows and each list's order.
    public var key: String {
        switch self {
        case .all: "all"
        case .continueWatching: "continue"
        case .recentlyAdded: "recentlyAdded"
        case .recentlyPlayed: "recentlyPlayed"
        case .unwatched: "unwatched"
        case .unfiled: "unfiled"
        case let .folder(id): "folder:" + id.uuidString.lowercased()
        case let .playlist(id): "playlist:" + id.uuidString.lowercased()
        }
    }

    public init?(key: String) {
        switch key {
        case "all": self = .all
        case "continue": self = .continueWatching
        case "recentlyAdded": self = .recentlyAdded
        case "recentlyPlayed": self = .recentlyPlayed
        case "unwatched": self = .unwatched
        case "unfiled": self = .unfiled
        default:
            if key.hasPrefix("folder:"), let id = UUID(uuidString: String(key.dropFirst(7))) {
                self = .folder(id)
            } else if key.hasPrefix("playlist:"), let id = UUID(uuidString: String(key.dropFirst(9))) {
                self = .playlist(id)
            } else {
                return nil
            }
        }
    }

    static func recentStart(before now: Date) -> Date {
        now.addingTimeInterval(-Double(recentDays) * 24 * 60 * 60)
    }
}

extension Video {
    /// Whether a search for `query` finds the item: in its title, or its artist or channel. An empty
    /// query finds everything.
    public func matches(_ query: String) -> Bool {
        query.isEmpty || title.localizedStandardContains(query) || channel?.localizedStandardContains(query) == true
    }
}

/// How a list is sorted: by title, date added, length or last played, ascending or descending.
/// Ties keep a fixed order, newest first, so a list never shuffles between refreshes.
public struct ItemOrder: Hashable, Sendable, CaseIterable {
    public enum Key: String, CaseIterable, Sendable {
        /// A to Z, with numbers in numeric order ("Part 2" before "Part 10"), as Finder sorts names.
        case title
        /// When the item was added.
        case dateAdded
        /// How long the item plays.
        case length
        /// When the item was last played; an item never played counts as played before all others.
        case lastPlayed

        /// The direction a list takes when sorted by this key: titles A to Z and lengths shortest
        /// first, dates the newest first.
        public var ascendingFirst: Bool { self == .title || self == .length }
    }

    public var key: Key
    public var ascending: Bool

    public init(_ key: Key, ascending: Bool) {
        self.key = key
        self.ascending = ascending
    }

    /// A list sorted by `key` in that key's own first direction.
    public init(_ key: Key) { self.init(key, ascending: key.ascendingFirst) }

    /// Title, A to Z.
    public static let title = ItemOrder(.title, ascending: true)
    /// The order the items were added, oldest first.
    public static let oldestFirst = ItemOrder(.dateAdded, ascending: true)
    /// The newest first.
    public static let newestFirst = ItemOrder(.dateAdded, ascending: false)
    /// Most recently played first; items never played follow, newest first.
    public static let lastPlayed = ItemOrder(.lastPlayed, ascending: false)

    public static let allCases: [ItemOrder] = Key.allCases.flatMap { [ItemOrder($0, ascending: true), ItemOrder($0, ascending: false)] }

    public func sorted(_ videos: [Video]) -> [Video] {
        videos.sorted { lhs, rhs in
            let order = compare(lhs, rhs)
            if order != .orderedSame { return order == (ascending ? .orderedAscending : .orderedDescending) }
            if lhs.importedAt != rhs.importedAt { return lhs.importedAt > rhs.importedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func compare(_ lhs: Video, _ rhs: Video) -> ComparisonResult {
        switch key {
        case .title: lhs.title.localizedStandardCompare(rhs.title)
        case .dateAdded: Self.compare(lhs.importedAt, rhs.importedAt)
        case .length: Self.compare(lhs.duration, rhs.duration)
        case .lastPlayed: Self.compare(lhs.lastPlayedAt ?? .distantPast, rhs.lastPlayedAt ?? .distantPast)
        }
    }

    private static func compare<Value: Comparable>(_ lhs: Value, _ rhs: Value) -> ComparisonResult {
        lhs < rhs ? .orderedAscending : lhs > rhs ? .orderedDescending : .orderedSame
    }

    /// The text kept in `UserDefaults`. The four orders earlier versions offered keep their names,
    /// so a choice made then still reads, and they still read a default chosen now.
    public var rawValue: String {
        switch (key, ascending) {
        case (.title, true): "title"
        case (.dateAdded, true): "oldestFirst"
        case (.dateAdded, false): "newestFirst"
        case (.lastPlayed, false): "lastPlayed"
        default: key.rawValue + (ascending ? "-ascending" : "-descending")
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "title": self = .title
        case "oldestFirst": self = .oldestFirst
        case "newestFirst": self = .newestFirst
        case "lastPlayed": self = .lastPlayed
        default:
            let parts = rawValue.split(separator: "-", maxSplits: 1).map(String.init)
            guard parts.count == 2, let key = Key(rawValue: parts[0]), ["ascending", "descending"].contains(parts[1]) else {
                return nil
            }
            self.init(key, ascending: parts[1] == "ascending")
        }
    }

    /// The order chosen for `scope`, kept in `UserDefaults` under one key per scope, or its
    /// default while none was chosen.
    public static func saved(for scope: LibraryScope, among folders: [Folder], in defaults: UserDefaults) -> ItemOrder {
        defaults.string(forKey: defaultsKey(scope)).flatMap(ItemOrder.init(rawValue:)) ?? scope.defaultOrder(among: folders)
    }

    public func save(for scope: LibraryScope, in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey(scope))
    }

    static func defaultsKey(_ scope: LibraryScope) -> String { "listOrder." + scope.key }
}

/// What a list holds, for its status line and the sidebar: how many items, how much space their
/// copies take on this device, and the videos among them watched and not.
public struct ListSummary: Equatable, Sendable {
    public var count = 0
    /// The size of the copies on this device; items whose copy is missing take none.
    public var bytes: Int64 = 0
    /// The watched videos, which Remove Watched Videos removes.
    public var watched: Set<UUID> = []
    /// The space removing the watched videos frees.
    public var watchedBytes: Int64 = 0
    /// Videos not watched yet; music doesn't count.
    public var unwatched = 0

    public init() {}
}

extension LibraryScope {
    /// The summary of this scope's items: `missing` are those whose copy is not on this device.
    public func summary(_ videos: [Video], folders: [Folder], playlists: [Playlist] = [], missing: Set<UUID> = [],
                        now: Date = Date()) -> ListSummary {
        var summary = ListSummary()
        for video in videos where contains(video, folders: folders, playlists: playlists, now: now) {
            let size = missing.contains(video.id) ? 0 : video.byteCount
            summary.count += 1
            summary.bytes += size
            guard video.playbackKind(among: folders) == .video else { continue }
            if video.isWatched {
                summary.watched.insert(video.id)
                summary.watchedBytes += size
            } else {
                summary.unwatched += 1
            }
        }
        return summary
    }
}
