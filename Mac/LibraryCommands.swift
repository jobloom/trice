import SwiftUI
import TriceCore

/// What the Trice window offers the menu bar. The window publishes it with `focusedSceneValue`;
/// each action is nil while it is unavailable, for example while a sheet or dialog is open.
struct LibraryActions {
    var importFiles: (() -> Void)?
    var downloadFromYouTube: (() -> Void)?
    var newFolder: (() -> Void)?
    var newPlaylist: (() -> Void)?
    var find: (() -> Void)?
    /// Plays the first selected item.
    var playSelected: (() -> Void)?
    /// Play Next and Add to Queue for the selected items; nil while no queue takes them.
    var playNextSelected: (() -> Void)?
    var addSelectedToQueue: (() -> Void)?
    /// Get Info on the selected item.
    var infoSelected: (() -> Void)?
    var renameSelected: (() -> Void)?
    /// Add Subtitles… for the selected video, or the one playing.
    var addSubtitles: (() -> Void)?
    var reimportSelected: (() -> Void)?
    var removeSelected: (() -> Void)?
    /// Mark as Watched and Mark as Unwatched on the selected videos; each nil while no selected
    /// video can be marked so.
    var markSelectedWatched: (() -> Void)?
    var markSelectedUnwatched: (() -> Void)?
    /// Asks to remove the watched videos of the list on screen.
    var removeWatched: (() -> Void)?
    /// Moves the selected items into a folder, or with nil to Unfiled.
    var moveSelected: ((UUID?) -> Void)?
    var moveSelectedToNewFolder: (() -> Void)?
    /// Adds the selected items to a playlist, or to a new one.
    var addSelectedToPlaylist: ((UUID) -> Void)?
    var addSelectedToNewPlaylist: (() -> Void)?
    /// Takes the selected items out of the playlist on screen: ⌘⌫ there, in place of removing them
    /// from the library, as in Music.
    var removeSelectedFromPlaylist: (() -> Void)?
    /// Moves the selected items up or down one place in the playlist on screen; each nil while none
    /// can move that way.
    var moveSelectedUp: (() -> Void)?
    var moveSelectedDown: (() -> Void)?
    /// Send to iPhone or iPad… (AirDrop) and Export… for the selected items (SendToDevice.swift); nil
    /// while none of them has its copy on this Mac.
    var sendSelected: (() -> Void)?
    var exportSelected: (() -> Void)?
    /// The selected items, in the list's order, for Add to Playlist.
    var selectionItems: [UUID] = []
    var playlists: [Playlist] = []
    /// The folder every selected item is in, `.some(nil)` for Unfiled, or nil when they differ.
    var selectionFolder: UUID?? = nil
    var folders: [Folder] = []
    /// The order of the list on screen; nil for a playlist, which keeps its own.
    var order: Binding<ItemOrder>?
    /// The list on screen as rows or as a grid.
    var layout: Binding<ListLayout>?
}

private struct LibraryActionsKey: FocusedValueKey {
    typealias Value = LibraryActions
}

extension FocusedValues {
    var libraryActions: LibraryActions? {
        get { self[LibraryActionsKey.self] }
        set { self[LibraryActionsKey.self] = newValue }
    }
}

extension Shortcut {
    /// The shortcut as a SwiftUI menu item takes it.
    var keyboardShortcut: KeyboardShortcut {
        var modifiers: EventModifiers = []
        if press.modifiers.contains(.command) { modifiers.insert(.command) }
        if press.modifiers.contains(.option) { modifiers.insert(.option) }
        if press.modifiers.contains(.control) { modifiers.insert(.control) }
        if press.modifiers.contains(.shift) { modifiers.insert(.shift) }
        return KeyboardShortcut(KeyEquivalent(press.menuCharacter), modifiers: modifiers)
    }
}

