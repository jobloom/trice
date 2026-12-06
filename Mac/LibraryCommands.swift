import SwiftUI
import TriceCore

/// What the Trice window offers the menu bar. The window publishes it with `focusedSceneValue`;
/// each action is nil while it is unavailable, for example while a sheet or dialog is open.
struct LibraryActions {
    var importVideos: (() -> Void)?
    var downloadFromYouTube: (() -> Void)?
    var renameSelected: (() -> Void)?
    var reimportSelected: (() -> Void)?
    var removeSelected: (() -> Void)?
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

/// File > Import Videos…, a Video menu for the selected video and a Controls menu for the one that
/// is playing, next to the standard App, Edit, View, Window and Help menus. ⌘←, ⌘→ and ⌘⌫ are
/// text-editing keys too; `TextEditingKeys` keeps them with a text field that is being edited.
struct LibraryCommands: Commands {
    /// The Delete key sends U+007F. SwiftUI's `.delete` is U+0008, which the menu bar shows as ⌫
    /// but never matches to the key, so ⌘⌫ would do nothing.
    static let deleteKey = KeyEquivalent("\u{7F}")

    @ObservedObject var model: LibraryModel
    @FocusedValue(\.libraryActions) private var actions

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import Videos…") { actions?.importVideos?() }
                .keyboardShortcut("o")
                .disabled(actions?.importVideos == nil)
            Button("Download from YouTube…") { actions?.downloadFromYouTube?() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(actions?.downloadFromYouTube == nil)
        }
        SidebarCommands()
        CommandMenu("Video") {
            Button("Rename…") { actions?.renameSelected?() }
                .disabled(actions?.renameSelected == nil)
            Button("Re-import…") { actions?.reimportSelected?() }
                .disabled(actions?.reimportSelected == nil)
            Divider()
            Button("Remove from Library…") { actions?.removeSelected?() }
                .keyboardShortcut(Self.deleteKey)
                .disabled(actions?.removeSelected == nil)
        }
        CommandMenu("Controls") {
            if let playback = model.playback {
                PlaybackControls(playback: playback)
            } else {
                ControlItems(playback: nil, isPlaying: false)
            }
        }
        // There is no help book; the Help menu keeps its search field.
        CommandGroup(replacing: .help) {}
    }
}

private struct PlaybackControls: View {
    @ObservedObject var playback: Playback

    var body: some View {
        ControlItems(playback: playback, isPlaying: playback.isPlaying)
    }
}

private struct ControlItems: View {
    let playback: Playback?
    let isPlaying: Bool

    var body: some View {
        Group {
            Button(isPlaying ? "Pause" : "Play") { playback?.togglePlayback() }
            Divider()
            Button("Skip Back 10 Seconds") { playback?.skip(-10) }
                .keyboardShortcut(.leftArrow)
            Button("Skip Forward 10 Seconds") { playback?.skip(10) }
                .keyboardShortcut(.rightArrow)
        }
        .disabled(playback == nil)
    }
}
