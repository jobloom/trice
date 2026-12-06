import AVFoundation
import Combine
import Foundation
import TriceCore

@MainActor
final class LibraryModel: ObservableObject {
    @Published var videos: [Video] = []
    @Published var isLoading = true
    @Published var importingName: String?
    @Published var problem: String?
    @Published var isAvailable = false
    private var library: VideoLibrary?
    private let suppliedDirectory: URL?

    init(directory: URL? = nil) { suppliedDirectory = directory }

    func load() async {
        guard library == nil else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let folder: URL
            if let suppliedDirectory { folder = suppliedDirectory }
            else {
                let support = try FileManager.default.url(for: .applicationSupportDirectory,
                                                          in: .userDomainMask, appropriateFor: nil, create: true)
                folder = support.appendingPathComponent("Trice", isDirectory: true)
            }
            library = try VideoLibrary(directory: folder)
            await refresh()
            isAvailable = true
        } catch { problem = error.localizedDescription }
    }

    func localURL(for video: Video) -> URL? { library?.mediaURL(for: video) }

    func importFiles(_ urls: [URL]) async {
        guard let library, importingName == nil else { return }
        var failures: [String] = []
        for url in urls {
            importingName = url.lastPathComponent
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let staged = try await library.stageImport(from: url)
                do {
                    let duration = try await Self.playableDuration(of: staged.url)
                    _ = try await library.commitImport(staged, duration: duration)
                } catch {
                    library.discard(staged)
                    throw error
                }
                await refresh()
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        importingName = nil
        if !failures.isEmpty { problem = failures.joined(separator: "\n\n") }
    }

    func rename(_ video: Video, to title: String) async -> Bool {
        do {
            try await library?.rename(video.id, to: title)
            await refresh()
            return true
        } catch { problem = error.localizedDescription; return false }
    }

    func remove(_ video: Video) async {
        do { try await library?.remove(video.id); await refresh() }
        catch { problem = error.localizedDescription }
    }

    func saveProgress(_ video: Video, seconds: Double) async {
        do { try await library?.recordPlayback(video.id, at: seconds); await refresh() }
        catch LibraryError.missingVideo { /* The user may have just removed the playing item. */ }
        catch { problem = "Playback progress could not be saved. \(error.localizedDescription)" }
    }

    private func refresh() async { videos = await library?.allVideos() ?? [] }

    /// Checks the library's own copy, which is complete and local, rather than the picked file.
    private static func playableDuration(of url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        do {
            guard try await asset.load(.isPlayable),
                  !(try await asset.loadTracks(withMediaType: .video)).isEmpty else { throw LibraryError.invalidVideo }
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite, seconds > 0 else { throw LibraryError.invalidVideo }
            return seconds
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LibraryError.invalidVideo
        }
    }
}
