import Foundation
import Testing
@testable import TriceCore

/// The lists: the smart views, every sort order, the search and each list's summary.
@Suite struct ListTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let music = Folder(name: "Songs", kind: .music)
    private let films = Folder(name: "Films", kind: .video)
    private let day: TimeInterval = 24 * 60 * 60

    private func item(_ title: String, _ fileExtension: String = "mp4", in folder: Folder? = nil, daysAgo added: Double = 100,
                      playedDaysAgo played: Double? = nil, duration: Double = 100, position: Double = 0,
                      watched: Bool = false, bytes: Int64 = 10, channel: String? = nil) -> Video {
        let id = UUID()
        return Video(id: id, title: title, fileName: id.uuidString.lowercased() + "." + fileExtension, duration: duration,
                     byteCount: bytes, importedAt: now.addingTimeInterval(-added * day), position: position,
                     lastPlayedAt: played.map { now.addingTimeInterval(-$0 * day) }, folderID: folder?.id,
                     channel: channel, watchedAt: watched ? now : nil)
    }

    // MARK: Smart views

    @Test func recentlyAddedAndRecentlyPlayedLookBack30Days() {
        let new = item("New", daysAgo: 2)
        let month = item("Month", daysAgo: 29.9)
        let old = item("Old", daysAgo: 31, playedDaysAgo: 1)
        let song = item("Song", in: music, daysAgo: 1, playedDaysAgo: 40)
        let videos = [new, month, old, song]
        let added = LibraryScope.recentlyAdded.items(videos, folders: [music], order: .newestFirst, now: now)
        #expect(added.map(\.title) == ["Song", "New", "Month"], "music and video, the newest first")
        let played = LibraryScope.recentlyPlayed.items(videos, folders: [music], order: LibraryScope.recentlyPlayed
            .defaultOrder(among: [music]), now: now)
        #expect(played.map(\.title) == ["Old"])
    }

    @Test func unwatchedListsVideosNotWatchedAndContinueWatchingOnlyStartedOnes() {
        let fresh = item("Fresh")
        let started = item("Started", position: 30)
        let watched = item("Watched", watched: true)
        let rewatching = item("Rewatching", position: 20, watched: true)
        let song = item("Song", in: music)
        let sound = item("Sound", "m4a")
        let videos = [fresh, started, watched, rewatching, song, sound]
        let unwatched = LibraryScope.unwatched.items(videos, folders: [music], order: .title, now: now)
        #expect(unwatched.map(\.title) == ["Fresh", "Started"])
        let continuing = LibraryScope.continueWatching.items(videos, folders: [music], order: .lastPlayed, now: now)
        #expect(continuing.map(\.title) == ["Started"])
    }

    @Test func smartViewsHaveTheirOwnKeysDefaultsAndReservedNames() {
        for scope in LibraryScope.lists { #expect(LibraryScope(key: scope.key) == scope) }
        #expect(Set(LibraryScope.lists.map(\.key)).count == LibraryScope.lists.count)
        #expect(LibraryScope.lists.filter(\.isSmart) == [.continueWatching, .recentlyAdded, .recentlyPlayed, .unwatched])
        #expect(LibraryScope.recentlyAdded.defaultOrder(among: []) == .newestFirst)
        #expect(LibraryScope.recentlyPlayed.defaultOrder(among: []) == .lastPlayed)
        #expect(LibraryScope.unwatched.defaultOrder(among: []) == .newestFirst)
        for name in ["Recently Added", "recently played", "UNWATCHED"] {
            #expect(throws: LibraryError.self) { try Folder.validatedName(name, among: []) }
        }
    }

    /// A smart view's queue never mixes music and video, and keeps the item playing when it is
    /// watched and leaves Unwatched.
    @Test func aSmartViewsQueueKeepsToOneKindAndKeepsAVideoWatchedWhilePlaying() throws {
        let one = item("One", daysAgo: 3)
        let two = item("Two", daysAgo: 2)
        let song = item("Song", in: music, daysAgo: 1)
        let videos = [one, two, song]
        let visible = LibraryScope.unwatched.items(videos, folders: [music], order: .oldestFirst, now: now)
        var queue = try #require(PlaybackQueue(starting: one.id, in: .unwatched, visible: visible, library: videos,
                                               folders: [music]))
        #expect(queue.items == [one.id, two.id])
        var watchedOne = one
        watchedOne.watchedAt = now
        queue.update(library: [watchedOne, two, song], folders: [music])
        #expect(queue.items == [one.id, two.id] && queue.current == one.id)
        let added = LibraryScope.recentlyAdded.items(videos, folders: [music], order: .newestFirst, now: now)
        let fromAdded = try #require(PlaybackQueue(starting: song.id, in: .recentlyAdded, visible: added, library: videos,
                                                   folders: [music]))
        #expect(fromAdded.items == [song.id], "music never rolls into a film")
    }

    // MARK: Sorting

    @Test func everyKeySortsBothWays() {
        let a = item("Part 2", daysAgo: 3, playedDaysAgo: 1, duration: 300)
        let b = item("Part 10", daysAgo: 1, duration: 60)
        let c = item("part 1", daysAgo: 2, playedDaysAgo: 5, duration: 120)
        let all = [a, b, c]
        func titles(_ order: ItemOrder) -> [String] { order.sorted(all).map(\.title) }
        #expect(titles(ItemOrder(.title, ascending: true)) == ["part 1", "Part 2", "Part 10"], "numbers in numeric order")
        #expect(titles(ItemOrder(.title, ascending: false)) == ["Part 10", "Part 2", "part 1"])
        #expect(titles(ItemOrder(.dateAdded, ascending: true)) == ["Part 2", "part 1", "Part 10"])
        #expect(titles(ItemOrder(.dateAdded, ascending: false)) == ["Part 10", "part 1", "Part 2"])
        #expect(titles(ItemOrder(.length, ascending: true)) == ["Part 10", "part 1", "Part 2"])
        #expect(titles(ItemOrder(.length, ascending: false)) == ["Part 2", "part 1", "Part 10"])
        #expect(titles(ItemOrder(.lastPlayed, ascending: false)) == ["Part 2", "part 1", "Part 10"], "never played last")
        #expect(titles(ItemOrder(.lastPlayed, ascending: true)) == ["Part 10", "part 1", "Part 2"])
        // Ties keep one order, the newest first, whichever way the key goes.
        let same = [item("Same", daysAgo: 5), item("Same", daysAgo: 4)]
        #expect(ItemOrder(.title, ascending: true).sorted(same) == ItemOrder(.title, ascending: false).sorted(same))
        #expect(ItemOrder(.title, ascending: true).sorted(same).map(\.importedAt) == same.map(\.importedAt).sorted(by: >))
    }

    @Test func eachOrderIsSavedAndReadBackAndTheOldNamesStillRead() throws {
        #expect(ItemOrder.allCases.count == 8)
        for order in ItemOrder.allCases { #expect(ItemOrder(rawValue: order.rawValue) == order, "\(order.rawValue)") }
        // The names earlier versions saved.
        #expect(ItemOrder(rawValue: "title") == ItemOrder(.title, ascending: true))
        #expect(ItemOrder(rawValue: "oldestFirst") == ItemOrder(.dateAdded, ascending: true))
        #expect(ItemOrder(rawValue: "newestFirst") == ItemOrder(.dateAdded, ascending: false))
        #expect(ItemOrder(rawValue: "lastPlayed") == ItemOrder(.lastPlayed, ascending: false))
        #expect(ItemOrder(rawValue: "length-sideways") == nil && ItemOrder(rawValue: "size-ascending") == nil)
        #expect(ItemOrder(.length) == ItemOrder(.length, ascending: true))
        #expect(ItemOrder(.dateAdded) == .newestFirst && ItemOrder(.lastPlayed) == .lastPlayed)

        let defaults = try #require(UserDefaults(suiteName: "ListTests-" + UUID().uuidString))
        let scope = LibraryScope.folder(films.id)
        ItemOrder(.length, ascending: false).save(for: scope, in: defaults)
        #expect(ItemOrder.saved(for: scope, among: [films], in: defaults) == ItemOrder(.length, ascending: false))
        #expect(ItemOrder.saved(for: .unwatched, among: [films], in: defaults) == .newestFirst)
        ItemOrder.title.save(for: .recentlyPlayed, in: defaults)
        #expect(defaults.string(forKey: "listOrder.recentlyPlayed") == "title")
    }

    // MARK: Search and summary

    @Test func searchFindsTheArtistOrChannelToo() {
        let song = item("Blue", channel: "The Band")
        let film = item("The Band Plays On")
        let other = item("Green")
        let found = LibraryScope.all.items([song, film, other], folders: [], search: " band ", order: .title, now: now)
        #expect(found.map(\.title) == ["Blue", "The Band Plays On"])
    }

    @Test func aSummaryCountsSizeAndWatchedVideosWithACopyOnThisDevice() {
        let watched = item("Watched", in: films, watched: true, bytes: 100)
        let lost = item("Lost", in: films, watched: true, bytes: 1000)
        let fresh = item("Fresh", in: films, bytes: 10)
        let song = item("Song", in: music, watched: true, bytes: 1)
        let videos = [watched, lost, fresh, song]
        let summary = LibraryScope.folder(films.id).summary(videos, folders: [films, music], missing: [lost.id], now: now)
        #expect(summary.count == 3 && summary.bytes == 110)
        #expect(summary.watched == [watched.id, lost.id] && summary.watchedBytes == 100)
        #expect(summary.unwatched == 1)
        let all = LibraryScope.all.summary(videos, folders: [films, music], missing: [lost.id], now: now)
        #expect(all.count == 4 && all.bytes == 111 && all.watched == [watched.id, lost.id], "music is never watched")
    }
}
