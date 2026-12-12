import AVFoundation
import Foundation

/// Combines a picture-only and a sound-only stream into one movie without re-encoding, using an
/// `AVMutableComposition` and a passthrough `AVAssetExportSession`.
enum MediaMuxer {
    struct Inspection: Sendable {
        let duration: Double
        let hasVideo: Bool
        let hasAudio: Bool
        let isPlayable: Bool
    }

    struct Combined: Sendable {
        let file: URL
        /// What could not be read when the streams' stated durations were checked. Those streams
        /// were left as they were.
        let notes: [String]
    }

    /// Writes `base` plus `.mp4`, or `.mov` when MP4 can't carry the streams, and returns that file.
    /// A fragmented stream first has the durations its `moov` states set to zero, in place (see
    /// `FragmentedMP4`), so AVFoundation reads its real length.
    static func combine(video: URL, audio: URL, into base: URL) async throws -> Combined {
        var notes: [String] = []
        for (name, url) in [("picture", video), ("sound", audio)] {
            if case let .unreadable(reason) = FragmentedMP4.clearDeclaredDurations(in: url) {
                notes.append("The \(name) stream's structure was left as it was: \(reason)")
            }
        }
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        let videoTrack: AVAssetTrack
        let audioTrack: AVAssetTrack
        do {
            // AVFoundation's own `load(.tracks)`, whose continuation is in its Swift overlay, rather
            // than the imported `loadTracks(withMediaType:)`, whose continuation the compiler makes in
            // this module: that one crashed the Mac test host on macOS 15, resumed from AVFoundation's
            // completion queue (see Loudness.measureHere).
            guard let picture = try await videoAsset.load(.tracks).first(where: { $0.mediaType == .video }) else {
                throw DownloadError.couldNotCombine(detail: "The picture stream has no video track.")
            }
            guard let sound = try await audioAsset.load(.tracks).first(where: { $0.mediaType == .audio }) else {
                throw DownloadError.couldNotCombine(detail: "The sound stream has no audio track.")
            }
            videoTrack = picture
            audioTrack = sound
        } catch let error as DownloadError {
            throw error
        } catch {
            throw DownloadError.couldNotCombine(detail: "The streams could not be read: \(error.localizedDescription)")
        }
        let (videoRange, transform) = try await videoTrack.load(.timeRange, .preferredTransform)
        let audioRange = try await audioTrack.load(.timeRange)
        let composition = AVMutableComposition()
        guard let pictureTrack = composition.addMutableTrack(withMediaType: .video,
                                                             preferredTrackID: kCMPersistentTrackID_Invalid),
              let soundTrack = composition.addMutableTrack(withMediaType: .audio,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw DownloadError.couldNotCombine(detail: "The composition could not add its tracks.")
        }
        do {
            try pictureTrack.insertTimeRange(videoRange, of: videoTrack, at: .zero)
            try soundTrack.insertTimeRange(audioRange, of: audioTrack, at: .zero)
        } catch {
            throw DownloadError.couldNotCombine(detail: "The streams could not be combined: \(error.localizedDescription)")
        }
        pictureTrack.preferredTransform = transform
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw DownloadError.couldNotCombine(detail: "No passthrough export is available for these streams.")
        }
        let fileType: AVFileType = export.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        let output = base.appendingPathExtension(fileType == .mp4 ? "mp4" : "mov")
        try? FileManager.default.removeItem(at: output)
        export.shouldOptimizeForNetworkUse = true
        do {
            try await run(export, to: output, as: fileType)
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: output)
            if (error as NSError).domain == AVFoundationErrorDomain,
               (error as NSError).code == AVError.Code.diskFull.rawValue {
                throw DownloadError.notEnoughSpace(needed: VideoLibrary.fileSize(video) + VideoLibrary.fileSize(audio),
                                                   available: 0)
            }
            throw DownloadError.couldNotCombine(detail: error.localizedDescription)
        }
        return Combined(file: output, notes: notes)
    }

    /// Length, presence of a picture and of sound, and playability on this device, read from the
    /// file itself.
    static func inspect(_ url: URL) async throws -> Inspection {
        let asset = AVURLAsset(url: url)
        let (duration, playable, tracks) = try await asset.load(.duration, .isPlayable, .tracks)
        // `load(.tracks)`, not `loadTracks(withMediaType:)`: see `combine`.
        let hasVideo = tracks.contains { $0.mediaType == .video }
        let hasAudio = tracks.contains { $0.mediaType == .audio }
        return Inspection(duration: duration.seconds.isFinite ? duration.seconds : 0, hasVideo: hasVideo,
                          hasAudio: hasAudio, isPlayable: playable)
    }

    private static func run(_ export: AVAssetExportSession, to url: URL, as fileType: AVFileType) async throws {
        if #available(iOS 18, macOS 15, *) {
            try await export.export(to: url, as: fileType)
            return
        }
        export.outputURL = url
        export.outputFileType = fileType
        let session = UncheckedSendable(export)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let once = Once()
                session.value.exportAsynchronously { if once.claim() { continuation.resume() } }
            }
        } onCancel: {
            session.value.cancelExport()
        }
        switch export.status {
        case .completed: return
        case .cancelled: throw CancellationError()
        default: throw export.error ?? DownloadError.couldNotCombine(detail: "The export did not finish.")
        }
    }
}

/// Carries an SDK object without a Sendable annotation into a closure that only uses it from one
/// place at a time.
struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Lets a completion handler resume its continuation once, even if the framework calls it twice,
/// as `AVAssetWriter.finishWriting` does on macOS 15 for writers that deliver segments.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    /// True the first time only.
    func claim() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}
