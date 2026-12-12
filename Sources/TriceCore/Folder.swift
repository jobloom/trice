import Foundation

/// A folder in the library. Folders are one flat list, and each item is in one folder or in none,
/// which the library shows as Unfiled. A folder's kind says what it holds: music or videos.
public struct Folder: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case music, video
    }

    public let id: UUID
    public var name: String
    public var kind: Kind
    public let createdAt: Date

    public init(id: UUID = UUID(), name: String, kind: Kind, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.createdAt = createdAt
    }

    public static let maximumNameLength = 100

    /// The names of the library's own sidebar entries, which a folder can't take.
    public static let reservedNames = ["All", "Continue Watching", "Recently Added", "Recently Played", "Unwatched", "Unfiled"]

    /// The name a folder is saved with: `name` without leading or trailing spaces. It must not be
    /// empty, longer than `maximumNameLength`, one of `reservedNames` or the name of another
    /// folder in `folders`, ignoring case. `renaming` is the folder being renamed, whose own name
    /// doesn't count.
    public static func validatedName(_ name: String, among folders: [Folder], renaming: UUID? = nil) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.emptyFolderName }
        guard trimmed.count <= maximumNameLength else { throw LibraryError.folderNameTooLong }
        if let reserved = reservedNames.first(where: { sameName($0, trimmed) }) {
            throw LibraryError.reservedFolderName(reserved)
        }
        if let taken = folders.first(where: { $0.id != renaming && sameName($0.name, trimmed) }) {
            throw LibraryError.duplicateFolderName(taken.name)
        }
        return trimmed
    }

    /// Names are compared ignoring case, so "Music" and "music" can't both exist.
    static func sameName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }

    /// Folders as the sidebar lists them: by name, as Finder sorts names.
    public static func sorted(_ folders: [Folder]) -> [Folder] {
        folders.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.createdAt < rhs.createdAt : order == .orderedAscending
        }
    }
}
