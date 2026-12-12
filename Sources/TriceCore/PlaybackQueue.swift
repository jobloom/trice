import Foundation

extension Video {
    /// Whether the item is a sound file (M4A, MP3, AAC, WAV, AIFF or FLAC), from its file name.
    public var isAudio: Bool {
        VideoLibrary.audioExtensions.contains((fileName as NSString).pathExtension.lowercased())
    }

    /// Music or video, for playback: the kind of the item's folder, or, for an item in no folder
    /// (Unfiled), music for a sound file and video for anything else. `folders` are the library's
    /// folders; an item whose folder isn't among them counts as Unfiled.
    public func playbackKind(among folders: [Folder]) -> Folder.Kind {
        if let folderID, let folder = folders.first(where: { $0.id == folderID }) { return folder.kind }
        return isAudio ? .music : .video
    }

    /// Where playback of the item starts. Music always starts from the beginning; a video starts
    /// where it was left, or from the beginning once it was finished.
    public func startPosition(among folders: [Folder]) -> Double {
        guard playbackKind(among: folders) == .video, position.isFinite, position > 0,
              !Self.isFinished(at: position, duration: duration) else { return 0 }
        return min(position, duration)
    }

    /// The share of an item that counts as watching it all, so that the end credits needn't play.
    public static let watchedFraction = 0.95

    /// An item counts as finished once played past 95%: a video is then watched.
    static func isFinished(at seconds: Double, duration: Double) -> Bool {
        seconds >= duration * watchedFraction
    }
}

/// How playback repeats: not at all, the whole queue, or the item playing.
public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off, all, one
}

/// The playback choices of one list: repeat, shuffle and "Play next automatically". Each list keeps
/// its own, as it keeps its order.
public struct PlaybackSettings: Codable, Equatable, Sendable {
    public var repeatMode = RepeatMode.off
    public var shuffle = false
    /// When an item ends, music goes straight on and a video counts down to the next one. Off,
    /// playback stops there and offers the next item.
    public var playsNextAutomatically = true

    public init(repeatMode: RepeatMode = .off, shuffle: Bool = false, playsNextAutomatically: Bool = true) {
        self.repeatMode = repeatMode
        self.shuffle = shuffle
        self.playsNextAutomatically = playsNextAutomatically
    }

    /// Reads what it can: a choice that is missing or can't be read keeps its default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repeatMode = (try? container.decodeIfPresent(RepeatMode.self, forKey: .repeatMode)) ?? .off
        shuffle = (try? container.decodeIfPresent(Bool.self, forKey: .shuffle)) ?? false
        playsNextAutomatically = (try? container.decodeIfPresent(Bool.self, forKey: .playsNextAutomatically)) ?? true
    }

    /// The choices kept for `scope` in `UserDefaults`, under one key per scope, or the defaults
    /// while none were saved.
    public static func saved(for scope: LibraryScope, in defaults: UserDefaults) -> PlaybackSettings {
        defaults.data(forKey: defaultsKey(scope)).flatMap { try? JSONDecoder().decode(PlaybackSettings.self, from: $0) }
            ?? PlaybackSettings()
    }

    public func save(for scope: LibraryScope, in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey(scope))
    }

    static func defaultsKey(_ scope: LibraryScope) -> String { "playback." + scope.key }
}

/// What plays after what, from the list playback started in.
///
/// - Started in a folder, the queue is that folder's items. Started in All, Unfiled or a smart view
///   (Continue Watching, Recently Added, Recently Played, Unwatched), it is that list's items of the
///   started item's kind. So music never rolls into a
///   film, a film never rolls into music, and a folder never plays another folder's items.
/// - The queue is fixed when playback starts: the list's order then, or shuffled with the started
///   item first. Sorting or searching the list afterwards changes nothing; `update` only drops the
///   items that left and adds the items that joined, at the end.
/// - Items whose copy is missing stay in the queue, but are skipped and never played.
public struct PlaybackQueue: Equatable, Sendable {
    /// What happens when the item playing ends.
    public enum EndAction: Equatable, Sendable {
        /// Play the same item again from the beginning: Repeat One.
        case restart
        /// Music: play the next item at once.
        case playNext(UUID)
        /// A video: Up Next counts down `seconds`, then plays the next item unless it is cancelled.
        case countdown(UUID, seconds: Int)
        /// "Play next automatically" is off: stop, and offer the next item.
        case offerNext(UUID)
        /// The end of the queue, with Repeat off.
        case stop
    }

    /// What Previous does.
    public enum BackAction: Equatable, Sendable {
        /// Play the item playing again from the beginning.
        case restart
        /// Play this item, which is now the current one.
        case play(UUID)
    }

    /// How long a video's Up Next countdown lasts.
    public static let countdownSeconds = 5
    /// Previous restarts an item that has played for longer than this; before, it goes back one item.
    public static let restartThreshold: Double = 3

