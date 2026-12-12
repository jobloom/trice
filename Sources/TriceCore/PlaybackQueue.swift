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
///
/// "Play next automatically" follows Settings until it is chosen for the list itself, in the
/// Controls menu or the transport bar: Settings' "Play next video automatically" for a list that
/// plays videos, and always on for music, which goes straight on.
public struct PlaybackSettings: Codable, Equatable, Sendable {
    public var repeatMode = RepeatMode.off
    public var shuffle = false
    /// "Play next automatically" as chosen for this list; nil while it follows `playsNextByDefault`.
    public var ownPlaysNextAutomatically: Bool?
    /// What a list without a choice of its own does when an item ends. Set from Settings when the
    /// list's choices are read for a queue (`LibraryModel`); never saved with them.
    public var playsNextByDefault = true

    /// When an item ends, music goes straight on and a video counts down to the next one. Off,
    /// playback stops there and offers the next item. Setting it makes it the list's own choice.
    public var playsNextAutomatically: Bool {
        get { ownPlaysNextAutomatically ?? playsNextByDefault }
        set { ownPlaysNextAutomatically = newValue }
    }

    public init(repeatMode: RepeatMode = .off, shuffle: Bool = false, playsNextAutomatically: Bool? = nil,
                playsNextByDefault: Bool = true) {
        self.repeatMode = repeatMode
        self.shuffle = shuffle
        ownPlaysNextAutomatically = playsNextAutomatically
        self.playsNextByDefault = playsNextByDefault
    }

    private enum CodingKeys: String, CodingKey {
        case repeatMode, shuffle
        /// The list's own choice, saved only once it is made.
        case ownPlaysNextAutomatically = "playsNext"
        /// How versions before Settings saved the choice: with every change to Repeat or Shuffle, as
        /// on (the default) unless it was turned off. So only off was surely chosen.
        case savedBeforeSettings = "playsNextAutomatically"
    }

