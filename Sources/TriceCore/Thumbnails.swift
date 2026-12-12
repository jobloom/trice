import CoreGraphics
import Foundation
import ImageIO

/// The pictures of the lists' rows and the grid's cells: an item's artwork, such as a download's
/// YouTube thumbnail, or else the frame made from its video about a tenth of the way in
/// (`VideoLibrary.frame(for:)`), which is made once and kept on disk, in `Artwork/Frames/`.
///
/// - A picture is read at the size it is shown, with ImageIO, never at full size, and kept in
///   memory: a row that scrolls back into view, or a list shown again, decodes nothing. Memory
///   holds up to `costLimit` bytes of pictures, and the least recently used go first beyond that
///   or when the system needs the memory.
/// - Only an item that has neither artwork nor a frame yet has a frame made from its copy, which is
///   only read, and at most two are made at a time, in the background: a launch never decodes
///   every video at once.
/// - Two requests for the same picture share one read.
public final class ThumbnailCache: @unchecked Sendable {
    /// What the cache has done, for tests: pictures read from disk, and frames made from videos.
    public struct Counts: Equatable, Sendable {
        public var decoded = 0
        public var framesMade = 0
    }

    private let library: VideoLibrary
    private let memory = NSCache<NSString, Picture>()
    private let lock = NSLock()
    private var loading: [String: Task<CGImage?, Never>] = [:]
    private var recorded = Counts()
    private let frameMaking = Limiter(limit: 2)

    /// `costLimit` is how many bytes of decoded pictures stay in memory.
    public init(library: VideoLibrary, costLimit: Int = 256 * 1024 * 1024) {
        self.library = library
        memory.totalCostLimit = costLimit
    }

    public var counts: Counts { lock.withLock { recorded } }

    /// The picture of `video` with its longest side at most `maxPixels`, if it is in memory: nothing
    /// is read. A view shows it at once, before it asks for one with `image(for:maxPixels:)`.
    public func cached(_ video: Video, maxPixels: Int) -> CGImage? {
        memory.object(forKey: Self.key(video, maxPixels))?.image
    }

    /// The picture of `video` with its longest side at most `maxPixels`: from memory, else read from
    /// its artwork or its frame, which is made first if there is none. Nil for a sound file without
    /// artwork, a video whose copy is not on this device, or one no picture can be read from; a
    /// later request tries again.
    public func image(for video: Video, maxPixels: Int) async -> CGImage? {
        let key = Self.key(video, maxPixels)
        if let picture = memory.object(forKey: key) { return picture.image }
        let task: Task<CGImage?, Never> = lock.withLock {
            if let running = loading[key as String] { return running }
            let task = Task.detached(priority: .utility) { [self] in await load(video, maxPixels: maxPixels) }
            loading[key as String] = task
            return task
        }
        let image = await task.value
        lock.withLock { loading[key as String] = nil }
        if let image {
            memory.setObject(Picture(image), forKey: key, cost: max(1, image.bytesPerRow * image.height))
        }
        return image
    }

    /// Forgets every picture in memory. The files stay.
    public func removeAll() {
        memory.removeAllObjects()
    }

    private func load(_ video: Video, maxPixels: Int) async -> CGImage? {
        var file = library.artworkURL(for: video) ?? library.cachedFrame(for: video)
        if file == nil, !video.isAudio {
            file = await frameMaking.run { [library] in await library.frame(for: video) }
            if file != nil { lock.withLock { recorded.framesMade += 1 } }
        }
        guard let file else { return nil }
        lock.withLock { recorded.decoded += 1 }
        return Self.downsampled(file, maxPixels: maxPixels)
    }

    /// The image of `file`, its longest side at most `maxPixels`, decoded now.
    static func downsampled(_ file: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixels),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func key(_ video: Video, _ maxPixels: Int) -> NSString {
        "\(video.id.uuidString)-\(maxPixels)" as NSString
    }

    private final class Picture {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }
}

/// Runs at most `limit` jobs at a time; the others wait their turn, in order.
actor Limiter {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = max(1, limit) }

    func run<T: Sendable>(_ job: @Sendable () async -> T) async -> T {
        if running < limit {
            running += 1
        } else {
            // The job that finishes hands its turn on, so `running` stays as it is.
            await withCheckedContinuation { waiting.append($0) }
        }
        let result = await job()
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
        return result
    }
}
