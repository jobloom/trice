import SwiftUI
import TriceCore

/// Player views the iPhone, iPad and Mac apps share: the transport bar, Up Next, the end of the
/// queue, the music panel and artwork.
extension LibraryModel {
    /// "3 of 12": where the item playing is in its queue, with "· 2 next" for the items put in with
    /// Play Next and Add to Queue still to play.
    var queuePosition: String? {
        guard let queue else { return nil }
        let added = queue.added.isEmpty ? nil : "\(queue.added.count) next"
        let place = queue.items.count > 1 ? "\(queue.currentIndex + 1) of \(queue.items.count)" : nil
        let parts = [place, added].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The item set aside, while there is one.
    var setAsideVideo: Video? {
        setAside.flatMap { aside in videos.first { $0.id == aside.item } }
    }

    /// "Resume Music" or "Resume Video", for what was set aside.
    var resumeTitle: String {
        setAside?.kind == .video ? "Resume Video" : "Resume Music"
    }

    /// What the sleep timer says: "Stops at 23:40", "Stops after this item", or nil while it is off.
    var sleepTimerDescription: String? {
        switch sleepTimer {
        case let .at(date): "Stops at " + date.formatted(date: .omitted, time: .shortened)
        case .endOfItem: "Stops after this item"
        case nil: nil
        }
    }
}

extension SleepTimer {
    /// "15 Minutes", "1 Hour", "1 Hour 30 Minutes".
    static func title(minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        let hourText = hours == 1 ? "1 Hour" : "\(hours) Hours"
        let minuteText = rest == 1 ? "1 Minute" : "\(rest) Minutes"
        if hours == 0 { return minuteText }
        return rest == 0 ? hourText : hourText + " " + minuteText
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
            if model.setAside != nil { ResumeButton(model: model) }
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
                SleepTimerMenu(model: model)
                playingNext
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
        #else
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                if !video.isAudio {
                    Text(video.title).font(.headline).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if let position = model.queuePosition {
                    // The music panel above names the song and its artist.
                    Text(position).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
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
            HStack(spacing: 16) {
                Toggle("Play next automatically", isOn: playsNext)
                    .accessibilityIdentifier("play-next-automatically")
                SleepTimerMenu(model: model)
                    .labelStyle(.iconOnly)
                playingNext
                    .labelStyle(.iconOnly)
            }
            .font(.footnote)
            if model.setAside != nil { ResumeButton(model: model) }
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

    /// Playing Next: the items put in with Play Next and Add to Queue, then the rest of the list.
    private var playingNext: some View {
        Button("Playing Next", systemImage: "list.bullet") { model.showsQueue.toggle() }
            .onOff(model.showsQueue)
            .help("What plays next (⌥⌘U)")
            .accessibilityIdentifier("playing-next")
            .popover(isPresented: $model.showsQueue, arrowEdge: .top) { QueueView(model: model) }
            // Closed with the player, so it doesn't open again by itself when something plays next.
            .onDisappear { model.showsQueue = false }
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
        HStack(spacing: 12) {
            Label("End of “\(model.queue.map { model.title(of: $0.scope) } ?? "the list")”", systemImage: "checkmark.circle")
            if model.setAside != nil {
                Button(model.resumeTitle) { model.resumeSetAside() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("resume-set-aside")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .padding(20)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("end-of-queue")
    }
}

/// Resume Music or Resume Video, with what was set aside: its title and where it stopped.
struct ResumeButton: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        if let video = model.setAsideVideo {
            Button { model.resumeSetAside() } label: {
                Label(model.resumeTitle, systemImage: model.setAside?.kind == .video ? "play.rectangle" : "music.note")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.bordered)
            .help("\(model.resumeTitle): “\(video.title)” from \(TimeSlider.time(model.setAside?.position ?? 0))")
            .accessibilityHint("Plays “\(video.title)” on from where it stopped")
            .accessibilityIdentifier("resume-set-aside")
        }
    }
}

/// What was set aside while the other kind plays: its picture, its title and where it stopped,
/// with Resume and Close. The mini players show it below what plays.
struct SetAsideRow: View {
    @ObservedObject var model: LibraryModel
    var compact = false

    var body: some View {
        if let aside = model.setAside, let video = model.setAsideVideo {
            HStack(spacing: 10) {
                ItemPicture(model: model, video: video, placeholder: video.isAudio ? "music.note" : "film")
                    .frame(width: compact ? 32 : 40, height: compact ? 32 : 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(video.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("Paused at \(TimeSlider.time(aside.position)) · " + (aside.kind == .music ? "Music" : "Video"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(model.resumeTitle, systemImage: "play.fill") { model.resumeSetAside() }
                    .labelStyle(.titleAndIcon)
                    .accessibilityIdentifier("resume-set-aside")
                Button("Close", systemImage: "xmark") { model.closeSetAside() }
                    .labelStyle(.iconOnly)
                    .help("Close “\(video.title)” without playing it")
                    .accessibilityLabel("Close \(aside.kind == .music ? "the music" : "the video") set aside")
            }
            .buttonStyle(.borderless)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(aside.kind == .music ? "Music" : "Video") set aside: \(video.title), paused at "
                                + TimeSlider.spoken(aside.position))
            .accessibilityIdentifier("set-aside")
        }
    }
}

/// The sleep timer: off, a time, or the end of the item playing. Its label is a moon, filled while
/// the timer is set, with when it stops.
struct SleepTimerMenu: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        Menu {
            SleepTimerChoices(model: model)
        } label: {
            Label(model.sleepTimerDescription ?? "Sleep Timer", systemImage: model.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(model.sleepTimer == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
        .help(model.sleepTimerDescription ?? "Sleep timer")
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(model.sleepTimerDescription ?? "Off")
        .accessibilityIdentifier("sleep-timer")
    }
}

/// The sleep timer's choices, for its menus: Off, the times, and Stop After Current Item.
struct SleepTimerChoices: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        Button("Off") { model.setSleepTimer(after: nil) }
            .disabled(model.sleepTimer == nil)
        Divider()
        ForEach(SleepTimer.minutes, id: \.self) { minutes in
            Button(SleepTimer.title(minutes: minutes)) { model.setSleepTimer(after: .seconds(minutes * 60)) }
        }
        Divider()
        Toggle("Stop After Current Item", isOn: Binding(get: { model.sleepTimer == .endOfItem },
                                                        set: { model.setStopsAfterCurrentItem($0) }))
            .disabled(model.nowPlaying == nil)
    }
}

/// An item without a picture: its artwork, title, channel and where it is. On an iPhone in landscape
/// the artwork goes beside the rest, which would leave it no height above.
struct MusicPanel: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var playback: Playback
    let video: Video
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    var body: some View {
        #if os(iOS)
        if verticalSizeClass == .compact { wide } else { tall }
        #else
        tall
        #endif
    }

    private var tall: some View {
        VStack(spacing: 18) {
            ItemPicture(model: model, video: video, placeholder: "music.note")
                .frame(maxWidth: 320, maxHeight: 320)
                .aspectRatio(1, contentMode: .fit)
            details
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var wide: some View {
        HStack(spacing: 28) {
            ItemPicture(model: model, video: video, placeholder: "music.note")
                .frame(maxWidth: 240, maxHeight: 240)
                .aspectRatio(1, contentMode: .fit)
            details
        }
        .padding(.horizontal, 30).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var details: some View {
        VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text(video.title).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(3)
                if let channel = video.channel { Text(channel).foregroundStyle(.secondary) }
            }
            // The player's own controls are out of sight here, skip buttons included: these skip as
            // far as Settings says.
            HStack(alignment: .top, spacing: 16) {
                Button(Shortcuts.skipBackTitle(seconds: model.skipInterval), systemImage: "gobackward.\(model.skipInterval)") {
                    model.skipBack()
                }
                .accessibilityIdentifier("skip-back")
                TimeSlider(model: model, playback: playback)
                Button(Shortcuts.skipForwardTitle(seconds: model.skipInterval), systemImage: "goforward.\(model.skipInterval)") {
                    model.skipForward()
                }
                .accessibilityIdentifier("skip-forward")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.title2)
            .frame(maxWidth: 560)
        }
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
                .accessibilityValue("\(Self.spoken(clock.elapsed)) of \(Self.spoken(playback.duration))")
            HStack {
                Text(Self.time(clock.elapsed))
                Spacer()
                Text("-" + Self.time(max(0, playback.duration - clock.elapsed)))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    /// "3:24", or "1:02:05" from an hour on.
    static func time(_ seconds: Double) -> String {
        let pattern: Duration.TimeFormatStyle.Pattern = seconds >= 3600 ? .hourMinuteSecond : .minuteSecond
        return Duration.seconds(seconds.isFinite ? seconds : 0).formatted(.time(pattern: pattern))
    }

    /// "3 minutes, 24 seconds", as VoiceOver says a time.
    static func spoken(_ seconds: Double) -> String {
        Duration.seconds((seconds.isFinite ? max(0, seconds) : 0).rounded())
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}

/// An item's picture: its artwork, or else a frame from its video, which is made in the background
/// the first time and kept; a symbol until there is one. Read at its size from the library's
/// thumbnails, like the rows'.
struct ItemPicture: View {
    @ObservedObject var model: LibraryModel
    let video: Video
    var placeholder = "film"

    var body: some View {
        ItemThumbnail(video: video, thumbnails: model.thumbnails, maxPixels: ItemThumbnail.largePixels,
                      placeholder: placeholder, cornerRadius: 12, symbolFont: .largeTitle)
    }
}
