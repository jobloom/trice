import Foundation

/// A playlist: items in the order the person chooses, from any folder. An item can be in several
/// playlists, and in each at most once; it stays in its folder all the same. Playlists are one flat
/// list, by name, below the folders.
///
/// Playing from a playlist keeps to the kind of the item started, as All does: a song plays the
/// playlist's songs, a film its videos, so music never rolls into a film (`PlaybackQueue`).
public struct Playlist: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public let createdAt: Date
    /// The items, in the playlist's order, each once.
    public var items: [UUID]

    public init(id: UUID = UUID(), name: String, items: [UUID] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.items = items
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey { case id, name, createdAt, items }

    /// Reads a playlist leniently: an entry that isn't an item's id is left out rather than losing
    /// the playlist, and a missing date counts as long ago.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        createdAt = (try? container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? .distantPast
        let entries = (try? container.decodeIfPresent([String].self, forKey: .items)) ?? nil
        items = (entries ?? []).compactMap(UUID.init(uuidString:))
    }

    public static let maximumNameLength = 100

    /// The name a playlist is saved with: `name` without leading or trailing spaces. It must not be
    /// empty, longer than `maximumNameLength` or the name of another playlist in `playlists`,
    /// ignoring case. `renaming` is the playlist being renamed, whose own name doesn't count.
    public static func validatedName(_ name: String, among playlists: [Playlist], renaming: UUID? = nil) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.emptyPlaylistName }
        guard trimmed.count <= maximumNameLength else { throw LibraryError.playlistNameTooLong }
        if let taken = playlists.first(where: { $0.id != renaming && Folder.sameName($0.name, trimmed) }) {
            throw LibraryError.duplicatePlaylistName(taken.name)
        }
        return trimmed
    }

    /// Playlists as the sidebar lists them: by name, as Finder sorts names.
    public static func sorted(_ playlists: [Playlist]) -> [Playlist] {
        playlists.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.createdAt < rhs.createdAt : order == .orderedAscending
        }
    }

    // MARK: Changing the items

    /// The items with `new` added at the end, in their order, leaving out those it has already.
    public func adding(_ new: [UUID]) -> [UUID] {
        var seen = Set(items)
        return items + new.filter { seen.insert($0).inserted }
    }

    /// The items without `ids`.
    public func removing(_ ids: Set<UUID>) -> [UUID] {
        items.filter { !ids.contains($0) }
    }

    /// The items with those at `offsets` moved, in their order, to before the item at `destination`
    /// (the count for the end), as a list's drag reorders them.
    public func moving(fromOffsets offsets: IndexSet, toOffset destination: Int) -> [UUID] {
        let valid = offsets.filter { items.indices.contains($0) }
        guard !valid.isEmpty else { return items }
        var rest = items
        let moving = valid.map { items[$0] }
        for index in valid.reversed() { rest.remove(at: index) }
        let target = min(max(0, destination - valid.filter { $0 < destination }.count), rest.count)
        rest.insert(contentsOf: moving, at: target)
        return rest
    }

    /// The items with `ids` moved up (negative `offset`) or down by one place each, as Move Up and
    /// Move Down do; an item already at the end stays.
    public func shifting(_ ids: Set<UUID>, by offset: Int) -> [UUID] {
        var result = items
        let positions = result.indices.filter { ids.contains(result[$0]) }
        for index in offset < 0 ? positions : positions.reversed() {
            let target = index + (offset < 0 ? -1 : 1)
            guard result.indices.contains(target), !ids.contains(result[target]) else { continue }
            result.swapAt(index, target)
        }
        return result
    }
}

/// Where a removed item was in a playlist, so that Undo puts it back in its place.
public struct PlaylistPlace: Sendable, Hashable {
    public let playlist: UUID
    public let item: UUID
    public let index: Int

    public init(playlist: UUID, item: UUID, index: Int) {
        self.playlist = playlist
        self.item = item
        self.index = index
    }

    /// Takes `ids` out of every playlist, and returns where each was.
    static func takeOut(_ ids: Set<UUID>, from playlists: inout [Playlist]) -> [PlaylistPlace] {
        var places: [PlaylistPlace] = []
        for index in playlists.indices {
            for (position, item) in playlists[index].items.enumerated() where ids.contains(item) {
                places.append(PlaylistPlace(playlist: playlists[index].id, item: item, index: position))
            }
            playlists[index].items.removeAll { ids.contains($0) }
        }
        return places
    }

    /// Puts the items of `places` that are among `returning` back where they were, in the playlists
    /// still there and not holding them already. The lowest places go first, so items taken out
    /// together come back in their order.
    static func putBack(_ places: [PlaylistPlace], returning: Set<UUID>, into playlists: inout [Playlist]) {
        for place in places.sorted(by: { $0.index < $1.index }) where returning.contains(place.item) {
            guard let index = playlists.firstIndex(where: { $0.id == place.playlist }),
                  !playlists[index].items.contains(place.item) else { continue }
            playlists[index].items.insert(place.item, at: min(max(0, place.index), playlists[index].items.count))
        }
    }
}
