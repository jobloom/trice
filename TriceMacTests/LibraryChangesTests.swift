import AVFoundation
import Foundation
import Testing
import TriceCore
@testable import Trice

/// The library's changes in the app: Undo and Redo for removing, moving, the Info sheet, Mark as
/// Watched and deleting a folder; progress saved while playing without rewriting the catalog or
/// reordering the lists; watched videos; and each list's order. The rules themselves are tested in
/// TriceCore.
@MainActor
@Suite(.serialized)
final class LibraryChangesTests {
    private let root: URL
    private var directory: URL { root.appendingPathComponent("Library") }
    private var catalog: URL { directory.appendingPathComponent("library.json") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    // MARK: Undo

    @Test func undoBringsARemovedItemBackWithItsCopyUntilItsTimeIsUp() async throws {
        let (model, undo, videos) = try await library(titles: ["One", "Two"])
        let one = try #require(videos.first { $0.title == "One" })
        let copy = try #require(model.localURL(for: one))
        let before = try Data(contentsOf: copy)
        try await model.saveProgress(one, seconds: 1)

        await model.remove([one.id])
        #expect(!model.videos.contains { $0.id == one.id })
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        try await nextTurn()
        #expect(undo.canUndo && undo.undoActionName == "Remove “One”", "Edit > Undo Remove “One”")

        undo.undo()
        await model.changesSettled()
        let back = try #require(model.videos.first { $0.id == one.id })
        #expect(back.position == 1 && back.title == "One", "as it was")
        #expect(try Data(contentsOf: copy) == before)
        #expect(model.missing.isEmpty)
        #expect(undo.canRedo && undo.redoActionName == "Remove “One”")

        undo.redo()
        await model.changesSettled()
        #expect(!model.videos.contains { $0.id == one.id })
        try await nextTurn()
        #expect(undo.canUndo)

        // Once Undo is over, the copy is deleted and the change leaves the history.
        await model.endUndoForRemovals()
        #expect(!undo.canUndo)
        let media = copy.deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: media.path).count == 1, "only Two's copy is left")
    }

    @Test func undoMovesEachItemBackToItsOwnFolder() async throws {
        let (model, undo, videos) = try await library(titles: ["One", "Two"])
        let films = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        let songs = try #require(try? await model.createFolder(named: "Songs", kind: .music).get())
        let one = try #require(videos.first { $0.title == "One" }).id
        let two = try #require(videos.first { $0.title == "Two" }).id
        await model.move([one], to: films.id)
        try await nextTurn()
        await model.move([one, two], to: songs.id)
        try await nextTurn()
        #expect(undo.undoActionName == "Move to “Songs”")

        undo.undo()
        await model.changesSettled()
        #expect(model.videos.first { $0.id == one }?.folderID == films.id)
        #expect(model.videos.first { $0.id == two }?.folderID == nil)
        try await nextTurn()
        undo.undo()
        await model.changesSettled()
        #expect(model.videos.allSatisfy { $0.folderID == nil })
    }

    @Test func theInfoSheetsChangesAndMarkAsWatchedAreUndone() async throws {
        let (model, undo, videos) = try await library(titles: ["One"])
        let one = try #require(videos.first)
        let songs = try #require(try? await model.createFolder(named: "Songs", kind: .music).get())

        #expect(await model.editDetails(of: one, title: "A song", artist: "An artist", folderID: songs.id) == nil)
        let edited = try #require(model.videos.first)
        #expect(edited.title == "A song" && edited.channel == "An artist" && edited.folderID == songs.id)
        #expect(model.items(in: .all, search: "artist").map(\.id) == [one.id], "search finds the artist")
        try await nextTurn()
        #expect(undo.undoActionName == "Info Changes")
        undo.undo()
        await model.changesSettled()
        #expect(model.videos.first?.title == "One" && model.videos.first?.channel == nil && model.videos.first?.folderID == nil)
        #expect(await model.editDetails(of: one, title: "  ", artist: "", folderID: nil) != nil, "a title is needed")

        try await model.saveProgress(one, seconds: 1)
        try await nextTurn()
        await model.setWatched([one.id], true)
        #expect(model.videos.first?.isWatched == true && model.videos.first?.position == 0)
        #expect(model.showsWatched(try #require(model.videos.first)))
        try await nextTurn()
        #expect(undo.undoActionName == "Mark as Watched")
        undo.undo()
        await model.changesSettled()
        #expect(model.videos.first?.isWatched == false && model.videos.first?.position == 1, "where it was left")
    }

    @Test func aDeletedFolderComesBackWithItsItems() async throws {
        let (model, undo, videos) = try await library(titles: ["One", "Two"])
        let films = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        await model.move(Set(videos.map(\.id)), to: films.id)
        try await nextTurn()
        await model.deleteFolder(films, deletingItems: true)
        #expect(model.videos.isEmpty && model.folders.isEmpty)
        try await nextTurn()
        #expect(undo.undoActionName == "Delete Folder “Films”")
        undo.undo()
        await model.changesSettled()
        #expect(model.folders.map(\.id) == [films.id])
        #expect(model.videos.count == 2 && model.videos.allSatisfy { $0.folderID == films.id })
        #expect(model.missing.isEmpty, "their copies are back")
    }

    // MARK: Watched and storage

    @Test func removeWatchedTakesOnlyTheListsWatchedVideos() async throws {
        let (model, undo, videos) = try await library(titles: ["One", "Two", "Three"])
        let films = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        let one = try #require(videos.first { $0.title == "One" }).id
        let two = try #require(videos.first { $0.title == "Two" }).id
        let three = try #require(videos.first { $0.title == "Three" }).id
        await model.move([one, two], to: films.id)
        await model.setWatched([one, three], true)
        let summary = model.summary(of: .folder(films.id))
        #expect(summary.count == 2 && summary.watched == [one] && summary.unwatched == 1)
        #expect(model.unwatchedBadge(of: .folder(films.id)) == 1)

        await model.removeWatched(in: .folder(films.id))
        #expect(Set(model.videos.map(\.id)) == [two, three], "Three is watched, but in another list")
        try await nextTurn()
        #expect(undo.undoActionName == "Remove Watched Videos")
        undo.undo()
        await model.changesSettled()
        #expect(model.videos.count == 3)
    }

    // MARK: Progress while playing

    /// A save every few seconds of playback changes the one item in memory: the catalog isn't
    /// rewritten until a checkpoint or the 30-second write.
    @Test func progressWhilePlayingStaysInMemoryUntilACheckpoint() async throws {
        let (model, _, videos) = try await library(titles: ["One"])
        let one = try #require(videos.first)
        let written = try Data(contentsOf: catalog)
        await model.queueSave(id: one.id, seconds: 1.2, checkpoint: false).value
        #expect(model.videos.first?.position == 1.2, "the list shows it")
        #expect(try Data(contentsOf: catalog) == written, "the catalog isn't rewritten")
        await model.queueSave(id: one.id, seconds: 1.4, checkpoint: true).value
        #expect(try Data(contentsOf: catalog) != written)
        let reopened = LibraryModel(directory: directory)
        await reopened.load()
        #expect(reopened.videos.first?.position == 1.4)
    }

    /// While a video plays, the lists keep their rows: the video doesn't jump to the top of Continue
    /// Watching, or leave it when it is watched, until it is paused.
    @Test func rowsDontReorderWhileSomethingPlays() async throws {
        let (model, _, videos) = try await library(titles: ["One", "Two", "Three"], seconds: 8)
        for (offset, title) in ["Three", "Two", "One"].enumerated() {
            let video = try #require(videos.first { $0.title == title })
            try await model.saveProgress(video, seconds: Double(offset + 1))
            try await Task.sleep(for: .milliseconds(20))
        }
        let order = model.items(in: .continueWatching).map(\.title)
        #expect(order == ["One", "Two", "Three"], "the last played first")
        let three = try #require(videos.first { $0.title == "Three" })

        model.play(three.id, in: .continueWatching, visible: model.items(in: .continueWatching))
        try await until("it plays") { model.playback.isReady && model.playback.isPlaying }
        await model.queueSave(id: three.id, seconds: 4, checkpoint: false).value
        #expect(model.items(in: .continueWatching).map(\.title) == order, "no row moved")
        // Played past 95%, it is watched, and still listed where it was.
        await model.queueSave(id: three.id, seconds: 7.8, checkpoint: false).value
        #expect(model.videos.first { $0.id == three.id }?.isWatched == true)
        #expect(model.items(in: .continueWatching).map(\.title) == order)
        #expect(model.count(in: .continueWatching) == 3)

        model.pause()
        #expect(model.items(in: .continueWatching).map(\.title) == ["One", "Two"], "paused, the list settles")
        model.stop()
    }

    // MARK: Order

    @Test func eachListKeepsItsOwnOrderAndPlayingFollowsIt() async throws {
        let (model, _, videos) = try await library(titles: ["B", "A", "C"])
        let films = try #require(try? await model.createFolder(named: "Films", kind: .video).get())
        await model.move(Set(videos.map(\.id)), to: films.id)
        let scope = LibraryScope.folder(films.id)
        #expect(model.items(in: scope).map(\.title) == ["A", "B", "C"], "a Video folder by title")
        model.setOrder(ItemOrder(.title, ascending: false), for: scope)
        #expect(model.items(in: scope).map(\.title) == ["C", "B", "A"])
        #expect(model.items(in: .all).map(\.title) == ["C", "A", "B"], "All keeps its own: the newest first")
        let reopened = LibraryModel(directory: directory)
        await reopened.load()
        #expect(reopened.order(for: scope) == ItemOrder(.title, ascending: false))

        let first = try #require(model.items(in: scope).first)
        model.play(first.id, in: scope, visible: model.items(in: scope))
        #expect(model.queue?.items == model.items(in: scope).map(\.id), "Next follows the order on screen")
        model.stop()
    }

    // MARK: Helpers

    /// A library of two-second movies with `titles`, imported in that order, and an undo manager
    /// such as the window's.
    private func library(titles: [String], seconds: Double = 2) async throws -> (LibraryModel, UndoManager, [Video]) {
        var files: [URL] = []
        for title in titles {
            let file = root.appendingPathComponent(title + ".mp4")
            try await makeTestMovie(at: file, seconds: seconds)
            files.append(file)
        }
        let model = LibraryModel(directory: directory)
        // A window groups what each event does; the tests have no events, so each change is a group.
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        // Each list's order is kept apart from the app's own.
        for scope in LibraryScope.lists { model.preferences.removeObject(forKey: "listOrder." + scope.key) }
        await model.load()
        for file in files {
            await model.importFiles([file])
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.problem == nil && model.backgroundProblem == nil)
        try await nextTurn()
        undo.removeAllActions()
        return (model, undo, model.videos)
    }

    /// Lets the run loop end the undo group of what was just done, as a pass of the event loop does.
    private func nextTurn() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    private func until(_ what: Comment, within seconds: Double = 8, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            try #require(Date() < deadline, what)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
