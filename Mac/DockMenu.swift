import AppKit
import TriceCore

/// The Dock icon's menu (#9, P2-9), as Music's: what plays, its title and its artist or folder, with
/// Play or Pause, Next and Previous, and Resume Music or Resume Video while something waits. With
/// nothing in the player, Play plays the item selected in the library window. macOS adds the
/// window, Options, Show All Windows, Hide and Quit below. It is made each time the Dock asks for it,
/// so it always says what plays now.
@MainActor
enum DockMenu {
    /// The menu, or nil while there is nothing to play or resume. `playSelected` plays the selected
    /// item, nil while none is selected.
    static func make(model: LibraryModel, playSelected: (() -> Void)?) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let video = model.videos.first(where: { $0.id == model.nowPlaying }) {
            menu.addItem(.sectionHeader(title: "Now Playing"))
            let source = video.channel ?? model.folder(video.folderID)?.name ?? "Unfiled"
            let title = NSMenuItem(title: video.title, action: nil, keyEquivalent: "")
            title.isEnabled = false
            title.toolTip = "\(video.title) · \(source)"
            menu.addItem(title)
            let detail = NSMenuItem(title: source, action: nil, keyEquivalent: "")
            detail.isEnabled = false
            detail.indentationLevel = 1
            menu.addItem(detail)
            menu.addItem(.separator())
            menu.addItem(Action(model.playback.isPlaying ? "Pause" : "Play") { model.playPause() })
            menu.addItem(Action("Next", enabled: model.canGoNext) { model.next() })
            menu.addItem(Action("Previous") { model.previous() })
        } else if let playSelected {
            menu.addItem(Action("Play", run: playSelected))
        }
        if let waiting = model.setAsideVideo {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(Action("\(model.resumeTitle): \(waiting.title)") { model.resumeSetAside() })
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// A menu item that runs a closure. The menu keeps it, and it is its own target.
    final class Action: NSMenuItem {
        private let run: () -> Void

        init(_ title: String, enabled: Bool = true, run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(chosen(_:)), keyEquivalent: "")
            target = self
            isEnabled = enabled
        }

        required init(coder: NSCoder) { fatalError("not used") }

        @objc private func chosen(_ sender: Any?) { run() }
    }
}
