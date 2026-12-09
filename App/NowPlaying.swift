import MediaPlayer
import TriceCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What the system shows and does for the item playing: Now Playing in Control Center, on the lock
/// screen and in the Mac's menu bar, with the title, channel and artwork, and play, pause, previous,
/// next and the position from there, the media keys and headphones. The players' own Now Playing is
/// off, so the two never fight over it.
@MainActor
final class NowPlaying {
    struct Commands {
        var play: () -> Void
        var pause: () -> Void
        var toggle: () -> Void
        var next: () -> Void
        var previous: () -> Void
        var seek: (Double) -> Void
    }

    /// The artwork last read, for the item and file it was read from.
    private var artwork: (id: UUID, url: URL?, value: MPMediaItemArtwork?)?

    init(commands: Commands) {
        let center = MPRemoteCommandCenter.shared()
        func handle(_ command: MPRemoteCommand, _ action: @escaping @MainActor () -> Void) {
            command.isEnabled = true
            command.addTarget { _ in
                Task { @MainActor in action() }
                return .success
            }
        }
        handle(center.playCommand) { commands.play() }
        handle(center.pauseCommand) { commands.pause() }
        handle(center.togglePlayPauseCommand) { commands.toggle() }
        handle(center.nextTrackCommand) { commands.next() }
        handle(center.previousTrackCommand) { commands.previous() }
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in commands.seek(position) }
            return .success
        }
        // Skip buttons would take the place of previous and next on the lock screen.
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
    }

    /// Publishes `video`, or clears Now Playing with nil.
    func update(_ video: Video?, artworkURL: URL?, isMusic: Bool, isPlaying: Bool, elapsed: Double, duration: Double,
                speed: Float, hasNext: Bool) {
        let center = MPNowPlayingInfoCenter.default()
        let commands = MPRemoteCommandCenter.shared()
        guard let video else {
            center.nowPlayingInfo = nil
            #if os(macOS)
            center.playbackState = .stopped
            #endif
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: video.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(speed) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(speed),
            MPNowPlayingInfoPropertyMediaType: (isMusic ? MPNowPlayingInfoMediaType.audio : .video).rawValue,
        ]
        if let channel = video.channel { info[MPMediaItemPropertyArtist] = channel }
        if let artwork = artwork(for: video, at: artworkURL) { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = isPlaying ? .playing : .paused
        #endif
        commands.nextTrackCommand.isEnabled = hasNext
    }

    /// The item's artwork, read once per item and picture: a frame made after the item started
    /// replaces having none.
    private func artwork(for video: Video, at url: URL?) -> MPMediaItemArtwork? {
        if let artwork, artwork.id == video.id, artwork.url == url { return artwork.value }
        var value: MPMediaItemArtwork?
        #if os(macOS)
        if let url, let image = NSImage(contentsOf: url) {
            value = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        #else
        if let url, let image = UIImage(contentsOfFile: url.path) {
            value = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        #endif
        artwork = (video.id, url, value)
        return value
    }
}
