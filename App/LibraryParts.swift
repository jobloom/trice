import AVFoundation
import SwiftUI
import TriceCore

/// Views the iPhone, iPad and Mac libraries share.
enum ThisDevice {
    #if os(macOS)
    static let name = "this Mac"
    #else
    static let name = "this device"
    #endif
}

/// Shown instead of the player when Trice's copy of a video is not on this device.
struct MissingVideoView: View {
    let video: Video
    let canChange: Bool
    let reimport: () -> Void
    let remove: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Not on \(ThisDevice.name)", systemImage: "exclamationmark.icloud")
        } description: {
            Text("Trice’s copy of “\(video.title)” isn’t on \(ThisDevice.name). Copies aren’t included in backups, "
                 + "so this happens after restoring one. Re-import the file to keep its name and progress, or remove it.")
        } actions: {
            if canChange {
                Button("Re-import…", action: reimport).buttonStyle(.borderedProminent)
                Button("Remove from library", role: .destructive, action: remove)
            }
        }
        .navigationTitle(video.title)
    }
}

struct VideoRow: View {
    let video: Video
    let url: URL?
    let isMissing: Bool
    @State private var thumbnail: CGImage?

    #if os(macOS)
    private let thumbnailSize = CGSize(width: 72, height: 48)
    private let titleFont = Font.body
    #else
    private let thumbnailSize = CGSize(width: 96, height: 64)
    private let titleFont = Font.headline
    #endif

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(.indigo.opacity(0.12))
                if isMissing {
                    Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange)
                } else if let thumbnail {
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: "play.fill").foregroundStyle(.indigo)
                }
            }
            .frame(width: thumbnailSize.width, height: thumbnailSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(video.title).font(titleFont).lineLimit(2)
                if isMissing {
                    Text("Not on \(ThisDevice.name). Re-import or remove it.").font(.caption).foregroundStyle(.orange)
                } else {
                    Text("\(Duration.seconds(video.duration).formatted(.time(pattern: .hourMinuteSecond))) · \(ByteCountFormatter.string(fromByteCount: video.byteCount, countStyle: .file))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if video.position > 0 {
                    ProgressView(value: video.progress).accessibilityLabel("Playback progress")
                    Text("Resume at \(Duration.seconds(video.position).formatted(.time(pattern: .hourMinuteSecond)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 6)
        .task(id: isMissing ? nil : video.id) {
            guard !isMissing, let url else { return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 180)
            if let frame = try? await generator.image(at: .zero), !Task.isCancelled {
                thumbnail = frame.image
            }
        }
    }
}

/// The running import, with its progress and a Cancel button.
struct ImportProgressBar: View {
    let status: ImportStatus
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(status.count > 1 ? "Importing \(status.index) of \(status.count): \(status.name)"
                                      : "Importing \(status.name)")
                    .font(.footnote).lineLimit(2)
                Spacer()
                Button("Cancel", action: cancel).font(.footnote)
            }
            ProgressView(value: status.fraction).accessibilityLabel("Import progress")
        }
        .padding().background(.bar)
    }
}
