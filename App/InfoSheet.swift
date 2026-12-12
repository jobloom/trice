import SwiftUI
import TriceCore

/// Get Info (⌘I on the Mac, Info on iPhone and iPad): edits an item's title, its artist or channel
/// and its folder, and takes off subtitles of its own, in one change that Undo takes back, and
/// shows what Trice knows of it. For music named the way YouTube names videos, Clean Up fills in the
/// song and the artist (#9, P2-6), for the person to save.
struct InfoSheet: View {
    let video: Video
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var title: String
    @ViewState private var artist: String
    @ViewState private var folderID: UUID?
    /// The video's own subtitles, less those taken off here.
    @ViewState private var subtitles: [Subtitle]
    /// Shown in the sheet: an alert from the window cannot appear over it.
    @ViewState private var error: String?
    @ViewState private var isSaving = false

    init(video: Video, model: LibraryModel) {
        self.video = video
        self.model = model
        _title = ViewState(initialValue: video.title)
        _artist = ViewState(initialValue: video.channel ?? "")
        _folderID = ViewState(initialValue: video.folderID)
        _subtitles = ViewState(initialValue: video.subtitles)
    }

    private var canSave: Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isSaving && !trimmed.isEmpty && trimmed.count <= 200 && artist.count <= 200
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section { fields }
                if !video.subtitles.isEmpty { Section("Subtitles") { subtitleRows } }
                Section { details }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .accessibilityIdentifier("save-info")
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        #else
        NavigationStack {
            Form {
                Section { fields }
                if !video.subtitles.isEmpty { Section("Subtitles") { subtitleRows } }
                Section("Details") { details }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("save-info")
                }
            }
        }
        .presentationDetents([.medium, .large])
        #endif
    }

    @ViewBuilder private var fields: some View {
        TextField("Title", text: $title, prompt: Text("Title"))
            .accessibilityIdentifier("info-title")
        TextField("Artist", text: $artist, prompt: Text("Artist or channel"))
            .accessibilityIdentifier("info-artist")
        if let suggestion {
            HStack(alignment: .firstTextBaseline) {
                Text("Suggested: “\(suggestion.title)”" + (suggestion.artist.map { " by \($0)" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 8)
                Button("Clean Up") {
                    title = suggestion.title
                    artist = suggestion.artist ?? ""
                }
                .accessibilityIdentifier("clean-up-title")
            }
        }
        FolderPicker(title: "Folder", folders: model.folders, selection: $folderID)
    }

    /// Each subtitle of the video's own, by its language or its file's name, with Remove.
    @ViewBuilder private var subtitleRows: some View {
        ForEach(subtitles) { subtitle in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(subtitle.title)
                    if subtitle.language != nil {
                        Text(subtitle.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if subtitle.id == video.shownSubtitle {
                    Text("Shown").font(.caption).foregroundStyle(.secondary)
                }
                Button("Remove", systemImage: "minus.circle") { subtitles.removeAll { $0.id == subtitle.id } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Remove these subtitles")
                    .accessibilityLabel("Remove \(subtitle.title) subtitles")
            }
        }
        if subtitles.isEmpty {
            Text("All of them are removed when you save.").font(.callout).foregroundStyle(.secondary)
        }
    }

    /// For music, the song and artist cleaned from a title such as "Artist - Song (Official
    /// Video)", when they differ from what the fields hold.
    private var suggestion: MusicTitle? {
        let kind = model.folder(folderID)?.kind ?? (video.isAudio ? .music : .video)
        guard kind == .music else { return nil }
        let cleaned = MusicTitle(cleaning: title, channel: artist.isEmpty ? nil : artist)
        return cleaned.differs(fromTitle: title, artist: artist.isEmpty ? nil : artist) ? cleaned : nil
    }

    @ViewBuilder private var details: some View {
        LabeledContent("Kind", value: video.playbackKind(among: model.folders) == .music ? "Music" : "Video")
        LabeledContent("Length", value: TimeSlider.time(video.duration))
        if model.missing.contains(video.id) {
            LabeledContent("Size", value: "Not on \(ThisDevice.name)")
        } else {
            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: video.byteCount, countStyle: .file))
        }
        LabeledContent("Added", value: video.importedAt.formatted(date: .abbreviated, time: .shortened))
        LabeledContent("Last Played", value: video.lastPlayedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
        if video.playbackKind(among: model.folders) == .video {
            LabeledContent("Watched", value: video.watchedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Not yet")
        }
        if let source = video.sourceURL {
            LabeledContent("Source") {
                Link(source.host().map { $0 + source.path() } ?? source.absoluteString, destination: source)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            error = await model.editDetails(of: video, title: title, artist: artist, folderID: folderID,
                                            subtitles: subtitles == video.subtitles ? nil : subtitles)
            if error == nil { dismiss() }
        }
    }
}
