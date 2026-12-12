import Foundation
import TriceCore

/// A change to the library that Undo takes back and Redo puts back again: on the Mac with Edit >
/// Undo (⌘Z) and Redo (⇧⌘Z), which name it; on iPhone and iPad with the banner that offers Undo for
/// about ten seconds.
///
/// A removal keeps the copies it took out (`VideoLibrary.removeKeepingCopies`) for as long as it
/// can be undone: ten minutes on the Mac, the banner's ten seconds on iPhone and iPad, and never
/// past quitting. Then the copies are deleted and the change leaves the undo history.
@MainActor
final class LibraryChange {
    enum Kind {
        case remove(RemovedItems, watched: Bool)
        /// Each item's folder before the move, and where they went.
        case move(before: [UUID: UUID?], to: UUID?)
        case editDetails(before: Video, after: Video)
        case setWatched(Set<UUID>, Bool, before: [PlayState])
        case deleteFolder(DeletedFolder, deletingItems: Bool)
        case editFolder(before: Folder, after: Folder)
        /// Subtitles added to a video: the video before and after.
        case subtitles(before: Video, after: Video)
        /// Items added to a playlist, taken out of it or moved in it: what it held before and after.
        case playlistItems(Playlist, PlaylistEdit, before: [UUID], after: [UUID])
        case createPlaylist(Playlist)
        case deletePlaylist(Playlist)
        case renamePlaylist(before: Playlist, after: Playlist)
    }

    /// What a change to a playlist's items did.
    enum PlaylistEdit { case add, remove, reorder }

    fileprivate(set) var kind: Kind
    /// What Edit > Undo and Redo say after their own word: "Remove “Midnight Hills”".
    let name: String
    /// What the Undo banner says: "Removed “Midnight Hills”."
    let message: String
    /// When the change stops being undoable.
    fileprivate var expiry: Task<Void, Never>?

    init(_ kind: Kind, name: String, message: String) {
        self.kind = kind
        self.name = name
        self.message = message
    }

    /// The copies the change keeps out of the library for Undo, if it took any out.
    var keptCopies: RemovedItems? {
        switch kind {
        case let .remove(removed, _): removed.isEmpty ? nil : removed
        case let .deleteFolder(deleted, _): deleted.removed.isEmpty ? nil : deleted.removed
        case .move, .editDetails, .setWatched, .editFolder, .subtitles, .playlistItems, .createPlaylist, .deletePlaylist,
             .renamePlaylist: nil
        }
    }
}

extension LibraryModel {
    #if os(macOS)
    /// How long a removal can be undone on the Mac. Its copies are kept that long.
    static let undoTime: Duration = .seconds(10 * 60)
    #else
    /// How long the Undo banner offers Undo on iPhone and iPad. A removal's copies are kept that long.
    static let undoTime: Duration = .seconds(10)
    #endif

    // MARK: Recording a change

    /// Records a change the person just made, under a name and a message made from it.
    func record(_ kind: LibraryChange.Kind) {
        let change = LibraryChange(kind, name: name(of: kind), message: message(about: kind))
        guard let undoManager else {
            // Nothing can take it back: what it kept aside goes now.
            Task { await endUndo(of: change) }
            return
        }
        // A window's undo manager groups what each event does. One that doesn't, such as the
        // banner's, gets a group for each change, so a change never merges with the one before.
        let groupsHere = !undoManager.groupsByEvent
        if groupsHere { undoManager.beginUndoGrouping() }
        register(change, undoing: true)
        undoManager.setActionName(change.name)
        if groupsHere { undoManager.endUndoGrouping() }
        changeIsUndoable(change)
    }