    /// Reads what it can: a choice that is missing or can't be read keeps its default. A list saved
    /// before Settings keeps "Play next automatically" off as its own choice, and otherwise follows
    /// Settings, which is on at first, as that version was.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repeatMode = (try? container.decodeIfPresent(RepeatMode.self, forKey: .repeatMode)) ?? .off
        shuffle = (try? container.decodeIfPresent(Bool.self, forKey: .shuffle)) ?? false
        if let own = try? container.decodeIfPresent(Bool.self, forKey: .ownPlaysNextAutomatically) {
            ownPlaysNextAutomatically = own
        } else if (try? container.decodeIfPresent(Bool.self, forKey: .savedBeforeSettings)) == false {
            ownPlaysNextAutomatically = false
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(repeatMode, forKey: .repeatMode)
        try container.encode(shuffle, forKey: .shuffle)
        try container.encodeIfPresent(ownPlaysNextAutomatically, forKey: .ownPlaysNextAutomatically)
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
/// - Started in a folder, the queue is that folder's items. Started in All, Unfiled, a smart view
///   (Continue Watching, Recently Added, Recently Played, Unwatched) or a playlist, it is that list's
///   items of the started item's kind. So music never rolls into a film, a film never rolls into
///   music, and a folder never plays another folder's items.
/// - The queue is fixed when playback starts: the list's order then, or shuffled with the started
///   item first. Sorting or searching the list afterwards changes nothing; `update` only drops the
///   items that left and adds the items that joined, at the end.
/// - Items whose copy is missing stay in the queue, but are skipped and never played.
/// - Play Next and Add to Queue put items of the queue's kind, from any list, to play after the item
///   playing and before the list goes on, as in Music: Play Next at the front of those, Add to
///   Queue at their end (`added`). Once one plays it is part of the queue, so Previous goes back to
///   the item before it and the list goes on after it.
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
    /// Items put in the queue with Play Next or Add to Queue that haven't played yet, in the order
    /// they play: after the item playing, before the list goes on. Each is there once.
    public private(set) var added: [UUID] = []
    /// The order without shuffle: the list as it was shown when playback started, then the items
    /// that joined it since.
    private var listOrder: [UUID]
    /// The items that belonged in the list at the last update, so an item counts as joining only
    /// when it wasn't in the list before, not when a search had left it out.
    private var members: Set<UUID>
    /// Items that came into the queue with Play Next or Add to Queue and have played: they stay in
    /// it, wherever they are filed, while the library has them and they are of the queue's kind.
    private var extras: Set<UUID> = []

    /// The item playing.
    public var current: UUID { items[currentIndex] }

    /// Starts a queue at `id`, which must be one of `visible`: the list exactly as the screen shows
    /// it, in its order and with its search. `library` is every item in the library, so that
    /// `update` can tell items that join the list later from items the search left out; `playlists`
    /// are the library's playlists, for a queue started in one. Nil when `id` isn't in `visible` or
    /// its copy is `missing`. With `shuffled`, the started item comes first and the others follow in
    /// an order drawn from `generator`.
    public init?(starting id: UUID, in scope: LibraryScope, visible: [Video], library: [Video], folders: [Folder],
                 playlists: [Playlist] = [], missing: Set<UUID> = [], shuffled: Bool = false,
                 using generator: inout some RandomNumberGenerator) {
        guard let start = visible.first(where: { $0.id == id }), !missing.contains(id) else { return nil }
        let kind = scope.folderID.flatMap { folderID in folders.first { $0.id == folderID }?.kind }
            ?? start.playbackKind(among: folders)
        var seen = Set<UUID>()
        let order = visible.filter { video in
            (video.id == id || Self.holds(video, scope: scope, kind: kind, folders: folders, playlists: playlists, joining: false))
                && seen.insert(video.id).inserted
        }.map(\.id)
        self.scope = scope
        self.kind = kind
        listOrder = order
        members = Set(library.filter {
            Self.holds($0, scope: scope, kind: kind, folders: folders, playlists: playlists, joining: true)
        }.map(\.id))
        isShuffled = shuffled
        if shuffled {
            var rest = order.filter { $0 != id }
            rest.shuffle(using: &generator)
            items = [id] + rest
        } else {
            items = order
        }
        currentIndex = items.firstIndex(of: id) ?? 0
        currentHasLeft = !Self.holds(start, scope: scope, kind: kind, folders: folders, playlists: playlists, joining: false)
    }

    /// Starts a queue as above, shuffled with the system's random numbers.
    public init?(starting id: UUID, in scope: LibraryScope, visible: [Video], library: [Video], folders: [Folder],
                 playlists: [Playlist] = [], missing: Set<UUID> = [], shuffled: Bool = false) {
        var generator = SystemRandomNumberGenerator()
        self.init(starting: id, in: scope, visible: visible, library: library, folders: folders, playlists: playlists,
                  missing: missing, shuffled: shuffled, using: &generator)
    }

    // MARK: Next and previous

    /// The item Next (⏭, ⌘→, the media keys) goes to, skipping items whose copy is `missing`: the
    /// first item added with Play Next or Add to Queue, else the list's next one. At the end of the
    /// queue that is the first item with Repeat All or Repeat One, since Next always changes the
    /// item, and nothing with Repeat off: Next is then disabled.
    public func nextItem(repeat mode: RepeatMode, missing: Set<UUID> = []) -> UUID? {
        if let first = added.first(where: { !missing.contains($0) }) { return first }
        return nextIndex(repeat: mode, missing: missing).map { items[$0] }
    }

    /// Moves to the item `nextItem` names and returns it. Returns nil and changes nothing when there
    /// is none. An added item joins the queue right after the item that played before it.
    public mutating func advance(repeat mode: RepeatMode, missing: Set<UUID> = []) -> UUID? {
        if let position = added.firstIndex(where: { !missing.contains($0) }) {
            let id = added[position]
            // Those passed over can't play here: their copies are missing.
            added.removeFirst(position + 1)
            splice(id)
            return id
        }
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

    /// The items still to play, in order, as the queue shows them: those added with Play Next or Add
    /// to Queue, then the rest of the list, round to its start with Repeat All, up to `limit`. Items
    /// whose copy is `missing` are left out, as they are skipped, and so is an added item further on
    /// in the list, which plays when its turn comes as an added one and not again.
    public func upcoming(repeat mode: RepeatMode, missing: Set<UUID> = [], limit: Int = 100) -> (added: [UUID], list: [UUID]) {
        let queued = Array(added.filter { !missing.contains($0) }.prefix(limit))
        var rest: [UUID] = []
        var index = currentIndex
        while rest.count + queued.count < limit {
            index += 1
            if index >= items.count {
                guard mode != .off else { break }
                index = 0
            }
            if index == currentIndex { break }
            if !missing.contains(items[index]), !added.contains(items[index]) { rest.append(items[index]) }
        }
        return (queued, rest)
    }

    /// Plays `id` now, from where the queue shows it: an item added with Play Next or Add to Queue,
    /// or one of the list's still to come, which skips those before it. Returns it, or nil when the
    /// queue doesn't have it or its copy is `missing`.
    public mutating func jump(to id: UUID, missing: Set<UUID> = []) -> UUID? {
        guard !missing.contains(id), id != current else { return nil }
        if let position = added.firstIndex(of: id) {
            added.remove(at: position)
            splice(id)
            return id
        }
        guard let index = items.firstIndex(of: id) else { return nil }
        move(to: index)
        return current
    }

    // MARK: Play Next and Add to Queue

    /// Play Next: puts the items of `ids` that can join (see `joinable`) to play after the item
    /// playing, in their order, before any added earlier. One added already moves up. Returns those
    /// put in.
    @discardableResult
    public mutating func playNext(_ ids: [UUID], library: [Video], folders: [Folder]) -> [UUID] {
        let joining = joinable(ids, library: library, folders: folders)
        added.removeAll { joining.contains($0) }
        added.insert(contentsOf: joining, at: 0)
        return joining
    }

    /// Add to Queue: puts the items of `ids` that can join (see `joinable`) at the end of those added
    /// with Play Next and Add to Queue, before the list goes on. One added already moves there.
    /// Returns those put in.
    @discardableResult
    public mutating func addToQueue(_ ids: [UUID], library: [Video], folders: [Folder]) -> [UUID] {
        let joining = joinable(ids, library: library, folders: folders)
        added.removeAll { joining.contains($0) }
        added.append(contentsOf: joining)
        return joining
    }

    /// The items of `ids` that can join the queue, in order and each once: those the library has,
    /// of the queue's kind, and not the item playing.
    public func joinable(_ ids: [UUID], library: [Video], folders: [Folder]) -> [UUID] {
        var seen: Set<UUID> = [current]
        return ids.filter { id in
            library.contains { $0.id == id && $0.playbackKind(among: folders) == kind } && seen.insert(id).inserted
        }
    }

    /// Takes items added with Play Next or Add to Queue out before they play.
    public mutating func removeAdded(_ ids: Set<UUID>) {
        added.removeAll { ids.contains($0) }
    }

    /// Reorders the items added with Play Next or Add to Queue, as a list's drag does.
    public mutating func moveAdded(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        added = Playlist(name: "", items: added).moving(fromOffsets: offsets, toOffset: destination)
    }

    /// Takes out every item added with Play Next or Add to Queue that hasn't played.
    public mutating func clearAdded() {
        added = []
    }

    // MARK: Shuffle

    /// Turns shuffle on or off while playing. On, the item playing comes first and all the others
    /// are shuffled after it, in an order drawn from `generator`. Off, the queue goes back to the
    /// list's order, still at the item playing. Items added with Play Next or Add to Queue that
    /// haven't played keep their order.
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

    /// Brings the queue up to date after the library changed, from `library`, every item in it, and
    /// its `playlists`. The queue is never reordered:
    /// - Items removed from the library or moved out of the queue's folder are dropped, and so, in
    ///   All, Unfiled, a playlist and Continue Watching, are items now of the other kind (or moved
    ///   into a folder, for Unfiled; taken out of the playlist, for a playlist). Continue Watching
    ///   keeps the videos finished while it plays.
    /// - Items added with Play Next or Add to Queue stay while the library has them and they are of
    ///   the queue's kind, wherever they are filed.
    /// - Items that joined the list since (imported, downloaded or moved into it) are added at the
    ///   end, also when shuffled, in the order they were added to the library.
    /// - The item playing is never dropped here. If it left, it plays on in its place, so Next and
    ///   Previous still go to its neighbours, and it leaves the queue once another item plays.
    public mutating func update(library videos: [Video], folders: [Folder], playlists: [Playlist] = []) {
        if let id = scope.folderID, let folder = folders.first(where: { $0.id == id }) { kind = folder.kind }
        let current = self.current
        var staying = Set<UUID>()
        var ofKind = Set<UUID>()
        var joining: [Video] = []
        for video in videos {
            let sameKind = video.playbackKind(among: folders) == kind
            if sameKind { ofKind.insert(video.id) }
            if Self.holds(video, scope: scope, kind: kind, folders: folders, playlists: playlists, joining: false)
                || (sameKind && extras.contains(video.id)) {
                staying.insert(video.id)
            }
            if Self.holds(video, scope: scope, kind: kind, folders: folders, playlists: playlists, joining: true) {
                joining.append(video)
            }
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
        added = added.filter { ofKind.contains($0) && $0 != current }
        extras.formIntersection(ofKind)
    }

    // MARK: Helpers

    /// Whether `video` belongs in a queue of `kind` started in `scope`. In a folder, an item stays
    /// while it is in that folder; elsewhere while it is in the list and of the queue's kind. To
    /// join, an item must also be one the list shows, so Continue Watching and Unwatched take in
    /// only the videos they list but keep the ones watched while they play.
    private static func holds(_ video: Video, scope: LibraryScope, kind: Folder.Kind, folders: [Folder],
                              playlists: [Playlist], joining: Bool) -> Bool {
        switch scope {
        case let .folder(id):
            video.folderID == id
        case .continueWatching, .unwatched:
            video.playbackKind(among: folders) == kind && (!joining || scope.contains(video, folders: folders))
        case .all, .unfiled, .recentlyAdded, .recentlyPlayed, .playlist:
            scope.contains(video, folders: folders, playlists: playlists) && video.playbackKind(among: folders) == kind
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

    /// Makes the item at `index` the current one. An item that left the list leaves the queue now,
    /// and the new current one is no longer waiting among those added.
    private mutating func move(to index: Int) {
        var index = index
        if currentHasLeft, index != currentIndex {
            let leaving = items.remove(at: currentIndex)
            listOrder.removeAll { $0 == leaving }
            if index > currentIndex { index -= 1 }
            currentHasLeft = false
        }
        currentIndex = index
        let playing = current
        added.removeAll { $0 == playing }
    }

    /// Puts `id`, added with Play Next or Add to Queue, right after the item playing and makes it the
    /// current one; in the list's own order too, so turning shuffle off keeps it there. Elsewhere in
    /// the queue it is taken out, so it plays now and not again later.
    private mutating func splice(_ id: UUID) {
        let playing = current
        if let other = items.firstIndex(of: id) {
            items.remove(at: other)
            if other < currentIndex { currentIndex -= 1 }
        }
        listOrder.removeAll { $0 == id }
        items.insert(id, at: currentIndex + 1)
        let place = listOrder.firstIndex(of: playing).map { $0 + 1 } ?? listOrder.count
        listOrder.insert(id, at: place)
        extras.insert(id)
        move(to: currentIndex + 1)
    }
}

// MARK: Kept between launches

extension PlaybackQueue: Codable {
    private enum CodingKeys: String, CodingKey {
        case scope, kind, items, currentIndex, isShuffled, currentHasLeft, added, listOrder, members, extras
    }

    /// Reads a queue as `encode(to:)` wrote it. One that can't be played from, such as one with no
    /// items or a list it doesn't know, can't be read.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let key = try container.decode(String.self, forKey: .scope)
        guard let scope = LibraryScope(key: key) else {
            throw DecodingError.dataCorruptedError(forKey: .scope, in: container, debugDescription: "Unknown list \(key)")
        }
        self.scope = scope
        kind = try container.decode(Folder.Kind.self, forKey: .kind)
        items = try container.decode([UUID].self, forKey: .items)
        currentIndex = try container.decode(Int.self, forKey: .currentIndex)
        guard items.indices.contains(currentIndex) else {
            throw DecodingError.dataCorruptedError(forKey: .currentIndex, in: container, debugDescription: "No current item")
        }
        isShuffled = (try? container.decodeIfPresent(Bool.self, forKey: .isShuffled)) ?? false
        currentHasLeft = (try? container.decodeIfPresent(Bool.self, forKey: .currentHasLeft)) ?? false
        let current = items[currentIndex]
        var seen: Set<UUID> = [current]
        added = ((try? container.decodeIfPresent([UUID].self, forKey: .added)) ?? []).filter { seen.insert($0).inserted }
        listOrder = (try? container.decodeIfPresent([UUID].self, forKey: .listOrder)) ?? items
        if !listOrder.contains(current) { listOrder.append(current) }
        members = (try? container.decodeIfPresent(Set<UUID>.self, forKey: .members)) ?? []
        extras = (try? container.decodeIfPresent(Set<UUID>.self, forKey: .extras)) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(scope.key, forKey: .scope)
        try container.encode(kind, forKey: .kind)
        try container.encode(items, forKey: .items)
        try container.encode(currentIndex, forKey: .currentIndex)
        try container.encode(isShuffled, forKey: .isShuffled)
        try container.encode(currentHasLeft, forKey: .currentHasLeft)
        try container.encode(added, forKey: .added)
        try container.encode(listOrder, forKey: .listOrder)
        try container.encode(members.sorted { $0.uuidString < $1.uuidString }, forKey: .members)
        try container.encode(extras.sorted { $0.uuidString < $1.uuidString }, forKey: .extras)
    }
}

/// What plays, kept between launches as Music keeps its queue: the queue with its item and where it
/// was, and the queue set aside while the other kind plays (music while a video plays, or the other
/// way round). Trice writes it next to the catalog, as `queue.json`, whenever it changes, and the
/// next launch opens the player with it, paused. Its list's Shuffle and Repeat are the list's own,
/// kept with the list. A file that can't be read is left out, as if nothing played.
public struct SavedPlayback: Codable, Equatable, Sendable {
    /// A queue and where its item was, in seconds.
    public struct Kept: Codable, Equatable, Sendable {
        public var queue: PlaybackQueue
        public var position: Double

        public init(queue: PlaybackQueue, position: Double) {
            self.queue = queue
            self.position = position.isFinite ? max(0, position) : 0
        }
    }

    public static let fileName = "queue.json"
    /// The format this version of Trice writes; a newer one is left out.
    static let currentVersion = 1

    public var playing: Kept?
    public var setAside: Kept?
    var version = currentVersion

    public init(playing: Kept?, setAside: Kept?) {
        self.playing = playing
        self.setAside = setAside
    }

    public var isEmpty: Bool { playing == nil && setAside == nil }

    /// What `write(to:)` left in `directory`, or nil when there is none or it can't be read.
    public static func read(from directory: URL) -> SavedPlayback? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)),
              let saved = try? JSONDecoder().decode(SavedPlayback.self, from: data),
              saved.version <= currentVersion, !saved.isEmpty else { return nil }
        return saved
    }

    /// Writes this in `directory` in place of what was there, atomically; with nothing in it, the file
    /// goes.
    public func write(to directory: URL) throws {
        let file = directory.appendingPathComponent(Self.fileName)
        guard !isEmpty else {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}
