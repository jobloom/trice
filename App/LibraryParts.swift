import SwiftUI
import TriceCore
import UniformTypeIdentifiers

/// SwiftUI's `State`, under a name that only the property wrapper has. In the macOS 27 SDK,
/// `@State` is also a macro, and its plugin comes only with Xcode, so the Command Line Tools
/// (`make app`) can't build a view that writes `@State`. The files the Mac app compiles write
/// `@ViewState`, the same `State` that earlier SDKs have; `make check` keeps it that way.
typealias ViewState<Value> = SwiftUI.State<Value>

extension UTType {
    /// SRT and WebVTT files, by their extensions, for the Open panel and the Files picker.
    static let subtitleFiles: [UTType] = SubtitleFile.extensions.sorted().compactMap { UTType(filenameExtension: $0) }
}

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
    /// Where the row's picture comes from: the item's artwork, or its video's frame, made once.
    let thumbnails: ThumbnailCache?
    let isMissing: Bool
    /// The item in the player: marked, so it can be found while browsing.
    var isPlaying = false
    /// A video watched to the end, or marked as watched: it has a check mark.
    var isWatched = false
    /// The item's folder, in lists that show several folders.
    var folderName: String? = nil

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
                if isMissing {
                    RoundedRectangle(cornerRadius: 10).fill(.indigo.opacity(0.12))
                    Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange)
                } else {
                    ItemThumbnail(video: video, thumbnails: thumbnails, maxPixels: ItemThumbnail.rowPixels,
                                  placeholder: video.isAudio ? "music.note" : "play.fill")
                }
            }
            .frame(width: thumbnailSize.width, height: thumbnailSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(video.title).font(titleFont).lineLimit(2)
                    if isWatched {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).imageScale(.small)
                            .help("Watched")
                    }
                    if isPlaying {
                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint).imageScale(.small)
                            .accessibilityLabel("Now playing")
                    }
                }
                if isMissing {
                    Text("Not on \(ThisDevice.name). Re-import or remove it.").font(.caption).foregroundStyle(.orange)
                } else {
                    Text(Self.caption(of: video, folderName: folderName)).font(.caption).foregroundStyle(.secondary)
                }
                if video.position > 0 {
                    ProgressView(value: video.progress).accessibilityLabel("Playback progress")
                    Text("Resume at \(TimeSlider.time(video.position))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 6)
        // One element, read as a sentence: title, folder, length, size and progress.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenDescription)
    }
}

extension VideoRow {
    /// The line below the title: the artist or channel, the folder in lists that show several, the
    /// length as "3:24", or "1:02:05" from an hour on, and the size of Trice's copy.
    static func caption(of video: Video, folderName: String?) -> String {
        ([video.channel, folderName, TimeSlider.time(video.duration),
          ByteCountFormatter.string(fromByteCount: video.byteCount, countStyle: .file)] as [String?])
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Read as a sentence, with times in words: "Midnight Hills, now playing, Unfiled, 5 minutes,
    /// 12 seconds, 222 KB, 62 percent watched, resume at 3 minutes, 13 seconds", or "Ocean Hours,
    /// watched, with subtitles, …".
    var spokenDescription: String {
        Self.spokenDescription(of: video, isPlaying: isPlaying, isWatched: isWatched, isMissing: isMissing,
                               folderName: folderName)
    }

    /// An item read as a sentence, as its row and its grid cell read it.
    static func spokenDescription(of video: Video, isPlaying: Bool, isWatched: Bool, isMissing: Bool,
                                  folderName: String?) -> String {
        var parts = [video.title]
        if isPlaying { parts.append("now playing") }
        if isWatched { parts.append("watched") }
        if !video.subtitles.isEmpty { parts.append("with subtitles") }
        if isMissing {
            parts.append("not on \(ThisDevice.name)")
        } else {
            parts += [video.channel, folderName, TimeSlider.spoken(video.duration),
                      ByteCountFormatter.string(fromByteCount: video.byteCount, countStyle: .file)].compactMap { $0 }
        }
        if video.position > 0 {
            parts.append("\(Int((video.progress * 100).rounded())) percent watched, resume at " + TimeSlider.spoken(video.position))
        }
        return parts.joined(separator: ", ")
    }
}

/// An item's picture from the library's thumbnails (#9, P1-4): its artwork, such as a download's
/// YouTube thumbnail, or else the frame made once from its video a tenth of the way in, read at
/// `maxPixels` and kept in memory. It shows at once when it is in memory, as when a row scrolls back
/// into view, and otherwise as soon as it is read, in the background; until then, and for a sound
/// file without artwork, a symbol.
struct ItemThumbnail: View {
    let video: Video
    let thumbnails: ThumbnailCache?
    /// The longest side the picture is read at, in pixels.
    let maxPixels: Int
    var placeholder = "play.fill"
    var cornerRadius: CGFloat = 10
    var symbolFont: Font = .body
    /// The picture read for an item; it is not shown for another one.
    @ViewState private var loaded: Loaded?

    private struct Loaded {
        let id: UUID
        let image: CGImage
    }

    #if os(macOS)
    /// A row's picture, 72 points wide on a Retina display, and a grid cell's or the player's.
    static let rowPixels = 160
    #else
    /// A row's picture, 96 points wide at three pixels a point, and a grid cell's or the player's.
    static let rowPixels = 288
    #endif
    static let largePixels = 640

    var body: some View {
        let image = loaded?.id == video.id ? loaded?.image : thumbnails?.cached(video, maxPixels: maxPixels)
        // The shape takes the space offered; the picture fills it and is cut to it, whatever its own
        // shape, so a wide frame never spills over what is next to a square one.
        RoundedRectangle(cornerRadius: cornerRadius).fill(.indigo.opacity(0.12))
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: placeholder).font(symbolFont).foregroundStyle(.indigo)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
            .task(id: video.id) {
                guard let thumbnails, thumbnails.cached(video, maxPixels: maxPixels) == nil else { return }
                guard let image = await thumbnails.image(for: video, maxPixels: maxPixels), !Task.isCancelled else { return }
                loaded = Loaded(id: video.id, image: image)
            }
    }
}

/// The running import, with its progress and a Cancel button.
struct ImportProgressBar: View {
    let status: ImportStatus
    let cancel: () -> Void

    private var text: String {
        let what = status.count > 1 ? "Importing \(status.index) of \(status.count): \(status.name)" : "Importing \(status.name)"
        let waiting = status.waiting == 0 ? "" : status.waiting == 1 ? " · 1 more file waiting" : " · \(status.waiting) more files waiting"
        return what + " into " + (status.folderName.map { "“\($0)”" } ?? "Unfiled") + waiting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(text)
                    .font(.footnote).lineLimit(2)
                Spacer()
                Button("Cancel", action: cancel).font(.footnote)
            }
            ProgressView(value: status.fraction).accessibilityLabel("Import progress")
        }
        .padding().background(.bar)
    }
}