/// The menu bar next to the standard App, Edit, View, Window and Help menus: File has New Playlist,
/// New Folder, Import… and Download from YouTube…, Edit has Undo and Redo (the library's changes are
/// in them) and Find…, View has as List, as Grid, Sort By and Show Playing Next, an Item menu acts on
/// the selected items and a Controls menu, like Music's, on the one that is playing; Window has Trice
/// (⌘0), which brings the library window back, and Mini Player (⇧⌘M), which opens or closes the
/// mini player. Every shortcut is in `Shortcuts`; `TextEditingKeys`
/// keeps those that are also text-editing keys with a text field that is being edited, and gives the
/// others to these menus wherever the focus is.
struct LibraryCommands: Commands {
    @ObservedObject var model: LibraryModel
    let state: LibraryWindowState
    @FocusedValue(\.libraryActions) private var actions
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item(Shortcuts.newPlaylist, actions?.newPlaylist)
            item(Shortcuts.newFolder, actions?.newFolder)
            Divider()
            item(Shortcuts.importFiles, actions?.importFiles)
            item(Shortcuts.download, actions?.downloadFromYouTube)
        }
        CommandGroup(after: .textEditing) {
            item(Shortcuts.find, actions?.find)
        }
        SidebarCommands()
        CommandGroup(after: .sidebar) {
            layoutItem(.list, Shortcuts.asList)
            layoutItem(.grid, Shortcuts.asGrid)
            Divider()
            Menu("Sort By") {
                SortChoices(order: actions?.order ?? .constant(.newestFirst), showsHeadings: false)
            }
            .disabled(actions?.order == nil)
            Divider()
            Button(model.showsQueue ? "Hide Playing Next" : Shortcuts.playingNext.title) { model.showsQueue.toggle() }
                .keyboardShortcut(Shortcuts.playingNext.keyboardShortcut)
                .disabled(model.nowPlaying == nil)
        }
        CommandMenu("Item") {
            item(Shortcuts.play, actions?.playSelected)
            Button("Play Next") { actions?.playNextSelected?() }
                .disabled(actions?.playNextSelected == nil)
            Button("Add to Queue") { actions?.addSelectedToQueue?() }
                .disabled(actions?.addSelectedToQueue == nil)
            Divider()
            item(Shortcuts.info, actions?.infoSelected)
            item(Shortcuts.rename, actions?.renameSelected)
            Button("Add Subtitles…") { actions?.addSubtitles?() }
                .disabled(actions?.addSubtitles == nil)
            Button("Re-import…") { actions?.reimportSelected?() }
                .disabled(actions?.reimportSelected == nil)
            Menu("Move to") {
                MoveMenuItems(folders: actions?.folders ?? [], current: actions?.selectionFolder ?? nil,
                              move: { actions?.moveSelected?($0) }, newFolder: { actions?.moveSelectedToNewFolder?() })
            }
            .disabled(actions?.moveSelected == nil)
            Menu("Add to Playlist") {
                AddToPlaylistMenuItems(playlists: actions?.playlists ?? [], items: actions?.selectionItems ?? [],
                                       add: { actions?.addSelectedToPlaylist?($0) },
                                       newPlaylist: { actions?.addSelectedToNewPlaylist?() })
            }
            .disabled(actions?.addSelectedToPlaylist == nil)
            if actions?.removeSelectedFromPlaylist != nil {
                Button("Move Up") { actions?.moveSelectedUp?() }
                    .disabled(actions?.moveSelectedUp == nil)
                Button("Move Down") { actions?.moveSelectedDown?() }
                    .disabled(actions?.moveSelectedDown == nil)
            }
            Divider()
            Button("Mark as Watched") { actions?.markSelectedWatched?() }
                .disabled(actions?.markSelectedWatched == nil)
            Button("Mark as Unwatched") { actions?.markSelectedUnwatched?() }
                .disabled(actions?.markSelectedUnwatched == nil)
            Divider()
            Button("Send to iPhone or iPad…") { actions?.sendSelected?() }
                .disabled(actions?.sendSelected == nil)
            Button("Export…") { actions?.exportSelected?() }
                .disabled(actions?.exportSelected == nil)
            Divider()
            if let removeFromPlaylist = actions?.removeSelectedFromPlaylist {
                // In a playlist ⌘⌫ takes items out of it, as Delete does in Music; Undo puts them back.
                Button("Remove from Playlist", action: removeFromPlaylist)
                    .keyboardShortcut(Shortcuts.remove.keyboardShortcut)
                Button("Remove from Library…") { actions?.removeSelected?() }
                    .disabled(actions?.removeSelected == nil)
            } else {
                item(Shortcuts.remove, actions?.removeSelected)
            }
            Button("Remove Watched Videos…") { actions?.removeWatched?() }
                .disabled(actions?.removeWatched == nil)
        }
        CommandMenu("Controls") {
            PlaybackControls(model: model, playback: model.playback, state: state, playSelected: actions?.playSelected,
                             goToCurrent: goToCurrent, escape: escape)
        }
        CommandGroup(before: .windowList) {
            // Brings the window back after it was closed; Trice keeps running without it.
            Button(Shortcuts.showLibrary.title) { openWindow(id: "library") }
                .keyboardShortcut(Shortcuts.showLibrary.keyboardShortcut)
            Button(Shortcuts.miniPlayer.title) {
                if state.isMiniPlayerOpen { dismissWindow(id: "mini") } else { openWindow(id: "mini") }
            }
            .keyboardShortcut(Shortcuts.miniPlayer.keyboardShortcut)
            Divider()
        }
        // There is no help book; the Help menu keeps its search field.
        CommandGroup(replacing: .help) {}
    }

    private func item(_ shortcut: Shortcut, _ action: (() -> Void)?) -> some View {
        Button(shortcut.title) { action?() }
            .keyboardShortcut(shortcut.keyboardShortcut)
            .disabled(action == nil)
    }

    /// View > as List or as Grid, checked while the list on screen shows so.
    private func layoutItem(_ layout: ListLayout, _ shortcut: Shortcut) -> some View {
        Toggle(shortcut.title, isOn: Binding(get: { actions?.layout?.wrappedValue == layout },
                                             set: { if $0 { actions?.layout?.wrappedValue = layout } }))
            .keyboardShortcut(shortcut.keyboardShortcut)
            .disabled(actions?.layout == nil)
    }

    /// Shows the item playing in its list, and selects it.
    private func goToCurrent() {
        guard let id = model.nowPlaying else { return }
        openWindow(id: "library")
        state.scope = model.queue?.scope ?? .all
        state.search = ""
        // After the list has changed to that scope.
        Task { @MainActor in
            state.selection = [id]
            state.reveal = id
        }
    }

    /// Esc: stops Up Next's countdown, or leaves full screen.
    private func escape() {
        if model.upNext?.startsAt != nil {
            model.cancelUpNext()
        } else if let window = NSApp.windows.first(where: { $0.identifier == LibraryWindowState.windowIdentifier }),
                  window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }
}

