import AppKit
import SwiftUI

@main
struct TriceMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Trice", id: "library") {
            MacLibraryView(model: delegate.library)
                .tint(.indigo)
                .frame(minWidth: 720, minHeight: 440)
                .task {
                    guard !LibraryModel.isHostingUnitTests else { return }
                    await delegate.library.load()
                }
        }
        .defaultSize(width: 1100, height: 700)
        .commands { LibraryCommands(model: delegate.library) }
    }
}

/// Owns the library, so that quitting can save the position of the video that is playing.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let library = LibraryModel()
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
            MainActor.assumeIsolated { TextEditingKeys.sendToEditedText(event) } ? nil : event
        }
    }

    /// Closing the only window quits, which saves the playing video's position like ⌘Q.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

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
