import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TriceCore

/// The pictures of rows and grid cells (#9, P1-4): an item's artwork, or its frame from about a
/// tenth of the way in, made once and kept on disk, read at the size shown and kept in memory, so
/// scrolling a long list back and forth decodes nothing again.
@Suite final class ThumbnailTests {
    private let temporary: URL
    private var directory: URL { temporary.appendingPathComponent("Library") }

    init() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: temporary) }

    /// A JPEG of `width` by `height` pixels in one color.
    private func jpeg(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// A library of `count` items, each with artwork, written as Trice writes one.
    private func library(of count: Int) throws -> VideoLibrary {
        let media = directory.appendingPathComponent("Media"), artwork = directory.appendingPathComponent("Artwork")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: artwork, withIntermediateDirectories: true)
        let picture = try jpeg(width: 1280, height: 720)
        var videos: [Video] = []
        for number in 0..<count {
            let id = UUID()
            let name = id.uuidString.lowercased()
            try Data([1, 2, 3, 4]).write(to: media.appendingPathComponent(name + ".mp4"))
            try picture.write(to: artwork.appendingPathComponent(name + ".jpg"))
            videos.append(Video(id: id, title: "Item \(number)", fileName: name + ".mp4", duration: 60, byteCount: 4,
                                importedAt: Date(timeIntervalSinceReferenceDate: Double(number)), position: 0))
        }
        struct Catalog: Encodable { let version: Int; let folders: [Folder]; let videos: [Video]; let playlists: [Playlist] }
        try JSONEncoder().encode(Catalog(version: VideoLibrary.catalogVersion, folders: [], videos: videos, playlists: []))
            .write(to: directory.appendingPathComponent("library.json"))
        return try VideoLibrary(directory: directory)
    }

    @Test func scrollingFiveHundredItemsBackDecodesNothingAgain() async throws {
        let library = try library(of: 500)
        let videos = await library.allVideos()
        let thumbnails = ThumbnailCache(library: library)
        // Down the list, as rows come into view: each picture is read once, at the row's size.
        for video in videos {
            let image = try #require(await thumbnails.image(for: video, maxPixels: 144))
            #expect(max(image.width, image.height) <= 144, "read at the size shown, not 1280 × 720")
        }
        #expect(thumbnails.counts == ThumbnailCache.Counts(decoded: 500, framesMade: 0))
        // Back up and down again: everything comes from memory.
        for video in videos.reversed() + videos {
            #expect(thumbnails.cached(video, maxPixels: 144) != nil)
            #expect(await thumbnails.image(for: video, maxPixels: 144) != nil)
        }
        #expect(thumbnails.counts.decoded == 500, "nothing was decoded again")
    }

    @Test func requestsForOnePictureShareOneRead() async throws {
        let library = try library(of: 1)
        let video = try #require(await library.allVideos().first)
        let thumbnails = ThumbnailCache(library: library)
        async let first = thumbnails.image(for: video, maxPixels: 480)
        async let second = thumbnails.image(for: video, maxPixels: 480)
        let images = await [first, second]
        #expect(images.allSatisfy { $0 != nil })
        #expect(thumbnails.counts.decoded == 1)
        // The grid's larger picture is read on its own, once.
        #expect(await thumbnails.image(for: video, maxPixels: 640) != nil)
        #expect(await thumbnails.image(for: video, maxPixels: 640) != nil)
        #expect(thumbnails.counts.decoded == 2)
    }

    @Test func aVideoWithoutArtworkGetsItsFrameMadeOnceAndKept() async throws {
        let library = try VideoLibrary(directory: directory)
        let files = try await SampleMedia.files.value
        let source = temporary.appendingPathComponent("Clip.mp4")
        try files.movie.write(to: source)
        let video = try await library.importVideo(from: source, duration: Double(SampleMedia.seconds))
        let thumbnails = ThumbnailCache(library: library)
        #expect(thumbnails.cached(video, maxPixels: 144) == nil)
        #expect(await thumbnails.image(for: video, maxPixels: 144) != nil)
        #expect(thumbnails.counts.framesMade == 1)
        #expect(library.cachedFrame(for: video) != nil, "the frame is on disk")

        // A new run starts with an empty memory: the frame is read, not made again.
        let again = ThumbnailCache(library: try VideoLibrary(directory: directory))
        #expect(await again.image(for: video, maxPixels: 144) != nil)
        #expect(again.counts == ThumbnailCache.Counts(decoded: 1, framesMade: 0))
    }

    @Test func aSoundFileWithoutArtworkOrAMissingCopyHasNoPicture() async throws {
        let library = try VideoLibrary(directory: directory)
        let files = try await SampleMedia.files.value
        let sound = temporary.appendingPathComponent("Song.m4a")
        try files.audio.write(to: sound)
        let song = try await library.importVideo(from: sound, duration: Double(SampleMedia.seconds))
        let movie = temporary.appendingPathComponent("Gone.mp4")
        try files.movie.write(to: movie)
        let gone = try await library.importVideo(from: movie, duration: Double(SampleMedia.seconds))
        try FileManager.default.removeItem(at: library.mediaURL(for: gone))
        let thumbnails = ThumbnailCache(library: library)
        #expect(await thumbnails.image(for: song, maxPixels: 144) == nil)
        #expect(await thumbnails.image(for: gone, maxPixels: 144) == nil)
        #expect(thumbnails.counts == ThumbnailCache.Counts())
    }

    @Test func atMostTwoJobsRunAtOnce() async {
        let limiter = Limiter(limit: 2)
        let tracker = Tracker()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    await limiter.run {
                        await tracker.begin()
                        try? await Task.sleep(for: .milliseconds(20))
                        await tracker.end()
                    }
                }
            }
        }
        #expect(await tracker.most == 2)
        #expect(await tracker.finished == 8)
    }
}

private actor Tracker {
    private var running = 0
    private(set) var most = 0
    private(set) var finished = 0

    func begin() {
        running += 1
        most = max(most, running)
    }

    func end() {
        running -= 1
        finished += 1
    }
}