    /// The list playback started in.
    public let scope: LibraryScope
    /// What every item in the queue is. A folder's queue follows the folder's kind if it changes.
    public private(set) var kind: Folder.Kind
    /// The items in the order they play.
    public private(set) var items: [UUID]
    /// Where the item playing is in `items`.
    public private(set) var currentIndex: Int
    public private(set) var isShuffled: Bool
    /// The item playing has left the list (it was removed, moved to another folder or is of the
    /// other kind now). It plays on in its place, and leaves the queue once another item plays.
    public private(set) var currentHasLeft = false
    /// The order without shuffle: the list as it was shown when playback started, then the items
    /// that joined it since.
    private var listOrder: [UUID]
    /// The items that belonged in the list at the last update, so an item counts as joining only
    /// when it wasn't in the list before, not when a search had left it out.
    private var members: Set<UUID>

    /// The item playing.
    public var current: UUID { items[currentIndex] }

    /// Starts a queue at `id`, which must be one of `visible`: the list exactly as the screen shows
    /// it, in its order and with its search. `library` is every item in the library, so that
    /// `update` can tell items that join the list later from items the search left out. Nil when
    /// `id` isn't in `visible` or its copy is `missing`. With `shuffled`, the started item comes
    /// first and the others follow in an order drawn from `generator`.
    public init?(starting id: UUID, in scope: LibraryScope, visible: [Video], library: [Video], folders: [Folder],
                 missing: Set<UUID> = [], shuffled: Bool = false, using generator: inout some RandomNumberGenerator) {
        guard let start = visible.first(where: { $0.id == id }), !missing.contains(id) else { return nil }
        let kind = scope.folderID.flatMap { folderID in folders.first { $0.id == folderID }?.kind }
            ?? start.playbackKind(among: folders)
        var seen = Set<UUID>()
        let order = visible.filter { video in
            (video.id == id || Self.holds(video, scope: scope, kind: kind, folders: folders, joining: false))
                && seen.insert(video.id).inserted
        }.map(\.id)
        self.scope = scope
        self.kind = kind
        listOrder = order
        members = Set(library.filter { Self.holds($0, scope: scope, kind: kind, folders: folders, joining: true) }.map(\.id))
        isShuffled = shuffled
        if shuffled {
            var rest = order.filter { $0 != id }
            rest.shuffle(using: &generator)
            items = [id] + rest
        } else {
            items = order
        }
        currentIndex = items.firstIndex(of: id) ?? 0
        currentHasLeft = !Self.holds(start, scope: scope, kind: kind, folders: folders, joining: false)
    }

    /// Starts a queue as above, shuffled with the system's random numbers.
    public init?(starting id: UUID, in scope: LibraryScope, visible: [Video], library: [Video], folders: [Folder],
                 missing: Set<UUID> = [], shuffled: Bool = false) {
        var generator = SystemRandomNumberGenerator()
        self.init(starting: id, in: scope, visible: visible, library: library, folders: folders, missing: missing,
                  shuffled: shuffled, using: &generator)
    }

    // MARK: Next and previous

    /// The item Next (⏭, ⌘→, the media keys) goes to, skipping items whose copy is `missing`. At
    /// the end of the queue that is the first item with Repeat All or Repeat One, since Next always
    /// changes the item, and nothing with Repeat off: Next is then disabled.
    public func nextItem(repeat mode: RepeatMode, missing: Set<UUID> = []) -> UUID? {
        nextIndex(repeat: mode, missing: missing).map { items[$0] }
    }

    /// Moves to the item `nextItem` names and returns it. Returns nil and changes nothing when there
    /// is none.
    public mutating func advance(repeat mode: RepeatMode, missing: Set<UUID> = []) -> UUID? {
        guard let index = nextIndex(repeat: mode, missing: missing) else { return nil }
        move(to: index)
        return current
    }

    /// Previous (⏮, ⌘←). More than 3 seconds into the item playing (`position`), it starts that
    /// item again. Otherwise it goes to the item before, skipping items whose copy is `missing`;
    /// from the first item it goes round to the last with Repeat All or Repeat One, and with Repeat
    /// off starts the first item again.
    public mutating func goBack(at position: Double, repeat mode: RepeatMode, missing: Set<UUID> = []) -> BackAction {
        if position > Self.restartThreshold { return .restart }
        guard let index = previousIndex(repeat: mode, missing: missing) else { return .restart }
        move(to: index)
        return .play(current)
    }

    /// What to do when the item playing ends:
    /// - Repeat One plays it again.
    /// - At the end of the queue with Repeat off, playback stops, for music and video alike.
    /// - With "Play next automatically" off, playback stops and offers the next item.
    /// - Otherwise music goes on to the next item at once, and a video counts down to it.
    ///
    /// A queue of one item with Repeat All plays it again too.
    public func whenFinished(settings: PlaybackSettings, missing: Set<UUID> = []) -> EndAction {
        if settings.repeatMode == .one { return .restart }
        guard let next = nextItem(repeat: settings.repeatMode, missing: missing) else { return .stop }
        guard settings.playsNextAutomatically else { return .offerNext(next) }
        if next == current { return .restart }
        return kind == .music ? .playNext(next) : .countdown(next, seconds: Self.countdownSeconds)
    }

