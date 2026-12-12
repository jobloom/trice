import SwiftUI
import TriceCore

/// Downloading from YouTube, on every device: the sheet that shows the personal-use notice first,
/// then a link, the video, what it is saved as and Download; and the bar at the bottom of the
/// library with the running download, the ones waiting their turn and the ones that stopped.
///
/// A video the library has already says so, with Show and Download Again (#9, P1-5). The title and
/// artist can be changed before downloading; for music Trice suggests them cleaned (P2-6). Several
/// links in the field are downloaded one after another (P1-6).
struct DownloadSheet: View {
    @ObservedObject var downloads: DownloadsModel
    /// The folders a download can go into, next to Unfiled.
    let folders: [Folder]
    /// Shows an item of the library, for Show when the video is in it already.
    var show: (Video) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content
            .onDisappear { downloads.clearLookup() }
            // Each kind of folder takes what Settings has for it: at first the sound alone for a
            // Music folder, the video for another folder or Unfiled.
            .onChange(of: downloads.destination) { _, id in
                downloads.audioOnly = downloads.defaults.audioOnly(for: folders.first { $0.id == id }?.kind)
            }
    }

    private func download() {
        downloads.startDownload()
        dismiss()
    }

    private func showInLibrary(_ video: Video) {
        dismiss()
        show(video)
    }

    /// "Download", "Download Again" for a video the library or the downloads have already, or
    /// "Download 3 Videos" for several links.
    private var downloadTitle: String {
        if !downloads.links.isEmpty {
            let count = downloads.links.count - downloads.linksAlreadyHere.count
            return count == 1 ? "Download 1 Video" : "Download \(count) Videos"
        }
        return downloads.alreadyInLibrary.isEmpty && !downloads.alreadyInDownloads ? "Download" : "Download Again"
    }

    /// Pastes the clipboard's text into the link field without macOS or iOS asking first, and
    /// looks it up.
    private var pasteButton: some View {
        PasteButton(payloadType: String.self) { strings in
            guard let text = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            Task { @MainActor in
                downloads.link = text
                downloads.lookUp()
            }
        }
        .labelStyle(.iconOnly)
        .accessibilityIdentifier("paste-link")
    }

    private var cannotFind: Bool {
        downloads.link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || downloads.isLookingUp
            || !downloads.links.isEmpty
    }

    #if os(macOS)
    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            if downloads.isNoticeAccepted {
                Text("Download from YouTube").font(.headline)
                HStack {
                    TextField("YouTube link", text: $downloads.link, prompt: Text("Paste a link to a public video, or several"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { downloads.lookUp() }
                        .accessibilityIdentifier("youtube-link")
                    pasteButton
                    Button("Find Video") { downloads.lookUp() }
                        .disabled(cannotFind)
                        .accessibilityIdentifier("find-video")
                }
                if downloads.links.isEmpty {
                    LookupResult(downloads: downloads, folders: folders, show: showInLibrary)
                } else {
                    SeveralLinks(downloads: downloads)
                }
                FolderPicker(title: "Save to:", folders: folders, selection: $downloads.destination)
                    .fixedSize()
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(downloadTitle) { download() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!downloads.canStart)
                        .accessibilityIdentifier("start-download")
                }
            } else {
                NoticeText()
                HStack {
                    Spacer()
                    Button("Not Now", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(DownloadNotice.acceptTitle) { downloads.acceptNotice() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("accept-notice")
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            if downloads.isNoticeAccepted { downloads.fillInLinkFromClipboard() }
        }
        .onChange(of: downloads.isNoticeAccepted) { _, accepted in
            if accepted { downloads.fillInLinkFromClipboard() }
        }
    }
    #else
    private var content: some View {
        NavigationStack {
            Group {
                if downloads.isNoticeAccepted {
                    Form {
                        Section {
                            TextField("YouTube link", text: $downloads.link, prompt: Text("Paste a link to a public video, or several"))
                                .textContentType(.URL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.search)
                                .onSubmit { downloads.lookUp() }
                                .accessibilityIdentifier("youtube-link")
                            HStack {
                                // Borderless, so a tap on one button in the row doesn't press both.
                                Button("Find Video") { downloads.lookUp() }
                                    .buttonStyle(.borderless)
                                    .disabled(cannotFind)
                                    .accessibilityIdentifier("find-video")
                                Spacer()
                                pasteButton.buttonStyle(.borderless)
                            }
                        }
                        if downloads.links.isEmpty {
                            LookupResult(downloads: downloads, folders: folders, show: showInLibrary)
                        } else {
                            SeveralLinks(downloads: downloads)
                        }
                        Section {
                            FolderPicker(title: "Save to", folders: folders, selection: $downloads.destination)
                        }
                        Section {
                            Toggle("Download over cellular", isOn: $downloads.allowsCellular)
                        } footer: {
                            Text("When this is off, downloads wait for Wi-Fi. It applies to downloads you start or resume.")
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(downloadTitle) { download() }
                                .disabled(!downloads.canStart)
                                .accessibilityIdentifier("start-download")
                        }
                    }
                } else {
                    ScrollView { NoticeText().padding() }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Not Now") { dismiss() } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button(DownloadNotice.acceptTitle) { downloads.acceptNotice() }
                                    .accessibilityIdentifier("accept-notice")
                            }
                        }
                }
            }
            .navigationTitle("Download from YouTube")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
    #endif
}

private struct NoticeText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(DownloadNotice.title, systemImage: "hand.raised").font(.title3.bold())
            Text(DownloadNotice.message).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What looking up a link found: a problem, or the video, whether the library has it already, the
/// title and artist it is saved with, and the qualities to choose from.
private struct LookupResult: View {
    @ObservedObject var downloads: DownloadsModel
    let folders: [Folder]
    let show: (Video) -> Void

    var body: some View {
        if downloads.isLookingUp {
            container { HStack(spacing: 10) { ProgressView(); Text("Asking YouTube…") } }
        } else if let problem = downloads.lookupProblem {
            container {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("download-problem")
            }
        } else if let video = downloads.found {
            container {
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title).font(.headline).lineLimit(2)
                    Text([video.author, Duration.seconds(video.duration).formatted(.time(pattern: .hourMinuteSecond))]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let item = downloads.alreadyInLibrary.first {
                container { alreadyHere(item) }
            } else if downloads.alreadyInDownloads {
                container {
                    Label("Already in your downloads, below the list.", systemImage: "arrow.down.circle")
                        .font(.callout)
                        .accessibilityIdentifier("already-downloading")
                }
            }
            #if os(macOS)
            names
            #endif
            container {
                Picker("Download", selection: $downloads.audioOnly) {
                    Text("Video").tag(false)
                    Text("Audio only").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(video.audioOnly == nil)
                .accessibilityIdentifier("download-kind")
            }
            if downloads.audioOnly, let sound = video.audioOnly {
                container { AudioOnlyRow(sound: sound) }
            } else {
                qualities(of: video)
            }
            #if os(iOS)
            // Below the qualities on iPhone and iPad: what to download first, then its name.
            names
            #endif
        }
    }

    /// "Already in “Music”: “Song”", with Show.
    private func alreadyHere(_ item: Video) -> some View {
        let place = folders.first { $0.id == item.folderID }.map { "“\($0.name)”" } ?? "Unfiled"
        return HStack(alignment: .firstTextBaseline) {
            Label("Already in \(place): “\(item.title)”", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .accessibilityIdentifier("already-in-library")
            Spacer()
            Button("Show") { show(item) }
                .accessibilityIdentifier("show-in-library")
        }
    }

    /// The title and artist the item is saved with. For music they start cleaned, and YouTube's
    /// own title is one click away.
    @ViewBuilder private var names: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Title:").frame(width: Self.labelWidth, alignment: .trailing)
                TextField("Title", text: $downloads.title, prompt: Text("Title")).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("download-title")
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Artist:").frame(width: Self.labelWidth, alignment: .trailing)
                TextField("Artist", text: $downloads.artist, prompt: Text("Artist or channel")).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("download-artist")
            }
            if let original = downloads.youTubeTitle {
                cleanedUp(from: original).padding(.leading, Self.labelWidth + 8)
            }
        }
        #else
        Section("Save as") {
            TextField("Title", text: $downloads.title, prompt: Text("Title"))
                .accessibilityIdentifier("download-title")
            TextField("Artist", text: $downloads.artist, prompt: Text("Artist or channel"))
                .accessibilityIdentifier("download-artist")
            if let original = downloads.youTubeTitle { cleanedUp(from: original) }
        }
        #endif
    }

    #if os(macOS)
    /// Room for "Artist:", so that both fields start at the same place.
    private static let labelWidth: CGFloat = 46
    #endif

    private func cleanedUp(from original: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Cleaned up from YouTube’s “\(original)”").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 4)
            Button("Use YouTube’s") { downloads.useYouTubeNames() }
                .font(.caption)
                .accessibilityIdentifier("use-youtube-title")
        }
    }

    @ViewBuilder private func container(@ViewBuilder _ body: () -> some View) -> some View {
        #if os(macOS)
        body()
        #else
        Section { body() }
        #endif
    }

    @ViewBuilder private func qualities(of video: YouTubeVideo) -> some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 4) {
            Text("Quality").font(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 2) { rows(of: video) }
            }
            .frame(maxHeight: 220)
        }
        #else
        Section("Quality") { rows(of: video) }
        #endif
    }

    private func rows(of video: YouTubeVideo) -> some View {
        ForEach(video.qualities) { quality in
            QualityRow(quality: quality, isChosen: downloads.chosenQualityID == quality.id) {
                downloads.chosenQualityID = quality.id
            }
        }
    }
}

