import AVFoundation
import Foundation
import TriceCore

/// Tries one real, public video once, by hand: resolves the link, lists the qualities this Mac can
/// play, downloads one into a temporary library, checks the file and deletes everything.
///
///     swift run trice-youtube-check <YouTube link> [--quality 1080p] [--keep]
///
/// Use it only with videos you may download, such as Creative Commons videos.
@main
struct YouTubeCheck {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let link = arguments.first(where: { !$0.hasPrefix("--") }), !arguments.contains("--help") else {
            print("Usage: swift run trice-youtube-check <YouTube link> [--quality <label>] [--keep]")
            exit(arguments.contains("--help") ? 0 : 2)
        }
        let quality = arguments.firstIndex(of: "--quality").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let keep = arguments.contains("--keep")
        print(DownloadNotice.title.uppercased())
        print(DownloadNotice.message)
        print("Running this check accepts the notice for this run only; nothing is saved.\n")
        // The registration domain lives in memory, so no preference is written.
        UserDefaults.standard.register(defaults: [DownloadNotice.defaultsKey: DownloadNotice.version])

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("trice-youtube-check-\(UUID().uuidString)")
        do {
            try await check(link, quality: quality, in: folder)
            print(keep ? "\nKept the library at \(folder.path)" : "\nDeleted the test library.")
            if !keep { try? FileManager.default.removeItem(at: folder) }
            exit(0)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            print("\nFAILED: \(error.localizedDescription)")
            if case let DownloadError.extractionChanged(detail) = error { print("Detail: \(detail)") }
            exit(1)
        }
    }

    private static func check(_ link: String, quality wanted: String?, in folder: URL) async throws {
        let library = try VideoLibrary(directory: folder.appendingPathComponent("Library"))
        let engine = try DownloadEngine(library: library)
        let started = Date()
        let video = try await engine.resolve(link)
        print("Video:     \(video.title)" + (video.author.map { " (\($0))" } ?? ""))
        print("Length:    \(Int(video.duration)) s, \(video.formats.count) streams offered")
        print("Qualities this Mac can play:")
        for option in video.qualities {
            let codecs = option.videoCodec.rawValue + (option.audioCodec.map { " + \($0.rawValue)" } ?? "")
            print("  \(option.label.padding(toLength: 12, withPad: " ", startingAt: 0)) \(codecs.padding(toLength: 12, withPad: " ", startingAt: 0)) "
                  + size(option.estimatedBytes))
        }
        guard let chosen = wanted.map({ label in video.qualities.first { $0.label == label } }) ?? video.qualities.first else {
            throw DownloadError.noPlayableFormat
        }
        print("Downloading \(chosen.label)...")
        let printed = Locked(-1)
        let saved = try await engine.download(video, quality: chosen) { progress in
            let step: Int
            switch progress.phase {
            case let .waiting(until): step = -2; print("  waiting until \(until) for YouTube's preroll time")
            case .downloading: step = Int(progress.fraction * 10)
            case .combining: step = 100
            case .importing: step = 101
            }
            guard printed.exchange(step) != step else { return }
            switch progress.phase {
            case .downloading: print("  \(step * 10)% of \(size(progress.totalBytes))")
            case .combining: print("  combining picture and sound")
            case .importing: print("  adding to the library")
            case .waiting: break
            }
        }
        let seconds = Date().timeIntervalSince(started)
        let file = library.mediaURL(for: saved)
        let asset = AVURLAsset(url: file)
        let (duration, playable) = try await asset.load(.duration, .isPlayable)
        print("Saved:     \(saved.title), \(String(format: "%.1f", saved.duration)) s, \(size(saved.byteCount))")
        print("Source:    \(saved.sourceURL?.absoluteString ?? "none")")
        for track in try await asset.load(.tracks) {
            let (formats, natural) = try await track.load(.formatDescriptions, .naturalSize)
            let codec = formats.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "?"
            let dimensions = track.mediaType == .video ? " \(Int(natural.width))x\(Int(natural.height))" : ""
            print("Track:     \(track.mediaType.rawValue) \(codec)\(dimensions)")
        }
        print("Playable:  \(playable), \(String(format: "%.2f", duration.seconds)) s")
        print("Took:      \(String(format: "%.1f", seconds)) s, \(size(Int64(Double(saved.byteCount) / max(seconds, 0.001))))/s")
        let excluded = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        print("Backups:   " + (excluded.isExcludedFromBackup == true ? "excluded" : "NOT excluded"))
    }

    private static func size(_ bytes: Int64?) -> String {
        bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "size unknown"
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "\(code)"
    }
}

private final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    /// Stores `newValue` and returns the previous value.
    func exchange(_ newValue: Value) -> Value {
        lock.withLock {
            defer { value = newValue }
            return value
        }
    }
}
