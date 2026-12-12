import SwiftUI
import TriceCore

/// Settings (#9, P1-9): Trice > Settings… (⌘,) on the Mac, a sheet from the library on iPhone and
/// iPad. Playback: whether a finished video plays the next one, how far a skip goes and Even
/// Loudness. Downloads: what a download saves for each kind of folder, the video quality it starts
/// with and, on iPhone and iPad, whether it may use cellular data. Each choice is kept at once.
struct SettingsView: View {
    @ObservedObject var model: LibraryModel
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        #if os(macOS)
        TabView {
            Form { playback }
                .padding(20)
                .tabItem { Label("Playback", systemImage: "play.circle") }
            Group {
                if let downloads = model.downloads {
                    Form { DownloadDefaultsSettings(downloads: downloads) }
                } else {
                    unavailable
                }
            }
            .padding(20)
            .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
        }
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .background(SettingsWindow.Marker())
        #else
        NavigationStack {
            Form {
                Section("Playback") { playback }
                if let downloads = model.downloads {
                    Section("Downloads") { DownloadDefaultsSettings(downloads: downloads) }
                } else {
                    Section("Downloads") { unavailable }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settings-done")
                }
            }
        }
        #endif
    }

    @ViewBuilder private var playback: some View {
        SettingsRow(title: "Up Next", note: "A finished video counts down five seconds, then the next one plays; off, "
                    + "the next one waits for Play. Music always plays on. A list keeps its own Play Next "
                    + "Automatically once you change it for that list while it plays.") {
            Toggle("Play next video automatically", isOn: Binding(get: { model.playsNextVideoAutomatically },
                                                                   set: { model.setPlaysNextVideoAutomatically($0) }))
                .accessibilityIdentifier("settings-play-next-video")
        }
        SettingsRow(title: "Skips", note: skipNote) {
            Picker("Skip back and forward", selection: Binding(get: { model.skipInterval }, set: { model.setSkipInterval($0) })) {
                ForEach(SkipInterval.choices, id: \.self) { seconds in
                    Text("\(seconds) seconds").tag(seconds)
                }
            }
            .settingsPicker()
            .accessibilityIdentifier("settings-skip-interval")
        }
        SettingsRow(title: "Loudness", note: "Songs and videos louder than YouTube's loudness are turned down to it; "
                    + "your own volume stays as you set it.") {
            Toggle("Even Loudness", isOn: Binding(get: { model.evenLoudness }, set: { model.setEvenLoudness($0) }))
                .accessibilityIdentifier("settings-even-loudness")
        }
    }

    private var skipNote: String {
        #if os(macOS)
        "← and →, Controls > Skip Back and Skip Forward, and the buttons of a song without a picture. "
            + "The player's own skip buttons go 15 seconds."
        #else
        "The buttons of a song without a picture. The player's own skip buttons go 10 seconds."
        #endif
    }

    private var unavailable: some View {
        Text(model.isReadOnly
             ? "This library was saved by a newer version of Trice, so it can't take downloads."
             : "YouTube downloads are unavailable until the library is open.")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("settings-downloads-unavailable")
    }
}

/// What a download saves unless it is changed in the download sheet: the sound alone or the video for
/// each kind of folder, the video quality, and on iPhone and iPad whether cellular data may be used.
private struct DownloadDefaultsSettings: View {
    @ObservedObject var downloads: DownloadsModel

    var body: some View {
        SettingsRow(title: "Music folders", note: nil) {
            Picker("Download into a Music folder", selection: $downloads.defaults.musicAudioOnly) {
                Text("Audio only").tag(true)
                Text("Video").tag(false)
            }
            .settingsPicker()
            .accessibilityIdentifier("settings-music-download")
        }
        SettingsRow(title: "Video folders", note: "Unfiled too. Audio only saves YouTube's AAC sound as M4A, about 1 MB a "
                    + "minute, without the picture.") {
            Picker("Download into a Video folder", selection: $downloads.defaults.videoAudioOnly) {
                Text("Video").tag(false)
                Text("Audio only").tag(true)
            }
            .settingsPicker()
            .accessibilityIdentifier("settings-video-download")
        }
        SettingsRow(title: "Video quality", note: "A video starts with it, or with the best one below it when it doesn't "
                    + "have it. A quality you choose when downloading becomes the new one.") {
            Picker("Video quality", selection: quality) {
                Text("Best available").tag(Int?.none)
                ForEach(resolutions, id: \.self) { resolution in
                    Text(resolution == 2160 ? "2160p (4K)" : "\(resolution)p").tag(Int?.some(resolution))
                }
            }
            .settingsPicker()
            .accessibilityIdentifier("settings-video-quality")
        }
        #if os(iOS)
        SettingsRow(title: "Cellular", note: "When this is off, downloads wait for Wi-Fi. It applies to downloads you "
                    + "start or resume.") {
            Toggle("Download over cellular", isOn: $downloads.allowsCellular)
                .accessibilityIdentifier("settings-cellular")
        }
        #endif
    }

    /// The quality chosen last, by its resolution: "1080p60 HDR" chosen in the sheet shows as 1080p.
    private var quality: Binding<Int?> {
        Binding(get: { downloads.defaults.quality.flatMap(DownloadQuality.resolution(ofLabel:)) },
                set: { downloads.defaults.quality = $0.map { "\($0)p" } })
    }

    /// Settings' resolutions, with the one chosen last if it is another.
    private var resolutions: [Int] {
        let chosen = downloads.defaults.quality.flatMap(DownloadQuality.resolution(ofLabel:))
        return Set(DownloadQuality.resolutionChoices + [chosen].compactMap { $0 }).sorted(by: >)
    }
}

/// A setting: on the Mac its name in the column of names and the control with its note beside it, as
/// Mac settings windows are laid out; on iPhone and iPad the control, with its note below.
private struct SettingsRow<Content: View>: View {
    let title: String
    let note: String?
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        LabeledContent(title + ":") {
            VStack(alignment: .leading, spacing: 4) {
                content.fixedSize()
                if let note {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 360, alignment: .leading)
                }
            }
            .padding(.bottom, 6)
        }
        #else
        VStack(alignment: .leading, spacing: 6) {
            content
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
        #endif
    }
}

private extension View {
    /// A picker of the Settings window: on the Mac its name is in the column of names already.
    @ViewBuilder func settingsPicker() -> some View {
        #if os(macOS)
        labelsHidden()
        #else
        self
        #endif
    }
}

#if os(macOS)
/// The Settings window (⌘,), which the key routing knows as a window of controls. Its view marks it
/// as it appears; the window is SwiftUI's, and keeps the identifier SwiftUI gives it.
@MainActor
enum SettingsWindow {
    private(set) static weak var current: NSWindow?

    /// Marks the window it is in as the Settings window.
    struct Marker: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView { MarkerView() }

        func updateNSView(_ view: NSView, context: Context) {}
    }

    private final class MarkerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { SettingsWindow.current = window }
        }
    }

    /// For tests: marks `window` as the Settings window, or with nil none.
    static func mark(_ window: NSWindow?) { current = window }
}
#endif
