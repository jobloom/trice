import AVFoundation
import Foundation
import ImageIO

/// Pictures for items without artwork: a frame from each video, made from Trice's copy the first
/// time it is asked for and kept in `Artwork/Frames/<id>.jpg`, out of backups, so that Up Next, the
/// mini player and Now Playing can show the item. A copy is only ever read. A frame goes with its
/// item, and a launch deletes the frames of items no longer listed; any frame can be made again.
extension VideoLibrary {
    /// `Artwork/Frames/`, where frames are kept.
    public nonisolated var framesDirectory: URL { Self.framesDirectory(in: artworkDirectory) }

    /// The longest side of a frame, in pixels.
    static let frameSize = 640

    /// A frame from about a tenth of the way into `video`, as a JPEG in `Artwork/Frames/`. It is made
    /// once, on a background thread, from Trice's copy, which is only read. Nil for a sound file, a
    /// copy that is not on this device, a library opened read-only, or a video no frame can be read
    /// from.
    public nonisolated func frame(for video: Video) async -> URL? {
        if let made = cachedFrame(for: video) { return made }
        guard !video.isAudio, !health.isReadOnly else { return nil }
        let media = mediaURL(for: video)
        guard FileManager.default.fileExists(atPath: media.path) else { return nil }
        let file = frameFile(for: video.id)
        let folder = framesDirectory
        let duration = video.duration
        let made = await Task.detached(priority: .utility) {
            await Self.makeFrame(of: media, duration: duration, as: file, in: folder)
        }.value
        return made ? file : nil
    }

    /// The frame made for `video` earlier, if there is one; this makes none.
    public nonisolated func cachedFrame(for video: Video) -> URL? {
        let file = frameFile(for: video.id)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    nonisolated func frameFile(for id: UUID) -> URL {
        framesDirectory.appendingPathComponent(Self.artworkName(id))
    }

    static func framesDirectory(in artwork: URL) -> URL {
        artwork.appendingPathComponent("Frames", isDirectory: true)
    }

    /// Reads one frame of `media` and writes it to `file` as a JPEG, through a staging name in
    /// `folder` so a half-written frame never has the final name. When two requests race, the
    /// first frame in place stays.
    private static func makeFrame(of media: URL, duration: Double, as file: URL, in folder: URL) async -> Bool {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: media))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: frameSize, height: frameSize)
        let seconds = duration.isFinite && duration > 0 ? duration / 10 : 0
        guard let image = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image else {
            return false
        }
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            return false
        }
        excludeFromBackup(folder)
        let staging = folder.appendingPathComponent(importingPrefix + UUID().uuidString.lowercased() + ".jpg")
        guard let destination = CGImageDestinationCreateWithURL(staging as CFURL, "public.jpeg" as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: staging)
            return false
        }
        excludeFromBackup(staging)
        if (try? FileManager.default.moveItem(at: staging, to: file)) == nil {
            try? FileManager.default.removeItem(at: staging)
        }
        return FileManager.default.fileExists(atPath: file.path)
    }

    /// Deletes the frames nothing needs at launch: those of items no longer listed, and staged ones
    /// an interruption left. Only names this library writes are considered, directly inside
    /// `Artwork/Frames/`.
    static func sweepFrames(_ frames: URL, listing videos: [Video]) {
        let fileManager = FileManager.default
        let listed = Set(videos.map(\.id))
        guard let names = try? fileManager.contentsOfDirectory(atPath: frames.path) else { return }
        for name in names {
            let leftover: Bool
            if name.hasPrefix(importingPrefix) {
                leftover = name.hasSuffix(".jpg")
            } else if let id = artworkID(fromFileName: name) {
                leftover = !listed.contains(id)
            } else {
                continue
            }
            let url = frames.appendingPathComponent(name)
            guard leftover, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            try? fileManager.removeItem(at: url)
        }
    }
}