/// The Controls menu: Play or Pause, Stop, Previous and Next, the skips, Shuffle and Repeat, "Play
/// Next Automatically", the speed, the volume and Even Loudness, the sleep timer and Stop After
/// Current Item, Resume Music or Resume Video, Go to Current Item and Esc. Each is disabled while
/// nothing is in the player, except Play, which then plays the selected item.
private struct PlaybackControls: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var playback: Playback
    let state: LibraryWindowState
    let playSelected: (() -> Void)?
    let goToCurrent: () -> Void
    let escape: () -> Void

    private var isLoaded: Bool { playback.videoID != nil }

    var body: some View {
        Button(playback.isPlaying ? "Pause" : "Play") { model.togglePlayback(orPlay: playSelected) }
            .keyboardShortcut(Shortcuts.playPause.keyboardShortcut)
            .disabled(!isLoaded && playSelected == nil)
        control(Shortcuts.stop) { model.stop() }
        Divider()
        control(Shortcuts.previous) { model.previous() }
        control(Shortcuts.next) { model.next() }
            .disabled(!model.canGoNext)
        // Titled with Settings' skip interval: "Skip Back 10 Seconds".
        control(Shortcuts.skipBack, title: Shortcuts.skipBackTitle(seconds: model.skipInterval)) { model.skipBack() }
        control(Shortcuts.skipForward, title: Shortcuts.skipForwardTitle(seconds: model.skipInterval)) {
            model.skipForward()
        }
        Divider()
        Toggle("Shuffle", isOn: Binding(get: { model.playbackSettings.shuffle }, set: { model.setShuffle($0) }))
            .disabled(!isLoaded)
        Button("Repeat: \(model.playbackSettings.repeatMode.title)") { model.cycleRepeat() }
            .keyboardShortcut(Shortcuts.repeatMode.keyboardShortcut)
            .disabled(!isLoaded)
        Toggle("Play Next Automatically", isOn: Binding(get: { model.playbackSettings.playsNextAutomatically },
                                                         set: { model.setPlaysNextAutomatically($0) }))
            .disabled(!isLoaded)
        Divider()
        control(Shortcuts.faster) { model.setSpeed(playback.speed + 0.25) }
            .disabled(!isLoaded || playback.speed >= 2)
        control(Shortcuts.slower) { model.setSpeed(playback.speed - 0.25) }
            .disabled(!isLoaded || playback.speed <= 0.5)
        Button("Normal Speed") { model.setSpeed(1) }
            .disabled(!isLoaded || playback.speed == 1)
        Divider()
        control(Shortcuts.volumeUp) { model.changeVolume(by: 0.1) }
            .disabled(!isLoaded || (model.volume >= 1 && !model.isMuted))
        control(Shortcuts.volumeDown) { model.changeVolume(by: -0.1) }
            .disabled(!isLoaded || model.volume <= 0)
        Button(model.isMuted ? "Unmute" : Shortcuts.mute.title) { model.toggleMute() }
            .keyboardShortcut(Shortcuts.mute.keyboardShortcut)
            .disabled(!isLoaded)
        Toggle("Even Loudness", isOn: Binding(get: { model.evenLoudness }, set: { model.setEvenLoudness($0) }))
        Divider()
        Menu(model.sleepTimerDescription.map { "Sleep Timer: \($0)" } ?? "Sleep Timer") {
            SleepTimerChoices(model: model)
        }
        Toggle("Stop After Current Item", isOn: Binding(get: { model.sleepTimer == .endOfItem },
                                                        set: { model.setStopsAfterCurrentItem($0) }))
            .disabled(model.nowPlaying == nil)
        Divider()
        Button(model.setAsideVideo.map { "\(model.resumeTitle): \($0.title)" } ?? "Resume Music") { model.resumeSetAside() }
            .disabled(model.setAside == nil)
        control(Shortcuts.goToCurrent, goToCurrent)
            .disabled(model.nowPlaying == nil)
        Button(model.upNext?.startsAt != nil ? "Cancel Up Next" : Shortcuts.escape.title, action: escape)
            .keyboardShortcut(Shortcuts.escape.keyboardShortcut)
            .disabled(model.upNext?.startsAt == nil && !state.isFullScreen)
    }

    /// A command on the item in the player, disabled while there is none.
    private func control(_ shortcut: Shortcut, title: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(title ?? shortcut.title, action: action)
            .keyboardShortcut(shortcut.keyboardShortcut)
            .disabled(!isLoaded)
    }
}
