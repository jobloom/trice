import AppKit
import Combine
import SwiftUI
import TriceCore
import UserNotifications

@main
struct TriceMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Trice", id: "library") {
            MacLibraryView(model: delegate.library, state: delegate.window)
                .tint(.indigo)
                .frame(minWidth: 860, minHeight: 480)
                .task {
                    guard !LibraryModel.isHostingUnitTests else { return }
                    await delegate.library.load()
                }
        }
        .defaultSize(width: 1240, height: 760)
        .commands { LibraryCommands(model: delegate.library, state: delegate.window) }
        Window("Mini Player", id: "mini") {
            MiniPlayerView(model: delegate.library, playback: delegate.library.playback, state: delegate.window)
                .tint(.indigo)
        }
        .windowResizability(.contentSize)
        // LibraryCommands has Window > Mini Player (⇧⌘M) in place of the scene's own item.
        .commandsRemoved()
        // Trice > Settings… (⌘,).
        Settings {
            SettingsView(model: delegate.library)
                .tint(.indigo)
        }
    }
}

/// Owns the library and the window's state, so that they outlast the window and quitting can save
/// the position of the video that is playing.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let library = LibraryModel()
    let window = LibraryWindowState()
    private var keyMonitor: Any?
    private var revealObserver: AnyCancellable?
    private var isQuitting = false
    private var hasReplied = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Trice has one library window; tabs would only show the same library again.
        NSWindow.allowsAutomaticWindowTabbing = false
        // Set before launching ends, so a notification that launches Trice is handled too.
        if DownloadNotices.shared.isEnabled { UNUserNotificationCenter.current().delegate = DownloadNotices.shared }
        DownloadNotices.shared.open = { [weak self] id in self?.show(id) }
    }

    /// Shows an item in the library window, from a finished download's notification: the window
    /// opens if it was closed, as Window > Trice (⌘0) opens it.
    private func show(_ id: UUID) {
        library.reveal(id)
        showLibraryWindow()
    }

    /// Brings Trice to the front with its library window, which opens if it was closed.
    private func showLibraryWindow() {
        NSApp.activate()
        let isOpen = NSApp.windows.contains { $0.identifier == LibraryWindowState.windowIdentifier && $0.isVisible }
        if !isOpen, let (menu, index) = Self.showLibraryItem(in: NSApp.mainMenu) { menu.performActionForItem(at: index) }
    }

    /// Files opened with Trice from Finder (Open With) or dropped on its Dock icon are imported into
    /// the list on screen, as a drop on the window is, once the library is open.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty, !LibraryModel.isHostingUnitTests else { return }
        NSApp.activate()
        let library = library
        let folderID = window.scope?.folderID
        Task {
            await library.load()
            guard library.isAvailable, !library.isReadOnly else { return }
            library.startImport(files, into: folderID)
        }
    }

    /// Window > Trice, the menu item that brings the library window back.
    private static func showLibraryItem(in menu: NSMenu?) -> (NSMenu, Int)? {
        guard let menu else { return nil }
        for (index, item) in menu.items.enumerated() {
            if item.title == Shortcuts.showLibrary.title, item.keyEquivalent == String(Shortcuts.showLibrary.press.menuCharacter) {
                return (menu, index)
            }
            if let found = showLibraryItem(in: item.submenu) { return found }
        }
        return nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // An item to show, such as the first of a transfer opened from Finder or AirDrop, brings the
        // library window back if it was closed.
        revealObserver = library.$revealRequest.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.showLibraryWindow() }
        }
        // Local monitors run on the main thread, before the menus look for a key equivalent.
        let window = window
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { TextEditingKeys.handle(event, gridFocused: window.isGridFocused) } ? nil : event
        }
    }

    /// Closing the window keeps Trice running, as Music and TV do; the Dock icon, Window > Trice or
    /// ⌘0 bring it back. A video in the window pauses and saves where it is; ⌘Q quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The Dock icon's menu: what plays, with Play or Pause, Next and Previous (DockMenu.swift).
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        DockMenu.make(model: library, playSelected: selectedItemPlayer())
    }

    /// Plays the first item selected in the library window, with its list as the queue, as Return
    /// does there; nil while none is selected.
    private func selectedItemPlayer() -> (() -> Void)? {
        let scope = window.scope ?? .all
        let visible = library.items(in: scope, search: window.search)
        guard let first = visible.first(where: { window.selection.contains($0.id) }) else { return nil }
        let library = library
        return { library.play(first.id, in: scope, visible: visible) }
    }

    /// ⌘Q, closing the window and logging out wait until the playing video's position is saved
    /// and a running import has stopped, for five seconds at most.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isQuitting else { return .terminateLater }
        isQuitting = true
        let library = library
        Task {
            await library.prepareToQuit()
            self.finishQuitting()
        }
        Task {
            try? await Task.sleep(for: .seconds(5))
            self.finishQuitting()
        }
        return .terminateLater
    }

    private func finishQuitting() {
        guard !hasReplied else { return }
        hasReplied = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}
