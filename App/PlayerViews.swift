import SwiftUI
import TriceCore

/// Player views the iPhone, iPad and Mac apps share: the transport bar, Up Next, the end of the
/// queue, the music panel and artwork.
extension LibraryModel {
    /// "3 of 12": where the item playing is in its queue.
    var queuePosition: String? {
        guard let queue, queue.items.count > 1 else { return nil }
        return "\(queue.currentIndex + 1) of \(queue.items.count)"
    }
}

extension RepeatMode {
    var title: String {
        switch self {
        case .off: "Off"
        case .all: "All"
        case .one: "One"
        }
    }

    var systemImage: String { self == .one ? "repeat.1" : "repeat" }
}

/// Previous, play or pause and next for the queue, the item and where it is in the queue, and for
/// the queue's list Shuffle, Repeat and "Play next automatically".
struct TransportBar: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var playback: Playback
    let video: Video

    private var subtitle: String {
        let source = video.channel ?? model.folder(video.folderID)?.name ?? "Unfiled"
        return ([source] + [model.queuePosition].compactMap { $0 }).joined(separator: " · ")
    }

    var body: some View {
        #if os(macOS)
        HStack(spacing: 16) {
            HStack(spacing: 20) { previous; playPause.font(.title2); next }
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(video.title).font(.headline).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            // Each choice looks the same: grey while off, in the tint while on.
            HStack(spacing: 14) {
                shuffle
                repeatButton
                Button("Play Next Automatically", systemImage: "play.square.stack") {
                    model.setPlaysNextAutomatically(!model.playbackSettings.playsNextAutomatically)
                }
                .onOff(model.playbackSettings.playsNextAutomatically)
                .help("Play the next item when this one ends")
                .accessibilityIdentifier("play-next-automatically")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
        #else
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                Text(video.title).font(.headline).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack {
                shuffle
                Spacer()
                previous
                Spacer()
                playPause.font(.largeTitle)
                Spacer()
                next
                Spacer()
                repeatButton
            }
            .font(.title2)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            Toggle("Play next automatically", isOn: playsNext)
                .font(.footnote)
                .accessibilityIdentifier("play-next-automatically")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
        #endif
    }

    private var previous: some View {
        Button("Previous", systemImage: "backward.end.fill") { model.previous() }
            .help("The item before, or this one from the start after 3 seconds (⌘←)")
            .accessibilityIdentifier("previous-item")
    }

    private var playPause: some View {
        Button(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill") {
            model.playPause()
        }
        .help("Play or pause (Space)")
        .accessibilityIdentifier("play-pause")
    }

    private var next: some View {
        Button("Next", systemImage: "forward.end.fill") { model.next() }
            .disabled(!model.canGoNext)
            .help("The next item in the list (⌘→)")
            .accessibilityIdentifier("next-item")
    }

    /// A button like Repeat's, so Shuffle off looks like Repeat off.
    private var shuffle: some View {
        Button("Shuffle", systemImage: "shuffle") { model.setShuffle(!model.playbackSettings.shuffle) }
            .onOff(model.playbackSettings.shuffle)
            .help("Shuffle this list")
            .accessibilityIdentifier("shuffle")
    }

    private var repeatButton: some View {
        Button("Repeat: \(model.playbackSettings.repeatMode.title)", systemImage: model.playbackSettings.repeatMode.systemImage) {
            model.cycleRepeat()
        }
        .onOff(model.playbackSettings.repeatMode != .off)
        .help("Repeat: \(model.playbackSettings.repeatMode.title) (⌘R)")
        .accessibilityIdentifier("repeat")
    }

    private var playsNext: Binding<Bool> {
        Binding(get: { model.playbackSettings.playsNextAutomatically }, set: { model.setPlaysNextAutomatically($0) })
    }
}

private extension View {
    /// A choice of the transport bar, Shuffle, Repeat or Play Next Automatically: grey while off and
    /// in the tint while on, with its state told to VoiceOver.
    func onOff(_ on: Bool) -> some View {
        foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .accessibilityValue(on ? "On" : "Off")
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A finished video's next item: "Up next in 5" counting down, or waiting, with Play Now and, while
/// it counts down, Cancel.
struct UpNextCard: View {
    @ObservedObject var model: LibraryModel
    let upNext: UpNext

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ItemPicture(model: model, video: upNext.video, placeholder: upNext.video.isAudio ? "music.note" : "film")
                .frame(width: 128, height: 72)
            VStack(alignment: .leading, spacing: 6) {
                if let start = upNext.startsAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("Up next in \(max(0, Int(start.timeIntervalSince(context.date).rounded(.up))))")
                            .font(.caption.bold()).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Up next").font(.caption.bold()).foregroundStyle(.secondary)
                }
                Text(upNext.video.title).font(.headline).lineLimit(2)
                HStack {
                    Button("Play Now") { model.playUpNext() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("play-up-next")
                    if upNext.startsAt != nil {
                        Button("Cancel") { model.cancelUpNext() }
                            .accessibilityIdentifier("cancel-up-next")
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("up-next")
    }
}

/// The end of the queue with Repeat off.
struct EndOfQueueCard: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        Label("End of “\(model.queue.map { model.title(of: $0.scope) } ?? "the list")”", systemImage: "checkmark.circle")
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .padding(20)
            .accessibilityIdentifier("end-of-queue")
    }
}

/// An item without a picture: its artwork, title, channel and where it is.
struct MusicPanel: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var playback: Playback
    let video: Video

    var body: some View {
        VStack(spacing: 18) {
            ItemPicture(model: model, video: video, placeholder: "music.note")
                .frame(maxWidth: 320, maxHeight: 320)
                .aspectRatio(1, contentMode: .fit)
            VStack(spacing: 4) {
                Text(video.title).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(3)
                if let channel = video.channel { Text(channel).foregroundStyle(.secondary) }
            }
            TimeSlider(model: model, playback: playback).frame(maxWidth: 480)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The item's position, which can be dragged, with the time played and left.
struct TimeSlider: View {
    let model: LibraryModel
    let playback: Playback
    @ObservedObject var clock: PlaybackClock

    init(model: LibraryModel, playback: Playback) {
        self.model = model
        self.playback = playback
        clock = playback.clock
    }

    var body: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(get: { min(clock.elapsed, playback.duration) }, set: { model.seek(to: $0) }),
                   in: 0...max(playback.duration, 1))
                .accessibilityLabel("Position")
                .accessibilityValue(Self.time(clock.elapsed))
            HStack {
                Text(Self.time(clock.elapsed))
                Spacer()
                Text("-" + Self.time(max(0, playback.duration - clock.elapsed)))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    static func time(_ seconds: Double) -> String {
        let pattern: Duration.TimeFormatStyle.Pattern = seconds >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(seconds.isFinite ? seconds : 0).formatted(.time(pattern: pattern))
    }
}

/// An item's picture: its artwork, or else a frame from its video, which is made in the background
/// the first time and kept; a symbol until there is one.
struct ItemPicture: View {
    @ObservedObject var model: LibraryModel
    let video: Video
    var placeholder = "film"
    /// The picture found for an item; it is not shown for another one.
    @ViewState private var found: (id: UUID, url: URL?)?

    var body: some View {
        ArtworkThumbnail(url: found?.id == video.id ? found?.url : model.artworkURL(for: video), placeholder: placeholder)
            .task(id: video.id) {
                let url = await model.picture(for: video)
                found = (video.id, url)
            }
    }
}

/// An item's artwork, or a symbol while there is none.
struct ArtworkThumbnail: View {
    let url: URL?
    var placeholder = "music.note"

    var body: some View {
        // The shape takes the space offered; the picture fills it and is cut to it, whatever its own
        // shape, so a wide frame never spills over what is next to a square thumbnail.
        RoundedRectangle(cornerRadius: 12).fill(.indigo.opacity(0.15))
            .overlay {
                if let url {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        symbol
                    }
                } else {
                    symbol
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }

    private var symbol: some View {
        Image(systemName: placeholder).font(.largeTitle).foregroundStyle(.indigo)
    }
}
