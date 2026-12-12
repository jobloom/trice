import SwiftUI
import TriceCore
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
                // A Trice transfer from AirDrop, Files or another app: its items are imported. Links
                // shared from another app's Share button, through Trice's share extension: the
                // download sheet opens with them.
                .onOpenURL { url in
                    guard !LibraryModel.isHostingUnitTests else { return }
                    if Transfer.isTransfer(url) {
                        delegate.library.openTransfer(url)
                    } else {
                        delegate.library.openShared(url)
                    }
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
                     willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        if DownloadNotices.shared.isEnabled { UNUserNotificationCenter.current().delegate = DownloadNotices.shared }
        DownloadNotices.shared.open = { [weak self] id in self?.library.reveal(id) }
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        library.handleBackgroundDownloadEvents(identifier: identifier, completion: completionHandler)
    }
}
