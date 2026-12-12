import Foundation
import TriceCore
import UserNotifications
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Tells the person when a download finished, or stopped, while they were away from Trice's
/// library, and shows how many downloads are still to do on the Dock icon (on iPhone and iPad, the
/// app icon). Opening a notification shows its item in the library.
///
/// It asks for permission once, when the first download starts, never at launch. While the library
/// is on screen the downloads bar says the same, so nothing is posted then. Tests never ask or post:
/// what would have been posted is kept in `posted`.
@MainActor
final class DownloadNotices: NSObject {
    static let shared = DownloadNotices(enabled: !LibraryModel.isHostingUnitTests
        && ProcessInfo.processInfo.environment[LibraryModel.uiTestLibraryKey] != "1")

    /// Whether it talks to the system: off while tests run.
    let isEnabled: Bool
    /// Shows an item in the library, when its notification is opened.
    var open: ((UUID) -> Void)?
    /// The notifications posted, or that would have been, newest last: their title and text.
    private(set) var posted: [(title: String, body: String)] = []
    /// The count on the Dock icon: the downloads still to do.
    private(set) var count = 0
    private var hasAsked = false

    init(enabled: Bool) {
        isEnabled = enabled
        super.init()
    }

    /// Asks once for permission to show notifications and the count, as the first download starts.
    func askPermission() {
        guard isEnabled, !hasAsked else { return }
        hasAsked = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// A download finished: "“Song” is in “Music”."
    func finished(_ video: Video, in destination: String) {
        post(title: "Download finished", body: "“\(video.title)” is in \(destination).", item: video.id)
    }

    /// A download stopped with a problem; it waits in the downloads bar with Retry or Resume.
    func failed(_ title: String, problem: String) {
        post(title: "Download stopped", body: "“\(title)”: \(problem)", item: nil)
    }

    /// Shows `count` on the Dock icon, or nothing for none.
    func setCount(_ count: Int) {
        guard count != self.count else { return }
        self.count = count
        guard isEnabled else { return }
        #if os(macOS)
        NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
        #else
        UNUserNotificationCenter.current().setBadgeCount(count) { _ in }
        #endif
    }

    private func post(title: String, body: String, item: UUID?) {
        posted.append((title, body))
        if posted.count > 20 { posted.removeFirst() }
        guard isEnabled, !Self.showsLibrary else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // Downloads stack as one group in Notification Center.
        content.threadIdentifier = "downloads"
        if let item { content.userInfo = [Self.itemKey: item.uuidString] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content,
                                                                     trigger: nil)) { _ in }
    }

    private nonisolated static let itemKey = "item"

    /// Whether the library is in front of the person now, where the downloads bar says the same.
    private static var showsLibrary: Bool {
        #if os(macOS)
        NSApp.isActive && NSApp.windows.contains { $0.identifier == LibraryWindowState.windowIdentifier && $0.isVisible }
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }
}

extension DownloadNotices: UNUserNotificationCenterDelegate {
    /// Opening a finished download's notification shows its item.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let item = (response.notification.request.content.userInfo[Self.itemKey] as? String).flatMap(UUID.init(uuidString:))
        guard let item else { return }
        await MainActor.run { self.open?(item) }
    }

    /// One that arrives while Trice is in front goes to Notification Center only: the downloads bar
    /// already shows it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.list]
    }
}
