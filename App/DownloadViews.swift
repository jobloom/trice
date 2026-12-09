import SwiftUI
import TriceCore

/// Downloading from YouTube, on every device: the sheet that shows the personal-use notice first,
/// then a link, the video's qualities and Download; and the bar at the bottom of the library with
/// the running download and the ones that stopped.
struct DownloadSheet: View {
    @ObservedObject var downloads: DownloadsModel
    /// The folders a download can go into, next to Unfiled.
    let folders: [Folder]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content
            .onDisappear { downloads.clearLookup() }
            // A Music folder takes the sound alone, another folder the video.
            .onChange(of: downloads.destination) { _, id in
                downloads.audioOnly = folders.first { $0.id == id }?.kind == .music
            }
    }

    private func download() {
        downloads.startDownload()
        dismiss()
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

    #if os(macOS)
    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            if downloads.isNoticeAccepted {
                Text("Download from YouTube").font(.headline)
                HStack {
                    TextField("YouTube link", text: $downloads.link, prompt: Text("Paste a link to a public video"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { downloads.lookUp() }
                        .accessibilityIdentifier("youtube-link")
                    pasteButton
                    Button("Find Video") { downloads.lookUp() }
                        .disabled(downloads.link.trimmingCharacters(in: .whitespaces).isEmpty || downloads.isLookingUp)
                        .accessibilityIdentifier("find-video")
                }
                LookupResult(downloads: downloads)
                FolderPicker(title: "Save to:", folders: folders, selection: $downloads.destination)
                    .fixedSize()
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Download") { download() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!downloads.canStart || downloads.isDownloading)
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
                            TextField("YouTube link", text: $downloads.link, prompt: Text("Paste a link to a public video"))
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
                                    .disabled(downloads.link.trimmingCharacters(in: .whitespaces).isEmpty
                                              || downloads.isLookingUp)
                                    .accessibilityIdentifier("find-video")
                                Spacer()
                                pasteButton.buttonStyle(.borderless)
                            }
                        }
                        LookupResult(downloads: downloads)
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
                            Button("Download") { download() }
                                .disabled(!downloads.canStart || downloads.isDownloading)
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

/// What looking up a link found: a problem, or the video and the qualities to choose from.
private struct LookupResult: View {
    @ObservedObject var downloads: DownloadsModel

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

/// The running download, with its phase, progress and Cancel, and the downloads that stopped,
/// each with Resume and Remove. Shown below the library's list.
struct DownloadsBar: View {
    @ObservedObject var downloads: DownloadsModel

    var body: some View {
        if downloads.active != nil || !downloads.interrupted.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if let active = downloads.active {
                    ActiveDownloadRow(download: active, destination: downloads.destinationName(of: active.folderID)) {
                        downloads.cancel()
                    }
                }
                ForEach(downloads.interrupted) { download in
                    InterruptedRow(download: download, destination: downloads.destinationName(of: download.folderID),
                                   canResume: !downloads.isDownloading,
                                   resume: { downloads.resume(download) },
                                   remove: { Task { await downloads.remove(download) } })
                }
            }
            .padding().background(.bar)
        }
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
    let canResume: Bool
    let resume: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(download.title).font(.footnote).lineLimit(1)
                Text("Stopped at \(ActiveDownloadRow.size(download.receivedBytes)) of "
                     + "\(ActiveDownloadRow.size(download.totalBytes)) · \(download.qualityLabel) · into \(destination)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Resume", action: resume).font(.footnote).disabled(!canResume)
                .accessibilityIdentifier("resume-download")
            Button("Remove", role: .destructive, action: remove).font(.footnote)
                .accessibilityIdentifier("remove-download")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("interrupted-download")
    }
}
