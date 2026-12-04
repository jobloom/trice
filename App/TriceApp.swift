import SwiftUI

@main
struct TriceApp: App {
    @StateObject private var library = LibraryModel()
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("Trice", id: "library") {
            LibraryView(model: library)
                .tint(.indigo)
                .frame(minWidth: 800, minHeight: 540)
                .task { delegate.library = library; await library.load() }
        }
        .defaultSize(width: 1120, height: 760)
        .commands { LibraryCommands() }
        #else
        WindowGroup {
            LibraryView(model: library)
                .tint(.indigo)
                .task { await library.load() }
        }
        #endif
    }
}
