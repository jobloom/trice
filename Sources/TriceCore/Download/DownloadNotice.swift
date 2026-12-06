import Foundation

/// The notice shown before the first YouTube download. `DownloadEngine` refuses to contact YouTube
/// until it has been accepted.
public enum DownloadNotice {
    /// Raised when the wording changes enough that it must be accepted again.
    public static let version = 1
    public static let title = "YouTube downloads are for personal use"
    public static let message = """
        Trice can save ordinary public YouTube videos on this device for your own personal viewing. \
        YouTube's terms don't allow downloading outside YouTube's own features, and videos are \
        protected by copyright: respecting YouTube's terms and the rights of each video's owner is \
        your responsibility.

        Trice never signs in to YouTube. It refuses videos that are protected (DRM), purchased, \
        rented, Premium-only, private, members-only or age-restricted.
        """
    public static let acceptTitle = "I Understand"

    /// Where acceptance is kept in `UserDefaults`: the accepted `version`.
    public static let defaultsKey = "downloadNoticeAcceptedVersion"

    public static func isAccepted(in defaults: UserDefaults = .standard) -> Bool {
        defaults.integer(forKey: defaultsKey) >= version
    }

    public static func accept(in defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: defaultsKey)
    }
}
