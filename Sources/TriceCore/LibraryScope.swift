import Foundation

/// What the library's list shows: every item, the items in progress, the items in no folder, or
/// one folder. The sidebar lists them in that order.
public enum LibraryScope: Hashable, Sendable {
    case all
    /// Items started but not finished, outside Music folders.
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
            video.position > 0 && folders.first { $0.id == video.folderID }?.kind != .music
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

    /// How a list starts out sorted until it is changed: newest first, and Continue Watching by
    /// what was played last.
    public var defaultOrder: ItemOrder { self == .continueWatching ? .lastPlayed : .dateAdded }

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
    /// Newest first.
    case dateAdded
    /// A to Z, as Finder sorts names.
    case title
    /// Most recently played first; items never played follow, newest first.
    case lastPlayed

    public func sorted(_ videos: [Video]) -> [Video] {
        videos.sorted { lhs, rhs in
            switch self {
            case .dateAdded:
                break
            case .title:
                let order = lhs.title.localizedStandardCompare(rhs.title)
                if order != .orderedSame { return order == .orderedAscending }
            case .lastPlayed:
                if lhs.lastPlayedAt != rhs.lastPlayedAt {
                    return (lhs.lastPlayedAt ?? .distantPast) > (rhs.lastPlayedAt ?? .distantPast)
                }
            }
            if lhs.importedAt != rhs.importedAt { return lhs.importedAt > rhs.importedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Where each list's order is kept: `UserDefaults`, under one key per scope.
    public static func saved(for scope: LibraryScope, in defaults: UserDefaults) -> ItemOrder {
        defaults.string(forKey: defaultsKey(scope)).flatMap(ItemOrder.init(rawValue:)) ?? scope.defaultOrder
    }

    public func save(for scope: LibraryScope, in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey(scope))
    }

    static func defaultsKey(_ scope: LibraryScope) -> String { "listOrder." + scope.key }
}