/// Several links in the field: each is downloaded in turn, as a video in the quality chosen last or
/// as the sound alone, and those the library or the downloads have already are left out.
private struct SeveralLinks: View {
    @ObservedObject var downloads: DownloadsModel

    var body: some View {
        let links = downloads.links
        let here = Set(downloads.linksAlreadyHere.map(\.videoID))
        container {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(links.count) videos").font(.headline)
                ForEach(links.prefix(6), id: \.videoID) { link in
                    Text(here.contains(link.videoID) ? "\(link.shortText) · already here, left out" : link.shortText)
                        .font(.callout)
                        .foregroundStyle(here.contains(link.videoID) ? .secondary : .primary)
                }
                if links.count > 6 { Text("and \(links.count - 6) more").font(.callout).foregroundStyle(.secondary) }
                Text(downloads.audioOnly
                     ? "Each is saved as audio only when its turn comes. Song titles are cleaned up, as “Artist - Song (Official Video)” becomes “Song” by Artist; Get Info changes them later."
                     : "Each downloads when its turn comes, in the quality you chose last or else the best one.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("several-links")
        }
        container {
            Picker("Download", selection: $downloads.audioOnly) {
                Text("Videos").tag(false)
                Text("Audio only").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("download-kind")
        }
    }

    @ViewBuilder private func container(@ViewBuilder _ body: () -> some View) -> some View {
        #if os(macOS)
        body()
        #else
        Section { body() }
        #endif
    }
}

/// The sound alone: "Audio only · AAC", its bitrate and size, about a megabyte a minute.
private struct AudioOnlyRow: View {
    let sound: AudioOnlyQuality

    private var detail: String {
        var parts: [String] = []
        if let bitrate = sound.bitrate, bitrate > 0 { parts.append("\(Int((Double(bitrate) / 1000).rounded())) kbps") }
        parts.append(sound.estimatedBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "size unknown")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note").foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(sound.label) · \(sound.codec == .aac ? "AAC" : sound.codec.rawValue.uppercased())")
                    .font(.body.weight(.semibold))
                Text(detail + ", saved as M4A without the picture").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quality-audio-only")
    }
}

private struct QualityRow: View {
    let quality: DownloadQuality
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(quality.label).font(.body.weight(.semibold))
                    Text(Self.codecs(quality)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(quality.estimatedBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                     ?? "Size unknown")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .contentShape(Rectangle())
            #if os(macOS)
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(isChosen ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("quality-\(quality.label)")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    /// For example "AV1 + AAC" or "H.264 + AAC, one file".
    static func codecs(_ quality: DownloadQuality) -> String {
        let picture = switch quality.videoCodec {
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .av1: "AV1"
        case .vp9: "VP9"
        case .other: "Other"
        }
        let sound = quality.audioCodec.map { codec -> String in
            switch codec {
            case .aac: "AAC"
            case .ac3: "AC-3"
            case .eac3: "E-AC-3"
            case .opus: "Opus"
            case .vorbis: "Vorbis"
            case .other: "Other"
            }
        }
        let codecs = [picture, sound].compactMap { $0 }.joined(separator: " + ")
        return quality.audio == nil ? codecs + ", one file" : codecs
    }
}

/// The downloads below the library's list: the one running, with its phase, progress and Cancel;
/// those waiting their turn, each with Move Up, Move Down and Remove, and Retry for one that
/// couldn't start, saying why; and those that stopped, with Resume and Remove and why they stopped.
/// Nothing here interrupts what plays: a failure stays in its row (#9, P1-6 and P1-8).
struct DownloadsBar: View {
    @ObservedObject var downloads: DownloadsModel
    @ViewState private var showsEveryWaiting = false

    /// Waiting downloads shown before "N more waiting".
    private static let shownWaiting = 3

    var body: some View {
        let entries = downloads.queue.entries
        if downloads.active != nil || !entries.isEmpty || !downloads.interrupted.isEmpty {
            let shown = showsEveryWaiting || entries.count <= Self.shownWaiting ? entries : Array(entries.prefix(Self.shownWaiting - 1))
            VStack(alignment: .leading, spacing: 10) {
                if let active = downloads.active {
                    ActiveDownloadRow(download: active, destination: downloads.destinationName(of: active.folderID)) {
                        downloads.cancel()
                    }
                }
                ForEach(shown) { entry in
                    QueuedRow(entry: entry, destination: downloads.destinationName(of: entry.folderID),
                              canMoveUp: downloads.queue.canMove(entry.id, by: -1),
                              canMoveDown: downloads.queue.canMove(entry.id, by: 1), downloads: downloads)
                }
                if entries.count > Self.shownWaiting {
                    Button(showsEveryWaiting ? "Show Less" : "\(entries.count - shown.count) more waiting…") {
                        showsEveryWaiting.toggle()
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("more-waiting")
                }
                ForEach(downloads.interrupted) { download in
                    InterruptedRow(download: download, destination: downloads.destinationName(of: download.folderID),
                                   problem: downloads.failures[download.id],
                                   resume: { downloads.resume(download) },
                                   remove: { Task { await downloads.remove(download) } })
                }
            }
            .padding().background(.bar)
        }
    }
}

/// A download waiting its turn, or one that couldn't start, with why and Retry.
private struct QueuedRow: View {
    let entry: DownloadQueue.Entry
    /// The folder it goes into, in quotes, or Unfiled.
    let destination: String
    let canMoveUp: Bool
    let canMoveDown: Bool
    let downloads: DownloadsModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.footnote).lineLimit(1)
                if let problem = entry.problem {
                    Text("Couldn’t start: " + problem)
                        .font(.caption).foregroundStyle(.red).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("download-failure")
                } else {
                    Text("Waiting · \(entry.choice.label) · into \(destination)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if entry.problem != nil {
                Button("Retry") { downloads.retry(entry.id) }
                    .font(.footnote)
                    .accessibilityIdentifier("retry-download")
            } else {
                icon("chevron.up", "Move Up", identifier: "move-download-up") { downloads.move(entry.id, by: -1) }
                    .disabled(!canMoveUp)
                icon("chevron.down", "Move Down", identifier: "move-download-down") { downloads.move(entry.id, by: 1) }
                    .disabled(!canMoveDown)
            }
            icon("xmark.circle.fill", "Remove from Downloads", identifier: "remove-queued-download") {
                downloads.removeFromQueue(entry.id)
            }
        }
        .contextMenu {
            if entry.problem == nil {
                Button("Download Next") { downloads.downloadNext(entry.id) }.disabled(!canMoveUp)
                Button("Move Up") { downloads.move(entry.id, by: -1) }.disabled(!canMoveUp)
                Button("Move Down") { downloads.move(entry.id, by: 1) }.disabled(!canMoveDown)
            } else {
                Button("Retry") { downloads.retry(entry.id) }
            }
            Divider()
            Button("Remove from Downloads", role: .destructive) { downloads.removeFromQueue(entry.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(entry.problem == nil ? "waiting-download" : "failed-download")
    }

    private func icon(_ systemImage: String, _ title: String, identifier: String,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: systemImage) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier(identifier)
    }
}

private struct ActiveDownloadRow: View {
    let download: ActiveDownload
    /// The folder it goes into, in quotes, or Unfiled.
    let destination: String
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Downloading “\(download.title)” into \(destination) · " + download.qualityLabel)
                        .font(.footnote).lineLimit(2)
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: cancel).font(.footnote).accessibilityIdentifier("cancel-download")
            }
            if let progress = download.progress, progress.phase == .downloading {
                ProgressView(value: progress.fraction).accessibilityLabel("Download progress")
            } else {
                ProgressView().progressViewStyle(.linear).accessibilityLabel("Download progress")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("download-progress")
    }

    private var status: String {
        guard let progress = download.progress else { return "Starting…" }
        switch progress.phase {
        case .waiting: return "Waiting for YouTube…"
        case .downloading:
            return "\(Self.size(progress.receivedBytes)) of \(Self.size(progress.totalBytes))"
        case .combining: return "Combining picture and sound…"
        case .importing: return "Adding to your library…"
        }
    }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

private struct InterruptedRow: View {
    let download: InterruptedDownload
    /// The folder it goes into, in quotes, or Unfiled.
    let destination: String
    /// Why it stopped, when it failed in this run.
    let problem: String?
    let resume: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(download.title).font(.footnote).lineLimit(1)
                if let problem {
                    Text("Stopped: " + problem)
                        .font(.caption).foregroundStyle(.red).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("download-failure")
                }
                Text("Stopped at \(ActiveDownloadRow.size(download.receivedBytes)) of "
                     + "\(ActiveDownloadRow.size(download.totalBytes)) · \(download.qualityLabel) · into \(destination)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Resume", action: resume).font(.footnote)
                .accessibilityIdentifier("resume-download")
            Button("Remove", role: .destructive, action: remove).font(.footnote)
                .accessibilityIdentifier("remove-download")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("interrupted-download")
    }
}
