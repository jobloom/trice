import SwiftUI

@main
struct TriceApp: App {
    @StateObject private var library = LibraryModel()

    var body: some Scene {
        WindowGroup {
            LibraryView(model: library)
                .tint(.indigo)
                .task {
                    guard !LibraryModel.isHostingUnitTests else { return }
                    await library.load()
                }
        }
    }
}
