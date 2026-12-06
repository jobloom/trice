import Foundation

/// What the library's list shows: every item, the items in progress, the items in no folder, or
/// one folder. The sidebar lists them in that order.
public enum LibraryScope: Hashable, Sendable {
    case all
    /// Videos started but not finished. Music never shows here: it keeps no position.
    case continueWatching
    /// Items in no folder.
    case unfiled
    case folder(UUID)

    /// The folder this scope shows, if it is one.
    public var folderID: UUID? {
        if case let .folder(id) = self { return id }
        return nil
    }

    /// Whether `video` belongs in this scope. `folders` are the library's folders, for the kind of
    /// the folder an item is in.
    public func contains(_ video: Video, folders: [Folder]) -> Bool {
        switch self {
        case .all: true
        case .continueWatching:
            video.position > 0 && video.playbackKind(among: folders) == .video
        case .unfiled: video.folderID == nil
        case let .folder(id): video.folderID == id
        }
    }

    /// The items of this scope that match `search`, in `order`.
    public func items(_ videos: [Video], folders: [Folder], search: String = "", order: ItemOrder) -> [Video] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return order.sorted(videos.filter {
            contains($0, folders: folders) && (query.isEmpty || $0.title.localizedStandardContains(query))
        })
    }

    /// How a list is sorted until its order is changed. A Video folder goes by title, so a series
    /// plays 1, 2, 3; a Music folder keeps the order its items were added; Continue Watching starts
    /// with what was played last; All and Unfiled show the newest first.
    public func defaultOrder(among folders: [Folder]) -> ItemOrder {
        switch self {
        case .all, .unfiled: .newestFirst
        case .continueWatching: .lastPlayed
        case let .folder(id): folders.first { $0.id == id }?.kind == .music ? .oldestFirst : .title
        }
    }

    /// A stable text form, for remembering the scope a window shows and each list's order.
    public var key: String {
        switch self {
        case .all: "all"
        case .continueWatching: "continue"
        case .unfiled: "unfiled"
        case let .folder(id): "folder:" + id.uuidString.lowercased()
        }
    }

    public init?(key: String) {
        switch key {
        case "all": self = .all
        case "continue": self = .continueWatching
        case "unfiled": self = .unfiled
        default:
            guard key.hasPrefix("folder:"), let id = UUID(uuidString: String(key.dropFirst(7))) else { return nil }
            self = .folder(id)
        }
    }
}

/// How a list is sorted. Ties keep a fixed order, so a list never shuffles between refreshes.
public enum ItemOrder: String, CaseIterable, Sendable {
    /// A to Z, with numbers in numeric order ("Part 2" before "Part 10"), as Finder sorts names.
    case title
    /// The order the items were added, oldest first.
    case oldestFirst
    /// The newest first.
    case newestFirst
    /// Most recently played first; items never played follow, newest first.
    case lastPlayed

    public func sorted(_ videos: [Video]) -> [Video] {
        videos.sorted { lhs, rhs in
            switch self {
            case .title:
                let order = lhs.title.localizedStandardCompare(rhs.title)
                if order != .orderedSame { return order == .orderedAscending }
            case .oldestFirst:
                if lhs.importedAt != rhs.importedAt { return lhs.importedAt < rhs.importedAt }
            case .newestFirst:
                break
            case .lastPlayed:
                if lhs.lastPlayedAt != rhs.lastPlayedAt {
                    return (lhs.lastPlayedAt ?? .distantPast) > (rhs.lastPlayedAt ?? .distantPast)
                }
            }
            if lhs.importedAt != rhs.importedAt { return lhs.importedAt > rhs.importedAt }
            return lhs.id.uuidString < rhs.id.uuidString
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