    // MARK: Shuffle

    /// Turns shuffle on or off while playing. On, the item playing comes first and all the others
    /// are shuffled after it, in an order drawn from `generator`. Off, the queue goes back to the
    /// list's order, still at the item playing.
    public mutating func setShuffled(_ shuffled: Bool, using generator: inout some RandomNumberGenerator) {
        guard shuffled != isShuffled else { return }
        let current = self.current
        isShuffled = shuffled
        if shuffled {
            var rest = listOrder.filter { $0 != current }
            rest.shuffle(using: &generator)
            items = [current] + rest
        } else {
            items = listOrder
        }
        currentIndex = items.firstIndex(of: current) ?? 0
    }

    /// Turns shuffle on or off as above, with the system's random numbers.
    public mutating func setShuffled(_ shuffled: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffled(shuffled, using: &generator)
    }

    // MARK: Changes to the library

    /// Brings the queue up to date after the library changed, from `library`, every item in it.
    /// The queue is never reordered:
    /// - Items removed from the library or moved out of the queue's folder are dropped, and so, in
    ///   All, Unfiled and Continue Watching, are items now of the other kind (or moved into a folder,
    ///   for Unfiled). Continue Watching keeps the videos finished while it plays.
    /// - Items that joined the list since (imported, downloaded or moved into it) are added at the
    ///   end, also when shuffled, in the order they were added to the library.
    /// - The item playing is never dropped here. If it left, it plays on in its place, so Next and
    ///   Previous still go to its neighbours, and it leaves the queue once another item plays.
    public mutating func update(library videos: [Video], folders: [Folder]) {
        if let id = scope.folderID, let folder = folders.first(where: { $0.id == id }) { kind = folder.kind }
        let current = self.current
        var staying = Set<UUID>()
        var joining: [Video] = []
        for video in videos {
            if Self.holds(video, scope: scope, kind: kind, folders: folders, joining: false) { staying.insert(video.id) }
            if Self.holds(video, scope: scope, kind: kind, folders: folders, joining: true) { joining.append(video) }
        }
        let listed = Set(listOrder)
        let newcomers = joining.filter { !members.contains($0.id) && !listed.contains($0.id) }
            .sorted { ($0.importedAt, $0.id.uuidString) < ($1.importedAt, $1.id.uuidString) }
            .map(\.id)
        members = Set(joining.map(\.id))
        items = items.filter { $0 == current || staying.contains($0) } + newcomers
        listOrder = listOrder.filter { $0 == current || staying.contains($0) } + newcomers
        currentIndex = items.firstIndex(of: current) ?? 0
        currentHasLeft = !staying.contains(current)
    }

    // MARK: Helpers

    /// Whether `video` belongs in a queue of `kind` started in `scope`. In a folder, an item stays
    /// while it is in that folder; elsewhere while it is in the list and of the queue's kind. To
    /// join, an item must also be one the list shows, so Continue Watching and Unwatched take in
    /// only the videos they list but keep the ones watched while they play.
    private static func holds(_ video: Video, scope: LibraryScope, kind: Folder.Kind, folders: [Folder],
                              joining: Bool) -> Bool {
        switch scope {
        case let .folder(id):
            video.folderID == id
        case .continueWatching, .unwatched:
            video.playbackKind(among: folders) == kind && (!joining || scope.contains(video, folders: folders))
        case .all, .unfiled, .recentlyAdded, .recentlyPlayed:
            scope.contains(video, folders: folders) && video.playbackKind(among: folders) == kind
        }
    }

    private func nextIndex(repeat mode: RepeatMode, missing: Set<UUID>) -> Int? {
        for step in 1...items.count {
            let position = currentIndex + step
            if position >= items.count, mode == .off { return nil }
            let index = position % items.count
            if index == currentIndex { break }
            if !missing.contains(items[index]) { return index }
        }
        // Round the whole queue: only the item playing is left. It plays again, unless it has left
        // the list or its copy is gone.
        return currentHasLeft || missing.contains(current) ? nil : currentIndex
    }

    private func previousIndex(repeat mode: RepeatMode, missing: Set<UUID>) -> Int? {
        for step in 1..<items.count {
            let position = currentIndex - step
            if position < 0, mode == .off { return nil }
            let index = (position + items.count) % items.count
            if !missing.contains(items[index]) { return index }
        }
        return nil
    }

    /// Makes the item at `index` the current one. An item that left the list leaves the queue now.
    private mutating func move(to index: Int) {
        var index = index
        if currentHasLeft, index != currentIndex {
            let leaving = items.remove(at: currentIndex)
            listOrder.removeAll { $0 == leaving }
            if index > currentIndex { index -= 1 }
            currentHasLeft = false
        }
        currentIndex = index
    }
}
