import SwiftUI
import TriceCore

/// What the Trice window offers the menu bar. The window publishes it with `focusedSceneValue`;
/// each action is nil while it is unavailable, for example while a sheet or dialog is open.
struct LibraryActions {
    var importFiles: (() -> Void)?
    var downloadFromYouTube: (() -> Void)?
    var newFolder: (() -> Void)?
    var find: (() -> Void)?
    /// Plays the first selected item.
    var playSelected: (() -> Void)?
    var renameSelected: (() -> Void)?
    var reimportSelected: (() -> Void)?
    var removeSelected: (() -> Void)?
    /// Moves the selected items into a folder, or with nil to Unfiled.
    var moveSelected: ((UUID?) -> Void)?
    var moveSelectedToNewFolder: (() -> Void)?
    /// The folder every selected item is in, `.some(nil)` for Unfiled, or nil when they differ.
    var selectionFolder: UUID?? = nil
    var folders: [Folder] = []
    /// The order of the list on screen.
    var order: Binding<ItemOrder>?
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

/// The menu bar next to the standard App, Edit, View, Window and Help menus: File has New Folder,
/// Import Videos… and Download from YouTube…, Edit has Find…, View has Sort By, a Video menu acts
/// on the selected items and a Controls menu on the one that is playing. Every shortcut is in
/// `Shortcuts`; `TextEditingKeys` keeps those that are also text-editing keys with a text field
/// that is being edited, and gives the others to these menus wherever the focus is.
struct LibraryCommands: Commands {
    @ObservedObject var model: LibraryModel
    @FocusedValue(\.libraryActions) private var actions
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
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
            Picker("Sort By", selection: actions?.order ?? .constant(.newestFirst)) {
                ForEach(ItemOrder.allCases, id: \.self) { order in Text(order.title).tag(order) }
            }
            .disabled(actions?.order == nil)
        }
        CommandMenu("Video") {
            item(Shortcuts.play, actions?.playSelected)
            Divider()
            item(Shortcuts.rename, actions?.renameSelected)
            Button("Re-import…") { actions?.reimportSelected?() }
                .disabled(actions?.reimportSelected == nil)
            Menu("Move to") {
                MoveMenuItems(folders: actions?.folders ?? [], current: actions?.selectionFolder ?? nil,
                              move: { actions?.moveSelected?($0) }, newFolder: { actions?.moveSelectedToNewFolder?() })
            }
            .disabled(actions?.moveSelected == nil)
            Divider()
            item(Shortcuts.remove, actions?.removeSelected)
        }
        CommandMenu("Controls") {
            if let playback = model.playback {
                PlaybackControls(model: model, playback: playback)
            } else {
                Button("Play") { actions?.playSelected?() }
                    .keyboardShortcut(Shortcuts.playPause.keyboardShortcut)
                    .disabled(actions?.playSelected == nil)
                Group {
                    Button(Shortcuts.stop.title) {}.keyboardShortcut(Shortcuts.stop.keyboardShortcut)
                    Divider()
                    Button(Shortcuts.skipBack.title) {}.keyboardShortcut(Shortcuts.skipBack.keyboardShortcut)
                    Button(Shortcuts.skipForward.title) {}.keyboardShortcut(Shortcuts.skipForward.keyboardShortcut)
                    Divider()
                    Button(Shortcuts.volumeUp.title) {}.keyboardShortcut(Shortcuts.volumeUp.keyboardShortcut)
                    Button(Shortcuts.volumeDown.title) {}.keyboardShortcut(Shortcuts.volumeDown.keyboardShortcut)
                    Button(Shortcuts.mute.title) {}.keyboardShortcut(Shortcuts.mute.keyboardShortcut)
                }
                .disabled(true)
            }
        }
        // Brings the window back after it was closed; Trice keeps running without it.
        CommandGroup(before: .windowList) {
            Button(Shortcuts.showLibrary.title) { openWindow(id: "library") }
                .keyboardShortcut(Shortcuts.showLibrary.keyboardShortcut)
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
}

/// The Controls menu while an item is in the player.
private struct PlaybackControls: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var playback: Playback

    var body: some View {
        Button(playback.isPlaying ? "Pause" : "Play") { playback.togglePlayback() }
            .keyboardShortcut(Shortcuts.playPause.keyboardShortcut)
        Button(Shortcuts.stop.title) { model.stop() }
            .keyboardShortcut(Shortcuts.stop.keyboardShortcut)
        Divider()
        Button(Shortcuts.skipBack.title) { playback.skip(-10) }
            .keyboardShortcut(Shortcuts.skipBack.keyboardShortcut)
        Button(Shortcuts.skipForward.title) { playback.skip(10) }
            .keyboardShortcut(Shortcuts.skipForward.keyboardShortcut)
        Divider()
        Button(Shortcuts.volumeUp.title) { model.changeVolume(by: 0.1) }
            .keyboardShortcut(Shortcuts.volumeUp.keyboardShortcut)
            .disabled(model.volume >= 1 && !model.isMuted)
        Button(Shortcuts.volumeDown.title) { model.changeVolume(by: -0.1) }
            .keyboardShortcut(Shortcuts.volumeDown.keyboardShortcut)
            .disabled(model.volume <= 0)
        Button(model.isMuted ? "Unmute" : Shortcuts.mute.title) { model.toggleMute() }
            .keyboardShortcut(Shortcuts.mute.keyboardShortcut)
    }
}
