import AppKit
import SwiftUI
import TriceCore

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
    }
}

/// Owns the library and the window's state, so that they outlast the window and quitting can save
/// the position of the video that is playing.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let library = LibraryModel()
    let window = LibraryWindowState()
    private var keyMonitor: Any?
    private var isQuitting = false
    private var hasReplied = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Trice has one library window; tabs would only show the same library again.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Local monitors run on the main thread, before the menus look for a key equivalent.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { TextEditingKeys.handle(event) } ? nil : event
        }
    }

    /// Closing the window keeps Trice running, as Music and TV do; the Dock icon, Window > Trice or
    /// ⌘0 bring it back. A video in the window pauses and saves where it is; ⌘Q quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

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
