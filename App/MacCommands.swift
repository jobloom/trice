#if os(macOS)
import AppKit
import SwiftUI

private struct ImportVideosKey: FocusedValueKey { typealias Value = () -> Void }

extension FocusedValues {
    var importVideos: (() -> Void)? {
        get { self[ImportVideosKey.self] }
        set { self[ImportVideosKey.self] = newValue }
    }
}

struct LibraryCommands: Commands {
    @FocusedValue(\.importVideos) private var importVideos

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import Videos…") { importVideos?() }
                .keyboardShortcut("o")
                .disabled(importVideos == nil)
        }
    }
}

@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    weak var library: LibraryModel?
    private var isQuitting = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let checkpoint = library?.checkpointPlayback else { return .terminateNow }
        guard !isQuitting else { return .terminateLater }
        isQuitting = true
        Task {
            await checkpoint()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
#endif
