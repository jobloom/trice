import SwiftUI
import UIKit

@main
struct TriceApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            LibraryView(model: delegate.library)
                .tint(.indigo)
                .task {
                    guard !LibraryModel.isHostingUnitTests else { return }
                    await delegate.library.load()
                }
        }
    }
}

/// Owns the library, so that iOS can hand it the downloads that finished in the background, also
/// when it launches Trice only for them.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    let library = LibraryModel()

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        library.handleBackgroundDownloadEvents(identifier: identifier, completion: completionHandler)
    }
}