    /// Registers the step that takes `change` back (`undoing`) or puts it back. Each step registers
    /// the other while it runs, so Undo and Redo alternate as long as the change is in the history.
    /// The undo manager keeps its target weakly; the handler keeps the change.
    private func register(_ change: LibraryChange, undoing: Bool) {
        undoManager?.registerUndo(withTarget: change) { [weak self, change] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.register(change, undoing: !undoing)
                self.undoManager?.setActionName(change.name)
                self.run(change, undoing: undoing)
            }
        }
    }

    /// Runs an undo or a redo after the ones before it.
    private func run(_ change: LibraryChange, undoing: Bool) {
        let previous = lastChange
        lastChange = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if undoing { await self.undo(change) } else { await self.redo(change) }
        }
    }

    /// Starts the time the change can be undone in. On the Mac only a removal has one, as its copies
    /// wait; on iPhone and iPad the banner shows it, and a newer change ends the one before.
    private func changeIsUndoable(_ change: LibraryChange) {
        #if os(macOS)
        guard change.keptCopies != nil else { return }
        #else
        if let shown = undoBanner, shown !== change { Task { await endUndo(of: shown) } }
        undoBanner = change
        announce(change.message + " Undo is available for a few seconds.")
        #endif
        change.expiry?.cancel()
        if change.keptCopies != nil, !changesKeepingCopies.contains(where: { $0 === change }) {
            changesKeepingCopies.append(change)
        }
        change.expiry = Task { [weak self] in
            try? await Task.sleep(for: Self.undoTime)
            guard !Task.isCancelled else { return }
            await self?.endUndo(of: change)
        }
    }

    /// The change can no longer be undone: it leaves the history, the banner goes, and the copies
    /// it kept are deleted.
    func endUndo(of change: LibraryChange) async {
        change.expiry?.cancel()
        change.expiry = nil
        undoManager?.removeAllActions(withTarget: change)
        changesKeepingCopies.removeAll { $0 === change }
        if undoBanner === change { undoBanner = nil }
        if let kept = change.keptCopies { await openLibrary?.discard(kept) }
    }

    /// Ends every change still keeping copies, as quitting does.
    func endUndoForRemovals() async {
        for change in changesKeepingCopies { await endUndo(of: change) }
    }

    /// The banner's Undo: takes back the change it shows.
    func undoFromBanner() {
        guard let change = undoBanner, let undoManager, undoManager.canUndo else { return }
        undoBanner = nil
        undoManager.undo()
        // Only the banner could redo it.
        let undone = lastChange
        Task {
            await undone?.value
            await endUndo(of: change)
        }
    }

    /// Waits for the undos and redos asked for so far.
    func changesSettled() async { await lastChange?.value }

    // MARK: Undo and Redo

    private func undo(_ change: LibraryChange) async {
        guard let library = openLibrary else { return }
        do {
            switch change.kind {
            case let .remove(removed, _):
                change.expiry?.cancel()
                try await library.restore(removed)
                await refresh(checkingFiles: true)
            case let .move(before, _):
                try await library.place(before)
                await refresh()
            case let .editDetails(before, after):
                try await library.editDetails(before.id, title: before.title, channel: before.channel,
                                              folderID: folder(before.folderID)?.id)
                if before.subtitles != after.subtitles || before.shownSubtitle != after.shownSubtitle {
                    try await placeSubtitles(before.subtitles, shown: before.shownSubtitle, for: before.id)
                }
                await refresh()
            case let .setWatched(_, _, before):
                try await library.restore(before)
                showAsItIs(Set(before.map(\.id)))
                await refresh()
            case let .deleteFolder(deleted, _):
                change.expiry?.cancel()
                try await library.restore(deleted)
                await refresh(checkingFiles: true)
            case let .editFolder(before, _):
                _ = try await library.updateFolder(before.id, name: before.name, kind: before.kind)
                await refresh()
            case let .subtitles(before, _):
                try await placeSubtitles(before.subtitles, shown: before.shownSubtitle, for: before.id)
            case let .playlistItems(playlist, _, before, _):
                guard self.playlist(playlist.id) != nil else { return }
                try await placePlaylistItems(playlist.id, before)
            case let .createPlaylist(playlist):
                guard self.playlist(playlist.id) != nil else { return }
                try await library.deletePlaylist(playlist.id)
                await refresh()
            case let .deletePlaylist(playlist):
                try await library.restorePlaylist(playlist)
                await refresh()
            case let .renamePlaylist(before, _):
                guard self.playlist(before.id) != nil else { return }
                try await library.renamePlaylist(before.id, to: before.name)
                await refresh()
            }
        } catch {
            problem = "“\(change.name)” could not be undone. \(error.localizedDescription)"
        }
    }

    private func redo(_ change: LibraryChange) async {
        guard let library = openLibrary else { return }
        let listed = Set(videos.map(\.id))
        do {
            switch change.kind {
            case let .remove(removed, watched):
                let present = removed.ids.intersection(listed)
                guard !present.isEmpty else { return }
                change.kind = .remove(try await library.removeKeepingCopies(present), watched: watched)
                if let nowPlaying, present.contains(nowPlaying) { stop() }
                await refresh(checkingFiles: true)
                changeIsUndoable(change)
            case let .move(before, folder):
                try await library.place(before.mapValues { _ in folder })
                await refresh()
            case let .editDetails(before, after):
                try await library.editDetails(after.id, title: after.title, channel: after.channel,
                                              folderID: self.folder(after.folderID)?.id)
                if before.subtitles != after.subtitles || before.shownSubtitle != after.shownSubtitle {
                    try await placeSubtitles(after.subtitles, shown: after.shownSubtitle, for: after.id)
                }
                await refresh()
            case let .setWatched(ids, watched, _):
                let present = ids.intersection(listed)
                guard !present.isEmpty else { return }
                change.kind = .setWatched(ids, watched, before: try await library.setWatched(present, watched))
                showAsItIs(present)
                await refresh()
            case let .deleteFolder(deleted, deletingItems):
                guard self.folder(deleted.folder.id) != nil else { return }
                let again = try await library.deleteFolderKeepingCopies(deleted.folder.id, deletingItems: deletingItems)
                change.kind = .deleteFolder(again, deletingItems: deletingItems)
                if let nowPlaying, again.removed.ids.contains(nowPlaying) { stop() }
                await refresh(checkingFiles: true)
                changeIsUndoable(change)
            case let .editFolder(_, after):
                _ = try await library.updateFolder(after.id, name: after.name, kind: after.kind)
                await refresh()
            case let .subtitles(_, after):
                guard listed.contains(after.id) else { return }
                try await placeSubtitles(after.subtitles, shown: after.shownSubtitle, for: after.id)
            case let .playlistItems(playlist, _, _, after):
                guard self.playlist(playlist.id) != nil else { return }
                try await placePlaylistItems(playlist.id, after)
            case let .createPlaylist(playlist):
                try await library.restorePlaylist(playlist)
                await refresh()
            case let .deletePlaylist(playlist):
                guard self.playlist(playlist.id) != nil else { return }
                try await library.deletePlaylist(playlist.id)
                await refresh()
            case let .renamePlaylist(_, after):
                guard self.playlist(after.id) != nil else { return }
                try await library.renamePlaylist(after.id, to: after.name)
                await refresh()
            }
        } catch {
            problem = "“\(change.name)” could not be redone. \(error.localizedDescription)"
        }
    }

    // MARK: Names

    /// What Edit > Undo names the change after "Undo".
    private func name(of kind: LibraryChange.Kind) -> String {
        switch kind {
        case let .remove(removed, watched):
            watched ? "Remove Watched Videos"
                : removed.videos.count == 1 ? "Remove “\(removed.videos[0].title)”" : "Remove \(removed.videos.count) Items"
        case let .move(_, folder):
            "Move to " + destinationName(folder)
        case let .editDetails(before, after):
            after.channel == before.channel && after.folderID == before.folderID && after.subtitles == before.subtitles
                ? "Rename" : "Info Changes"
        case let .subtitles(before, after):
            after.subtitles.count - before.subtitles.count == 1 ? "Add Subtitles" : "Add \(after.subtitles.count - before.subtitles.count) Subtitles"
        case let .setWatched(_, watched, _):
            watched ? "Mark as Watched" : "Mark as Unwatched"
        case let .deleteFolder(deleted, _):
            "Delete Folder “\(deleted.folder.name)”"
        case let .editFolder(before, after):
            before.kind == after.kind ? "Rename Folder" : "Edit Folder"
        case let .playlistItems(playlist, edit, _, _):
            switch edit {
            case .add: "Add to Playlist “\(playlist.name)”"
            case .remove: "Remove from Playlist “\(playlist.name)”"
            case .reorder: "Reorder Playlist “\(playlist.name)”"
            }
        case let .createPlaylist(playlist):
            "New Playlist “\(playlist.name)”"
        case let .deletePlaylist(playlist):
            "Delete Playlist “\(playlist.name)”"
        case .renamePlaylist:
            "Rename Playlist"
        }
    }

    /// What the Undo banner says.
    private func message(about kind: LibraryChange.Kind) -> String {
        switch kind {
        case let .remove(removed, watched):
            removed.videos.count == 1 ? "Removed “\(removed.videos[0].title)”."
                : "Removed \(removed.videos.count) \(watched ? "watched videos" : "items")."
        case let .move(before, folder):
            (before.count == 1 ? "Moved to " : "Moved \(before.count) items to ") + destinationName(folder) + "."
        case let .editDetails(_, after):
            "Saved “\(after.title)”."
        case let .setWatched(ids, watched, _):
            (ids.count == 1 ? "Marked as " : "Marked \(ids.count) videos as ") + (watched ? "watched." : "unwatched.")
        case let .deleteFolder(deleted, _):
            "Deleted the folder “\(deleted.folder.name)”."
        case let .editFolder(_, after):
            "Saved the folder “\(after.name)”."
        case let .subtitles(_, after):
            "Added subtitles to “\(after.title)”."
        case let .playlistItems(playlist, edit, before, after):
            switch edit {
            case .add:
                after.count - before.count == 1 ? "Added to “\(playlist.name)”."
                    : "Added \(after.count - before.count) items to “\(playlist.name)”."
            case .remove:
                before.count - after.count == 1 ? "Removed from “\(playlist.name)”."
                    : "Removed \(before.count - after.count) items from “\(playlist.name)”."
            case .reorder:
                "Reordered “\(playlist.name)”."
            }
        case let .createPlaylist(playlist):
            "Made the playlist “\(playlist.name)”."
        case let .deletePlaylist(playlist):
            "Deleted the playlist “\(playlist.name)”."
        case let .renamePlaylist(_, after):
            "Renamed the playlist “\(after.name)”."
        }
    }

    private func destinationName(_ folderID: UUID?) -> String {
        folder(folderID).map { "“\($0.name)”" } ?? "Unfiled"
    }
}
