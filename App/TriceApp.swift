import SwiftUI
import UIKit
import UserNotifications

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

    /// Set before launching ends, so a finished download's notification that launches Trice
    /// shows its item.
    func application(_ application: UIApplication,
                     willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if DownloadNotices.shared.isEnabled { UNUserNotificationCenter.current().delegate = DownloadNotices.shared }
        DownloadNotices.shared.open = { [weak self] id in self?.library.reveal(id) }
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        library.handleBackgroundDownloadEvents(identifier: identifier, completion: completionHandler)
    }
}
