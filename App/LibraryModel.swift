import AVFoundation
import Combine
import Foundation
import TriceCore
import UIKit

struct ImportStatus: Equatable {
    var name: String
    var index: Int
    var count: Int
    var fraction: Double
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published var videos: [Video] = []
    @Published var isLoading = true
    @Published private(set) var importing: ImportStatus?
    @Published var problem: String?
    @Published var isAvailable = false
    private var library: VideoLibrary?
    private var importTask: Task<Void, Never>?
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

    /// Starts importing in the background of the app; `cancelImport()` stops it.
    func startImport(_ urls: [URL]) {
        guard importTask == nil, !urls.isEmpty else { return }
        importTask = Task { [weak self] in
            await self?.importFiles(urls)
            self?.importTask = nil
        }
    }

    func cancelImport() { importTask?.cancel() }

    func importFiles(_ urls: [URL]) async {
        guard let library, importing == nil else { return }
        // iOS gives a backgrounded import a little more time; if that runs out the import is
        // cancelled and its partial copy removed (or swept at the next launch).
        let activity = BackgroundActivity(name: "Import videos") { [weak self] in self?.cancelImport() }
        defer { activity.end() }
        var failures: [String] = []
        var imported = 0
        var cancelled = false
        for (offset, url) in urls.enumerated() {
            if Task.isCancelled { cancelled = true; break }
            let index = offset + 1
            importing = ImportStatus(name: url.lastPathComponent, index: index, count: urls.count, fraction: 0)
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let staged = try await library.stageImport(from: url) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, self.importing?.index == index else { return }
                        self.importing?.fraction = fraction
                    }
                }
                do {
                    try Task.checkCancellation()
                    let duration = try await Self.playableDuration(of: staged.url)
                    try Task.checkCancellation()
                    _ = try await library.commitImport(staged, duration: duration)
                } catch {
                    library.discard(staged)
                    throw error
                }
                imported += 1
                await refresh()
            } catch is CancellationError {
                cancelled = true
                break
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        importing = nil
        announce(imported: imported, of: urls.count, cancelled: cancelled)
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

    private func announce(imported: Int, of count: Int, cancelled: Bool) {
        let text = cancelled ? "Import cancelled. \(imported) of \(count) imported."
            : imported == count ? "Import finished." : "Imported \(imported) of \(count) videos."
        UIAccessibility.post(notification: .announcement, argument: text)
    }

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

/// Asks iOS for extra time while an import runs, and ends that request exactly once.
@MainActor
private final class BackgroundActivity {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(name: String, onExpiry: @escaping @MainActor @Sendable () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                onExpiry()
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
